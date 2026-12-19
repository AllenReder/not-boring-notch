// SOURCES: NotBoringNotch/components/Tabs/NotchTabSelection.swift

/// A host is a particular notch window, even if a display is removed and
/// replaced by another one with the same UUID.
@main
struct NotchTabSelectionTests {
    private final class Host {}

    static func main() {
        let a = Host()
        let b = Host()
        var tabs = NotchTabSelection<Host>()

        // Opening or pinning a second window must not duplicate Chat.
        tabs.select(.chat, on: a, locked: false)
        let first = tabs.keyboard!
        precondition(tabs.tab(on: a) == .chat && tabs.tab(on: b) == .home)
        precondition(tabs.owns(first, on: a) && !tabs.owns(first, on: b))
        tabs.select(.inbox, on: b, locked: false)
        precondition(tabs.owns(first, on: a) && tabs.tab(on: b) == .inbox)
        tabs.resetShared()
        precondition(tabs.owns(first, on: a) && tabs.tab(on: b) == .home)

        // Transfer even when the tab name is unchanged, including a round trip.
        tabs.select(.chat, on: b, locked: false)
        let second = tabs.keyboard!
        precondition(tabs.tab(on: a) == .home && tabs.tab(on: b) == .chat)
        precondition(!tabs.owns(first, on: a) && tabs.owns(second, on: b))
        tabs.select(.home, on: a, locked: false)
        precondition(tabs.owns(second, on: b))
        tabs.select(.chat, on: a, locked: false)
        let third = tabs.keyboard!
        precondition(!tabs.owns(first, on: a) && !tabs.owns(second, on: b))
        tabs.select(.chat, on: a, locked: false)
        precondition(tabs.owns(third, on: a), "Re-selecting the same tab must keep its editor")

        // A Launcher handoff must stop accepting old callbacks. Only the
        // display that owns the keyboard can dismiss its current tab.
        tabs.select(.launcher, on: b, locked: false)
        let launcher = tabs.keyboard!
        precondition(!tabs.owns(third, on: a) && tabs.tab(on: b) == .launcher)
        tabs.select(.chat, on: b, locked: false)
        precondition(!tabs.owns(launcher, on: b) && tabs.tab(on: b) == .chat)
        tabs.select(.home, on: b, locked: true)
        tabs.select(.launcher, on: b, locked: true)
        tabs.select(.chat, on: a, locked: true)
        precondition(tabs.keyboard == nil && [a, b].allSatisfy { tabs.tab(on: $0) == .home })

        // Neither the coordinator nor delayed callbacks keep a removed host alive.
        var removed: Host? = Host()
        tabs.select(.chat, on: removed!, locked: false)
        let lost = tabs.keyboard!
        removed = nil
        precondition(lost.host == nil && tabs.tab(on: a) == .home)
        tabs.select(.chat, on: a, locked: false)
        precondition(!tabs.owns(lost, on: a) && tabs.tab(on: a) == .chat)
        print("Passed: one keyboard host, repeated handoffs, passive tabs, lock and display removal")
    }
}
