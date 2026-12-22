import AppKit
import DockyardCore
import ServiceManagement
import SwiftUI

struct CompanionSettingsRoot: View {
    let companion: CompanionController
    let destination: CompanionController.SettingsDestination?
    @AppStorage("appearance") private var appearance = AppearanceMode.system
    @AppStorage(DockyardTheme.key) private var theme = DockyardTheme.tidal
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        ThemedScene(theme: theme) { SettingsView(model: companion.model, updates: Updates.shared, destination: destination) }
            .environment(\.colorScheme, appearance == .light ? .light : appearance == .dark ? .dark : systemScheme)
    }
}

struct CompanionSettings: View {
    @Bindable var companion: CompanionController
    @State private var confirmAutomaticShutdown = false
    @State private var showExclusions = false

    var body: some View {
        Form {
            visibility
            projects
            resources
            startup
            notificationSettings
            runningDuration
            keyboardShortcut
        }
        .formStyle(.grouped)
        .task { companion.applicationActivated() }
        .confirmationDialog("Enable time-based automatic shutdown?", isPresented: $confirmAutomaticShutdown, titleVisibility: .visible) {
            Button("Enable Automatic Shutdown", role: .destructive) {
                companion.preferences.automaticShutdown = true
            }
        } message: {
            Text("Dockyard measures how long a project has been running. It may stop a project while you are using it in a browser or editor. It will send a warning first and skip projects with open Dockyard terminal sessions or protected operations.")
        }
    }

