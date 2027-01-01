import SwiftUI

struct ReviewDetail: View {
    @Environment(AppState.self) private var app
    let entry: TaskEntry
    let item: TaskReview.Item
    let today: TaskDay
    let scope: TaskScope
    @State private var comparing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if item.groupedWith != nil {
                Button("Grouped for review · Separate") { app.editTask(entry) { $0.reviewWith = nil } }
                    .foregroundStyle(Theme.accentLight)
            } else if !item.repeats.isEmpty {
                Menu {
                    ForEach(item.repeats, id: \.self) { id in
                        if let other = app.taskCatalog[id] {
                            Section(other.source) {
                                if let source = other.meetingID { Button("Open source") { app.openSource(source) } }
                                Button("Separate") { app.editTask(other) { $0.reviewWith = nil } }
                            }
                        }
                    }
                } label: { Label("Reviewed together · \(item.repeats.count + 1)", systemImage: "link") }
                .neutralBorderlessMenu()
            }
            if scope == .triage {
                HStack(spacing: 14) { decision }.foregroundStyle(Theme.accentLight)
            }
            if let mention = item.mention {
                Button {
                    let evidence = mention.evidence
                    let jump = evidence.seconds.map {
                        TranscriptJump(meetingID: mention.meetingID, segmentID: evidence.segmentID,
                                       seconds: $0, highlightQuery: nil)
                    }
                    app.openMeeting(mention.meetingID, jumpingTo: jump)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.right")
                        Text("Mentioned " + TaskDay(mention.date).shortLabel).fixedSize()
                        Text("“" + mention.evidence.evidence + "”").lineLimit(1)
                    }
                }
                .foregroundStyle(Theme.textSecondary)
                .help(mention.evidence.evidence)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
    }

    /// One tap settles the most likely answer; the rest is in the task itself.
    @ViewBuilder private var decision: some View {
        switch item.reason {
        case .delivery:
            Button("Mark done") { app.editTask(entry) { $0.toggle() } }
            Button("Still open") { app.editTask(entry) { $0.recordReview(on: today) } }
                .help("Keep the task open and stop asking")
        case .dateHint:
            if let hint = item.hint {
                Button("Set due date: " + hint.day.shortLabel) { app.editTask(entry) { $0.due = hint.day } }
                    .help("Mentioned as “\(hint.phrase)”")
                Button("Leave without date") { app.editTask(entry) { $0.recordReview(on: today) } }
                    .help("Keep the task as it is and stop suggesting a date")
            }
        case .duplicate:
            if let id = item.duplicate, let original = app.taskCatalog[id] {
                Button("Compare") { comparing = true }
                    .help("See it next to the task it looks like")
                    .popover(isPresented: $comparing) { compare(with: original) }
            }
        default: EmptyView()
        }
        if entry.owner == .unassigned {
            Button("It’s mine") { app.editTask(entry) { $0.owner = "You" } }
                .help("Assign it to you. Open the task to assign it to someone else.")
        }
    }

    private func compare(with original: TaskEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Same commitment?").font(.headline)
            ForEach([original, entry]) { row in
                Text(row.task.text).font(.body).fixedSize(horizontal: false, vertical: true)
                Text(row.source + " · " + TaskDay(row.task.addedAt ?? row.createdAt).shortLabel)
                    .foregroundStyle(Theme.textSecondary)
            }
            Text("Share one inactivity reminder. Both originals, dates and completion states stay separate.")
                .foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Keep separate") {
                    comparing = false
                    app.editTask(entry) { $0.recordReview(on: today) }
                }.granipaSecondaryControl()
                Button("Review together") {
                    comparing = false
                    app.editTask(entry) { $0.reviewWith = original.id }
                }.granipaPrimaryControl()
            }
        }.padding(16).frame(width: 350)
    }
}
