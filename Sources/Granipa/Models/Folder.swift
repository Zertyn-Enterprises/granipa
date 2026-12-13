import Foundation
import GRDB

struct Folder: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    var id: String
    var name: String
    var team: String?
    var position: Int

    static func new(name: String, team: String?) -> Folder {
        let trimmedTeam = team?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Folder(
            id: UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            team: trimmedTeam?.isEmpty == false ? trimmedTeam : nil,
            position: 0)
    }
}

extension AppState {
    func projectCounts(_ id: String) -> (notes: Int, meetings: Int, open: Int, mine: Int, waiting: Int) {
        var notes = 0, sources = 0, open = 0, mine = 0, waiting = 0
        for item in meetings where item.folderID == id {
            if item.isMeetingSource { sources += 1 }
            if noteIndex.contains(item) && noteIndex.info[item.id]?.archived != true { notes += 1 }
        }
        for row in taskCatalog.entries where row.folderID == id && row.task.done != true {
            open += 1
            switch row.owner {
            case .mine: mine += 1
            case .other: waiting += 1
            case .unassigned: break
            }
        }
        return (notes, sources, open, mine, waiting)
    }
}
