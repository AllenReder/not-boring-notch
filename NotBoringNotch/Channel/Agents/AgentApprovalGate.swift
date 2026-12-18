//
//  AgentApprovalGate.swift
//  NotBoringNotch
//

import Foundation

/// A permission hook can precede automatic consent. Keep it out of both the session's
/// visible phase and the Inbox until there is reason to ask the user.
@MainActor
final class AgentApprovalGate {
    var hasPendingRequests: ((String) async -> Bool?)?
    private let delay: Duration
    private struct Pending {
        let request: AgentEnvelope
        let task: Task<Void, Never>
    }
    private var pending: [AgentSessionKey: Pending] = [:]

    init(delay: Duration = .milliseconds(500)) {
        self.delay = delay
    }

    /// Returns the deferred delivery, if any.
    @discardableResult
    func receive(_ envelope: AgentEnvelope, session: AgentSession?,
                 deliver: @escaping (AgentEnvelope) -> Void) -> Task<Void, Never>? {
        let key = envelope.key
        switch envelope.event {
        case .permissionRequested(_, false):
            break
        case .needsAttention(.approval):
            // Claude can repeat the permission hook as a notification.
            guard pending[key] == nil, session?.phase.wait == nil else { return nil }
        default:
            if let request = pending[key]?.request, envelope.endsApproval(request) {
                cancel(key)
            }
            deliver(envelope)
            return nil
        }

        cancel(key)
        let host = envelope.host ?? session?.host
        let task = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }

            // T3 can approve a Codex MCP call instantly, then spend seconds running it.
            // Query after the delay so T3 has received the request and short calls cost no CLI launch.
            var show = true
            if envelope.agent == .codex, case let .t3Code(threadID, _) = host {
                show = await self.hasPendingRequests?(threadID) != false
            }
            // A completion, replacement or shutdown can arrive while XPC is answering.
            guard !Task.isCancelled else { return }
            self.pending[key] = nil
            if show { deliver(envelope) }
        }
        pending[key] = Pending(request: envelope, task: task)
        return task
    }

    func cancel(_ key: AgentSessionKey) {
        pending.removeValue(forKey: key)?.task.cancel()
    }

    func cancelAll() {
        for entry in pending.values { entry.task.cancel() }
        pending.removeAll()
    }
}

private extension AgentEnvelope {
    func endsApproval(_ request: AgentEnvelope) -> Bool {
        if let subagentID { return subagentID == request.subagentID }
        switch event {
        case .promptSubmitted, .turnEnded, .interrupted, .sessionEnded, .wentIdle,
             .toolStarted(_, true), .permissionRequested(_, true), .needsAttention(.question):
            return true
        case let .toolFinished(name):
            // Another tool can finish in parallel, including a second call to the same tool.
            if let toolUseID, let requestedID = request.toolUseID { return toolUseID == requestedID }
            if case let .permissionRequested(tool?, _) = request.event, let name { return name == tool }
            return true
        default:
            return false
        }
    }
}
