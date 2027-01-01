import SwiftUI

enum LibraryListPhase: Equatable, Sendable {
    case rows
    case pending
    case empty

    static func resolve(isEmpty: Bool, isSearching: Bool, searchInFlight: Bool) -> Self {
        if !isEmpty { return .rows }
        if isSearching && searchInFlight { return .pending }
        return .empty
    }
}

enum LibraryCopy {
    static func homeTitle(
        isSearching: Bool,
        folderName: String?
    ) -> String {
        if isSearching { return "Search" }
        if let folderName { return folderName }
        return "Today"
    }

    struct EmptyCopy: Equatable, Sendable {
        var icon: String
        var title: String
        var message: String?
        var showsQuickNote: Bool
        var showsRecord: Bool
    }

    static func emptyCopy(
        isSearching: Bool,
        query: String,
        folderName: String?
    ) -> EmptyCopy {
        if isSearching {
            return EmptyCopy(
                icon: "magnifyingglass",
                title: "No results for \"\(query)\"",
                message: nil,
                showsQuickNote: false,
                showsRecord: false)
        }
        let inFolder = folderName != nil
        return EmptyCopy(
            icon: "waveform",
            title: inFolder ? "No meetings in this project" : "No meetings yet",
            message: inFolder
                ? "Move a meeting here from its row menu, or record a new one."
                : "Record a meeting. The transcript, notes and tasks land here.",
            showsQuickNote: true,
            showsRecord: true)
    }

    static func excerpt(
        summary: String?,
        enhancedNotesMarkdown: String?,
        notesMarkdown: String
    ) -> String? {
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        for markdown in [enhancedNotesMarkdown ?? "", notesMarkdown] {
            let lines = plainLines(from: markdown, maxLines: 2)
            if !lines.isEmpty {
                return lines.joined(separator: "\n")
            }
        }
        return nil
    }

    /// Bring a match buried in the notes into the two visible lines.
    static func matchingExcerpt(in meeting: Meeting, query: String) -> String? {
        if !query.isEmpty {
            for source in [meeting.summary, meeting.enhancedNotesMarkdown, meeting.notesMarkdown] {
                guard let source,
                    let match = source.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
                else { continue }
                let start = source.index(match.lowerBound, offsetBy: -42, limitedBy: source.startIndex)
                    ?? source.startIndex
                let text = source[start...].prefix(220).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return start == source.startIndex ? text : "…\(text)"
            }
        }
        return excerpt(
            summary: meeting.summary, enhancedNotesMarkdown: meeting.enhancedNotesMarkdown,
            notesMarkdown: meeting.notesMarkdown)
    }

