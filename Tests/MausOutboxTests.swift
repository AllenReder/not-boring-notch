// SOURCES: NotBoringNotch/components/Hermes/MausOutbox.swift
import Foundation

@main
struct MausOutboxTests {
    static func main() throws {
        let suite = "test.maus.outbox." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var outbox = MausOutbox(defaults: defaults)
        let a = MausPendingSend(id: "a", thread: "first", text: "hello", replyTo: nil, at: 1, fileIDs: [])
        let file = UUID()
        let b = MausPendingSend(id: "b", thread: "second", text: "photo", replyTo: "reply", at: 2, fileIDs: [file])
        outbox.begin(a, key: "A")
        outbox.submitted("first")
        outbox.fail("first")
        precondition(outbox.uncertain("first") && !outbox.uncertain("second"))
        outbox.begin(b, key: "B")
        precondition(outbox.sending("second") && !outbox.sending("first"))
        // Reconnecting during upload is safe because no message has been submitted.
        outbox.interrupt()
        precondition(outbox["second"] == nil && outbox.uncertain("first"))
        outbox.begin(b, key: "B")
        outbox.submitted("second")
        outbox.interrupt()
        precondition(outbox.uncertain("second"))
        let data = defaults.data(forKey: "B.unconfirmed")!
        let restored = try JSONDecoder().decode(MausPendingSend.self, from: data)
        var afterRestart = MausOutbox(defaults: defaults)
        afterRestart.restore(restored, key: "B")
        precondition(afterRestart.uncertain("second"))
        precondition(afterRestart.take("a", thread: "second") == nil)
        defaults.set("next draft", forKey: "B")
        precondition(afterRestart.confirm("b", thread: "second")?.send.fileIDs == [file])
        precondition(defaults.string(forKey: "B") == "next draft")
        defaults.set(b.text, forKey: "B")
        _ = outbox.confirm("b", thread: "second")
        precondition(defaults.string(forKey: "B") == nil)
        precondition(afterRestart.take("b", thread: "second") == nil)
        precondition(defaults.data(forKey: "B.unconfirmed") == nil)
        precondition(defaults.data(forKey: "A.unconfirmed") != nil)
        // A late receipt for an earlier send must not clear a newer submission.
        _ = outbox.take("a", thread: "first")
        let next = MausPendingSend(id: "next", thread: "first", text: "new", replyTo: nil, at: 3, fileIDs: [])
        outbox.begin(next, key: "A")
        precondition(outbox.take("a", thread: "first") == nil && outbox.sending("first"))
        // A queued send is accepted but not yet visible in history.
        outbox.submitted("first")
        _ = outbox.confirm("next", thread: "first", queueID: "q1")
        precondition(!outbox.sending("first") && defaults.data(forKey: "A.unconfirmed") == nil)
        precondition(outbox.echoes(in: "first").map(\.id) == ["a", "next"])
        outbox.removeEcho("a", thread: "first")
        let latest = MausPendingSend(id: "latest", thread: "first", text: "again", replyTo: nil, at: 4, fileIDs: [])
        outbox.begin(latest, key: "A")
        _ = outbox.confirm("next", thread: "first")
        precondition(outbox.echoes(in: "first").map(\.id) == ["latest"])
        precondition(outbox.sending("first") && defaults.data(forKey: "A.unconfirmed") != nil)
        // SSE may also beat the queued HTTP receipt.
        _ = outbox.confirm("latest", thread: "first")
        _ = outbox.confirm("latest", thread: "first", queueID: "q1")
        precondition(outbox.echoes(in: "first").isEmpty && !outbox.sending("first"))
        // Cross-device cancellation only retires the matching queued echo.
        outbox.begin(a, key: "A")
        outbox.submitted("first")
        _ = outbox.confirm("a", thread: "first", queueID: "q2")
        outbox.reconcileQueues([:]) // stream frame from before the send
        precondition(outbox.echoes(in: "first").map(\.id) == ["a"])
        outbox.reconcileQueues(["first": ["q2"]])
        precondition(outbox.hasQueuedSend("first"))
        outbox.begin(next, key: "A")
        outbox.submitted("first")
        outbox.reconcileQueues(["first": ["q3"]])
        precondition(outbox.echoes(in: "first").map(\.id) == ["next"])
        precondition(!outbox.hasQueuedSend("first") && outbox.sending("first"))
        // Cancellation can arrive before the receipt.
        outbox.reconcileQueues([:])
        _ = outbox.confirm("next", thread: "first", queueID: "q3")
        precondition(outbox.echoes(in: "first").isEmpty && !outbox.hasQueuedSend("first"))
        outbox.begin(a, key: "A")
        _ = outbox.confirm("a", thread: "first", queueID: "q4")
        outbox.reconcileQueues([:], reconnecting: true)
        precondition(outbox.echoes(in: "first").isEmpty && !outbox.hasQueuedSend("first"))
        let legacy = Data(#"{"id":"old","thread":"first","text":"saved","at":0}"#.utf8)
        let old = try JSONDecoder().decode(MausPendingSend.self, from: legacy)
        precondition(old.fileIDs == nil)
        print("MausBot outbox tests passed")
    }
}
