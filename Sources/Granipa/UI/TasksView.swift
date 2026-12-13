import SwiftUI

struct TasksView: View {
    @Environment(AppState.self) private var app
    @State private var draft: TaskDraft?
    @State private var collapsed: Set<String> = []
    @State private var expanded: [String: Int] = [:]
    @State private var cache = Projection()
    @State private var today = TaskDay(.now)
    @FocusState private var searching: Bool

    @AppStorage("taskReviewDays") private var interval = 7
    @AppStorage("meetingOrganizer") private var organizer = OrganizerMode.automatic.rawValue

    private final class Projection {
        private var value: (revision: Int, organizer: Int, filters: TaskFilters, day: TaskDay, interval: Int, results: TaskFilters.Results)?
        @MainActor func results(_ app: AppState, filters: TaskFilters, today: TaskDay, interval: Int) -> TaskFilters.Results {
            if let value, value.revision == app.libraryRevision, value.organizer == app.organizerRevision,
               value.filters == filters, value.day == today, value.interval == interval { return value.results }
            let review = app.taskReview(today: today, interval: interval)
            let results = filters.results(in: app.taskCatalog.entries, today: today, review: review)
            var display = results
            if filters.scope == .day && filters.query.isEmpty {
                let queue = TaskFilters(scope: .review, important: filters.important, folderID: filters.folderID)
                    .results(in: app.taskCatalog.entries, today: today, review: review)
                let candidates = queue.sections.flatMap(\.rows).filter { row in
                    row.task.inMyDay != true && row.task.nextDay == nil && row.owner != .unassigned &&
                        (review.items[row.id]?.hint?.day ?? today) <= today
                }
                let picks = Array(candidates.prefix(3))
                if !picks.isEmpty {
                    display.sections.append(.init(id: "suggested", title: "Suggested for today", grouping: .date, rows: picks))
                }
            }
            value = (app.libraryRevision, app.organizerRevision, filters, today, interval, display)
            return display
        }
    }

    var body: some View {
        @Bindable var app = app
        let catalog = app.taskCatalog
        let filters = app.taskFilters
        let results = cache.results(app, filters: filters, today: today, interval: interval)
        VStack(alignment: .leading, spacing: 0) {
            DestinationChrome(title: "Tasks", subtitle: summary(filters, results)) {
                HStack(spacing: 8) {
                    Button {
                        app.newNote(projectID: app.taskFilters.folderID)
                    } label: {
                        Label("New note", systemImage: "square.and.pencil")
                    }
                    .granipaSecondaryControl()
                    Button { newTask() } label: { Label("New task", systemImage: "plus") }
                        .granipaPrimaryControl()
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                        .help("New task (⇧⌘N)")
                }
                .font(.system(size: 13, weight: .medium))
            }
            .padding(.bottom, 20)
            UnderlinedTabStrip(
                items: TaskScope.allCases.map {
                    UnderlinedTabItem(id: $0, title: $0.rawValue, count: results.counts[$0])
                },
                selection: filters.scope, spacing: 12, scrollable: true,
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
                filterButton("Important", icon: filters.important ? "star.fill" : "star",
                             active: filters.important) {
                    app.taskFilters.important.toggle()
                }
                .help("Important tasks only")
                if !app.folders.isEmpty { folderMenu }
                groupMenu(filters)
            }
            .padding(.vertical, 16)
            if filters.scope == .review { ReviewFilters(results: results) }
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
                                             reviewScope: section.id == "suggested" ? .review : filters.scope,
                                             showOwner: section.grouping != .person && filters.scope != .mine,
                                             showSource: !bySource,
                                             edit: { draft = TaskDraft(entry: $0) })
                                }
                                if limit < section.rows.count {
                                    let more = min(section.rows.count - limit, filters.scope == .review ? 10 : section.rows.count)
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
        .onChange(of: results.reasons) { _, counts in
            if let reason = filters.reason, counts[reason] == nil { app.taskFilters.reason = nil }
        }
        .onChange(of: filters) { collapsed.removeAll(); expanded.removeAll() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = TaskDay(.now) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in today = TaskDay(.now) }
    }

    private func summary(_ filters: TaskFilters, _ results: TaskFilters.Results) -> String? {
        if filters.scope == .review {
            return "Check commitments across all owners. Only confirmed deadlines count as overdue."
        }
        if filters.scope == .day { return "Your plan and due dates. Pin a suggestion with My day to add it to your plan." }
        if filters.scope == .unassigned { return "Choose a task to assign it to yourself or someone else." }
        if filters.scope == .completed { return "Select the checkmark to reopen a task." }
        guard results.total > 0 else { return nil }
        var pieces = ["\(results.total) open"]
        if results.lateDeliveries > 0 { pieces.append("\(results.lateDeliveries) overdue") }
        if results.dueToday > 0 { pieces.append("\(results.dueToday) due today") }
        if results.checkIns > 0 { pieces.append("\(results.checkIns) to follow up") }
        if results.pinned > 0 { pieces.append("\(results.pinned) pinned to My day") }
        if results.important > 0 { pieces.append("\(results.important) important") }
        return pieces.joined(separator: "   ·   ")
    }

