import AppKit
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectDetail: View {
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
                            .background(model.detailTab == tab ? Color.harbour.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(model.detailTab == tab ? Color.harbour : .secondary)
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
            content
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "shippingbox.fill").font(.system(size: 24))
                    .foregroundStyle(Color.harbour)
                    .frame(width: 50, height: 50)
                    .background(Color.harbour.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(project.name).font(.system(size: 29, weight: .semibold)).tracking(-0.5)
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
                    Text(operation).font(.caption).foregroundStyle(.secondary)
                }
                if project.status == .running {
                    Button { operate(.stop) } label: { Label("Stop", systemImage: "stop.fill") }.disabled(busy)
                    Button { operate(.restart) } label: { Label("Restart", systemImage: "arrow.clockwise") }.disabled(busy)
                } else {
                    Button { operate(.start) } label: { Label("Start", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).disabled(busy || project.status == .unavailable || !model.dependencies.ready)
                }
                Button { TerminalSessions.shared.toggle(project.id) } label: {
                    Image(systemName: "terminal").accessibilityLabel("Toggle Integrated Terminal")
                }.help("Toggle Integrated Terminal")
                Menu { ProjectActions(model: model, project: current) } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Project Actions") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            if let url = current.primaryURL {
                Button {
                    Task { do { try await Desktop.browse(url) } catch { model.show(error) } }
                } label: { Label(url.absoluteString, systemImage: "arrow.up.right.square") }.buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.detailTab {
        case .overview: OverviewPanel(model: model, project: current)
        case .database: BackupsPanel(model: model, project: project)
        case .configuration: ConfigurationPanel(model: model, project: current)
        case .logs: LogsPanel(model: model, project: current)
        case .wordpress: WordPressPanel(model: model, project: current)
        }
    }

    private func operate(_ action: Lifecycle) { Task { await model.perform(action, on: [project]) } }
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
    @State private var xdebug = ""

    var body: some View {
        Form {
            Section("Project") {
                InfoField(label: "Project root", value: project.root.path)
                InfoField(label: "Document root", value: project.documentRoot.isEmpty ? "." : project.documentRoot)
                InfoField(label: "Hostnames", value: project.hostnames.joined(separator: ", "))
                InfoField(label: "Services", value: project.services.joined(separator: ", "))
            }
            Section("Effective DDEV configuration") {
                InfoField(label: "PHP", value: project.php)
                InfoField(label: "Node.js", value: project.node)
                InfoField(label: "Database", value: project.databaseLabel)
                InfoField(label: "Web server", value: project.webserver)
                InfoField(label: "Xdebug on startup", value: project.xdebug == "1" ? "Enabled" : project.xdebug == "0" ? "Disabled" : project.xdebug)
            }
            if project.status == .running {
                Section("Running services") {
                    InfoField(label: "PHP", value: php)
                    InfoField(label: "Node.js", value: node)
                    InfoField(label: "Database client", value: engine)
                    InfoField(label: "PHP CLI Xdebug", value: xdebug)
                }
            }
            if !project.databaseConnection.isEmpty {
                Section("Database connection") {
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

    private func runtime() async {
        guard project.status == .running, let docker = model.docker else { return }
        guard let endpoint = try? await docker.requireLocal(),
              let web = try? await docker.service("web", project: project, endpoint: endpoint) else { return }
        async let p = docker.run(["exec", web.Id, "php", "-r", "echo PHP_VERSION;"], on: endpoint)
        async let n = docker.run(["exec", web.Id, "node", "--version"], on: endpoint)
        async let x = docker.run(["exec", web.Id, "php", "-r", "echo extension_loaded('xdebug') ? 'Loaded' : 'Disabled';"], on: endpoint)
        php = (try? await p) ?? ""
        node = (try? await n.trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        xdebug = (try? await x) ?? ""
        if let db = try? await docker.service("db", project: project, endpoint: endpoint) {
            let tool = project.databaseType == "postgres" ? "psql" : project.databaseType == "mariadb" ? "mariadb" : "mysql"
            engine = (try? await docker.run(["exec", db.Id, tool, "--version"], on: endpoint)
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        }
    }
}

struct ConfigurationPanel: View {
    let model: WorkspaceModel
    let project: Project
    @State private var documents: [ConfigDocument] = []
    @State private var file: URL?
    @State private var raw = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("File", selection: $file) {
                    ForEach(documents) { Text($0.url.lastPathComponent).tag(Optional($0.url)) }
                }.frame(maxWidth: 320)
                Spacer()
                Toggle("Raw YAML", isOn: $raw)
                if let document = documents.first(where: { $0.url == file }) {
                    Menu {
                        Button("Copy Configuration") { Desktop.copy(document.yaml) }
                        Button("Reveal in Finder") { Desktop.reveal(document.url) }
                        Button("Open in Editor") {
                            Task { do { try await Desktop.editor(document.url) } catch { model.show(error) } }
                        }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Configuration Actions") }.fixedSize()
                }
            }.padding([.horizontal, .top], 21)
            if let error {
                ContentUnavailableView("Configuration unavailable", systemImage: "doc.badge.ellipsis", description: Text(error))
            } else if let document = documents.first(where: { $0.url == file }), raw || document.url != project.config {
                ScrollView([.horizontal, .vertical]) {
                    Text(highlight(document.yaml)).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }.background(Color.panel, in: RoundedRectangle(cornerRadius: 9)).padding([.horizontal, .bottom], 21)
            } else {
                Form {
                    Section("Effective settings") {
                        InfoField(label: "Project name", value: project.name)
                        InfoField(label: "Type", value: project.type)
                        InfoField(label: "Document root", value: project.documentRoot.isEmpty ? "." : project.documentRoot)
                        InfoField(label: "PHP", value: project.php)
                        InfoField(label: "Web server", value: project.webserver)
                        InfoField(label: "Database", value: project.databaseLabel)
                        InfoField(label: "Hostnames", value: project.hostnames.joined(separator: ", "))
                        InfoField(label: "Node.js", value: project.node)
                        InfoField(label: "Xdebug on startup", value: project.xdebug == "1" ? "Enabled" : project.xdebug == "0" ? "Disabled" : project.xdebug)
                    }
                    Section("Configuration files") {
                        ForEach(documents) { document in
                            Button(document.url.lastPathComponent) { file = document.url; raw = true }.buttonStyle(.link)
                        }
                    }
                }.formStyle(.grouped)
            }
        }.task {
            do {
                documents = try await Task.detached(priority: .utility) { try ConfigDocument.load(project) }.value
                file = documents.first?.url
            } catch { self.error = error.localizedDescription }
        }
    }

    private func highlight(_ source: String) -> AttributedString {
        var output = AttributedString()
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                var part = AttributedString(String(line))
                part.foregroundColor = .secondary
                output.append(part)
            } else if let colon = line.firstIndex(of: ":") {
                var key = AttributedString(String(line[...colon]))
                key.foregroundColor = .harbour
                output.append(key)
                output.append(AttributedString(String(line[line.index(after: colon)...])))
            } else { output.append(AttributedString(String(line))) }
            output.append(AttributedString("\n"))
        }
        return output
    }
}

struct LogsPanel: View {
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
            }.background(Color.panel, in: RoundedRectangle(cornerRadius: 9))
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
    @State private var plugins: [WPComponent] = []
    @State private var themes: [WPComponent] = []
    @State private var problem: String?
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
                    InfoField(label: "Plugins", value: "\(plugins.count) installed · \(plugins.filter { $0.status.hasPrefix("active") }.count) active")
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
                    ForEach(list == "Plugins" ? plugins : themes) { item in
                        LabeledContent(item.name, value: [item.version, item.status].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    }
                }
            }
        }.formStyle(.grouped).task(id: project.status) { await load() }
    }

    private func load() async {
        guard project.status == .running, let cli = model.cli else { details = nil; return }
        loading = true
        defer { loading = false }
        let service = WordPress(ddev: cli)
        do {
            details = try await service.details(project)
            async let p = service.components(project, kind: "plugin")
            async let t = service.components(project, kind: "theme")
            (plugins, themes) = try await (p, t)
            problem = nil
        } catch is CancellationError {} catch {
            details = nil
            problem = error.localizedDescription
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
