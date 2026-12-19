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
    }
}
