import Foundation

/// Personal vocabulary / proper-noun glossary (team names, clients, products).
/// Shared by on-device `SpeechAnalyzer` (`AnalysisContext.contextualStrings`)
/// and LLM prompts (`EnhancementService`, `MeetingAskService`).
enum Glossary {
    static let defaultsKey = "glossaryTerms"
    static let maxTerms = 100

    static func parse(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: ",;\n\r")
        var seen = Set<String>()
        var terms: [String] = []
        for piece in raw.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            terms.append(trimmed)
            if terms.count >= maxTerms { break }
        }
        return terms
    }

    static func current(_ defaults: UserDefaults = .standard) -> [String] {
        parse(defaults.string(forKey: defaultsKey))
    }

    static func promptSection(terms: [String]) -> String {
        guard !terms.isEmpty else { return "" }
        let joined = terms.joined(separator: ", ")
        return """

            ## Preferred vocabulary & proper nouns
            Use these exact spellings whenever a phonetically similar or matching name/term appears in the transcript (never force or invent a term that wasn't mentioned):
            \(joined)

            """
    }
}
