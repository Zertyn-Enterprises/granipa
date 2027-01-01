import SwiftUI

extension MeetingPipelinePhase {
    var isLive: Bool {
        switch self {
        case .recording, .finishing, .transcribing, .enhancing, .failed: true
        case .idle, .ready: false
        }
    }

    var label: String {
        switch self {
        case .idle, .ready: ""
        case .recording: "Recording"
        case .finishing: "Finishing the transcript"
        case .transcribing: "Transcribing"
        case .enhancing: "Writing notes"
        case .failed: "Failed"
        }
    }

    var systemImage: String {
        switch self {
        case .idle, .ready: ""
        case .recording: "record.circle"
        case .finishing: "arrow.down.circle"
        case .transcribing: "text.quote"
        case .enhancing: "wand.and.stars"
        case .failed: "xmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .idle, .ready: Theme.textSecondary
        case .recording: Theme.statusListening
        case .finishing: Theme.statusLoading
        case .transcribing, .enhancing: Theme.statusProcessing
        case .failed: Theme.statusFailed
        }
    }
}

struct RecordingTimer: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(Self.elapsed(from: startedAt, to: context.date))
                .monospacedDigit()
        }
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let interval = now.timeIntervalSince(start)
        guard interval.isFinite, interval > 0 else { return LiveStageFormat.elapsed(0) }
        return LiveStageFormat.elapsed(Int(interval))
    }
}

struct AudioWarningLabel: View {
    let text: String
    var icon = "exclamationmark.triangle.fill"

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption2)
            .foregroundStyle(Theme.statusFailed)
    }
}

/// Everything wrong with the recording in progress, one notice each. The same
/// on the page and in the floating panel, so neither can leave one out.
struct RecordingProblems: View {
    let recorder: RecordingEngine
    let live: TranscriptionCoordinator?

    private var failure: String? {
        if case .failed(let message) = live?.phase { return message }
        return nil
    }

    var body: some View {
        if let warning = recorder.micWarning {
            InlineNoticeBanner(icon: "mic.slash", text: warning)
        }
        if let warning = recorder.systemAudioWarning {
            InlineNoticeBanner(icon: "speaker.slash", text: warning)
        }
        if let warning = live?.systemWarning {
            InlineNoticeBanner(icon: "captions.bubble", text: warning)
        }
        if let failure {
            InlineNoticeBanner(
                icon: "captions.bubble", text: Self.noLiveText(failure),
                actionTitle: "Retry", onAction: { live?.retryIfFailed() })
        }
    }

    /// Losing the live text loses nothing of the recording, so it says so first.
    static func noLiveText(_ reason: String) -> String {
        "Still recording, but without live text. \(reason)"
    }
}

/// The one way to stop, wherever the recording shows.
struct StopRecordingButton: View {
    @Environment(AppState.self) private var app
    var compact = false

    var body: some View {
        Button {
            Task { await app.stopRecording() }
        } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .frame(width: 10, height: 10)
                if !compact {
                    Text("Stop").font(.system(size: 13, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: compact ? 32 : 82, height: 32)
            .background(Color(hex: 0xD73D3A), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressFadeButtonStyle())
        .accessibilityLabel("Stop recording")
    }
}

/// The last lines of a text that keeps growing, cut between lines and never
/// inside a word: `Text` can only drop letters from the middle of the last one.
/// It always takes the room of that many lines, so the words move nothing.
struct LastLines: View {
    let text: Text
    let lines: Int

    var body: some View {
        Clip {
            text.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            // Only measured: how tall that many lines are in this font.
            // Repeated, because a short text alone would measure less.
            (1..<lines).reduce(text) { all, _ in Text("\(all)\n\(text)") }
                .lineLimit(lines).hidden().accessibilityHidden(true)
        }
        .clipped()
    }

    private struct Clip: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = ProposedViewSize(width: proposal.width, height: nil)
            let room = subviews[1].sizeThatFits(width)
            // All the width on offer: one that followed the words would cut the next ones.
            return CGSize(width: proposal.width ?? room.width, height: room.height)
        }

        /// What stands beside the text lines up with the first line in sight,
        /// not with the first of all, which may be far above.
        func explicitAlignment(
            of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
            subviews: Subviews, cache: inout ()
        ) -> CGFloat? {
            guard guide == .firstTextBaseline else { return nil }
            let width = ProposedViewSize(width: bounds.width, height: nil)
            return bounds.minY + subviews[1].dimensions(in: width)[.firstTextBaseline]
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let width = ProposedViewSize(width: bounds.width, height: nil)
            let whole = subviews[0].sizeThatFits(width)
            let y = whole.height > bounds.height ? bounds.maxY - whole.height : bounds.minY
            subviews[0].place(at: CGPoint(x: bounds.minX, y: y), proposal: width)
            subviews[1].place(at: bounds.origin, proposal: width)
        }
    }
}

struct LiveTranscriptSnippet: View {
    enum Style {
        case hud
        case captions
    }

    let lastSegment: TranscriptSegment?
    let volatileSystem: String
    let volatileMic: String
    let style: Style

    var body: some View {
        switch style {
        case .hud: hudBody
        case .captions: captionsBody
        }
    }

    private var hudBody: some View {
        Group {
            if !volatileSystem.isEmpty {
                captionLine(speaker: "Them", text: volatileSystem, volatile: true)
            } else if !volatileMic.isEmpty {
                captionLine(speaker: "Me", text: volatileMic, volatile: true)
            } else if let lastSegment {
                captionLine(speaker: lastSegment.speaker, text: lastSegment.text, volatile: false)
            } else {
                Label("What is said appears here", systemImage: "captions.bubble")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var captionsBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lastSegment {
                captionLine(speaker: lastSegment.speaker, text: lastSegment.text, volatile: false)
            }
            if !volatileSystem.isEmpty {
                captionLine(speaker: "Them", text: volatileSystem, volatile: true)
            } else if !volatileMic.isEmpty {
                captionLine(speaker: "Me", text: volatileMic, volatile: true)
            } else {
                emptyCaption
            }
            // Keep a lone partial at the top until there is a finished phrase.
            if lastSegment == nil { emptyCaption }
        }
    }

    private var captionFont: Font {
        .system(size: style == .hud ? 13 : 17, weight: .medium)
    }

    private var emptyCaption: some View {
        LastLines(text: Text(" ").font(captionFont), lines: 2).hidden()
    }

    var isEmpty: Bool {
        lastSegment == nil && volatileSystem.isEmpty && volatileMic.isEmpty
    }

    private func captionLine(speaker: String, text: String, volatile: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(speaker)
                .font(.system(size: style == .hud ? 11.5 : 13, weight: .semibold))
                .foregroundStyle(speaker == "Me" ? Theme.channelMe : Theme.accentLight)
                .lineLimit(1)
                .fixedSize()
            LastLines(
                text: Text(text)
                    .font(captionFont)
                    .foregroundStyle(volatile ? Theme.textSecondary : Theme.textPrimary),
                lines: 2)
        }
    }
}
