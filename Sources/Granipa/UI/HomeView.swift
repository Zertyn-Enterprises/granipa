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
                title: inFolder ? "No meetings in this folder" : "No meetings yet",
                message: inFolder
                    ? "Move a meeting here from its row menu, or record a new one."
                    : "Record a meeting or start a quick note. Transcripts and notes land here.",
                showsQuickNote: true,
                showsRecord: true)
        case .notes:
            return EmptyCopy(
                icon: "square.and.pencil",
                title: inFolder ? "No notes in this folder" : "No notes yet",
                message: inFolder
                    ? "Move a meeting here from its row menu, or start a quick note."
                    : "Quick notes and meeting notes show up here.",
                showsQuickNote: true,
                showsRecord: false)
        case .recordings:
            return EmptyCopy(
                icon: "waveform",
                title: inFolder ? "No recordings in this folder" : "No recordings yet",
                message: inFolder
                    ? "Move a recording here from its row menu, or record a new one."
                    : "Record a meeting to capture mic and system audio files here.",
                showsQuickNote: false,
                showsRecord: true)
        case .tasks:
            return EmptyCopy(
                icon: "checkmark.circle",
                title: inFolder ? "No tasks in this folder" : "No action items yet",
                message: "Action items extracted from your meetings will appear here.",
                showsQuickNote: false,
                showsRecord: false)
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
    var openActionItems = 0
    var duration: String? = nil

    var body: some View {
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
                if !inlineParts.isEmpty {
                    Text("·")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if !inlineParts.isEmpty {
                Text(inlineParts.joined(separator: " · "))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
        }
    }

    private var inlineParts: [String] {
        var parts: [String] = []
        if let duration, !duration.isEmpty { parts.append(duration) }
        if let folder, !folder.isEmpty { parts.append(folder) }
        if hasAINotes {
            parts.append("AI notes")
        } else if hasAudio {
            parts.append("Audio")
        }
        if openActionItems > 0 {
            parts.append(openActionItems == 1 ? "1 task" : "\(openActionItems) tasks")
        }
        return parts
    }
}

