import SwiftUI

struct InspectorPane: View {
    @Environment(AppState.self) private var app
    let kind: InspectorContentKind

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spaceL) {
                switch kind {
                case .none:
                    EmptyView()
                case .dictationIdle:
                    DictationInspectorView(dictation: app.dictation, isLive: false)
                case .dictationLive:
                    DictationInspectorView(dictation: app.dictation, isLive: true)
                case .meeting:
                    if let meeting = app.selectedMeeting {
                        MeetingInspectorView(meeting: meeting)
                    }
                }
            }
            .padding(Theme.spaceL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.inspectorBg)
    }
}

/// One grouped block of the inspector: lightweight header and hairline-separated rows.
private struct InspectorCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderSubtle).frame(height: 1)
        }
    }
}

private struct InspectorRow: View {
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(monospaced ? 1 : nil)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .monospaced(monospaced)
        }
        .font(.system(size: 12))
        .padding(.vertical, 7)
    }
}

/// The live status dot. Its slow opacity pulse is the one repeating motion on
/// this pane and only while a capture is actually running; Reduce Motion
/// keeps the dot steady.
private struct InspectorStatusDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: Color
    let listening: Bool

    var body: some View {
        if listening && !reduceMotion {
            // Its own view, so each listening stretch (retry after failure,
            // a Reduce Motion toggle) enters with fresh state and the pulse
            // restarts instead of inheriting a finished one.
            PulsingDot(color: color)
        } else {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
    }
}

private struct PulsingDot: View {
    let color: Color
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .opacity(dimmed ? 0.35 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}

private struct InspectorHairline: View {
    var body: some View {
        Rectangle().fill(Theme.borderSubtle).frame(height: 1)
    }
}

/// The engine the idle Readiness card describes: the same configured default
/// `DictationController.start()` reads, with the same fallback for absent or
/// unknown values. The Apple-locale Language row is truthful only for the
/// local engine, so the idle pane guards on this exactly like the live
/// Session card guards on `dictation.engineID`.
enum DictationIdleEngine: Equatable {
    case local
    case muse

    init(configuredRaw: String?) {
        self = DictationEngineID(rawValue: configuredRaw ?? "local") == .muse ? .muse : .local
    }
}

/// Field formatting shared by the inspector cards.
enum InspectorFormat {
    /// Display label for a speech-locale identifier ("es-ES") or "auto":
    /// localized language name plus region, e.g. "Spanish (ES)". Falls back
    /// to the raw identifier when Foundation has no name for it — never an
    /// invented one.
    static func languageLabel(forIdentifier identifier: String) -> String {
        if identifier.isEmpty || identifier == "auto" { return "Auto" }
        let locale = Locale(identifier: identifier)
        guard let code = locale.language.languageCode?.identifier,
            let name = Locale.current.localizedString(forLanguageCode: code)
        else { return identifier }
        if let region = locale.language.region?.identifier, !region.isEmpty {
            return "\(name) (\(region))"
        }
        return name
    }
}

/// One cadence step of the live inspector's elapsed clock.
enum DictationLiveTicker {
    /// Sleeps one interval, then reports whether the caller should keep
    /// ticking. Cancellation is that "stop": `.task` cancels on disappear
    /// while the app-scoped controller can still be `.listening`, so a
    /// plain `try? sleep` would spin the loop forever.
    static func wait(interval: Duration) async -> Bool {
        do {
            try await Task.sleep(for: interval)
            return true
        } catch {
            return false
        }
    }
}

private struct DictationInspectorView: View {
    @AppStorage("dictationEngine") private var configuredEngine = "local"
    @AppStorage("dictationLocale") private var configuredLocale = "auto"
    @AppStorage("lastSpeechLocale") private var lastSpeechLocale = ""
    @AppStorage("defaultLocale") private var defaultLocale = "auto"
    @AppStorage("dictationKeyCode") private var dictationKeyCode = 0
    @AppStorage("dictationModifiers") private var dictationModifiers = 0
    @Bindable var dictation: DictationController
    let isLive: Bool

