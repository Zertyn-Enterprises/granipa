import SwiftUI

@MainActor
@Observable
final class EnhancedNotesDocument {
    static let previewBlockLimit = 30

    private(set) var blocks: [MarkdownBlock] = []
    private(set) var isComplete = false
    private(set) var source = ""
    private var inFlight = false
    private var generation = 0

    func update(source newSource: String) {
        if newSource == source, isComplete || inFlight { return }
        generation += 1
        let current = generation
        source = newSource
        isComplete = false
        let prefix = MarkdownParser.parse(newSource, maxBlocks: Self.previewBlockLimit).blocks
        blocks = prefix
        guard prefix.count >= Self.previewBlockLimit else {
            isComplete = true
            inFlight = false
            return
        }
        inFlight = true
        Task {
            let full = await Task.detached(priority: .userInitiated) {
                MarkdownParser.parse(newSource)
            }.value
            guard current == generation else { return }
            blocks = full
            isComplete = true
            inFlight = false
        }
    }
}

/// The meeting on one page: what it was about, what has to be done, and the notes.
struct MeetingSummaryView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    let meeting: Meeting
    let document: EnhancedNotesDocument
    let isProcessing: Bool
    var audioUsable = true
    let onAsk: (String) -> Void
    var onBeforeEnhance: () -> Void = {}

    @State private var emailExpanded = false
    @State private var showsDone = false
    @State private var draft: TaskDraft?
    @State private var scroll = ScrollPosition(edge: .top)
    /// Unknown until the database answers.
    @State private var hasTranscript: Bool?

    private var isEnhancing: Bool { app.enhancingMeetingIDs.contains(meeting.id) }

    var body: some View {
        VStack(spacing: 0) {
            if !isEnhancing, !isProcessing, let error = app.enhancementError(for: meeting.id) {
                enhancementErrorBanner(error)
                    .padding(.horizontal, 28)
                    .padding(.top, 14)
                    .frame(maxWidth: Theme.maxReadingColumnWidth)
                    .frame(maxWidth: .infinity)
            }
            content
        }
        .background(Theme.canvasBg)
        .onAppear { app.summaryOnScreen = meeting.id }
        .onDisappear { if app.summaryOnScreen == meeting.id { app.summaryOnScreen = nil } }
    }

    @ViewBuilder private var content: some View {
        switch OverviewPresentation.layout(
            isEnhancing: isEnhancing,
            isProcessing: isProcessing,
            hasReadableContent: OverviewPresentation.hasReadableContent(
                summary: meeting.summary, notesMarkdown: nil,
                enhancedNotesMarkdown: meeting.enhancedNotesMarkdown,
                actionItemsJSON: meeting.actionItemsJSON))
        {
        case .fullProgress(let busy): fullProgress(busy)
        case .content(let progress): page(progress)
        }
    }

    private func page(_ progress: OverviewPresentation.Busy?) -> some View {
        let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notes = meeting.enhancedNotesMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tasks = app.taskCatalog.entries.filter { $0.meetingID == meeting.id }
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let progress { compactProgress(progress) }
                if meeting.lacksWrittenNotes {
                    if progress == nil { missingNotes }
                } else if !summary.isEmpty {
                    MarkdownText(markdown: summary)
                        .font(.system(size: 15))
                        .lineSpacing(6)
                        .foregroundStyle(Theme.textPrimary)
                }
                if !tasks.isEmpty || !summary.isEmpty { taskSection(tasks) }
                if !notes.isEmpty {
                    section("Notes") {
                        if document.source == meeting.enhancedNotesMarkdown {
                            MarkdownBlocksView(blocks: document.blocks)
                        }
                    }
                }
                if let draft = meeting.emailDraft, !draft.isEmpty {
                    section("Follow-up email") {
                        DisclosureGroup(isExpanded: $emailExpanded) {
                            VStack(alignment: .leading, spacing: 12) {
                                MarkdownText(markdown: draft)
                                    .font(.system(size: 13.5))
                                    .lineSpacing(4.5)
                                    .foregroundStyle(Theme.textPrimary.opacity(0.9))
                                Button {
                                    MeetingExporter.copyToPasteboard(draft, toast: "Email copied")
                                } label: {
                                    Label("Copy email", systemImage: "doc.on.doc")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .granipaSecondaryControl()
                            }
                            .padding(.top, 10)
                        } label: {
                            Text(emailExpanded ? "Hide draft" : "Show draft")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .tint(Theme.textTertiary)
                        .padding(14)
                        .card(cornerRadius: Theme.radiusM)
                    }
                }
                if !notes.isEmpty || !summary.isEmpty { rewriteMenu }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 44)
            .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollPosition($scroll)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !summary.isEmpty || !notes.isEmpty {
                AskBar(placeholder: "Ask AI about this meeting…", onAsk: onAsk)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .frame(maxWidth: Theme.maxReadingColumnWidth)
                    .frame(maxWidth: .infinity)
                    .background(Theme.canvasBg)
            }
        }
        .background(Theme.canvasBg)
        .task(id: "\(meeting.id)|\(meeting.status.rawValue)|\(app.transcriptRevisions[meeting.id] ?? 0)") {
            guard let db = app.database else { return }
            let id = meeting.id
            let found = await TaskSupport.runDetached {
                (try? db.meetingIDsWithFinalSegments())?.contains(id) ?? true
            }
            guard !Task.isCancelled else { return }
            hasTranscript = found
        }
        .task(id: meeting.enhancedNotesMarkdown) { document.update(source: meeting.enhancedNotesMarkdown ?? "") }
        .sheet(item: $draft) { TaskEditor(draft: $0) }
    }

    private func section(
        _ title: String, @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.sectionFont)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func taskSection(_ tasks: [TaskEntry]) -> some View {
        let done = tasks.filter { $0.task.done == true }
        let shown = showsDone ? tasks : tasks.filter { $0.task.done != true }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Tasks").font(Theme.sectionFont).foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                IconActionButton(systemImage: "plus", help: "Add task", iconSize: 12.5) {
                    draft = TaskDraft(meetingID: meeting.id)
                }
                .disabled(app.taskCatalog.unreadable.contains(meeting.id))
            }
            VStack(spacing: 0) {
                ForEach(shown) { entry in
                    TaskLine(id: entry.id, today: TaskDay(.now), showSource: false,
                             edit: { draft = TaskDraft(entry: $0) })
                }
            }
            .padding(.horizontal, -8)
            if tasks.isEmpty {
                Text("No tasks came out of this meeting.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            } else if !done.isEmpty {
                Button(showsDone ? "Hide completed" : "Show \(done.count) completed") { showsDone.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .hoverHighlight(cornerRadius: 5)
                    .padding(.top, 2)
            }
        }
    }

    private var hasOwnNotes: Bool {
        !meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private var missingNotes: some View {
        if let hasTranscript {
            VStack(spacing: 14) {
                EmptyStateView(
                    icon: "text.badge.star",
                    title: "No notes yet",
                    message: OverviewPresentation.missingNotesMessage(
                        hasTranscript: hasTranscript, hasNotes: hasOwnNotes, hasAudio: meeting.hasAudio,
                        audioUsable: audioUsable))
                Button("Write notes") { enhance() }
                    .font(.system(size: 13, weight: .semibold))
                    .granipaPrimaryControl()
                    .disabled(blocked != nil)
                    .help(blocked ?? "Uses \(AskPreferences.activeProviderSummary())")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        }
    }

    // MARK: - Writing the notes

    private var blocked: String? {
        OverviewPresentation.enhanceDisabledReason(
            isEnhancing: isEnhancing,
            isProcessing: isProcessing,
            isRecordingThisMeeting: app.recorder.meetingID == meeting.id,
            hasText: hasTranscript != false || hasOwnNotes)
    }

    private func enhance(_ options: NotesEnhanceOptions = .init()) {
        onBeforeEnhance()
        // The progress is at the top.
        scroll.scrollTo(edge: .top)
        Task { await app.enhanceNow(meetingID: meeting.id, options: options) }
    }

    private var rewriteMenu: some View {
        let templates = app.templates.isEmpty ? MeetingTemplate.builtins : app.templates
        let selected = templates.first { $0.id == meeting.templateID } ?? templates.first
        return Menu {
            Button("Write again") { enhance() }
            Divider()
            Picker("Template", selection: Binding(
                get: { selected?.id }, set: { if let id = $0 { app.setMeetingTemplate(meetingID: meeting.id, templateID: id) } })) {
                ForEach(templates) { Text($0.name).tag(String?.some($0.id)) }
            }
            .pickerStyle(.menu)
            Menu("With another model") {
                ForEach(LLMProviders.all) { spec in
                    Menu(spec.displayName) {
                        Button("Default (\(spec.id))") {
                            enhance(NotesEnhanceOptions(providerID: spec.id))
                        }
                        if !spec.defaultModelPresets.isEmpty {
                            Divider()
                            ForEach(spec.defaultModelPresets, id: \.self) { preset in
                                if spec.id == "codex", spec.supportsUltrafast(model: preset) {
                                    Button("\(preset) · Ultrafast") {
                                        enhance(
                                            NotesEnhanceOptions(
                                                providerID: spec.id,
                                                model: preset,
                                                speedTier: .ultrafast))
                                    }
                                }
                                Button(preset) {
                                    enhance(
                                        NotesEnhanceOptions(providerID: spec.id, model: preset))
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            DropdownMenuChip(title: "Rewrite notes", icon: "arrow.clockwise")
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .disabled(blocked != nil)
        .help(blocked ?? "Writes the summary, notes and tasks again with \(AskPreferences.activeProviderSummary())")
    }

    // MARK: - Progress

    private func title(_ busy: OverviewPresentation.Busy) -> String {
        switch busy {
        case .processing:
            app.processingTitle(for: meeting.id)
        case .enhancing:
            "Writing notes with \(app.activeEnhanceLabel(for: meeting.id))…"
        }
    }

    private func fullProgress(_ busy: OverviewPresentation.Busy) -> some View {
        CenteredProcessingProgress(
            title: title(busy),
            detail: busy.detail(
                provider: busy == .enhancing
                    ? app.activeEnhanceLabel(for: meeting.id) : AskPreferences.activeProviderSummary()),
            progress: busy == .processing ? app.processingProgress(for: meeting.id) : nil,
            startedAt: app.workStartedAt(for: meeting.id),
            onCancel: isEnhancing ? { app.cancelEnhancement(meetingID: meeting.id) } : nil)
    }

    private func enhancementErrorBanner(_ message: String) -> some View {
        InlineNoticeBanner(
            tone: .warning,
            icon: "exclamationmark.triangle",
            text: message,
            actionTitle: openAISettings == nil ? nil : "Open AI Settings",
            onAction: openAISettings)
    }

    private func compactProgress(_ busy: OverviewPresentation.Busy) -> some View {
        let fraction = busy == .processing ? app.processingProgress(for: meeting.id) : nil
        let started = app.workStartedAt(for: meeting.id)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 9) {
                PixelGridLoader(variant: .drive, cellSize: 3, gap: 1.2, color: Theme.accentLight)
                ThinkingShimmer(text: title(busy), fontSize: 12.5)
                Spacer(minLength: 0)
                if let fraction, fraction > 0 {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                } else if let started {
                    ElapsedClockText(since: started)
                }
                if isEnhancing {
                    Button("Cancel") { app.cancelEnhancement(meetingID: meeting.id) }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .buttonStyle(.plain)
                        .hoverHighlight(cornerRadius: 5)
                }
            }
            if let fraction {
                ThinProgressBar(progress: fraction, trackColor: Color.white.opacity(0.07), height: 2.5)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .card(cornerRadius: Theme.radiusS)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title(busy))
    }
}

struct ActionItemRow: View {
    let item: ActionItem
    let toggle: () -> Void

    private var isDone: Bool { item.done == true }

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: isDone ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5))
                    .foregroundStyle(isDone ? Theme.accent : Theme.textTertiary)
                Text(item.text)
                    .font(.system(size: 13.5))
                    .strikethrough(isDone)
                    .foregroundStyle(isDone ? Theme.textTertiary : Theme.textPrimary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let owner = item.owner, !owner.isEmpty {
                    Text(owner)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            item.text + (item.owner.map { ", \($0)" } ?? "") + (isDone ? ", done" : ""))
    }
}

struct MarkdownText: View {
    let markdown: String

    var body: some View {
        InlineMarkdownCache.text(for: markdown)
            .textSelection(.enabled)
    }
}
