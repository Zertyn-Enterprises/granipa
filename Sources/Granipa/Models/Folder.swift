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
