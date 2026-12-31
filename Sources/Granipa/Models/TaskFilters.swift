import Foundation

enum TaskScope: String, CaseIterable {
    case mine = "For me"
    case waiting = "Waiting on"
    /// Tasks that need a decision before they can move: nobody owns them, or
    /// there is a suggested date, a possible delivery or a possible repeat.
    case triage = "To sort"
    /// Everything with a reason to look at it, stale tasks included. API only.
    case review = "Review"
    case day = "My day"
    case unassigned = "Unassigned"
    case open = "All open"
    case completed = "Completed"

    static let tabs: [Self] = [.mine, .waiting, .triage]
}

enum TaskGrouping: String, CaseIterable {
    case automatic = "Automatic"
    case date = "Schedule"
    case person = "Person"
    case source = "Source"
}

struct TaskFilters: Hashable {
    var scope: TaskScope = .mine
    var grouping: TaskGrouping = .automatic
    var important = false
    var folderID: String?
    var query = ""

    var active: Bool {
        important || folderID != nil || MeetingLibrary.isSearching(query)
    }

    var groupBy: TaskGrouping {
        if grouping != .automatic { return grouping }
        return scope == .waiting ? .person : .date
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let grouping: TaskGrouping
        var rows: [TaskEntry]
    }

    struct Results {
        var counts: [TaskScope: Int] = [:]
        var sections: [Section] = []
        var overdue = 0
        var today = 0
        var important = 0
        var pinned = 0
        var total = 0
        var reasons: [ReviewReason: Int] = [:]
        var lateDeliveries = 0
        var dueToday = 0
        var checkIns = 0
    }

    /// Sorting small keys keeps task text, notes and meeting metadata out of the sort.
    private struct Rank: Comparable {
        let index: Int
        let bucket: Int
        let important: Bool
        let day: TaskDay?
        let recent: Date

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.bucket != rhs.bucket { return lhs.bucket < rhs.bucket }
            if lhs.important != rhs.important { return lhs.important }
            if let a = lhs.day, let b = rhs.day, a != b { return a < b }
            if (lhs.day == nil) != (rhs.day == nil) { return lhs.day != nil }
            if lhs.recent != rhs.recent { return lhs.recent > rhs.recent }
            return lhs.index < rhs.index
        }
    }

    func results(in entries: [TaskEntry], today: TaskDay, review: TaskReview? = nil) -> Results {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let review = review ?? (scope == .review || scope == .triage
            ? TaskReview(entries: entries, today: today, interval: TaskReview.interval) : nil)
        var results = Results()
        var visible: [Rank] = []
        visible.reserveCapacity(entries.count)
        for (index, row) in entries.enumerated() {
            if let folderID, row.folderID != folderID { continue }
            if important && row.task.important != true { continue }
            if !terms.isEmpty && !terms.allSatisfy({ row.searchText.localizedStandardContains($0) }) { continue }
            if row.task.done == true {
                results.counts[.completed, default: 0] += 1
                if scope == .completed {
                    visible.append(Rank(index: index, bucket: 6, important: false, day: nil,
                                        recent: row.task.completedAt ?? .distantPast))
                }
                continue
            }
            let category: TaskScope = switch row.owner {
            case .mine: .mine
            case .unassigned: .unassigned
            case .other: .waiting
            }
            results.counts[.open, default: 0] += 1
            results.counts[category, default: 0] += 1
            let day = row.task.nextDay
            let planned = row.task.inMyDay == true
            let isDue = day.map { $0 <= today } ?? false
            if planned || isDue { results.counts[.day, default: 0] += 1 }
            if let item = review?.items[row.id], let issue = item.reason,
               let order = ReviewReason.allCases.firstIndex(of: issue) {
                results.counts[.review, default: 0] += 1
                results.reasons[issue, default: 0] += 1
                if scope == .review {
                    visible.append(Rank(index: index, bucket: order, important: row.task.important == true,
                                        day: item.sortDay, recent: row.createdAt))
                }
            }
            let decision = review?.items[row.id]?.reason.flatMap(ReviewReason.decisions.firstIndex)
            if decision != nil || row.owner == .unassigned {
                results.counts[.triage, default: 0] += 1
                if scope == .triage {
                    visible.append(Rank(index: index, bucket: decision ?? ReviewReason.decisions.count,
                                        important: row.task.important == true, day: nil, recent: row.createdAt))
                }
            }
            guard scope == category || scope == .open || (scope == .day && (planned || isDue)) else { continue }
            if row.task.important == true { results.important += 1 }
            if planned { results.pinned += 1 }
            let bucket: Int
            if let day, day < today { results.overdue += 1 }
            if day == today { results.today += 1 }
            if let due = row.task.due, due < today {
                bucket = 0
                results.lateDeliveries += 1
            } else if day.map({ $0 <= today }) == true {
                if row.task.due == today { results.dueToday += 1 }
                else { results.checkIns += 1 }
                bucket = day == today ? 1 : 0
            } else if planned {
                bucket = 2
            } else if row.task.important == true {
                bucket = 3
            } else {
                bucket = day == nil ? 5 : 4
            }
            let attention = scope == .waiting && groupBy == .person && bucket == 5 ? review?.items[row.id] : nil
            let priority = attention?.reason == nil ? bucket : 4
            visible.append(Rank(index: index, bucket: priority, important: row.task.important == true,
                                day: attention?.reason == nil ? day : attention?.sortDay, recent: row.createdAt))
        }
        results.total = visible.count
        visible.sort()
        // Old libraries may have hundreds of undated commitments. Keep that
        // backlog navigable by source without burying the scheduled sections.
        let groupBacklog = scope != .review && scope != .triage && grouping == .automatic && groupBy == .date && visible.suffix(13).allSatisfy { $0.bucket == 5 }
            && visible.count > 12
        let buckets = ["Overdue", "Today", "Today", "Important", "Upcoming", "No date", "Completed"]
        // A person's earliest pending follow-up brings their whole group forward.
        var positions: [String: Int] = [:]
        for rank in visible {
            let row = entries[rank.index]
            let id: String, title: String
            let mode: TaskGrouping = groupBacklog && rank.bucket == 5 ? .source : groupBy
            switch mode {
            case .automatic, .date:
                if scope == .review {
                    title = ReviewReason.allCases[rank.bucket].title
                } else if scope == .triage {
                    title = rank.bucket < ReviewReason.decisions.count
                        ? ReviewReason.decisions[rank.bucket].title : "No owner"
                } else if let follow = row.task.followUp, follow <= today, row.task.due.map({ $0 > today }) ?? true {
                    title = "Follow up"
                } else if row.task.due == today {
                    title = "Today"
                } else { title = buckets[rank.bucket] }
                id = "date-" + title
            case .person:
                title = row.owner.name
                id = "person-" + row.owner.key
            case .source:
                title = row.source
                id = row.meetingID.map { "meeting-" + $0 } ?? "personal"
            }
            if let pos = positions[id] {
                results.sections[pos].rows.append(row)
            } else {
                positions[id] = results.sections.count
                results.sections.append(Section(id: id, title: title, grouping: mode, rows: [row]))
            }
        }
        return results
    }
}
