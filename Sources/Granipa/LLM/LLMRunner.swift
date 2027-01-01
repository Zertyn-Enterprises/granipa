import Foundation
import Synchronization

enum LLMError: LocalizedError {
    case executableNotFound(String)
    case unknownProvider(String)
    /// The program itself confirmed it. Holds the provider’s id.
    case signedOut(String)
    case nonZeroExit(Int32, String)
    case terminated
    case crashed(Int32, String)
    case emptyOutput

    var errorDescription: String? {
        switch self {
        case .executableNotFound(let name):
            return "Could not find the \"\(name)\" CLI. Is it installed and on your PATH?"
        case .unknownProvider(let id):
            return "Unknown LLM provider \"\(id)\"."
        case .signedOut(let id):
            let hint = LLMProviders.spec(id: id)?.loginHint ?? "Open it once in Terminal to sign in."
            return "\(LLMProviders.shortName(id)) isn’t signed in. \(hint)"
        case .nonZeroExit(let code, let detail):
            return detail.isEmpty
                ? "LLM CLI exited with code \(code)."
                : "LLM CLI exited with code \(code): \(detail)"
        case .terminated:
            return "LLM CLI timed out and was terminated."
        case .crashed(let signal, let detail):
            return detail.isEmpty
                ? "LLM CLI exited unexpectedly (signal \(signal))."
                : "LLM CLI exited unexpectedly (signal \(signal)): \(detail)"
        case .emptyOutput:
            return "LLM CLI returned no output."
        }
    }
}

extension LLMError {
    /// No notes can be written until the person signs in or installs the program.
    var needsSetup: Bool {
        switch self {
        case .executableNotFound, .signedOut: true
        default: false
        }
    }

    /// The last thing the program said, in its own words and short enough for
    /// a notice. Traces are not something it says.
    var lastWords: String? {
        let detail: String
        switch self {
        case .nonZeroExit(_, let said), .crashed(_, let said): detail = said
        default: return nil
        }
        let lines = detail.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let line = lines.last(where: {
            $0.contains(where: \.isLetter) && !$0.contains(/^(at .+:\d+:\d+\)?|Node\.js v[\d.]+)$/)
        }) else { return nil }
        return line.count > 160 ? line.prefix(160).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}

private final class DataBox: Sendable {
    private let storage = Mutex(Data())

    func set(_ new: Data) {
        storage.withLock { $0 = new }
    }

    func get() -> Data {
        storage.withLock { $0 }
    }
}

private final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var timedOut = false
    private var killWorkItem: DispatchWorkItem?

    func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        self.process = process
        return true
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        let proc = process
        lock.unlock()
        terminateWithEscalation(proc)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        terminateWithEscalation(proc)
    }

    func finish() -> (cancelled: Bool, timedOut: Bool) {
        lock.lock()
        defer { lock.unlock() }
        killWorkItem?.cancel()
        killWorkItem = nil
        process = nil
        return (cancelled, timedOut)
    }

    private func terminateWithEscalation(_ process: Process?) {
        guard let process, process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        let killItem = DispatchWorkItem {
            if process.isRunning, pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
        lock.lock()
        killWorkItem?.cancel()
        killWorkItem = killItem
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + .seconds(3), execute: killItem)
    }
}

enum LLMRunner {
    /// Bound captured output (8 MiB) so a misbehaving CLI cannot exhaust RAM.
    private static let maxOutputBytes = 8 * 1024 * 1024

    struct Output: Sendable {
        let stdout: String
    }

    static func run(
        executable: URL,
        arguments: [String],
        stdin: String?,
        timeout: TimeInterval,
        onStdoutChunk: (@Sendable (String) -> Void)? = nil
    ) async throws -> Output {
        try Task.checkCancellation()
        let handle = ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        continuation.resume(
                            returning: try runSync(
                                executable: executable, arguments: arguments,
                                stdin: stdin, timeout: timeout, handle: handle,
                                onStdoutChunk: onStdoutChunk))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private static func runSync(
        executable: URL,
        arguments: [String],
        stdin: String?,
        timeout: TimeInterval,
        handle: ProcessHandle,
        onStdoutChunk: (@Sendable (String) -> Void)?
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        // Pin the CLI to an empty scratch dir: agent CLIs scan their working
        // directory for project context, which from an app bundle means user
        // folders - triggering iCloud/Desktop TCC prompts attributed to us.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-llm-cwd", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        process.currentDirectoryURL = scratch

        var environment = ProcessInfo.processInfo.environment
        // Strip nested Claude session markers so GUI launches inherited from a
        // dev shell do not make `claude -p` refuse to run.
        environment.removeValue(forKey: "CLAUDECODE")
        let execDir = executable.deletingLastPathComponent().path
        var pathParts = [execDir] + LLMProviders.extraSearchDirectories()
        if let existing = environment["PATH"], !existing.isEmpty {
            pathParts.append(existing)
        } else {
            pathParts.append("/usr/bin:/bin")
        }
        var seen = Set<String>()
        environment["PATH"] = pathParts
            .flatMap { $0.split(separator: ":").map(String.init) }
            .filter { seen.insert($0).inserted }
            .joined(separator: ":")
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe: Pipe?
        if stdin != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
            stdinPipe = nil
        }

        guard handle.attach(process) else {
            throw CancellationError()
        }

        do {
            try process.run()
        } catch {
            _ = handle.finish()
            throw error
        }

        // Close parent copies of write ends promptly; child owns its duplicates.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        if let stdin, let stdinPipe {
            try? stdinPipe.fileHandleForReading.close()
            feed(stdin, to: stdinPipe.fileHandleForWriting)
        }

