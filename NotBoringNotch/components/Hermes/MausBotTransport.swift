import Foundation
import Security

/// The native companion wire protocol, not the restricted /hooks Bot API.
struct MausBot: Decodable, Identifiable, Equatable {
    struct Thread: Decodable, Equatable {
        let threadId: String
        let busy: Bool?
        let activity: String?
        let unread: Bool?
    }
    let id: String
    let name: String
    let threadId: String
    private(set) var mainThreadId: String?
    let avatarUrl: String?
    let avatarCrop: String?
    let avatarZoom: Double?
    let avatarFocusX: Double?
    let avatarFocusY: Double?
    let color: String?
    let mascotBody: String?
    let mascotBodyColor: String?
    let mascotFaceColor: String?
    let mascotMaterial: String?
    let mascotExpression: String?
    let replyStyle: String?
    var conversational: Bool { replyStyle == "conversational" }
    private(set) var tasks: [Thread]?
    let busy: Bool?
    let activity: String?
    let unread: Bool?
    var mainUnread: Bool {
        if let state = tasks?.first(where: { $0.threadId == main }), let unread = state.unread { return unread }
        return main == threadId && unread == true
    }
    func mergingTasks(from previous: MausBot) -> MausBot {
        let incoming = tasks ?? []
        let ids = Set(incoming.map(\.threadId))
        var merged = self
        merged.mainThreadId = mainThreadId ?? previous.mainThreadId
        merged.tasks = incoming + (previous.tasks ?? []).filter { !ids.contains($0.threadId) }
        return merged
    }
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
        var fromTool: Bool?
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
        let autoApplied: Bool?
        let undone: Bool?
        let held: String?
        let tool: String?
        let fixedOptions: Bool?
        // Older question cards can lack requestType. Distinguish them from
        // durable changes which may also have no provider permission type.
        var isConversationQuestion: Bool {
            if let requestType { return requestType == "question" }
            return tool == nil && autoApplied != true && routineRequest == nil && skillRequest == nil &&
                modelRequest == nil && appSettingRequest == nil && webhookRequest == nil && waitRequest == nil
        }

        var acceptsFreeText: Bool { requestType == "question" && fixedOptions != true }

        struct Skill: Decodable, Equatable {
            let action: String
            let name: String
        }
        struct Model: Decodable, Equatable {
            struct Selection: Decodable, Equatable { let model: String? }
            let selection: Selection
            let targetName: String?
            let botId: String?
            let targetBotId: String?
        }
        struct Setting: Decodable, Equatable { let label: String }
        struct Wait: Decodable, Equatable {
            let label: String
            let settled: String?
        }
        let waitRequest: Wait?
        let skillRequest: Skill?
        let modelRequest: Model?
        let appSettingRequest: Setting?

        // Read only the display fields. The rest of the operation can include
        // a full script and a previous revision, neither needed for the receipt.
        struct Routine: Decodable, Equatable {
            struct Schedule: Decodable, Equatable {
                let type: String?
                let everyMinutes: Int?
            }
            struct Summary: Decodable, Equatable {
                let name: String?
                let schedule: Schedule?
            }
            struct Operation: Decodable, Equatable {
                let action: String?
                let routine: Summary?
                let webhook: Summary?
                let forBot: Summary?
            }
            let operation: Operation?
            let undo: Summary?
        }
        let routineRequest: Routine?
        let webhookRequest: Routine?

        // Approval is a decision, not proof that the operation succeeded.
        private var decision: String? {
            guard requestType != "question", answeredText == nil, held?.isEmpty != false,
                  requestType == "permission" || tool != nil || routineRequest != nil || webhookRequest != nil ||
                    skillRequest != nil || modelRequest != nil || appSettingRequest != nil else { return nil }
            if expired == true { return "expired" }
            if stopped == true { return "stopped" }
            return answered
        }

