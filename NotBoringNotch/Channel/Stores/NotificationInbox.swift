//
//  NotificationInbox.swift
//  NotBoringNotch
//
//  Every notification the notch has delivered and the user has not cleared — iOS's Notification
//  Center. A banner is only how a notification first appears; this is where it stays.
//

import Foundation

struct NotificationInbox: Codable, Equatable {
    /// Limit temporary Hermes alerts and persistent notifications independently.
    static let capacity = 50

    /// Newest first.
    private(set) var items: [ChannelNotification] = []
    /// Ids delivered since the user last looked at the Inbox.
    private(set) var unread: Set<String> = []

    var isEmpty: Bool { items.isEmpty }
    var unreadCount: Int { unread.count }

    /// Chats have their own cache and sign-out lifecycle. Don't copy previews or destinations
    /// into the channel's independent, persistent notification history.
    var forPersistence: Self {
        var copy = self
        copy.update { $0.open?.isHermes == true ? nil : $0 }
        return copy
    }

    /// Preserve row order and read state when a local visibility preference changes.
    mutating func update(_ transform: (ChannelNotification) -> ChannelNotification?) {
        items = items.compactMap(transform)
        unread.formIntersection(items.map(\.id))
    }

    var hermesOnly: Self {
        var visible = self
        visible.update { $0.open?.isHermes == true ? $0 : nil }
        return visible
    }

    /// Files a notification. One that reuses an id replaces its predecessor and moves to the top,
    /// unread again: it is news, even if it is news about the same thing.
    mutating func deliver(_ notification: ChannelNotification, read: Bool = false) {
        items.removeAll { $0.id == notification.id }
        items.insert(notification, at: 0)
        if read {
            unread.remove(notification.id)
        } else {
            unread.insert(notification.id)
        }

        let temporary = notification.open?.isHermes == true
        var count = 0
        items.removeAll { row in
            guard (row.open?.isHermes == true) == temporary else { return false }
            count += 1
            guard count > Self.capacity else { return false }
            unread.remove(row.id)
            return true
        }
    }

    mutating func remove(id: String) {
        items.removeAll { $0.id == id }
        unread.remove(id)
    }

    mutating func removeAll() {
        items = []
        unread = []
    }

    mutating func markRead(_ ids: Set<String>) {
        unread.subtract(ids)
    }

    func notification(id: String) -> ChannelNotification? {
        items.first { $0.id == id }
    }
}
