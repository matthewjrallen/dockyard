import Foundation
import Testing
@testable import DockyardCore

private let help = """
  --project-type string Provide the project type (one of php, wordpress, wp-bedrock, laravel, drupal).
  --auto[=true|false] Use defaults
  --project-name string
  --docroot string
  --php-version string (default "8.4")
  --database string (default "mariadb:11.8")
  --webserver-type string
  --disable-settings-management[=true|false]
  --nodejs-version string
  --xdebug-enabled[=true|false]
  --additional-hostnames string
  --additional-fqdns string
"""
private let capabilities = CreationCapabilities(help: help, version: "ddev v1.25.6", suffix: "local.test")

@Test func wizardNamesAndCapabilities() throws {
    #expect(CreationPlan.slug("  Café Site & Store! ") == "cafe-site-store")
    #expect(capabilities.types.contains("wp-bedrock"))
    #expect(capabilities.phpDefault == "8.4")
    var plan = CreationPlan()
    plan.name = "site"
    plan.preset.kind = "static"
    plan.preset.docroot = "public files"
    plan.directory = URL(fileURLWithPath: "/private/tmp/A Project")
    plan.preset.php = "8.4"
    let args = try plan.configuration(capabilities)
    #expect(args.contains("--project-type=php"))
    #expect(args.contains("--docroot=public files"))
    plan.preset.php = "9.9"
    #expect(throws: DockyardError.self) { try plan.configuration(capabilities) }
}

@Test func wizardRejectsDuplicateAndEscapingDocroot() throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let other = parent.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let project = Project(name: "existing", root: other, type: "php", status: .stopped)
    #expect(throws: DockyardError.self) { try CreationPlan.rejectDuplicate("Existing", root: parent, projects: [project]) }
    #expect(throws: DockyardError.self) { try CreationPlan.docroot("../outside", in: parent) }
    try FileManager.default.createSymbolicLink(at: parent.appending(path: "public"), withDestinationURL: URL(fileURLWithPath: "/"))
    #expect(throws: DockyardError.self) { try CreationPlan.docroot("public", in: parent) }
}

@Test func wizardDetectsFilesAndPersistsOnlyPresetFields() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let web = root.appending(path: "web/wp")
    try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: web.appending(path: "wp-load.php"))
    let detected = CreationPlan.detect(in: root)
    #expect(detected.type == "wp-bedrock")
    #expect(detected.docroot == "web")
    var plan = CreationPlan()
    plan.password = "test-password-must-not-persist"
    plan.dump = URL(fileURLWithPath: "/private/tmp/private.sql")
    plan.preset.docroot = "web"
    let data = try JSONEncoder().encode(plan.preset)
    #expect(try JSONDecoder().decode(CreationPreset.self, from: data) == plan.preset)
    #expect(!String(decoding: data, as: UTF8.self).contains("password"))
    #expect(!String(decoding: data, as: UTF8.self).contains("private.sql"))
}

@Test func wizardValidatesGitArgumentsAndSensitiveInputDisplay() throws {
    var plan = CreationPlan()
    plan.gitURL = "https://user:password@example.invalid/repo"
    #expect(throws: DockyardError.self) { try plan.gitArguments() }
    plan.gitURL = "git@example.invalid:owner/repo.git"
    plan.gitRef = "feature/new-homepage"
    #expect(try plan.gitArguments().suffix(2) == ["--", plan.gitURL])
    var process = Command(URL(fileURLWithPath: "/bin/cat"), [], sensitive: true)
    process.input = Data("private-input".utf8)
    #expect(!process.display.contains("private-input"))
}

@Test func wizardArchiveRejectsSymlinksAndConfinedExtraction() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let files = root.appending(path: "files")
    let output = root.appending(path: "output")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let content = Data("hello".utf8)
    let file = files.appending(path: "index with spaces.html")
    try content.write(to: file)
    let archive = root.appending(path: "site.zip")
    let runner = ProcessRunner()
    let zip = URL(fileURLWithPath: "/usr/bin/zip")
    _ = try await runner.checked(Command(zip, ["-q", archive.path, file.lastPathComponent], directory: files))
    #expect(try ProjectArchive.review(archive).map(\.name) == [file.lastPathComponent])
    try await ProjectArchive.extract(archive, into: output, runner: runner)
    #expect(try Data(contentsOf: output.appending(path: file.lastPathComponent)) == content)
    await #expect(throws: DockyardError.self) { try await ProjectArchive.extract(archive, into: output, runner: runner) }
    let link = files.appending(path: "unsafe")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/"))
    _ = try await runner.checked(Command(zip, ["-qy", archive.path, link.lastPathComponent], directory: files))
    #expect(throws: DockyardError.self) { try ProjectArchive.review(archive) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["DOCKYARD_WIZARD_FIXTURE"] != nil))
func disposableWizardCreatesPHPStaticExistingAndWordPress() async throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DOCKYARD_WIZARD_FIXTURE"])).resolvingSymlinksInPath()
    let tag = try #require(ProcessInfo.processInfo.environment["DOCKYARD_WIZARD_TAG"])
    try #require(root.lastPathComponent.hasPrefix("dockyard-wizard.") && tag.count == 8)
    let runner = ProcessRunner()
    let docker = Docker(executable: try #require(Executables.find("docker")), runner: runner)
    let cli = DDEV(executable: try #require(Executables.find("ddev")), docker: docker, runner: runner)
    let caps = try await CreationCapabilities.fetch(cli)
    try #require(try await cli.list().isEmpty)
    let creator = ProjectCreator(cli: cli)

    for kind in ["php", "static", "existing", "wordpress", "publicwp"] {
        var plan = CreationPlan()
        plan.name = "dy-\(kind)-\(tag)"
        plan.directory = root.appending(path: kind + " with spaces")
        plan.preset.kind = kind == "publicwp" ? "wordpress" : kind == "existing" ? "php" : kind
        plan.preset.start = plan.isWordPress
        plan.preset.backups = false
        plan.siteTitle = "Dockyard disposable fixture"
        plan.email = "dockyard@example.invalid"
        plan.password = UUID().uuidString
        if kind == "publicwp" { plan.preset.docroot = "public" }
        if kind == "existing" {
            plan.source = .existing
            try FileManager.default.createDirectory(at: plan.directory, withIntermediateDirectories: false)
            try Data("Existing file".utf8).write(to: plan.directory.appending(path: "index.php"))
        }
        let made = try await creator.create(plan, capabilities: caps, progress: { print("Wizard fixture \(kind): \($0)") }, output: { _ in })
        #expect(made.project.name == plan.name)
        if plan.isWordPress { #expect(made.installed && made.project.status == .running) }
        if kind == "existing" { #expect(try String(contentsOf: plan.directory.appending(path: "index.php"), encoding: .utf8) == "Existing file") }
    }
}
