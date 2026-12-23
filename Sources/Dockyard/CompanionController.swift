import AppKit
import Carbon
import Combine
import DockyardCore
import ServiceManagement
import SwiftUI

@MainActor @Observable final class CompanionController: NSObject {
    enum SettingsDestination { case menuBar, integrations, externalApplications }

    static let shared = CompanionController()
    static let workspaceURL: URL = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = types?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let scheme = schemes?.first ?? "dockyard-workspace"
        return URL(string: scheme + "://open/workspace")!
    }()

    let model = WorkspaceModel()
    let notifications = CompanionNotifications()
    let sessionID = UUID()
    @ObservationIgnored lazy var monitor = CompanionMonitor(self)
    private let shortcut = CompanionShortcut()
    @ObservationIgnored private lazy var drawer = CompanionDrawer(self)
    let drawerState = CompanionDrawerState()
    let drawerKeys = PassthroughSubject<CompanionDrawerKey, Never>()
    private(set) var panelDetached = false
    private(set) var drawerFocused = false
    private(set) var focusRequest = 0
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var settingsOpen = false
    private(set) weak var workspaceWindow: NSWindow?
    private var started = false
    private var pendingWorkspace: UUID?
    private var pendingSearch = false
    private var pendingPanelSearch = false
    private var lastStatus: StatusAppearance?
    private var images: [StatusAppearance.Badge: NSImage] = [:]
    private(set) var panelVisible = false
    var presentsDrawerNotices: Bool { panelVisible && (!panelDetached || drawerFocused || !model.workspaceVisible) }
    private(set) var searchRequest = 0
    private(set) var settingsRequest = 0
    private(set) var settingsDestination: SettingsDestination?
    private(set) var shortcutProblem: String?
    private(set) var loginStatus = SMAppService.mainApp.status
    private(set) var loginProblem: String?
    private(set) var changingLogin = false
    var hidesDockWithoutWindows = UserDefaults.standard.bool(forKey: "hideDockWithoutWindows") {
        didSet {
            UserDefaults.standard.set(hidesDockWithoutWindows, forKey: "hideDockWithoutWindows")
            if started { updateActivationPolicy() }
        }
    }
    var preferences = CompanionPreferences.stored(in: .standard) {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save(in: .standard)
            guard started else { return }
            if preferences.visibility != oldValue.visibility { applyVisibility() }
            if preferences.shortcutEnabled != oldValue.shortcutEnabled || preferences.shortcut != oldValue.shortcut { registerShortcut() }
            if preferences.runDuration != oldValue.runDuration {
                notifications.invalidateReminders()
                monitor.durationWasChanged()
            } else if preferences.automaticShutdown != oldValue.automaticShutdown ||
                        preferences.warningMinutes != oldValue.warningMinutes || preferences.excludedProjects != oldValue.excludedProjects ||
                        preferences.notifies(.reminder) != oldValue.notifies(.reminder) {
                notifications.invalidateReminders()
                monitor.resetWarnings()
            }
            updateStatusItem()
            monitor.reschedule()
        }
    }

    private struct StatusAppearance: Equatable {
        enum Badge: String {
            case none = "", ready = "checkmark.circle.fill", unavailable = "minus.circle.fill"
            case error = "exclamationmark.circle.fill", changing = "arrow.up.arrow.down.circle.fill", working = "ellipsis.circle.fill"
        }

        var badge: Badge
        var title: String
        var description: String
    }

    private override init() { super.init() }

    func start(loginLaunch: Bool) {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(self, selector: #selector(standaloneWindowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        let opensWorkspace = preferences.shouldOpenWindow(loginLaunch: loginLaunch)
        applyVisibility(updatePolicy: !opensWorkspace)
        registerShortcut()
        notifications.start()
        monitor.start()
        if opensWorkspace { openWorkspace(activates: !NSApp.isHidden) }
    }

    func applicationActivated() {
        loginStatus = SMAppService.mainApp.status
        if preferences.notifications { Task { await notifications.refreshPermission() } }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !changingLogin else { return }
        changingLogin = true
        Task {
            defer { changingLogin = false; loginStatus = SMAppService.mainApp.status }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                loginProblem = nil
            } catch { loginProblem = error.localizedDescription }
        }
    }

    func authoriseNotifications(_ enabled: Bool) {
        preferences.notifications = enabled
        if enabled { Task { await notifications.requestPermission() } }
    }

    func setShortcut(_ value: CompanionPreferences.Shortcut) {
        if let problem = shortcut.set(value) {
            _ = shortcut.set(preferences.shortcutEnabled ? preferences.shortcut : nil)
            shortcutProblem = problem
            return
        }
        preferences.shortcut = value
        preferences.shortcutEnabled = true
        shortcutProblem = nil
    }

    private func registerShortcut() {
        shortcutProblem = shortcut.set(preferences.shortcutEnabled ? preferences.shortcut : nil)
    }

    func receiveShortcut(_ identifier: UInt32) {
        guard shortcut.accepts(identifier) else { return }
        switch preferences.shortcutAction {
        case .panel:
            if statusItem == nil { openWorkspace() } else { togglePanel() }
        case .window:
            openWorkspace()
        case .projects:
            if statusItem == nil { openWorkspace(search: true) }
            else {
                pendingPanelSearch = true
                if let button = statusItem?.button { drawer.reveal(at: button) }
                searchRequest += 1
            }
        }
    }

    func consumePanelSearch() -> Bool {
        defer { pendingPanelSearch = false }
        return pendingPanelSearch
    }

    private func applyVisibility(updatePolicy: Bool = true) {
        if preferences.visibility.hasMenuBar, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.target = self
            item.button?.action = #selector(togglePanel)
            item.button?.imagePosition = .imageLeading
            statusItem = item
            lastStatus = nil
            updateStatusItem()
        } else if !preferences.visibility.hasMenuBar, let statusItem {
            // Make the Dock available before removing the menu bar entry.
            setActivationPolicy(.regular)
            dismissPanel()
            drawer.closeDetached()
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        if updatePolicy { updateActivationPolicy() }
    }

    private func updateActivationPolicy() {
        let showsDock = preferences.visibility.showsDock(
            statusItemAvailable: statusItem?.button != nil,
            hidesDockWithoutWindows: hidesDockWithoutWindows,
            standaloneWindowOpen: workspaceWindow != nil || pendingWorkspace != nil || settingsOpen || panelDetached,
            drawerDetached: panelDetached
        )
        setActivationPolicy(showsDock ? .regular : .accessory)
    }

    private func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    @objc private func standaloneWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === workspaceWindow { workspaceWindow = nil }
        else if window === settingsWindow { settingsOpen = false }
        else { return } // The drawer tracks its detached window through its own delegate.
        updateActivationPolicy()
    }

    func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let badge: StatusAppearance.Badge
        if !preferences.showStatus { badge = .none }
        else if model.notice?.file == nil && model.notice != nil { badge = .error }
        else if !model.statusOverrides.isEmpty { badge = .changing }
        else if !model.busy.isEmpty { badge = .working }
        else if !model.hasLoaded { badge = .none }
        else { badge = model.dependencies.engine ? .ready : .unavailable }

        let title = preferences.display.title(count: model.hasLoaded && model.dependencies.ready ? model.runningCount : nil,
                                              sample: model.dependencies.engine ? model.resources.snapshot : nil,
                                              showsCount: preferences.showCount)
        let description = switch badge {
        case .none: "Dockyard"
        case .ready: "Dockyard · Docker available"
        case .unavailable: "Dockyard · Docker unavailable"
        case .changing: "Dockyard · Projects changing state"
        case .working: "Dockyard · Operations in progress"
        case .error: "Dockyard · Review latest activity"
        }
        let appearance = StatusAppearance(badge: badge, title: title, description: description)
        guard appearance != lastStatus else { return }
        lastStatus = appearance
        if images[badge] == nil { images[badge] = makeMark(badge) }
        button.image = images[badge]
        button.title = title
        button.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        button.toolTip = description
        let running = preferences.display.hasCount && preferences.showCount && model.dependencies.ready
            ? "\(model.runningCount) running \(model.runningCount == 1 ? "project" : "projects")" : ""
        button.setAccessibilityLabel([description, running, preferences.display.hasResources ? title : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func makeMark(_ badge: StatusAppearance.Badge) -> NSImage {
        // Match Lookout’s 18-point artwork and trailing status item spacing.
        let size = NSSize(width: badge == .none ? 18 : 23, height: 18)
        let symbol = NSImage(systemSymbolName: badge.rawValue, accessibilityDescription: nil)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            for (x, y) in [(2.0, 3.0), (4.0, 9.4)] {
                let box = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 12.5, height: 5.2),
                                       xRadius: 1, yRadius: 1)
                box.lineWidth = 1.25
                box.stroke()
                for rib in [3.0, 6.2, 9.4] {
                    NSBezierPath(roundedRect: NSRect(x: x + rib, y: y + 1.2, width: 1.05, height: 2.8),
                                 xRadius: 0.5, yRadius: 0.5).fill()
                }
            }
            symbol?.draw(in: NSRect(x: 16, y: 0.5, width: 7, height: 7))
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc func togglePanel() {
        if let button = statusItem?.button { drawer.toggle(at: button) }
    }

    func dismissPanel() { drawer.dismissAttached() }
    func dismissCurrentDrawer() { drawer.dismissCurrent() }
    func detachPanel() { drawer.detach() }

    func reattachPanel() {
        drawer.closeDetached()
        if let button = statusItem?.button { drawer.reveal(at: button) }
    }

    func drawerVisibilityChanged(_ visible: Bool) {
        guard visible != panelVisible else { return }
        panelVisible = visible
        if visible, started { monitor.panelOpened() }
    }

    func drawerDetachedChanged(_ detached: Bool) {
        panelDetached = detached
        updateActivationPolicy()
    }

    func drawerDidFocus() {
        drawerFocused = true
        focusRequest += 1
    }

    func drawerDidResignFocus() { drawerFocused = false }

    func attachWorkspace(_ window: NSWindow) {
        workspaceWindow = window
        pendingWorkspace = nil
        if started { updateActivationPolicy() }
        if pendingSearch { requestWorkspaceSearch() }
    }

    func openWorkspace(search: Bool = false, activates: Bool = true) {
        dismissPanel()
        pendingSearch = pendingSearch || search
        if let window = workspaceWindow {
            if activates { NSApp.activate() }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            if pendingSearch { requestWorkspaceSearch() }
            return
        }
        guard pendingWorkspace == nil else { return }
        let request = UUID()
        pendingWorkspace = request
        updateActivationPolicy()
        if activates { NSApp.activate() }
        Task {
            do {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = activates
                _ = try await NSWorkspace.shared.open([Self.workspaceURL], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
                try? await Task.sleep(for: .seconds(1))
            } catch { model.show(error) }
            // A later request can begin after the workspace attaches and closes.
            if pendingWorkspace == request {
                pendingWorkspace = nil
                updateActivationPolicy()
            }
        }
    }

    private func requestWorkspaceSearch() {
        pendingSearch = false
        DispatchQueue.main.async { NotificationCenter.default.post(name: .focusSearch, object: nil) }
    }

    func openSettings(_ destination: SettingsDestination? = .menuBar) {
        dismissPanel()
        settingsOpen = true
        updateActivationPolicy()
        NSApp.activate()
        if let destination {
            settingsDestination = destination
            settingsRequest += 1
        }
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: CompanionSettingsRoot(companion: self, destination: destination))
            let window = NSWindow(contentViewController: controller)
            window.title = "Dockyard Settings"
            window.setContentSize(NSSize(width: 750, height: 560))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("DockyardSettings")
            settingsWindow = window
        }
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
        applicationActivated()
    }

    func openProject(id: String, tab: DetailTab = .overview) {
        openWorkspace()
        model.selection = .project(id)
        if model.selection == .project(id) { model.detailTab = tab }
    }

    func openTerminal(_ project: Project) {
        openProject(id: project.id)
        if model.selection == .project(project.id), !TerminalSessions.shared.visible(project.id) {
            TerminalSessions.shared.toggle(project.id)
        }
    }

    func openActivity(_ id: UUID? = nil) {
        openWorkspace()
        model.selection = .activity
        if model.selection == .activity { model.focusedActivity = id }
    }

    func openDiagnostics() {
        if let project = model.selectedProject ?? model.projects.first { openProject(id: project.id, tab: .diagnostics) }
        else { openSettings(.integrations) }
    }

    func checkForUpdates() {
        dismissPanel()
        NSApp.activate()
        Updates.shared.check()
    }

    func quit() {
        dismissPanel()
        NSApp.activate()
        NSApp.terminate(nil)
    }
}

@MainActor extension Dependencies {
    struct Provider {
        let name: String
        let bundle: String?
        let help: String

        var application: URL? {
            bundle.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        }
    }

    var provider: Provider? {
        let address = dockerAddress.lowercased()
        let context = context.lowercased()
        if context == "desktop-linux" || address.contains("/.docker/run/docker.sock") {
            return Provider(name: "Docker Desktop", bundle: "com.docker.docker", help: "Open Docker Desktop and wait for its engine to start.")
        }
        if context == "orbstack" || address.contains("/.orbstack/run/") {
            return Provider(name: "OrbStack", bundle: "dev.kdrag0n.MacVirt", help: "Open OrbStack and wait for its Docker engine to start.")
        }
        if context == "colima" || context.hasPrefix("colima-") || address.contains("/.colima/") {
            return Provider(name: "Colima", bundle: nil, help: "Start the Colima profile for this Docker context in your terminal, then refresh Docker status.")
        }
        return nil
    }
}
