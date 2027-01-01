import Foundation
import Observation

@MainActor
@Observable
final class TranscriptionCoordinator {
    enum Phase: Equatable {
        case preparing
        case live
        case finishing
        case done
        case failed(String)
    }

    private(set) var phase: Phase = .preparing
    /// The last thing said by anyone, still arriving or final.
    private(set) var lastSaid: SpokenLine?
    private(set) var liveSegments: [TranscriptSegment] = []
    private(set) var detectedLocale: String?
    private(set) var systemUsedMuse = false
    private(set) var systemWarning: String?

    let meetingID: String
    private let requestedLanguage: String
    private let database: AppDatabase
    private let micChunks: AsyncStream<AudioChunk>
    private let systemChunks: AsyncStream<AudioChunk>
    @ObservationIgnored private var channelTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var probeContinuations: [String: [AsyncStream<AudioChunk>.Continuation]] = [:]
    @ObservationIgnored private var probes: [String: LocaleProbe] = [:]
    @ObservationIgnored private var pendingFinals: [String: [TranscriptSegment]] = [:]
    @ObservationIgnored private var probeLocales: [String] = []
    @ObservationIgnored private var failedProbes: Set<String> = []
    @ObservationIgnored private var systemSpeechText = ""
    @ObservationIgnored private let micFan = ChunkFan()
    @ObservationIgnored private let systemFan = ChunkFan()
    @ObservationIgnored private var pumpsStarted = false
    @ObservationIgnored private let volatileMailbox = VolatileMailbox()
    @ObservationIgnored private var said = LastSaid()
    @ObservationIgnored private var volatileFlush: Task<Void, Never>?
    @ObservationIgnored private var systemASRStarted = false
    @ObservationIgnored private var pendingSystemStreams: [String: AsyncStream<AudioChunk>] = [:]
    @ObservationIgnored private var useMuseForAttempt = false
    @ObservationIgnored private var attemptGeneration = 0
    @ObservationIgnored private var isFinishing = false

    private var isAuto: Bool { requestedLanguage == "auto" }
    private var effectiveLocale: String? { isAuto ? detectedLocale : requestedLanguage }

    init(meetingID: String, language: String, session: RecordingSession, database: AppDatabase) {
        self.meetingID = meetingID
        self.requestedLanguage = language
        self.database = database
        self.micChunks = session.micChunks
        self.systemChunks = session.systemChunks
    }

    #if DEBUG
    @ObservationIgnored private var isRehearsed = false

    /// An invented recording has no model hearing it: what it shows is set by hand.
    func rehearse(
        _ phase: Phase, segments: [TranscriptSegment] = [], mic: String = "", system: String = "",
        warning: String? = nil
    ) {
        isRehearsed = true
        self.phase = phase
        liveSegments = segments
        showLastFinal()
        var end = said.line?.endSeconds ?? 0
        for (channel, text) in [(AudioChannel.system, system), (.mic, mic)] where !text.isEmpty {
            end += 1
            lastSaid = SpokenLine(
                channel: channel, speaker: channel.defaultSpeaker, text: text, endSeconds: end, isFinal: false)
        }
        systemWarning = warning
    }
    #endif

    func start(adoptedLocale: String? = nil) {
        #if DEBUG
        if isRehearsed { return rehearse(.live) }
        #endif
        let locales: [String]
        if let adoptedLocale {
            locales = [adoptedLocale]
        } else {
            locales = LanguageDetection.startLocales(
                requested: requestedLanguage,
                last: UserDefaults.standard.string(forKey: "lastSpeechLocale"))
        }
        probeLocales = locales
        attemptGeneration += 1
        let attempt = attemptGeneration
        let task = Task {
            do {
                // Model install and SpeechTranscriber setup must not run on the
                // main actor — otherwise Record freezes the UI (Not Responding).
                try await Task.detached(priority: .medium) {
                    for localeID in locales {
                        try Task.checkCancellation()
                        try await SpeechModels.ensureInstalled(
                            locale: Locale(identifier: localeID))
                    }
                }.value
            } catch is CancellationError {
                return
            } catch {
                guard !isFinishing, attempt == attemptGeneration else { return }
                phase = .failed(error.localizedDescription)
                return
            }
            guard !isFinishing, attempt == attemptGeneration else { return }
            phase = .live
            startPumpsIfNeeded()
            startVolatileFlushLoop()
            if let adoptedLocale {
                // Re-prime a locale a previous attempt had already decided on,
                // so relaunched channels filter through the decided path.
                adopt(locale: adoptedLocale, persistToMeeting: true)
            } else if isAuto, locales.count == 1 {
                // Single-locale live mode cannot probe alternate languages;
                // route segments through the decided path without overwriting
                // `meeting.language = "auto"` so "Transcribe again" still probes.
                adopt(locale: locales[0], persistToMeeting: false)
            }
            startLiveChannels(locales: locales, attempt: attempt)
        }
        channelTasks.append(task)
    }

