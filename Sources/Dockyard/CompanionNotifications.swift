import AppKit
import DockyardCore
import UserNotifications

@MainActor @Observable final class CompanionNotifications: NSObject, UNUserNotificationCenterDelegate {
    enum Action {
        case activity(UUID), diagnostics, reveal(URL), running(String)
    }

    private var center: UNUserNotificationCenter { .current() }
    private(set) var authorization = UNAuthorizationStatus.notDetermined
    private(set) var permissionError: String?
    private var revision = 0

    func start() {
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "Backup", actions: [
                UNNotificationAction(identifier: "Reveal", title: "Reveal in Finder", options: [.foreground])
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: "Running", actions: [
                UNNotificationAction(identifier: "Stop", title: "Stop Project", options: [.destructive]),
                UNNotificationAction(identifier: "Keep", title: "Keep Running"),
                UNNotificationAction(identifier: "Postpone", title: "Postpone 30 Minutes")
            ], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: "Activity", actions: [
                UNNotificationAction(identifier: "Activity", title: "Open Activity Log", options: [.foreground])
            ], intentIdentifiers: [])
        ])
    }

    func refreshPermission() async { authorization = await center.notificationSettings().authorizationStatus }

    func requestPermission() async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            permissionError = nil
        } catch { permissionError = error.localizedDescription }
        await refreshPermission()
    }

    func invalidateReminders() { revision += 1 }

    func canDeliverRunningReminders() async -> Int? {
        let generation = revision
        let settings = await center.notificationSettings()
        authorization = settings.authorizationStatus
        guard generation == revision, settings.authorizationStatus == .authorized, settings.alertSetting == .enabled else { return nil }
        return generation
    }

    func send(_ event: CompanionPreferences.NotificationEvent, body: String, action: Action) {
        guard CompanionController.shared.preferences.notifies(event) else { return }
        Task { _ = await deliver(event, body: body, action: action) }
    }

    func backupCompleted(project: Project, file: URL) {
        send(.backup, body: project.name + " · " + file.lastPathComponent, action: .reveal(file))
    }

    func runningReminder(_ project: Project, warningMinutes: Int?, revision: Int) async -> String? {
        guard revision == self.revision else { return nil }
        let body = if let warningMinutes {
            "\(project.name) has reached its running time limit. Dockyard can stop it in \(warningMinutes) min. Keep it running or postpone."
        } else { "\(project.name) has reached its configured running time limit." }
        return await deliver(.reminder, body: body, action: .running(project.id))
    }

    func warningDelivered(_ identifier: String) async -> Bool {
        await center.deliveredNotifications().contains { $0.request.identifier == identifier }
    }

    func remove(_ identifier: String) {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    private func deliver(_ event: CompanionPreferences.NotificationEvent, body: String, action: Action) async -> String? {
        guard CompanionController.shared.preferences.notifies(event) else { return nil }
        let settings = await center.notificationSettings()
        authorization = settings.authorizationStatus
        guard [.authorized, .provisional].contains(authorization),
              CompanionController.shared.preferences.notifies(event) else { return nil }
        let content = UNMutableNotificationContent()
        content.title = event.rawValue
        content.body = Redactor.clean(body)
        switch action {
        case .activity(let id):
            content.categoryIdentifier = "Activity"
            content.userInfo = ["activity": id.uuidString]
        case .diagnostics:
            content.userInfo = ["diagnostics": true]
        case .reveal(let url):
            content.categoryIdentifier = "Backup"
            content.userInfo = ["backup": url.path]
        case .running(let id):
            content.categoryIdentifier = "Running"
            content.userInfo = ["project": id, "session": CompanionController.shared.sessionID.uuidString]
        }
        let identifier = UUID().uuidString
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            return identifier
        } catch {
            permissionError = error.localizedDescription
            return nil
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let project = info["project"] as? String
        let session = info["session"] as? String
        let backup = info["backup"] as? String
        let activity = (info["activity"] as? String).flatMap(UUID.init(uuidString:))
        let diagnostics = info["diagnostics"] as? Bool == true
        await MainActor.run {
            let companion = CompanionController.shared
            if let project, session == companion.sessionID.uuidString {
                switch action {
                case "Stop": Task { await companion.monitor.stopFromNotification(project) }
                case "Keep": companion.monitor.keepRunning(project)
                case "Postpone", UNNotificationDismissActionIdentifier: companion.monitor.postpone(project)
                default: companion.openProject(id: project)
                }
            } else if let activity, action != UNNotificationDismissActionIdentifier {
                companion.openActivity(activity)
            } else if let backup, action != UNNotificationDismissActionIdentifier {
                Desktop.reveal(URL(fileURLWithPath: backup))
            } else if diagnostics, action != UNNotificationDismissActionIdentifier {
                companion.openDiagnostics()
            }
        }
    }
}
