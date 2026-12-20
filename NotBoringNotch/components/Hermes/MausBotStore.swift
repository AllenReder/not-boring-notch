import Foundation
import Observation
import AppKit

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
    private(set) var hasMore = false
    private(set) var loading = false
    private(set) var sending = false
    private(set) var liveText = ""
    private(set) var turnID: String?
    private(set) var error: String?
    private(set) var uncertain = false
    private(set) var draft = ""
    private(set) var mediaIdentity = UUID()
    private var liveItem: String?
    private var sessionID: String?
    @ObservationIgnored private var transport: MausTransport?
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
    var busy: Bool { turnID != nil || selected?.mainActivity == "working" }
    var canSend: Bool { online && !sending && !uncertain && !loading && thread != nil && loadedThread == thread &&
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
        disconnect()
        UserDefaults.standard.removeObject(forKey: "mausbot.address")
    }

    private func disconnect() {
        saveDraft()
        generation = UUID(); visit = UUID(); mediaIdentity = UUID()
        connection?.cancel(); connection = nil; transport = nil
        endpoint = nil; sessionID = nil; paired = false; online = false; connecting = false
        bots = []; selectedID = nil; messages = []; draft = ""; error = nil
        loadedThread = nil; lastRead = nil; loading = false; hasMore = false; liveText = ""; liveItem = nil; turnID = nil
        sending = false; uncertain = false; pendingSend = nil; notified = []
        visible = false; focused = false
    }

    func reconnect() {
        guard let transport else { return }
        connection?.cancel()
        generation = UUID()
        let key = generation
        connecting = true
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
                    self.online = true; self.connecting = false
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
                    self.online = false; self.connecting = false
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
    }
    private func resetHistory() {
        visit = UUID(); messages = []; hasMore = false; liveText = ""; liveItem = nil; turnID = nil
        loadedThread = nil; lastRead = nil; loading = false
    }
    func select(_ id: String, prefill: String = "") {
        guard bots.contains(where: { $0.id == id }) else { return }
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
    private func saveDraft() { if let key = draftKey { UserDefaults.standard.set(draft, forKey: key) } }
    private func restoreDraft() { draft = draftKey.flatMap { UserDefaults.standard.string(forKey: $0) } ?? "" }

    func reload(older: Bool = false) async {
        guard let transport, let thread, !loading else { return }
        let ticket = visit, key = generation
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
            let old = older ? messages : []
            messages = merge(older ? page.messages + old : page.messages)
            hasMore = page.hasMore == true
            loadedThread = thread
            if let pendingSend, pendingSend.thread == thread, messages.contains(where: { $0.sendId == pendingSend.id }) {
                self.pendingSend = nil; uncertain = false; error = nil
            }
            if !older { markRead() }
        } catch { if ticket == visit, key == generation { self.error = error.localizedDescription } }
    }
    private func merge(_ rows: [MausMessage]) -> [MausMessage] {
        var result: [MausMessage] = [], positions: [String: Int] = [:]
        for row in rows {
            if let i = positions[row.id] { result[i] = row }
            else { positions[row.id] = result.count; result.append(row) }
        }
        return result
    }
    private func append(_ row: MausMessage) { messages = merge(messages + [row]) }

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
                if let index = bots.firstIndex(where: { $0.id == bot.id }) { bots[index] = bot }
                else { bots.append(bot) }
                if selectedID == nil { select(bot.id) }
                if old != thread { resetHistory(); await reload() }
            }
        case "bot.deleted":
            applyRoster(bots.filter { $0.id != frame.botId })
            await reload()
        case "thread":
            if frame.threadId == thread { await reload() }
        case "message", "message.patch":
            guard let row = frame.message, let id = frame.threadId else { return }
            let alreadyKnown = id == thread && messages.contains { $0.id == row.id }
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
            if frame.kind == "message", !alreadyKnown, row.role == "bot", row.kind == "text" { notify(row, thread: id) }
        case "runtime":
            guard let event = frame.event, event.threadId == thread else { return }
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
    func send() async {
        guard canSend, let client = transport, let bot = selected, let thread = bot.main else { return }
        let key = generation, ticket = visit, text = draft, oldDraftKey = draftKey
        let id = UUID().uuidString
        sending = true; error = nil
        pendingSend = (thread, id)
        defer { if generation == key { sending = false } }
        do {
            let botID = try MausEndpoint.identifier(bot.id)
            let receipt = try await client.json(MausReceipt.self, "/api/bots/\(botID)/messages", method: "POST",
                                                body: ["threadId": thread, "text": text, "sendId": id])
            guard generation == key else { return }
            pendingSend = nil
            if visit == ticket && draft == text { editDraft("") }
            else if let oldDraftKey, UserDefaults.standard.string(forKey: oldDraftKey) == text {
                UserDefaults.standard.removeObject(forKey: oldDraftKey)
            }
            if let row = receipt.message, self.thread == thread { append(row) }
        } catch {
            guard generation == key else { return }
            if pendingSend == nil { if visit == ticket && draft == text { editDraft("") }; return }
            // Retain draft, but never automatically resend after an ambiguous network failure.
            uncertain = true
            self.error = "Send not confirmed. Refresh history before trying again."
            await reload()
            if !uncertain && visit == ticket && draft == text { editDraft("") }
        }
    }
    func acknowledgeUncertain() { uncertain = false; pendingSend = nil; error = nil }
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
              messages.contains(where: { $0.card?.requestId == id && $0.card?.pending == true }) else { return }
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
