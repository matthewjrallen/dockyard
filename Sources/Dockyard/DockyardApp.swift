import AppKit
import DockyardCore
import Sparkle
import SwiftUI

@MainActor @Observable final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    private var updater: SPUUpdater?
    private var driver: ChannelUserDriver?
    private var pendingChannelReset = false
    private var stagedChannel: String?
    private(set) var allowsAutomaticUpdates = false
    private(set) var isRelaunchingForUpdate = false
    var channel = UpdateChannel.stored(in: .standard) {
        didSet {
            guard channel != oldValue else { return }
            channel.save(in: .standard)
            status = "Update channel changed to " + channel.rawValue + "."
            pendingChannelReset = true
            driver?.channelChanged()
            resetChannelIfIdle()
        }
    }
    var hasIneligibleStagedUpdate: Bool { !channel.includes(stagedChannel) }
    private var observations: [NSKeyValueObservation] = []
    var status = "This build has no update feed configured."
    var automaticallyChecks = false {
        didSet { if let updater, updater.automaticallyChecksForUpdates != automaticallyChecks { updater.automaticallyChecksForUpdates = automaticallyChecks } }
    }
    var automaticallyInstalls = false {
        didSet { if let updater, updater.automaticallyDownloadsUpdates != automaticallyInstalls { updater.automaticallyDownloadsUpdates = automaticallyInstalls } }
    }
    var available = false
    var canCheck = false
    var lastCheck: Date?

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1" }
    static var packagedAsPrerelease: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "DockyardPackagedAsPrerelease") as? Bool) == true
    }

    static var repository: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "DockyardRepositoryURL") as? String).flatMap(ProjectJSON.webURL)
    }

    func start() {
        guard updater == nil, let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              ProjectJSON.webURL(feed)?.scheme == "https", let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let driver = ChannelUserDriver(hostBundle: .main, delegate: nil)
        driver.allows = { [weak self] in self?.channel.includes($0.channel) == true }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do { try updater.start() }
        catch { status = error.localizedDescription; return }
        self.updater = updater
        self.driver = driver
        allowsAutomaticUpdates = updater.allowsAutomaticUpdates
        available = true
        status = "Sparkle is ready."
        sync(updater)
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.syncCurrent() } },
            updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.syncCurrent() } },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.syncCurrent() } },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.syncCurrent() } }
        ]
    }

    private func syncCurrent() { if let updater { sync(updater) } }
    private func sync(_ updater: SPUUpdater) {
        automaticallyChecks = updater.automaticallyChecksForUpdates
        automaticallyInstalls = updater.automaticallyDownloadsUpdates
        canCheck = updater.canCheckForUpdates
        lastCheck = updater.lastUpdateCheckDate
    }

    func check() {
        guard canCheck else { return }
        status = "Checking for updates…"
        updater?.checkForUpdates()
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { channel.sparkleChannels }

    private func resetChannelIfIdle() {
        guard pendingChannelReset, let updater, !updater.sessionInProgress else { return }
        pendingChannelReset = false
        updater.resetUpdateCycle()
        if hasIneligibleStagedUpdate { updater.checkForUpdates() }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        stagedChannel = item.channel
        if hasIneligibleStagedUpdate { pendingChannelReset = true }
        return false
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if state.stage == .installing {
            stagedChannel = choice == .skip ? nil : item.channel
            if choice == .skip, !channel.includes(item.channel) { pendingChannelReset = true }
        }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard channel.includes(item.channel), ReleaseVersion.canUpgrade(candidate: item.displayVersionString, build: item.versionString, installedBuild: Self.build) else {
            throw DockyardError("The update feed did not provide an eligible build for the selected channel.")
        }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        isRelaunchingForUpdate = true
        let postponed = CriticalOperations.shared.postponeInstall(installHandler)
        status = postponed ? "Installation is waiting for Dockyard’s active operations." : "Installing update…"
        return postponed
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        sync(updater)
        isRelaunchingForUpdate = false
        if let error {
            let failure = error as NSError
            if failure.domain == SUSparkleErrorDomain && failure.code == SUError.noUpdateError.rawValue {
                status = "Dockyard is up to date."
            } else { status = error.localizedDescription }
            CriticalOperations.shared.installationEnded()
        } else if status == "Checking for updates…" { status = "Update check complete." }
        if pendingChannelReset { Task { @MainActor in resetChannelIfIdle() } }
    }
}

