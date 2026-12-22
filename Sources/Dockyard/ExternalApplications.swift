import AppKit
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class ExternalApplications {
    struct Installed: Identifiable {
        let id: String
        let name: String
        let url: URL
        let icon: NSImage

        init?(at url: URL, expecting id: String? = nil) {
            guard let bundle = Bundle(url: url), bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                  let identifier = bundle.bundleIdentifier, id == nil || id == identifier,
                  let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
            self.id = identifier
            let displayName = FileManager.default.displayName(atPath: url.path)
            name = displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
            self.url = url
            icon = NSWorkspace.shared.icon(forFile: url.path)
        }

        var acceptsFolders: Bool {
            let types = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
            return types.contains { document in
                let identifiers = document["LSItemContentTypes"] as? [String] ?? []
                return document["CFBundleTypeRole"] as? String != "None"
                    && identifiers.contains { $0 == "public.folder" || $0 == "public.directory" }
            }
        }

        func acceptsScheme(_ scheme: String) -> Bool {
            let types = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
            return types.contains { ($0["CFBundleURLSchemes"] as? [String] ?? []).contains { $0.lowercased() == scheme } }
        }
    }

    private struct EditorChoice: Codable {
        let id: String
        let name: String
        let bookmark: Data?
    }

    private static let defaultEditor = "com.microsoft.VSCode"
    private static let editors = [defaultEditor, "com.sublimetext.4", "com.sublimetext.3",
                                  "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.panic.Nova"]
    private let defaults: UserDefaults
    private var choice: EditorChoice? {
        didSet { defaults.set(choice.flatMap { try? PropertyListEncoder().encode($0) }, forKey: "preferredCodeEditor") }
    }
    private(set) var editor: Installed?
    private(set) var installedEditors: [Installed] = []
    private(set) var installedDatabases: [DatabaseApplication: Installed] = [:]
    var databasePreference: String {
        didSet {
            defaults.set(databasePreference, forKey: "environmentDatabaseApplication")
            defaults.set(!databasePreference.isEmpty, forKey: "usesSelectedDatabaseApplication")
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choice = defaults.data(forKey: "preferredCodeEditor").flatMap { try? PropertyListDecoder().decode(EditorChoice.self, from: $0) }
        databasePreference = defaults.string(forKey: "environmentDatabaseApplication") ?? ""
        refresh()
    }

    private func locate(_ id: String) -> Installed? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).flatMap { Installed(at: $0, expecting: id) }
    }

    private func resolvedEditor() -> Installed? {
        guard let choice else { return locate(Self.defaultEditor) }
        if let bookmark = choice.bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
               let app = Installed(at: url, expecting: choice.id) { return app }
        }
        return locate(choice.id)
    }

    func refresh() {
        editor = resolvedEditor()
        installedEditors = Self.editors.compactMap(locate)
        if let editor, !installedEditors.contains(where: { $0.id == editor.id }) { installedEditors.append(editor) }
        installedDatabases = Dictionary(uniqueKeysWithValues: DatabaseApplication.allCases.compactMap { client in
            client.bundleIDs.lazy.compactMap(self.locate).first.map { (client, $0) }
        })
    }

    var editorID: String { choice?.id ?? "" }
    var editorName: String { editor?.name ?? choice?.name ?? "Visual Studio Code" }
    var editorLabel: String { choice == nil ? "Open in VS Code" : "Open in \(editorName)" }
    var databaseName: String? {
        if let app = DatabaseApplication(rawValue: databasePreference) { return app.rawValue }
        return nil
    }
    var databaseIcon: NSImage? {
        DatabaseApplication(rawValue: databasePreference).flatMap { installedDatabases[$0]?.icon }
    }
    var databaseLabel: String { databaseName.map { "Open in \($0)" } ?? "Open Database" }
    var usesDirectDatabaseLaunch: Bool { defaults.bool(forKey: "usesSelectedDatabaseApplication") }

    func selectEditor(_ app: Installed) throws {
        guard Self.editors.contains(app.id) || app.acceptsFolders else {
            throw DockyardError("\(app.name) doesn’t declare support for opening folders.")
        }
        choice = EditorChoice(id: app.id, name: app.name, bookmark: try? app.url.bookmarkData(options: .minimalBookmark))
        refresh()
    }

    func selectEditor(at url: URL) throws {
        guard let app = Installed(at: url) else { throw DockyardError("Choose an installed macOS application.") }
        try selectEditor(app)
    }

    func resetEditor() {
        choice = nil
        refresh()
    }

    func openEditor(_ target: URL, useLegacyEditor: Bool = false) async throws {
        if choice == nil, useLegacyEditor, let path = defaults.string(forKey: "editor"), !path.isEmpty {
            let app = URL(fileURLWithPath: path)
            guard Installed(at: app) != nil else {
                throw DockyardError("The previously configured editor is unavailable.", detail: "Choose a Code Editor in Settings → External Applications.")
            }
            try await Desktop.open(target, with: app)
            return
        }
        editor = resolvedEditor()
        guard let editor else {
            throw DockyardError("\(editorName) is unavailable.", detail: "Choose an installed Code Editor in Settings → External Applications.")
        }
        try await Desktop.open(target, with: editor.url)
    }

    func databaseApplication() throws -> (DatabaseApplication, Installed) {
        refresh()
        let selected = databasePreference.isEmpty
            ? DatabaseApplication.allCases.first { installedDatabases[$0] != nil }
            : DatabaseApplication(rawValue: databasePreference)
        guard let selected, let app = installedDatabases[selected] else {
            throw DockyardError(databaseName.map { "\($0) is unavailable." } ?? "No database client is configured.",
                                detail: "Choose an installed Database Client in Settings → External Applications.")
        }
        return (selected, app)
    }
}