    static func plainLines(from markdown: String, maxLines: Int = Int.max) -> [String] {
        let blocks: [MarkdownBlock]
        if maxLines == Int.max {
            blocks = MarkdownParser.parse(markdown)
        } else {
            blocks = MarkdownParser.parse(markdown, maxBlocks: maxLines).blocks
        }
        return blocks.compactMap { block in
            switch block {
            case .heading(_, let text), .paragraph(let text), .bullet(_, let text),
                .numbered(_, _, let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
    }

    static func dateLabel(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct LibraryPendingSearch: View {
    var body: some View {
        ProgressView("Searching…")
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
            .foregroundStyle(Theme.textSecondary)
            .accessibilityLabel("Searching")
    }
}

struct HomeView: View {
    @AppStorage("meetingOrganizer") private var organizer = OrganizerMode.automatic.rawValue
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    @State private var library = HomeLibraryCache()
    @State private var searchResponse: LibrarySearchResponse?
    @State private var retry = 0
    @State private var segmentMeetingIDs: Set<String>?
    @State private var showActivity = false
    @State private var deletingMeetingID: String?
    /// Without the scroll bar, when the Mac always shows it.
    @State private var listWidth: CGFloat?

    private var isSearching: Bool { MeetingLibrary.isSearching(app.searchQuery) }

    private var upcomingEvents: [CalendarMeeting] {
        app.calendar.upcoming.filter { $0.end > .now }
    }

    var body: some View {
        let searching = isSearching
        let folder = app.selectedFolder
        let canAsk = app.askScope.blocked == nil
        let query = app.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchKey = LibrarySearchKey(
            query: query, revision: searching ? app.libraryRevision : 0, retry: retry, folderID: folder?.id)
        let response = searchResponse?.query == query ? searchResponse : nil
        let hits = response?.hits ?? [:]
        let snapshot = library.snapshot(
            meetings: app.meetings, search: searching ? hits : nil,
            folderID: app.selectedFolderID)
        let scoped = snapshot.scoped
        let phase = LibraryListPhase.resolve(
            isEmpty: scoped.isEmpty, isSearching: searching, searchInFlight: response == nil)
        let groups = snapshot.groups
        let title = LibraryCopy.homeTitle(isSearching: searching, folderName: folder?.name)
        let events = upcomingEvents
        let pendingEnhanceIDs = searching ? [] : scoped.compactMap { meeting -> String? in
            guard meeting.status == .ready, meeting.lacksWrittenNotes,
                segmentMeetingIDs?.contains(meeting.id) == true, !app.enhancingMeetingIDs.contains(meeting.id),
                app.processingMeetingID != meeting.id
            else { return nil }
            return meeting.id
        }
        let statusSignature = "\(app.meetings.count)|\(app.processingMeetingID ?? "")"

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                DestinationChrome(
                    title: title,
                    subtitle: searching
                        ? searchSummary(folder: folder, count: scoped.count, response: response)
                        : folder == nil ? Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()) : nil
                ) {
                    HStack(spacing: 8) {
                        if folder != nil, !searching {
                            Button("Activity") { showActivity = true }.granipaSecondaryControl()
                        }
                        Button { app.newNote(projectID: app.selectedFolderID) } label: {
                            Label("New note", systemImage: "square.and.pencil")
                        }
                        .granipaSecondaryControl()
                    }
                    .font(.system(size: 13, weight: .medium))
                }
                .padding(.bottom, 22)
                if !searching, app.homeProviderIssue == nil, let progress = app.batchEnhanceProgress {
                    batchEnhanceProgressBanner(current: progress.current, total: progress.total)
                        .padding(.bottom, 16)
                }

                if !searching, folder == nil, canAsk {
                    AskBar(
                        placeholder: "Ask AI about your meetings…",
                        starters: [
                            "What should I do first?", "What did we decide this week?",
                            "Who owes me something?",
                        ]
                    ) { app.askAcrossMeetings($0) }
                    .padding(.bottom, 20)
                }
                if !searching, folder == nil, let event = events.first
                {
                    HeroEventCard(event: event, remainingTodayCount: max(0, events.count - 1))
                        .id(event)
                        .padding(.bottom, 14)
                }
                if searching, canAsk {
                    askRow(query)
                        .padding(.bottom, 18)
                } else if !searching, folder == nil || app.taskCatalog.entries.contains(where: { $0.folderID == folder?.id }) {
                    TaskBoard(projectID: folder?.id)
                        .id(folder?.id)
                        .padding(.bottom, 26)
                }

                if !searching, !scoped.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Meetings").font(Theme.sectionFont).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        if !pendingEnhanceIDs.isEmpty, app.batchEnhanceProgress == nil {
                            Button("Write \(pendingEnhanceIDs.count) missing notes") {
                                app.enhancePendingMeetings(pendingEnhanceIDs)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .hoverHighlight(cornerRadius: 5)
                            .help("Write AI notes for the recordings that don’t have them")
                        }
                    }
                    .padding(.bottom, 12)
                }

                switch phase {
                case .pending:
                    LibraryPendingSearch()
                case .empty:
                    if response?.failed == true {
                        InlineNoticeBanner(
                            text: "Couldn’t search the library. Your meetings are unchanged.",
                            actionTitle: "Retry",
                            onAction: { searchResponse = nil; retry &+= 1 })
                    } else {
                        emptyState(
                            LibraryCopy.emptyCopy(
                                isSearching: searching, query: query,
                                folderName: folder?.name),
                            matchesAnywhere: hits.count)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 56)
                    }
                case .rows:
                    ForEach(groups, id: \.day) { group in
                        DaySectionHeader(title: Theme.dayHeader(group.day))
                            .padding(.top, group.day == groups.first?.day ? 0 : 16)
                            .padding(.bottom, 4)
                        ForEach(group.meetings) { meeting in
                            HomeMeetingRow(
                                meeting: meeting,
                                openTasks: app.taskCatalog.openCounts[meeting.id, default: 0],
                                showProject: folder == nil,
                                searchHit: hits[meeting.id],
                                searchQuery: query)
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 44)
            .frame(maxWidth: Theme.maxReadableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let issue = app.homeProviderIssue {
                aiAuthNoticeBanner(issue)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .frame(maxWidth: Theme.maxReadableWidth)
                    .frame(maxWidth: listWidth ?? .infinity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.canvasBg)
            }
        }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.width) { listWidth = $1 }
        .background(Theme.canvasBg)
        .sheet(isPresented: $showActivity) {
            if let folder { ProjectBriefView(id: folder.id) }
        }
        .task(id: organizer + statusSignature) {
            if !app.recorder.isBusy && app.processingMeetingID == nil { await app.checkTaskHistory() }
        }
        .task(id: statusSignature) {
            guard let db = app.database else { return }
            let ids = await Task.detached(priority: .utility) {
                try? db.meetingIDsWithFinalSegments()
            }.value
            guard !Task.isCancelled else { return }
            segmentMeetingIDs = ids
        }
        .task(id: searchKey) {
            guard searching else { searchResponse = nil; return }
            do {
                try await Task.sleep(for: .milliseconds(160))
                guard let db = app.database else {
                    searchResponse = LibrarySearchResponse(query: query, failed: true)
                    return
                }
                var results = try await db.searchMeetingHits(query: query)
                guard MeetingLibrary.acceptSearch(
                    finishedQuery: query,
                    currentQuery: app.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                    cancelled: Task.isCancelled)
                else { return }
                searchResponse = LibrarySearchResponse(
                    query: query, hits: Dictionary(uniqueKeysWithValues: results.map { ($0.meeting.id, $0) }))
                // Same idea in other words. Exact matches are already on screen.
                guard let related = try? await RelatedSearch.shared.find(query, in: app.meetings.filter {
                    folder == nil || $0.folderID == folder?.id
                }, excluding: Set(results.map { $0.meeting.id })), !related.isEmpty, !Task.isCancelled else { return }
                results += related
                searchResponse = LibrarySearchResponse(
                    query: query, hits: Dictionary(uniqueKeysWithValues: results.map { ($0.meeting.id, $0) }))
            } catch {
                guard !Task.isCancelled else { return }
                searchResponse = LibrarySearchResponse(query: query, failed: true)
            }
        }
        .environment(\.requestMeetingDeletion) { deletingMeetingID = $0 }
        .meetingDeletionConfirmation($deletingMeetingID)
    }

    /// Asking sends meeting text to the AI provider, so it is never the default of Return.
    private func askRow(_ query: String) -> some View {
        Button {
            app.askAcrossMeetings()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accentLight)
                Text(app.askScope.label).foregroundStyle(Theme.textSecondary)
                Text(query).foregroundStyle(Theme.textPrimary).fontWeight(.medium)
                Spacer(minLength: 0)
                KeycapBadge(label: "⌘J")
            }
            .font(.system(size: 13.5))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .card()
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: Theme.radiusM)
        .accessibilityLabel("\(app.askScope.label): \(query)")
    }

