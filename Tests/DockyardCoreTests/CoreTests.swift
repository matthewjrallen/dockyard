import Foundation
import Testing
@testable import DockyardCore

private struct Stub: CommandRunning {
    let handler: @Sendable (Command) async throws -> CommandResult
    func run(_ command: Command) async throws -> CommandResult { try await handler(command) }
}

private func fixtureRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Dockyard tests " + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent(".ddev"), withIntermediateDirectories: true)
    try Data("name: yard\ntype: wordpress\n".utf8).write(to: root.appendingPathComponent(".ddev/config.yaml"))
    return root.resolvingSymlinksInPath()
}

private func report(_ root: URL, name: String = "yard", status: String = "running") throws -> String {
    let row: [String: Any] = ["name": name, "approot": root.path, "type": "wordpress", "status": status,
                             "primary_url": "https://yard.ddev.site", "php_version": "8.3", "database_type": "mariadb",
                             "database_version": "10.11", "dbinfo": ["published_port": 49152, "password": "test"]]
    return String(decoding: try JSONSerialization.data(withJSONObject: ["raw": row]), as: UTF8.self)
}

@Test func ddevJSON() throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let describe = try report(root)
    let project = try ProjectJSON.describe("{\"msg\":\"diagnostic\"}\n" + describe)
    #expect(project.name == "yard")
    #expect(project.root == root)
    #expect(project.databaseLabel == "mariadb 10.11")
    #expect(project.databaseConnection["published_port"] == "49152")
    #expect(project.databaseConnection["password"] == nil)
    #expect(project.primaryURL?.host() == "yard.ddev.site")
    let original = try #require(ProjectJSON.objects(describe).first?["raw"])
    let list = String(decoding: try JSONSerialization.data(withJSONObject: ["raw": [original, NSNull()]]), as: UTF8.self)
    #expect(try ProjectJSON.list(list) == [project])
    #expect(try ProjectJSON.list(#"{"raw":[]}"#).isEmpty)
    #expect(throws: DockyardError.self) { try ProjectJSON.list("NAME  TYPE  STATUS") }
}

@Test func projectStatesAndMissingConfiguration() throws {
    #expect(ProjectStatus(ddev: "exited") == .stopped)
    #expect(ProjectStatus(ddev: "starting") == .starting)
    #expect(ProjectStatus(ddev: "unhealthy") == .error)
    #expect(ProjectStatus(ddev: "unknown legacy state") == .unknown)
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.removeItem(at: root.appending(path: ".ddev/config.yaml"))
    #expect(try ProjectJSON.describe(report(root)).status == .unavailable)
}

@Test func detectsWordPressCustomRootAndBedrock() throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let doc = root.appending(path: "custom site", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: doc, withIntermediateDirectories: false)
    let generic = Project(name: "yard", root: root, type: "php", status: .stopped, documentRoot: "custom site")
    #expect(!generic.isWordPress)
    try Data().write(to: doc.appending(path: "wp-load.php"))
    #expect(generic.isWordPress)
    #expect(Project(name: "yard", root: root, type: "wp-bedrock", status: .stopped).isWordPress)
}

@Test func dockerStats() throws {
    let stats = #"{"ID":"site","Name":"web","CPUPerc":"165.30%","MemUsage":"1.25GiB / 4GiB","NetIO":"5kB / 2kB","BlockIO":"8MB / 0B"}"#
        + "\n" + #"{"ID":"unrelated","Name":"other","CPUPerc":"12.25%"}"#
    let items = Docker.parseStats(stats, groups: ["site": "yard"])
    let web = try #require(items.first)
    #expect(items.count == 1)
    #expect(web.cpu == 165.3)
    #expect(web.memory == 1_342_177_280)
    #expect(web.network == "5kB / 2kB")
    #expect(web.group == "yard")
}

@Test func localEndpointGuard() async throws {
    let endpoint = try LocalDockerEndpoint.validate(context: "local", address: "unix:///var/run/docker.sock")
    #expect(endpoint.environment["DOCKER_HOST"] == endpoint.address)
    for address in ["ssh://mac.example", "tcp://127.0.0.1:2375", "https://example.com", "unix://remote/socket", ""] {
        #expect(throws: DockyardError.self) { try LocalDockerEndpoint.validate(context: "remote", address: address) }
    }
    let blocked = Docker(executable: URL(fileURLWithPath: "/usr/bin/false"), runner: Stub { _ in
        Issue.record("A remote context reached a subprocess.")
        return CommandResult(stdout: "")
    }, inherited: ["DOCKER_HOST": "ssh://example.com"])
    await #expect(throws: DockyardError.self) { try await blocked.requireLocal() }
}

