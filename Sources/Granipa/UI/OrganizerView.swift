import SwiftUI

struct OrganizerView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    var meetingID: String?
    @State private var discovering = false
    @State private var showAll = false
    @State private var scanning = false
    @State private var scanned = 0
    @State private var total = 0
    @State private var error: String?
    @State private var editing: TaskDraft?

    var body: some View {
        let meetings = app.meetings.filter {
            $0.isMeetingSource && $0.status == .ready && (meetingID == nil || meetingID == $0.id)
        }
        let reviews = app.organizerReviews
        let pending = meetings.filter { reviews[$0.id] != nil }
        let nothingToScan = meetings.allSatisfy { app.organizerStates[$0.id]?.payload.scanned == true }
        let rows = showAll || meetingID != nil ? meetings : pending
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Organizer").font(Theme.pageTitleFont)
                Spacer()
                if meetingID == nil {
                    Button("Find projects") { discovering = true }.granipaSecondaryControl().disabled(scanning)
                        .help(scanning ? "Available once the scan ends" : "Suggest projects from your meetings")
                    Button(scanning ? "Stop scan" : "Scan past meetings") { scanning.toggle() }
                        .granipaSecondaryControl()
                        .disabled(!scanning && nothingToScan)
                        .help(meetings.isEmpty ? "There are no finished meetings to scan yet"
                            : nothingToScan ? "All past meetings are already scanned"
                            : "Looks for suggestions in past meetings, on this Mac. Nothing changes by itself.")
                }
                Button("Done") { dismiss() }.granipaSecondaryControl()
                    .keyboardShortcut(.cancelAction)
            }
            if meetingID == nil {
                UnderlinedTabStrip(items: [
                    UnderlinedTabItem(id: false, title: "Review", count: pending.count),
                    UnderlinedTabItem(id: true, title: "All meetings", count: meetings.count)
                ], selection: showAll, onSelect: { showAll = $0 })
            }
            if scanning {
                ProgressView("Checking \(scanned) of \(total) on this Mac", value: Double(scanned), total: Double(max(1, total)))
            } else {
                Text("Past meetings get suggestions only. Review the evidence before closing a task.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
            }
            if let error {
                InlineNoticeBanner(tone: .warning, text: error, actionTitle: "Dismiss", onAction: { self.error = nil })
            }
            if rows.isEmpty {
                EmptyStateView(icon: "checkmark.circle", title: "Nothing to review",
                    message: meetings.isEmpty ? "New meetings will appear here after recording." :
                        "Scan past meetings or open All meetings to check one again.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(rows) { meeting in
                            OrganizerCard(meeting: meeting, review: reviews[meeting.id], editing: $editing, error: $error)
                        }
                    }
                    .padding(.bottom, 22)
                }
            }
        }
        .padding([.horizontal, .top], 22)
        .frame(width: 684, height: 548, alignment: .top)
        .background(Theme.canvasBg)
        .sheet(isPresented: $discovering) { ProjectSuggestionsView() }
        .sheet(item: $editing) { TaskEditor(draft: $0) }
        .task(id: scanning) {
            guard scanning else { return }
            let ids = meetings.reversed().compactMap { item in
                app.organizerStates[item.id]?.payload.scanned == true ? nil : item.id
            }
            total = ids.count
            scanned = 0
            error = nil
            for id in ids {
                if Task.isCancelled { return }
                do {
                    try await app.organizeMeeting(id, mode: .review, requested: true)
                } catch is CancellationError {
                    return
                } catch {
                    self.error = error.localizedDescription
                }
                scanned += 1
            }
            scanning = false
        }
    }
}

