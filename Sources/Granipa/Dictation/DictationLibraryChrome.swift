import SwiftUI

/// What the Dictation page's primary button shows for a controller phase.
/// Mirrors the menu bar's capture section: stop while live, no dead button
/// while transcribing, and a mic conflict only disables starting.
enum DictationHeaderAction: Equatable {
    case record(disabled: Bool)
    case stop
    case transcribing

    static func resolve(phase: DictationPhase, recorderBusy: Bool) -> DictationHeaderAction {
        switch phase {
        case .preparing, .listening: .stop
        case .processing: .transcribing
        case .idle, .done, .failed: .record(disabled: recorderBusy)
        }
    }

    var title: String {
        switch self {
        case .record: "Dictate"
        case .stop: "Stop"
        case .transcribing: "Transcribing…"
        }
    }

    var systemImage: String {
        switch self {
        case .record: "mic"
        case .stop: "stop.circle.fill"
        case .transcribing: "waveform"
        }
    }

    var isEnabled: Bool {
        switch self {
        case .record(let disabled): !disabled
        case .stop: true
        case .transcribing: false
        }
    }
}

/// The Dictation destination header: its primary button drives dictation
/// (`toggleFromMenu()`), never meeting recording. Quick note keeps the
/// shared destination action.
struct DictationDestinationHeader: View {
    @Environment(AppState.self) private var app
    @Bindable var dictation: DictationController
    /// nil until the first load, so no zeros flash by.
    let stats: DictationStats?

    private var action: DictationHeaderAction {
        DictationHeaderAction.resolve(
            phase: dictation.phase, recorderBusy: app.recorder.isBusy)
    }

    var body: some View {
        DestinationChrome(
            title: "Dictation",
            subtitle: stats.map(Self.subtitle) ?? " "
        ) {
            recordButton
        }
    }

    /// Counting nothing says nothing: until there are words, what this is for.
    static func subtitle(_ stats: DictationStats) -> String {
        guard stats.words > 0 else { return "Speak to write in any app." }
        return "\(stats.words.formatted()) words   ·   about \(stats.savedLabel()) of typing saved"
    }

    private var recordButton: some View {
        Button { dictation.toggleFromMenu() } label: {
            Label(action.title, systemImage: action.systemImage)
                .font(.system(size: 13, weight: .medium))
        }
        .granipaSecondaryControl()
        .disabled(!action.isEnabled)
        .help(helpText)
        .accessibilityLabel(action == .stop ? "Stop dictation" : action.title)
    }

    private var helpText: String {
        switch action {
        case .stop: "Stop dictation"
        case .transcribing: "Transcribing…"
        case .record(true): "Mic in use — meeting recording"
        case .record(false): "Start dictating"
        }
    }
}

enum DictationLibraryFormat {
    /// Compact `m:ss` / `h:mm:ss` label from a duration in seconds.
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, total % 60)
        }
        return String(format: "%d:%02d", minutes, total % 60)
    }

    /// The first line is the card title; the remaining lines are the snippet.
    static func titleAndSnippet(_ text: String) -> (title: String, snippet: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (title: text, snippet: "") }
        let lines = trimmed.split(whereSeparator: \.isNewline)
        guard let firstLine = lines.first else { return (title: trimmed, snippet: "") }
        let title = String(firstLine).trimmingCharacters(in: .whitespaces)
        let snippet = lines.dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return (title: title, snippet: snippet)
    }

    /// What the card renders: a title line only when more lines follow it —
    /// a single-paragraph dictation displayed once as the excerpt, never
    /// repeated as both title and snippet. Copy/paste still use the full text.
    static func displayParts(_ text: String) -> (title: String?, excerpt: String) {
        let parts = titleAndSnippet(text)
        if parts.snippet.isEmpty {
            return (title: nil, excerpt: parts.title)
        }
        return (title: parts.title, excerpt: parts.snippet)
    }

    static func dayGroups(
        from entries: [DictationEntry]
    ) -> [(day: Date, entries: [DictationEntry])] {
        entries.groupedByDayDescending(date: \.createdAt).map { (day: $0.day, entries: $0.items) }
    }
}

/// The (search, period, app) selection a history snapshot was fetched under,
/// plus the `since` cutoff frozen when the query was built. The rows on
/// screen, their paging cursor and any page must describe the same selection,
/// so that triple is the identity the list pages under — never `since`, which
/// `.week` re-derives from `.now` on every read.
struct DictationLibraryQuery: Equatable, Sendable {
    var search: String
    var period: DictationPeriod
    var sourceApp: String?
    var since: Date?

