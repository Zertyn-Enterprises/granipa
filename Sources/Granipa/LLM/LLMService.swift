import Foundation
import Synchronization

/// The only failure information kept by the app. Neither the wording nor
/// the identity of a failure depends on a program's diagnostic.
struct AIFailure: Hashable, Sendable {
    enum Kind: String, Sendable {
        case missing, signedOut, timedOut, empty, stopped, unknownProvider, local
    }

    let providerID: String
    let kind: Kind

    init(providerID: String, kind: Kind) {
        self.providerID = providerID
        self.kind = kind
    }

    init(_ error: Error, providerID: String) {
        self.providerID = providerID
        kind = switch error as? LLMError {
        case .executableNotFound: .missing
        case .signedOut: .signedOut
        case .terminated: .timedOut
        case .emptyOutput: .empty
        case .nonZeroExit, .crashed: .stopped
        case .unknownProvider: .unknownProvider
        case nil: .local
        }
    }

    var needsSetup: Bool { kind == .missing || kind == .signedOut }

    var message: String {
        let name = LLMProviders.shortName(providerID)
        switch kind {
        case .missing:
            return "\(name) isn’t installed on this Mac. Install it or choose another AI in Settings → AI."
        case .signedOut:
            let hint = LLMProviders.spec(id: providerID)?.loginHint ?? "Open it in Terminal to sign in."
            return "\(name) isn’t signed in. \(hint) You can also choose another AI in Settings → AI."
        case .timedOut:
            return "\(name) took too long to answer. Try again or choose a faster model in Settings → AI."
        case .empty:
            return "\(name) didn’t answer. Try again. If it keeps happening, test it in Settings → AI."
        case .stopped:
            return "\(name) stopped before finishing. Try again or test it in Settings → AI."
        case .unknownProvider:
            return "The chosen AI isn’t available. Choose another one in Settings → AI."
        case .local:
            return "Something went wrong on this Mac. Try again. If it keeps happening, quit Grañipa and open it again."
        }
    }
}

enum LLMService {
    static func generate(
        providerID: String,
        prompt: String,
        fast: Bool = false,
        model: String? = nil,
        effort: LLMReasoningEffort? = nil,
        speedTier: LLMSpeedTier? = nil,
        timeout: TimeInterval = 600
    ) async throws -> String {
        try await invoke(
            providerID: providerID,
            prompt: prompt,
            streaming: false,
            fast: fast,
            model: model,
            effort: effort,
            speedTier: speedTier,
            timeout: timeout,
            onDelta: nil)
    }

    /// Streams identified assistant text as it arrives. Plain text is delivered
    /// once the program has confirmed success.
    static func stream(
        providerID: String,
        prompt: String,
        fast: Bool = true,
        model: String? = nil,
        effort: LLMReasoningEffort? = nil,
        speedTier: LLMSpeedTier? = nil,
        timeout: TimeInterval = 180,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        try await invoke(
            providerID: providerID,
            prompt: prompt,
            streaming: true,
            fast: fast,
            model: model,
            effort: effort,
            speedTier: speedTier,
            timeout: timeout,
            onDelta: onDelta)
    }

    private static func invoke(
        providerID: String,
        prompt: String,
        streaming: Bool,
        fast: Bool,
        model: String?,
        effort: LLMReasoningEffort?,
        speedTier: LLMSpeedTier?,
        timeout: TimeInterval,
        onDelta: (@Sendable (String) -> Void)?
    ) async throws -> String {
        guard let spec = LLMProviders.spec(id: providerID) else {
            throw LLMError.unknownProvider(providerID)
        }
        guard let executable = LLMProviders.resolveExecutable(named: spec.executableName, useCache: false) else {
            throw LLMError.executableNotFound(spec.executableName)
        }

        var resolved = spec.resolvedArguments(
            streaming: streaming, fast: fast, model: model, effort: effort, speedTier: speedTier)
        let fallback = spec.fallbackArguments(model: model)
        while true {
            do {
                return try await execute(
                    executable: executable,
                    spec: spec,
                    templateArgs: resolved.args,
                    format: resolved.format,
                    prompt: prompt,
                    timeout: timeout,
                    onDelta: onDelta)
            } catch LLMError.nonZeroExit(let code, let detail) {
                if code == spec.signedOutExitCode { throw LLMError.signedOut(detail) }
                if resolved.args != fallback && looksLikeUnsupportedFlag(detail) {
                    // Older versions can reject the fast/stream flags. Retry once.
                    resolved = (fallback, .plainText)
                    continue
                }
                if await LLMProviders.isSignedIn(spec, executable: executable) == false {
                    throw LLMError.signedOut(detail)
                }
                throw LLMError.nonZeroExit(code, detail)
            }
        }
    }

