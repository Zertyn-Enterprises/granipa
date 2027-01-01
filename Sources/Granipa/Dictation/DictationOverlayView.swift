import SwiftUI

struct DictationOverlayView: View {
    static let size = CGSize(width: 440, height: 132)
    @Environment(DictationController.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLive: Bool {
        dictation.phase == .listening || dictation.phase == .preparing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header.frame(height: 22)

            words
                .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42, alignment: .topLeading)

            DictationOverlayWaveform(
                dictation: dictation,
                isActive: isLive,
                reduceMotion: reduceMotion)
            .frame(height: 28)
        }
        .padding(14)
        .frame(width: Self.size.width, height: Self.size.height)
        .capturePanelSurface()
        .animation(
            reduceMotion ? nil : .easeOut(duration: Theme.motionNormal),
            value: dictation.phase)
    }

    @ViewBuilder
    private var words: some View {
        let text = Text(dictation.bodyText)
            .font(.system(size: 15.5, weight: .medium))
            .foregroundStyle(textColor)
        if case .failed = dictation.phase {
            text.lineLimit(2).minimumScaleFactor(0.8)
        } else {
            LastLines(text: text, lines: 2)
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)

            // Nothing while it fades out.
            Text(dictation.phase == .idle ? "" : dictation.statusTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)

            if let hint = dictation.finishHint {
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }

            Spacer(minLength: 8)
            // The only one that sends the voice out of this Mac.
            if dictation.engineID == .muse {
                Text("Muse")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
            }
            trailingAction
        }
    }

    @ViewBuilder
    private var trailingAction: some View {
        let actions = DictationOverlayAction.available(
            for: dictation.phase, retryable: dictation.lastFailureRetryable)
        HStack(spacing: 8) {
            if actions.contains(.retry) {
                Button("Retry") {
                    dictation.retry()
                }
                .font(.system(size: 12, weight: .semibold))
                .granipaPrimaryControl()
            }
            if actions.contains(.cancel) || actions.contains(.dismiss) {
                Button {
                    dictation.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Theme.fillSubtle, in: Circle())
                }
                .buttonStyle(.plain)
                .help(actions.contains(.cancel) ? "Cancel (Esc)" : "Dismiss")
                .accessibilityLabel(actions.contains(.cancel) ? "Cancel" : "Dismiss")
            }
        }
    }

    private var textColor: Color {
        dictation.preview.isEmpty ? Theme.textSecondary : Theme.textPrimary
    }

    private var dotColor: Color {
        switch dictation.phase {
        case .preparing: Theme.statusLoading
        case .listening: Theme.statusListening
        case .processing: Theme.statusProcessing
        case .done: Theme.statusDone
        case .failed: Theme.statusFailed
        case .idle: Theme.textTertiary
        }
    }
}

/// What a dictation says of itself, the same in the floating panel and beside
/// the Dictation page.
extension DictationController {
    var statusTitle: String {
        switch phase {
        case .preparing: "Preparing"
        case .listening: "Listening"
        case .processing: isRewriting ? "Rewriting" : "Finishing"
        case .done: lastCommitWasPasted ? "Pasted" : "Copied"
        case .failed: "Needs attention"
        case .idle: "Dictation off"
        }
    }

    /// The words heard so far or, until there are any, what it is doing.
    var bodyText: String {
        if case .failed(let message) = phase { return message }
        if !preview.isEmpty { return preview }
        switch phase {
        case .preparing: return "Getting the microphone ready…"
        case .listening: return "Speak now"
        case .processing: return "Writing down what you said…"
        case .done, .failed, .idle: return ""
        }
    }

    /// How to finish, in sight for as long as it listens.
    var finishHint: String? {
        Self.finishHint(phase: phase, isToggle: isToggle, shortcut: Self.shortcutLabel)
    }

    static func finishHint(phase: DictationPhase, isToggle: Bool, shortcut: String) -> String? {
        guard phase == .listening else { return nil }
        return isToggle ? "Press \(shortcut) to finish" : "Let go of \(shortcut) to finish"
    }
}

/// Isolates 12.5 Hz waveform observation from overlay header and preview text.
private struct DictationOverlayWaveform: View {
    let dictation: DictationController
    let isActive: Bool
    let reduceMotion: Bool

    var body: some View {
        VoiceWaveform(
            samples: dictation.waveform,
            isActive: isActive,
            reduceMotion: reduceMotion)
    }
}

private struct VoiceWaveform: View {
    private static let pointCount = 72
    private static let edgeEnvelopes: [CGFloat] = (0..<pointCount).map { point in
        let progress = CGFloat(point) / CGFloat(pointCount - 1)
        return pow(sin(.pi * progress), 0.42)
    }

    let samples: [Float]
    let isActive: Bool
    let reduceMotion: Bool

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: reduceMotion ? nil : 1.0 / 30.0,
                paused: reduceMotion || !isActive)
        ) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate * 5.5
            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) {
                context, size in
                let path = waveformPath(in: size, phase: phase)
                context.fill(
                    path,
                    with: .color(isActive ? Theme.accent.opacity(0.88) : Color.white.opacity(0.32)))
            }
        }
        .opacity(isActive ? 1 : 0.34)
    }

    private func waveformPath(in size: CGSize, phase: Double) -> Path {
        let values = samples.isEmpty ? [Float.zero] : samples
        let pointCount = Self.pointCount
        let envelopes = Self.edgeEnvelopes
        let centerY = size.height / 2
        var upper: [CGPoint] = []
        var lower: [CGPoint] = []
        upper.reserveCapacity(pointCount)
        lower.reserveCapacity(pointCount)

        for point in 0..<pointCount {
            let progress = CGFloat(point) / CGFloat(pointCount - 1)
            let samplePosition = progress * CGFloat(values.count - 1)
            let lowerIndex = min(Int(samplePosition), values.count - 1)
            let upperIndex = min(lowerIndex + 1, values.count - 1)
            let fraction = samplePosition - CGFloat(lowerIndex)
            let sample = CGFloat(values[lowerIndex])
                + (CGFloat(values[upperIndex]) - CGFloat(values[lowerIndex])) * fraction
            let edgeEnvelope = envelopes[point]
            let motion = 0.76 + 0.24 * sin(progress * .pi * 12 - phase)
            let amplitude = edgeEnvelope * motion * (1.5 + sample * (size.height * 0.46))
            let drift = sin(progress * .pi * 2 + phase * 0.18) * 0.7
            let x = progress * size.width
            upper.append(CGPoint(x: x, y: centerY + drift - amplitude))
            lower.append(CGPoint(x: x, y: centerY + drift + amplitude))
        }

        var path = Path()
        if let first = upper.first {
            path.move(to: first)
            for point in upper.dropFirst() { path.addLine(to: point) }
            for point in lower.reversed() { path.addLine(to: point) }
            path.closeSubpath()
        }
        return path
    }
}

enum DictationOverlayAction: Equatable {
    case cancel, retry, dismiss

    /// A retryable failure stays on screen until acted on, so it must be
    /// closable too — an accidental press otherwise leaves only Retry.
    static func available(for phase: DictationPhase, retryable: Bool) -> [Self] {
        switch phase {
        case .preparing, .listening: [.cancel]
        case .failed where retryable: [.retry, .dismiss]
        default: []
        }
    }
}
