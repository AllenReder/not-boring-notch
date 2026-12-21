import Foundation
import Observation
import AppKit
import UniformTypeIdentifiers

/// One connection for all displays; the selected backend is a preference, not a new chat.
@MainActor @Observable
final class MausBotStore {
    static let shared = MausBotStore()
    static let restartOnSendKey = "mausbot.restartOnSend"
    private(set) var endpoint: MausEndpoint?
    private(set) var paired = false
    private(set) var online = false
    private(set) var connecting = false
    private(set) var pairing = false
    private(set) var bots: [MausBot] = []
    private(set) var selectedID: String?
    private(set) var messages: [MausMessage] = []
    private var outbox = MausOutbox()
    private(set) var historyError: String?
    private var expectingReply: Set<String> = []
    var displayMessages: [MausMessage] {
        guard let thread else { return messages }
        return messages + outbox.echoes(in: thread).map {
            MausMessage.provisional(id: $0.id, text: $0.text, replyTo: $0.replyTo, at: $0.at)
        }
    }
    private(set) var hasMore = false
    private(set) var loading = false
    var sending: Bool { thread.map(outbox.sending) ?? false }
    private(set) var sendRevision = UUID()
    // Only the live bubble samples this buffer. Per-token changes must not
    // invalidate the whole transcript or recompute attachment groups.
    @ObservationIgnored private(set) var liveText = "" {
        didSet {
            if hasLiveText != !liveText.isEmpty { hasLiveText = !liveText.isEmpty }
        }
    }
    private(set) var hasLiveText = false
    private(set) var turnID: String?
    private var connectionError: String?
    private var threadErrors: [String: String] = [:]
    var uncertain: Bool { thread.map(outbox.uncertain) ?? false }
    var error: String? {
        if let connectionError { return connectionError }
        if uncertain { return "Send not confirmed. Check history before trying again." }
        return thread.flatMap { threadErrors[$0] }
    }
    private(set) var draft = ""
    private(set) var files: [MausDraftFile] = []
    private(set) var replyTo: MausMessage?
    private var fileDrafts: [String: [MausDraftFile]] = [:]
    private var replyDrafts: [String: MausMessage] = [:]
    private(set) var mediaIdentity = UUID()
    private(set) var liveItem: String?
    private var sessionID: String?
    @ObservationIgnored private var transport: MausTransport?
    @ObservationIgnored private let attachmentCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()
    @ObservationIgnored private var attachmentLoads: [String: Task<Data, Error>] = [:]
    @ObservationIgnored private let avatarCache = NSCache<NSString, CGImage>()
    @ObservationIgnored private var failedAvatars: Set<String> = []
    @ObservationIgnored private var avatarLoads: [String: Task<CGImage?, Never>] = [:]
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var visit = UUID()
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var focused = false
    private var explicitSelection = false
    @ObservationIgnored private var loadedThread: String?
    @ObservationIgnored private var notified = Set<String>()
    @ObservationIgnored private var lastRead: String?
    @ObservationIgnored private var readingLatest = true

    private(set) var botOrder = HermesBotOrder()
    var orderedBots: [MausBot] {
        let byID = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return botOrder.arranged(bots.map(\.id)).compactMap { byID[$0] }
    }
    var visibleBots: [MausBot] { orderedBots.filter { !botOrder.hidden.contains($0.id) } }

    func setBotOrder(_ order: HermesBotOrder) {
        guard let selectionKey else { return }
        botOrder = order
        UserDefaults.standard.set(try? JSONEncoder().encode(order), forKey: selectionKey + ".order")
        guard selected == nil else { return }
        if let first = preferredBot {
            select(first.id)
        } else {
            saveDraft()
            selectedID = nil
            resetHistory()
            restoreDraft()
        }
    }

