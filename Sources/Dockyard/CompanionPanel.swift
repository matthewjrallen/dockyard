import AppKit
import DockyardCore
import SwiftUI

struct CompanionPanelRoot: View {
    let companion: CompanionController
    let attachedHeight: CGFloat?
    private let initialScrollOffset: CGFloat
    @AppStorage("appearance") private var appearance = AppearanceMode.system
    @AppStorage(DockyardTheme.key) private var theme = DockyardTheme.tidal
    @Environment(\.colorScheme) private var systemScheme

    init(companion: CompanionController, attachedHeight: CGFloat? = nil) {
        self.companion = companion
        self.attachedHeight = attachedHeight
        initialScrollOffset = companion.drawerState.scrollOffset
    }

    var body: some View {
        ThemedScene(theme: theme) {
            CompanionPanel(companion: companion, attachedHeight: attachedHeight, initialScrollOffset: initialScrollOffset)
        }
            .environment(\.colorScheme, appearance == .light ? .light : appearance == .dark ? .dark : systemScheme)
    }
}

private struct CompanionPanel: View {
    let companion: CompanionController
    let attachedHeight: CGFloat?
    let initialScrollOffset: CGFloat
    @Environment(\.dockyardPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealSearch = false
    @State private var scroll = ScrollPosition()
    @State private var restoringScroll = true
    @FocusState private var searchFocused: Bool
    @FocusState private var cardFocus: Project.ID?

    private var model: WorkspaceModel { companion.model }
    private var preferences: CompanionPreferences { companion.preferences }
    private var state: CompanionDrawerState { companion.drawerState }
    private var list: [CompanionProjects.Section: [Project]] {
        CompanionProjects.sections(model.projects, overrides: model.statusOverrides, favourites: model.favourites,
                                   recent: model.recentAccess, preferences: preferences, search: state.search, filter: state.filter)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 17).padding(.vertical, 14)
            Divider()
            toolbar.padding(.horizontal, 16).padding(.vertical, 7)
            Divider()
            filters.padding(.horizontal, 16).padding(.vertical, 9)
            projectList
            if companion.presentsDrawerNotices, let notice = model.notice { feedback(notice) }
            Divider()
            footer.padding(.horizontal, 16).padding(.vertical, 9)
        }
        .frame(width: attachedHeight.map { _ in CompanionDrawer.attachedWidth }, height: attachedHeight)
        .frame(maxWidth: attachedHeight == nil ? .infinity : nil, maxHeight: attachedHeight == nil ? .infinity : nil)
        .background {
            ThemeBackground(palette: palette)
                .clipShape(.rect(cornerRadius: attachedHeight == nil ? 0 : popoverCornerRadius))
        }
        .onChange(of: companion.searchRequest, initial: true) { previous, current in
            if companion.consumePanelSearch() || previous != current {
                revealSearch = true
                searchFocused = true
            }
        }
        .onChange(of: companion.focusRequest, initial: true) { _, _ in focusSearch() }
        .onChange(of: searchFocused) { _, focused in
            if focused { state.keyboardProject = nil }
        }
        .onReceive(companion.drawerKeys) { key in
            if (attachedHeight == nil) == companion.panelDetached { handleKey(key) }
        }
        .onExitCommand { dismissFromKeyboard() }
    }

    private var popoverCornerRadius: CGFloat {
        if #available(macOS 26, *) { return 22 }
        return 10
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppMark(size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Dockyard").font(.headline).foregroundStyle(palette.primaryText)
                Text("\(model.projects.count.formatted()) \(model.projects.count == 1 ? "project" : "projects") · \(model.runningCount.formatted()) running")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            }
            Spacer(minLength: 6)
            icon("Refresh Projects", "arrow.clockwise") { refresh() }.disabled(model.refreshing)
            icon("Open Dockyard", "macwindow") { companion.openWorkspace() }
            if attachedHeight != nil {
                icon("Detach Drawer", "arrow.up.right.square") { companion.detachPanel() }
            }
            icon("Dockyard Settings", "gearshape") { companion.openSettings() }
        }
        .buttonStyle(.borderless)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button("Start All", systemImage: "play.fill") { global(.start) }
                .disabled(!canOperate(.stopped))
            Button("Stop All", systemImage: "stop.fill") { global(.stop) }
                .disabled(!canOperate(.running))
            Button("Back Up All", systemImage: "externaldrive.badge.plus") { openSheet(.backupAll) }
                .disabled(!canOperate(.running) && !canOperate(.stopped))
            Spacer(minLength: 0)
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
    }

    private func canOperate(_ status: ProjectStatus) -> Bool {
        model.dependencies.ready && model.projects.contains { model.status($0) == status && model.busy[$0.id] == nil }
    }

    private var filters: some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.secondaryText).accessibilityHidden(true)
                TextField("Search projects", text: $state.search)
                    .textFieldStyle(.plain).focused($searchFocused)
                if !state.search.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { state.search = ""; searchFocused = true }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 9).frame(height: 31)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(searchFocused ? palette.focus : palette.separator, lineWidth: searchFocused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            HStack {
                if preferences.showFilters || model.projects.count >= 6 || revealSearch || state.filter != .all {
                    filterPicker
                } else {
                    Menu { filterPicker } label: {
                        Label("Filter Projects", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly)
                    }.menuStyle(.borderlessButton).fixedSize().help("Filter Projects")
                }
                Spacer()
                Menu {
                    Picker("Sort Projects", selection: Binding(get: { preferences.sort }, set: { companion.preferences.sort = $0 })) {
                        ForEach(CompanionPreferences.Sort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("Sort Projects", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).fixedSize().help("Sort Projects")
            }
            .controlSize(.small)
        }
    }

    private var filterPicker: some View {
        @Bindable var state = state
        return Picker("Filter Projects", selection: $state.filter) {
            ForEach(CompanionProjects.Filter.allCases) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .help("Filter Projects")
    }

    private var resources: some View {
        @Bindable var state = state
        return DisclosureGroup(isExpanded: $state.resourcesExpanded) {
            VStack(alignment: .leading, spacing: 7) {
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
                        .font(.caption).foregroundStyle(palette.secondaryText)
                        .help(model.resources.problem ?? "")
                }
                Button("Open Docker Dashboard") { openResources() }.buttonStyle(.link)
            }.padding(.top, 5)
        } label: {
            Label("Docker Resources", systemImage: "gauge.with.dots.needle.50percent")
                .font(.callout.weight(.semibold)).foregroundStyle(palette.primaryText)
        }
        .padding(10)
        .background(palette.elevated, in: RoundedRectangle(cornerRadius: 8))
    }

    private func openResources() {
        model.selection = .resources
        companion.openWorkspace()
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

    private var visibleProjects: [Project] {
        CompanionProjects.Section.allCases.filter { !state.collapsedSections.contains($0) }.flatMap { list[$0] ?? [] }
    }

    private func focusSearch() {
        state.keyboardProject = nil
        searchFocused = true
    }

    private func dismissFromKeyboard() {
        if !state.search.isEmpty { state.search = ""; focusSearch() }
        else { companion.dismissCurrentDrawer() }
    }

    private func handleKey(_ key: CompanionDrawerKey) {
        let projects = visibleProjects
        let selected = state.keyboardProject ?? cardFocus
        let index = projects.firstIndex { $0.id == selected }
        switch key {
        case .move(let direction):
            guard !projects.isEmpty else { return }
            let next = (index ?? (direction > 0 ? -1 : 1)) + direction
            if next < 0 { focusSearch(); return }
            let id = projects[min(projects.count - 1, next)].id
            searchFocused = false
            state.keyboardProject = id
            scroll.scrollTo(id: id)
            cardFocus = id
        case .activate:
            if let index { toggleDetails(projects[index]) }
        case .search:
            focusSearch()
        case .dismiss:
            dismissFromKeyboard()
        }
    }

    private func toggleDetails(_ project: Project) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            state.expandedProject = state.expandedProject == project.id ? nil : project.id
        }
        if state.expandedProject != nil { Task { await model.loadCompanionDetails(project) } }
    }

    private var projectList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if preferences.showResources && model.dependencies.engine { resources }
                if !model.dependencies.engine && model.hasLoaded { connectionActions }
                if list.isEmpty {
                    VStack(spacing: 7) {
                        Image(systemName: "shippingbox").font(.title2).foregroundStyle(palette.secondaryText)
                        Text(emptyMessage).font(.callout.weight(.medium))
                    }.frame(maxWidth: .infinity).padding(.top, 25)
                }
                ForEach(CompanionProjects.Section.allCases) { section in
                    if let projects = list[section] {
                        sectionHeader(section, count: projects.count)
                        if !state.collapsedSections.contains(section) {
                            ForEach(projects) { project in
                                CompanionProjectRow(companion: companion, project: project, expanded: state.expandedProject == project.id,
                                                    focus: $cardFocus) { toggleDetails(project) }
                                .id(project.id)
                            }
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .background {
                DrawerScrollRestoration(offset: initialScrollOffset,
                                        isPresented: companion.panelVisible && (attachedHeight == nil) == companion.panelDetached) {
                    restoringScroll = false
                }
                .accessibilityHidden(true)
            }
        }
        .contentMargins(.vertical, 8, for: .scrollContent)
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y) } action: { _, offset in
            if !restoringScroll, companion.panelVisible, (attachedHeight == nil) == companion.panelDetached {
                state.scrollOffset = offset
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func sectionHeader(_ section: CompanionProjects.Section, count: Int) -> some View {
        let collapsed = state.collapsedSections.contains(section)
        return Button {
            if collapsed { state.collapsedSections.remove(section) }
            else { state.collapsedSections.insert(section) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .frame(width: 12).accessibilityHidden(true)
                Text(section.rawValue)
                Spacer()
                Text(count.formatted()).monospacedDigit()
                    .accessibilityLabel("\(count) \(count == 1 ? "project" : "projects")")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 4).frame(minHeight: 25).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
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

    private var footer: some View {
        HStack(spacing: 8) {
            if let checked = model.lastProjectCheck {
                Label("Checked " + checked.formatted(date: .omitted, time: .shortened), systemImage: "clock")
                    .help(checked.formatted(date: .abbreviated, time: .standard))
            } else {
                Label(model.refreshing ? "Checking projects…" : "Waiting for first check", systemImage: "clock")
            }
            Spacer(minLength: 4)
            if !model.busy.isEmpty {
                Button { companion.openActivity() } label: {
                    HStack(spacing: 5) {
                        if reduceMotion { Image(systemName: "ellipsis.circle") }
                        else { ProgressView().controlSize(.small).accessibilityHidden(true) }
                        Text("\(model.busy.count) active").monospacedDigit()
                    }
                }
                .buttonStyle(.borderless)
                .help(model.busy.values.sorted().joined(separator: "\n"))
                .accessibilityLabel("\(model.busy.count) active operations")
            }
            Menu {
                Button("Activity Log") { companion.openActivity() }
                if let completed = model.activity.first {
                    Button("View Latest Operation") { companion.openActivity(completed.id) }
                }
                Button("Docker Dashboard") { openResources() }
                Button("Create New Project…") { openSheet(.newProject) }
                    .disabled(!model.dependencies.ready || model.coordinator.active)
                Button("Search Projects") { revealSearch = true; searchFocused = true }.keyboardShortcut("f")
                Divider()
                Text("Dockyard " + Updates.version + " · " + Updates.shared.channel.rawValue)
                Button("Check for Updates…") { companion.checkForUpdates() }.disabled(!Updates.shared.canCheck)
                Button("Quit Dockyard") { companion.quit() }
            } label: {
                Label("More Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More Actions")
        }
        .font(.caption)
        .foregroundStyle(palette.secondaryText)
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
    let focus: FocusState<Project.ID?>.Binding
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
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                projectButton
                if busy && !reduceMotion {
                    ProgressView().controlSize(.small).accessibilityLabel("Operation in progress")
                } else if status == .stopped && !busy {
                    icon("Start " + project.name, "play.fill") { lifecycle(.start) }.disabled(!enabled)
                }
                Menu { overflow } label: {
                    Image(systemName: "ellipsis").frame(width: 22, height: 24).accessibilityLabel("Actions for " + project.name)
                }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if expanded {
                if let url = project.primaryURL {
                    Text(url.absoluteString)
                        .font(.caption).foregroundStyle(palette.secondaryText)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(url.absoluteString)
                }
                HStack(spacing: 7) {
                    ForEach(CompanionPreferences.Action.allCases.filter { preferences.actions.contains($0) }) { action in
                        if status == .running || action == .editor || (status == .stopped && [.website, .database, .backup].contains(action)) {
                            quickAction(action)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.borderless)
            }
        }
        .controlSize(.regular).padding(.horizontal, 10).padding(.vertical, preferences.compact ? 5 : 8)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(keyboardFocused ? palette.focus : expanded ? palette.selectionBorder : palette.separator,
                              lineWidth: keyboardFocused ? 2 : 1)
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
    }

    private var projectButton: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                if preferences.showIcons {
                    ProjectMark(image: model.icons.images[project.id], size: preferences.compact ? 28 : 36)
                }
                projectTitle
                Spacer(minLength: 2)
                StatusChip(status: model.dependencies.engine ? status : .unavailable)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption2).foregroundStyle(palette.secondaryText).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused(focus, equals: project.id)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .help(project.name + (expanded ? " · Hide actions" : " · Show actions"))
    }

    private var projectTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(project.name)
                    .font(.callout.weight(.semibold)).foregroundStyle(palette.primaryText)
                    .lineLimit(1).truncationMode(.middle)
                if preferences.showFavourites && favourite {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(palette.accent)
                        .accessibilityLabel("Favourite")
                }
            }
            if !metadata.isEmpty {
                Text(metadata).font(.caption).foregroundStyle(palette.secondaryText).lineLimit(1)
            }
        }
    }

    private var keyboardFocused: Bool {
        focus.wrappedValue == project.id || companion.drawerState.keyboardProject == project.id
    }

    private var cardBackground: Color {
        if expanded { return palette.native ? palette.accent.opacity(0.12) : palette.selected }
        if hovering { return palette.native ? Color.primary.opacity(0.06) : palette.hover }
        return palette.elevated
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
            Button(model.externalApplications.databaseLabel) { Task { await openDatabase() } }.disabled(!enabled)
            Button("Database Connection Details…") { Task { await openDatabase(manual: true) } }.disabled(!enabled)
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
            Button("Start and " + model.externalApplications.editorLabel) {
                Task { await model.perform(.start, on: [project], afterStart: { await model.openInEditor($0) }) }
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
        Button(model.externalApplications.editorLabel) { Task { await model.openInEditor(project) } }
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
        case .editor:
            applicationIcon(model.externalApplications.editorLabel, "chevron.left.forwardslash.chevron.right",
                            image: model.externalApplications.editor?.icon) { Task { await model.openInEditor(project) } }
        case .stop: icon(action.rawValue, "stop.fill") { lifecycle(.stop) }.disabled(!enabled)
        case .restart: icon(action.rawValue, "arrow.clockwise") { lifecycle(.restart) }.disabled(!enabled)
        case .backup: icon(action.rawValue, "externaldrive.badge.plus") { backup() }.disabled(!enabled)
        case .database:
            applicationIcon(model.externalApplications.databaseLabel, "cylinder", image: model.externalApplications.databaseIcon) {
                Task { await openDatabase() }
            }.disabled(!enabled)
        }
    }

    private func openDatabase(manual: Bool = false) async {
        if status == .stopped { companion.dismissPanel(); NSApp.activate() }
        await model.openDatabase(project, manual: manual)
    }

    private func applicationIcon(_ title: String, _ symbol: String, image: NSImage?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ExternalActionLabel(title: title, symbol: symbol, icon: image)
                .labelStyle(.iconOnly).frame(width: 25, height: 25).contentShape(Rectangle())
        }.help(title).accessibilityLabel(title)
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
        Image(systemName: symbol).frame(width: 25, height: 25).contentShape(Rectangle()).accessibilityHidden(true)
    }.help(title).accessibilityLabel(title)
}