        func decisionSummary(chinese: Bool) -> String? {
            let status: String
            switch decision {
            case "allow": status = chinese ? "已允许" : "Allowed"
            case "deny": status = chinese ? "已拒绝" : "Denied"
            case "expired": status = chinese ? "已过期" : "Expired"
            case "stopped": status = chinese ? "已停止" : "Stopped"
            default: return nil
            }
            return (undone == true ? (chinese ? "已撤销" : "Undone") : status) + " · " + title
        }

        func receipt(botName: String, chinese: Bool) -> String? {
            guard autoApplied == true, answered == "allow", answeredText == nil, held?.isEmpty != false,
                  expired != true, stopped != true, requestType != "question" else { return nil }
            let suffix = undone == true ? (chinese ? " · 已撤销" : " · Undone") : ""
            func line(_ verb: String, _ subject: String) -> String {
                botName + " " + verb + (chinese ? "：" : ": ") + subject + suffix
            }
            if let wait = waitRequest {
                let verb: String = switch wait.settled {
                case "fired": chinese ? "等到了" : "finished waiting for"
                case "expired": chinese ? "等待超时" : "timed out waiting for"
                case "cancelled": chinese ? "取消了等待" : "cancelled the wait for"
                default: chinese ? "正在等待" : "is waiting for"
                }
                return line(verb, wait.label)
            }
            if let skill = skillRequest {
                let verb: String = switch skill.action {
                case "create": chinese ? "添加了技能" : "added skill"
                case "enable": chinese ? "启用了技能" : "enabled skill"
                case "disable": chinese ? "停用了技能" : "disabled skill"
                case "delete": chinese ? "删除了技能" : "deleted skill"
                default: chinese ? "更新了技能" : "updated skill"
                }
                return line(verb, skill.name)
            }
            if let model = modelRequest, let name = model.selection.model {
                let target = model.targetBotId != model.botId ? model.targetName.map { "@\($0) · " } : nil
                return line(chinese ? "更改了默认模型" : "changed default model", (target ?? "") + name)
            }
            if let setting = appSettingRequest {
                return line(chinese ? "更改了设置" : "changed a setting", setting.label)
            }
            let request = routineRequest ?? webhookRequest
            let operation = request?.operation
            let action = operation?.action
            let verb: String
            switch action {
            case "create": verb = chinese ? "创建了自动化" : "created automation"
            case "update": verb = chinese ? "更改了自动化" : "updated automation"
            case "pause": verb = chinese ? "暂停了自动化" : "paused automation"
            case "resume": verb = chinese ? "恢复了自动化" : "resumed automation"
            case "run_now": verb = chinese ? "运行了自动化" : "ran automation"
            case "delete": verb = chinese ? "删除了自动化" : "deleted automation"
            default: verb = chinese ? "已应用更改" : "applied a change"
            }
            let routine = request?.undo ?? operation?.routine ?? operation?.webhook
            var subject = routine?.name ?? title
            if let target = operation?.forBot?.name { subject += " · @\(target)" }
            if action == "create" || action == "update" || action == "resume",
               let schedule = routine?.schedule, schedule.type == "interval",
               let minutes = schedule.everyMinutes, minutes > 0 {
                subject += chinese ? "，每 \(minutes) 分钟" : (minutes == 1 ? ", every minute" : ", every \(minutes) minutes")
            }
            return line(verb, subject)
        }

