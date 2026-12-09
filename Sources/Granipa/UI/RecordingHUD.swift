import SwiftUI

struct RecordingHUD: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("hudCompact") private var compact = false

    private var meetingTitle: String {
        guard let id = app.recorder.meetingID else { return "" }
        return app.meetings.first { $0.id == id }?.title ?? ""
    }

    private var transcriptionFailed: Bool {
        if case .failed = app.transcription?.phase { return true }
        return false
    }

    private var processingMeetingTitle: String? {
        app.processingMeetingID.flatMap { id in
            app.meetings.first { $0.id == id }?.title
        }
    }

    private var processingStageTitle: String {
        app.processingMeetingID.flatMap { app.processingStage(for: $0)?.title }
            ?? "Processing notes…"
    }

    var body: some View {
        Group {
            if app.recorder.isRecording {
                if compact {
                    compactPill
                } else {
                    expandedCard
                }
            } else if let title = processingMeetingTitle {
                let activeID = app.processingMeetingID
                let progress = activeID.flatMap { app.processingProgress(for: $0) }
                let started = activeID.flatMap { app.workStartedAt(for: $0) }
                let isEnhancing = activeID.map { app.enhancingMeetingIDs.contains($0) } ?? false
                let stageText = progress.flatMap {
                    $0 > 0 ? "\(processingStageTitle) \(Int(($0 * 100).rounded()))%" : nil
                } ?? processingStageTitle

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        PixelGridLoader(variant: .drive, cellSize: 3.5, gap: 1.5, color: Theme.accentLight)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                ThinkingShimmer(text: stageText, fontSize: 12.5)
                                if let started {
                                    ElapsedClockText(since: started)
                                }
                            }
                            Text(title)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if isEnhancing, let activeID {
                            IconActionButton(
                                systemImage: "stop.fill",
                                help: "Stop writing notes",
                                size: 22,
                                iconSize: 8.5,
                                destructive: true
                            ) {
                                app.cancelEnhancement(meetingID: activeID)
                                dismiss()
                            }
                        }
                        IconActionButton(
                            systemImage: "xmark",
                            help: "Hide floating status",
                            size: 22,
                            iconSize: 9.5
                        ) {
                            dismiss()
                        }
                    }
                    if let progress {
                        ThinProgressBar(progress: progress, trackColor: Color.white.opacity(0.08), height: 2.5)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minWidth: 280, maxWidth: 340)
                .glassOverlay(cornerRadius: 16, opacity: 0.84)
                .shadow(color: Theme.surfaceShadow, radius: 18, y: 8)
                .gesture(WindowDragGesture())
            } else {
                VStack(spacing: 8) {
                    Text("Not recording")
                        .foregroundStyle(.secondary)
                    Button("Close") { dismiss() }
                        .granipaSecondaryControl()
                        .controlSize(.small)
                }
                .padding(Theme.spaceL)
                .glassOverlay(cornerRadius: Theme.radiusOverlay, opacity: 0.74)
            }
        }
        .preferredColorScheme(.dark)
        .containerBackground(.clear, for: .window)
    }

    private var compactPill: some View {
        VStack(spacing: 12) {
            if let started = app.recorder.startedAt {
                RecordingTimer(startedAt: started)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(transcriptionFailed ? .orange : Theme.textPrimary)
            }
            if let warning = app.recorder.captureWarningText {
                Button {
                    compact = false
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.statusFailed)
                }
                .buttonStyle(.plain)
                .help(warning)
                .accessibilityLabel("Recording problem: \(warning)")
                .accessibilityHint("Expands the recording window")
            }
            HUDCompactDots(recorder: app.recorder)
            Button {
                Task { await app.stopRecording() }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Theme.statusListening, in: Circle())
            }
            .buttonStyle(PressFadeButtonStyle())
            .help("Stop recording")
            Button {
                compact = false
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Expand")
        }
        .padding(.vertical, Theme.spaceL)
        .padding(.horizontal, Theme.spaceL)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Theme.canvasBg.opacity(0.74), in: Capsule())
        .overlay(Capsule().stroke(Theme.overlayStroke, lineWidth: 1))
        .contentShape(Capsule())
        .gesture(WindowDragGesture())
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.statusListening)
                Text(meetingTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer()
                if let started = app.recorder.startedAt {
                    RecordingTimer(startedAt: started)
                        .font(.system(size: 15, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
                Button {
                    compact = true
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(Theme.fontCaption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Shrink to pill")
            }
            HStack(spacing: 16) {
                HUDMetersRow(recorder: app.recorder)
                Spacer()
                Button("Stop", systemImage: "stop.fill") {
                    Task { await app.stopRecording() }
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(Theme.statusListening)
            }
            if let warning = app.recorder.micWarning {
                AudioWarningLabel(text: warning, icon: "mic.slash")
            }
            if let warning = app.recorder.systemAudioWarning {
                AudioWarningLabel(text: warning)
            }
            if let warning = app.transcription?.systemWarning {
                AudioWarningLabel(text: warning)
            }
            if let live = app.transcription {
                switch live.phase {
                case .preparing:
                    Label(
                        "Preparing the speech model — the first recording on this Mac downloads it, which can take a few minutes.",
                        systemImage: "arrow.down.circle")
                        .font(Theme.fontCaption)
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    TranscriptionFailedLabel(message: message) {
                        app.transcription?.retryIfFailed()
                    }
                default:
                    HUDLiveSnippet(live: live)
                }
            } else if app.recorder.isRecording {
                Text("Transcript after you stop")
                    .font(Theme.fontCaption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(width: 520)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: Theme.radiusOverlay, style: .continuous))
        .background(
            Theme.canvasBg.opacity(0.76),
            in: RoundedRectangle(cornerRadius: Theme.radiusOverlay, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusOverlay, style: .continuous)
                .stroke(Theme.overlayStroke, lineWidth: 1))
        .gesture(WindowDragGesture())
    }
}

private struct HUDCompactDots: View {
    let recorder: RecordingEngine

    var body: some View {
        HStack(spacing: 6) {
            ActivityDot(level: recorder.micLevel, hasWarning: recorder.micWarning != nil)
            ActivityDot(
                level: recorder.systemLevel, hasWarning: recorder.systemAudioWarning != nil)
        }
    }
}

private struct HUDMetersRow: View {
    let recorder: RecordingEngine

    var body: some View {
        HStack(spacing: 16) {
            LevelMeter(label: "Mic", level: recorder.micLevel)
            LevelMeter(label: "System", level: recorder.systemLevel)
        }
    }
}

private struct HUDLiveSnippet: View {
    let live: TranscriptionCoordinator

    var body: some View {
        LiveTranscriptSnippet(
            lastSegment: live.liveSegments.last,
            volatileSystem: live.volatileSystem,
            volatileMic: live.volatileMic,
            style: .hud)
    }
}

// A channel with a warning shows the failure colour at full strength, so a
// dead channel never looks like a quiet one.
private struct ActivityDot: View {
    let level: Float
    let hasWarning: Bool

    var body: some View {
        Circle()
            .fill(hasWarning ? Theme.statusFailed : Theme.statusDone)
            .frame(width: 5, height: 5)
            .opacity(hasWarning ? 1 : 0.25 + Double(min(level * 6, 0.75)))
    }
}
