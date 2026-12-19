import Foundation
import Synchronization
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
        restored.load(for: model.auth!)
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
        let store = HermesChatStore(model: model, preferences: defaults)
        var order = HermesBotOrder()
        order.togglePin("beta")
        store.setBotOrder(order, for: other.baseURL.absoluteString)
        store.setVisible(true)
        let files = HermesVoiceDraft.forChat(chat)
        files.addVoiceNote(data: Data("voice".utf8), duration: 2)
        chat.send("before rename")
        let submission = try await request("prompt.submit", on: second)
        let id = submission["params"]!["submission_id"]!.stringValue!
        let renamed: JSONValue = ["profiles": [
            ["name": "beta", "canonical_session": ["id": "replacement"]],
            ["name": "gamma", "previous_names": ["beta"], "canonical_session": ["id": "beta-chat"]]
        ]]
        let rows = try renamed.decode(ProfileList.self).profiles
        let refreshing = Task { try await model.refreshRoster(on: model.channel!) }
        try await reply(request("profiles.list", on: second, index: 1), on: second, with: renamed)
        try await reply(request("groups.list", on: second, index: 1), on: second, with: ["rooms": []])
        try await refreshing.value
        let moved = model.threads["gamma"]!
        precondition(chat.channel() == nil && moved.outbox.first?.id == id)
        precondition(store.selectedID == "gamma" && store.botOrder.pinned == ["gamma"])
        precondition(model.currentID(for: "beta") == "beta" && model.drafts["beta"].isEmpty)
        let reused = model.thread(for: bot)
        precondition(HermesVoiceDraft.forChat(moved) === files && HermesVoiceDraft.forChat(reused).attachments.isEmpty)
        var lateAlerts = 0
        model.agentAlerted = { _, _ in lateAlerts += 1 }
        chat.backgroundTaskFinished?("before rename", "late reply")
        precondition(lateAlerts == 0)
        model.drafts["beta"] = "another Bot"
        try reply(submission, on: second, with: nil)
        try await reply(request("session.detach", on: second), on: second, with: [:])
        await moved.released?.value
        restored.load(for: model.auth!)
        precondition(moved.outbox.count == 1 && moved.outbox[0].text == "before rename")
        precondition(restored["gamma"] == "second gateway" && restored[outbox: "gamma"].map(\.id) == [id])
        precondition(reused.outbox.isEmpty && restored[outbox: "beta"].isEmpty && model.drafts["beta"] == "another Bot")
        model.followProfileChanges(Array(rows.reversed()))
        precondition(model.threads["gamma"] === moved && model.drafts["gamma"] == "second gateway")
        precondition(model.threads["beta"] === reused && model.drafts["beta"] == "another Bot")
        try checkColdRename(in: directory.appending(path: "cold"), auth: model.auth!)
        model.leave(forgetting: true)
        print("Passed: simultaneous rename and old name reuse preserve selection, voice, pending sends and drafts")
        try await checkOldAlerts(in: directory.appending(path: "same"), next: testGateway)
        try await checkOldAlerts(in: directory.appending(path: "other"), next: other)
        print("Passed: retired threads cannot post or withdraw alerts after relogin or gateway changes")
    }

    /// A previous launch may leave drafts but no cached roster. Name reuse and
    /// old rename claims must resolve to one session independently of row order.
    private static func checkColdRename(in directory: URL, auth: AuthSession) throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(tokenStore: MemoryTokenStore(), http: ScriptedHTTP { _ in (404, "{}") },
                             defaults: defaults, cache: OfflineCache(directory: directory),
                             draftsDirectory: directory, makeSocket: { _ in FakeSocket() })
        let saved = Drafts(directory: directory)
        saved.load(for: auth)
        saved.rememberSession("original", for: "beta")
        saved["beta"] = "cold draft"
        saved.save()
        model.drafts.load(for: auth)
        let roster: JSONValue = ["profiles": [
            ["name": "gamma", "previous_names": ["beta"],
             "canonical_session": ["id": "base", "resolved_id": "original"]],
            ["name": "beta", "canonical_session": ["id": "replacement"]],
            ["name": "delta", "previous_names": ["beta"], "canonical_session": ["id": "other"]]
        ]]
        let rows = try roster.decode(ProfileList.self).profiles
        model.followProfileChanges(rows)
        precondition(model.currentID(for: "beta") == "beta" && model.drafts["beta"].isEmpty)
        precondition(model.drafts["gamma"] == "cold draft" && model.drafts["delta"].isEmpty)
        model.contacts = rows.map(Contact.init(profile:))
        model.drafts["beta"] = "new draft"
        model.followProfileChanges(Array(rows.reversed()))
        precondition(model.drafts["gamma"] == "cold draft" && model.drafts["beta"] == "new draft")
        let compressed: JSONValue = ["profiles": [
            ["name": "gamma", "previous_names": ["beta"], "canonical_session": ["id": "original"]],
            ["name": "beta", "canonical_session": ["id": "replacement", "resolved_id": "compressed"]]
        ]]
        model.followProfileChanges(try compressed.decode(ProfileList.self).profiles)
        precondition(model.drafts["beta"] == "new draft" && model.drafts.sessions["beta"] == "compressed")

        // Two new names claim the same stored chat. Neither gets its contents.
        let ambiguous: JSONValue = ["profiles": [
            ["name": "left", "previous_names": ["beta"], "canonical_session": ["id": "compressed"]],
            ["name": "right", "previous_names": ["beta"], "canonical_session": ["id": "compressed"]],
            ["name": "beta", "canonical_session": ["id": "different"]]
        ]]
        let store = HermesChatStore(model: model)
        let old = model.thread(for: model.contacts.first { $0.id == "beta" }!)
        let data = Data("unassigned voice".utf8)
        HermesVoiceDraft.forChat(old).addVoiceNote(data: data, duration: 2)
        model.drafts[outbox: "beta"] = [QueuedMessage(id: "held", text: "check before sending", outbox: .failed)]
        model.followProfileChanges(try ambiguous.decode(ProfileList.self).profiles)
        let isolated = model.drafts.recoveredDrafts
        precondition(isolated.count == 1 && isolated.first?.attachments.first?.data == data)
        precondition(!model.owns(old) && store.thread == nil)
        saved.load(for: auth)
        for id in ["beta", "left", "right"] {
            precondition(saved[id].isEmpty && saved[outbox: id].isEmpty)
        }
        let copy = saved.recoveredDrafts.first!
        precondition(copy.attachments.isEmpty && copy.text == "new draft" && copy.pending.first?.id == "held")
        saved.discardRecoveredDraft(copy.id)
        saved.load(for: auth)
        precondition(saved.recoveredDrafts.isEmpty)
        print("Passed: cold roster rename, competing claims, compression and unassigned draft recovery")
    }

    /// The HTTP transport completes a background lookup even after cancellation.
    private static func checkOldAlerts(in directory: URL, next: GatewayAddress) async throws {
        let socket = FakeSocket()
        defer { socket.close() }
        let gate = Mutex<[CheckedContinuation<Void, Never>]>([])
        let http = ScriptedHTTP { request in
            guard request.url?.path.contains("/api/sessions/") == true else { return (404, "{}") }
            await withCheckedContinuation { continuation in gate.withLock { $0.append(continuation) } }
            return (200, #"{"messages":[{"role":"assistant","content":"old answer","timestamp":44}]}"#)
        }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(tokenStore: MemoryTokenStore(), http: http, defaults: defaults,
                             cache: OfflineCache(directory: directory), draftsDirectory: directory,
                             makeSocket: { _ in socket })
        let channel = JSONRPCChannel(socket: socket, heartbeatInterval: .noProbe, probeAfter: .noProbe)
        await channel.start()
        model.link = .online(.canonical)
        model.channel = channel
        model.auth = HermesMediaIsolationTests.auth(http)
        model.session = .signedIn(testGateway)
        let bot = Contact(id: "beta", name: "First", chatID: "original")
        model.contacts = [bot]
        let old = model.thread(for: bot)
        model.openThread(for: bot)
        try await reply(request("session.resume", on: socket), on: socket, with: [
            "session_id": "original", "running": false, "pending": [], "display_messages": [],
            "subscription_id": "sub", "execution_generation": 1, "revision": 1
        ])
        try await wait { old.canSend }
        var alerts: [String] = [], withdrawn: [String] = []
        model.agentAlerted = { alerts.append($0.name + " " + $1.preview) }
        model.alertWithdrawn = { withdrawn.append($0) }
        old.backgroundTasks = [BackgroundTask(id: "bg", task: "check")]
        old.recoverMissed(rejoined: false)
        let reading = old.recovery!
        try await wait { gate.withLock { !$0.isEmpty } }
        model.leave(forgetting: false)
        model.auth = HermesMediaIsolationTests.auth(http, gateway: next)
        model.session = .signedIn(next)
        let replacement = Contact(id: "beta", name: "Second", chatID: "replacement")
        model.contacts = [replacement]
        let fresh = model.thread(for: replacement)
        gate.withLock { $0 }.forEach { $0.resume() }
        await reading.value
        old.alert?(AgentAlert(id: "id", kind: .message, subtitle: nil, preview: "stale"))
        old.alertWithdrawn?("id")
        old.backgroundTaskFinished?("task", "late")
        old.goalEnded?("goal", "late")
        precondition(alerts.isEmpty && withdrawn.isEmpty && old.backgroundResults.isEmpty)
        fresh.receiveBackgroundResult(["task_id": "bg", "text": "new answer"])
        fresh.alertWithdrawn?("id")
        precondition(alerts == ["Second new answer"] && withdrawn == ["id"])
    }
}
