import Charts
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

struct ResourcesView: View {
    @Environment(\.dockyardPalette) private var palette
    let model: WorkspaceModel
    private var snapshot: DockerSnapshot? { model.dependencies.engine ? model.resources.snapshot : nil }
    private var problem: String? {
        model.hasLoaded && !model.dependencies.engine ? "The configured Docker engine is unavailable." : model.resources.problem
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeading(title: "Docker Resources", subtitle: snapshot.map { "Docker \($0.version)  ·  \($0.context)" } ?? "Local Docker engine")
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
                if let snapshot {
                    HStack(spacing: 11) {
                        MetricCard(label: "Running containers", value: snapshot.running.formatted(), icon: "play.circle", color: .green)
                        MetricCard(label: "Stopped containers", value: snapshot.stopped.formatted(), icon: "stop.circle", color: .secondary)
                        MetricCard(label: "Allocated CPU cores", value: snapshot.cpuCount.formatted(), icon: "cpu", color: palette.accent)
                        MetricCard(label: "Allocated memory", value: bytes(snapshot.memoryAllocation), icon: "memorychip", color: palette.accent)
                    }
                    HStack(spacing: 12) {
                        chart(title: "DDEV CPU usage", value: snapshot.ddevCPU.formatted(.number.precision(.fractionLength(1))) + "%",
                              metric: \.cpu, units: "CPU %", note: "May exceed 100% across CPU cores.")
                        chart(title: "DDEV memory usage", value: bytes(snapshot.ddevMemory),
                              metric: \.memory, units: "MiB", note: "Actual usage reported by Docker.")
                    }
                    let groups = Dictionary(grouping: snapshot.containers, by: \.group)
                    if groups.isEmpty {
                        ContentUnavailableView("No running DDEV containers", systemImage: "shippingbox")
                    } else {
                        ForEach(groups.keys.sorted(), id: \.self) { group in
                            let rows = groups[group] ?? []
                            DisclosureGroup {
                                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                                    GridRow { Text("Container"); Text("CPU"); Text("Memory"); Text("Network I/O"); Text("Disk I/O") }
                                        .foregroundStyle(.secondary).font(.caption.weight(.semibold))
                                    ForEach(rows) { item in
                                        GridRow {
                                            Text(item.name).lineLimit(1)
                                            Text(item.cpu.formatted(.number.precision(.fractionLength(1))) + "%").monospacedDigit()
                                            Text(bytes(item.memory)).monospacedDigit()
                                            Text(item.network).monospacedDigit()
                                            Text(item.disk).monospacedDigit()
                                        }
                                    }
                                }.padding(.top, 12)
                            } label: {
                                LabeledContent(group, value: "\(rows.count) containers  ·  " + bytes(rows.reduce(0) { $0 + $1.memory }))
                            }.padding(12).background(palette.elevated, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                } else if problem == nil {
                    ProgressView("Checking Docker engine…")
                }
            }.padding(22)
        }
    }

    private func bytes(_ value: Double) -> String { CompanionMetrics.memory(value) }

