import AppKit
import DockyardCore
import SwiftUI

@MainActor @Observable final class SharedDockerResources {
    struct Sample: Identifiable {
        var id: Date { date }
        let date: Date
        let cpu: Double
        let memory: Double
    }

    private(set) var snapshot: DockerSnapshot?
    private(set) var history: [Sample] = []
    private(set) var problem: String?
    private(set) var lastAttempt: Date?
    @ObservationIgnored private var sampling: Task<DockerSnapshot, Error>?

    func waitForSample() async {
        if let sampling { _ = await sampling.result }
    }

    func update(using docker: Docker?, retainsHistory: Bool) async {
        guard sampling == nil else { return }
        defer { sampling = nil; lastAttempt = .now }
        guard let docker else {
            snapshot = nil
            problem = "The Docker CLI is unavailable. Check Settings → Integrations."
            return
        }
        let task = Task { try await docker.snapshot() }
        sampling = task
        do {
            let value = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try Task.checkCancellation()
            if snapshot?.context != value.context { history.removeAll() }
            snapshot = value
            problem = nil
            if retainsHistory {
                history.append(Sample(date: .now, cpu: value.ddevCPU, memory: value.ddevMemory / 1_048_576))
                let duration = UserDefaults.standard.object(forKey: "resourceHistory") as? Int ?? 120
                let oldest = Date.now.addingTimeInterval(-Double(max(10, duration)))
                history.removeAll { $0.date < oldest }
            }
        } catch is CancellationError {} catch {
            snapshot = nil
            problem = Redactor.clean(error.localizedDescription)
        }
    }

    func invalidate() {
        snapshot = nil
        history.removeAll()
        problem = nil
        lastAttempt = nil
    }
}

@MainActor final class CompanionMonitor {
    private unowned let companion: CompanionController
    private var timer: Timer?
    private var poll: Task<Void, Never>?
    private var sleeping = false
    private var lastDurationCheck: Date?
    private var wakeObservers: [NSObjectProtocol] = []
    private var duration = RunningDurationMonitor()
    private var connectionEvents = DockerConnectionEvents()
    private var activityIDs = Set<UUID>()
    private var lastActivityID: UUID?
    private let launched = Date()
    private var warningIDs: [String: String] = [:]

