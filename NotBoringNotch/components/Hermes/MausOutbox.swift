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
        // Enqueue and cancellation can both arrive before the POST returns.
        var observedQueueIDs: Set<String> = []
    }

    private var entries: [String: Entry] = [:]
    private var localEchoes: [String: [MausPendingSend]] = [:]
    private var queued: [String: [String: String]] = [:] // thread → send ID → queue ID
    private var activeQueues: [String: Set<String>] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    subscript(thread: String) -> Entry? { entries[thread] }
    func sending(_ thread: String) -> Bool { entries[thread]?.uncertain == false }
    func uncertain(_ thread: String) -> Bool { entries[thread]?.uncertain == true }

    func echoes(in thread: String) -> [MausPendingSend] { localEchoes[thread] ?? [] }

    func hasQueuedSend(_ thread: String) -> Bool { queued[thread] != nil }

    mutating func reconcileQueues(_ snapshot: [String: Set<String>], reconnecting: Bool = false) {
        for (thread, ids) in snapshot where sending(thread) && entries[thread]?.submitted == true {
            entries[thread]?.observedQueueIDs.formUnion(ids)
        }
        for (thread, sends) in queued {
            // A stream frame may predate the POST. Only a reconnect snapshot
            // can retire a queue ID we have never seen on this stream.
            for (id, queueID) in sends where snapshot[thread]?.contains(queueID) != true {
                if reconnecting || activeQueues[thread]?.contains(queueID) == true {
                    removeEcho(id, thread: thread)
                }
            }
        }
        activeQueues = snapshot
    }

    mutating func removeEcho(_ id: String, thread: String) {
        queued[thread]?[id] = nil
        if queued[thread]?.isEmpty == true { queued[thread] = nil }
        localEchoes[thread]?.removeAll { $0.id == id }
        if localEchoes[thread]?.isEmpty == true { localEchoes[thread] = nil }
    }

    mutating func begin(_ send: MausPendingSend, key: String) {
        entries[send.thread] = Entry(send: send, key: key)
        // Persist before clearing the editor. Uploads leave the original draft intact.
        if send.textOnly {
            localEchoes[send.thread, default: []].append(send)
            persist(send.thread)
        }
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
        if send.textOnly { localEchoes[send.thread, default: []].append(send) }
    }

    mutating func fail(_ thread: String) { entries[thread]?.uncertain = true }

    mutating func interrupt() {
        for (thread, entry) in entries {
            if entry.submitted || entry.send.textOnly { fail(thread) }
            else { entries[thread] = nil }
        }
    }

    /// A delayed acknowledgement owns only the caption originally submitted.
    mutating func confirm(_ id: String, thread: String, queueID: String? = nil) -> Entry? {
        if queueID == nil { removeEcho(id, thread: thread) }
        guard let entry = take(id, thread: thread) else { return nil }
        if let queueID {
            if entry.observedQueueIDs.contains(queueID), activeQueues[thread]?.contains(queueID) != true {
                removeEcho(id, thread: thread)
            } else {
                queued[thread, default: [:]][id] = queueID
            }
        }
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
