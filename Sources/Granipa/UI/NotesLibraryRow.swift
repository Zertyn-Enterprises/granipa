import SwiftUI

struct NotesLibraryRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting

    var body: some View {
        let phase = app.pipelinePhase(for: meeting)
        let excerpt = LibraryCopy.excerpt(
            summary: meeting.summary,
            enhancedNotesMarkdown: meeting.enhancedNotesMarkdown,
            notesMarkdown: meeting.notesMarkdown)
            ?? MeetingLibrary.notePreview(meeting)
        MeetingRowShell(
            meeting: meeting,
            fallbackIcon: "square.and.pencil",
            onOpen: { app.openNote(meeting.id) },
            middle: {
                Text(excerpt)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            },
            meta: LibraryMetaRow(
                status: phase.isLive ? phase.label : nil,
                statusColor: phase.color,
                folder: app.folder(for: meeting)?.name,
                hasAINotes: meeting.hasEnhancedNotes,
                openActionItems: app.taskCatalog.openCounts[meeting.id, default: 0],
                duration: MeetingLibrary.durationLabel(from: meeting.startedAt, to: meeting.endedAt)))
        .accessibilityLabel("\(meeting.title), \(excerpt)")
    }
}
