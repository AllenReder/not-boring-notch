import Combine
import Defaults
import Foundation
import HermesKit
import Observation

/// The chat connection already receives gateway events, including requests settled on other
/// devices. Translate its live state and alert callbacks directly, without a second listener.
@MainActor
final class HermesActivityBridge {
    static let shared = HermesActivityBridge()

    private let store = HermesChatStore.shared
    private let channel = NotchChannel.shared
    private let coordinator = NotchViewCoordinator.shared
    private var history = HermesAlertHistory()
    private var gatewayID: String?
    private var subscriptions = Set<AnyCancellable>()
    private var allowed = false

    private init() {}

    func start() {
        guard subscriptions.isEmpty else { return }
        store.model.agentAlerted = { [weak self] in self?.received($1, from: $0) }
        store.model.alertWithdrawn = { [weak self] in self?.channel.clearHermesAlerts(requestID: $0) }
        store.model.alertsCleared = { [weak self] in self?.channel.clearHermesAlerts(botID: $0) }

        coordinator.$screenLocked
            .combineLatest(Defaults.publisher(.notchChannelEnabled))
            .sink { [weak self] locked, change in
                guard let self else { return }
                self.allowed = !locked && change.newValue
                if !self.allowed { self.channel.clearHermesAlerts() }
                self.refresh()
            }
            .store(in: &subscriptions)
        observe()
    }

    @discardableResult
    func open(gatewayID: String, botID: String) -> Bool {
        guard allowed, !coordinator.screenLocked, store.gatewayID == gatewayID,
              store.bots.contains(where: { $0.id == botID }) else { return false }
        store.select(botID)
        coordinator.currentView = .chat
        return true
    }

    private func observe() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func refresh() {
        let current = store.gatewayID
        if gatewayID != current {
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
        guard allowed, !coordinator.screenLocked, contact.kind == .agent,
              let current = store.gatewayID else { return }
        if current != gatewayID { refresh() }
        let bot = HermesActivity(gatewayID: current, botID: contact.id, name: contact.name)
        let event: HermesAlertHistory.Event
        let notice: ChannelNotification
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
        case .taskFinished, .goalEnded:
            event = .task(alert.id)
            notice = bot.notice(badge: .finished, subtitle: String(localized: "Finished"), preview: alert.preview)
        case .routineResult:
            return // The result lives in the routines inbox, not in this Bot Chat.
        }
        guard history.shouldDeliver(event, for: bot, visible: store.model.visibleContactID) else { return }
        channel.deliver(notice)
    }
}
