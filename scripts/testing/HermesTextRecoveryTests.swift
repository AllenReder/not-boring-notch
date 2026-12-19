import Foundation
@testable import HermesKit

/// Deliberately keep requests in flight across a relaunch, a reclaim, and a change of chat.
/// Use the SDK's real Drafts file, wire translation, and fake socket throughout.
@MainActor
enum HermesTextRecoveryTests {
    @MainActor
    private final class Client {
        let socket = FakeSocket()
        let drafts: Drafts
        let channel: JSONRPCChannel
        let chat: ChatThread
        private var seen = 0

        init(_ directory: URL, cached: CachedThread? = nil) async throws {
            let drafts = Drafts(directory: directory)
            drafts.load(for: testGateway)
            self.drafts = drafts
            let channel = JSONRPCChannel(socket: socket, heartbeatInterval: .noProbe, probeAfter: .noProbe)
            self.channel = channel
            chat = ChatThread(contactID: "scout", cached: cached, channel: { channel })
            chat.restoreOutbox(drafts[outbox: "scout"])
            chat.outboxChanged = { drafts[outbox: "scout"] = $0 }
            await channel.start()
            socket.deliver(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
            _ = try await channel.waitUntilReady()
        }

        func request(_ method: String) async throws -> JSONValue {
            try await wait { self.socket.sent.count > self.seen }
            let frame = socket.sent[seen]
            seen += 1
            precondition(frame["method"] == .string(method), "Expected \(method), got \(socket.sentMethods)")
            return frame
        }

        func reply(_ frame: JSONValue, _ result: JSONValue? = nil) throws {
            let refusal: JSONValue = ["code": -32000, "message": "queue_full", "data": ["reason": "queue_full"]]
            let response: JSONValue = ["jsonrpc": "2.0", "id": frame["id"]!,
                                       result == nil ? "error" : "result": result ?? refusal]
            socket.deliver(String(decoding: try JSONEncoder().encode(response), as: UTF8.self))
        }

        func attach(_ session: String = "fixture", running: Bool = false, history: [JSONValue] = []) async throws {
            chat.open(knownID: session, dialect: .canonical)
            let resume = try await request("session.resume")
            precondition(resume["params"]?["omit_messages"] != true)
            try reply(resume, ["session_id": .string(session), "running": .bool(running), "pending": [],
                               "subscription_id": "sub", "execution_generation": 1, "revision": 1,
                               "display_messages": .array(history)])
            try await wait { self.chat.canSend }
        }

        func event(_ type: String, _ payload: JSONValue = [:]) {
            chat.apply(GatewayEvent(type: type, sessionID: chat.sessionID!, seq: nil, payload: payload))
        }
    }

    private static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(ready(), "Timed out waiting for text submission")
    }

    static func run(in directory: URL) async throws {
        try await relaunch(in: directory.appending(path: "relaunch"))
        try await unbound(in: directory.appending(path: "unbound"))
        try await steering(in: directory.appending(path: "steering"))
        try await held(in: directory.appending(path: "held"))
        try await lateReceipt(in: directory.appending(path: "reclaimed"))
        print("Passed: durable text, steer review, held queue, retry session and stale receipts")
    }

    private static func relaunch(in directory: URL) async throws {
        let first = try await Client(directory)
        defer { first.socket.close() }
        try await first.attach()
        first.chat.send("before quit")
        // It must be durable even before the Task gets to issue its first RPC.
        let disk = Drafts(directory: directory)
        disk.load(for: testGateway)
        let pending = disk[outbox: "scout"].first!
        precondition(pending.text == "before quit" && pending.outbox == .sending)
        let request = try await first.request("prompt.submit")
        precondition(request["params"]?["submission_id"]?.stringValue == pending.id)
        first.drafts["scout"] = "next draft"
        first.drafts.save()

        let restored = try await Client(directory, cached: first.chat.cacheEntry)
        defer { restored.socket.close() }
        let chat = restored.chat
        try await restored.attach(history: [["role": "user", "text": "before quit",
                                             "display_metadata": ["submission_id": "different"]]])
        let recovered = chat.outbox.first!
        precondition(recovered.id == pending.id && recovered.text == pending.text)
        precondition(chat.needsReview(recovered) && chat.canChange(recovered) && chat.canRetry(recovered))
        precondition(restored.drafts["scout"] == "next draft")
        chat.detach()
        try await restored.attach("other")
        precondition(chat.needsReview(recovered) && !chat.canRetry(recovered))
        chat.retry(recovered)
        precondition(chat.outbox == [recovered])
        chat.detach()
        try await restored.attach(history: [["role": "user", "text": "before quit",
                                             "display_metadata": ["submission_id": .string(pending.id)]]])
        precondition(chat.outbox.isEmpty && restored.drafts[outbox: "scout"].isEmpty)
        precondition(restored.socket.sentMethods == ["session.resume", "session.resume", "session.resume"])
    }

