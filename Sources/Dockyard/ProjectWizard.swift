import DockyardCore
import SwiftUI

enum CreationStep: String, CaseIterable {
    case type = "Project type", source = "Name and files", environment = "Environment", wordpress = "WordPress",
         finishing = "Database and finishing", review = "Review"
    static func sequence(wordPress: Bool) -> [Self] { allCases.filter { wordPress || $0 != .wordpress } }
}

struct ProjectWizard: View {
    let model: WorkspaceModel
    @Environment(\.dockyardPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var plan = CreationPlan()
    @State private var capabilities: CreationCapabilities?
    @State private var step = CreationStep.type
    @State private var title = ""
    @State private var customName = false
    @State private var folderName = ""
    @State private var folder: URL?
    @State private var fileEntries: [ProjectArchive.Entry] = []
    @State private var loadingArchive = false
    @State private var detection = ""
    @State private var error: String?
    @State private var showPassword = false
    @State private var production = ""
    @State private var staging = ""
    @State private var importDatabase = false
    @State private var databaseChoice = "Empty database"
    @State private var originalURL = ""
    @State private var progress: [String] = []
    @State private var commandOutput = ""
    @State private var running: Task<Void, Never>?
    @State private var started = Date()
    @State private var result: CreationResult?
    @State private var failed = false
    @State private var loadAttempt = 0
    @State private var presetEditor: NamedCreationPreset?
    @State private var archiveRevision = UUID()

    private let common = [
        ("wordpress", "WordPress", "blogger", "A standard WordPress installation"),
        ("wp-bedrock", "WordPress Bedrock", "square.stack.3d.up", "Composer-managed WordPress with a web root"),
        ("php", "PHP", "chevron.left.forwardslash.chevron.right", "A PHP development environment"),
        ("laravel", "Laravel", "shippingbox", "A Laravel application with a public root"),
        ("static", "Static website", "globe", "HTML, CSS and JavaScript served by DDEV"),
        ("drupal", "Drupal", "drop", "A Drupal environment for your site")
    ]

    private var steps: [CreationStep] { CreationStep.sequence(wordPress: plan.isWordPress) }
    private var expectedURL: String {
        guard let suffix = capabilities?.suffix, !plan.name.isEmpty else { return "DDEV will report the URL after configuration." }
        return "https://" + plan.name + "." + suffix
    }
    private var directory: URL? {
        guard let folder else { return nil }
        if plan.source == .existing { return folder }
        let name = folderName.isEmpty ? plan.name : folderName
        guard (try? BackupFiles.validateName(name)) != nil, !name.isEmpty else { return nil }
        return folder.appending(path: name, directoryHint: .isDirectory)
    }
    private var proposed: CreationPlan {
        var candidate = plan
        if let directory { candidate.directory = directory }
        if !importDatabase { candidate.dump = nil }
        return candidate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(result != nil ? "Project configured" : "New DDEV Project").font(.title2.weight(.semibold))
                if running == nil && result == nil && !failed {
                    HStack(spacing: 10) {
                        ForEach(Array(steps.enumerated()), id: \.element) { index, item in
                            Text("\(index + 1)  \(item.rawValue)")
                                .font(.caption.weight(item == step ? .semibold : .regular))
                                .foregroundStyle(item == step ? palette.accent : Color.secondary)
                        }
                    }
                }
            }.padding(20)
            Divider()
            if let result { completed(result) }
            else if running != nil || failed { creationProgress }
            else if let capabilities {
                Form { fields(capabilities) }.formStyle(.grouped)
            } else if let error {
                ContentUnavailableView("DDEV setup unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView("Checking installed DDEV capabilities…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 700, height: 605)
        .interactiveDismissDisabled(running != nil)
        .task(id: loadAttempt) { await load() }
        .sheet(item: $presetEditor) { entry in
            PresetEditor(entry: entry) { value in
                var entries = CreationPreferences.saved
                entries.append(value)
                CreationPreferences.saved = entries
            }
        }
    }

    @ViewBuilder private func fields(_ capabilities: CreationCapabilities) -> some View {
        switch step {
        case .type:
            Section("Choose a project type") {
                ForEach(common, id: \.0) { kind, name, symbol, detail in
                    if capabilities.types.contains(kind == "static" ? "php" : kind) {
                        Button { chooseType(kind) } label: {
                            HStack {
                                Image(systemName: symbol).foregroundStyle(palette.accent).frame(width: 25)
                                VStack(alignment: .leading) {
                                    Text(name).fontWeight(.medium)
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if plan.preset.kind == kind { Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accent) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                let others = capabilities.types.filter { kind in !common.contains(where: { $0.0 == kind }) }
                if !others.isEmpty {
                    Picker("Other DDEV type", selection: Binding(get: { others.contains(plan.preset.kind) ? plan.preset.kind : "" },
                                                                set: { if !$0.isEmpty { chooseType($0) } })) {
                        Text("Choose a type").tag("")
                        ForEach(others, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            Section("Presets") {
                Menu("Apply a preset") {
                    ForEach(CreationPreferences.builtIns, id: \.0) { name, options in Button(name) { apply(options) } }
                    ForEach(CreationPreferences.saved) { entry in Button(entry.name) { apply(entry.options) } }
                }
            }
        case .source:
            Section("Project identity") {
                TextField("Display name", text: $title)
                    .onChange(of: title) { _, value in if !customName { plan.name = CreationPlan.slug(value) } }
                TextField("DDEV project name", text: Binding(get: { plan.name }, set: { plan.name = $0; customName = true }))
                LabeledContent("Expected local URL", value: expectedURL)
            }
            Section("Website files") {
                Picker("Source", selection: $plan.source) { ForEach(ProjectSource.allCases, id: \.self) { Text($0.rawValue) } }
                    .onChange(of: plan.source) { _, source in
                        plan.preserveConfig = false
                        detection = ""
                        if source == .existing { folder = nil; plan.preset.wordpress = .existing }
                        else if source == .scratch { plan.preset.wordpress = .fresh }
                        else if plan.isWordPress { plan.preset.wordpress = .existing }
                        if source != .scratch { plan.preset.framework = false }
                    }
                LabeledContent(plan.source == .existing ? "Website folder" : "Parent folder") {
                    Text(folder?.path ?? "Choose a folder").lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { chooseFolder() }
                }
                if plan.source != .existing { TextField("Directory name", text: $folderName, prompt: Text(plan.name)) }
                if !detection.isEmpty { Text(detection).font(.callout).foregroundStyle(.secondary) }
                if plan.source == .archive {
                    Button(plan.archive?.lastPathComponent ?? "Choose ZIP Archive…") { chooseArchive() }
                    if loadingArchive { ProgressView().controlSize(.small) }
                    if !fileEntries.isEmpty {
                        DisclosureGroup("Archive structure · \(fileEntries.count) entries") {
                            ScrollView {
                                VStack(alignment: .leading) {
                                    ForEach(fileEntries) { entry in Text(entry.name).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(height: 130)
                        }
                    }
                }
                if plan.source == .git {
                    TextField("Repository URL", text: $plan.gitURL)
                    TextField("Branch or tag", text: $plan.gitRef, prompt: Text("Default branch"))
                    Text("Use an HTTPS or SSH URL. Dockyard uses Git’s existing authentication settings.").font(.caption)
                }
                if plan.source != .scratch {
                    Toggle("Use DDEV configuration if the source has one", isOn: $plan.preserveConfig)
                    Text("Use website files and project configuration from sources you trust. DDEV can execute project hooks when starting.").font(.caption)
                }
            }
        case .environment:
            Section("Development environment") {
                if plan.preserveConfig {
                    Text("Dockyard will read the existing DDEV configuration and preserve its settings.")
                } else {
                    Picker("PHP", selection: $plan.preset.php) {
                        Text(defaultTitle(capabilities.phpDefault)).tag("")
                        ForEach(capabilities.php, id: \.self) { version in
                            Text(["5", "7"].contains(String(version.prefix(1))) || ["8.0", "8.1"].contains(version) ? version + " · End of life" : version)
                        }
                    }
                    Picker("Web server", selection: $plan.preset.web) {
                        Text("DDEV default").tag("")
                        Text("nginx with PHP-FPM").tag("nginx-fpm")
                        Text("Apache with PHP-FPM").tag("apache-fpm")
                        if plan.type == "generic" { Text("Generic").tag("generic") }
                    }
                    Picker("Database engine and version", selection: $plan.preset.database) {
                        Text(defaultTitle(capabilities.databaseDefault)).tag("")
                        ForEach(capabilities.databases.filter { !plan.isWordPress || !$0.hasPrefix("postgres:") }, id: \.self) { Text($0) }
                    }
                    TextField("Document root", text: $plan.preset.docroot, prompt: Text("Project root"))
                    HStack {
                        ForEach([".", "public", "web", "htdocs"], id: \.self) { path in
                            Button(path == "." ? "Project root" : path) { plan.preset.docroot = path == "." ? "" : path }
                        }
                    }
                    if plan.source == .scratch && ["wp-bedrock", "laravel"].contains(plan.type) {
                        Toggle("Install framework with Composer", isOn: $plan.preset.framework)
                    }
                    DisclosureGroup("Advanced Settings") {
                        Picker("Node.js", selection: $plan.preset.node) {
                            Text("DDEV default").tag("")
                            ForEach(["20", "22", "24", "auto", "engine"], id: \.self) { Text($0) }
                        }
                        TextField("Additional hostnames", text: $plan.hostnames, prompt: Text("api, preview"))
                        TextField("Additional domains", text: $plan.domains, prompt: Text("example.test"))
                        Toggle("Enable Xdebug", isOn: $plan.xdebug)
                    }
                }
            }
        case .wordpress:
            Section("WordPress setup") {
                Picker("Installation", selection: $plan.preset.wordpress) {
                    ForEach(WordPressSetup.allCases, id: \.self) { Text($0.rawValue) }
                }
                if plan.preset.wordpress == .existing {
                    Text("Existing wp-config.php and custom settings are preserved. Review any DDEV database settings before using the site.")
                }
                if plan.type == "wp-bedrock" { Text("Bedrock uses Composer and the web document root.") }
                if plan.type == "wordpress" && [.fresh, .download].contains(plan.preset.wordpress) {
                    TextField("WordPress version", text: $plan.version, prompt: Text("Latest stable"))
                    TextField("Locale", text: $plan.language)
                }
                if plan.installs {
                    TextField("Website title", text: $plan.siteTitle, prompt: Text(title))
                    TextField("Administrator username", text: $plan.username)
                    if showPassword { TextField("Administrator password", text: $plan.password) }
                    else { SecureField("Administrator password", text: $plan.password) }
                    HStack {
                        Button(showPassword ? "Hide Password" : "Reveal Password") { showPassword.toggle() }
                        Button("Regenerate") { plan.password = password() }
                        Button("Copy") { Desktop.copy(plan.password) }
                    }
                    TextField("Administrator email", text: $plan.email)
                    TextField("Table prefix", text: $plan.prefix).disabled(plan.type == "wp-bedrock")
                    Toggle("Discourage search engines", isOn: $plan.discourageIndexing)
                }
            }
        case .finishing:
            Section("Database") {
                Picker("Setup", selection: $databaseChoice) {
                    ForEach(["Empty database", "Import SQL backup", "Skip database setup"], id: \.self) { Text($0) }
                }.onChange(of: databaseChoice) { _, value in importDatabase = value == "Import SQL backup" }
                if databaseChoice == "Skip database setup" {
                    Text("DDEV provisions its database if you start the project. Dockyard skips import and migration.")
                }
                if importDatabase {
                    Button(plan.dump?.lastPathComponent ?? "Choose SQL Backup…") {
                        Task { if let url = await Desktop.chooseFile(sql: true) { plan.dump = url } }
                    }
                    .dropDestination(for: URL.self) { files, _ in
                        guard let file = files.first, file.isFileURL, SQLFormat.detect(file) != nil else { return false }
                        plan.dump = file
                        return true
                    }
                    Text("Dockyard backs up the local database before importing. The source dump stays intact.")
                    if plan.isWordPress {
                        TextField("Original site URL for optional migration", text: $originalURL)
                        Text("After import, use the actual local URL and a WP-CLI dry run before applying replacements.").font(.caption)
                    }
                }
            }
            Section("Finishing options") {
                Toggle("Start project", isOn: $plan.preset.start)
                Toggle("Initialise Git", isOn: $plan.preset.git)
                Toggle("Create .gitignore for new files", isOn: $plan.preset.ignore)
                Toggle("Create database backups directory", isOn: $plan.preset.backups)
                if plan.preset.backups && ["", "."].contains(plan.preset.docroot) {
                    Text("This project serves its root. Dockyard will put backups in Application Support.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Add to favourites", isOn: $plan.preset.favourite)
                Toggle("Open website", isOn: $plan.preset.browser)
                Toggle("Open in preferred editor", isOn: $plan.preset.editor)
                TextField("Production URL", text: $production)
                TextField("Staging URL", text: $staging)
            }
        case .review:
            Section("Project configuration") {
                LabeledContent("DDEV name", value: plan.name)
                LabeledContent("Directory", value: directory?.path ?? "Choose a folder")
                LabeledContent("Project type", value: plan.type)
                LabeledContent("Source", value: plan.source.rawValue)
                LabeledContent("Expected URL", value: expectedURL)
                LabeledContent("Document root", value: plan.preset.docroot.isEmpty ? "Project root" : plan.preset.docroot)
                LabeledContent("PHP", value: plan.preset.php.isEmpty ? defaultTitle(capabilities.phpDefault) : plan.preset.php)
                LabeledContent("Database", value: plan.preset.database.isEmpty ? defaultTitle(capabilities.databaseDefault) : plan.preset.database)
                LabeledContent("Web server", value: plan.preset.web.isEmpty ? "DDEV default" : plan.preset.web)
                if plan.isWordPress { LabeledContent("WordPress", value: plan.preset.wordpress.rawValue) }
                LabeledContent("Database setup", value: importDatabase ? plan.dump?.lastPathComponent ?? "Choose a dump" : databaseChoice)
                if importDatabase && !originalURL.isEmpty { LabeledContent("Migration source", value: originalURL) }
                Text(finishingSummary).font(.callout)
                DisclosureGroup("Technical details") {
                    Text(commandPreview(capabilities)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                Button("Save Configuration as Preset…") {
                    var options = plan.preset
                    options.parent = folder?.path ?? ""
                    presetEditor = NamedCreationPreset(name: "", options: options)
                }
            }
        }
    }

    private var finishingSummary: String {
        [proposed.needsStart ? "Start project" : "Leave stopped", plan.preset.framework ? "Install Composer framework" : nil,
         plan.preset.git ? "Initialise Git" : nil, plan.preset.ignore && plan.source == .scratch ? "Create .gitignore" : nil,
         plan.preset.backups ? "Prepare backups" : nil, plan.preset.favourite ? "Add to favourites" : nil,
         plan.preset.browser ? "Open website" : nil, plan.preset.editor ? "Open editor" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func commandPreview(_ caps: CreationCapabilities) -> String {
        var lines = [plan.preserveConfig ? "ddev describe -j" : (["ddev"] + ((try? proposed.configuration(caps)) ?? [])).joined(separator: " ")]
        if proposed.needsStart { lines.append("ddev start --skip-confirmation") }
        if plan.preset.framework { lines.append("ddev composer create-project --no-interaction") }
        if plan.type == "wordpress" && [.fresh, .download].contains(plan.preset.wordpress) { lines.append("ddev wp core download") }
        if plan.installs { lines += ["ddev wp core install --prompt=admin_password", "ddev wp core is-installed"] }
        if importDatabase { lines += ["ddev export-db [private backup]", "ddev import-db [selected SQL file]"] }
        return lines.joined(separator: "\n")
    }

    private var creationProgress: some View {
        Form {
            Section("Creation progress") {
                ForEach(Array(progress.enumerated()), id: \.offset) { index, operation in
                    Label(operation, systemImage: index < progress.count - 1 ? "checkmark.circle.fill" : failed ? "exclamationmark.circle" : "circle.dotted")
                }
                if running != nil {
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        Text("Elapsed: " + Duration.seconds(context.date.timeIntervalSince(started)).formatted(.time(pattern: .minuteSecond)))
                    }
                    if progress.last != "Preparing website files" {
                        Text("Dockyard lets active configuration, installation and database commands finish safely.").foregroundStyle(.secondary)
                    }
                }
                if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                if failed {
                    Text("Any files already created stay in place. You can inspect the folder or open its DDEV configuration from the workspace.")
                    if let directory { Button("Reveal Project Folder") { Desktop.reveal(directory) } }
                }
            }
            if !commandOutput.isEmpty {
                DisclosureGroup("Command output") { Text(commandOutput).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
            }
        }.formStyle(.grouped)
    }

    private func completed(_ result: CreationResult) -> some View {
        let project = result.project
        return Form {
            Section(project.name) {
                LabeledContent("Status", value: project.status.rawValue)
                LabeledContent("Local URL", value: project.primaryURL?.absoluteString ?? "Available after start")
                LabeledContent("Directory", value: project.root.path)
                LabeledContent("PHP", value: project.php)
                LabeledContent("Database", value: project.databaseLabel)
                if !result.message.isEmpty { Text(result.message).textSelection(.enabled) }
            }
            if result.installed {
                Section("Administrator credentials") {
                    LabeledContent("User", value: plan.username)
                    if showPassword { Text(plan.password).textSelection(.enabled) }
                    HStack {
                        Button(showPassword ? "Hide Password" : "Reveal Password") { showPassword.toggle() }
                        Button("Copy Password") { Desktop.copy(plan.password) }
                    }
                    Text("The wizard discards these credentials when you close it.").font(.caption)
                }
            }
            Section("Open project") {
                if project.status == .running, let url = project.primaryURL {
                    Button("Open Website") { browse(url) }
                    if result.installed || project.isWordPress && importDatabase {
                        Button("Open WordPress Admin") { browse(adminURL(url, project: project)) }
                    }
                }
                Button("Reveal in Finder") { Desktop.reveal(project.root) }
                Button("Open in Editor") { editor(project) }
                Button("Open Integrated Terminal") {
                    dismiss()
                    model.selection = .project(project.id)
                    if !TerminalSessions.shared.visible(project.id) { TerminalSessions.shared.toggle(project.id) }
                }
                if project.status == .running && project.isWordPress && importDatabase {
                    Button("Preview WordPress URL Migration…") {
                        dismiss()
                        let oldURL = originalURL
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(300))
                            model.sheet = .migration(project, oldURL)
                        }
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private var footer: some View {
        HStack {
            if let result {
                Spacer()
                Button("View Project") { plan.password = ""; model.selection = .project(result.project.id); dismiss() }.keyboardShortcut(.defaultAction)
            } else if let running {
                Spacer()
                if progress.last == "Preparing website files" { Button("Cancel Preparation") { running.cancel() } }
            } else if failed {
                Spacer()
                if plan.source != .existing, let directory, !FileManager.default.fileExists(atPath: directory.path) {
                    Button("Back to Review") { failed = false; error = nil; progress = []; commandOutput = "" }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }
                if let detail = error ?? reviewError, capabilities != nil { Text(detail).font(.caption).foregroundStyle(.red).lineLimit(3) }
                Spacer()
                if capabilities == nil, error != nil { Button("Retry") { error = nil; loadAttempt += 1 } }
                if let index = steps.firstIndex(of: step), index > 0 {
                    Button("Back") { step = steps[index - 1]; error = nil }
                }
                if capabilities != nil {
                    Button(step == .review ? "Create Project" : "Continue") { advance() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(loadingArchive || reviewError != nil)
                }
            }
        }
    }

    private var reviewError: String? {
        guard step == .review, let capabilities else { return nil }
        do { try proposed.validate(capabilities); return nil }
        catch { return error.localizedDescription }
    }

    private func load() async {
        guard let cli = model.cli else { error = "Install DDEV and start a local Docker provider."; return }
        do {
            capabilities = try await CreationCapabilities.fetch(cli)
            let prefs = UserDefaults.standard
            var defaults = CreationPreset()
            defaults.kind = prefs.string(forKey: "creationType") ?? "wordpress"
            defaults.docroot = prefs.string(forKey: "creationDocroot") ?? ""
            defaults.start = prefs.object(forKey: "creationStart") as? Bool ?? true
            defaults.browser = prefs.bool(forKey: "creationBrowser")
            defaults.editor = prefs.bool(forKey: "creationEditor")
            defaults.backups = prefs.object(forKey: "creationBackups") as? Bool ?? true
            let remembered = prefs.data(forKey: "creationLastOptions").flatMap { try? JSONDecoder().decode(CreationPreset.self, from: $0) }
            let named = CreationPreferences.saved.first { $0.id.uuidString == prefs.string(forKey: "creationDefaultPreset") }
            apply(named?.options ?? ((prefs.object(forKey: "creationRemember") as? Bool ?? true) ? remembered : nil) ?? defaults)
            if folder == nil {
                let parent = prefs.string(forKey: "creationParent").flatMap { $0.isEmpty ? nil : $0 } ?? prefs.string(forKey: "creationLastLocation")
                folder = parent.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath() }
            }
            plan.password = password()
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ preset: CreationPreset) {
        plan.preset = preset
        if !preset.parent.isEmpty { folder = URL(fileURLWithPath: preset.parent, isDirectory: true).resolvingSymlinksInPath() }
        checkPreset()
    }
    private func checkPreset() {
        guard let caps = capabilities else { return }
        if (!plan.preset.php.isEmpty && !caps.php.contains(plan.preset.php)) ||
            (!plan.preset.database.isEmpty && !caps.databases.contains(plan.preset.database)) || !caps.types.contains(plan.type) {
            error = "This preset contains choices unavailable in the installed DDEV version. Review the project type and environment."
        } else { error = nil }
    }
    private func chooseType(_ kind: String) {
        plan.preset.kind = kind
        plan.preset.docroot = kind == "laravel" ? "public" : kind == "wp-bedrock" || kind.hasPrefix("drupal") ? "web" : ""
        plan.preset.framework = plan.source == .scratch && kind == "wp-bedrock"
        if plan.isWordPress && plan.preset.database.hasPrefix("postgres:") { plan.preset.database = "" }
        checkPreset()
    }
    private func chooseFolder() {
        let source = plan.source
        Task {
            guard let url = await Desktop.pickDirectory(at: folder) else { return }
            let chosen = url.resolvingSymlinksInPath()
            folder = chosen
            guard source == .existing else { return }
            let found = await Task.detached { CreationPlan.detect(in: chosen) }.value
            if let type = found.type { chooseType(type) }
            if let docroot = found.docroot { plan.preset.docroot = docroot }
            if title.isEmpty { title = chosen.lastPathComponent; plan.name = CreationPlan.slug(title) }
            plan.preserveConfig = found.hasConfig
            if plan.isWordPress { plan.preset.wordpress = .existing }
            detection = [found.type.map { "Detected " + $0 }, found.composer ? "composer.json found" : nil,
                         found.hasConfig ? "Existing DDEV configuration found" : nil].compactMap { $0 }.joined(separator: " · ")
        }
    }
    private func chooseArchive() {
        Task {
            guard let file = await Desktop.chooseFile(), file.pathExtension.lowercased() == "zip" else {
                error = "Choose a .zip file."; return
            }
            let revision = UUID()
            archiveRevision = revision
            loadingArchive = true
            fileEntries = []
            plan.archive = nil
            defer { if archiveRevision == revision { loadingArchive = false } }
            do {
                let entries = try await Task.detached { try ProjectArchive.review(file) }.value
                guard archiveRevision == revision else { return }
                fileEntries = entries
                plan.archive = file
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func advance() {
        guard let caps = capabilities else { return }
        do {
            switch step {
            case .type:
                guard caps.types.contains(plan.type) else { throw DockyardError("Choose a supported project type.") }
            case .source:
                guard let directory else { throw DockyardError("Choose a project folder and a valid directory name.") }
                try CreationPlan.rejectDuplicate(plan.name, root: directory, projects: model.projects)
                if plan.source != .existing && FileManager.default.fileExists(atPath: directory.path) {
                    throw DockyardError("That directory already exists. Choose another name or select Existing files.")
                }
                if plan.source == .archive && plan.archive == nil { throw DockyardError("Review a ZIP archive before continuing.") }
                if plan.source == .git { _ = try proposed.gitArguments() }
                if plan.siteTitle.isEmpty { plan.siteTitle = title }
            case .environment:
                _ = try proposed.configuration(caps)
            case .wordpress: break
            case .finishing, .review:
                if importDatabase && plan.dump == nil { throw DockyardError("Choose a SQL backup.") }
                guard [production, staging, originalURL].filter({ !$0.isEmpty }).allSatisfy({ ProjectJSON.webURL($0) != nil }) else {
                    throw DockyardError("Enter valid HTTP or HTTPS website URLs.")
                }
                try proposed.validate(caps)
            }
            error = nil
            if step == .review { create(caps) }
            else if let index = steps.firstIndex(of: step) { step = steps[index + 1] }
        } catch { self.error = error.localizedDescription }
    }

    private func create(_ caps: CreationCapabilities) {
        guard let cli = model.cli else { return }
        let candidate = proposed
        let identity = Project(name: candidate.name, root: candidate.directory, type: candidate.type, status: .starting)
        let operation: UUID
        do { operation = try model.coordinator.acquire([identity.id, "new-project:" + identity.name]) }
        catch { self.error = error.localizedDescription; return }
        started = Date()
        showPassword = false
        model.busy[identity.id] = "Creating project"
        running = Task {
            defer {
                model.busy.removeValue(forKey: identity.id)
                model.coordinator.release(operation)
                running = nil
            }
            do {
                let value = try await model.record(identity, name: "Create project", command: "DDEV project creation") {
                    try await ProjectCreator(cli: cli).create(candidate, capabilities: caps, progress: { stage in
                        await MainActor.run { progress.append(stage) }
                    }, output: { chunk in
                        Task { @MainActor in commandOutput = String((commandOutput + chunk).suffix(24_000)) }
                    })
                }
                var settings = PreferenceStore.project(value.project.id)
                settings.production = production
                settings.staging = staging
                settings.favourite = candidate.preset.favourite
                if value.project.documentRoot.isEmpty || value.project.documentRoot == "." || value.project.documentRoot.split(separator: "/").first == "backups" {
                    let location = CreationPreferences.backupLocation(value.project)
                    if candidate.preset.backups { try? FileManager.default.createDirectory(at: location, withIntermediateDirectories: true) }
                    if settings.backupDirectory.isEmpty { settings.backupDirectory = location.path }
                }
                PreferenceStore.set(settings, project: value.project.id)
                model.acceptCreated(value.project)
                if let folder { UserDefaults.standard.set(folder.path, forKey: "creationLastLocation") }
                if UserDefaults.standard.object(forKey: "creationRemember") as? Bool ?? true {
                    UserDefaults.standard.set(try? JSONEncoder().encode(candidate.preset), forKey: "creationLastOptions")
                }
                result = value
                if candidate.preset.browser, value.project.status == .running, let url = value.project.primaryURL { browse(url) }
                if candidate.preset.editor { editor(value.project) }
            } catch {
                failed = true
                let detail = (error as? LocalizedError)?.recoverySuggestion ?? ""
                self.error = error is CancellationError ? "Project preparation cancelled." :
                    [error.localizedDescription, detail].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            model.activity = await model.log.entries()
        }
    }

    private func defaultTitle(_ value: String?) -> String { value.map { "DDEV default (\($0))" } ?? "DDEV default" }
    private func password() -> String {
        let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!_-+")
        var generator = SystemRandomNumberGenerator()
        return String((0..<26).compactMap { _ in alphabet.randomElement(using: &generator) })
    }
    private func adminURL(_ base: URL, project: Project) -> URL {
        base.appending(path: project.type == "wp-bedrock" ? "wp/wp-admin/" : "wp-admin/")
    }
    private func browse(_ url: URL) { Task { do { try await Desktop.browse(url) } catch { model.show(error) } } }
    private func editor(_ project: Project) { Task { do { try await Desktop.editor(project.root) } catch { model.show(error) } } }
}
