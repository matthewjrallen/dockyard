import AppKit
import DockyardCore
import SwiftUI

struct CompanionPanelRoot: View {
    let companion: CompanionController
    @AppStorage("appearance") private var appearance = AppearanceMode.system
    @AppStorage(DockyardTheme.key) private var theme = DockyardTheme.tidal
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        ThemedScene(theme: theme) { CompanionPanel(companion: companion) }
            .environment(\.colorScheme, appearance == .light ? .light : appearance == .dark ? .dark : systemScheme)
    }
}

private struct CompanionPanel: View {
    let companion: CompanionController
    @Environment(\.dockyardPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var filter = CompanionProjects.Filter.all
    @State private var expanded: String?
    @State private var revealSearch = false
    @FocusState private var searchFocused: Bool

    private var model: WorkspaceModel { companion.model }
    private var preferences: CompanionPreferences { companion.preferences }
    private var list: [CompanionProjects.Section: [Project]] {
        CompanionProjects.sections(model.projects, overrides: model.statusOverrides, favourites: model.favourites,
                                   recent: model.recentAccess, preferences: preferences, search: search, filter: filter)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if preferences.showResources && model.dependencies.engine { resources.padding([.horizontal, .top], 10) }
            if !model.dependencies.engine && model.hasLoaded { connectionActions.padding([.horizontal, .top], 10) }
            if preferences.showFilters || model.projects.count >= 6 || revealSearch { filters.padding([.horizontal, .top], 10) }
            projectList
            if let notice = model.notice { feedback(notice) }
            activity
            Divider()
            footer.padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 392, height: 450)
        .background { ThemeBackground(palette: palette) }
        .onChange(of: companion.searchRequest, initial: true) { previous, current in
            if companion.consumePanelSearch() || previous != current {
                revealSearch = true
                Task { @MainActor in await Task.yield(); searchFocused = true }
            }
        }
        .onExitCommand { companion.dismissPanel() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppMark(size: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Dockyard").font(.headline)
                Text("v" + Updates.version + " · " + Updates.shared.channel.rawValue)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if model.hasLoaded {
                Label(model.dependencies.engine ? "Docker available" : "Docker unavailable",
                      systemImage: model.dependencies.engine ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(model.dependencies.engine ? DockyardPalette.running : DockyardPalette.warning)
                    .help(model.dependencies.reason.isEmpty ? model.dependencies.context : Redactor.clean(model.dependencies.reason))
                    .font(.caption.weight(.medium))
            } else {
                Text("Checking Docker…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var filters: some View {
        HStack(spacing: 7) {
            TextField("Search projects", text: $search)
                .textFieldStyle(.roundedBorder).focused($searchFocused)
            Picker("Filter Projects", selection: $filter) {
                ForEach(CompanionProjects.Filter.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
        }
    }

    private var resources: some View {
        Button {
            model.selection = .resources
            companion.openWorkspace()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Docker Resources", systemImage: "gauge.with.dots.needle.50percent")
                        .font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
                    Spacer()
                    Text("\(model.runningCount.formatted()) running")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                if let sample = model.resources.snapshot {
                    HStack(spacing: 12) {
                        if preferences.showCPU {
                            metric("DDEV CPU", value: CompanionMetrics.cpu(sample.ddevCPU),
                                   used: sample.ddevCPU, allocation: Double(sample.cpuCount) * 100)
                                .help("Aggregate container CPU usage across cores may exceed 100%.")
                        }
                        if preferences.showMemory {
                            metric("DDEV memory", value: CompanionMetrics.memory(sample.ddevMemory) + " / " + CompanionMetrics.memory(sample.memoryAllocation),
                                   used: sample.ddevMemory, allocation: sample.memoryAllocation)
                        }
                    }
                } else if preferences.showCPU || preferences.showMemory {
                    Text(model.resources.problem == nil ? "Reading resource usage…" : "Resource usage unavailable")
                        .font(.caption).foregroundStyle(.secondary)
                        .help(model.resources.problem ?? "")
                }
            }
            .padding(9)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    private func metric(_ title: String, value: String, used: Double, allocation: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack { Text(title); Spacer(minLength: 4); Text(value).monospacedDigit() }
                VStack(alignment: .leading, spacing: 2) { Text(title); Text(value).monospacedDigit() }
            }.font(.caption2).foregroundStyle(.secondary)
            if allocation > 0 {
                ProgressView(value: min(max(used, 0), allocation), total: allocation)
                    .controlSize(.mini).tint(palette.accent).accessibilityHidden(true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private var connectionActions: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(model.dependencies.provider?.name ?? "Configured local Docker engine")
                .font(.caption.weight(.semibold))
            if let provider = model.dependencies.provider, provider.application == nil {
                Text(provider.help).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button("Refresh Docker Status") { refresh() }.disabled(model.refreshing)
                if let provider = model.dependencies.provider, let application = provider.application {
                    Button("Open " + provider.name) {
                        Task {
                            do { _ = try await NSWorkspace.shared.openApplication(at: application, configuration: .init()) }
                            catch { model.show(error) }
                        }
                    }
                }
                Button("Diagnostics") { companion.openDiagnostics() }
            }.controlSize(.small)
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8))
    }

    private var projectList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if list.isEmpty {
                    VStack(spacing: 5) {
                        Image(systemName: model.dependencies.engine ? "shippingbox" : "shippingbox.and.arrow.backward")
                            .font(.title3).foregroundStyle(palette.accent)
                        Text(emptyMessage).font(.callout.weight(.medium))
                    }.frame(maxWidth: .infinity).padding(.top, 32)
                }
                ForEach(CompanionProjects.Section.allCases) { section in
                    if let projects = list[section] {
                        HStack(spacing: 5) {
                            Text(section.rawValue).font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
                            Text(projects.count.formatted()).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(.leading, 4).padding(.top, 5)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(projects) { project in
                            CompanionProjectRow(companion: companion, project: project, expanded: expanded == project.id) {
                                expanded = expanded == project.id ? nil : project.id
                                if expanded != nil { Task { await model.loadCompanionDetails(project) } }
                            }
                        }
                    }
                }
            }.padding(.horizontal, 10).padding(.vertical, 6)
        }.frame(maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if !model.hasLoaded { return "Looking for DDEV projects…" }
        if !model.projects.isEmpty { return "No projects match the current view" }
        return model.dependencies.ready ? "No DDEV projects" : "Projects are unavailable"
    }

    private func feedback(_ notice: Notice) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: notice.file == nil ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(notice.file == nil ? DockyardPalette.warning : DockyardPalette.success)
                Text(notice.title).fontWeight(.medium).lineLimit(1).help(notice.title)
                Spacer()
                if let file = notice.file {
                    Button("Reveal in Finder") { Desktop.reveal(file) }
                } else if let id = notice.activityID {
                    Button("View Activity") { model.notice = nil; companion.openActivity(id) }
                }
                icon("Dismiss Message", "xmark") { model.notice = nil }
            }
            if !notice.detail.isEmpty {
                Text(notice.detail).foregroundStyle(.secondary).lineLimit(2).help(notice.detail)
            }
        }.font(.caption).controlSize(.small).padding(8)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8)).padding([.horizontal, .bottom], 10)
    }

    @ViewBuilder private var activity: some View {
        if !model.busy.isEmpty || model.activity.first.map({ Date.now.timeIntervalSince($0.date.addingTimeInterval($0.duration)) < 300 }) == true {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(model.busy.keys.sorted().prefix(2)), id: \.self) { id in
                    let name = model.projects.first(where: { $0.id == id })?.name ?? URL(fileURLWithPath: id).lastPathComponent
                    HStack(spacing: 7) {
                        if reduceMotion { Image(systemName: "ellipsis.circle").foregroundStyle(palette.accent) }
                        else { ProgressView().controlSize(.small).accessibilityLabel("In progress") }
                        Text(model.busy[id] ?? "").fontWeight(.medium).lineLimit(1)
                        Text(name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }.accessibilityElement(children: .combine)
                }
                if model.busy.count > 2 { Text("+\(model.busy.count - 2) more").foregroundStyle(.secondary) }
                if model.busy.isEmpty, let completed = model.activity.first {
                    Button {
                        companion.openActivity(completed.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: completed.status == .succeeded ? "checkmark.circle" : "exclamationmark.circle")
                            Text(completed.operation + " · " + completed.project).lineLimit(1)
                            Spacer()
                            Text(completed.status.rawValue).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).help("Open activity")
                }
            }.font(.caption).padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Button("Open Dockyard") { companion.openWorkspace() }.buttonStyle(.borderedProminent)
            icon("Open Settings", "gearshape") { companion.openSettings() }
            icon("Activity Log", "clock.arrow.circlepath") { companion.openActivity() }
            Spacer(minLength: 2)
            Menu {
                Button("Start All Projects…") { global(.start) }
                    .disabled(!model.dependencies.ready || !model.projects.contains { model.status($0) == .stopped })
                Button("Stop All Running Projects") { global(.stop) }
                    .disabled(!model.dependencies.ready || model.runningCount == 0)
                Button("Back Up All Projects…") { openSheet(.backupAll) }
                    .disabled(!model.dependencies.ready || model.projects.isEmpty)
                Divider()
                Button("Refresh Projects") { refresh() }.disabled(model.refreshing)
                Button("Create New Project…") { openSheet(.newProject) }
                    .disabled(!model.dependencies.ready || model.coordinator.active)
                Button("Search Projects") { revealSearch = true; searchFocused = true }
                Divider()
                Button("Check for Updates…") { companion.checkForUpdates() }.disabled(!Updates.shared.canCheck)
            } label: { Label("Actions", systemImage: "ellipsis.circle") }
                .fixedSize()
            icon("Quit Dockyard", "power") { companion.quit() }
        }.controlSize(.small)
    }

