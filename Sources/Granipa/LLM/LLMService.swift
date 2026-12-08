import Foundation

enum LLMService {
    static func generate(
        providerID: String,
        prompt: String,
        timeout: TimeInterval = 600
    ) async throws -> String {
        guard let spec = LLMProviders.spec(id: providerID) else {
            throw LLMError.unknownProvider(providerID)
        }
        guard let executable = LLMProviders.resolveExecutable(named: spec.executableName) else {
            throw LLMError.executableNotFound(spec.executableName)
        }

        var promptFile: URL?
        var outputFile: URL?
        defer {
            if let promptFile { try? FileManager.default.removeItem(at: promptFile) }
            if let outputFile { try? FileManager.default.removeItem(at: outputFile) }
        }

        var arguments: [String] = []
        for argument in spec.arguments {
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

        let output = try await LLMRunner.run(
            executable: executable,
            arguments: arguments,
            stdin: spec.promptViaStdin ? prompt : nil,
            timeout: timeout)

        let text: String
        if let outputFile,
            let fromFile = try? String(contentsOf: outputFile, encoding: .utf8),
            !fromFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            text = fromFile
        } else {
            text = output.stdout
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LLMError.emptyOutput }
        return trimmed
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
