import Foundation
@testable import HermesKit

/// Drive requests and receipts separately. In particular, leave request.cancel queued
/// while the main actor still shows the card that another client has just answered.
@MainActor
enum HermesAnswerTests {
    private static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(ready(), "Timed out waiting for answer state")
    }

    static func run(in _: URL) async throws {
        var state = ThreadState(history: [HistoryMessage(role: "user", text: "Start")], running: true)
        func reserve(_ command: String) -> ThreadState.AnswerSlot {
            state.reserveAnswer(.approvals([AnsweredApproval(command: command, choice: .once)]))
        }
        let firstSlot = reserve("a")
        state.insertAnswer(firstSlot, earlierTurn: false)
        let b = reserve("b")
        let c = reserve("c")
        state.insertAnswer(c, earlierTurn: false)
        state.insertAnswer(b, earlierTurn: false)
        guard case .approvals(let decisions) = state.items.last?.content else { fatalError("Missing decisions") }
        precondition(decisions.map(\.command) == ["a", "b", "c"])

        let socket = FakeSocket()
        defer { socket.close() }
        let channel = JSONRPCChannel(socket: socket, heartbeatInterval: .noProbe, probeAfter: .noProbe)
        let chat = ChatThread(contactID: "scout", channel: { channel })
        await channel.start()
        func deliver(_ frame: JSONValue) throws {
            socket.deliver(String(decoding: try JSONEncoder().encode(frame), as: UTF8.self))
        }
        var seen = 0
        func next(_ method: String?) async throws -> JSONValue {
            try await wait { socket.sent.count > seen }
            let frame = socket.sent[seen]
            seen += 1
            precondition(frame["method"]?.stringValue == method, "Unexpected frame \(socket.sentMethods)")
            return frame
        }
        func reply(_ frame: JSONValue, rejecting: Bool = false) throws {
            let error: JSONValue = ["code": 4004, "message": "invalid_params", "data": ["reason": "invalid_params"]]
            try deliver(["jsonrpc": "2.0", "id": frame["id"]!,
                         rejecting ? "error" : "result": rejecting ? error : ["status": "resolved"]])
        }
        func event(_ type: String, _ payload: JSONValue) throws {
            try deliver(["jsonrpc": "2.0", "method": "event", "params": [
                "type": .string(type), "session_id": "fixture", "payload": payload]])
        }
        func ask(_ kind: String, _ id: String) async throws {
            try event(kind + ".request", ["kind": .string(kind), "prompt_id": .string(id),
                "execution_generation": 1, "command": "pwd", "question": "Which?", "choices": ["once", "deny"]])
            try await wait { chat.approvals.first?.id == id || chat.questions.first?.id == id }
        }
        func apply(_ type: String, _ payload: JSONValue = [:]) {
            chat.apply(GatewayEvent(type: type, sessionID: "fixture", seq: nil, payload: payload))
        }
        try event("gateway.ready", ["session_authority": true])
        let dialect = try await channel.waitUntilReady().dialect
        chat.open(knownID: "fixture", dialect: dialect)
        let attach = try await next("session.resume")
        try deliver(["jsonrpc": "2.0", "id": attach["id"]!, "result": [
            "session_id": "fixture", "running": true, "execution_generation": 1, "subscription_id": "sub",
            "display_messages": [["role": "user", "text": "Start"]], "pending": []]])
        try await wait { chat.canSend }
        let routing = Task {
            for await request in channel.requests {
                if let card = ApprovalPrompt(request) { chat.receive(card) }
                if let card = ClarifyPrompt(request) { chat.receive(card) }
            }
        }
        defer { routing.cancel() }
        var events = channel.events.makeAsyncIterator()
        let original = chat.state.items
        for kind in ["approval", "clarify"] {
            try await ask(kind, kind)
            try event(kind + ".settled", ["prompt_id": .string(kind)])
            let cancel = await events.next()
            precondition(cancel?.type == "request.cancel")
            let answer = kind == "approval" ? chat.answer(chat.approvals[0], with: .session)
                : chat.answer(chat.questions[0], with: [kind: ["local"]])
            let outcome = await answer?.value
            precondition(outcome == .settled && chat.state.items == original && chat.allowedInChat.isEmpty)
            chat.apply(cancel!)
        }
        // The next frame must be the retryable prompt, with no stray JSON-RPC writes.
        try await ask("clarify", "q1")
        let question = chat.questions[0]
        let refused = chat.answer(question, with: ["q1": ["red"]])!
        try reply(try await next("clarify.respond"), rejecting: true)
        guard case .failed = await refused.value else { fatalError("Expected rejection") }
        precondition(chat.questions == [question] && chat.state.items == original)
        let first = chat.answer(question, with: ["q1": ["blue"]])!
        let firstFrame = try await next("clarify.respond")
        precondition(firstFrame["params"]?["prompt_id"] == "q1" && firstFrame["params"]?["answer"] == "blue")
        apply("message.delta", ["text": "Got it"])
        apply("message.complete", ["status": "complete"])
        precondition(chat.state.items.map(\.content) == [.user("Start"), .assistant("Got it")])
        try reply(firstFrame)
        let firstOutcome = await first.value
        precondition(firstOutcome == .done && chat.state.items.map(\.content) == [
            .user("Start"), .user("blue"), .assistant("Got it")])

        // Two receipts race the next turn and arrive in reverse order.
        chat.state.sendLocally("Continue")
        try await ask("clarify", "q2")
        let second = chat.answer(chat.questions[0], with: ["q2": ["green"]])!
        let secondFrame = try await next("clarify.respond")
        try await ask("approval", "a2")
        let approval = chat.answer(chat.approvals[0], with: .deny)!
        let approvalFrame = try await next("approval.respond")
        apply("message.complete", ["text": "Understood"])
        chat.state.sendLocally("Next")
        apply("message.delta", ["text": "Stream"])
        try reply(approvalFrame)
        _ = await approval.value
        try reply(secondFrame)
        _ = await second.value
        precondition(chat.state.isRunning && chat.state.draft == "Stream")
        apply("message.delta", ["text": "ing"])
        apply("message.complete")
        precondition(chat.state.items.suffix(6).map(\.content) == [
            .user("Continue"), .user("green"), .approvals([AnsweredApproval(command: "pwd", choice: .deny)]),
            .assistant("Understood"), .user("Next"), .assistant("Streaming")])

        // A true native request still gets a direct response on the canonical socket.
        try deliver(["jsonrpc": "2.0", "method": "approval", "id": "native",
                     "params": ["session_id": "fixture", "command": "pwd"]])
        try await wait { chat.approvals.first?.id == "native" }
        let native = await chat.answer(chat.approvals[0], with: .deny)?.value
        let response = try await next(nil)
        precondition(native == .done && response["id"] == "native" && response["result"]?["choice"] == "deny")

        // A refusal after a settlement must not recreate an already withdrawn card.
        try await ask("approval", "withdrawn")
        let withdrawn = chat.answer(chat.approvals[0], with: .session)!
        let frame = try await next("approval.respond")
        try event("approval.settled", ["prompt_id": "withdrawn"])
        let cancel = await events.next()
        chat.apply(cancel!)
        try reply(frame, rejecting: true)
        let outcome = await withdrawn.value
        precondition(outcome == .settled && chat.approvals.isEmpty && chat.allowedInChat.isEmpty)

        // The same session can have its history replaced while the receipt is on the wire.
        try await ask("clarify", "old")
        let old = chat.answer(chat.questions[0], with: ["old": ["earlier"]])!
        let pending = try await next("clarify.respond")
        chat.replaceTranscript(with: [HistoryMessage(role: "user", text: "Reloaded")])
        try reply(pending)
        _ = await old.value
        precondition(chat.state.items.map(\.content) == [.user("Reloaded")])
        print("Passed: settled cards, manual answer retry, late receipts, uninterrupted streaming and native RPC")
    }
}
