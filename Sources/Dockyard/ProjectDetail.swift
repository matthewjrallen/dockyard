import AppKit
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectDetail: View {
    @Environment(\.dockyardPalette) private var palette
    @Bindable var model: WorkspaceModel
    let project: Project
    @State private var detail: Project?
    @State private var error: String?
    @State private var checking = false

    private var current: Project { detail ?? project }
    private var busy: Bool { model.busy[project.id] != nil }
    private var tabs: [DetailTab] { DetailTab.allCases.filter { current.isWordPress || $0 != .wordpress } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding([.top, .horizontal], 24).padding(.bottom, 18)
            HStack {
                ForEach(tabs) { tab in
                    Button {
                        model.detailTab = tab
                    } label: {
                        Text(tab.rawValue).font(.callout.weight(model.detailTab == tab ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(model.detailTab == tab ? palette.selected.opacity(palette.native ? 0.20 : 1) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(model.detailTab == tab ? palette.accent : palette.secondaryText)
                    }.buttonStyle(.plain)
                }
                Spacer()
                if checking { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 24).padding(.bottom, 10)
            Divider()
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 24).padding(.top, 10)
            }
            content.scrollContentBackground(palette.native ? .automatic : .hidden)
        }
        .task(id: project.status) { await load() }
    }

    private func load() async {
        checking = true
        defer { checking = false }
        guard project.status != .unavailable, model.dependencies.ready else { return }
        do {
            detail = try await model.details(project)
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center, spacing: 12) {
                ProjectMark(image: model.icons.images[project.id], size: 50)
                VStack(alignment: .leading, spacing: 5) {
                    Text(project.name).font(.system(size: 29, weight: .semibold)).tracking(-0.5)
                        .lineLimit(1).truncationMode(.middle).help(project.name)
                    HStack(spacing: 8) {
                        StatusChip(status: model.status(project))
                        Text(project.type).foregroundStyle(.secondary).font(.subheadline)
                        Button { model.toggleFavourite(project) } label: {
                            Image(systemName: model.favourites.contains(project.id) ? "star.fill" : "star")
                                .foregroundStyle(model.favourites.contains(project.id) ? .orange : .secondary)
                        }.buttonStyle(.borderless).help("Toggle Favourite")
                    }
                }
                Spacer()
                if let operation = model.busy[project.id] {
                    ProgressView().controlSize(.small)
                    Text(operation).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button { TerminalSessions.shared.toggle(project.id) } label: {
                    Image(systemName: "terminal").accessibilityLabel("Toggle Integrated Terminal")
                }.help("Toggle Integrated Terminal")
                Menu { ProjectActions(model: model, project: current) } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("Project Actions")
                }.menuStyle(.borderlessButton).fixedSize()
            }
            ViewThatFits(in: .horizontal) {
                actionRow(compact: false)
                actionRow(compact: true)
            }
        }
    }

    private func actionRow(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button { Task { await model.openInEditor(project) } } label: {
                ExternalActionLabel(title: model.externalApplications.editorLabel, symbol: "chevron.left.forwardslash.chevron.right",
                                    icon: model.externalApplications.editor?.icon)
            }.help("Open the project folder in " + model.externalApplications.editorName)
            Button { Task { await model.openWebsite(project) } } label: {
                Label("Open Website", systemImage: "arrow.up.right.square")
            }.buttonStyle(.borderedProminent)
                .accessibilityLabel("Open Website")
                .disabled(!model.canOpenWebsite(project))
                .help(project.status == .stopped ? "Start the project and open its website" : current.primaryURL?.absoluteString ?? "Open the site in your default browser")
            Divider().frame(height: 15).padding(.horizontal, 3)
            if project.status == .running {
                Button { operate(.stop) } label: { Label("Stop", systemImage: "stop.fill") }.disabled(busy).help("Stop Project")
                Button { operate(.restart) } label: { Label("Restart", systemImage: "arrow.clockwise") }.disabled(busy).help("Restart Project")
            } else {
                Button { operate(.start) } label: { Label("Start", systemImage: "play.fill") }
                    .disabled(busy || project.status == .unavailable || !model.dependencies.ready).help("Start Project")
            }
        }
        .labelStyle(ProjectActionLabelStyle(compact: compact))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var content: some View {
        switch model.detailTab {
        case .overview: OverviewPanel(model: model, project: current)
        case .database: BackupsPanel(model: model, project: project)
        case .configuration: EnvironmentEditor(model: model, project: current)
        case .diagnostics: DiagnosticsPanel(model: model, project: current)
        case .logs: LogsPanel(model: model, project: current)
        case .wordpress: WordPressPanel(model: model, project: current)
        }
    }

    private func operate(_ action: Lifecycle) { Task { await model.perform(action, on: [project]) } }
}

private struct ProjectActionLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact { configuration.icon }
        else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}