    /// Relaunch a failed attempt (model download, unsupported locale, dead
    /// probes). The channel pumps survive across attempts and the fan hands
    /// out fresh consumer streams, so the single-consumer session streams are
    /// never subscribed twice.
    func retryIfFailed() {
        guard case .failed = phase, !isFinishing else { return }
        let adopted = detectedLocale
        detectedLocale = nil
        failedProbes = []
        probes = [:]
        pendingFinals = [:]
        systemASRStarted = false
        systemUsedMuse = false
        systemWarning = nil
        showLastFinal()
        finishAllProbes()
        phase = .preparing
        start(adoptedLocale: adopted)
    }

    /// The session streams are single-consumer and die with their first
    /// subscriber, so a persistent pump per channel feeds a fan that hands
    /// out fresh streams to each attempt's transcribers.
    private func startPumpsIfNeeded() {
        guard !pumpsStarted else { return }
        pumpsStarted = true
        let micFan = self.micFan
        let systemFan = self.systemFan
        let micChunks = self.micChunks
        let systemChunks = self.systemChunks
        channelTasks.append(Task.detached(priority: .medium) {
            for await chunk in micChunks {
                micFan.yield(chunk)
            }
            micFan.finish()
        })
        channelTasks.append(Task.detached(priority: .medium) {
            for await chunk in systemChunks {
                systemFan.yield(chunk)
            }
            systemFan.finish()
        })
    }

    func finishAndWait() async {
        isFinishing = true
        if phase == .live || phase == .preparing {
            phase = .finishing
        }
        volatileFlush?.cancel()
        volatileFlush = nil
        volatileMailbox.reset()
        if !pumpsStarted {
            micFan.finish()
            systemFan.finish()
        }
        decideIfNeeded(force: true)
        // Channel tasks can be appended while we await (model install finishing
        // just as the meeting stops), so index instead of iterating a snapshot.
        var index = 0
        while index < channelTasks.count {
            await channelTasks[index].value
            index += 1
        }
        decideIfNeeded(force: true)
        showLastFinal()
        if case .failed = phase {} else {
            phase = .done
        }
    }

    /// Mic analyzer first. The system analyzer waits until the mic model is
    /// loaded — two prepareToAnalyze at Record pegged the CPU and froze the UI.
    private func startLiveChannels(locales: [String], attempt: Int) {
        let micStreams = subscribe(.mic, locales: locales)
        let usesMuse = MeetingASRPolicy.usesMuseForSystem()
        useMuseForAttempt = usesMuse
        if !usesMuse {
            pendingSystemStreams = subscribe(.system, locales: locales)
        }
        let systemOnce = OnceFlag { [weak self] in
            Task { @MainActor in
                self?.launchSystem(locales: locales, attempt: attempt)
            }
        }
        for localeID in locales {
            if let stream = micStreams[localeID] {
                launch(
                    channel: .mic,
                    localeID: localeID,
                    chunks: stream,
                    onReady: { systemOnce.fire() })
            }
        }
    }