    init(_ companion: CompanionController) { self.companion = companion }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            wakeObservers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.sleepChanged(sleeping: note.name == NSWorkspace.willSleepNotification) }
            })
        }
        observe()
        reschedule()
    }

    private func sleepChanged(sleeping value: Bool) {
        sleeping = value
        if value {
            poll?.cancel()
            resetWarnings()
        } else {
            model.lastProjectRefresh = nil
            model.resources.invalidate()
        }
        reschedule()
    }

    private var model: WorkspaceModel { companion.model }

    private func observe() {
        withObservationTracking {
            _ = model.projects
            _ = model.dependencies
            _ = model.refreshing
            _ = model.workspaceVisible
            _ = model.workspaceOpen
            _ = model.selection
            _ = model.activity
            _ = model.statusOverrides
            _ = model.busy
            _ = model.openingWebsites
            _ = model.notice
            _ = model.resources.snapshot
            _ = companion.preferences
            _ = companion.panelVisible
            _ = companion.drawerState.resourcesExpanded
            _ = TerminalSessions.shared.sessions
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observe()
                self.updateState()
                self.reschedule()
            }
        }
    }

    private func updateState() {
        companion.updateStatusItem()
        handleActivity()
        guard model.hasLoaded, !model.refreshing else { return }
        if let event = connectionEvents.observe(available: model.dependencies.engine) {
            companion.notifications.send(event, body: model.dependencies.engine
                ? "Dockyard can reach the configured Docker engine."
                : "Open Dockyard to check the configured Docker engine.", action: .diagnostics)
            if !model.dependencies.engine { model.resources.invalidate() }
        }
        guard model.dependencies.ready else { return }
        let running = Set(model.projects.filter { $0.status == .running }.map(\.id))
        duration.observe(running: running, at: .now)
        for id in Array(warningIDs.keys) where !running.contains(id) { removeWarning(id) }
    }

    private func handleActivity() {
        guard let first = model.activity.first?.id, first != lastActivityID else { return }
        lastActivityID = first
        let items = model.activity.reversed()
        let new = items.filter { $0.date >= launched && !activityIDs.contains($0.id) }
        activityIDs = Set(items.map(\.id))
        for item in new {
            guard item.status != .cancelled else { continue }
            let succeeded = item.status == .succeeded
            let event: CompanionPreferences.NotificationEvent
            switch (item.operation, succeeded) {
            case ("Start", true): event = .started
            case ("Start", false): event = .startFailed
            case ("Stop", true): event = .stopped
            case ("Restart", true): event = .restarted
            case ("Back up database", false), ("Export database", false): event = .backupFailed
            case (_, false): event = .operationFailed
            default: continue
            }
            companion.notifications.send(event, body: Redactor.clean(item.project), action: .activity(item.id))
        }
    }

    private var dashboardSampling: Bool {
        model.workspaceOpen && model.selection == .resources &&
            (model.workspaceVisible || UserDefaults.standard.object(forKey: "pauseHiddenResources") as? Bool == false)
    }

    private var resourceInterval: Int? {
        let preferences = companion.preferences
        let panel = companion.panelVisible && ((preferences.showResources && companion.drawerState.resourcesExpanded) || preferences.showProjectUsage)
        return CompanionMetrics.interval(for: [
            dashboardSampling ? UserDefaults.standard.object(forKey: "resourceRefresh") as? Int ?? 5 : nil,
            panel && (preferences.showCPU || preferences.showMemory || preferences.showProjectUsage) ? preferences.visibleSeconds : nil,
            preferences.visibility.hasMenuBar && preferences.display.hasResources && !companion.panelVisible ? preferences.backgroundSeconds : nil,
            companion.panelVisible && preferences.display.hasResources ? preferences.visibleSeconds : nil
        ])
    }

    private var projectInterval: Int? {
        let preferences = companion.preferences
        if model.workspaceVisible || companion.panelVisible {
            return max(5, UserDefaults.standard.object(forKey: "projectRefresh") as? Int ?? 20)
        }
        if preferences.runDuration != nil && preferences.notifies(.reminder) { return 30 }
        let monitorsConnection = preferences.notifies(.dockerLost) || preferences.notifies(.dockerRestored)
        let usesStatus = preferences.visibility.hasMenuBar && (preferences.showStatus ||
            (preferences.display.hasCount && preferences.showCount) || preferences.display.hasResources)
        return monitorsConnection || usesStatus ? 120 : nil
    }

    func panelOpened() {
        if model.lastProjectRefresh.map({ Date.now.timeIntervalSince($0) > 5 }) ?? true {
            model.lastProjectRefresh = nil
        }
        reschedule()
    }

    func reschedule() {
        timer?.invalidate()
        guard !sleeping, poll == nil else { return }
        let now = Date.now
        var deadlines: [Date] = []
        if let seconds = projectInterval {
            let next = model.lastProjectRefresh?.addingTimeInterval(Double(seconds)) ?? now
            deadlines.append(model.refreshing || model.coordinator.active ? max(next, now.addingTimeInterval(5)) : next)
        }
        if let seconds = resourceInterval, model.dependencies.engine {
            let next = model.resources.lastAttempt?.addingTimeInterval(Double(seconds)) ?? now
            deadlines.append(model.refreshing ? max(next, now.addingTimeInterval(2)) : next)
        }
        if companion.preferences.runDuration != nil, companion.preferences.notifies(.reminder) {
            deadlines.append(lastDurationCheck?.addingTimeInterval(10) ?? now)
        }
        guard let next = deadlines.min() else { return }
        let timer = Timer(timeInterval: max(0.15, next.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = min(3, max(0, next.timeIntervalSinceNow / 10))
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        guard poll == nil, !sleeping else { return }
        poll = Task {
            defer {
                poll = nil
                reschedule()
            }
            if let seconds = projectInterval, !model.coordinator.active, !model.refreshing,
               model.lastProjectRefresh.map({ Date.now.timeIntervalSince($0) >= Double(seconds) }) ?? true {
                await model.refresh(redetect: !model.hasLoaded)
            }
            guard !Task.isCancelled else { return }
            if let seconds = resourceInterval, model.dependencies.engine, !model.refreshing,
               model.resources.lastAttempt.map({ Date.now.timeIntervalSince($0) >= Double(seconds) }) ?? true {
                await model.resources.update(using: model.docker, retainsHistory: dashboardSampling)
                if model.resources.problem != nil, !Task.isCancelled {
                    await model.refresh(redetect: true)
                }
            }
            guard !Task.isCancelled else { return }
            updateState()
            await evaluateDurations()
        }
    }

    func resetWarnings() {
        for id in Array(warningIDs.keys) {
            removeWarning(id)
            duration.warningDismissed(id)
        }
    }

    private func removeWarning(_ id: String) {
        if let warning = warningIDs.removeValue(forKey: id) { companion.notifications.remove(warning) }
    }

    func keepRunning(_ id: String) {
        duration.keepRunning(id)
        removeWarning(id)
    }

    func postpone(_ id: String) {
        duration.postpone(id, until: Date.now.addingTimeInterval(30 * 60))
        removeWarning(id)
    }

    func durationWasChanged() {
        resetWarnings()
        duration = RunningDurationMonitor()
        lastDurationCheck = nil
        updateState()
        reschedule()
    }

    private func protected(_ project: Project) -> Bool {
        !model.dependencies.ready || !model.coordinator.updateEligible ||
        model.busy[project.id] != nil || model.openingWebsites.contains(project.id) ||
        TerminalSessions.shared.sessions.contains { $0.projectID == project.id }
    }

    func stopFromNotification(_ id: String) async {
        guard let project = model.projects.first(where: { $0.id == id && $0.status == .running }),
              !protected(project) else { return }
        removeWarning(id)
        await model.perform(.stop, on: [project])
    }

    private func evaluateDurations() async {
        let preferences = companion.preferences
        guard let limit = preferences.runDuration, preferences.notifies(.reminder),
              lastDurationCheck.map({ Date.now.timeIntervalSince($0) >= 10 }) ?? true else { return }
        lastDurationCheck = .now
        guard model.dependencies.ready,
              let revision = await companion.notifications.canDeliverRunningReminders(),
              preferences == companion.preferences else { return }
        let warning = TimeInterval(max(1, preferences.warningMinutes) * 60)
        for project in model.projects where companion.preferences == preferences {
            let id = project.id
            if protected(project), warningIDs[id] != nil {
                removeWarning(id)
                duration.warningDismissed(id)
            }
            guard let action = duration.action(for: id, at: .now, duration: limit,
                                               automatic: preferences.automaticShutdown, warning: warning,
                                               excluded: preferences.excludedProjects.contains(id), protected: protected(project)) else { continue }
            switch action {
            case .remind:
                _ = await companion.notifications.runningReminder(project, warningMinutes: nil, revision: revision)
            case .warn:
                if let token = await companion.notifications.runningReminder(project, warningMinutes: preferences.warningMinutes, revision: revision) {
                    if companion.preferences == preferences, !protected(project) { warningIDs[id] = token }
                    else { companion.notifications.remove(token); duration.warningDismissed(id) }
                } else { duration.warningDismissed(id) }
            case .stop:
                guard let token = warningIDs[id], await companion.notifications.warningDelivered(token),
                      companion.preferences == preferences, !protected(project), warningIDs[id] == token else {
                    removeWarning(id)
                    duration.warningDismissed(id)
                    continue
                }
                keepRunning(id) // A failed automatic stop must not retry unattended.
                await model.perform(.stop, on: [project])
            }
        }
    }
}
