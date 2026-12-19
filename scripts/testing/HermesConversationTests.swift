import Foundation
@testable import HermesKit

/// A single canonical Bot Chat, using HermesKit's in-memory transports. No live endpoint or Keychain.
@MainActor
private final class EchoGateway {
    private var sockets: [FakeSocket] = []
    private var history: [JSONValue] = []
    private var tasks: [Task<Void, Never>] = []
    private var sequence = 0
    private let session: JSONValue = "local-test-chat"
    private(set) var firstClientSessions: JSONValue?

    var submittedTexts: [String] {
        history.compactMap { $0["role"] == "user" ? $0["text"]?.stringValue : nil }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        sockets.forEach { $0.close() }
    }

    func client() async throws -> HermesChatStore {
        let socket = FakeSocket()
        sockets.append(socket)
        let channel = JSONRPCChannel(socket: socket, heartbeatInterval: .noProbe, probeAfter: .noProbe)
        let model = AppModel(
            tokenStore: MemoryTokenStore(), http: ScriptedHTTP { _ in (404, "{}") },
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            cache: OfflineCache(directory: .temporaryDirectory.appending(path: UUID().uuidString)),
            makeSocket: { _ in socket })
        await channel.start()
        socket.deliver(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
        model.link = .online(try await channel.waitUntilReady().dialect)
        model.channel = channel
        model.reportsActivity = true
        model.session = .signedIn(testGateway)
        // The first client has no saved chat ID until the initial attachment completes.
        model.contacts = [Contact(id: "scout", name: "Scout", chatID: sockets.count == 1 ? nil : session.stringValue)]
        tasks.append(Task { for await event in channel.events { model.route(event) } })
        tasks.append(Task {
            var seen = 0
            while !Task.isCancelled {
                let frames = socket.sent
                for frame in frames.dropFirst(seen) { respond(to: frame, on: socket) }
                seen = frames.count
                try? await Task.sleep(for: .milliseconds(5))
            }
        })
        let store = HermesChatStore(model: model)
        store.setVisible(true)
        return store
    }

    private func respond(to frame: JSONValue, on socket: FakeSocket) {
        guard let method = frame["method"]?.stringValue else { return }
        func reply(_ result: JSONValue) {
            deliver(["jsonrpc": "2.0", "id": frame["id"] ?? .null, "result": result], to: socket)
        }
        switch method {
        case "session.list":
            reply(["sessions": []])
        case "session.create":
            reply(["session_id": session])
        case "client.activity":
            if socket === sockets.first { firstClientSessions = frame["params"]?["sessions"] }
            reply([:])
        case "session.resume":
            precondition(frame["params"]?["session_id"] == session)
            reply(["session_id": session, "running": false, "subscription_id": "sub",
                   "execution_generation": 1, "revision": 1, "replay_epoch": "test",
                   "last_sequence": .number(Double(sequence)), "display_messages": .array(history)])
        case "session.history":
            reply(["messages": .array(history), "display_messages": .array(history)])
        case "commands.catalog":
            precondition(frame["params"]?["session_id"] == session)
            reply([
                "pairs": [["/status", "Session status"], ["/new", "New chat"], ["/model", "Desktop only"],
                          ["/translate", "Translate text"], ["/retry", "Edit last message"]],
                "commands": ["/status": [:], "/new": [:], "/model": ["desktop": "hidden"]],
                "skills": ["/translate": ["origin": "bundled"]],
            ])
        case "command.dispatch":
            precondition(frame["params"]?["session_id"] == session)
            let argument = frame["params"]?["arg"]
            switch frame["params"]?["name"]?.stringValue {
            case "status":
                precondition(argument == "")
                deliver(["jsonrpc": "2.0", "id": frame["id"] ?? .null,
                         "error": ["code": 4018, "message": "not a quick/plugin/bundle/skill command: status"]],
                        to: socket)
            case "translate":
                precondition(argument == "Good morning  早安")
                reply(["type": "skill", "message": "Translate: Good morning  早安"])
            case "retry":
                precondition(argument == "")
                reply(["type": "prefill", "message": "Edit before sending"])
            default:
                preconditionFailure("Unexpected command dispatch")
            }
        case "slash.exec":
            precondition(frame["params"]?["session_id"] == session && frame["params"]?["command"] == "/status")
            reply(["output": "Scout is ready"])
        case "prompt.submit":
            precondition(frame["params"]?["session_id"] == session)
            precondition(frame["params"]?["profile"] == "scout")
            let question = frame["params"]?["text"] ?? .null
            let answer = JSONValue.string("Echo: " + (question.stringValue ?? ""))
            let id = frame["params"]?["submission_id"] ?? .null
            reply(["admission_id": id, "status": "queued"])
            broadcast("message.start", [:])
            broadcast("session.info", ["pending": [["status": "started", "input_id": id, "text": question]]])
            broadcast("message.delta", ["text": answer])
            history += [["role": "user", "text": question], ["role": "assistant", "text": answer]]
            broadcast("message.complete", ["text": answer, "content": answer, "status": "complete"])
        default:
            reply([:])
        }
    }

    private func broadcast(_ type: String, _ payload: JSONValue) {
        sequence += 1
        let params: JSONValue = ["type": .string(type), "session_id": session, "payload": payload,
                                 "seq": .number(Double(sequence)), "replay_epoch": "test"]
        for socket in sockets { deliver(["jsonrpc": "2.0", "method": "event", "params": params], to: socket) }
    }

    private func deliver(_ frame: JSONValue, to socket: FakeSocket) {
        socket.deliver(String(decoding: try! JSONEncoder().encode(frame), as: UTF8.self))
    }
}

@main @MainActor
struct HermesConversationTests {
    private static func wait(for condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(condition(), "Timed out waiting for a chat update")
    }

