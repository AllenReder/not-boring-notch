// SOURCES: NotBoringNotch/Channel/Agents/AgentApprovalGate.swift NotBoringNotch/Channel/Agents/AgentSession.swift NotBoringNotch/Channel/Agents/AgentEvent.swift NotBoringNotch/Channel/Agents/AgentAdapter.swift NotBoringNotch/Channel/Agents/AgentReducer.swift NotBoringNotch/Channel/Agents/AgentStore.swift NotBoringNotch/Channel/Protocol/ChannelNotification.swift NotBoringNotch/Channel/Agents/AgentNotifications.swift

import Foundation

@MainActor
private final class Rig {
    let gate = AgentApprovalGate(delay: .zero)
    var store = AgentStore()
    var alerts: [AgentWait] = []
    var finishes = 0
    var now = Date()
    var agent: AgentKind = .codex
    var hostBundle: String?

    @discardableResult
    func send(_ event: String, tool: String = "preview_act", id: String? = "1",
              session: String = "s", t3: Bool = true, child: String? = nil) -> Task<Void, Never>? {
        var fields = ["session_id": session, "hook_event_name": event, "tool_name": tool]
        fields["tool_use_id"] = id
        fields["agent_id"] = child
        fields["turn_id"] = "turn"
        var headers = t3 ? ["X-Agent-T3-Thread": "th"] : [:]
        headers["X-Agent-Host-Bundle"] = hostBundle
        let envelope = try! AgentAdapter.envelope(agent: agent, payload: JSONSerialization.data(withJSONObject: fields),
                                                  headers: headers)!
        return gate.receive(envelope, session: store.sessions[envelope.key]) { [self] event in
            for effect in store.apply(event, now: now) {
                switch effect {
                case let .needsYou(_, wait): alerts.append(wait)
                case .turnFinished: finishes += 1
                case .calmed: break
                }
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
                precondition(thread == .thread("th"))
                return answer
            }
            await rig.send("PermissionRequest", t3: false)!.value
            precondition(rig.alerts == (answer == false ? [] : [.approval(tool: "preview_act")]))
            precondition(rig.store.summary.waiting == (answer == false ? 0 : 1))
            rig.send("PostToolUse")
            precondition(rig.store.summary.waiting == 0)
        }

        // Shared Codex app-server hooks carry the T3 host bundle without a T3 thread header.
        for answer: Bool? in [false, true, nil] {
            let shared = Rig()
            shared.hostBundle = "com.t3tools.t3code"
            shared.send("PreToolUse", t3: false)
            var queries = 0
            shared.gate.hasPendingRequests = { lookup in
                precondition(lookup == .codex(sessionID: "s", turnID: "turn"))
                queries += 1
                return answer
            }
            await shared.send("PermissionRequest", tool: "mcp__t3_code__preview_evaluate", t3: false)!.value
            precondition(queries == 1)
            precondition(shared.store.summary.waiting == (answer == false ? 0 : 1))
            shared.send("PostToolUse", tool: "mcp__t3_code__preview_evaluate", t3: false)
            precondition(shared.store.summary.waiting == 0)
        }

        let parallel = Rig()
        parallel.hostBundle = "com.apple.Terminal"
        parallel.gate.hasPendingRequests = { _ in fatalError("A terminal session queried T3") }
        let pending = parallel.send("PermissionRequest", t3: false)!
        parallel.send("PostToolUse", id: "2", t3: false)
        parallel.send("Interrupt", session: "other")
        await pending.value
        precondition(parallel.alerts == [.approval(tool: "preview_act")])

        // The second call is auto-approved while the first still needs the user.
        let concurrent = Rig()
        concurrent.gate.hasPendingRequests = { _ in true }
        let manual = concurrent.send("PermissionRequest", id: "A")!
        let automatic = concurrent.send("PermissionRequest", id: "B")!
        concurrent.send("PostToolUse", id: "B")
        await manual.value
        await automatic.value
        precondition(concurrent.alerts == [.approval(tool: "preview_act")])
        concurrent.send("PostToolUse", id: "C")
        precondition(concurrent.store.summary.waiting == 1)
        concurrent.send("PostToolUse", id: "A")
        precondition(concurrent.store.summary.waiting == 0)

        // The parent finishing does not settle the turn while its child is active.
        let child = Rig()
        child.agent = .opencode
        child.send("session.execution.started", id: nil)
        child.send("session.created", id: nil, child: "sub")
        let sub = child.send("permission.asked", tool: "shell", id: nil, child: "sub")!
        child.send("session.execution.succeeded", id: nil)
        await sub.value
        precondition(child.alerts == [.approval(tool: "shell")] && child.finishes == 0)
        child.send("permission.replied", id: nil, child: "sub")
        precondition(child.store.summary.waiting == 0)

        let childQuestion = Rig()
        childQuestion.agent = .claudeCode
        let parent = childQuestion.send("PermissionRequest", tool: "Bash")!
        childQuestion.send("PermissionRequest", tool: "AskUserQuestion", child: "sub")
        await parent.value
        precondition(childQuestion.alerts == [.question])
        childQuestion.send("PostToolUse", tool: "Bash")
        precondition(childQuestion.store.summary.waiting == 1)
        childQuestion.send("PostToolUse", tool: "AskUserQuestion", child: "sub")
        precondition(childQuestion.store.summary.waiting == 0)

        let denied = Rig()
        denied.agent = .claudeCode
        denied.send("UserPromptSubmit")
        denied.now.addTimeInterval(20)
        let refusal = denied.send("PermissionRequest", tool: "Bash")!
        denied.send("Stop")
        await refusal.value
        precondition(denied.alerts.isEmpty && denied.finishes == 0)
        precondition(denied.store.sessions.values.first?.phase == .idle)

        let answered = Rig()
        answered.send("UserPromptSubmit")
        let quick = answered.send("PermissionRequest")!
        answered.send("PostToolUse")
        answered.send("Stop")
        await quick.value
        precondition(answered.alerts.isEmpty && answered.finishes == 1)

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
