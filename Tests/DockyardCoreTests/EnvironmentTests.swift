import Foundation
import Testing
@testable import DockyardCore

private let realConfiguration = ProcessInfo.processInfo.environment["DOCKYARD_ENVIRONMENT_PROJECT"] != nil

private func sandbox() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "dockyard-environment-unit-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func service() -> EnvironmentService {
    let runner = ProcessRunner()
    let inert = URL(fileURLWithPath: "/usr/bin/false")
    return EnvironmentService(DDEV(executable: inert, docker: Docker(executable: inert, runner: runner), runner: runner))
}

private let capabilities = CreationCapabilities(help: """
  --php-version string (default "8.4")
  --additional-hostnames string
  --webserver-type string nginx-fpm/apache-fpm/generic
  --performance-mode string "global", "none", "mutagen"
  --xdebug-enabled[=true|false] Enable Xdebug
  --web-environment string Configure variables
""", version: "v1.25.6", suffix: "ddev.site")

@Test func environmentDraftValidationAndOriginalYAML() async throws {
    let root = try sandbox()
    defer { try? FileManager.default.removeItem(at: root) }
    let project = Project(name: "fixture", root: root, type: "php", status: .stopped)
    let base = root.appending(path: "config.yaml")
    let managed = root.appending(path: EnvironmentSnapshot.overrideName)
    let original = Data("# comment\nphp_version: '8.3'\ncustom_key: {keep: value}\n".utf8)
    try original.write(to: base)
    let mapping = try await service().yaml(original)
    #expect(mapping["php_version"] as? String == "8.3")
    #expect((mapping["custom_key"] as? [String: String])?["keep"] == "value")
    let snapshot = EnvironmentSnapshot(files: [base: original], managed: managed, effective: ["php_version": "8.3"], sources: [:],
                                       editable: ["php_version", "additional_hostnames", "xdebug_enabled"],
                                       customFiles: [], database: "mariadb:10.11", managedValues: [:])
    var draft = EnvironmentDraft()
    draft.set("8.3", field: "php_version", original: "8.3")
    #expect(draft.isEmpty)
    draft.set("99.0", field: "php_version", original: "8.3")
    #expect(throws: DockyardError.self) { try service().proposal(draft, baseline: snapshot, project: project, capabilities: capabilities) }
    draft.set("8.4", field: "php_version", original: "8.3")
    draft.set("project-copy", field: "additional_hostnames", original: "")
    draft.set("false", field: "xdebug_enabled", original: "true")
    let proposed = try service().proposal(draft, baseline: snapshot, project: project, capabilities: capabilities)
    let bytes = try #require(proposed)
    let override = try await service().yaml(bytes)
    #expect(override["override_config"] as? Bool == true)
    #expect(override["xdebug_enabled"] as? Bool == false)
    #expect(override["additional_hostnames"] as? [String] == ["project-copy"])
    try EnvironmentFiles.write(bytes, to: managed)
    #expect(try Data(contentsOf: base) == original)
    #expect(try EnvironmentService.managedSettings(bytes)["php_version"] == "8.4")
    let altered = EnvironmentSnapshot(files: [base: original, managed: bytes], managed: managed, effective: snapshot.effective,
                                      sources: [:], editable: [], customFiles: [], database: snapshot.database, managedValues: [:])
    #expect(throws: DockyardError.self) { try EnvironmentService.requireUnchanged(snapshot, altered) }
    #expect(EnvironmentService.filesChanged(snapshot))
}

@Test func environmentHistoryRetentionAndRedaction() throws {
    let root = try sandbox()
    defer { try? FileManager.default.removeItem(at: root) }
    let project = Project(name: "fixture", root: root, type: "php", status: .stopped)
    let history = EnvironmentHistory(root: root.appending(path: "history"))
    let original = EnvironmentHistoryEntry(changes: ["PHP version"], previous: nil, restart: false, result: "Prepared")
    try history.append(original, project: project, retention: 1)
    try history.append(.init(id: original.id, changes: original.changes, previous: nil, restart: true, result: "Applied"), project: project, retention: 1)
    #expect(try history.entries(project).count == 1)
    #expect(try history.entries(project).first?.restart == true)
    let check = DiagnosticCheck("Credentials", .warning, "Credentials were redacted", details: "DATABASE_PASSWORD=anything")
    #expect(!check.details.contains("anything"))
    #expect(check.details.contains("[redacted]"))
}