    private func chart(title: String, value: String, metric: KeyPath<SharedDockerResources.Sample, Double>, units: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(palette.accent)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Chart(model.resources.history) { sample in
                AreaMark(x: .value("Time", sample.date), y: .value(units, sample[keyPath: metric]))
                    .foregroundStyle(.linearGradient(colors: [palette.accent.opacity(0.32), palette.accent.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Time", sample.date), y: .value(units, sample[keyPath: metric])).foregroundStyle(palette.accent)
            }.frame(height: 112).accessibilityLabel(title)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

struct ActivityView: View {
    @Environment(\.dockyardPalette) private var palette
    let model: WorkspaceModel
    @State private var project = ""
    @State private var status: ActivityEntry.Status?
    @State private var clear = false
    @State private var expanded = Set<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PageHeading(title: "Activity Log", subtitle: "Operations run from Dockyard")
            HStack {
                Picker("Project", selection: $project) {
                    Text("All projects").tag("")
                    ForEach(Set(model.activity.map(\.project)).sorted(), id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 220)
                Picker("Status", selection: $status) {
                    Text("All statuses").tag(Optional<ActivityEntry.Status>.none)
                    ForEach(ActivityEntry.Status.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.frame(maxWidth: 190)
                Spacer()
                Button("Clear Log…") { clear = true }.disabled(model.activity.isEmpty)
            }
            if entries.isEmpty {
                ContentUnavailableView("No activity", systemImage: "clock.arrow.circlepath", description: Text("Dockyard will display matching operations here."))
            } else {
                ScrollViewReader { proxy in
                    List(entries) { item in
                        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(item.id) }, set: { open in
                            if open { expanded.insert(item.id) } else { expanded.remove(item.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                if !item.output.isEmpty {
                                    Text(item.output).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                }
                                HStack {
                                    Button("Copy Output") { Desktop.copy(item.output) }.disabled(item.output.isEmpty)
                                    Button("Copy Command") { Desktop.copy(item.command) }.disabled(item.command.isEmpty)
                                }
                            }.padding(8)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.operation).fontWeight(.medium)
                                    Text(item.project).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                                Text(item.duration, format: .number.precision(.fractionLength(1))) + Text(" s")
                                Text(item.status.rawValue).foregroundStyle(item.status == .failed ? .red : .secondary)
                            }.padding(5)
                        }
                        .id(item.id)
                    }.clipShape(RoundedRectangle(cornerRadius: 9))
                    .onChange(of: model.focusedActivity, initial: true) { _, id in
                        if let id {
                            project = ""
                            status = nil
                            expanded.insert(id)
                            DispatchQueue.main.async { proxy.scrollTo(id) }
                        }
                    }
                }
            }
        }.padding(22)
        .task { model.activity = await model.log.entries() }
        .alert("Clear the activity log?", isPresented: $clear) {
            Button("Clear", role: .destructive) {
                Task {
                    do { try await model.log.clear(); model.activity = await model.log.entries(); project = "" }
                    catch { model.show(error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var entries: [ActivityEntry] {
        model.activity.filter { (project.isEmpty || $0.project == project) && (status == nil || $0.status == status) }
    }
}

struct SettingsView: View {
    let model: WorkspaceModel
    @Bindable var updates: Updates
    @Environment(\.dockyardPalette) private var palette
    @State private var selection: SectionPage?
    let companion = CompanionController.shared

    init(model: WorkspaceModel, updates: Updates, destination: CompanionController.SettingsDestination?) {
        self.model = model
        self.updates = updates
        _selection = State(initialValue: SectionPage(destination))
    }

    private enum SectionPage: String, CaseIterable, Identifiable {
        case general = "General", appearance = "Appearance", integrations = "Integrations", externalApplications = "External Applications"
        case creation = "Project Creation"
        case environment = "Environment", database = "Database", terminal = "Terminal", resources = "Resources"
        case menuBar = "Menu Bar", updates = "Updates", about = "About"

        init(_ destination: CompanionController.SettingsDestination?) {
            switch destination {
            case .menuBar: self = .menuBar
            case .integrations: self = .integrations
            case .externalApplications: self = .externalApplications
            case nil: self = .general
            }
        }

        var id: Self { self }
        var icon: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .integrations: "puzzlepiece.extension"
            case .externalApplications: "app.badge"
            case .creation: "folder.badge.plus"
            case .environment: "slider.horizontal.3"
            case .database: "cylinder"
            case .terminal: "terminal"
            case .resources: "gauge.with.dots.needle.50percent"
            case .menuBar: "menubar.rectangle"
            case .updates: "arrow.down.circle"
            case .about: "info.circle"
            }
        }
    }
    @AppStorage("sortProjects") private var sorting = ProjectSort.name
    @AppStorage("projectRefresh") private var projectRefresh = 20
    @AppStorage("rememberSelection") private var remember = true
    @AppStorage("showStopped") private var showStopped = true
    @AppStorage("confirmStopAll") private var confirmStop = true
    @AppStorage("ddevExecutable") private var ddev = ""
    @AppStorage("dockerExecutable") private var docker = ""
    @AppStorage("browser") private var browser = ""
    @AppStorage("terminal") private var terminal = ""
    @AppStorage("backupDirectory") private var backupDirectory = ""
    @AppStorage("exportFormat") private var exportFormat = SQLFormat.gzip
    @AppStorage("backupDatabase") private var backupDatabase = "db"
    @AppStorage("filenameTemplate") private var filename = "{project}-{timestamp}"
    @AppStorage("backupBeforeImport") private var backup = true
    @AppStorage("replaceMode") private var replaceMode = ReplaceMode.export
    @AppStorage("excludeGUID") private var guid = true
    @AppStorage("resourceRefresh") private var resourceRefresh = 5
    @AppStorage("pauseHiddenResources") private var pause = true
    @AppStorage("resourceHistory") private var history = 120

    var body: some View {
        HStack(spacing: 0) {
            List(SectionPage.allCases, selection: palette.native ? $selection : nil) { page in
                ThemedNavigationRow(selected: selection == page, select: { selection = page }) {
                    Label {
                        Text(page.rawValue).foregroundStyle(palette.primaryText)
                    } icon: {
                        Image(systemName: page.icon).foregroundStyle(palette.accent).frame(width: 18)
                    }
                }
                .tag(page)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(palette.native ? .automatic : .hidden)
            .padding(.top, 10)
            .frame(width: 202)
            .background { if !palette.native { palette.sidebar } }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text((selection ?? .general).rawValue)
                    .font(.title2.weight(.semibold))
                    .padding(.horizontal, 23).padding(.top, 15).padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                settingsContent
                    .scrollContentBackground(palette.native ? .automatic : .hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background { ThemeBackground(palette: palette).ignoresSafeArea() }
        .frame(minWidth: 650, idealWidth: 750, minHeight: 455, idealHeight: 490)
        .onChange(of: companion.settingsRequest) { _, _ in selection = SectionPage(companion.settingsDestination) }
        .onChange(of: projectRefresh) { _, _ in companion.monitor.reschedule() }
        .onChange(of: resourceRefresh) { _, _ in companion.monitor.reschedule() }
        .onChange(of: pause) { _, _ in companion.monitor.reschedule() }
    }

    @ViewBuilder private var settingsContent: some View {
        switch selection ?? .general {
        case .general: general
        case .appearance: AppearanceSettings()
        case .integrations: integrations
        case .externalApplications: ExternalApplicationsSettings(applications: model.externalApplications)
        case .creation: CreationSettings()
        case .environment: EnvironmentSettings()
        case .database: database
        case .terminal: TerminalSettings()
        case .resources: resources
        case .menuBar: CompanionSettings(companion: companion)
        case .updates: updateSettings
        case .about: about
        }
    }

    private var general: some View {
        @Bindable var companion = companion
        return Form {
            Section {
                Picker("Project sorting", selection: $sorting) { ForEach(ProjectSort.allCases) { Text($0.rawValue).tag($0) } }
                Stepper("Refresh projects every \(projectRefresh) seconds", value: $projectRefresh, in: 5...120, step: 5)
                Toggle("Remember last selected project", isOn: $remember)
                Toggle("Show stopped projects", isOn: $showStopped)
                Toggle("Confirm before stopping all projects", isOn: $confirmStop)
            }
            Section {
                Toggle("Hide Dock icon when no windows are open", isOn: $companion.hidesDockWithoutWindows)
                    .disabled(companion.preferences.visibility != .both)
                Text("Dockyard continues running in the menu bar. This setting applies in Dock and Menu Bar mode.")
                    .foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var integrations: some View {
        Form {
            Section("Command-line tools") {
                location("DDEV executable", path: $ddev, fallback: model.dependencies.ddev?.path ?? "Not detected", app: false)
                location("Docker executable", path: $docker, fallback: model.dependencies.docker?.path ?? "Not detected", app: false)
                LabeledContent("Docker engine", value: model.dependencies.engine ? model.dependencies.context + " · Available" : "Unavailable")
                if !model.dependencies.reason.isEmpty { Text(model.dependencies.reason).foregroundStyle(.secondary) }
                Button("Detect Dependencies") { Task { await model.refresh(redetect: true, report: true) } }.disabled(model.refreshing)
            }
            Section("Applications") {
                location("Browser", path: $browser, fallback: "System default", app: true)
                location("Terminal", path: $terminal, fallback: "Terminal", app: true)
            }
        }.formStyle(.grouped)
    }

    private func location(_ label: String, path: Binding<String>, fallback: String, app: Bool) -> some View {
        LabeledContent(label) {
            Text(path.wrappedValue.isEmpty ? fallback : path.wrappedValue).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Button("Choose…") {
                Task {
                    if app {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.applicationBundle]
                        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
                        if await panel.begin() == .OK, let url = panel.url { path.wrappedValue = url.path }
                    } else if let url = await Desktop.chooseFile() {
                        path.wrappedValue = url.path
                        await model.refresh(redetect: true)
                    }
                }
            }
            if !path.wrappedValue.isEmpty {
                Button("Reset") {
                    path.wrappedValue = ""
                    if !app { Task { await model.refresh(redetect: true) } }
                }
            }
        }
    }

    private var database: some View {
        Form {
            Section("Backups and transfers") {
                LabeledContent("Backup directory") {
                    Text(backupDirectory.isEmpty ? "backups within each project" : backupDirectory).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { Task { if let url = await Desktop.pickDirectory() { backupDirectory = url.path } } }
                    if !backupDirectory.isEmpty { Button("Reset") { backupDirectory = "" } }
                }
                Picker("Export format", selection: $exportFormat) { ForEach(SQLFormat.allCases) { Text($0.title).tag($0) } }
                TextField("Default backup database", text: $backupDatabase)
                TextField("Filename template", text: $filename)
                Text("Available fields: {project}, {database}, {timestamp}").font(.caption).foregroundStyle(.secondary)
                Toggle("Create a backup before importing", isOn: $backup)
            }
            Section("WordPress") {
                Picker("Default replacement mode", selection: $replaceMode) {
                    ForEach(ReplaceMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Exclude GUID columns by default", isOn: $guid)
                Text("Processing an existing SQL export is unavailable.").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var resources: some View {
        Form {
            Section {
                Stepper("Refresh every \(resourceRefresh) seconds", value: $resourceRefresh, in: 2...60)
                Stepper("Keep \(history) seconds of history", value: $history, in: 30...900, step: 30)
                Toggle("Pause monitoring when the window is hidden", isOn: $pause)
            }
        }.formStyle(.grouped)
    }

    private var updateSettings: some View {
        Form {
            ThemedFormSection("Release channel") {
                LabeledContent("Installed version", value: Updates.version)
                LabeledContent("Build", value: Updates.build)
                if Updates.packagedAsPrerelease { LabeledContent("Distribution", value: "Originally published as a pre-release") }
                Picker("Update Channel", selection: $updates.channel) {
                    ForEach(UpdateChannel.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(updates.isRelaunchingForUpdate)
                if updates.channel == .prerelease {
                    Text("Receive new features and improvements before they are released to everyone. Pre-release versions may contain bugs or unfinished functionality.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Receive approved stable releases. If your installed build is newer, you’ll receive the next eligible stable release.")
                        .foregroundStyle(.secondary)
                }
            }
            ThemedFormSection("Update checks") {
                LabeledContent("Last check", value: updates.lastCheck?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                Toggle("Automatically check for updates", isOn: $updates.automaticallyChecks).disabled(!updates.available)
                Toggle("Automatically download and install updates", isOn: $updates.automaticallyInstalls)
                    .disabled(!updates.available || !updates.automaticallyChecks || !updates.allowsAutomaticUpdates)
                Text(updates.status).foregroundStyle(.secondary)
                Button("Check for Updates…") { updates.check() }.disabled(!updates.canCheck)
                if let repository = Updates.repository { Link("GitHub Releases", destination: repository.appending(path: "releases")) }
            }
        }.formStyle(.grouped)
    }

    private var about: some View {
        VStack(spacing: 8) {
            AppMark(size: 88)
            Text("Dockyard").font(.largeTitle.weight(.semibold))
            Text("DDEV for macOS").foregroundStyle(.secondary)
            Text("Version \(Updates.version) (\(Updates.build))").font(.caption)
            Text("Updates powered by Sparkle.").font(.callout).padding(.top, 10)
            if let license = Bundle.main.url(forResource: "Sparkle-LICENSE", withExtension: "txt") {
                Link("Sparkle Licence", destination: license)
            }
            if let repository = Updates.repository {
                HStack { Link("GitHub Repository", destination: repository); Link("Report an Issue", destination: repository.appending(path: "issues/new")) }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