@Test func executableDiscoveryAndEnvironment() throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appending(path: "test executable")
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    #expect(Executables.find("test executable", path: "/missing:" + root.path) == executable)
    #expect(Executables.find("test executable", override: root.path, path: root.path) == nil)
    let env = CommandEnvironment.standard(inherited: ["DOCKER_HOST": "ssh://bad", "PATH": ".:/custom/bin", "TERM": "xterm"])
    #expect(env["DOCKER_HOST"] == nil)
    #expect(env["PATH"]?.contains("/opt/homebrew/bin") == true)
    #expect(env["PATH"]?.contains(":/custom/bin") == true)
}

@Test func processArgumentsAndStreaming() async throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let content = "'foo'; $(echo bar) | path with spaces"
    let result = try await ProcessRunner().checked(Command(URL(fileURLWithPath: "/usr/bin/printf"), ["%s", content], directory: root))
    #expect(result.stdout == content)
    let pwd = try await ProcessRunner().checked(Command(URL(fileURLWithPath: "/bin/pwd"), [], directory: root))
    #expect(URL(fileURLWithPath: pwd.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path
        .replacingOccurrences(of: "/private/var/", with: "/var/") == root.path.replacingOccurrences(of: "/private/var/", with: "/var/"))
    let noisy = try await ProcessRunner(captureLimit: 32).run(Command(URL(fileURLWithPath: "/bin/sh"),
        ["-c", "dd if=/dev/zero bs=4096 count=100 2>/dev/null; dd if=/dev/zero bs=4096 count=100 >&2 2>/dev/null"]))
    #expect(noisy.stdout.utf8.count == 32)
    #expect(noisy.stderr.utf8.count == 32)
    #expect(noisy.truncated)
    let output = root.appending(path: "stdout file")
    try BackupFiles.emptyFile(output)
    let direct = try await ProcessRunner().checked(Command(URL(fileURLWithPath: "/usr/bin/printf"), ["%s", content], outputFile: output))
    #expect(direct.stdout.isEmpty)
    #expect(try String(contentsOf: output, encoding: .utf8) == content)
}

@Test func commandCancellationAndTimeout() async throws {
    let command = Command(URL(fileURLWithPath: "/bin/sleep"), ["20"], timeout: 20)
    let task = Task { try await ProcessRunner().run(command) }
    try await Task.sleep(for: .milliseconds(80))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    await #expect(throws: DockyardError.self) {
        try await ProcessRunner().run(Command(URL(fileURLWithPath: "/bin/sleep"), ["20"], timeout: 0.05))
    }
}

@Test func errorsAndRedaction() async throws {
    let runner = Stub { _ in CommandResult(stdout: "do not persist", stderr: "no space left", exitCode: 1) }
    do {
        _ = try await runner.checked(Command(URL(fileURLWithPath: "/usr/bin/false"), [], sensitive: true))
        Issue.record("Checked commands must throw on nonzero exit.")
    } catch let error as DockyardError {
        #expect(error.detail.contains("Free disk space"))
        #expect(!error.detail.contains("do not persist"))
    }
    let credentials = "MYSQL_PASSWORD=hunter2\nredis token=abc123\nAuthorization: Bearer abcd\nhttps://user:pass@example.com"
    let scrubbed = Redactor.clean(credentials)
    for secret in ["hunter2", "abc123", "abcd", "user:pass"] { #expect(!scrubbed.contains(secret)) }
}

@Test func backupNamesAndPublishCollision() throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let date = Date(timeIntervalSince1970: 0)
    #expect(BackupFiles.filename(project: "example", format: .gzip, date: date, timeZone: TimeZone(secondsFromGMT: 0)!) == "example-1970-01-01-000000.sql.gz")
    #expect(BackupFiles.filename(project: "../abc", database: "shop", format: .sql, template: "{project} {database}").contains("-abc shop"))
    let file = root.appending(path: "db.$ name.sql.gz")
    let temp = root.appending(path: "temporary")
    try Data("original".utf8).write(to: file)
    try Data("new".utf8).write(to: temp)
    #expect(throws: DockyardError.self) { try BackupFiles.publish(temp, to: file) }
    #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    #expect(Database.exportArguments(file: file, database: "shop").last == "--file=" + file.path)
    #expect(Database.importArguments(file: file, database: "shop").last == "--file=" + file.path)
    #expect(throws: DockyardError.self) { try Database.validateName("information_schema") }
    #expect(throws: DockyardError.self) { try Database.validateName("db; drop database") }
}

@Test func projectIdentityBeforeLifecycle() async throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let response = try report(root, name: "other")
    let runner = Stub { command in
        if command.arguments == ["describe", "-j"] { return CommandResult(stdout: response) }
        Issue.record("An unverified project reached a mutation.")
        return CommandResult(stdout: "")
    }
    let docker = Docker(executable: URL(fileURLWithPath: "/usr/bin/false"), runner: runner, inherited: [:])
    let cli = DDEV(executable: URL(fileURLWithPath: "/usr/bin/false"), docker: docker, runner: runner)
    let project = Project(name: "yard", root: root, type: "wordpress", status: .running)
    let endpoint = try LocalDockerEndpoint.validate(context: "local", address: "unix:///var/run/docker.sock")
    await #expect(throws: DockyardError.self) { try await cli.perform(.stop, project: project, endpoint: endpoint) }
}