    private func initialCount(_ section: TaskFilters.Section, filters: TaskFilters) -> Int {
        let count = section.rows.count
        if let limit = expanded[section.id] { return min(limit, count) }
        if filters.scope == .review && section.grouping == .date && filters.query.isEmpty &&
            !["date-Overdue", "date-Due today", "date-Follow up"].contains(section.id) {
            return min(count, filters.reason == nil ? 5 : 10)
        }
        guard !filters.active, section.grouping != .date, count > 5 else { return count }
        let urgent = section.rows.prefix { entry in
            entry.task.inMyDay == true || entry.task.important == true || (entry.task.nextDay.map { $0 <= today } ?? false)
        }.count
        return max(3, urgent)
    }

    private func select(_ scope: TaskScope) {
        app.taskFilters.reason = nil
        app.taskFilters.scope = scope
    }

    private func newTask() {
        let scope = app.taskFilters.scope
        draft = TaskDraft(owner: scope == .waiting || scope == .unassigned ? nil : "You")
        draft?.projectID = app.taskFilters.folderID
        if scope == .day { draft?.task.inMyDay = true }
    }

    private func filterButton(
        _ title: String, icon: String, active: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(active ? Theme.accentLight : Theme.textSecondary)
            .toolbarControl(active: active)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var folderMenu: some View {
        let folder = app.folders.first { $0.id == app.taskFilters.folderID }
        return Menu {
            Button("All projects") { app.taskFilters.folderID = nil }
            Divider()
            ForEach(app.folders) { item in
                Button(item.name) { app.taskFilters.folderID = item.id }
            }
        } label: {
            DropdownMenuChip(title: folder?.name ?? "Projects", icon: "folder", active: folder != nil)
                .frame(maxWidth: 124)
                .fixedSize(horizontal: true, vertical: false)
        }
        .neutralBorderlessMenu()
        .disabled(app.folders.isEmpty)
    }

    private func groupMenu(_ filters: TaskFilters) -> some View {
        Menu {
            ForEach(TaskGrouping.allCases, id: \.self) { mode in
                Button {
                    app.taskFilters.grouping = mode
                } label: {
                    if filters.grouping == mode { Label(mode.rawValue, systemImage: "checkmark") }
                    else { Text(mode.rawValue) }
                }
            }
        } label: {
            DropdownMenuChip(title: filters.groupBy.rawValue, icon: "rectangle.3.group")
        }
        .neutralBorderlessMenu()
        .help("Group by schedule, person or source")
    }

    private func sectionHeader(_ section: TaskFilters.Section, grouping: TaskGrouping) -> some View {
        let closed = collapsed.contains(section.id)
        return HStack(spacing: 10) {
            Button {
                if closed { collapsed.remove(section.id) } else { collapsed.insert(section.id) }
            } label: {
                HStack(spacing: 8) {
                    if grouping == .person { OwnerBadge(name: section.title) }
                    if section.id == "date-My day" {
                        Image(systemName: "sun.max.fill").foregroundStyle(Theme.accentLight)
                    } else if section.id == "date-Important" {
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
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func empty(_ filters: TaskFilters, results: TaskFilters.Results) -> some View {
        VStack(spacing: 18) {
            if filters.active {
                EmptyStateView(icon: "line.3.horizontal.decrease", title: "No matches in \(filters.scope.rawValue)",
                               message: "Try a different search or clear the filters.")
                Button("Clear filters") { app.taskFilters = TaskFilters(scope: filters.scope) }
                    .granipaSecondaryControl()
            } else if filters.scope == .review {
                EmptyStateView(icon: "checkmark.circle", title: "Nothing needs review",
                               message: "Deadlines, follow-ups and tasks without recent updates appear here.")
            } else if filters.scope == .day {
                EmptyStateView(icon: "sun.max", title: "Nothing scheduled for today",
                               message: "Choose My day on a task to add it here. Due dates and follow-ups appear automatically.")
                Button("Choose from my tasks") { select(.mine) }.granipaSecondaryControl()
            } else if filters.scope == .completed {
                EmptyStateView(icon: "checkmark.circle", title: "No completed tasks yet",
                               message: "Check off a task to keep it here with its source.")
            } else {
                let pending = results.counts[.open, default: 0]
                EmptyStateView(icon: "checkmark.circle", title: pending == 0 ? "All caught up" : "No tasks in this list",
                               message: pending == 0 ? "Create a task or add one from a note or meeting." : nil)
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
        let title = day ? "My day" : "Important"
        let symbol = day ? "sun.max" : "star"
        let color = day ? Theme.accentLight : Theme.statusLoading
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let hint = day
            ? (selected ? "Remove from My day. Due dates stay the same." : "Pin to My day without changing the due date.")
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
    let edit: (TaskEntry) -> Void

    var body: some View {
        // A lazy stack can reuse a row when it changes group. Observe the
        // live catalog here instead of capturing the section's old value.
        if let entry = app.taskCatalog[id] {
            TaskRow(entry: entry, today: today, reviewScope: reviewScope, showOwner: showOwner, showSource: showSource) {
                if let current = app.taskCatalog[id] { edit(current) }
            }
        }
    }
}

private struct TaskRow: View {
    @Environment(AppState.self) private var app
    @State private var stacked = false
    let entry: TaskEntry
    let today: TaskDay
    let reviewScope: TaskScope?
    let showOwner: Bool
    let showSource: Bool
    let edit: () -> Void

    var body: some View {
        let task = entry.task
        let done = task.done == true
        HStack(alignment: stacked ? .top : .center, spacing: 10) {
            Button {
                app.editTask(entry) { $0.toggle() }
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(done ? Theme.statusDone : Theme.textSecondary)
                    .frame(width: 22, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((done ? "Reopen " : "Complete ") + task.text)
            .help(done ? "Reopen task" : "Mark complete")
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
                                 : AnyLayout(HStackLayout(spacing: 10))
            layout {
                detail
                if done {
                    if let stamp = task.completedAt {
                        Text(LibraryCopy.dateLabel(stamp)).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    HStack(spacing: 4) {
                        schedule
                        TaskFlagButton(flag: .day, selected: task.inMyDay == true) {
                            app.editTask(entry) { $0.inMyDay = $0.inMyDay != true }
                        }
                        TaskFlagButton(flag: .important, selected: task.important == true) {
                            app.editTask(entry) { $0.important = $0.important != true }
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 592 } action: { stacked = $0 }
        .padding(.vertical, 11)
        .padding(.horizontal, 6)
        .hoverHighlight(cornerRadius: Theme.radiusS)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderSubtle).frame(height: 1).padding(.leading, 38)
        }
        .contextMenu { contextActions }
    }

    private var detail: some View {
        let task = entry.task
        let done = task.done == true
        return VStack(alignment: .leading, spacing: 5) {
            Button(action: edit) {
                Text(task.text)
                    .font(.system(size: 14, weight: .medium))
                    .strikethrough(done)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(done ? Theme.textSecondary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(task.text)
            HStack(spacing: 7) {
                if showOwner {
                    Text(entry.owner.name).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                if showSource, let id = entry.meetingID {
                    Button { app.openSource(id) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.right").font(.system(size: 9))
                            Text(entry.source).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Open \(entry.source)")
                    Text("·  " + LibraryCopy.dateLabel(entry.createdAt)).lineLimit(1).fixedSize()
                } else if showSource, entry.meetingID == nil {
                    Label("Personal", systemImage: "lock").lineLimit(1)
                }
                if task.note?.isEmpty == false {
                    Image(systemName: "note.text").accessibilityLabel("Has private notes")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Color.white.opacity(0.55))
            if !done, let reviewScope, let item = app.taskReview(today: today).items[entry.id],
               reviewScope == .review || reviewScope == .waiting || item.reason == .overdue || item.reason == .delivery ||
                !item.repeats.isEmpty || item.groupedWith != nil {
                ReviewDetail(entry: entry, item: item, today: today, scope: reviewScope)
            }
        }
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
        if let id = entry.meetingID, showSource {
            Button("Open source") { app.openSource(id) }
        }
        Divider()
        Button(done ? "Reopen" : "Mark complete") { app.editTask(entry) { $0.toggle() } }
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
            VStack(alignment: .leading, spacing: 2) {
                if let due = task.due { dateLabel(due, followUp: false) }
                if let follow = task.followUp { dateLabel(follow, followUp: true) }
                if task.nextDay == nil {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                        Text("Set date")
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .hoverHighlight(cornerRadius: 7)
        .help("Set a due date or schedule a follow-up")
        .accessibilityLabel(task.nextDay == nil ? "Set date" : "Change dates")
        .accessibilityValue([task.due.map { "Due " + dayLabel($0) },
                             task.followUp.map { "Follow up " + dayLabel($0) }].compactMap { $0 }
            .joined(separator: ", "))
    }

    private func dateLabel(_ day: TaskDay, followUp: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: followUp ? "arrow.turn.up.left" : "calendar")
            Text((followUp ? "Follow up · " : "Due · ") + dayLabel(day))
        }
        .foregroundStyle(day < today && !followUp ? Theme.statusListening : day <= today ? Theme.accentLight : Theme.textSecondary)
    }

    private func dayLabel(_ day: TaskDay) -> String {
        if day == today { return "Today" }
        if Calendar.current.isDateInTomorrow(day.date) { return "Tomorrow" }
        if !Calendar.current.isDate(day.date, equalTo: today.date, toGranularity: .year) {
            return day.date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        return day.date.formatted(.dateTime.month(.abbreviated).day())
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