@Test func environmentMigrationRefusesMissingBackupAndUnsupportedPaths() async throws {
    #expect(EnvironmentMigration.targets(from: "postgres:15", supported: capabilities.databases).isEmpty)
    #expect(EnvironmentMigration.targets(from: "mariadb:10.11", supported: ["mariadb:11.4", "postgres:16"]) == ["mariadb:11.4"])
    #expect(EnvironmentMigration.targets(from: "mysql:8.0", supported: ["mariadb:11.8", "mysql:8.4"]) == ["mysql:8.4"])
    let root = try sandbox()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appending(path: "missing.sql.gz")
    await #expect(throws: (any Error).self) {
        try await EnvironmentMigration.afterVerifiedBackup({ archive }, execute: { _ in
            Issue.record("Migration ran after an unverified backup")
        })
    }
}

@Test func xdebugAndFilesystemDiagnostics() throws {
    #expect(EnvironmentService.xdebugState("xdebug enabled\n") == .enabled)
    #expect(EnvironmentService.xdebugState("Xdebug is disabled") == .disabled)
    #expect(EnvironmentService.xdebugState("error: service unavailable") == .unavailable)
    let root = try sandbox()
    defer { try? FileManager.default.removeItem(at: root) }
    let link = root.appending(path: "broken")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "missing"))
    try Data("SQL".utf8).write(to: root.appending(path: "public.sql"))
    let project = Project(name: "fixture", root: root, type: "php", status: .stopped)
    let (results, size) = EnvironmentDiagnostics.filesystem(project, inspectFiles: true)
    let scan = try #require(results.first { $0.name == "Filesystem scan" })
    #expect(scan.status == .warning && scan.details.contains("public.sql") && scan.details.contains("broken"))
    #expect(size == 3)
}