struct HomeView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    @State private var searchResults: [Meeting] = []
    @State private var searchHitsByMeeting: [String: MeetingSearchHit] = [:]
    @State private var searchInFlight = false
    @State private var fileStatuses: [String: RecordingFileStatus] = [:]
    @State private var segmentMeetingIDs: Set<String> = []
    @State private var showCompletedTasks = false
    @State private var showLibraryAsk = false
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
        let base = MeetingLibrary.libraryBase(
            meetings: app.meetings,
            searchResults: searchResults,
            isSearching: searching)
        let scoped: [Meeting] =
            if let folderID = app.selectedFolderID {
                base.filter { $0.folderID == folderID }
            } else {
                base
            }
        let counts = HomeFilterCounts.compute(from: scoped)
        let shown = MeetingLibrary.shown(
            in: base,
            filter: filter,
            folderID: app.selectedFolderID)
        let phase = LibraryListPhase.resolve(
            isEmpty: shown.isEmpty,
            isSearching: searching,
            searchInFlight: searchInFlight)
        let groups = phase == .rows ? MeetingLibrary.dayGroups(from: shown) : []
        let paths = filter == .recordings ? MeetingLibrary.recordingPaths(in: shown) : []
        let title = LibraryCopy.homeTitle(isSearching: searching, folderName: folder?.name)
        let events = upcomingEvents
        let pendingEnhanceIDs: [String] =
            scoped
            .filter { m in
                m.status == .ready
                    && !(m.enhancedNotesMarkdown?.contains(where: { !$0.isWhitespace }) == true)
                    && segmentMeetingIDs.contains(m.id)
                    && !app.enhancingMeetingIDs.contains(m.id)
                    && app.processingMeetingID != m.id
            }
            .map(\.id)
        let statusSignature = "\(app.meetings.count)|\(app.processingMeetingID ?? "")|\(app.enhancingMeetingIDs.count)"

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                DestinationHeader(title: title)
                    .padding(.bottom, 18)

                HomeLibraryFilterStrip(
                    selection: filter,
                    counts: counts,
                    canAsk: !scoped.isEmpty && !searching,
                    onAsk: { showLibraryAsk = true },
                    onSelect: selectFilter)
                .padding(.bottom, 20)

                if let issue = app.aiProviderIssue, !app.dismissedProviderIssue {
                    aiAuthNoticeBanner(issue)
                        .padding(.bottom, 16)
                } else if !searching, filter != .tasks,
                    let progress = app.batchEnhanceProgress
                {
                    batchEnhanceProgressBanner(current: progress.current, total: progress.total)
                        .padding(.bottom, 16)
                } else if !searching, filter != .tasks, !pendingEnhanceIDs.isEmpty {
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
                        .padding(.bottom, 22)
                }

                switch phase {
                case .pending:
                    LibraryPendingSearch()
                case .empty:
                    let copy = LibraryCopy.emptyCopy(
                        isSearching: searching,
                        query: app.searchQuery,
                        filter: filter,
                        folderName: folder?.name)
                    emptyState(copy)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 56)
                case .rows:
                    if filter == .tasks {
                        HomeTasksView(
                            meetings: shown,
                            showCompleted: $showCompletedTasks)
                    } else {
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
                                                searchHit: searching
                                                    ? searchHitsByMeeting[meeting.id] : nil,
                                                searchQuery: searching ? app.searchQuery : "")
                                        case .notes:
                                            NotesLibraryRow(meeting: meeting)
                                        case .recordings:
                                            FilesLibraryRow(
                                                meeting: meeting, fileStatuses: fileStatuses)
                                        case .tasks:
                                            EmptyView()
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
                scopeTitle: folder?.name ?? "recent meetings",
                meetings: scoped)
        }
        .task(id: statusSignature) {
            guard let db = app.database else { return }
            let ids = await Task.detached(priority: .utility) {
                (try? db.meetingIDsWithFinalSegments()) ?? []
            }.value
            guard !Task.isCancelled else { return }
            segmentMeetingIDs = ids
        }
        .task(id: app.searchQuery) {
            let query = app.searchQuery
            guard MeetingLibrary.isSearching(query), let db = app.database else {
                searchResults = []
                searchHitsByMeeting = [:]
                searchInFlight = false
                return
            }
            searchInFlight = true
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            let hits = await TaskSupport.runDetached(priority: .userInitiated) {
                (try? db.searchMeetingHits(query: query)) ?? []
            }
            guard MeetingLibrary.acceptSearch(
                finishedQuery: query,
                currentQuery: app.searchQuery,
                cancelled: Task.isCancelled)
            else { return }
            searchResults = hits.map(\.meeting)
            searchHitsByMeeting = Dictionary(uniqueKeysWithValues: hits.map { ($0.meeting.id, $0) })
            searchInFlight = false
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
        let ratio = CGFloat(max(0, current)) / CGFloat(max(1, total))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Writing AI notes (\(current) of \(total))…")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Stop") { app.cancelBatchEnhance() }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .buttonStyle(.plain)
            }
            ThinProgressBar(progress: Double(ratio), height: 2.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .card(cornerRadius: Theme.radiusS)
    }

    private func emptyState(_ empty: LibraryCopy.EmptyCopy) -> some View {
        VStack(spacing: 14) {
            EmptyStateView(icon: empty.icon, title: empty.title, message: empty.message)
            if empty.showsQuickNote || empty.showsRecord {
                HStack(spacing: 8) {
                    if empty.showsQuickNote {
                        Button {
                            app.createMeeting()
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

private struct HomeFilterCounts {
    let all: Int
    let notes: Int
    let recordings: Int
    let openTasks: Int

    func value(for filter: HomeLibraryFilter) -> Int {
        switch filter {
        case .all: all
        case .notes: notes
        case .recordings: recordings
        case .tasks: openTasks
        }
    }

    static func compute(from meetings: [Meeting]) -> HomeFilterCounts {
        var notesCount = 0
        var recordingsCount = 0
        var openTasksCount = 0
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
            if let json = m.actionItemsJSON, json.count > 2 {
                openTasksCount += ActionItem.decodeList(from: json).count { $0.done != true }
            }
        }
        return HomeFilterCounts(
            all: meetings.count,
            notes: notesCount,
            recordings: recordingsCount,
            openTasks: openTasksCount)
    }
}

private struct HomeLibraryFilterStrip: View {
    let selection: HomeLibraryFilter
    let counts: HomeFilterCounts
    var canAsk = false
    var onAsk: () -> Void = {}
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
        ) {
            if canAsk {
                Button(action: onAsk) {
                    Label("Ask", systemImage: "text.bubble")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(PressFadeButtonStyle())
                .hoverHighlight(cornerRadius: 6)
                .padding(.bottom, 5)
                .help("Ask a question across these meetings")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library filter")
    }
}

/// Global open action items grouped by meeting, checkable inline.
private struct HomeTasksView: View {
    @Environment(AppState.self) private var app
    let meetings: [Meeting]
    @Binding var showCompleted: Bool

    private struct GroupEntry: Identifiable {
        let meeting: Meeting
        let items: [(index: Int, item: ActionItem)]
        var id: String { meeting.id }
    }

    var body: some View {
        let allPairs: [(meeting: Meeting, items: [ActionItem])] = meetings.compactMap { m in
            let list = ActionItem.decodeList(from: m.actionItemsJSON)
            return list.isEmpty ? nil : (m, list)
        }
        let openTotal = allPairs.reduce(0) { $0 + $1.items.count { $0.done != true } }
        let completedTotal = allPairs.reduce(0) { $0 + $1.items.count { $0.done == true } }
        let visibleGroups: [GroupEntry] = allPairs.compactMap { pair in
            let filtered = pair.items.enumerated()
                .filter { showCompleted || $0.element.done != true }
                .map { (index: $0.offset, item: $0.element) }
            return filtered.isEmpty ? nil : GroupEntry(meeting: pair.meeting, items: filtered)
        }

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text(openTotal == 1 ? "1 open task" : "\(openTotal) open tasks")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                if completedTotal > 0 {
                    Text("· \(completedTotal) completed")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                if completedTotal > 0 {
                    Toggle("Show completed", isOn: $showCompleted)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            if visibleGroups.isEmpty {
                EmptyStateView(
                    icon: "checkmark.circle",
                    title: "All caught up",
                    message: "No open action items left across these meetings.")
                .padding(.top, 44)
            } else {
                ForEach(visibleGroups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            app.selectedMeetingID = group.meeting.id
                        } label: {
                            HStack(spacing: 6) {
                                Text(group.meeting.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                                Text("· \(LibraryCopy.dateLabel(group.meeting.createdAt))")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.textTertiary)
                                Spacer(minLength: 6)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.index) { pos, pair in
                                ActionItemRow(item: pair.item) {
                                    app.toggleActionItem(
                                        meetingID: group.meeting.id, index: pair.index)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .hoverHighlight(cornerRadius: 0)
                                if pos < group.items.count - 1 {
                                    Rectangle()
                                        .fill(Theme.borderSubtle)
                                        .frame(height: 1)
                                        .padding(.leading, 40)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
                        .card(cornerRadius: Theme.radiusM)
                    }
                }
            }
        }
    }
}

private struct HeroEventCard: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let event: CalendarMeeting
    var remainingTodayCount = 0
    @State private var showBrief = false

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
        let brief = PreMeetingBrief.match(for: event, in: app.meetings)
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
                        Text(meeting.title)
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
    var searchHit: MeetingSearchHit? = nil
    var searchQuery: String = ""

    var body: some View {
        let folder = app.folder(for: meeting)
        let phase = app.pipelinePhase(for: meeting)
        let openTasks = meeting.actionItemsJSON.map { json in
            json.count > 2 ? ActionItem.decodeList(from: json).count { $0.done != true } : 0
        } ?? 0
        let excerpt = LibraryCopy.excerpt(
            summary: meeting.summary,
            enhancedNotesMarkdown: meeting.enhancedNotesMarkdown,
            notesMarkdown: meeting.notesMarkdown)

        MeetingRowShell(
            meeting: meeting,
            fallbackIcon: meeting.hasAudio ? "waveform" : "square.and.pencil",
            liveIndicatorColor: phase.isLive ? phase.color : nil,
            showQuickActions: true,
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
                    app.selectedMeetingID = meeting.id
                }
            },
            middle: {
                if let snippet = searchHit?.matchedSnippet,
                    let start = searchHit?.matchedStartSeconds
                {
                    let stamp = LiveStageFormat.elapsed(
                        start.isFinite && start > 0 ? Int(start.rounded(.down)) : 0)
                    let speaker = searchHit?.matchedSpeaker ?? ""
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(speaker.isEmpty ? stamp : "\(stamp) · \(speaker)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.accent.opacity(0.9))
                        Text("“\(snippet)”")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if let excerpt {
                    Text(excerpt)
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            },
            meta: LibraryMetaRow(
                status: phase.isLive ? phase.label : nil,
                statusColor: phase.color,
                folder: folder?.name,
                hasAINotes: meeting.hasEnhancedNotes,
                hasAudio: meeting.hasAudio,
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
        Menu("Move to folder") {
            Button("No folder") {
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
        } message: { _ in
            Text("The recording, transcript, and notes will be removed.")
        }
    }
}
