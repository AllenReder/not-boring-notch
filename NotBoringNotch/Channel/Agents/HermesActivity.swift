import Foundation

/// Snapshot of one Bot Chat. The gateway owns its lifetime, including long quiet turns.
struct HermesActivity {
    let gatewayID: String
    let botID: String
    let name: String

    var key: AgentSessionKey { AgentSessionKey(agent: .hermes, sessionID: botID) }
    var destination: ChannelOpenTarget { .hermes(gatewayID: gatewayID, botID: botID) }

    func session(_ phase: AgentPhase, previous: AgentSession?, now: Date) -> AgentSession {
        let host = AgentHost.hermes(gatewayID: gatewayID)
        if var current = previous, current.host == host, current.key == key {
            if current.phase != phase { current.updatedAt = now }
            current.phase = phase
            current.threadTitle = name
            return current
        }
        return AgentSession(
            key: key, agent: .hermes, sessionID: botID, host: host, phase: phase,
            turnStartedAt: now, updatedAt: now, subagents: [], threadTitle: name)
    }

    static func waitID(_ requestID: String) -> String { "hermes-wait:" + requestID }

    func notice(badge: AgentBadge, subtitle: String, preview: String?, requestID: String? = nil,
                now: Date = Date()) -> ChannelNotification {
        // Request IDs come from the socket and can be withdrawn individually. Don't put
        // commands, credentials or other pending request details on the closed notch.
        let isRequest = badge == .waiting
        return ChannelNotification(
            id: requestID.map(Self.waitID) ?? "hermes-done:" + botID,
            source: AgentKind.hermes.rawValue, thread: key.raw,
            level: isRequest ? .timeSensitive : .active, icon: .agent(.hermes, badge),
            title: name, subtitle: subtitle, body: isRequest ? nil : preview.map { String($0.prefix(160)) },
            duration: ChannelNotification.defaultDuration, banner: isRequest ? .untilSeen : .temporary,
            sound: .none, open: destination, actions: [], deliveredAt: now)
    }
}

/// HermesKit mints a new notification ID even when the same assistant reply is loaded again.
/// Remember live turns and the corresponding stored replies without retaining their text.
struct HermesAlertHistory {
    enum Event: Hashable {
        case request(String)
        case reply(session: String?, turn: Int, item: Int?, previewHash: Int)
        case task(String)
    }

    private struct Entry: Equatable {
        let target: ChannelOpenTarget
        let event: Event
    }

    private var recent: [Entry] = []

    mutating func shouldDeliver(_ event: Event, for bot: HermesActivity, visible: String?) -> Bool {
        let entry = Entry(target: bot.destination, event: event)
        guard !recent.contains(entry) else { return false }
        recent.append(entry)
        if recent.count > 128 { recent.removeFirst() }
        return visible != bot.botID
    }
}
