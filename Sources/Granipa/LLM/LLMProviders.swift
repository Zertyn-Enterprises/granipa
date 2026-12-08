import Foundation
import Synchronization

enum LLMStreamFormat: Hashable, Sendable {
    case plainText
    case ndjson
}

struct LLMProviderSpec: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let executableName: String
    let arguments: [String]
    let promptViaStdin: Bool
    let installCommand: String?
    let loginHint: String

    static let promptPlaceholder = "{PROMPT}"
    static let promptFilePlaceholder = "{PROMPT_FILE}"
    static let outputPlaceholder = "{OUTPUT}"

    /// Returns verified low-latency CLI arguments (disabling session writes, MCP
    /// startup, tools, and slash commands where supported). `LLMService` falls back
    /// automatically to `arguments` if an older installed CLI rejects a flag.
    func resolvedArguments(streaming: Bool, fast: Bool) -> (args: [String], format: LLMStreamFormat) {
        switch id {
        case "claude":
            var args = [
                "-p",
                "--no-session-persistence",
                "--tools", "",
                "--disable-slash-commands",
                "--strict-mcp-config",
            ]
            if fast {
                args += ["--effort", "low"]
            }
            if streaming {
                args += ["--output-format", "stream-json", "--verbose", "--include-partial-messages"]
                return (args, .ndjson)
            }
            args += ["--output-format", "text"]
            return (args, .plainText)

        case "codex":
            var args = [
                "exec", "--skip-git-repo-check", "--ephemeral", "--ignore-rules",
                "-s", "read-only",
            ]
            if fast {
                args += ["-c", "model_reasoning_effort=\"low\""]
            }
            args += ["-o", Self.outputPlaceholder, "-"]
            return (args, .plainText)

        case "gemini":
            if streaming {
                return (["-p", "", "-o", "stream-json"], .ndjson)
            }
            return (arguments, .plainText)

        case "grok":
            var args = arguments
            if fast {
                args += ["--reasoning-effort", "low"]
            }
            return (args, .plainText)

        default:
            return (arguments, .plainText)
        }
    }
}

enum LLMProviders {
    private struct CacheEntry {
        let url: URL?
        let resolvedAt: ContinuousClock.Instant
    }

    enum ProviderHealth: Equatable, Sendable {
        case healthy
        case unknown
        case missing(String)
        case signedOut(String)

        var issueMessage: String? {
            switch self {
            case .healthy, .unknown: nil
            case .missing(let name): "\(name) CLI is not installed — AI notes won't generate until you pick a provider."
            case .signedOut(let hint): "AI provider isn't signed in. \(hint)"
            }
        }
    }

    private struct HealthCacheEntry {
        let status: ProviderHealth
        let checkedAt: ContinuousClock.Instant
    }

    private static let cache = Mutex<[String: CacheEntry]>([:])
    private static let healthCache = Mutex<[String: HealthCacheEntry]>([:])
    private static let cacheTTL: Duration = .seconds(30)
    private static let healthTTL: Duration = .seconds(120)

    static let all: [LLMProviderSpec] = [
        LLMProviderSpec(
            id: "claude",
            displayName: "Claude (Claude Code)",
            executableName: "claude",
            arguments: ["-p", "--output-format", "text"],
            promptViaStdin: true,
            installCommand: "npm install -g @anthropic-ai/claude-code",
            loginHint: "Run \"claude\" once in Terminal — it opens the browser to sign in with your Claude subscription."),
        LLMProviderSpec(
            id: "codex",
            displayName: "Codex (ChatGPT)",
            executableName: "codex",
            arguments: [
                "exec", "--skip-git-repo-check", "-s", "read-only",
                "-o", LLMProviderSpec.outputPlaceholder, "-",
            ],
            promptViaStdin: true,
            installCommand: "npm install -g @openai/codex",
            loginHint: "Run \"codex\" once in Terminal — it signs in with your ChatGPT account in the browser."),
        LLMProviderSpec(
            id: "gemini",
            displayName: "Gemini",
            executableName: "gemini",
            // Empty -p selects non-interactive mode while reading the full
            // meeting transcript from stdin (avoids ARG_MAX and ps exposure).
            arguments: ["-p", "", "-o", "text"],
            promptViaStdin: true,
            installCommand: "npm install -g @google/gemini-cli",
            loginHint: "Run \"gemini\" once in Terminal — it signs in with your Google account in the browser."),
        LLMProviderSpec(
            id: "grok",
            displayName: "Grok",
            executableName: "grok",
            arguments: [
                "--prompt-file", LLMProviderSpec.promptFilePlaceholder,
                "--output-format", "plain",
                "--no-memory",
                "--no-plan",
                "--no-subagents",
                "--disable-web-search",
                "--tools", "",
                "--max-turns", "1",
            ],
            promptViaStdin: false,
            installCommand: nil,
            loginHint: "Run \"grok login\" once in Terminal to sign in to your Grok account."),
    ]

