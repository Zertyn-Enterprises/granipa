import SwiftUI

struct ReviewSummary: View {
    @Environment(AppState.self) private var app
    let projectID: String?
    @State private var today = TaskDay(.now)
    @AppStorage("taskReviewDays") private var interval = 7

    var body: some View {
        summary
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = TaskDay(.now) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                today = TaskDay(.now)
            }
    }

    @ViewBuilder private var summary: some View {
        let review = app.taskReview(today: today, interval: interval)
        let counts = projectID == nil ? review.counts : app.taskCatalog.entries.reduce(into: [ReviewReason: Int]()) { counts, row in
            if row.folderID == projectID, let reason = review.items[row.id]?.reason { counts[reason, default: 0] += 1 }
        }
        let total = counts.values.reduce(0, +)
        if total > 0 {
            Button {
                app.showProjectTasks(projectID, scope: .review)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checklist").font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.accentLight)
                    Text("Review tasks").font(.system(size: 14, weight: .semibold))
                    Text("\(total)").monospacedDigit().foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                    Text(ReviewReason.allCases.compactMap { reason in
                        counts[reason].map { "\($0) " + reason.title.lowercased() }
                    }.prefix(3).joined(separator: "   ·   "))
                    .foregroundStyle(Theme.textSecondary).lineLimit(1)
                    Image(systemName: "arrow.right").foregroundStyle(Theme.textSecondary)
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 16).frame(height: 48).card()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 16)
        }
    }
}

struct ReviewFilters: View {
    @Environment(AppState.self) private var app
    @AppStorage("taskReviewDays") private var interval = 7
    let results: TaskFilters.Results

    var body: some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    chip(nil, count: results.counts[.review, default: 0])
                    ForEach(ReviewReason.allCases, id: \.self) { reason in
                        if let count = results.reasons[reason] { chip(reason, count: count) }
                    }
                }.fixedSize()
                Menu {
                    Button("All reasons") { app.taskFilters.reason = nil }
                    ForEach(ReviewReason.allCases, id: \.self) { reason in
                        if let count = results.reasons[reason] {
                            Button(reason.title + " · " + String(count)) { app.taskFilters.reason = reason }
                        }
                    }
                } label: {
                    DropdownMenuChip(title: app.taskFilters.reason?.title ?? "All reasons", icon: "line.3.horizontal.decrease")
                }.neutralBorderlessMenu()
            }
            Spacer(minLength: 0)
            if app.checkingHistory {
                ProgressView().controlSize(.small).help("Checking later meetings on this Mac")
            }
            Menu {
                Text("Flag undated tasks after")
                ForEach(TaskReview.intervals, id: \.self) { days in
                    Button { interval = days } label: {
                        if interval == days { Label("\(days) days", systemImage: "checkmark") }
                        else { Text("\(days) days") }
                    }
                }
            } label: {
                DropdownMenuChip(title: "After \(interval)d", icon: "clock")
            }
            .neutralBorderlessMenu()
            .help("Flag tasks with no date or recent update after \(interval) days")
        }
        .padding(.bottom, 8)
        if app.historyCheckFailed {
            InlineNoticeBanner(tone: .warning, text: "Some meetings couldn’t be checked.",
                actionTitle: "Retry", onAction: { Task { await app.checkTaskHistory() } })
        }
    }

    private func chip(_ reason: ReviewReason?, count: Int) -> some View {
        let picked = app.taskFilters.reason == reason
        return Button { app.taskFilters.reason = reason } label: {
            HStack(spacing: 6) {
                if reason == .overdue { Circle().fill(Theme.statusListening).frame(width: 6, height: 6) }
                Text(reason?.title ?? "All")
                Text("\(count)").monospacedDigit().opacity(0.75)
            }
            .font(.system(size: 12, weight: .medium)).fixedSize()
            .foregroundStyle(picked ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 10).frame(height: 28)
            .background(picked ? Theme.fillSubtle : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

struct ReviewDetail: View {
    @Environment(AppState.self) private var app
    let entry: TaskEntry
    let item: TaskReview.Item
    let today: TaskDay
    let scope: TaskScope
    @State private var comparing = false
    @AppStorage("taskReviewDays") private var interval = 7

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
            if let reason = item.reason, reason != .dueToday {
                HStack(spacing: 10) {
                    Label(explanation(reason), systemImage: reason == .overdue ? "exclamationmark.circle" : "clock")
                        .foregroundStyle(reason == .overdue ? Theme.statusListening : Theme.statusLoading)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if scope == .review {
                        if let hint = item.hint, reason == .dateHint {
                            Button("Use date") { app.editTask(entry) { $0.due = hint.day } }
                                .help("Confirm \(hint.day.iso) as the due date")
                        }
                        if let id = item.duplicate, let original = app.taskCatalog[id], reason == .duplicate {
                            Button("Compare") { comparing = true }
                                .popover(isPresented: $comparing) { compare(with: original) }
                        }
                        if reason != .overdue && reason != .dueToday {
                            Menu {
                                Button("Reviewed today") { app.editTask(entry) { $0.recordReview(on: today) } }
                                if reason != .delivery {
                                    ForEach([1, 3, 7], id: \.self) { days in
                                        Button(days == 1 ? "Follow up tomorrow" : "Follow up in \(days) days") {
                                            app.editTask(entry) { $0.followUp = today.adding(days: days) }
                                        }
                                    }
                                }
                            } label: {
                                Label("Actions", systemImage: "chevron.down").fixedSize()
                            }
                            .neutralBorderlessMenu()
                            .help("Log a review or plan your next check-in. Deadlines stay unchanged.")
                        }
                    }
                }
                .foregroundStyle(Theme.accentLight)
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
            if scope == .waiting && item.groupedWith == nil && entry.task.nextDay == nil &&
                (item.reason == nil || item.reason == .stale) {
                let offset = max(interval - item.idleDays, 0)
                let suggested = today.adding(days: offset)
                Button {
                    app.editTask(entry) { $0.followUp = suggested }
                } label: {
                    Label(offset == 0 ? "Follow up today" : "Plan check-in · " + suggested.shortLabel,
                          systemImage: "arrow.turn.up.left")
                }
                .foregroundStyle(Theme.accentLight)
                .help("Schedule a follow-up for yourself. No message will be sent.")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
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

    private func explanation(_ reason: ReviewReason) -> String {
        switch reason {
        case .overdue:
            let days = entry.task.due?.days(until: today) ?? 0
            return days == 1 ? "1 day overdue" : "\(days) days overdue"
        case .dueToday: return "Due today"
        case .followUp:
            let days = entry.task.followUp?.days(until: today) ?? 0
            return days == 0 ? "Follow up today" : "Check-in pending · \(days)d"
        case .delivery: return "May be done · check the source"
        case .dateHint:
            guard let hint = item.hint else { return "Check date" }
            return "“\(hint.phrase)” · \(hint.day.shortLabel)?"
        case .stale: return "No update found · \(item.idleDays)d"
        case .duplicate: return "Similar open task"
        }
    }
}
