import SwiftUI

enum PlaybackTransport {
    static let ringSize: CGFloat = 44
    static let innerSize: CGFloat = 28

    static func progress(current: TimeInterval, duration: TimeInterval) -> CGFloat {
        guard duration > 0, duration.isFinite, current.isFinite else { return 0 }
        return CGFloat(min(1, max(0, current / duration)))
    }
}

struct MeetingPlaybackBar: View {
    @Environment(AppState.self) private var app
    @Bindable var playback: MeetingPlaybackController
    let meeting: Meeting

    @State private var peaks: [Float]?

    private var isRecordingThisMeeting: Bool {
        app.recorder.isRecording && app.recorder.meetingID == meeting.id
    }

    private var hasAudioPaths: Bool {
        meeting.audioMicPath != nil || meeting.audioSystemPath != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isRecordingThisMeeting {
                RecordingBar(meeting: meeting)
            } else if hasAudioPaths {
                playerRow
                if case .failed(let error) = playback.state {
                    AudioWarningLabel(text: errorLabel(error), icon: "speaker.slash")
                }
            } else {
                RecordingBar(meeting: meeting)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .recessedDeck(cornerRadius: Theme.radiusM)
        .task(id: playback.loadedURLs.map(\.path)) {
            peaks = nil
            let urls = playback.loadedURLs
            guard !urls.isEmpty else { return }
            let decoded = await TaskSupport.runDetached(priority: .utility) {
                MeetingWaveform.combined(
                    urls.compactMap { url in
                        guard let peaks = MeetingWaveform.decode(url: url),
                            let duration = MeetingWaveform.duration(url: url)
                        else { return nil }
                        return (peaks, duration)
                    })
            }
            guard !Task.isCancelled else { return }
            peaks = decoded
        }
    }

    private var playerRow: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false)
            controls(compact: true)
        }
    }

    private func controls(compact: Bool) -> some View {
        let enabled = canControl
        let duration = playback.duration
        let transport = HStack(spacing: 8) {
            skipButton(
                delta: -10, icon: "gobackward.10", label: "Back 10 seconds",
                enabled: enabled && duration > 0)
            PlaybackRingButton(playback: playback, canControl: enabled)
            skipButton(
                delta: 10, icon: "goforward.10", label: "Forward 10 seconds",
                enabled: enabled && duration > 0)
            PlaybackElapsedLabel(playback: playback)

            PlaybackLiveScrubber(
                playback: playback,
                peaks: peaks,
                enabled: duration > 0 && enabled)
            .frame(minWidth: compact ? 80 : 140)
            .layoutPriority(1)

            Text(Self.clock(duration))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 36, alignment: .trailing)
                .accessibilityLabel("Duration \(Self.clock(duration))")
        }

        let extras = HStack(spacing: 6) {
            rateMenu
            if playback.availableSources.count > 1 {
                sourcePicker
            }
        }

        return Group {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    transport
                    extras
                }
            } else {
                HStack(spacing: 12) {
                    transport
                    extras
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func skipButton(delta: TimeInterval, icon: String, label: String, enabled: Bool) -> some View {
        Button {
            let target = min(max(0, playback.currentTime + delta), max(0, playback.duration))
            playback.seek(to: target)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(enabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.45))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 12)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private var rateMenu: some View {
        Menu {
            ForEach(MeetingPlaybackController.rates, id: \.self) { rate in
                Button(rateLabel(rate)) { playback.setRate(rate) }
            }
        } label: {
            Text(rateLabel(playback.rate))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.fillSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Theme.borderSubtle, lineWidth: 1))
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .disabled(!canControl)
        .accessibilityLabel("Playback speed")
        .help("Playback speed")
    }

    private var sourcePicker: some View {
        HStack(spacing: 2) {
            ForEach(playback.availableSources, id: \.self) { source in
                sourceButton(source)
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Theme.borderSubtle, lineWidth: 1))
        .accessibilityLabel("Audio")
        .help("Play both recordings together, or the microphone or system audio alone")
    }

    private func sourceButton(_ source: PlaybackSource) -> some View {
        let active = playback.source == source
        return Button {
            playback.selectSource(source)
        } label: {
            Text(source.title)
                .font(.system(size: 11.5, weight: active ? .medium : .regular))
                .foregroundStyle(active ? Theme.textPrimary : Theme.textTertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    active ? Color.white.opacity(0.10) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var canControl: Bool {
        switch playback.state {
        case .ready, .playing, .paused, .ended: true
        case .idle, .preparing, .failed: false
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return LiveStageFormat.elapsed(0) }
        return LiveStageFormat.elapsed(Int(seconds.rounded(.down)))
    }

    private func rateLabel(_ rate: Float) -> String {
        if rate == 1 { return "1x" }
        if rate == 1.5 { return "1.5x" }
        if rate == 2 { return "2x" }
        return String(format: "%.1fx", rate)
    }

    private func errorLabel(_ error: MeetingPlaybackError) -> String {
        switch error {
        case .missingFile: "Audio file missing"
        case .loadFailed(let message): message
        }
    }
}

struct PlaybackScrubber: View {
    let peaks: [Float]?
    let progress: CGFloat
    var enabled: Bool = true
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let peaks, !peaks.isEmpty {
                    waveform(peaks, size: geo.size)
                } else {
                    Capsule().fill(Theme.fillSubtle).frame(height: 3)
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(3, geo.size.width * progress), height: 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled, geo.size.width > 0 else { return }
                        onSeek(min(1, max(0, value.location.x / geo.size.width)))
                    }
            )
            .accessibilityLabel("Seek")
            .accessibilityValue("\(Int((progress * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                guard enabled else { return }
                let step: CGFloat = 0.05
                switch direction {
                case .increment: onSeek(Double(min(1, progress + step)))
                case .decrement: onSeek(Double(max(0, progress - step)))
                @unknown default: break
                }
            }
        }
        .frame(height: 32)
        .opacity(enabled ? 1 : 0.45)
        .allowsHitTesting(enabled)
    }

    private func waveform(_ peaks: [Float], size: CGSize) -> some View {
        let count = peaks.count
        let step = size.width / CGFloat(max(count, 1))
        let barWidth = max(1.2, step * 0.54)
        let playedX = progress * size.width
        return Canvas { context, _ in
            let center = size.height / 2
            var playedPath = Path()
            var unplayedPath = Path()
            let radius = barWidth / 2
            for index in 0..<count {
                let value = peaks[index]
                let amplitude = max(1.4, CGFloat(value) * size.height * 0.45)
                let x = CGFloat(index) * step + (step - barWidth) / 2
                let rect = CGRect(
                    x: x,
                    y: center - amplitude,
                    width: barWidth,
                    height: amplitude * 2)
                if x + barWidth * 0.5 <= playedX {
                    playedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius))
                } else {
                    unplayedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius))
                }
            }
            context.fill(unplayedPath, with: .color(Color.white.opacity(0.16)))
            context.fill(playedPath, with: .color(Theme.accent))
            if progress > 0 && progress < 1 {
                let hx = max(1, min(size.width - 2, playedX - 0.75))
                let headRect = CGRect(x: hx, y: 2, width: 1.5, height: max(0, size.height - 4))
                context.fill(
                    Path(roundedRect: headRect, cornerRadius: 0.75),
                    with: .color(.white.opacity(0.9)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Isolated 20 Hz clock reader for the circular transport progress ring.
private struct PlaybackRingButton: View {
    let playback: MeetingPlaybackController
    let canControl: Bool

    var body: some View {
        if playback.state == .preparing {
            ZStack {
                Circle()
                    .stroke(Theme.fillSubtle, lineWidth: 2)
                ProgressView()
                    .controlSize(.small)
            }
            .frame(width: 36, height: 36)
            .accessibilityLabel("Preparing audio")
        } else {
            let progress = PlaybackTransport.progress(
                current: playback.currentTime, duration: playback.duration)
            Button {
                playback.togglePlaying()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.08), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            Theme.accent,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.96))
                        .offset(x: playback.isPlaying ? 0 : 0.7)
                        .frame(
                            width: PlaybackTransport.innerSize,
                            height: PlaybackTransport.innerSize)
                        .background(Theme.accent, in: Circle())
                }
                .frame(width: 36, height: 36)
            }
            .buttonStyle(PressFadeButtonStyle())
            .disabled(!canControl)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            .help(playback.isPlaying ? "Pause" : "Play")
        }
    }
}

/// Isolated 20 Hz clock reader for elapsed playback time.
private struct PlaybackElapsedLabel: View {
    let playback: MeetingPlaybackController

    var body: some View {
        let text = MeetingPlaybackBar.clock(playback.currentTime)
        Text(text)
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 36, alignment: .leading)
            .accessibilityLabel("Elapsed \(text)")
    }
}

/// Isolated 20 Hz clock reader for the waveform scrubber.
private struct PlaybackLiveScrubber: View {
    let playback: MeetingPlaybackController
    let peaks: [Float]?
    let enabled: Bool

    var body: some View {
        let progress = PlaybackTransport.progress(
            current: playback.currentTime, duration: playback.duration)
        PlaybackScrubber(
            peaks: peaks,
            progress: progress,
            enabled: enabled
        ) { fraction in
            playback.seek(to: fraction * playback.duration)
        }
    }
}
