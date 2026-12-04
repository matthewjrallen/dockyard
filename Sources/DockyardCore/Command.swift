import Foundation
import Darwin

public struct DockyardError: LocalizedError, Sendable {
    public let message: String
    public let detail: String
    public init(_ message: String, detail: String = "") {
        self.message = message
        self.detail = detail
    }
    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { detail.isEmpty ? nil : detail }
}

public struct Command: Sendable {
    public let executable: URL
    public let arguments: [String]
    public var directory: URL?
    public var environment: [String: String]
    public var timeout: TimeInterval?
    public var outputFile: URL?
    public var sensitive: Bool
    public var input: Data?
    public var onOutput: (@Sendable (String) -> Void)?

    public init(_ executable: URL, _ arguments: [String], directory: URL? = nil,
                environment: [String: String] = CommandEnvironment.standard(), timeout: TimeInterval? = 30,
                outputFile: URL? = nil, sensitive: Bool = false) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
        self.timeout = timeout
        self.outputFile = outputFile
        self.sensitive = sensitive
    }

    public var display: String {
        guard !sensitive else { return executable.lastPathComponent + " " + (arguments.first ?? "") + " [arguments hidden]" }
        return ([executable.path] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}

public struct CommandResult: Sendable {
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32
    public let truncated: Bool
    public init(stdout: String, stderr: String = "", exitCode: Int32 = 0, truncated: Bool = false) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.truncated = truncated
    }
}

public protocol CommandRunning: Sendable {
    func run(_ command: Command) async throws -> CommandResult
}

public extension CommandRunning {
    func checked(_ command: Command) async throws -> CommandResult {
        let result = try await run(command)
        guard result.exitCode == 0 else {
            let output = [result.stderr, result.stdout].filter { !$0.isEmpty }.joined(separator: "\n")
            let lower = output.lowercased()
            let suggestion: String
            if lower.contains("no space left") { suggestion = "Free disk space and try again." }
            else if lower.contains("address already in use") || lower.contains("port is already allocated") { suggestion = "Free the conflicting port and try again." }
            else if lower.contains("permission denied") { suggestion = "Check access to the project and selected files." }
            else { suggestion = "" }
            throw DockyardError("\(command.executable.lastPathComponent) exited with status \(result.exitCode).",
                                detail: [suggestion, command.sensitive ? "" : Redactor.clean(output)].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        return result
    }

    func structured(_ command: Command) async throws -> String {
        let result = try await checked(command)
        guard !result.truncated else { throw DockyardError("Command output exceeded Dockyard’s capture limit.") }
        return result.stdout
    }
}

public enum CommandEnvironment {
    public static func standard(overrides: [String: String] = [:], inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var env = inherited.filter { key, _ in
            let upper = key.uppercased()
            return !["DOCKER_HOST", "DOCKER_CONTEXT", "DOCKER_TLS_VERIFY", "DOCKER_CERT_PATH",
                     "COMPOSE_PROJECT_NAME", "COMPOSE_FILE", "DDEV_APPROOT", "WP_CLI_CONFIG_PATH"].contains(upper)
        }
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.docker/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = (paths + (inherited["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }).joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        env.merge(overrides) { _, new in new }
        return env
    }
}

private final class ProcessControl: @unchecked Sendable {
    enum Stop: Equatable { case cancelled, timeout }
    let process = Process()
    private let lock = NSLock()
    private var stop: Stop?

    func launch() throws {
        try lock.withLock {
            if stop != nil { throw CancellationError() }
            try process.run()
        }
    }

    func requestStop(_ reason: Stop) {
        lock.withLock {
            guard stop == nil else { return }
            stop = reason
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                lock.withLock {
                    if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
    }

    var reason: Stop? { lock.withLock { stop } }
}

private final class OutputCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var truncated = false

    func read(_ handle: FileHandle, limit: Int, observer: (@Sendable (String) -> Void)?) {
        defer { try? handle.close() }
        while let part = try? handle.read(upToCount: 64 * 1024), !part.isEmpty {
            if let observer { observer(Redactor.clean(String(decoding: part, as: UTF8.self))) }
            lock.withLock {
                let remaining = limit - bytes.count
                bytes.append(part.prefix(remaining))
                truncated = truncated || part.count > remaining
            }
        }
    }

    var value: (String, Bool) { lock.withLock { (String(decoding: bytes, as: UTF8.self), truncated) } }
}

public struct ProcessRunner: CommandRunning {
    public let captureLimit: Int
    public init(captureLimit: Int = 4 * 1024 * 1024) { self.captureLimit = max(0, captureLimit) }

    public func run(_ command: Command) async throws -> CommandResult {
        let control = ProcessControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { continuation.resume(returning: try execute(command, control: control)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: {
            if command.timeout != nil { control.requestStop(.cancelled) }
        }
    }

    private func execute(_ command: Command, control: ProcessControl) throws -> CommandResult {
        let process = control.process
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.directory
        process.environment = command.environment
        let inputHandle = try command.input.map { data -> FileHandle in
            var template = Array(FileManager.default.temporaryDirectory.appending(path: "dockyard-input-XXXXXX").path.utf8CString)
            let descriptor = mkstemp(&template)
            guard descriptor >= 0 else { throw DockyardError("Could not prepare secure command input.") }
            guard unlink(template) == 0 else {
                close(descriptor)
                throw DockyardError("Could not secure command input.")
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.seek(toOffset: 0)
            return handle
        }
        defer { try? inputHandle?.close() }
        process.standardInput = inputHandle ?? FileHandle.nullDevice
        let observer = command.sensitive ? nil : command.onOutput
        let out = Pipe()
        let err = Pipe()
        let outputHandle = try command.outputFile.map { try FileHandle(forWritingTo: $0) }
        defer { try? outputHandle?.close() }
        if let outputHandle { process.standardOutput = outputHandle }
        else { process.standardOutput = out }
        process.standardError = err
        try control.launch()
        let deadline = DispatchWorkItem { control.requestStop(.timeout) }
        if let timeout = command.timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        }
        defer { deadline.cancel() }
        let group = DispatchGroup()
        let stdout = OutputCapture()
        let stderr = OutputCapture()
        if outputHandle == nil {
            DispatchQueue.global().async(group: group) { stdout.read(out.fileHandleForReading, limit: captureLimit, observer: observer) }
        }
        DispatchQueue.global().async(group: group) { stderr.read(err.fileHandleForReading, limit: captureLimit, observer: observer) }
        process.waitUntilExit()
        deadline.cancel()
        // Descendants launched by a provider can outlive its CLI. Bound the post-exit drain.
        guard group.wait(timeout: .now() + 3) == .success else {
            try? out.fileHandleForReading.close()
            try? err.fileHandleForReading.close()
            if control.reason == .cancelled { throw CancellationError() }
            if control.reason == .timeout { throw DockyardError("The command timed out.") }
            throw DockyardError("A subprocess left its output open after the command ended.")
        }
        if control.reason == .cancelled { throw CancellationError() }
        if control.reason == .timeout { throw DockyardError("The command timed out.") }
        let (outText, outTruncated) = stdout.value
        let (errText, errTruncated) = stderr.value
        return CommandResult(stdout: outText, stderr: errText, exitCode: process.terminationStatus, truncated: outTruncated || errTruncated)
    }
}
