import Foundation
import Synchronization

enum LLMStreamFormat: Hashable, Sendable {
    case plainText
    case ndjson
}

/// Reasoning effort override forwarded to CLIs that support one (`claude`, `codex`, `grok`).
enum LLMReasoningEffort: String, CaseIterable, Identifiable, Hashable, Sendable {
    case auto = ""
    case low
    case medium
    case high
    case xhigh
    case max
    case ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Default"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Max"
        case .ultra: "Ultra"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: "Effort: Default"
        case .low: "Low"
        case .medium: "Med"
        case .high: "High"
        case .xhigh: "XHigh"
        case .max: "Max"
        case .ultra: "Ultra"
        }
    }

    var isHighLatency: Bool {
        self == .high || self == .xhigh || self == .max || self == .ultra
    }
}

/// Speed / service tier override supported by Codex (`-c service_tier="..."`),
/// notably `Ultrafast` on `gpt-6.2-sol` and GPT-6 models.
enum LLMSpeedTier: String, CaseIterable, Identifiable, Hashable, Sendable {
    case auto = ""
    case standard
    case fast
    case ultrafast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Default (CLI)"
        case .standard: "Standard"
        case .fast: "Fast"
        case .ultrafast: "Ultrafast"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: "Speed"
        case .standard: "Standard"
        case .fast: "Fast"
        case .ultrafast: "Ultrafast"
        }
    }
}

/// How much of the meeting transcript (or cross-meeting library) Ask sends as context.
enum AskTranscriptScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case relevant
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .relevant: "Part"
        case .full: "Full"
        }
    }

    var menuTitle: String {
        switch self {
        case .relevant: "Part (relevant excerpts)"
        case .full: "Full (entire transcript)"
        }
    }
}

/// Centralized `UserDefaults` storage for Ask assistant controls and per-provider overrides.
enum AskPreferences {
    static let manualControlsKey = "askManualControlsEnabled"
    static let fastModeKey = "askFastMode"
    static let transcriptScopeKey = "askTranscriptScope"

    static func modelKey(for providerID: String) -> String { "askModel.\(providerID)" }
    static func effortKey(for providerID: String) -> String { "askEffort.\(providerID)" }
    static func speedTierKey(for providerID: String) -> String { "askSpeedTier.\(providerID)" }

    static func normalizedModel(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            trimmed.caseInsensitiveCompare("default") != .orderedSame
        else { return nil }
        return trimmed
    }

    static func savedModel(for providerID: String, defaults: UserDefaults = .standard) -> String {
        normalizedModel(defaults.string(forKey: modelKey(for: providerID))) ?? ""
    }

    static func setSavedModel(_ raw: String, for providerID: String, defaults: UserDefaults = .standard) {
        if let clean = normalizedModel(raw) {
            defaults.set(clean, forKey: modelKey(for: providerID))
        } else {
            defaults.removeObject(forKey: modelKey(for: providerID))
        }
    }

    static func savedEffort(
        for providerID: String, defaults: UserDefaults = .standard
    ) -> LLMReasoningEffort {
        guard let raw = defaults.string(forKey: effortKey(for: providerID)),
            let parsed = LLMReasoningEffort(rawValue: raw)
        else { return .auto }
        if let spec = LLMProviders.spec(id: providerID),
            !spec.supportedEfforts.contains(parsed)
        {
            return .auto
        }
        return parsed
    }

    static func setSavedEffort(
        _ effort: LLMReasoningEffort, for providerID: String, defaults: UserDefaults = .standard
    ) {
        if effort == .auto {
            defaults.removeObject(forKey: effortKey(for: providerID))
        } else {
            defaults.set(effort.rawValue, forKey: effortKey(for: providerID))
        }
    }

