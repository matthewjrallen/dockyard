import AppKit
import DockyardCore
import SwiftUI

extension Color {
    static var harbour: Color { Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.34, green: 0.82, blue: 0.79, alpha: 1)
            : NSColor(srgbRed: 0.06, green: 0.40, blue: 0.42, alpha: 1)
    }) }
    static var panel: Color { Color(nsColor: .controlBackgroundColor) }
}

struct StatusChip: View {
    let status: ProjectStatus
    var colour: Color {
        switch status {
        case .running: DockyardPalette.running
        case .starting, .stopping, .restarting: DockyardPalette.warning
        case .error, .unavailable: DockyardPalette.error
        default: DockyardPalette.stopped
        }
    }
    var body: some View {
        Label(status.rawValue, systemImage: status == .error || status == .unavailable ? "exclamationmark.circle.fill" : "circle.fill")
            .font(.caption.weight(.medium))
            .labelStyle(TinyStatusStyle())
            .foregroundStyle(colour)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(colour.opacity(0.11), in: Capsule())
            .fixedSize()
    }
}

struct TinyStatusStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 7))
            configuration.title
        }
    }
}

struct AppMark: View {
    @Environment(\.dockyardPalette) private var palette
    var size: CGFloat
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "Dockyard-Icon", withExtension: "png"), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "shippingbox.fill").resizable().scaledToFit().foregroundStyle(palette.accent)
            }
        }.frame(width: size, height: size)
    }
}

