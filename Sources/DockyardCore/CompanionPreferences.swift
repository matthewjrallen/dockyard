import Foundation

public struct CompanionPreferences: Codable, Equatable, Sendable {
    public enum Visibility: String, Codable, CaseIterable, Identifiable, Sendable {
        case both = "Dock and Menu Bar", menuBar = "Menu Bar Only", dock = "Dock Only"
        public var id: Self { self }
        public var hasMenuBar: Bool { self != .dock }

        public func showsDock(statusItemAvailable: Bool, hidesDockWithoutWindows: Bool,
                              standaloneWindowOpen: Bool, drawerDetached: Bool) -> Bool {
            guard statusItemAvailable else { return true }
            switch self {
            case .dock: return true
            case .menuBar: return drawerDetached
            case .both: return !hidesDockWithoutWindows || standaloneWindowOpen
            }
        }
    }

    public enum Display: String, Codable, CaseIterable, Identifiable, Sendable {
        case icon = "Icon Only", count = "Icon and Running Project Count", cpu = "Icon and CPU"
        case memory = "Icon and Memory", combined = "Icon, Count, CPU and Memory"
        public var id: Self { self }
        public var hasResources: Bool { [.cpu, .memory, .combined].contains(self) }
        public var hasCount: Bool { self == .count || self == .combined }

        public func title(count: Int?, sample: DockerSnapshot?, showsCount: Bool) -> String {
            var components: [String] = []
            if hasCount && showsCount { components.append(count?.formatted() ?? "–") }
            if self == .cpu || self == .combined { components.append(sample.map { CompanionMetrics.cpu($0.ddevCPU) } ?? "–") }
            if self == .memory || self == .combined { components.append(sample.map { CompanionMetrics.memory($0.ddevMemory) } ?? "–") }
            return components.joined(separator: " · ")
        }
    }

