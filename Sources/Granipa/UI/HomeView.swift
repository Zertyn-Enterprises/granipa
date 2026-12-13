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
        return "Home"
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
        filter: HomeLibraryFilter,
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
        switch filter {
        case .all:
            return EmptyCopy(
                icon: "calendar.badge.plus",
                title: inFolder ? "No meetings in this project" : "No meetings yet",
                message: inFolder
                    ? "Move a meeting here from its row menu, or record a new one."
                    : "Record a meeting or start a quick note. Transcripts and notes land here.",
                showsQuickNote: true,
                showsRecord: true)
        case .notes:
            return EmptyCopy(
                icon: "square.and.pencil",
                title: inFolder ? "No notes in this project" : "No notes yet",
                message: inFolder
                    ? "Move a meeting here from its row menu, or start a quick note."
                    : "Quick notes and meeting notes show up here.",
                showsQuickNote: true,
                showsRecord: false)
        case .recordings:
            return EmptyCopy(
                icon: "waveform",
                title: inFolder ? "No recordings in this project" : "No recordings yet",
                message: inFolder
                    ? "Move a recording here from its row menu, or record a new one."
                    : "Record a meeting to capture mic and system audio files here.",
                showsQuickNote: false,
                showsRecord: true)
        }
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

    static func metaParts(
        status: String?,
        folder: String?,
        duration: String?,
        date: Date
    ) -> [String] {
        var parts: [String] = []
        if let status, !status.isEmpty { parts.append(status) }
        if let folder, !folder.isEmpty { parts.append(folder) }
        if let duration, !duration.isEmpty { parts.append(duration) }
        parts.append(dateLabel(date))
        return parts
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

/// Quiet inline metadata line (no rainbow pill clutter).
struct LibraryMetaRow: View {
    var status: String? = nil
    var statusColor: Color = Theme.statusListening
    var folder: String? = nil
    var hasAINotes = false
    var hasAudio = false
    var hasTranscript: Bool? = nil
    var openActionItems = 0
    var duration: String? = nil

    var body: some View {
        let parts = inlineParts
        HStack(spacing: 6) {
            if let status, !status.isEmpty {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 5.5, height: 5.5)
                    Text(status)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                }
                if !parts.isEmpty {
                    Text("·")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if !parts.isEmpty {
                Text(parts.joined(separator: " · "))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            if openActionItems > 0 {
                Label(openActionItems == 1 ? "1 task" : "\(openActionItems) tasks", systemImage: "checklist")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textPrimary.opacity(0.85))
                    .fixedSize()
                    .padding(.leading, 4)
            }
        }
    }

    private var inlineParts: [String] {
        var parts: [String] = []
        if let duration, !duration.isEmpty { parts.append(duration) }
        if let folder, !folder.isEmpty { parts.append(folder) }
        if hasAINotes {
            parts.append("AI notes")
        } else if hasTranscript == true {
            parts.append("Transcript")
        } else if hasAudio {
            parts.append(hasTranscript == false ? "Audio only" : "Audio")
        }
        return parts
    }
}

private struct ProjectShortcuts: View {
    @Environment(AppState.self) private var app
    let projectID: String
    @State private var showActivity = false

    var body: some View {
        let counts = app.projectCounts(projectID)
        HStack(spacing: 10) {
            shortcut("Activity", counts.meetings, "clock.arrow.circlepath") { showActivity = true }
            shortcut("Notes", counts.notes, "square.and.pencil") { app.showProjectNotes(projectID) }
            shortcut("Open tasks", counts.open, "checklist") { app.showProjectTasks(projectID) }
            shortcut("My tasks", counts.mine, "person") { app.showProjectTasks(projectID, scope: .mine) }
            shortcut("Waiting on", counts.waiting, "clock") { app.showProjectTasks(projectID, scope: .waiting) }
        }
        .sheet(isPresented: $showActivity) { ProjectBriefView(id: projectID) }
    }

    private func shortcut(_ label: String, _ count: Int, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Image(systemName: icon).foregroundStyle(Theme.accentLight)
                    Text(label).lineLimit(1).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Theme.textTertiary)
                }
                .font(.system(size: 12, weight: .medium))
                Text("\(count)").font(Theme.pageTitleFont).monospacedDigit()
            }
            .padding(14).card()
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: Theme.radiusM)
    }
}

