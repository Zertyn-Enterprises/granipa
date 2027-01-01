import SwiftUI

/// Stage state for the selected recording meeting (contract §3.3).
enum LiveStageState: Equatable {
    case starting
    case recording
    /// Live transcription failed while capture continues; Stop still works.
    case transcriptionFailed(String)

    var isCapturing: Bool {
        if case .transcriptionFailed = self { return true }
        return self == .recording
    }
}

enum LiveStage {
    /// nil when the engine is neither starting nor recording — the stage
    /// must not show (contract §3.3: recording meeting selected, else nothing).
    static func state(
        isRecording: Bool,
        isStarting: Bool,
        transcriptionPhase: TranscriptionCoordinator.Phase?
    ) -> LiveStageState? {
        if isRecording {
            if case .failed(let message) = transcriptionPhase {
                return .transcriptionFailed(message)
            }
            return .recording
        }
        return isStarting ? .starting : nil
    }
}

enum LiveStageFormat {
    /// The one clock of the app: M:SS, and H:MM:SS from one hour on.
    static func elapsed(_ seconds: Int) -> String {
        let total = max(0, seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum LiveStageLayout {
    /// Width at which notes sit beside the live transcript under a full-width
    /// stage. The default window's content column (1120 − 248 = 872) clears
    /// this; anything narrower stacks transcript then notes so Quick note can
    /// still scroll the editor onscreen.
    static let twoColumnMinWidth: CGFloat = 864

    enum Arrangement: Equatable {
        case stacked
        case notesBesideTranscript
    }

    static func isTwoColumn(width: CGFloat) -> Bool {
        width >= twoColumnMinWidth
    }

    static func arrangement(width: CGFloat, hasTranscript: Bool) -> Arrangement {
        if isTwoColumn(width: width) && hasTranscript {
            return .notesBesideTranscript
        }
        return .stacked
    }
}

enum LiveNotesAnchor {
    /// Scroll target for Quick note. ⌘N while already focused must re-scroll.
    static let cardID = "live-notes-card"
}

/// Ring of the most recent gated RMS peaks.
struct LevelHistory: Equatable {
    let capacity: Int
    private(set) var samples: [Float] = []

    init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
    }

    var isFlat: Bool { samples.count == capacity && samples.allSatisfy { $0 == 0 } }

    /// Nothing louder than room noise for as long as the history reaches.
    var isQuiet: Bool { samples.count == capacity && samples.allSatisfy { $0 < 0.25 } }

    mutating func append(_ level: Float) {
        samples.append(min(max(level, 0), 1))
        if samples.count > capacity {
            samples.removeFirst(samples.count - capacity)
        }
    }
}

/// Full-page recording stage for the meeting being recorded. The floating
/// HUD stays independent and functional alongside it.
struct LiveRecordingView: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let quickNote: () -> Void

    private var state: LiveStageState? {
        LiveStage.state(
            isRecording: app.recorder.isRecording,
            isStarting: app.recorder.isStarting,
            transcriptionPhase: liveTranscription?.phase)
    }

    private var liveTranscription: TranscriptionCoordinator? {
        guard let coordinator = app.transcription, coordinator.meetingID == meeting.id else {
            return nil
        }
        return coordinator
    }

    var body: some View {
        if let state {
            stageCard(state)
                .frame(maxWidth: .infinity)
        }
    }

    /// One low card: that it records, for how long and how to stop stay in
    /// sight in the smallest window, and the notes get the rest of it.
    private func stageCard(_ state: LiveStageState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    timer(state)
                    statusLine(state)
                }
                .fixedSize()
                LiveWaveformSparkline(recorder: app.recorder)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 10) { controls(state) }
                    .fixedSize()
            }
            Rectangle().fill(Theme.borderSubtle).frame(height: 1)
            HStack(spacing: Theme.spaceL) {
                LiveMetersStrip(recorder: app.recorder)
                Spacer(minLength: 0)
                textStatus
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                languageLabel
            }
            if state.isCapturing {
                RecordingProblems(recorder: app.recorder, live: liveTranscription)
            }
        }
        .padding(18)
        .card(cornerRadius: Theme.radiusL)
    }

    private var languageLabel: some View {
        let language = app.meetings.first { $0.id == meeting.id }?.language ?? meeting.language
        let name = language == "auto" ? "Auto" : String(language.prefix(2)).uppercased()
        return Label(name, systemImage: "globe")
            .font(.system(size: 12))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize()
            .help(language == "auto" ? "The language is detected on its own" : "Language of this meeting")
            .accessibilityLabel("Language \(language)")
    }

    @ViewBuilder
    private func statusLine(_ state: LiveStageState) -> some View {
        HStack(spacing: 7) {
            if state == .starting {
                ProgressView()
                    .controlSize(.mini)
                Text("Starting…")
                    .foregroundStyle(Theme.textSecondary)
            } else {
                PulsingDot(color: Theme.statusListening)
                Text("Recording")
                    .foregroundStyle(Theme.textPrimary)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(height: 16)
    }

    @ViewBuilder
    private func timer(_ state: LiveStageState) -> some View {
        if let started = app.recorder.startedAt, state.isCapturing {
            TimelineView(.periodic(from: started, by: 1)) { context in
                let text = RecordingTimer.elapsed(from: started, to: context.date)
                clock(text)
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityLabel("Recording time \(text)")
            }
        } else {
            clock(LiveStageFormat.elapsed(0))
                .foregroundStyle(Theme.textTertiary)
                .accessibilityLabel("Recording not started yet")
        }
    }

    private func clock(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 38, weight: .light).monospacedDigit())
            .lineLimit(1)
    }

    /// When the text of what is said will be there.
    @ViewBuilder
    private var textStatus: some View {
        switch liveTranscription?.phase {
        case .preparing:
            Text("Getting the live text ready…")
                .help("The first recording on this Mac downloads the speech model, which can take a few minutes.")
        case nil:
            Text("The transcript is made when you stop")
        default:
            EmptyView()
        }
    }

    // Both states call stopRecording: it cancels a pending start and
    // discards its partial audio (AppState.stopRecording wasStarting).
    @ViewBuilder
    private func controls(_ state: LiveStageState) -> some View {
        Button(action: quickNote) {
            Label("Quick note", systemImage: "square.and.pencil")
                .font(.system(size: 13, weight: .medium))
        }
        .granipaSecondaryControl()
        .keyboardShortcut("n", modifiers: .command)
        .help("Write in the notes of this meeting (⌘N)")

        if state.isCapturing {
            StopRecordingButton()
                .keyboardShortcut(".", modifiers: .command)
                .help("Stop recording (⌘.)")
        } else {
            Button {
                Task { await app.stopRecording() }
            } label: {
                Text("Cancel")
                    .font(.system(size: 13, weight: .medium))
            }
            .granipaSecondaryControl()
            .keyboardShortcut(".", modifiers: .command)
            .help("Cancel the recording start")
            .accessibilityLabel("Cancel starting the recording")
        }
    }
}

