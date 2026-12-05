import CryptoKit
import Darwin
import Foundation

public struct EnvironmentField: Identifiable, Sendable {
    public enum Kind: Sendable { case text, list, toggle, port, choice }
    public let id: String
    public let label: String
    public let section: String
    public let flag: String
    public let kind: Kind
    public let help: String
    public var sensitive: Bool { id == "web_environment" }

    private init(_ key: String, _ label: String, _ section: String, _ flag: String, _ kind: Kind = .text, _ help: String = "") {
        id = key
        self.label = label
        self.section = section
        self.flag = flag
        self.kind = kind
        self.help = help
    }

    public static let all: [Self] = [
        .init("type", "Project type", "General", "project-type", .choice, "DDEV may update CMS-managed configuration when the project starts."),
        .init("docroot", "Document root", "General", "docroot", .text, "Path relative to the project. Leave empty to serve the project root."),
        .init("project_tld", "Project domain suffix", "General", "project-tld", .text, "DDEV derives the primary hostname from the project name and this suffix."),
        .init("additional_hostnames", "Additional hostnames", "General", "additional-hostnames", .list),
        .init("additional_fqdns", "Additional domains", "General", "additional-fqdns", .list),
        .init("php_version", "PHP version", "PHP", "php-version", .choice),
        .init("xdebug_enabled", "Enable Xdebug at startup", "PHP", "xdebug-enabled", .toggle, "Xdebug can slow the site considerably. Runtime Xdebug has its own switch."),
        .init("composer_version", "Composer version", "PHP", "composer-version", .text, "Composer major version, a pinned release or a Composer channel."),
        .init("composer_root", "Composer directory", "PHP", "composer-root"),
        .init("webserver_type", "Web server", "Web server", "webserver-type", .choice),
        .init("router_http_port", "Router HTTP port", "Web server", "router-http-port", .port),
        .init("router_https_port", "Router HTTPS port", "Web server", "router-https-port", .port),
        .init("host_webserver_port", "Direct HTTP port", "Web server", "host-webserver-port", .port),
        .init("host_https_port", "Direct HTTPS port", "Web server", "host-https-port", .port),
        .init("host_db_port", "External database port", "Database", "host-db-port", .port, "Leave empty for a dynamically assigned localhost port."),
        .init("nodejs_version", "Node.js version", "Node.js", "nodejs-version", .text, "Enter a major or full version, or auto or engine if supported."),
        .init("corepack_enable", "Enable Corepack", "Node.js", "corepack-enable", .toggle, "Lets Node.js use the package manager specified by the project."),
        .init("nodejs_root", "Node version file directory", "Node.js", "nodejs-root"),
        .init("performance_mode", "File synchronisation", "Advanced", "performance-mode", .choice, "Global follows the user's DDEV setting. Mutagen syncs files into a Docker volume."),
        .init("web_environment", "Web environment variables", "Advanced", "web-environment", .list, "One NAME=value variable per line. Values are hidden in history and activity."),
        .init("webimage_extra_packages", "Web packages", "Advanced", "webimage-extra-packages", .list),
        .init("dbimage_extra_packages", "Database packages", "Advanced", "dbimage-extra-packages", .list)
    ]

    public func choices(_ caps: CreationCapabilities) -> [String] {
        switch id {
        case "type": caps.types
        case "php_version": caps.php
        case "webserver_type": ["nginx-fpm", "apache-fpm", "generic"].filter(caps.webservers.contains)
        case "performance_mode": caps.performanceModes
        default: []
        }
    }

    public func decode(_ raw: Any?) -> String {
        switch kind {
        case .toggle: (raw as? Bool ?? false) ? "true" : "false"
        case .list: (raw as? [String] ?? []).joined(separator: "\n")
        case .port, .text, .choice: ProjectJSON.text(raw)
        }
    }

