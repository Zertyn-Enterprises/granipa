import AVFoundation
import Foundation
import Speech
import Synchronization
import os

/// One SpeechAnalyzer at a time, after Record has stopped. Live analyzers
/// during capture were freezing the UI at ~125% CPU.
enum FileMeetingTranscriber {
    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "transcription")
    private static let probeDurationSeconds = 15.0
    /// How far into a file the probe looks for speech before giving up on it.
    private static let probeSearchSeconds = 300.0
    private static let probeFramesPerChunk: AVAudioFrameCount = 4_096
    /// Voice-activity threshold for language probing (~-38 dBFS). Normal room
    /// tone / AirPods floor sits around 0.001-0.006; using `SpeechGate`'s
    /// 0.0005 filled the entire 15s probe window with silence and one "OK.".
    private static let probeSpeechThreshold: Float = 0.012
    /// Fallback threshold for very quiet recordings with no loud peaks.
    private static let probeQuietThreshold: Float = 0.003
    /// Minimum recognized characters before trusting a single channel's probe.
    private static let minConfidentProbeChars = 40

    /// The two external failure sources that used to be swallowed into a
    /// silent Void return: on-device model installation and per-channel file
    /// analysis (which returns the channel's final segments). Tests inject
    /// fakes here to drive the typed outcome.
    struct Boundary: Sendable {
        var installModel: @Sendable (Locale) async throws -> Void
        var analyzeChannel: @Sendable (ChannelAnalysis) async throws -> [TranscriptSegment]
        var isInstalled: @Sendable (Locale) async -> Bool = { _ in true }

        static let live = Boundary(
            installModel: { locale in try await SpeechModels.ensureInstalled(locale: locale) },
            analyzeChannel: { try await analyze($0) },
            isInstalled: { await SpeechModels.isInstalled(locale: $0) })
    }

    /// The locale a meeting is transcribed with; `probed` when a probe of real
    /// speech chose it rather than the fallback.
    struct LocaleChoice: Equatable {
        let localeID: String
        let probed: Bool
    }

    struct ChannelAnalysis: Sendable {
        let url: URL
        let channel: AudioChannel
        let locale: Locale
        let meetingID: String
        var keepModelWarm: Bool = false
        var vocabulary: [String] = []
        var onProgress: (@Sendable (Double) async -> Void)? = nil
    }

    /// Distinguishes "ran fine; the transcript may legitimately be empty for
    /// a silent meeting" from "failed; a failed channel kept its previous
    /// segments".
    enum Outcome: Sendable, Equatable {
        case completed(localeID: String)
        case failed(Failure)
    }

    struct Transcription: Sendable, Equatable {
        let outcome: Outcome
        /// The meeting's language once known for sure (a probe of speech
        /// decided, or there was one candidate); the caller saves it.
        let language: String?
    }

    enum Failure: Sendable, Equatable {
        /// ensureInstalled threw before any audio ran.
        case modelInstall(localeID: String)
        /// One or both channel analyzers threw; channels are in mic→system order.
        case channels([AudioChannel], localeID: String)

        /// Diagnostics for the local log only — the UI toast stays generic.
        var logDescription: String {
            switch self {
            case .modelInstall(let localeID):
                return "speech model installation failed (locale \(localeID))"
            case .channels(let channels, let localeID):
                return "channel analysis failed for [\(channels.map(\.rawValue).joined(separator: ", "))] (locale \(localeID))"
            }
        }
    }

    static func transcribe(
        micURL: URL,
        systemURL: URL,
        meetingID: String,
        language: String,
        database: AppDatabase,
        onChannel: @Sendable (AudioChannel) async -> Void = { _ in },
        onProgress: @escaping @Sendable (AudioChannel, Double) async -> Void = { _, _ in },
        vocabulary: [String]? = nil,
        boundary: Boundary = .live
    ) async -> Transcription {
        let localeIDs = LanguageDetection.fileProbeLocales(
            requested: language,
            last: UserDefaults.standard.string(forKey: "lastSpeechLocale"))
        // Unreachable with LanguageDetection's non-empty defaults; keep the
        // old silent no-op rather than inventing an install error.
        guard !localeIDs.isEmpty else {
            return Transcription(outcome: .completed(localeID: language), language: nil)
        }
        var choice = await chooseLocale(
            candidates: localeIDs, micURL: micURL, systemURL: systemURL, boundary: boundary)
        var localeID = choice.localeID
        var locale = Locale(identifier: localeID)
        do {
            try await boundary.installModel(locale)
        } catch {
            log.error(
                "model installation failed for locale \(localeID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return Transcription(outcome: .failed(.modelInstall(localeID: localeID)), language: nil)
        }
        let vocabTerms = vocabulary ?? Glossary.current()
        let activeChannels = [(micURL, AudioChannel.mic), (systemURL, AudioChannel.system)]
            .filter { hasAudioToTranscribe(at: $0.0) }
        var (failedChannels, collectedSegments) = await runChannelPass(
            activeChannels: activeChannels,
            locale: locale,
            meetingID: meetingID,
            database: database,
            vocabulary: vocabTerms,
            onChannel: onChannel,
            onProgress: onProgress,
            boundary: boundary)

        // Post-transcription sanity check: if auto-detection still guessed the
        // wrong locale (e.g. short ambiguous start, or Apple's es-ES model
        // outputting broken English subwords), automatically recover once into
        // the dominant configured language when its model is already installed.
        if language == "auto", localeIDs.count > 1, !collectedSegments.isEmpty {
            let sample = collectedSegments
                .prefix(40)
                .map(\.text)
                .joined(separator: " ")
            if let betterLocale = LanguageDetection.detectedMismatchLocale(
                transcriptSample: sample,
                chosenLocale: localeID,
                candidates: localeIDs),
                await boundary.isInstalled(Locale(identifier: betterLocale))
            {
                log.warning(
                    "transcript language mismatch: transcribed with \(localeID, privacy: .public) but text reads as \(betterLocale, privacy: .public); re-transcribing once"
                )
                let better = Locale(identifier: betterLocale)
                if (try? await boundary.installModel(better)) != nil {
                    localeID = betterLocale
                    locale = better
                    choice = LocaleChoice(localeID: betterLocale, probed: true)
                    (failedChannels, collectedSegments) = await runChannelPass(
                        activeChannels: activeChannels,
                        locale: locale,
                        meetingID: meetingID,
                        database: database,
                        vocabulary: vocabTerms,
                        onChannel: onChannel,
                        onProgress: onProgress,
                        boundary: boundary)
                }
            }
        }

        // Only a probe of real speech may steer the next meeting's guess, even
        // when channel analysis failed. A model-install failure returns above
        // and leaves the previous hint intact.
        if choice.probed {
            UserDefaults.standard.set(localeID, forKey: "lastSpeechLocale")
        }
        let known = choice.probed || localeIDs.count == 1 ? localeID : nil
        guard failedChannels.isEmpty else {
            return Transcription(
                outcome: .failed(.channels(failedChannels, localeID: localeID)), language: known)
        }
        return Transcription(outcome: .completed(localeID: localeID), language: known)
    }

    private static func runChannelPass(
        activeChannels: [(URL, AudioChannel)],
        locale: Locale,
        meetingID: String,
        database: AppDatabase,
        vocabulary: [String],
        onChannel: @Sendable (AudioChannel) async -> Void,
        onProgress: @escaping @Sendable (AudioChannel, Double) async -> Void,
        boundary: Boundary
    ) async -> (failed: [AudioChannel], segments: [TranscriptSegment]) {
        var failedChannels: [AudioChannel] = []
        var collected: [TranscriptSegment] = []
        for (index, (url, channel)) in activeChannels.enumerated() {
            await onChannel(channel)
            await onProgress(channel, 0)
            let keepWarm = index + 1 < activeChannels.count
            do {
                let segments = try await boundary.analyzeChannel(
                    ChannelAnalysis(
                        url: url,
                        channel: channel,
                        locale: locale,
                        meetingID: meetingID,
                        keepModelWarm: keepWarm,
                        vocabulary: vocabulary,
                        onProgress: { fraction in
                            await onProgress(channel, fraction)
                        }))
                await onProgress(channel, 1)
                try database.replaceSegments(meetingID: meetingID, channel: channel, with: segments)
                collected.append(contentsOf: segments)
            } catch {
                log.error(
                    "\(channel.rawValue, privacy: .public) channel analysis failed for meeting \(meetingID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                failedChannels.append(channel)
            }
        }
        return (failedChannels, collected)
    }

    /// A missing or near-empty file means "no audio to transcribe", not a
    /// failure — that distinction is what keeps a silent meeting (full-length
    /// files, zero segments) from being reported as an error.
    private static func hasAudioToTranscribe(at url: URL) -> Bool {
        let path = url.path
        guard FileManager.default.isReadableFile(atPath: path) else { return false }
        let size =
            (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?
            .int64Value ?? 0
        return size > 2048
    }

    private static func chooseLocale(
        candidates: [String], micURL: URL, systemURL: URL, boundary: Boundary
    ) async -> LocaleChoice {
        let fallback = LocaleChoice(localeID: candidates[0], probed: false)
        var installed: Set<String> = []
        for localeID in candidates.dropFirst() {
            if await boundary.isInstalled(Locale(identifier: localeID)) {
                installed.insert(localeID)
            }
        }
        let probed = LanguageDetection.probeCandidates(candidates, installed: installed)
        guard probed.count > 1 else { return fallback }

        let systemSample = speechChunks(from: systemURL)
        let micSample = speechChunks(from: micURL)
        // Prefer whichever channel actually carries more speech energy/frames
        // first, and if that yields < 40 characters (e.g. short "OK." backchannels),
        // probe the second channel as well and merge the texts + weighted confidence.
        let orderedSamples: [[AudioChunk]]
        switch (micSample, systemSample) {
        case (let mic?, let sys?):
            orderedSamples = totalDuration(of: sys) >= totalDuration(of: mic)
                ? [sys, mic] : [mic, sys]
        case (let mic?, nil):
            orderedSamples = [mic]
        case (nil, let sys?):
            orderedSamples = [sys]
        case (nil, nil):
            return fallback
        }

        var mergedByLocale: [String: LocaleProbe] = [:]
        for sample in orderedSamples {
            var passResults: [LanguageProbeResult] = []
            for localeID in probed {
                do {
                    try await boundary.installModel(Locale(identifier: localeID))
                    let result = try await probe(localeID: localeID, chunks: sample)
                    passResults.append(result)
                    var acc = mergedByLocale[localeID] ?? LocaleProbe()
                    if !result.text.isEmpty {
                        acc.register(
                            text: result.text,
                            confidence: result.confidence > 0 ? result.confidence : nil,
                            isFinal: true)
                    }
                    mergedByLocale[localeID] = acc
                } catch {
                    continue
                }
            }
            let maxChars = passResults.map(\.text.count).max() ?? 0
            if maxChars >= minConfidentProbeChars,
                let decided = LanguageDetection.decide(passResults, force: false)
            {
                return LocaleChoice(localeID: decided, probed: true)
            }
        }

        let combined = probed.compactMap { id -> LanguageProbeResult? in
            guard let acc = mergedByLocale[id] else { return nil }
            return LanguageProbeResult(
                localeID: id, text: acc.finalsText, confidence: acc.averageConfidence)
        }
        guard let decided = LanguageDetection.decide(combined, force: true) else { return fallback }
        return LocaleChoice(localeID: decided, probed: true)
    }

    private static func totalDuration(of chunks: [AudioChunk]) -> Double {
        chunks.reduce(0) { sum, chunk in
            let rate = chunk.buffer.format.sampleRate
            return sum + (rate > 0 ? Double(chunk.buffer.frameLength) / rate : 0)
        }
    }

    private static func probe(localeID: String, chunks: [AudioChunk]) async throws
        -> LanguageProbeResult
    {
        let accumulator = Mutex(LocaleProbe())
        let stream = AsyncStream<AudioChunk> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        try await transcribeChannel(
            channel: .mic,
            locale: Locale(identifier: localeID),
            chunks: stream,
            delivery: .batch
        ) { update in
            accumulator.withLock {
                $0.register(
                    text: update.text,
                    confidence: update.confidence,
                    isFinal: update.isFinal)
            }
        }
        return accumulator.withLock {
            LanguageProbeResult(
                localeID: localeID,
                text: $0.finalsText,
                confidence: $0.averageConfidence)
        }
    }

    /// Up to `probeDurationSeconds` of real speech found in the first
    /// `probeSearchSeconds` of the file, or nil when it has none. Filters at a
    /// voice-activity level first so mic room tone doesn't consume the budget,
    /// falling back to a lower threshold for quiet recordings.
    private static func speechChunks(from url: URL) -> [AudioChunk]? {
        if let loud = extractSpeechChunks(from: url, threshold: probeSpeechThreshold),
            totalDuration(of: loud) >= 2.0
        {
            return loud
        }
        return extractSpeechChunks(from: url, threshold: probeQuietThreshold)
    }

    private static func extractSpeechChunks(from url: URL, threshold: Float) -> [AudioChunk]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        var gate = SpeechGate(threshold: threshold, hangover: 0.45)
        var searchLeft = AVAudioFramePosition(format.sampleRate * probeSearchSeconds)
        var speechLeft = AVAudioFramePosition(format.sampleRate * probeDurationSeconds)
        guard
            let scratch = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: probeFramesPerChunk)
        else { return nil }
        var chunks: [AudioChunk] = []
        while searchLeft > 0, speechLeft > 0 {
            scratch.frameLength = 0
            guard
                (try? file.read(into: scratch, frameCount: probeFramesPerChunk)) != nil,
                scratch.frameLength > 0
            else { break }
            searchLeft -= AVAudioFramePosition(scratch.frameLength)
            let probeChunk = AudioChunk(buffer: scratch, startSeconds: nil)
            guard gate.admits(probeChunk), let copy = scratch.deepCopy() else { continue }
            chunks.append(AudioChunk(buffer: copy, startSeconds: nil))
            speechLeft -= AVAudioFramePosition(copy.frameLength)
        }
        return chunks.isEmpty ? nil : chunks
    }

    /// The channel's final results as segments, emitting throttled progress.
    private static func collectFinals(
        of transcriber: SpeechTranscriber,
        _ analysis: ChannelAnalysis,
        totalDuration: Double
    ) async throws -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var lastReported: Double = 0
        for try await result in transcriber.results {
            let text = String(result.text.characters)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, result.isFinal else { continue }
            let start = result.range.start.seconds
            let end = result.range.end.seconds
            if totalDuration > 0, end.isFinite, let onProgress = analysis.onProgress {
                let fraction = min(0.99, max(0, end / totalDuration))
                if fraction - lastReported >= 0.01 {
                    lastReported = fraction
                    await onProgress(fraction)
                }
            }
            let segment = TranscriptSegment.new(
                meetingID: analysis.meetingID,
                channel: analysis.channel,
                speaker: analysis.channel == .mic ? "Me" : "Them",
                text: text,
                startSeconds: start.isFinite ? start : 0,
                endSeconds: end.isFinite ? end : (start.isFinite ? start : 0),
                isFinal: true,
                words: TranscriptWords.from(result.text))
            segments.append(segment)
        }
        return segments
    }

    /// Live per-channel analysis: open the recording, run the SpeechAnalyzer,
    /// return its final segments. Throws on any analyzer error so the caller
    /// can report it; a zero-length file is simply "no audio", not an error.
    private static func analyze(_ analysis: ChannelAnalysis) async throws -> [TranscriptSegment] {
        let file = try AVAudioFile(forReading: analysis.url)
        guard file.length > 0 else { return [] }
        let sampleRate = file.processingFormat.sampleRate
        let totalDuration = sampleRate > 0 ? Double(file.length) / sampleRate : 0
        let transcriber = SpeechTranscriber(
            locale: analysis.locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(
                priority: .utility,
                modelRetention: analysis.keepModelWarm ? .lingering : .whileInUse))
        if !analysis.vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = analysis.vocabulary
            try? await analyzer.setContext(context)
        }
        let resultsTask = Task {
            try await collectFinals(of: transcriber, analysis, totalDuration: totalDuration)
        }
        // Every exit path must wind the analyzer down (finalize or cancel) and
        // join the results pump. A stranded task or lingering analyzer —
        // modelRetention is .lingering — would bleed into the next channel's
        // analysis. The SpeechAnalyzer itself is a framework boundary: these
        // calls run against the real SDK, with no deterministic fake, which is
        // why the failure contract is tested through Boundary.analyzeChannel.
        var analyzerFinished = false
        do {
            // analyzeSequence returns the last sample time it analyzed, or
            // nil when no audio ran. Finalize through it when present; with
            // nil there is nothing to finalize, so cancelAndFinishNow winds
            // the analyzer down instead.
            let lastSampleTime = try await analyzer.analyzeSequence(from: file)
            if let lastSampleTime {
                try await analyzer.finalizeAndFinish(through: lastSampleTime)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            analyzerFinished = true
            // A throw here means the results stream itself broke mid-meeting;
            // surfacing it marks the channel failed instead of replacing its
            // transcript with a partial one.
            return try await resultsTask.value
        } catch {
            if !analyzerFinished {
                await analyzer.cancelAndFinishNow()
            }
            resultsTask.cancel()
            // Join the pump before returning so a thrown channel can't carry
            // it into the next channel's analysis; its error is already
            // represented by the rethrow.
            _ = try? await resultsTask.value
            throw error
        }
    }
}