struct WorkspaceView: View {
    @Environment(\.dockyardPalette) private var palette
    @Bindable var model: WorkspaceModel
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 230.0
    @AppStorage("showStopped") private var showStopped = true
    @AppStorage("sortProjects") private var defaultSort = ProjectSort.name
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var windowVisible = false
    @State private var terminals = TerminalSessions.shared
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            sidebar
                .frame(minWidth: 185, idealWidth: sidebarWidth)
                .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width in
                    if (185...340).contains(width), abs(width - sidebarWidth) > 1 { sidebarWidth = width }
                }
                .navigationSplitViewColumnWidth(min: 185, ideal: sidebarWidth, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if terminalProject.map({ terminals.visible($0.id) && terminals.maximised.contains($0.id) }) != true { detail }
                TerminalDeck(model: model, terminals: terminals, project: terminalProject, windowVisible: windowVisible)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { ThemeBackground(palette: palette).ignoresSafeArea() }
        }
        .navigationSplitViewStyle(.balanced)
        .background(WindowTracking(isVisible: $windowVisible))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.sheet = .newProject } label: { Label("New Project", systemImage: "plus") }
                    .disabled(!model.dependencies.ready || model.coordinator.active)
                Button {
                    Task { await model.openFolder() }
                } label: { Label("Open DDEV Project", systemImage: "folder.badge.plus") }
                    .disabled(!model.dependencies.ready)
                Button {
                    Task { await model.refresh(redetect: true, report: true) }
                } label: { Label("Refresh Projects", systemImage: "arrow.clockwise") }
                    .disabled(model.refreshing)
                if let project = model.selectedProject {
                    Button { Task { await model.openDatabase(project) } } label: { ExternalActionLabel(title: model.externalApplications.databaseLabel, symbol: "cylinder", icon: model.externalApplications.databaseIcon) }
                        .disabled(model.busy[project.id] != nil || !model.dependencies.ready)
                }
                Menu {
                    Button("Start All Available Projects…") { model.globalLifecycle(.start) }
                        .disabled(!model.projects.contains { model.status($0) == .stopped })
                    Button("Stop All Running Projects") { model.globalLifecycle(.stop) }
                        .disabled(!model.projects.contains { model.status($0) == .running })
                    Button("Restart Selected Projects") {
                        let targets = model.selectedProject.map { [$0] } ?? model.projects.filter { model.selectedRows.contains($0.id) }
                        Task { await model.perform(.restart, on: targets.filter { $0.status == .running }) }
                    }.disabled(model.selectedRows.isEmpty && model.selectedProject?.status != .running)
                    Divider()
                    Button("Back Up All Projects…") { model.sheet = .backupAll }.disabled(model.projects.isEmpty)
                } label: { Label("Workspace Actions", systemImage: "ellipsis.circle") }
            }
        }
        .onChange(of: windowVisible, initial: true) { _, visible in model.workspaceVisible = visible }
        .onDisappear { model.workspaceVisible = false }
        .onAppear {
            model.workspaceOpen = true
            visibility = sidebarVisible ? .all : .detailOnly
        }
        .onDisappear { model.workspaceOpen = false }
        .onChange(of: visibility) { _, new in sidebarVisible = new != .detailOnly }
        .onReceive(NotificationCenter.default.publisher(for: .toggleTerminal)) { _ in
            if let project = model.selectedProject {
                model.selection = .project(project.id)
                terminals.toggle(project.id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
            if case .project = model.selection { model.selection = .all }
            if model.selection == .resources || model.selection == .activity { model.selection = .all }
            searchFocused = true
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .export(let project): ExportSheet(model: model, project: project)
            case .importDump(let project, let file): ImportSheet(model: model, project: project, initialFile: file)
            case .backupAll: BatchBackupSheet(model: model)
            case .databaseConnection(let project, let client, let connection):
                DatabaseConnectionSheet(model: model, project: project, client: client, connection: connection)
            case .databaseMigration(let project): DatabaseMigrationView(model: model, project: project)
            case .newProject: ProjectWizard(model: model)
            case .migration(let project, let source): ReplaceSheet(model: model, project: project, migrationSource: source)
            case .replace(let project): ReplaceSheet(model: model, project: project)
            case .replaceBackup(let project, let backup): ReplaceSheet(model: model, project: project, backup: backup)
            }
        }
        .alert(item: Binding(get: {
            CompanionController.shared.presentsDrawerNotices ? nil : model.notice
        }, set: { model.notice = $0 })) { notice in
            if let file = notice.file {
                Alert(title: Text(notice.title), message: Text(notice.detail), primaryButton: .default(Text("Reveal in Finder")) { Desktop.reveal(file) },
                      secondaryButton: .cancel(Text("Done")))
            } else {
                Alert(title: Text(notice.title), message: Text(notice.detail), dismissButton: .default(Text("OK")))
            }
        }
    }

    private var terminalProject: Project? {
        if case .project = model.selection { return model.selectedProject }
        return nil
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                AppMark(size: 39)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dockyard").font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                    Text("DDEV for macOS").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                }
                Spacer()
            }.padding(.horizontal, 15).padding(.top, 13).padding(.bottom, 9)

            List(selection: palette.native ? $model.selection : nil) {
                Section {
                    row(.all, count: model.projects.count)
                    row(.running, count: model.projects.filter { $0.status == .running }.count)
                    row(.stopped)
                    row(.favourites)
                } header: { sidebarHeading("Workspace") }
                Section {
                    row(.resources)
                    row(.activity)
                } header: { sidebarHeading("Utilities") }
                Section {
                    ForEach(model.projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { project in
                        if showStopped || project.status != .stopped {
                            let page = WorkspacePage.project(project.id)
                            ThemedNavigationRow(selected: model.selection == page, select: { model.selection = page }) {
                                HStack(spacing: 8) {
                                    ProjectMark(image: model.icons.images[project.id], size: 18)
                                    Text(project.name).foregroundStyle(palette.primaryText).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 2)
                                    let status = model.status(project)
                                    Image(systemName: status == .error || status == .unavailable ? "exclamationmark.circle.fill" : "circle.fill")
                                        .font(.system(size: 7))
                                        .foregroundStyle(StatusChip(status: status).colour)
                                        .accessibilityLabel(status.rawValue)
                                }
                            }
                            .tag(page)
                            .contextMenu { ProjectActions(model: model, project: project) }
                        }
                    }
                } header: {
                    HStack {
                        sidebarHeading("Projects")
                        Spacer()
                        Button { model.sheet = .newProject } label: { Image(systemName: "plus") }
                            .buttonStyle(.borderless).help("New Project")
                            .disabled(!model.dependencies.ready || model.coordinator.active)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(palette.native ? .automatic : .hidden)
            Divider()
            HStack(spacing: 7) {
                Circle().fill(model.dependencies.ready ? DockyardPalette.running : DockyardPalette.warning).frame(width: 6, height: 6)
                Text(model.dependencies.ready ? "Local engine ready" : model.refreshing ? "Checking environment…" : "Setup required")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Button { CompanionController.shared.openSettings(nil) } label: {
                    Image(systemName: "gearshape").accessibilityLabel("Settings")
                }.buttonStyle(.borderless)
            }.padding(13)
        }
        .background {
            if !palette.native { palette.sidebar.ignoresSafeArea() }
        }
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(title).foregroundStyle(palette.native ? palette.secondaryText : palette.accent)
    }

    private func row(_ page: WorkspacePage, count: Int? = nil) -> some View {
        ThemedNavigationRow(selected: model.selection == page, select: { model.selection = page }) {
            HStack(spacing: 8) {
                Label {
                    Text(page.title).foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: page.icon).foregroundStyle(palette.accent).frame(width: 18)
                }
                Spacer()
                if let count, count > 0 { Text(count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(palette.secondaryText) }
            }
        }.tag(page)
    }

    @ViewBuilder private var detail: some View {
        switch model.selection ?? .all {
        case .resources: ResourcesView(model: model)
        case .activity: ActivityView(model: model)
        case .project(let id):
            if let project = model.projects.first(where: { $0.id == id }) {
                ProjectDetail(model: model, project: project).id(id)
            } else { ContentUnavailableView("Project unavailable", systemImage: "folder.badge.questionmark", description: Text("Refresh or open the project’s current folder.")) }
        default: projectList
        }
    }

    private var filtered: [Project] {
        model.projects.filter {
            let matchesPage: Bool
            switch model.selection {
            case .running: matchesPage = model.status($0) == .running
            case .stopped: matchesPage = model.status($0) == .stopped
            case .favourites: matchesPage = model.favourites.contains($0.id)
            default: matchesPage = showStopped || model.status($0) != .stopped
            }
            return matchesPage && (model.typeFilter.isEmpty || $0.type == model.typeFilter)
                && (model.search.isEmpty || [$0.name, $0.type, $0.root.path, $0.primaryURL?.absoluteString ?? ""].contains { $0.localizedCaseInsensitiveContains(model.search) })
        }.sorted {
            let lhs = defaultSort == .name ? $0.name : defaultSort == .type ? $0.type : model.status($0).rawValue
            let rhs = defaultSort == .name ? $1.name : defaultSort == .type ? $1.type : model.status($1).rawValue
            return (lhs == rhs ? $0.name.localizedStandardCompare($1.name) : lhs.localizedStandardCompare(rhs)) == .orderedAscending
        }
    }

    private var projectList: some View {
        VStack(alignment: .leading, spacing: 17) {
            PageHeading(title: (model.selection ?? .all).title, subtitle: "Your local development workspace")
            if !model.hasLoaded && model.refreshing {
                Spacer()
                ProgressView("Checking DDEV and Docker…").frame(maxWidth: .infinity)
                Spacer()
            } else if !model.dependencies.ready && model.projects.isEmpty {
                SetupView(model: model)
                Spacer()
            } else {
                HStack(spacing: 12) {
                    MetricCard(label: "Registered", value: model.projects.count.formatted(), icon: "square.stack.3d.up", color: palette.accent)
                    MetricCard(label: "Running", value: model.projects.filter { $0.status == .running }.count.formatted(), icon: "play.circle", color: .green)
                    MetricCard(label: "Favourites", value: model.favourites.count.formatted(), icon: "star", color: .orange)
                }
                listControls
                if model.projects.isEmpty {
                    ContentUnavailableView {
                        Label("No DDEV projects", systemImage: "shippingbox")
                    } description: {
                        Text("Create a project or open a folder with an existing DDEV configuration.")
                    } actions: {
                        Button("New Project…") { model.sheet = .newProject }.buttonStyle(.borderedProminent)
                        Button("Open Existing…") { Task { await model.openFolder() } }
                    }.frame(maxHeight: .infinity)
                } else if filtered.isEmpty {
                    ContentUnavailableView(model.search.isEmpty ? "No projects here" : "No matching projects",
                                           systemImage: model.search.isEmpty ? "shippingbox" : "magnifyingglass",
                                           description: Text(model.projects.isEmpty ? "Open a folder containing an existing .ddev/config.yaml." : "Try another search or workspace filter."))
                        .frame(maxHeight: .infinity)
                } else { table }
            }
        }.padding(24)
    }

    private var listControls: some View {
        HStack(spacing: 11) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search projects", text: $model.search).textFieldStyle(.plain).focused($searchFocused)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                }
            }.padding(8).frame(maxWidth: 260)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            Picker("Project type", selection: $model.typeFilter) {
                Text("All types").tag("")
                ForEach(Array(Set(model.projects.map(\.type))).filter { !$0.isEmpty }.sorted(), id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 120)
            Picker("Sort", selection: $defaultSort) {
                ForEach(ProjectSort.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 105)
            Spacer()
            if model.refreshing { ProgressView().controlSize(.small) }
            Text("\(filtered.count) \(filtered.count == 1 ? "project" : "projects")").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var table: some View {
        Table(of: Project.self, selection: $model.selectedRows) {
            TableColumn("Project") { project in
                HStack(spacing: 8) {
                    ProjectMark(image: model.icons.images[project.id], size: 25)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(project.name).fontWeight(.medium)
                            if model.favourites.contains(project.id) {
                                Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange).accessibilityLabel("Favourite")
                            }
                        }
                        Text(project.root.path).foregroundStyle(.secondary).font(.caption).lineLimit(1).truncationMode(.middle).help(project.root.path)
                    }
                }.padding(.vertical, 5)
            }.width(min: 145, ideal: 245)
            TableColumn("Status") { StatusChip(status: model.status($0)) }.width(min: 90, ideal: 105)
            TableColumn("Type", value: \.type).width(min: 65, ideal: 100)
            TableColumn("PHP") { Text($0.php.isEmpty ? "—" : $0.php).monospacedDigit() }.width(min: 42, ideal: 52)
            TableColumn("Database") { Text($0.databaseLabel.isEmpty ? "—" : $0.databaseLabel) }.width(min: 78, ideal: 105)
            TableColumn("Website") { project in
                if let url = project.primaryURL {
                    Button(url.host() ?? url.absoluteString) {
                        Task { await model.openWebsite(project, useDefaultBrowser: false) }
                    }.buttonStyle(.link).foregroundStyle(palette.accent).lineLimit(1).help(url.absoluteString)
                        .disabled(!model.canOpenWebsite(project))
                } else { Text("—").foregroundStyle(.secondary) }
            }.width(min: 95, ideal: 160)
        } rows: {
            ForEach(filtered) { project in TableRow(project) }
        }
        .contextMenu(forSelectionType: String.self) { selection in
            if selection.count == 1, let project = filtered.first(where: { selection.contains($0.id) }) {
                ProjectActions(model: model, project: project, includeDetails: true)
            } else if selection.count > 1 {
                Button("Restart Selected Projects") {
                    Task { await model.perform(.restart, on: filtered.filter { selection.contains($0.id) && $0.status == .running }) }
                }
            }
        } primaryAction: { selection in
            if let id = selection.first { model.selection = .project(id) }
        }
        .scrollContentBackground(palette.native ? .automatic : .hidden)
        .background(palette.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

struct PageHeading: View {
    @Environment(\.dockyardPalette) private var palette
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 31, weight: .semibold)).tracking(-0.8)
            Text(subtitle).foregroundStyle(.secondary).font(.callout)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MetricCard: View {
    @Environment(\.dockyardPalette) private var palette
    let label: String
    let value: String
    let icon: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(label, systemImage: icon).font(.subheadline.weight(.medium)).foregroundStyle(color)
            Text(value).font(.system(size: 25, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

struct SetupView: View {
    @Environment(\.dockyardPalette) private var palette
    var model: WorkspaceModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 13) {
                AppMark(size: 57)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect your local environment").font(.title2.weight(.semibold))
                    Text("Your local development, under control.").foregroundStyle(.secondary)
                }
            }
            Divider()
            dependency("DDEV", ready: model.dependencies.ddev != nil, detail: model.dependencies.version,
                       link: "https://docs.ddev.com/en/stable/users/install/ddev-installation/")
            dependency("Docker CLI", ready: model.dependencies.docker != nil, detail: model.dependencies.docker?.path ?? "",
                       link: "https://docs.ddev.com/en/stable/users/install/docker-installation/")
            dependency("Docker engine", ready: model.dependencies.engine, detail: model.dependencies.reason, link: nil)
            dependency(model.externalApplications.editorName, ready: model.externalApplications.editor != nil,
                       detail: "Optional", link: model.externalApplications.editorID.isEmpty ? "https://code.visualstudio.com/docs/setup/mac" : nil)
            HStack {
                Button("Detect Again") { Task { await model.refresh(redetect: true, report: true) } }.buttonStyle(.borderedProminent)
                    .disabled(model.refreshing)
                Button("Open Settings") { CompanionController.shared.openSettings(nil) }
            }
        }.padding(21).frame(maxWidth: 630, alignment: .leading)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.quaternary))
    }

    private func dependency(_ title: String, ready: Bool, detail: String, link: String?) -> some View {
        HStack {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(ready ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail.isEmpty ? (ready ? "Available" : "Unavailable") : detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ready, let link, let url = URL(string: link) { Link("Installation Guide", destination: url) }
        }
    }
}

