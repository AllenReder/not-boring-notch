import Foundation

/// Only a leading @ enters Bot search. After the handle, keep the rest intact
/// as a draft, including newlines in pasted text.
struct HermesLauncher {
    struct Bot: Identifiable, Equatable {
        let id: String
        let name: String
        let profile: String
    }

    let matches: [Bot]
    let draft: String

    init?(query: String, bots: @autoclosure () -> [Bot]) {
        guard query.first == "@" else { return nil }
        let body = query.dropFirst()
        let handle = body.prefix { !$0.isWhitespace }
        draft = String(body.dropFirst(handle.count).drop(while: { $0.isWhitespace }))
        let key = handle.lowercased()
        // Swift's stable sort preserves the user's tab order within each match rank.
        matches = bots().compactMap { bot -> (Int, Bot)? in
            let names = [bot.profile.lowercased(), bot.name.lowercased()]
            if key.isEmpty || names.contains(key) { return (0, bot) }
            if names.contains(where: { $0.hasPrefix(key) }) { return (1, bot) }
            if names.contains(where: { $0.contains(key) }) { return (2, bot) }
            return nil
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
