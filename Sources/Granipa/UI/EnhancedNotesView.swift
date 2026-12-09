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

struct EnhancedNotesView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    let meetingID: String
    let document: EnhancedNotesDocument
    let isProcessing: Bool
    var onBeforeEnhance: (() -> Void)? = nil

    @State private var emailExpanded = false

    private var meeting: Meeting? {
        app.meetings.first { $0.id == meetingID }
    }

    private var isEnhancing: Bool {
        app.enhancingMeetingIDs.contains(meetingID)
    }

    var body: some View {
        Group {
            if isEnhancing {
                VStack(spacing: 12) {
                    AgentLoadingState(
                        label: "Writing notes with \(app.activeEnhanceLabel(for: meetingID))…",
                        variant: .orbit,
                        since: app.workStartedAt(for: meetingID),
                        tint: Theme.accentLight)
                    Text("Turning rough notes and transcript into structured notes.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textTertiary)
                    Button("Stop") {
                        app.cancelEnhancement(meetingID: meetingID)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .granipaSecondaryControl()
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let meeting,
                let notes = meeting.enhancedNotesMarkdown,
                notes.contains(where: { !$0.isWhitespace })
            {
                content(for: meeting, notes: notes)
            } else {
                let error = app.enhancementError(for: meetingID)
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: error != nil ? "exclamationmark.triangle" : "doc.text",
                        title: error != nil ? "Couldn't generate AI notes" : "No AI notes yet",
                        message: error ?? "Notes are generated automatically when a recording stops.")
                    HStack(spacing: 8) {
                        enhanceControls(title: error != nil ? "Retry" : "Enhance now", primary: true)
                        if error != nil, let openAISettings {
                            Button("Open AI Settings") { openAISettings() }
                                .font(.system(size: 13, weight: .medium))
                                .granipaSecondaryControl()
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.canvasBg)
    }

    // MARK: - Document

    private func content(for meeting: Meeting, notes: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let summary = meeting.summary, !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Summary")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                        MarkdownText(markdown: summary)
                            .font(.system(size: 14))
                            .lineSpacing(5.5)
                            .foregroundStyle(Theme.textPrimary.opacity(0.9))
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(cornerRadius: Theme.radiusM)
                }

                if document.source == notes {
                    MarkdownBlocksView(blocks: document.blocks)
                } else if !notes.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Formatting notes…")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }

                let items = ActionItem.decodeList(from: meeting.actionItemsJSON)
                if !items.isEmpty {
                    sectionHeader("Action items")
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            ActionItemRow(item: item) {
                                app.toggleActionItem(meetingID: meeting.id, index: index)
                            }
                        }
                    }
                }

                if let draft = meeting.emailDraft, !draft.isEmpty {
                    sectionHeader("Follow-up email")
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

                HStack(spacing: 8) {
                    enhanceControls(title: "Re-enhance", primary: false)
                    if let error = app.enhancementError(for: meetingID) {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.statusFailed)
                            .lineLimit(2)
                        if let openAISettings {
                            Button("AI Settings") { openAISettings() }
                                .font(.system(size: 12, weight: .medium))
                                .granipaSecondaryControl()
                        }
                    }
                    Spacer()
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .task(id: notes) { document.update(source: notes) }
    }

    private func sectionHeader(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.sectionFont)
                .foregroundStyle(Theme.textPrimary)
            Rectangle()
                .fill(Theme.borderSubtle)
                .frame(height: 1)
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func enhanceControls(title: String, primary: Bool) -> some View {
        let blocked = OverviewPresentation.enhanceDisabledReason(
            isEnhancing: isEnhancing,
            isProcessing: isProcessing,
            isRecordingThisMeeting: app.recorder.meetingID == meetingID)
        HStack(spacing: 8) {
            templatePicker(disabled: blocked != nil)
            enhanceButton(title: title, primary: primary, blocked: blocked)
            quickModelMenu(disabled: blocked != nil)
        }
    }

    private var activeTemplate: MeetingTemplate? {
        if let tid = meeting?.templateID,
            let found = app.templates.first(where: { $0.id == tid })
        {
            return found
        }
        return app.templates.first ?? MeetingTemplate.builtins.first
    }

    private func templatePicker(disabled: Bool) -> some View {
        let templates = app.templates.isEmpty ? MeetingTemplate.builtins : app.templates
        let selected = activeTemplate
        return Menu {
            ForEach(templates) { tpl in
                Button {
                    app.setMeetingTemplate(meetingID: meetingID, templateID: tpl.id)
                } label: {
                    if selected?.id == tpl.id {
                        Label(tpl.name, systemImage: "checkmark")
                    } else {
                        Text(tpl.name)
                    }
                }
            }
        } label: {
            DropdownMenuChip(
                title: selected?.name ?? "General",
                icon: "doc.plaintext")
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .disabled(disabled)
        .help("Select note template")
    }

    private func quickModelMenu(disabled: Bool) -> some View {
        Menu {
            Section("Run with configured default") {
                Button(AskPreferences.activeProviderSummary()) {
                    triggerEnhance()
                }
            }
            Divider()
            ForEach(LLMProviders.all) { spec in
                Menu(spec.displayName) {
                    Button("Default (\(spec.id))") {
                        triggerEnhance(options: NotesEnhanceOptions(providerID: spec.id))
                    }
                    if !spec.defaultModelPresets.isEmpty {
                        Divider()
                        ForEach(spec.defaultModelPresets, id: \.self) { preset in
                            if spec.id == "codex", spec.supportsUltrafast(model: preset) {
                                Button("\(preset) · Ultrafast") {
                                    triggerEnhance(
                                        options: NotesEnhanceOptions(
                                            providerID: spec.id,
                                            model: preset,
                                            speedTier: .ultrafast))
                                }
                            }
                            Button(preset) {
                                triggerEnhance(
                                    options: NotesEnhanceOptions(providerID: spec.id, model: preset))
                            }
                        }
                    }
                }
            }
        } label: {
            DropdownMenuChip(
                title: AskPreferences.activeProviderSummary(),
                icon: "cpu")
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .disabled(disabled)
        .help("Generate notes with a specific provider or model")
    }

    private func triggerEnhance(options: NotesEnhanceOptions = .init()) {
        onBeforeEnhance?()
        Task { await app.enhanceNow(meetingID: meetingID, options: options) }
    }

    @ViewBuilder
    private func enhanceButton(title: String, primary: Bool, blocked: String?) -> some View {
        let button = Button {
            triggerEnhance()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: primary ? .semibold : .medium))
        }
        .disabled(blocked != nil)
        .help(blocked ?? "Write the summary and notes using \(AskPreferences.activeProviderSummary())")

        if primary {
            button.granipaPrimaryControl()
        } else {
            button.granipaSecondaryControl()
        }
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
