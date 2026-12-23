import Foundation
import Testing
@testable import DockyardCore

private func project(_ name: String, _ status: ProjectStatus, type: String = "php") -> Project {
    Project(name: name, root: URL(fileURLWithPath: "/Projects/" + name, isDirectory: true),
            type: type, status: status, php: "8.3")
}

@Test func companionProjectsUseSharedStatusOverridesAndFavourites() {
    let favourite = project("Berry", .running, type: "wordpress")
    let starting = project("Apple", .stopped)
    let stopping = project("Citrus", .running)
    let projects = [favourite, starting, stopping]
    let overrides: [String: ProjectStatus] = [starting.id: .starting, stopping.id: .stopping]
    let favourites: Set<String> = [favourite.id]
    var preferences = CompanionPreferences()
    #expect(CompanionProjects.runningCount(projects, overrides: overrides) == 1)

    func groups(_ search: String = "", _ filter: CompanionProjects.Filter = .all) -> [CompanionProjects.Section: [Project]] {
        CompanionProjects.sections(projects, overrides: overrides, favourites: favourites,
                                   recent: [stopping.id: .now], preferences: preferences, search: search, filter: filter)
    }

    #expect(groups() == [.favourites: [favourite], .stopped: [starting], .running: [stopping]])
    #expect(groups("WordPress") == [.favourites: [favourite]])
    #expect(groups("", .running) == [.favourites: [favourite]])
    #expect(groups("", .favourites) == [.favourites: [favourite]])
    preferences.separateFavourites = false
    #expect(groups()[.running] == [favourite, stopping])
    preferences.showStopped = false
    preferences.sort = .recent
    #expect(groups()[.stopped] == nil)
    #expect(groups()[.running] == [stopping, favourite])
}

@Test func companionPreferenceRoundTripPreservesOlderApplicationSettings() throws {
    let name = "Dockyard.Companion." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    UpdateChannel.prerelease.save(in: defaults)
    defaults.set(DockyardTheme.cinder.rawValue, forKey: DockyardTheme.key)
    defaults.set("project/example", forKey: "lastProject")
    var settings = CompanionPreferences.stored(in: defaults)
    #expect(settings.visibility == .both)
    #expect(settings.display == .count)
    #expect(settings.visibleSeconds == 5)
    #expect(!settings.notifications)
    #expect(!settings.shortcutEnabled)
    #expect(settings.shortcut == nil)
    #expect(settings.runDuration == nil)
    #expect(!settings.shouldOpenWindow(loginLaunch: true))
    #expect(settings.shouldOpenWindow(loginLaunch: false))
    settings.defaultWindowClosed = true
    settings.loginWindowClosed = false
    #expect(settings.shouldOpenWindow(loginLaunch: true))
    #expect(!settings.shouldOpenWindow(loginLaunch: false))
    settings.visibility = .dock
    #expect(settings.shouldOpenWindow(loginLaunch: true))
    #expect(settings.shouldOpenWindow(loginLaunch: false))

    settings.visibility = .menuBar
    settings.display = .combined
    settings.shortcutEnabled = true
    settings.shortcut = .init(key: 30, modifiers: 6912, label: "⌃⌥⇧⌘]")
    settings.shortcutAction = .projects
    settings.runLimit = .custom
    settings.customRunMinutes = 95
    settings.excludedProjects = ["/Projects/Keep"]
    settings.save(in: defaults)
    let reopened = try #require(UserDefaults(suiteName: name))
    #expect(CompanionPreferences.stored(in: reopened) == settings)
    #expect(settings.runDuration == 5_700)
    #expect(UpdateChannel.stored(in: reopened) == .prerelease)
    #expect(reopened.string(forKey: DockyardTheme.key) == DockyardTheme.cinder.rawValue)
    #expect(reopened.string(forKey: "lastProject") == "project/example")
}

