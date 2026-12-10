import Darwin
import Foundation

public enum ReplaceMode: String, CaseIterable, Identifiable, Sendable {
    case export = "Export with replacements", local = "Modify local database"
    public var id: Self { self }
}

public enum TableScope: String, CaseIterable, Identifiable, Sendable {
    case prefix = "WordPress prefix", all = "All database tables", selected = "Selected tables"
    public var id: Self { self }
}

public struct Replacement: Equatable, Sendable {
    public var search = ""
    public var replacement = ""
    public var scope = TableScope.prefix
    public var tables = Set<String>()
    public var excludeGUID = true
    public var ignoreCase = false
    public var preserveOtherTables = true
    public init() {}

    public func validate() throws {
        guard !search.isEmpty, search != replacement, search.utf8.count <= 8192, replacement.utf8.count <= 8192,
              !search.hasPrefix("--"), !replacement.hasPrefix("--"), !search.contains("\0"), !replacement.contains("\0") else {
            throw DockyardError("Enter distinct search and replacement values. Search must be present, and values cannot start with two hyphens.")
        }
        if scope == .selected && tables.isEmpty { throw DockyardError("Select at least one table.") }
    }

    public func arguments(tables: [String], dryRun: Bool, exportPath: String? = nil) throws -> [String] {
        try validate()
        guard !tables.isEmpty, tables.allSatisfy({ WPTable.validName($0) }) else { throw DockyardError("No supported tables match the selected scope.") }
        let searchValue = ignoreCase ? NSRegularExpression.escapedPattern(for: search) : search
        let replaceValue = ignoreCase ? replacement.replacingOccurrences(of: #"\\"#, with: #"\\\\"#)
            .replacingOccurrences(of: "$", with: #"\$"#) : replacement
        var args = ["search-replace", searchValue, replaceValue] + tables.sorted() + ["--precise", "--format=table"]
        if excludeGUID { args.append("--skip-columns=guid") }
        if ignoreCase { args += ["--regex", "--regex-flags=i"] }
        if dryRun { args.append("--dry-run") }
        if let exportPath { args.append("--export=" + exportPath) }
        return args
    }
}

public struct WPTable: Codable, Identifiable, Sendable {
    public var name: String
    public var primary: Bool
    public var hasRows: Bool
    public var type: String
    public var id: String { name }
    public static func validName(_ name: String) -> Bool {
        name.range(of: #"^[a-zA-Z0-9_]{1,64}$"#, options: .regularExpression) != nil
    }
}

public struct WPDetails: Codable, Sendable {
    public var version: String
    public var site: String
    public var home: String
    public var admin: String
    public var theme: String
    public var prefix: String
    public var multisite: Bool
}

public struct WPComponent: Decodable, Identifiable, Sendable {
    public var name: String
    public var status: String
    public var version: String
    public var id: String { name }
}

public struct ReplacementCount: Identifiable, Sendable {
    public var table: String
    public var count: Int
    public var id: String { table }
}

public struct ReplacementPreview: Sendable {
    public let projectID: String
    public let request: Replacement
    public let counts: [ReplacementCount]
    public let skipped: [String]
    public let inventory: [String]
    public var total: Int { counts.reduce(0) { $0 + $1.count } }
}

public struct WPExport: Sendable {
    public let bytes: Int64
    public let skipped: [String]
    public let preserved: Bool
}

struct WPSchema: Decodable {
    var prefix: String
    var tables: [WPTable]
    var advanced: Int
}

struct WPSession: Sendable {
    let project: Project
    let endpoint: LocalDockerEndpoint
    let web: String
    let path: String
    let projectDirectory: String
    let ddev: DDEV
    var databaseHost = "db"
    var wpExecutable = "wp"

    func docker(_ args: [String], timeout: TimeInterval? = nil, to output: URL? = nil) async throws -> CommandResult {
        try await ddev.runner.checked(Command(ddev.docker.executable, args, directory: project.root, environment: endpoint.environment,
                                              timeout: timeout, outputFile: output, sensitive: true))
    }

    func exec(_ args: [String], timeout: TimeInterval? = 30, to output: URL? = nil) async throws -> CommandResult {
        try await docker(["exec", "--user", "\(getuid()):\(getgid())", "--workdir", projectDirectory, web] + args, timeout: timeout, to: output)
    }

    func wp(_ args: [String], readOnly: Bool = true, timeout: TimeInterval? = 30) async throws -> String {
        let guardCode = #"""
        WP_CLI::add_hook('after_wp_config_load', static function () {
            $host = getenv('DOCKYARD_DB_HOST');
            if (!defined('DB_HOST') || !in_array(DB_HOST, [$host, $host . ':3306'], true) ||
                !defined('DB_NAME') || DB_NAME !== 'db' || !defined('DB_USER') || DB_USER !== 'db') {
                WP_CLI::error('Dockyard requires the local DDEV db database.');
            }
            $content = defined('WP_CONTENT_DIR') ? WP_CONTENT_DIR : ABSPATH . 'wp-content';
            foreach (['db.php', 'object-cache.php', 'advanced-cache.php'] as $name) {
                if (is_file($content . '/' . $name)) WP_CLI::error('Dockyard cannot verify this WordPress drop-in.');
            }
        });
        """#
        let reads = #"""
        WP_CLI::add_wp_hook('plugins_loaded', static function () {
            // Route transients to WordPress's in-memory cache for this process. The guard above rejects cache drop-ins.
            wp_using_ext_object_cache(true);
            remove_action('init', 'wp_cron');
            remove_action('wp_loaded', '_wp_cron');
            remove_action('shutdown', '_wp_cron');
        }, PHP_INT_MIN);
        WP_CLI::add_wp_hook('query', static function ($sql) {
            if (!preg_match('/^\s*(SELECT|SHOW|DESCRIBE|DESC|EXPLAIN|SET\s+SESSION)\b/i', $sql)) {
                WP_CLI::error('Dockyard blocked a write during a read-only WordPress operation.');
            }
            return $sql;
        }, PHP_INT_MAX);
        """#
        let result = try await exec(["env", "WP_CLI_CONFIG_PATH=/dev/null", "WP_CLI_PACKAGES_DIR=/dev/null",
                                     "DOCKYARD_PROJECT_DIRECTORY=" + projectDirectory,
                                     "PAGER=cat", "DOCKYARD_DB_HOST=" + databaseHost, wpExecutable, "--path=" + path, "--no-color", "--skip-packages",
                                     "--skip-plugins", "--skip-themes", "--exec=" + guardCode + (readOnly ? reads : "")] + args, timeout: timeout)
        guard !result.truncated else { throw DockyardError("WP-CLI returned more output than Dockyard could validate.") }
        return result.stdout
    }

    func schema() async throws -> WPSchema {
        let code = #"""
        global $wpdb;
        $tables = [];
        foreach ($wpdb->get_results('SHOW FULL TABLES', ARRAY_N) as [$name, $type]) {
            $table = '`' . str_replace('`', '``', $name) . '`';
            $primary = $type === 'BASE TABLE' && (bool) $wpdb->get_results("SHOW INDEX FROM $table WHERE Key_name = 'PRIMARY'");
            $has = $type === 'BASE TABLE' && (bool) $wpdb->get_var("SELECT 1 FROM $table LIMIT 1");
            if ($wpdb->last_error) WP_CLI::error('Could not inspect a database table.');
            $tables[] = ['name' => $name, 'type' => $type, 'primary' => $primary, 'hasRows' => $has];
        }
        $advanced = count($wpdb->get_results('SHOW TRIGGERS')) + count($wpdb->get_results('SHOW EVENTS'));
        $advanced += (int) $wpdb->get_var('SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE()');
        if ($wpdb->last_error) WP_CLI::error('Could not inspect database routines.');
        echo json_encode(['prefix' => $wpdb->base_prefix, 'tables' => $tables, 'advanced' => $advanced], JSON_THROW_ON_ERROR);
        """#
        return try await JSONDecoder().decode(WPSchema.self, from: Data(wp(["eval", code]).utf8))
    }
}

public struct WordPress: Sendable {
    public let ddev: DDEV
    public init(ddev: DDEV) { self.ddev = ddev }

    private func session(_ project: Project, endpoint: LocalDockerEndpoint? = nil) async throws -> WPSession {
        let local: LocalDockerEndpoint
        if let endpoint { local = endpoint } else { local = try await ddev.docker.requireLocal() }
        let verified = try await Database(ddev: ddev).verifyTarget(project, endpoint: local)
        guard verified.isWordPress, ["mysql", "mariadb"].contains(verified.databaseType.lowercased()) else {
            throw DockyardError("Dockyard could not verify a MySQL or MariaDB WordPress project.")
        }
        let web = try await ddev.docker.service("web", project: verified, endpoint: local)
        let db = try await ddev.docker.service("db", project: verified, endpoint: local)
        let webNetworks = Set(web.NetworkSettings?.Networks?.keys.map { $0 } ?? [])
        let allowed = Set((db.NetworkSettings?.Networks ?? [:]).compactMap { network, address in
            webNetworks.contains(network) ? address.IPAddress : nil
        }.filter { !$0.isEmpty })
        let resolved = try await ddev.docker.run(["exec", web.Id, "getent", "ahostsv4", "db"], on: local)
        let addresses = Set(resolved.split(whereSeparator: \.isNewline).compactMap { $0.split(whereSeparator: \.isWhitespace).first.map(String.init) })
        guard !addresses.isEmpty, addresses.isSubset(of: allowed) else {
            throw DockyardError("WordPress’s db hostname could not be verified against the project’s database container.")
        }
        let exactMount = web.Mounts.first {
            $0.Type == "bind" && URL(fileURLWithPath: $0.Source, isDirectory: true).resolvingSymlinksInPath() == verified.root
        }?.Destination
        guard let base = exactMount ?? web.Config.WorkingDir, base.hasPrefix("/"), base != "/",
              !verified.documentRoot.hasPrefix("/"), !verified.documentRoot.split(separator: "/").contains("..") else {
            throw DockyardError("The project’s web container working directory could not be resolved.")
        }
        let document = URL(fileURLWithPath: base, isDirectory: true).appending(path: verified.documentRoot)
        let candidates = verified.type == "wp-bedrock"
            ? [document.appending(path: "wp").path, URL(fileURLWithPath: base).appending(path: "web/wp").path, document.path]
            : [document.path, document.appending(path: "wp").path, URL(fileURLWithPath: base).appending(path: "web/wp").path]
        for path in candidates {
            let result = try await ddev.runner.run(Command(ddev.docker.executable, ["exec", web.Id, "test", "-f", path + "/wp-load.php"],
                                                           environment: local.environment, timeout: 8, sensitive: true))
            if result.exitCode == 0 {
                return WPSession(project: verified, endpoint: local, web: web.Id, path: path,
                                 projectDirectory: base, ddev: ddev)
            }
        }
        throw DockyardError("WordPress core could not be found in the web container.", detail: "Check the DDEV document root and that the WordPress files are mounted.")
    }

    public func verifyEnvironment(_ project: Project, endpoint: LocalDockerEndpoint? = nil) async throws {
        _ = try await session(project, endpoint: endpoint).wp(["core", "is-installed"])
    }

    public func environmentDebugSetting(_ project: Project) async throws -> String {
        try await session(project).wp(["config", "get", "WP_DEBUG", "--type=constant"])
    }

    public func verifyCoreIntegrity(_ project: Project) async throws {
        _ = try await session(project).wp(["core", "verify-checksums"], timeout: 90)
    }

    public func details(_ project: Project) async throws -> WPDetails {
        let session = try await session(project)
        let code = #"global $wpdb, $wp_version; echo json_encode(['version'=>$wp_version,'site'=>site_url(),'home'=>home_url(),'admin'=>admin_url(),'theme'=>get_stylesheet(),'prefix'=>$wpdb->base_prefix,'multisite'=>is_multisite()], JSON_THROW_ON_ERROR);"#
        return try await JSONDecoder().decode(WPDetails.self, from: Data(session.wp(["eval", code]).utf8))
    }

    struct IconMetadata: Decodable {
        let themeDirectories: [String]
        let files: [String]
        let url: String?
    }

    func iconMetadata(_ project: Project) async throws -> IconMetadata {
        let session = try await session(project)
        let code = #"""
        $base = realpath(getenv('DOCKYARD_PROJECT_DIRECTORY'));
        $relative = static function ($candidate) use ($base) {
            $resolved = realpath($candidate);
            return $base && $resolved && strpos($resolved, $base . '/') === 0
                ? substr($resolved, strlen($base) + 1) : null;
        };
        $id = (int) get_option('site_icon');
        $files = [];
        if ($id && $base && ($attachment = get_attached_file($id, true))) {
            $sizes = wp_get_attachment_metadata($id)['sizes'] ?? [];
            $candidates = [$attachment];
            foreach ($sizes as $size) {
                if (isset($size['file']) && basename($size['file']) === $size['file']) {
                    $candidates[] = dirname($attachment) . '/' . $size['file'];
                }
            }
            foreach ($candidates as $candidate) {
                if ($file = $relative($candidate)) $files[] = $file;
            }
        }
        $themes = array_map($relative, [get_stylesheet_directory(), get_template_directory()]);
        echo json_encode(['themeDirectories'=>array_values(array_unique(array_filter($themes))),
                          'files'=>$files, 'url'=>$id ? (get_site_icon_url(192) ?: null) : null], JSON_THROW_ON_ERROR);
        """#
        return try await JSONDecoder().decode(IconMetadata.self, from: Data(session.wp(["eval", code], timeout: 12).utf8))
    }

    public func components(_ project: Project, kind: String) async throws -> [WPComponent] {
        guard ["theme", "plugin"].contains(kind) else { throw DockyardError("Unknown WordPress component type.") }
        let session = try await session(project)
        // WP-CLI's automatic admin context can create an authentication session before listing components.
        let args = [kind, "list", "--context=cli", "--skip-update-check", "--format=json", "--fields=name,status,version"]
        return try await JSONDecoder().decode([WPComponent].self, from: Data(session.wp(args).utf8))
    }

    public func utility(_ project: Project, flushCache: Bool) async throws -> String {
        let session = try await session(project)
        return try await session.wp(flushCache ? ["cache", "flush"] : ["rewrite", "flush"], readOnly: false, timeout: nil)
    }

    private func withSession<T>(_ project: Project, backup: URL?, _ work: (WPSession) async throws -> T) async throws -> T {
        if let backup { return try await WordPressBackup(ddev: ddev).withSession(project, backup: backup, work) }
        return try await work(session(project))
    }

    public func tables(_ project: Project, backup: URL? = nil) async throws -> [WPTable] {
        try await withSession(project, backup: backup) { try await $0.schema().tables }
    }

    private func selection(_ request: Replacement, schema: WPSchema) throws -> (transform: [WPTable], unchanged: [WPTable]) {
        try request.validate()
        let matching = schema.tables.filter {
            switch request.scope {
            case .prefix: !$0.name.isEmpty && !schema.prefix.isEmpty && $0.name.hasPrefix(schema.prefix)
            case .all: true
            case .selected: request.tables.contains($0.name)
            }
        }
        let transform = matching.filter { $0.primary && $0.type == "BASE TABLE" && WPTable.validName($0.name) }
        guard !transform.isEmpty else { throw DockyardError("No selected tables have a supported primary key.") }
        let names = Set(transform.map(\.name))
        return (transform, schema.tables.filter { !names.contains($0.name) })
    }

    private func validateFlags(_ session: WPSession, request: Replacement, export: Bool) async throws {
        let result = try await session.exec(["env", "PAGER=cat", "MANPAGER=cat", "WP_CLI_CONFIG_PATH=/dev/null", session.wpExecutable,
                                            "--skip-packages", "--no-color", "help", "search-replace"], timeout: 15)
        let help = result.stdout
        var needed = ["--precise", export ? "--export" : "--dry-run"]
        if request.excludeGUID { needed.append("--skip-columns") }
        if request.ignoreCase { needed += ["--regex", "--regex-flags"] }
        guard needed.allSatisfy(help.contains) else {
            throw DockyardError("The installed WP-CLI does not advertise the required search-and-replace options.", detail: "Check WP-CLI availability and help inside the project’s DDEV web container.")
        }
    }

    public static func parseReport(_ report: String, tables: [String]) throws -> [ReplacementCount] {
        let allowed = Set(tables)
        var counts: [String: Int] = [:]
        for line in report.split(whereSeparator: \.isNewline) {
            let parts = line.replacingOccurrences(of: "|", with: " ").split(whereSeparator: \.isWhitespace)
            if parts.count == 4, allowed.contains(String(parts[0])), let count = Int(parts[2]), count >= 0 {
                counts[String(parts[0]), default: 0] += count
            }
        }
        let summary = try NSRegularExpression(pattern: #"(?im)^(?:Success:\s*)?([0-9]+) replacements? to be made\."#)
        let span = NSRange(report.startIndex..<report.endIndex, in: report)
        guard let matched = summary.firstMatch(in: report, range: span),
              let digits = Range(matched.range(at: 1), in: report), let expected = Int(report[digits]),
              expected == counts.values.reduce(0, +) else {
            throw DockyardError("WP-CLI did not return a complete preview report.")
        }
        return counts.map { ReplacementCount(table: $0.key, count: $0.value) }.sorted { $0.table < $1.table }
    }

    private func preview(_ session: WPSession, request: Replacement) async throws -> ReplacementPreview {
        let schema = try await session.schema()
        let targets = try selection(request, schema: schema)
        let names = targets.transform.map(\.name)
        let report = try await session.wp(request.arguments(tables: names, dryRun: true), timeout: nil)
        return try ReplacementPreview(projectID: session.project.id, request: request, counts: Self.parseReport(report, tables: names),
                                      skipped: targets.unchanged.map(\.name).sorted(), inventory: names.sorted())
    }

    public func preview(_ project: Project, request: Replacement, backup: URL? = nil) async throws -> ReplacementPreview {
        try request.validate()
        return try await withSession(project, backup: backup) { session in
            try await validateFlags(session, request: request, export: false)
            return try await preview(session, request: request)
        }
    }

    public func modify(_ project: Project, request: Replacement, preview previous: ReplacementPreview, backup: URL) async throws {
        guard previous.projectID == project.id, previous.request == request, previous.total > 0 else {
            throw DockyardError("Run a new preview before modifying the database.")
        }
        let session = try await session(project)
        try await validateFlags(session, request: request, export: false)
        let refreshed = try await preview(session, request: request)
        guard refreshed.inventory == previous.inventory,
              refreshed.counts.map({ [$0.table, String($0.count)] }) == previous.counts.map({ [$0.table, String($0.count)] }) else {
            throw DockyardError("The preview changed. Review a fresh preview before replacing data.")
        }
        do { _ = try await Database(ddev: ddev).export(project, database: "db", destination: backup, endpoint: session.endpoint) }
        catch { throw DockyardError("The required backup failed. Replacement cancelled.", detail: error.localizedDescription) }
        do {
            _ = try await session.wp(request.arguments(tables: refreshed.inventory, dryRun: false), readOnly: false, timeout: nil)
        } catch {
            throw DockyardError("WordPress replacement failed.", detail: "Check the database before retrying. The pre-change backup is at " + backup.path)
        }
    }

    public func export(_ project: Project, request: Replacement, destination: URL, backup: URL? = nil) async throws -> WPExport {
        guard let format = SQLFormat.detect(destination) else { throw DockyardError("Choose an .sql or .sql.gz destination.") }
        try request.validate()
        // Stage first so a destination collision (including the source backup) cannot start an import.
        let staging = try BackupFiles.stage(near: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        return try await withSession(project, backup: backup) { session in
            try await export(session, request: request, destination: destination, format: format, staging: staging)
        }
    }

    private func export(_ session: WPSession, request: Replacement, destination: URL, format: SQLFormat, staging: URL) async throws -> WPExport {
        try await validateFlags(session, request: request, export: true)
        let schema = try await session.schema()
        let targets = try selection(request, schema: schema)
        guard schema.advanced == 0, schema.tables.allSatisfy({ $0.type == "BASE TABLE" && WPTable.validName($0.name) }) else {
            throw DockyardError("This database has views, triggers, routines, events, or unsupported table names.", detail: "Use an unmodified DDEV database export to preserve its schema.")
        }
        let remote = try await session.exec(["mktemp", "-d", "/tmp/dockyard.XXXXXXXX"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard remote.range(of: #"^/tmp/dockyard\.[a-zA-Z0-9]{8}$"#, options: .regularExpression) != nil else { throw DockyardError("Could not verify the WordPress staging directory.") }

        let result: Result<WPExport, any Error>
        do {
            let sqlPath = remote + "/export.sql"
            _ = try await session.wp(request.arguments(tables: targets.transform.map(\.name), dryRun: false, exportPath: sqlPath), timeout: nil)
            let transformed = staging.appending(path: "transformed.sql")
            try BackupFiles.emptyFile(transformed)
            _ = try await session.exec(["cat", "--", sqlPath], timeout: nil, to: transformed)
            try Self.verifyTables(transformed, expected: targets.transform)
            let combined = staging.appending(path: "combined.sql")
            try BackupFiles.emptyFile(combined)
            let output = try FileHandle(forWritingTo: combined)
            defer { try? output.close() }
            try output.write(contentsOf: Data("SET @DOCKYARD_FK=@@FOREIGN_KEY_CHECKS, FOREIGN_KEY_CHECKS=0;\n".utf8))
            try Self.append(transformed, to: output)
            if request.preserveOtherTables && !targets.unchanged.isEmpty {
                let native = staging.appending(path: "preserved.sql")
                try BackupFiles.emptyFile(native)
                let tool = session.project.databaseType.lowercased() == "mariadb" ? "mariadb-dump" : "mysqldump"
                _ = try await session.exec([tool, "--no-defaults", "--host=" + session.databaseHost, "--protocol=TCP", "--user=db", "--password=db",
                                            "--single-transaction", "--skip-lock-tables", "--skip-triggers", "--no-tablespaces",
                                              "db"] + targets.unchanged.map(\.name), to: native)
                try Self.verifyTables(native, expected: targets.unchanged)
                try output.write(contentsOf: Data("\n".utf8))
                try Self.append(native, to: output)
            }
            try output.write(contentsOf: Data("\nSET FOREIGN_KEY_CHECKS=@DOCKYARD_FK;\n".utf8))
            try output.synchronize()
            let final: URL
            if format == .gzip {
                final = staging.appending(path: "final.sql.gz")
                try BackupFiles.emptyFile(final)
                _ = try await ddev.runner.checked(Command(URL(fileURLWithPath: "/usr/bin/gzip"), ["-c", "--", combined.path],
                                                           timeout: nil, outputFile: final, sensitive: true))
                try await Database(ddev: ddev).checkGzip(final)
            } else { final = combined }
            let bytes = try BackupFiles.size(final)
            try BackupFiles.publish(final, to: destination)
            result = .success(WPExport(bytes: bytes, skipped: targets.unchanged.map(\.name).sorted(), preserved: request.preserveOtherTables))
        } catch { result = .failure(error) }
        do { _ = try await session.exec(["rm", "-rf", "--", remote]) }
        catch {
            switch result {
            case .success: throw DockyardError("The export was saved, but the container staging folder could not be removed.", detail: destination.path)
            case .failure(let original): throw DockyardError(original.localizedDescription, detail: "The temporary container directory could not be removed.")
            }
        }
        return try result.get()
    }

    private static func append(_ url: URL, to destination: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        while let data = try input.read(upToCount: 1_048_576), !data.isEmpty { try destination.write(contentsOf: data) }
    }

    static func verifyTables(_ url: URL, expected: [WPTable]) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var prefix = Data()
        var created = Set<String>()
        var inserted = Set<String>()
        func record() {
            let line = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            for (keyword, isCreate) in [("CREATE TABLE ", true), ("INSERT INTO ", false)] where line.uppercased().hasPrefix(keyword) {
                let name = line.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces)
                guard name.first == "`", let table = name.dropFirst().split(separator: "`", maxSplits: 1).first else { continue }
                if isCreate { created.insert(String(table)) } else { inserted.insert(String(table)) }
            }
        }
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            var position = data.startIndex
            while position < data.endIndex {
                let end = data[position...].firstIndex(of: 10) ?? data.endIndex
                if prefix.count < 512 { prefix.append(data[position..<end].prefix(512 - prefix.count)) }
                if end < data.endIndex { record(); prefix.removeAll(keepingCapacity: true) }
                position = min(end + 1, data.endIndex)
            }
        }
        if !prefix.isEmpty { record() }
        let missing = expected.filter { !created.contains($0.name) || ($0.hasRows && !inserted.contains($0.name)) }
        guard missing.isEmpty else {
            throw DockyardError("WordPress SQL verification failed.", detail: "Missing schema or data for " + missing.map(\.name).joined(separator: ", "))
        }
    }
}
