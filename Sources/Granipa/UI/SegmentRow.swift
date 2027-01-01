import SwiftUI

struct SegmentRow: View {
    let segment: TranscriptSegment
    var isCurrent = false
    var isSelected = false
    var isContinuation = false
    var highlightQuery: String = ""
    var playback: MeetingPlaybackController? = nil
    var onPlay: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var onSeekToSeconds: ((Double) -> Void)? = nil
    var onRenameSpeaker: (() -> Void)? = nil

    @State private var hovering = false
    @State private var hoveringSpeaker = false

    private var speakerColor: Color {
        if segment.channel == .mic { return Theme.channelMe }
        if segment.speaker == DiarizationService.unnamedSpeaker { return Theme.textSecondary }
        return Theme.avatarColor(for: segment.speaker)
    }

    private var isActive: Bool { isCurrent || isSelected }

    private var safeStartSeconds: Int {
        segment.startSeconds.isFinite && segment.startSeconds > 0
            ? Int(segment.startSeconds.rounded(.down)) : 0
    }

    var body: some View {
        let timestamp = LiveStageFormat.elapsed(safeStartSeconds)
        let active = isActive
        let showPlay = onPlay != nil && (hovering || active)
        let enableWordLinks = onSeekToSeconds != nil && (isCurrent || hovering || isSelected)

        HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 6) {
                if let onPlay {
                    Button(action: onPlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(active ? .white : Theme.textSecondary)
                            .offset(x: 0.5)
                            .frame(width: 20, height: 20)
                            .background(
                                active ? Theme.accent : Color.white.opacity(0.08),
                                in: Circle())
                    }
                    .buttonStyle(PressFadeButtonStyle())
                    .opacity(showPlay ? 1 : 0)
                    .allowsHitTesting(showPlay)
                    .accessibilityLabel("Play from \(timestamp)")
                    .help("Play from \(timestamp)")
                }
                Text(timestamp)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(active ? Theme.accent : Theme.textTertiary)
                    .opacity(isContinuation && !hovering && !active ? 0.35 : 1)
                    .frame(minWidth: 36, alignment: .trailing)
            }
            .padding(.top, isContinuation ? 1 : 2)
            .contentShape(Rectangle())
            .onTapGesture { onSelect?() }

            VStack(alignment: .leading, spacing: 3) {
                if !isContinuation {
                    HStack(spacing: 5) {
                        if let onRenameSpeaker {
                            Button(action: onRenameSpeaker) {
                                Text(segment.speaker)
                                    .font(.system(size: 12, weight: .semibold))
                                    .underline(hoveringSpeaker, color: speakerColor.opacity(0.6))
                                    .foregroundStyle(speakerColor)
                            }
                            .buttonStyle(.plain)
                            .onHover { hoveringSpeaker = $0 }
                            .help("Rename speaker")
                            .accessibilityLabel("Rename \(segment.speaker)")
                        } else {
                            Text(segment.speaker)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(speakerColor)
                        }
                        Text("· \(TranscriptSource.label(segment.channel))")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Group {
                    if isCurrent, let playback, let words = segment.words, !words.isEmpty {
                        ActiveWordSegmentText(
                            text: segment.text,
                            words: words,
                            playback: playback,
                            enableWordLinks: onSeekToSeconds != nil,
                            highlightQuery: highlightQuery)
                    } else {
                        TranscriptWordLayout.renderText(
                            text: segment.text,
                            words: enableWordLinks ? segment.words : nil,
                            activeTime: nil,
                            enableWordLinks: enableWordLinks,
                            highlightQuery: highlightQuery)
                    }
                }
                .font(.system(size: 14))
                .lineSpacing(4.5)
                .foregroundStyle(Theme.textPrimary.opacity(0.92))
                .tint(Theme.textPrimary.opacity(0.92))
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        if let secs = TranscriptWordLayout.parseSeekSeconds(url) {
                            onSeekToSeconds?(secs)
                            return .handled
                        }
                        return .systemAction
                    })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.top, isContinuation ? 2.5 : 10)
        .padding(.bottom, isContinuation ? 2.5 : 4)
        .background {
            ZStack {
                if active {
                    RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                        .fill(Color.white.opacity(0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                                .stroke(Theme.accent.opacity(0.38), lineWidth: 1))
                } else if hovering {
                    RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                        .fill(Theme.cardHover)
                }
                Color.clear
                    .contentShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                    .onTapGesture { onSelect?() }
            }
        }
        .onHover { hovering = $0 }
    }
}

/// Isolated leaf view mounted ONLY for the active row (`isCurrent == true`),
/// so `playback.currentTime` updates at 20 Hz re-render at most 1-2 lines instead
/// of the entire transcript list.
private struct ActiveWordSegmentText: View {
    let text: String
    let words: [TranscriptWord]
    let playback: MeetingPlaybackController
    let enableWordLinks: Bool
    let highlightQuery: String

    var body: some View {
        TranscriptWordLayout.renderText(
            text: text,
            words: words,
            activeTime: playback.currentTime,
            enableWordLinks: enableWordLinks,
            highlightQuery: highlightQuery)
    }
}