        let watchdog = DispatchWorkItem {
            handle.markTimedOut()
            // Unblock readers if a grandchild inherited the stdout/stderr pipe FDs.
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + max(0.05, timeout), execute: watchdog)

        // Drain stderr on a second thread so a full pipe can't deadlock the child.
        let stderrBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.set(readBounded(from: stderrPipe.fileHandleForReading, limit: maxOutputBytes))
            group.leave()
        }
        let stdoutData = readBounded(
            from: stdoutPipe.fileHandleForReading,
            limit: maxOutputBytes,
            onChunk: onStdoutChunk)
        process.waitUntilExit()
        // If a detached grandchild still holds stderr open after the direct
        // child exited, bound how long we wait before closing the read end.
        if group.wait(timeout: .now() + .seconds(2)) == .timedOut {
            try? stderrPipe.fileHandleForReading.close()
            _ = group.wait(timeout: .now() + .seconds(1))
        }
        watchdog.cancel()
        let outcome = handle.finish()

        if outcome.cancelled {
            throw CancellationError()
        }

        let stdout = String(decoding: stdoutData, as: UTF8.self)
        let stderr = String(decoding: stderrBox.get(), as: UTF8.self)

        if outcome.timedOut {
            throw LLMError.terminated
        }

        let diagnostic = Self.failureDetail(stderr: stderr, stdout: stdout)
        if process.terminationReason == .uncaughtSignal {
            throw LLMError.crashed(process.terminationStatus, diagnostic)
        }
        guard process.terminationStatus == 0 else {
            throw LLMError.nonZeroExit(process.terminationStatus, diagnostic)
        }
        return Output(stdout: stdout)
    }

    static func failureDetail(stderr: String, stdout: String) -> String {
        let trimmedErr = String(stderr.suffix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedErr.isEmpty { return trimmedErr }
        return String(stdout.suffix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readBounded(
        from handle: FileHandle,
        limit: Int,
        onChunk: (@Sendable (String) -> Void)? = nil
    ) -> Data {
        var collected = Data()
        var decoder = IncrementalUTF8Decoder()
        // `read(upToCount:)` waits until it has that many bytes, which would
        // hold back an answer being written. So whoever wants it as it comes
        // waits for one byte and then takes only what is already there.
        let descriptor = onChunk == nil ? nil : handle.fileDescriptor
        let bytesWaiting: UInt = 0x4004_667F  // FIONREAD, a macro Swift does not import.
        while true {
            guard var chunk = try? handle.read(upToCount: descriptor == nil ? 65_536 : 1), !chunk.isEmpty
            else { break }
            if let descriptor {
                var waiting: Int32 = 0
                if ioctl(descriptor, bytesWaiting, &waiting) == 0, waiting > 0,
                    let rest = try? handle.read(upToCount: Int(waiting))
                {
                    chunk.append(rest)
                }
            }
            if collected.count < limit {
                let remaining = limit - collected.count
                let slice = chunk.prefix(remaining)
                collected.append(slice)
                if let onChunk {
                    let text = decoder.append(slice)
                    if !text.isEmpty { onChunk(text) }
                }
            }
        }
        if let onChunk {
            let tail = decoder.finish()
            if !tail.isEmpty { onChunk(tail) }
        }
        return collected
    }

    private static func feed(_ text: String, to writer: FileHandle) {
        let data = Data(text.utf8)
        // A CLI that exits without draining stdin would otherwise raise
        // SIGPIPE and kill the whole app; with this the write just fails.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .utility).async {
            try? writer.write(contentsOf: data)
            try? writer.close()
        }
    }
}

/// Decodes arbitrary byte slices into UTF-8 `String` chunks without splitting
/// multi-byte characters (accents, `ñ`, emoji) into replacement glyphs across reads.
struct IncrementalUTF8Decoder: Sendable {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> String {
        guard !chunk.isEmpty else { return "" }
        pending.append(chunk)
        let split = completeUTF8PrefixCount(in: pending)
        guard split > 0 else { return "" }
        let ready = pending.prefix(split)
        pending.removeFirst(split)
        return String(decoding: ready, as: UTF8.self)
    }

    mutating func finish() -> String {
        guard !pending.isEmpty else { return "" }
        let out = String(decoding: pending, as: UTF8.self)
        pending.removeAll()
        return out
    }

    private func completeUTF8PrefixCount(in data: Data) -> Int {
        let count = data.count
        guard count > 0 else { return 0 }
        // Inspect up to the last 3 bytes for an incomplete leading UTF-8 sequence.
        let lookback = min(3, count)
        for back in 1...lookback {
            let idx = count - back
            let byte = data[data.startIndex + idx]
            if byte & 0x80 == 0 {
                return count
            }
            if byte & 0xC0 == 0xC0 {
                let expected: Int
                if byte & 0xE0 == 0xC0 { expected = 2 }
                else if byte & 0xF0 == 0xE0 { expected = 3 }
                else if byte & 0xF8 == 0xF0 { expected = 4 }
                else { return count }
                return back < expected ? idx : count
            }
        }
        return count
    }
}
