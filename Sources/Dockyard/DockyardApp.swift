import AppKit
import DockyardCore
import Sparkle
import SwiftUI

@MainActor @Observable final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    private var controller: SPUStandardUpdaterController?
    private var observations: [NSKeyValueObservation] = []
    var status = "This build has no update feed configured."
    var automaticallyChecks = false {
        didSet { if controller?.updater.automaticallyChecksForUpdates != automaticallyChecks { controller?.updater.automaticallyChecksForUpdates = automaticallyChecks } }
    }
    var automaticallyInstalls = false {
        didSet { if controller?.updater.automaticallyDownloadsUpdates != automaticallyInstalls { controller?.updater.automaticallyDownloadsUpdates = automaticallyInstalls } }
    }
    var available = false
    var canCheck = false
    var lastCheck: Date?

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1" }
    static var repository: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "DockyardRepositoryURL") as? String).flatMap(ProjectJSON.webURL)
    }

    func start() {
        guard controller == nil, let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              ProjectJSON.webURL(feed)?.scheme == "https", let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        controller.startUpdater()
        let updater = controller.updater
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

    private func syncCurrent() { if let updater = controller?.updater { sync(updater) } }
    private func sync(_ updater: SPUUpdater) {
        automaticallyChecks = updater.automaticallyChecksForUpdates
        automaticallyInstalls = updater.automaticallyDownloadsUpdates
        canCheck = updater.canCheckForUpdates
        lastCheck = updater.lastUpdateCheckDate
    }

    func check() {
        guard canCheck else { return }
        status = "Checking for updates…"
        controller?.checkForUpdates(nil)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { [] }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard ReleaseVersion.canUpgrade(candidate: item.displayVersionString, build: item.versionString, installedBuild: Self.build) else {
            throw DockyardError("The update feed did not provide an eligible stable build.")
        }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let postponed = CriticalOperations.shared.postponeInstall(installHandler)
        status = postponed ? "Installation is waiting for Dockyard’s active operations." : "Installing update…"
        return postponed
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        sync(updater)
        if let error {
            let failure = error as NSError
            if failure.domain == SUSparkleErrorDomain && failure.code == SUError.noUpdateError.rawValue {
                status = "Dockyard is up to date."
            } else { status = error.localizedDescription }
            CriticalOperations.shared.installationEnded()
        } else if status == "Checking for updates…" { status = "Update check complete." }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { Updates.shared.start() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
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
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("terminalShortcut") private var terminalShortcut = TerminalShortcut.control

    var body: some Scene {
        Window("Dockyard", id: "workspace") {
            WorkspaceView(model: model)
                .preferredColorScheme(scheme)
                .frame(minWidth: 880, minHeight: 600)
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
                    if let project = model.selectedProject, let url = project.primaryURL {
                        Task { do { try await Desktop.browse(url) } catch { model.show(error) } }
                    }
                }.keyboardShortcut(.return).disabled(model.selectedProject?.primaryURL == nil)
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
            SettingsView(model: model, updates: Updates.shared)
                .preferredColorScheme(scheme)
        }
    }

    private var scheme: ColorScheme? { appearance == "Light" ? .light : appearance == "Dark" ? .dark : nil }

    private func lifecycle(_ action: Lifecycle) {
        if let project = model.selectedProject { Task { await model.perform(action, on: [project]) } }
    }
}