    static func savedSpeedTier(
        for providerID: String,
        model: String? = nil,
        defaults: UserDefaults = .standard
    ) -> LLMSpeedTier {
        guard let raw = defaults.string(forKey: speedTierKey(for: providerID)),
            let parsed = LLMSpeedTier(rawValue: raw)
        else { return .auto }
        if let spec = LLMProviders.spec(id: providerID),
            !spec.supportedSpeedTiers(forModel: model).contains(parsed)
        {
            return .auto
        }
        return parsed
    }

    static func setSavedSpeedTier(
        _ tier: LLMSpeedTier, for providerID: String, defaults: UserDefaults = .standard
    ) {
        if tier == .auto {
            defaults.removeObject(forKey: speedTierKey(for: providerID))
        } else {
            defaults.set(tier.rawValue, forKey: speedTierKey(for: providerID))
        }
    }

    static func recommendedTimeout(scope: AskTranscriptScope, effort: LLMReasoningEffort?) -> TimeInterval {
        if scope == .full || effort?.isHighLatency == true {
            return 360
        }
        return 180
    }

    /// Resolves effective provider, model, effort, speed tier, and timeout for `AI Notes`
    /// enhancement, inheriting saved per-provider preferences when manual controls are on.
    static func resolvedEnhanceParameters(
        options: NotesEnhanceOptions = .init(),
        defaults: UserDefaults = .standard
    ) -> (
        providerID: String,
        model: String?,
        effort: LLMReasoningEffort?,
        speedTier: LLMSpeedTier?,
        fast: Bool,
        timeout: TimeInterval
    ) {
        let pid = options.providerID ?? (defaults.string(forKey: "llmProvider") ?? "claude")
        let manualOn = defaults.bool(forKey: manualControlsKey)
        let model = normalizedModel(options.model)
            ?? (manualOn ? normalizedModel(savedModel(for: pid, defaults: defaults)) : nil)
        let savedEff = manualOn ? savedEffort(for: pid, defaults: defaults) : .auto
        let effort: LLMReasoningEffort? = {
            if let explicit = options.effort {
                return explicit == .auto ? nil : explicit
            }
            return savedEff == .auto ? nil : savedEff
        }()
        let savedSpd = manualOn ? savedSpeedTier(for: pid, model: model, defaults: defaults) : .auto
        let speedTier: LLMSpeedTier? = {
            if let explicit = options.speedTier {
                return explicit == .auto ? nil : explicit
            }
            return savedSpd == .auto ? nil : savedSpd
        }()
        let fast = effort == nil
        let timeout: TimeInterval = effort?.isHighLatency == true ? 360 : 180
        return (pid, model, effort, speedTier, fast, timeout)
    }

    /// Human-readable summary of the effective AI Notes configuration (e.g. `"Codex · gpt-6.2-sol · Ultrafast"`).
    static func activeProviderSummary(
        options: NotesEnhanceOptions = .init(),
        defaults: UserDefaults = .standard
    ) -> String {
        let resolved = resolvedEnhanceParameters(options: options, defaults: defaults)
        var parts = [LLMProviders.shortName(resolved.providerID)]
        if let model = resolved.model { parts.append(model) }
        if let effort = resolved.effort, effort != .auto { parts.append(effort.shortTitle) }
        if let speed = resolved.speedTier, speed != .auto { parts.append(speed.shortTitle) }
        return parts.joined(separator: " · ")
    }
}

/// Optional per-run overrides when generating or regenerating `AI Notes`.
struct NotesEnhanceOptions: Equatable, Sendable {
    var providerID: String? = nil
    var templateID: String? = nil
    var model: String? = nil
    var effort: LLMReasoningEffort? = nil
    var speedTier: LLMSpeedTier? = nil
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

    /// Asks the program itself whether it is signed in.
    var signInCheck: [String]? {
        switch id {
        case "claude": ["auth", "status", "--text"]
        case "codex": ["login", "status"]
        case "grok": ["whoami"]
        default: nil
        }
    }

    /// Gemini has nothing to ask: it ends with this (`FatalAuthenticationError`).
    var signedOutExitCode: Int32? { id == "gemini" ? 41 : nil }