struct ProjectActions: View {
    let model: WorkspaceModel
    let project: Project
    var includeDetails = false
    private var busy: Bool { model.busy[project.id] != nil || !model.dependencies.ready }
    var body: some View {
        if includeDetails {
            Button("Show Project Details") { model.selection = .project(project.id) }
            Divider()
        }
        Button("Start") { operate(.start) }.disabled(busy || project.status == .running || project.status == .unavailable)
        Button("Stop") { operate(.stop) }.disabled(busy || project.status != .running)
        Button("Restart") { operate(.restart) }.disabled(busy || project.status != .running)
        Divider()
        Button("Open Website") { Task { await model.openWebsite(project, useDefaultBrowser: false) } }.disabled(!model.canOpenWebsite(project))
        Button(model.externalApplications.databaseLabel) { Task { await model.openDatabase(project) } }.disabled(busy)
        Button("Database Connection Details…") { Task { await model.openDatabase(project, manual: true) } }.disabled(busy)
        Button("Open Mailpit") { open(project.mailpit) }.disabled(project.mailpit == nil || project.status != .running)
        Button(model.externalApplications.editorID.isEmpty ? "Open in Editor" : model.externalApplications.editorLabel) { Task { await model.openInEditor(project, useLegacyEditor: true) } }
        Button("Reveal in Finder") { Desktop.reveal(project.root) }
        Button("Open in Terminal") { Task { do { try await Desktop.terminal(project.root) } catch { model.show(error) } } }
        Divider()
        Button("Copy Website URL") { if let url = project.primaryURL { Desktop.copy(url.absoluteString) } }.disabled(project.primaryURL == nil)
        Button("Copy Directory Path") { Desktop.copy(project.root.path) }
        Button("View Project Logs") { model.selection = .project(project.id); model.detailTab = .logs }
        Button(model.favourites.contains(project.id) ? "Remove from Favourites" : "Add to Favourites") { model.toggleFavourite(project) }
        Divider()
        Button("Refresh Project Icon") { model.icons.request([project], ddev: model.cli, force: true) }
        Button("Choose Custom Icon…") {
            Task { do { try await model.icons.choose(project) } catch { model.show(error) } }
        }
        Button("Reset to Automatic Icon") {
            Task { do { try await model.icons.reset(project, ddev: model.cli) } catch { model.show(error) } }
        }
    }
    private func operate(_ action: Lifecycle) { Task { await model.perform(action, on: [project]) } }
    private func open(_ url: URL?) {
        if let url { Task { do { try await Desktop.browse(url) } catch { model.show(error) } } }
    }
}