@Test func failedBackupAbortsImportAndRemovesStage() async throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let response = try report(root)
    let id = String(repeating: "a", count: 64)
    let inspection: [[String: Any]] = [["Id": id, "Config": ["Labels": ["com.ddev.site-name": "yard", "com.ddev.approot": root.path]], "Mounts": []]]
    let json = String(decoding: try JSONSerialization.data(withJSONObject: inspection), as: UTF8.self)
    let source = root.appending(path: "source with spaces.sql")
    try Data("CREATE TABLE sample (id INT);\n".utf8).write(to: source)
    let runner = Stub { command in
        switch command.arguments.first {
        case "describe": return CommandResult(stdout: response)
        case "ps": return CommandResult(stdout: id + "\n")
        case "inspect": return CommandResult(stdout: json)
        case "export-db": return CommandResult(stdout: "", stderr: "disk full", exitCode: 1)
        default: Issue.record("Import reached an unexpected command: \(command.arguments.first ?? "")"); return CommandResult(stdout: "", exitCode: 1)
        }
    }
    let docker = Docker(executable: URL(fileURLWithPath: "/usr/bin/false"), runner: runner, inherited: ["DOCKER_HOST": "unix:///var/run/docker.sock"])
    let cli = DDEV(executable: URL(fileURLWithPath: "/usr/bin/false"), docker: docker, runner: runner)
    let project = Project(name: "yard", root: root, type: "wordpress", status: .running)
    do {
        try await Database(ddev: cli).importDump(source, project: project, database: "db", permitStart: false, backup: root.appending(path: "backup.sql"))
        Issue.record("Import succeeded despite a failed backup.")
    } catch let error as DockyardError { #expect(error.message.contains("backup failed")) }
    #expect(try !FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".dockyard-") })
}

@Test func replacementValidationAndReport() throws {
    var request = Replacement()
    #expect(throws: DockyardError.self) { try request.validate() }
    request.search = "https://demo.ddev.site"
    request.replacement = "https://example.com/\u{24}2"
    request.ignoreCase = true
    let args = try request.arguments(tables: ["a_posts", "a_meta"], dryRun: true)
    #expect(args.contains("--dry-run"))
    #expect(args.contains("--regex-flags=i"))
    #expect(args.contains("--skip-columns=guid"))
    #expect(!args.contains { $0.hasPrefix("--export") })
    #expect(throws: DockyardError.self) { try request.arguments(tables: ["--all-tables"], dryRun: false) }
    let counts = try WordPress.parseReport("Table\tColumn\tReplacements\tType\na_posts\turl\t2\tPHP\na_posts\tdata\t3\tPHP\nSuccess: 5 replacements to be made.", tables: ["a_posts"])
    #expect(counts.first?.count == 5)
}

@Test func exportSchemaAndDataVerification() throws {
    let root = try fixtureRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let sql = root.appending(path: "test.sql")
    let table = WPTable(name: "acme_options", primary: true, hasRows: true, type: "BASE TABLE")
    try Data("CREATE TABLE `acme_options` (id INT);\nINSERT INTO `acme_options` VALUES (1);\n".utf8).write(to: sql)
    try WordPress.verifyTables(sql, expected: [table])
    try Data("CREATE TABLE `acme_options` (id INT);\n".utf8).write(to: sql)
    #expect(throws: DockyardError.self) { try WordPress.verifyTables(sql, expected: [table]) }
}

@MainActor @Test func criticalOperationsAndUpdateDeferral() throws {
    let coordinator = CriticalOperations()
    let backup = try coordinator.acquire(["a"])
    let lifecycle = try coordinator.acquire(["b"])
    #expect(throws: DockyardError.self) { try coordinator.acquire(["a", "c"]) }
    #expect(!coordinator.updateEligible)
    var invoked = 0
    #expect(coordinator.postponeInstall { invoked += 1 })
    coordinator.release(backup)
    #expect(invoked == 0)
    coordinator.release(lifecycle)
    #expect(invoked == 1)
    #expect(throws: DockyardError.self) { try coordinator.acquire(["c"]) }
    coordinator.installationEnded()
    #expect(coordinator.updateEligible)
}

@Test func stableUpdateEligibility() {
    #expect(ReleaseVersion.canUpgrade(candidate: "1.1.0", build: "11", installedBuild: "10"))
    for candidate in ["1.1.0-beta", "01.1.0", "v1.1.0", "1.1"] {
        #expect(!ReleaseVersion.canUpgrade(candidate: candidate, build: "11", installedBuild: "10"))
    }
    #expect(!ReleaseVersion.canUpgrade(candidate: "1.1.0", build: "9", installedBuild: "10"))
    #expect(!ReleaseVersion.canUpgrade(candidate: "1.1.0", build: "10", installedBuild: "10"))
}
