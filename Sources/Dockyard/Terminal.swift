import AppKit
import Darwin
import DockyardCore
import GhosttyTerminal
import SwiftUI

enum ShellKind: String, CaseIterable, Identifiable {
    case local = "Local Shell", ddev = "DDEV SSH", database = "Database Shell", service = "Service Shell"
    var id: Self { self }
}

enum TerminalShortcut: String, CaseIterable, Identifiable {
    case control = "Control + `", command = "Command + Option + `"
    var id: Self { self }
    var modifiers: EventModifiers { self == .control ? [.control] : [.command, .option] }
}

@MainActor @Observable final class ProjectTerminal: Identifiable {
    let id = UUID()
    let projectID: String
    let kind: ShellKind
    let state: TerminalViewState
    var name: String

    init(project: Project, kind: ShellKind, command: String, name: String) {
        projectID = project.id
        self.kind = kind
        self.name = name
        let defaults = UserDefaults.standard
        let font = defaults.string(forKey: "terminalFont") ?? "Menlo"
        let size = defaults.object(forKey: "terminalFontSize") as? Int ?? 13
        let cursor = TerminalCursorStyle(rawValue: defaults.string(forKey: "terminalCursor") ?? "") ?? .block
        let scrollback = defaults.object(forKey: "terminalScrollback") as? Int ?? 20
        let config = TerminalConfiguration {
            $0.withFontFamily(font.components(separatedBy: .newlines).first ?? "Menlo")
            $0.withFontSize(Float(size))
            $0.withCursorStyle(cursor)
            $0.withCursorStyleBlink(defaults.bool(forKey: "terminalBlink"))
            $0.withCustom("font-feature", (defaults.object(forKey: "terminalLigatures") as? Bool ?? true) ? "+liga" : "-liga")
            $0.withCustom("scrollback-limit", String(scrollback * 1024 * 1024))
            $0.withCustom("copy-on-select", defaults.bool(forKey: "terminalCopySelection") ? "clipboard" : "false")
            $0.withWindowPaddingX(9)
            $0.withWindowPaddingY(7)
        }
        state = TerminalViewState(configSource: Self.ghosttyAppearance(), terminalConfiguration: config)
        state.configuration = .init(backend: .exec, workingDirectory: project.root.path,
                                    command: command, waitAfterCommand: false, resizeThrottleMilliseconds: 24)
    }

    private static func ghosttyAppearance() -> TerminalController.ConfigSource {
        guard UserDefaults.standard.bool(forKey: "terminalGhosttyAppearance") else { return .none }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let files = [home.appending(path: "Library/Application Support/com.mitchellh.ghostty/config.ghostty"),
                     home.appending(path: "Library/Application Support/com.mitchellh.ghostty/config"),
                     home.appending(path: ".config/ghostty/config.ghostty"), home.appending(path: ".config/ghostty/config")]
        let keys: Set<String> = ["font-family", "font-size", "background", "foreground", "cursor-color", "cursor-text",
                                 "selection-background", "selection-foreground", "palette", "window-padding-x", "window-padding-y"]
        for file in files {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 128_000,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let safe = text.split(whereSeparator: \.isNewline).filter { line in
                guard let key = line.split(separator: "=", maxSplits: 1).first else { return false }
                return keys.contains(key.trimmingCharacters(in: .whitespaces))
            }.joined(separator: "\n")
            return .generated(safe)
        }
        return .none
    }
}

@MainActor @Observable final class TerminalSessions {
    static let shared = TerminalSessions()
    var sessions: [ProjectTerminal] = []
    var selected: [String: UUID] = [:]
    var showing = Set<String>()
    var maximised = Set<String>()

    func visible(_ id: String) -> Bool { showing.contains(id) }
    func toggle(_ id: String) { if showing.contains(id) { showing.remove(id) } else { showing.insert(id) } }
    func toggleMaximise(_ id: String) { if maximised.contains(id) { maximised.remove(id) } else { maximised.insert(id) } }

    func add(_ session: ProjectTerminal) {
        sessions.append(session)
        selected[session.projectID] = session.id
        showing.insert(session.projectID)
        session.state.onClose = { [weak self, weak session] _ in
            if let session { self?.close(session) }
        }
        session.state.requestFocus()
    }

    func close(_ session: ProjectTerminal) {
        sessions.removeAll { $0.id == session.id }
        if selected[session.projectID] == session.id {
            selected[session.projectID] = sessions.last { $0.projectID == session.projectID }?.id
        }
    }

    func closeAll() {
        sessions.removeAll()
        selected.removeAll()
    }

