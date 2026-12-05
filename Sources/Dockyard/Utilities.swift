import Charts
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

struct ResourcesView: View {
    let model: WorkspaceModel
    let windowVisible: Bool
    @AppStorage("resourceRefresh") private var interval = 5
    @AppStorage("pauseHiddenResources") private var pauseHidden = true
    @AppStorage("resourceHistory") private var historyDuration = 120
    @State private var snapshot: DockerSnapshot?
    @State private var history: [Sample] = []
    @State private var problem: String?

    struct Sample: Identifiable {
        var id = UUID()
        var date: Date
        var cpu: Double
        var memory: Double
    }

    struct Polling: Hashable {
        var enabled: Bool
        var interval: Int
        var executable: URL?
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
                        MetricCard(label: "Allocated CPU cores", value: snapshot.cpuCount.formatted(), icon: "cpu", color: .harbour)
                        MetricCard(label: "Allocated memory", value: bytes(snapshot.memoryAllocation), icon: "memorychip", color: .harbour)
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
                            }.padding(12).background(Color.panel, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                } else if problem == nil {
                    ProgressView("Checking Docker engine…")
                }
            }.padding(22)
        }
        .task(id: Polling(enabled: windowVisible || !pauseHidden, interval: interval, executable: model.dependencies.docker)) {
            guard windowVisible || !pauseHidden else { return }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(max(2, interval)))
            }
        }
    }

    private func refresh() async {
        guard let docker = model.docker else { problem = "The Docker CLI is unavailable. Check Settings → Integrations."; return }
        do {
            let sample = try await docker.snapshot()
            if snapshot?.context != sample.context { history = [] }
            snapshot = sample
            problem = nil
            history.append(Sample(date: Date(), cpu: sample.ddevCPU, memory: sample.ddevMemory / 1_048_576))
            let oldest = Date().addingTimeInterval(-Double(historyDuration))
            history.removeAll { $0.date < oldest }
        } catch is CancellationError {} catch {
            snapshot = nil
            problem = error.localizedDescription
        }
    }

    private func bytes(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(max(value, 0), Double(Int64.max / 2))), countStyle: .memory)
    }

    private func chart(title: String, value: String, metric: KeyPath<Sample, Double>, units: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.harbour)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Chart(history) { sample in
                AreaMark(x: .value("Time", sample.date), y: .value(units, sample[keyPath: metric]))
                    .foregroundStyle(.linearGradient(colors: [.harbour.opacity(0.32), .harbour.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Time", sample.date), y: .value(units, sample[keyPath: metric])).foregroundStyle(Color.harbour)
            }.frame(height: 112).accessibilityLabel(title)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

struct ActivityView: View {
    let model: WorkspaceModel
    @State private var project = ""
    @State private var status: ActivityEntry.Status?
    @State private var clear = false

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
                List(entries) { item in
                    DisclosureGroup {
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
                }.clipShape(RoundedRectangle(cornerRadius: 9))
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
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("sortProjects") private var sorting = ProjectSort.name
    @AppStorage("projectRefresh") private var projectRefresh = 20
    @AppStorage("rememberSelection") private var remember = true
    @AppStorage("showStopped") private var showStopped = true
    @AppStorage("confirmStopAll") private var confirmStop = true
    @AppStorage("ddevExecutable") private var ddev = ""
    @AppStorage("dockerExecutable") private var docker = ""
    @AppStorage("browser") private var browser = ""
    @AppStorage("editor") private var editor = ""
    @AppStorage("terminal") private var terminal = ""
    @AppStorage("backupDirectory") private var backupDirectory = ""
    @AppStorage("exportFormat") private var exportFormat = SQLFormat.gzip
    @AppStorage("filenameTemplate") private var filename = "{project}-{timestamp}"
    @AppStorage("backupBeforeImport") private var backup = true
    @AppStorage("replaceMode") private var replaceMode = ReplaceMode.export
    @AppStorage("excludeGUID") private var guid = true
    @AppStorage("resourceRefresh") private var resourceRefresh = 5
    @AppStorage("pauseHiddenResources") private var pause = true
    @AppStorage("resourceHistory") private var history = 120

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            integrations.tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }
            CreationSettings().tabItem { Label("Project Creation", systemImage: "folder.badge.plus") }
            EnvironmentSettings().tabItem { Label("Environment", systemImage: "slider.horizontal.3") }
            database.tabItem { Label("Database", systemImage: "cylinder") }
            TerminalSettings().tabItem { Label("Terminal", systemImage: "terminal") }
            resources.tabItem { Label("Resources", systemImage: "gauge.with.dots.needle.50percent") }
            updateSettings.tabItem { Label("Updates", systemImage: "arrow.down.circle") }
            about.tabItem { Label("About", systemImage: "info.circle") }
        }.frame(width: 780, height: 510).tint(.harbour)
    }

    private var general: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Picker("Project sorting", selection: $sorting) { ForEach(ProjectSort.allCases) { Text($0.rawValue).tag($0) } }
                Stepper("Refresh projects every \(projectRefresh) seconds", value: $projectRefresh, in: 5...120, step: 5)
                Toggle("Remember last selected project", isOn: $remember)
                Toggle("Show stopped projects", isOn: $showStopped)
                Toggle("Confirm before stopping all projects", isOn: $confirmStop)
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
                DatabaseApplicationSetting()
                location("Browser", path: $browser, fallback: "System default", app: true)
                location("Code editor", path: $editor, fallback: "Visual Studio Code", app: true)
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
            Section {
                LabeledContent("Installed version", value: Updates.version + " (" + Updates.build + ")")
                LabeledContent("Last check", value: updates.lastCheck?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                Toggle("Automatically check for updates", isOn: $updates.automaticallyChecks).disabled(!updates.available)
                Toggle("Automatically download and install updates", isOn: $updates.automaticallyInstalls)
                    .disabled(!updates.available || !updates.automaticallyChecks)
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
