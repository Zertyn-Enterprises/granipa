import SwiftUI

struct CaptionsOverlayView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let live = app.transcription {
                if let warning = live.systemWarning {
                    Text(warning)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.statusFailed)
                        .lineLimit(2)
                }
                let snippet = LiveTranscriptSnippet(
                    lastSegment: live.liveSegments.last,
                    volatileSystem: live.volatileSystem,
                    volatileMic: live.volatileMic,
                    style: .captions)
                snippet
                if snippet.isEmpty {
                    // The same room as the words, so the first ones move nothing.
                    LastLines(
                        text: Text(placeholder(for: live.phase))
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Theme.textSecondary),
                        lines: 2)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(width: 640, alignment: .leading)
        .capturePanelSurface()
        .shadow(color: .black.opacity(0.34), radius: 18, y: 8)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        // The panel is a fixed transparent bounding box; the card keeps its
        // content size, pinned to the top (the anchoring relayoutNow used to do).
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func placeholder(for phase: TranscriptionCoordinator.Phase) -> String {
        switch phase {
        case .preparing: "Getting the live text ready…"
        case .failed: "Still recording, but without live text."
        default: "Listening…"
        }
    }
}
