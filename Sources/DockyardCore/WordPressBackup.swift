import Foundation

struct WordPressBackup {
    let ddev: DDEV

    func withSession<T>(_ project: Project, backup: URL, _ work: (WPSession) async throws -> T) async throws -> T {
        let endpoint = try await ddev.docker.requireLocal()
        let verified = try await ddev.verify(project, endpoint: endpoint)
        guard verified.status == .running, verified.isWordPress,
              ["mysql", "mariadb"].contains(verified.databaseType.lowercased()) else {
            throw DockyardError("Start the MySQL or MariaDB WordPress project to use its WP-CLI tools.")
        }
        let db = try await ddev.docker.service("db", project: verified, endpoint: endpoint)
        let web = try await ddev.docker.service("web", project: verified, endpoint: endpoint)
        guard let dbImage = db.Image, let webImage = web.Image,
              [dbImage, webImage].allSatisfy({ $0.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil }) else {
            throw DockyardError("Dockyard could not verify the project’s Docker images.")
        }
        let runtime = ScratchRuntime(ddev: ddev, endpoint: endpoint, project: verified)
        let stage = FileManager.default.temporaryDirectory.appending(path: runtime.name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        let dump = stage.appending(path: "backup.sql")
        try await Database(ddev: ddev).stageDump(backup, at: dump)
        let core = try Self.coreDirectory(in: verified)

        let result: Result<T, Error>
        do {
            let session = try await runtime.prepare(dbImage: dbImage, webImage: webImage, sourceWeb: web.Id,
                                                    core: core, dump: dump, stage: stage)
            try Task.checkCancellation()
            result = .success(try await work(session))
        } catch { result = .failure(error) }

        // Cancellation can interrupt a Docker command after the daemon has created its container.
        let cleaned = await Task.detached { await runtime.cleanup() }.value
        if !cleaned {
            let detail = "Check Docker for containers named \(runtime.name)-web and \(runtime.name)-db."
            switch result {
            case .success: throw DockyardError("A temporary backup container could not be removed.", detail: detail)
            case .failure(let error): throw DockyardError(error.localizedDescription, detail: detail)
            }
        }
        return try result.get()
    }

    private static func coreDirectory(in project: Project) throws -> URL {
        let root = project.root.standardizedFileURL.resolvingSymlinksInPath()
        let document = root.appending(path: project.documentRoot, directoryHint: .isDirectory)
        for path in [document, document.appending(path: "wp"), root.appending(path: "web/wp")] {
            let candidate = path.standardizedFileURL.resolvingSymlinksInPath()
            guard candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") else { continue }
            if FileManager.default.isReadableFile(atPath: candidate.appending(path: "wp-load.php").path) { return candidate }
        }
        throw DockyardError("WordPress core could not be found in the local project files.")
    }

    static func prefix(in tables: Set<String>) throws -> String {
        let prefixes = tables.filter { $0.hasSuffix("options") && WPTable.validName($0) }.map { String($0.dropLast("options".count)) }
        let candidates = prefixes.filter { prefix in
            ["posts", "postmeta", "users", "usermeta"].allSatisfy { tables.contains(prefix + $0) }
        }
        guard candidates.count == 1, let prefix = candidates.first else {
            throw DockyardError("The backup must contain the tables for one WordPress installation.")
        }
        return prefix
    }
}

private struct ScratchRuntime: Sendable {
    let ddev: DDEV
    let endpoint: LocalDockerEndpoint
    let project: Project
    let name = "dockyard-backup-" + UUID().uuidString.lowercased()
    let host = "127.0.0.1"
    let work = "/tmp/dockyard-wordpress"
    var web: String { name + "-web" }
    var db: String { name + "-db" }
    var mysql: [String] {
        ["mysql", "--no-defaults", "--protocol=TCP", "--host=" + host, "--user=db", "--password=db", "--local-infile=0", "db"]
    }

    func command(_ args: [String], timeout: TimeInterval? = 30) -> Command {
        Command(ddev.docker.executable, args, directory: project.root, environment: endpoint.environment, timeout: timeout, sensitive: true)
    }

