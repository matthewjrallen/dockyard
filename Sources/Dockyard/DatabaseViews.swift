import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkflowLayout<Content: View, Actions: View>: View {
    let title: String
    let project: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title2.weight(.semibold))
                Text(project)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(project)
            }.padding(20)
            Divider()
            content
            Divider()
            HStack(spacing: 9) { Spacer(); actions }.padding(16)
        }.frame(minWidth: 490)
    }
}

struct ExportSheet: View {
    let model: WorkspaceModel
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var database = "db"
    @State private var temporaryStart = false
    @State private var filename = ""
    @State private var format = PreferenceStore.format
    @State private var directory: URL?
    private var destination: URL { directory ?? PreferenceStore.directory(for: project) }

    var body: some View {
        WorkflowLayout(title: "Export database", project: project.name) {
            Form {
                TextField("Database", text: $database)
                Picker("Format", selection: $format) { ForEach(SQLFormat.allCases) { Text($0.title).tag($0) } }
                TextField("Save as", text: $filename)
                LabeledContent("Destination") {
                    Text(destination.path).lineLimit(1).truncationMode(.middle).help(destination.path)
                }
                if model.status(project) == .stopped {
                    Toggle("Temporarily start this project", isOn: $temporaryStart)
                }
                Button("Choose Destination…") {
                    Task {
                        if let url = await Desktop.destination(filename, format: format, location: destination) {
                            filename = url.lastPathComponent
                            directory = url.deletingLastPathComponent()
                        }
                    }
                }
            }.formStyle(.grouped).frame(height: model.status(project) == .stopped ? 270 : 230)
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
            Button("Export") { submit() }.keyboardShortcut(.defaultAction)
                .disabled(filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || database.isEmpty || model.busy[project.id] != nil
                          || (model.status(project) == .stopped && !temporaryStart))
        }
        .onAppear {
            database = PreferenceStore.backupDatabase(for: project)
            filename = PreferenceStore.filename(project, database: database, format: format)
        }
        .onChange(of: format) { old, new in
            let suffix = "." + old.rawValue
            if filename.hasSuffix(suffix) { filename = String(filename.dropLast(suffix.count)) + "." + new.rawValue }
        }
    }

    private func submit() {
        guard let cli = model.cli else { return }
        var file = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        if SQLFormat.detect(URL(fileURLWithPath: file)) != format { file += "." + format.rawValue }
        do { try BackupFiles.validateName(file); try Database.validateName(database) }
        catch { dismiss(); model.show(error); return }
        let output = destination.appending(path: file)
        dismiss()
        Task {
            await model.withOperation([project], name: "Exporting database") {
                let size = try await model.record(project, name: "Export database", command: "ddev export-db") {
                    try await Database(ddev: cli).backUp(project, database: database, to: output, temporarilyStart: temporaryStart)
                }
                _ = try? await model.details(project)
                model.outputNotice(output, size: size)
                CompanionController.shared.notifications.backupCompleted(project: project, file: output)
            }
        }
    }
}

struct ImportSheet: View {
    let model: WorkspaceModel
    let project: Project
    let initialFile: URL?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("backupBeforeImport") private var backupDefault = true
    @State private var source: URL?
    @State private var database = "db"
    @State private var backup = true
    @State private var start = false
    @State private var confirm = false

