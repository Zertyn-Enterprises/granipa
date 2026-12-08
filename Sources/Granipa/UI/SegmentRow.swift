import SwiftUI

struct SegmentRow: View {
    let segment: TranscriptSegment
    var isCurrent = false
    var isSelected = false
    var isContinuation = false
    var highlightQuery: String = ""
    var onPlay: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var onRenameSpeaker: (() -> Void)? = nil

    @State private var hovering = false
    @State private var hoveringSpeaker = false

    private var speakerColor: Color {
        if segment.channel == .mic { return Theme.channelMe }
        if segment.speaker == "Them" { return Theme.textSecondary }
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
                }
                Text(timestamp)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(active ? Theme.accent : Theme.textTertiary)
                    .opacity(isContinuation && !hovering && !active ? 0.35 : 1)
                    .frame(minWidth: 36, alignment: .trailing)
            }
            .padding(.top, isContinuation ? 1 : 2)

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
                renderedText
                    .font(.system(size: 14))
                    .lineSpacing(4.5)
                    .foregroundStyle(Theme.textPrimary.opacity(0.92))
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.top, isContinuation ? 2.5 : 10)
        .padding(.bottom, isContinuation ? 2.5 : 4)
        .background {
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
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
        .onHover { hovering = $0 }
        .onTapGesture { onSelect?() }
    }

    private var renderedText: Text {
        let needle = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Text(segment.text) }
        var attributed = AttributedString(segment.text)
        let tokens = needle.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var matched = false
        for token in tokens {
            var searchStart = attributed.startIndex
            while searchStart < attributed.endIndex,
                let range = attributed[searchStart...].range(
                    of: token,
                    options: [.caseInsensitive, .diacriticInsensitive])
            {
                attributed[range].backgroundColor = Theme.accent.opacity(0.28)
                attributed[range].foregroundColor = Color.white
                matched = true
                searchStart = range.upperBound
            }
        }
        return matched ? Text(attributed) : Text(segment.text)
    }
}
