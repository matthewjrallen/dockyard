import Foundation

public struct DiagnosticCheck: Identifiable, Sendable {
    public enum Status: String, CaseIterable, Sendable {
        case passed = "Passed", warning = "Warning", error = "Error"
        case unchecked = "Not checked", inapplicable = "Not applicable"
    }
    public var id: String { name }
    public let name: String
    public let status: Status
    public let explanation: String
    public let value: String
    public let resolution: String
    public let details: String

    public init(_ name: String, _ status: Status, _ explanation: String, value: String = "", resolution: String = "", details: String = "") {
        self.name = name
        self.status = status
        self.explanation = explanation
        self.value = Redactor.clean(value)
        self.resolution = resolution
        self.details = Redactor.clean(details)
    }
}

public struct DiagnosticReport: Sendable {
    public let date = Date()
    public let checks: [DiagnosticCheck]
    public let diskUsage: Int64?
    public init(checks: [DiagnosticCheck], diskUsage: Int64?) {
        self.checks = checks
        self.diskUsage = diskUsage
    }
    public var summary: String {
        let errors = checks.filter { $0.status == .error }.count
        let warnings = checks.filter { $0.status == .warning }.count
        return "\(errors) errors, \(warnings) warnings"
    }
}

public struct EnvironmentDiagnostics: Sendable {
    public let service: EnvironmentService
    public init(_ service: EnvironmentService) { self.service = service }

