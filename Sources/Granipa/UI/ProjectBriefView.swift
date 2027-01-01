import SwiftUI

struct ProjectBriefView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        let brief = ProjectBrief(id, app: app)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(brief.name).font(Theme.pageTitleFont).lineLimit(1)
                Spacer()
                Button("New review note") {
                    let info = NoteInfo(id: UUID().uuidString, updatedAt: .now)
                    let note = WorkspaceNote(title: brief.name + " · " + TaskDay(.now).iso,
                        markdown: brief.outline, projectID: id, info: info,
                        meetingIDs: Set(brief.sources.filter(\.isMeetingSource).prefix(5).map(\.id)))
                    do {
                        try app.storeNote(note, previous: nil)
                        dismiss()
                        app.openNote(note.id)
                    } catch { app.loadError = error.localizedDescription }
                }.granipaPrimaryControl()
                    .help("Start a note with this project’s tasks and decisions")
                Button("Done") { dismiss() }.granipaSecondaryControl().keyboardShortcut(.cancelAction)
            }
            Button {
                dismiss()
                app.showProjectTasks(id)
            } label: {
                Label(brief.tasks.count == 1 ? "1 open task" : "\(brief.tasks.count) open tasks", systemImage: "checklist")
            }
            .foregroundStyle(Theme.accentLight).buttonStyle(.plain)
            .help("See them in Tasks")
            if brief.sources.isEmpty {
                EmptyStateView(icon: "folder", title: "Nothing in this project yet",
                               message: "Its meetings and notes appear here, with what was decided in each one.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(brief.sources) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    dismiss()
                                    app.openSource(item.id)
                                } label: {
                                    HStack {
                                        Image(systemName: item.isMeetingSource ? "waveform" : "note.text")
                                        Text(item.title).fontWeight(.semibold).lineLimit(1)
                                        Spacer()
                                        Text(LibraryCopy.dateLabel(item.createdAt)).foregroundStyle(Theme.textSecondary)
                                        Image(systemName: "arrow.up.right")
                                    }
                                }.buttonStyle(.plain)
                                if let summary = item.summary, !summary.isEmpty {
                                    Text(summary).lineLimit(3).foregroundStyle(Theme.textSecondary)
                                }
                                let decisions = ProjectBrief.decisions(in: item)
                                if !decisions.isEmpty {
                                    Text("Decisions").fontWeight(.semibold)
                                    ForEach(decisions, id: \.self) { Text("• " + $0).textSelection(.enabled) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(15).card()
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        }
        .font(.system(size: 13)).padding([.horizontal, .top], 24).frame(width: 640, height: 525, alignment: .top).background(Theme.canvasBg)
    }
}
