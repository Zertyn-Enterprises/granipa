import SwiftUI

/// Acts on every selected task at once. Anything it does can be undone.
struct TaskSelectionBar: View {
    @Environment(AppState.self) private var app
    let selected: [TaskEntry]
    let visible: [TaskEntry]
    @Binding var selection: Set<TaskEntry.ID>?

    var body: some View {
        let done = !selected.isEmpty && selected.allSatisfy { $0.task.done == true }
        HStack(spacing: 8) {
            Text("\(selected.count) selected")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .padding(.trailing, 4)
            Button(selected.count == visible.count ? "Clear" : "Select all \(visible.count)") {
                selection = selected.count == visible.count ? [] : Set(visible.map(\.id))
            }
            .granipaSecondaryControl()
            Spacer(minLength: 0)
            Group {
                Menu {
                    Button("You") { assign("You") }
                    Button("Unassigned") { assign(nil) }
                    Divider()
                    ForEach(app.taskCatalog.people, id: \.self) { name in Button(name) { assign(name) } }
                } label: {
                    DropdownMenuChip(title: "Assign", icon: "person")
                }
                .neutralBorderlessMenu()
                .fixedSize()
                Button { apply(done ? "reopened" : "completed") { if ($0.done == true) == done { $0.toggle() } } } label: {
                    Label(done ? "Reopen" : "Complete", systemImage: done ? "arrow.uturn.backward" : "checkmark")
                }
                .granipaSecondaryControl()
                Button { apply("deleted") { $0.deletedAt = .now } } label: { Label("Delete", systemImage: "trash") }
                    .granipaSecondaryControl()
                    .keyboardShortcut(.delete, modifiers: .command)
                    .help("Delete the selected tasks (⌘⌫)")
            }
            .disabled(selected.isEmpty)
            .help(selected.isEmpty ? "Select a task first" : "")
            Button("Cancel") { selection = nil }
                .granipaSecondaryControl()
                .keyboardShortcut(.cancelAction)
        }
        .font(.system(size: 13))
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func assign(_ owner: String?) {
        apply(owner == nil ? "unassigned" : "assigned") { $0.owner = owner; $0.followUp = nil }
    }

    private func apply(_ verb: String, change: (inout PlannedTask) -> Void) {
        if app.editTasks(selected, verb: verb, change: change) { selection = nil }
    }
}