    var selected: MausBot? {
        guard let selectedID, !botOrder.hidden.contains(selectedID) else { return nil }
        return bots.first { $0.id == selectedID }
    }
    var thread: String? { selected?.main }
    var busy: Bool { sending || turnID != nil || selected?.mainActivity == "working" ||
        thread.map { expectingReply.contains($0) || outbox.hasQueuedSend($0) } == true }
    var canSend: Bool { online && !sending && draftKey.map(importing.contains) != true && !uncertain && !loading && thread != nil && loadedThread == thread &&
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) }
    var gatewayID: String? { endpoint.map { "mausbot:" + $0.key } }

    func start() {
        guard connection == nil else { return }
        if let saved = UserDefaults.standard.string(forKey: "mausbot.address") {
            do {
                let address = try MausEndpoint(saved)
                if let pair = try MausCredentials.load(address) { activate(pair, address: address) }
            } catch { self.connectionError = error.localizedDescription }
        }
    }

    func connect(address: String, credential: String) async {
        guard !pairing else { return }
        let key = generation
        pairing = true; connectionError = nil
        defer { pairing = false }
        do {
            let target = try MausEndpoint(address)
            let client = MausTransport(endpoint: target, token: nil)
            let pair = try await client.json(MausPair.self, "/api/pair", method: "POST", body: [
                "credential": credential.trimmingCharacters(in: .whitespacesAndNewlines),
                "deviceName": "Not Boring Notch",
                "platform": "darwin",
                "pairRequestId": UUID().uuidString
            ])
            guard generation == key else { return }
            try MausCredentials.save(pair, endpoint: target)
            UserDefaults.standard.set(target.key, forKey: "mausbot.address")
            activate(pair, address: target)
        } catch { if generation == key { self.connectionError = error.localizedDescription } }
    }

    private func activate(_ pair: MausPair, address: MausEndpoint) {
        disconnect()
        endpoint = address; sessionID = pair.device.id; paired = true
        if let selectionKey, let data = UserDefaults.standard.data(forKey: selectionKey + ".order") {
            botOrder = (try? JSONDecoder().decode(HermesBotOrder.self, from: data)) ?? .init()
        }
        transport = MausTransport(endpoint: address, token: pair.token)
        reconnect()
    }

    func signOut() {
        guard let endpoint else { return }
        do { try MausCredentials.remove(endpoint) }
        catch { self.connectionError = error.localizedDescription; return }
        let prefix = "mausbot.draft.\(endpoint.key).\(sessionID ?? "")."
        disconnect()
        NotchChannel.shared.clearHermesAlerts()
        refreshActivity()
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            UserDefaults.standard.removeObject(forKey: key); fileDrafts[key] = nil; replyDrafts[key] = nil
        }
        UserDefaults.standard.removeObject(forKey: "mausbot.address")
    }

    func disconnect() {
        HermesVoiceClip.stopCurrent()
        saveDraft()
        generation = UUID(); visit = UUID(); mediaIdentity = UUID()
        attachmentLoads.values.forEach { $0.cancel() }
        attachmentLoads.removeAll()
        attachmentCache.removeAllObjects()
        avatarLoads.values.forEach { $0.cancel() }; avatarLoads = [:]; avatarCache.removeAllObjects(); failedAvatars.removeAll()
        connection?.cancel(); connection = nil
        transport?.session.invalidateAndCancel()
        transport = nil
        endpoint = nil; sessionID = nil; paired = false; online = false; connecting = false
        botOrder = .init()
        bots = []; selectedID = nil; messages = []; expectingReply = []
        draft = ""; files = []; replyTo = nil; connectionError = nil
        loadedThread = nil; lastRead = nil; loading = false; hasMore = false; liveText = ""; liveItem = nil; turnID = nil
        outbox = MausOutbox(); threadErrors = [:]; historyError = nil; notified = []
        visible = false; focused = false; explicitSelection = false
    }

    func reconnect() {
        guard let transport else { return }
        connection?.cancel()
        generation = UUID()
        let key = generation
        loading = false
        outbox.interrupt()
        online = false
        liveText = ""; liveItem = nil; turnID = nil
        connecting = true
        refreshActivity()
        connection = Task { [weak self] in
            guard let self else { return }
            var delay = 1
            while !Task.isCancelled && self.generation == key {
                do {
                    let roster = try await transport.json(MausRoster.self, "/api/bots", query: [.init(name: "messages", value: "0")])
                    guard self.generation == key, !Task.isCancelled else { return }
                    // A fresh roster supersedes transient events missed while offline.
                    self.expectingReply.removeAll()
                    self.turnID = nil
                    self.applyRoster(roster)
                    // Fetch authoritative history before consuming replay frames. Messages carry stable IDs.
                    if self.thread != nil { await self.reload() }
                    guard self.generation == key else { return }
                    var query = [URLQueryItem(name: "screens", value: "off"), .init(name: "frames", value: "thread")]
                    if let cursor = roster.cursor { query.append(.init(name: "since", value: cursor)) }
                    var req = try transport.request("/api/events", query: query)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await transport.session.bytes(for: req)
                    try transport.check(response)
                    guard self.generation == key else { return }
                    self.failedAvatars.removeAll()
                    self.online = true; self.connecting = false; self.refreshActivity()
                    self.connectionError = nil
                    delay = 1
                    for try await line in bytes.lines {
                        guard !Task.isCancelled, self.generation == key else { return }
                        // MausBot's SSE encoder emits a complete JSON frame on each data line.
                        if line.hasPrefix("data:"),
                           let event = try? JSONDecoder().decode(MausEvent.self, from: Data(line.dropFirst(5).utf8)) {
                            await self.consume(event)
                        }
                    }
                    throw MausError.invalidResponse
                } catch {
                    guard self.generation == key, !Task.isCancelled else { return }
                    self.online = false; self.connecting = false; self.refreshActivity()
                    self.liveText = ""; self.liveItem = nil
                    self.connectionError = error.localizedDescription
                    if case .http(401)? = error as? MausError { return }
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    delay = min(delay * 2, 30)
                    self.connecting = true
                }
            }
        }
    }

    private var preferredBot: MausBot? {
        let preferred = botOrder.defaultID ?? selectionKey.flatMap { UserDefaults.standard.string(forKey: $0) }
        let available = visibleBots
        return available.first { $0.id == preferred && $0.main != nil }
            ?? available.first { $0.main != nil } ?? available.first
    }

    private func applyRoster(_ roster: MausRoster) {
        if let queues = roster.botQueuedMessages { applyQueues(queues, reconnecting: true) }
        applyRoster(roster.bots)
    }

    private func applyQueues(_ queues: MausQueues, reconnecting: Bool = false) {
        outbox.reconcileQueues(queues.mapValues { Set($0.map(\.queueId)) }, reconnecting: reconnecting)
    }

    private func applyRoster(_ values: [MausBot]) {
        let oldThread = thread
        bots = values
        if selected == nil {
            saveDraft()
            selectedID = preferredBot?.id
            restoreDraft()
        }
        if oldThread != thread { resetHistory() }
        refreshActivity()
    }
    private func resetHistory() {
        visit = UUID(); messages = []; hasMore = false; liveText = ""; liveItem = nil; turnID = nil
        loadedThread = nil; lastRead = nil; loading = false; historyError = nil
    }
    func select(_ id: String, prefill: String = "", explicit: Bool = false) {
        guard !botOrder.hidden.contains(id), bots.contains(where: { $0.id == id }) else { return }
        if explicit { explicitSelection = true }
        if selectedID != id {
            saveDraft(); selectedID = id; resetHistory(); restoreDraft()
            if let selectionKey { UserDefaults.standard.set(id, forKey: selectionKey) }
            Task { await reload() }
        }
        if !prefill.isEmpty { editDraft(HermesChatPolicy.appending(prefill, to: draft)) }
    }
    func cycle(_ reverse: Bool) {
        if let id = HermesChatPolicy.cycle(in: visibleBots.map(\.id), from: selectedID, backwards: reverse) {
            select(id)
        }
    }
    private var selectionKey: String? {
        guard let endpoint, let sessionID else { return nil }
        return "mausbot.selection.\(endpoint.key).\(sessionID)"
    }
    private var draftKey: String? {
        guard let endpoint, let sessionID, let selectedID else { return nil }
        return "mausbot.draft.\(endpoint.key).\(sessionID).\(selectedID)"
    }
    func editDraft(_ text: String) { draft = text; saveDraft() }
    private func saveDraft() {
        if let key = draftKey {
            UserDefaults.standard.set(draft, forKey: key)
            fileDrafts[key] = files.isEmpty ? nil : files
            replyDrafts[key] = replyTo
        }
    }
    private func restoreDraft() {
        draft = draftKey.flatMap { UserDefaults.standard.string(forKey: $0) } ?? ""
        files = draftKey.flatMap { fileDrafts[$0] } ?? []
        replyTo = draftKey.flatMap { replyDrafts[$0] }
        guard let draftKey, let thread, outbox[thread] == nil,
              let data = UserDefaults.standard.data(forKey: draftKey + ".unconfirmed"),
              let recovery = try? JSONDecoder().decode(MausPendingSend.self, from: data),
              recovery.thread == thread else { return }
        outbox.restore(recovery, key: draftKey)
    }

    private func confirm(_ id: String, thread: String, queueID: String? = nil) {
        guard let pending = outbox.confirm(id, thread: thread, queueID: queueID) else { return }
        if queueID != nil { expectingReply.remove(thread) }
        let key = pending.key
        guard let ids = pending.send.fileIDs, !ids.isEmpty else { return }
        fileDrafts[key]?.removeAll { ids.contains($0.id) }
        if replyDrafts[key]?.id == pending.send.replyTo { replyDrafts[key] = nil }
        if draftKey == key { restoreDraft() }
    }

    private var importing: Set<String> = []

    func addFiles(_ urls: [URL], expectedThread: String?, identity: UUID) async {
        guard let key = draftKey, expectedThread == thread, identity == mediaIdentity, !sending,
              importing.insert(key).inserted else { return }
        defer { importing.remove(key) }
        for url in urls {
            let file = await Self.readFile(url)
            guard expectedThread == thread, identity == mediaIdentity, !sending else { return }
            guard let file else {
                if let thread { threadErrors[thread] = "Could not attach \(url.lastPathComponent) (maximum 25 MB per draft)." }
                continue
            }
            addFile(file)
        }
    }

    @concurrent private static func readFile(_ url: URL) async -> MausDraftFile? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, size > 0, size <= MausDraftFile.maxBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return MausDraftFile(name: url.lastPathComponent, mime: mime, bytes: data)
    }

    func addFile(_ file: MausDraftFile) {
        guard !sending, !file.bytes.isEmpty, files.count < 10,
              files.reduce(file.bytes.count, { $0 + $1.bytes.count }) <= MausDraftFile.maxBytes else {
            if let thread { threadErrors[thread] = "Attachments are limited to 10 files and 25 MB per draft." }
            return
        }
        files.append(file); saveDraft()
    }
    func removeFile(_ id: UUID) { guard !sending else { return }; files.removeAll { $0.id == id }; saveDraft() }
    func reply(to message: MausMessage?) { guard !sending else { return }; replyTo = message; saveDraft() }
    func react(_ emoji: String, to message: MausMessage, thread expected: String?, identity: UUID) async {
        guard expected == thread, identity == mediaIdentity, let client = transport, let thread else { return }
        do {
            let t = try MausEndpoint.identifier(thread), m = try MausEndpoint.identifier(message.id)
            try await client.post("/api/threads/\(t)/messages/\(m)/reactions", ["emoji": emoji])
        } catch { if mediaIdentity == identity { threadErrors[thread] = error.localizedDescription } }
    }

    private var failedOlder = false
    func retryHistory() async { await reload(older: failedOlder) }

    func reload(older: Bool = false) async {
        guard let transport, let thread, !loading else { return }
        let ticket = visit, key = generation
        let before = messages
        loading = true
        defer { if visit == ticket && generation == key { loading = false } }
        do {
            let id = try MausEndpoint.identifier(thread)
            var query = [URLQueryItem(name: "limit", value: "50")]
            if older {
                guard hasMore, let oldest = messages.first?.id else { return }
                query.append(.init(name: "before", value: oldest))
            }
            let page = try await transport.json(MausPage.self, "/api/threads/\(id)/messages", query: query)
            guard ticket == visit, key == generation, !Task.isCancelled else { return }
            let merged = MausHistoryPages.merge(page: page, before: before, current: messages,
                                                previousHasMore: hasMore, older: older)
            messages = merged.rows
            for row in page.messages { if let id = row.sendId { confirm(id, thread: thread) } }
            hasMore = merged.hasMore
            loadedThread = thread
            historyError = nil
            if !older { markRead() }
        } catch {
            if ticket == visit, key == generation {
                failedOlder = older
                historyError = error.localizedDescription
            }
        }
    }
    private func append(_ row: MausMessage) { messages = MausHistoryPages.unique(messages + [row]) }

    private func consume(_ frame: MausEvent) async {
        switch frame.kind {
        case "hello":
            if frame.resumed == false, let transport {
                if let roster = try? await transport.json(MausRoster.self, "/api/bots", query: [.init(name: "messages", value: "0")]) {
                    guard !Task.isCancelled else { return }
                    expectingReply.removeAll()
                    turnID = nil
                    applyRoster(roster)
                }
                if !Task.isCancelled { await reload() }
            }
        case "bot.queued":
            if let queues = frame.queues { applyQueues(queues) }
        case "bot":
            if let bot = frame.bot {
                let old = thread
                if let index = bots.firstIndex(where: { $0.id == bot.id }) {
                    bots[index] = frame.tasksPartial == true ? bot.mergingTasks(from: bots[index]) : bot
                } else { bots.append(bot) }
                if selectedID == nil { select(bot.id) }
                if old != thread { resetHistory(); await reload() }
                refreshActivity()
            }
        case "bot.deleted":
            applyRoster(bots.filter { $0.id != frame.botId })
            await reload()
        case "thread":
            if frame.threadId == thread { await reload() }
        case "message", "message.patch":
            guard let row = frame.message, let id = frame.threadId else { return }
            let alreadyKnown = id == thread && messages.contains { $0.id == row.id }
            if let sendId = row.sendId { confirm(sendId, thread: id) }
            if row.turnTerminal == true || row.kind == "digest" { expectingReply.remove(id) }
            if id == thread {
                let known = alreadyKnown
                // An old patched card may not be loaded yet; do not insert it at the bottom.
                if frame.kind == "message" || known { append(row) }
                if let item = row.itemId, item == liveItem { liveText = ""; liveItem = nil }
                markRead()
            }
            if let card = row.card, let request = card.requestId {
                if card.pending && frame.kind == "message" && !alreadyKnown { notifyRequest(card, thread: id) }
                else if !card.pending { NotchChannel.shared.clearHermesAlerts(requestID: request) }
            }
            if frame.kind == "message", !alreadyKnown, row.role == "bot", row.kind == "text" { notify(row, thread: id) }
        case "runtime":
            guard let event = frame.event else { return }
            if event.type == "turn.completed" { expectingReply.remove(event.threadId) }
            guard event.threadId == thread else { return }
            switch event.type {
            case "turn.started": turnID = event.turnId
            case "turn.completed": turnID = nil; liveText = ""; liveItem = nil
            case "content.delta":
                guard event.streamKind == "assistant_text", let item = event.itemId else { return }
                // Reasoning and tool output never enter the chat.
                if messages.contains(where: { $0.itemId == item }) { return }
                if liveItem != item { liveText = ""; liveItem = item }
                liveText += event.delta ?? ""
            default: break
            }
        default: break
        }
    }
    /// Reserve a locally-visible text bubble immediately. The server's sendId
    /// replaces that row when HTTP or SSE confirms it, regardless of arrival order.
    @discardableResult func send(id: String = UUID().uuidString) -> Bool {
        guard canSend, let client = transport, let bot = selected, let thread = bot.main else { return false }
        guard let draftKey else { return false }
        let key = generation, attached = files
        let restartOnSend = UserDefaults.standard.bool(forKey: Self.restartOnSendKey)
        let pending = MausPendingSend(id: id, thread: thread, text: draft, replyTo: replyTo?.id,
                                      at: Date().timeIntervalSince1970 * 1000, fileIDs: attached.map(\.id))
        outbox.begin(pending, key: draftKey)
        if attached.isEmpty {
            replyTo = nil
            editDraft("")
        }
        threadErrors[thread] = nil
        sendRevision = UUID()
        Task {
            guard generation == key else { return }
            do {
                let botID = try MausEndpoint.identifier(bot.id)
                var parts = [pending.text.trimmingCharacters(in: .whitespacesAndNewlines)]
                for file in attached {
                    let uploaded = try await client.upload(file)
                    guard generation == key else { return }
                    parts.append(uploaded.tag(for: file))
                }
                let payload = MausTransport.messageBody(
                    threadID: thread, text: parts.filter { !$0.isEmpty }.joined(separator: "\n\n"),
                    sendID: id, replyToID: pending.replyTo, restartOnSend: restartOnSend
                )
                outbox.submitted(thread)
                expectingReply.insert(thread)
                let receipt = try await client.json(MausReceipt.self, "/api/bots/\(botID)/messages", method: "POST", body: payload)
                guard generation == key else { return }
                confirm(id, thread: thread, queueID: receipt.message == nil && receipt.queued == true ? receipt.queueId : nil)
                if let row = receipt.message, self.thread == thread,
                   !messages.contains(where: { $0.id == row.id }) { append(row) }
                else if receipt.message == nil && self.thread == thread { await reload() }
            } catch {
                guard generation == key, outbox[thread]?.send.id == id else { return }
                expectingReply.remove(thread)
                if outbox[thread]?.submitted == false && !attached.isEmpty {
                    _ = outbox.take(id, thread: thread)
                    threadErrors[thread] = error.localizedDescription
                } else {
                    outbox.fail(thread)
                    if self.thread == thread { await reload() }
                }
            }
        }
        return true
    }

    func acknowledgeUncertain() {
        guard let thread, uncertain, let pending = outbox[thread] else { return }
        let send = pending.send
        if send.textOnly {
            // Keep a newer draft intact. The previous text remains copyable in its bubble.
            if draft.isEmpty {
                editDraft(send.text)
                outbox.removeEcho(send.id, thread: thread)
            }
        }
        _ = outbox.take(send.id, thread: thread)
    }

    func stop() async {
        guard let client = transport, let bot = selected, let thread = bot.main, let turnID else { return }
        do {
            var body: [String: Any] = ["threadId": thread]
            body["turnId"] = turnID
            try await client.post("/api/bots/\(MausEndpoint.identifier(bot.id))/interrupt", body)
        } catch { if transport === client { threadErrors[thread] = error.localizedDescription } }
    }
    func answer(_ card: MausMessage.Card, thread expectedThread: String?, identity: UUID, behavior: String, message: String? = nil) async {
        guard mediaIdentity == identity, thread == expectedThread, card.pending, let client = transport, let thread, let id = card.requestId,
              MausMessage.pendingCards(messages).contains(where: { $0.requestId == id }) else { return }
        do {
            var payload: [String: Any] = ["requestId": id, "behavior": behavior]
            if let message { payload["message"] = message }
            try await client.post("/api/threads/\(MausEndpoint.identifier(thread))/respond", payload)
            if mediaIdentity == identity && self.thread == thread { await reload() }
        } catch { if mediaIdentity == identity { threadErrors[thread] = error.localizedDescription } }
    }
    func setVisible(_ value: Bool, focused: Bool = false) {
        if !value { explicitSelection = false }
        if value && !visible && !explicitSelection {
            if let bot = preferredBot {
                select(bot.id)
            }
        }
        visible = value; self.focused = focused
        if value { markRead() }
    }
    func setReadingLatest(_ value: Bool) { readingLatest = value; if value { markRead() } }
    func setFocused(_ value: Bool) { focused = value; if value { markRead() } }
    private func markRead() {
        guard visible, focused, readingLatest, !NotchViewCoordinator.shared.screenLocked, let client = transport,
              let selected, let thread, loadedThread == thread, selected.main == thread,
              let newest = messages.last?.id, newest != lastRead,
              let botID = try? MausEndpoint.identifier(selected.id) else { return }
        lastRead = newest
        let key = generation
        Task {
            do { try await client.post("/api/bots/\(botID)/read", ["threadId": thread]) }
            catch { if generation == key && lastRead == newest { lastRead = nil } }
        }
    }
    /// A banner and its destination can request the same file during handoff.
    /// Share authenticated bytes within this account and thread only.
    func attachment(_ path: String, thread: String) async throws -> Data {
        guard let route = MausEndpoint.mediaRoute(path) else { throw MausError.invalidRoute }
        let key = thread + route
        if let cached = attachmentCache.object(forKey: key as NSString) { return cached as Data }
        if let load = attachmentLoads[key] { return try await load.value }
        let account = mediaIdentity
        let task = Task<Data, Error> {
            guard account == mediaIdentity else { throw MausError.invalidRoute }
            let data = try await media(route)
            try Task.checkCancellation()
            guard account == mediaIdentity else { throw MausError.invalidRoute }
            return data
        }
        attachmentLoads[key] = task
        defer { if account == mediaIdentity { attachmentLoads[key] = nil } }
        let data = try await task.value
        guard account == mediaIdentity else { throw MausError.invalidRoute }
        attachmentCache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        return data
    }

    private func media(_ path: String) async throws -> Data {
        guard let transport, let route = MausEndpoint.mediaRoute(path) else { throw MausError.invalidRoute }
        return try await transport.data(transport.request(route))
    }
    func cachedAvatar(_ path: String) -> CGImage? {
        avatarCache.object(forKey: path as NSString)
    }

    func avatar(_ path: String) async -> CGImage? {
        if let image = cachedAvatar(path) { return image }
        guard online, !failedAvatars.contains(path) else { return nil }
        if let existing = avatarLoads[path] { return await existing.value }
        let identity = mediaIdentity
        avatarCache.countLimit = 48
        avatarCache.totalCostLimit = 24 * 1024 * 1024
        let task = Task<CGImage?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let data = try await self.media(path)
                guard !Task.isCancelled else { return nil }
                let image = await MausAvatarArt.decodePhoto(data)
                if image == nil, self.mediaIdentity == identity { self.failedAvatars.insert(path) }
                return image
            } catch MausError.http(404) {
                if self.mediaIdentity == identity { self.failedAvatars.insert(path) }
            } catch {}
            return nil
        }
        avatarLoads[path] = task
        let image = await task.value
        guard mediaIdentity == identity else { return nil }
        avatarLoads[path] = nil
        if let image { avatarCache.setObject(image, forKey: path as NSString, cost: image.height * image.bytesPerRow) }
        return image
    }
    func refreshActivity() {
        let channel = NotchChannel.shared
        guard online, let gatewayID, !NotchViewCoordinator.shared.screenLocked else {
            channel.replaceHermesSessions([]); return
        }
        let preferences = HermesActivityBridge.shared.preferences
        let now = Date()
        let active = visibleBots.compactMap { bot -> AgentSession? in
            guard preferences.showsActivity(for: bot.id, on: gatewayID) else { return nil }
            let phase: AgentPhase
            switch bot.mainActivity {
            case "working": phase = .working(tool: nil)
            case "waiting-on-you": phase = .waiting(.question)
            default: return nil
            }
            let activity = HermesActivity(gatewayID: gatewayID, botID: bot.id, name: bot.name)
            return activity.session(phase, previous: channel.agents.sessions[activity.key], now: now)
        }
        channel.replaceHermesSessions(active)
    }
    private func notifyRequest(_ card: MausMessage.Card, thread: String) {
        guard let gatewayID, let bot = bots.first(where: { $0.main == thread }), let requestID = card.requestId,
              !NotchViewCoordinator.shared.screenLocked, !(visible && focused && selectedID == bot.id),
              notified.insert("request:" + requestID).inserted else { return }
        let activity = HermesActivity(gatewayID: gatewayID, botID: bot.id, name: bot.name)
        let notice = activity.notice(badge: .waiting, subtitle: "Needs your attention", preview: nil, requestID: requestID)
        HermesActivityBridge.shared.deliver(notice)
    }
    func download(_ path: String, message: String, thread: String, identity: UUID) async throws -> Data {
        guard mediaIdentity == identity, self.thread == thread, let transport else { throw MausError.invalidRoute }
        let t = try MausEndpoint.identifier(thread), m = try MausEndpoint.identifier(message)
        return try await transport.data(transport.request("/api/threads/\(t)/messages/\(m)/file", method: "POST", body: ["path": path]))
    }
    private func notify(_ row: MausMessage, thread: String) {
        guard let message = HermesAppearance.shared.messagesOnly ? row.chatMessage : row,
              let gatewayID, let bot = bots.first(where: { $0.main == thread }),
              !NotchViewCoordinator.shared.screenLocked,
              notified.insert(message.id).inserted, !(visible && focused && selectedID == bot.id)
        else { return }
        // Use the existing transient banner queue and local privacy preferences.
        let activity = HermesActivity(gatewayID: gatewayID, botID: bot.id, name: bot.name)
        var notice = activity.notice(badge: .finished, subtitle: "New reply", preview: message.text)
        let prefs = HermesActivityBridge.shared.preferences
        if prefs.showPreviews, botOrder.allowsAlert(bot.id, request: false) {
            let parsed = MausTranscript(text: message.text ?? "")
            let segments = message.replySegments(parsed.text, conversational: bot.conversational)
            var kinds = segments.map { ChannelNotification.ReplyPart.Kind.text(String($0.prefix(160))) }
            for attachment in parsed.files + (message.attachments ?? []) {
                switch attachment.kind {
                case "image": kinds.append(.image(attachment.path))
                case "audio": kinds.append(.voice(attachment.path))
                default: kinds.append(.file(attachment.name ?? "File"))
                }
            }
            notice.setReplyParts(kinds.enumerated().map { index, kind in
                .init(owner: .maus(account: mediaIdentity, thread: thread),
                      id: .init(message: message.id, index: index), kind: kind)
            })
        }
        HermesActivityBridge.shared.deliver(notice)
    }
}
