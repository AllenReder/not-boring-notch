//
//  AgentApprovalGate.swift
//  NotBoringNotch
//

import Foundation

/// A permission hook can precede automatic consent. Keep it out of both the session's
/// visible phase and the Inbox until there is reason to ask the user.
@MainActor
final class AgentApprovalGate {
    enum T3Lookup: Equatable {
        case thread(String)
        case codex(sessionID: String, turnID: String?)
    }

    var hasPendingRequests: ((T3Lookup) async -> Bool?)?
    private let delay: Duration

    /// Distinct calls can ask for permission in the same session, even for the same tool.
    private struct Call: Hashable {
        let subagent: String?
        let id: String?
        let fallbackName: String?
    }
    private struct Pending {
        let tool: String?
        let task: Task<Void, Never>
    }
    private var pending: [AgentSessionKey: [Call: Pending]] = [:]

    init(delay: Duration = .milliseconds(500)) {
        self.delay = delay
    }

    /// Returns the deferred delivery, if any.
    @discardableResult
    func receive(_ envelope: AgentEnvelope, session: AgentSession?,
                 deliver: @escaping (AgentEnvelope) -> Void) -> Task<Void, Never>? {
        let key = envelope.key
        let tool: String?
        switch envelope.event {
        case let .permissionRequested(name, false):
            tool = name
        case let .needsAttention(.approval(name)):
            // Claude can repeat the permission hook as a notification.
            guard pending[key] == nil, session?.phase.wait == nil else { return nil }
            tool = name
        default:
            var event = envelope
            if pending[key] != nil { reconcile(&event, session: session) }
            deliver(event)
            return nil
        }

        let call = Call(subagent: envelope.subagentID, id: envelope.toolUseID,
                        fallbackName: envelope.toolUseID == nil ? tool : nil)
        pending[key]?[call]?.task.cancel()
        let host = envelope.host ?? session?.host
        let task = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }

            // T3 can approve a Codex MCP call instantly, then spend seconds running it.
            // Query after the delay so T3 has received the request and short calls cost no CLI launch.
            var show = true
            if envelope.agent == .codex {
                switch host {
                case let .t3Code(threadID, _):
                    show = await self.hasPendingRequests?(.thread(threadID)) != false
                case .app(AgentHost.t3CodeBundleID, _, _):
                    let lookup = T3Lookup.codex(sessionID: envelope.sessionID, turnID: envelope.turnID)
                    show = await self.hasPendingRequests?(lookup) != false
                default: break
                }
            }
            // A completion, replacement or shutdown can arrive while XPC is answering.
            guard !Task.isCancelled else { return }
            self.remove(call, from: key)
            if show { deliver(envelope) }
        }
        pending[key, default: [:]][call] = Pending(tool: tool, task: task)
        return task
    }

    private func reconcile(_ envelope: inout AgentEnvelope, session: AgentSession?) {
        let key = envelope.key
        switch (envelope.event, envelope.subagentID) {
        case (.permissionRequested(_, true), _), (.needsAttention(.question), _):
            // A question from any child is a question for the parent. Keep it in front.
            cancel(key)
        case (.toolFinished, _):
            cancel(key) { call, tool in
                envelope.finishesTool(subagent: call.subagent, id: call.id, name: tool)
            }
        case (_, let child?):
            // The child carrying on answers only its own requests.
            cancel(key) { call, _ in call.subagent == child }
        case let (.turnEnded(_, failed), nil):
            if session?.holdsTurnEnd(failed: failed) == true { return }
            // A refusal can stop a turn before the wait was visible. Preserve the reducer's
            // rule that stopping from a wait does not announce a successful finish.
            envelope.endedDuringApproval = true
            cancel(key)
        case (.promptSubmitted, nil), (.interrupted, nil), (.sessionEnded, nil),
             (.wentIdle, nil), (.toolStarted(_, true), nil):
            cancel(key)
        default:
            break
        }
    }

    private func remove(_ call: Call, from key: AgentSessionKey) {
        pending[key]?[call] = nil
        if pending[key]?.isEmpty == true { pending[key] = nil }
    }

    private func cancel(_ key: AgentSessionKey, matching matches: (Call, String?) -> Bool) {
        guard let requests = pending[key] else { return }
        for (call, entry) in requests where matches(call, entry.tool) {
            entry.task.cancel()
            remove(call, from: key)
        }
    }

    func cancel(_ key: AgentSessionKey) {
        pending.removeValue(forKey: key)?.values.forEach { $0.task.cancel() }
    }

    func cancelAll() {
        for key in pending.keys { cancel(key) }
    }
}
