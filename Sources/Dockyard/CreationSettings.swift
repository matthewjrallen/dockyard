import DockyardCore
import SwiftUI

struct NamedCreationPreset: Identifiable, Codable {
    var id = UUID()
    var name: String
    var options: CreationPreset
}

enum CreationPreferences {
    static var saved: [NamedCreationPreset] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "creationPresets") else { return [] }
            return (try? JSONDecoder().decode([NamedCreationPreset].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "creationPresets")
        }
    }

    static let builtIns: [(String, CreationPreset)] = [
        ("Standard WordPress", make("wordpress", "")), ("WordPress with public root", make("wordpress", "public")),
        ("WordPress Bedrock", make("wp-bedrock", "web")), ("Generic PHP", make("php", "")), ("Static website", make("static", ""))
    ]

    private static func make(_ type: String, _ root: String) -> CreationPreset {
        var settings = CreationPreset()
        settings.kind = type
        settings.docroot = root
        settings.framework = type == "wp-bedrock"
        return settings
    }

    static func backupLocation(_ project: Project) -> URL {
        DockyardStorage.applicationSupport.appending(path: "Project Backups", directoryHint: .isDirectory).appending(path: project.name)
    }
}

struct CreationSettings: View {
    @AppStorage("creationParent") private var parent = ""
    @AppStorage("creationType") private var type = "wordpress"
    @AppStorage("creationDocroot") private var docroot = ""
    @AppStorage("creationDefaultPreset") private var preset = ""
    @AppStorage("creationStart") private var start = true
    @AppStorage("creationBrowser") private var browser = false
    @AppStorage("creationEditor") private var editor = false
    @AppStorage("creationBackups") private var backups = true
    @AppStorage("creationRemember") private var remember = true
    @State private var entries = CreationPreferences.saved
    @State private var edited: NamedCreationPreset?

    var body: some View {
        Form {
            Section("Defaults") {
                LabeledContent("Projects directory") {
                    Text(parent.isEmpty ? "Choose when creating a project" : parent).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { Task { if let url = await Desktop.pickDirectory() { parent = url.path } } }
                }
                Picker("Default project type", selection: $type) {
                    ForEach(["wordpress", "wp-bedrock", "php", "laravel", "static", "drupal"], id: \.self) { Text($0) }
                }
                TextField("Default document root", text: $docroot, prompt: Text("Project root"))
                Picker("Default preset", selection: $preset) {
                    Text("None").tag("")
                    ForEach(entries) { Text($0.name).tag($0.id.uuidString) }
                }
                Toggle("Start after creation", isOn: $start)
                Toggle("Open website after creation", isOn: $browser)
                Toggle("Open in editor after creation", isOn: $editor)
                Toggle("Create backup directories", isOn: $backups)
                Toggle("Remember previous wizard selections", isOn: $remember)
            }
            Section("Project presets") {
                Button("New Preset…") { edited = NamedCreationPreset(name: "", options: CreationPreset()) }
                ForEach(CreationPreferences.builtIns, id: \.0) { name, options in
                    LabeledContent(name) { Button("Duplicate") { edited = NamedCreationPreset(name: name + " Copy", options: options) } }
                }
                ForEach(entries) { entry in
                    LabeledContent(entry.name) {
                        Button("Edit…") { edited = entry }
                        Button("Duplicate") { edited = NamedCreationPreset(name: entry.name + " Copy", options: entry.options) }
                        Button("Delete", role: .destructive) {
                            entries.removeAll { $0.id == entry.id }
                            if preset == entry.id.uuidString { preset = "" }
                            CreationPreferences.saved = entries
                        }
                    }
                }
            }
        }.formStyle(.grouped)
        .onAppear { entries = CreationPreferences.saved }
        .sheet(item: $edited) { entry in
            PresetEditor(entry: entry) { value in
                entries.removeAll { $0.id == value.id }
                entries.append(value)
                CreationPreferences.saved = entries
            }
        }
    }
}

struct PresetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: NamedCreationPreset
    var save: (NamedCreationPreset) -> Void

    var body: some View {
        Form {
            TextField("Preset name", text: $entry.name)
            TextField("DDEV project type", text: $entry.options.kind)
            TextField("PHP version", text: $entry.options.php)
            TextField("Web server", text: $entry.options.web)
            TextField("Database", text: $entry.options.database)
            TextField("Node.js", text: $entry.options.node)
            TextField("Composer version", text: environmentValue("composer_version", fallback: ""))
            Picker("Xdebug at startup", selection: environmentValue("xdebug_enabled", fallback: "")) {
                Text("Leave unchanged").tag("")
                Text("Enabled").tag("true")
                Text("Disabled").tag("false")
            }
            Picker("File synchronisation", selection: environmentValue("performance_mode", fallback: "")) {
                Text("Leave unchanged").tag("")
                Text("Global default").tag("global")
                Text("None").tag("none")
                Text("Mutagen").tag("mutagen")
            }
            TextField("Document root", text: $entry.options.docroot)
            TextField("Parent directory", text: $entry.options.parent)
            Picker("WordPress setup", selection: $entry.options.wordpress) {
                ForEach(WordPressSetup.allCases, id: \.self) { Text($0.rawValue) }
            }
            Toggle("Install Composer framework", isOn: $entry.options.framework)
            Toggle("Start after creation", isOn: $entry.options.start)
            Toggle("Initialise Git", isOn: $entry.options.git)
            Toggle("Create Git ignore rules", isOn: $entry.options.ignore)
            Toggle("Mark as favourite", isOn: $entry.options.favourite)
            Toggle("Create backups directory", isOn: $entry.options.backups)
            Toggle("Open website", isOn: $entry.options.browser)
            Toggle("Open in editor", isOn: $entry.options.editor)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save(entry); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(entry.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.formStyle(.grouped).frame(width: 510, height: 580)
    }
    private func environmentValue(_ key: String, fallback: String) -> Binding<String> {
        Binding(get: { entry.options.environment?[key] ?? fallback }, set: { value in
            var options = entry.options.environment ?? [:]
            options[key] = value.isEmpty ? nil : value
            entry.options.environment = options
        })
    }

}