    func validated(_ value: String, capabilities: CreationCapabilities, root: URL) throws -> Any {
        let invalid = DockyardError("Invalid \(label.lowercased()).", detail: "Check the value and the installed DDEV options.")
        guard value.utf8.count <= 32_768, !value.contains("\0") else { throw invalid }
        switch kind {
        case .toggle:
            guard ["true", "false"].contains(value) else { throw invalid }
            return value == "true"
        case .choice:
            guard choices(capabilities).contains(value) else { throw invalid }
        case .port:
            if !value.isEmpty, !(Int(value).map { (1...65535).contains($0) } ?? false) { throw invalid }
        case .list:
            let items = value.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
            switch id {
            case "additional_hostnames", "additional_fqdns":
                guard items.allSatisfy({ CreationPlan.validDomain($0) && (id != "additional_fqdns" || $0.contains(".")) }) else { throw invalid }
            case "web_environment":
                let names = items.map { String($0.prefix(while: { $0 != "=" })) }
                guard zip(items, names).allSatisfy({ item, name in
                    item.contains("=") && name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil
                }), Set(names).count == names.count else { throw invalid }
            default:
                guard items.allSatisfy({ $0.range(of: #"^[a-z0-9][a-z0-9+.-]*(?::[a-z0-9-]+)?(?:=[A-Za-z0-9.+:~_-]+)?$"#, options: .regularExpression) != nil }) else { throw invalid }
            }
            return items
        case .text:
            switch id {
            case "docroot", "nodejs_root", "composer_root":
                let path = try CreationPlan.docroot(value, in: root)
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path.path, isDirectory: &directory), directory.boolValue else { throw invalid }
            case "project_tld":
                guard CreationPlan.validDomain(value) else { throw invalid }
            case "nodejs_version":
                guard value.range(of: #"^(?:[0-9]{1,3}(?:\.[0-9]{1,3}){0,2}|auto|engine)$"#, options: .regularExpression) != nil,
                      !["auto", "engine"].contains(value) || capabilities.flags.contains("nodejs-root") else { throw invalid }
            case "composer_version":
                guard value.range(of: #"^(?:[0-9]+(?:\.[0-9]+){0,2}|stable|preview|snapshot)?$"#, options: .regularExpression) != nil else { throw invalid }
            default: break
            }
        }
        return value
    }
}

public struct EnvironmentDraft: Sendable, Equatable {
    public var edits: [String: String] = [:]
    public var resets: Set<String> = []
    public init() {}
    public var isEmpty: Bool { edits.isEmpty && resets.isEmpty }

    public mutating func set(_ value: String, field: String, original: String) {
        resets.remove(field)
        edits[field] = value == original ? nil : value
    }

    public mutating func reset(_ field: String) {
        edits.removeValue(forKey: field)
        resets.insert(field)
    }
}

public struct EnvironmentSnapshot: Sendable {
    public static let overrideName = "config.zz-dockyard.yaml"
    public let files: [URL: Data]
    public let managed: URL
    public let effective: [String: String]
    public let sources: [String: [String]]
    public let editable: Set<String>
    public let customFiles: [String]
    public let database: String
    public let managedValues: [String: String]
}

public struct EnvironmentHistoryEntry: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var date = Date()
    public let changes: [String]
    public let previous: Data?
    public let restart: Bool
    public let result: String

    public init(id: UUID = UUID(), date: Date = Date(), changes: [String], previous: Data?, restart: Bool, result: String) {
        self.id = id
        self.date = date
        self.changes = changes
        self.previous = previous
        self.restart = restart
        self.result = result
    }
}

public struct EnvironmentHistory: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    private func location(_ project: Project) -> URL {
        let identifier = SHA256.hash(data: Data(project.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: identifier + ".json")
    }

    public func entries(_ project: Project) throws -> [EnvironmentHistoryEntry] {
        let file = location(project)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([EnvironmentHistoryEntry].self, from: Data(contentsOf: file))
    }

    public func append(_ entry: EnvironmentHistoryEntry, project: Project, retention: Int) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let entries = [entry] + (try entries(project)).filter { $0.id != entry.id }
        try EnvironmentFiles.write(try JSONEncoder().encode(Array(entries.prefix(max(1, min(retention, 50))))), to: location(project))
    }
}

public enum EnvironmentFiles {
    public static func read(_ file: URL) throws -> Data {
        let attributes = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard attributes.isSymbolicLink != true, attributes.isRegularFile == true, (attributes.fileSize ?? Int.max) <= 1_000_000 else {
            throw DockyardError("Configuration file cannot be read safely.", detail: file.lastPathComponent)
        }
        return try Data(contentsOf: file)
    }

    public static func write(_ data: Data?, to file: URL) throws {
        let fm = FileManager.default
        if let data {
            let stage = file.deletingLastPathComponent().appending(path: ".dockyard-" + UUID().uuidString)
            defer { try? fm.removeItem(at: stage) }
            guard fm.createFile(atPath: stage.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw DockyardError("Could not stage the configuration write.")
            }
            guard rename(stage.path, file.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else if fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
    }

    static func projectDirectory(_ project: Project) throws -> URL {
        let directory = project.config.deletingLastPathComponent()
        let root = project.root.resolvingSymlinksInPath()
        guard directory.resolvingSymlinksInPath().path == root.appending(path: ".ddev").path,
              try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw DockyardError("Dockyard cannot edit a redirected .ddev directory.")
        }
        return directory
    }

    static func configurationFiles(in directory: URL, global: Bool = false) throws -> [URL] {
        let prefix = global ? "global_config" : "config"
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
            let name = $0.lastPathComponent
            return name == prefix + ".yaml" || name.hasPrefix(prefix + ".") && $0.pathExtension == "yaml"
                || !global && name.hasPrefix("docker-compose.") && $0.pathExtension == "yaml"
        }.map { URL(fileURLWithPath: $0.path, isDirectory: false).standardizedFileURL }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

public struct EnvironmentService: Sendable {
    public let cli: DDEV
    public init(_ cli: DDEV) { self.cli = cli }

    public func output(_ args: [String], for project: Project, on endpoint: LocalDockerEndpoint,
                       timeout: TimeInterval? = 30) async throws -> String {
        try await cli.runner.structured(cli.command(["--skip-hooks"] + args, root: project.root, endpoint: endpoint,
                                                    timeout: timeout, sensitive: true))
    }

    public func yaml(_ data: Data) async throws -> [String: Any] {
        // Use macOS's YAML parser in safe mode. Complex inputs unsupported by Psych fail closed.
        var command = Command(URL(fileURLWithPath: "/usr/bin/ruby"), ["--disable-gems", "-rpsych", "-rjson", "-e",
            "x = Psych.safe_load(STDIN.read, aliases: false) || {}; abort unless x.is_a?(Hash); puts JSON.generate(x)"], sensitive: true)
        command.input = data
        do {
            let json = try await cli.runner.structured(command)
            guard let mapping = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            return mapping
        } catch { throw DockyardError("A DDEV configuration could not be parsed safely.", detail: "Inspect the YAML in the external editor.") }
    }

    public func load(_ project: Project, capabilities: CreationCapabilities, endpoint: LocalDockerEndpoint? = nil) async throws -> EnvironmentSnapshot {
        let local: LocalDockerEndpoint
        if let endpoint { local = endpoint } else { local = try await cli.docker.requireLocal() }
        _ = try await cli.verify(project, endpoint: local)
        let directory = try EnvironmentFiles.projectDirectory(project)
        let managed = URL(fileURLWithPath: directory.appending(path: EnvironmentSnapshot.overrideName).path, isDirectory: false).standardizedFileURL
        let info = try await output(["version", "-j"], for: project, on: local)
        let raw = ProjectJSON.objects(info).last?["raw"] as? [String: Any]
        let global = ProjectJSON.text(raw?["global-ddev-dir"])
        guard global.hasPrefix("/") else { throw DockyardError("DDEV did not report its global configuration directory.") }
        let globalDirectory = URL(fileURLWithPath: global, isDirectory: true)
        let globalFiles = try EnvironmentFiles.configurationFiles(in: globalDirectory, global: true)
        let localFiles = try EnvironmentFiles.configurationFiles(in: directory)
        guard localFiles.contains(where: { $0.path == project.config.path }) else { throw DockyardError("DDEV configuration is missing.") }
        let paths = globalFiles + localFiles
        guard paths.count <= 100 else { throw DockyardError("There are too many configuration files to check safely.") }
        let files = try Dictionary(uniqueKeysWithValues: paths.map { ($0, try EnvironmentFiles.read($0)) })
        let text = try await output(["utility", "configyaml", "--full-yaml"], for: project, on: local)
        let processed = try await yaml(Data(text.utf8))
        let configured = processed["database"] as? [String: Any] ?? [:]
        let database = [ProjectJSON.text(configured["type"]), ProjectJSON.text(configured["version"])].filter { !$0.isEmpty }.joined(separator: ":")
        let fields = EnvironmentField.all
        let effective = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.decode(processed[$0.id])) })
        var editable = Set(fields.filter { capabilities.flags.contains($0.flag) && ($0.kind != .choice || !$0.choices(capabilities).isEmpty) }.map(\.id))
        var sources: [String: [String]] = [:]
        var managedValues: [String: String] = [:]
        for file in paths where !file.lastPathComponent.hasPrefix("docker-compose.") {
            guard let data = files[file] else { continue }
            let config = try await yaml(data)
            for key in config.keys { sources[key, default: []].append(file.lastPathComponent) }
            if file == managed {
                guard data.starts(with: Self.marker), config["override_config"] as? Bool == true,
                      Set(config.keys).subtracting(["override_config"]).isSubset(of: Set(fields.map(\.id))) else {
                    throw DockyardError("The Dockyard override contains external changes.", detail: "Open the raw viewer and move custom settings to their own override file.")
                }
                for field in fields where config[field.id] != nil { managedValues[field.id] = field.decode(config[field.id]) }
            } else if localFiles.contains(file), file.lastPathComponent > managed.lastPathComponent {
                editable.subtract(config.keys)
            }
        }
        let custom = try ["php", "nginx", "apache", "nginx_full", "apache_full", "mysql", "postgres", "db-build"]
            .flatMap { name -> [String] in
                let subdirectory = directory.appending(path: name)
                guard FileManager.default.fileExists(atPath: subdirectory.path) else { return [] }
                if try subdirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { return [name + " (symlink)"] }
                return try FileManager.default.contentsOfDirectory(atPath: subdirectory.path)
                    .filter { file in
                        guard !file.hasPrefix(".") else { return false }
                        // DDEV scaffolds reference files that become active only after being renamed.
                        if ["mysql", "postgres", "db-build"].contains(name) {
                            return file != "README.txt" && !file.hasSuffix(".example")
                        }
                        return true
                    }.sorted().map { name + "/" + $0 }
            } + localFiles.filter { $0.lastPathComponent.hasPrefix("docker-compose.") }.map(\.lastPathComponent)
        return EnvironmentSnapshot(files: files, managed: managed, effective: effective, sources: sources,
                                   editable: editable, customFiles: custom, database: database, managedValues: managedValues)
    }

    public static let marker = Data("# Managed by Dockyard. Put custom overrides in a separate config file.\n".utf8)

    public static func filesChanged(_ snapshot: EnvironmentSnapshot) -> Bool {
        let local = snapshot.managed.deletingLastPathComponent()
        let global = Set(snapshot.files.keys.map { $0.deletingLastPathComponent() }).subtracting([local])
        guard let projectFiles = try? EnvironmentFiles.configurationFiles(in: local) else { return true }
        var paths = projectFiles
        for folder in global {
            guard let files = try? EnvironmentFiles.configurationFiles(in: folder, global: true) else { return true }
            paths += files
        }
        return Set(paths) != Set(snapshot.files.keys) || paths.contains { (try? EnvironmentFiles.read($0)) != snapshot.files[$0] }
    }

    public static func managedSettings(_ data: Data?) throws -> [String: String] {
        guard let data else { return [:] }
        guard data.starts(with: marker),
              let values = try JSONSerialization.jsonObject(with: Data(data.dropFirst(marker.count))) as? [String: Any],
              Set(values.keys).subtracting(["override_config"]).isSubset(of: Set(EnvironmentField.all.map(\.id))) else {
            throw DockyardError("This history entry cannot be restored safely.")
        }
        return Dictionary(uniqueKeysWithValues: EnvironmentField.all.compactMap { field in
            values[field.id].map { (field.id, field.decode($0)) }
        })
    }

    public func proposal(_ draft: EnvironmentDraft, baseline: EnvironmentSnapshot, project: Project,
                         capabilities: CreationCapabilities) throws -> Data? {
        let changed = Set(draft.edits.keys).union(draft.resets)
        guard changed.isSubset(of: baseline.editable), draft.resets.isSubset(of: Set(baseline.managedValues.keys)) else {
            throw DockyardError("One of these settings cannot be changed by Dockyard.")
        }
        var result: [String: Any] = [:]
        if let bytes = baseline.files[baseline.managed] {
            // The owned file is YAML with a JSON mapping emitted by Dockyard.
            guard bytes.starts(with: Self.marker),
                  let contents = try JSONSerialization.jsonObject(with: Data(bytes.dropFirst(Self.marker.count))) as? [String: Any] else {
                throw DockyardError("The Dockyard override was edited externally.")
            }
            result = contents
        }
        for field in EnvironmentField.all {
            if let value = draft.edits[field.id] {
                result[field.id] = try field.validated(value, capabilities: capabilities, root: project.root)
            } else if draft.resets.contains(field.id) { result.removeValue(forKey: field.id) }
        }
        result.removeValue(forKey: "override_config")
        if result.isEmpty { return nil }
        result["override_config"] = true
        return Self.marker + (try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) + Data("\n".utf8)
    }

    public func apply(_ proposed: Data?, draft: EnvironmentDraft, baseline: EnvironmentSnapshot, project: Project,
                      capabilities: CreationCapabilities, endpoint: LocalDockerEndpoint) async throws -> EnvironmentSnapshot {
        let current = try await load(project, capabilities: capabilities, endpoint: endpoint)
        try Self.requireUnchanged(baseline, current)
        guard proposed != baseline.files[baseline.managed] else { return current }
        guard !Self.filesChanged(current) else { throw DockyardError("Configuration changed before the write. Reload the draft.") }
        try EnvironmentFiles.write(proposed, to: baseline.managed)
        do {
            let updated = try await load(project, capabilities: capabilities, endpoint: endpoint)
            var expected = baseline.files
            expected[baseline.managed] = proposed
            let requested = try EnvironmentField.all.filter { draft.edits[$0.id] != nil }.map { field in
                (field.id, field.decode(try field.validated(draft.edits[field.id] ?? "", capabilities: capabilities, root: project.root)))
            }
            guard updated.files == expected, updated.database == current.database,
                  requested.allSatisfy({ updated.effective[$0.0] == $0.1 }) else {
                throw DockyardError("DDEV did not resolve the proposed settings.", detail: "Check later overrides, supported values and global settings, then reload.")
            }
            return updated
        } catch {
            let unchanged: Bool
            if let proposed { unchanged = (try? EnvironmentFiles.read(baseline.managed)) == proposed }
            else {
                unchanged = !FileManager.default.fileExists(atPath: baseline.managed.path)
                    && (try? FileManager.default.destinationOfSymbolicLink(atPath: baseline.managed.path)) == nil
            }
            if unchanged { try EnvironmentFiles.write(baseline.files[baseline.managed], to: baseline.managed) }
            throw error
        }
    }

    public static func requireUnchanged(_ first: EnvironmentSnapshot, _ second: EnvironmentSnapshot) throws {
        guard first.files == second.files, first.effective == second.effective, first.database == second.database else {
            throw DockyardError("Configuration changed outside Dockyard.", detail: "Review the updated files and reload before applying this draft.")
        }
    }

    public func phpWarning(_ proposed: String, project: Project, endpoint: LocalDockerEndpoint) async -> String? {
        let command = cli.command(["--skip-hooks", "composer", "--no-plugins", "--no-scripts", "prohibits", "php", proposed + ".0", "--locked"],
                                  root: project.root, endpoint: endpoint, timeout: 30, sensitive: true)
        if let result = try? await cli.runner.run(command) {
            let conflicts = (result.stdout + "\n" + result.stderr).split(whereSeparator: \.isNewline)
                .filter { $0.contains("requires php ") || $0.contains("conflicts with php ") }.prefix(6)
            if !conflicts.isEmpty {
                return "Composer constraints for PHP \(proposed).0:\n" + Redactor.clean(conflicts.joined(separator: "\n"))
            }
        }
        return "Dependency compatibility could not be proven for PHP \(proposed). Check Composer’s PHP and extension requirements before restarting."
    }

    public enum XdebugState: String, Sendable { case enabled = "Enabled", disabled = "Disabled", unavailable = "Unavailable", stopped = "Project stopped" }
    public static func xdebugState(_ output: String) -> XdebugState {
        if output.range(of: #"(?i)\bxdebug\s+(?:is\s+)?(?:disabled|off)\b"#, options: .regularExpression) != nil { return .disabled }
        if output.range(of: #"(?i)\bxdebug\s+(?:is\s+)?(?:enabled|on)\b"#, options: .regularExpression) != nil { return .enabled }
        return .unavailable
    }

    public func setXdebug(_ enabled: Bool?, project: Project) async throws -> XdebugState {
        let endpoint = try await cli.docker.requireLocal()
        guard try await cli.verify(project, endpoint: endpoint).status == .running else { return .stopped }
        // DDEV implements xdebug as a web command. Prefixing it with a global flag passes
        // the command name itself as an argument on DDEV 1.25.6.
        func xdebug(_ action: String) async throws -> CommandResult {
            try await cli.runner.checked(cli.command(["xdebug", action], root: project.root, endpoint: endpoint, sensitive: true))
        }
        if let enabled { _ = try await xdebug(enabled ? "on" : "off") }
        let result = try await xdebug("status")
        let state = Self.xdebugState(result.stdout + "\n" + result.stderr)
        if let enabled, state != (enabled ? .enabled : .disabled) { throw DockyardError("The running Xdebug status could not be verified.") }
        return state
    }
}