    private static func execute(
        executable: URL,
        spec: LLMProviderSpec,
        templateArgs: [String],
        format: LLMStreamFormat,
        prompt: String,
        timeout: TimeInterval,
        onDelta: (@Sendable (String) -> Void)?
    ) async throws -> String {
        var promptFile: URL?
        var outputFile: URL?
        defer {
            if let promptFile { try? FileManager.default.removeItem(at: promptFile) }
            if let outputFile { try? FileManager.default.removeItem(at: outputFile) }
        }

        var arguments: [String] = []
        arguments.reserveCapacity(templateArgs.count)
        for argument in templateArgs {
            switch argument {
            case LLMProviderSpec.promptPlaceholder:
                arguments.append(prompt)
            case LLMProviderSpec.promptFilePlaceholder:
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("granipa-llm-prompt-\(UUID().uuidString).txt")
                try writePrivateTempFile(prompt, to: file)
                promptFile = file
                arguments.append(file.path)
            case LLMProviderSpec.outputPlaceholder:
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("granipa-llm-\(UUID().uuidString).txt")
                outputFile = file
                arguments.append(file.path)
            default:
                arguments.append(argument)
            }
        }

        let decoderBox = StreamDecoderBox(format: format)
        let chunkHandler: (@Sendable (String) -> Void)?
        // Plain stdout can be a diagnostic until the process exits successfully.
        // Structured streams identify assistant text separately from errors.
        if let onDelta, format == .ndjson {
            chunkHandler = { rawChunk in
                let delta = decoderBox.push(rawChunk)
                if !delta.isEmpty { onDelta(delta) }
            }
        } else {
            chunkHandler = nil
        }

        let output = try await LLMRunner.run(
            executable: executable,
            arguments: arguments,
            stdin: spec.promptViaStdin ? prompt : nil,
            timeout: timeout,
            onStdoutChunk: chunkHandler)

        let text: String
        if let outputFile,
            let fromFile = try? String(contentsOf: outputFile, encoding: .utf8),
            !fromFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            text = fromFile
        } else if format == .ndjson {
            let (tail, assembled) = decoderBox.finish(rawStdout: output.stdout)
            if !tail.isEmpty { onDelta?(tail) }
            text = assembled
        } else {
            text = output.stdout
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LLMError.emptyOutput }
        if format == .plainText { onDelta?(text) }
        return trimmed
    }

    static func looksLikeUnsupportedFlag(_ detail: String) -> Bool {
        let lower = detail.lowercased()
        return lower.contains("unknown option")
            || lower.contains("unrecognized option")
            || lower.contains("unexpected argument")
            || lower.contains("unknown flag")
            || lower.contains("unknown arguments")
            || lower.contains("requires --verbose")
    }

    private static func writePrivateTempFile(_ content: String, to url: URL) throws {
        let data = Data(content.utf8)
        let created = FileManager.default.createFile(
            atPath: url.path,
            contents: data,
            attributes: [.posixPermissions: 0o600])
        if !created {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}

private final class StreamDecoderBox: Sendable {
    private let storage: Mutex<LLMStreamDecoder>
    init(format: LLMStreamFormat) { storage = Mutex(LLMStreamDecoder(format: format)) }
    func push(_ chunk: String) -> String { storage.withLock { $0.push(chunk) } }
    func finish(rawStdout: String) -> (String, String) {
        storage.withLock { ($0.finish(), $0.finalText(rawStdout: rawStdout)) }
    }
}

/// Extracts incremental assistant text deltas from plain stdout or NDJSON
/// streams (`claude --output-format stream-json`, `gemini -o stream-json`).
struct LLMStreamDecoder: Sendable {
    let format: LLMStreamFormat
    private var lineBuffer = ""
    private var emitted = ""
    private var fallbackResult = ""
    private var sawJSONEvent = false

    init(format: LLMStreamFormat) {
        self.format = format
    }

    mutating func push(_ chunk: String) -> String {
        guard !chunk.isEmpty else { return "" }
        if format == .plainText {
            emitted += chunk
            return chunk
        }
        lineBuffer += chunk
        var delta = ""
        while let newline = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[..<newline])
            lineBuffer.removeSubrange(...newline)
            delta += consumeJSONLine(line)
        }
        return delta
    }

    mutating func finish() -> String {
        guard format == .ndjson, !lineBuffer.isEmpty else { return "" }
        let line = lineBuffer
        lineBuffer = ""
        return consumeJSONLine(line)
    }

    func finalText(rawStdout: String) -> String {
        if !emitted.isEmpty { return emitted }
        if !fallbackResult.isEmpty { return fallbackResult }
        return sawJSONEvent ? "" : rawStdout
    }

    private mutating func consumeJSONLine(_ rawLine: String) -> String {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
            let data = trimmed.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["type"] as? String
        else { return "" }
        sawJSONEvent = true

        switch type {
        case "stream_event":
            if let event = obj["event"] as? [String: Any],
                let delta = event["delta"] as? [String: Any],
                let text = delta["text"] as? String, !text.isEmpty
            {
                emitted += text
                return text
            }
        case "message":
            let role = (obj["role"] as? String) ?? ""
            if role == "assistant", let content = obj["content"] as? String, !content.isEmpty {
                if (obj["delta"] as? Bool) == true {
                    emitted += content
                    return content
                }
                if emitted.isEmpty {
                    fallbackResult = content
                }
            }
        case "assistant":
            if emitted.isEmpty,
                let message = obj["message"] as? [String: Any],
                let blocks = message["content"] as? [[String: Any]]
            {
                let joined = blocks.compactMap { $0["text"] as? String }.joined()
                if !joined.isEmpty { fallbackResult = joined }
            }
        case "result":
            guard obj["is_error"] as? Bool != true, obj["status"] as? String != "error" else { return "" }
            if let result = obj["result"] as? String, !result.isEmpty {
                fallbackResult = result
            }
        default:
            break
        }
        return ""
    }
}
