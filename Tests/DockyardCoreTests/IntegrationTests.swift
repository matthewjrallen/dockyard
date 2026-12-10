import Foundation
import Testing
@testable import DockyardCore

private let enabled = ProcessInfo.processInfo.environment["DOCKYARD_INTEGRATION_SOURCE"] != nil

@Test(.enabled(if: enabled, "Requires Tests/Integration/wordpress.sh in a disposable environment"))
func disposableWordPressExport() async throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["DOCKYARD_INTEGRATION_SOURCE"]), isDirectory: true).resolvingSymlinksInPath()
    let target = URL(fileURLWithPath: try #require(env["DOCKYARD_INTEGRATION_TARGET"]), isDirectory: true).resolvingSymlinksInPath()
    let output = URL(fileURLWithPath: try #require(env["DOCKYARD_INTEGRATION_OUTPUT"]))
    let base = source.deletingLastPathComponent()
    try #require(base.lastPathComponent.hasPrefix("dockyard-integration."))
    try #require(base == target.deletingLastPathComponent())
    try #require(base.path == output.deletingLastPathComponent().resolvingSymlinksInPath().path)
    let runner = FixtureDiagnostics()
    let docker = Docker(executable: try #require(Executables.find("docker")), runner: runner)
    let cli = DDEV(executable: try #require(Executables.find("ddev")), docker: docker, runner: runner)
    let endpoint = try await docker.requireLocal()
    let from = try await cli.inspect(root: source, endpoint: endpoint)
    let into = try await cli.inspect(root: target, endpoint: endpoint)
    try #require(from.name.hasPrefix("dockyard-source-") && into.name.hasPrefix("dockyard-target-"))
    try #require(from.name.dropFirst("dockyard-source-".count) == into.name.dropFirst("dockyard-target-".count))
    try #require(from.root != into.root)
    var request = Replacement()
    request.search = try #require(env["DOCKYARD_INTEGRATION_OLD"])
    request.replacement = try #require(env["DOCKYARD_INTEGRATION_NEW"])
    let wp = WordPress(ddev: cli)
    let details = try await wp.details(from)
    #expect(details.home == request.search)
    #expect(try await !wp.components(from, kind: "plugin").isEmpty)
    #expect(try await wp.components(from, kind: "theme").contains { $0.status == "active" })
    let iconStore = ProjectIconStore(directory: base.appending(path: "icons"))
    let testIcon = ProjectIconStore(directory: base.appending(path: "icon-references"))
    let attachment = source.appending(path: "public/fixture-icon.png")
    let expectedIcon = try await testIcon.choose(attachment, for: from)
    let theme = try #require(try await wp.iconMetadata(from).themeDirectories.first)
    let themeRoot = source.appending(path: theme)
    let favicon = themeRoot.appending(path: "favicon.png")
    let touch = themeRoot.appending(path: "apple-touch-icon.png")
    let otherImage = source.appending(path: "public/fixture-touch.png")
    try FileManager.default.copyItem(at: otherImage, to: favicon)
    try FileManager.default.copyItem(at: otherImage, to: touch)
    #expect(await iconStore.refresh(from, ddev: cli) == expectedIcon)
    _ = try await runner.checked(cli.command(["wp", "option", "delete", "site_icon"], root: source, endpoint: endpoint))
    let expectedFallback = try await testIcon.choose(otherImage, for: from)
    #expect(await iconStore.refresh(from, ddev: cli, force: true) == expectedFallback)
    try FileManager.default.removeItem(at: touch)
    #expect(await iconStore.refresh(from, ddev: cli, force: true) == expectedFallback)

    #expect(try await wp.preview(from, request: request).total > 0)
    let liveOutput = base.appending(path: "live-transformed.sql")
    #expect(try await wp.export(from, request: request, destination: liveOutput).bytes > 0)

    let backup = base.appending(path: "source.sql.gz")
    _ = try await Database(ddev: cli).export(from, database: "db", destination: backup)
    let initialBytes = try Data(contentsOf: backup)
    _ = try await runner.checked(cli.command(["wp", "option", "update", "dockyard_backup_marker", request.search + "/live"], root: source, endpoint: endpoint))
    #expect(try await wp.tables(from, backup: backup).contains { $0.name == "yard_options" })
    #expect(try await wp.preview(from, request: request, backup: backup).total > 0)
    let dump = try await wp.export(from, request: request, destination: output, backup: backup)
    #expect(dump.bytes > 0)
    #expect(dump.preserved && dump.skipped.contains("dockyard_outside_prefix"))
    #expect(try Data(contentsOf: backup) == initialBytes)
    let remaining = try await docker.run(["ps", "-a", "--filter", "name=dockyard-backup-", "--format", "{{.Names}}"], on: endpoint)
    #expect(remaining.isEmpty)
    try await Database(ddev: cli).importDump(output, project: into, database: "db", permitStart: false, backup: nil)
}

private struct FixtureDiagnostics: CommandRunning {
    func run(_ command: Command) async throws -> CommandResult {
        let result = try await ProcessRunner().run(command)
        if result.exitCode != 0 && !command.arguments.contains("--connect-timeout=2") {
            let recognized = command.arguments.filter { ["inspect", "wp", "getent", "cat", "help", "eval", "plugin", "theme", "list", "search-replace", "mariadb-dump", "export-db", "import-db"].contains($0) }
            print("Disposable fixture command failed: " + recognized.joined(separator: " ") + " (" + String(result.exitCode) + ")")
            print(Redactor.clean(result.stderr))
        }
        return result
    }
}