    public enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case name = "Alphabetical", recent = "Recent Access"
        public var id: Self { self }
    }

    public enum Action: String, Codable, CaseIterable, Identifiable, Sendable {
        case website = "Open Website", editor = "Open in VS Code", stop = "Stop Project"
        case restart = "Restart Project", backup = "Quick Backup", database = "Open Database"
        public var id: Self { self }
    }

    public enum ShortcutAction: String, Codable, CaseIterable, Identifiable, Sendable {
        case panel = "Toggle Menu Bar Panel", window = "Open Dockyard", projects = "Search Projects"
        public var id: Self { self }
    }

    public struct Shortcut: Codable, Equatable, Sendable {
        public var key: UInt32
        public var modifiers: UInt32
        public var label: String

        public init(key: UInt32, modifiers: UInt32, label: String) {
            self.key = key
            self.modifiers = modifiers
            self.label = label
        }
    }

    public enum NotificationEvent: String, Codable, CaseIterable, Identifiable, Sendable {
        case started = "Project started", startFailed = "Project startup failed", stopped = "Project stopped"
        case restarted = "Project restarted", operationFailed = "Other project operation failed"
        case backup = "Database backup completed", backupFailed = "Database backup failed"
        case dockerLost = "Docker connection lost", dockerRestored = "Docker connection restored"
        case reminder = "Project running duration reminder"
        public var id: Self { self }
    }

    public enum RunLimit: Int, Codable, CaseIterable, Identifiable, Sendable {
        case disabled = 0, thirtyMinutes = 30, oneHour = 60, twoHours = 120, fourHours = 240, custom = -1
        public var id: Self { self }
        public var title: String {
            switch self {
            case .disabled: "Disabled"
            case .thirtyMinutes: "After 30 minutes"
            case .oneHour: "After 1 hour"
            case .twoHours: "After 2 hours"
            case .fourHours: "After 4 hours"
            case .custom: "Custom duration"
            }
        }
    }

    public var visibility = Visibility.both
    public var display = Display.count
    public var showStatus = true
    public var showCount = true
    public var showFavourites = true
    public var separateFavourites = true
    public var showRunning = true
    public var showStopped = true
    public var showIcons = true
    public var showPHP = false
    public var showType = true
    public var showFilters = false
    public var sort = Sort.name
    public var compact = false
    public var actions: Set<Action> = [.website, .editor, .stop, .backup, .database]
    public var showResources = true
    public var showCPU = true
    public var showMemory = true
    public var showProjectUsage = false
    public var visibleSeconds = 5
    public var backgroundSeconds = 30
    public var loginWindowClosed = true
    public var defaultWindowClosed = false
    public var notifications = false
    public var notificationEvents: Set<NotificationEvent> = [.startFailed, .operationFailed, .backup, .backupFailed, .dockerLost, .reminder]
    public var runLimit = RunLimit.disabled
    public var customRunMinutes = 90
    public var automaticShutdown = false
    public var warningMinutes = 5
    public var excludedProjects: Set<String> = []
    public var shortcutEnabled = false
    public var shortcut: Shortcut?
    public var shortcutAction = ShortcutAction.panel
    private static let key = "menuBarPreferences"

    public init() {}

    public var runDuration: TimeInterval? {
        guard runLimit != .disabled else { return nil }
        return Double(runLimit == .custom ? max(1, customRunMinutes) : runLimit.rawValue) * 60
    }

    public func shouldOpenWindow(loginLaunch: Bool) -> Bool {
        guard visibility.hasMenuBar else { return true }
        return loginLaunch ? !loginWindowClosed : !defaultWindowClosed
    }

    public func notifies(_ event: NotificationEvent) -> Bool {
        notifications && notificationEvents.contains(event)
    }

    public static func stored(in defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let preferences = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return preferences
    }

    public func save(in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

public enum CompanionMetrics {
    public static func cpu(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    public static func memory(_ value: Double) -> String {
        let bytes = value.isFinite ? Int64(min(max(value, 0), Double(Int64.max / 2))) : 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    public static func interval(for demands: [Int?]) -> Int? {
        demands.compactMap { $0 }.map { max(2, $0) }.min()
    }
}

public enum CompanionProjects {
    public enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all = "All", running = "Running", favourites = "Favourites"
        public var id: Self { self }
    }

    public enum Section: String, CaseIterable, Identifiable, Sendable {
        case favourites = "Favourites", running = "Running", stopped = "Stopped", other = "Other"
        public var id: Self { self }
    }

    public static func runningCount(_ projects: [Project], overrides: [String: ProjectStatus]) -> Int {
        projects.count { (overrides[$0.id] ?? $0.status) == .running }
    }

    public static func sections(_ projects: [Project], overrides: [String: ProjectStatus], favourites: Set<String>,
                                recent: [String: Date], preferences: CompanionPreferences,
                                search: String, filter: Filter) -> [Section: [Project]] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = projects.sorted {
            if preferences.sort == .recent {
                let lhs = recent[$0.id] ?? .distantPast
                let rhs = recent[$1.id] ?? .distantPast
                if lhs != rhs { return lhs > rhs }
            }
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
        return sorted.reduce(into: [:]) { groups, project in
            let status = overrides[project.id] ?? project.status
            let favourite = favourites.contains(project.id)
            let active = [.running, .stopping, .restarting].contains(status)
            let stopped = [.stopped, .starting].contains(status)
            guard (query.isEmpty || [project.name, project.type, project.php].contains { $0.localizedStandardContains(query) }),
                  filter != .running || status == .running, filter != .favourites || favourite,
                  !active || preferences.showRunning, !stopped || preferences.showStopped else { return }
            let section: Section
            if favourite && preferences.showFavourites && preferences.separateFavourites { section = .favourites }
            else if active { section = .running }
            else if stopped { section = .stopped }
            else { section = .other }
            groups[section, default: []].append(project)
        }
    }
}

public struct DockerConnectionEvents {
    private var last: Bool?

    public init() {}

    public mutating func observe(available: Bool) -> CompanionPreferences.NotificationEvent? {
        defer { last = available }
        guard let last, last != available else { return nil }
        return available ? .dockerRestored : .dockerLost
    }
}

public struct RunningDurationMonitor {
    public enum Action: Equatable { case remind, warn, stop }
    private struct ProjectRun {
        var began: Date
        var warnedUntil: Date?
        var postponedUntil: Date?
        var reminded = false
        var exempt = false
    }
    private var runs: [String: ProjectRun] = [:]

    public init() {}

    public mutating func observe(running: Set<String>, at date: Date) {
        runs = runs.filter { running.contains($0.key) }
        for id in running where runs[id] == nil { runs[id] = ProjectRun(began: date) }
    }

    public mutating func postpone(_ id: String, until date: Date) {
        runs[id]?.postponedUntil = date
        runs[id]?.warnedUntil = nil
    }
    public mutating func keepRunning(_ id: String) { runs[id]?.exempt = true }
    public mutating func warningDismissed(_ id: String) { runs[id]?.warnedUntil = nil }

    public mutating func action(for id: String, at date: Date, duration: TimeInterval, automatic: Bool,
                               warning: TimeInterval, excluded: Bool, protected: Bool) -> Action? {
        guard var run = runs[id], !excluded, !run.exempt, !protected, (run.postponedUntil ?? .distantPast) <= date,
              date.timeIntervalSince(run.began) >= duration else { return nil }
        if !automatic {
            guard !run.reminded else { return nil }
            run.reminded = true
            runs[id] = run
            return .remind
        }
        if let deadline = run.warnedUntil { return date >= deadline ? .stop : nil }
        run.warnedUntil = date.addingTimeInterval(warning)
        runs[id] = run
        return .warn
    }
}
