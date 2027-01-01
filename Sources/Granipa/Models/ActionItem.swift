import Foundation

struct ActionItem: Codable, Hashable, Sendable {
    var text: String
    var owner: String?
    var done: Bool? = nil
    /// The day the notes program gives for the task. It stays inside the app:
    /// the stored list, REST and webhooks keep their keys.
    var due: TaskDay? = nil

    private enum CodingKeys: String, CodingKey { case text, owner, done }

    static func decodeList(from json: String?) -> [ActionItem] {
        guard let json, !json.isEmpty, json != "[]", let data = json.data(using: .utf8) else {
            return []
        }
        return ((try? JSONDecoder().decode([Stored].self, from: data)) ?? []).compactMap(\.item)
    }

    /// A deleted task keeps its place in the stored list. Nothing else shows it.
    private struct Stored: Decodable {
        private enum Key: CodingKey { case deletedAt }
        let item: ActionItem?

        init(from decoder: Decoder) throws {
            let deleted = try decoder.container(keyedBy: Key.self).contains(.deletedAt)
            var read = deleted ? nil : try ActionItem(from: decoder)
            if TaskOwner(read?.owner) == .unassigned { read?.owner = nil }
            item = read
        }
    }

    static func encodeList(_ items: [ActionItem]) -> String? {
        guard !items.isEmpty, let data = try? JSONEncoder().encode(items) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
