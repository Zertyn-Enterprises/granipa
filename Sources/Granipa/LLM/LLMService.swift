import Foundation
import Synchronization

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

    /// Streams assistant text deltas via `onDelta` as the CLI prints them and
    /// returns the complete trimmed final answer.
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
        guard let executable = LLMProviders.resolveExecutable(named: spec.executableName)
            ?? LLMProviders.resolveExecutable(named: spec.executableName, useCache: false)
        else {
            throw LLMError.executableNotFound(spec.executableName)
        }

        let resolved = spec.resolvedArguments(
            streaming: streaming, fast: fast, model: model, effort: effort, speedTier: speedTier)
        let fallback = spec.fallbackArguments(model: model)
        do {
            do {
                return try await execute(
                    executable: executable,
                    spec: spec,
                    templateArgs: resolved.args,
                    format: resolved.format,
                    prompt: prompt,
                    timeout: timeout,
                    onDelta: onDelta)
            } catch LLMError.nonZeroExit(_, let detail)
                where resolved.args != fallback && looksLikeUnsupportedFlag(detail)
            {
                // Automatic fallback for older installed CLI versions that lack newer fast/stream flags.
                return try await execute(
                    executable: executable,
                    spec: spec,
                    templateArgs: fallback,
                    format: .plainText,
                    prompt: prompt,
                    timeout: timeout,
                    onDelta: onDelta)
            }
        } catch LLMError.nonZeroExit(let code, let detail) {
            let signedOut = if code == spec.signedOutExitCode { true } else {
                await LLMProviders.isSignedIn(spec, executable: executable) == false
            }
            throw signedOut ? LLMError.signedOut(spec.id) : .nonZeroExit(code, detail)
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
        if let onDelta {
            chunkHandler = { rawChunk in
                let delta = decoderBox.push(rawChunk)
                if !delta.isEmpty { onDelta(delta) }
            }
        } else {
            chunkHandler = nil
        }

        let output: LLMRunner.Output
        do {
            output = try await LLMRunner.run(
                executable: executable,
                arguments: arguments,
                stdin: spec.promptViaStdin ? prompt : nil,
                timeout: timeout,
                onStdoutChunk: chunkHandler)
        } catch LLMError.nonZeroExit(let code, let detail) where format == .ndjson && onDelta != nil {
            // Its words come inside the last event, not as a line to read.
            _ = decoderBox.finish(rawStdout: "")
            throw LLMError.nonZeroExit(code, decoderBox.failure ?? (detail.hasSuffix("}") ? "" : detail))
        }

        let text: String
        if let outputFile,
            let fromFile = try? String(contentsOf: outputFile, encoding: .utf8),
            !fromFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            text = fromFile
            if let onDelta, !decoderBox.hasEmitted {
                onDelta(fromFile)
            }
        } else if onDelta != nil {
            let (tail, assembled) = decoderBox.finish(rawStdout: output.stdout)
            if !tail.isEmpty { onDelta?(tail) }
            text = assembled
        } else {
            text = output.stdout
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LLMError.emptyOutput }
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
    var hasEmitted: Bool { storage.withLock(\.hasEmitted) }
    var failure: String? { storage.withLock(\.failure) }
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
    /// What the closing event says went wrong, when the program fails.
    private(set) var failure: String?

    var hasEmitted: Bool { !emitted.isEmpty }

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
        case "error":
            failure = obj["message"] as? String ?? failure
        case "result":
            if let result = obj["result"] as? String, !result.isEmpty {
                fallbackResult = result
                failure = result
            }
            failure = (obj["error"] as? [String: Any])?["message"] as? String
                ?? (obj["errors"] as? [String])?.last ?? failure
        default:
            break
        }
        return ""
    }
}