    /// Reasoning effort values accepted by this CLI (`[]` when unsupported).
    var supportedEfforts: [LLMReasoningEffort] {
        switch id {
        case "claude": [.auto, .low, .medium, .high, .xhigh, .max]
        case "codex": [.auto, .low, .medium, .high, .xhigh, .max, .ultra]
        case "grok": [.auto, .low, .medium, .high, .xhigh]
        default: []
        }
    }

    /// True when `model` (or the CLI default when `nil`) supports Codex Ultrafast
    /// (`service_tier = "ultrafast"`), such as `gpt-6.2-sol` and GPT-6 models.
    func supportsUltrafast(model: String?) -> Bool {
        guard id == "codex" else { return false }
        guard let clean = AskPreferences.normalizedModel(model)?.lowercased() else {
            // Empty/Default uses ~/.codex/config.toml's default model (e.g. gpt-6.2-sol).
            return true
        }
        return clean == "gpt-6.2-sol"
            || clean.hasPrefix("gpt-6.2")
            || clean.hasPrefix("gpt-6.")
            || clean.hasPrefix("gpt-6-")
            || clean.hasPrefix("gpt-5.6")
            || clean.hasPrefix("gpt-5.5")
    }

    /// Speed / service tiers supported by this CLI for `model` (`[]` when unsupported).
    func supportedSpeedTiers(forModel model: String? = nil) -> [LLMSpeedTier] {
        guard id == "codex" else { return [] }
        return supportsUltrafast(model: model)
            ? [.auto, .standard, .fast, .ultrafast]
            : [.auto, .standard, .fast]
    }

    /// Fallback model choices shown before or without dynamic CLI discovery.
    var defaultModelPresets: [String] {
        switch id {
        case "claude": ["sonnet", "opus", "fable", "haiku"]
        case "codex": ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-sol", "gpt-5.6-sol"]
        case "gemini": ["auto", "pro", "flash", "flash-lite"]
        case "grok": ["grok-4.7", "grok-4.6"]
        default: []
        }
    }

    /// Returns verified low-latency CLI arguments (disabling session writes, MCP
    /// startup, tools, and slash commands where supported), applying optional
    /// per-chat `model` and `effort` overrides. When `effort` is `nil`, `fast`
    /// selects `.low` effort for CLIs that support it; explicit `.auto` uses the
    /// CLI's configured default without forcing `.low`.
    func resolvedArguments(
        streaming: Bool,
        fast: Bool,
        model: String? = nil,
        effort: LLMReasoningEffort? = nil,
        speedTier: LLMSpeedTier? = nil
    ) -> (args: [String], format: LLMStreamFormat) {
        let chosenModel = AskPreferences.normalizedModel(model)
        let chosenEffort: LLMReasoningEffort? = {
            if let effort {
                guard effort != .auto, supportedEfforts.contains(effort) else { return nil }
                return effort
            }
            return fast && supportedEfforts.contains(.low) ? .low : nil
        }()
        let chosenSpeed: LLMSpeedTier? = {
            guard let speedTier, speedTier != .auto,
                supportedSpeedTiers(forModel: chosenModel).contains(speedTier)
            else { return nil }
            return speedTier
        }()

        switch id {
        case "claude":
            var args = [
                "-p",
                "--no-session-persistence",
                "--tools", "",
                "--disable-slash-commands",
                "--strict-mcp-config",
            ]
            if let chosenModel {
                args += ["--model", chosenModel]
            }
            if let chosenEffort {
                args += ["--effort", chosenEffort.rawValue]
            }
            if streaming {
                args += ["--output-format", "stream-json", "--verbose", "--include-partial-messages"]
                return (args, .ndjson)
            }
            args += ["--output-format", "text"]
            return (args, .plainText)

        case "codex":
            var args = ["exec"]
            if let chosenModel {
                args += ["-m", chosenModel]
            }
            args += [
                "--skip-git-repo-check", "--ephemeral", "--ignore-rules",
                "-s", "read-only",
            ]
            if let chosenEffort {
                args += ["-c", "model_reasoning_effort=\"\(chosenEffort.rawValue)\""]
            }
            if let chosenSpeed {
                switch chosenSpeed {
                case .ultrafast:
                    args += ["-c", "features.ultrafast_mode=true", "-c", "service_tier=\"ultrafast\""]
                case .fast:
                    args += ["-c", "features.fast_mode=true", "-c", "service_tier=\"fast\""]
                case .standard:
                    args += ["-c", "service_tier=\"\""]
                case .auto:
                    break
                }
            }
            args += ["-o", Self.outputPlaceholder, "-"]
            return (args, .plainText)

        case "gemini":
            var args: [String] = []
            if let chosenModel {
                args += ["-m", chosenModel]
            }
            if streaming {
                args += ["-p", "", "-o", "stream-json"]
                return (args, .ndjson)
            }
            args += arguments
            return (args, .plainText)

        case "grok":
            var args = arguments
            if let chosenModel {
                args += ["-m", chosenModel]
            }
            if let chosenEffort {
                args += ["--reasoning-effort", chosenEffort.rawValue]
            }
            return (args, .plainText)

        default:
            return (arguments, .plainText)
        }
    }

