import Accelerate
import Foundation
import NaturalLanguage

/// Optional on-device matches complement exact transcript hits. Cache only
/// embeddings of the title / abstract and invalidate on edits, not keystrokes.
actor RelatedSearch {
    static let shared = RelatedSearch()
    private var models: [NLLanguage: NLEmbedding] = [:]
    private var cache: [String: (key: String, vector: [Float])] = [:]

    func find(_ query: String, in meetings: [Meeting], excluding: Set<String>) throws -> [MeetingSearchHit]? {
        let language = NLLanguageRecognizer.dominantLanguage(for: query) ?? .english
        guard let model = models[language] ?? NLEmbedding.sentenceEmbedding(for: language) else { return nil }
        models[language] = model
        guard let embedding = model.vector(for: String(query.prefix(400))) else { return [] }
        let target = VoiceprintMath.normalized(embedding.map(Float.init))
        var scores: [(Float, Meeting)] = []
        for m in meetings where m.status == .ready && !excluding.contains(m.id) {
            try Task.checkCancellation()
            let excerpt = [String(m.title.prefix(200)), String(m.notesMarkdown.prefix(350)), String((m.summary ?? m.enhancedNotesMarkdown ?? "").prefix(350))]
                .filter { !$0.isEmpty }.joined(separator: ". ")
            let key = WorkspaceRevision.digest([language.rawValue, excerpt])
            let vector: [Float]
            if let stored = cache[m.id], stored.key == key {
                vector = stored.vector
            } else if let values = model.vector(for: excerpt) {
                vector = VoiceprintMath.normalized(values.map(Float.init))
                if cache.count >= 2048 { cache.removeAll(keepingCapacity: true) }
                cache[m.id] = (key, vector)
            } else { continue }
            guard !target.isEmpty, vector.count == target.count else { continue }
            let score = vDSP.dot(target, vector)
            if score >= 0.15 { scores.append((score, m)) }
        }
        return scores.sorted { $0.0 > $1.0 }.prefix(8).map { _, meeting in
            MeetingSearchHit(meeting: meeting, matchedSegmentID: nil, matchedSnippet: nil,
                matchedStartSeconds: nil, matchedSpeaker: nil, related: true)
        }
    }
}