        func displayTitle(botName: String?) -> String {
            guard let name = botName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return title }
            switch title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "your bot has a question", "your bot have a question":
                return "\(name) have a question"
            default: return title
            }
        }

        var pending: Bool { requestId != nil && answered == nil && expired != true && dismissed != true && stopped != true }
    }
    struct Digest: Decodable, Equatable {
        struct Tool: Decodable, Equatable, Identifiable {
            let name: String
            let count: Int
            let failed: Int
            let sample: String?
            var id: String { name }
        }
        let tools: [Tool]
        let toolCalls: Int?
        let durationMs: Double?
        let toolsDropped: Int?
    }
    struct Tool: Decodable, Equatable {
        let name: String
        let label: String?
        let ok: Bool?
        let summary: String?
        let input: String?
    }
    let digest: Digest?
    let tool: Tool?
    let turnId: String?
    let turnTerminal: Bool?
    struct Reaction: Decodable, Equatable { let emoji: String; let by: String }
    let reactions: [Reaction]?
    let replyToId: String?
    let id: String
    let role: String
    let kind: String
    let text: String?
    let at: Double?
    let sendId: String?
    let itemId: String?
    var attachments: [Attachment]?
    let card: Card?
    var outgoing: Bool { role == "user" }
    func replySegments(_ visibleText: String, conversational: Bool) -> [String] {
        guard conversational, role == "bot", kind == "text", replyToId == nil else {
            return visibleText.isEmpty ? [] : [visibleText]
        }
        return MausReplyStyle.segments(visibleText)
    }
    var albumFiles: [Attachment]? {
        guard kind == "text", !localEcho, replyToId == nil, card == nil, reactions?.isEmpty != false,
              text?.isEmpty != false || text?.hasPrefix("<attached-image ") == true else { return nil }
        let parsed = MausTranscript(text: text ?? "")
        let files = parsed.files + (attachments ?? [])
        guard parsed.text.isEmpty, !files.isEmpty, files.allSatisfy({ $0.kind == "image" }) else { return nil }
        return files
    }

    var localEcho: Bool { id.hasPrefix("local-send:") }
    var displayID: String { outgoing ? sendId.map { "send:" + $0 } ?? id : id }

    static func provisional(id: String, text: String, replyTo: String?, at: Double) -> Self {
        Self(digest: nil, tool: nil, turnId: nil, turnTerminal: nil, reactions: nil, replyToId: replyTo,
             id: "local-send:" + id, role: "user", kind: "text", text: text, at: at, sendId: id,
             itemId: nil, attachments: nil, card: nil)
    }
    var shown: Bool { kind != "screen" && kind != "compaction" && kind != "subagent" }

    static func pendingCards(_ rows: [MausMessage]) -> [Card] {
        var latest: [String: Card] = [:], order: [String] = []
        for row in rows {
            guard let card = row.card, let id = card.requestId else { continue }
            if latest[id] == nil { order.append(id) }
            latest[id] = card
        }
        return order.compactMap { latest[$0] }.filter(\.pending)
    }

    // Pending actions use the unfiltered store. Only change the presentation
    // copy, so toggling the setting never discards history or attachments.
    var chatMessage: Self? {
        switch kind {
        case "text", "widget": break
        case "options" where card?.isConversationQuestion == true: break
        default: return nil
        }
        if outgoing { return self }
        guard let attachments, attachments.contains(where: { $0.fromTool == true }) else { return self }
        var copy = self
        let kept = attachments.filter { $0.fromTool != true }
        guard !kept.isEmpty || text?.contains(where: { !$0.isWhitespace }) == true || card != nil else { return nil }
        copy.attachments = kept
        return copy
    }

    static func visibleRows(_ rows: [MausMessage]) -> [MausMessage] {
        let digests = Set(rows.filter { $0.kind == "digest" }.compactMap(\.turnId))
        return rows.filter { row in
            guard row.shown else { return false }
            if row.kind == "activity" {
                return row.tool != nil && (row.turnId.map { !digests.contains($0) } ?? true)
            }
            return true
        }
    }
}
/// The renderer receives a grouped transcript rather than raw activity frames.
enum MausChatRow: Identifiable {
    case message(MausMessage)
    case tools([MausMessage])
    var id: String {
        switch self {
        case .message(let row): row.displayID
        case .tools(let rows): "tools:" + (rows.first?.id ?? "")
        }
    }
    static func project(_ messages: [MausMessage], messagesOnly: Bool = false) -> [Self] {
        if messagesOnly {
            return messages.compactMap { $0.chatMessage.map(Self.message) }
        }
        var result: [Self] = [], group: [MausMessage] = []
        func flush() { if !group.isEmpty { result.append(.tools(group)); group = [] } }
        for row in MausMessage.visibleRows(messages) {
            if row.kind == "activity" {
                if let last = group.last, last.turnId != row.turnId, row.turnId != nil { flush() }
                group.append(row)
            } else {
                flush()
                result.append(.message(row))
            }
        }
        flush()
        return result
    }
}
/// Reconcile a page with the local document. Loaded older history is kept when
/// the newest snapshot overlaps it; async SSE changes that land during the
/// request win over the older HTTP copy. A disjoint branch is authoritative.
enum MausHistoryPages {
    static func unique(_ rows: [MausMessage]) -> [MausMessage] {
        var result: [MausMessage] = [], positions: [String: Int] = [:]
        for row in rows {
            if let i = positions[row.id] { result[i] = row }
            else { positions[row.id] = result.count; result.append(row) }
        }
        return result
    }

