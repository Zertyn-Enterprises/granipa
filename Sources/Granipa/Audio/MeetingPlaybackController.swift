import AVFoundation
import Foundation
import Observation

enum MeetingPlaybackError: Equatable, Sendable {
    case missingFile
    case loadFailed(String)
}

/// What the meeting player plays: both recordings together (what was heard
/// in the room), or one channel alone.
enum PlaybackSource: String, CaseIterable, Sendable {
    case both, mic, system

    var title: String {
        switch self {
        case .both: "Both"
        case .mic: "Mic"
        case .system: "System"
        }
    }
}

enum MeetingPlaybackState: Equatable, Sendable {
    case idle
    /// A file is being opened and prepared off the main actor.
    case preparing
    case ready
    case playing
    case paused
    case ended
    case failed(MeetingPlaybackError)
}

/// Plays a meeting's recordings as one timeline, so the mic and system tracks
/// stay aligned like the meeting itself and it ends with the longest.
///
/// Opening a meeting only reads the tracks' headers, off the main actor. The
/// player is built on the first play, with a quiet mic already raised.
@MainActor
@Observable
final class MeetingPlaybackController {
    static let rates: [Float] = [1, 1.5, 2]

    private(set) var state: MeetingPlaybackState = .idle
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var rate: Float = 1
    private(set) var source: PlaybackSource = .both
    private(set) var availableSources: [PlaybackSource] = []
    private(set) var loadedURLs: [URL] = []

    var isPlaying: Bool { state == .playing }

    /// The source being played: its tracks, and the mic's among them.
    private struct Timeline {
        let composition: AVComposition
        let micTrack: AVCompositionTrack?
    }

    @ObservationIgnored private let isMuted: Bool
    @ObservationIgnored private var timeline: Timeline?
    @ObservationIgnored private var player: AVPlayer?
    /// Worked out on the first play of a meeting and kept while it is loaded:
    /// nil until then, and `.some(nil)` when nothing has to be raised.
    @ObservationIgnored private var raisedVoice: RaisedVoice??
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// Works out the gains of the next minute while a raised voice plays.
    @ObservationIgnored private var lookaheadTask: Task<Void, Never>?
    /// `currentTime` was chosen by the user and the player is not there yet.
    @ObservationIgnored private var needsSeek = false
    @ObservationIgnored private var micPath: String?
    @ObservationIgnored private var systemPath: String?

    /// Muted, it plays just the same and nobody hears it.
    init(isMuted: Bool = Rehearsal.isActive) {
        self.isMuted = isMuted
    }

    func load(micPath: String?, systemPath: String?, preferred: PlaybackSource? = nil) {
        clear()
        self.micPath = micPath
        self.systemPath = systemPath
        availableSources = Self.sources(micPath: micPath, systemPath: systemPath)
        guard let first = availableSources.first else {
            state = .idle
            return
        }
        if let preferred, availableSources.contains(preferred) {
            source = preferred
        } else {
            source = first
        }
        openCurrentSource(resumingAt: 0)
    }

    func play() {
        switch state {
        case .ready, .paused:
            break
        case .ended:
            currentTime = 0
            needsSeek = true
        case .idle, .preparing, .playing, .failed:
            return
        }
        state = .playing
        start()
    }

    func pause() {
        guard state == .playing else { return }
        state = .paused
        if startTask != nil {
            // It may be halfway to `currentTime`.
            needsSeek = true
            stopStart()
        }
        stopTick()
        player?.pause()
    }

    func togglePlaying() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to time: TimeInterval) {
        guard duration > 0, time.isFinite else {
            if currentTime != 0 { currentTime = 0 }
            return
        }
        let clamped = min(max(0, time), duration)
        if currentTime != clamped {
            currentTime = clamped
        }
        needsSeek = true
        if state == .ended, clamped < duration {
            state = .paused
        }
        // Paused, the next play goes there.
        if state == .playing { start() }
    }

    func setRate(_ rate: Float) {
        guard Self.rates.contains(rate) else { return }
        self.rate = rate
        if let player, player.rate != 0 { player.rate = rate }
    }

    func selectSource(_ source: PlaybackSource) {
        guard source != self.source, availableSources.contains(source) else { return }
        let resumeTime = currentTime
        self.source = source
        openCurrentSource(resumingAt: resumeTime)
    }

#if DEBUG
    var isPlayerRunningForTesting: Bool { (player?.rate ?? 0) != 0 }
    /// Nil until the first play builds the player.
    var isPlayerMutedForTesting: Bool? { player?.isMuted }
    var raisesVoiceForTesting: Bool { player?.currentItem?.audioMix != nil }
    var raisedVoiceForTesting: RaisedVoice? { voiceInUse }
    var isWorkingForTesting: Bool {
        startTask != nil || tickTask != nil || lookaheadTask != nil
    }
