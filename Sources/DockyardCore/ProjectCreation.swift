import Foundation

public enum ProjectSource: String, CaseIterable, Codable, Sendable {
    case scratch = "Start from scratch", existing = "Existing files", archive = "ZIP archive", git = "Git repository"
}

public enum WordPressSetup: String, CaseIterable, Codable, Sendable {
    case fresh = "Install WordPress", download = "Download only", existing = "Use existing WordPress", empty = "Empty environment"
}

public struct CreationPreset: Codable, Equatable, Sendable {
    public var kind = "wordpress"
    public var php = ""
    public var web = ""
    public var database = ""
    public var node = ""
    public var docroot = ""
    public var parent = ""
    public var wordpress = WordPressSetup.fresh
    public var environment: [String: String]?
    public var framework = false
    public var start = true
    public var git = false
    public var ignore = true
    public var backups = true
    public var favourite = false
    public var browser = false
    public var editor = false
    public init() {}
}

public struct CreationCapabilities: Sendable {
    public let types: [String]
    public let php: [String]
    public let databases: [String]
    public let webservers: [String]
    public let performanceModes: [String]
    public let flags: Set<String>
    public let suffix: String?
    public let phpDefault: String?
    public let databaseDefault: String?

    public init(help: String, version: String, suffix: String?) {
        let marker = "project type (one of "
        if let range = help.range(of: marker), let end = help[range.upperBound...].firstIndex(of: ")") {
            types = help[range.upperBound..<end].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else { types = [] }
        flags = Set(help.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("--") }.map {
            String($0.dropFirst(2).prefix { $0.isLetter || $0.isNumber || $0 == "-" })
        })
        // Conservative tested families. Unknown releases use DDEV's own defaults.
        let known = version.range(of: #"\bv?1\.25\.\d+"#, options: .regularExpression) != nil
        php = known ? ["5.6", "7.0", "7.1", "7.2", "7.3", "7.4", "8.0", "8.1", "8.2", "8.3", "8.4", "8.5"] : []
        databases = known ? ["mariadb:10.11", "mariadb:11.4", "mariadb:11.8", "mysql:8.0", "mysql:8.4",
                             "postgres:15", "postgres:16", "postgres:17"] : []
        let webHelp = help.split(whereSeparator: \.isNewline).first { $0.contains("--webserver-type ") } ?? ""
        webservers = ["nginx-fpm", "apache-fpm", "generic"].filter { webHelp.contains($0) }
        let performanceHelp = help.split(whereSeparator: \.isNewline).first { $0.contains("--performance-mode ") } ?? ""
        performanceModes = ["global", "none", "mutagen", "nfs"].filter { performanceHelp.contains("\""+$0+"\"") }
        self.suffix = suffix
        func defaultValue(_ flag: String) -> String? {
            guard let line = help.split(whereSeparator: \.isNewline).first(where: { $0.contains("--" + flag + " ") }),
                  let range = line.range(of: "(default \"") else { return nil }
            return line[range.upperBound...].split(separator: "\"").first.map(String.init)
        }
        phpDefault = defaultValue("php-version")
        databaseDefault = defaultValue("database")
    }

    public static func fetch(_ cli: DDEV) async throws -> Self {
        let endpoint = try await cli.docker.requireLocal()
        _ = try await cli.docker.info(endpoint)
        let runner = cli.runner
        let help = try await runner.structured(cli.command(["config", "--help"], endpoint: endpoint))
        let version = try await runner.structured(cli.command(["--version"], endpoint: endpoint))
        let details = try? await runner.structured(cli.command(["version", "-j"], endpoint: endpoint))
        let raw = details.flatMap { ProjectJSON.objects($0).last?["raw"] as? [String: Any] }
        let path = ProjectJSON.text(raw?["global-ddev-dir"])
        var suffix: String? = "ddev.site"
        if path.hasPrefix("/") {
            let directory = URL(fileURLWithPath: path)
            if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) {
                let configs = files.filter { $0.lastPathComponent == "global_config.yaml" || $0.lastPathComponent.hasPrefix("global_config.") && $0.pathExtension == "yaml" }
                for file in configs.sorted(by: { $0.lastPathComponent == "global_config.yaml" && $1.lastPathComponent != "global_config.yaml" ||
                    $0.lastPathComponent != "global_config.yaml" && $1.lastPathComponent != "global_config.yaml" && $0.lastPathComponent < $1.lastPathComponent }) {
                    guard (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max).map({ $0 < 131_072 }) == true,
                          let value = try? String(contentsOf: file, encoding: .utf8) else { suffix = nil; break }
                    if let line = value.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("project_tld:") }) {
                        let label = line.dropFirst("project_tld:".count).split(separator: "#").first.map(String.init) ?? ""
                        let domain = label.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                        suffix = CreationPlan.validDomain(domain) ? domain : nil
                    }
                }
            }
        } else { suffix = nil }
        return Self(help: help, version: version, suffix: suffix)
    }
}

