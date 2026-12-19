import Foundation
import Synchronization
@testable import HermesKit

/// Deliberately finish downloads from the first login after the next login has
/// requested the very same paths. This transport ignores cancellation.
@MainActor
enum HermesMediaIsolationTests {
    @MainActor private final class Login { var session: AuthSession? }

    static func auth(_ http: ScriptedHTTP, gateway: GatewayAddress = testGateway) -> AuthSession {
        AuthSession(gateway: gateway, tokens: TokenSet(
            accessToken: "test", refreshToken: "test", expiresAt: .now.addingTimeInterval(3600),
            provider: "nous", userID: "fixture"), store: MemoryTokenStore(), http: http)
    }

    static func run(in directory: URL) async throws {
        let pending = Mutex<[CheckedContinuation<Void, Never>]>([])
        let old = ScriptedHTTP { request in
            await withCheckedContinuation { continuation in
                pending.withLock { $0.append(continuation) }
            }
            return request.url?.path == "/api/fs/download" ? (200, "old") :
                (200, #"{"dataUrl":"data:image/png;base64,b2xk"}"#)
        }
        let new = ScriptedHTTP { request in
            request.url?.path == "/api/fs/download" ? (200, "new") :
                (200, #"{"dataUrl":"data:image/png;base64,bmV3"}"#)
        }
        let login = Login()
        login.session = auth(old)
        let media = MediaStore(auth: { login.session }, temporaryDirectory: directory)
        let image = Task { try await media.file(at: "/avatar.png", profile: "ops") }
        let voice = Task { try await media.localFile(at: "/voice.m4a", profile: "ops") }
        for _ in 0..<300 where pending.withLock({ $0.count }) < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(pending.withLock { $0.count } == 2)
        media.clear()
        login.session = auth(new, gateway: try GatewayAddress(parsing: "https://second.example.com"))
        let nextImage = Task { try await media.file(at: "/avatar.png", profile: "ops") }
        let nextVoice = Task { try await media.localFile(at: "/voice.m4a", profile: "ops") }
        for _ in 0..<300 where new.requests.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let count = new.requests.count
        pending.withLock { $0 }.forEach { $0.resume() }
        precondition(count == 2, "A new login must not join the old login's requests")
        if case .success = await image.result { fatalError("Stale image returned") }
        if case .success = await voice.result { fatalError("Stale voice file returned") }
        let first = try await nextImage.value
        let audio = try await Data(contentsOf: nextVoice.value)
        let cachedImage = try await media.file(at: "/avatar.png", profile: "ops")
        let cachedAudio = try await Data(contentsOf: media.localFile(at: "/voice.m4a", profile: "ops"))
        let expected = Data("new".utf8)
        precondition([first, audio, cachedImage, cachedAudio].allSatisfy { $0 == expected })
        precondition(new.requests.count == 2)
        media.clear()
        print("Passed: delayed image and voice responses isolated across gateway changes")
        try await sameGateway(in: directory)
    }

    /// The live RPC session can change while the stored chat stays the same.
    /// Conversely the roster can still advertise A when the transcript belongs to B.
    private static func sameGateway(in directory: URL) async throws {
        let pending = Mutex<[CheckedContinuation<Void, Never>]>([])
        let http = ScriptedHTTP { request in
            let query = request.url!.query!
            let old = query.contains("session_id=A")
            if old && query.contains("delayed") {
                await withCheckedContinuation { continuation in
                    pending.withLock { $0.append(continuation) }
                }
            }
            if request.url?.path == "/api/fs/download" { return (200, old ? "A" : "B") }
            return (200, old ? #"{"dataUrl":"data:image/png;base64,QQ=="}"# : #"{"dataUrl":"data:image/png;base64,Qg=="}"#)
        }
        let suite = "NotchMediaTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(tokenStore: MemoryTokenStore(), http: http, defaults: defaults,
                             cache: OfflineCache(directory: directory), draftsDirectory: directory)
        model.auth = auth(http)
        model.contacts = [Contact(id: "ops", name: "Ops", chatID: "A")]
        let media = model.media
        defer { media.clear() }
        let socket = FakeSocket()
        defer { socket.close() }
        let channel = JSONRPCChannel(socket: socket, heartbeatInterval: .noProbe, probeAfter: .noProbe)
        await channel.start()
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<300 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
            precondition(ready(), "Timed out waiting for media test")
        }
        func attach(_ chat: ChatThread, stored: String) async throws {
            let index = socket.sent.count
            chat.detach()
            chat.open(knownID: "A", dialect: .legacy)
            try await wait { socket.sent.count > index }
            let frame = socket.sent[index]
            precondition(frame["method"] == "session.resume")
            let result: JSONValue = ["session_id": .string("live-\(index)"), "stored_session_id": .string(stored),
                                     "messages": [], "running": false]
            let reply: JSONValue = ["jsonrpc": "2.0", "id": frame["id"]!, "result": result]
            socket.deliver(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
            try await wait { chat.isAttached }
            precondition(chat.storedSessionID == stored)
        }
        let image = "attachments/photo.png"
        let voice = "attachments/note.m4a"
        func read(_ stored: String) async throws {
            let photo = try await media.file(at: image, profile: "ops")
            let note = try await media.localFile(at: voice, profile: "ops", sessionID: stored)
            let audio = try Data(contentsOf: note)
            precondition(photo == Data(stored.utf8) && audio == photo)
        }

        let chat = ChatThread(contactID: "ops", channel: { channel })
        model.threads["ops"] = chat
        try await attach(chat, stored: "A")
        chat.sentImages[image] = Data("original".utf8)
        try await read("A")
        try await attach(chat, stored: "A")
        try await read("A")
        precondition(chat.sentImages[image] != nil && http.requests.count == 2)

        let lateImage = Task { try await media.file(at: "delayed.png", profile: "ops") }
        let lateVoice = Task { try await media.localFile(at: "delayed.m4a", profile: "ops") }
        try await wait { pending.withLock { $0.count } == 2 }
        try await attach(chat, stored: "B")
        precondition(chat.sentImages.isEmpty && model.contacts.first?.chatID == "A")
        let newImage = Task { try await media.file(at: "delayed.png", profile: "ops") }
        let newVoice = Task { try await media.localFile(at: "delayed.m4a", profile: "ops") }
        try await wait { http.requests.count == 6 }
        pending.withLock { $0 }.forEach { $0.resume() }
        if case .success = await lateImage.result { fatalError("Previous session's image returned") }
        if case .success = await lateVoice.result { fatalError("Previous session's audio returned") }
        let photo = try await newImage.value
        let audio = try await Data(contentsOf: newVoice.value)
        precondition(photo == Data("B".utf8) && photo == audio)
        try await read("B")
        try await read("B")
        precondition(http.requests.count == 8)

        do {
            _ = try await media.file(at: image, profile: "ops", sessionID: "A")
            fatalError("UI from session A cannot start a new request for B")
        } catch is CancellationError {}

        // Another Bot now owns the old profile. Until it attaches, neither the old
        // request's explicit session nor the roster is a valid source for its files.
        let replacement = ChatThread(contactID: "ops", channel: { channel })
        model.threads["ops"] = replacement
        do {
            _ = try await media.localFile(at: voice, profile: "ops", sessionID: "B")
            fatalError("Retired Bot's media must be unavailable")
        } catch GatewayError.disconnected {}
        do {
            _ = try await media.file(at: "/absolute/photo.png", profile: "ops")
            fatalError("An unresolved profile must not reuse media")
        } catch GatewayError.disconnected {}
        precondition(http.requests.count == 8)
        print("Passed: media uses the attached Bot Chat through reconnect, stale roster and profile reuse")
    }
}