struct HomeView: View {
    @AppStorage("meetingOrganizer") private var organizer = OrganizerMode.automatic.rawValue
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    @State private var library = HomeLibraryCache()
    @State private var searchResponse: LibrarySearchResponse?
    @State private var retry = 0
    @State private var fileStatuses: [String: RecordingFileStatus] = [:]
    @State private var segmentMeetingIDs: Set<String>?
    @State private var showLibraryAsk = false
    @State private var includeRelated = false
    @State private var deletingMeetingID: String?

    private var isSearching: Bool { MeetingLibrary.isSearching(app.searchQuery) }

    private var selectedFilter: HomeLibraryFilter {
        AppNavigation.activeLibraryFilter(
            destination: app.sidebarDestination,
            stored: app.homeLibraryFilter)
    }

    private var activeFolder: Folder? {
        app.selectedFolderID.flatMap { id in app.folders.first { $0.id == id } }
    }

    private var upcomingEvents: [CalendarMeeting] {
        app.calendar.upcoming.filter { $0.end > .now }
    }

    var body: some View {
        let searching = isSearching
        let filter = selectedFilter
        let folder = activeFolder
        let query = app.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchKey = LibrarySearchKey(
            query: query, revision: searching ? app.libraryRevision : 0, retry: retry, related: includeRelated, folderID: folder?.id)
        let response = searchResponse?.query == query ? searchResponse : nil
        let hits = response?.hits ?? [:]
        let snapshot = library.snapshot(
            meetings: app.meetings, search: searching ? hits : nil,
            folderID: app.selectedFolderID, filter: filter)
        let scoped = snapshot.scoped
        let shown = snapshot.shown
        let phase = LibraryListPhase.resolve(
            isEmpty: shown.isEmpty, isSearching: searching, searchInFlight: response == nil)
        let groups = snapshot.groups
        let paths = snapshot.paths
        let title = LibraryCopy.homeTitle(isSearching: searching, folderName: folder?.name)
        let events = upcomingEvents
        let pendingEnhanceIDs = searching ? [] : scoped.compactMap { meeting -> String? in
            guard meeting.status == .ready, !meeting.hasEnhancedNotes,
                segmentMeetingIDs?.contains(meeting.id) == true, !app.enhancingMeetingIDs.contains(meeting.id),
                app.processingMeetingID != meeting.id
            else { return nil }
            return meeting.id
        }
        let statusSignature = "\(app.meetings.count)|\(app.processingMeetingID ?? "")"

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                DestinationHeader(
                    title: title,
                    onAsk: !scoped.isEmpty && !searching ? { showLibraryAsk = true } : nil
                )
                .padding(.bottom, searching ? 4 : 18)
                if searching {
                    HStack {
                        Text(searchSummary(folder: folder, count: scoped.count, response: response))
                            .foregroundStyle(Theme.textSecondary).lineLimit(1)
                        Spacer()
                        Toggle("Related results", isOn: $includeRelated).toggleStyle(.switch).controlSize(.small)
                            .help("Also find similar titles, notes and summaries using an on-device language model.")
                    }
                    .font(.system(size: 13)).padding(.bottom, 18)
                }

                if let folder, !searching {
                    ProjectShortcuts(projectID: folder.id)
                        .padding(.bottom, 20)
                }
                if !searching { ReviewSummary(projectID: folder?.id) }
                HomeLibraryFilterStrip(
                    selection: filter,
                    counts: snapshot.counts,
                    onSelect: selectFilter)
                .padding(.bottom, 20)

                if !searching, let issue = app.aiProviderIssue, !app.dismissedProviderIssue {
                    aiAuthNoticeBanner(issue)
                        .padding(.bottom, 16)
                } else if !searching,
                    let progress = app.batchEnhanceProgress
                {
                    batchEnhanceProgressBanner(current: progress.current, total: progress.total)
                        .padding(.bottom, 16)
                } else if !searching, !pendingEnhanceIDs.isEmpty {
                    pendingEnhanceBanner(ids: pendingEnhanceIDs)
                        .padding(.bottom, 16)
                }

                if AppNavigation.showsHomeCalendarCard(
                    filter: filter,
                    isSearching: searching,
                    hasFolder: app.selectedFolderID != nil),
                    let event = events.first
                {
                    HeroEventCard(event: event, remainingTodayCount: max(0, events.count - 1))
                        .id(event)
                        .padding(.bottom, 22)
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
                                isSearching: searching, query: query, filter: filter,
                                folderName: folder?.name),
                            matchesInScope: scoped.count, matchesAnywhere: hits.count)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 56)
                    }
                case .rows:
                    ForEach(groups, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            DaySectionHeader(
                                title: Theme.dayHeader(group.day),
                                count: group.meetings.count)
                            VStack(spacing: 0) {
                                ForEach(Array(group.meetings.enumerated()), id: \.element.id) {
                                    index, meeting in
                                    switch filter {
                                    case .all:
                                        HomeMeetingRow(
                                            meeting: meeting,
                                            openTasks: app.taskCatalog.openCounts[meeting.id, default: 0],
                                            hasTranscript: segmentMeetingIDs?.contains(meeting.id),
                                            searchHit: hits[meeting.id],
                                            searchQuery: query)
                                    case .notes:
                                        NotesLibraryRow(meeting: meeting)
                                    case .recordings:
                                        FilesLibraryRow(
                                            meeting: meeting, fileStatuses: fileStatuses)
                                    }
                                    if index < group.meetings.count - 1 {
                                        Rectangle()
                                            .fill(Theme.borderSubtle)
                                            .frame(height: 1)
                                            .padding(.leading, 62)
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                            .card(cornerRadius: Theme.radiusM)
                        }
                        .padding(.top, group.day == groups.first?.day ? 0 : 22)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 44)
            .frame(maxWidth: Theme.maxReadableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Theme.canvasBg)
        .sheet(isPresented: $showLibraryAsk) {
            LibraryAskSheet(
                scopeTitle: folder?.name ?? "All meetings",
                folderID: folder?.id,
                meetings: scoped)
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
                var unavailable = false
                if searchKey.related {
                    let matches = try await RelatedSearch.shared.find(query, in: app.meetings.filter {
                        folder == nil || $0.folderID == folder?.id
                    }, excluding: Set(results.map { $0.meeting.id }))
                    results += matches ?? []
                    unavailable = matches == nil
                }
                guard MeetingLibrary.acceptSearch(
                    finishedQuery: query,
                    currentQuery: app.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                    cancelled: Task.isCancelled)
                else { return }
                searchResponse = LibrarySearchResponse(
                    query: query, hits: Dictionary(uniqueKeysWithValues: results.map { ($0.meeting.id, $0) }), unavailable: unavailable)
            } catch {
                guard !Task.isCancelled else { return }
                searchResponse = LibrarySearchResponse(query: query, failed: true)
            }
        }
        .task(id: paths) {
            guard !paths.isEmpty else {
                fileStatuses = [:]
                return
            }
            let resolved = await TaskSupport.runDetached(priority: .utility) {
                MeetingLibrary.fileStatuses(for: paths)
            }
            guard !Task.isCancelled else { return }
            fileStatuses = resolved
        }
        .environment(\.requestMeetingDeletion) { deletingMeetingID = $0 }
        .meetingDeletionConfirmation($deletingMeetingID)
    }

    private func selectFilter(_ filter: HomeLibraryFilter) {
        let next = AppNavigation.selectingFilter(
            filter, destination: app.sidebarDestination)
        app.sidebarDestination = next.destination
        app.homeLibraryFilter = next.filter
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

    private func pendingEnhanceBanner(ids: [String]) -> some View {
        let label =
            ids.count == 1
            ? "1 recording without AI notes"
            : "\(ids.count) recordings without AI notes"
        return HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
            Spacer(minLength: 8)
            Button(ids.count == 1 ? "Enhance" : "Enhance all") {
                app.enhancePendingMeetings(ids)
            }
            .font(.system(size: 11.5, weight: .medium))
            .granipaSecondaryControl()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .card(cornerRadius: Theme.radiusS)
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
        if response.unavailable { return "Exact results only · language model unavailable" }
        let label = count == 1 ? "1 match" : "\(count) matches"
        return "\(label) · \(folder?.name ?? "Titles, notes and transcripts")"
    }

    private func emptyState(
        _ empty: LibraryCopy.EmptyCopy, matchesInScope: Int, matchesAnywhere: Int
    ) -> some View {
        VStack(spacing: 14) {
            if isSearching {
                if matchesInScope > 0 {
                    EmptyStateView(icon: empty.icon, title: "No matches in \(selectedFilter.title)")
                    Button("Show all matches") { selectFilter(.all) }
                        .granipaSecondaryControl()
                } else if matchesAnywhere > 0 {
                    EmptyStateView(icon: empty.icon, title: "No matches in this project")
                    Button("Search all meetings") {
                        app.selectedFolderID = nil
                        selectFilter(.all)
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
                            Label("Quick note", systemImage: "plus")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .granipaSecondaryControl()
                        .accessibilityLabel("Quick note")
                    }
                    if empty.showsRecord {
                        Button {
                            app.startRecording()
                        } label: {
                            Label("Record", systemImage: "record.circle")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .granipaPrimaryControl()
                        .disabled(app.recorder.isBusy)
                        .accessibilityLabel("Record")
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
    let related: Bool
    let folderID: String?
}

private struct LibrarySearchResponse {
    let query: String
    var hits: [String: MeetingSearchHit] = [:]
    var unavailable = false
    var failed = false
}

/// Keep expensive JSON decoding and day grouping out of progress, clock,
/// hover and file-status updates. Use the current library for mutable fields
/// (e.g. task toggles during search), and search results only for membership.
@MainActor
private final class HomeLibraryCache {
    struct Snapshot {
        let scoped: [Meeting]
        let counts: HomeFilterCounts
        let shown: [Meeting]
        let groups: [(day: Date, meetings: [Meeting])]
        let paths: [String]
    }

    private var inputs: (meetings: [Meeting], search: [String: MeetingSearchHit]?, folder: String?, filter: HomeLibraryFilter)?
    private var cached: Snapshot?

    func snapshot(
        meetings: [Meeting], search: [String: MeetingSearchHit]?, folderID: String?, filter: HomeLibraryFilter
    ) -> Snapshot {
        if let inputs, let cached, inputs.filter == filter, inputs.folder == folderID,
            inputs.meetings == meetings, inputs.search == search
        {
            return cached
        }
        let matches = search.map { hits in meetings.filter { hits[$0.id] != nil } } ?? []
        let base = MeetingLibrary.libraryBase(
            meetings: meetings, searchResults: matches, isSearching: search != nil)
        let scoped = folderID.map { id in base.filter { $0.folderID == id } } ?? base
        let counts = HomeFilterCounts.compute(from: scoped)
        let shown = MeetingLibrary.shown(
            in: scoped, filter: filter, folderID: nil)
        let snapshot = Snapshot(
            scoped: scoped, counts: counts, shown: shown,
            groups: MeetingLibrary.dayGroups(from: shown),
            paths: filter == .recordings ? MeetingLibrary.recordingPaths(in: shown) : [])
        inputs = (meetings, search, folderID, filter)
        cached = snapshot
        return snapshot
    }
}

private struct HomeFilterCounts {
    let all: Int
    let notes: Int
    let recordings: Int

    func value(for filter: HomeLibraryFilter) -> Int {
        switch filter {
        case .all: all
        case .notes: notes
        case .recordings: recordings
        }
    }

    static func compute(from meetings: [Meeting]) -> HomeFilterCounts {
        var notesCount = 0
        var recordingsCount = 0
        for m in meetings {
            let hasAudio = m.audioMicPath != nil || m.audioSystemPath != nil
            if m.status == .recording || hasAudio {
                recordingsCount += 1
            }
            if m.notesMarkdown.contains(where: { !$0.isWhitespace })
                || (!hasAudio && m.status != .recording)
            {
                notesCount += 1
            }
        }
        return HomeFilterCounts(all: meetings.count, notes: notesCount, recordings: recordingsCount)
    }
}

private struct HomeLibraryFilterStrip: View {
    let selection: HomeLibraryFilter
    let counts: HomeFilterCounts
    let onSelect: (HomeLibraryFilter) -> Void

    var body: some View {
        UnderlinedTabStrip(
            items: HomeLibraryFilter.allCases.map {
                UnderlinedTabItem(id: $0, title: $0.title, count: counts.value(for: $0))
            },
            selection: selection,
            underlineColor: Theme.textPrimary,
            underlineID: "filter-underline",
            onSelect: onSelect
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library filter")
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
                        Link(destination: url) {
                            Text("Join")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .granipaSecondaryControl()
                    }
                    Button {
                        app.startRecording(fromEvent: event)
                    } label: {
                        Label("Record", systemImage: "record.circle")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .granipaPrimaryControl()
                    .disabled(app.recorder.isBusy)
                    .accessibilityLabel("Record")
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

/// Unified row container shared by `HomeMeetingRow`, `NotesLibraryRow`, and `FilesLibraryRow`.
struct MeetingRowShell<Middle: View>: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let fallbackIcon: String
    var liveIndicatorColor: Color? = nil
    var showQuickActions = false
    var searchQuery = ""
    let onOpen: () -> Void
    @ViewBuilder var middle: () -> Middle
    let meta: LibraryMetaRow
    @State private var hovering = false

    var body: some View {
        let folder = app.folder(for: meeting)
        let timeLabel = meeting.createdAt.formatted(.dateTime.hour().minute())
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    AvatarView(letterSource: meeting.title, fallbackIcon: fallbackIcon, size: 34)
                    if let liveIndicatorColor {
                        Circle()
                            .fill(liveIndicatorColor)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Theme.surfaceCard, lineWidth: 1.5))
                            .offset(x: 2, y: 2)
                    }
                }
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 10) {
                        TranscriptWordLayout.renderText(
                            text: meeting.title, words: nil, activeTime: nil,
                            enableWordLinks: false, highlightQuery: searchQuery)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if showQuickActions {
                            HoverTimestampSwap(timestamp: timeLabel, hovering: hovering, height: 20) {
                                HomeRowQuickActions(meeting: meeting, folder: folder)
                                    .accessibilityHidden(!hovering)
                            }
                        } else {
                            Text(timeLabel)
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .frame(height: 20)

                    middle()

                    meta.padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 0)
        .onHover { hovering = $0 }
        .contextMenu {
            MeetingRowContextMenu(meeting: meeting)
        }
    }
}

private struct HomeMeetingRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let openTasks: Int
    let hasTranscript: Bool?
    var searchHit: MeetingSearchHit? = nil
    var searchQuery: String = ""

    var body: some View {
        let folder = app.folder(for: meeting)
        let phase = app.pipelinePhase(for: meeting)
        let stage = app.processingStage(for: meeting.id)
        let progress = app.processingProgress(for: meeting.id)
        let excerpt = searchHit?.matchedSnippet == nil
            ? LibraryCopy.matchingExcerpt(in: meeting, query: searchQuery)
            : nil

        MeetingRowShell(
            meeting: meeting,
            fallbackIcon: meeting.hasAudio ? "waveform" : "square.and.pencil",
            liveIndicatorColor: phase.isLive ? phase.color : nil,
            showQuickActions: true,
            searchQuery: searchQuery,
            onOpen: {
                if let segID = searchHit?.matchedSegmentID {
                    app.openMeeting(
                        meeting.id,
                        jumpingTo: TranscriptJump(
                            meetingID: meeting.id,
                            segmentID: segID,
                            seconds: searchHit?.matchedStartSeconds,
                            highlightQuery: searchQuery))
                } else {
                    app.openSource(meeting.id)
                }
            },
            middle: {
                if searchHit?.related == true {
                    Label("Related by meaning", systemImage: "sparkle")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accentLight)
                }
                if let snippet = searchHit?.matchedSnippet,
                    let start = searchHit?.matchedStartSeconds
                {
                    let stamp = LiveStageFormat.elapsed(
                        start.isFinite && start > 0 ? Int(start.rounded(.down)) : 0)
                    let speaker = searchHit?.matchedSpeaker ?? ""
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(speaker.isEmpty ? stamp : "\(stamp) · \(speaker)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.accentLight)
                        TranscriptWordLayout.renderText(
                            text: "“\(snippet)”", words: nil, activeTime: nil,
                            enableWordLinks: false, highlightQuery: searchQuery)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if let excerpt {
                    TranscriptWordLayout.renderText(
                        text: excerpt, words: nil, activeTime: nil,
                        enableWordLinks: false, highlightQuery: searchQuery)
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            },
            meta: LibraryMetaRow(
                status: stage.map { stage in
                    stage.title + (progress.map { " \(Int(($0 * 100).rounded()))%" } ?? "")
                } ?? (phase.isLive ? phase.label : nil),
                statusColor: phase.color,
                folder: folder?.name,
                hasAINotes: meeting.hasEnhancedNotes,
                hasAudio: meeting.hasAudio,
                hasTranscript: phase.isLive ? nil : hasTranscript,
                openActionItems: openTasks,
                duration: MeetingLibrary.durationLabel(from: meeting.startedAt, to: meeting.endedAt)))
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
