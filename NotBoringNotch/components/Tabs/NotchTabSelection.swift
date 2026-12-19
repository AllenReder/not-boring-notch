public enum NotchViews: Hashable, CaseIterable {
    case home
    case shelf
    case launcher
    case chat
    case performance
    case inbox

    var usesKeyboard: Bool { self == .launcher || self == .chat }
}

/// Ordinary tabs can appear on several open notches. A keyboard tab has
/// exactly one host. Each handoff creates a new identity so a disappearing
/// editor cannot act for a later visit to the same display.
struct NotchTabSelection<Host: AnyObject> {
    final class Keyboard {
        let tab: NotchViews
        private(set) weak var host: Host?

        fileprivate init(_ tab: NotchViews, on host: Host) {
            self.tab = tab
            self.host = host
        }
    }

    private(set) var keyboard: Keyboard?
    private(set) var shared: NotchViews = .home

    func tab(on host: Host) -> NotchViews {
        if let keyboard, keyboard.host === host { return keyboard.tab }
        return shared
    }

    func owns(_ visit: Keyboard, on host: Host) -> Bool {
        keyboard === visit && visit.host === host
    }

    mutating func select(_ tab: NotchViews, on host: Host, locked: Bool) {
        if tab.usesKeyboard {
            guard !locked, keyboard?.host !== host || keyboard?.tab != tab else { return }
            keyboard = Keyboard(tab, on: host)
            shared = .home
        } else {
            if keyboard?.host === host { keyboard = nil }
            shared = tab
        }
    }

    mutating func resetShared() { shared = .home }
}
