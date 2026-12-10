import Darwin
import Foundation

public struct LocalDockerEndpoint: Sendable {
    public let context: String
    public let address: String
    public var environment: [String: String] { CommandEnvironment.standard(overrides: ["DOCKER_HOST": address]) }

    public static func validate(context: String, address: String) throws -> Self {
        guard let url = URL(string: address), url.scheme == "unix", (url.host ?? "").isEmpty,
              url.path.hasPrefix("/"), url.query == nil, url.fragment == nil, url.user == nil else {
            throw DockyardError("The Docker context “\(context)” is unsupported.", detail: "Select a local Unix-socket Docker context to use Dockyard.")
        }
        return Self(context: context, address: address)
    }
}

public struct DockerContainer: Identifiable, Sendable {
    public var id: String
    public var name: String
    public var group: String
    public var cpu: Double
    public var memory: Double
    public var network: String
    public var disk: String
}

public struct DockerSnapshot: Sendable {
    public var context: String
    public var version: String
    public var cpuCount: Int
    public var memoryAllocation: Double
    public var running: Int
    public var stopped: Int
    public var containers: [DockerContainer]
    public var ddevCPU: Double { containers.reduce(0) { $0 + $1.cpu } }
    public var ddevMemory: Double { containers.reduce(0) { $0 + $1.memory } }
}

public struct DockerMount: Decodable, Sendable {
    public let Name: String?
    public let Source: String
    public let Destination: String
    public let RW: Bool
    public let `Type`: String
}

public struct DockerInspection: Decodable, Sendable {
    public struct Configuration: Decodable, Sendable {
        public let Labels: [String: String]?
        public let WorkingDir: String?
    }
    public struct Networking: Decodable, Sendable {
        public struct Address: Decodable, Sendable { public let IPAddress: String? }
        public let Networks: [String: Address]?
    }
    public let Id: String
    public let Image: String?
    public let NetworkSettings: Networking?
    public let Config: Configuration
    public let Mounts: [DockerMount]
}

public struct Docker: Sendable {
    public let executable: URL
    public let runner: any CommandRunning
    public let inheritedHost: String?
    public let inheritedContext: String?

    public init(executable: URL, runner: any CommandRunning, inherited: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        self.runner = runner
        inheritedHost = inherited["DOCKER_HOST"].flatMap { $0.isEmpty ? nil : $0 }
        inheritedContext = inherited["DOCKER_CONTEXT"].flatMap { $0.isEmpty ? nil : $0 }
    }