    init(search: String, period: DictationPeriod, sourceApp: String?) {
        self.search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        self.period = period
        self.sourceApp = sourceApp
        self.since = period.since
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.search == rhs.search && lhs.period == rhs.period
            && lhs.sourceApp == rhs.sourceApp
    }

    /// The query a page of the rows on screen runs under: the applied one —
    /// carrying the cutoff those rows were fetched with — when the current
    /// selection still matches it, nil otherwise. After a filter or period
    /// change, while the reload is pending or still inside the search debounce,
    /// the rows belong to the previous query and the reload must replace them.
    static func pageQuery(
        applied: DictationLibraryQuery?, current: DictationLibraryQuery
    ) -> DictationLibraryQuery? {
        guard let applied, applied == current else { return nil }
        return applied
    }
}

private struct OptionalHelp: ViewModifier {
    let help: String?

    func body(content: Content) -> some View {
        if let help {
            content.help(help)
        } else {
            content
        }
    }
}

/// Shows the first lines of a text and tells whether that left anything out.
private struct ClampedLines: ViewModifier {
    let limit: Int
    let expanded: Bool
    @Binding var isCut: Bool
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .lineLimit(expanded ? nil : limit)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { shown = $0; update() }
            .background(alignment: .topLeading) {
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { whole = $0; update() }
            }
    }

    /// Expanded, both are the same: what was cut before still is.
    private func update() {
        if !expanded { isCut = whole > shown + 1 }
    }
}

/// One dictation: its first lines, or all of it once expanded.
struct DictationEntryCard: View {
    let entry: DictationEntry
    let tapCopies: Bool
    let onCopy: () -> Void
    let onPaste: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var expanded = false
    @State private var titleCut = false
    @State private var excerptCut = false

    private var metaLine: String {
        var parts: [String] = []
        if let appName = entry.sourceApp, !appName.isEmpty {
            parts.append(appName)
        }
        parts.append(DictationLibraryFormat.duration(entry.durationSeconds))
        parts.append(entry.wordCount == 1 ? "1 word" : "\(entry.wordCount) words")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let parts = DictationLibraryFormat.displayParts(entry.text)
        let a11yTitle = parts.title ?? entry.text.replacingOccurrences(of: "\n", with: " ")
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 3) {
                    if let title = parts.title {
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .modifier(ClampedLines(limit: 1, expanded: expanded, isCut: $titleCut))
                    }
                    Text(parts.excerpt)
                        .font(.system(size: 13.5))
                        .lineSpacing(3)
                        .foregroundStyle(
                            parts.title == nil ? Theme.textPrimary.opacity(0.9) : Theme.textSecondary
                        )
                        .modifier(ClampedLines(limit: 3, expanded: expanded, isCut: $excerptCut))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Text(metaLine)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                    if titleCut || excerptCut {
                        Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                            .buttonStyle(.plain)
                            .fontWeight(.medium)
                            .foregroundStyle(Theme.textSecondary)
                            .hoverHighlight(cornerRadius: 4)
                            .help(expanded ? "Show only the first lines" : "Read the whole dictation")
                            .fixedSize()
                    }
                }
                .font(.system(size: 11.5))
            }

            HoverTimestampSwap(
                timestamp: entry.createdAt.formatted(.dateTime.hour().minute()),
                hovering: hovering,
                height: 24
            ) {
                HStack(spacing: 2) {
                    StatefulCopyButton(help: "Copy", iconSize: 11, size: 24, action: onCopy)
                    if !tapCopies {
                        IconActionButton(
                            systemImage: "doc.on.clipboard",
                            help: "Paste to frontmost app",
                            size: 24,
                            iconSize: 11,
                            action: onPaste)
                    }
                    overflowMenu
                }
                .accessibilityHidden(!hovering)
            }
            // Taller than a line of text: keep it level with the first one.
            .padding(.vertical, -4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .hoverHighlight(cornerRadius: 0)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { tapCopies ? onCopy() : onPaste() }
        .contextMenu { entryMenuItems }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(a11yTitle), \(entry.wordCount) words")
    }

    @ViewBuilder
    private var entryMenuItems: some View {
        Button("Copy") { onCopy() }
        if !tapCopies { Button("Paste") { onPaste() } }
        Divider()
        Button("Delete", role: .destructive) { onDelete() }
    }

    private var overflowMenu: some View {
        Menu {
            entryMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions")
    }
}