public struct CreationPlan: Sendable {
    public var name = ""
    public var directory = URL(fileURLWithPath: "/")
    public var source = ProjectSource.scratch
    public var preset = CreationPreset()
    public var archive: URL?
    public var gitURL = ""
    public var gitRef = ""
    public var preserveConfig = false
    public var hostnames = ""
    public var domains = ""
    public var xdebug = false
    public var dump: URL?
    public var version = ""
    public var language = "en_US"
    public var siteTitle = ""
    public var username = "admin"
    public var password = ""
    public var email = ""
    public var prefix = "wp_"
    public var discourageIndexing = true
    public init() {}

    public var type: String { preset.kind == "static" ? "php" : preset.kind }
    public var isWordPress: Bool { ["wordpress", "wp-bedrock"].contains(type) }
    public var installs: Bool { isWordPress && preset.wordpress == .fresh }
    public var needsStart: Bool { preset.start || dump != nil || installs || isWordPress && preset.wordpress == .download || preset.framework }

    public static func slug(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .init(identifier: "en_US_POSIX"))
        let clean = folded.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        return String(clean.prefix(63)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    public static func validDomain(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 253 && name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            $0.count <= 63 && $0.range(of: #"^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?$"#, options: .regularExpression) != nil
        }
    }

    public static func docroot(_ path: String, in root: URL) throws -> URL {
        if path.isEmpty || path == "." { return root }
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !path.contains("\\"), !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw DockyardError("Enter a relative document root inside the project.")
        }
        let resolved = root.resolvingSymlinksInPath().path
        var candidate = root
        for part in pieces {
            candidate.append(path: String(part))
            guard (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
                throw DockyardError("The document root contains a symbolic link.")
            }
        }
        guard candidate.resolvingSymlinksInPath().path.hasPrefix(resolved + "/") else {
            throw DockyardError("The document root leaves the project directory.")
        }
        return candidate
    }

