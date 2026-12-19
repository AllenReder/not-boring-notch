import AppKit
@testable import HermesKit

/// A canonical gateway that can refuse a prompt *after* accepting its image.
/// No real gateway, credentials, persistent defaults or microphone are used.
@main @MainActor
struct HermesSubmissionTests {
    private static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(ready(), "Timed out waiting for gateway state")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let socket = FakeSocket()
        defer { socket.close() }
        let channel = JSONRPCChannel(socket: socket, heartbeatInterval: .noProbe, probeAfter: .noProbe)
        let suite = "NotchSubmissionTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await HermesMediaIsolationTests.run(in: directory)
        let model = AppModel(
            tokenStore: MemoryTokenStore(), http: ScriptedHTTP { _ in (404, "{}") },
            defaults: defaults, cache: OfflineCache(directory: directory), makeSocket: { _ in socket })
        await channel.start()
        socket.deliver(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
        model.link = .online(try await channel.waitUntilReady().dialect)
        model.channel = channel
        model.session = .signedIn(testGateway)
        model.contacts = [Contact(id: "scout", name: "Scout", chatID: "fixture")]
        let store = HermesChatStore(model: model)
        store.setVisible(true)
        let chat = store.thread!
        var seen = 0
        func next(_ method: String) async throws -> JSONValue {
            try await wait { socket.sent.count > seen }
            let frame = socket.sent[seen]
            seen += 1
            precondition(frame["method"]?.stringValue == method, "Expected \(method), got \(socket.sentMethods)")
            return frame["params"]!
        }
        func reply(_ result: JSONValue? = nil) throws {
            let refusal: JSONValue = ["code": -32000, "message": "queue_full", "data": ["reason": "queue_full"]]
            let response: JSONValue = ["jsonrpc": "2.0", "id": socket.sent[seen - 1]["id"]!,
                                       result == nil ? "error" : "result": result ?? refusal]
            socket.deliver(String(decoding: try JSONEncoder().encode(response), as: UTF8.self))
        }
        func resume(history: [JSONValue] = []) async throws {
            _ = try await next("session.resume")
            try reply(["session_id": "fixture", "running": false, "pending": [],
                       "subscription_id": "sub", "execution_generation": 1, "revision": 1,
                       "display_messages": .array(history)])
            try await wait { chat.canSend }
        }
        try await resume()

        let draft = HermesVoiceDraft.forChat(chat)
        let empty = ScriptedHTTP { _ in (200, #"{"transcript":"  "}"#) }
        model.auth = HermesMediaIsolationTests.auth(empty)
        draft.addVoiceNote(data: Data("fixture".utf8), duration: 1)
        let initialSends = chat.sends
        await draft.send(chat: chat, store: store)?.value
        precondition(draft.transcriptionFailed && draft.voiceNote != nil && chat.sends == initialSends)
        precondition(empty.requests.count == 1 && socket.sent.count == seen)
        draft.remove(draft.voiceNote!)
        model.auth = nil

        // Use real canonical requests. A settled response must not be presented
        // as this client's choice or answer.
        let requests = Task {
            for await request in channel.requests {
                if let approval = ApprovalPrompt(request) { chat.receive(approval) }
                if let question = ClarifyPrompt(request) { chat.receive(question) }
            }
        }
        defer { requests.cancel() }
        func ask(_ kind: String, _ id: String) throws {
            let payload: JSONValue = ["kind": .string(kind), "prompt_id": .string(id), "execution_generation": 1,
                                      "command": "pwd", "question": "Continue?", "choices": ["once", "deny", "session"]]
            let event: JSONValue = ["type": .string(kind + ".request"), "session_id": "fixture", "payload": payload]
            let frame: JSONValue = ["jsonrpc": "2.0", "method": "event", "params": event]
            socket.deliver(String(decoding: try JSONEncoder().encode(frame), as: UTF8.self))
        }
        let original = chat.state.items
        try ask("approval", "a1")
        try await wait { chat.approvals.count == 1 }
        store.answer(chat) { chat.answer(chat.approvals[0], with: .session) }
        _ = try await next("approval.respond")
        precondition(chat.approvals.isEmpty && chat.state.items == original)
        try reply(["status": "already_resolved"])
        try await wait { store.answerProblems["scout"] != nil }
        precondition(chat.state.items == original && chat.allowedInChat.isEmpty)
        store.dismissProblem(in: chat)
        try ask("clarify", "q1")
        try await wait { chat.questions.count == 1 }
        store.answer(chat) { chat.answer(chat.questions[0], with: ["q1": ["yes"]]) }
        _ = try await next("clarify.respond")
        try reply(["status": "already_resolved"])
        try await wait { store.answerProblems["scout"] != nil }
        precondition(chat.state.items == original)
        store.dismissProblem(in: chat)
        try ask("approval", "a2")
        try await wait { chat.approvals.count == 1 }
        store.answer(chat) { chat.answer(chat.approvals[0], with: .deny) }
        _ = try await next("approval.respond")
        try reply(["status": "ok"])
        try await wait { chat.state.items.count == original.count + 1 }
        guard case .approvals(let answered) = chat.state.items.last?.content,
              answered.first?.choice == .deny else { fatalError("Lost confirmed decision") }
        print("Passed: empty transcription, settled approval and question, confirmed decision")
        let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 4, bitsPerPixel: 32)!
        pixel.bitmapData!.initialize(repeating: 255, count: 4)
        await draft.appendImage(data: pixel.representation(using: .png, properties: [:])!, name: "photo.png")
        let photo = draft.attachments[0]
        model.drafts["scout"] = "image caption"
        let upload = draft.send(chat: chat, store: store)!
        _ = try await next("image.attach_bytes")
        try reply(["attached": true, "path": "/fixture/photo.png", "mime": "image/png"])
        let image = try await next("prompt.submit")
        precondition(image["attachments"] == [["path": "/fixture/photo.png", "mime": "image/png"]])
        try reply()
        await upload.value
        precondition(draft.problem != nil && draft.attachments == [photo] && draft.thumbnails[photo.id] != nil)
        precondition(model.drafts["scout"] == "image caption" && !chat.state.isRunning && chat.lastSent == nil)

        draft.remove(photo)
        model.drafts["scout"] = "just text"
        store.send(chat)
        let submission = try await next("prompt.submit")
        precondition(submission["attachments"] == nil && submission["text"] == "just text")
        let id = submission["submission_id"]!.stringValue!
        model.drafts["scout"] = "typed while waiting"
        try reply()
        try await wait { chat.outbox.first?.outbox == .failed }
        precondition(chat.outbox.first?.text == "just text" && chat.outbox.first?.id == id)
        precondition(chat.lastSent == nil && !chat.state.isRunning && model.drafts["scout"] == "typed while waiting")
        chat.detach()
        store.refreshChat()
        try await resume()
        precondition(chat.outbox.count == 1 && chat.canChange(chat.outbox[0]) && chat.canRetry(chat.outbox[0]))
        precondition(model.drafts["scout"] == "typed while waiting")

        chat.retry(chat.outbox[0])
        let retry = try await next("prompt.submit")
        precondition(retry["submission_id"]?.stringValue == id && retry["attachments"] == nil)
        try reply(["status": "started"])
        try await wait { chat.outbox.isEmpty && chat.lastSent?.content == .user("just text") }
        precondition(model.drafts["scout"] == "typed while waiting")

        // A lost receipt reconciles with a *matching* stored submission, without sending again.
        chat.detach()
        let item = QueuedMessage(id: "lost", text: "same text", outbox: .failed)
        let other = QueuedMessage(id: "other", text: item.text, outbox: .failed)
        chat.restoreOutbox([item, other])
        store.refreshChat()
        try await resume(history: [["role": "user", "text": .string(item.text),
                                    "display_metadata": ["submission_id": .string(item.id)]]])
        precondition(chat.outbox.map(\.id) == ["other"])
        precondition(socket.sentMethods.filter { $0 == "prompt.submit" }.count == 3)
        print("Passed: image rollback, text rejection, independent drafts, retry identity and history reconciliation")
    }
}