#endif

    func stopAndRelease() {
        clear()
        micPath = nil
        systemPath = nil
        availableSources = []
        state = .idle
    }

    // MARK: - Opening

    private func openCurrentSource(resumingAt resume: TimeInterval) {
        release()
        let paths: [String?]
        switch source {
        case .both: paths = [micPath, systemPath]
        case .mic: paths = [micPath]
        case .system: paths = [systemPath]
        }
        let present = paths.compactMap { $0 }
        for path in present {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                !isDirectory.boolValue
            else {
                clear()
                state = .failed(.missingFile)
                return
            }
        }
        let urls = present.map { URL(fileURLWithPath: $0) }
        let micURL = source == .system ? nil : urls.first
        state = .preparing
        openTask = Task { [weak self] in
            do {
                let timeline = try await Self.timeline(of: urls, micURL: micURL)
                guard let self, !Task.isCancelled else { return }
                self.timeline = timeline
                self.loadedURLs = urls
                self.duration = timeline.composition.duration.seconds
                self.currentTime = min(resume, self.duration)
                self.needsSeek = true
                self.state = .ready
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(.loadFailed(error.localizedDescription))
            }
        }
    }

    private static func timeline(of urls: [URL], micURL: URL?) async throws -> Timeline {
        let composition = AVMutableComposition()
        var micTrack: AVCompositionTrack?
        for url in urls {
            let asset = AVURLAsset(
                url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                let track = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileReadCorruptFile) }
            try track.insertTimeRange(
                try await source.load(.timeRange), of: source, at: .zero)
            if url == micURL { micTrack = track }
        }
        return Timeline(composition: composition, micTrack: micTrack)
    }

    /// Forgets the open source. Nothing it started can be heard or published
    /// afterwards: its tasks are cancelled and check it after every wait.
    private func release() {
        openTask?.cancel()
        openTask = nil
        stopStart()
        stopTick()
        player?.pause()
        player = nil
        timeline = nil
        needsSeek = false
        duration = 0
    }

    /// Also forgets the meeting, and what the views show of it.
    private func clear() {
        release()
        raisedVoice = nil
        loadedURLs = []
        currentTime = 0
    }

    // MARK: - Playing

    /// Takes the player to `currentTime` and plays. Only one runs at a time:
    /// scrubbing meanwhile moves its target instead of queuing seeks, and
    /// pausing meanwhile keeps it from starting.
    private func start() {
        guard startTask == nil else { return }
        stopTick()
        startTask = Task { [weak self] in
            await self?.reachCurrentTime()
            guard let self, !Task.isCancelled else { return }
            self.startTask = nil
            guard self.state == .playing else { return }
            self.player?.playImmediately(atRate: self.rate)
            self.startTick()
        }
    }

    private func stopStart() {
        startTask?.cancel()
        startTask = nil
    }

    private func reachCurrentTime() async {
        if raisedVoice == nil, source != .system, let micPath {
            let found = await RaisedVoice(
                micURL: URL(fileURLWithPath: micPath),
                systemURL: systemPath.map { URL(fileURLWithPath: $0) })
            guard !Task.isCancelled else { return }
            raisedVoice = .some(found)
        }
        guard let timeline else { return }
        let voice = voiceInUse
        if player == nil {
            let item = AVPlayerItem(asset: timeline.composition)
            if let voice, let track = timeline.micTrack {
                item.audioMix = voice.audioMix(for: track)
            }
            let player = AVPlayer(playerItem: item)
            player.automaticallyWaitsToMinimizeStalling = false
            player.isMuted = isMuted
            self.player = player
        }
        while needsSeek, !Task.isCancelled {
            let target = currentTime
            needsSeek = false
            await voice?.prepare(at: target)
            guard !Task.isCancelled else { return }
            await player?.seek(
                to: CMTime(seconds: target, preferredTimescale: 48_000),
                toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private var voiceInUse: RaisedVoice? {
        source == .system ? nil : raisedVoice ?? nil
    }

    private func stopTick() {
        tickTask?.cancel()
        tickTask = nil
        lookaheadTask?.cancel()
        lookaheadTask = nil
    }

    private func startTick() {
        stopTick()
        tickTask = Task { [weak self] in
            var preparedUntil: TimeInterval = 0
            while let self, !Task.isCancelled, let player = self.player {
                if let error = player.currentItem?.error ?? player.error {
                    self.state = .failed(.loadFailed(error.localizedDescription))
                    self.stopTick()
                    return
                }
                let time = player.currentTime().seconds
                // The player stops by itself at the end of the longest track.
                if player.rate == 0 {
                    let atEnd = time >= self.duration - 0.25
                    self.currentTime = atEnd ? self.duration : time
                    self.state = atEnd ? .ended : .paused
                    self.stopTick()
                    return
                }
                if self.currentTime != time { self.currentTime = time }
                if let voice = self.voiceInUse, time + 30 > preparedUntil {
                    preparedUntil = time + 60
                    self.lookaheadTask?.cancel()
                    self.lookaheadTask = Task { await voice.prepare(at: time, ahead: 60) }
                }
                try? await Task.sleep(for: .milliseconds(50), tolerance: .milliseconds(10))
            }
        }
    }

    private static func sources(micPath: String?, systemPath: String?) -> [PlaybackSource] {
        switch (micPath != nil, systemPath != nil) {
        case (true, true): [.both, .mic, .system]
        case (true, false): [.mic]
        case (false, true): [.system]
        case (false, false): []
        }
    }
}