    private func launchSystem(locales: [String], attempt: Int) {
        guard !isFinishing, attempt == attemptGeneration, !systemASRStarted else { return }
        systemASRStarted = true
        if useMuseForAttempt {
            systemUsedMuse = true
            startMuseSystem(attempt: attempt)
            return
        }
        let streams = pendingSystemStreams
        pendingSystemStreams = [:]
        for localeID in locales {
            if let stream = streams[localeID] {
                launch(channel: .system, localeID: localeID, chunks: stream)
            }
        }
    }

    private func subscribe(_ channel: AudioChannel, locales: [String]) -> [String: AsyncStream<
        AudioChunk
    >] {
        var streams: [String: AsyncStream<AudioChunk>] = [:]
        for localeID in locales {
            let (stream, continuation) = fan(for: channel).subscribe()
            streams[localeID] = stream
            probeContinuations[localeID, default: []].append(continuation)
        }
        return streams
    }

    private func startChannel(_ channel: AudioChannel, locales: [String]) {
        let streams = subscribe(channel, locales: locales)
        for localeID in locales {
            launch(channel: channel, localeID: localeID, chunks: streams[localeID]!)
        }
    }

    private func startVolatileFlushLoop() {
        volatileFlush?.cancel()
        let mailbox = volatileMailbox
        volatileFlush = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80), tolerance: .milliseconds(20))
                guard let self, !Task.isCancelled else { return }
                hear(mailbox.take())
            }
        }
    }

    /// Also with nothing new: the other voice may have been waiting its turn.
    private func hear(_ lines: [SpokenLine]) {
        said.hear(lines, at: .now)
        if lastSaid != said.line { lastSaid = said.line }
    }

    /// Forgets what was still arriving.
    private func showLastFinal() {
        volatileMailbox.reset()
        said = LastSaid()
        hear(liveSegments.max { $0.endSeconds < $1.endSeconds }.map { [SpokenLine($0)] } ?? [])
    }

    private func fan(for channel: AudioChannel) -> ChunkFan {
        channel == .mic ? micFan : systemFan
    }

    private func startMuseSystem(attempt: Int) {
        let requested = requestedLanguage
        let probeLocalesSnapshot = probeLocales
        let task = Task {
            let apiKey = await Task.detached(priority: .utility) {
                KeychainStore.get(account: KeychainStore.museAPIKeyAccount)
            }.value
            guard !isFinishing, attempt == attemptGeneration else { return }
            guard let apiKey else {
                systemUsedMuse = false
                startChannel(.system, locales: probeLocalesSnapshot)
                return
            }
            let biasIDs: [String] = {
                if requested == "auto" {
                    return LanguageDetection.parseProbeLocales(
                        UserDefaults.standard.string(forKey: "probeLocales"))
                }
                return [requested]
            }()
            let keywords = MuseLanguages.keywords(
                from: UserDefaults.standard.string(forKey: "dictationKeywords") ?? "")
            do {
                // Register the Muse continuation so retryIfFailed() tears down
                // the previous WebSocket instead of duplicating streams/billing.
                let (stream, continuation) = systemFan.subscribe()
                probeContinuations["__muse__", default: []].append(continuation)
                let pending = PendingFinalBox()
                let mailbox = volatileMailbox
                try await MuseSystemTranscriber.transcribe(
                    chunks: stream,
                    configuration: .init(
                        apiKey: apiKey,
                        languageBias: MuseLanguages.bias(forLocaleIDs: biasIDs),
                        keywords: keywords),
                    onUpdate: { [weak self] update in
                        if update.isFinal {
                            let applyTask = Task<Void, Never> { @MainActor [weak self] in
                                self?.applySystem(update)
                            }
                            pending.add(applyTask)
                        } else {
                            mailbox.post(SpokenLine(update))
                        }
                    },
                    onStatus: { [weak self] message in
                        Task { @MainActor [weak self] in
                            guard let self, self.attemptGeneration == attempt else { return }
                            self.systemWarning = message
                        }
                    })
                await pending.drain()
            } catch let error as DictationError {
                guard !isFinishing, attempt == attemptGeneration else { return }
                // The transcriber only throws before it starts consuming its
                // fan stream, so the Apple fallback can always subscribe fresh.
                switch error {
                case .museConnect, .museFailed, .audioFormat:
                    systemUsedMuse = false
                    startChannel(.system, locales: probeLocalesSnapshot)
                case .micBusy, .empty, .cancelled:
                    break
                }
            } catch {
                guard !isFinishing, attempt == attemptGeneration else { return }
                // Post-consume failures are reported via onStatus; whatever
                // Muse transcribed before dying stays in the transcript.
                systemWarning = "Them transcription stopped unexpectedly."
            }
        }
        channelTasks.append(task)
    }

    private func launch(
        channel: AudioChannel,
        localeID: String,
        chunks: AsyncStream<AudioChunk>,
        onReady: (@Sendable () -> Void)? = nil
    ) {
        let mailbox = volatileMailbox
        // The mic analyzer prepares first. System audio starts only after that
        // model is ready, then remains gated until remote speech arrives.
        let gating = channel == .system ? SpeechGate() : nil
        let task = Task.detached(priority: .medium) { [weak self] in
            let pending = PendingFinalBox()
            do {
                try await transcribeChannel(
                    channel: channel,
                    locale: Locale(identifier: localeID),
                    chunks: chunks,
                    onReady: onReady,
                    gating: gating
                ) { [weak self] update in
                    if update.isFinal {
                        let coordinator = self
                        let applyTask = Task<Void, Never> { @MainActor in
                            coordinator?.apply(update)
                        }
                        pending.add(applyTask)
                    } else {
                        mailbox.post(SpokenLine(update))
                    }
                }
                await pending.drain()
            } catch {
                await pending.drain()
                onReady?()
                await MainActor.run {
                    self?.channelFailed(localeID: localeID, error: error)
                }
            }
        }
        channelTasks.append(task)
    }

    private func channelFailed(localeID: String, error: Error) {
        if isAuto, detectedLocale == nil {
            failedProbes.insert(localeID)
            let remaining = probeLocales.filter { !failedProbes.contains($0) }
            if remaining.count == 1 {
                adopt(locale: remaining[0])
            } else if remaining.isEmpty {
                phase = .failed(error.localizedDescription)
                finishAllProbes()
            }
        } else if effectiveLocale == nil || effectiveLocale == localeID {
            phase = .failed(error.localizedDescription)
            finishAllProbes()
        }
    }

    private func finishAllProbes() {
        for (_, continuations) in probeContinuations {
            for continuation in continuations {
                continuation.finish()
            }
        }
        probeContinuations = [:]
        pendingSystemStreams = [:]
    }

    /// Muse system channel: locale-independent, so finals feed the language
    /// decision as a hint (the audio is the same the mic probes are guessing
    /// at) and then go straight to the decided path.
    private func applySystem(_ update: LiveTranscriptionUpdate) {
        if update.isFinal, isAuto, detectedLocale == nil {
            systemSpeechText += " " + update.text
            if systemSpeechText.count > 400 {
                systemSpeechText = String(systemSpeechText.suffix(400))
            }
            decideIfNeeded(force: false)
        }
        applyDecided(update)
    }

    private func apply(_ update: LiveTranscriptionUpdate) {
        if let locale = effectiveLocale {
            guard update.localeID == locale else { return }
            applyDecided(update)
            return
        }

        var probe = probes[update.localeID] ?? LocaleProbe()
        probe.register(text: update.text, confidence: update.confidence, isFinal: update.isFinal)
        probes[update.localeID] = probe

        pendingFinals[update.localeID, default: []].append(segment(from: update))
        decideIfNeeded(force: false)
    }

    /// Partials never come this way: they wait in the mailbox.
    private func applyDecided(_ update: LiveTranscriptionUpdate) {
        let segment = segment(from: update)
        do {
            try database.save(segment)
        } catch {
            phase = .failed(error.localizedDescription)
        }
        // Insert in timestamp order (O(1) tail append in the common case).
        if let last = liveSegments.last, segment.startSeconds < last.startSeconds {
            let insertIdx = liveSegments.partitioningIndex { $0.startSeconds > segment.startSeconds }
            liveSegments.insert(segment, at: insertIdx)
        } else {
            liveSegments.append(segment)
        }
        volatileMailbox.clear(update.channel)
        hear([SpokenLine(segment)])
    }

    private func segment(from update: LiveTranscriptionUpdate) -> TranscriptSegment {
        TranscriptSegment.new(
            meetingID: meetingID,
            channel: update.channel,
            speaker: update.speaker ?? update.channel.defaultSpeaker,
            text: update.text,
            startSeconds: update.startSeconds ?? 0,
            endSeconds: update.knownEnd,
            isFinal: true)
    }

    /// Mic finals join whatever system finals (Muse) were already saved and
    /// visible, on one meeting-relative timeline.
    nonisolated static func mergedLiveSegments(
        micFinals: [TranscriptSegment], existing: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        (micFinals + existing.filter { $0.channel == .system })
            .sorted { $0.startSeconds < $1.startSeconds }
    }

    private func decideIfNeeded(force: Bool) {
        guard isAuto, detectedLocale == nil else { return }
        let candidates = probeLocales
            .filter { !failedProbes.contains($0) }
            .map {
                LanguageProbeResult(
                    localeID: $0,
                    text: probes[$0]?.finalsText ?? "",
                    confidence: probes[$0]?.averageConfidence ?? 0)
            }
        guard
            let winner = LanguageDetection.decide(
                candidates, force: force,
                systemHint: systemSpeechText.isEmpty ? nil : systemSpeechText)
        else { return }
        adopt(locale: winner)
    }

    func adopt(locale: String, persistToMeeting: Bool = true) {
        guard detectedLocale == nil else { return }
        detectedLocale = locale
        if persistToMeeting {
            UserDefaults.standard.set(locale, forKey: "lastSpeechLocale")
        }

        let finals = (pendingFinals[locale] ?? []).sorted { $0.startSeconds < $1.startSeconds }
        if !finals.isEmpty {
            do {
                try database.saveSegments(finals)
            } catch {
                phase = .failed("\(finals.count) transcript line(s) could not be saved.")
            }
        }
        // System finals (Muse) may already be saved and visible while the mic
        // probes were still deciding; keep them in the live timeline.
        liveSegments = Self.mergedLiveSegments(micFinals: finals, existing: liveSegments)
        pendingFinals = [:]
        probes = [:]
        showLastFinal()
        systemSpeechText = ""

        for (localeID, continuations) in probeContinuations
        where localeID != locale && localeID != "__muse__" {
            for continuation in continuations {
                continuation.finish()
            }
        }
        probeContinuations = probeContinuations.filter {
            $0.key == locale || $0.key == "__muse__"
        }

        if persistToMeeting,
            var meeting = try? database.fetchMeeting(id: meetingID),
            meeting.language != locale
        {
            meeting.language = locale
            try? database.save(meeting)
        }
    }
}

