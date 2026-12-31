import CoreGraphics
import Foundation

enum SidebarDestination: String, CaseIterable, Sendable, Hashable {
    case home
    case tasks
    case dictation
    case notes
    /// Transient in-app Settings. Not persisted. Not a library destination.
    case settings

    static var appDestinations: [SidebarDestination] {
        [.home, .tasks, .notes, .dictation]
    }

    var title: String {
        switch self {
        case .home: "Today"
        case .tasks: "Tasks"
        case .dictation: "Dictation"
        case .notes: "Notes"
        case .settings: "Settings"
        }
    }

    var icon: String {
        switch self {
        case .home: "sun.max"
        case .tasks: "checklist"
        case .dictation: "mic"
        case .notes: "square.and.pencil"
        case .settings: "gearshape"
        }
    }
}

enum SidebarHighlight: Equatable, Sendable {
    case destination(SidebarDestination)
    case folder(String)
}

enum InspectorContentKind: Equatable, Sendable {
    case none
    case dictationIdle
    case dictationLive
    case meeting

    var hasContent: Bool { self != .none }

    /// Wide windows open live Dictation by default. The rest stays closed
    /// until the toolbar toggle is used.
    var expandsByDefault: Bool {
        switch self {
        case .dictationLive: true
        case .none, .dictationIdle, .meeting: false
        }
    }
}

enum AppNavigation {
    static func highlight(
        destination: SidebarDestination,
        selectedFolderID: String?
    ) -> SidebarHighlight {
        if let selectedFolderID {
            return .folder(selectedFolderID)
        }
        return .destination(destination)
    }

    static func dictationShowsInspector(_ phase: DictationPhase) -> Bool {
        switch phase {
        case .preparing, .listening, .processing, .failed: true
        case .idle, .done: false
        }
    }

    /// Library destinations keep a toolbar occupant so Home and Dictation
    /// share titlebar geometry. Settings uses a different chrome.
    static func showsInspectorToggle(destination: SidebarDestination) -> Bool {
        destination != .settings
    }

    static func inspectorToggleEnabled(kind: InspectorContentKind) -> Bool {
        kind.hasContent
    }

    static func inspectorKind(
        destination: SidebarDestination,
        dictationShowsInspector: Bool,
        windowWidth _: CGFloat,
        meetingSelected: Bool = false
    ) -> InspectorContentKind {
        if destination == .settings { return .none }
        if destination == .dictation {
            return dictationShowsInspector ? .dictationLive : .dictationIdle
        }
        return meetingSelected ? .meeting : .none
    }

    struct SettingsReturn: Equatable, Sendable {
        var destination: SidebarDestination
        var selectedMeetingID: String?
        var selectedFolderID: String?

        static func snapshot(
            destination: SidebarDestination,
            selectedMeetingID: String?,
            selectedFolderID: String?
        ) -> SettingsReturn? {
            guard destination != .settings else { return nil }
            return SettingsReturn(
                destination: destination,
                selectedMeetingID: selectedMeetingID,
                selectedFolderID: selectedFolderID)
        }
    }

    static func leaveSettings(_ snapshot: SettingsReturn?) -> SettingsReturn {
        snapshot
            ?? SettingsReturn(
                destination: .home, selectedMeetingID: nil, selectedFolderID: nil)
    }
}

enum MeetingLibrary {
    static func isSearching(_ query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func acceptSearch(
        finishedQuery: String,
        currentQuery: String,
        cancelled: Bool
    ) -> Bool {
        !cancelled && finishedQuery == currentQuery
    }

    static func isNote(_ meeting: Meeting) -> Bool {
        (!meeting.hasAudio && meeting.status != .recording)
            || meeting.notesMarkdown.contains(where: { !$0.isWhitespace })
    }

    static func folderCounts(from meetings: [Meeting]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for meeting in meetings {
            if let folderID = meeting.folderID {
                counts[folderID, default: 0] += 1
            }
        }
        return counts
    }

    static func dayGroups(from meetings: [Meeting]) -> [(day: Date, meetings: [Meeting])] {
        meetings.groupedByDayDescending(date: \.createdAt).map { (day: $0.day, meetings: $0.items) }
    }

    static func durationLabel(from start: Date?, to end: Date?) -> String? {
        guard let start, let end else { return nil }
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds >= 3600 {
            return String(
                format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
