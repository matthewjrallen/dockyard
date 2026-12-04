import Foundation

public struct CreationResult: Sendable {
    public let project: Project
    public let installed: Bool
    public let message: String
}

public struct ProjectCreator: Sendable {
    public let cli: DDEV
    public init(cli: DDEV) { self.cli = cli }

    public func create(_ plan: CreationPlan, capabilities: CreationCapabilities,
                       progress: @escaping @Sendable (String) async -> Void,
                       output: @escaping @Sendable (String) -> Void) async throws -> CreationResult {
        try plan.validate(capabilities)
        let endpoint = try await cli.docker.requireLocal()
        _ = try await cli.docker.info(endpoint)
        let root = plan.directory
        let fm = FileManager.default
        let original = try await cli.list()
        try CreationPlan.rejectDuplicate(plan.name, root: root, projects: original)
        if original.contains(where: { $0.root.path == root.path }) && !plan.preserveConfig {
            throw DockyardError("The folder already belongs to a registered DDEV project.")
        }

        func run(_ args: [String], sensitive: Bool = false, input: Data? = nil, timeout: TimeInterval? = nil) async throws {
            guard root.resolvingSymlinksInPath().path == root.path, fm.isReadableFile(atPath: root.path) else {
                throw DockyardError("The project directory is unavailable or changed.")
            }
            var command = cli.command(args, root: root, endpoint: endpoint, timeout: timeout, sensitive: sensitive)
            command.input = input
            command.onOutput = output
            _ = try await cli.runner.checked(command)
        }

        await progress("Preparing website files")
        try Task.checkCancellation()
        try await prepare(plan, output: output)
        let detected = CreationPlan.detect(in: root)
        if detected.hasConfig {
            _ = try CreationPlan.docroot(".ddev/config.yaml", in: root)
        }
        let configured: Project
        if detected.hasConfig {
            guard plan.preserveConfig else {
                throw DockyardError("This source already contains a DDEV configuration.",
                                    detail: "The files are preserved. Choose Existing files, select this folder and use its DDEV configuration.")
            }
            await progress("Reading existing DDEV configuration")
            configured = try await cli.inspect(root: root, endpoint: endpoint)
            try CreationPlan.rejectDuplicate(configured.name, root: root, projects: original)
        } else {
            guard !plan.preserveConfig, !fm.fileExists(atPath: root.appending(path: ".ddev").path),
                  (try? root.appending(path: ".ddev").resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
                throw DockyardError("An existing or incomplete .ddev directory needs review before configuration.")
            }
            let docroot = try CreationPlan.docroot(plan.preset.docroot, in: root)
            if plan.source == .existing && !fm.fileExists(atPath: docroot.path) {
                throw DockyardError("The document root does not exist in the selected website.")
            }
            // Composer's DDEV create-project requires an otherwise empty project.
            if !plan.preset.framework { try fm.createDirectory(at: docroot, withIntermediateDirectories: true) }
            if plan.preset.kind == "static" && plan.source == .scratch {
                try Data("<!doctype html>\n<html lang=\"en\"><meta charset=\"utf-8\"><title>New website</title><h1>New website</h1></html>\n".utf8)
                    .write(to: docroot.appending(path: "index.html"), options: .withoutOverwriting)
            }
            try Task.checkCancellation()
            await progress("Configuring DDEV")
            try await run(plan.configuration(capabilities))
            configured = try await cli.inspect(root: root, endpoint: endpoint)
            guard configured.root.path == root.path, configured.name == plan.name else { throw DockyardError("DDEV reported a different project identity.") }
        }

        var project = configured
        if plan.needsStart {
            try Task.checkCancellation()
            await progress("Starting development environment")
            _ = try await cli.verify(project, endpoint: endpoint)
            if project.status != .running { try await run(["start", "--skip-confirmation"]) }
            project = try await cli.verify(project, endpoint: endpoint)
            guard project.status == .running else { throw DockyardError("DDEV did not bring the project to a running state.") }
        }
        if plan.preset.framework {
            try Task.checkCancellation()
            await progress("Installing Composer project")
            try await run(["composer", "create-project", "--no-interaction", plan.type == "wp-bedrock" ? "roots/bedrock" : "laravel/laravel"])
        }
        if plan.type == "wordpress" && (plan.installs || plan.preset.wordpress == .download) {
            try Task.checkCancellation()
            let docroot = try CreationPlan.docroot(plan.preset.docroot, in: root)
            guard !fm.fileExists(atPath: docroot.appending(path: "wp-load.php").path),
                  !fm.fileExists(atPath: docroot.appending(path: "wp-config.php").path),
                  !fm.fileExists(atPath: root.appending(path: "wp-config.php").path) else {
                throw DockyardError("WordPress files already exist. Dockyard will preserve them.")
            }
            await progress("Downloading WordPress")
            var args = ["wp", "core", "download", "--locale=" + plan.language]
            if !plan.version.isEmpty { args.append("--version=" + plan.version) }
            try await run(args)
            if plan.installs {
                try await run(["wp", "config", "create", "--dbname=db", "--dbuser=db", "--dbpass=db", "--dbhost=db",
                               "--dbprefix=" + plan.prefix], sensitive: true)
            }
        }

        var message = ""
        if plan.installs {
            try Task.checkCancellation()
            guard let url = project.primaryURL else { throw DockyardError("DDEV did not report the project’s website URL.") }
            await progress("Installing WordPress")
            try await run(["wp", "core", "install", "--url=" + url.absoluteString, "--title=" + plan.siteTitle,
                           "--admin_user=" + plan.username, "--admin_email=" + plan.email,
                           "--skip-email", "--prompt=admin_password"], sensitive: true, input: Data((plan.password + "\n").utf8))
            if plan.discourageIndexing { try await run(["wp", "option", "update", "blog_public", "0"], sensitive: true) }
            try await run(["wp", "core", "is-installed"], sensitive: true)
            message = "WordPress installed and verified."
        } else if plan.isWordPress && plan.preset.wordpress == .existing && !plan.preserveConfig {
            message = "Existing WordPress configuration was preserved. Review its DDEV database settings before running WordPress."
        }
        if let dump = plan.dump {
            try Task.checkCancellation()
            await progress("Backing up and importing the local database")
            let privateBackups = URL.applicationSupportDirectory.appending(path: "Dockyard/Creation Backups/" + plan.name)
            let backup = privateBackups.appending(path: UUID().uuidString + ".sql.gz")
            try await Database(ddev: cli).importDump(dump, project: project, database: "db", permitStart: false, backup: backup)
            message = "Database imported. Pre-import backup: " + backup.path
            if plan.isWordPress {
                do {
                    _ = try await WordPress(ddev: cli).details(project)
                    message += "\nWordPress connection verified."
                } catch {
                    message += "\nWordPress could not be verified. Review wp-config.php and the local database settings."
                }
            }
        }
        await progress("Applying finishing options")
        if !plan.preserveConfig {
            if plan.preset.ignore && plan.source == .scratch && !fm.fileExists(atPath: root.appending(path: ".gitignore").path) {
                try Data("/backups/\n/.env\n/.env.local\n/.ddev/config.local.yaml\n/.ddev/.env*.local\n".utf8)
                    .write(to: root.appending(path: ".gitignore"), options: .withoutOverwriting)
            }
            if plan.preset.git && !fm.fileExists(atPath: root.appending(path: ".git").path) {
                guard let git = Executables.find("git") else { throw DockyardError("Git is unavailable.") }
                _ = try await cli.runner.checked(Command(git, ["init", "--", root.path], directory: root))
            }
            if plan.preset.backups && !plan.preset.docroot.isEmpty && plan.preset.docroot != "." &&
                plan.preset.docroot.split(separator: "/").first != "backups" {
                let backups = try CreationPlan.docroot("backups", in: root)
                try fm.createDirectory(at: backups, withIntermediateDirectories: true)
            }
        }
        project = try await cli.verify(project, endpoint: endpoint)
        return CreationResult(project: project, installed: plan.installs, message: message)
    }

