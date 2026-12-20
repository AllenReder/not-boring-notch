import Foundation

struct MausPendingSend: Codable {
    let id: String
    let thread: String
    let text: String
    let replyTo: String?
    let at: Double
    // Older text-only recovery records omit this field.
    let fileIDs: [UUID]?
    var textOnly: Bool { fileIDs?.isEmpty ?? true }
}

/// One outstanding submission per conversation. Recovery stores text and attachment IDs, never file contents.
struct MausOutbox {
    struct Entry {
        let send: MausPendingSend
        let key: String
        var submitted = false
        var uncertain = false
    }

    private var entries: [String: Entry] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    subscript(thread: String) -> Entry? { entries[thread] }
    func sending(_ thread: String) -> Bool { entries[thread]?.uncertain == false }
    func uncertain(_ thread: String) -> Bool { entries[thread]?.uncertain == true }

    mutating func begin(_ send: MausPendingSend, key: String) {
        entries[send.thread] = Entry(send: send, key: key)
        // Persist before clearing the editor. Uploads leave the original draft intact.
        if send.textOnly { persist(send.thread) }
    }

    mutating func submitted(_ thread: String) {
        entries[thread]?.submitted = true
        persist(thread)
    }

    private func persist(_ thread: String) {
        guard let entry = entries[thread], let data = try? JSONEncoder().encode(entry.send) else { return }
        defaults.set(data, forKey: entry.key + ".unconfirmed")
    }

    mutating func restore(_ send: MausPendingSend, key: String) {
        entries[send.thread] = Entry(send: send, key: key, submitted: true, uncertain: true)
    }

    mutating func fail(_ thread: String) { entries[thread]?.uncertain = true }

    mutating func interrupt() {
        for (thread, entry) in entries {
            if entry.submitted || entry.send.textOnly { fail(thread) }
            else { entries[thread] = nil }
        }
    }

    /// A delayed acknowledgement owns only the caption originally submitted.
    mutating func confirm(_ id: String, thread: String) -> Entry? {
        guard let entry = take(id, thread: thread) else { return nil }
        if !entry.send.textOnly, defaults.string(forKey: entry.key) == entry.send.text {
            defaults.removeObject(forKey: entry.key)
        }
        return entry
    }

    mutating func take(_ id: String, thread: String) -> Entry? {
        guard let entry = entries[thread], entry.send.id == id else { return nil }
        defaults.removeObject(forKey: entry.key + ".unconfirmed")
        return entries.removeValue(forKey: thread)
    }
}
