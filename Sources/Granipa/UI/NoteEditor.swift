import SwiftUI

struct NoteEditor: View {
    @Environment(AppState.self) private var app
    let document: WorkspaceNote
    let source: Meeting
    @Binding var focused: Bool
    @State private var words = 0
    @State private var draft: WorkspaceNote
    @State private var baseline: WorkspaceNote
    @State private var textSelection: TextSelection?
    @State private var preview = false
    @State private var taskDraft: TaskDraft?
    @State private var showingTasks = false
    @State private var showTags = false
    @State private var showMeetings = false
    @State private var tags = ""
    @State private var history: [NoteVersion]?
    @State private var versionCount = 0
    @State private var pending: Task<Void, Never>?
    @State private var error: String?
    @FocusState private var writing: Bool

    init(document: WorkspaceNote, source: Meeting, focused: Binding<Bool>) {
        self.document = document
        self.source = source
        _focused = focused
        _draft = State(initialValue: document)
        _baseline = State(initialValue: document)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(alignment: .leading, spacing: 14) {
                if let error {
                    InlineNoticeBanner(text: error, actionTitle: "Save a copy", onAction: {
                        let original = draft.id
                        if app.newNote(copy: draft) {
                            pending?.cancel()
                            app.pendingEdits.remove(original)
                            app.unsavedNotes[original] = nil
                            draft = baseline
                        }
                    })
                }
                TextField("Untitled note", text: $draft.title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.meetingTitleFont)
                    .lineLimit(1...3)
                attributes
                if !draft.info.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(draft.info.tags, id: \.self) { tag in
                                Button("#" + tag) {
                                    if save() { app.noteFilters.tag = tag }
                                }.buttonStyle(.plain).foregroundStyle(Theme.accentLight)
                            }
                        }
                    }.font(.system(size: 12, weight: .medium))
                }
                if !preview {
                    formatBar
                }
                if preview {
                    ScrollView {
                        MarkdownBlocksView(blocks: MarkdownParser.parse(draft.markdown)) { index in
                            MarkdownParser.toggleChecklist(at: index, in: &draft.markdown)
                        }
                            .environment(\.openURL, OpenURLAction { url in
                                guard url.scheme == "granipa-note" else { return .systemAction }
                                guard let id = WorkspaceNote.linkedID(url), app.note(id) != nil else {
                                    ToastController.shared.show("Linked note unavailable", style: .warning)
                                    return .discarded
                                }
                                if save() { app.openNote(id) }
                                return .handled
                            })
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 30)
                    }
                } else {
                    TextEditor(text: $draft.markdown, selection: $textSelection)
                        .font(.system(size: 15))
                        .lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .focused($writing)
                        .overlay(alignment: .topLeading) {
                            if draft.markdown.isEmpty {
                                Text("Start writing or choose an outline…")
                                    .foregroundStyle(Theme.textTertiary)
                                    .font(.system(size: 15))
                                    .padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                        // The editor insets its text; line it up with the title.
                        .padding(.leading, -5)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .frame(maxWidth: Theme.maxReadingColumnWidth, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity)
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 10) {
                Text(words == 1 ? "1 word" : "\(words.formatted()) words")
                Spacer()
                if error != nil {
                    Button("Retry") { save() }.buttonStyle(.plain)
                } else {
                    Image(systemName: pending == nil ? "checkmark.circle" : "clock")
                    Text(pending == nil ? "Saved" : "Saving…")
                }
            }
            .foregroundStyle(Theme.textSecondary)
            .font(.system(size: 12))
            .padding(.horizontal, 23).padding(.vertical, 12)
        }
        .onAppear {
            if draft.markdown.isEmpty && draft.title == "Untitled note" { writing = true }
            if let recovered = app.unsavedNotes[draft.id] {
                draft = recovered
                error = "An unsaved draft is available. Save a copy or retry."
            }
        }
        .task(id: baseline.markdown) {
            let text = baseline.markdown
            let count = await TaskSupport.runDetached { DictationStats.wordCount(in: text) }
            if !Task.isCancelled { words = count }
        }
        .onChange(of: document) { _, latest in
            guard latest != baseline else { return }
            if draft == baseline {
                textSelection = nil
                draft = latest
                baseline = latest
            } else {
                pending?.cancel()
                error = "This note changed while you were editing."
            }
        }
        .onChange(of: draft) {
            pending?.cancel()
            guard draft != baseline, error == nil else {
                if draft == baseline { app.pendingEdits.remove(draft.id); pending = nil }
                return
            }
            app.pendingEdits.insert(draft.id)
            pending = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                save()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            save()
        }
        .onDisappear {
            if !save() { app.unsavedNotes[draft.id] = draft }
        }
        .sheet(item: $taskDraft) { TaskEditor(draft: $0) }
        .sheet(isPresented: $showingTasks) {
            VStack {
                HStack {
                    Text("Tasks").font(Theme.pageTitleFont)
                    Spacer()
                    Button("Done") { showingTasks = false }.granipaSecondaryControl()
                }.padding(.horizontal, 24).padding(.top, 20)
                MeetingActionItemsView(meeting: source)
            }.frame(width: 580, height: 420).background(Theme.canvasBg)
        }
        .alert("Edit tags", isPresented: $showTags) {
            TextField("Comma-separated tags", text: $tags)
            Button("Apply") { draft.info.tags = WorkspaceNote.normalizedTags(tags.components(separatedBy: ",")) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { history != nil }, set: { if !$0 { history = nil } })) {
            versions
        }
    }

    private var controls: some View {
        HStack(spacing: 9) {
            IconActionButton(systemImage: "sidebar.left", help: focused ? "Show the list of notes" : "Hide the list of notes") {
                focused.toggle()
            }
            IconActionButton(systemImage: draft.info.pinned ? "pin.fill" : "pin",
                             help: draft.info.pinned ? "Unpin note" : "Pin note to the top") { draft.info.pinned.toggle() }
            IconActionButton(systemImage: preview ? "pencil" : "eye", help: preview ? "Edit" : "Preview") {
                textSelection = nil
                preview.toggle()
            }
            Spacer(minLength: 0)
            let count = app.taskCatalog.openCounts[source.id, default: 0]
            if count > 0 {
                Button(count == 1 ? "1 task" : "\(count) tasks") {
                    if save() { showingTasks = true }
                }
                .granipaSecondaryControl()
            }
            Button {
                guard save() else { return }
                var item = TaskDraft(meetingID: source.id)
                if let range = selectedRange { item.task.text = String(draft.markdown[range]) }
                taskDraft = item
            } label: { Label("Add task", systemImage: "plus") }
            .granipaSecondaryControl()
            Menu {
                Button("Edit tags…", action: editTags)
                Button("Duplicate") { if save() { app.newNote(copy: draft) } }
                Button("Copy Markdown") {
                    MeetingExporter.copyToPasteboard("# \(draft.title)\n\n\(draft.markdown)", toast: "Note copied")
                }
                Divider()
                Button("Export Markdown…") {
                    MeetingExporter.exportMarkdownDeliverable(
                        suggestedTitle: draft.title, markdown: "# \(draft.title)\n\n\(draft.markdown)")
                }
                Divider()
                Button("Save version") {
                    guard save(), let db = app.database else { return }
                    do {
                        try db.checkpoint(draft)
                        ToastController.shared.show("Version saved")
                    } catch { app.loadError = error.localizedDescription }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Version history…") {
                    guard save() else { return }
                    loadVersions()
                }
                Divider()
                Button(draft.info.archived ? "Restore from archive" : "Archive note") {
                    draft.info.archived.toggle()
                    save()
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 26).contentShape(Rectangle())
            }
            .neutralBorderlessMenu()
            .help("More actions")
            .accessibilityLabel("Note actions")
        }
        .font(.system(size: 12, weight: .medium))
    }

    private var attributes: some View {
        let count = draft.meetingIDs.count + (source.isMeetingSource ? 1 : 0)
        // Two rows when a long project name leaves no room for the rest.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { projectMenu; links(count) }
            VStack(alignment: .leading, spacing: 8) {
                projectMenu
                HStack(spacing: 8) { links(count) }
            }
        }
    }

    private var projectMenu: some View {
        Menu {
            Button("No project") { draft.projectID = nil }
            ForEach(app.folders) { folder in Button(folder.name) { draft.projectID = folder.id } }
        } label: {
            DropdownMenuChip(title: app.folders.first { $0.id == draft.projectID }?.name ?? "No project", icon: "folder")
        }.neutralBorderlessMenu().help("Project this note belongs to")
    }

    @ViewBuilder private func links(_ count: Int) -> some View {
        Button { showMeetings = true } label: {
            DropdownMenuChip(
                title: count == 0 ? "Link meeting" : count == 1 ? "1 meeting" : "\(count) meetings", icon: "link")
        }
        .buttonStyle(.plain)
        .help(count == 0 ? "Link this note to a meeting" : "Meetings linked to this note")
        .popover(isPresented: $showMeetings) {
            MeetingLinkPicker(note: $draft, source: source) { id in
                showMeetings = false
                if save() { app.selectedMeetingID = id }
            }
        }
        noteLinks
        IconActionButton(systemImage: "tag", help: "Edit tags") { editTags() }
    }

    private var noteLinks: some View {
        let documents = app.meetings.filter {
            $0.id != draft.id && app.noteIndex.contains($0) && app.noteIndex.info[$0.id]?.archived != true
        }
        let incoming = documents.filter { WorkspaceNote.links(to: draft.id, in: $0.notesMarkdown) }
        let outgoing = documents.filter { WorkspaceNote.links(to: $0.id, in: draft.markdown) }
        return Menu {
            if !incoming.isEmpty {
                Section("Linked from") {
                    ForEach(incoming) { item in Button(item.title) { if save() { app.openNote(item.id) } } }
                }
            }
            if !outgoing.isEmpty {
                Section("Links to") {
                    ForEach(outgoing) { item in Button(item.title) { if save() { app.openNote(item.id) } } }
                }
            }
            Section("Insert note link") {
                ForEach(documents) { item in
                    Button(item.title) { format(WorkspaceNote.link(to: item)) }
                }
            }
        } label: {
            DropdownMenuChip(
                title: incoming.isEmpty ? "Link note" : incoming.count == 1 ? "1 note" : "\(incoming.count) notes",
                icon: "doc.on.doc")
        }.neutralBorderlessMenu()
        .disabled(documents.isEmpty)
        .help(documents.isEmpty ? "Write another note to link it here" : "Link another note, or open one that links here")
    }

    private func editTags() {
        tags = draft.info.tags.joined(separator: ", ")
        showTags = true
    }

    private var selectedRange: Range<String.Index>? {
        if case .selection(let range) = textSelection?.indices, !range.isEmpty { return range }
        return nil
    }

    private func format(_ prefix: String, _ suffix: String = "") {
        let end = draft.markdown.endIndex
        let range: Range<String.Index>
        if case .selection(let selection) = textSelection?.indices { range = selection }
        else { range = end..<end }
        let start = draft.markdown.distance(from: draft.markdown.startIndex, to: range.lowerBound)
        let text = String(draft.markdown[range])
        draft.markdown.replaceSubrange(range, with: prefix + text + suffix)
        let point = draft.markdown.index(draft.markdown.startIndex, offsetBy: start + prefix.count + text.count,
                                        limitedBy: draft.markdown.endIndex) ?? draft.markdown.endIndex
        textSelection = TextSelection(insertionPoint: point)
        writing = true
    }

    private var formatBar: some View {
        HStack(spacing: 4) {
            IconActionButton(systemImage: "textformat.size", help: "Heading") { format("## ") }
            IconActionButton(systemImage: "bold", help: "Bold") { format("**", "**") }
                .keyboardShortcut("b", modifiers: .command)
            IconActionButton(systemImage: "italic", help: "Italic") { format("*", "*") }
                .keyboardShortcut("i", modifiers: .command)
            IconActionButton(systemImage: "list.bullet", help: "List") { format("- ") }
            IconActionButton(systemImage: "checklist", help: "Checklist inside this note. Use Add task to see it in Tasks") { format("- [ ] ") }
            Spacer(minLength: 0)
            NoteOutlineMenu(projectID: draft.projectID, markdown: $draft.markdown)
        }
    }

    @discardableResult private func save(checkpoint: Bool = false) -> Bool {
        pending?.cancel()
        pending = nil
        guard draft != baseline else {
            app.pendingEdits.remove(draft.id)
            app.unsavedNotes[draft.id] = nil
            error = nil
            return true
        }
        do {
            let saved = try app.storeNote(draft, previous: baseline, checkpoint: checkpoint)
            app.pendingEdits.remove(draft.id)
            app.unsavedNotes[draft.id] = nil
            draft = saved
            baseline = saved
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func loadVersions() {
        guard let db = app.database else { return }
        do {
            let page = try db.noteVersions(draft.id, limit: 12, offset: history?.count ?? 0)
            versionCount = page.total
            history = (history ?? []) + page.rows
        } catch { app.loadError = error.localizedDescription }
    }

    private var versions: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Version history").font(Theme.pageTitleFont)
                Spacer()
                Button("Done") { history = nil }.granipaSecondaryControl()
            }
            if let history, !history.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(history) { version in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(version.savedAt.formatted()).foregroundStyle(Theme.textSecondary)
                                    Spacer()
                                    Button("Restore") {
                                        textSelection = nil
                                        draft.title = version.title
                                        draft.markdown = version.markdown
                                        if save(checkpoint: true) { self.history = nil }
                                    }.granipaSecondaryControl()
                                }
                                Text(version.title).font(Theme.sectionFont)
                                Text(version.markdown).lineLimit(6).textSelection(.enabled)
                            }.padding(16).card()
                        }
                        if history.count < versionCount {
                            Button("Load older versions", action: loadVersions).granipaSecondaryControl()
                        }
                    }
                }
            } else {
                EmptyStateView(icon: "clock", title: "No saved versions",
                               message: "Use Save version to keep a snapshot of the title and text.")
                    .frame(maxHeight: .infinity)
            }
        }.padding(24).frame(width: 530, height: 440).background(Theme.canvasBg)
    }
}

