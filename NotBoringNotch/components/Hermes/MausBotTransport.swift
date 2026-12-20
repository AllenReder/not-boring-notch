import Foundation
import Security

enum ChatProvider: String, CaseIterable, Identifiable {
    case hermes = "Hermes"
    case mausBot = "OpenMausBot"
    var id: String { rawValue }
}

/// The native companion wire protocol, not the restricted /hooks Bot API.
struct MausBot: Decodable, Identifiable, Equatable {
    struct Thread: Decodable, Equatable {
        let threadId: String
        let busy: Bool?
        let activity: String?
    }
    let id: String
    let name: String
    let threadId: String
    let mainThreadId: String?
    let avatarUrl: String?
    let tasks: [Thread]?
    let busy: Bool?
    let activity: String?
    var main: String? { mainThreadId.flatMap { $0.isEmpty ? nil : $0 } }
    var mainActivity: String? {
        if let state = tasks?.first(where: { $0.threadId == main }) {
            return state.activity ?? (state.busy == true ? "working" : nil)
        }
        return main == threadId ? activity ?? (busy == true ? "working" : nil) : nil
    }
}

struct MausMessage: Decodable, Identifiable, Equatable {
    struct Attachment: Decodable, Equatable {
        let kind: String
        let path: String
        let mime: String
        let name: String?
        let durationMs: Double?
        let text: String?
    }
    struct Card: Decodable, Equatable {
        let title: String
        let subtitle: String
        let options: [String]
        let requestId: String?
        let requestType: String?
        let answered: String?
        let answeredText: String?
        let expired: Bool?
        let dismissed: Bool?
        let stopped: Bool?
        let approvalScope: String?
        var pending: Bool { requestId != nil && answered == nil && expired != true && dismissed != true && stopped != true }
    }
    let id: String
    let role: String
    let kind: String
    let text: String?
    let at: Double?
    let sendId: String?
    let itemId: String?
    let attachments: [Attachment]?
    let card: Card?
    var outgoing: Bool { role == "user" }
    var shown: Bool { kind != "activity" && kind != "screen" && kind != "compaction" }
}
struct MausPage: Decodable {
    let messages: [MausMessage]
    let hasMore: Bool?
}
struct MausRoster: Decodable {
    let bots: [MausBot]
    let cursor: String?
}
struct MausPair: Codable {
    struct Device: Codable { let id: String }
    let token: String
    let device: Device
}
struct MausReceipt: Decodable {
    let message: MausMessage?
    let threadId: String?
    let queued: Bool?
}
struct MausEvent: Decodable {
    struct Runtime: Decodable {
        let type: String
        let threadId: String
        let turnId: String?
        let itemId: String?
        let streamKind: String?
        let delta: String?
    }
    let kind: String
    let cursor: String?
    let resumed: Bool?
    let threadId: String?
    let message: MausMessage?
    let bot: MausBot?
    let botId: String?
    let event: Runtime?
}

enum MausError: LocalizedError {
    case invalidAddress, invalidRoute, invalidResponse, http(Int), keychain(OSStatus)
    var errorDescription: String? {
        switch self {
        case .invalidAddress: "Use the server’s HTTPS address or a local http://127.0.0.1 address."
        case .invalidRoute: "Invalid server route."
        case .invalidResponse: "Unexpected response from OpenMausBot."
        case .http(let status): "OpenMausBot returned HTTP \(status)."
        case .keychain(let status): "Keychain error (\(status))."
        }
    }
}

struct MausEndpoint: Equatable {
    let base: URL
    init(_ address: String) throws {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
        else { throw MausError.invalidAddress }
        parts.path = ""
        guard let url = parts.url else { throw MausError.invalidAddress }
        base = url
    }
    var key: String { base.absoluteString }
    func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard path.hasPrefix("/api/"), !path.contains(".."), !path.contains("?"), !path.contains("#"),
              !path.contains("\\"), var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { throw MausError.invalidRoute }
        parts.path = path
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw MausError.invalidRoute }
        return url
    }
    static func identifier(_ id: String) throws -> String {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw MausError.invalidRoute }
        return id
    }
    static func mediaRoute(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard name.range(of: "^[A-Za-z0-9-]+\\.(png|jpg|gif|webp|mp3|wav)$", options: .regularExpression) != nil else { return nil }
        return "/api/attachments/" + name
    }
}

/// Never send a paired device token to a redirect target.
private final class MausNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
final class MausTransport: @unchecked Sendable {
    let endpoint: MausEndpoint
    private let token: String?
    let session: URLSession
    init(endpoint: MausEndpoint, token: String?) {
        self.endpoint = endpoint
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 75
        config.timeoutIntervalForResource = 86400
        session = URLSession(configuration: config, delegate: MausNoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil) throws -> URLRequest {
        var req = URLRequest(url: try endpoint.url(path, query: query))
        req.httpMethod = method
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }
    func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw MausError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw MausError.http(http.statusCode) }
    }
    func data(_ req: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: req)
        try check(response)
        return data
    }
    func json<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = [], method: String = "GET",
                            body: [String: Any]? = nil) async throws -> T {
        let bytes = try await data(request(path, query: query, method: method, body: body))
        return try JSONDecoder().decode(type, from: bytes)
    }
    func post(_ path: String, _ body: [String: Any]) async throws {
        _ = try await data(request(path, method: "POST", body: body))
    }
}

enum MausCredentials {
    private static func query(_ endpoint: MausEndpoint) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Not Boring Notch Local OpenMausBot",
         kSecAttrAccount as String: endpoint.key]
    }
    static func load(_ endpoint: MausEndpoint) throws -> MausPair? {
        var q = query(endpoint)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw MausError.keychain(status) }
        return try JSONDecoder().decode(MausPair.self, from: bytes)
    }
    static func save(_ pair: MausPair, endpoint: MausEndpoint) throws {
        let q = query(endpoint)
        let data = try JSONEncoder().encode(pair)
        let values = [kSecValueData as String: data]
        let status = SecItemUpdate(q as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(q.merging(values) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else { throw MausError.keychain(added) }
        } else if status != errSecSuccess { throw MausError.keychain(status) }
    }
    static func remove(_ endpoint: MausEndpoint) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MausError.keychain(status) }
    }
}
