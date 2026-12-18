// SOURCES: NotBoringNotch/Channel/Agents/AgentApprovalGate.swift NotBoringNotch/Channel/Agents/AgentSession.swift NotBoringNotch/Channel/Agents/AgentEvent.swift NotBoringNotch/Channel/Agents/AgentAdapter.swift NotBoringNotch/Channel/Agents/AgentReducer.swift NotBoringNotch/Channel/Agents/AgentStore.swift

import Foundation

@MainActor
private final class Rig {
    let gate = AgentApprovalGate(delay: .zero)
    var store = AgentStore()
    var alerts: [AgentWait] = []

    @discardableResult
    func send(_ event: String, tool: String = "preview_act", id: String = "1",
              session: String = "s", t3: Bool = true) -> Task<Void, Never>? {
        let payload = try! JSONSerialization.data(withJSONObject: [
            "session_id": session, "hook_event_name": event, "tool_name": tool, "tool_use_id": id,
        ])
        let envelope = try! AgentAdapter.envelope(agent: .codex, payload: payload,
                                                  headers: t3 ? ["X-Agent-T3-Thread": "th"] : [:])!
        return gate.receive(envelope, session: store.sessions[envelope.key]) { [self] event in
            for case let .needsYou(_, wait) in store.apply(event, now: Date()) {
                alerts.append(wait)
            }
        }
    }
}

@main
enum AgentApprovalGateTests {
    @MainActor static func main() async {
        // Both hooks arrive in one main-actor turn, before the delay can expire.
        for end in ["PostToolUse", "Stop", "Interrupt", "SessionEnd", "UserPromptSubmit"] {
            let rig = Rig()
            rig.gate.hasPendingRequests = { _ in fatalError("A cancelled approval queried T3") }
            rig.send("PreToolUse")
            let task = rig.send("PermissionRequest")!
            precondition(rig.store.summary.working == 1 && rig.store.summary.waiting == 0)
            rig.send(end)
            await task.value
            precondition(rig.alerts.isEmpty && rig.store.summary.waiting == 0)
        }

        // A slow auto-approved tool may never post a completion. Only a known zero suppresses it.
        for answer: Bool? in [false, true, nil] {
            let rig = Rig()
            rig.send("PreToolUse")
            rig.gate.hasPendingRequests = { thread in
                precondition(thread == "th")
                return answer
            }
            await rig.send("PermissionRequest", t3: false)!.value
            precondition(rig.alerts == (answer == false ? [] : [.approval(tool: "preview_act")]))
            precondition(rig.store.summary.waiting == (answer == false ? 0 : 1))
            rig.send("PostToolUse")
            precondition(rig.store.summary.waiting == 0)
        }

        let parallel = Rig()
        parallel.gate.hasPendingRequests = { _ in fatalError("A terminal session queried T3") }
        let pending = parallel.send("PermissionRequest", t3: false)!
        parallel.send("PostToolUse", id: "2", t3: false)
        parallel.send("Interrupt", session: "other")
        await pending.value
        precondition(parallel.alerts == [.approval(tool: "preview_act")])

        let question = Rig()
        let earlier = question.send("PermissionRequest")!
        question.send("PreToolUse", tool: "request_user_input")
        precondition(question.alerts == [.question])
        await earlier.value
        precondition(question.alerts == [.question])

        // Simulate hooks arriving while the XPC request is outstanding.
        let late = Rig()
        late.gate.hasPendingRequests = { [unowned late] _ in
            late.send("PostToolUse")
            return true
        }
        await late.send("PermissionRequest")!.value
        precondition(late.alerts.isEmpty)

        let replaced = Rig()
        let old = replaced.send("PermissionRequest")!
        let new = replaced.send("PermissionRequest", tool: "Bash")!
        await old.value
        await new.value
        precondition(replaced.alerts == [.approval(tool: "Bash")])

        let disabled = Rig()
        let stale = disabled.send("PermissionRequest")!
        disabled.gate.cancelAll()
        await stale.value
        precondition(disabled.alerts.isEmpty)
        print("✅ AgentApprovalGateTests passed")
    }
}