struct MeetingLinkPicker: View {
    @Environment(AppState.self) private var app
    @Binding var note: WorkspaceNote
    let source: Meeting
    let open: (String) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        let options = app.meetings.filter {
            $0.isMeetingSource && (query.isEmpty || $0.title.localizedStandardContains(query)
                || app.folder(for: $0)?.name.localizedStandardContains(query) == true)
        }
        let linked = options.filter { $0.id == source.id || note.meetingIDs.contains($0.id) }
        let available = options.filter { $0.id != source.id && !note.meetingIDs.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            SearchFieldBar(placeholder: "Search meetings or projects", text: $query, focus: $searching)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if !linked.isEmpty {
                        Text("Linked meetings").font(Theme.sectionFont)
                        ForEach(linked) { item in row(item, linked: true) }
                    }
                    if !available.isEmpty {
                        Text("Link a meeting").font(Theme.sectionFont)
                            .padding(.top, linked.isEmpty ? 0 : 6)
                        ForEach(available) { item in row(item, linked: false) }
                    }
                    if options.isEmpty {
                        Text(query.isEmpty ? "Record a meeting to link it here." : "No matching meetings")
                            .foregroundStyle(Theme.textSecondary).padding(.top, 22)
                    }
                }
            }
        }
        .frame(width: 336, height: 314)
        .padding(16)
        .onAppear { searching = true }
    }

    private func row(_ item: Meeting, linked: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                if linked { open(item.id) } else { note.meetingIDs.insert(item.id) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text([LibraryCopy.dateLabel(item.createdAt), app.folder(for: item)?.name,
                              item.id == source.id ? "Source" : nil].compactMap { $0 }.joined(separator: "  ·  "))
                            .foregroundStyle(Theme.textSecondary).font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: linked ? "arrow.up.right" : "plus")
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(8).contentShape(Rectangle())
            }
            .buttonStyle(.plain).hoverHighlight(cornerRadius: Theme.radiusS)
            .help(linked ? "Open meeting" : "Link meeting")
            if linked && item.id != source.id {
                IconActionButton(systemImage: "xmark", help: "Remove link") {
                    note.meetingIDs.remove(item.id)
                }
            }
        }
    }
}
