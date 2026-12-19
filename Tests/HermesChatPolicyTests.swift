// SOURCES: NotBoringNotch/components/Hermes/HermesChatPolicy.swift
import Foundation

@main
struct HermesChatPolicyTests {
    static func main() {
        let ids = ["default", "research", "code"]
        precondition(HermesChatPolicy.selection(in: ids, preferred: "research") == "research")
        precondition(HermesChatPolicy.selection(in: ids, preferred: "gone") == "default")
        precondition(HermesChatPolicy.selection(in: [], preferred: "code") == nil)
        precondition(HermesChatPolicy.cycle(in: [], from: nil, backwards: true) == nil)
        precondition(HermesChatPolicy.cycle(in: ids, from: "default", backwards: true) == "code")
        precondition(HermesChatPolicy.cycle(in: ids, from: "code", backwards: false) == "default")
        precondition(HermesChatPolicy.cycle(in: ["only"], from: "only", backwards: false) == "only")
        precondition(HermesChatPolicy.appending("check", to: "") == "check")
        precondition(HermesChatPolicy.appending("  \n", to: "keep") == "keep")
        precondition(HermesChatPolicy.appending("继续", to: "草稿") == "草稿\n继续")
        precondition(HermesChatPolicy.appending("继续", to: "草稿\n") == "草稿\n继续")
        print("Hermes chat selection and handoff tests passed")
    }
}
