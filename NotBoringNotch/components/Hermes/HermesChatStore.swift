import Foundation
import HermesKit
import Observation

/// The connection lives as long as the app. Hiding the notch only changes which chat is read.
@MainActor @Observable
final class HermesChatStore {
    static let shared = HermesChatStore()

    let model: HermesKit.AppModel
    let demo: Bool
    private var displayedThread: ChatThread?
    private var displayedGateway: String?
    var thread: ChatThread? { gatewayID == displayedGateway ? displayedThread : nil }
    private var visible = false
    private var started = false
    private(set) var answerProblems: [String: String] = [:]
    private var recipients: [String: String]
    private static let recipientKey = "hermes.lastBotByGateway"

    #if DEBUG
    init(model: HermesKit.AppModel) {
        self.model = model
        demo = true
        recipients = [:]
    }
    #endif

    private init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NOTCH_HERMES_DEMO"] == "1" {
            demo = true
            model = .demo(longConversations: true)
            recipients = [:]
            return
        }
        #endif
        demo = false
        model = HermesKit.AppModel()
        recipients = UserDefaults.standard.dictionary(forKey: Self.recipientKey) as? [String: String] ?? [:]
    }

    func start() {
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

    var bots: [HermesKit.Contact] {
        guard gatewayID != nil else { return [] }
        return model.sidebarContacts.filter { $0.kind == .agent }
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
        return HermesChatPolicy.selection(in: bots.map(\.id), preferred: recipients[gatewayID])
    }

    func select(_ id: String, prefill: String = "") {
        guard let gatewayID, bots.contains(where: { $0.id == id }) else { return }
        remember(id, gatewayID: gatewayID)
        if !prefill.isEmpty { appendDraft(prefill, to: id) }
        refreshChat()
    }

    func cycle(backwards: Bool) {
        if let id = HermesChatPolicy.cycle(in: bots.map(\.id), from: selectedID, backwards: backwards) {
            select(id)
        }
    }

    private func remember(_ id: String, gatewayID: String) {
        guard recipients[gatewayID] != id else { return }
        recipients[gatewayID] = id
        if !demo { UserDefaults.standard.set(recipients, forKey: Self.recipientKey) }
    }

    func setVisible(_ visible: Bool) {
        self.visible = visible
        refreshChat()
        if !visible { model.drafts.save() }
    }

    /// Also called as the cached roster arrives, and when the gateway comes back online.
    func refreshChat() {
        if displayedGateway != gatewayID {
            displayedThread = nil
            displayedGateway = gatewayID
            answerProblems.removeAll()
        }
        guard visible, let gatewayID, let selectedID, let contact = bots.first(where: { $0.id == selectedID }) else {
            if model.visibleContactID != nil { model.visibleContactID = nil }
            displayedThread = nil
            return
        }
        remember(contact.id, gatewayID: gatewayID)
        let chat = model.thread(for: contact)
        if displayedThread !== chat || model.visibleContactID != contact.id {
            displayedThread = chat
            model.visibleContactID = contact.id
            _ = chat.opened()
        }
        model.openThread(for: contact)
    }

    func appendDraft(_ text: String, to id: String) {
        model.drafts[id] = HermesChatPolicy.appending(text, to: model.drafts[id])
    }

    func dismissProblem(in chat: ChatThread) {
        guard thread === chat else { return }
        answerProblems[chat.contactID] = nil
    }

    /// HermesKit removes a prompt synchronously if it is still live and a reply can be sent.
    /// Never submit a replacement decision automatically after a lost acknowledgement.
    func answer(_ chat: ChatThread, submit: () -> Task<NotificationOutcome, Never>?) {
        guard thread === chat, let gatewayID, model.link.isOnline, chat.canSend, let task = submit() else { return }
        Task {
            guard case .failed(let reason) = await task.value, self.gatewayID == gatewayID,
                  let contact = bots.first(where: { $0.id == chat.contactID }),
                  model.thread(for: contact) === chat else { return }
            answerProblems[chat.contactID] = reason
        }
    }

    func canSend(_ chat: ChatThread, hasAttachments: Bool = false) -> Bool {
        guard case .online = model.link, thread === chat, chat.canSend, chat.lostTurns.isEmpty,
              chat.approvals.isEmpty, chat.questions.isEmpty, chat.secrets.isEmpty,
              chat.vaultPrompts.isEmpty, chat.connection == nil,
              !chat.outbox.contains(where: { $0.outbox == .failed }) else { return false }
        if hasAttachments { return chat.canSendAttachments }
        return !model.drafts[chat.contactID].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send(_ chat: ChatThread) {
        guard canSend(chat) else { return }
        let before = chat.sends
        chat.send(model.drafts[chat.contactID])
        // A synchronous refusal (e.g. while the channel reconnects) leaves the draft intact.
        // HermesKit keeps submitted text in the transcript even on a failed acknowledgement.
        if chat.sends != before { model.drafts[chat.contactID] = "" }
    }
}
