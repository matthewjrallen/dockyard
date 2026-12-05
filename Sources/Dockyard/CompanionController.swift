import AppKit
import Carbon
import DockyardCore
import ServiceManagement
import SwiftUI

@MainActor @Observable final class CompanionController: NSObject, NSPopoverDelegate {
    enum SettingsDestination { case menuBar, integrations }

    static let shared = CompanionController()
    static let workspaceURL = URL(string: "dockyard-workspace://open/workspace")!

    let model = WorkspaceModel()
    let notifications = CompanionNotifications()
    let sessionID = UUID()
    @ObservationIgnored lazy var monitor = CompanionMonitor(self)
    private let shortcut = CompanionShortcut()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private(set) weak var workspaceWindow: NSWindow?
    private var started = false
    private var pendingWorkspace = false
    private var pendingSearch = false
    private var pendingPanelSearch = false
    private var lastStatus: StatusAppearance?
    private var images: [StatusAppearance.Badge: NSImage] = [:]
    private(set) var panelVisible = false
    private(set) var searchRequest = 0
    private(set) var settingsRequest = 0
    private(set) var settingsDestination: SettingsDestination?
    private(set) var shortcutProblem: String?
    private(set) var loginStatus = SMAppService.mainApp.status
    private(set) var loginProblem: String?
    private(set) var changingLogin = false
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
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        applyVisibility()
        registerShortcut()
        notifications.start()
        monitor.start()
        if preferences.shouldOpenWindow(loginLaunch: loginLaunch) { openWorkspace(activates: !NSApp.isHidden) }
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
                if !panelVisible { togglePanel() }
                searchRequest += 1
            }
        }
    }

    func consumePanelSearch() -> Bool {
        defer { pendingPanelSearch = false }
        return pendingPanelSearch
    }

    private func applyVisibility() {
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
            NSApp.setActivationPolicy(.regular)
            dismissPanel()
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        NSApp.setActivationPolicy(preferences.visibility == .menuBar && statusItem?.button != nil ? .accessory : .regular)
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
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        button.toolTip = description
        button.setAccessibilityLabel([description, title].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func makeMark(_ badge: StatusAppearance.Badge) -> NSImage {
        // The app icon's gantry and suspended container, redrawn for a 16-point template.
        let size = NSSize(width: badge == .none ? 16 : 25, height: 16)
        let symbol = NSImage(systemSymbolName: badge.rawValue, accessibilityDescription: nil)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.35
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.move(to: NSPoint(x: 2.5, y: 3.5))
            line.line(to: NSPoint(x: 2.5, y: 13.5))
            line.line(to: NSPoint(x: 13.5, y: 13.5))
            line.move(to: NSPoint(x: 9.5, y: 13))
            line.line(to: NSPoint(x: 9.5, y: 9.5))
            line.move(to: NSPoint(x: 1.5, y: 2))
            line.line(to: NSPoint(x: 14.5, y: 2))
            line.stroke()
            NSBezierPath(roundedRect: NSRect(x: 6, y: 5, width: 7, height: 4.5), xRadius: 0.7, yRadius: 0.7).stroke()
            symbol?.draw(in: NSRect(x: 16, y: 0.5, width: 8.5, height: 8.5))
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc func togglePanel() {
        if popover.isShown { dismissPanel(); return }
        guard let button = statusItem?.button else { return }
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = NSHostingController(rootView: CompanionPanelRoot(companion: self))
        popover.contentSize = NSSize(width: 392, height: 450)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panelVisible = popover.isShown
        if panelVisible { monitor.panelOpened() }
        else { popover.contentViewController = nil }
    }

    func dismissPanel() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverDidShow(_ notification: Notification) {
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        panelVisible = false
        popover.contentViewController = nil
    }

    func attachWorkspace(_ window: NSWindow) {
        workspaceWindow = window
        pendingWorkspace = false
        if pendingSearch { requestWorkspaceSearch() }
    }

    func openWorkspace(search: Bool = false, activates: Bool = true) {
        dismissPanel()
        pendingSearch = pendingSearch || search
        if activates { NSApp.activate() }
        if let window = workspaceWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            if pendingSearch { requestWorkspaceSearch() }
            return
        }
        guard !pendingWorkspace else { return }
        pendingWorkspace = true
        Task {
            do {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = activates
                _ = try await NSWorkspace.shared.open([Self.workspaceURL], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
            } catch { model.show(error) }
            try? await Task.sleep(for: .seconds(1))
            pendingWorkspace = false
        }
    }

    private func requestWorkspaceSearch() {
        pendingSearch = false
        DispatchQueue.main.async { NotificationCenter.default.post(name: .focusSearch, object: nil) }
    }

    func openSettings(_ destination: SettingsDestination? = .menuBar) {
        dismissPanel()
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
