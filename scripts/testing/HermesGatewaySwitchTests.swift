import Foundation
@testable import HermesKit

/// Drive AppModel's actual connection loop with two independent, in-memory gateways.
@MainActor
enum HermesGatewaySwitchTests {
    private static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(ready(), "Gateway switch timed out")
    }

    private static func request(_ method: String, on socket: FakeSocket, index: Int = 0) async throws -> JSONValue {
        func calls() -> [JSONValue] {
            socket.sent.filter {
                $0["method"] == .string(method) && (method != "profiles.list" || $0["params"]?["include_sessions"] == true)
            }
        }
        try await wait { calls().count > index }
        return calls()[index]
    }

    private static func reply(_ frame: JSONValue, on socket: FakeSocket, with result: JSONValue?) throws {
        let error: JSONValue = ["code": -32000, "message": "queue_full", "data": ["reason": "queue_full"]]
        let response: JSONValue = ["jsonrpc": "2.0", "id": frame["id"]!, result == nil ? "error" : "result": result ?? error]
        socket.deliver(String(decoding: try JSONEncoder().encode(response), as: UTF8.self))
    }

    private static func connect(_ socket: FakeSocket) async throws -> JSONValue {
        socket.deliver(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
        for index in 0..<2 {
            let capabilities = try await request("client.capabilities", on: socket, index: index)
            try reply(capabilities, on: socket, with: [:])
        }
        return try await request("profiles.list", on: socket)
    }

    static func run(in directory: URL) async throws {
        let first = FakeSocket(), second = FakeSocket()
        defer { first.close(); second.close() }
        let other = try GatewayAddress(parsing: "https://second.example.com")
        let suite = "GatewaySwitch-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let http = ScriptedHTTP { request in
            request.url?.path == "/api/auth/ws-ticket" ? (200, #"{"ticket":"fixture"}"#) : (404, "{}")
        }
        let drafts = directory.appending(path: "switch-drafts")
        let cache = OfflineCache(directory: directory.appending(path: "switch-cache"))
        let model = AppModel(
            tokenStore: MemoryTokenStore(), http: http, defaults: defaults, cache: cache, draftsDirectory: drafts,
            makeSocket: { $0.host == other.baseURL.host ? second : first })
        model.relay = PushRelay(relay: other.baseURL, registration: .init(
            id: "fixture", secret: "", sendKey: "", sealKey: Data(), token: "", environment: "sandbox"))
        model.begin(HermesMediaIsolationTests.auth(http))
        let roster = try await connect(first)
        let oldLink = model.linkTask!
        let oldChannel = model.channel!
        let bot = Contact(id: "beta", name: "Beta", picture: .init(revision: 0, isPhoto: false))
        let oldChat = model.thread(for: bot)
        model.pictures.refresh([bot], on: oldChannel)
        let picture = try await request("profiles.get_asset", on: first)
        // Another read has passed profiles.list and is still waiting on room capabilities.
        let rooms = Task { try await model.refreshRoster(on: oldChannel) }
        let extra = try await request("profiles.list", on: first, index: 1)
        try reply(extra, on: first, with: ["profiles": [["name": "alpha"]]])
        try await reply(request("groups.list", on: first), on: first, with: ["rooms": [["room_id": "old"]]])
        let capabilities = try await request("groups.capabilities", on: first)
        // Seed a previous launch's cache, then queue a save immediately before signing out.
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        let previous = OfflineCache.Snapshot(contacts: [bot], threads: [:])
        try JSONEncoder().encode(previous).write(to: cache.directory.appending(path: testGateway.fileName))
        precondition(cache.load(for: testGateway) == previous)
        model.saveCache(for: testGateway, later: true)
        model.leave(forgetting: true)

        model.begin(HermesMediaIsolationTests.auth(http, gateway: other))
        let fresh = try await connect(second)
        try reply(fresh, on: second, with: [
            "profiles": [["name": "beta", "has_avatar": true, "canonical_session": ["id": "beta-chat"]]]
        ])
        try await reply(request("groups.list", on: second), on: second, with: ["rooms": []])
        let resume = try await request("session.resume", on: second)
        try reply(resume, on: second, with: [
            "session_id": "beta-chat", "running": false, "pending": [], "display_messages": [],
            "subscription_id": "sub", "execution_generation": 1, "revision": 1
        ])
        try await wait { model.threads["beta"]?.canSend == true }
        let chat = model.threads["beta"]!
        model.contacts.append(Contact(room: RoomSummary(["room_id": "here"])!))
        model.drafts["beta"] = "second gateway"
        model.drafts["room:here"] = "second room"
        model.drafts.save()
        try await reply(request("profiles.get_asset", on: second), on: second,
                        with: ["found": true, "data": "data:image/png;base64,bmV3"])
        try await wait { model.pictures.data(for: "beta") == Data("new".utf8) }

        try reply(picture, on: first, with: ["found": true, "data": "data:image/png;base64,b2xk"])
        try reply(capabilities, on: first, with: ["methods": ["groups.context"]])
        try await rooms.value
        try reply(roster, on: first, with: [
            "profiles": [["name": "alpha", "canonical_session": ["id": "alpha-chat"]]]
        ])
        try await wait { first.isClosed }
        await oldLink.value
        model.drafts.save()
        let restored = Drafts(directory: drafts)
        restored.load(for: other)
        precondition(model.session == .signedIn(other) && model.link.isOnline)
        precondition(model.contacts.map(\.id) == ["beta", "room:here"] && model.roomCalls == nil)
        precondition(model.threads["beta"] === chat && oldChat.channel() == nil && oldChat.gateway?() == nil)
        precondition(model.drafts["beta"] == "second gateway" && restored["beta"] == "second gateway")
        precondition(restored["room:here"] == "second room" && model.pictures.data(for: "beta") == Data("new".utf8))
        precondition(second.sentMethods.filter { $0 == "session.resume" }.count == 1)
        precondition(cache.load(for: testGateway) == nil)
        print("Passed: stale roster, room, avatar, thread and cache isolated across logins")

        // A rename interrupts an outstanding prompt before its rejection arrives. A new Bot
        // can immediately reuse the old ID, so the old callback must not write to that ID.
        chat.send("before rename")
        let submission = try await request("prompt.submit", on: second)
        let id = submission["params"]!["submission_id"]!.stringValue!
        var replacement: ChatThread?
        model.threadRenamed = { before, after in
            precondition(before === chat && before.channel() == nil)
            replacement = after
        }
        let renamed: JSONValue = ["profiles": [["name": "gamma", "previous_names": ["beta"]]]]
        let rows = try renamed.decode(ProfileList.self).profiles
        model.followProfileChanges(rows)
        let moved = model.threads["gamma"]!
        precondition(replacement === moved && moved.outbox.first?.id == id)
        model.contacts.append(bot)
        let reused = model.thread(for: bot)
        model.drafts["beta"] = "another Bot"
        try reply(submission, on: second, with: nil)
        try await reply(request("session.detach", on: second), on: second, with: [:])
        await moved.released?.value
        restored.load(for: other)
        precondition(moved.outbox.count == 1 && moved.outbox[0].text == "before rename")
        precondition(restored["gamma"] == "second gateway" && restored[outbox: "gamma"].map(\.id) == [id])
        precondition(reused.outbox.isEmpty && restored[outbox: "beta"].isEmpty && model.drafts["beta"] == "another Bot")
        replacement = nil
        model.followProfileChanges(rows)
        precondition(replacement == nil && model.threads["gamma"] === moved && model.drafts["gamma"] == "second gateway")
        model.leave(forgetting: true)
        print("Passed: a renamed chat keeps pending text and the old ID can be reused safely")
    }
}