private final class PendingFinalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []

    func add(_ task: Task<Void, Never>) {
        lock.lock()
        tasks.append(task)
        lock.unlock()
    }

    private func takeBatch() -> [Task<Void, Never>] {
        lock.lock()
        let batch = tasks
        tasks.removeAll(keepingCapacity: false)
        lock.unlock()
        return batch
    }

    func drain() async {
        while true {
            let batch = takeBatch()
            guard !batch.isEmpty else { return }
            for task in batch {
                await task.value
            }
        }
    }
}

/// Re-subscribable fan-out between the single-consumer session streams and
/// per-attempt consumers. Dead consumers (finished or abandoned) drop off
/// via `onTermination` so yield does not buffer PCM into an unread stream.
/// Once finished, late subscriptions immediately return a finished stream so
/// stopping during model install or fallback can never deadlock `finishAndWait`.
final class ChunkFan: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<AudioChunk>.Continuation] = [:]
    private var isFinished = false

    var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return continuations.count
    }

    func subscribe() -> (stream: AsyncStream<AudioChunk>, continuation: AsyncStream<AudioChunk>.Continuation) {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: AudioChunk.self, bufferingPolicy: .bufferingNewest(2_048))
        lock.lock()
        if isFinished {
            lock.unlock()
            continuation.finish()
            return (stream, continuation)
        }
        continuations[id] = continuation
        lock.unlock()
        continuation.onTermination = { [weak self] _ in
            self?.remove(id)
        }
        return (stream, continuation)
    }

    func yield(_ chunk: AudioChunk) {
        lock.lock()
        guard !isFinished, !continuations.isEmpty else {
            lock.unlock()
            return
        }
        if continuations.count == 1, let single = continuations.values.first {
            lock.unlock()
            single.yield(chunk)
            return
        }
        let list = Array(continuations.values)
        lock.unlock()
        for continuation in list {
            continuation.yield(chunk)
        }
    }

    func finish() {
        lock.lock()
        isFinished = true
        let list = Array(continuations.values)
        continuations = [:]
        lock.unlock()
        for continuation in list {
            continuation.finish()
        }
    }

    private func remove(_ id: UUID) {
        lock.lock()
        continuations[id] = nil
        lock.unlock()
    }
}