    private func aiAuthNoticeBanner(_ message: String) -> some View {
        InlineNoticeBanner(
            tone: .warning,
            icon: "exclamationmark.triangle",
            text: message,
            actionTitle: openAISettings == nil ? nil : "AI Settings",
            onAction: openAISettings,
            onDismiss: { app.dismissedProviderIssue = true })
    }

    private func batchEnhanceProgressBanner(current: Int, total: Int) -> some View {
        let ratio = CGFloat(max(0, current - 1)) / CGFloat(max(1, total))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                PixelGridLoader(variant: .drive, cellSize: 2.8, gap: 1.1, color: Theme.accentLight)
                ThinkingShimmer(text: "Writing AI notes (\(current) of \(total))…", fontSize: 12)
                Spacer()
                Button("Stop") { app.cancelBatchEnhance() }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 5)
            }
            ThinProgressBar(progress: Double(ratio), height: 2.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .card(cornerRadius: Theme.radiusS)
    }

    private func searchSummary(
        folder: Folder?, count: Int, response: LibrarySearchResponse?
    ) -> String {
        let scope = folder?.name ?? "All meetings"
        guard let response, !response.failed else { return scope }
        let label = count == 1 ? "1 match" : "\(count) matches"
        return "\(label) · \(folder?.name ?? "Titles, notes and transcripts")"
    }

    private func emptyState(
        _ empty: LibraryCopy.EmptyCopy, matchesAnywhere: Int
    ) -> some View {
        VStack(spacing: 14) {
            if isSearching {
                if matchesAnywhere > 0 {
                    EmptyStateView(
                        icon: empty.icon, title: "No matches in this project",
                        message: matchesAnywhere == 1
                            ? "1 meeting outside it matches." : "\(matchesAnywhere) meetings outside it match.")
                    Button("Search all meetings") {
                        app.selectedFolderID = nil
                    }
                    .granipaSecondaryControl()
                } else {
                    EmptyStateView(
                        icon: empty.icon, title: empty.title,
                        message: "Try a shorter word or a phrase from the transcript.")
                    Button("Clear search") { app.searchQuery = "" }
                        .granipaSecondaryControl()
                }
            } else {
                EmptyStateView(icon: empty.icon, title: empty.title, message: empty.message)
            }
            if empty.showsQuickNote || empty.showsRecord {
                HStack(spacing: 8) {
                    if empty.showsQuickNote {
                        Button {
                            app.newNote(projectID: app.selectedFolderID)
                        } label: {
                            Label("New note", systemImage: "square.and.pencil")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .granipaSecondaryControl()
                    }
                    if empty.showsRecord {
                        Button {
                            app.startRecording()
                        } label: {
                            Label("Record", systemImage: "record.circle")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .granipaPrimaryControl()
                        .disabled(app.recordBlocked != nil)
                        .help(app.recordBlocked ?? "Record a meeting")
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

private struct LibrarySearchKey: Equatable {
    let query: String
    let revision: Int
    let retry: Int
    let folderID: String?
}

private struct LibrarySearchResponse {
    let query: String
    var hits: [String: MeetingSearchHit] = [:]
    var failed = false
}

/// Keep expensive JSON decoding and day grouping out of progress, clock,
/// hover and file-status updates. Use the current library for mutable fields
/// (e.g. task toggles during search), and search results only for membership.
@MainActor
private final class HomeLibraryCache {
    struct Snapshot {
        let scoped: [Meeting]
        let groups: [(day: Date, meetings: [Meeting])]
    }

    private var inputs: (meetings: [Meeting], search: [String: MeetingSearchHit]?, folder: String?)?
    private var cached: Snapshot?

    func snapshot(
        meetings: [Meeting], search: [String: MeetingSearchHit]?, folderID: String?
    ) -> Snapshot {
        if let inputs, let cached, inputs.folder == folderID,
            inputs.meetings == meetings, inputs.search == search
        {
            return cached
        }
        let found = search.map { hits in meetings.filter { hits[$0.id] != nil } } ?? meetings
        let scoped = folderID.map { id in found.filter { $0.folderID == id } } ?? found
        let snapshot = Snapshot(scoped: scoped, groups: MeetingLibrary.dayGroups(from: scoped))
        inputs = (meetings, search, folderID)
        cached = snapshot
        return snapshot
    }
}

private struct HeroEventCard: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let event: CalendarMeeting
    var remainingTodayCount = 0
    @State private var showBrief = false
    @State private var brief: PreMeetingBrief?

    private var isHappeningNow: Bool {
        let now = Date.now
        return event.start <= now && event.end > now
    }

    private var timingLabel: String {
        if isHappeningNow { return "Now" }
        let minutes = Int(event.start.timeIntervalSinceNow / 60)
        if minutes > 0, minutes < 60 { return "In \(minutes) min" }
        return "Up next"
    }

    var body: some View {
        let revision = app.libraryRevision
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .center, spacing: 0) {
                    Text(event.start, format: .dateTime.month(.abbreviated))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isHappeningNow ? Theme.statusDone : Theme.textTertiary)
                        .textCase(.uppercase)
                    Text(event.start, format: .dateTime.day())
                        .font(.system(size: 18, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                }
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Theme.border, lineWidth: 1))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isHappeningNow ? Theme.statusDone : Theme.accent)
                            .frame(width: 6, height: 6)
                        Text(timingLabel)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(isHappeningNow ? Theme.statusDone : Theme.textSecondary)
                        Text("·")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textTertiary)
                        Text(
                            "\(event.start, format: .dateTime.hour().minute()) – \(event.end, format: .dateTime.hour().minute())"
                        )
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        if remainingTodayCount > 0 {
                            Text("· +\(remainingTodayCount) later")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    Text(event.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    if let url = event.joinURL {
                        Button("Join only") { NSWorkspace.shared.open(url) }
                            .font(.system(size: 12.5, weight: .medium))
                            .granipaSecondaryControl()
                    }
                    Button {
                        if let url = event.joinURL { NSWorkspace.shared.open(url) }
                        app.startRecording(fromEvent: event)
                    } label: {
                        Text(event.joinURL == nil ? "Record" : "Join and record")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .granipaPrimaryControl()
                    .disabled(app.recordBlocked != nil)
                    .help(app.recordBlocked ?? "Record this meeting")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            if let brief {
                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
                preMeetingBriefStrip(brief)
            }
        }
        .card(cornerRadius: Theme.radiusM)
        .task(id: revision) {
            let meetings = app.meetings
            let match = await TaskSupport.runDetached {
                PreMeetingBrief.match(for: event, in: meetings)
            }
            guard !Task.isCancelled else { return }
            brief = match
        }
    }

    private func preMeetingBriefStrip(_ brief: PreMeetingBrief) -> some View {
        let taskCount = brief.openTasks.count
        let dateStr = brief.meeting.createdAt.formatted(.dateTime.month(.abbreviated).day())
        let meta = taskCount == 0
            ? "Last: \(dateStr)"
            : "Last: \(dateStr) · \(taskCount == 1 ? "1 open task" : "\(taskCount) open tasks")"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    if reduceMotion {
                        showBrief.toggle()
                    } else {
                        withAnimation(Theme.easeOutCurve) { showBrief.toggle() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(showBrief ? 90 : 0))
                        Text(meta)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                        if !showBrief, let preview = brief.preview {
                            Text("— \(preview)")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button("Open") {
                    app.selectedMeetingID = brief.meeting.id
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .buttonStyle(.plain)
                .hoverHighlight(cornerRadius: 5)
            }

            if showBrief {
                if let preview = brief.preview {
                    Text(preview)
                        .font(.system(size: 12.5))
                        .lineSpacing(2.5)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(3)
                }
                if !brief.openTasks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(brief.openTasks.prefix(4)) { entry in
                            ActionItemRow(item: entry.item) {
                                app.toggleActionItem(meetingID: brief.meeting.id, index: entry.index)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9.5)
        .background(Color.white.opacity(0.018))
    }
}

private struct HomeRowQuickActions: View {
    @Environment(AppState.self) private var app
    @Environment(\.requestMeetingDeletion) private var requestDeletion
    let meeting: Meeting
    let folder: Folder?

    var body: some View {
        HStack(spacing: 2) {
            IconActionButton(systemImage: "doc.on.doc", help: "Copy transcript", size: 24) {
                if let db = app.database {
                    MeetingExporter.copyTranscript(meeting: meeting, database: db)
                }
            }
            IconActionButton(systemImage: "square.and.arrow.up", help: "Export Markdown", size: 24) {
                if let db = app.database {
                    MeetingExporter.exportViaSavePanel(
                        meeting: meeting, database: db, folder: folder)
                }
            }
            if let requestDeletion {
                IconActionButton(systemImage: "trash", help: "Delete", size: 24, destructive: true) {
                    requestDeletion(meeting.id)
                }
            }
        }
    }
}

private struct HomeMeetingRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let openTasks: Int
    let showProject: Bool
    var searchHit: MeetingSearchHit? = nil
    var searchQuery: String = ""
    @State private var hovering = false

    var body: some View {
        let folder = app.folder(for: meeting)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    highlighted(meeting.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 8)
                    HoverTimestampSwap(timestamp: timing, hovering: hovering, height: 18) {
                        HomeRowQuickActions(meeting: meeting, folder: folder)
                            .accessibilityHidden(!hovering)
                    }
                }
                .frame(height: 20)
                preview
                meta(folder: showProject ? folder?.name : nil)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .padding(.horizontal, -12)
        .onHover { hovering = $0 }
        .contextMenu { MeetingRowContextMenu(meeting: meeting) }
    }

    private var timing: String {
        let start = meeting.createdAt.formatted(.dateTime.hour().minute())
        guard let from = meeting.startedAt, let to = meeting.endedAt else { return start }
        let minutes = max(1, Int((to.timeIntervalSince(from) / 60).rounded()))
        return "\(start)  ·  \(minutes) min"
    }

    @ViewBuilder private var preview: some View {
        if let snippet = searchHit?.matchedSnippet, let start = searchHit?.matchedStartSeconds {
            let stamp = LiveStageFormat.elapsed(start.isFinite && start > 0 ? Int(start.rounded(.down)) : 0)
            let speaker = searchHit?.matchedSpeaker ?? ""
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(speaker.isEmpty ? stamp : "\(stamp) · \(speaker)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.accentLight)
                highlighted("“\(snippet)”")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        } else if let excerpt = LibraryCopy.matchingExcerpt(in: meeting, query: searchQuery) {
            highlighted(excerpt.replacing("\n", with: " "))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
    }

    /// Only what changes what you would do next. Nothing to say, no line.
    @ViewBuilder private func meta(folder: String?) -> some View {
        let phase = app.pipelinePhase(for: meeting)
        let stage = app.processingStage(for: meeting.id)
        let parts = [
            searchHit?.related == true ? "Related" : nil,
            folder,
            openTasks == 0 ? nil : openTasks == 1 ? "1 open task" : "\(openTasks) open tasks",
        ].compactMap { $0 }
        if phase.isLive || stage != nil {
            HStack(spacing: 6) {
                Circle().fill(phase.color).frame(width: 6, height: 6)
                Text(stage.map { stage in
                    stage.title + (app.processingProgress(for: meeting.id).map { " \(Int(($0 * 100).rounded()))%" } ?? "")
                } ?? phase.label)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(phase.color)
        } else if !parts.isEmpty {
            Text(parts.joined(separator: "  ·  "))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func highlighted(_ text: String) -> Text {
        TranscriptWordLayout.renderText(
            text: text, words: nil, activeTime: nil, enableWordLinks: false, highlightQuery: searchQuery)
    }

    private func open() {
        if let segment = searchHit?.matchedSegmentID {
            app.openMeeting(
                meeting.id,
                jumpingTo: TranscriptJump(
                    meetingID: meeting.id, segmentID: segment,
                    seconds: searchHit?.matchedStartSeconds, highlightQuery: searchQuery))
        } else {
            app.openSource(meeting.id)
        }
    }
}

/// Shared export & formatted-copy menu items reused in context menus and detail overflow.
struct MeetingExportMenuItems: View {
    let meeting: Meeting
    let database: AppDatabase?
    let folder: Folder?
    var beforeExport: () -> Void = {}

    var body: some View {
        Button("Export as Markdown…") {
            beforeExport()
            if let database {
                MeetingExporter.exportViaSavePanel(meeting: meeting, database: database, folder: folder)
            }
        }
        .accessibilityLabel("Export as Markdown")
        Menu("Export more…") {
            Button("Subtitles (.srt)…") {
                if let database {
                    MeetingExporter.exportSubtitlesViaSavePanel(
                        meeting: meeting, database: database, format: "srt")
                }
            }
            Button("Subtitles (.vtt)…") {
                if let database {
                    MeetingExporter.exportSubtitlesViaSavePanel(
                        meeting: meeting, database: database, format: "vtt")
                }
            }
            if meeting.hasAudio {
                Divider()
                Button("Mixed audio (.m4a)…") {
                    MeetingExporter.exportAudioViaSavePanel(meeting: meeting)
                }
            }
        }
        Button("Copy transcript") {
            if let database {
                MeetingExporter.copyTranscript(meeting: meeting, database: database)
            }
        }
        Menu("Copy for…") {
            Button("Slack") {
                beforeExport()
                MeetingExporter.copyForSlack(meeting: meeting, folder: folder)
            }
            Button("Notion") {
                beforeExport()
                if let database {
                    MeetingExporter.copyForNotion(meeting: meeting, database: database, folder: folder)
                }
            }
        }
    }
}

struct MeetingRowContextMenu: View {
    @Environment(AppState.self) private var app
    @Environment(\.requestMeetingDeletion) private var requestDeletion
    let meeting: Meeting

    var body: some View {
        Menu("Move to project") {
            Button("No project") {
                app.moveMeeting(meetingID: meeting.id, toFolder: nil)
            }
            ForEach(app.folders) { folder in
                Button(folder.team.map { "\($0) / \(folder.name)" } ?? folder.name) {
                    app.moveMeeting(meetingID: meeting.id, toFolder: folder.id)
                }
            }
        }
        MeetingExportMenuItems(meeting: meeting, database: app.database, folder: app.folder(for: meeting))
        if let requestDeletion {
            Button("Delete", role: .destructive) {
                requestDeletion(meeting.id)
            }
        }
    }
}

extension EnvironmentValues {
    /// Set by the library so a row's menu asks before deleting.
    @Entry var requestMeetingDeletion: ((String) -> Void)?
}

extension View {
    /// The one "Delete this meeting?" confirmation; presented while `meetingID` is set.
    func meetingDeletionConfirmation(_ meetingID: Binding<String?>) -> some View {
        modifier(MeetingDeletionConfirmation(meetingID: meetingID))
    }
}

private struct MeetingDeletionConfirmation: ViewModifier {
    @Environment(AppState.self) private var app
    @Binding var meetingID: String?

    func body(content: Content) -> some View {
        content.alert(
            "Delete this meeting?",
            isPresented: Binding(
                get: { meetingID != nil },
                set: { if !$0 { meetingID = nil } }),
            presenting: meetingID
        ) { id in
            Button("Delete", role: .destructive) { app.deleteMeeting(id: id) }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            let count = app.taskCatalog.count(for: id)
            if count > 0 {
                Text("The recording, transcript, notes and \(count) linked tasks will be removed.")
            } else {
                Text("The recording, transcript, and notes will be removed.")
            }
        }
    }
}
