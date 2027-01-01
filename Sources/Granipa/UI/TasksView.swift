import SwiftUI

struct TasksView: View {
    @Environment(AppState.self) private var app
    @State private var draft: TaskDraft?
    @State private var collapsed: Set<String> = []
    @State private var expanded: [String: Int] = [:]
    @State private var cache = Projection()
    @State private var today = TaskDay(.now)
    /// Nil when not selecting.
    @State private var selection: Set<TaskEntry.ID>?
    @FocusState private var searching: Bool

    @AppStorage("meetingOrganizer") private var organizer = OrganizerMode.automatic.rawValue

    private final class Projection {
        private var value: (revision: Int, organizer: Int, filters: TaskFilters, day: TaskDay, results: TaskFilters.Results)?
        @MainActor func results(_ app: AppState, filters: TaskFilters, today: TaskDay) -> TaskFilters.Results {
            if let value, value.revision == app.libraryRevision, value.organizer == app.organizerRevision,
               value.filters == filters, value.day == today { return value.results }
            let review = app.taskReview(today: today)
            let results = filters.results(in: app.taskCatalog.entries, today: today, review: review)
            value = (app.libraryRevision, app.organizerRevision, filters, today, results)
            return results
        }
    }

    var body: some View {
        @Bindable var app = app
        let catalog = app.taskCatalog
        let filters = app.taskFilters
        let results = cache.results(app, filters: filters, today: today)
        let visible = selection == nil ? [] : results.sections.flatMap(\.rows)
        VStack(alignment: .leading, spacing: 0) {
            DestinationChrome(title: "Tasks", subtitle: summary(filters, results)) {
                HStack(spacing: 8) {
                    Button { newTask() } label: { Label("New task", systemImage: "plus") }
                        .granipaSecondaryControl()
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                        .help("New task (⇧⌘N)")
                }
                .font(.system(size: 13, weight: .medium))
            }
            .padding(.bottom, 20)
            UnderlinedTabStrip(
                items: (TaskScope.tabs + (TaskScope.tabs.contains(filters.scope) ? [] : [filters.scope])).map {
                    UnderlinedTabItem(id: $0, title: $0.rawValue, count: results.counts[$0])
                },
                selection: filters.scope, scrollable: true,
                onSelect: { select($0) })
            .accessibilityLabel("Task lists")
            HStack(spacing: 8) {
                SearchFieldBar(placeholder: "Search tasks, people, notes", text: $app.taskFilters.query,
                               shortcut: "⌘F", focus: $searching)
                    .frame(minWidth: 140, maxWidth: 300)
                    .background {
                        Button("Find tasks") { searching = true }
                            .keyboardShortcut("f", modifiers: .command)
                            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                    }
                Spacer(minLength: 0)
                if selection == nil, !results.sections.isEmpty {
                    Button { selection = [] } label: { Label("Select", systemImage: "checkmark.square") }
                        .granipaSecondaryControl()
                        .font(.system(size: 13))
                        .help("Complete, assign or delete several tasks at once")
                }
                filterMenu(filters)
            }
            .padding(.vertical, 16)
            if let undo = app.taskUndo {
                InlineNoticeBanner(tone: .neutral, icon: "checkmark", text: undo.message, actionTitle: "Undo",
                                   onAction: { app.undoTasks() }, onDismiss: { app.taskUndo = nil })
                    .padding(.bottom, 10)
            }
            if !catalog.unreadable.isEmpty {
                InlineNoticeBanner(tone: .warning, text: "Couldn’t read task lists in \(catalog.unreadable.count) sources. The originals are unchanged.")
                    .padding(.bottom, 10)
            }
            if results.sections.isEmpty {
                empty(filters, results: results)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results.sections) { section in
                            let bySource = section.grouping == .source
                            sectionHeader(section, grouping: section.grouping)
                            if !collapsed.contains(section.id) {
                                let limit = initialCount(section, filters: filters)
                                ForEach(section.rows.prefix(limit)) { entry in
                                    TaskLine(id: entry.id, today: today,
                                             reviewScope: filters.scope,
                                             showOwner: section.grouping != .person && filters.scope != .mine,
                                             showSource: !bySource,
                                             selected: selection?.contains(entry.id),
                                             select: { toggle([entry.id]) },
                                             edit: { draft = TaskDraft(entry: $0) })
                                }
                                if limit < section.rows.count {
                                    let more = min(section.rows.count - limit, filters.scope == .triage ? 10 : section.rows.count)
                                    Button("Show \(more) more") { expanded[section.id] = limit + more }
                                        .font(.system(size: 12, weight: .medium))
                                        .buttonStyle(.plain)
                                        .foregroundStyle(Theme.textSecondary)
                                        .padding(.leading, 40)
                                        .padding(.vertical, 10)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 40)
                }
                .id(filters)
                .scrollIndicators(.hidden)
            }
            if let selection {
                TaskSelectionBar(selected: visible.filter { selection.contains($0.id) }, visible: visible,
                                 selection: $selection)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 28)
        .frame(maxWidth: Theme.maxReadableWidth, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        .background(Theme.canvasBg)
        .sheet(item: $draft) { item in
            TaskEditor(draft: item) { task, project in
                let scope: TaskScope = switch TaskOwner(task.owner) {
                case .mine: .mine
                case .other: .waiting
                case .unassigned: .unassigned
                }
                let retained = app.taskFilters.folderID == project ? project : nil
                app.taskFilters = TaskFilters(scope: task.inMyDay == true ? .day : scope, folderID: retained)
                collapsed.removeAll()
            }
        }
        .task(id: organizer) { await app.checkTaskHistory() }
        .onChange(of: filters) { collapsed.removeAll(); expanded.removeAll() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = TaskDay(.now) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in today = TaskDay(.now) }
    }

    private func summary(_ filters: TaskFilters, _ results: TaskFilters.Results) -> String? {
        // Always one line, so the tabs stay put when switching lists.
        if filters.scope == .triage { return "Quick decisions: who does it, by when, or is it done." }
        if filters.scope == .completed { return "What is already done." }
        guard results.total > 0 else {
            return switch filters.scope {
            case .mine: "What you have to do."
            case .waiting: "What others owe you."
            default: "Nothing open."
            }
        }
        var pieces = ["\(results.total) open"]
        if results.lateDeliveries > 0 { pieces.append("\(results.lateDeliveries) overdue") }
        if results.dueToday > 0 { pieces.append("\(results.dueToday) due today") }
        if results.checkIns > 0 { pieces.append("\(results.checkIns) to follow up") }
        return pieces.joined(separator: "   ·   ")
    }

    private func initialCount(_ section: TaskFilters.Section, filters: TaskFilters) -> Int {
        let count = section.rows.count
        if let limit = expanded[section.id] { return min(limit, count) }
        if filters.scope == .triage && filters.query.isEmpty { return min(count, 10) }
        guard !filters.active, section.grouping != .date, count > 5 else { return count }
        let urgent = section.rows.prefix { entry in
            entry.task.inMyDay == true || entry.task.important == true || (entry.task.nextDay.map { $0 <= today } ?? false)
        }.count
        return max(3, urgent)
    }

    private func toggle(_ ids: [TaskEntry.ID]) {
        guard let current = selection else { return }
        selection = current.isSuperset(of: ids) ? current.subtracting(ids) : current.union(ids)
    }

    private func select(_ scope: TaskScope) {
        app.taskFilters.scope = scope
    }

    private func newTask() {
        let scope = app.taskFilters.scope
        draft = TaskDraft(owner: scope == .waiting || scope == .triage ? nil : "You")
        draft?.projectID = app.taskFilters.folderID
    }

    private func filterMenu(_ filters: TaskFilters) -> some View {
        let project = app.folders.first { $0.id == filters.folderID }
        let applied = [project?.name, filters.important ? "Important" : nil].compactMap { $0 }
        return Menu {
            Toggle("Important only", isOn: Binding(
                get: { app.taskFilters.important }, set: { app.taskFilters.important = $0 }))
            if !app.folders.isEmpty {
                Picker("Project", selection: Binding(
                    get: { app.taskFilters.folderID }, set: { app.taskFilters.folderID = $0 })) {
                    Text("All projects").tag(String?.none)
                    ForEach(app.folders) { Text($0.name).tag(String?.some($0.id)) }
                }
                .pickerStyle(.menu)
            }
            Picker("Group by", selection: Binding(
                get: { app.taskFilters.grouping }, set: { app.taskFilters.grouping = $0 })) {
                ForEach(TaskGrouping.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            Divider()
            Button("Show all open tasks") { select(.open) }
            Button("Show completed tasks") { select(.completed) }
        } label: {
            DropdownMenuChip(
                title: applied.isEmpty ? "Filter" : applied.joined(separator: ", "),
                icon: "line.3.horizontal.decrease", active: !applied.isEmpty)
        }
        .neutralBorderlessMenu()
        .fixedSize()
    }

    private func sectionHeader(_ section: TaskFilters.Section, grouping: TaskGrouping) -> some View {
        let closed = collapsed.contains(section.id)
        return HStack(spacing: 10) {
            if let selection {
                let ids = section.rows.map(\.id)
                Button { toggle(ids) } label: { SelectionMark(selected: selection.isSuperset(of: ids)) }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
                    .accessibilityLabel("Select all in \(section.title)")
                    .help("Select all in \(section.title)")
            }
            Button {
                if closed { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
            } label: {
                HStack(spacing: 8) {
                    if grouping == .person { OwnerBadge(name: section.title) }
                    if section.id == "date-Important" {
                        Image(systemName: "star.fill").foregroundStyle(Theme.statusLoading)
                    }
                    Text(section.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(section.id == "date-Overdue" ? Theme.statusListening : Theme.textPrimary)
                        .lineLimit(1)
                    Text("\(section.rows.count)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Image(systemName: closed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(closed ? "Collapsed" : "Expanded")
            if grouping == .source, let row = section.rows.first, let id = row.meetingID {
                Button { app.openSource(id) } label: {
                    Label(LibraryCopy.dateLabel(row.createdAt), systemImage: "arrow.up.right")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Open \(row.source)")
            }
        }
        .frame(height: 26)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func empty(_ filters: TaskFilters, results: TaskFilters.Results) -> some View {
        VStack(spacing: 18) {
            if filters.active {
                EmptyStateView(icon: "line.3.horizontal.decrease", title: "No matches in \(filters.scope.rawValue)",
                               message: "Try a different search or clear the filters.")
                Button("Clear filters") { app.taskFilters = TaskFilters(scope: filters.scope) }
                    .granipaSecondaryControl()
            } else if filters.scope == .triage {
                EmptyStateView(icon: "checkmark.circle", title: "Nothing to sort",
                               message: "Tasks from your meetings land here when nobody took them or the date isn’t clear.")
            } else if filters.scope == .completed {
                EmptyStateView(icon: "checkmark.circle", title: "No completed tasks yet",
                               message: "Tasks you check off stay here, next to the meeting they came from.")
            } else {
                let pending = results.counts[.open, default: 0]
                let waiting = filters.scope == .waiting
                EmptyStateView(icon: "checkmark.circle",
                               title: waiting ? "Nobody owes you anything" : "Nothing for you to do",
                               message: waiting
                                   ? "What others promise in your meetings lands here, grouped by person."
                                   : "What you agree to do in a meeting lands here. You can also add a task yourself.")
                if pending > 0 {
                    Button("View all open tasks (\(pending))") { select(.open) }.granipaSecondaryControl()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OwnerBadge: View {
    let name: String
    var body: some View {
        Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
            .font(.system(size: 10, weight: .semibold))
            .frame(width: 23, height: 23)
            .background(Theme.avatarColor(for: name).opacity(0.55), in: Circle())
            .accessibilityHidden(true)
    }
}

struct TaskFlagButton: View {
    enum Flag { case day, important }
    let flag: Flag
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let day = flag == .day
        let title = day ? "Today" : "Important"
        let symbol = day ? "sun.max" : "star"
        let color = day ? Theme.accentLight : Theme.statusLoading
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let hint = day
            ? (selected ? "Remove from Today. Due dates stay the same." : "Do it today without changing the due date.")
            : (selected ? "Remove priority" : "Mark as important")
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol + (selected ? ".fill" : ""))
                    .font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(selected ? color : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(selected ? color.opacity(0.13) : Color.clear, in: shape)
            .overlay(shape.stroke(selected ? color.opacity(0.36) : Color.clear, lineWidth: 1))
            .contentShape(shape)
        }
        .fixedSize()
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 7)
        .help(hint)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "On" : "Off")
        .accessibilityHint(hint)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TaskLine: View {
    @Environment(AppState.self) private var app
    let id: TaskEntry.ID
    let today: TaskDay
    var reviewScope: TaskScope?
    var showOwner = true
    var showSource = true
    /// Nil when the list is not selecting.
    var selected: Bool?
    var select: () -> Void = {}
    let edit: (TaskEntry) -> Void

    var body: some View {
        // A lazy stack can reuse a row when it changes group. Observe the
        // live catalog here instead of capturing the section's old value.
        if let entry = app.taskCatalog[id] {
            let row = TaskRow(entry: entry, today: today, reviewScope: reviewScope, showOwner: showOwner,
                              showSource: showSource, selecting: selected != nil) {
                if let current = app.taskCatalog[id] { edit(current) }
            }
            if let selected {
                Button(action: select) {
                    HStack(alignment: .top, spacing: 2) {
                        SelectionMark(selected: selected).padding(.leading, 8).padding(.top, 9)
                        row.allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(selected ? Theme.accentLight.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                .hoverHighlight(cornerRadius: Theme.radiusS)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entry.task.text)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            } else {
                row
            }
        }
    }
}

private struct TaskRow: View {
    @Environment(AppState.self) private var app
    @State private var hovering = false
    let entry: TaskEntry
    let today: TaskDay
    let reviewScope: TaskScope?
    let showOwner: Bool
    let showSource: Bool
    let selecting: Bool
    let edit: () -> Void

    var body: some View {
        let task = entry.task
        let done = task.done == true
        HStack(alignment: .top, spacing: 10) {
            if !selecting { TaskCheckbox(entry: entry) }
            detail
            if done {
                if let stamp = task.completedAt {
                    Text(LibraryCopy.dateLabel(stamp)).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .padding(.top, 3)
                }
            } else {
                // Both share one place, so the actions never cover the title.
                ZStack(alignment: .topTrailing) {
                    HStack(spacing: 6) {
                        if task.inMyDay == true { Image(systemName: "sun.max.fill") }
                        if task.important == true { Image(systemName: "star.fill") }
                        dates
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accentLight)
                    .fixedSize()
                    .padding(.top, 5)
                    .padding(.trailing, 7)
                    .opacity(hovering && !selecting ? 0 : 1)
                    .accessibilityHidden(true)
                    quickActions
                        .opacity(hovering && !selecting ? 1 : 0)
                        .allowsHitTesting(!selecting)
                        .accessibilityHidden(selecting)
                }
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .contextMenu { contextActions }
    }

    private var quickActions: some View {
        HStack(spacing: 2) {
            flag("sun.max", "Today", on: entry.task.inMyDay == true) {
                app.editTask(entry) { $0.inMyDay = $0.inMyDay != true }
            }
            flag("star", "Important", on: entry.task.important == true) {
                app.editTask(entry) { $0.important = $0.important != true }
            }
            schedule
        }
        .fixedSize()
    }

    @ViewBuilder private var dates: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let due = entry.task.due { TaskDateLabel(day: due, today: today) }
            if let follow = entry.task.followUp { TaskDateLabel(day: follow, today: today, followUp: true) }
        }
    }

    private func flag(_ symbol: String, _ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol + (on ? ".fill" : ""))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(on ? Theme.accentLight : Theme.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 6)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var detail: some View {
        let task = entry.task
        let done = task.done == true
        let unowned = entry.owner == .unassigned
        return VStack(alignment: .leading, spacing: 4) {
            Button(action: edit) {
                Text(task.text)
                    .font(.system(size: 13.5))
                    .strikethrough(done)
                    .lineSpacing(2)
                    .lineLimit(showSource ? 4 : nil)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(done ? Theme.textSecondary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(task.text)
            if showOwner || showSource || task.note?.isEmpty == false {
                HStack(spacing: 6) {
                    if showOwner, !unowned { Text(entry.owner.name).lineLimit(1) }
                    if showSource, let id = entry.meetingID {
                        if showOwner, !unowned { Text("·") }
                        Button { app.openSource(id) } label: { Text(entry.source).lineLimit(1) }
                            .buttonStyle(.plain)
                            .help("Open \(entry.source)")
                        Text("·")
                        Text(LibraryCopy.dateLabel(entry.createdAt)).fixedSize()
                    }
                    if task.note?.isEmpty == false {
                        if (showOwner && !unowned) || (showSource && entry.meetingID != nil) { Text("·") }
                        Label("Has notes", systemImage: "note.text").fixedSize()
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
            }
            if !done, !selecting, let reviewScope, let item = app.taskReview(today: today).items[entry.id],
               reviewScope == .triage || item.mention != nil || !item.repeats.isEmpty || item.groupedWith != nil {
                ReviewDetail(entry: entry, item: item, today: today, scope: reviewScope)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var contextActions: some View {
        let done = entry.task.done == true
        Button("Edit task", action: edit)
        if entry.owner != .mine {
            Button("Assign to me") { app.editTask(entry) { $0.owner = "You"; $0.followUp = nil } }
        }
        if entry.owner != .unassigned {
            Button("Unassign") { app.editTask(entry) { $0.owner = nil; $0.followUp = nil } }
        }
        if !done {
            Button(entry.task.inMyDay == true ? "Remove from Today" : "Do it today") {
                app.editTask(entry) { $0.inMyDay = $0.inMyDay != true }
            }
            Button(entry.task.important == true ? "Remove priority" : "Mark as important") {
                app.editTask(entry) { $0.important = $0.important != true }
            }
        }
        if let id = entry.meetingID, showSource {
            Button("Open source") { app.openSource(id) }
        }
        Divider()
        Button(done ? "Reopen" : "Mark complete") { app.editTask(entry) { $0.toggle() } }
        Button("Delete task", role: .destructive) { app.editTasks([entry], verb: "deleted") { $0.deletedAt = .now } }
    }

    private var schedule: some View {
        let task = entry.task
        return Menu {
            quickDates(followUp: false)
            Divider()
            quickDates(followUp: true)
            Divider()
            Button("Pick dates…", action: edit)
        } label: {
            Group {
                if task.nextDay == nil {
                    Image(systemName: "calendar").foregroundStyle(Theme.textSecondary)
                } else {
                    dates
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 7)
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .hoverHighlight(cornerRadius: 6)
        .help("Set a due date or schedule a follow-up")
        .accessibilityLabel(task.nextDay == nil ? "Set date" : "Change dates")
        .accessibilityValue([task.due.map { "Due " + TaskDateLabel.text($0, today: today) },
                             task.followUp.map { "Follow up " + TaskDateLabel.text($0, today: today) }].compactMap { $0 }
            .joined(separator: ", "))
    }

    @ViewBuilder private func quickDates(followUp: Bool) -> some View {
        let label = followUp ? "Follow up" : "Due"
        ForEach([0, 1, 7], id: \.self) { offset in
            Button(label + (offset == 0 ? " today" : offset == 1 ? " tomorrow" : " in 7 days")) {
                let day = TaskDay(Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now)
                app.editTask(entry) {
                    if followUp { $0.followUp = day } else { $0.due = day }
                }
            }
        }
        if (followUp ? entry.task.followUp : entry.task.due) != nil {
            Button(followUp ? "Clear follow-up" : "Clear due date") {
                app.editTask(entry) {
                    if followUp { $0.followUp = nil } else { $0.due = nil }
                }
            }
        }
    }
}

private struct SelectionMark: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.square.fill" : "square")
            .font(.system(size: 15))
            .foregroundStyle(selected ? Theme.accentLight : Theme.textTertiary)
            .frame(width: 24, height: 26)
            .contentShape(Rectangle())
    }
}

struct TaskCheckbox: View {
    @Environment(AppState.self) private var app
    let entry: TaskEntry

    var body: some View {
        let done = entry.task.done == true
        Button {
            app.editTask(entry) { $0.toggle() }
        } label: {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16))
                .foregroundStyle(done ? Theme.statusDone : Theme.textTertiary)
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((done ? "Reopen " : "Complete ") + entry.task.text)
        .help(done ? "Reopen task" : "Mark complete")
    }
}

struct TaskDateLabel: View {
    let day: TaskDay
    let today: TaskDay
    var followUp = false

    var body: some View {
        HStack(spacing: 4) {
            if followUp { Image(systemName: "arrow.turn.up.left").accessibilityLabel("Follow up") }
            Text(Self.text(day, today: today))
        }
        .foregroundStyle(day < today && !followUp ? Theme.statusListening
                         : day <= today ? Theme.accentLight : Theme.textSecondary)
    }

    static func text(_ day: TaskDay, today: TaskDay) -> String {
        if day == today { return "Today" }
        if day == today.adding(days: 1) { return "Tomorrow" }
        if day == today.adding(days: -1) { return "Yesterday" }
        return day.shortLabel
    }
}
