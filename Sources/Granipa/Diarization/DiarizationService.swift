import Foundation
import os
import Synchronization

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
        // The stock settings lean towards fewer voices, and put people who
        // sound alike or speak little in one. Splitting finely is safe:
        // VoiceGrouping joins what turns out to be the same voice. Around
        // these values the voices found on real calls do not change.
        config.clustering.threshold = 0.8
        config.clustering.warmStartFa = 0.4
        // Short answers and talk over someone else are speech too.
        config.embedding.minSegmentDurationSeconds = 0
        config.postProcessing.exclusiveSegments = false
        config.exposeChunkEmbeddings = true
        return config
    }()
    #endif

    /// The label of a line whose speaker is not known.
    private static let unnamedSpeaker = "Them"

    /// Only overlap an installed model load with file ASR. A manager stays
    /// confined to its job. Do not retain ML models while the notes CLI runs.
    final class Preparation: Sendable {
        #if canImport(FluidAudio)
        private let pending: Mutex<Task<OfflineDiarizerModels?, Never>?>

        init(task: Task<OfflineDiarizerModels?, Never>) { pending = Mutex(task) }

        // A completed Task retains its result. Transfer it into the manager's
        // scope so the processor cannot hold the models through name inference.
        func take() -> Task<OfflineDiarizerModels?, Never>? {
            pending.withLock { task in
                defer { task = nil }
                return task
            }
        }
        #endif

        func cancel() {
            #if canImport(FluidAudio)
            take()?.cancel()
            #endif
        }
    }

    static func prepareDuringTranscription(systemURL: URL) -> Preparation? {
        #if canImport(FluidAudio)
        guard UserDefaults.standard.object(forKey: "diarizationEnabled") as? Bool ?? true,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              ProcessInfo.processInfo.thermalState == .nominal else { return nil }
        return Preparation(task: Task.detached(priority: .utility) {
            guard FileMeetingTranscriber.hasAudioToTranscribe(at: systemURL), !Task.isCancelled else { return nil }
            let root = OfflineDiarizerModels.defaultModelsDirectory()
            let directory = root.appending(path: "speaker-diarization")
            let files = ["Segmentation.mlmodelc", "Embedding.mlmodelc", "FBank.mlmodelc",
                         "PldaRho.mlmodelc", "plda-parameters.json"]
            guard files.allSatisfy({ FileManager.default.isReadableFile(atPath: directory.appending(path: $0).path) }),
                  !Task.isCancelled else { return nil }
            // Initializing a fresh manager with ready models lets its first
            // prediction run on actual audio instead of a dummy warm-up.
            return try? await OfflineDiarizerModels.load(from: root)
        })
        #else
        return nil
        #endif
    }

    #if canImport(FluidAudio)
    /// The people heard on a recording, with their turns in meeting time.
    static func voices(
        audioURL: URL, segments: [TranscriptSegment], firstNumber: Int = 1,
        preparation: Preparation? = nil
    ) async throws -> [Voice] {
        let manager = OfflineDiarizerManager(config: diarizerConfig)
        if let models = await preparation?.take()?.value {
            manager.initialize(models: models)
        } else {
            try await manager.prepareModels()
        }
        log.info("models ready, processing audio")
        let sampleRate = diarizerConfig.segmentation.sampleRate
        let (recording, loadSeconds) = try AudioSourceFactory().makeDiskBackedSource(
            from: audioURL, targetSampleRate: sampleRate)
        defer { recording.cleanup() }
        let timeline = SpeechTimeline(
            segments: segments, recordingDuration: Double(recording.sampleCount) / Double(sampleRate))
        let speech = SpeechSampleSource(recording: recording, timeline: timeline, sampleRate: sampleRate)
        guard speech.sampleCount > 0 else { return [] }
        let result = try await manager.process(audioSource: speech, audioLoadingSeconds: loadSeconds)
        return VoiceGrouping.voices(
            spans: result.segments.map {
                SpeakerSpan(
                    speakerID: $0.speakerId,
                    start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
            },
            samples: (result.chunkEmbeddings ?? []).map {
                VoiceSample(
                    cluster: $0.speakerId, start: $0.startTimeSeconds, end: $0.endTimeSeconds,
                    embedding: $0.embedding256)
            },
            firstNumber: firstNumber
        ).map { voice in
            Voice(
                id: voice.id, embedding: voice.embedding,
                spans: voice.spans.map {
                    SpeakerSpan(
                        speakerID: $0.speakerID,
                        start: timeline.meetingTime(at: $0.start, opening: true),
                        end: timeline.meetingTime(at: $0.end, opening: false))
                })
        }
    }
    #endif

    /// `earlierPassIDs` are the lines the meeting had before this recording:
    /// their times restart at zero too, so its audio says nothing about them.
    /// `replaced` are the ones it had for this same audio, whose names stay.
    static func diarize(
        meetingID: String,
        audioSystemPath: String?,
        database: AppDatabase,
        nameInferenceProviderID: String?,
        earlierPassIDs: Set<String> = [],
        replaced: [TranscriptSegment] = [],
        preparation: Preparation? = nil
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
        // Lines that already carry a name got it from an earlier pass or by
        // hand; only the unnamed ones are this recording's to settle.
        let recorded = allSegments.filter { $0.channel == .system && !earlierPassIDs.contains($0.id) }
        let systemSegments = recorded.filter { $0.speaker == unnamedSpeaker }
        guard !systemSegments.isEmpty else {
            log.info("skipped: no unnamed system transcript segments")
            return
        }

        log.info("starting: \(systemSegments.count) system segments")
        // Numbers used by an earlier recording of this meeting are taken.
        let lastNumber = allSegments.compactMap { segment in
            segment.speaker.hasPrefix("Speaker ") ? Int(segment.speaker.dropFirst(8)) : nil
        }.max() ?? 0
        // `voices` releases its CoreML models before an external LLM CLI is
        // spawned for speaker-name inference.
        let voices = try await voices(
            audioURL: URL(fileURLWithPath: path), segments: recorded,
            firstNumber: lastNumber + 1, preparation: preparation)
        log.info("found \(voices.filter { $0.id != nil }.count) distinct speakers")
        var relabeled = SpeakerMapping.relabel(segments: systemSegments, spans: voices.flatMap(\.spans))
        var activeEmbeddings: [String: [Float]] = [:]
        for voice in voices {
            if let id = voice.id { activeEmbeddings["Speaker \(id)"] = voice.embedding }
        }
        func rename(_ names: [String: String]) {
            for (label, name) in names {
                if let vector = activeEmbeddings.removeValue(forKey: label) { activeEmbeddings[name] = vector }
            }
        }

        let previous = replaced.filter { $0.channel == .system }
        rename(SpeakerMapping.voiceNames(from: previous, for: relabeled))
        relabeled = SpeakerMapping.keepingNames(of: previous, in: relabeled)

        // Match remembered voiceprints before calling the LLM so known speakers
        // are named instantly with zero extra tokens.
        let nameless = activeEmbeddings.filter { !SpeakerMapping.isName($0.key) }
        let present = Set(relabeled.map { $0.speaker.lowercased() })
        if !nameless.isEmpty,
            let known = try? database.fetchVoiceprints().filter({ !present.contains($0.name.lowercased()) }),
            !known.isEmpty
        {
            let matched = VoiceprintMath.match(meetingEmbeddings: nameless, known: known)
            log.info("voiceprints matched \(matched.count) speaker(s)")
            relabeled = SpeakerMapping.applyNames(matched, to: relabeled)
            rename(matched)
        }

        if let providerID = nameInferenceProviderID {
            let settled = Set(systemSegments.map(\.id))
            let (named, inferred) = await applyNames(
                providerID: providerID,
                to: relabeled,
                context: allSegments.filter { !settled.contains($0.id) })
            relabeled = named
            for (label, name) in inferred {
                guard let vector = activeEmbeddings[label] else { continue }
                try? database.enrollVoiceprint(name: name, vector: vector)
            }
            rename(inferred)
        }

        if !activeEmbeddings.isEmpty {
            try? database.saveMeetingSpeakerEmbeddings(
                meetingID: meetingID, embeddings: activeEmbeddings)
        }

        guard relabeled != systemSegments else {
            log.info("done: speaker labels unchanged, skipping DB rewrite")
            return
        }
        let speakers = Set(relabeled.map(\.speaker)).subtracting([unnamedSpeaker])
        log.info("done: \(speakers.count) speakers, \(speakers.filter(SpeakerMapping.isName).count) named")
        try persistPreservingManualEdits(
            meetingID: meetingID,
            original: systemSegments,
            relabeled: relabeled,
            database: database)
        #endif
    }

    /// What failed, without the message, which may quote the meeting.
    static func errorKind(_ error: any Error) -> String {
        let kind = Mirror(reflecting: error).children.first?.label
        return String(describing: type(of: error)) + (kind.map { ".\($0)" } ?? "")
    }

    /// Names the lines made again from the same audio when telling voices
    /// apart did not: it is off or failed, or they are the microphone's. A
    /// channel where any line already has a speaker is left alone.
    static func restoreNames(
        meetingID: String, replaced: [TranscriptSegment], earlierPassIDs: Set<String>, database: AppDatabase
    ) throws {
        guard !replaced.isEmpty else { return }
        let lines = try database.fetchSegments(meetingID: meetingID, finalOnly: true)
            .filter { !earlierPassIDs.contains($0.id) }
        for (channel, label) in [(AudioChannel.mic, "Me"), (.system, unnamedSpeaker)] {
            let current = lines.filter { $0.channel == channel }
            guard current.allSatisfy({ $0.speaker == label }) else { continue }
            try persistPreservingManualEdits(
                meetingID: meetingID,
                original: current,
                relabeled: SpeakerMapping.keepingNames(
                    of: replaced.filter { $0.channel == channel }, in: current),
                database: database)
        }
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
        let (relabeled, _) = await applyNames(
            providerID: providerID,
            to: systemSegments,
            context: allSegments.filter { $0.channel == .mic })
        guard relabeled != systemSegments else { return }
        try persistPreservingManualEdits(
            meetingID: meetingID,
            original: systemSegments,
            relabeled: relabeled,
            database: database)
    }

    /// Swaps each line for its relabelled pieces, except those renamed or
    /// edited while diarization and the LLM ran.
    static func persistPreservingManualEdits(
        meetingID: String,
        original: [TranscriptSegment],
        relabeled: [TranscriptSegment],
        database: AppDatabase
    ) throws {
        // The first piece of a line keeps its ID; the rest follow it.
        let originalIDs = Set(original.map(\.id))
        var pieces: [String: [TranscriptSegment]] = [:]
        var lineID = ""
        for piece in relabeled {
            if originalIDs.contains(piece.id) { lineID = piece.id }
            pieces[lineID, default: []].append(piece)
        }
        let changed = original.filter { pieces[$0.id] != nil && pieces[$0.id] != [$0] }
        // The swap is refused when a line changes between the read and the
        // write; reading again drops that line from it.
        for _ in 0..<5 {
            let current = Set(try database.fetchSegments(meetingID: meetingID, finalOnly: true))
            let untouched = changed.filter(current.contains)
            guard !untouched.isEmpty else { return }
            if try database.replaceSegments(untouched, with: untouched.flatMap { pieces[$0.id] ?? [$0] }) {
                return
            }
        }
        log.error("speaker labels not saved: the transcript kept changing")
    }

    private static func applyNames(
        providerID: String,
        to systemSegments: [TranscriptSegment],
        context: [TranscriptSegment]
    ) async -> ([TranscriptSegment], [String: String]) {
        let labels = Set(systemSegments.map(\.speaker)).filter { $0.hasPrefix("Speaker ") }.sorted()
        guard !labels.isEmpty else { return (systemSegments, [:]) }
        let transcript = EnhancementService.transcriptText(segments: context + systemSegments)
        let prompt = SpeakerMapping.nameInferencePrompt(
            transcript: transcript, speakerLabels: labels)
        let raw: String
        do {
            raw = try await LLMService.generate(
                providerID: providerID, prompt: prompt, fast: true, timeout: 60)
        } catch {
            // The message can quote the reply, and with it names and sentences.
            log.warning("name inference skipped: \(errorKind(error), privacy: .public)")
            return (systemSegments, [:])
        }
        let names = SpeakerMapping.parseNames(
            raw, speakerLabels: labels, taken: Set(systemSegments.map(\.speaker)))
        log.info("name inference: \(names.count)/\(labels.count) labels named")
        return (SpeakerMapping.applyNames(names, to: systemSegments), names)
    }
}