    var body: some View {
        WorkflowLayout(title: "Import database", project: project.name) {
            Form {
                LabeledContent("SQL file") {
                    Text(source?.lastPathComponent ?? "Select a SQL file").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(source?.path ?? "Select a SQL file")
                    Button("Choose…") { pick() }
                }
                TextField("Target database", text: $database)
                Toggle("Create a backup before importing", isOn: $backup)
                if project.status == .stopped { Toggle("Start this project before importing", isOn: $start) }
                Label("Importing replaces the existing database. Use a trusted .sql or .sql.gz file.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout)
            }.formStyle(.grouped).frame(height: 235)
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
            Button("Review Import…") { confirm = true }.keyboardShortcut(.defaultAction)
                .disabled(source == nil || database.isEmpty || (project.status != .running && !start) || model.busy[project.id] != nil)
        }
        .onAppear { source = initialFile; backup = backupDefault }
        .alert("Replace \(project.name)’s \(database) database?", isPresented: $confirm) {
            Button("Replace Database", role: .destructive) { submit() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text([source?.lastPathComponent ?? "", backup ? "Dockyard will create a backup first." : "A pre-import backup is disabled.", start ? "Dockyard will start this project." : ""].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, SQLFormat.detect(url) != nil else { return false }
            source = url
            return true
        }
    }

    private func pick() {
        Task { if let url = await Desktop.chooseFile(at: PreferenceStore.directory(for: project), sql: true) { source = url } }
    }

    private func submit() {
        guard let source, let cli = model.cli else { return }
        let safety = backup ? PreferenceStore.safetyBackup(project, database: database) : nil
        dismiss()
        Task {
            await model.withOperation([project], name: "Importing database") {
                try await model.record(project, name: "Import database", command: "ddev import-db") {
                    try await Database(ddev: cli).importDump(source, project: project, database: database, permitStart: start, backup: safety)
                }
                _ = try? await model.details(project)
                model.notice = Notice(title: "Database import complete", detail: "Imported into \(project.name) / \(database).")
            }
        }
    }
}

struct BackupsPanel: View {
    let model: WorkspaceModel
    let project: Project
    @State private var backups: [Backup] = []
    @State private var selectedBackup: Backup.ID?
    @State private var directory: URL?
    @State private var error: String?
    @State private var rename: Backup?
    @State private var newName = ""
    @State private var removal: Backup?
    @State private var settingDatabase = false
    @State private var backupDatabase = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Database backups").font(.title3.weight(.semibold))
                    Text((directory ?? PreferenceStore.directory(for: project)).path)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Menu {
                    Button("Choose Backup Folder…") { configure() }
                    Button("Use Default Backup Folder") { setDirectory(nil) }
                    Button("Choose Backup Database…") {
                        backupDatabase = PreferenceStore.backupDatabase(for: project)
                        settingDatabase = true
                    }
                    Button("Use Default Backup Database") {
                        var preferences = PreferenceStore.project(project.id)
                        preferences.backupDatabase = nil
                        PreferenceStore.set(preferences, project: project.id)
                    }
                    Button("Refresh Backups") { Task { await load() } }
                } label: { Image(systemName: "folder").accessibilityLabel("Backup Folder") }.fixedSize()
                Button(model.externalApplications.databaseLabel) { Task { await model.openDatabase(project) } }.disabled(model.busy[project.id] != nil || !model.dependencies.ready)
                Button("Import…") { model.sheet = .importDump(project, nil) }.disabled(model.busy[project.id] != nil)
                Button("New Backup…") { model.sheet = .export(project) }.buttonStyle(.borderedProminent)
                    .disabled(project.status != .running || model.busy[project.id] != nil)
            }
            if let fresh = model.projects.first(where: { $0.id == project.id }), fresh.status == .running,
               !fresh.databaseConnection.isEmpty {
                DisclosureGroup("Local database connection") {
                    InfoField(label: "Host", value: fresh.databaseConnection["published_port"] == nil ? "" : "127.0.0.1")
                    InfoField(label: "Published port", value: fresh.databaseConnection["published_port"] ?? "")
                    InfoField(label: "Database", value: fresh.databaseConnection["dbname"] ?? "")
                    InfoField(label: "User", value: fresh.databaseConnection["username"] ?? "")
                    Button("Copy Password") { Task { await model.copyDatabasePassword(fresh) } }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if backups.isEmpty {
                ContentUnavailableView("No backups", systemImage: "externaldrive", description: Text("Create a backup or drop a SQL file here to import it."))
            } else {
                Table(backups, selection: $selectedBackup) {
                    TableColumn("Filename") { backup in
                        Menu(backup.url.lastPathComponent) {
                            backupActions(backup)
                        }.menuStyle(.borderlessButton)
                    }.width(min: 170, ideal: 290)
                    TableColumn("Created") { item in
                        if let date = item.created { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                    }.width(min: 95, ideal: 150)
                    TableColumn("Size") { Text(ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file)) }.width(min: 65, ideal: 80)
                    TableColumn("Format") { Text($0.format == .gzip ? "Gzip" : "SQL") }.width(min: 55, ideal: 75)
                }
                .contextMenu(forSelectionType: Backup.ID.self) { items in
                    if let id = items.first, items.count == 1, let backup = backups.first(where: { $0.id == id }) {
                        backupActions(backup)
                    }
                }
            }
        }.padding(21)
        .task(id: model.backupRevision) { await load() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, SQLFormat.detect(url) != nil, model.busy[project.id] == nil else { return false }
            model.sheet = .importDump(project, url)
            return true
        }
        .alert("Backup database", isPresented: $settingDatabase) {
            TextField("Database name", text: $backupDatabase)
            Button("Save") {
                do {
                    try Database.validateName(backupDatabase)
                    var preferences = PreferenceStore.project(project.id)
                    preferences.backupDatabase = backupDatabase
                    PreferenceStore.set(preferences, project: project.id)
                } catch { model.show(error) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Quick Backup and batch backups use this database for \(project.name).") }
        .alert("Rename backup", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Filename", text: $newName)
            Button("Rename") { if let rename { changeFile("Rename backup") { try BackupFiles.rename(rename, to: newName) } } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Move backup to Trash?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("Move to Trash", role: .destructive) { if let removal { changeFile("Delete backup") { try BackupFiles.trash(removal) } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(removal?.url.lastPathComponent ?? "") }
    }

    @ViewBuilder private func backupActions(_ backup: Backup) -> some View {
        Button("Import…") { model.sheet = .importDump(project, backup.url) }.disabled(model.busy[project.id] != nil)
        if project.isWordPress {
            Button("Search & Replace and Export…") { model.sheet = .replaceBackup(project, backup) }
                .disabled(project.status != .running || model.busy[project.id] != nil)
                .help(project.status == .running ? "Save a transformed copy of this backup." : "Start the WordPress project to use its WP-CLI tools.")
        }
        Button("Reveal in Finder") { Desktop.reveal(backup.url) }
        Button("Copy File Path") { Desktop.copy(backup.url.path) }
        Button("Rename…") { newName = backup.url.lastPathComponent; rename = backup }
        Button("Move to Trash…", role: .destructive) { removal = backup }
    }

    private func configure() {
        Task { if let folder = await Desktop.pickDirectory(at: directory) { setDirectory(folder) } }
    }

    private func setDirectory(_ folder: URL?) {
        var preferences = PreferenceStore.project(project.id)
        preferences.backupDirectory = folder?.path ?? ""
        PreferenceStore.set(preferences, project: project.id)
        Task { await load() }
    }

    private func changeFile(_ name: String, action: () throws -> Void) {
        do {
            try action()
            Task { await model.log.record(project: project.name, operation: name, since: Date(), status: .succeeded, output: "", command: "") }
            Task { await load() }
        } catch { model.show(error) }
    }

    private func load() async {
        let folder = PreferenceStore.directory(for: project)
        directory = folder
        do {
            backups = try await Task.detached(priority: .utility) { try BackupFiles.find(in: folder) }.value
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct BatchBackupSheet: View {
    let model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var ids = Set<String>()
    @State private var temporaryStart = false

    private var eligible: [Project] { model.projects.filter { [.running, .stopped].contains($0.status) && model.busy[$0.id] == nil } }
    private var choice: [Project] { eligible.filter { ids.contains($0.id) } }

    var body: some View {
        WorkflowLayout(title: "Back up projects", project: "Select the projects to export") {
            VStack(alignment: .leading, spacing: 10) {
                List(eligible) { project in
                    Toggle(isOn: Binding(get: { ids.contains(project.id) }, set: { if $0 { ids.insert(project.id) } else { ids.remove(project.id) } })) {
                        HStack { Text(project.name); Spacer(); StatusChip(status: project.status) }
                    }.toggleStyle(.checkbox)
                }.frame(minHeight: 190, idealHeight: 245)
                HStack {
                    Toggle("Temporarily start selected stopped projects", isOn: $temporaryStart)
                    Spacer()
                    Button("Select All") { ids = Set(eligible.map(\.id)) }
                }.padding(.horizontal, 14)
                Text("Dockyard returns projects it starts to their previous stopped state.").font(.caption).foregroundStyle(.secondary)
                    .padding([.horizontal, .bottom], 14)
            }
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
            Button("Back Up \(choice.count) \(choice.count == 1 ? "Project" : "Projects")") { submit() }
                .keyboardShortcut(.defaultAction)
                .disabled(choice.isEmpty || (choice.contains { $0.status == .stopped } && !temporaryStart))
        }
        .onAppear { ids = Set(eligible.filter { $0.status == .running }.map(\.id)) }
    }

    private func submit() {
        let targets = choice
        let canStart = temporaryStart
        dismiss()
        Task { await model.backUp(targets, temporarilyStart: canStart) }
    }
}

enum ReplacePreset: String, CaseIterable, Identifiable {
    case custom = "Custom", production = "Local to Production", fromProduction = "Production to Local"
    case staging = "Local to Staging", fromStaging = "Staging to Local"
    var id: Self { self }
}

struct ReplaceSheet: View {
    let model: WorkspaceModel
    let project: Project
    var migrationSource: String?
    var backup: Backup?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("excludeGUID") private var guid = true
    @AppStorage("replaceMode") private var defaultMode = ReplaceMode.export
    @State private var mode = ReplaceMode.export
    @State private var preset = ReplacePreset.custom
    @State private var request = Replacement()
    @State private var projectPreferences = ProjectPreferences()
    @State private var tables: [WPTable] = []
    @State private var preview: ReplacementPreview?
    @State private var format = PreferenceStore.format
    @State private var loading = false
    @State private var error: String?
    @State private var confirm = false

    private var localWebsite: String { project.primaryURL?.absoluteString ?? "Unavailable" }

    var body: some View {
        WorkflowLayout(title: "Search & replace", project: backup?.url.lastPathComponent ?? project.name + "  ·  WordPress database") {
            Form {
                Section {
                    if backup == nil {
                        Picker("Operation", selection: $mode) { ForEach(ReplaceMode.allCases) { Text($0.rawValue).tag($0) } }
                    }
                    Picker("Preset", selection: $preset) { ForEach(ReplacePreset.allCases) { Text($0.rawValue).tag($0) } }
                    LabeledContent("Local website") {
                        Text(localWebsite).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(localWebsite)
                    }
                    TextField("Production URL", text: $projectPreferences.production)
                    TextField("Staging URL", text: $projectPreferences.staging)
                    Button("Save Project URLs") { saveURLs() }
                }
                Section("Replacement") {
                    TextField("Search for", text: $request.search)
                    TextField("Replace with", text: $request.replacement)
                    Button("Swap Values", systemImage: "arrow.up.arrow.down") {
                        let old = request.search
                        request.search = request.replacement
                        request.replacement = old
                    }
                    Picker("Table scope", selection: $request.scope) { ForEach(TableScope.allCases) { Text($0.rawValue).tag($0) } }
                    if request.scope == .selected {
                        if tables.isEmpty { Button("Load Tables") { loadTables() }.disabled(loading) }
                        ForEach(tables) { table in
                            Toggle(table.name, isOn: Binding(get: { request.tables.contains(table.name) }, set: {
                                if $0 { request.tables.insert(table.name) } else { request.tables.remove(table.name) }
                            }))
                        }
                    }
                    Toggle("Exclude GUID columns", isOn: $request.excludeGUID)
                    Toggle("Ignore case", isOn: $request.ignoreCase)
                    if mode == .export {
                        Toggle("Preserve tables outside the replacement scope", isOn: $request.preserveOtherTables)
                        Picker("Export format", selection: $format) { ForEach(SQLFormat.allCases) { Text($0.title).tag($0) } }
                    }
                }
                if let preview {
                    Section("Preview — \(preview.total) replacements") {
                        ForEach(preview.counts) { item in LabeledContent(item.table, value: item.count.formatted()) }
                        if !preview.skipped.isEmpty {
                            Text("Outside the replacement scope: " + preview.skipped.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }.formStyle(.grouped)
                .frame(idealHeight: 430)
                .disabled(loading)
        } actions: {
            if loading { ProgressView().controlSize(.small) }
            Button("Cancel", role: .cancel) { dismiss() }.disabled(loading)
            Button("Preview") { runPreview() }.disabled(loading || !valid)
            if mode == .export {
                Button("Export…") { export() }.keyboardShortcut(.defaultAction).disabled(loading || !valid)
            } else {
                Button("Review Replacement…") { confirm = true }.keyboardShortcut(.defaultAction)
                    .disabled(loading || preview?.request != request || (preview?.total ?? 0) == 0)
            }
        }
        .interactiveDismissDisabled(loading)
        .onAppear {
            mode = backup == nil ? defaultMode : .export
            projectPreferences = PreferenceStore.project(project.id)
            request.excludeGUID = guid
            request.search = backup == nil ? project.primaryURL?.absoluteString ?? "" : ""
            if let backup { format = backup.format }
            if let migrationSource {
                mode = .local
                request.search = migrationSource
                request.replacement = project.primaryURL?.absoluteString ?? ""
                request.excludeGUID = true
            }
        }
        .onChange(of: preset) { _, _ in fillPreset() }
        .onChange(of: request) { _, _ in preview = nil }
        .onChange(of: mode) { _, _ in preview = nil }
        .alert("Modify \(project.name)’s local database?", isPresented: $confirm) {
            Button("Back Up and Replace", role: .destructive) { modify() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Dockyard will create a backup before applying the \(preview?.total ?? 0) previewed replacements.") }
    }

    private var valid: Bool { (try? request.validate()) != nil && model.busy[project.id] == nil }

    private func fillPreset() {
        let local = project.primaryURL?.absoluteString ?? ""
        switch preset {
        case .custom: break
        case .production: request.search = local; request.replacement = projectPreferences.production
        case .fromProduction: request.search = projectPreferences.production; request.replacement = local
        case .staging: request.search = local; request.replacement = projectPreferences.staging
        case .fromStaging: request.search = projectPreferences.staging; request.replacement = local
        }
    }

    private func saveURLs() {
        let values = [projectPreferences.production, projectPreferences.staging].filter { !$0.isEmpty }
        guard values.allSatisfy({ ProjectJSON.webURL($0) != nil }) else { error = "Enter valid HTTP or HTTPS URLs."; return }
        PreferenceStore.set(projectPreferences, project: project.id)
        error = nil
        fillPreset()
    }

    private func loadTables() {
        guard let cli = model.cli else { return }
        loading = true
        Task {
            defer { loading = false }
            await model.withOperation([project], name: "Reading WordPress tables") {
                do { tables = try await WordPress(ddev: cli).tables(project, backup: backup?.url) }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private func runPreview() {
        guard let cli = model.cli else { return }
        let inputs = request
        loading = true
        error = nil
        preview = nil
        Task {
            defer { loading = false }
            await model.withOperation([project], name: "Previewing WordPress replacements") {
                do {
                    preview = try await model.record(project, name: "Preview replacements", command: "wp search-replace --dry-run") {
                        try await WordPress(ddev: cli).preview(project, request: inputs, backup: backup?.url)
                    }
                } catch { self.error = error.localizedDescription + " " + ((error as? LocalizedError)?.recoverySuggestion ?? "") }
            }
        }
    }

    private func export() {
        guard let cli = model.cli else { return }
        let inputs = request
        Task {
            let name = backup.map { String($0.url.lastPathComponent.dropLast($0.format.rawValue.count + 1)) + "-replaced." + format.rawValue }
                ?? PreferenceStore.filename(project, format: format, suffix: "-replaced")
            let directory = backup?.url.deletingLastPathComponent() ?? PreferenceStore.directory(for: project)
            guard let url = await Desktop.destination(name, format: format, location: directory) else { return }
            let output = SQLFormat.detect(url) == nil ? url.appendingPathExtension(format.rawValue) : url
            dismiss()
            await model.withOperation([project], name: "Exporting WordPress database") {
                let result = try await model.record(project, name: "Export replacements", command: "wp search-replace --export") {
                    try await WordPress(ddev: cli).export(project, request: inputs, destination: output, backup: backup?.url)
                }
                let detail = result.skipped.isEmpty ? "" : (result.preserved ? "Preserved without changes: " : "Excluded from the export: ") + result.skipped.joined(separator: ", ")
                model.outputNotice(output, size: result.bytes, detail: detail)
            }
        }
    }

    private func modify() {
        guard let cli = model.cli, let preview else { return }
        let inputs = request
        dismiss()
        Task {
            await model.withOperation([project], name: "Replacing WordPress data") {
                let backup = PreferenceStore.safetyBackup(project)
                try await model.record(project, name: "Replace local data", command: "wp search-replace") {
                    try await WordPress(ddev: cli).modify(project, request: inputs, preview: preview, backup: backup)
                }
                model.notice = Notice(title: "WordPress replacement complete", detail: "Pre-change backup: " + backup.path, file: backup)
            }
        }
    }
}
