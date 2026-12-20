import Foundation
import Observation
import AppKit
import UniformTypeIdentifiers

/// One connection for all displays; the selected backend is a preference, not a new chat.
@MainActor @Observable
final class MausBotStore {
    static let shared = MausBotStore()
    var provider: ChatProvider = ChatProvider(rawValue: UserDefaults.standard.string(forKey: "notch.chatProvider") ?? "") ?? .hermes
    private(set) var endpoint: MausEndpoint?
    private(set) var paired = false
    private(set) var online = false
    private(set) var connecting = false
    private(set) var pairing = false
    private(set) var bots: [MausBot] = []
    private(set) var selectedID: String?
    private(set) var messages: [MausMessage] = []
    private var localEchoes: [String: [MausMessage]] = [:]
    private struct EchoRecovery: Codable {
        let id: String
        let thread: String
        let text: String
        let replyTo: String?
        let at: Double
    }
    private var expectingReply: Set<String> = []
    var displayMessages: [MausMessage] {
        let committed = Set(messages.compactMap(\.sendId))
        return messages + (thread.flatMap { localEchoes[$0] } ?? []).filter {
            $0.sendId.map { !committed.contains($0) } ?? true
        }
    }
    private(set) var hasMore = false
    private(set) var loading = false
    private(set) var sending = false
    private(set) var sendRevision = UUID()
    private(set) var liveText = ""
    private(set) var turnID: String?
    private(set) var error: String?
    private(set) var uncertain = false
    private(set) var draft = ""
    private(set) var files: [MausDraftFile] = []
    private(set) var replyTo: MausMessage?
    private var fileDrafts: [String: [MausDraftFile]] = [:]
    private var replyDrafts: [String: MausMessage] = [:]
    private(set) var mediaIdentity = UUID()
    private var liveItem: String?
    private var sessionID: String?
    @ObservationIgnored private var transport: MausTransport?
    @ObservationIgnored private let avatarCache = NSCache<NSString, NSData>()
    @ObservationIgnored private var avatarLoads: [String: Task<Data?, Never>] = [:]
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var visit = UUID()
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var focused = false
    @ObservationIgnored private var loadedThread: String?
    @ObservationIgnored private var pendingSend: (thread: String, id: String)?
    @ObservationIgnored private var notified = Set<String>()
    @ObservationIgnored private var lastRead: String?
    @ObservationIgnored private var readingLatest = true