    private static func checkCommands() async throws {
        let gateway = EchoGateway()
        defer { gateway.stop() }
        let store = try await gateway.client()
        let chat = store.thread!
        try await wait { chat.canSend }
        await chat.loadCommands()
        precondition(chat.commands == [
            SlashCommand(name: "/status", description: "Session status", kind: .command),
            SlashCommand(name: "/translate", description: "Translate text", kind: .skill),
            SlashCommand(name: "/retry", description: "Edit last message", kind: .command),
        ])

        func send(_ text: String) {
            store.appendDraft(text, to: chat.contactID)
            precondition(store.canSend(chat))
            store.send(chat)
            precondition(store.model.drafts[chat.contactID].isEmpty)
        }
        send("/status")
        try await wait { chat.state.items.last?.content == .output("Scout is ready") }
        precondition(chat.state.items.map(\.content) == [.user("/status"), .output("Scout is ready")])
        precondition(!chat.state.isRunning && gateway.submittedTexts.isEmpty)

        let skill = "/translate   Good morning  早安"
        send(skill)
        try await wait { !chat.state.isRunning && chat.state.items.count >= 4 }
        precondition(chat.state.items.suffix(2).map(\.content) == [
            .user(skill), .assistant("Echo: Translate: Good morning  早安"),
        ])
        send("/retry")
        store.appendDraft("New draft", to: chat.contactID)
        try await wait { chat.prefill == "Edit before sending" }
        precondition(store.model.drafts[chat.contactID] == "New draft")
        precondition(chat.state.items.count == 4 && gateway.submittedTexts == ["Translate: Good morning  早安"])
        print("Passed: slash catalog, built-in fallback, skill arguments and editable prefill")
    }

    static func main() async throws {
        try await checkCommands()
        let gateway = EchoGateway()
        defer { gateway.stop() }
        let first = try await gateway.client()
        let second = try await gateway.client()
        let a = first.thread!
        let b = second.thread!
        try await wait { a.canSend && b.canSend }
        try await wait { gateway.firstClientSessions == ["local-test-chat"] }
        first.setFocused(false)
        try await wait { gateway.firstClientSessions == [] }
        precondition(first.thread === a && first.model.visibleContactID == nil && !first.model.isFocused)
        first.setFocused(true)
        try await wait { gateway.firstClientSessions == ["local-test-chat"] }
        precondition(first.thread === a && first.model.visibleContactID == "scout")
        first.appendDraft("hello", to: "scout")
        first.model.link = .offline("Simulated disconnect")
        first.send(a)
        precondition(a.sends == 0 && first.model.drafts["scout"] == "hello")
        first.model.link = .online(.canonical)
        first.refreshChat()
        first.send(a)
        first.setVisible(false)
        precondition(first.model.visibleContactID == nil)
        try await wait { !a.state.isRunning && !b.state.isRunning && b.state.items.count >= 2 }
        try await wait { gateway.firstClientSessions == [] }
        first.setVisible(true)
        precondition(first.thread === a)
        try await wait { gateway.firstClientSessions == ["local-test-chat"] }
        first.appendDraft("draft", to: "scout")
        first.send(b)
        precondition(first.model.drafts["scout"] == "draft")
        second.appendDraft("你好", to: "scout")
        second.send(b)
        try await wait { !a.state.isRunning && !b.state.isRunning && a.state.items.count >= 4 }
        precondition(first.model.drafts["scout"] == "draft")
        let fresh = try await gateway.client()
        let c = fresh.thread!
        try await wait { c.canSend }
        for chat in [a, b, c] {
            precondition(chat.state.items.map(\.content) == [.user("hello"), .assistant("Echo: hello"),
                                                       .user("你好"), .assistant("Echo: 你好")])
        }
        print("Two clients exchanged turns and a fresh one recovered both in order.")
    }
}
