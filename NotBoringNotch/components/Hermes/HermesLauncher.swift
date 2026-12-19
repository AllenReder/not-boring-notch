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

    init?(query: String, bots: [Bot]) {
        guard query.first == "@" else { return nil }
        let body = query.dropFirst()
        let handle = body.prefix { !$0.isWhitespace }
        draft = String(body.dropFirst(handle.count).drop(while: { $0.isWhitespace }))
        let key = handle.lowercased()
        // Keep the order stable while new messages change the recency of contacts.
        matches = bots.compactMap { bot -> (Int, Bot)? in
            let names = [bot.profile.lowercased(), bot.name.lowercased()]
            if key.isEmpty || names.contains(key) { return (0, bot) }
            if names.contains(where: { $0.hasPrefix(key) }) { return (1, bot) }
            if names.contains(where: { $0.contains(key) }) { return (2, bot) }
            return nil
        }.sorted {
            ($0.0, $0.1.name, $0.1.profile, $0.1.id) < ($1.0, $1.1.name, $1.1.profile, $1.1.id)
        }.map(\.1)
    }
}
