import Accelerate
import Foundation
import GRDB

struct SpeakerVoiceprint: Codable, Identifiable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "speakerVoiceprint"

    var id: String
    var name: String
    var embedding: Data
    var sampleCount: Int
    var updatedAt: Date

    var vector: [Float] { VoiceprintMath.decode(embedding) }
}

struct MeetingSpeakerEmbedding: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "meetingSpeakerEmbedding"

    var meetingID: String
    var speakerLabel: String
    var embedding: Data
}

enum VoiceprintMath {
    /// Conservative cosine similarity threshold to prevent false cross-speaker merges.
    static let defaultThreshold: Float = 0.72
    private static let maxMergeWeight: Float = 20

    static func isEnrollableName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("speaker ") || lower == "speaker" { return false }
        return !["me", "them", "yo", "ellos", "unknown", "null", "n/a", "desconocido"].contains(lower)
    }

    static func encode(_ vector: [Float]) -> Data {
        var data = Data(capacity: vector.count * MemoryLayout<UInt32>.size)
        for value in vector {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func decode(_ data: Data) -> [Float] {
        let stride = MemoryLayout<UInt32>.size
        guard data.count >= stride, data.count % stride == 0 else { return [] }
        let count = data.count / stride
        var result = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let offset = i * stride
                let bits = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                result[i] = Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
        return result
    }

    static func normalized(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite) else { return [] }
        var sumSq: Float = 0
        vDSP_dotpr(vector, 1, vector, 1, &sumSq, vDSP_Length(vector.count))
        let norm = sqrt(sumSq)
        guard norm > 1e-6, norm.isFinite else { return [] }
        var inv = 1 / norm
        var out = [Float](repeating: 0, count: vector.count)
        vDSP_vsmul(vector, 1, &inv, &out, 1, vDSP_Length(vector.count))
        return out
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        let na = normalized(a)
        let nb = normalized(b)
        guard !na.isEmpty, !nb.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(na, 1, nb, 1, &dot, vDSP_Length(na.count))
        return dot.isFinite ? dot : 0
    }

    static func merge(existing: [Float], sampleCount: Int, incoming: [Float]) -> [Float] {
        let a = normalized(existing)
        let b = normalized(incoming)
        guard !b.isEmpty else { return a }
        guard !a.isEmpty, a.count == b.count else { return b }
        let weight = min(maxMergeWeight, Float(max(1, sampleCount)))
        var merged = [Float](repeating: 0, count: a.count)
        for i in a.indices {
            merged[i] = (a[i] * weight + b[i]) / (weight + 1)
        }
        return normalized(merged)
    }

    /// Greedy one-to-one assignment so two speakers in the same meeting never
    /// map to the same remembered voiceprint.
    static func match(
        meetingEmbeddings: [String: [Float]],
        known: [SpeakerVoiceprint],
        threshold: Float = defaultThreshold
    ) -> [String: String] {
        guard !meetingEmbeddings.isEmpty, !known.isEmpty else { return [:] }
        let knownVectors: [(name: String, vec: [Float])] = known.compactMap { vp in
            let v = normalized(vp.vector)
            return v.isEmpty ? nil : (vp.name, v)
        }
        var pairs: [(label: String, name: String, score: Float)] = []
        for (label, raw) in meetingEmbeddings {
            let v = normalized(raw)
            guard !v.isEmpty else { continue }
            for entry in knownVectors where entry.vec.count == v.count {
                var score: Float = 0
                vDSP_dotpr(v, 1, entry.vec, 1, &score, vDSP_Length(v.count))
                if score.isFinite, score >= threshold {
                    pairs.append((label, entry.name, score))
                }
            }
        }
        pairs.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.label < $1.label
        }
        var assignments: [String: String] = [:]
        var usedNames = Set<String>()
        for pair in pairs {
            let key = pair.name.lowercased()
            guard assignments[pair.label] == nil, usedNames.insert(key).inserted else { continue }
            assignments[pair.label] = pair.name
        }
        return assignments
    }
}
