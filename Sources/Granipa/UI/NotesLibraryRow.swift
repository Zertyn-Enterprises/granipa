import SwiftUI

struct NotesLibraryRow: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting

    private var folder: Folder? { app.folder(for: meeting) }
    private var phase: MeetingPipelinePhase { app.pipelinePhase(for: meeting) }
    private var excerpt: String {
        LibraryCopy.excerpt(
            summary: meeting.summary,
            enhancedNotesMarkdown: meeting.enhancedNotesMarkdown,
            notesMarkdown: meeting.notesMarkdown)
            ?? MeetingLibrary.notePreview(meeting)
    }

    var body: some View {
        let excerptText = excerpt
        let hasAI = meeting.enhancedNotesMarkdown?.contains(where: { !$0.isWhitespace }) == true
        Button {
            app.selectedMeetingID = meeting.id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(letterSource: meeting.title, fallbackIcon: "square.and.pencil", size: 34)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 10) {
                        Text(meeting.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(meeting.createdAt, format: .dateTime.hour().minute())
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .frame(height: 20)
                    Text(excerptText)
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LibraryMetaRow(
                        status: phase.isLive ? phase.label : nil,
                        statusColor: phase.color,
                        folder: folder?.name,
                        hasAINotes: hasAI,
                        duration: MeetingLibrary.durationLabel(
                            from: meeting.startedAt, to: meeting.endedAt),
                        date: meeting.createdAt)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 0)
        .contextMenu {
            MeetingRowContextMenu(meeting: meeting)
        }
        .accessibilityLabel("\(meeting.title), \(excerptText)")
    }
}