    private static func unbound(in directory: URL) async throws {
        let disk = Drafts(directory: directory)
        disk.load(for: testGateway)
        disk[outbox: "scout"] = [QueuedMessage(id: "old", text: "wrong target", outbox: .sending),
                                 QueuedMessage(id: "later", text: "waiting", outbox: .waiting)]
        disk.save()
        let client = try await Client(directory)
        defer { client.socket.close() }
        try await client.attach("replacement")
        let chat = client.chat
        precondition(chat.outbox.count == 2)
        for message in chat.outbox {
            precondition(chat.needsReview(message) && !chat.canRetry(message) && chat.canChange(message))
            chat.retry(message)
            chat.deleteUnsent(message)
        }
        precondition(client.socket.sentMethods == ["session.resume"])
    }

    private static func steering(in directory: URL) async throws {
        let client = try await Client(directory)
        defer { client.socket.close() }
        try await client.attach(running: true)
        let chat = client.chat
        chat.send("add detail")
        let steer = try await client.request("session.steer")
        // A rejection without delivered=false may still have reached the agent.
        try client.reply(steer, ["status": "rejected"])
        try await wait { chat.outbox.first?.outbox == .failed }
        let item = chat.outbox[0]
        precondition(item.needsReview && chat.canChange(item) && !chat.canRetry(item))
        chat.retry(item)
        precondition(chat.outbox == [item] && chat.state.isRunning)
        chat.editUnsent(item)
        precondition(chat.prefill == "add detail" && chat.outbox.isEmpty)

        chat.send("follow up")
        _ = try await client.request("session.steer")
        let restored = try await Client(directory)
        defer { restored.socket.close() }
        try await restored.attach(history: [["role": "user", "text": "follow up", "display_kind": "steer"]])
        let unknown = restored.chat.outbox[0]
        precondition(unknown.text == "follow up" && unknown.needsReview && !restored.chat.canRetry(unknown))
        restored.chat.retry(unknown)
        precondition(restored.chat.outbox == [unknown] && restored.socket.sentMethods == ["session.resume"])
        restored.chat.deleteUnsent(unknown)
        precondition(restored.chat.outbox.isEmpty && !client.socket.sentMethods.contains("prompt.submit"))
    }

    private static func held(in directory: URL) async throws {
        let client = try await Client(directory)
        defer { client.socket.close() }
        try await client.attach()
        let chat = client.chat
        client.event("session.info", ["running": true, "queue_held": true, "pending": [
            ["input_id": "waiting", "admission_id": "older", "text": "older", "status": "queued", "controls": ["replace"]]
        ]])
        precondition(chat.queueHeldByStop && !chat.state.isRunning)
        chat.send("after stop")
        let first = try await client.request("prompt.submit")
        try client.reply(first)
        try await wait { chat.outbox.first?.outbox == .failed }
        let rejected = chat.outbox[0]
        precondition(chat.canRetry(rejected) && chat.canChange(rejected) && !rejected.isHeld && !chat.needsReview(rejected))
        precondition(chat.queuedOnGateway.map(\.text) == ["older"])
        chat.detach()
        try await client.attach("other")
        precondition(chat.needsReview(rejected) && !chat.canRetry(rejected))
        chat.detach()
        try await client.attach()
        chat.retry(rejected)
        let retry = try await client.request("prompt.submit")
        precondition(retry["params"]?["submission_id"] == first["params"]?["submission_id"])
        try client.reply(retry, ["status": "unknown"])
        try await wait { chat.outbox.first?.outbox == .failed }
        let uncertain = chat.outbox[0]
        precondition(uncertain.id == rejected.id && chat.needsReview(uncertain) && chat.canRetry(uncertain))
        chat.retry(uncertain)
        let accepted = try await client.request("prompt.submit")
        precondition(accepted["params"]?["submission_id"] == first["params"]?["submission_id"])
        try client.reply(accepted, ["status": "queued", "admission_id": "new"])
        try await wait { chat.outbox.isEmpty }
        precondition(chat.queuedOnGateway.map(\.text) == ["after stop"])
    }

    private static func lateReceipt(in directory: URL) async throws {
        let client = try await Client(directory)
        defer { client.socket.close() }
        try await client.attach()
        let chat = client.chat
        chat.state.sendLocally("old")
        async let stale = chat.submit("old", sessionID: "fixture", channel: client.channel)
        let first = try await client.request("prompt.submit")
        client.event("session.reclaimed")
        try await client.attach(running: true)
        client.event("message.delta", ["text": "still"])
        let original = chat.state.items
        try client.reply(first)
        let accepted = await stale
        precondition(!accepted && chat.state.isRunning && chat.state.items == original && chat.state.draft == "still")
        client.event("message.delta", ["text": " running"])
        precondition(chat.state.draft == "still running" && chat.outbox.isEmpty)

        // The same attachment can also move on to a new turn before an old response arrives.
        async let previous = chat.submit("previous", sessionID: "fixture", channel: client.channel)
        let delayed = try await client.request("prompt.submit")
        client.event("message.complete", ["status": "complete", "text": "still running"])
        client.event("message.start")
        client.event("message.delta", ["text": "next"])
        let before = chat.state.items
        try client.reply(delayed)
        let taken = await previous
        precondition(!taken && chat.state.isRunning && chat.state.items == before && chat.state.draft == "next")
    }
}
