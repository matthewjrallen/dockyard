import Foundation

public struct MigrationPreparation: Sendable {
    public let source: String
    public let target: String
    public let volume: String
    public let databases: [String]
    public let bytes: Int64
    public let tableRows: [String: Int64]
}

public struct EnvironmentMigration: Sendable {
    public static let filename = "config.zz-dockyard-database.yaml"
    public let environment: EnvironmentService
    public init(_ environment: EnvironmentService) { self.environment = environment }

    public static func targets(from source: String, supported: [String]) -> [String] {
        let paths = ["mariadb:10.11": ["mariadb:11.4", "mariadb:11.8"], "mariadb:11.4": ["mariadb:11.8"], "mysql:8.0": ["mysql:8.4"]]
        return (paths[source] ?? []).filter(supported.contains)
    }

    private func sql(_ sql: String, project: Project, endpoint: LocalDockerEndpoint) async throws -> String {
        try await environment.output(["mysql", "--protocol=socket", "--user=root", "--batch", "--skip-column-names", "-e", sql], for: project, on: endpoint, timeout: 120)
    }

    private func rows(_ project: Project, endpoint: LocalDockerEndpoint) async throws -> [String: Int64] {
        let names = try await sql("SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA='db' AND TABLE_TYPE='BASE TABLE' ORDER BY TABLE_NAME",
                                  project: project, endpoint: endpoint).split(whereSeparator: \.isNewline).map(String.init)
        guard names.count <= 512, Set(names).count == names.count,
              names.allSatisfy({ $0.range(of: #"^[a-zA-Z0-9_]{1,64}$"#, options: .regularExpression) != nil }) else {
            throw DockyardError("Dockyard cannot verify the contents of this schema safely.")
        }
        guard !names.isEmpty else { return [:] }
        let query = names.map { "SELECT '\($0)', COUNT(*) FROM db.`\($0)`" }.joined(separator: " UNION ALL ")
        let result = try await sql(query, project: project, endpoint: endpoint)
        var counts: [String: Int64] = [:]
        for line in result.split(whereSeparator: \.isNewline) {
            let values = line.split(separator: "\t")
            guard values.count == 2, let count = Int64(values[1]), names.contains(String(values[0])) else {
                throw DockyardError("The database row counts could not be verified.")
            }
            counts[String(values[0])] = count
        }
        guard counts.count == names.count else { throw DockyardError("Some database tables could not be verified.") }
        return counts
    }

    public func inspect(_ project: Project, snapshot: EnvironmentSnapshot, target: String,
                        capabilities: CreationCapabilities, endpoint: LocalDockerEndpoint) async throws -> MigrationPreparation {
        guard Self.targets(from: snapshot.database, supported: capabilities.databases).contains(target) else {
            throw DockyardError("This database migration path is unavailable.")
        }
        let databaseDirectories = ["mysql", "postgres", "db-build"]
        guard snapshot.customFiles.allSatisfy({ file in
            !file.hasPrefix("docker-compose.") &&
                !databaseDirectories.contains { file.hasPrefix($0 + "/") || file == $0 + " (symlink)" }
        }),
              snapshot.sources["dbimage"] == nil, snapshot.sources["db_image"] == nil,
              !(snapshot.sources["database"] ?? []).contains(where: { $0 > Self.filename }) else {
            throw DockyardError("Custom database images, server configuration or Compose files require a manual migration.")
        }
        let command = try await environment.output(["utility", "delete-volume", "--help"], for: project, on: endpoint)
        guard command.contains("--yes") else { throw DockyardError("This DDEV release cannot replace the exact database volume.") }
        let current = try await Database(ddev: environment.cli).verifyTarget(project, endpoint: endpoint)
        let service = try await environment.cli.docker.service("db", project: current, endpoint: endpoint)
        let volume = project.name + "-mariadb"
        guard service.Mounts.contains(where: { $0.Type == "volume" && $0.Name == volume && $0.Destination == "/var/lib/mysql" }) else {
            throw DockyardError("The project's standard database volume could not be confirmed.")
        }
        let users = try await environment.cli.docker.run(["ps", "-a", "-q", "--no-trunc", "--filter", "volume=" + volume], on: endpoint)
        guard users.split(whereSeparator: \.isWhitespace).map(String.init) == [service.Id] else {
            throw DockyardError("The database volume is used by another container.")
        }
        // The running server and the binary volume must agree with the configuration.
        let version = try await environment.output(["utility", "get-volume-db-version"], for: project, on: endpoint)
        guard version.trimmingCharacters(in: .whitespacesAndNewlines) == snapshot.database else {
            throw DockyardError("The configured engine does not match the database volume.")
        }
        let excluded = "'information_schema','mysql','performance_schema','sys'"
        let schemas = try await sql("SELECT SCHEMA_NAME FROM INFORMATION_SCHEMA.SCHEMATA WHERE SCHEMA_NAME NOT IN (\(excluded)) ORDER BY SCHEMA_NAME",
                                    project: project, endpoint: endpoint).split(whereSeparator: \.isNewline).map(String.init)
        guard schemas == ["db"] else {
            throw DockyardError("Only the standard db schema qualifies for automatic migration.",
                                detail: "Use the documented manual migration process for projects with additional databases.")
        }
        let unsupported = try await sql("""
            SELECT
              (SELECT COUNT(*) FROM information_schema.VIEWS WHERE TABLE_SCHEMA='db') +
              (SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA='db') +
              (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='db') +
              (SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA='db')
            """, project: project, endpoint: endpoint)
        guard unsupported.trimmingCharacters(in: .whitespacesAndNewlines) == "0" else {
            throw DockyardError("Custom views, routines, triggers or events require a manual migration.")
        }
        let size = try await sql("SELECT COALESCE(SUM(DATA_LENGTH+INDEX_LENGTH),0) FROM information_schema.TABLES WHERE TABLE_SCHEMA='db'",
                                 project: project, endpoint: endpoint)
        guard let bytes = Int64(size.trimmingCharacters(in: .whitespacesAndNewlines)), bytes >= 0 else {
            throw DockyardError("The database storage estimate could not be verified.")
        }
        return MigrationPreparation(source: snapshot.database, target: target, volume: volume, databases: schemas,
                                    bytes: bytes, tableRows: try await rows(project, endpoint: endpoint))
    }

    public static func afterVerifiedBackup<T>(_ backup: () async throws -> URL,
                                               execute: (URL) async throws -> T) async throws -> T {
        let file = try await backup()
        guard try BackupFiles.size(file) > 0, SQLFormat.detect(file) == .gzip else {
            throw DockyardError("The mandatory migration backup was not verified.")
        }
        return try await execute(file)
    }

    public func migrate(_ project: Project, baseline: EnvironmentSnapshot, prepared: MigrationPreparation,
                        capabilities: CreationCapabilities, storage: URL,
                        progress: @escaping @Sendable (String) async -> Void) async throws -> URL {
        let cli = environment.cli
        let endpoint = try await cli.docker.requireLocal()
        let current = try await environment.load(project, capabilities: capabilities, endpoint: endpoint)
        try EnvironmentService.requireUnchanged(baseline, current)
        let confirmed = try await inspect(project, snapshot: current, target: prepared.target, capabilities: capabilities, endpoint: endpoint)
        guard confirmed.volume == prepared.volume, confirmed.databases == prepared.databases else {
            throw DockyardError("Database migration details changed. Review the migration again.")
        }
        let directory = storage.appending(path: UUID().uuidString)
        let disk = try FileManager.default.attributesOfFileSystem(forPath: FileManager.default.homeDirectoryForCurrentUser.path)
        let localBytes = (disk[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard confirmed.bytes <= (max(0, localBytes - 256_000_000) / 3) else {
            throw DockyardError("There is not enough free space for this database migration.")
        }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let configuration = directory.appending(path: "project-configuration")
        try files.createDirectory(at: configuration, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let projectDirectory = try EnvironmentFiles.projectDirectory(project)
        for (url, bytes) in current.files where url.deletingLastPathComponent().path == projectDirectory.path {
            try EnvironmentFiles.write(bytes, to: configuration.appending(path: url.lastPathComponent))
        }
        let database = Database(ddev: cli)
        var step = "Export and verify the database backup"
        do {
            return try await Self.afterVerifiedBackup {
                await progress(step)
                let dump = directory.appending(path: "db.sql.gz")
                _ = try await database.export(project, database: "db", destination: dump, endpoint: endpoint, skipHooks: true)
                try await database.checkGzip(dump)
                let test = Command(URL(fileURLWithPath: "/usr/bin/ruby"),
                    ["--disable-gems", "-rzlib", "-e", "Zlib::GzipReader.open(ARGV.fetch(0)) { |file| abort if file.read(65536).to_s.strip.empty? }", dump.path],
                    sensitive: true)
                _ = try await cli.runner.checked(test)
                return dump
            } execute: { dump in
                step = "Recheck the project and stop it"
                await progress(step)
                let latest = try await environment.load(project, capabilities: capabilities, endpoint: endpoint)
                try EnvironmentService.requireUnchanged(current, latest)
                guard try await rows(project, endpoint: endpoint) == confirmed.tableRows else {
                    throw DockyardError("Database contents changed during backup. Quiesce writers and retry.")
                }
                _ = try await environment.output(["stop"], for: project, on: endpoint, timeout: nil)
                let stopped = try await environment.load(project, capabilities: capabilities, endpoint: endpoint)
                try EnvironmentService.requireUnchanged(current, stopped)
                guard try await cli.docker.run(["ps", "-a", "-q", "--filter", "volume=" + confirmed.volume], on: endpoint)
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw DockyardError("A running container still uses the volume.")
                }
                let parts = confirmed.target.split(separator: ":").map(String.init)
                let override = projectDirectory.appending(path: Self.filename)
                let data = try JSONSerialization.data(withJSONObject: ["override_config": true, "database": ["type": parts[0], "version": parts[1]]],
                                                      options: [.prettyPrinted, .sortedKeys])
                step = "Replace the confirmed database volume"
                await progress(step)
                guard !EnvironmentService.filesChanged(stopped) else {
                    throw DockyardError("Configuration changed before volume replacement.")
                }
                _ = try await environment.output(["utility", "delete-volume", confirmed.volume, "--yes"], for: project, on: endpoint, timeout: 120)
                step = "Configure and start the target database"
                await progress(step)
                guard !EnvironmentService.filesChanged(stopped) else {
                    throw DockyardError("Configuration changed while replacing the volume. Follow the documented recovery steps.")
                }
                try EnvironmentFiles.write(EnvironmentService.marker + data + Data("\n".utf8), to: override)
                let configured = try await environment.load(project, capabilities: capabilities, endpoint: endpoint)
                guard configured.database == confirmed.target else { throw DockyardError("DDEV could not resolve the requested target engine.") }
                _ = try await environment.output(["start"], for: project, on: endpoint, timeout: nil)
                step = "Restore the SQL export and verify the database"
                await progress(step)
                _ = try await database.verifyTarget(project, endpoint: endpoint)
                _ = try await environment.output(Database.importArguments(file: dump, database: "db"), for: project, on: endpoint, timeout: nil)
                let version = try await environment.output(["utility", "get-volume-db-version"], for: project, on: endpoint)
                guard version.trimmingCharacters(in: .whitespacesAndNewlines) == confirmed.target,
                      try await rows(project, endpoint: endpoint) == confirmed.tableRows else {
                    throw DockyardError("The migrated database did not match the original engine target or table row counts.")
                }
                if project.isWordPress {
                    step = "Verify the WordPress database connection"
                    await progress(step)
                    try await WordPress(ddev: cli).verifyEnvironment(project, endpoint: endpoint)
                }
                return directory
            }
        } catch {
            throw DockyardError("Database migration stopped at \(step.lowercased()).",
                                detail: "\(error.localizedDescription)\nBackups and original configuration are at \(directory.path). See Database Migration in the Dockyard environment guide.")
        }
    }
}
