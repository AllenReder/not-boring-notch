// SOURCES: NotBoringNotch/components/Hermes/HermesBotOrder.swift
import Foundation

@main
struct HermesBotOrderTests {
    static func main() throws {
        let roster = ["atlas", "forge", "ops", "scribe"]
        var order = HermesBotOrder()
        precondition(order.arranged(roster) == roster)
        order.togglePin("ops")
        precondition(order.arranged(roster) == ["ops", "atlas", "forge", "scribe"])
        order.move("scribe", to: "atlas", in: roster)
        precondition(order.arranged(roster) == ["ops", "scribe", "atlas", "forge"])
        order.move("forge", to: "ops", in: roster)
        precondition(order.pinned == ["ops", "forge"])
        precondition(order.arranged(roster) == ["forge", "ops", "scribe", "atlas"])
        order.move("forge", to: "scribe", in: roster)
        precondition(order.pinned == ["ops"])
        precondition(order.arranged(roster) == ["ops", "scribe", "forge", "atlas"])
        precondition(order.arranged(["atlas", "ops", "new", "forge"]) == ["ops", "forge", "atlas", "new"])
        order.setDefault("ops")
        precondition(order.defaultID == "ops")
        order.toggleHidden("ops", in: roster)
        precondition(order.defaultID == nil && order.pinned.isEmpty)
        precondition(order.arranged(roster) == ["scribe", "forge", "atlas", "ops"])
        let saved = order
        order.togglePin("ops")
        order.move("forge", to: "ops", in: roster)
        order.setDefault("ops")
        order.move("unknown", to: "forge", in: roster)
        precondition(order == saved)
        for id in roster where !order.hidden.contains(id) { order.toggleHidden(id, in: roster) }
        precondition(!order.hidden.contains("scribe"), "Keep one visible bot")
        order.setDefault("scribe")
        order.togglePin("scribe")
        let restored = try JSONDecoder().decode(HermesBotOrder.self, from: JSONEncoder().encode(order))
        precondition(restored == order)
        let renamed = order.followingRenames { $0 == "scribe" ? "writer" : $0 }
        precondition(renamed.defaultID == "writer" && renamed.pinned == ["writer"])
        precondition(renamed.arranged(["atlas", "writer", "new"]).first == "writer")
        print("Hermes bot visibility, ordering, pinning and defaults passed")
    }
}