@Test func companionResourceFormattingAndDemandCoordination() {
    let sample = DockerSnapshot(context: "local", version: "1", cpuCount: 8, memoryAllocation: 8_000_000_000, running: 6, stopped: 0,
                                containers: [DockerContainer(id: "web", name: "web", group: "site", cpu: 140, memory: 1_800_000_000,
                                                              network: "", disk: "")])
    let combined = CompanionPreferences.Display.combined
    #expect(combined.title(count: 2, sample: sample, showsCount: true) == "2 · 140% · " + CompanionMetrics.memory(sample.ddevMemory))
    #expect(combined.title(count: 2, sample: sample, showsCount: false).hasPrefix("140%"))
    #expect(CompanionPreferences.Display.memory.title(count: nil, sample: nil, showsCount: false) == "–")
    #expect(CompanionPreferences.Display.count.title(count: nil, sample: sample, showsCount: true) == "–")
    #expect(CompanionPreferences.Display.icon.title(count: 2, sample: sample, showsCount: true).isEmpty)
    #expect(CompanionMetrics.interval(for: [nil, nil, nil]) == nil)
    #expect(CompanionMetrics.interval(for: [nil, nil, 30]) == 30)
    #expect(CompanionMetrics.interval(for: [5, 10, 30]) == 5)
}

@Test func companionNotificationDefaultsAndDockerTransitionDeduplication() {
    var preferences = CompanionPreferences()
    #expect(!preferences.notifies(.startFailed))
    preferences.notifications = true
    #expect(preferences.notifies(.startFailed))
    #expect(preferences.notifies(.backup))
    #expect(!preferences.notifies(.started))
    preferences.notificationEvents.remove(.backup)
    #expect(!preferences.notifies(.backup))

    var connection = DockerConnectionEvents()
    #expect(connection.observe(available: false) == nil)
    #expect(connection.observe(available: false) == nil)
    #expect(connection.observe(available: true) == .dockerRestored)
    #expect(connection.observe(available: false) == .dockerLost)
    #expect(connection.observe(available: false) == nil)
}

@Test func runningDurationReminderIsOncePerRun() {
    let start = Date(timeIntervalSince1970: 100)
    var monitor = RunningDurationMonitor()
    monitor.observe(running: ["site"], at: start)
    func action(_ elapsed: TimeInterval) -> RunningDurationMonitor.Action? {
        monitor.action(for: "site", at: start.addingTimeInterval(elapsed),
                       duration: 1_800, automatic: false, warning: 60, excluded: false, protected: false)
    }

    #expect(action(1_799) == nil)
    #expect(action(1_800) == .remind)
    #expect(action(3_600) == nil)
    monitor.observe(running: [], at: start.addingTimeInterval(3_601))
    monitor.observe(running: ["site"], at: start.addingTimeInterval(4_000))
    #expect(action(5_799) == nil)
    #expect(action(5_800) == .remind)
}

@MainActor @Test func timeBasedShutdownWaitsForWarningAndRespectsProtection() throws {
    let start = Date(timeIntervalSince1970: 100)
    let critical = CriticalOperations()
    var monitor = RunningDurationMonitor()
    monitor.observe(running: ["site"], at: start)

    func action(_ elapsed: TimeInterval, exclusion: Bool = false, terminal: Bool = false) -> RunningDurationMonitor.Action? {
        monitor.action(for: "site", at: start.addingTimeInterval(elapsed), duration: 1_800,
                       automatic: true, warning: 60, excluded: exclusion, protected: critical.active || terminal)
    }

    #expect(action(1_800, exclusion: true) == nil)
    #expect(action(1_800, terminal: true) == nil)
    let operation = try critical.acquire(["site"])
    #expect(action(1_800) == nil)
    critical.release(operation)
    #expect(action(1_800) == .warn)
    #expect(action(1_859) == nil)
    #expect(action(1_860, terminal: true) == nil)
    monitor.warningDismissed("site")
    #expect(action(1_860) == .warn)
    monitor.postpone("site", until: start.addingTimeInterval(3_700))
    #expect(action(3_699) == nil)
    #expect(action(3_700) == .warn)
    #expect(action(3_760) == .stop)
    monitor.keepRunning("site")
    #expect(action(7_000) == nil)
}

