import Darwin
import Foundation

public enum SQLFormat: String, CaseIterable, Identifiable, Sendable {
    case gzip = "sql.gz", sql
    public var id: String { rawValue }
    public var title: String { self == .gzip ? "Gzip SQL (.sql.gz)" : "SQL (.sql)" }
    public static func detect(_ url: URL) -> Self? {
        allCases.first { url.lastPathComponent.lowercased().hasSuffix("." + $0.rawValue) }
    }
}

public struct Backup: Identifiable, Sendable {
    public let url: URL
    public let format: SQLFormat
    public let created: Date?
    public let size: Int64
    public var id: URL { url }
}

public enum BackupFiles {
    public static func filename(project: String, database: String = "db", format: SQLFormat,
                                template: String = "{project}-{timestamp}", date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = template.replacingOccurrences(of: "{project}", with: project)
            .replacingOccurrences(of: "{database}", with: database)
            .replacingOccurrences(of: "{timestamp}", with: formatter.string(from: date))
        let safe = base.unicodeScalars.map {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. ")).contains($0) ? String($0) : "-"
        }.joined().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return String((safe.isEmpty ? "backup" : safe).prefix(100)) + "." + format.rawValue
    }

    public static func find(in directory: URL) throws -> [Backup] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey],
                                                           options: [.skipsHiddenFiles]).compactMap {
            guard let format = SQLFormat.detect($0),
                  let info = try? $0.resourceValues(forKeys: [.creationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
            return Backup(url: $0, format: format, created: info.creationDate, size: Int64(info.fileSize ?? 0))
        }.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
    }

    public static func validateName(_ name: String) throws {
        guard !name.isEmpty, name.count <= 180, !name.hasPrefix("."), !name.contains("/"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw DockyardError("Choose a valid filename without path separators or control characters.")
        }
    }

    public static func rename(_ backup: Backup, to name: String) throws {
        try validateName(name)
        let suffix = "." + backup.format.rawValue
        let filename = name.lowercased().hasSuffix(suffix) ? name : name + suffix
        let target = backup.url.deletingLastPathComponent().appending(path: filename)
        if target != backup.url { try publish(backup.url, to: target) }
    }

    public static func trash(_ backup: Backup) throws {
        let values = try backup.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw DockyardError("The backup file changed or is unavailable.") }
        try FileManager.default.trashItem(at: backup.url, resultingItemURL: nil)
    }

    public static func stage(near output: URL) throws -> URL {
        let parent = output.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw DockyardError("A file with this name already exists.", detail: output.path)
        }
        let stage = parent.appending(path: ".dockyard-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return stage
    }

    public static func emptyFile(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
            throw DockyardError("Could not create the temporary export file.", detail: url.path)
        }
    }

    public static func publish(_ source: URL, to output: URL) throws {
        let result = source.path.withCString { from in
            output.path.withCString { to in renamex_np(from, to, UInt32(RENAME_EXCL)) }
        }
        if result != 0 {
            let code = errno
            if code == EEXIST { throw DockyardError("A file with this name already exists.", detail: output.path) }
            throw DockyardError("Could not publish the file.", detail: String(cString: strerror(code)))
        }
    }

    public static func size(_ url: URL) throws -> Int64 {
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard size.isRegularFile == true, size.isSymbolicLink != true, let count = size.fileSize, count > 0 else {
            throw DockyardError("The database file is empty or unavailable.")
        }
        return Int64(count)
    }

    public static func verifySQL(_ url: URL) throws {
        _ = try size(url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 64 * 1024) ?? Data()
        let header = String(decoding: data, as: UTF8.self)
        let pattern = #"(?im)^\s*(?:CREATE\s+(?:TABLE|SCHEMA|DATABASE)|INSERT\s+INTO|COPY\s+|DROP\s+TABLE|SET\s+|/\*![0-9]{5}|BEGIN;|-- PostgreSQL database dump)"#
        guard !data.contains(0), header.range(of: pattern, options: .regularExpression) != nil else {
            throw DockyardError("The file does not appear to contain a supported SQL dump.")
        }
    }
}

public struct Database: Sendable {
    public let ddev: DDEV
    public init(ddev: DDEV) { self.ddev = ddev }