    private func openSheet(_ sheet: WorkflowSheet) { companion.openWorkspace(); model.sheet = sheet }
    private func refresh() { Task { await model.refresh(redetect: true, report: true) } }
    private func global(_ action: Lifecycle) {
        companion.dismissPanel()
        NSApp.activate()
        model.globalLifecycle(action)
    }
}

private struct CompanionProjectRow: View {
    let companion: CompanionController
    let project: Project
    let expanded: Bool
    let select: () -> Void
    @Environment(\.dockyardPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var model: WorkspaceModel { companion.model }
    private var preferences: CompanionPreferences { companion.preferences }
    private var status: ProjectStatus { model.status(project) }
    private var busy: Bool { model.busy[project.id] != nil || model.openingWebsites.contains(project.id) }
    private var enabled: Bool { !busy && model.dependencies.ready }
    private var favourite: Bool { model.favourites.contains(project.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button(action: select) {
                    HStack(spacing: 7) {
                        if preferences.showIcons { ProjectMark(image: model.icons.images[project.id], size: preferences.compact ? 22 : 28) }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(project.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                if preferences.showFavourites && favourite {
                                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(palette.accent)
                                        .accessibilityLabel("Favourite")
                                }
                            }
                            if !metadata.isEmpty { Text(metadata).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 2)
                        StatusChip(status: model.dependencies.engine ? status : .unavailable)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .help(project.name + (expanded ? " · Hide actions" : " · Show actions"))
                    .accessibilityHint(expanded ? "Hide project actions" : "Show project actions")
                    .accessibilityAction { select() }
                if busy && !reduceMotion {
                    ProgressView().controlSize(.small).accessibilityLabel("Operation in progress")
                } else if status == .stopped && !busy {
                    icon("Start " + project.name, "play.fill") { lifecycle(.start) }.disabled(!enabled)
                }
                Menu { overflow } label: { Image(systemName: "ellipsis").accessibilityLabel("Actions for " + project.name) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if expanded && status == .running {
                HStack(spacing: 6) {
                    ForEach(CompanionPreferences.Action.allCases.filter { preferences.actions.contains($0) }) { action in
                        quickAction(action)
                    }
                    Spacer(minLength: 0)
                }.padding(.leading, preferences.showIcons ? (preferences.compact ? 28 : 34) : 0)
            }
        }
        .controlSize(.small).padding(.horizontal, 7).padding(.vertical, preferences.compact ? 3 : 5)
        .background(expanded ? palette.selected : hovering ? palette.hover : palette.elevated, in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
    }

    private var metadata: String {
        var pieces: [String] = []
        if preferences.showType && !project.type.isEmpty { pieces.append(project.type) }
        if preferences.showPHP && !project.php.isEmpty { pieces.append("PHP " + project.php) }
        if preferences.showProjectUsage, model.dependencies.engine, status == .running, let snapshot = model.resources.snapshot {
            let containers = snapshot.containers.filter { $0.group == project.name }
            if !containers.isEmpty {
                pieces.append(CompanionMetrics.cpu(containers.reduce(0) { $0 + $1.cpu }))
                pieces.append(CompanionMetrics.memory(containers.reduce(0) { $0 + $1.memory }))
            }
        }
        return pieces.joined(separator: " · ")
    }

    @ViewBuilder private var overflow: some View {
        if status == .running {
            Button("Open Website") { website() }.disabled(!enabled)
            Button("Open Database") { Task { await model.openDatabase(project) } }.disabled(!enabled)
            Button("Stop Project") { lifecycle(.stop) }.disabled(!enabled)
            Button("Restart Project…") { lifecycle(.restart) }.disabled(!enabled)
            if model.wordpressProjects.contains(project.id), let base = project.primaryURL {
                Button("Open WordPress Admin") { browse(Desktop.wordpressAdmin(base, project: project)) }.disabled(!enabled)
            }
            if let mailpit = project.mailpit { Button("Open Mailpit") { browse(mailpit) }.disabled(!enabled) }
            if let url = project.primaryURL { Button("Copy Website URL") { Desktop.copy(url.absoluteString) } }
            Button("Toggle Xdebug") { Task { _ = await model.changeXdebug(nil, project: project) } }.disabled(!enabled)
        }
        if status == .stopped {
            Button("Start Project") { lifecycle(.start) }.disabled(!enabled)
            Button("Start and Open Website") { website() }.disabled(!enabled)
            Button("Start and Open VS Code") {
                Task { await model.perform(.start, on: [project], afterStart: { await model.openInVSCode($0) }) }
            }.disabled(!enabled)
        }
        if [.running, .stopped].contains(status) {
            Divider()
            Button(status == .stopped ? "Quick Backup (Temporarily Start)…" : "Quick Backup") { backup() }.disabled(!enabled)
            Button("Export Database As…") {
                companion.openProject(id: project.id, tab: .database)
                model.sheet = .export(project)
            }.disabled(!enabled)
        }
        Divider()
        Button("Open in VS Code") { Task { await model.openInVSCode(project) } }
        Button("Reveal in Finder") { Desktop.reveal(project.root) }
        Button("Open Integrated Terminal") { companion.openTerminal(project) }
        Button("View Logs") { companion.openProject(id: project.id, tab: .logs) }
        Button("Open Project in Dockyard") { companion.openProject(id: project.id) }
        Divider()
        Button(favourite ? "Remove from Favourites" : "Add to Favourites") { model.toggleFavourite(project) }
        if preferences.runDuration != nil && status == .running {
            Button("Keep Running This Session") { companion.monitor.keepRunning(project.id) }
        }
        if preferences.excludedProjects.contains(project.id) {
            Button("Remove Shutdown Exclusion") { companion.preferences.excludedProjects.remove(project.id) }
        } else if preferences.runDuration != nil {
            Button("Exclude from Time-Based Shutdown") { companion.preferences.excludedProjects.insert(project.id) }
        }
    }

    @ViewBuilder private func quickAction(_ action: CompanionPreferences.Action) -> some View {
        switch action {
        case .website: icon(action.rawValue, "safari") { website() }.disabled(!enabled)
        case .editor: icon(action.rawValue, "chevron.left.forwardslash.chevron.right") { Task { await model.openInVSCode(project) } }
        case .stop: icon(action.rawValue, "stop.fill") { lifecycle(.stop) }.disabled(!enabled)
        case .restart: icon(action.rawValue, "arrow.clockwise") { lifecycle(.restart) }.disabled(!enabled)
        case .backup: icon(action.rawValue, "externaldrive.badge.plus") { backup() }.disabled(!enabled)
        case .database: icon(action.rawValue, "cylinder") { Task { await model.openDatabase(project) } }.disabled(!enabled)
        }
    }

    private func website() { Task { await model.openWebsite(project, useDefaultBrowser: false, confirmStartup: false) } }

    private func browse(_ url: URL) {
        model.markAccessed(project.id)
        Task { do { try await Desktop.browse(url) } catch { model.show(error) } }
    }

    private func lifecycle(_ action: Lifecycle) {
        if action == .restart || (action == .stop && !model.terminalWarning(project).isEmpty) {
            companion.dismissPanel()
            NSApp.activate()
        }
        if action == .stop, !model.terminalWarning(project).isEmpty,
           !model.confirmEnvironment("Stop \(project.name)?", detail: model.terminalWarning(project), button: "Stop Project") { return }
        model.markAccessed(project.id)
        Task { await model.perform(action, on: [project]) }
    }

    private func backup() {
        if status == .stopped {
            companion.dismissPanel()
            NSApp.activate()
            guard model.confirmEnvironment("Back up \(project.name)?",
                detail: "Dockyard will temporarily start this project and return it to its stopped state after exporting.",
                button: "Back Up") else { return }
        }
        model.markAccessed(project.id)
        Task { await model.backUp([project], temporarilyStart: status == .stopped) }
    }
}

private func icon(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol).frame(minWidth: 14).accessibilityLabel(title)
    }.help(title).accessibilityLabel(title)
}