struct LiveTranscriptPanel: View {
    let live: TranscriptionCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Live transcript")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
            }
            .padding(.horizontal, Theme.spaceL)
            .padding(.top, 14)
            .padding(.bottom, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        // Volatiles stay in the HUD and captions overlay; this
                        // list only carries finalized segments (contract §3.3).
                        ForEach(live.liveSegments) { segment in
                            SegmentRow(segment: segment)
                                .id(segment.id)
                        }
                        if live.liveSegments.isEmpty {
                            Text("What is said appears here, one phrase at a time.")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, Theme.spaceL)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Not padding: the newest phrase has to stop short of the edge too.
                .contentMargins(.bottom, Theme.spaceM, for: .scrollContent)
                .frame(minHeight: 76, idealHeight: 76, maxHeight: .infinity)
                .onChange(of: live.liveSegments.count) { _, _ in
                    if let last = live.liveSegments.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(cornerRadius: Theme.radiusM)
    }
}

/// Isolated gated-RMS observer so `LiveRecordingView` never rebuilds on meter ticks.
struct LiveWaveformSparkline: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let recorder: RecordingEngine
    var compact = false
    @State private var levels = LevelHistory()

    var body: some View {
        let quiet = !compact && recorder.isRecording && levels.isQuiet
        // Under Reduce Motion the line stays still: the meters carry the level.
        LiveLevelWaveform(samples: reduceMotion ? [] : levels.samples, barCount: levels.capacity)
            .opacity(quiet ? 0.35 : 1)
            .overlay {
                if quiet {
                    Text("No one is talking right now")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .background(Theme.surfaceCard)
                }
            }
            .frame(height: compact ? 22 : 40)
            .task {
                levels = LevelHistory(capacity: compact ? 12 : 48)
                // The engine only publishes changes, so a silence would leave
                // the last words on screen: read it at its own rate instead.
                while (try? await Task.sleep(for: .milliseconds(250), tolerance: .milliseconds(50))) != nil {
                    let level = WaveformGain.display(max(recorder.micLevel, recorder.systemLevel))
                    // A line that is already flat has nothing to redraw.
                    if level > 0 || !levels.isFlat { levels.append(level) }
                }
            }
    }
}

/// Isolated meter strip observer so parent stage chrome stays static.
struct LiveMetersStrip: View {
    let recorder: RecordingEngine

    var body: some View {
        HStack(spacing: 16) {
            LevelMeter(label: "Mic", symbol: "mic.fill", level: recorder.micLevel,
                       warning: recorder.micWarning)
            LevelMeter(label: "System", symbol: "speaker.wave.2.fill", level: recorder.systemLevel,
                       warning: recorder.systemAudioWarning)
        }
    }
}

/// Decorative bars from the gated level history — not an audio-accurate
/// trace; the meters carry the real levels.
private struct LiveLevelWaveform: View {
    let samples: [Float]
    let barCount: Int

    var body: some View {
        Canvas { context, size in
            let values = samples.isEmpty ? [Float.zero] : samples
            let step = size.width / CGFloat(barCount)
            let barWidth = max(1.5, step * 0.5)
            let radius = barWidth / 2
            let center = size.height / 2
            var path = Path()
            for index in 0..<barCount {
                let progress = CGFloat(index) / CGFloat(barCount - 1)
                let position = progress * CGFloat(values.count - 1)
                let lower = min(Int(position), values.count - 1)
                let upper = min(lower + 1, values.count - 1)
                let fraction = position - CGFloat(lower)
                let value =
                    CGFloat(values[lower])
                    + (CGFloat(values[upper]) - CGFloat(values[lower])) * fraction
                let amplitude = max(1.5, abs(value) * size.height * 0.46)
                let rect = CGRect(
                    x: CGFloat(index) * step + (step - barWidth) / 2,
                    y: center - amplitude,
                    width: barWidth,
                    height: amplitude * 2)
                path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius))
            }
            context.fill(path, with: .color(Theme.statusListening.opacity(0.72)))
        }
        .accessibilityHidden(true)
    }
}
