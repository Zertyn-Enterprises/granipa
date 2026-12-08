import Foundation
import Synchronization

/// Drops audio-level updates that would only spam the main actor.
final class LevelGate: Sendable {
    private struct State {
        var lastMic: ContinuousClock.Instant?
        var lastSystem: ContinuousClock.Instant?
    }

    private let state = Mutex(State())
    private let minInterval: Duration

    init(minInterval: TimeInterval = 0.25) {
        self.minInterval = .seconds(max(0, minInterval))
    }

    func shouldPublish(_ channel: AudioChannel) -> Bool {
        let now = ContinuousClock.now
        return state.withLock { state in
            let previous = channel == .mic ? state.lastMic : state.lastSystem
            if let previous, now - previous < minInterval {
                return false
            }
            if channel == .mic {
                state.lastMic = now
            } else {
                state.lastSystem = now
            }
            return true
        }
    }
}