    var selected: MausBot? { bots.first { $0.id == selectedID } }
    var thread: String? { selected?.main }
    var busy: Bool { sending || turnID != nil || selected?.mainActivity == "working" ||
        thread.map { expectingReply.contains($0) } == true }
    var canSend: Bool { online && !sending && !uncertain && !loading && thread != nil && loadedThread == thread &&
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty) }
    var gatewayID: String? { endpoint.map { "mausbot:" + $0.key } }

    func start() {
        guard provider == .mausBot, connection == nil else { return }
        if let saved = UserDefaults.standard.string(forKey: "mausbot.address") {
            do {
                let address = try MausEndpoint(saved)
                if let pair = try MausCredentials.load(address) { activate(pair, address: address) }
            } catch { self.error = error.localizedDescription }
        }
    }

    func use(_ value: ChatProvider) {
        guard value != provider else { return }
        saveDraft()
        HermesVoiceClip.stopCurrent()
        provider = value
        UserDefaults.standard.set(value.rawValue, forKey: "notch.chatProvider")
        NotchChannel.shared.clearHermesAlerts()
        NotchChannel.shared.replaceHermesSessions([])
        if value == .mausBot {
            HermesChatStore.shared.setVisible(false)
            start()
        } else {
            disconnect()
            HermesActivityBridge.shared.refreshBackend()
        }
    }

    func connect(address: String, credential: String) async {
        guard provider == .mausBot, !pairing else { return }
        pairing = true; error = nil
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
            guard provider == .mausBot else { return }
            try MausCredentials.save(pair, endpoint: target)
            UserDefaults.standard.set(target.key, forKey: "mausbot.address")
            activate(pair, address: target)
        } catch { self.error = error.localizedDescription }
    }

    private func activate(_ pair: MausPair, address: MausEndpoint) {
        disconnect()
        endpoint = address; sessionID = pair.device.id; paired = true
        transport = MausTransport(endpoint: address, token: pair.token)
        reconnect()
    }

    func signOut() {
        guard let endpoint else { return }
        do { try MausCredentials.remove(endpoint) }
        catch { self.error = error.localizedDescription; return }
        let prefix = "mausbot.draft.\(endpoint.key).\(sessionID ?? "")."
        disconnect()
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            UserDefaults.standard.removeObject(forKey: key); fileDrafts[key] = nil; replyDrafts[key] = nil
        }
        UserDefaults.standard.removeObject(forKey: "mausbot.address")
    }

    private func disconnect() {
        HermesVoiceClip.stopCurrent()
        saveDraft()
        generation = UUID(); visit = UUID(); mediaIdentity = UUID()
        avatarLoads.values.forEach { $0.cancel() }; avatarLoads = [:]; avatarCache.removeAllObjects()
        connection?.cancel(); connection = nil; transport = nil
        endpoint = nil; sessionID = nil; paired = false; online = false; connecting = false
        bots = []; selectedID = nil; messages = []; localEchoes = [:]; expectingReply = []
        draft = ""; files = []; replyTo = nil; error = nil
        loadedThread = nil; lastRead = nil; loading = false; hasMore = false; liveText = ""; liveItem = nil; turnID = nil
        sending = false; uncertain = false; pendingSend = nil; notified = []
        visible = false; focused = false
    }

    func reconnect() {
        guard let transport else { return }
        connection?.cancel()
        generation = UUID()
        let key = generation
        loading = false
        if pendingSend != nil { uncertain = true }
        sending = false; online = false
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
                    self.applyRoster(roster.bots)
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
                    self.online = true; self.connecting = false; self.refreshActivity()
                    if !self.uncertain { self.error = nil }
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
                    self.error = error.localizedDescription
                    if case .http(401)? = error as? MausError { return }
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    delay = min(delay * 2, 30)
                    self.connecting = true
                }
            }
        }
    }

    private func applyRoster(_ values: [MausBot]) {
        let oldThread = thread
        bots = values
        if selected == nil {
            saveDraft()
            let preferred = selectionKey.flatMap { UserDefaults.standard.string(forKey: $0) }
            selectedID = values.first(where: { $0.id == preferred && $0.main != nil })?.id
                ?? values.first(where: { $0.main != nil })?.id
            restoreDraft()
        }
        if oldThread != thread { resetHistory() }
        refreshActivity()
    }
    private func resetHistory() {
        visit = UUID(); messages = []; hasMore = false; liveText = ""; liveItem = nil; turnID = nil
        loadedThread = nil; lastRead = nil; loading = false
    }
    func select(_ id: String, prefill: String = "") {
        guard !sending, bots.contains(where: { $0.id == id }) else { return }
        if selectedID != id {
            saveDraft(); selectedID = id; resetHistory(); restoreDraft()
            if let selectionKey { UserDefaults.standard.set(id, forKey: selectionKey) }
            Task { await reload() }
        }
        if !prefill.isEmpty { editDraft(draft.isEmpty ? prefill : draft + "\n" + prefill) }
    }
    func cycle(_ reverse: Bool) {
        guard !bots.isEmpty else { return }
        let i = bots.firstIndex(where: { $0.id == selectedID }) ?? 0
        select(bots[(i + (reverse ? bots.count - 1 : 1)) % bots.count].id)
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
        if let draftKey, let data = UserDefaults.standard.data(forKey: draftKey + ".unconfirmed"),
           let recovery = try? JSONDecoder().decode(EchoRecovery.self, from: data),
           recovery.thread == thread {
            if localEchoes[recovery.thread]?.contains(where: { $0.sendId == recovery.id }) != true {
                localEchoes[recovery.thread, default: []].append(.provisional(id: recovery.id, text: recovery.text,
                                                                             replyTo: recovery.replyTo, at: recovery.at))
            }
            pendingSend = (recovery.thread, recovery.id); uncertain = true
            error = "Previous send is unconfirmed. Check history before trying again."
        }
    }
    private func clearRecovery(_ id: String, thread: String) {
        guard self.thread == thread, let key = draftKey,
              let data = UserDefaults.standard.data(forKey: key + ".unconfirmed"),
              let recovery = try? JSONDecoder().decode(EchoRecovery.self, from: data), recovery.id == id else { return }
        UserDefaults.standard.removeObject(forKey: key + ".unconfirmed")
    }
    func addFiles(_ urls: [URL], expectedThread: String?, identity: UUID) {
        guard expectedThread == thread, identity == mediaIdentity, !sending else { return }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, let size = info.fileSize,
                  size > 0, size <= MausDraftFile.maxBytes,
                  let data = try? Data(contentsOf: url) else {
                error = "Could not attach \(url.lastPathComponent) (maximum 25 MB per draft)."; continue
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            addFile(MausDraftFile(name: url.lastPathComponent, mime: mime, bytes: data))
        }
    }
    func addFile(_ file: MausDraftFile) {
        guard !sending, !file.bytes.isEmpty, files.count < 10,
              files.reduce(file.bytes.count, { $0 + $1.bytes.count }) <= MausDraftFile.maxBytes else {
            error = "Attachments are limited to 10 files and 25 MB per draft."; return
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
        } catch { self.error = error.localizedDescription }
    }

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
            for row in page.messages { if let id = row.sendId { removeEcho(id, thread: thread) } }
            hasMore = merged.hasMore
            loadedThread = thread
            if let pendingSend, pendingSend.thread == thread, messages.contains(where: { $0.sendId == pendingSend.id }) {
                self.pendingSend = nil; uncertain = false; error = nil
            }
            if !older { markRead() }
        } catch { if ticket == visit, key == generation { self.error = error.localizedDescription } }
    }
    private func removeEcho(_ id: String, thread: String) {
        localEchoes[thread]?.removeAll { $0.sendId == id }
        if localEchoes[thread]?.isEmpty == true { localEchoes[thread] = nil }
        clearRecovery(id, thread: thread)
    }
    private func append(_ row: MausMessage) { messages = MausHistoryPages.unique(messages + [row]) }

    private func consume(_ frame: MausEvent) async {
        switch frame.kind {
        case "hello":
            if frame.resumed == false, let transport {
                if let roster = try? await transport.json(MausRoster.self, "/api/bots", query: [.init(name: "messages", value: "0")]) {
                    if !Task.isCancelled { applyRoster(roster.bots) }
                }
                await reload()
            }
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
            if let sendId = row.sendId { removeEcho(sendId, thread: id) }
            if row.turnTerminal == true || row.kind == "digest" { expectingReply.remove(id) }
            if id == thread {
                let known = alreadyKnown
                // An old patched card may not be loaded yet; do not insert it at the bottom.
                if frame.kind == "message" || known { append(row) }
                if let item = row.itemId, item == liveItem { liveText = ""; liveItem = nil }
                if let pendingSend, pendingSend.thread == id, row.sendId == pendingSend.id {
                    self.pendingSend = nil; uncertain = false; error = nil
                }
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
        let key = generation, ticket = visit, text = draft, oldDraftKey = draftKey
        let attached = files, replying = replyTo?.id
        let immediate = attached.isEmpty
        if immediate {
            let at = Date().timeIntervalSince1970 * 1000
            let row = MausMessage.provisional(id: id, text: text, replyTo: replying, at: at)
            if let oldDraftKey, let recovery = try? JSONEncoder().encode(
                EchoRecovery(id: id, thread: thread, text: text, replyTo: replying, at: at)) {
                UserDefaults.standard.set(recovery, forKey: oldDraftKey + ".unconfirmed")
            }
            localEchoes[thread, default: []].append(row)
            replyTo = nil
            editDraft("")
        }
        sending = true; error = nil
        sendRevision = UUID()
        Task {
            defer { if generation == key { sending = false } }
            guard generation == key, visit == ticket else { return }
            var submitted = false
            do {
                let botID = try MausEndpoint.identifier(bot.id)
                var parts = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
                for file in attached {
                    let uploaded = try await client.upload(file)
                    guard generation == key, visit == ticket else { return }
                    parts.append(uploaded.tag(for: file))
                }
                var payload: [String: Any] = ["threadId": thread, "text": parts.filter { !$0.isEmpty }.joined(separator: "\n\n"), "sendId": id]
                if let replying { payload["replyToId"] = replying }
                pendingSend = (thread, id); expectingReply.insert(thread)
                submitted = true
                let receipt = try await client.json(MausReceipt.self, "/api/bots/\(botID)/messages", method: "POST", body: payload)
                guard generation == key else { return }
                pendingSend = nil
                if let oldDraftKey { UserDefaults.standard.removeObject(forKey: oldDraftKey + ".unconfirmed") }
                if !immediate {
                    if visit == ticket && draft == text { files = []; replyTo = nil; editDraft("") }
                    else if let oldDraftKey, UserDefaults.standard.string(forKey: oldDraftKey) == text {
                        UserDefaults.standard.removeObject(forKey: oldDraftKey)
                        fileDrafts[oldDraftKey] = nil; replyDrafts[oldDraftKey] = nil
                    }
                }
                if let row = receipt.message {
                    removeEcho(id, thread: thread)
                    if self.thread == thread { append(row) }
                }
            } catch {
                guard generation == key else { return }
                if !submitted {
                    if immediate { removeEcho(id, thread: thread); if visit == ticket && draft.isEmpty { editDraft(text) } }
                    self.error = error.localizedDescription; return
                }
                if pendingSend == nil {
                    if !immediate && visit == ticket && draft == text { files = []; replyTo = nil; editDraft("") }
                    return
                }
                expectingReply.remove(thread)
                // Leave the unconfirmed local bubble and never automatically resend.
                uncertain = true
                self.error = "Send not confirmed. Refresh history before trying again."
                await reload()
                if !uncertain && !immediate && visit == ticket && draft == text { files = []; replyTo = nil; editDraft("") }
            }
        }
        return true
    }
    func acknowledgeUncertain() {
        if let pending = pendingSend, pending.thread == thread,
           let row = localEchoes[pending.thread]?.first(where: { $0.sendId == pending.id }) {
            // Preserve a new draft. The unconfirmed message is still copyable from its bubble.
            if draft.isEmpty, let text = row.text { editDraft(text); removeEcho(pending.id, thread: pending.thread) }
        }
        if let pending = pendingSend { clearRecovery(pending.id, thread: pending.thread) }
        uncertain = false; pendingSend = nil; error = nil
    }
    func stop() async {
        guard let client = transport, let bot = selected, let thread = bot.main, let turnID else { return }
        do {
            var body: [String: Any] = ["threadId": thread]
            body["turnId"] = turnID
            try await client.post("/api/bots/\(MausEndpoint.identifier(bot.id))/interrupt", body)
        } catch { self.error = error.localizedDescription }
    }
    func answer(_ card: MausMessage.Card, thread expectedThread: String?, identity: UUID, behavior: String, message: String? = nil) async {
        guard mediaIdentity == identity, thread == expectedThread, card.pending, let client = transport, let thread, let id = card.requestId,
              MausMessage.pendingCards(messages).contains(where: { $0.requestId == id }) else { return }
        do {
            var payload: [String: Any] = ["requestId": id, "behavior": behavior]
            if let message { payload["message"] = message }
            try await client.post("/api/threads/\(MausEndpoint.identifier(thread))/respond", payload)
            await reload()
        } catch { self.error = error.localizedDescription }
    }
    func setVisible(_ value: Bool, focused: Bool = false) {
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
    func media(_ path: String) async throws -> Data {
        guard let transport, let route = MausEndpoint.mediaRoute(path) else { throw MausError.invalidRoute }
        return try await transport.data(transport.request(route))
    }
    func avatarData(_ path: String) async -> Data? {
        if let data = avatarCache.object(forKey: path as NSString) { return data as Data }
        if let existing = avatarLoads[path] { return await existing.value }
        let identity = mediaIdentity
        avatarCache.countLimit = 48
        avatarCache.totalCostLimit = 8 * 1024 * 1024
        let task: Task<Data?, Never> = Task { [weak self] in
            guard let self, let data = try? await self.media(path),
                  self.mediaIdentity == identity, !Task.isCancelled else { return nil }
            return data
        }
        avatarLoads[path] = task
        let data = await task.value
        guard mediaIdentity == identity else { return nil }
        avatarLoads[path] = nil
        if let data { avatarCache.setObject(data as NSData, forKey: path as NSString, cost: data.count) }
        return data
    }
    func refreshActivity() {
        guard provider == .mausBot else { return }
        let channel = NotchChannel.shared
        guard online, let gatewayID, !NotchViewCoordinator.shared.screenLocked else {
            channel.replaceHermesSessions([]); return
        }
        let preferences = HermesActivityBridge.shared.preferences
        let now = Date()
        let active = bots.compactMap { bot -> AgentSession? in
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
        if let filtered = HermesActivityBridge.shared.preferences.applying(to: notice) { NotchChannel.shared.deliver(filtered) }
    }
    func download(_ path: String, message: String, thread: String, identity: UUID) async throws -> Data {
        guard mediaIdentity == identity, self.thread == thread, let transport else { throw MausError.invalidRoute }
        let t = try MausEndpoint.identifier(thread), m = try MausEndpoint.identifier(message)
        return try await transport.data(transport.request("/api/threads/\(t)/messages/\(m)/file", method: "POST", body: ["path": path]))
    }
    private func notify(_ message: MausMessage, thread: String) {
        guard let gatewayID, let bot = bots.first(where: { $0.main == thread }),
              !NotchViewCoordinator.shared.screenLocked,
              notified.insert(message.id).inserted, !(visible && focused && selectedID == bot.id)
        else { return }
        // Use the existing transient banner queue and local privacy preferences.
        let activity = HermesActivity(gatewayID: gatewayID, botID: bot.id, name: bot.name)
        let notice = activity.notice(badge: .finished, subtitle: "New reply", preview: message.text)
        if let filtered = HermesActivityBridge.shared.preferences.applying(to: notice) {
            NotchChannel.shared.deliver(filtered)
        }
    }
}