/// Something said in the meeting, as the captions show it.
struct SpokenLine: Equatable, Sendable {
    let channel: AudioChannel
    let speaker: String
    let text: String
    /// When its last word was said, in the meeting's time.
    let endSeconds: Double
    /// False while its words are still arriving.
    let isFinal: Bool
}

extension SpokenLine {
    init(_ segment: TranscriptSegment) {
        self.init(
            channel: segment.channel, speaker: segment.speaker, text: segment.text,
            endSeconds: segment.endSeconds, isFinal: true)
    }

    init(_ update: LiveTranscriptionUpdate) {
        self.init(
            channel: update.channel, speaker: update.speaker ?? update.channel.defaultSpeaker,
            text: update.text, endSeconds: update.knownEnd, isFinal: update.isFinal)
    }
}

extension LiveTranscriptionUpdate {
    fileprivate var knownEnd: Double { endSeconds ?? startSeconds ?? 0 }
}

extension AudioChannel {
    fileprivate var defaultSpeaker: String { self == .mic ? "Me" : DiarizationService.unnamedSpeaker }
}

/// The last thing said, whoever said it. When both talk at once, the voice in
/// sight stays until it has been quiet for a moment, so they do not take turns
/// at every word.
struct LastSaid {
    static let quiet = Duration.seconds(1)

