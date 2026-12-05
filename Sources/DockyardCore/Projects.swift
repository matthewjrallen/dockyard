import Foundation

public enum ProjectStatus: String, CaseIterable, Sendable {
    case running = "Running", stopped = "Stopped", starting = "Starting", stopping = "Stopping"
    case restarting = "Restarting", error = "Error", unavailable = "Unavailable", unknown = "Unknown"

    public init(ddev: String) {
        let value = ddev.lowercased()
        if value == "running" || value == "healthy" { self = .running }
        else if value == "stopped" || value == "paused" || value == "exited" || value == "created" || value.contains("not running") { self = .stopped }
        else if value.contains("restart") { self = .restarting }
        else if value.contains("start") { self = .starting }
        else if value.contains("stop") { self = .stopping }
        else if value.contains("missing") || value.contains("not found") { self = .unavailable }
        else if value.contains("error") || value.contains("unhealthy") || value.contains("fail") { self = .error }
        else { self = .unknown }
    }
}

public struct Project: Identifiable, Hashable, Sendable {
    public var id: String { root.path }
    public let name: String
    public let root: URL
    public let type: String
    public var status: ProjectStatus
    public var statusDetail: String
    public var primaryURL: URL?
    public var documentRoot: String
    public var php: String
    public var databaseType: String
    public var databaseVersion: String
    public var node: String
    public var webserver: String
    public var hostnames: [String]
    public var services: [String]
    public var xdebug: String
    public var databaseConnection: [String: String]
    public var mailpit: URL?
    public var databaseLabel: String { [databaseType, databaseVersion].filter { !$0.isEmpty }.joined(separator: " ") }
    public var config: URL { root.appending(path: ".ddev/config.yaml") }

    public var isWordPress: Bool {
        if ["wordpress", "wp-bedrock", "bedrock"].contains(type.lowercased()) { return true }
        let doc = root.appending(path: documentRoot)
        return ["wp-config.php", "wp/wp-load.php", "wp-load.php", "config/application.php", "web/wp/wp-load.php"].contains { path in
            FileManager.default.fileExists(atPath: root.appending(path: path).path)
                || FileManager.default.fileExists(atPath: doc.appending(path: path).path)
        }
    }

    public init(name: String, root: URL, type: String, status: ProjectStatus,
                statusDetail: String = "", primaryURL: URL? = nil, documentRoot: String = "",
                php: String = "", databaseType: String = "", databaseVersion: String = "",
                node: String = "", webserver: String = "", hostnames: [String] = [], services: [String] = [],
                xdebug: String = "", databaseConnection: [String: String] = [:], mailpit: URL? = nil) {
        self.name = name
        self.root = root
        self.type = type
        self.status = status
        self.statusDetail = statusDetail
        self.primaryURL = primaryURL
        self.documentRoot = documentRoot
        self.php = php
        self.databaseType = databaseType
        self.databaseVersion = databaseVersion
        self.node = node
        self.webserver = webserver
        self.hostnames = hostnames
        self.services = services
        self.xdebug = xdebug
        self.databaseConnection = databaseConnection
        self.mailpit = mailpit
    }

    public mutating func fillConfiguredVersions(from other: Project) {
        if php.isEmpty { php = other.php }
        if databaseType.isEmpty { databaseType = other.databaseType }
        if databaseVersion.isEmpty { databaseVersion = other.databaseVersion }
    }
}

public enum ProjectJSON {
    public static func list(_ output: String) throws -> [Project] {
        let envelopes = objects(output)
        guard let rows = envelopes.compactMap({ $0["raw"] as? [Any] }).last else {
            throw DockyardError("DDEV did not return a project list in its expected JSON format.", detail: "Run ddev list -j to check the installed version.")
        }
        return rows.compactMap { row in
            (row as? [String: Any]).flatMap(project)
        }
    }

    public static func describe(_ output: String) throws -> Project {
        guard let value = objects(output).compactMap({ $0["raw"] as? [String: Any] }).compactMap(project).last else {
            throw DockyardError("DDEV did not return the selected project in its expected JSON format.")
        }
        return value
    }