    func prepare(_ kind: ShellKind, project: Project, cli: DDEV?, service: String?, allowStart: Bool) async throws -> ProjectTerminal {
        if kind == .local {
            guard FileManager.default.isReadableFile(atPath: project.root.path) else { throw DockyardError("The project directory is unavailable.") }
            let configured = UserDefaults.standard.string(forKey: "terminalShell") ?? ""
            let accountShell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/zsh"
            let shell = configured.isEmpty ? accountShell : configured
            guard let path = Executables.find("shell", override: shell) else {
                throw DockyardError("The configured shell is unavailable.", detail: "Check the shell path in Settings → Terminal.")
            }
            let pathEntry = CommandEnvironment.standard()["PATH"] ?? "/usr/bin:/bin"
            let command = terminalCommand("/usr/bin/env", ["PATH=" + pathEntry, path.path, "-l"])
            return ProjectTerminal(project: project, kind: kind, command: command, name: kind.rawValue)
        }
        guard let cli else { throw DockyardError("DDEV and a local Docker engine are required.") }
        let endpoint = try await cli.docker.requireLocal()
        var current = try await cli.verify(project, endpoint: endpoint)
        if current.status == .stopped, allowStart {
            _ = try await cli.perform(.start, project: current, endpoint: endpoint)
            current = try await cli.verify(project, endpoint: endpoint)
        }
        guard current.status == .running else { throw DockyardError("Start the project before opening a container shell.") }
        let environment = ["-u", "DOCKER_CONTEXT", "-u", "DOCKER_HOST", "-u", "COMPOSE_FILE", "-u", "COMPOSE_PROJECT_NAME",
                           "DOCKER_HOST=" + endpoint.address,
                           "PATH=" + cli.docker.executable.deletingLastPathComponent().path + ":" + (endpoint.environment["PATH"] ?? "")]
        if kind == .database {
            let db = try await cli.docker.service("db", project: current, endpoint: endpoint)
            let args: [String]
            switch current.databaseType.lowercased() {
            case "postgres", "postgresql": args = ["-e", "PGPASSWORD=db", db.Id, "psql", "-U", "db", "-d", "db"]
            case "mariadb": args = ["-e", "MYSQL_PWD=db", db.Id, "mariadb", "--user=db", "db"]
            case "mysql": args = ["-e", "MYSQL_PWD=db", db.Id, "mysql", "--user=db", "db"]
            default: throw DockyardError("The project’s database CLI is unsupported.")
            }
            let command = terminalCommand("/usr/bin/env", environment + [cli.docker.executable.path, "exec", "-it"] + args)
            return ProjectTerminal(project: current, kind: kind, command: command, name: kind.rawValue)
        }
        let target = kind == .service ? service ?? "" : "web"
        guard (["web", "db"] + current.services).contains(target) else { throw DockyardError("Choose a running DDEV service.") }
        _ = try await cli.docker.service(target, project: current, endpoint: endpoint)
        let help = try await cli.runner.structured(cli.command(["ssh", "--help"], root: current.root, endpoint: endpoint))
        guard target == "web" || help.contains("--service") else { throw DockyardError("The installed DDEV version does not support service shells.") }
        let command = terminalCommand("/usr/bin/env", environment + [cli.executable.path, "ssh"] + (target == "web" ? [] : ["--service=" + target]))
        return ProjectTerminal(project: current, kind: kind, command: command, name: kind == .service ? target : kind.rawValue)
    }

    // Ghostty’s exec backend owns the PTY and launches one shell command.
    // Quote the validated arguments individually. Project paths go through the working-dir field.
    private func terminalCommand(_ executable: String, _ arguments: [String]) -> String {
        Command(URL(fileURLWithPath: executable), arguments).display
    }
}

struct TerminalDeck: View {
    let model: WorkspaceModel
    @Bindable var terminals: TerminalSessions
    let project: Project?
    let windowVisible: Bool
    @Environment(\.colorScheme) private var appearance
    @AppStorage("terminalLight") private var light = "Light"
    @AppStorage("terminalDark") private var dark = "Dark"
    @AppStorage("terminalHeight") private var height = 260.0
    @AppStorage("terminalDefault") private var kind = ShellKind.local
    @AppStorage("terminalConfirmClose") private var confirmClose = true
    @State private var dragging: Double?
    @State private var pendingKind: ShellKind?
    @State private var pendingService: String?
    @State private var closing: ProjectTerminal?
    @State private var rename: ProjectTerminal?
    @State private var newName = ""
    @State private var findVisible = false
    @State private var search = ""
    @State private var opening = false