    private(set) var line: SpokenLine?
    private var latest: [AudioChannel: SpokenLine] = [:]
    /// When the voice in sight last said something more.
    private var heardAt = ContinuousClock.now

    mutating func hear(_ lines: [SpokenLine], at now: ContinuousClock.Instant) {
        for line in lines { latest[line.channel] = line }
        guard let shown = line, let own = latest[shown.channel] else {
            line = latest.values.max { $0.endSeconds < $1.endSeconds }
            heardAt = now
            return
        }
        if own.endSeconds > shown.endSeconds { heardAt = now }
        line = own
        if now - heardAt >= Self.quiet,
            let other = latest.values.first(where: { $0.channel != own.channel }),
            other.endSeconds > own.endSeconds
        {
            line = other
            heardAt = now
        }
    }
}

/// Off-main volatile text. Speech results must not hop to the main actor
/// per hypothesis — that flood froze Record even after coalescing publishes.
final class VolatileMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [AudioChannel: SpokenLine] = [:]

    func post(_ line: SpokenLine) {
        lock.withLock { pending[line.channel] = line }
    }

    func clear(_ channel: AudioChannel) {
        lock.withLock { pending[channel] = nil }
    }

    /// The latest of each channel since the last time.
    func take() -> [SpokenLine] {
        lock.withLock {
            defer { pending = [:] }
            return Array(pending.values)
        }
    }

    func reset() {
        lock.withLock { pending = [:] }
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private let action: @Sendable () -> Void

    init(action: @escaping @Sendable () -> Void) {
        self.action = action
    }

    func fire() {
        lock.lock()
        let shouldRun = !fired
        fired = true
        lock.unlock()
        if shouldRun { action() }
    }
}