    public func requireLocal() async throws -> LocalDockerEndpoint {
        if inheritedContext == nil, let inheritedHost {
            return try LocalDockerEndpoint.validate(context: "DOCKER_HOST", address: inheritedHost)
        }
        let context: String
        if let inheritedContext { context = inheritedContext }
        else {
            context = try await runner.structured(Command(executable, ["context", "show"], timeout: 8))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !context.isEmpty, !context.hasPrefix("-") else { throw DockyardError("Docker did not report a valid context.") }
        let json = try await runner.structured(Command(executable, ["context", "inspect", "--format", "{{json .}}", context], timeout: 8))
        let object = ProjectJSON.objects(json).first
        let endpoints = object?["Endpoints"] as? [String: Any]
        let docker = endpoints?["docker"] as? [String: Any]
        let address = ProjectJSON.text(docker?["Host"])
        return try LocalDockerEndpoint.validate(context: context, address: address)
    }

    public func run(_ arguments: [String], on endpoint: LocalDockerEndpoint, timeout: TimeInterval? = 15) async throws -> String {
        try await runner.structured(Command(executable, arguments, environment: endpoint.environment, timeout: timeout))
    }

    public func info(_ endpoint: LocalDockerEndpoint) async throws -> [String: String] {
        let output = try await run(["info", "--format", "{{json .}}"], on: endpoint)
        guard let item = ProjectJSON.objects(output).first, item["ServerVersion"] != nil else {
            throw DockyardError("Docker did not return engine information.")
        }
        // Only keep the fields used by the app.
        return ["ServerVersion", "NCPU", "MemTotal", "ContainersRunning", "ContainersStopped"].reduce(into: [:]) {
            $0[$1] = ProjectJSON.text(item[$1])
        }
    }

    public func snapshot() async throws -> DockerSnapshot {
        let endpoint = try await requireLocal()
        async let engine = info(endpoint)
        async let metadata = run(["ps", "--no-trunc", "--format", "{{json .}}", "--filter", "label=com.ddev.site-name"], on: endpoint)
        let (info, rows) = try await (engine, metadata)
        var groups: [String: String] = [:]
        for row in ProjectJSON.objects(rows) {
            let labels = ProjectJSON.text(row["Labels"]).split(separator: ",")
            let prefix = "com.ddev.site-name="
            guard let label = labels.first(where: { $0.hasPrefix(prefix) }) else { continue }
            let site = String(label.dropFirst(prefix.count))
            let name = ProjectJSON.text(row["Names"])
            let grouped = site.isEmpty || ["ddev-router", "ddev-ssh-agent"].contains(name) ? "Shared DDEV services" : site
            let id = ProjectJSON.text(row["ID"])
            if !id.isEmpty { groups[id] = grouped }
        }
        for name in ["ddev-router", "ddev-ssh-agent"] {
            // These shared containers predate the site-name label. Verify the DDEV image before including them.
            if let details = try? await run(["ps", "--no-trunc", "--filter", "name=^/" + name + "$", "--format", "{{json .}}"], on: endpoint),
               let item = ProjectJSON.objects(details).first, ProjectJSON.text(item["Names"]) == name,
               ProjectJSON.text(item["Image"]).contains("/ddev-") {
                groups[ProjectJSON.text(item["ID"])] = "Shared DDEV services"
            }
        }
        let stats = groups.isEmpty ? "" : try await run(["stats", "--no-stream", "--no-trunc", "--format", "{{json .}}"] + groups.keys.sorted(), on: endpoint)
        return DockerSnapshot(context: endpoint.context, version: info["ServerVersion"] ?? "",
                              cpuCount: Int(info["NCPU"] ?? "") ?? 0, memoryAllocation: Double(info["MemTotal"] ?? "") ?? 0,
                              running: Int(info["ContainersRunning"] ?? "") ?? 0, stopped: Int(info["ContainersStopped"] ?? "") ?? 0,
                              containers: Self.parseStats(stats, groups: groups))
    }

    public func service(_ service: String, project: Project, endpoint: LocalDockerEndpoint) async throws -> DockerInspection {
        let ids = try await run(["ps", "-q", "--no-trunc", "--filter", "label=com.ddev.site-name=" + project.name,
                                 "--filter", "label=com.docker.compose.service=" + service,
                                 "--filter", "label=com.docker.compose.oneoff=False"], on: endpoint).split(whereSeparator: \.isWhitespace)
        guard ids.count == 1, let id = ids.first, id.allSatisfy(\.isHexDigit), id.count == 64 else {
            throw DockyardError("Dockyard could not identify the running DDEV \(service) container.")
        }
        let json = try await run(["inspect", "--type=container", String(id)], on: endpoint)
        let item = try JSONDecoder().decode([DockerInspection].self, from: Data(json.utf8)).first
        guard let item, item.Id == id, item.Config.Labels?["com.ddev.site-name"] == project.name,
              let root = item.Config.Labels?["com.ddev.approot"],
              URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath() == project.root else {
            throw DockyardError("The DDEV container does not match the selected project directory.")
        }
        return item
    }

    public static func parseStats(_ output: String, groups: [String: String]) -> [DockerContainer] {
        ProjectJSON.objects(output).compactMap { item in
            let id = ProjectJSON.text(item["ID"] ?? item["Container"])
            guard let group = groups[id] else { return nil }
            return DockerContainer(id: id, name: ProjectJSON.text(item["Name"]), group: group,
                                   cpu: Double(ProjectJSON.text(item["CPUPerc"]).replacingOccurrences(of: "%", with: "")) ?? 0,
                                   memory: bytes(String(ProjectJSON.text(item["MemUsage"]).split(separator: "/").first ?? "")),
                                   network: ProjectJSON.text(item["NetIO"]), disk: ProjectJSON.text(item["BlockIO"]))
        }
    }

    public static func bytes(_ value: String) -> Double {
        let number = String(value.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || $0 == "." })
        let unit = value.trimmingCharacters(in: .whitespaces).dropFirst(number.count).trimmingCharacters(in: .whitespaces).lowercased()
        let units: [String: Double] = ["b": 1, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12,
                                      "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776]
        return (Double(number) ?? 0) * (units[unit] ?? 0)
    }
}
