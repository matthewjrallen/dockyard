import AppKit
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

enum ProjectSort: String, CaseIterable, Identifiable {
    case name = "Name", status = "Status", type = "Type"
    var id: Self { self }
}

struct ProjectPreferences: Codable {
    var favourite = false
    var backupDirectory = ""
    var production = ""
    var staging = ""
    var backupDatabase: String?
}

enum PreferenceStore {
    static func project(_ id: String) -> ProjectPreferences {
        guard let data = UserDefaults.standard.data(forKey: "project." + id),
              let value = try? JSONDecoder().decode(ProjectPreferences.self, from: data) else { return .init() }
        return value
    }

    static func set(_ value: ProjectPreferences, project id: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "project." + id) }
    }

    static func directory(for project: Project) -> URL {
        let local = self.project(project.id).backupDirectory
        let global = UserDefaults.standard.string(forKey: "backupDirectory") ?? ""
        if !local.isEmpty { return URL(fileURLWithPath: local, isDirectory: true) }
        if !global.isEmpty { return URL(fileURLWithPath: global, isDirectory: true).appending(path: project.name, directoryHint: .isDirectory) }
        return project.root.appending(path: "backups", directoryHint: .isDirectory)
    }

    static var format: SQLFormat { SQLFormat(rawValue: UserDefaults.standard.string(forKey: "exportFormat") ?? "") ?? .gzip }

    static func backupDatabase(for project: Project) -> String {
        let name = self.project(project.id).backupDatabase ?? UserDefaults.standard.string(forKey: "backupDatabase") ?? "db"
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "db" : name
    }

    static func backupDestination(for project: Project, database: String) -> URL {
        directory(for: project).appending(path: filename(project, database: database, format: format))
    }

    static func filename(_ project: Project, database: String = "db", format: SQLFormat, suffix: String = "") -> String {
        let template = UserDefaults.standard.string(forKey: "filenameTemplate") ?? "{project}-{timestamp}"
        return BackupFiles.filename(project: project.name, database: database, format: format, template: template + suffix)
    }

    static func safetyBackup(_ project: Project, database: String = "db") -> URL {
        let suffix = "-before-change-" + String(UUID().uuidString.prefix(8))
        return directory(for: project).appending(path: filename(project, database: database, format: .gzip, suffix: suffix))
    }
}

@MainActor enum Desktop {
    static func wordpressAdmin(_ base: URL, project: Project) -> URL {
        base.appending(path: ["wp-bedrock", "bedrock"].contains(project.type.lowercased()) ? "wp/wp-admin/" : "wp-admin/")
    }

    static func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    static func browse(_ url: URL) async throws {
        let browser = UserDefaults.standard.string(forKey: "browser") ?? ""
        if browser.isEmpty {
            try await browseInDefaultBrowser(url)
        } else {
            try await open(url, with: URL(fileURLWithPath: browser))
        }
    }

    static func browseInDefaultBrowser(_ url: URL) async throws {
        if !NSWorkspace.shared.open(url) { throw DockyardError("macOS could not open the website.") }
    }

    static func visualStudioCode(_ url: URL) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") else {
            throw DockyardError("Visual Studio Code was not found.", detail: "Install Visual Studio Code in Applications, then try again.")
        }
        try await open(url, with: app)
    }

    static func editor(_ url: URL) async throws {
        let editor = UserDefaults.standard.string(forKey: "editor") ?? ""
        let app = editor.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") : URL(fileURLWithPath: editor)
        guard let app else { throw DockyardError("Visual Studio Code was not found.", detail: "Install it or choose an editor in Settings → Integrations.") }
        try await open(url, with: app)
    }

    static func terminal(_ url: URL) async throws {
        let terminal = UserDefaults.standard.string(forKey: "terminal") ?? ""
        let app = terminal.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") : URL(fileURLWithPath: terminal)
        guard let app else { throw DockyardError("The terminal application could not be found.") }
        try await open(url, with: app)
    }

    static func open(_ url: URL, with application: URL) async throws {
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init())
    }

    static func pickDirectory(at location: URL? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = location
        return await panel.begin() == .OK ? panel.url : nil
    }

    static func chooseFile(at location: URL? = nil, sql: Bool = false) async -> URL? {
        let panel = NSOpenPanel()
        panel.directoryURL = location
        if sql { panel.allowedContentTypes = [.init(filenameExtension: "sql") ?? .data, .gzip] }
        return await panel.begin() == .OK ? panel.url : nil
    }

    static func destination(_ name: String, format: SQLFormat, location: URL) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = location
        panel.canCreateDirectories = true
        return await panel.begin() == .OK ? panel.url : nil
    }
}