    /// Minimal fallback argument list preserving an explicit model override if an
    /// older CLI rejects newer streaming/ephemeral flags.
    func fallbackArguments(model: String? = nil) -> [String] {
        guard let chosenModel = AskPreferences.normalizedModel(model) else { return arguments }
        switch id {
        case "claude":
            return ["--model", chosenModel] + arguments
        case "codex":
            if arguments.first == "exec" {
                return ["exec", "-m", chosenModel] + arguments.dropFirst()
            }
            return ["-m", chosenModel] + arguments
        case "gemini", "grok":
            return ["-m", chosenModel] + arguments
        default:
            return arguments
        }
    }
}

enum LLMProviders {
    private struct CacheEntry {
        let url: URL?
        let resolvedAt: ContinuousClock.Instant
    }

    enum ProviderHealth: Sendable {
        case healthy
        case unknown
        case unavailable(AIFailure.Kind)
    }

    private struct HealthCacheEntry {
        let status: ProviderHealth
        let checkedAt: ContinuousClock.Instant
    }

    private struct ModelCatalogEntry {
        let models: [String]
        let fetchedAt: ContinuousClock.Instant
    }

    private static let cache = Mutex<[String: CacheEntry]>([:])
    private static let healthCache = Mutex<[String: HealthCacheEntry]>([:])
    private static let modelCatalogCache = Mutex<[String: ModelCatalogEntry]>([:])
    private static let cacheTTL: Duration = .seconds(30)
    private static let healthTTL: Duration = .seconds(120)
    private static let modelCatalogTTL: Duration = .seconds(300)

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

    static func spec(id: String) -> LLMProviderSpec? {
        all.first { $0.id == id }
    }

    /// "Claude", without the program in brackets.
    static func shortName(_ id: String) -> String {
        spec(id: id)?.displayName.components(separatedBy: " (").first ?? id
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
        modelCatalogCache.withLock { $0.removeAll() }
    }