    public static func validateName(_ name: String) throws {
        let reserved = ["mysql", "information_schema", "performance_schema", "sys", "postgres", "template0", "template1"]
        guard name.range(of: #"^[a-zA-Z0-9_]{1,63}$"#, options: .regularExpression) != nil,
              !reserved.contains(name.lowercased()) else {
            throw DockyardError("Choose a project database name using up to 63 letters, numbers or underscores.")
        }
    }

    public static func exportArguments(file: URL, database: String) -> [String] {
        ["export-db", "--database=" + database, "--file=" + file.path]
    }

    public static func importArguments(file: URL, database: String) -> [String] {
        ["import-db", "--database=" + database, "--file=" + file.path]
    }

    public func verifyTarget(_ project: Project, endpoint: LocalDockerEndpoint) async throws -> Project {
        let current = try await ddev.verify(project, endpoint: endpoint)
        guard current.status == .running else { throw DockyardError("Start \(project.name) before using its database.") }
        _ = try await ddev.docker.service("db", project: current, endpoint: endpoint)
        return current
    }

    public func export(_ project: Project, database: String, destination: URL, endpoint: LocalDockerEndpoint? = nil, skipHooks: Bool = false) async throws -> Int64 {
        try Self.validateName(database)
        guard let format = SQLFormat.detect(destination) else { throw DockyardError("Choose an .sql or .sql.gz destination.") }
        let local: LocalDockerEndpoint
        if let endpoint { local = endpoint } else { local = try await ddev.docker.requireLocal() }
        _ = try await verifyTarget(project, endpoint: local)
        let stage = try BackupFiles.stage(near: destination)
        defer { try? FileManager.default.removeItem(at: stage) }
        let temp = stage.appending(path: "export." + format.rawValue)
        let flags = skipHooks ? ["--skip-hooks"] : []
        // Older and current DDEV versions infer compression from this suffix.
        _ = try await ddev.runner.checked(ddev.command(flags + Self.exportArguments(file: temp, database: database), root: project.root,
                                                       endpoint: local, timeout: nil, sensitive: true))
        let size = try BackupFiles.size(temp)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if format == .sql { try BackupFiles.verifySQL(temp) }
        else { try await checkGzip(temp) }
        try BackupFiles.publish(temp, to: destination)
        return size
    }

    public func importDump(_ source: URL, project: Project, database: String, permitStart: Bool, backup: URL?) async throws {
        try Self.validateName(database)
        let temp = FileManager.default.temporaryDirectory.appending(path: "dockyard-import-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let staged = temp.appending(path: "import.sql")
        try await stageDump(source, at: staged)
        let endpoint = try await ddev.docker.requireLocal()
        let verified = try await ddev.verify(project, endpoint: endpoint)
        if verified.status == .stopped, permitStart { _ = try await ddev.perform(.start, project: verified, endpoint: endpoint) }
        _ = try await verifyTarget(verified, endpoint: endpoint)
        if let backup {
            do { _ = try await export(verified, database: database, destination: backup, endpoint: endpoint) }
            catch { throw DockyardError("The pre-import backup failed. Import cancelled.", detail: error.localizedDescription) }
        }
        _ = try await verifyTarget(verified, endpoint: endpoint)
        do {
            _ = try await ddev.runner.checked(ddev.command(Self.importArguments(file: staged, database: database), root: verified.root,
                                                           endpoint: endpoint, timeout: nil, sensitive: true))
        } catch {
            let location = backup.map { " Backup: " + $0.path } ?? ""
            throw DockyardError("DDEV could not import the database.", detail: "Inspect the selected SQL file before retrying. The target may be partially imported." + location + " " + error.localizedDescription)
        }
    }

    func stageDump(_ source: URL, at staged: URL) async throws {
        guard let format = SQLFormat.detect(source) else { throw DockyardError("Select an .sql or .sql.gz file.") }
        _ = try BackupFiles.size(source)
        if format == .gzip {
            try BackupFiles.emptyFile(staged)
            _ = try await ddev.runner.checked(Command(URL(fileURLWithPath: "/usr/bin/gzip"), ["-dc", "--", source.path],
                                                       timeout: nil, outputFile: staged, sensitive: true))
        } else {
            try FileManager.default.copyItem(at: source, to: staged)
        }
        try BackupFiles.verifySQL(staged)
    }

    public func backUp(_ project: Project, database: String = "db", to destination: URL, temporarilyStart: Bool) async throws -> Int64 {
        try Self.validateName(database)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw DockyardError("A backup already exists at this destination.", detail: "Choose another filename or change the backup filename convention in Settings.")
        }
        let endpoint = try await ddev.docker.requireLocal()
        let current = try await ddev.verify(project, endpoint: endpoint)
        let shouldRestore = current.status == .stopped && temporarilyStart
        let result: Result<Int64, any Error>
        do {
            if shouldRestore { _ = try await ddev.perform(.start, project: current, endpoint: endpoint) }
            result = .success(try await export(current, database: database, destination: destination, endpoint: endpoint))
        } catch { result = .failure(error) }
        if shouldRestore {
            do {
                let latest = try await ddev.verify(current, endpoint: endpoint)
                if latest.status == .running || latest.status == .error { _ = try await ddev.perform(.stop, project: current, endpoint: endpoint) }
                else if latest.status != .stopped { throw DockyardError("Current state: " + latest.status.rawValue) }
            } catch {
                let original: String
                switch result { case .success: original = "Backup saved to " + destination.path
                case .failure(let exportError): original = exportError.localizedDescription }
                throw DockyardError("Could not restore \(project.name) to its stopped state.", detail: original + "\n" + error.localizedDescription)
            }
        }
        return try result.get()
    }

    public func checkGzip(_ file: URL) async throws {
        _ = try await ddev.runner.checked(Command(URL(fileURLWithPath: "/usr/bin/gzip"), ["-t", "--", file.path],
                                                   timeout: nil, sensitive: true))
    }
}
