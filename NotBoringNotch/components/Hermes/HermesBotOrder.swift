import Foundation

/// Only profile IDs are persisted, separately for each gateway on this Mac.
/// An untouched list follows the gateway. New profiles follow a custom ordering.
struct HermesBotOrder: Codable, Equatable {
    private(set) var order: [String] = []
    private(set) var pinned: Set<String> = []
    private(set) var hidden: Set<String> = []
    private(set) var defaultID: String?

    private var previewsOff: Set<String> = []
    private var avatarsOff: Set<String> = []

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        order = try values.decode([String].self, forKey: .order)
        pinned = try values.decode(Set<String>.self, forKey: .pinned)
        hidden = try values.decode(Set<String>.self, forKey: .hidden)
        defaultID = try values.decodeIfPresent(String.self, forKey: .defaultID)
        previewsOff = try values.decodeIfPresent(Set<String>.self, forKey: .previewsOff) ?? []
        avatarsOff = try values.decodeIfPresent(Set<String>.self, forKey: .avatarsOff) ?? []
    }

    func showsAvatar(_ id: String) -> Bool { !hidden.contains(id) && !avatarsOff.contains(id) }

    func allowsAlert(_ id: String, request: Bool) -> Bool {
        !hidden.contains(id) && (request || !previewsOff.contains(id))
    }

    mutating func setPreviews(_ id: String, enabled: Bool) {
        guard !hidden.contains(id) else { return }
        if enabled { previewsOff.remove(id) } else { previewsOff.insert(id) }
    }

    mutating func setAvatar(_ id: String, shown: Bool) {
        guard !hidden.contains(id) else { return }
        if shown { avatarsOff.remove(id) } else { avatarsOff.insert(id) }
    }

    func arranged(_ roster: [String]) -> [String] {
        var remaining = Set(roster)
        let known = order.filter { remaining.remove($0) != nil }
        let all = known + roster.filter { remaining.remove($0) != nil }
        let shown = all.filter { !hidden.contains($0) }
        return shown.filter(pinned.contains) + shown.filter { !pinned.contains($0) } + all.filter(hidden.contains)
    }

    mutating func setDefault(_ id: String?) {
        if let id, hidden.contains(id) { return }
        defaultID = id
    }

    mutating func togglePin(_ id: String) {
        guard !hidden.contains(id) else { return }
        if pinned.remove(id) == nil { pinned.insert(id) }
    }

    mutating func toggleHidden(_ id: String, in roster: [String]) {
        guard roster.contains(id) else { return }
        if hidden.remove(id) != nil { return }
        guard roster.contains(where: { $0 != id && !hidden.contains($0) }) else { return }
        hidden.insert(id)
        pinned.remove(id)
        if defaultID == id { defaultID = nil }
    }

    /// Dropping onto a pinned row pins the moved Bot; dropping onto an ordinary row unpins it.
    mutating func move(_ id: String, to target: String, in roster: [String]) {
        var rows = arranged(roster)
        guard id != target, !hidden.contains(id), !hidden.contains(target),
              let source = rows.firstIndex(of: id), let destination = rows.firstIndex(of: target) else { return }
        rows.remove(at: source)
        rows.insert(id, at: destination)
        if pinned.contains(target) { pinned.insert(id) } else { pinned.remove(id) }
        // A temporarily unavailable profile can return after a reconnect.
        let present = Set(rows)
        order = rows + order.filter { !present.contains($0) }
    }

    /// HermesKit tracks renames in the current gateway session.
    func followingRenames(_ currentID: (String) -> String) -> Self {
        var result = self
        result.order = order.map(currentID)
        result.hidden = Set(hidden.map(currentID))
        result.pinned = Set(pinned.map(currentID)).subtracting(result.hidden)
        result.previewsOff = Set(previewsOff.map(currentID))
        result.avatarsOff = Set(avatarsOff.map(currentID))
        result.defaultID = defaultID.map(currentID)
        return result
    }
}
