import Foundation

enum HermesChatPolicy {
    static func selection(in ids: [String], preferred: String?) -> String? {
        if let preferred, ids.contains(preferred) { return preferred }
        return ids.first
    }

    static func cycle(in ids: [String], from current: String?, backwards: Bool) -> String? {
        guard let current, let index = ids.firstIndex(of: current) else { return ids.first }
        return ids[(index + (backwards ? ids.count - 1 : 1)) % ids.count]
    }

    /// A Launcher handoff must never replace something the user has already typed.
    static func appending(_ text: String, to draft: String) -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return draft }
        return draft.isEmpty || draft.hasSuffix("\n") ? draft + text : draft + "\n" + text
    }
}