    public static func objects(_ output: String) -> [[String: Any]] {
        if let object = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] { return [object] }
        return output.split(whereSeparator: \.isNewline).compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    public static func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    public static func webURL(_ value: String) -> URL? {
        guard let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func project(_ item: [String: Any]) -> Project? {
        let name = text(item["name"])
        let path = NSString(string: text(item["approot"] ?? item["shortroot"])).expandingTildeInPath
        guard !name.isEmpty, path.hasPrefix("/") else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let status = FileManager.default.isReadableFile(atPath: root.appending(path: ".ddev/config.yaml").path)
            ? ProjectStatus(ddev: text(item["status"])) : .unavailable
        let db = item["dbinfo"] as? [String: Any] ?? [:]
        let connection = ["host", "dbname", "username", "dbPort", "published_port"].reduce(into: [String: String]()) {
            let value = text(db[$1])
            if ["dbPort", "published_port"].contains($1) {
                if let port = Int(value), (1...65_535).contains(port) { $0[$1] = value }
            } else if !value.isEmpty { $0[$1] = value }
        }
        let hostnames = item["hostnames"] as? [String] ?? []
        let primary = [item["primary_url"], item["primaryURL"]].compactMap { webURL(text($0)) }.first
        let urls = ([text(item["httpsurl"]), text(item["httpurl"])] + (item["urls"] as? [String] ?? [])).compactMap(webURL)
        let website = if let primary {
            primary.scheme == "http" ? urls.first { $0.scheme == "https" && $0.host == primary.host
                && $0.path == primary.path && $0.query == primary.query } ?? primary : primary
        } else { urls.first { $0.scheme == "https" } ?? urls.first }
        return Project(name: name, root: root, type: text(item["type"]), status: status,
                       statusDetail: text(item["status_desc"]), primaryURL: website,
                       documentRoot: text(item["docroot"]), php: text(item["php_version"]),
                       databaseType: text(item["database_type"]), databaseVersion: text(item["database_version"]),
                       node: text(item["nodejs_version"]), webserver: text(item["webserver_type"]), hostnames: hostnames,
                       services: (item["services"] as? [String: Any] ?? [:]).keys.sorted(),
                       xdebug: text(item["xdebug_enabled"] ?? item["xdebug_status"]), databaseConnection: connection,
                       mailpit: webURL(text(item["mailpit_https_url"])) ?? webURL(text(item["mailpit_url"])))
    }
}

public enum Executables {
    public static func find(_ name: String, override: String = "", path: String? = nil) -> URL? {
        let searchPath = path ?? CommandEnvironment.standard()["PATH"] ?? ""
        let paths = override.isEmpty
            ? searchPath.split(separator: ":").filter { $0.hasPrefix("/") }.map { String($0) + "/" + name }
            : [NSString(string: override).expandingTildeInPath]
        return paths.first {
            $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0)
                && ((try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true)
        }.map { URL(fileURLWithPath: $0) }
    }
}

public enum Lifecycle: String, Sendable {
    case start, stop, restart
    public var progress: ProjectStatus {
        switch self { case .start: .starting; case .stop: .stopping; case .restart: .restarting }
    }
}

public struct DDEV: Sendable {
    public let executable: URL
    public let docker: Docker
    public let runner: any CommandRunning
    public init(executable: URL, docker: Docker, runner: any CommandRunning) {
        self.executable = executable
        self.docker = docker
        self.runner = runner
    }

    public func command(_ arguments: [String], root: URL? = nil, endpoint: LocalDockerEndpoint,
                        timeout: TimeInterval? = 30, outputFile: URL? = nil, sensitive: Bool = false) -> Command {
        let additionalPath = docker.executable.deletingLastPathComponent().path
        var env = endpoint.environment
        // DDEV shells out to docker; keep the verified executable's directory ahead of Finder's PATH.
        env["PATH"] = additionalPath + ":" + (env["PATH"] ?? "")
        return Command(executable, arguments, directory: root, environment: env, timeout: timeout,
                       outputFile: outputFile, sensitive: sensitive)
    }

    public func list() async throws -> [Project] {
        let endpoint = try await docker.requireLocal()
        return try await ProjectJSON.list(runner.structured(command(["list", "-j"], endpoint: endpoint)))
    }

    public func inspect(root: URL, endpoint: LocalDockerEndpoint) async throws -> Project {
        guard FileManager.default.isReadableFile(atPath: root.appending(path: ".ddev/config.yaml").path) else {
            throw DockyardError("The project’s .ddev/config.yaml is missing or inaccessible.", detail: root.path)
        }
        return try await ProjectJSON.describe(runner.structured(command(["describe", "-j"], root: root, endpoint: endpoint)))
    }

    public func verify(_ project: Project, endpoint: LocalDockerEndpoint) async throws -> Project {
        let current = try await inspect(root: project.root, endpoint: endpoint)
        guard current.name == project.name, current.root == project.root, current.status != .unavailable else {
            throw DockyardError("The DDEV project identity changed.", detail: "Refresh the workspace to confirm its name and directory.")
        }
        return current
    }

    public func perform(_ action: Lifecycle, project: Project) async throws -> CommandResult {
        let endpoint = try await docker.requireLocal()
        return try await perform(action, project: project, endpoint: endpoint)
    }

    public func perform(_ action: Lifecycle, project: Project, endpoint: LocalDockerEndpoint) async throws -> CommandResult {
        _ = try await verify(project, endpoint: endpoint)
        return try await runner.checked(command([action.rawValue], root: project.root, endpoint: endpoint, timeout: nil))
    }

    public func logs(_ project: Project, service: String) async throws -> String {
        let endpoint = try await docker.requireLocal()
        let verified = try await verify(project, endpoint: endpoint)
        guard (["web", "db"] + verified.services).contains(service) else { throw DockyardError("Unknown DDEV service.") }
        let result = try await runner.checked(command(["logs", "--service=" + service, "--tail=250"], root: project.root, endpoint: endpoint))
        return [result.stdout, result.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}


public enum ProjectQuickActions {
    public static func openInEditor(_ project: Project, open: (URL) async throws -> Void) async throws {
        try await open(project.root)
    }

    public static func openWebsite(_ project: Project, confirmStart: (Project) -> Bool,
                                   inspect: () async throws -> Project, start: () async throws -> Project,
                                   open: (URL) async throws -> Void) async throws {
        var current = try await inspect()
        if current.status == .stopped {
            guard confirmStart(project) else { return }
            current = try await start()
        }
        guard current.status == .running else {
            throw DockyardError("The website is unavailable while the project is " + current.status.rawValue.lowercased() + ".")
        }
        guard let url = current.primaryURL.flatMap({ ProjectJSON.webURL($0.absoluteString) }) else {
            throw DockyardError("DDEV did not report a valid website URL.", detail: "Check the project’s router and hostname configuration.")
        }
        try await open(url)
    }
}
