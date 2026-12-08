import Foundation
import os

#if canImport(FluidAudio)
import FluidAudio
#endif

enum DiarizationService {
    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "diarization")

    static var isAvailable: Bool {
        #if canImport(FluidAudio)
        return true
        #else
        return false
        #endif
    }

    #if canImport(FluidAudio)
    /// Reuses a speaker's embedding while its mask stays ≥0.95 cosine-similar
    /// to the one that produced it — FluidAudio's documented saver for the
    /// pipeline bottleneck (≤1pp DER on its benchmarks). Measured on a real
    /// 24-minute meeting: identical segments, 13% less CPU, 31% less wall time.
    static let diarizerConfig: OfflineDiarizerConfig = {
        var config = OfflineDiarizerConfig()
        config.embedding.skipStrategy = .maskSimilarity(threshold: 0.95)
        return config
    }()
    #endif

    /// Normalizes raw diarizer IDs (e.g. FluidAudio's `"S1"`, `"SPEAKER_01"`)
    /// so `SpeakerMapping` displays `"Speaker 1"` instead of `"Speaker S1"`.
    static func normalizeSpeakerID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        let lower = trimmed.lowercased()
        let stripped: Substring
        if lower.hasPrefix("speaker_") {
            stripped = trimmed.dropFirst(8)
        } else if lower.hasPrefix("speaker ") {
            stripped = trimmed.dropFirst(8)
        } else if lower.hasPrefix("s"), trimmed.count > 1,
            trimmed.dropFirst().allSatisfy(\.isNumber)
        {
            stripped = trimmed.dropFirst(1)
        } else {
            return trimmed
        }
        if let number = Int(stripped), number >= 0 {
            return "\(number)"
        }
        return stripped.isEmpty ? trimmed : String(stripped)
    }

    static func diarize(
        meetingID: String,
        audioSystemPath: String?,
        database: AppDatabase,
        nameInferenceProviderID: String?
    ) async throws {
        guard
            let path = audioSystemPath,
            FileManager.default.fileExists(atPath: path)
        else {
            log.info("skipped: no system audio file")
            return
        }

        #if canImport(FluidAudio)
        let allSegments = try database.fetchSegments(meetingID: meetingID, finalOnly: true)
        let systemSegments = allSegments.filter { $0.channel == .system }
        guard !systemSegments.isEmpty else {
            log.info("skipped: no system transcript segments")
            return
        }

        log.info("starting: \(systemSegments.count) system segments")
        // Scope OfflineDiarizerManager so its CoreML models are released before
        // spawning an external LLM CLI for speaker-name inference.
        let spans: [SpeakerSpan] = try await {
            let manager = OfflineDiarizerManager(config: diarizerConfig)
            try await manager.prepareModels()
            log.info("models ready, processing audio")
            let result = try await manager.process(URL(fileURLWithPath: path))
            let speakerIDs = Set(result.segments.map(\.speakerId))
            log.info("found \(result.segments.count) spans, \(speakerIDs.count) distinct speakers")
            return result.segments.map {
                SpeakerSpan(
                    speakerID: normalizeSpeakerID($0.speakerId),
                    start: Double($0.startTimeSeconds),
                    end: Double($0.endTimeSeconds))
            }
        }()
        var relabeled = SpeakerMapping.relabel(segments: systemSegments, spans: spans)

        if let providerID = nameInferenceProviderID {
            relabeled = await applyNames(
                providerID: providerID,
                systemSegments: relabeled,
                allSegments: allSegments)
        }

        guard relabeled != systemSegments else {
            log.info("done: speaker labels unchanged, skipping DB rewrite")
            return
        }
        let finalSpeakers = Set(relabeled.map(\.speaker))
        log.info("done: speakers now \(finalSpeakers.sorted().joined(separator: ", "), privacy: .public)")
        try persistPreservingManualEdits(
            meetingID: meetingID,
            original: systemSegments,
            relabeled: relabeled,
            database: database)
        #endif
    }

    /// Name Muse/local "Speaker A" labels without running FluidAudio again.
    static func inferNames(
        meetingID: String,
        database: AppDatabase,
        providerID: String
    ) async throws {
        let allSegments = try database.fetchSegments(meetingID: meetingID, finalOnly: true)
        let systemSegments = allSegments.filter { $0.channel == .system }
        guard !systemSegments.isEmpty else { return }
        let relabeled = await applyNames(
            providerID: providerID,
            systemSegments: systemSegments,
            allSegments: allSegments)
        guard relabeled != systemSegments else { return }
        try persistPreservingManualEdits(
            meetingID: meetingID,
            original: systemSegments,
            relabeled: relabeled,
            database: database)
    }

    /// Applies relabelled speakers onto the freshest DB rows so a manual rename
    /// done while diarization/LLM ran is not overwritten.
    private static func persistPreservingManualEdits(
        meetingID: String,
        original: [TranscriptSegment],
        relabeled: [TranscriptSegment],
        database: AppDatabase
    ) throws {
        let current = try database.fetchSegments(meetingID: meetingID, finalOnly: true)
            .filter { $0.channel == .system }
        let originalByID = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0.speaker) })
        let relabeledByID = Dictionary(uniqueKeysWithValues: relabeled.map { ($0.id, $0.speaker) })
        var changed = false
        let merged = current.map { segment -> TranscriptSegment in
            guard let origSpeaker = originalByID[segment.id],
                let newSpeaker = relabeledByID[segment.id],
                segment.speaker == origSpeaker,
                newSpeaker != origSpeaker
            else { return segment }
            changed = true
            var copy = segment
            copy.speaker = newSpeaker
            return copy
        }
        guard changed else { return }
        try database.replaceSegments(meetingID: meetingID, channel: .system, with: merged)
    }

    private static func applyNames(
        providerID: String,
        systemSegments: [TranscriptSegment],
        allSegments: [TranscriptSegment]
    ) async -> [TranscriptSegment] {
        let labels = Set(systemSegments.map(\.speaker)).filter { $0.hasPrefix("Speaker ") }.sorted()
        guard !labels.isEmpty else { return systemSegments }
        let micSegments = allSegments.filter { $0.channel == .mic }
        let transcript = EnhancementService.transcriptText(segments: micSegments + systemSegments)
        let prompt = SpeakerMapping.nameInferencePrompt(
            transcript: transcript, speakerLabels: labels)
        let raw: String
        do {
            raw = try await LLMService.generate(providerID: providerID, prompt: prompt)
        } catch {
            log.warning("name inference skipped: \(error.localizedDescription, privacy: .public)")
            return systemSegments
        }
        let names = SpeakerMapping.parseNames(raw, speakerLabels: labels)
        log.info("name inference: \(names.count)/\(labels.count) labels named")
        return SpeakerMapping.applyNames(names, to: systemSegments)
    }
}
