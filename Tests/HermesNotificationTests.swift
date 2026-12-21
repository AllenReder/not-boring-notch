// SOURCES: NotBoringNotch/components/Hermes/HermesNotificationPreferences.swift NotBoringNotch/Channel/Agents/HermesActivity.swift NotBoringNotch/Channel/Agents/AgentSession.swift NotBoringNotch/Channel/Protocol/ChannelNotification.swift NotBoringNotch/Channel/Stores/NotificationInbox.swift NotBoringNotch/Channel/Stores/BannerQueue.swift
import Foundation

@main
struct HermesNotificationTests {
    static func main() throws {
        let suite = "test.hermes.alerts." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = HermesNotificationPreferences.load(from: defaults)
        var privatePrefs = prefs
        privatePrefs.showPreviews = false
        privatePrefs.save(to: defaults)
        var maus = HermesNotificationPreferences.load(from: defaults, backend: .mausbot)
        precondition(!maus.showPreviews)
        maus.notifyReplies = false
        maus.save(to: defaults, backend: .mausbot)
        precondition(HermesNotificationPreferences.load(from: defaults) == privatePrefs)
        prefs.save(to: defaults)
        precondition(HermesNotificationPreferences.load(from: defaults, backend: .mausbot) == maus)
        let atlas = HermesActivity(gatewayID: "work", botID: "atlas", name: "Atlas")
        let second = HermesActivity(gatewayID: "work", botID: "ops", name: "Ops")
        let other = HermesActivity(gatewayID: "home", botID: "atlas", name: "Atlas")
        let reply = atlas.notice(badge: .finished, subtitle: "Finished", preview: "Private")
        let failure = second.notice(badge: .failed, subtitle: "Failed", preview: "Also private")
        let request = atlas.notice(badge: .waiting, subtitle: "Waiting", preview: nil, requestID: "approval")
        let homeReply = other.notice(badge: .finished, subtitle: "Finished", preview: "Home")
        // External clients choosing this source label should not be grouped with local chats.
        let external = try ChannelNotification.decode(Data(#"{"id":"external","source":"hermes","title":"Hook","body":"Text"}"#.utf8))
        let multiline = atlas.notice(badge: .finished, subtitle: "New reply", preview: "  First\n\nSecond  ")
        precondition(multiline.chatReplyPreview == "First Second")
        precondition(reply.chatReplyPreview == "Private" && privatePrefs.applying(to: reply)?.chatReplyPreview == nil)
        precondition(request.chatReplyPreview == nil && external.chatReplyPreview == nil)
        precondition(prefs.applying(to: reply) == reply && prefs.applying(to: failure) == failure)
        precondition(prefs.applying(to: request) == request)
        precondition(prefs.showsActivity(for: "atlas", on: "work"))

        var full = NotificationInbox()
        for n in 0..<NotificationInbox.capacity {
            let data = Data("{\"id\":\"external-\(n)\",\"title\":\"Other\"}".utf8)
            full.deliver(try ChannelNotification.decode(data))
        }
        let saved = full
        for n in 0...NotificationInbox.capacity {
            full.deliver(atlas.notice(badge: .waiting, subtitle: "Local", preview: nil, requestID: "r\(n)"))
        }
        precondition(full.hermesOnly.items.count == NotificationInbox.capacity)
        full.markRead(full.hermesOnly.unread)
        precondition(full.forPersistence == saved && full.unread == saved.unread)
        full.update { $0.open?.isHermes == true ? nil : $0 }
        let restoredInbox = try JSONDecoder().decode(NotificationInbox.self, from: JSONEncoder().encode(full.forPersistence))
        precondition(restoredInbox == saved && full == saved)

        var queue = BannerQueue()
        var inbox = NotificationInbox()
        for notice in [reply, external, failure, request] {
            queue.enqueue(notice)
            inbox.deliver(notice)
        }
        precondition(queue.visible == reply && queue.waiting == [request, external, failure])
        prefs.showPreviews = false
        prefs.replySeconds = 12
        prefs.showActivity = false
        precondition(!prefs.showsActivity(for: "atlas", on: "work"))
        queue.update(prefs.applying)
        inbox.update(prefs.applying)
        precondition(queue.visible?.title == "Atlas" && queue.visible?.body == nil && queue.visible?.duration == 12)
        precondition(queue.waiting.first == request && queue.waiting.last?.body == nil)
        precondition(inbox.unreadCount == 4 && inbox.items.first == request)
        precondition(inbox.hermesOnly.items.allSatisfy { $0.body == nil })
        precondition(inbox.forPersistence.items == [external] && inbox.forPersistence.unread == [external.id])
        inbox.markRead(inbox.hermesOnly.unread)
        precondition(inbox.unread == [external.id])

        prefs.showPreviews = true
        prefs.showActivity = true
        prefs.setMuted(true, for: "atlas", on: "work")
        queue.update(prefs.applying)
        inbox.update(prefs.applying)
        precondition(queue.visible == external && queue.waiting.count == 1)
        precondition(queue.waiting.first?.body == nil, "Redacted text stays hidden")
        precondition(inbox.items.map(\.id) == [failure.id, external.id])
        precondition(!prefs.showsActivity(for: "atlas", on: "work"))
        precondition(prefs.showsActivity(for: "atlas", on: "home"))
        precondition(prefs.showsActivity(for: "ops", on: "work"))
        precondition(prefs.applying(to: homeReply)?.body == "Home")
        precondition(prefs.applying(to: reply) == nil && prefs.applying(to: request) == nil)
        prefs.save(to: defaults)
        precondition(HermesNotificationPreferences.load(from: defaults) == prefs)
        prefs.save(to: nil)
        precondition(HermesNotificationPreferences.load(from: nil) == HermesNotificationPreferences())

        // Rename only on this gateway. Persist the new ID before any new bot
        // can take the old name.
        var moved = prefs
        moved.setMuted(true, for: "atlas", on: "home")
        moved.moveMute(from: "atlas", to: "writer", on: "work")
        moved.save(to: defaults)
        let restored = HermesNotificationPreferences.load(from: defaults)
        precondition(restored.isMuted("writer", on: "work") && restored.isMuted("atlas", on: "home"))
        precondition(restored.applying(to: reply) != nil && !restored.isMuted("writer", on: "home"))
        let writer = HermesActivity(gatewayID: "work", botID: "writer", name: "Writer")
        precondition(!restored.showsActivity(for: "writer", on: "work"))
        precondition(restored.applying(to: writer.notice(badge: .finished, subtitle: "Done", preview: nil)) == nil)

        prefs.setMuted(false, for: "atlas", on: "work")
        prefs.notifyReplies = false
        precondition(prefs.applying(to: failure) == nil && prefs.applying(to: reply) == nil)
        precondition(prefs.applying(to: request) == request && prefs.applying(to: external) == external)
        prefs.notifyReplies = true
        prefs.notifyRequests = false
        precondition(prefs.applying(to: request) == nil && prefs.applying(to: reply)?.duration == 12)
        prefs.replySeconds = -1
        precondition(prefs.applying(to: reply)?.duration == 1)
        prefs.replySeconds = 61
        prefs.save(to: defaults)
        precondition(HermesNotificationPreferences.load(from: defaults).replySeconds == 60)

        // Turning off the external listener must not dismiss a pinned Hermes approval.
        queue.removeAll()
        queue.enqueue(external)
        queue.enqueue(request)
        queue.update { $0.open?.isHermes == true ? $0 : nil }
        precondition(queue.visible == request)
        queue.turnEnded()
        precondition(queue.isHolding)
        queue.update(prefs.applying)
        precondition(queue.visible == nil && !queue.isHolding)
        print("Hermes notification preferences, filtering, isolation and queued preview tests passed")
    }
}
