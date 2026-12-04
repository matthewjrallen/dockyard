import Foundation

public enum Redactor {
    public static func clean(_ value: String) -> String {
        let patterns = [
            (#"(?im)^([^\n]*(?:password|passwd|secret|api[_-]?key|token|authorization|cookie|credential|private[_-]?key)[^\n]*?)[=:].*$"#, "$1=[redacted]"),
            (#"(?i)(https?://)[^\s/@]+:[^\s/@]+@"#, "$1[redacted]@"),
            (#"(?i)(--(?:password|token|secret|api-key))(?:\s+|=)[^\s]+"#, "$1=[redacted]"),
            (#"(?is)-----BEGIN [^-]*PRIVATE KEY-----.*?-----END [^-]*PRIVATE KEY-----"#, "[redacted key]"),
            (#"(?i)(bearer|basic)\s+[a-z0-9._+/=-]+"#, "$1 [redacted]")
        ]
        return patterns.reduce(String(value.prefix(32_768))) { result, item in
            result.replacingOccurrences(of: item.0, with: item.1, options: .regularExpression)
        }
    }
}

public struct ActivityEntry: Codable, Identifiable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable { case succeeded = "Succeeded", failed = "Failed", cancelled = "Cancelled" }
    public var id = UUID()
    public var date: Date
    public var project: String
    public var operation: String
    public var status: Status
    public var duration: TimeInterval
    public var output: String
    public var command: String
}

public actor ActivityLog {
    let location: URL
    let maximumEntries: Int
    private var items: [ActivityEntry]

    public init(location: URL, maximumEntries: Int = 120) {
        self.location = location
        self.maximumEntries = maximumEntries
        let data = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0).flatMap {
            $0 <= 5_000_000 ? try? Data(contentsOf: location) : nil
        }
        self.items = data.flatMap { try? JSONDecoder().decode([ActivityEntry].self, from: $0) } ?? []
    }

    public func entries() -> [ActivityEntry] { items }
    public func clear() throws {
        try persist([])
        items = []
    }

    public func record(project: String, operation: String, since: Date, status: ActivityEntry.Status, output: String, command: String) {
        let entry = ActivityEntry(date: since, project: project, operation: operation, status: status,
                                  duration: Date().timeIntervalSince(since), output: Redactor.clean(output), command: Redactor.clean(command))
        items = Array(([entry] + items).prefix(maximumEntries))
        try? persist(items)
    }

    private func persist(_ entries: [ActivityEntry]) throws {
        try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: location, options: .atomic)
    }
}

@MainActor public final class CriticalOperations {
    public static let shared = CriticalOperations()
    private var owners: [String: UUID] = [:]
    private var deferredInstall: (() -> Void)?
    private var installing = false
    public var active: Bool { !owners.isEmpty }
    public var updateEligible: Bool { !active && !installing }

    public init() {}
    public func acquire(_ projects: Set<String>) throws -> UUID {
        guard !installing, !projects.isEmpty, projects.allSatisfy({ owners[$0] == nil }) else {
            throw DockyardError("A conflicting operation is already in progress.")
        }
        let token = UUID()
        for project in projects { owners[project] = token }
        return token
    }

    public func release(_ token: UUID) {
        owners = owners.filter { $0.value != token }
        if !active, let install = deferredInstall {
            deferredInstall = nil
            installing = true
            install()
        }
    }

    public func postponeInstall(_ install: @escaping () -> Void) -> Bool {
        if active {
            deferredInstall = install
            return true
        }
        installing = true
        return false
    }

    public func installationEnded() {
        installing = false
        deferredInstall = nil
    }
}