    static func merge(page: MausPage, before: [MausMessage], current: [MausMessage],
                      previousHasMore: Bool, older: Bool) -> (rows: [MausMessage], hasMore: Bool) {
        if older { return (unique(page.messages + current), page.hasMore == true) }
        let snapshot = Dictionary(uniqueKeysWithValues: unique(before).map { ($0.id, $0) })
        let changed = current.filter { snapshot[$0.id] != $0 }
        let prefix = page.messages.first.flatMap { first in current.firstIndex { $0.id == first.id } }.map { Array(current.prefix($0)) } ?? []
        let base = unique(prefix + page.messages)
        let baseIDs = Set(base.map(\.id))
        // Update a retained row with a later message.patch; do not resurrect an
        // old row removed by an authoritative branch change.
        let concurrent = changed.filter { snapshot[$0.id] == nil || baseIDs.contains($0.id) }
        return (unique(base + concurrent), prefix.isEmpty ? page.hasMore == true : previousHasMore)
    }
}

struct MausPage: Decodable {
    let messages: [MausMessage]
    let hasMore: Bool?
}
struct MausQueuedMessage: Decodable {
    let queueId: String
}
typealias MausQueues = [String: [MausQueuedMessage]]

struct MausRoster: Decodable {
    let botQueuedMessages: MausQueues?
    let bots: [MausBot]
    let cursor: String?
}
struct MausPair: Codable {
    struct Device: Codable { let id: String }
    let token: String
    let device: Device
}
struct MausDraftFile: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let mime: String
    let bytes: Data
    var image: Bool { ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mime) }
    static let maxBytes = 25 * 1024 * 1024
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "&#10;")
            .replacingOccurrences(of: "\r", with: "&#13;")
            .replacingOccurrences(of: "\t", with: "&#9;")
    }
}
struct MausUploadedFile: Decodable {
    let path: String
    let mime: String
    let bytes: Int
    let name: String?
    func tag(for file: MausDraftFile) -> String {
        let kind = file.image ? "image" : "file"
        return "<attached-\(kind) path=\"\(MausDraftFile.escape(path))\" name=\"\(MausDraftFile.escape(name ?? file.name))\" />"
    }
}
struct MausReceipt: Decodable {
    let message: MausMessage?
    let threadId: String?
    let queued: Bool?
    let queueId: String?
}
struct MausEvent: Decodable {
    let queues: MausQueues?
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
    let tasksPartial: Bool?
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

    static func messageBody(threadID: String, text: String, sendID: String, replyToID: String?,
                            restartOnSend: Bool) -> [String: Any] {
        var body: [String: Any] = ["threadId": threadID, "text": text, "sendId": sendID]
        if let replyToID { body["replyToId"] = replyToID }
        // Only the server knows whether the thread is still busy when the message arrives.
        if restartOnSend { body["followUp"] = "restart" }
        return body
    }