struct InfoField: View {
    let label: String
    let value: String
    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Text(value.isEmpty ? "—" : value)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                if !value.isEmpty {
                    Button { Desktop.copy(value) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copy " + label)
                }
            }
        }
    }
}

struct OverviewPanel: View {
    let model: WorkspaceModel
    let project: Project
    @State private var php = ""
    @State private var node = ""
    @State private var engine = ""
    @State private var xdebug = EnvironmentService.XdebugState.unavailable
    @AppStorage("environmentVSCodeOffer") private var offerVSCode = true

    var body: some View {
        Form {
            ThemedFormSection("Environment actions") {
                ViewThatFits(in: .horizontal) {
                    HStack { environmentButtons }.fixedSize(horizontal: true, vertical: false)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)]) {
                        environmentButtons
                    }
                }
                LabeledContent("Runtime Xdebug") {
                    Text(xdebug.rawValue)
                    if [.enabled, .disabled].contains(xdebug) {
                        Button(xdebug == .enabled ? "Disable" : "Enable") {
                            Task { if let updated = await model.changeXdebug(xdebug != .enabled, project: project) { xdebug = updated } }
                        }.disabled(model.busy[project.id] != nil)
                    }
                }.help("Leaving Xdebug enabled can affect application performance.")
                if offerVSCode {
                    Button("Set Up VS Code Debugging…") { configureVSCode() }
                }
                if let report = model.environmentReports[project.id] {
                    LabeledContent("Last diagnostics", value: report.summary + " · " + report.date.formatted(date: .abbreviated, time: .shortened))
                    if let size = report.diskUsage { LabeledContent("Project files scanned", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
                }
            }
            ThemedFormSection("Project") {
                InfoField(label: "Project root", value: project.root.path)
                InfoField(label: "Document root", value: project.documentRoot.isEmpty ? "." : project.documentRoot)
                InfoField(label: "Hostnames", value: project.hostnames.joined(separator: ", "))
                InfoField(label: "Services", value: project.services.joined(separator: ", "))
            }
            ThemedFormSection("Effective DDEV configuration") {
                InfoField(label: "PHP", value: project.php)
                InfoField(label: "Node.js", value: project.node)
                InfoField(label: "Database", value: project.databaseLabel)
                InfoField(label: "Web server", value: project.webserver)
                InfoField(label: "Xdebug on startup", value: project.xdebug == "1" ? "Enabled" : project.xdebug == "0" ? "Disabled" : project.xdebug)
            }
            if project.status == .running {
                ThemedFormSection("Running services") {
                    InfoField(label: "PHP", value: php)
                    InfoField(label: "Node.js", value: node)
                    InfoField(label: "Database client", value: engine)
                }
            }
            if !project.databaseConnection.isEmpty {
                ThemedFormSection("Database connection") {
                    InfoField(label: "Container host", value: project.databaseConnection["host"] ?? "")
                    InfoField(label: "Container port", value: project.databaseConnection["dbPort"] ?? "")
                    InfoField(label: "Database", value: project.databaseConnection["dbname"] ?? "")
                    InfoField(label: "User", value: project.databaseConnection["username"] ?? "")
                    if let port = project.databaseConnection["published_port"] { InfoField(label: "Host address", value: "127.0.0.1:" + port) }
                }
            }
        }.formStyle(.grouped)
        .task(id: project.status) { await runtime() }
    }

    @ViewBuilder private var environmentButtons: some View {
        Button("Change PHP Version…") { model.detailTab = .configuration }
        Button(model.externalApplications.databaseLabel) { Task { await model.openDatabase(project) } }.disabled(model.busy[project.id] != nil)
        Button("Edit Configuration") { model.detailTab = .configuration }
        Button("Run Diagnostics") {
            model.detailTab = .diagnostics
            Task { await model.diagnose(project) }
        }
    }

    private func configureVSCode() {
        Task {
            await model.withOperation([project], name: "Configure VS Code Debugging") {
                try await model.record(project, name: "Configure VS Code Debugging", command: "Create local launch.json") {
                    guard let cli = model.cli else { throw DockyardError("DDEV is unavailable.") }
                    let endpoint = try await cli.docker.requireLocal()
                    _ = try await cli.verify(project, endpoint: endpoint)
                    let directory = project.root.appending(path: ".vscode", directoryHint: .isDirectory)
                    let file = directory.appending(path: "launch.json")
                    guard directory.resolvingSymlinksInPath().path == directory.path else {
                        throw DockyardError("The VS Code directory is redirected.")
                    }
                    if FileManager.default.fileExists(atPath: file.path) {
                        let content = try EnvironmentFiles.read(file)
                        let compatible = String(decoding: content, as: UTF8.self).contains("/var/www/html")
                        model.notice = Notice(title: compatible ? "Existing DDEV debug mapping found" : "VS Code launch configuration already exists",
                                              detail: "Review the PHP Debug adapter, port 9003 and /var/www/html path mapping in VS Code.", file: file)
                        return
                    }
                    guard model.confirmEnvironment("Create a VS Code PHP debug configuration?",
                                                   detail: "Dockyard will create .vscode/launch.json with the DDEV path mapping and port 9003.", button: "Create Configuration") else { return }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let data = Data(#"""
                    {"version":"0.2.0","configurations":[{"name":"Listen for DDEV Xdebug","type":"php","request":"launch","port":9003,"pathMappings":{"/var/www/html":"${workspaceFolder}"}}]}
                    """#.utf8)
                    try data.write(to: file, options: .withoutOverwriting)
                    model.notice = Notice(title: "VS Code debug configuration created", detail: "Use VS Code’s PHP Debug extension to listen for Xdebug.", file: file)
                }
            }
        }
    }

    private func runtime() async {
        guard project.status == .running, let docker = model.docker, let cli = model.cli else { xdebug = .stopped; return }
        guard let endpoint = try? await docker.requireLocal(),
              let web = try? await docker.service("web", project: project, endpoint: endpoint) else { return }
        async let p = docker.run(["exec", web.Id, "php", "-r", "echo PHP_VERSION;"], on: endpoint)
        async let n = docker.run(["exec", web.Id, "node", "--version"], on: endpoint)
        async let x = EnvironmentService(cli).setXdebug(nil, project: project)
        php = (try? await p) ?? ""
        node = (try? await n.trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        xdebug = (try? await x) ?? .unavailable
        if let db = try? await docker.service("db", project: project, endpoint: endpoint) {
            let tool = project.databaseType == "postgres" ? "psql" : project.databaseType == "mariadb" ? "mariadb" : "mysql"
            engine = (try? await docker.run(["exec", db.Id, tool, "--version"], on: endpoint)
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        }
    }
}

struct RawConfigurationPanel: View {
    @Environment(\.dockyardPalette) private var palette
    let model: WorkspaceModel
    let project: Project
    @State private var documents: [ConfigDocument] = []
    @State private var file: URL?
    @State private var search = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("File", selection: $file) {
                    ForEach(documents) { Text($0.url.lastPathComponent).tag(Optional($0.url)) }
                }.frame(maxWidth: 275)
                TextField("Find lines", text: $search).accessibilityLabel("Search configuration")
                Button("Reload") { Task { await load() } }
                if let document = documents.first(where: { $0.url == file }) {
                    Menu {
                        Button("Copy Configuration") { Desktop.copy(document.yaml) }
                        Button("Reveal in Finder") { Desktop.reveal(document.url) }
                        Button("Open in VS Code") {
                            Task { do { try await Desktop.visualStudioCode(document.url) } catch { model.show(error) } }
                        }
                        Button("Open in Preferred Editor") {
                            Task { do { try await Desktop.editor(document.url) } catch { model.show(error) } }
                        }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Configuration Actions") }.fixedSize()
                }
            }.padding([.horizontal, .top], 21)
            if let error {
                ContentUnavailableView("Configuration unavailable", systemImage: "doc.badge.ellipsis", description: Text(error))
            } else if let document = documents.first(where: { $0.url == file }) {
                ScrollView([.horizontal, .vertical]) {
                    Text(highlight(document.yaml)).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }.background(palette.elevated, in: RoundedRectangle(cornerRadius: 9)).padding([.horizontal, .bottom], 21)
            }
        }.task { await load() }
    }

    private func load() async {
        do {
            documents = try await Task.detached(priority: .utility) { try ConfigDocument.load(project) }.value
            if !documents.contains(where: { $0.url == file }) { file = documents.first?.url }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func highlight(_ source: String) -> AttributedString {
        var output = AttributedString()
        for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if !search.isEmpty && !line.localizedCaseInsensitiveContains(search) { continue }
            var number = AttributedString(String(format: "%4d  ", index + 1))
            number.foregroundColor = .secondary
            output.append(number)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                var part = AttributedString(String(line))
                part.foregroundColor = .secondary
                output.append(part)
            } else if let colon = line.firstIndex(of: ":") {
                var key = AttributedString(String(line[...colon]))
                key.foregroundColor = palette.accent
                output.append(key)
                output.append(AttributedString(String(line[line.index(after: colon)...])))
            } else { output.append(AttributedString(String(line))) }
            output.append(AttributedString("\n"))
        }
        return output
    }
}

struct LogsPanel: View {
    @Environment(\.dockyardPalette) private var palette
    let model: WorkspaceModel
    let project: Project
    @State private var service = "web"
    @State private var output = ""
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Service", selection: $service) {
                    ForEach(Set(["web", "db"] + project.services).sorted(), id: \.self) { Text($0).tag($0) }
                }.frame(width: 190)
                Button("Refresh") { Task { await load() } }.disabled(loading || project.status != .running)
                Button("Copy Output") { Desktop.copy(output) }.disabled(output.isEmpty)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
            }
            ScrollView {
                Text(output.isEmpty ? (project.status == .running ? "No output." : "Start the project to view service logs.") : output)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(13)
            }.background(palette.elevated, in: RoundedRectangle(cornerRadius: 9))
        }.padding(20).task(id: service) { await load() }
    }

    private func load() async {
        guard project.status == .running, let cli = model.cli else { return }
        loading = true
        defer { loading = false }
        do { output = try await cli.logs(project, service: service) }
        catch is CancellationError {} catch { output = error.localizedDescription }
    }
}

struct WordPressPanel: View {
    let model: WorkspaceModel
    let project: Project
    @State private var details: WPDetails?
    @State private var plugins: [WPComponent]?
    @State private var themes: [WPComponent]?
    @State private var problem: String?
    @State private var componentProblem: String?
    @State private var loading = false
    @State private var list = "Plugins"

    var body: some View {
        Form {
            Section("Site") {
                if let details {
                    InfoField(label: "WordPress", value: details.version)
                    InfoField(label: "Site URL", value: details.site)
                    InfoField(label: "Home URL", value: details.home)
                    InfoField(label: "Active theme", value: details.theme)
                    if let plugins {
                        InfoField(label: "Plugins", value: "\(plugins.count) installed · \(plugins.filter { $0.status.hasPrefix("active") }.count) active")
                    }
                    InfoField(label: "Multisite", value: details.multisite ? "Enabled" : "Disabled")
                    InfoField(label: "WP-CLI", value: "Available")
                } else if loading {
                    ProgressView("Loading WordPress…")
                } else {
                    Text(problem ?? "Start this project to load WordPress details.").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Open Website") { open(project.primaryURL) }.disabled(project.primaryURL == nil)
                    Button("WordPress Admin") { open(details.flatMap { ProjectJSON.webURL($0.admin) }) }.disabled(details == nil)
                    Button("Refresh") { Task { await load() } }.disabled(loading || project.status != .running)
                }
            }
            Section("Tools") {
                HStack {
                    Button("Flush Object Cache") { utility(true) }.disabled(details == nil || model.busy[project.id] != nil)
                    Button("Flush Rewrite Rules") { utility(false) }.disabled(details == nil || model.busy[project.id] != nil)
                    Spacer()
                    Button("Search & Replace…") { model.sheet = .replace(project) }
                        .buttonStyle(.borderedProminent).disabled(details == nil || model.busy[project.id] != nil)
                }
            }
            if details != nil {
                Section("Installation") {
                    Picker("Components", selection: $list) { Text("Plugins").tag("Plugins"); Text("Themes").tag("Themes") }.pickerStyle(.segmented)
                    ForEach((list == "Plugins" ? plugins : themes) ?? []) { item in
                        LabeledContent(item.name, value: [item.version, item.status].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    }
                    if let componentProblem {
                        Label(componentProblem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }
            }
        }.formStyle(.grouped).task(id: project.status) { await load() }
    }

    private func load() async {
        guard project.status == .running, let cli = model.cli else {
            details = nil
            plugins = nil
            themes = nil
            problem = nil
            componentProblem = nil
            return
        }
        loading = true
        defer { loading = false }
        let service = WordPress(ddev: cli)
        do {
            let site = try await service.details(project)
            try Task.checkCancellation()
            details = site
            problem = nil
        } catch is CancellationError { return } catch {
            guard !Task.isCancelled else { return }
            details = nil
            problem = error.localizedDescription
            return
        }
        do {
            async let p = service.components(project, kind: "plugin")
            async let t = service.components(project, kind: "theme")
            let components = try await (p, t)
            try Task.checkCancellation()
            (plugins, themes) = components
            componentProblem = nil
        } catch is CancellationError {} catch {
            guard !Task.isCancelled else { return }
            componentProblem = "Couldn’t load installed plugins and themes. " + error.localizedDescription
        }
    }

    private func utility(_ flushCache: Bool) {
        guard let cli = model.cli else { return }
        Task {
            let name = flushCache ? "Flush object cache" : "Flush rewrite rules"
            await model.withOperation([project], name: name) {
                _ = try await model.record(project, name: name, command: flushCache ? "wp cache flush" : "wp rewrite flush") {
                    try await WordPress(ddev: cli).utility(project, flushCache: flushCache)
                }
                model.notice = Notice(title: flushCache ? "Object cache flushed" : "Rewrite rules flushed")
            }
        }
    }

    private func open(_ url: URL?) {
        if let url { Task { do { try await Desktop.browse(url) } catch { model.show(error) } } }
    }
}