private struct OrganizerCard: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    let review: OrganizerState?
    @Binding var editing: TaskDraft?
    @Binding var error: String?
    @State private var saving = false

    private var data: OrganizerState.Findings { review?.payload ?? .init() }
    private var busy: Bool { saving || app.organizing.contains(meeting.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button {
                    dismiss()
                    app.openMeeting(meeting.id)
                } label: {
                    HStack(spacing: 6) {
                        Text(meeting.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        Image(systemName: "arrow.up.right").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                Text(LibraryCopy.dateLabel(meeting.createdAt)).foregroundStyle(Theme.textSecondary)
                if busy { ProgressView().controlSize(.small) }
                if review != nil {
                    Button("Dismiss") { decide(.dismiss) }.granipaSecondaryControl()
                        .help("Keep current assignments and links. Leave tasks unchanged.")
                }
                IconActionButton(systemImage: "arrow.clockwise", help: "Check this meeting again") {
                    perform { try await app.organizeMeeting(meeting.id, mode: .review, requested: true) }
                }
            }
            project
            ForEach(data.linkedNotes, id: \.self) { id in
                if app.noteIndex.links[id]?.contains(meeting.id) == true {
                    noteRow(id, linked: true)
                }
            }
            ForEach(data.suggestedNotes, id: \.self) { id in
                if app.noteIndex.links[id]?.contains(meeting.id) != true {
                    noteRow(id, linked: false)
                }
            }
            ForEach(data.followUps) { match in
                if let row = app.taskCatalog[match.id], match.matches(row), row.folderID == meeting.folderID {
                    Divider()
                    followUp(match, row: row)
                }
            }
            if app.organizerStates[meeting.id]?.payload.scanned != true {
                Button("Find connections") {
                    perform { try await app.organizeMeeting(meeting.id, mode: .review, requested: true) }
                }.granipaSecondaryControl()
            }
        }
        .font(.system(size: 12.5, weight: .medium))
        .disabled(busy)
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private var project: some View {
        if let folder = app.folder(for: meeting) {
            let automatic = data.automaticProjectID == folder.id
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Label(folder.name, systemImage: "folder").foregroundStyle(Theme.accentLight)
                    if automatic, let reason = data.projects.first?.reasons.first {
                        Text("Filed automatically · " + reason).foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer()
                if automatic {
                    Button("Undo") { decide(.file(nil)) }.granipaSecondaryControl()
                        .help("Remove the automatic assignment and the links created with it.")
                    Button("Keep") { decide(.keepProject) }.granipaSecondaryControl()
                }
            }
        } else {
            ForEach(data.projects) { suggestion in
                if let folder = app.folders.first(where: { $0.id == suggestion.id }) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(folder.name, systemImage: "folder").foregroundStyle(Theme.accentLight)
                            Text(suggestion.reasons.joined(separator: " · ")).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Button("Assign") { decide(.file(folder.id)) }.granipaSecondaryControl()
                    }
                }
            }
            HStack {
                Menu {
                    ForEach(app.folders) { folder in
                        Button(folder.name) { decide(.file(folder.id)) }
                    }
                } label: {
                    DropdownMenuChip(title: "Choose project", icon: "folder")
                }
                .neutralBorderlessMenu()
                .disabled(app.folders.isEmpty)
                if !data.projects.isEmpty {
                    Button("Leave unfiled") { decide(.keepProject) }.buttonStyle(.plain)
                        .foregroundStyle(Theme.textSecondary)
                } else if data.scanned {
                    Text("No clear project match").foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    @ViewBuilder private func noteRow(_ id: String, linked: Bool) -> some View {
        if let note = app.note(id) {
            HStack {
                Button {
                    dismiss()
                    app.openNote(id)
                } label: {
                    Label(note.title, systemImage: "note.text").lineLimit(1)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(linked ? "Linked automatically" : "Related note").foregroundStyle(Theme.textSecondary)
                if linked {
                    Button("Unlink") { decide(.unlink(id)) }.granipaSecondaryControl()
                } else {
                    Button("Skip") { decide(.skipNote(id)) }.buttonStyle(.plain)
                    Button("Link") { decide(.link(id)) }.granipaSecondaryControl()
                }
            }
        }
    }

    private func followUp(_ match: OrganizerState.FollowUp, row: TaskEntry) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(match.possibleDelivery ? "Possible completion" : "Related commitment",
                      systemImage: match.possibleDelivery ? "checkmark.circle" : "link")
                    .foregroundStyle(match.possibleDelivery ? Theme.accentLight : Theme.textSecondary)
                Spacer()
                if let seconds = match.seconds {
                    Button {
                        dismiss()
                        app.openMeeting(meeting.id, jumpingTo: TranscriptJump(
                            meetingID: meeting.id, segmentID: match.segmentID, seconds: seconds, highlightQuery: nil))
                    } label: {
                        Label(LiveStageFormat.elapsed(Int(seconds)), systemImage: "waveform")
                            .monospacedDigit()
                    }
                    .buttonStyle(.plain)
                    .help("Open the transcript here")
                } else {
                    Text(match.generated ? "AI notes" : "Meeting notes").foregroundStyle(Theme.textSecondary)
                }
            }
            Text("“" + match.evidence + "”").font(.system(size: 14)).lineSpacing(3)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    editing = TaskDraft(entry: row)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.task.text).font(.system(size: 13, weight: .semibold))
                        Text(row.owner.name + " · " + row.source)
                            .foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .help("Review the original task")
                Spacer(minLength: 5)
                Button(match.possibleDelivery ? "Keep open" : "Reviewed") {
                    decide(.resolve(match, completed: false))
                }
                .granipaSecondaryControl()
                if match.possibleDelivery {
                    Button("Mark done") { decide(.resolve(match, completed: true)) }.granipaPrimaryControl()
                }
            }
        }
    }

    private func decide(_ decision: AppState.OrganizerDecision) {
        perform { try await app.reviewOrganization(decision, for: meeting.id) }
    }

    private func perform(_ action: @MainActor @escaping () async throws -> Void) {
        saving = true
        Task {
            defer { saving = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}
