import Foundation
@testable import HermesKit
import Observation
import Synchronization

/// Uses only the bundled fake gateways and an isolated defaults suite.
@main @MainActor
struct HermesBotOrderStoreTests {
    static func main() {
        let suite = "NotchBotOrderTests-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = AppModel.demo()
        let store = HermesChatStore(model: model, preferences: preferences)
        let home = store.gatewayID!
        let roster = store.allBots.map(\.id)
        precondition(roster.count > 3)
        let first = roster[0], second = roster[1], third = roster[2]
        precondition(store.bots.map(\.id) == roster)
        store.select(third)
        store.setVisible(true)
        precondition(model.isFocused && model.visibleContactID == third)
        var order = HermesBotOrder()
        order.togglePin(second)
        order.setDefault(first)
        order.toggleHidden(third, in: roster)
        store.setBotOrder(order, for: home)
        precondition(store.allBots.count == roster.count)
        precondition(store.bots.first?.id == second && store.selectedID == first)
        precondition(!store.launcherBots.contains { $0.id == third })
        store.cycle(backwards: true)
        precondition(store.selectedID == second)
        store.setVisible(false)
        precondition(!model.isFocused && model.visibleContactID == nil)
        store.setVisible(true)
        precondition(store.selectedID == first)
        store.select(second)
        precondition(store.selectedID == second, "Explicit switches override the configured default")
        store.setVisible(false)
        store.select(second, prefill: "draft")
        store.setVisible(true)
        precondition(store.thread?.contactID == second && model.drafts[second] == "draft")
        store.setVisible(false)
        store.selectFromNotification(third)
        store.setVisible(true)
        precondition(store.thread?.contactID == third && store.bots.last?.id == third)
        precondition(store.bots.dropLast().map(\.id) == store.launcherBots.map(\.id))
        store.cycle(backwards: false)
        precondition(store.selectedID == second && !store.bots.contains { $0.id == third })
        order.setDefault(nil)
        store.setBotOrder(order, for: home)
        store.setVisible(false)
        store.selectFromNotification(third)
        store.setVisible(true)
        store.setVisible(false)
        store.setVisible(true)
        precondition(store.thread?.contactID == second, "Hidden notification does not replace last selection")
        store.setVisible(false)
        let restored = HermesChatStore(model: .demo(), preferences: preferences)
        precondition(restored.botOrder == order && restored.selectedID == second)
        precondition(HermesChatStore(model: .demo()).botOrder == .init(), "Demo uses no persisted preferences")
        let other = try! GatewayAddress(parsing: "https://isolated.example.com")
        model.session = .signedIn(other)
        precondition(store.botOrder == .init() && store.launcherBots.map(\.id) == roster)
        store.setBotOrder(order, for: home)
        precondition(store.botOrder == .init(), "Stale settings from a previous gateway ignored")
        model.session = .signedIn(try! GatewayAddress(parsing: home))
        precondition(store.botOrder == order)

        var renamed = false
        store.onRename = { old, new, gateway in
            precondition(old == second && new == "renamed" && gateway == home)
            renamed = true
        }
        let oldThread = model.thread(for: store.bot(for: second, on: home)!)
        let attachmentDraft = HermesVoiceDraft.forChat(oldThread)
        attachmentDraft.addVoiceNote(data: Data("local note".utf8), duration: 2)
        model.moveAgent(from: second, to: "renamed")
        precondition(renamed && store.botOrder.pinned == ["renamed"])
        model.listNewBot(Contact(id: second, name: "New bot"))
        let renamedThread = model.thread(for: store.bot(for: "renamed", on: home)!)
        let reusedThread = model.thread(for: store.bot(for: second, on: home)!)
        precondition(renamedThread !== oldThread && HermesVoiceDraft.forChat(renamedThread) === attachmentDraft)
        precondition(attachmentDraft.voiceNote?.data == Data("local note".utf8))
        precondition(HermesVoiceDraft.forChat(reusedThread).attachments.isEmpty)
        let afterRestart = AppModel.demo()
        afterRestart.contacts = model.contacts
        let restartedStore = HermesChatStore(model: afterRestart, preferences: preferences)
        precondition(restartedStore.selectedID == "renamed" && restartedStore.botOrder.pinned == ["renamed"])

        // The bridge observes allBots before the user first opens a bot. The
        // newly created thread must invalidate that snapshot immediately.
        let fresh = Contact(id: "new-agent", name: "New Agent")
        model.contacts.append(fresh)
        let inserted = Mutex(false)
        withObservationTracking {
            _ = store.allBots
        } onChange: { inserted.withLock { $0 = true } }
        let thread = model.thread(for: fresh)
        precondition(inserted.withLock { $0 })
        let working = Mutex(false)
        withObservationTracking {
            _ = store.allBots
        } onChange: { working.withLock { $0 = true } }
        thread.apply(GatewayEvent(type: "message.start", sessionID: nil, seq: nil, payload: [:]))
        precondition(working.withLock { $0 })
        precondition(store.allBots.first(where: { $0.id == fresh.id })?.activity == .working)
        print("Hermes order, gateway isolation, rename, focus, new bot activity and Launcher routing passed")
    }
}
