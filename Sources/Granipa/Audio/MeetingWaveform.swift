import AVFoundation
import Accelerate
import Foundation

private final class WaveformBox: NSObject {
    let peaks: [Float]
    init(_ peaks: [Float]) { self.peaks = peaks }
}

private final class WaveformCache: @unchecked Sendable {
    static let shared = WaveformCache()
    private let cache: NSCache<NSString, WaveformBox> = {
        let c = NSCache<NSString, WaveformBox>()
        c.countLimit = 64
        return c
    }()

    func get(_ key: String) -> [Float]? {
        cache.object(forKey: key as NSString)?.peaks
    }

    func set(_ peaks: [Float], for key: String) {
        cache.setObject(WaveformBox(peaks), forKey: key as NSString)
    }
}

enum MeetingWaveform {
    static let barCount = 128
    static let windowFrames: AVAudioFrameCount = 2_048

    /// Bars spread across each file's own length, and a track can end early
    /// (system audio stops before the meeting does), so each track is mapped
    /// onto the longest track's timeline; the louder bar is what was heard.
    static func combined(_ tracks: [(peaks: [Float], duration: TimeInterval)]) -> [Float]? {
        guard let longest = tracks.map(\.duration).max(), longest > 0,
            let bars = tracks.map(\.peaks.count).max(), bars > 0
        else { return nil }
        return (0..<bars).map { bar in
            let time = (Double(bar) + 0.5) / Double(bars) * longest
            return tracks.map { track -> Float in
                guard time < track.duration, !track.peaks.isEmpty else { return 0 }
                let index = Int(time / track.duration * Double(track.peaks.count))
                return track.peaks[min(index, track.peaks.count - 1)]
            }.max() ?? 0
        }
    }

    static func duration(url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0
        else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    /// Peak envelope sampled in a bounded number of windows, SIMD-accelerated
    /// and cached by file path + size + modification timestamp. Returns nil
    /// when the file is missing, unreadable, empty, or cancelled.
    static func decode(url: URL, barCount: Int = barCount) -> [Float]? {
        let bars = max(1, barCount)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            !isDirectory.boolValue
        else {
            return nil
        }

        let cacheKey: String?
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? NSNumber,
            let modified = attrs[.modificationDate] as? Date
        {
            let key = "\(url.path)|\(size.int64Value)|\(modified.timeIntervalSinceReferenceDate)|\(bars)"
            if let cached = WaveformCache.shared.get(key) {
                return cached
            }
            cacheKey = key
        } else {
            cacheKey = nil
        }

        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let total = file.length
            guard total > 0 else { return nil }
            let window = AVAudioFrameCount(min(Int64(windowFrames), total))
            guard window > 0,
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: window)
            else {
                return nil
            }

            var peaks = [Float](repeating: 0, count: bars)
            let channels = Int(format.channelCount)
            var decodedAny = false
            for bar in 0..<bars {
                if Task.isCancelled { return nil }
                let position = Int64(bar) * total / Int64(bars)
                let remaining = total - position
                guard remaining > 0 else { break }
                file.framePosition = position
                let toRead = AVAudioFrameCount(min(Int64(window), remaining))
                do {
                    try file.read(into: buffer, frameCount: toRead)
                } catch {
                    // Variable-frame AAC padding near EOF can throw on the last
                    // bar; preserve all earlier decoded bars instead of failing.
                    if decodedAny { break }
                    throw error
                }
                let length = Int(buffer.frameLength)
                guard length > 0, let samples = buffer.floatChannelData else { continue }
                decodedAny = true
                var peak: Float = 0
                let count = vDSP_Length(length)
                if format.isInterleaved {
                    let base = samples[0]
                    let stride = vDSP_Stride(max(1, channels))
                    for channel in 0..<channels {
                        var channelPeak: Float = 0
                        vDSP_maxmgv(base + channel, stride, &channelPeak, count)
                        peak = max(peak, channelPeak)
                    }
                } else {
                    for channel in 0..<channels {
                        var channelPeak: Float = 0
                        vDSP_maxmgv(samples[channel], 1, &channelPeak, count)
                        peak = max(peak, channelPeak)
                    }
                }
                peaks[bar] = min(1, peak.isFinite ? peak : 0)
            }
            if let cacheKey {
                WaveformCache.shared.set(peaks, for: cacheKey)
            }
            return peaks
        } catch {
            return nil
        }
    }
}
