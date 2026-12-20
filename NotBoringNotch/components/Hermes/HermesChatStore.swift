import Foundation
import HermesKit
import Observation

/// The connection stays active while Hermes is selected. Hiding the notch only changes which chat is read.
@MainActor @Observable
final class HermesChatStore {
    static let shared = HermesChatStore()

    let model: HermesKit.AppModel
    let demo: Bool
    private var displayedThread: ChatThread?
    private var displayedGateway: String?
    var thread: ChatThread? {
        guard gatewayID == displayedGateway, let displayedThread, model.owns(displayedThread) else { return nil }
        return displayedThread
    }
    @ObservationIgnored var onRename: ((_ old: String, _ new: String, _ gateway: String) -> Void)?
    private var visible = false
    private var focused = false
    private var started = false
    enum AnswerID: Equatable {
        case approval(String)
        case question(String)
    }

    struct AnswerProblem: Identifiable {
        let id = UUID()
        fileprivate weak var owner: ChatThread?
        fileprivate let target: ChatThread.AttachmentTarget
        let request: AnswerID
        let message: String

        @MainActor fileprivate var current: Bool { owner?.attachmentTarget == target }
    }

    private var answerProblems: [AnswerProblem] = []
    private var recipients: [String: String] = [:]
    private var orders: [String: HermesBotOrder] = [:]
    private let preferences: UserDefaults?
    private static let orderKey = "hermes.botOrderByGateway"
    private static let recipientKey = "hermes.lastBotByGateway"

    /// A deliberate selection (including a Launcher draft) wins over the default on open.
    private struct Focus {
        let gateway: String
        let id: String
        let temporarilyShown: Bool
    }
    private var focus: Focus?

    #if DEBUG
    convenience init(model: HermesKit.AppModel, preferences: UserDefaults? = nil) {
        self.init(model: model, demo: true, preferences: preferences)
    }
    #endif