struct ExternalApplicationsSettings: View {
    let applications: ExternalApplications
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Picker("Code Editor", selection: Binding(get: { applications.editorID }, set: selectEditor)) {
                    Text("Default (Visual Studio Code)").tag("")
                    if !applications.editorID.isEmpty && applications.editor == nil {
                        Text(applications.editorName + " (unavailable)").tag(applications.editorID)
                    }
                    ForEach(applications.installedEditors) { app in
                        applicationLabel(app).tag(app.id)
                    }
                }
                LabeledContent("Other Editor") {
                    Button("Choose Application…") { Task { await pickEditor() } }
                }
                if applications.editor == nil && applications.editorID.isEmpty {
                    Text("Visual Studio Code is unavailable. Choose an installed editor.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("Database Client", selection: Binding(
                    get: { applications.databasePreference },
                    set: { applications.databasePreference = $0 }
                )) {
                    Text("First available (DDEV)").tag("")
                    ForEach(DatabaseApplication.allCases) { client in
                        if let app = applications.installedDatabases[client] {
                            applicationLabel(app).tag(client.rawValue)
                        } else if applications.databasePreference == client.rawValue {
                            Text(client.rawValue + " (unavailable)").tag(client.rawValue)
                        }
                    }
                }
                if applications.installedDatabases.isEmpty {
                    Text("Install TablePro, TablePlus, Sequel Ace, DBeaver, or Querious to choose a database client.")
                        .foregroundStyle(.secondary)
                }
                Text("For clients that require manual setup, Dockyard shows the current project’s connection details.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { applications.refresh() }
        .alert("Couldn’t select the application", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func applicationLabel(_ app: ExternalApplications.Installed) -> some View {
        Label {
            Text(app.name)
        } icon: {
            Image(nsImage: app.icon).resizable().scaledToFit().frame(width: 16, height: 16)
        }
    }

    private func selectEditor(_ id: String) {
        if id.isEmpty { applications.resetEditor(); return }
        guard let app = applications.installedEditors.first(where: { $0.id == id }) else { return }
        do { try applications.selectEditor(app) }
        catch { self.error = error.localizedDescription }
    }

    private func pickEditor() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard await panel.begin() == .OK, let url = panel.url else { return }
        do { try applications.selectEditor(at: url) }
        catch { self.error = error.localizedDescription }
    }
}

struct ExternalActionLabel: View {
    let title: String
    let symbol: String
    var icon: NSImage?

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if let icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 16, height: 16) }
            else { Image(systemName: symbol) }
        }
    }
}
