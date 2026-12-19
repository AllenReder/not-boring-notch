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
        try await HermesGatewaySwitchTests.run(in: directory.appending(path: "switch"))
        try await HermesAnswerTests.run(in: directory.appending(path: "answers"))
        try await HermesTextRecoveryTests.run(in: directory.appending(path: "text"))
        try await HermesMediaIsolationTests.run(in: directory.appending(path: "media"))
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
        func resume(history: [JSONValue] = [], session: String = "fixture") async throws {
            _ = try await next("session.resume")
            try reply(["session_id": .string(session), "running": false, "pending": [],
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
        store.answer(chat, request: .approval(chat.approvals[0].id)) { chat.answer(chat.approvals[0], with: .session) }
        _ = try await next("approval.respond")
        precondition(chat.approvals.isEmpty && chat.state.items == original)
        try reply(["status": "already_resolved"])
        try await wait { store.firstProblem(in: chat) != nil }
        precondition(chat.state.items == original && chat.allowedInChat.isEmpty)
        store.dismissProblem(store.firstProblem(in: chat)!)
        try ask("clarify", "q1")
        try await wait { chat.questions.count == 1 }
        store.answer(chat, request: .question(chat.questions[0].id)) { chat.answer(chat.questions[0], with: ["q1": ["yes"]]) }
        _ = try await next("clarify.respond")
        try reply(["status": "already_resolved"])
        try await wait { store.firstProblem(in: chat) != nil }
        precondition(chat.state.items == original)
        // Leave the first problem visible while a different response succeeds.
        let unresolved = store.firstProblem(in: chat)!
        try ask("approval", "a2")
        try await wait { chat.approvals.count == 1 }
        store.answer(chat, request: .approval(chat.approvals[0].id)) { chat.answer(chat.approvals[0], with: .deny) }
        _ = try await next("approval.respond")
        try reply(["status": "ok"])
        try await wait { chat.state.items.count == original.count + 1 }
        guard case .approvals(let answered) = chat.state.items.last?.content,
              answered.first?.choice == .deny else { fatalError("Lost confirmed decision") }
        precondition(store.firstProblem(in: chat)?.id == unresolved.id)
        store.dismissProblem(unresolved)

        // Concurrent decisions settle in reverse order. Dismiss only the visible problem.
        try ask("approval", "a3")
        try ask("clarify", "q3")
        try await wait { chat.approvals.count == 1 && chat.questions.count == 1 }
        store.answer(chat, request: .approval("a3")) { chat.answer(chat.approvals[0], with: .deny) }
        _ = try await next("approval.respond")
        let approvalID = socket.sent[seen - 1]["id"]!
        store.answer(chat, request: .question("q3")) { chat.answer(chat.questions[0], with: ["q3": ["yes"]]) }
        _ = try await next("clarify.respond")
        try reply(["status": "already_resolved"])
        try await wait { store.firstProblem(in: chat)?.request == .question("q3") }
        let settled: JSONValue = ["jsonrpc": "2.0", "id": approvalID, "result": ["status": "already_resolved"]]
        socket.deliver(String(decoding: try JSONEncoder().encode(settled), as: UTF8.self))
        store.dismissProblem(store.firstProblem(in: chat)!)
        try await wait { store.firstProblem(in: chat)?.request == .approval("a3") }

        // Even the same canonical session can be attached again during a response.
        for session in ["fixture", "replacement"] {
            try ask("approval", "retired")
            try await wait { chat.approvals.count == 1 }
            store.answer(chat, request: .approval("retired")) { chat.answer(chat.approvals[0], with: .deny) }
            _ = try await next("approval.respond")
            let late: JSONValue = ["jsonrpc": "2.0", "id": socket.sent[seen - 1]["id"]!,
                                   "result": ["status": "already_resolved"]]
            chat.detach()
            store.refreshChat()
            try await resume(session: session)
            socket.deliver(String(decoding: try JSONEncoder().encode(late), as: UTF8.self))
            try await Task.sleep(for: .milliseconds(80))
            precondition(store.firstProblem(in: chat) == nil)
        }
        chat.detach()
        store.refreshChat()
        try await resume()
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
        let photoID = image["submission_id"]!.stringValue!
        model.drafts["scout"] = "unrelated"
        try reply()
        await upload.value
        guard let failed = chat.outbox.first else { fatalError("Lost refused photo") }
        precondition(failed.text == "image caption" && failed.files.first?.path == "/fixture/photo.png")
        precondition(failed.id == photoID && draft.attachments.isEmpty && !chat.state.isRunning && chat.lastSent == nil)
        draft.edit(failed, in: chat, store: store)
        precondition(chat.outbox == [failed] && model.drafts["scout"] == "unrelated" && draft.attachments.isEmpty)
        store.retry(failed, in: chat)
        let retriedPhoto = try await next("prompt.submit")
        precondition(retriedPhoto["submission_id"] == image["submission_id"])
        precondition(retriedPhoto["text"] == image["text"] && retriedPhoto["attachments"] == image["attachments"])
        try reply()
        try await wait { chat.outbox.first?.outbox == .failed }
        model.drafts["scout"] = ""
        draft.edit(chat.outbox[0], in: chat, store: store)
        precondition(draft.attachments == [photo] && draft.thumbnails[photo.id] != nil && chat.outbox.isEmpty)
        precondition(model.drafts["scout"] == "image caption")
        draft.remove(photo)

        // An upload refused before there is even a submission ID must keep both drafts.
        await draft.appendImage(data: photo.data, name: photo.name)
        let interrupted = draft.send(chat: chat, store: store)!
        _ = try await next("image.attach_bytes")
        model.drafts["scout"] = "new text"
        try reply()
        await interrupted.value
        precondition(draft.unuploaded?.caption == "image caption" && draft.attachments.isEmpty)
        draft.restoreUnuploaded(in: chat, store: store)
        precondition(model.drafts["scout"] == "new text" && draft.attachments.isEmpty)
        model.drafts["scout"] = ""
        draft.restoreUnuploaded(in: chat, store: store)
        precondition(draft.attachments.count == 1 && model.drafts["scout"] == "image caption")
        draft.remove(draft.attachments[0])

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

        let refused = chat.outbox[0]
        chat.apply(GatewayEvent(type: "session.info", sessionID: "fixture", seq: nil, payload: [
            "pending": [["status": "unknown", "admission_id": "lost", "text": "earlier"]]]))
        precondition(chat.lostTurns.count == 1 && !store.canRetry(refused, in: chat))
        store.retry(refused, in: chat)
        precondition(chat.outbox == [refused] && socket.sent.count == seen)
        chat.apply(GatewayEvent(type: "session.info", sessionID: "fixture", seq: nil, payload: ["pending": []]))
        precondition(store.canRetry(refused, in: chat))
        store.retry(refused, in: chat)
        let retry = try await next("prompt.submit")
        precondition(retry["submission_id"]?.stringValue == id && retry["attachments"] == nil)
        precondition(!store.canSend(chat) && !store.canRetry(refused, in: chat))
        store.send(chat)
        precondition(chat.outbox.count == 1 && model.drafts["scout"] == "typed while waiting")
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
        precondition(socket.sentMethods.filter { $0 == "prompt.submit" }.count == 4)
        chat.deleteUnsent(chat.outbox[0])

        // Drop the connection between uploading and hearing the receipt. Reattaching to
        // matching history clears the recovery entry without uploading or submitting twice.
        model.drafts["scout"] = "seen by the gateway"
        await draft.appendImage(data: photo.data, name: photo.name)
        let interruptedReply = draft.send(chat: chat, store: store)!
        _ = try await next("image.attach_bytes")
        try reply(["attached": true, "path": "/fixture/seen.png", "mime": "image/png"])
        let alreadySent = try await next("prompt.submit")
        precondition(model.drafts["scout"].isEmpty && draft.attachments.isEmpty)
        chat.detach()
        try reply()
        await interruptedReply.value
        precondition(chat.outbox.first?.id == alreadySent["submission_id"]?.stringValue)
        store.refreshChat()
        try await resume(history: [["role": "user", "text": "seen by the gateway",
                                    "display_metadata": ["submission_id": alreadySent["submission_id"]!]]])
        precondition(chat.outbox.isEmpty && draft.attachments.isEmpty && socket.sent.count == seen)

        chat.apply(GatewayEvent(type: "session.info", sessionID: "fixture", seq: nil, payload: [
            "running": true, "queue_held": true, "pending": [
                ["input_id": "earlier", "admission_id": "adm-earlier", "text": "held", "status": "queued", "controls": ["replace"]]
            ]]))
        precondition(chat.queueHeldByStop)
        model.drafts["scout"] = "held caption"
        await draft.appendImage(data: photo.data, name: photo.name)
        let held = draft.send(chat: chat, store: store)!
        _ = try await next("image.attach_bytes")
        try reply(["attached": true, "path": "/fixture/held.png", "mime": "image/png"])
        let heldRequest = try await next("prompt.submit")
        try reply()
        await held.value
        precondition(chat.outbox.first?.outbox == .failed && chat.outbox.first?.text == "held caption")
        precondition(chat.outbox.first?.id == heldRequest["submission_id"]?.stringValue)
        precondition(chat.outbox.first?.files.first?.path == "/fixture/held.png")
        chat.deleteUnsent(chat.outbox[0])

        // Filling in a previously unknown roster chatID must not cancel a send.
        let delayed = ScriptedHTTP { _ in
            try await Task.sleep(for: .milliseconds(200))
            return (200, #"{"transcript":"recording"}"#)
        }
        model.auth = HermesMediaIsolationTests.auth(delayed)
        model.contacts = [Contact(id: "scout", name: "Scout")]
        draft.addVoiceNote(data: Data("a".utf8), duration: 1)
        let voice = draft.send(chat: chat, store: store)!
        try await wait { delayed.requests.count == 1 }
        model.contacts = [Contact(id: "scout", name: "Scout", chatID: "fixture")]
        let file = try await next("file.attach")
        precondition(file["session_id"] == "fixture")
        try reply(["ref_text": "@file:`attachments/Voice note.m4a`"])
        _ = try await next("prompt.submit")
        try reply(["status": "started"])
        await voice.value
        precondition(draft.attachments.isEmpty && chat.outbox.isEmpty)
        chat.detach()
        store.refreshChat()
        try await resume()

        // An actual new session on the same thread must not receive the old note,
        // even when the profile list hasn't caught up yet.
        draft.addVoiceNote(data: Data("b".utf8), duration: 1)
        let stale = draft.send(chat: chat, store: store)!
        try await wait { delayed.requests.count == 2 }
        chat.detach()
        store.refreshChat()
        try await resume(session: "different")
        await stale.value
        precondition(draft.voiceNote != nil && draft.problem != nil && socket.sent.count == seen)

        // The connection may change after an upload started but before admission.
        // No prompt or second file may be submitted on the replacement session.
        draft.remove(draft.voiceNote!)
        model.drafts["scout"] = "transferring"
        await draft.appendImage(data: photo.data, name: photo.name)
        await draft.appendImage(data: photo.data, name: "second.png")
        let transferring = draft.send(chat: chat, store: store)!
        let originalUpload = try await next("image.attach_bytes")
        precondition(originalUpload["session_id"] == "different")
        let oldRequest = socket.sent[seen - 1]["id"]!
        chat.detach()
        store.refreshChat()
        try await resume(session: "replacement")
        let lateFile: JSONValue = ["jsonrpc": "2.0", "id": oldRequest,
            "result": ["attached": true, "path": "/fixture/late.png", "mime": "image/png"]]
        socket.deliver(String(decoding: try JSONEncoder().encode(lateFile), as: UTF8.self))
        await transferring.value
        precondition(socket.sent.count == seen && draft.attachments.count == 2 && draft.problem != nil)
        model.moveAgent(from: "scout", to: "guide")
        let moved = HermesVoiceDraft.forChat(model.threads["guide"]!)
        precondition(moved === draft && moved.attachments.count == 2 && moved.thumbnails.count == 2)
        precondition(model.drafts["guide"] == "transferring")
        model.listNewBot(Contact(id: "scout", name: "Replacement"))
        let fresh = model.thread(for: Contact(id: "scout", name: "Replacement"))
        precondition(HermesVoiceDraft.forChat(fresh).attachments.isEmpty)
        _ = try await next("session.detach")
        try reply([:])
        print("Passed: attachment handoff, separate drafts, receipt reconciliation, held upload and session binding")
        print("Passed: image rollback, text rejection, independent drafts, retry identity and history reconciliation")
    }
}