    var body: some View {
        Group {
            if isLive {
                liveContent
                    .task { DictationSessionClock.shared.beginObserving() }
            } else {
                idleContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var idleContent: some View {
        let _ = (dictationKeyCode, dictationModifiers, configuredLocale, lastSpeechLocale, defaultLocale)
        return VStack(alignment: .leading, spacing: Theme.spaceL) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ready to dictate")
                    .font(Theme.sectionFont)
                    .foregroundStyle(Theme.textPrimary)
                Text(
                    "Tap \(DictationController.shortcutLabel) to start and stop, or hold it and speak — release to finish."
                )
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Ready to dictate")

            InspectorCard(title: "Readiness") {
                InspectorRow(label: "Engine", value: idleEngineLabel)
                if idleEngine == .local {
                    InspectorHairline()
                    InspectorRow(label: "Language", value: languageLabel)
                }
                InspectorHairline()
                InspectorRow(label: "Auto-save", value: "Saves to history on device")
                if dictation.meetingIsRecording {
                    InspectorHairline()
                    HStack(spacing: 6) {
                        Circle().fill(Theme.statusLoading).frame(width: 6, height: 6)
                        Text("Mic in use — meeting recording")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .font(.system(size: 12))
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private var liveContent: some View {
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            HStack(spacing: 8) {
                InspectorStatusDot(color: dotColor, listening: dictation.phase == .listening)
                Text(headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(engineLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.fillSubtle, in: Capsule())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(headline), \(engineLabel)")

            if showsWaveform {
                DictationLiveWaveform(dictation: dictation)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        Theme.fillSubtle,
                        in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
            }

            if dictation.phase == .preparing || dictation.phase == .listening {
                DictationLiveElapsedText(phase: dictation.phase)
            }

            HStack(alignment: .top, spacing: 3) {
                Text(bodyText)
                    .font(.system(size: 15))
                    .foregroundStyle(
                        dictation.preview.isEmpty ? Theme.textSecondary : Theme.textPrimary
                    )
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if dictation.phase == .listening, !dictation.preview.isEmpty {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.accent)
                        .frame(width: 2, height: 14)
                        .padding(.top, 3)
                        .accessibilityHidden(true)
                }
            }

            InspectorCard(title: "Session") {
                if dictation.engineID == .local {
                    InspectorRow(label: "Language", value: languageLabel)
                    InspectorHairline()
                }
                // preferredLocale() is only the locale actually handed to the
                // Apple engine; Muse biases from a separate setting, so the
                // row would mislabel a Muse session. Hide it there.
                InspectorRow(label: "Auto-save", value: "Saves to history on device")
            }

            if case .failed = dictation.phase, dictation.lastFailureRetryable {
                Button("Retry") { dictation.retry() }
                    .granipaPrimaryControl()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live dictation")
    }

    private var showsWaveform: Bool {
        switch dictation.phase {
        case .preparing, .listening, .processing: true
        case .done, .failed, .idle: false
        }
    }

    private var languageLabel: String {
        InspectorFormat.languageLabel(
            forIdentifier: DictationController.preferredLocale().identifier)
    }

    private var idleEngine: DictationIdleEngine {
        DictationIdleEngine(configuredRaw: configuredEngine)
    }

    private var idleEngineLabel: String {
        idleEngine == .muse ? "Muse cloud" : "On device"
    }

    private var statusTitle: String {
        switch dictation.phase {
        case .preparing: "Preparing"
        case .listening: "Listening"
        case .processing: dictation.isRewriting ? "Rewriting" : "Processing"
        case .done: dictation.lastCommitWasPasted ? "Pasted" : "Copied"
        case .failed: "Needs attention"
        case .idle: "Dictation off"
        }
    }

    private var headline: String {
        if dictation.phase == .listening, dictation.isToggle {
            return "Listening — press again to stop"
        }
        return statusTitle
    }

    private var bodyText: String {
        if case .failed(let message) = dictation.phase { return message }
        if !dictation.preview.isEmpty { return dictation.preview }
        switch dictation.phase {
        case .preparing: return "Getting the microphone ready…"
        case .listening: return dictation.isToggle ? "Speak — press again to finish" : "Speak now…"
        case .processing: return "Finishing your dictation…"
        case .done: return dictation.preview
        default: return statusTitle
        }
    }

    private var engineLabel: String {
        dictation.engineID == .muse ? "Muse" : "On device"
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

private struct MeetingInspectorView: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    // Derived off MainActor once per fetch, not on every body evaluation.
    @State private var talk = SpeakerTalkTime.report(segments: [])
    @State private var deletingMeetingID: String?

    private var folder: Folder? { app.folder(for: meeting) }
    private var calendarEvent: CalendarMeeting? {
        guard let id = meeting.calendarEventID else { return nil }
        return app.calendar.upcoming.first { $0.id == id }
    }
    private var summaryText: String? {
        guard
            let summary = meeting.summary?
                .trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty
        else { return nil }
        return summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceL) {
            if let summaryText {
                InspectorCard(title: "Summary") {
                    Text(summaryText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.vertical, 2)
                }
            }

            InspectorCard(title: "Meeting details") {
                InspectorRow(
                    label: "Created",
                    value: meeting.createdAt.formatted(date: .abbreviated, time: .shortened))
                InspectorHairline()
                InspectorRow(
                    label: "Language",
                    value: InspectorFormat.languageLabel(forIdentifier: meeting.language))
                if let folder {
                    InspectorHairline()
                    InspectorRow(
                        label: "Folder",
                        value: folder.team.map { "\($0) / \(folder.name)" } ?? folder.name)
                }
                if let duration = MeetingLibrary.durationLabel(
                    from: meeting.startedAt, to: meeting.endedAt)
                {
                    InspectorHairline()
                    InspectorRow(label: "Duration", value: duration)
                }
                InspectorHairline()
                InspectorRow(label: "ID", value: meeting.id, monospaced: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Meeting details")

            if let event = calendarEvent {
                InspectorCard(title: "Calendar") {
                    InspectorRow(label: "Event", value: event.title)
                    if let url = event.joinURL {
                        InspectorHairline()
                        InspectorRow(label: "Join", value: url.absoluteString)
                    }
                }
            } else if let id = meeting.calendarEventID, !id.isEmpty {
                InspectorCard(title: "Calendar") {
                    InspectorRow(label: "Event", value: id)
                }
            }

            if !talk.rows.isEmpty {
                InspectorCard(title: "Speakers") {
                    stackedBar
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(talk.rows, id: \.speaker) { row in
                            let barColor = Theme.avatarColor(for: row.speaker)
                            let safeShare = row.share.isFinite ? max(0, min(1, row.share)) : 0
                            let secs = row.seconds.isFinite && row.seconds > 0
                                ? Int(row.seconds.rounded(.down)) : 0
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(barColor)
                                        .frame(width: 6, height: 6)
                                    Text(row.speaker)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Theme.textPrimary.opacity(0.88))
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(LiveStageFormat.elapsed(secs))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(Theme.textTertiary)
                                    Text(percent(row.share))
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(Theme.textSecondary)
                                        .frame(minWidth: 28, alignment: .trailing)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.white.opacity(0.055))
                                        Capsule()
                                            .fill(barColor.opacity(0.85))
                                            .frame(width: max(3, geo.size.width * CGFloat(safeShare)))
                                    }
                                }
                                .frame(height: 3)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(row.speaker) \(percent(row.share))")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)
                    if talk.hasOverlap {
                        Text("Overlapping speech is counted for each speaker.")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                }
            }

            InspectorCard(title: "Quick actions") {
                actionRow("Export notes", systemImage: "square.and.arrow.up") {
                    if let db = app.database {
                        MeetingExporter.exportViaSavePanel(
                            meeting: meeting, database: db, folder: folder)
                    }
                }
                InspectorHairline()
                actionRow("Copy transcript", systemImage: "doc.on.doc") {
                    if let db = app.database {
                        MeetingExporter.copyTranscript(meeting: meeting, database: db)
                    }
                }
                if let draft = meeting.emailDraft, !draft.isEmpty {
                    InspectorHairline()
                    actionRow("Copy email", systemImage: "envelope") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(draft, forType: .string)
                        ToastController.shared.show("Email copied")
                    }
                }
                InspectorHairline()
                actionRow("Delete meeting", systemImage: "trash", destructive: true) {
                    deletingMeetingID = meeting.id
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Status and speakerRenameRevision too: reload after processing ends or rename.
        .task(id: "\(meeting.id)|\(meeting.status.rawValue)|\(app.speakerRenameRevision)") {
            guard let db = app.database else {
                talk = SpeakerTalkTime.report(segments: [])
                return
            }
            let meetingID = meeting.id
            let report = await Task.detached(priority: .utility) {
                let fetched = (try? db.fetchSegments(meetingID: meetingID, finalOnly: true)) ?? []
                return SpeakerTalkTime.report(segments: fetched)
            }.value
            guard !Task.isCancelled else { return }
            talk = report
        }
        .meetingDeletionConfirmation($deletingMeetingID)
    }

    private func actionRow(
        _ title: String, systemImage: String, destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(
                        destructive ? Theme.statusListening.opacity(0.9) : Theme.textSecondary
                    )
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 6)
        .accessibilityLabel(title == "Export notes" ? "Export as Markdown" : title)
    }

    private var stackedBar: some View {
        GeometryReader { geo in
            let usable = max(0, geo.size.width - CGFloat(max(0, talk.rows.count - 1)))
            HStack(spacing: 1) {
                ForEach(talk.rows, id: \.speaker) { row in
                    Rectangle()
                        .fill(Theme.avatarColor(for: row.speaker))
                        .frame(width: max(0, usable * CGFloat(max(0, row.share))))
                }
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private func percent(_ share: Double) -> String {
        guard share.isFinite else { return "0%" }
        return "\(Int((max(0, share) * 100).rounded()))%"
    }
}

/// Isolated 12.5 Hz waveform reader so `DictationInspectorView` chrome doesn't rebuild.
private struct DictationLiveWaveform: View {
    let dictation: DictationController

    var body: some View {
        InspectorWaveform(
            samples: dictation.waveform,
            active: dictation.phase == .listening)
    }
}

/// Isolated 500 ms elapsed clock reader so `DictationInspectorView` stays static.
private struct DictationLiveElapsedText: View {
    let phase: DictationPhase
    @State private var now = Date.now

    var body: some View {
        Group {
            if let elapsed = DictationSessionClock.elapsedLabel(
                startedAt: DictationSessionClock.shared.sessionStartedAt, now: now)
            {
                Text(elapsed)
                    .font(.system(size: 22, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityLabel("Elapsed \(elapsed)")
            }
        }
        .task(id: phase) {
            while phase == .preparing || phase == .listening {
                now = .now
                guard await DictationLiveTicker.wait(interval: .milliseconds(500))
                else { break }
            }
        }
    }
}

/// Static sample bars — the overlay's animated canvas stays the only
/// `TimelineView` render surface during a live session (contract §3.2b).
private struct InspectorWaveform: View {
    let samples: [Float]
    let active: Bool

    var body: some View {
        Canvas { context, size in
            let bars = DictationController.waveformBars
            let step = size.width / CGFloat(bars)
            let barWidth = max(1.2, step * 0.55)
            let radius = barWidth / 2
            let center = size.height / 2
            let values = samples.isEmpty ? [Float.zero] : samples
            var path = Path()
            for index in 0..<bars {
                let progress = CGFloat(index) / CGFloat(bars - 1)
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
            context.fill(path, with: .color(Theme.accent.opacity(active ? 0.92 : 0.38)))
        }
        .frame(height: 34)
        .accessibilityHidden(true)
    }
}