@Test(.enabled(if: realConfiguration, "Requires the disposable environment fixture"))
func disposableEnvironmentConfiguration() async throws {
    let process = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: try #require(process["DOCKYARD_ENVIRONMENT_PROJECT"]), isDirectory: true).resolvingSymlinksInPath()
    try #require(root.deletingLastPathComponent().lastPathComponent.hasPrefix("dockyard-env-test."))
    let runner = ProcessRunner()
    let cli = DDEV(executable: try #require(Executables.find("ddev")),
                   docker: Docker(executable: try #require(Executables.find("docker")), runner: runner), runner: runner)
    let endpoint = try await cli.docker.requireLocal()
    let project = try await cli.inspect(root: root, endpoint: endpoint)
    try #require(project.name.hasPrefix("dy-env-") && project.status == .stopped)
    let service = EnvironmentService(cli)
    let caps = try await CreationCapabilities.fetch(cli)
    let initial = try await service.load(project, capabilities: caps, endpoint: endpoint)
    #expect(initial.effective["php_version"] == "8.3")
    var draft = EnvironmentDraft()
    for (key, value) in ["php_version": "8.4", "webserver_type": "apache-fpm", "nodejs_version": "22",
                         "docroot": "public", "additional_hostnames": "preview-copy", "xdebug_enabled": "false"] {
        draft.set(value, field: key, original: initial.effective[key] ?? "")
    }
    let bytes = try service.proposal(draft, baseline: initial, project: project, capabilities: caps)
    let updated = try await service.apply(bytes, draft: draft, baseline: initial, project: project, capabilities: caps, endpoint: endpoint)
    for (key, value) in draft.edits { #expect(updated.effective[key] == value) }
    #expect(try await cli.verify(project, endpoint: endpoint).status == .stopped)
    #expect(initial.files.first(where: { $0.key.path == project.config.path })?.value == updated.files.first(where: { $0.key.path == project.config.path })?.value)
    let external = project.config.deletingLastPathComponent().appending(path: "config.zzz-user.yaml")
    try Data("php_version: '8.5'\n".utf8).write(to: external)
    let changed = try await service.load(project, capabilities: caps, endpoint: endpoint)
    #expect(changed.effective["php_version"] == "8.5")
    #expect(!changed.editable.contains("php_version"))
    #expect(throws: DockyardError.self) { try EnvironmentService.requireUnchanged(updated, changed) }
    try FileManager.default.removeItem(at: external)
    var reset = EnvironmentDraft()
    for key in updated.managedValues.keys { reset.reset(key) }
    let restored = try await service.apply(nil, draft: reset, baseline: updated, project: project, capabilities: caps, endpoint: endpoint)
    #expect(restored.files == initial.files)
    #expect(restored.effective == initial.effective)
}

private let realRuntime = ProcessInfo.processInfo.environment["DOCKYARD_ENVIRONMENT_RUNTIME"] == "1"

@Test(.enabled(if: realRuntime, "Requires a disposable local Docker engine"))
func disposableEnvironmentRuntimeAndMigration() async throws {
    let process = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: try #require(process["DOCKYARD_ENVIRONMENT_PROJECT"]), isDirectory: true).resolvingSymlinksInPath()
    let base = root.deletingLastPathComponent()
    try #require(base.lastPathComponent.hasPrefix("dockyard-env-test."))
    let runner = ProcessRunner()
    let cli = DDEV(executable: try #require(Executables.find("ddev")),
                   docker: Docker(executable: try #require(Executables.find("docker")), runner: runner), runner: runner)
    let endpoint = try await cli.docker.requireLocal()
    let project = try await cli.inspect(root: root, endpoint: endpoint)
    try #require(project.name.hasPrefix("dy-env-"))
    let engine = EnvironmentService(cli)
    let caps = try await CreationCapabilities.fetch(cli)
    _ = try await engine.output(["start"], for: project, on: endpoint, timeout: nil)
    #expect(try await engine.setXdebug(true, project: project) == .enabled)
    #expect(try await engine.setXdebug(false, project: project) == .disabled)
    let initial = try await engine.load(project, capabilities: caps, endpoint: endpoint)
    var draft = EnvironmentDraft()
    draft.set("8.4", field: "php_version", original: initial.effective["php_version"] ?? "")
    let update = try engine.proposal(draft, baseline: initial, project: project, capabilities: caps)
    let updated = try await engine.apply(update, draft: draft, baseline: initial, project: project, capabilities: caps, endpoint: endpoint)
    _ = try await engine.output(["restart"], for: project, on: endpoint, timeout: nil)
    #expect(try await engine.output(["exec", "php", "-r", "echo PHP_VERSION;"], for: project, on: endpoint).hasPrefix("8.4."))
    // MariaDB can seed an empty test schema. This disposable fixture needs only db.
    _ = try await engine.output(["mysql", "--protocol=socket", "--user=root", "-e", """
        DROP DATABASE IF EXISTS test;
        CREATE TABLE db.dockyard_data (id INT PRIMARY KEY, payload VARCHAR(100) NOT NULL);
        INSERT INTO db.dockyard_data VALUES (1, 'a disposable representative row'), (2, 'another row');
        """], for: project, on: endpoint)
    let migrator = EnvironmentMigration(engine)
    let preparation = try await migrator.inspect(project, snapshot: updated, target: "mariadb:11.4", capabilities: caps, endpoint: endpoint)
    let invalid = base.appending(path: "no-backup-directory")
    try Data("This is a regular file".utf8).write(to: invalid)
    await #expect(throws: (any Error).self) {
        try await migrator.migrate(project, baseline: updated, prepared: preparation, capabilities: caps, storage: invalid) { _ in }
    }
    #expect(try await engine.output(["utility", "get-volume-db-version"], for: project, on: endpoint)
        .trimmingCharacters(in: .whitespacesAndNewlines) == "mariadb:10.11")
    let archive = try await migrator.migrate(project, baseline: updated, prepared: preparation, capabilities: caps,
                                              storage: base.appending(path: "backups")) { _ in }
    let migrated = try await engine.load(project, capabilities: caps, endpoint: endpoint)
    #expect(migrated.database == "mariadb:11.4")
    #expect(try await engine.output(["mysql", "--batch", "--skip-column-names", "-e", "SELECT payload FROM db.dockyard_data ORDER BY id"],
                                   for: project, on: endpoint).contains("a disposable representative row"))
    #expect(try BackupFiles.size(archive.appending(path: "db.sql.gz")) > 0)
    #expect(FileManager.default.fileExists(atPath: archive.appending(path: "project-configuration/config.yaml").path))
}
