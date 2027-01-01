import SwiftUI

struct TaskDraft: Identifiable {
    let id = UUID()
    let entry: TaskEntry?
    var meetingID: String?
    var projectID: String?
    var task: PlannedTask

    init(entry: TaskEntry? = nil, meetingID: String? = nil, owner: String? = "You") {
        self.entry = entry
        self.meetingID = entry?.meetingID ?? meetingID
        self.projectID = entry?.folderID
        task = entry?.task ?? PlannedTask(text: "", owner: owner)
    }
}

struct TaskEditor: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var draft: TaskDraft
    var onCreate: ((PlannedTask, String?) -> Void)?
    @State private var error: String?
    @State private var calendarFor: String?
    @State private var pickedDate = Date.now
    @FocusState private var titleFocused: Bool

    private var owner: Binding<String> {
        Binding(get: { draft.task.owner ?? "" }, set: { draft.task.owner = $0 })
    }

    private func save(toggling: Bool = false) {
        var task = draft.task
        if toggling { task.toggle() }
        task.text = task.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = TaskOwner(task.owner)
        if name != TaskOwner(draft.entry?.task.owner) || draft.entry == nil {
            task.owner = name == .unassigned ? nil : name.name
        }
        do {
            try app.saveTask(task, replacing: draft.entry, meetingID: draft.meetingID, projectID: draft.projectID ?? "")
            if draft.entry == nil {
                let project = draft.meetingID.map { id in app.meetings.first { $0.id == id }?.folderID } ?? draft.projectID
                onCreate?(task, project)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(draft.entry == nil ? "New task" : "Task details")
                    .font(Theme.pageTitleFont)
                Spacer()
                TaskFlagButton(flag: .day, selected: draft.task.inMyDay == true) {
                    draft.task.inMyDay = draft.task.inMyDay != true
                }
                TaskFlagButton(flag: .important, selected: draft.task.important == true) {
                    draft.task.important = draft.task.important != true
                }
            }
            TextField("What needs to happen?", text: $draft.task.text, axis: .vertical)
                .lineLimit(1...4)
                .focused($titleFocused)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .medium))
                .padding(12)
                .card(cornerRadius: Theme.radiusS)
            VStack(spacing: 12) {
                field("Assigned to", icon: "person") {
                    TextField("Unassigned", text: owner)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Assigned to")
                    Menu {
                        Button("You") { draft.task.owner = "You" }
                        Button("Unassigned") { draft.task.owner = nil }
                        Divider()
                        ForEach(app.taskCatalog.people, id: \.self) { name in
                            Button(name) { draft.task.owner = name }
                        }
                    } label: {
                        Image(systemName: "chevron.down").frame(width: 24, height: 22)
                    }
                    .neutralBorderlessMenu()
                    .accessibilityLabel("Choose person")
                }
                divider
                field("Source", icon: "doc.text") {
                    if let entry = draft.entry {
                        Text(entry.source).lineLimit(1)
                    } else {
                        Menu {
                            Button("Personal") { draft.meetingID = nil }
                            Divider()
                            ForEach(app.meetings) { meeting in
                                Button("\(meeting.title) · \(LibraryCopy.dateLabel(meeting.createdAt))") {
                                    draft.meetingID = meeting.id
                                }
                            }
                        } label: {
                            Text(app.meetings.first { $0.id == draft.meetingID }?.title ?? "Personal")
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down").frame(width: 24)
                        }
                        .neutralBorderlessMenu()
                        .accessibilityLabel("Choose meeting or note")
                    }
                }
                if draft.meetingID == nil, !app.folders.isEmpty {
                    divider
                    field("Project", icon: "folder") {
                        Menu {
                            Picker("Project", selection: $draft.projectID) {
                                Text("No project").tag(nil as String?)
                                ForEach(app.folders) { folder in Text(folder.name).tag(Optional(folder.id)) }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        } label: {
                            Text(app.folders.first { $0.id == draft.projectID }?.name ?? "No project")
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down").frame(width: 24)
                        }
                        .neutralBorderlessMenu()
                        .accessibilityLabel("Choose project")
                    }
                }
                divider
                dateField("Due date", icon: "calendar", selection: $draft.task.due)
                divider
                dateField("Follow up", icon: "arrow.turn.up.left", selection: $draft.task.followUp)
            }
            .padding(16)
            .card()
            Text("Private notes")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            TextEditor(text: Binding(get: { draft.task.note ?? "" }, set: { draft.task.note = $0.isEmpty ? nil : $0 }))
                .scrollContentBackground(.hidden)
                .font(.system(size: 13))
                .lineSpacing(3)
                .frame(height: 76)
                .padding(9)
                .card(cornerRadius: Theme.radiusS)
                .accessibilityLabel("Private notes")
                .overlay(alignment: .topLeading) {
                    if draft.task.note?.isEmpty != false {
                        Text("Anything you want to remember. It stays with the task.")
                            .foregroundStyle(Theme.textTertiary)
                            .font(.system(size: 13))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.top, -8)
            if let error {
                Text(error).font(.callout).foregroundStyle(Theme.statusFailed)
            }
            HStack(spacing: 10) {
                if draft.entry != nil {
                    Button(draft.task.done == true ? "Reopen" : "Mark complete") {
                        save(toggling: true)
                    }
                    .granipaSecondaryControl()
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .granipaSecondaryControl()
                    .keyboardShortcut(.cancelAction)
                let untitled = draft.task.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(draft.entry == nil ? "Create task" : "Save") { save() }
                    .granipaPrimaryControl()
                    .keyboardShortcut(.defaultAction)
                    .disabled(untitled)
                    .help(untitled ? "Write what needs to happen first" : "")
            }
        }
        .padding(24)
        .frame(width: 498)
        .foregroundStyle(Theme.textPrimary)
        .background(Theme.canvasBg)
        .onAppear { titleFocused = draft.entry == nil }
    }

    private var divider: some View {
        Rectangle().fill(Theme.borderSubtle).frame(height: 1)
    }

    private func field<Content: View>(_ label: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 17).foregroundStyle(Theme.textSecondary)
            Text(label).foregroundStyle(Theme.textSecondary).frame(width: 94, alignment: .leading)
            HStack(spacing: 6) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .frame(minHeight: 24)
    }

    private func dateField(_ label: String, icon: String, selection: Binding<TaskDay?>) -> some View {
        field(label, icon: icon) {
            if selection.wrappedValue != nil {
                DatePicker(label, selection: Binding(
                    get: { selection.wrappedValue?.date ?? .now },
                    set: { selection.wrappedValue = TaskDay($0) }), displayedComponents: .date)
                    .labelsHidden()
                Spacer()
                Button { selection.wrappedValue = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityLabel("Clear \(label)")
            } else {
                dateChip("Today") { selection.wrappedValue = TaskDay(.now) }
                dateChip("Tomorrow") { selection.wrappedValue = TaskDay(Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now) }
                dateChip("Pick date…") {
                    pickedDate = .now
                    calendarFor = label
                }
                .popover(isPresented: Binding(
                    get: { calendarFor == label }, set: { if !$0 { calendarFor = nil } })
                ) {
                    VStack(alignment: .trailing) {
                        DatePicker(label, selection: $pickedDate, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .labelsHidden()
                        Button("Set date") {
                            calendarFor = nil
                            selection.wrappedValue = TaskDay(pickedDate)
                        }
                        .granipaPrimaryControl()
                    }
                    .padding(12)
                }
            }
        }
    }

    private func dateChip(_ title: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Theme.fillSubtle, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 7)
    }
}
