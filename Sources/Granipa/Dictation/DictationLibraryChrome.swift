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
        case .record: "Record"
        case .stop: "Stop"
        case .transcribing: "Transcribing…"
        }
    }

    var systemImage: String {
        switch self {
        case .record: "record.circle"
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

    private var action: DictationHeaderAction {
        DictationHeaderAction.resolve(
            phase: dictation.phase, recorderBusy: app.recorder.isBusy)
    }

    var body: some View {
        DestinationChrome(
            title: "Dictation"
        ) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    quickNoteButton(labeled: true)
                    recordButton(labeled: true)
                }
                HStack(spacing: 8) {
                    quickNoteButton(labeled: false)
                    recordButton(labeled: true)
                }
                HStack(spacing: 8) {
                    quickNoteButton(labeled: false)
                    recordButton(labeled: false)
                }
            }
        }
    }

    private func quickNoteButton(labeled: Bool) -> some View {
        Button {
            app.createMeeting()
        } label: {
            if labeled {
                Label("Quick note", systemImage: "plus")
                    .font(.system(size: 13, weight: .medium))
            } else {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .granipaSecondaryControl()
        .help("Quick note")
        .accessibilityLabel("Quick note")
    }

    private func recordButton(labeled: Bool) -> some View {
        Button {
            dictation.toggleFromMenu()
        } label: {
            if labeled {
                Label(action.title, systemImage: action.systemImage)
                    .font(.system(size: 13, weight: .semibold))
            } else {
                Image(systemName: action.systemImage)
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .granipaPrimaryControl()
        .disabled(!action.isEnabled)
        .help(helpText)
        .accessibilityLabel(action == .stop ? "Stop dictation" : action.title)
    }

    private var helpText: String {
        switch action {
        case .stop: "Stop dictation"
        case .transcribing: "Transcribing…"
        case .record(true): "Mic in use — meeting recording"
        case .record(false): "Record dictation"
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
        let grouped = Dictionary(grouping: entries) {
            Calendar.current.startOfDay(for: $0.createdAt)
        }
        return grouped
            .sorted { $0.key > $1.key }
            .map { (day: $0.key, entries: $0.value.sorted { $0.createdAt > $1.createdAt }) }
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

struct DictationStatCard: View {
    let value: String
    let label: String
    let systemImage: String
    var help: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 22, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card(cornerRadius: Theme.radiusM)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value), \(label)")
        .modifier(OptionalHelp(help: help))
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

/// The four real history metrics in a calm responsive strip.
struct DictationStatsGrid: View {
    let stats: DictationStats

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                wpmCard
                wordsCard
                savedCard
                appsCard
            }
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    wpmCard
                    wordsCard
                }
                HStack(spacing: 10) {
                    savedCard
                    appsCard
                }
            }
        }
    }

    private var wpmCard: some View {
        DictationStatCard(
            value: "\(stats.averageWPM)", label: "Words / min", systemImage: "gauge")
    }

    private var wordsCard: some View {
        DictationStatCard(
            value: stats.words.formatted(), label: "Words", systemImage: "text.word.spacing")
    }

    private var savedCard: some View {
        DictationStatCard(
            value: stats.savedLabel(), label: "Est. time saved", systemImage: "clock",
            help: "Typing time for these words at 40 words per minute.")
    }

    private var appsCard: some View {
        DictationStatCard(value: "\(stats.apps)", label: "Apps", systemImage: "app")
    }
}

struct DictationEntryCard: View {
    let entry: DictationEntry
    let tapCopies: Bool
    let onCopy: () -> Void
    let onPaste: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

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
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    if let title = parts.title {
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                    }
                    Text(parts.excerpt)
                        .font(.system(size: 13.5))
                        .lineSpacing(3)
                        .foregroundStyle(
                            parts.title == nil ? Theme.textPrimary.opacity(0.9) : Theme.textSecondary
                        )
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                ZStack(alignment: .topTrailing) {
                    Text(entry.createdAt, format: .dateTime.hour().minute())
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.top, 3)
                        .opacity(hovering ? 0 : 1)
                    HStack(spacing: 2) {
                        Button(action: onCopy) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverHighlight(cornerRadius: 6)
                        .help("Copy")
                        .accessibilityLabel("Copy")
                        if !tapCopies {
                            Button(action: onPaste) {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverHighlight(cornerRadius: 6)
                            .help("Paste to frontmost app")
                            .accessibilityLabel("Paste")
                        }
                        overflowMenu
                    }
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                    .accessibilityHidden(!hovering)
                }
                .animation(.easeOut(duration: Theme.motionFast), value: hovering)
            }

            Text(metaLine)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .hoverHighlight(cornerRadius: 0)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { tapCopies ? onCopy() : onPaste() }
        .contextMenu {
            Button("Copy") { onCopy() }
            if !tapCopies {
                Button("Paste") { onPaste() }
            }
            Button("Delete", role: .destructive) { onDelete() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(a11yTitle), \(entry.wordCount) words")
    }

    private var overflowMenu: some View {
        Menu {
            Button("Copy") { onCopy() }
            if !tapCopies {
                Button("Paste") { onPaste() }
            }
            Divider()
            Button("Delete", role: .destructive) { onDelete() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(Theme.textPrimary)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions")
    }
}