@Test func quickBackupPreservesConfiguredDatabaseAndCompressionArguments() throws {
    let directory = URL(fileURLWithPath: "/Backups/Project #1", isDirectory: true)
    let name = BackupFiles.filename(project: "Project", database: "reporting", format: .gzip, template: "{project}-{database}")
    let file = directory.appending(path: name)
    #expect(name == "Project-reporting.sql.gz")
    #expect(Database.exportArguments(file: file, database: "reporting") == ["export-db", "--database=reporting", "--file=" + file.path])
    #expect(throws: DockyardError.self) { try Database.validateName("--all") }
}

private let realCompanionFixture = ProcessInfo.processInfo.environment["DOCKYARD_COMPANION_PROJECT"] != nil

@Test(.enabled(if: realCompanionFixture, "Requires a disposable local Docker engine"))
func disposableCompanionLifecycleAndBackups() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["DOCKYARD_COMPANION_PROJECT"])
    let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    let directory = root.deletingLastPathComponent()
    try #require(directory.lastPathComponent.hasPrefix("dockyard-companion-test."))
    let runner = ProcessRunner()
    let docker = Docker(executable: try #require(Executables.find("docker")), runner: runner)
    let cli = DDEV(executable: try #require(Executables.find("ddev")), docker: docker, runner: runner)
    let endpoint = try await docker.requireLocal()
    let fixture = try await cli.inspect(root: root, endpoint: endpoint)
    try #require(fixture.name.hasPrefix("dy-companion-") && fixture.status == .stopped)

    _ = try await cli.perform(.start, project: fixture, endpoint: endpoint)
    _ = try await cli.perform(.restart, project: fixture, endpoint: endpoint)
    let running = try await cli.verify(fixture, endpoint: endpoint)
    #expect(running.status == .running)
    #expect(try await docker.snapshot().containers.contains { $0.group == running.name })

    let database = Database(ddev: cli)
    let first = directory.appending(path: "running.sql")
    #expect(try await database.backUp(running, to: first, temporarilyStart: false) > 0)
    try BackupFiles.verifySQL(first)
    #expect(try await cli.verify(fixture, endpoint: endpoint).status == .running)

    _ = try await cli.perform(.stop, project: fixture, endpoint: endpoint)
    let second = directory.appending(path: "stopped.sql.gz")
    #expect(try await database.backUp(fixture, to: second, temporarilyStart: true) > 0)
    try await database.checkGzip(second)
    #expect(try await cli.verify(fixture, endpoint: endpoint).status == .stopped)

    let bytes = try Data(contentsOf: second)
    await #expect(throws: DockyardError.self) {
        try await database.backUp(fixture, to: second, temporarilyStart: true)
    }
    #expect(try Data(contentsOf: second) == bytes)
    #expect(try await cli.verify(fixture, endpoint: endpoint).status == .stopped)
}

@Test func dockVisibilityHonoursStandaloneWindowsAndExplicitModes() {
    typealias Visibility = CompanionPreferences.Visibility
    func showsDock(_ mode: Visibility, enabled: Bool = true, open: Bool = false,
                   detached: Bool = false, statusItem: Bool = true) -> Bool {
        mode.showsDock(statusItemAvailable: statusItem, hidesDockWithoutWindows: enabled,
                       standaloneWindowOpen: open || detached, drawerDetached: detached)
    }

    #expect(showsDock(.both, enabled: false))
    #expect(!showsDock(.both))
    #expect(showsDock(.both, open: true))
    #expect(showsDock(.both, detached: true))
    #expect(showsDock(.dock))
    #expect(!showsDock(.menuBar, open: true))
    #expect(showsDock(.menuBar, detached: true))
    #expect(showsDock(.both, statusItem: false))
    #expect(showsDock(.menuBar, statusItem: false))
}
