import SwiftUI

/// What the person has to do next to what others owe them. The start of the
/// day, and of every project.
struct TaskBoard: View {
    @Environment(AppState.self) private var app
    var projectID: String?
    @State private var today = TaskDay(.now)
    @State private var draft: TaskDraft?

    private static let limit = 5

    var body: some View {
        let mine = results(.mine)
        let waiting = results(.waiting)
        let triage = mine.counts[.triage, default: 0]
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    column(.mine, mine).frame(minWidth: 300, idealWidth: 300, maxHeight: .infinity, alignment: .top)
                    column(.waiting, waiting).frame(minWidth: 300, idealWidth: 300, maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 14) {
                    column(.mine, mine)
                    column(.waiting, waiting)
                }
            }
            if triage > 0 {
                Button { app.showProjectTasks(projectID, scope: .triage) } label: {
                    HStack(spacing: 6) {
                        Text(triage == 1 ? "1 task needs a quick decision" : "\(triage) tasks need a quick decision")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight(cornerRadius: 6)
            }
        }
        .sheet(item: $draft) { TaskEditor(draft: $0) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = TaskDay(.now) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            today = TaskDay(.now)
        }
    }

    private func results(_ scope: TaskScope) -> TaskFilters.Results {
        TaskFilters(scope: scope, grouping: .date, folderID: projectID)
            .results(in: app.taskCatalog.entries, today: today, review: app.taskReview(today: today))
    }

    private func column(_ scope: TaskScope, _ results: TaskFilters.Results) -> some View {
        let rows = results.sections.flatMap(\.rows).prefix(Self.limit)
        return VStack(alignment: .leading, spacing: 2) {
            Button { app.showProjectTasks(projectID, scope: scope) } label: {
                HStack(spacing: 7) {
                    Text(scope.rawValue)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    if results.total > 0 {
                        Text("\(results.total)")
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 6)
            .accessibilityLabel("\(scope.rawValue), \(results.total) tasks. Show all")
            if rows.isEmpty {
                Text(scope == .mine ? "Nothing pending. Tasks from your meetings land here."
                     : "Nobody owes you anything. What others promise in your meetings lands here.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 12)
            } else {
                ForEach(rows) { row($0, owner: scope == .waiting) }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func row(_ entry: TaskEntry, owner: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            TaskCheckbox(entry: entry)
            Button { draft = TaskDraft(entry: entry) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.task.text)
                        .font(.system(size: 13))
                        .lineSpacing(1.5)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                    HStack(alignment: .top, spacing: 5) {
                        if let day = entry.task.nextDay {
                            TaskDateLabel(day: day, today: today, followUp: entry.task.due != day).fixedSize()
                            Text("·")
                        } else if entry.task.inMyDay == true {
                            Text("Today").foregroundStyle(Theme.accentLight)
                            Text("·")
                        }
                        Text(owner ? entry.owner.name : entry.source).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(entry.task.text)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .contextMenu {
            if let id = entry.meetingID { Button("Open meeting") { app.openSource(id) } }
        }
    }
}