    public static func filesystem(_ project: Project, inspectFiles: Bool) -> ([DiagnosticCheck], Int64?) {
        let fm = FileManager.default
        let root = project.root.resolvingSymlinksInPath()
        let docroot = (try? CreationPlan.docroot(project.documentRoot, in: root))
        let valid = docroot.map { fm.isReadableFile(atPath: $0.path) } ?? false
        var result: [DiagnosticCheck] = [
            .init("Project directory", fm.isReadableFile(atPath: project.root.path) ? .passed : .error, "The project root must be readable.",
                  value: project.root.path, resolution: "Check the volume is mounted and Dockyard can read the directory."),
            .init("Document root", valid ? .passed : .error, "The document root must be inside the project and readable.",
                  value: project.documentRoot, resolution: "Correct the document root in Configuration.")
        ]
        if let bytes = (try? fm.attributesOfFileSystem(forPath: project.root.path)[.systemFreeSize]) as? NSNumber {
            result.append(.init("Available disk space", bytes.int64Value >= 1_000_000_000 ? .passed : .warning,
                                "Available space on the project filesystem.", value: ByteCountFormatter.string(fromByteCount: bytes.int64Value, countStyle: .file),
                                resolution: "Free space for images and database exports if needed."))
        }
        guard inspectFiles, let docroot else {
            return (result + [.init("Filesystem scan", .unchecked, "Enable the optional file scan to inspect links, permissions and backup exposure.")], nil)
        }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .isReadableKey]
        let iterator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var problems: [String] = []
        var bytes: Int64 = 0
        var visited = 0
        while let file = iterator?.nextObject() as? URL {
            visited += 1
            if Task.isCancelled || visited > 100_000 { break }
            let path = file.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: file.lastPathComponent).path
            let relative = path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : file.lastPathComponent
            guard let info = try? file.resourceValues(forKeys: keys) else { problems.append("Inaccessible: " + relative); continue }
            if info.isSymbolicLink == true {
                iterator?.skipDescendants()
                let target = file.resolvingSymlinksInPath().path
                if target.hasPrefix(root.path + "/"), !fm.fileExists(atPath: target) { problems.append("Broken link: " + relative) }
                else if !target.hasPrefix(root.path + "/") { problems.append("Link leaves the project: " + relative) }
                continue
            }
            if info.isReadable == false { problems.append("Unreadable: " + relative) }
            if info.isRegularFile == true {
                bytes += Int64(info.fileSize ?? 0)
                if path.hasPrefix(docroot.path + "/"), SQLFormat.detect(file) != nil { problems.append("SQL backup in document root: " + relative) }
            }
        }
        result.append(.init("Filesystem scan", problems.isEmpty && visited <= 100_000 ? .passed : .warning,
                            visited > 100_000 ? "Checked the first 100,000 visible entries." : "Checked visible files without following symbolic links.",
                            value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
                            resolution: "Move backups outside the document root and fix unreadable paths.",
                            details: problems.prefix(50).joined(separator: "\n")))
        return (result, bytes)
    }

    public func run(_ project: Project, version: String, capabilities: CreationCapabilities, files: Bool, network: Bool,
                    integrity: Bool, lightweight: Bool = false) async -> DiagnosticReport {
        let (filesystem, diskUsage) = await Task.detached(priority: .utility) { Self.filesystem(project, inspectFiles: files) }.value
        var checks = filesystem + [DiagnosticCheck("DDEV version", version.isEmpty ? .warning : .passed, "Installed DDEV version.", value: version)]
        let cli = service.cli
        let endpoint: LocalDockerEndpoint
        do {
            endpoint = try await cli.docker.requireLocal()
            _ = try await cli.docker.info(endpoint)
            checks.append(.init("Docker engine", .passed, "Docker is available through a local socket.", value: endpoint.context))
        } catch {
            checks.append(.init("Docker engine", .error, "A supported Docker engine could not be reached.",
                                resolution: "Start Docker and select a local context."))
            return DiagnosticReport(checks: checks, diskUsage: diskUsage)
        }
        let current = try? await cli.verify(project, endpoint: endpoint)
        let snapshot = try? await service.load(project, capabilities: capabilities, endpoint: endpoint)
        checks.append(.init("DDEV configuration", snapshot == nil ? .error : .passed, "DDEV must process the project's configuration and overrides.",
                            value: snapshot?.effective["php_version"] ?? "", resolution: "Open Configuration and inspect the YAML and overrides."))
        checks.append(.init("Project status", current?.status == .running ? .passed : .warning, "Current project status.",
                            value: current?.status.rawValue ?? "Unavailable", resolution: "Use the project logs if startup failed."))
        if let snapshot {
            let phpFiles = snapshot.customFiles.filter { $0.hasPrefix("php/") }
            checks.append(.init("Custom PHP files", phpFiles.isEmpty ? .inapplicable : .warning,
                                "PHP overrides may affect extensions and compatibility.", details: phpFiles.joined(separator: "\n")))
        }
        if let current, current.status == .stopped, let snapshot {
            let explicit = ["host_webserver_port", "host_https_port", "host_db_port"].compactMap {
                snapshot.effective[$0].flatMap(Int.init)
            }.filter { (1...65535).contains($0) }
            if !explicit.isEmpty {
                var listeners: [Int] = []
                for port in Set(explicit).sorted() {
                    let command = Command(URL(fileURLWithPath: "/usr/sbin/lsof"),
                        ["-nP", "-a", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp"], timeout: 5)
                    if let result = try? await service.cli.runner.run(command), result.exitCode == 0, result.stdout.contains("p") {
                        listeners.append(port)
                    }
                }
                checks.append(.init("Direct port conflicts", listeners.isEmpty ? .passed : .warning,
                                    "Checked for visible listeners on explicitly configured direct ports.",
                                    value: listeners.map(String.init).joined(separator: ", "), resolution: "Free those ports or select different direct ports."))
            }
        }
        guard current?.status == .running else {
            checks += [DiagnosticCheck("Runtime checks", .unchecked, "Start the project to check containers, PHP, Composer and Xdebug."),
                       DiagnosticCheck("WordPress", project.isWordPress ? .unchecked : .inapplicable, "WordPress requires a running project.")]
            return DiagnosticReport(checks: checks, diskUsage: diskUsage)
        }
        for name in ["web", "db"] {
            let container = try? await cli.docker.service(name, project: project, endpoint: endpoint)
            let state: String?
            if let container {
                state = try? await cli.docker.run(["inspect", "--format", "{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}", container.Id],
                                                  on: endpoint).trimmingCharacters(in: .whitespacesAndNewlines)
            } else { state = nil }
            checks.append(.init("\(name.capitalized) container", ["healthy", "running"].contains(state ?? "") ? .passed : .warning,
                                "State of the verified project container.", value: state ?? "Unavailable", resolution: "View the service logs."))
        }
        let php = try? await service.output(["exec", "php", "-r", "echo PHP_VERSION;"], for: project, on: endpoint)
        let expected = snapshot?.effective["php_version"] ?? project.php
        let matches = php.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(expected + ".") } ?? false
        checks.append(.init("PHP runtime", matches ? .passed : .warning, "Compare the running PHP version with the configured version.",
                            value: php ?? "Unavailable", resolution: "Review the configuration and restart if changes are pending."))
        let xdebug = (try? await service.setXdebug(nil, project: project)) ?? .unavailable
        checks.append(.init("Xdebug", xdebug == .unavailable ? .unchecked : .passed, "Runtime debugger status.", value: xdebug.rawValue))
        if lightweight {
            checks.append(.init("Composer and WordPress", .unchecked, "Run full diagnostics for application checks."))
            return DiagnosticReport(checks: checks, diskUsage: diskUsage)
        }
        let composerPath = snapshot?.effective["composer_root"].flatMap { $0.isEmpty ? nil : $0 } ?? project.documentRoot
        let composerRoot = (try? CreationPlan.docroot(composerPath, in: project.root)) ?? project.root
        let hasComposer = [project.root, composerRoot].contains { FileManager.default.fileExists(atPath: $0.appending(path: "composer.lock").path) }
        if hasComposer {
            let output = try? await cli.runner.run(cli.command(["--skip-hooks", "composer", "--no-plugins", "--no-scripts", "check-platform-reqs", "--lock"],
                                                               root: project.root, endpoint: endpoint, timeout: 45, sensitive: true))
            checks.append(.init("Composer platform requirements", output?.exitCode == 0 ? .passed : .warning,
                                "Compares the lock file with actual PHP and installed extensions.",
                                resolution: "Review PHP and extension requirements in composer.lock.",
                                details: output.map { $0.stdout + "\n" + $0.stderr } ?? "Composer check unavailable."))
        } else {
            checks.append(.init("Composer platform requirements", .unchecked, "A lock file was not found in the project or document root."))
        }
        if project.isWordPress { checks += await wordpress(project, integrity: integrity) }
        else { checks.append(.init("WordPress", .inapplicable, "This is not a WordPress project.")) }
        if network, let website = current?.primaryURL, let host = website.host, CreationPlan.validDomain(host) {
            let lookup = try? await cli.runner.checked(Command(URL(fileURLWithPath: "/usr/bin/dscacheutil"), ["-q", "host", "-a", "name", host], timeout: 8))
            checks.append(.init("Hostname resolution", lookup?.stdout.contains("ip_address:") == true ? .passed : .warning,
                                "Check host resolution without visiting the site.", value: host))
            for scheme in ["http", "https"] {
                let portKey = scheme == "http" ? "router_http_port" : "router_https_port"
                let configuredPort = snapshot?.effective[portKey]
                let port = configuredPort.flatMap(Int.init) ?? (website.scheme == scheme ? website.port : nil) ?? (scheme == "http" ? 80 : 443)
                guard (1...65535).contains(port) else { continue }
                let command = Command(URL(fileURLWithPath: "/usr/bin/curl"),
                    ["--head", "--silent", "--show-error", "--max-time", "5", "--noproxy", "*", "--resolve", "\(host):\(port):127.0.0.1",
                     "\(scheme)://\(host):\(port)/"], timeout: 8)
                let response = try? await cli.runner.structured(command)
                let statusLine = response?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                let statusCode = statusLine.split(separator: " ").dropFirst().first.flatMap { Int($0) }
                let status: DiagnosticCheck.Status = statusCode.map { $0 >= 500 ? .error : $0 >= 400 ? .warning : .passed } ?? .warning
                checks.append(.init(scheme.uppercased() + " on localhost", status,
                                    "Probe the local router without following redirects.", value: statusLine,
                                    resolution: "Check the router port, hostname and local certificate trust."))
            }
        } else {
            checks.append(.init("Network connectivity", .unchecked, "Network probes are optional."))
        }
        return DiagnosticReport(checks: checks, diskUsage: diskUsage)
    }

    private func wordpress(_ project: Project, integrity: Bool) async -> [DiagnosticCheck] {
        let wordPress = WordPress(ddev: service.cli)
        let options = try? await wordPress.details(project)
        var checks: [DiagnosticCheck] = [.init("WordPress and database", options == nil ? .warning : .passed,
                "Check whether the local installation can read its verified DDEV database.",
                resolution: "Review wp-config.php and DDEV database integration.")]
        if let options {
            let hosts = Set((project.hostnames + [project.primaryURL?.host ?? ""]).map { $0.lowercased() })
            for (option, url) in [("home", options.home), ("siteurl", options.site)] {
                let host = ProjectJSON.webURL(url)?.host?.lowercased()
                checks.append(.init("WordPress \(option)", host.map(hosts.contains) == true ? .passed : .warning,
                                    "Compare the saved URL hostname with the local project hostnames.", value: host ?? "Unavailable",
                                    resolution: "Confirm that this local site's URL is intentional. Use WordPress tools if it needs changing."))
            }
            let themes = try? await wordPress.components(project, kind: "theme")
            checks.append(.init("WordPress active theme", themes?.contains(where: { $0.name == options.theme }) == true ? .passed : .warning,
                                "Check that WP-CLI can see the active theme.", resolution: "Inspect the configured theme directory."))
            let debugging = try? await wordPress.environmentDebugSetting(project)
            checks.append(.init("WordPress debugging", debugging == nil ? .unchecked : .passed, "Read the static WP_DEBUG setting.",
                                value: debugging?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Runtime setting unknown"))
        }
        let configs = [project.root, (try? CreationPlan.docroot(project.documentRoot, in: project.root)) ?? project.root]
        let config = configs.compactMap { directory -> String? in
            guard let data = try? EnvironmentFiles.read(directory.appending(path: "wp-config.php")) else { return nil }
            return String(data: data, encoding: .utf8)
        }.first
        if let config {
            let hooked = config.contains("wp-config-ddev.php")
            checks.append(.init("WordPress configuration", .passed, "Found readable wp-config.php.",
                                value: hooked ? "DDEV configuration reference found" : "No direct DDEV configuration reference"))
            let expression = try? NSRegularExpression(pattern: #"(?m)^\s*define\s*\(\s*['"](DB_(?:NAME|USER|HOST|PASSWORD))['"]"#)
            let matches = expression?.matches(in: config, range: NSRange(config.startIndex..., in: config)) ?? []
            let constants = matches.compactMap { Range($0.range(at: 1), in: config).map { String(config[$0]) } }
            let repeated = Dictionary(grouping: constants, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            if !repeated.isEmpty {
                checks.append(.init("Repeated database constants", .warning, "Static inspection found repeated definitions. Conditional PHP can make these intentional.",
                                    value: repeated.joined(separator: ", "), resolution: "Review the definitions and the verified runtime database status."))
            }
        } else {
            checks.append(.init("WordPress configuration", .unchecked, "No readable wp-config.php in the usual paths. Framework layouts can load it elsewhere."))
        }
        var integrityStatus: DiagnosticCheck.Status = .unchecked
        if integrity, options != nil {
            do { try await wordPress.verifyCoreIntegrity(project); integrityStatus = .passed }
            catch { integrityStatus = .warning }
        }
        checks.append(.init("WordPress core integrity", integrityStatus, "Compare core files with official WordPress checksums when requested.",
                            resolution: "Review customisations before replacing any files."))
        return checks
    }
}
