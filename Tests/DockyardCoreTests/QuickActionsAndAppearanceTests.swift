import Foundation
import Testing
@testable import DockyardCore

@Test func opensProjectRootInVSCode() async throws {
    let root = URL(fileURLWithPath: "/Projects/Fish & Chips #1", isDirectory: true)
    let project = Project(name: "Fish & Chips", root: root, type: "php", status: .stopped, documentRoot: "public")
    try await ProjectQuickActions.openInEditor(project) { url in
        #expect(url == root)
        #expect(url.path.hasSuffix("Fish & Chips #1"))
    }
    await #expect(throws: DockyardError.self) {
        try await ProjectQuickActions.openInEditor(project) { _ in throw DockyardError("Visual Studio Code was not found.") }
    }
}

@Test func ddevPrefersOnlyTheSecureEquivalentOfThePrimaryWebsite() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root.appending(path: ".ddev"), withIntermediateDirectories: true)
    try Data().write(to: root.appending(path: ".ddev/config.yaml"))
    for (urls, expected) in [
        (["https://unrelated.ddev.site/store", "https://actual.test/store"], "https://actual.test/store"),
        (["https://unrelated.ddev.site/store", "https://actual.test"], "http://actual.test/store")
    ] {
        let raw: [String: Any] = ["name": "test", "approot": root.path, "status": "running",
                                   "primary_url": "http://actual.test/store", "urls": urls]
        let data = try JSONSerialization.data(withJSONObject: ["raw": raw])
        let project = try ProjectJSON.describe(String(decoding: data, as: UTF8.self))
        #expect(project.primaryURL?.absoluteString == expected)
    }
}

@Test func startsStoppedWebsiteOnlyWithConsentAndUsesFreshDDEVURL() async throws {
    let root = URL(fileURLWithPath: "/Projects/Website")
    let stopped = Project(name: "Website", root: root, type: "php", status: .stopped,
                          primaryURL: URL(string: "https://old.test"))
    var started = stopped
    started.status = .running
    started.primaryURL = URL(string: "https://custom-domain.test:8443")
    var events: [String] = []
    try await ProjectQuickActions.openWebsite(stopped, confirmStart: { _ in events.append("confirm"); return true },
                                              inspect: { events.append("inspect"); return stopped },
                                              start: { events.append("start"); return started },
                                              open: { events.append($0.absoluteString) })
    #expect(events == ["inspect", "confirm", "start", "https://custom-domain.test:8443"])
    try await ProjectQuickActions.openWebsite(stopped, confirmStart: { _ in false }, inspect: { stopped }, start: {
        Issue.record("Unexpected project start")
        return started
    }, open: { _ in Issue.record("Unexpected browser launch") })
    await #expect(throws: DockyardError.self) {
        try await ProjectQuickActions.openWebsite(stopped, confirmStart: { _ in true }, inspect: { stopped }, start: {
            throw DockyardError("DDEV start failed")
        }, open: { _ in Issue.record("Opened a website after failed startup") })
    }
    started.primaryURL = URL(string: "file:///tmp/index.html")
    await #expect(throws: DockyardError.self) {
        try await ProjectQuickActions.openWebsite(started, confirmStart: { _ in false }, inspect: { started },
                                                  start: { started }, open: { _ in Issue.record("Opened an invalid website") })
    }
}

@Test func appearanceMigrationPreservesModeAndTheme() throws {
    let fresh = "Dockyard.New." + UUID().uuidString
    let upgrade = "Dockyard.Upgrade." + UUID().uuidString
    let new = try #require(UserDefaults(suiteName: fresh))
    let previous = try #require(UserDefaults(suiteName: upgrade))
    defer {
        new.removePersistentDomain(forName: fresh)
        previous.removePersistentDomain(forName: upgrade)
    }
    DockyardTheme.migrate(new, domain: fresh)
    #expect(new.string(forKey: DockyardTheme.key) == DockyardTheme.tidal.rawValue)
    previous.set(AppearanceMode.dark.rawValue, forKey: "appearance")
    DockyardTheme.migrate(previous, domain: upgrade)
    #expect(previous.string(forKey: DockyardTheme.key) == DockyardTheme.system.rawValue)
    previous.set(DockyardTheme.fern.rawValue, forKey: DockyardTheme.key)
    let relaunched = try #require(UserDefaults(suiteName: upgrade))
    DockyardTheme.migrate(relaunched, domain: upgrade)
    #expect(relaunched.string(forKey: DockyardTheme.key) == DockyardTheme.fern.rawValue)
    #expect(relaunched.string(forKey: "appearance").flatMap(AppearanceMode.init(rawValue:)) == .dark)
}

@Test func updateChannelPersistsAndIncludesStableInBothModes() throws {
    let name = "Dockyard.UpdateChannel." + UUID().uuidString
    let preferences = try #require(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    #expect(UpdateChannel.stored(in: preferences) == .stable)
    #expect(UpdateChannel.stable.includes(nil))
    #expect(!UpdateChannel.stable.includes("beta"))
    UpdateChannel.prerelease.save(in: preferences)
    let relaunched = try #require(UserDefaults(suiteName: name))
    #expect(UpdateChannel.stored(in: relaunched).sparkleChannels == ["beta"])
    #expect(UpdateChannel.prerelease.includes(nil))
    #expect(UpdateChannel.prerelease.includes("beta"))
    #expect(!UpdateChannel.prerelease.includes("nightly"))
    #expect(!ReleaseVersion.canUpgrade(candidate: "1.2.0", build: "3", installedBuild: "4"))
    UpdateChannel.stable.save(in: relaunched)
    #expect(UpdateChannel.stored(in: preferences) == .stable)
}