/// Uses Sparkle's normal dialogs and skips a cached candidate when its channel is no longer selected.
@MainActor private final class ChannelUserDriver: SPUStandardUserDriver {
    var allows: (SUAppcastItem) -> Bool = { _ in false }
    private var current: SUAppcastItem?
    private var reply: ((SPUUserUpdateChoice) -> Void)?

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let eligible = allows(appcastItem)
        current = appcastItem
        guard eligible else { reply(.skip); return }
        self.reply = reply
        super.showUpdateFound(with: appcastItem, state: state) { [weak self] choice in
            guard let self, let response = self.reply else { return }
            self.reply = nil
            response(choice)
        }
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let current, !allows(current) { reply(.skip); return }
        self.reply = reply
        super.showReady(toInstallAndRelaunch: { [weak self] choice in
            guard let self, let response = self.reply else { return }
            self.reply = nil
            response(choice)
        })
    }

    func channelChanged() {
        guard let current, !allows(current), let reply else { return }
        self.reply = nil
        dismissUpdateInstallation()
        reply(.skip)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { Updates.shared.start() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Updates.shared.hasIneligibleStagedUpdate { return .terminateCancel }
        // Sparkle can also install on a normal quit. Keep that path behind the same safeguard.
        if CriticalOperations.shared.active {
            let alert = NSAlert()
            alert.messageText = "Dockyard is working"
            alert.informativeText = "Wait for the active project operations to finish before quitting or updating."
            alert.runModal()
            return .terminateCancel
        }
        if !TerminalSessions.shared.sessions.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Close active terminal sessions?"
            alert.informativeText = "Quitting or updating ends the running shells and their foreground processes."
            alert.addButton(withTitle: "Close Sessions")
            alert.addButton(withTitle: "Keep Dockyard Open")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            TerminalSessions.shared.closeAll()
        }
        return .terminateNow
    }
}

extension Notification.Name {
    static let focusSearch = Notification.Name("Dockyard.FocusSearch")
    static let toggleTerminal = Notification.Name("Dockyard.ToggleTerminal")
}

@main struct DockyardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = WorkspaceModel()
    @AppStorage("appearance") private var appearance = AppearanceMode.system
    @AppStorage(DockyardTheme.key) private var theme = DockyardTheme.tidal
    @AppStorage("terminalShortcut") private var terminalShortcut = TerminalShortcut.control

    init() {
        if let domain = Bundle.main.bundleIdentifier { DockyardTheme.migrate(.standard, domain: domain) }
    }

    var body: some Scene {
        Window("Dockyard", id: "workspace") {
            ThemedScene(theme: theme) { WorkspaceView(model: model) }
                .preferredColorScheme(scheme)
                .frame(minWidth: 820, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updates.shared.check() }.disabled(!Updates.shared.canCheck)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Project…") { model.sheet = .newProject }
                    .keyboardShortcut("n").disabled(!model.dependencies.ready || model.coordinator.active)
                Button("Open DDEV Project…") { Task { await model.openFolder() } }
                    .keyboardShortcut("o")
                    .disabled(!model.dependencies.ready)
            }
            CommandMenu("Project") {
                Button("Refresh Projects") { Task { await model.refresh(redetect: true, report: true) } }.keyboardShortcut("r")
                Button("Search Projects") { NotificationCenter.default.post(name: .focusSearch, object: nil) }.keyboardShortcut("f")
                Divider()
                Button("Open Website") {
                    if let project = model.selectedProject { Task { await model.openWebsite(project, useDefaultBrowser: false) } }
                }.keyboardShortcut(.return).disabled(model.selectedProject.map { !model.canOpenWebsite($0) } ?? true)
                Button("Open in Editor") {
                    if let project = model.selectedProject { Task { do { try await Desktop.editor(project.root) } catch { model.show(error) } } }
                }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model.selectedProject == nil)
                Button("Start Project") { lifecycle(.start) }.keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.selectedProject?.status != .stopped)
                Button("Stop Project") { lifecycle(.stop) }.keyboardShortcut("x", modifiers: [.command, .shift])
                    .disabled(model.selectedProject?.status != .running)
                Divider()
                Button("Export Database…") { if let project = model.selectedProject { model.sheet = .export(project) } }
                    .keyboardShortcut("e").disabled(model.selectedProject?.status != .running)
                Button("Import Database…") { if let project = model.selectedProject { model.sheet = .importDump(project, nil) } }
                    .keyboardShortcut("i").disabled(model.selectedProject == nil)
                Button("Toggle Integrated Terminal") { NotificationCenter.default.post(name: .toggleTerminal, object: nil) }
                    .keyboardShortcut("`", modifiers: terminalShortcut.modifiers)
                    .disabled(model.selectedProject == nil)
                Button("Back Up All Projects…") { model.sheet = .backupAll }.disabled(model.projects.isEmpty)
            }
        }

        Settings {
            ThemedScene(theme: theme) { SettingsView(model: model, updates: Updates.shared) }
                .preferredColorScheme(scheme)
        }
    }

    private var scheme: ColorScheme? { appearance == .light ? .light : appearance == .dark ? .dark : nil }

    private func lifecycle(_ action: Lifecycle) {
        if let project = model.selectedProject { Task { await model.perform(action, on: [project]) } }
    }
}
