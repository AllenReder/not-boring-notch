import Foundation

/// Local presentation choices only. They never change alert delivery on other Hermes clients.
struct HermesNotificationPreferences: Codable, Equatable {
    var showActivity = true
    var notifyReplies = true
    var notifyRequests = true
    var showPreviews = true
    var replySeconds = Int(ChannelNotification.defaultDuration)
    private var mutedBots: [String: Set<String>] = [:]

    enum Backend: String {
        case hermes, mausbot
        var key: String { rawValue + ".notificationPreferences.v1" }
    }

    static func load(from defaults: UserDefaults?, backend: Backend = .hermes) -> Self {
        // Preserve preview privacy when splitting the previously shared settings.
        if backend == .mausbot, let defaults, defaults.data(forKey: backend.key) == nil {
            let initial = load(from: defaults)
            initial.save(to: defaults, backend: backend)
            return initial
        }
        guard let data = defaults?.data(forKey: backend.key),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        value.replySeconds = Int(ChannelNotification.duration(Double(value.replySeconds)))
        return value
    }

    func save(to defaults: UserDefaults?, backend: Backend = .hermes) {
        if let data = try? JSONEncoder().encode(self) { defaults?.set(data, forKey: backend.key) }
    }

    func isMuted(_ id: String, on gateway: String) -> Bool {
        mutedBots[gateway]?.contains(id) == true
    }

    mutating func setMuted(_ muted: Bool, for id: String, on gateway: String) {
        if muted {
            mutedBots[gateway, default: []].insert(id)
        } else {
            mutedBots[gateway]?.remove(id)
            if mutedBots[gateway]?.isEmpty == true { mutedBots[gateway] = nil }
        }
    }

    mutating func moveMute(from old: String, to new: String, on gateway: String) {
        guard mutedBots[gateway]?.remove(old) != nil else { return }
        mutedBots[gateway]?.insert(new)
    }

    func showsActivity(for id: String, on gateway: String) -> Bool {
        showActivity && !isMuted(id, on: gateway)
    }

    /// Apply the same rules at delivery and to the visible banner, waiting queue and Inbox
    /// when a setting changes. A redacted reply stays redacted after previews are restored.
    func applying(to notification: ChannelNotification, order: HermesBotOrder = .init()) -> ChannelNotification? {
        guard case let .hermes(gatewayID, botID) = notification.open else { return notification }
        guard !isMuted(botID, on: gatewayID) else { return nil }
        if case .agent(.hermes, .waiting) = notification.icon {
            return notifyRequests && order.allowsAlert(botID, request: true) ? notification : nil
        }
        guard notifyReplies, order.allowsAlert(botID, request: false) else { return nil }
        var reply = notification
        if !showPreviews {
            reply.body = nil
            reply.replyParts = []
            reply.earlierPartCount = 0
        }
        reply.duration = ChannelNotification.duration(Double(replySeconds))
        return reply
    }
}
