import Foundation
import NaturalLanguage

struct LocaleProbe {
    var finalsText = ""
    var confidenceSum = 0.0
    var confidenceWeight = 0.0

    var averageConfidence: Double {
        confidenceWeight > 0 ? confidenceSum / confidenceWeight : 0
    }

    mutating func register(text: String, confidence: Double?, isFinal: Bool) {
        if isFinal {
            finalsText += (finalsText.isEmpty ? "" : " ") + text
        }
        if let confidence {
            let weight = Double(text.count)
            confidenceSum += confidence * weight
            confidenceWeight += weight
        }
    }
}

struct LanguageProbeResult: Sendable {
    let localeID: String
    let text: String
    let confidence: Double
}

enum LanguageDetection {
    static let defaultProbeLocales = ["en-US", "es-ES"]
    static let maxProbeLocales = 3

    static func parseProbeLocales(_ raw: String?) -> [String] {
        var seen = Set<String>()
        let parsed = (raw ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return parsed.isEmpty ? defaultProbeLocales : Array(parsed.prefix(maxProbeLocales))
    }

    static func languageCode(of localeID: String) -> String {
        Locale(identifier: localeID).language.languageCode?.identifier ?? localeID
    }

    /// Settings lists one locale per language (regional pick varies by Mac),
    /// so probe toggles match on the language, not the exact BCP-47 ID.
    static func probeIncludesLanguage(_ selection: [String], of localeID: String) -> Bool {
        let code = languageCode(of: localeID)
        return selection.contains { languageCode(of: $0) == code }
    }

    static func toggleProbeLanguage(_ selection: [String], localeID: String, enabled: Bool)
        -> [String]
    {
        var result = selection
        if !enabled {
            let code = languageCode(of: localeID)
            result.removeAll { languageCode(of: $0) == code }
        } else if !probeIncludesLanguage(result, of: localeID), result.count < maxProbeLocales {
            result.append(localeID)
        }
        return result
    }

    static func displayName(_ localeID: String) -> String {
        let locale = Locale(identifier: localeID)
        if let code = locale.language.languageCode?.identifier,
            let name = Locale.current.localizedString(forLanguageCode: code)
        {
            return name.capitalized
        }
        return Locale.current.localizedString(forIdentifier: localeID)?.capitalized ?? localeID
    }

    /// One SpeechAnalyzer per channel. Parallel locale probes (2–3 × mic+system)
    /// peg the CPU and freeze the UI during Record.
    static func startLocales(requested: String, last: String?, probes: [String]? = nil)
        -> [String]
    {
        if requested != "auto" { return [requested] }
        let list =
            probes
            ?? parseProbeLocales(UserDefaults.standard.string(forKey: "probeLocales"))
        if let last, list.contains(last) { return [last] }
        return [list[0]]
    }

    static func fileProbeLocales(requested: String, last: String?, probes: [String]? = nil)
        -> [String]
    {
        if requested != "auto" { return [requested] }
        var ordered =
            probes
            ?? parseProbeLocales(UserDefaults.standard.string(forKey: "probeLocales"))
        if let last,
            let index = ordered.firstIndex(where: {
                languageCode(of: $0).lowercased() == languageCode(of: last).lowercased()
            })
        {
            ordered.insert(ordered.remove(at: index), at: 0)
        }

        var seenLanguages = Set<String>()
        return ordered.filter {
            seenLanguages.insert(languageCode(of: $0).lowercased()).inserted
        }
    }

    /// Locales worth probing a recording with: the fallback (first) always,
    /// the others only when their model is already on this Mac — a probe must
    /// not download a model for a language that may never be used.
    static func probeCandidates(_ candidates: [String], installed: Set<String>) -> [String] {
        guard let fallback = candidates.first else { return [] }
        return [fallback] + candidates.dropFirst().filter { installed.contains($0) }
    }

    static func dominantLanguage(of text: String) -> NLLanguage? {
        guard text.count >= 10 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage
    }

    /// Detects when a full transcript produced under `chosenLocale` strongly
    /// reads as a *different* configured language (e.g. an English call
    /// accidentally transcribed with Apple's `es-ES` model produces broken
    /// pseudo-English that `NLLanguageRecognizer` identifies as `en` ≥ 0.70).
    static func detectedMismatchLocale(
        transcriptSample: String,
        chosenLocale: String,
        candidates: [String],
        minimumCharacters: Int = 80,
        minimumProbability: Double = 0.70
    ) -> String? {
        guard chosenLocale != "auto" else { return nil }
        let trimmed = transcriptSample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumCharacters else { return nil }
        let sample = String(trimmed.prefix(2_400))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        guard let top = hypotheses.max(by: { $0.value < $1.value }),
            top.value >= minimumProbability
        else { return nil }
        let detectedCode = languageCode(of: top.key.rawValue).lowercased()
        let chosenCode = languageCode(of: chosenLocale).lowercased()
        guard detectedCode != chosenCode else { return nil }
        return candidates.first { languageCode(of: $0).lowercased() == detectedCode }
    }

    static func decide(
        _ probes: [LanguageProbeResult], force: Bool, systemHint: String? = nil
    ) -> String? {
        let nonEmpty = probes.filter { !$0.text.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        if !force, (probes.map { $0.text.count }.max() ?? 0) < 40 { return nil }

        func code(_ localeID: String) -> String { languageCode(of: localeID).lowercased() }

        // What each model's own output reads as (normalized BCP-47 language code).
        var reads: [String: String] = [:]
        for probe in nonEmpty {
            if let detected = dominantLanguage(of: probe.text)?.rawValue {
                reads[probe.localeID] = code(detected)
            }
        }

        // A model transcribing the wrong language emits text that reads as the
        // RIGHT language — a cross-vote for the candidate it reads as. That
        // self-mismatch is the strongest signal.
        var crossVoted = Set<String>()
        for probe in nonEmpty {
            guard let read = reads[probe.localeID], read != code(probe.localeID) else { continue }
            for other in probes
            where other.localeID != probe.localeID && code(other.localeID) == read {
                crossVoted.insert(other.localeID)
            }
        }
        // System audio transcribed by a locale-independent model (Muse) votes
        // for the candidate its text reads as — same evidence, other channel.
        // The vote only strengthens candidates that already hold mic text:
        // adopt() is irreversible, so the hint breaks ties, it never decides
        // alone.
        if let read = systemHint.flatMap({ dominantLanguage(of: $0)?.rawValue }).map(code) {
            for probe in nonEmpty where code(probe.localeID) == read {
                crossVoted.insert(probe.localeID)
            }
        }
        // A cross-voted candidate only wins cleanly if its own output doesn't
        // read as some other candidate's language.
        let cleanWinners = crossVoted.filter { id in
            guard let own = reads[id], own != code(id) else { return true }
            return !probes.contains { $0.localeID != id && code($0.localeID) == own }
        }
        if cleanWinners.count == 1, let winner = cleanWinners.first {
            return winner
        }

        let ranked = nonEmpty.sorted { $0.confidence > $1.confidence }
        if ranked.count >= 2, ranked[0].confidence - ranked[1].confidence > 0.1 {
            return ranked[0].localeID
        }
        if nonEmpty.count == 1, probes.count >= 2,
            let best = nonEmpty.first, best.confidence > 0.1
        {
            return best.localeID
        }

        guard force else { return nil }
        var best = nonEmpty[0]
        for candidate in nonEmpty.dropFirst() where candidate.confidence > best.confidence {
            best = candidate
        }
        return best.localeID
    }

    static func decide(
        enText: String, enConfidence: Double,
        esText: String, esConfidence: Double,
        force: Bool
    ) -> String? {
        decide(
            [
                LanguageProbeResult(localeID: "en-US", text: enText, confidence: enConfidence),
                LanguageProbeResult(localeID: "es-ES", text: esText, confidence: esConfidence),
            ],
            force: force)
    }
}