    private func prepare(_ plan: CreationPlan, output: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let root = plan.directory
        if plan.source == .existing {
            guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
                  root.resolvingSymlinksInPath().path == root.path else { throw DockyardError("Choose a real existing project directory.") }
            return
        }
        let parent = root.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path,
              try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              !fm.fileExists(atPath: root.path) else { throw DockyardError("Choose an unused directory name in an existing folder.") }
        let stage = parent.appending(path: ".dockyard-create-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let files = stage.appending(path: "website", directoryHint: .isDirectory)
        if plan.source == .git {
            guard let git = Executables.find("git") else { throw DockyardError("Git is unavailable.") }
            let env = CommandEnvironment.standard(overrides: ["GIT_TERMINAL_PROMPT": "0"])
            var command = Command(git, try plan.gitArguments() + [files.path], directory: stage, environment: env, timeout: 600)
            command.onOutput = output
            _ = try await cli.runner.checked(command)
        } else {
            try fm.createDirectory(at: files, withIntermediateDirectories: false)
            if let archive = plan.archive, plan.source == .archive {
                let snapshot = stage.appending(path: "input.zip")
                try fm.copyItem(at: archive, to: snapshot)
                try await ProjectArchive.extract(snapshot, into: files, runner: cli.runner)
            }
        }
        try Task.checkCancellation()
        try BackupFiles.publish(files, to: root)
    }
}