    public static func rejectDuplicate(_ name: String, root: URL, projects: [Project]) throws {
        guard !projects.contains(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.root.resolvingSymlinksInPath().path != root.resolvingSymlinksInPath().path
        }) else { throw DockyardError("DDEV already has a project named \(name). Choose another name.") }
    }

    public func configuration(_ capabilities: CreationCapabilities) throws -> [String] {
        guard name == Self.slug(name), !name.isEmpty, name.first?.isLetter == true else {
            throw DockyardError("Use a project name starting with a letter, with lowercase letters, digits and hyphens.")
        }
        guard capabilities.types.contains(type) else { throw DockyardError("This DDEV version did not advertise the selected project type.") }
        _ = try Self.docroot(preset.docroot, in: directory)
        guard preset.php.isEmpty || capabilities.php.contains(preset.php),
              preset.database.isEmpty || capabilities.databases.contains(preset.database),
              ["", "nginx-fpm", "apache-fpm", "generic"].contains(preset.web),
              preset.web != "generic" || preset.kind == "generic",
              ["", "20", "22", "24", "auto", "engine"].contains(preset.node),
              !isWordPress || !preset.database.hasPrefix("postgres:") else {
            throw DockyardError("Choose a supported PHP, web server, Node.js or database combination.")
        }
        let hosts = Self.labels(hostnames)
        let fqdns = Self.labels(domains)
        guard hosts.allSatisfy({ Self.validDomain($0) && !$0.contains(".") }),
              fqdns.allSatisfy({ Self.validDomain($0) && $0.contains(".") }) else {
            throw DockyardError("Enter valid hostnames and fully qualified domains, separated by commas.")
        }
        var args = ["config", "--auto", "--project-name=" + name, "--project-type=" + type, "--docroot=" + preset.docroot]
        if source != .scratch || isWordPress && type != "wp-bedrock" { args.append("--disable-settings-management") }
        for (key, value) in [("php-version", preset.php), ("webserver-type", preset.web), ("database", preset.database),
                             ("nodejs-version", preset.node), ("additional-hostnames", hosts.joined(separator: ",")),
                             ("additional-fqdns", fqdns.joined(separator: ","))] where !value.isEmpty {
            args.append("--" + key + "=" + value)
        }
        if xdebug { args.append("--xdebug-enabled") }
        for arg in args.dropFirst() {
            let flag = String(arg.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0])
            guard capabilities.flags.contains(flag) else { throw DockyardError("DDEV does not support --" + flag + ".") }
        }
        return args
    }

    public func validate(_ capabilities: CreationCapabilities) throws {
        _ = try configuration(capabilities)
        guard directory.isFileURL, directory.path != "/" else { throw DockyardError("Choose a project folder.") }
        if source == .archive, archive == nil { throw DockyardError("Choose a ZIP archive.") }
        if source == .git { _ = try gitArguments() }
        if let dump, SQLFormat.detect(dump) == nil { throw DockyardError("Choose a SQL or Gzip SQL database file.") }
        if preserveConfig && (dump != nil || installs || preset.framework || isWordPress && preset.wordpress == .download) {
            throw DockyardError("Use the existing DDEV configuration first. Perform migrations and installs from the project afterwards.")
        }
        if installs && dump != nil { throw DockyardError("Choose an existing WordPress installation when importing a database.") }
        if (installs || isWordPress && preset.wordpress == .download) && type == "wordpress" && source != .scratch {
            throw DockyardError("Use the existing WordPress option for imported website files.")
        }
        if type == "wp-bedrock" && (installs || preset.wordpress == .download) && source == .scratch && !preset.framework {
            throw DockyardError("Enable Composer installation to initialise Bedrock.")
        }
        if preset.framework && (source != .scratch || !["wp-bedrock", "laravel"].contains(type)) {
            throw DockyardError("Automatic Composer setup is available for new Bedrock and Laravel directories.")
        }
        if installs {
            guard !siteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  username.range(of: #"^[a-zA-Z0-9_.@-]+$"#, options: .regularExpression) != nil,
                  email.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil,
                  !password.isEmpty, password.utf8.count < 1024, !password.contains(where: \.isNewline), !password.contains("\0"),
                  prefix.range(of: #"^[a-zA-Z0-9_]{1,32}$"#, options: .regularExpression) != nil,
                  type != "wp-bedrock" || prefix == "wp_" else {
                throw DockyardError("Complete the WordPress site title, administrator details and a valid table prefix. Bedrock uses its default prefix.")
            }
        }
        if isWordPress && preset.wordpress == .existing && source == .scratch {
            throw DockyardError("Choose an existing file source for WordPress.")
        }
        if !version.isEmpty, version.range(of: #"^\d+\.\d+(\.\d+)?$"#, options: .regularExpression) == nil {
            throw DockyardError("Enter a numeric WordPress version or leave the field empty for latest.")
        }
        if language.range(of: #"^[a-z]{2,3}(?:_[A-Za-z0-9]+)*$"#, options: .regularExpression) == nil {
            throw DockyardError("Enter a WordPress locale such as en_GB or en_US.")
        }
    }

    public func gitArguments() throws -> [String] {
        let normalized = URLComponents(string: gitURL)
        let scheme = normalized?.scheme?.lowercased()
        let scp = gitURL.range(of: #"^[a-zA-Z0-9_.-]+@[a-zA-Z0-9.-]+:[^\s]+$"#, options: .regularExpression) != nil
        guard !gitURL.contains(where: \.isWhitespace),
              scp || (["https", "ssh"].contains(scheme ?? "") && normalized?.host != nil &&
                      normalized?.password == nil && normalized?.query == nil && normalized?.fragment == nil &&
                      (scheme == "ssh" || normalized?.user == nil)),
              !gitRef.hasPrefix("-"), !gitRef.contains(where: \.isWhitespace) else {
            throw DockyardError("Use an HTTPS or SSH Git URL without embedded credentials and a valid branch or tag.")
        }
        return ["-c", "protocol.ext.allow=never", "-c", "protocol.file.allow=never", "clone"] +
            (gitRef.isEmpty ? [] : ["--branch", gitRef]) + ["--", gitURL]
    }

    private static func labels(_ string: String) -> [String] {
        string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public static func detect(in directory: URL) -> (type: String?, docroot: String?, hasConfig: Bool, composer: Bool) {
        let fm = FileManager.default
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: directory.appending(path: path).path) }
        let bedrock = exists("web/wp/wp-load.php") || exists("config/application.php") && exists("web")
        let roots = ["", "public", "web", "htdocs"]
        let wordpress = roots.first { exists($0.isEmpty ? "wp-load.php" : $0 + "/wp-load.php") }
        let laravel = exists("artisan") && exists("public")
        let docroot = bedrock ? "web" : wordpress ?? (laravel ? "public" : roots.dropFirst().first { exists($0 + "/index.php") || exists($0 + "/index.html") })
        return (bedrock ? "wp-bedrock" : wordpress != nil ? "wordpress" : laravel ? "laravel" : exists("index.html") ? "static" : nil,
                docroot, exists(".ddev/config.yaml"), exists("composer.json"))
    }
}
