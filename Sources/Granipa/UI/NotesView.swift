import SwiftUI
import UniformTypeIdentifiers

struct NotesView: View {
    @Environment(AppState.self) private var app
    @State private var focused = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let notes = app.noteFilters.filtered(app.meetings, index: app.noteIndex)
        let selected = notes.first { $0.id == app.notesSelection } ?? notes.first
        HStack(spacing: 0) {
            if !focused || selected == nil {
                library(notes, selection: selected?.id)
                    .frame(minWidth: 226, idealWidth: 250, maxWidth: 262)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Theme.inspectorBg)
                Rectangle().fill(Theme.border).frame(width: 1)
            }
            if let selected {
                NoteEditor(document: app.noteIndex.document(selected), source: selected, focused: $focused)
                    .id(selected.id)
                    .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let filtered = app.noteFilters != NoteFilters(alphabetical: app.noteFilters.alphabetical)
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: "square.and.pencil", title: filtered ? "No notes match" : "No notes yet",
                        message: filtered
                            ? "Nothing fits this search or these filters."
                            : "Write anything you want to keep. What you write in a meeting shows up here too.")
                    HStack {
                        if filtered {
                            Button("Show all notes") { app.noteFilters = NoteFilters() }.granipaSecondaryControl()
                        }
                        Button("New note", action: create).granipaPrimaryControl()
                    }
                    .font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.canvasBg)
        .onChange(of: selected?.id, initial: true) { _, id in
            if let id { app.notesSelection = id }
        }
        .background {
            Button("New note", action: create)
                .keyboardShortcut("n", modifiers: .command).frame(width: 0, height: 0).opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func create() {
        let filters = app.noteFilters
        if app.newNote(projectID: filters.projectID, tag: filters.tag) {
            app.noteFilters.projectID = filters.projectID
            app.noteFilters.tag = filters.tag
        }
    }

    private func importNote() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let filters = app.noteFilters
        Task {
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    try String(contentsOf: url, encoding: .utf8)
                }.value
                let first = text.prefix { !$0.isNewline }
                let heading = first.hasPrefix("# ") && first.count > 2
                let title = heading ? String(first.dropFirst(2)) : url.deletingPathExtension().lastPathComponent
                let body = heading ? String(text.dropFirst(first.count).drop(while: \.isNewline)) : text
                let info = NoteInfo(id: UUID().uuidString, tags: [filters.tag].compactMap { $0 }, updatedAt: .now)
                let note = WorkspaceNote(title: title, markdown: body, projectID: filters.projectID, info: info, meetingIDs: [])
                try app.storeNote(note, previous: nil)
                app.openNote(note.id)
            } catch { app.loadError = error.localizedDescription }
        }
    }

    private func library(_ notes: [Meeting], selection: String?) -> some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("Notes").font(Theme.pageTitleFont)
                    Text("\(notes.count)").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    IconActionButton(systemImage: "square.and.arrow.down", help: "Import Markdown or text", action: importNote)
                    Button(action: create) {
                        Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .medium))
                    }
                    .granipaSecondaryControl()
                    .help("New note (⌘N)")
                    .accessibilityLabel("New note")
                }
                SearchFieldBar(placeholder: "Search notes", text: $app.noteFilters.query,
                               shortcut: "⌘F", focus: $searchFocused)
                    .background {
                        Button("Find notes") { searchFocused = true }
                            .keyboardShortcut("f", modifiers: .command)
                            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                    }
                HStack(spacing: 6) {
                    Menu {
                        Picker("Show", selection: $app.noteFilters.scope) {
                            ForEach(NoteFilters.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline)
                        Divider()
                        Button(app.noteFilters.alphabetical ? "Sort by latest edit" : "Sort by title") {
                            app.noteFilters.alphabetical.toggle()
                        }
                    } label: { DropdownMenuChip(title: app.noteFilters.scope.rawValue) }
                    .neutralBorderlessMenu()
                    .help("Choose which notes to show and their order")
                    Spacer(minLength: 0)
                    Menu {
                        Button("All projects") { app.noteFilters.projectID = nil }
                        ForEach(app.folders) { folder in
                            Button(folder.name) { app.noteFilters.projectID = folder.id }
                        }
                        Divider()
                        Button("All tags") { app.noteFilters.tag = nil }
                        ForEach(Array(Set(app.noteIndex.info.values.flatMap(\.tags))).sorted(), id: \.self) { tag in
                            Button("#\(tag)") { app.noteFilters.tag = tag }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .toolbarControl(active: app.noteFilters.projectID != nil || app.noteFilters.tag != nil)
                    }
                    .neutralBorderlessMenu()
                    .help("Filter by project or tag")
                    .accessibilityLabel("Filter by project and tag")
                }
                if let project = app.folders.first(where: { $0.id == app.noteFilters.projectID }) {
                    filterLabel(project.name) { app.noteFilters.projectID = nil }
                }
                if let tag = app.noteFilters.tag {
                    filterLabel("#" + tag) { app.noteFilters.tag = nil }
                }
            }
            .padding(.horizontal, 15).padding(.top, 24).padding(.bottom, 12)
            Rectangle().fill(Theme.border).frame(height: 1)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(notes) { item in
                            noteRow(item, selected: selection == item.id)
                        }
                    }
                    .padding(8)
                }
                .scrollIndicators(.hidden)
                .onChange(of: selection, initial: true) { _, id in
                    if let id { reader.scrollTo(id) }
                }
            }
        }
    }

    private func filterLabel(_ title: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack {
                Text(title).lineLimit(1)
                Image(systemName: "xmark.circle.fill")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.accentLight)
        }
        .buttonStyle(.plain)
        .help("Stop filtering by \(title)")
    }

    private func noteRow(_ meeting: Meeting, selected: Bool) -> some View {
        let info = app.noteIndex.info[meeting.id]
        let preview = LibraryCopy.excerpt(summary: nil, enhancedNotesMarkdown: nil, notesMarkdown: meeting.notesMarkdown)
        let count = app.taskCatalog.openCounts[meeting.id, default: 0]
        return Button {
            app.notesSelection = meeting.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    if info?.pinned == true {
                        Image(systemName: "pin.fill").foregroundStyle(Theme.accentLight).font(.caption)
                    }
                    Text(meeting.title.isEmpty ? "Untitled note" : meeting.title)
                        .font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                }
                Text(preview ?? "Empty note")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                    .lineLimit(2).lineSpacing(2).multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(LibraryCopy.dateLabel(info?.updatedAt ?? meeting.createdAt))
                    if let folder = app.folder(for: meeting) {
                        Text("·  " + folder.name).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if count > 0 {
                        Label("\(count)", systemImage: "checklist").fixedSize()
                            .help(count == 1 ? "1 open task" : "\(count) open tasks")
                    }
                    if meeting.isMeetingSource || app.noteIndex.links[meeting.id]?.isEmpty == false {
                        Image(systemName: "link").help("Linked to a meeting")
                            .accessibilityLabel("Linked to a meeting")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.cardElevated : Color.clear, in: RoundedRectangle(cornerRadius: Theme.radiusM))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: Theme.radiusM)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct NoteOutlineMenu: View {
    @Environment(AppState.self) private var app
    let projectID: String?
    @Binding var markdown: String
    var body: some View {
        Menu {
            if let projectID {
                Button("Project review with current tasks") {
                    if !markdown.isEmpty { markdown += "\n\n" }
                    markdown += ProjectBrief(projectID, app: app).outline
                }
                Divider()
            }
            Button("Meeting notes") { append(["Agenda", "Decisions", "Next steps"]) }
            Button("Project brief") { append(["Goal", "Scope", "Milestones", "Open questions"]) }
            Button("Weekly review") { append(["Progress", "Waiting on", "Priorities"]) }
        } label: {
            DropdownMenuChip(title: "Outline", icon: "list.bullet.indent")
        }
        .neutralBorderlessMenu()
        .help("Add headings to start from")
    }

    private func append(_ titles: [String]) {
        if !markdown.isEmpty { markdown += "\n\n" }
        markdown += titles.map { "## \($0)\n\n" }.joined(separator: "\n")
    }
}

struct MeetingNotesMenu: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting
    let flush: () -> Bool

    var body: some View {
        let linked = app.meetings.filter { app.noteIndex.links[$0.id]?.contains(meeting.id) == true }
        Menu {
            Button("Open in Notes") {
                guard flush() else { return }
                if app.note(meeting.id) == nil {
                    do {
                        guard let source = app.meetings.first(where: { $0.id == meeting.id }) else { return }
                        let document = app.noteIndex.document(source)
                        try app.storeNote(document, previous: document)
                    } catch { app.loadError = error.localizedDescription; return }
                }
                app.openNote(meeting.id)
            }
            if meeting.isMeetingSource {
                Button("New linked note") {
                    if flush() { app.newNote(projectID: meeting.folderID, meetingID: meeting.id) }
                }
            }
            if !linked.isEmpty {
                Section("Linked notes") {
                    ForEach(linked) { note in
                        Button(note.title) { if flush() { app.openNote(note.id) } }
                    }
                }
            }
        } label: {
            Text(linked.isEmpty ? "Notes" : "Notes (\(linked.count))")
        }
    }
}