struct WindowTracking: NSViewRepresentable {
    @Binding var isVisible: Bool
    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onVisibility = { visible in isVisible = visible }
        return view
    }
    func updateNSView(_ view: TrackingView, context: Context) { view.onVisibility = { visible in isVisible = visible } }
    final class TrackingView: NSView {
        var onVisibility: ((Bool) -> Void)?
        private var changes: [any NSObjectProtocol] = []
        override func viewDidMoveToWindow() {
            changes.forEach(NotificationCenter.default.removeObserver)
            changes.removeAll()
            guard let window else { return }
            window.setFrameAutosaveName("DockyardWorkspace")
            DispatchQueue.main.async { CompanionController.shared.attachWorkspace(window) }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                changes.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            changes.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onVisibility?(false) }
            })
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                changes.append(NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.report() }
        }
        private func report() {
            let visible = window?.occlusionState.contains(.visible) == true && window?.isMiniaturized == false && !NSApp.isHidden
            if let window, visible || window.isKeyWindow, CompanionController.shared.workspaceWindow !== window {
                // SwiftUI can reopen a closed Window with the same hosting view.
                CompanionController.shared.attachWorkspace(window)
            }
            onVisibility?(visible)
        }
        deinit { changes.forEach(NotificationCenter.default.removeObserver) }
    }
}
