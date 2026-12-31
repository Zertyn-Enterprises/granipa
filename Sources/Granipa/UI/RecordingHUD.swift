import AppKit
import SwiftUI

/// The recorder owns this panel even when the main window is closed. A SwiftUI
/// content-sized Window can keep resizing after dismissal as processing changes
/// phase, re-entering AppKit's updateConstraints pass on macOS 27.
@MainActor
final class RecordingHUDPanel: NSPanel {
    init(app: AppState, meetingID: String, startedAt: Date) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        title = "Recording"

        let root = RecordingHUD(meetingID: meetingID, startedAt: startedAt)
            .environment(app)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                // Compact mode, warnings and captions can change the ideal size.
                // Apply it outside layout, never to a detached or subsequent HUD.
                Task { @MainActor [weak self] in
                    guard let self, self.contentView != nil else { return }
                    self.fit(size)
                }
            }
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        contentView = host
        let visible = NSScreen.main?.visibleFrame ?? .zero
        fit(size, corner: NSPoint(x: visible.maxX - 20, y: visible.maxY - 20))
    }

    private func fit(_ size: CGSize, corner: NSPoint? = nil) {
        let size = CGSize(width: ceil(size.width), height: ceil(size.height))
        guard size.width > 0, size.height > 0, corner != nil || frame.size != size else { return }
        let anchor = corner ?? NSPoint(x: frame.maxX, y: frame.maxY)
        var rect = NSRect(x: anchor.x - size.width, y: anchor.y - size.height,
                          width: size.width, height: size.height)
        if let bounds = (corner == nil ? screen : NSScreen.main)?.visibleFrame {
            rect.origin.x = max(bounds.minX, min(rect.minX, bounds.maxX - rect.width))
            rect.origin.y = max(bounds.minY, min(rect.minY, bounds.maxY - rect.height))
        }
        setFrame(rect, display: true, animate: false)
    }

    func endRecording() {
        orderOut(nil)
        contentView = nil
    }
}

private struct RecordingHUD: View {
    @Environment(AppState.self) private var app
    @AppStorage("hudCompact") private var compact = false
    let meetingID: String
    let startedAt: Date

    private var meetingTitle: String {
        let title = app.meetings.first { $0.id == meetingID }?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled meeting"
    }

    private var live: TranscriptionCoordinator? {
        app.transcription?.meetingID == meetingID ? app.transcription : nil
    }

    private var warning: String? {
        if let message = app.recorder.captureWarningText ?? live?.systemWarning { return message }
        if case .failed(let message) = live?.phase { return message }
        return nil
    }

    var body: some View {
        if compact {
            HStack(spacing: 10) {
                recordingDot
                clock.help(meetingTitle)
                if let warning {
                    Button { compact = false } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.statusFailed)
                            .frame(width: 46, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(warning)
                    .accessibilityLabel("Recording problem. " + warning)
                    .accessibilityHint("Show details")
                } else {
                    LiveWaveformSparkline(recorder: app.recorder, compact: true)
                        .frame(width: 46)
                }
                Divider().frame(height: 18)
                sizeButton
                stopButton
            }
            .padding(.leading, 17)
            .padding(.trailing, 7)
            .frame(height: 46)
            .capturePanelSurface(cornerRadius: 23)
        } else {
            expandedCard
        }
    }

    private var recordingDot: some View {
        Circle()
            .fill(Theme.statusListening)
            .frame(width: 8, height: 8)
            .background(Circle().fill(Theme.statusListening.opacity(0.15)).padding(-4))
            .accessibilityHidden(true)
    }

    private var clock: some View {
        RecordingTimer(startedAt: startedAt)
            .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(Theme.textPrimary)
            .accessibilityHint("Elapsed recording time")
    }

    private var sizeButton: some View {
        IconActionButton(
            systemImage: compact ? "chevron.down" : "chevron.up",
            help: compact ? "Show recording details" : "Collapse to recording bar",
            size: 26, iconSize: 12
        ) { compact.toggle() }
    }

    private var stopButton: some View {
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
        .help("Stop recording and process the meeting")
        .accessibilityLabel("Stop recording")
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                recordingDot.padding(.leading, 4)
                Text("Recording")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                clock
                Spacer(minLength: 8)
                sizeButton
                IconActionButton(systemImage: "xmark", help: "Hide panel and keep recording") {
                    app.hideRecordingHUD()
                }
            }
            Text(meetingTitle)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .lineSpacing(1)
                .help(meetingTitle)
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 10) {
                LiveMetersStrip(recorder: app.recorder)
                Spacer(minLength: 4)
                stopButton
            }
            if let warning = app.recorder.micWarning {
                AudioWarningLabel(text: warning, icon: "mic.slash")
            }
            if let warning = app.recorder.systemAudioWarning {
                AudioWarningLabel(text: warning)
            }
            if let warning = live?.systemWarning {
                AudioWarningLabel(text: warning)
            }
            if let live {
                switch live.phase {
                case .preparing:
                    Label("Preparing live transcription…", systemImage: "arrow.down.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                case .failed(let message):
                    TranscriptionFailedLabel(message: message) { live.retryIfFailed() }
                default:
                    HUDLiveSnippet(live: live)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(width: 380)
        .capturePanelSurface()
    }
}

private struct HUDLiveSnippet: View {
    let live: TranscriptionCoordinator

    var body: some View {
        // Reserve two lines. Partial words must not resize the panel.
        LiveTranscriptSnippet(
            lastSegment: live.liveSegments.last,
            volatileSystem: live.volatileSystem,
            volatileMic: live.volatileMic,
            style: .hud)
            .frame(height: 38, alignment: .leading)
    }
}