    static var currentID: String {
        UserDefaults.standard.string(forKey: "llmProvider") ?? "claude"
    }

    static var currentDisplayName: String {
        let id = currentID
        return spec(id: id)?.displayName ?? id
    }

    static func spec(id: String) -> LLMProviderSpec? {
        all.first { $0.id == id }
    }

    static func extraSearchDirectories(home: String = NSHomeDirectory()) -> [String] {
        var dirs = [
            "\(home)/.local/bin",
            "\(home)/.grok/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/.asdf/shims",
            "\(home)/.cargo/bin",
            "/opt/local/bin",
        ]
        // Include newest nvm-managed Node bin directory if present so GUI
        // launches find globally installed npm CLIs without spawning a login shell.
        let nvmRoot = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot),
            let latest = versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }).first
        {
            dirs.append("\(nvmRoot)/\(latest)/bin")
        }
        return dirs
    }

    static func invalidateExecutableCache() {
        cache.withLock { $0.removeAll() }
        healthCache.withLock { $0.removeAll() }
    }

    /// Lightweight, cached auth/installation probe so users learn a CLI isn't
    /// installed or logged in *before* recording several meetings. Runs only a
    /// fast subcommand (`grok whoami`) when the provider supports one cleanly.
    static func checkHealth(providerID: String, useCache: Bool = true) async -> ProviderHealth {
        let now = ContinuousClock.now
        if useCache,
            let entry = healthCache.withLock({ $0[providerID] }),
            now - entry.checkedAt < healthTTL
        {
            return entry.status
        }
        guard let spec = spec(id: providerID) else {
            return .missing(providerID)
        }
        guard let executable = resolveExecutable(named: spec.executableName, useCache: useCache) else {
            let status: ProviderHealth = .missing(spec.displayName)
            healthCache.withLock { $0[providerID] = HealthCacheEntry(status: status, checkedAt: now) }
            return status
        }
        let status: ProviderHealth
        if spec.id == "grok" {
            do {
                let result = try await LLMRunner.run(
                    executable: executable,
                    arguments: ["whoami"],
                    stdin: nil,
                    timeout: 6)
                let combined = result.stdout.lowercased()
                let signedOut =
                    combined.contains("not logged")
                    || combined.contains("login required")
                    || combined.contains("unauthenticated")
                    || combined.contains("sign in")
                status = signedOut ? .signedOut(spec.loginHint) : .healthy
            } catch LLMError.nonZeroExit(_, let detail) {
                let lower = detail.lowercased()
                let signedOut =
                    lower.contains("not logged")
                    || lower.contains("login")
                    || lower.contains("auth")
                    || lower.contains("sign in")
                status = signedOut ? .signedOut(spec.loginHint) : .unknown
            } catch {
                status = .unknown
            }
        } else {
            status = .unknown
        }
        healthCache.withLock { $0[providerID] = HealthCacheEntry(status: status, checkedAt: now) }
        return status
    }

    static func resolveExecutable(named name: String, useCache: Bool = true) -> URL? {
        let now = ContinuousClock.now
        if useCache,
            let entry = cache.withLock({ $0[name] }),
            now - entry.resolvedAt < cacheTTL
        {
            return entry.url
        }

        var candidates = extraSearchDirectories().map { "\($0)/\(name)" }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/\(name)" }
        }
        var found: URL?
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            found = URL(fileURLWithPath: candidate)
            break
        }
        cache.withLock { $0[name] = CacheEntry(url: found, resolvedAt: now) }
        return found
    }
}