    private convenience init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NOTCH_HERMES_DEMO"] == "1" {
            self.init(model: .demo(longConversations: true))
            return
        }
        #endif
        self.init(model: HermesKit.AppModel(), demo: false, preferences: .standard)
    }

    private init(model: HermesKit.AppModel, demo: Bool, preferences: UserDefaults?) {
        self.model = model
        self.demo = demo
        self.preferences = preferences
        model.threadRenamed = { old, new in HermesVoiceDraft.move(from: old, to: new) }
        model.agentRenamed = { [weak self] old, new in
            guard let self, let gateway = self.gatewayID else { return }
            self.followRename(from: old, to: new, on: gateway)
            self.onRename?(old, new, gateway)
        }
        model.unresolvedAttachments = { [weak self] old in
            // An ambiguous replacement may keep the same selected ID. Re-open only
            // after the roster mutation finishes and the retired chat is gone.
            if self?.displayedThread === old {
                Task { @MainActor [weak self] in
                    if self?.displayedThread === old { self?.refreshChat() }
                }
            }
            let draft = HermesVoiceDraft.forChat(old)
            return (draft.unuploaded?.caption ?? "", draft.attachments + (draft.unuploaded?.files ?? []))
        }
        recipients = preferences?.dictionary(forKey: Self.recipientKey) as? [String: String] ?? [:]
        if let data = preferences?.data(forKey: Self.orderKey) {
            orders = (try? JSONDecoder().decode([String: HermesBotOrder].self, from: data)) ?? [:]
        }
    }

    func pause() {
        setVisible(false)
        guard !demo else { return }
        model.cancelSignIn()
        model.setForeground(false)
    }

    func start() {
        if !demo { model.setForeground(true) }
        guard !started else { return }
        started = true
        if !demo { Task { await model.restore() } }
    }

    func save() {
        model.drafts.save()
        model.saveCacheNow()
    }

    var gatewayID: String? {
        guard case .signedIn(let address) = model.session else { return nil }
        return address.baseURL.absoluteString
    }

    var botOrder: HermesBotOrder {
        guard let gatewayID, let current = orders[gatewayID] else { return .init() }
        return current.followingRenames(model.currentID(for:))
    }

    func setBotOrder(_ order: HermesBotOrder, for gateway: String) {
        guard gateway == gatewayID else { return }
        saveOrder(order, for: gateway)
        if visible { refreshChat() }
    }

    private func saveOrder(_ order: HermesBotOrder, for gateway: String) {
        orders[gateway] = order == .init() ? nil : order
        if let preferences, let data = try? JSONEncoder().encode(orders) {
            preferences.set(data, forKey: Self.orderKey)
        }
    }

    /// HermesKit's rename map lasts only for this connection. Persist the new ID
    /// now, without opening a chat while the gateway is still updating its roster.
    private func followRename(from old: String, to new: String, on gateway: String) {
        if let order = orders[gateway] {
            let updated = order.followingRenames(model.currentID(for:))
            if updated != order { saveOrder(updated, for: gateway) }
        }
        if recipients[gateway] == old { remember(new, gatewayID: gateway) }
        if let focus, focus.gateway == gateway, focus.id == old {
            self.focus = Focus(gateway: gateway, id: new, temporarilyShown: focus.temporarilyShown)
        }
    }

    /// Settings and notifications include Bots hidden from the local shortcuts.
    var allBots: [HermesKit.Contact] {
        guard gatewayID != nil else { return [] }
        let contacts = model.sidebarContacts.filter { $0.kind == .agent }
        let order = botOrder
        guard order != .init() else { return contacts }
        let byID = Dictionary(contacts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return order.arranged(contacts.map(\.id)).compactMap { byID[$0] }
    }

    var launcherBots: [HermesKit.Contact] {
        let hidden = botOrder.hidden
        return allBots.filter { !hidden.contains($0.id) }
    }

    var bots: [HermesKit.Contact] {
        // An explicit notification may open a hidden Bot. Append its tab so the
        // regular shortcuts stay put until the user switches away or closes Chat.
        let hidden = botOrder.hidden
        let extra = focus?.gateway == gatewayID && focus?.temporarilyShown == true ? focus?.id : nil
        return allBots.filter { !hidden.contains($0.id) || $0.id == extra }
    }

    func bot(for id: String, on gateway: String) -> HermesKit.Contact? {
        guard gatewayID == gateway else { return nil }
        return model.contacts.first { $0.id == id && $0.kind == .agent }
    }

    enum Sender {
        case displayName(String)
        case profile(String)
    }

    /// Incoming Bot messages retain a display name, while answers carry a profile.
    /// Only trust a single matching agent on this chat's gateway.
    func sender(_ source: Sender, in chat: ChatThread) -> HermesKit.Contact? {
        guard thread === chat else { return nil }
        let agents = (model.contacts + model.hiddenBots).filter { $0.kind == .agent }
        let matches: [HermesKit.Contact]
        switch source {
        case .displayName(let name):
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { return nil }
            matches = agents.filter { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
        case .profile(let handle):
            let key = handle.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "@" }.lowercased()
            guard !key.isEmpty, !key.contains("/") else { return nil }
            matches = agents.filter { ($0.details?.profile ?? $0.id).lowercased() == key }
        }
        guard matches.count == 1, let sender = matches.first, sender.id != chat.contactID else { return nil }
        return sender
    }

    var selectedID: String? {
        guard let gatewayID else { return nil }
        let ids = bots.map(\.id)
        if let focus, focus.gateway == gatewayID, ids.contains(focus.id) { return focus.id }
        if let fixed = botOrder.defaultID, ids.contains(fixed) { return fixed }
        return HermesChatPolicy.selection(in: ids, preferred: recipients[gatewayID].map(model.currentID(for:)))
    }

    func select(_ id: String, prefill: String = "") {
        guard let gatewayID, bots.contains(where: { $0.id == id }) else { return }
        focus = Focus(gateway: gatewayID, id: id, temporarilyShown: botOrder.hidden.contains(id))
        if !botOrder.hidden.contains(id) { remember(id, gatewayID: gatewayID) }
        if !prefill.isEmpty { appendDraft(prefill, to: id) }
        refreshChat()
    }

    func selectFromNotification(_ id: String) {
        guard let gatewayID, bot(for: id, on: gatewayID) != nil else { return }
        if botOrder.hidden.contains(id) {
            focus = Focus(gateway: gatewayID, id: id, temporarilyShown: true)
            refreshChat()
        } else {
            select(id)
        }
    }

    func cycle(backwards: Bool) {
        if let id = HermesChatPolicy.cycle(in: bots.map(\.id), from: selectedID, backwards: backwards) {
            select(id)
        }
    }

    private func remember(_ id: String, gatewayID: String) {
        guard recipients[gatewayID] != id else { return }
        recipients[gatewayID] = id
        preferences?.set(recipients, forKey: Self.recipientKey)
    }

    func setVisible(_ visible: Bool, focused: Bool = true) {
        self.visible = visible
        if !visible { focus = nil }
        if self.focused != (visible && focused) {
            setFocused(visible && focused)
        } else {
            refreshChat()
        }
        if !visible { model.drafts.save() }
    }

    func setFocused(_ focused: Bool) {
        guard self.focused != focused, visible || !focused else { return }
        self.focused = focused
        model.setPanelOpen(focused)
        refreshChat()
    }

    /// Also called as the cached roster arrives, and when the gateway comes back online.
    func refreshChat() {
        if displayedGateway != gatewayID {
            if focus?.gateway != gatewayID { focus = nil }
            displayedThread = nil
            displayedGateway = gatewayID
            answerProblems.removeAll()
        }
        guard visible, let gatewayID, let selectedID, let contact = bots.first(where: { $0.id == selectedID }) else {
            if model.visibleContactID != nil { model.visibleContactID = nil }
            displayedThread = nil
            return
        }
        if !botOrder.hidden.contains(contact.id) {
            if focus?.id != contact.id || focus?.temporarilyShown == true {
                focus = Focus(gateway: gatewayID, id: contact.id, temporarilyShown: false)
            }
            remember(contact.id, gatewayID: gatewayID)
        }
        let chat = model.thread(for: contact)
        let changed = displayedThread !== chat
        displayedThread = chat
        if !focused {
            if model.visibleContactID != nil { model.visibleContactID = nil }
        } else if changed || model.visibleContactID != contact.id {
            model.visibleContactID = contact.id
            _ = chat.opened()
        }
        model.openThread(for: contact)
    }

    func appendDraft(_ text: String, to id: String) {
        model.drafts[id] = HermesChatPolicy.appending(text, to: model.drafts[id])
    }

    func firstProblem(in chat: ChatThread) -> AnswerProblem? {
        answerProblems.first { $0.owner === chat && $0.current }
    }

    func dismissProblem(_ problem: AnswerProblem) {
        answerProblems.removeAll { $0.id == problem.id || !$0.current }
    }

    /// A settled card can be followed by an unrelated success on the same Bot.
    /// Match both the request and the live attachment before changing feedback.
    func answer(_ chat: ChatThread, request: AnswerID, submit: () -> Task<NotificationOutcome, Never>?) {
        guard thread === chat, let gatewayID, model.link.isOnline,
              let target = chat.attachmentTarget, let task = submit() else { return }
        Task {
            let outcome = await task.value
            guard chat.attachmentTarget == target, let contact = bot(for: chat.contactID, on: gatewayID),
                  model.thread(for: contact) === chat else { return }
            answerProblems.removeAll { !$0.current || ($0.owner === chat && $0.request == request) }
            let message: String
            switch outcome {
            case .done: return
            case .settled:
                message = String(localized: "This request was already handled or expired. Your answer was not applied.")
            case .failed(let reason): message = reason
            @unknown default: return
            }
            answerProblems.append(AnswerProblem(owner: chat, target: target, request: request, message: message))
        }
    }

    private func allowsDelivery(_ chat: ChatThread) -> Bool {
        model.link.isOnline && model.owns(chat) && chat.canSend && chat.lostTurns.isEmpty && chat.approvals.isEmpty
            && chat.questions.isEmpty && chat.secrets.isEmpty && chat.vaultPrompts.isEmpty && chat.connection == nil
    }

    func canRetry(_ message: QueuedMessage, in chat: ChatThread) -> Bool {
        thread === chat && allowsDelivery(chat) && chat.outbox.first == message && chat.canRetry(message)
    }

    func retry(_ message: QueuedMessage, in chat: ChatThread) {
        guard canRetry(message, in: chat) else { return }
        chat.retry(message)
    }

    func canSend(_ chat: ChatThread, hasAttachments: Bool = false) -> Bool {
        guard thread === chat else { return false }
        return readyToSend(chat, hasAttachments: hasAttachments)
    }

    /// A user-confirmed upload may span a tab change or a closed notch.
    func canFinishUpload(_ chat: ChatThread, gateway: String, target: ChatThread.AttachmentTarget) -> Bool {
        guard let recipient = bot(for: chat.contactID, on: gateway),
              chat.attachmentTarget == target, model.thread(for: recipient) === chat else { return false }
        return readyToSend(chat, hasAttachments: true)
    }

    private func readyToSend(_ chat: ChatThread, hasAttachments: Bool) -> Bool {
        // Keep the next draft in the editor until the local retry has a receipt.
        guard allowsDelivery(chat), chat.outbox.isEmpty else { return false }
        if hasAttachments { return chat.canSendAttachments }
        return !model.drafts[chat.contactID].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send(_ chat: ChatThread) {
        guard canSend(chat) else { return }
        let before = chat.sends
        chat.send(model.drafts[chat.contactID])
        // A synchronous refusal (e.g. while the channel reconnects) leaves the draft intact.
        // A later rejection goes to this chat's editable outbox, separate from new typing.
        if chat.sends != before {
            model.drafts[chat.contactID] = ""
            // The outbox is written synchronously. Do not leave a second copy
            // in the draft file until the next debounced keyboard save.
            model.drafts.save()
        }
    }
}