    func upload(_ file: MausDraftFile) async throws -> MausUploadedFile {
        var query = [URLQueryItem(name: "uploadId", value: file.id.uuidString)]
        if !file.image { query.append(.init(name: "name", value: file.name)) }
        var req = try request(file.image ? "/api/attachments" : "/api/files", query: query, method: "POST")
        req.setValue(file.mime, forHTTPHeaderField: "Content-Type")
        req.httpBody = file.bytes
        return try JSONDecoder().decode(MausUploadedFile.self, from: await data(req))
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

/// Match the conversational setting of the companion wire protocol. Splitting
/// is presentation only: no synthetic server messages, IDs, or model context.
/// Based on the behavior of OpenMausBot packages/phone-protocol/src/reply-style.ts.
enum MausReplyStyle {
    static func segments(_ text: String) -> [String] {
        let source = text as NSString
        var result: [(text: String, start: Int)] = []
        var lines: [String] = [], start = 0, offset = 0
        var fence = MausMarkdownFence()

        func listOrTable(_ line: String) -> Bool {
            line.range(of: #"^ {0,3}([-*+]\s|[0-9]{1,3}[.)]\s|\|)"#, options: .regularExpression) != nil
        }
        func flush() {
            let block = lines.joined(separator: "\n")
                .replacingOccurrences(of: #"[\s\uFEFF]+$"#, with: "", options: .regularExpression)
            lines.removeAll(keepingCapacity: true)
            guard !block.isEmpty else { return }
            if let previous = result.last, listOrTable(block),
               listOrTable(previous.text.components(separatedBy: "\n").last ?? "") {
                let end = start + (block as NSString).length
                result[result.count - 1].text = source.substring(with: NSRange(location: previous.start, length: end - previous.start))
            } else {
                result.append((block, start))
            }
        }
        for line in source.components(separatedBy: "\n") {
            if fence.contains(line) || !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if lines.isEmpty { start = offset }
                lines.append(line)
            } else {
                flush()
            }
            offset += (line as NSString).length + 1
        }
        flush()
        return result.map(\.text)
    }
}

/// Recognize Markdown fences, including longer fences with shorter delimiters
/// inside. The attachment parser and visual splitter share this same boundary.
private struct MausMarkdownFence {
    private var opening: String?

    mutating func contains(_ line: String) -> Bool {
        let marker = line.range(of: #"^ {0,3}(`{3,}|~{3,})"#, options: .regularExpression)
            .map { String(line[$0]).trimmingCharacters(in: .whitespaces) }
        if let opening {
            if let marker, marker.first == opening.first, marker.count >= opening.count,
               line.trimmingCharacters(in: .whitespacesAndNewlines) == marker {
                self.opening = nil
            }
            return true
        }
        self.opening = marker
        return marker != nil
    }
}

struct MausTranscript {
    let text: String
    let files: [MausMessage.Attachment]
    private static let tag = try! NSRegularExpression(pattern: #"^\s*<attached-(image|file) path="([^"]+)" name="([^"]*)"\s*/>\s*$"#)
    init(text: String) {
        var lines: [String] = [], attachments: [MausMessage.Attachment] = []
        var fence = MausMarkdownFence()
        for line in text.components(separatedBy: "\n") {
            if fence.contains(line) { lines.append(line); continue }
            if let match = Self.tag.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let kindRange = Range(match.range(at: 1), in: line),
               let pathRange = Range(match.range(at: 2), in: line),
               let nameRange = Range(match.range(at: 3), in: line) {
                let path = Self.unescape(String(line[pathRange])), name = Self.unescape(String(line[nameRange]))
                let kind = String(line[kindRange])
                let ext = (path as NSString).pathExtension.lowercased()
                let audio = ["mp3", "wav"].contains(ext)
                attachments.append(.init(kind: audio ? "audio" : kind, path: path, mime: "", name: name, durationMs: nil, text: nil))
            } else { lines.append(line) }
        }
        // Strip surrounding blank lines without losing the leading indentation
        // of an indented Markdown code block.
        self.text = lines.drop(while: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            .joined(separator: "\n").replacingOccurrences(of: #"[\s\uFEFF]+$"#, with: "", options: .regularExpression)
        self.files = attachments
    }
    private static func unescape(_ value: String) -> String {
        value.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "\r")
            .replacingOccurrences(of: "&#9;", with: "\t")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