    /// Returns cached available models for `providerID`, discovering live lists
    /// where the CLI exposes one (`grok models`, `~/.codex/models_cache.json`)
    /// and falling back to curated aliases/presets.
    static func availableModels(for providerID: String, useCache: Bool = true) async -> [String] {
        guard let spec = spec(id: providerID) else { return [] }
        let now = ContinuousClock.now
        if useCache,
            let entry = modelCatalogCache.withLock({ $0[providerID] }),
            now - entry.fetchedAt < modelCatalogTTL
        {
            return entry.models
        }
        var discovered: [String] = []
        switch providerID {
        case "grok":
            if let executable = resolveExecutable(named: spec.executableName, useCache: useCache),
                let out = try? await LLMRunner.run(
                    executable: executable, arguments: ["models"], stdin: nil, timeout: 5)
            {
                discovered = parseGrokModelsOutput(out.stdout)
            }
        case "codex":
            let cacheURL = URL(fileURLWithPath: "\(NSHomeDirectory())/.codex/models_cache.json")
            if let data = try? Data(contentsOf: cacheURL) {
                discovered = parseCodexModelsCache(data)
            }
        default:
            break
        }
        let result = mergeModelCatalog(presets: spec.defaultModelPresets, discovered: discovered)
        modelCatalogCache.withLock {
            $0[providerID] = ModelCatalogEntry(models: result, fetchedAt: now)
        }
        return result
    }

    /// Keeps flagship built-in presets (such as `gpt-6.2-sol`) available even when
    /// `~/.codex/models_cache.json` refreshes with a subset of models.
    static func mergeModelCatalog(presets: [String], discovered: [String]) -> [String] {
        guard !discovered.isEmpty else { return presets }
        var seen = Set<String>()
        var merged: [String] = []
        for item in presets + discovered where seen.insert(item).inserted {
            merged.append(item)
        }
        return merged
    }

    /// Parses `grok models` output (`- model-id` / `* model-id (default)`).
    static func parseGrokModelsOutput(_ output: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { continue }
            var name = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if let paren = name.range(of: " (") {
                name = String(name[..<paren.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            guard !name.isEmpty,
                name.caseInsensitiveCompare("default") != .orderedSame,
                seen.insert(name).inserted
            else { continue }
            result.append(name)
            if result.count >= 24 { break }
        }
        return result
    }

    /// Parses `~/.codex/models_cache.json` returning visible model slugs in order.
    static func parseCodexModelsCache(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let models = root["models"] as? [[String: Any]]
        else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for item in models {
            if let visibility = item["visibility"] as? String, visibility == "hide" { continue }
            guard let slug = item["slug"] as? String else { continue }
            let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                !trimmed.contains("auto-review"),
                seen.insert(trimmed).inserted
            else { continue }
            result.append(trimmed)
            if result.count >= 20 { break }
        }
        return result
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
            return .unavailable(.unknownProvider)
        }
        guard let executable = resolveExecutable(named: spec.executableName, useCache: useCache) else {
            let status: ProviderHealth = .unavailable(.missing)
            healthCache.withLock { $0[providerID] = HealthCacheEntry(status: status, checkedAt: now) }
            return status
        }
        let status: ProviderHealth
        if spec.id == "grok" {
            status = switch await isSignedIn(spec, executable: executable) {
            case true?: .healthy
            case false?: .unavailable(.signedOut)
            case nil: .unknown
            }
        } else {
            status = .unknown
        }
        healthCache.withLock { $0[providerID] = HealthCacheEntry(status: status, checkedAt: now) }
        return status
    }

    /// What the program answers about its own session. Nil when it does not say.
    static func isSignedIn(_ spec: LLMProviderSpec, executable: URL) async -> Bool? {
        guard let question = spec.signInCheck else { return nil }
        guard let answer = try? await LLMRunner.run(
            executable: executable, arguments: question, stdin: nil, timeout: 6, allowNonZeroExit: true)
        else { return nil }

        // Both streams are used for status. A failed command alone says nothing
        // about sign-in. Some versions append instructions after the status.
        for text in [answer.stdout, answer.stderr] {
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.contains(/^Not (logged|signed) in($|[.:\r\n])/) { return false }
        }
        guard answer.exitCode == 0, !answer.stdout.isEmpty || !answer.stderr.isEmpty else { return nil }
        return true
    }

    /// The tests put a script here, so that no real AI program runs.
    @TaskLocal static var standIn: URL?

    static func resolveExecutable(named name: String, useCache: Bool = true) -> URL? {
        if let standIn { return standIn }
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
