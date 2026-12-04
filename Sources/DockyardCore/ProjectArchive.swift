import Foundation

public struct ProjectArchive: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let name: String
        public let bytes: UInt32
        public let directory: Bool
        public var id: String { name }
    }

    // Use central-directory names solely as lookups. unzip streams each file to a
    // file opened by Dockyard, so ZIP metadata never controls a write destination.
    public static func review(_ file: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = size > 65_557 ? size - 65_557 : 0
        try handle.seek(toOffset: start)
        let tail = [UInt8](try handle.readToEnd() ?? Data())
        func value(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> Int {
            (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }
        let invalid = DockyardError("The archive is invalid or uses unsupported ZIP features.", detail: "Use a single-volume, unencrypted ZIP with regular files and directories.")
        guard tail.count >= 22, let end = (0...(tail.count - 22)).reversed().first(where: {
            value(tail, $0, 4) == 0x06054b50 && $0 + 22 + value(tail, $0 + 20, 2) == tail.count
        }), value(tail, end + 4, 4) == 0 else { throw invalid }
        let count = value(tail, end + 10, 2)
        let length = value(tail, end + 12, 4)
        let offset = value(tail, end + 16, 4)
        guard count == value(tail, end + 8, 2), (1...10_000).contains(count), length <= 8 * 1024 * 1024,
              UInt64(offset + length) == start + UInt64(end) else { throw invalid }
        try handle.seek(toOffset: UInt64(offset))
        let central = [UInt8](try handle.read(upToCount: length) ?? Data())
        var entries: [Entry] = []
        var seen = Set<String>()
        var total: UInt64 = 0
        var position = 0
        for _ in 0..<count {
            guard position + 46 <= central.count, value(central, position, 4) == 0x02014b50,
                  value(central, position + 8, 2) & 1 == 0 else { throw invalid }
            let nameLength = value(central, position + 28, 2)
            let endName = position + 46 + nameLength
            let next = endName + value(central, position + 30, 2) + value(central, position + 32, 2)
            let mode = value(central, position + 38, 4) >> 16 & 0xf000
            let bytes = UInt32(value(central, position + 24, 4))
            guard nameLength > 0, next <= central.count, [0, 0x4000, 0x8000].contains(mode),
                  let raw = String(bytes: central[(position + 46)..<endName], encoding: .utf8) else { throw invalid }
            let directory = raw.hasSuffix("/")
            let name = directory ? String(raw.dropLast()) : raw
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            let key = name.precomposedStringWithCanonicalMapping.lowercased()
            guard !name.hasPrefix("-"), !name.contains(where: { "\\:*?[]".contains($0) }),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }),
                  seen.insert(key).inserted, mode != 0x4000 || directory,
                  !directory || bytes == 0 else {
                throw DockyardError("The ZIP contains an unsafe or duplicate file path.")
            }
            total += UInt64(bytes)
            guard total <= 2_147_483_648, bytes <= 536_870_912 else {
                throw DockyardError("The ZIP exceeds Dockyard’s extraction limits.")
            }
            entries.append(Entry(name: name, bytes: bytes, directory: directory))
            position = next
        }
        guard position == central.count else { throw invalid }
        return entries
    }

    static func extract(_ archive: URL, into root: URL, runner: any CommandRunning) async throws {
        for entry in try review(archive) {
            try Task.checkCancellation()
            let output = try CreationPlan.docroot(entry.name, in: root)
            let fm = FileManager.default
            if entry.directory {
                try fm.createDirectory(at: output, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard !fm.fileExists(atPath: output.path) else { throw DockyardError("The archive paths conflict.") }
                try BackupFiles.emptyFile(output)
                _ = try await runner.checked(Command(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", archive.path, entry.name], timeout: 120, outputFile: output))
                guard (try output.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(entry.bytes) else {
                    throw DockyardError("A ZIP member expanded to an unexpected size.")
                }
            }
        }
    }
}
