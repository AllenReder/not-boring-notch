//
//  AgentEvent.swift
//  NotBoringNotch
//
//  What an agent's hook said, in the vocabulary the reducer works in. Each agent names its hooks
//  differently; `AgentAdapter` translates, and what is left is this.
//

import Foundation

enum AgentEvent: Equatable {
    case sessionStarted
    case promptSubmitted
    case toolStarted(name: String?, asksUser: Bool)
    case toolFinished(name: String?)
    case permissionRequested(tool: String?, asksUser: Bool)
    /// Claude's `Notification`: permission_prompt, elicitation_dialog.
    case needsAttention(AgentWait)
    /// Claude's `Notification(idle_prompt)`: the recovery signal after an Esc, which fires no Stop.
    case wentIdle
    case turnEnded(summary: String?, failed: Bool)
    /// Codex's `Interrupt`.
    case interrupted
    case sessionEnded
    /// A sub-agent began, or stopped. The envelope's `subagentID` says which.
    case subagentStarted
    case subagentStopped
}

/// An event with the facts the reducer needs about where it came from.
struct AgentEnvelope: Equatable {
    let agent: AgentKind
    let sessionID: String
    /// Set when the hook fired inside a sub-agent.
    let subagentID: String?
    let event: AgentEvent
    let cwd: String?
    /// Nil when the poster said nothing about where it runs (no T3 thread, no app, no terminal):
    /// a session already known keeps the host it has.
    let host: AgentHost?
    let pid: Int32?
    var turnID: String? = nil
    var toolUseID: String? = nil
    /// The turn stopped before the approval gate could present the request.
    var endedDuringApproval = false

    /// A parallel call may even have the same name. Fall back to names for agents without IDs.
    func finishesTool(subagent: String?, id: String?, name: String?) -> Bool {
        guard subagentID == subagent, case let .toolFinished(finished) = event else { return false }
        if let id, let toolUseID { return id == toolUseID }
        if let name, let finished { return name == finished }
        return true
    }

    var key: AgentSessionKey {
        AgentSessionKey(agent: agent, sessionID: sessionID)
    }
}
