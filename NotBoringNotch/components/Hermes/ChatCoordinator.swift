import Foundation
import Observation

enum ChatProvider: String, CaseIterable, Identifiable {
    case hermes = "Hermes"
    case mausBot = "OpenMausBot"
    var id: String { rawValue }
}

/// Owns the active connection and routes window events to that backend only.
@MainActor @Observable
final class ChatCoordinator {
    static let shared = ChatCoordinator()
    private(set) var provider: ChatProvider = ChatProvider(rawValue: UserDefaults.standard.string(forKey: "notch.chatProvider") ?? "") ?? .hermes
    private var visible = false
    private var focused = false

    func start() {
        switch provider {
        case .hermes: HermesChatStore.shared.start()
        case .mausBot: MausBotStore.shared.start()
        }
    }

    func use(_ value: ChatProvider) {
        guard value != provider else { return }
        HermesVoiceClip.stopCurrent()
        switch provider {
        case .hermes: HermesChatStore.shared.pause()
        case .mausBot: MausBotStore.shared.disconnect()
        }
        NotchChannel.shared.clearHermesAlerts()
        NotchChannel.shared.replaceHermesSessions([])
        provider = value
        UserDefaults.standard.set(value.rawValue, forKey: "notch.chatProvider")
        start()
        setVisible(visible, focused: focused)
        HermesActivityBridge.shared.refreshBackend()
    }

    func setVisible(_ value: Bool, focused: Bool = false) {
        visible = value
        self.focused = value && focused
        switch provider {
        case .hermes: HermesChatStore.shared.setVisible(value, focused: self.focused)
        case .mausBot: MausBotStore.shared.setVisible(value, focused: self.focused)
        }
    }

    func setFocused(_ value: Bool) {
        focused = visible && value
        switch provider {
        case .hermes: HermesChatStore.shared.setFocused(focused)
        case .mausBot: MausBotStore.shared.setFocused(focused)
        }
    }
}

struct ChatSettingsBot: Identifiable {
    let id: String
    let name: String
    let handle: String
}

extension ChatCoordinator {
    var gatewayID: String? {
        provider == .hermes ? HermesChatStore.shared.gatewayID : MausBotStore.shared.gatewayID
    }

    var allBots: [ChatSettingsBot] {
        switch provider {
        case .hermes:
            return HermesChatStore.shared.allBots.map {
                ChatSettingsBot(id: $0.id, name: $0.name, handle: $0.details?.profile ?? $0.id)
            }
        case .mausBot:
            return MausBotStore.shared.orderedBots.map {
                ChatSettingsBot(id: $0.id, name: $0.name, handle: $0.id)
            }
        }
    }

    var launcherBots: [HermesLauncher.Bot] {
        let hidden = botOrder.hidden
        return allBots.filter { !hidden.contains($0.id) }.map {
            HermesLauncher.Bot(id: $0.id, name: $0.name, profile: $0.handle)
        }
    }

    func compose(to bot: HermesLauncher.Bot, draft: String) -> Bool {
        guard launcherBots.contains(bot) else { return false }
        switch provider {
        case .hermes: HermesChatStore.shared.select(bot.id, prefill: draft)
        case .mausBot: MausBotStore.shared.select(bot.id, prefill: draft, explicit: true)
        }
        return true
    }

    var botOrder: HermesBotOrder {
        provider == .hermes ? HermesChatStore.shared.botOrder : MausBotStore.shared.botOrder
    }

    func setBotOrder(_ order: HermesBotOrder, for gateway: String) {
        guard gateway == gatewayID else { return }
        switch provider {
        case .hermes: HermesChatStore.shared.setBotOrder(order, for: gateway)
        case .mausBot: MausBotStore.shared.setBotOrder(order)
        }
    }
}
