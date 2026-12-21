import Combine
import Foundation
import HermesKit
import Observation

/// The chat connection already receives gateway events, including requests settled on other
/// devices. Translate its live state and alert callbacks directly, without a second listener.
@MainActor
final class HermesActivityBridge: ObservableObject {
    static let shared = HermesActivityBridge()

    private let store = HermesChatStore.shared
    private let channel = NotchChannel.shared
    private let coordinator = NotchViewCoordinator.shared
    private var history = HermesAlertHistory()
    private var gatewayID: String?
    private var subscriptions = Set<AnyCancellable>()
    private var allowed = false

    private static var backend: HermesNotificationPreferences.Backend {
        ChatCoordinator.shared.provider == .hermes ? .hermes : .mausbot
    }

    @Published var preferences: HermesNotificationPreferences {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save(to: store.demo ? nil : .standard, backend: Self.backend)
            channel.updateNotifications(filtered)
            refresh()
        }
    }

    private init() {
        preferences = .load(from: HermesChatStore.shared.demo ? nil : .standard, backend: Self.backend)
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        store.model.agentAlerted = { [weak self] in self?.received($1, from: $0) }
        store.model.alertWithdrawn = { [weak self] in
            guard ChatCoordinator.shared.provider == .hermes else { return }
            self?.channel.clearHermesAlerts(requestID: $0)
        }
        store.model.alertsCleared = { [weak self] in
            guard ChatCoordinator.shared.provider == .hermes else { return }
            self?.channel.clearHermesAlerts(botID: $0)
        }
        store.onRename = { [weak self] old, new, gateway in
            guard ChatCoordinator.shared.provider == .hermes else { return }
            self?.preferences.moveMute(from: old, to: new, on: gateway)
        }

        coordinator.$screenLocked
            .sink { [weak self] locked in
                guard let self else { return }
                self.allowed = !locked
                if !self.allowed {
                    HermesVoiceClip.stopCurrent()
                    self.channel.clearHermesAlerts()
                }
                self.refresh()
            }
            .store(in: &subscriptions)
        observe()
    }

    @discardableResult
    func open(gatewayID: String, botID: String, on model: NotchViewModel) -> Bool {
        guard !ChatCoordinator.shared.botOrder.hidden.contains(botID) else { return false }
        if ChatCoordinator.shared.provider == .mausBot {
            let maus = MausBotStore.shared
            guard allowed, !coordinator.screenLocked, maus.gatewayID == gatewayID, maus.bots.contains(where: { $0.id == botID }) else { return false }
            coordinator.select(.chat, on: model)
            maus.select(botID, explicit: true)
            return true
        }
        guard allowed, !coordinator.screenLocked, store.gatewayID == gatewayID,
              store.allBots.contains(where: { $0.id == botID }) else { return false }
        coordinator.select(.chat, on: model)
        store.select(botID)
        return true
    }

    private func observe() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    func refreshBackend() {
        preferences = .load(from: store.demo ? nil : .standard, backend: Self.backend)
        refresh()
    }

    private func filtered(_ notice: ChannelNotification) -> ChannelNotification? {
        guard case let .hermes(gateway, _) = notice.open else { return notice }
        let chat = ChatCoordinator.shared
        guard gateway == chat.gatewayID else { return nil }
        return preferences.applying(to: notice, order: chat.botOrder)
    }

    func deliver(_ notice: ChannelNotification) {
        if let alert = filtered(notice) { channel.deliver(alert) }
    }

    private var lastOrder = HermesBotOrder()

    private func refresh() {
        let order = ChatCoordinator.shared.botOrder
        if order != lastOrder {
            lastOrder = order
            HermesVoiceClip.stopPreviewIfNeeded { order.allowsAlert($0, request: false) }
            channel.updateNotifications(filtered)
        }
        guard ChatCoordinator.shared.provider == .hermes else {
            if allowed { MausBotStore.shared.refreshActivity() }
            else { channel.replaceHermesSessions([]) }
            return
        }
        let current = store.gatewayID
        if gatewayID != current {
            HermesVoiceClip.stopCurrent()
            gatewayID = current
            history = HermesAlertHistory()
            channel.clearHermesAlerts()
        }
        // Observe the roster even while muted so re-enabling always has a current snapshot.
        let bots = store.bots
        let online = store.model.linkStatus.isOnline
        guard allowed, let current, online else {
            channel.replaceHermesSessions([])
            return
        }
        let now = Date()
        let active = bots.compactMap { contact -> AgentSession? in
            guard preferences.showsActivity(for: contact.id, on: current) else { return nil }
            let phase: AgentPhase
            switch contact.activity {
            case .idle: return nil
            case .working: phase = .working(tool: nil)
            case .needsYou:
                let thread = store.model.thread(for: contact)
                phase = .waiting(thread.approvals.isEmpty ? .question : .approval(tool: nil))
            }
            let bot = HermesActivity(gatewayID: current, botID: contact.id, name: contact.name)
            return bot.session(phase, previous: channel.agents.sessions[bot.key], now: now)
        }
        channel.replaceHermesSessions(active)
    }

    private func received(_ alert: AgentAlert, from contact: HermesKit.Contact) {
        guard ChatCoordinator.shared.provider == .hermes, allowed, !coordinator.screenLocked, contact.kind == .agent,
              let current = store.gatewayID else { return }
        if current != gatewayID { refresh() }
        let bot = HermesActivity(gatewayID: current, botID: contact.id, name: contact.name)
        let event: HermesAlertHistory.Event
        var notice: ChannelNotification
        switch alert.kind {
        case .needsYou:
            event = .request(alert.id)
            let approval = store.model.thread(for: contact).approvals.contains { $0.id == alert.id }
            let subtitle = approval ? String(localized: "Needs your approval") : String(localized: "Needs your attention")
            notice = bot.notice(badge: .waiting, subtitle: subtitle, preview: nil, requestID: alert.id)
        case .message:
            let thread = store.model.thread(for: contact)
            let item = thread.state.items.last
            // The live callback precedes turnsEnded's increment. History callbacks refer to
            // already stored rows, after the increment.
            let turn = thread.turnsEnded + (item?.rowID == nil ? 1 : 0)
            event = .reply(session: contact.chatID, turn: turn, item: item?.id, previewHash: alert.preview.hashValue)
            notice = bot.notice(badge: alert.urgent ? .failed : .finished,
                                subtitle: alert.urgent ? String(localized: "Failed") : String(localized: "Finished"),
                                preview: alert.preview)
            if preferences.showPreviews, store.botOrder.allowsAlert(contact.id, request: false),
               !alert.urgent, let item, case .assistant(let text) = item.content,
               let session = thread.storedSessionID, AgentAlert.plain(text) == alert.preview {
                let parts = HermesMediaParts.split(text, item: item, chat: thread).parts
                let owner = ChannelNotification.ReplyPart.Owner.hermes(session: session, profile: contact.details?.profile ?? contact.id)
                notice.setReplyParts(parts.enumerated().map { index, first in
                    let kind: ChannelNotification.ReplyPart.Kind
                    switch first {
                    case .image(let path): kind = .image(path)
                    case .audio(let path): kind = .voice(path)
                    case .file(let path): kind = .file((path as NSString).lastPathComponent)
                    case .text(let words): kind = .text(String(AgentAlert.plain(words).prefix(160)))
                    }
                    return .init(owner: owner, id: .init(message: String(item.id), index: index), kind: kind)
                })
            }
        case .taskFinished, .goalEnded:
            event = .task(alert.id)
            notice = bot.notice(badge: .finished, subtitle: String(localized: "Finished"), preview: alert.preview)
        case .routineResult:
            return // The result lives in the routines inbox, not in this Bot Chat.
        }
        guard history.shouldDeliver(event, for: bot, visible: store.model.visibleContactID) else { return }
        deliver(notice)
    }
}