    @discardableResult
    func docker(_ args: [String], timeout: TimeInterval? = 30) async throws -> String {
        try await ddev.runner.structured(command(args, timeout: timeout))
    }

    func prepare(dbImage: String, webImage: String, sourceWeb: String, core: URL, dump: URL, stage: URL) async throws -> WPSession {
        let databaseStart = "set -e; chown -R mysql:mysql /var/lib/mysql /var/log /run /mnt /var/tmp; exec gosu mysql /docker-entrypoint.sh"
        // No project mounts or published ports. Only the scratch web container joins this network namespace.
        let databaseID = try await docker(["run", "--detach", "--name", db, "--pull=never", "--network=none", "--no-healthcheck",
                                          "--entrypoint=sh", dbImage, "-c", databaseStart]).trimmingCharacters(in: .whitespacesAndNewlines)
        let deadline = ContinuousClock.now + .seconds(45)
        while true {
            let probe = try await ddev.runner.run(command(["exec", db] + mysql + ["--connect-timeout=2", "-e", "SELECT 1"], timeout: 5))
            if probe.exitCode == 0 { break }
            guard ContinuousClock.now < deadline else { throw DockyardError("The temporary WordPress database did not start.") }
            try await Task.sleep(for: .milliseconds(350))
        }
        _ = try await docker(["cp", dump.path, db + ":/tmp/dockyard-backup.sql"], timeout: nil)
        do {
            _ = try await docker(["exec", db, "sh", "-c", #"exec "$@" --binary-mode < /tmp/dockyard-backup.sql"#, "sh"] + mysql, timeout: nil)
        } catch {
            throw DockyardError("The backup could not be imported into the temporary database.", detail: "Choose a SQL export compatible with the project’s database engine.")
        }
        let inventory = try await docker(["exec", db] + mysql + ["--batch", "--skip-column-names", "-e", "SHOW TABLES"])
        let prefix = try WordPressBackup.prefix(in: Set(inventory.split(whereSeparator: \.isNewline).map(String.init)))

        let cli = stage.appending(path: "wp")
        let cliPath = try await docker(["exec", sourceWeb, "sh", "-c", "command -v wp"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard cliPath.hasPrefix("/"), !cliPath.contains(where: \.isNewline) else { throw DockyardError("WP-CLI was not found in the project’s web container.") }
        _ = try await docker(["cp", "--follow-link", sourceWeb + ":" + cliPath, cli.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let config = stage.appending(path: "wp-config.php")
        try """
        <?php
        define('DB_NAME', 'db');
        define('DB_USER', 'db');
        define('DB_PASSWORD', 'db');
        define('DB_HOST', '\(host)');
        define('DB_CHARSET', 'utf8mb4');
        define('AUTOMATIC_UPDATER_DISABLED', true);
        define('WP_HTTP_BLOCK_EXTERNAL', true);
        $table_prefix = '\(prefix)';
        require_once ABSPATH . 'wp-settings.php';
        """.write(to: config, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: config.path)

        _ = try await docker(["run", "--detach", "--name", web, "--pull=never", "--network=container:" + databaseID,
                              "--no-healthcheck", "--entrypoint=sleep", webImage, "infinity"])
        _ = try await docker(["exec", web, "mkdir", "-p", work + "/wp-content/themes"])
        for file in ["wp-admin", "wp-includes", "wp-load.php", "wp-settings.php"] {
            _ = try await docker(["cp", core.appending(path: file).path, web + ":" + work + "/"], timeout: nil)
        }
        _ = try await docker(["cp", config.path, web + ":" + work + "/wp-config.php"])
        _ = try await docker(["cp", cli.path, web + ":/usr/local/bin/dockyard-wp"])
        return WPSession(project: project, endpoint: endpoint, web: web, path: work, projectDirectory: work,
                         ddev: ddev, databaseHost: host, wpExecutable: "/usr/local/bin/dockyard-wp")
    }

    func cleanup() async -> Bool {
        var removed = true
        for container in [web, db] {
            let result = try? await ddev.runner.run(command(["rm", "--force", "--volumes", container]))
            if result?.exitCode != 0 && result?.stderr.contains("No such container") != true { removed = false }
        }
        return removed
    }
}
