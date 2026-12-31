import SwiftUI

struct ProjectSuggestionsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [ProjectSuggestion]?
    @AppStorage("dismissedProjectSuggestions") private var dismissed = ""

    var body: some View {
        let hidden = Set(dismissed.split(separator: ",").map(String.init))
        let rows = suggestions?.filter { !hidden.contains($0.id) } ?? []
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Find projects").font(Theme.pageTitleFont)
                Spacer()
                if !hidden.isEmpty {
                    Button("Restore dismissed") { dismissed = "" }.buttonStyle(.plain)
                }
                Button("Done") { dismiss() }.granipaSecondaryControl().keyboardShortcut(.cancelAction)
            }
            Text("Repeated topics and calendar series in unfiled meetings and notes. Edit the name and select which sources belong together.")
                .foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            if suggestions == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                EmptyStateView(icon: "folder", title: "No more groups to review",
                    message: "Create a project in the sidebar or check again after your next meetings.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(rows) { group in
                            SuggestedProjectCard(group: group, selected: Set(group.sources.map(\.id)), name: group.name) {
                                dismissed = hidden.union([group.id]).sorted().joined(separator: ",")
                            }
                        }
                    }
                }
            }
        }
        .padding(22).frame(width: 638, height: 502).background(Theme.canvasBg)
        .task(id: app.libraryRevision) {
            let snapshot = app.organizerSnapshot
            let values = await TaskSupport.runDetached { snapshot.projectSuggestions() }
            if !Task.isCancelled { suggestions = values }
        }
    }
}

private struct SuggestedProjectCard: View {
    @Environment(AppState.self) private var app
    let group: ProjectSuggestion
    @State var selected: Set<String>
    @State var name: String
    let skip: () -> Void
    @State private var error: String?

    var body: some View {
        let existing = app.folders.contains { $0.name.localizedCaseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "folder").foregroundStyle(Theme.accentLight)
                TextField("Project name", text: $name).font(.system(size: 16, weight: .semibold)).textFieldStyle(.plain)
                Button("Dismiss", action: skip).buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
            }
            Text(group.reason + " · " + group.name).foregroundStyle(Theme.textSecondary).lineLimit(1)
            Divider()
            ForEach(group.sources) { item in
                Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: {
                    if $0 { selected.insert(item.id) } else { selected.remove(item.id) }
                })) {
                    HStack {
                        Image(systemName: item.isMeetingSource ? "waveform" : "note.text")
                        Text(item.title).lineLimit(1).help(item.title)
                        Spacer()
                        Text(LibraryCopy.dateLabel(item.createdAt)).foregroundStyle(Theme.textSecondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            if let error { Text(error).foregroundStyle(Theme.statusFailed) }
            HStack {
                let count = selected.reduce(0) { $0 + app.taskCatalog.openCounts[$1, default: 0] }
                Text("\(selected.count) selected  ·  \(count) open tasks").foregroundStyle(Theme.textSecondary)
                Spacer()
                Button(existing ? "Add to existing project" : "Create project") {
                    do { try app.applyProjectSuggestion(group, name: name, selected: selected) }
                    catch { self.error = error.localizedDescription }
                }
                .disabled(selected.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .granipaPrimaryControl()
            }
        }
        .font(.system(size: 13)).padding(16).card()
    }
}