    private var visibility: some View {
        ThemedFormSection("Visibility") {
            Toggle("Enable menu bar companion", isOn: Binding(get: { companion.preferences.visibility.hasMenuBar }, set: {
                companion.preferences.visibility = $0 ? .both : .dock
            }))
            Picker("Application visibility", selection: $companion.preferences.visibility) {
                ForEach(CompanionPreferences.Visibility.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Menu bar display", selection: $companion.preferences.display) {
                ForEach(CompanionPreferences.Display.allCases) { Text($0.rawValue).tag($0) }
            }.disabled(!companion.preferences.visibility.hasMenuBar)
            Toggle("Show status indicator", isOn: $companion.preferences.showStatus)
                .disabled(!companion.preferences.visibility.hasMenuBar)
            Toggle("Show running count in selected display formats", isOn: $companion.preferences.showCount)
                .disabled(!companion.preferences.visibility.hasMenuBar || !companion.preferences.display.hasCount)
        }
    }

    private var projects: some View {
        ThemedFormSection("Project List") {
            Toggle("Show favourites", isOn: $companion.preferences.showFavourites)
            Toggle("Group favourites in their own section", isOn: $companion.preferences.separateFavourites)
                .disabled(!companion.preferences.showFavourites)
            Toggle("Show running projects", isOn: $companion.preferences.showRunning)
            Toggle("Show stopped projects", isOn: $companion.preferences.showStopped)
            Toggle("Show project icons", isOn: $companion.preferences.showIcons)
            Toggle("Show PHP versions", isOn: $companion.preferences.showPHP)
            Toggle("Show project types", isOn: $companion.preferences.showType)
            Toggle("Always show the project filter picker", isOn: $companion.preferences.showFilters)
            Picker("Sort projects", selection: $companion.preferences.sort) {
                ForEach(CompanionPreferences.Sort.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Compact project rows", isOn: $companion.preferences.compact)
            DisclosureGroup("Visible quick actions") {
                ForEach(CompanionPreferences.Action.allCases) { action in
                    Toggle(action == .editor ? "Open in Code Editor" : action.rawValue, isOn: Binding(get: { companion.preferences.actions.contains(action) }, set: { visible in
                        if visible { companion.preferences.actions.insert(action) }
                        else { companion.preferences.actions.remove(action) }
                    }))
                }
            }
        }
    }

    private var resources: some View {
        ThemedFormSection("Resources") {
            Toggle("Show Docker resource overview", isOn: $companion.preferences.showResources)
            Toggle("Show CPU usage", isOn: $companion.preferences.showCPU).disabled(!companion.preferences.showResources)
            Toggle("Show memory usage", isOn: $companion.preferences.showMemory).disabled(!companion.preferences.showResources)
            Toggle("Show per-project CPU and memory", isOn: $companion.preferences.showProjectUsage)
            Picker("Visible panel refresh", selection: $companion.preferences.visibleSeconds) {
                ForEach([3, 5, 10, 30], id: \.self) { Text("\($0) seconds").tag($0) }
            }
            Picker("Closed panel refresh for menu bar resource figures", selection: $companion.preferences.backgroundSeconds) {
                ForEach([10, 30, 60, 120], id: \.self) { Text("\($0) seconds").tag($0) }
            }
        }
    }

    private var startup: some View {
        ThemedFormSection("Startup") {
            Toggle("Launch Dockyard at login", isOn: Binding(get: {
                [.enabled, .requiresApproval].contains(companion.loginStatus)
            }, set: { companion.setLaunchAtLogin($0) }))
            .disabled(companion.changingLogin)
            if companion.loginStatus == .requiresApproval {
                Text("Approve Dockyard in System Settings to finish setting up launch at login.").foregroundStyle(.secondary)
                Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let problem = companion.loginProblem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(DockyardPalette.warning) }
            Picker("When launched at login", selection: $companion.preferences.loginWindowClosed) {
                Text("Keep main window closed").tag(true)
                Text("Show main window").tag(false)
            }.disabled(!companion.preferences.visibility.hasMenuBar)
            Picker("When opened normally", selection: $companion.preferences.defaultWindowClosed) {
                Text("Show main window").tag(false)
                Text("Keep main window closed on first launch").tag(true)
            }.disabled(!companion.preferences.visibility.hasMenuBar)
        }
    }

    private var notificationSettings: some View {
        ThemedFormSection("Notifications") {
            Toggle("Enable notifications", isOn: Binding(get: { companion.preferences.notifications }, set: { companion.authoriseNotifications($0) }))
            if companion.preferences.notifications && companion.notifications.authorization == .denied {
                Text("Notifications are disabled for Dockyard in System Settings.").foregroundStyle(.secondary)
                Button("Open Notification Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            if companion.preferences.notifications, let problem = companion.notifications.permissionError {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(DockyardPalette.warning)
            }
            DisclosureGroup("Notification events") {
                ForEach(CompanionPreferences.NotificationEvent.allCases) { event in
                    Toggle(event.rawValue, isOn: Binding(get: { companion.preferences.notificationEvents.contains(event) }, set: { enabled in
                        if enabled { companion.preferences.notificationEvents.insert(event) }
                        else { companion.preferences.notificationEvents.remove(event) }
                    }))
                }
            }.disabled(!companion.preferences.notifications)
        }
    }

    private var runningDuration: some View {
        ThemedFormSection("Resource Saving") {
            Picker("Running duration reminder", selection: $companion.preferences.runLimit) {
                ForEach(CompanionPreferences.RunLimit.allCases) { Text($0.title).tag($0) }
            }
            if companion.preferences.runLimit == .custom {
                Stepper("Custom duration · \(companion.preferences.customRunMinutes) minutes",
                        value: $companion.preferences.customRunMinutes, in: 5...1_440, step: 5)
            }
            Toggle("Time-based automatic shutdown", isOn: Binding(get: { companion.preferences.automaticShutdown }, set: {
                if $0 { confirmAutomaticShutdown = true }
                else { companion.preferences.automaticShutdown = false }
            })).disabled(companion.preferences.runLimit == .disabled)
            Text("Timing starts when Dockyard first sees the project running. A running project may be in use in a browser or editor. Automatic shutdown requires delivered warnings and skips projects with open Dockyard terminal sessions or protected operations.")
                .foregroundStyle(.secondary).font(.caption)
            if companion.preferences.runLimit != .disabled && !companion.preferences.notifies(.reminder) {
                Button("Enable Running Duration Notifications") {
                    companion.preferences.notificationEvents.insert(.reminder)
                    companion.authoriseNotifications(true)
                }
            }
            if companion.preferences.automaticShutdown {
                Stepper("Warn \(companion.preferences.warningMinutes) minutes before stopping",
                        value: $companion.preferences.warningMinutes, in: 1...30)
            }
            DisclosureGroup("Project exclusions", isExpanded: $showExclusions) {
                let model = companion.model
                let projects = model.projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                let unknown = companion.preferences.excludedProjects.subtracting(projects.map(\.id))
                if projects.isEmpty && unknown.isEmpty {
                    Text("No projects available").foregroundStyle(.secondary)
                }
                ForEach(projects) { project in exclusion(project.name, id: project.id) }
                ForEach(unknown.sorted(), id: \.self) { id in exclusion(URL(fileURLWithPath: id).lastPathComponent, id: id) }
            }
        }
    }

    private func exclusion(_ name: String, id: String) -> some View {
        Toggle(name, isOn: Binding(get: { companion.preferences.excludedProjects.contains(id) }, set: { enabled in
            if enabled { companion.preferences.excludedProjects.insert(id) }
            else { companion.preferences.excludedProjects.remove(id) }
        })).help(id)
    }

    private var keyboardShortcut: some View {
        ThemedFormSection("Keyboard Shortcut") {
            Toggle("Enable global shortcut", isOn: $companion.preferences.shortcutEnabled)
            Picker("Shortcut action", selection: $companion.preferences.shortcutAction) {
                ForEach(CompanionPreferences.ShortcutAction.allCases) { Text($0.rawValue).tag($0) }
            }
            LabeledContent("Global shortcut") {
                ShortcutRecorder(label: companion.preferences.shortcut?.label ?? "Record Shortcut", recorded: companion.setShortcut)
                    .frame(width: 140, height: 24)
                Button("Clear") {
                    companion.preferences.shortcutEnabled = false
                    companion.preferences.shortcut = nil
                }.disabled(companion.preferences.shortcut == nil)
            }
            if let problem = companion.shortcutProblem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(DockyardPalette.warning)
            }
        }
    }
}
