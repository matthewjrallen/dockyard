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
    let runner = ProcessRunner()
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
    #expect(try await wp.preview(from, request: request).total > 0)
    let dump = try await wp.export(from, request: request, destination: output)
    #expect(dump.bytes > 0)
    #expect(dump.preserved && dump.skipped.contains("dockyard_outside_prefix"))
    try await Database(ddev: cli).importDump(output, project: into, database: "db", permitStart: false, backup: nil)
}
