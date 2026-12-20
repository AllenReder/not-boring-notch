// SOURCES: NotBoringNotch/Channel/Agents/HermesActivity.swift NotBoringNotch/Channel/Agents/AgentSession.swift NotBoringNotch/Channel/Agents/AgentEvent.swift NotBoringNotch/Channel/Agents/AgentAdapter.swift NotBoringNotch/Channel/Agents/AgentStore.swift NotBoringNotch/Channel/Agents/AgentReducer.swift NotBoringNotch/Channel/Agents/AgentNotifications.swift NotBoringNotch/Channel/Protocol/ChannelNotification.swift NotBoringNotch/Channel/Stores/NotificationInbox.swift NotBoringNotch/Channel/Stores/BannerQueue.swift

import Foundation

@main
struct HermesActivityTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 100)
        let work = HermesActivity(gatewayID: "work", botID: "default", name: "Hermes")
        let home = HermesActivity(gatewayID: "home", botID: "default", name: "Hermes")
        let other = HermesActivity(gatewayID: "work", botID: "research", name: "Research")
        var store = AgentStore()
        let coding = try AgentAdapter.envelope(
            agent: .codex,
            payload: Data(#"{"hook_event_name":"UserPromptSubmit","session_id":"default"}"#.utf8),
            headers: [:])!
        store.apply(coding, now: now)
        precondition(store.summary.chatPortraits.isEmpty && store.summary.working == 1)
        let running = work.session(.working(tool: nil), previous: nil, now: now)
        let pending = other.session(.waiting(.approval(tool: nil)), previous: nil, now: now)
        store.replaceHermesSessions([running, pending])
        precondition(store.summary.working == 2 && store.summary.waiting == 1)
        precondition(store.summary.leftMarkKinds == [.codex] && store.summary.chatWaiting == 1)
        precondition(store.summary.chatPortraits.map(\.destination) == [other.destination, work.destination],
                     "Only Bot portraits appear, with waiting chats first")
        precondition(store.summary.chatPortraits.map(\.isWorking) == [false, true])
        precondition(store.ordered.first?.jumpTarget == other.destination)
        precondition(store.sessions[coding.key]?.agent == .codex)
        let later = now.addingTimeInterval(60)
        let waiting = work.session(.waiting(.question), previous: running, now: later)
        precondition(waiting.turnStartedAt == now && waiting.updatedAt == later)
        let switched = home.session(.working(tool: nil), previous: running, now: later)
        precondition(switched.turnStartedAt == later && switched.jumpTarget == home.destination)
        store.sweep(asked: [], alive: nil, now: now.addingTimeInterval(3600))
        precondition(store.sessions[running.key] == running, "A long Bot turn survives hook cleanup")
        store.replaceHermesSessions([])
        precondition(store.sessions.count == 1 && store.sessions[coding.key] != nil)
        precondition(store.summary.chatPortraits.isEmpty && store.summary.isEmpty)
        var onlyBots = AgentStore()
        onlyBots.replaceHermesSessions([running])
        precondition(!onlyBots.needsSweep)
        precondition(onlyBots.summary.chatPortraits.map(\.destination) == [work.destination])
        let maus = HermesActivity(gatewayID: "mausbot:https://example.com", botID: "default", name: "Cyrene")
        onlyBots.replaceHermesSessions([maus.session(.working(tool: nil), previous: running, now: later)])
        precondition(onlyBots.summary.chatPortraits == [.init(destination: maus.destination, name: "Cyrene", isWorking: true)])
        precondition(onlyBots.summary.leftMarkKinds.isEmpty && onlyBots.summary.chatWaiting == 0)
        let extras = ["a", "b", "c", "d"].map { id in
            HermesActivity(gatewayID: "work", botID: id, name: id)
                .session(.working(tool: nil), previous: nil, now: later)
        }
        onlyBots.replaceHermesSessions([running] + extras.reversed())
        precondition(onlyBots.summary.chatPortraits.map(\.destination) == ["a", "b", "c"].map { .hermes(gatewayID: "work", botID: $0) })
        precondition(onlyBots.summary.working == 5, "Portrait limit does not change session counts")
        onlyBots.replaceHermesSessions([work.session(.idle, previous: running, now: later)])
        precondition(onlyBots.summary.chatPortraits.isEmpty)

        var history = HermesAlertHistory()
        let reply = HermesAlertHistory.Event.reply(session: "bot-chat", turn: 1, item: 2, previewHash: 42)
        precondition(history.shouldDeliver(reply, for: work, visible: other.botID))
        precondition(!history.shouldDeliver(reply, for: work, visible: nil), "Replay of the same turn")
        precondition(history.shouldDeliver(reply, for: home, visible: nil))
        precondition(history.shouldDeliver(reply, for: other, visible: nil))
        precondition(!history.shouldDeliver(.request("1"), for: work, visible: work.botID))
        precondition(!history.shouldDeliver(.request("1"), for: work, visible: nil))
        precondition(history.shouldDeliver(.request("2"), for: work, visible: nil))
        precondition(history.shouldDeliver(.reply(session: "bot-chat", turn: 2, item: 4, previewHash: 42),
                                           for: work, visible: nil), "A new turn can have the same text")

        let done = work.notice(badge: .finished, subtitle: "Finished", preview: "First reply")
        let failed = other.notice(badge: .failed, subtitle: "Failed", preview: "Failure")
        let request = work.notice(badge: .waiting, subtitle: "Needs approval", preview: "Private",
                                  requestID: "id")
        precondition(done.clickTarget == work.destination && failed.clickTarget == other.destination)
        precondition(failed.icon == .agent(.hermes, .failed))
        precondition(request.body == nil && request.level == .timeSensitive)
        var queue = BannerQueue()
        queue.enqueue(done)
        queue.enqueue(failed)
        queue.enqueue(request)
        precondition(queue.waiting == [request, failed])
        queue.remove(id: HermesActivity.waitID("id"))
        precondition(queue.visible == done && queue.waiting == [failed])

        var inbox = NotificationInbox()
        let external = try ChannelNotification.decode(Data(#"{"id":"external","title":"Other"}"#.utf8))
        [external, done, failed, request].forEach { inbox.deliver($0) }
        let persisted = try JSONDecoder().decode(NotificationInbox.self,
                                                  from: JSONEncoder().encode(inbox.forPersistence))
        precondition(persisted.items == [external] && persisted.unread == [external.id])
        precondition(inbox.unreadCount == 4)
        print("Hermes activity tests passed")
    }
}