    private var currentSessions: [ProjectTerminal] { terminals.sessions.filter { $0.projectID == project?.id } }
    private var active: ProjectTerminal? { currentSessions.first { $0.id == project.flatMap { terminals.selected[$0.id] } } }
    private var visible: Bool { project.map { terminals.visible($0.id) } ?? false }
    private var maximised: Bool { project.map { terminals.maximised.contains($0.id) } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            if visible, let project { separator; bar(project); if findVisible { findBar } }
            ZStack {
                ForEach(terminals.sessions) { session in
                    let shown = visible && active?.id == session.id
                    TerminalSurfaceView(context: session.state)
                        .id(session.id)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                        .onChange(of: shown && windowVisible, initial: true) { _, enabled in
                            Task { @MainActor in session.state.isSurfaceVisible = enabled }
                        }
                        .onChange(of: schemeName, initial: true) { _, _ in
                            Task { @MainActor in session.state.controller.setColorScheme(schemeName == "Dark" ? .dark : .light) }
                        }
                }
                if visible && active == nil {
                    VStack(spacing: 8) {
                        Image(systemName: "terminal").font(.title).foregroundStyle(Color.harbour)
                        Button("Open " + kind.rawValue) { request(kind) }.disabled(opening).buttonStyle(.borderedProminent)
                    }
                }
            }.frame(minHeight: visible ? 100 : 0, maxHeight: visible && maximised ? .infinity : visible ? max(110, height - 33) : 0)
                .clipped().background(visible ? Color.panel : .clear)
        }
        .alert("Start the project to open this shell?", isPresented: Binding(get: { pendingKind != nil }, set: { if !$0 { pendingKind = nil; pendingService = nil } })) {
            Button("Start and Open") {
                if let type = pendingKind { open(type, service: pendingService, allowStart: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Close terminal session?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Close Session", role: .destructive) { if let closing { terminals.close(closing) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Closing ends the shell and any active foreground command.") }
        .alert("Rename terminal", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                let label = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty { rename?.name = String(label.prefix(48)) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var schemeName: String { appearance == .dark ? dark : light }

    private var separator: some View {
        Rectangle().fill(.quaternary).frame(height: 1)
            .overlay(Color.clear.contentShape(Rectangle()).frame(height: 8)
                .gesture(DragGesture(coordinateSpace: .global).onChanged { value in
                    if dragging == nil { dragging = height }
                    height = min(520, max(140, (dragging ?? height) - value.translation.height))
                }.onEnded { _ in dragging = nil }))
    }

    private func bar(_ project: Project) -> some View {
        HStack(spacing: 7) {
            Label("Terminal", systemImage: "terminal").font(.caption.weight(.semibold)).padding(.trailing, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(currentSessions) { session in
                        HStack(spacing: 4) {
                            Button(session.name) {
                                terminals.selected[project.id] = session.id
                                session.state.requestFocus()
                            }.buttonStyle(.plain)
                            Button { close(session) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .medium)) }
                                .buttonStyle(.borderless).help("Close Terminal")
                        }.padding(.horizontal, 6).padding(.vertical, 4)
                            .background(active?.id == session.id ? Color.harbour.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contextMenu {
                                Button("Rename…") { rename = session; newName = session.name }
                                Button("Close") { close(session) }
                            }
                    }
                }
            }
            if opening { ProgressView().controlSize(.mini) }
            Menu {
                Button(ShellKind.local.rawValue) { request(.local) }
                Button(ShellKind.ddev.rawValue) { request(.ddev) }
                Button(ShellKind.database.rawValue) { request(.database) }
                Menu("Service Shell") {
                    ForEach(Set(["web", "db"] + project.services).sorted(), id: \.self) { service in
                        Button(service) { request(.service, service: service) }
                    }
                }
            } label: { Image(systemName: "plus").accessibilityLabel("New Terminal") }
                .fixedSize().menuStyle(.borderlessButton).disabled(opening)
            Menu {
                Button("Find in Terminal") { findVisible.toggle() }.disabled(active == nil)
                Button("Clear Terminal") { _ = active?.state.performBindingAction("clear_screen") }.disabled(active == nil)
                Button("Copy") { _ = active?.state.performBindingAction("copy_to_clipboard") }.disabled(active == nil)
                Button("Paste") { _ = active?.state.performBindingAction("paste_from_clipboard") }.disabled(active == nil)
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Terminal Actions") }.fixedSize().menuStyle(.borderlessButton)
            Button { terminals.toggleMaximise(project.id) } label: {
                Image(systemName: maximised ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }.buttonStyle(.borderless).help(maximised ? "Restore Terminal" : "Maximise Terminal")
            Button { terminals.toggle(project.id) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).help("Hide Terminal")
        }.padding(.horizontal, 10).frame(height: 33)
    }

    private var findBar: some View {
        HStack {
            TextField("Find in terminal scrollback", text: $search)
                .textFieldStyle(.roundedBorder)
                .onSubmit { _ = active?.state.performBindingAction("search:" + search) }
            Button("Find") { _ = active?.state.performBindingAction("search:" + search) }
            Button("Previous", systemImage: "chevron.up") { _ = active?.state.performBindingAction("navigate_search:previous") }.labelStyle(.iconOnly)
            Button("Next", systemImage: "chevron.down") { _ = active?.state.performBindingAction("navigate_search:next") }.labelStyle(.iconOnly)
            Button("Close", systemImage: "xmark") {
                _ = active?.state.performBindingAction("end_search")
                findVisible = false
            }.labelStyle(.iconOnly)
        }.padding(.horizontal, 10).padding(.bottom, 5)
    }

    private func close(_ session: ProjectTerminal) {
        if confirmClose { closing = session } else { terminals.close(session) }
    }

    private func request(_ kind: ShellKind, service: String? = nil) {
        guard let project else { return }
        if project.status == .stopped && kind != .local {
            pendingService = service
            pendingKind = kind
        } else { open(kind, service: service, allowStart: false) }
    }

    private func open(_ kind: ShellKind, service: String?, allowStart: Bool) {
        guard let project else { return }
        opening = true
        Task {
            defer { opening = false }
            if kind == .local {
                do { terminals.add(try await terminals.prepare(kind, project: project, cli: model.cli, service: service, allowStart: false)) }
                catch { model.show(error) }
            } else {
                await model.withOperation([project], name: "Opening terminal", status: allowStart ? .starting : nil) {
                    terminals.add(try await terminals.prepare(kind, project: project, cli: model.cli, service: service, allowStart: allowStart))
                    if allowStart { _ = try? await model.details(project) }
                }
            }
        }
    }
}

struct TerminalSettings: View {
    @AppStorage("terminalShell") private var shell = ""
    @AppStorage("terminalDefault") private var kind = ShellKind.local
    @AppStorage("terminalFont") private var font = "Menlo"
    @AppStorage("terminalFontSize") private var size = 13
    @AppStorage("terminalLigatures") private var ligatures = true
    @AppStorage("terminalLight") private var light = "Light"
    @AppStorage("terminalDark") private var dark = "Dark"
    @AppStorage("terminalCursor") private var cursor = "block"
    @AppStorage("terminalBlink") private var blink = false
    @AppStorage("terminalScrollback") private var limit = 20
    @AppStorage("terminalCopySelection") private var copy = false
    @AppStorage("terminalConfirmClose") private var confirmation = true
    @AppStorage("terminalShortcut") private var shortcut = TerminalShortcut.control
    @AppStorage("terminalGhosttyAppearance") private var ghostty = false

    var body: some View {
        Form {
            Section("Sessions") {
                TextField("Shell executable", text: $shell, prompt: Text("Use account default"))
                Picker("Default terminal type", selection: $kind) { ForEach(ShellKind.allCases) { Text($0.rawValue).tag($0) } }
                Picker("Toggle shortcut", selection: $shortcut) { ForEach(TerminalShortcut.allCases) { Text($0.rawValue).tag($0) } }
                Toggle("Confirm before closing sessions", isOn: $confirmation)
                Toggle("Copy on selection", isOn: $copy)
                Stepper("Scrollback limit: \(limit) MiB", value: $limit, in: 1...100)
            }
            Section("Appearance") {
                TextField("Font family", text: $font)
                Stepper("Font size: \(size) pt", value: $size, in: 9...30)
                Toggle("Font ligatures", isOn: $ligatures)
                Picker("Light appearance", selection: $light) { Text("Light").tag("Light"); Text("Dark").tag("Dark") }
                Picker("Dark appearance", selection: $dark) { Text("Dark").tag("Dark"); Text("Light").tag("Light") }
                Picker("Cursor shape", selection: $cursor) { Text("Block").tag("block"); Text("Bar").tag("bar"); Text("Underline").tag("underline") }
                Toggle("Blink cursor", isOn: $blink)
                Toggle("Read colours from existing Ghostty settings", isOn: $ghostty)
            }
        }.formStyle(.grouped)
    }
}
