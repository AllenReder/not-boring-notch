//
//  AgentReducerTests.swift
//  Tests
//
//  Standalone runner, discovered by scripts/run-tests.sh, which compiles it against the
//  sources declared below. The Tests folder is not part of an Xcode target, so each
//  runner is compiled on its own.
//
// SOURCES: NotBoringNotch/Channel/Agents/AgentSession.swift NotBoringNotch/Channel/Agents/AgentEvent.swift NotBoringNotch/Channel/Agents/AgentAdapter.swift NotBoringNotch/Channel/Agents/AgentReducer.swift NotBoringNotch/Channel/Agents/AgentStore.swift NotBoringNotch/Channel/Protocol/ChannelNotification.swift NotBoringNotch/Channel/Agents/AgentNotifications.swift
//
//  Hooks go in as the JSON an agent posts and come out as phases and effects, so the adapter
//  tables and the reducer are tested together, the way the app uses them. The two turn fixtures
//  (Tests/Fixtures/agents/claude-turn.jsonl, codex-turn.jsonl) are real hook payloads, from
//  Lookout (MIT, Tests/LookoutCoreTests/Fixtures).
//
//  Helper names are prefixed (`checkAgents*`) so they stay distinguishable from the
//  helpers in the other standalone runners in this folder.
//

import Foundation

func checkAgents(_ condition: Bool, _ message: String = "",
                 file: StaticString = #file, line: UInt = #line) {
    if !condition {
        print("❌ Assertion Failed: condition is false - \(message) at \(file):\(line)")
        exit(1)
    }
}

func checkAgents<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                               file: StaticString = #file, line: UInt = #line) {
    if actual != expected {
        print("❌ Assertion Failed: [\(actual)] != expected [\(expected)] - \(message) at \(file):\(line)")
        exit(1)
    }
}

// MARK: - Describing what happened

func agentsDescribe(_ effects: [AgentEffect]) -> [String] {
    effects.map { effect in
        switch effect {
        case let .turnFinished(_, summary, failed, duration):
            return "finished(\(summary ?? "-"),\(failed ? "failed" : "ok"),\(Int(duration))s)"
        case let .needsYou(_, wait):
            return "needs(\(agentsDescribe(wait)))"
        case .calmed:
            return "calmed"
        }
    }
}

func agentsDescribe(_ wait: AgentWait) -> String {
    switch wait {
    case let .approval(tool): return "approval:\(tool ?? "-")"
    case .question: return "question"
    }
}

func agentsDescribe(_ phase: AgentPhase) -> String {
    switch phase {
    case .idle: return "idle"
    case let .working(tool): return tool.map { "working:\($0)" } ?? "working"
    case let .waiting(wait): return "waiting:" + agentsDescribe(wait)
    }
}

// MARK: - A store, a clock, and hooks to feed them

struct AgentsRig {
    var store = AgentStore()
    var now = Date(timeIntervalSince1970: 1_000_000)
    var agent: AgentKind = .claudeCode
    var headers: [String: String] = [:]

    /// Sends a hook and returns what the app would be asked to do about it.
    @discardableResult
    mutating func send(_ name: String, session: String = "s1", after seconds: TimeInterval = 1,
                       _ fields: [String: Any] = [:]) -> [String] {
        now.addTimeInterval(seconds)
        guard let envelope = try! AgentAdapter.envelope(agent: agent, payload: Self.payload(name, session, fields),
                                                        headers: headers) else {
            return ["ignored"]
        }
        return agentsDescribe(store.apply(envelope, now: now))
    }

    static func payload(_ name: String, _ session: String, _ fields: [String: Any]) -> Data {
        var json = fields
        json["hook_event_name"] = name
        json["session_id"] = session
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func phase(_ session: String = "s1") -> String {
        let key = AgentSessionKey(agent: agent, sessionID: session)
        return store.sessions[key].map { agentsDescribe($0.phase) } ?? "gone"
    }
}

func agentsRig(_ agent: AgentKind = .claudeCode, headers: [String: String] = [:]) -> AgentsRig {
    var rig = AgentsRig()
    rig.agent = agent
    rig.headers = headers
    return rig
}

// MARK: - The tests

@main
struct AgentReducerTestsRunner {
    static func main() {
        testReplayingAClaudeTurn()
        testReplayingACodexTurn()
        testReplayingAPiTurn()
        testReplayingAPiTurnThatWaitsForApproval()
        testReplayingAnOpenCodeServer()
        testAnOpenCodeSubAgentTaskIsOneBanner()
        testAnOpenCodeInterruptEndsAnApprovalNobodyAnswered()
        testOpenCodeFormsThatAreNotQuestionsAreIgnored()
        testASubAgentOfOpenCodeAsksForApproval()
        testAPostWithNoPlaceKeepsTheHostTheSessionHas()
        testAPromptAfterAHeldTurnEndContinuesTheTurn()
        testHowAPiTurnEnds()
        testAPiPromptThatIsNotAConfirmIsAQuestion()
        testHooksTheTableDoesNotKnowAreIgnored()
        testPayloadsThatAreNotHooksAreRefused()
        testHeadersSayWhereTheSessionRuns()
        testATurnStartsWorkingAndEndsIdle()
        testAPermissionPromptSixSecondsLateIsTheSameWait()
        testAPermissionPromptAloneStillWaits()
        testAQuestionToolWaitsForAnAnswer()
        testAToolStartingDuringAWaitDoesNotEndIt()
        testFinishingAToolEndsTheWait()
        testIdlePromptRecoversABusySession()
        testAFailedToolIsStillWorking()
        testStopOnlyAnnouncesATurnThatWasWorking()
        testAFailedTurnIsAnnouncedAsFailed()
        testSubagentsLeaveTheirParentAlone()
        testASubagentsRequestNeedsTheUserAndItsAnswerEndsTheWait()
        testTheTurnIsNotOverWhileASubagentRuns()
        testACodexTurnWithASubagentEnds()
        testInterruptAndSessionEnd()
        testAnIdleSessionRemembersHowItsLastTurnEnded()
        testAgentsSharingAT3ThreadAreTwoSessions()
        testAT3SessionIsCalledByItsThreadsTitle()
        testThreadTitlesAreAskedForOnceAndAgainOnlyWhileInATurn()
        testTurnDurationIsMeasured()
        testTheSummaryCountsWhatIsActive()
        testEachKindHasOneRowThatHoldsItsMark()
        testSweepRemovesWhatHasExited()
        testASweepJudgesOnlyThePidsItAskedAbout()
        testSweepSettlesAWorkingSessionThatWentQuiet()
        testSweepRemovesAnIdleSessionThatHasNoProcessAndWentQuiet()
        print("✅ AgentReducerTests: all passed")
    }

    // MARK: Replaying real turns

    static func fixture(_ name: String, in folder: String = "agents") -> [Data] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(folder)/\(name)")
        let text = try! String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").map { Data($0.utf8) }
    }

    static func replay(_ agent: AgentKind, _ name: String, tool: String) {
        var rig = agentsRig(agent)
        var phases: [String] = []
        var effects: [[String]] = []
        for line in fixture(name) {
            rig.now.addTimeInterval(2)
            let envelope = try! AgentAdapter.envelope(agent: agent, payload: line, headers: [:])!
            effects.append(agentsDescribe(rig.store.apply(envelope, now: rig.now)))
            phases.append(rig.phase(envelope.sessionID))
        }
        checkAgents(phases, ["idle", "working", "working:\(tool)", "working", "idle", "gone"],
                    "\(name): the phase after each hook")
        checkAgents(effects, [[], ["calmed"], [], [], ["finished(done,ok,6s)"], ["calmed"]],
                    "\(name): only the end of the turn is announced")
        checkAgents(rig.store.summary.isEmpty, "\(name): nothing is left running")
    }

    static func testReplayingAClaudeTurn() { replay(.claudeCode, "claude-turn.jsonl", tool: "Bash") }

    static func testReplayingACodexTurn() { replay(.codex, "codex-turn.jsonl", tool: "Bash") }

    static func testReplayingAPiTurn() { replay(.pi, "pi-turn.jsonl", tool: "bash") }

    /// Recorded with T3 Code's own pi extension asking for approval. pi starts the tool, then
    /// asks, so the wait sits inside the tool.
    static func testReplayingAPiTurnThatWaitsForApproval() {
        var rig = agentsRig(.pi)
        var phases: [String] = []
        var effects: [[String]] = []
        for line in fixture("pi-approval-turn.jsonl") {
            rig.now.addTimeInterval(2)
            let envelope = try! AgentAdapter.envelope(agent: .pi, payload: line, headers: [:])!
            effects.append(agentsDescribe(rig.store.apply(envelope, now: rig.now)))
            phases.append(rig.phase(envelope.sessionID))
        }
        checkAgents(phases, ["idle", "working", "working:bash", "waiting:approval:bash", "working", "working", "idle", "gone"],
                    "the phase after each event")
        checkAgents(effects, [[], ["calmed"], [], ["needs(approval:bash)"], ["calmed"], [], ["finished(done,ok,10s)"], ["calmed"]],
                    "the wait is announced and taken back once answered")
    }

    static func testHowAPiTurnEnds() {
        var aborted = agentsRig(.pi)
        aborted.send("agent_start")
        checkAgents(aborted.send("agent_settled", ["aborted": true, "stop_reason": "aborted"]), ["calmed"],
                    "Escape is not a turn finishing")
        checkAgents(aborted.phase(), "idle")

        var failed = agentsRig(.pi)
        failed.send("agent_start")
        checkAgents(failed.send("agent_settled", after: 5, ["aborted": false, "stop_reason": "error",
                                                            "error": "429 rate limited", "last_assistant_message": ""]),
                    ["finished(429 rate limited,failed,5s)"], "an error is a failed turn, and says why")

        var done = agentsRig(.pi)
        done.send("agent_start")
        checkAgents(done.send("agent_settled", after: 3, ["aborted": false, "stop_reason": "stop",
                                                          "last_assistant_message": "Fixed it.\n\nDetails follow."]),
                    ["finished(Fixed it.,ok,3s)"], "the first line of the reply is the banner's body")
    }

    static func testAPiPromptThatIsNotAConfirmIsAQuestion() {
        var rig = agentsRig(.pi)
        rig.send("agent_start")
        checkAgents(rig.send("ui_prompt_start", ["prompt_kind": "select"]), ["needs(question)"], "a choice to make")
        checkAgents(rig.send("ui_prompt_end", ["prompt_kind": "select"]), ["calmed"], "answered")
        checkAgents(rig.phase(), "working")
        checkAgents(rig.send("UserPromptSubmit"), ["ignored"], "pi does not speak Claude's names")
    }

    // MARK: OpenCode

    /// What the plugin posted while real OpenCode 2.3.2 ran (Tests/Fixtures/opencode/serve-posted.jsonl;
    /// Tests/OpenCodePluginTests.swift keeps it what the plugin really posts for the capture). One
    /// line per post: the event, whose it is (`root`, or the sub-agent under it), the root session's
    /// phase after it, and what the app is asked to do.
    static func replayOpenCode(_ posts: [Data], after seconds: TimeInterval = 2) -> [String] {
        var rig = agentsRig(.opencode)
        var lines: [String] = []
        for post in posts {
            rig.now.addTimeInterval(seconds)
            let json = try! JSONSerialization.jsonObject(with: post) as! [String: Any]
            let envelope = try! AgentAdapter.envelope(agent: .opencode, payload: post, headers: [:])!
            let effects = agentsDescribe(rig.store.apply(envelope, now: rig.now))
            let whose = envelope.subagentID == nil ? "root" : "child"
            lines.append("\(json["hook_event_name"]!) \(whose) -> \(rig.phase(envelope.sessionID)) \(effects)")
        }
        return lines
    }

    static func testReplayingAnOpenCodeServer() {
        let lines = replayOpenCode(fixture("serve-posted.jsonl", in: "opencode"))
        let expected = [
            // A turn that reads a file.
            "session.execution.started root -> working [\"calmed\"]",
            "tool.execute.before root -> working:read []",
            "tool.execute.after root -> working []",
            "session.execution.succeeded root -> idle [\"finished(hello,ok,6s)\"]",
            // A shell command that asks for approval, and is allowed.
            "session.execution.started root -> working [\"calmed\"]",
            "tool.execute.before root -> working:shell []",
            "permission.asked root -> waiting:approval:shell [\"needs(approval:shell)\"]",
            "permission.replied root -> working [\"calmed\"]",
            "tool.execute.after root -> working []",
            "session.execution.succeeded root -> idle [\"finished(nbn-perm-test,ok,10s)\"]",
            // The question tool: the wait begins with the tool, and the form is the same wait.
            "session.execution.started root -> working [\"calmed\"]",
            "tool.execute.before root -> waiting:question [\"needs(question)\"]",
            "form.created root -> waiting:question []",
            "tool.execute.after root -> working [\"calmed\"]",
            "form.replied root -> working []",
            "session.execution.succeeded root -> idle [\"finished(Option B,ok,10s)\"]",
            // A background sub-agent: the root's turn ends first, and again when the child reports.
            "session.execution.started root -> working [\"calmed\"]",
            "tool.execute.before root -> working:subagent []",
            "tool.execute.after root -> working []",
            "session.created child -> working []",
            "session.execution.started child -> working []",
            "tool.execute.before child -> working []",
            "tool.execute.after child -> working []",
            "session.execution.succeeded root -> working []",
            "session.execution.succeeded child -> working []",
            "session.execution.started root -> working [\"calmed\"]",
            "session.execution.succeeded root -> idle [\"finished(The explore agent reported that README.md contains one line: \\\"hello\\\".,ok,20s)\"]",
            // Escape while the approval waits: nothing answers it.
            "session.execution.started root -> working [\"calmed\"]",
            "tool.execute.before root -> working:shell []",
            "permission.asked root -> waiting:approval:shell [\"needs(approval:shell)\"]",
            "tool.execute.after root -> working [\"calmed\"]",
            "session.execution.interrupted root -> idle [\"calmed\"]",
            // A session whose model does not exist.
            "session.created root -> idle []",
            "session.execution.started root -> working [\"calmed\"]",
            "session.execution.failed root -> idle [\"finished(Model unavailable: magpie/no-such-model-xyz,failed,2s)\"]",
            // Two directories, two sessions running at once.
            "session.execution.started root -> working [\"calmed\"]",
            "session.execution.started root -> working [\"calmed\"]",
            "session.execution.succeeded root -> idle [\"finished(two,ok,4s)\"]",
            "session.execution.succeeded root -> idle [\"finished(one,ok,4s)\"]",
            "session.deleted root -> gone [\"calmed\"]",
        ]
        checkAgents(lines.count, expected.count, "one line per post")
        for (index, line) in lines.enumerated() {
            checkAgents(line, expected[index], "post \(index)")
        }
    }

    /// The sub-agent task is one turn to the user: one banner, when the answer comes back, and
    /// timed from the first prompt.
    static func testAnOpenCodeSubAgentTaskIsOneBanner() {
        let lines = replayOpenCode(fixture("serve-posted.jsonl", in: "opencode"))
        let task = lines[16...26]
        checkAgents(task.filter { $0.contains("finished(") }.count, 1, "one banner for the whole task")
        checkAgents(task.last?.hasSuffix(",ok,20s)\"]") == true, "at the end, timed from the prompt: \(task.last ?? "")")
        checkAgents(task[23], "session.execution.succeeded root -> working []", "the root's first end is not the task's")
        checkAgents(task[24], "session.execution.succeeded child -> working []", "nor is the sub-agent's")

        var rig = agentsRig(.opencode)
        rig.send("session.execution.started")
        rig.send("session.created", ["agent_id": "child-1"])
        rig.send("session.created", ["agent_id": "child-2"])
        rig.send("session.execution.succeeded", ["last_assistant_message": "Launched both."])
        checkAgents(rig.send("session.execution.failed", ["agent_id": "child-1", "error": "boom"]), [],
                    "a sub-agent that fails ends only itself")
        checkAgents(rig.send("session.execution.interrupted", ["agent_id": "child-2"]), [],
                    "and one that is interrupted")
        checkAgents(rig.store.sessions.values.first?.subagents.isEmpty, true, "both are done")
        rig.send("session.execution.started", after: 20)
        checkAgents(rig.send("session.execution.succeeded", after: 3, ["last_assistant_message": "Both reported."]),
                    ["finished(Both reported.,ok,28s)"], "and the root's next end is the banner")
    }

    static func testAnOpenCodeInterruptEndsAnApprovalNobodyAnswered() {
        var rig = agentsRig(.opencode)
        rig.send("session.execution.started")
        rig.send("permission.asked", ["tool_name": "shell"])
        checkAgents(rig.phase(), "waiting:approval:shell")
        checkAgents(rig.send("session.execution.interrupted"), ["calmed"], "the notification is taken back")
        checkAgents(rig.phase(), "idle", "and the session is free")
    }

    static func testOpenCodeFormsThatAreNotQuestionsAreIgnored() {
        var rig = agentsRig(.opencode)
        rig.send("session.execution.started")
        checkAgents(rig.send("form.created"), ["ignored"], "a form that is not a question is not the user's turn")
        checkAgents(rig.phase(), "working")
        checkAgents(rig.send("form.created", ["form_kind": "question"]), ["needs(question)"], "a question is")
        checkAgents(rig.send("form.cancelled"), ["calmed"], "and cancelling it ends the wait")
    }

    static func testASubAgentOfOpenCodeAsksForApproval() {
        var rig = agentsRig(.opencode)
        rig.send("session.execution.started")
        rig.send("session.created", ["agent_id": "child"])
        checkAgents(rig.send("permission.asked", ["agent_id": "child", "tool_name": "shell"]), ["needs(approval:shell)"],
                    "the user is needed whoever asked")
        checkAgents(rig.send("permission.replied", ["agent_id": "child"]), ["calmed"], "and the child carrying on ends the wait")
        checkAgents(rig.phase(), "working")
    }

    /// OpenCode's shared service posts no host at all. It must not erase the one Unit 2's TUI
    /// companion attached, or the T3 thread a session was found in.
    static func testAPostWithNoPlaceKeepsTheHostTheSessionHas() {
        var rig = agentsRig(.opencode, headers: ["X-Agent-T3-Thread": "th-1", "X-Agent-T3-Environment": "env-1"])
        rig.send("session.execution.started")
        rig.headers = [:]
        rig.send("tool.execute.before", ["tool_name": "read"])
        let key = AgentSessionKey(agent: .opencode, sessionID: "s1")
        checkAgents(rig.store.sessions[key]?.host, .t3Code(threadID: "th-1", environmentID: "env-1"), "the host stays")
        checkAgents(rig.store.sessions[key]?.t3ThreadID, "th-1", "and so does the thread")

        var first = agentsRig(.opencode)
        first.send("session.execution.started")
        checkAgents(first.store.sessions[key]?.host, AgentHost.unknown, "a session never told where it runs is nowhere in particular")

        var pid = agentsRig(.opencode, headers: ["X-Agent-Pid": "100"])
        pid.send("session.execution.started")
        pid.headers = [:]
        pid.send("tool.execute.before", ["tool_name": "read"])
        checkAgents(pid.store.pids, [100], "nor does a post without a pid forget the process")
    }

    static func testAPromptAfterAHeldTurnEndContinuesTheTurn() {
        var rig = agentsRig(.opencode)
        rig.send("session.execution.started")
        rig.send("session.created", ["agent_id": "child"])
        rig.send("session.execution.succeeded", after: 10)
        rig.send("session.execution.succeeded", after: 10, ["agent_id": "child"])
        checkAgents(rig.send("session.execution.started", after: 1), ["calmed"])
        checkAgents(rig.send("session.execution.succeeded", after: 2, ["last_assistant_message": "Done."]),
                    ["finished(Done.,ok,24s)"], "the user has waited since the first prompt")

        var again = agentsRig(.opencode)
        again.send("session.execution.started")
        again.send("session.execution.succeeded", after: 10)
        again.send("session.execution.started", after: 100)
        checkAgents(again.send("session.execution.succeeded", after: 2), ["finished(-,ok,2s)"],
                    "but a prompt after a turn that ended is a new turn")

        var steering = agentsRig(.opencode)
        steering.send("session.execution.started")
        steering.send("session.execution.started", after: 30)
        checkAgents(steering.send("session.execution.succeeded", after: 2), ["finished(-,ok,2s)"],
                    "and a prompt in the middle of a turn restarts it, as for the other agents")
    }

    // MARK: The adapter

    static func testHooksTheTableDoesNotKnowAreIgnored() {
        var rig = agentsRig()
        checkAgents(rig.send("PreCompact"), ["ignored"], "a hook nobody registered for")
        // Claude's fleet-view watcher says these about some other agent. Acting on them would mark
        // this session free, or blocked, because a different one changed.
        checkAgents(rig.send("Notification", ["notification_type": "agent_completed"]), ["ignored"],
                    "agent_completed is about another session")
        checkAgents(rig.send("Notification", ["notification_type": "agent_needs_input"]), ["ignored"],
                    "agent_needs_input is about another session")
        checkAgents(rig.send("Notification", ["notification_type": "auth_success"]), ["ignored"],
                    "a subtype the table does not list")
        checkAgents(rig.send("Notification"), ["ignored"], "a notification with no subtype")
        checkAgents(rig.phase(), "gone", "none of them created a session")

        var codex = agentsRig(.codex)
        checkAgents(codex.send("Notification", ["notification_type": "permission_prompt"]), ["ignored"],
                    "Codex has no Notification hook")
        checkAgents(codex.send("StopFailure"), ["ignored"], "nor StopFailure")
    }

    static func testPayloadsThatAreNotHooksAreRefused() {
        func refusal(_ data: Data) -> AgentAdapterError? {
            do {
                _ = try AgentAdapter.envelope(agent: .claudeCode, payload: data, headers: [:])
                return nil
            } catch {
                return error as? AgentAdapterError
            }
        }
        checkAgents(refusal(Data("{ not json".utf8)), .malformed, "not JSON")
        checkAgents(refusal(Data("[1,2]".utf8)), .malformed, "JSON that is not an object")
        checkAgents(refusal(Data(#"{"hook_event_name":"Stop"}"#.utf8)), .missingSessionID,
                    "a hook without its session")
        checkAgents(refusal(Data(#"{"hook_event_name":"Stop","session_id":""}"#.utf8)), .missingSessionID,
                    "an empty session id")
    }

    static func testHeadersSayWhereTheSessionRuns() {
        func host(_ headers: [String: String]) -> AgentHost? {
            try! AgentAdapter.envelope(agent: .claudeCode, payload: AgentsRig.payload("Stop", "s1", [:]),
                                       headers: headers)!.host
        }
        checkAgents(host(["X-Agent-T3-Thread": "th-1", "X-Agent-T3-Environment": "env-1", "X-Agent-Host-Bundle": "com.t3tools.t3code"]),
                    .t3Code(threadID: "th-1", environmentID: "env-1"), "a T3 thread, whatever app hosts it")
        checkAgents(host(["x-agent-t3-thread": "th-1"]), .t3Code(threadID: "th-1", environmentID: nil),
                    "a T3 thread whose environment could not be read; header names are case-insensitive")
        checkAgents(host(["X-Agent-Host-Bundle": "com.mitchellh.ghostty", "X-Agent-Term-Program": "ghostty", "X-Agent-Tmux-Pane": "%3"]),
                    .app(bundleID: "com.mitchellh.ghostty", termProgram: "ghostty", tmuxPane: "%3"), "a terminal")
        checkAgents(host(["X-Agent-T3-Thread": "", "X-Agent-Host-Bundle": ""]), nil, "empty values are absent values")
        checkAgents(host(["X-Agent-Term-Program": "ghostty"]), .app(bundleID: nil, termProgram: "ghostty", tmuxPane: nil),
                    "any one fact names a place")
        checkAgents(host([:]), nil, "no headers at all name no place")

        func pid(_ value: String) -> Int32? {
            try! AgentAdapter.envelope(agent: .codex, payload: AgentsRig.payload("Stop", "s1", [:]),
                                       headers: ["X-Agent-Pid": value])!.pid
        }
        checkAgents(pid("4242"), 4242, "the agent's pid")
        checkAgents(pid("abc"), nil, "a pid that is not a number")
        checkAgents(pid("0"), nil, "pid 0 is nobody")
        checkAgents(pid("-5"), nil, "nor is a negative one")

        let envelope = try! AgentAdapter.envelope(
            agent: .claudeCode, payload: AgentsRig.payload("Stop", "s1", ["cwd": "/Users/dev/project", "agent_id": "sub-1"]),
            headers: [:])!
        checkAgents(envelope.cwd, "/Users/dev/project", "the working directory")
        checkAgents(envelope.subagentID, "sub-1", "a hook that fired inside a sub-agent says so")
        checkAgents(envelope.key.raw, "claude-code:s1", "outside T3 the key is the agent and its session id")
        let t3 = try! AgentAdapter.envelope(agent: .codex, payload: AgentsRig.payload("Stop", "s9", [:]),
                                            headers: ["X-Agent-T3-Thread": "th-7"])!
        checkAgents(t3.key.raw, "codex:s9", "inside T3 too: the thread is where it runs, not who it is")

        func summary(_ fields: [String: Any]) -> String? {
            let e = try! AgentAdapter.envelope(agent: .claudeCode, payload: AgentsRig.payload("Stop", "s1", fields), headers: [:])!
            if case let .turnEnded(summary, _) = e.event { return summary }
            return nil
        }
        checkAgents(summary(["last_assistant_message": "Fixed it.\nMore detail below."]), "Fixed it.",
                    "the summary is the first line")
        checkAgents(summary(["last_assistant_message": "\n\n  Hello  \nbye"]), "Hello", "leading blank lines do not count")
        checkAgents(summary([:]), nil, "no message, no summary")
        checkAgents(summary(["last_assistant_message": ""]), nil, "an empty message, no summary")
    }

    // MARK: The reducer

    static func testATurnStartsWorkingAndEndsIdle() {
        var rig = agentsRig()
        checkAgents(rig.send("SessionStart"), [], "a session starting says nothing")
        checkAgents(rig.phase(), "idle")
        rig.send("SessionStart")
        checkAgents(rig.phase(), "idle", "starting again changes nothing")

        rig.send("UserPromptSubmit")
        checkAgents(rig.phase(), "working")
        rig.send("SessionStart")
        checkAgents(rig.phase(), "working", "a SessionStart (after /compact, say) does not end a turn")
        rig.send("PreToolUse", ["tool_name": "Edit"])
        checkAgents(rig.phase(), "working:Edit", "the tool at work")
        rig.send("PostToolUse", ["tool_name": "Edit"])
        checkAgents(rig.phase(), "working", "the tool is done")
    }

    static func testAPermissionPromptSixSecondsLateIsTheSameWait() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PreToolUse", ["tool_name": "Bash"])
        checkAgents(rig.send("PermissionRequest", ["tool_name": "Bash"]), ["needs(approval:Bash)"],
                    "the request asks the user")
        checkAgents(rig.phase(), "waiting:approval:Bash")
        checkAgents(rig.send("Notification", after: 6, ["notification_type": "permission_prompt"]), [],
                    "the same fact six seconds later neither notifies again nor changes the wait")
        checkAgents(rig.phase(), "waiting:approval:Bash", "and does not forget which tool")
        checkAgents(rig.send("Notification", ["notification_type": "elicitation_dialog"]), [],
                    "nor does any other notification while it waits")
        checkAgents(rig.phase(), "waiting:approval:Bash")
    }

    static func testAPermissionPromptAloneStillWaits() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        checkAgents(rig.send("Notification", ["notification_type": "permission_prompt"]), ["needs(approval:-)"],
                    "with no request before it, the prompt is news")
        checkAgents(rig.phase(), "waiting:approval:-")

        var dialog = agentsRig()
        dialog.send("UserPromptSubmit")
        checkAgents(dialog.send("Notification", ["notification_type": "elicitation_dialog"]), ["needs(question)"],
                    "an elicitation dialog is a question")
        checkAgents(dialog.phase(), "waiting:question")
    }

    static func testAQuestionToolWaitsForAnAnswer() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        checkAgents(rig.send("PreToolUse", ["tool_name": "AskUserQuestion"]), ["needs(question)"],
                    "the call is the question, not a command awaiting consent")
        checkAgents(rig.phase(), "waiting:question")
        checkAgents(rig.send("PermissionRequest", after: 0.003, ["tool_name": "AskUserQuestion"]), [],
                    "the permission request that follows it is the same wait")
        checkAgents(rig.phase(), "waiting:question")

        var plan = agentsRig()
        plan.send("UserPromptSubmit")
        checkAgents(plan.send("PermissionRequest", ["tool_name": "ExitPlanMode"]), ["needs(question)"],
                    "a plan to review is asked as a question")

        var codex = agentsRig(.codex)
        codex.send("UserPromptSubmit")
        checkAgents(codex.send("PreToolUse", ["tool_name": "request_user_input"]), ["needs(question)"],
                    "Codex's question tool")
        var other = agentsRig(.codex)
        other.send("UserPromptSubmit")
        checkAgents(other.send("PreToolUse", ["tool_name": "AskUserQuestion"]), [],
                    "each agent's table lists its own question tools")
    }

    static func testAToolStartingDuringAWaitDoesNotEndIt() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(rig.send("PreToolUse", ["tool_name": "Read"]), [], "another tool starting says nothing new")
        checkAgents(rig.phase(), "waiting:approval:Bash", "the session is still waiting for consent")
        checkAgents(rig.send("PostToolUse", ["tool_name": "Read"]), [], "nor does it finishing, run alongside")
        checkAgents(rig.phase(), "waiting:approval:Bash")
        checkAgents(rig.send("PostToolUse", ["tool_name": "Bash"]), ["calmed"], "the tool waited on finishing does")

        var unnamed = agentsRig()
        unnamed.send("UserPromptSubmit")
        unnamed.send("Notification", ["notification_type": "permission_prompt"])
        checkAgents(unnamed.send("PostToolUse", ["tool_name": "Read"]), ["calmed"],
                    "a wait that never said which tool ends with any tool finishing")
    }

    static func testFinishingAToolEndsTheWait() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(rig.send("PostToolUse", ["tool_name": "Bash"]), ["calmed"],
                    "approved in the terminal: the notification is taken back")
        checkAgents(rig.phase(), "working")
        checkAgents(rig.send("PostToolUse", ["tool_name": "Read"]), [], "a tool finishing outside a wait calms nothing")
    }

    static func testIdlePromptRecoversABusySession() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PreToolUse", ["tool_name": "Bash"])
        checkAgents(rig.send("Notification", after: 60, ["notification_type": "idle_prompt"]), ["calmed"],
                    "an Esc fires no Stop; the idle prompt is how the session is known to be free, and it is not news")
        checkAgents(rig.phase(), "idle")
        checkAgents(rig.send("Notification", ["notification_type": "idle_prompt"]), [], "from idle it changes nothing")
        checkAgents(rig.phase(), "idle")

        var waiting = agentsRig()
        waiting.send("UserPromptSubmit")
        waiting.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(waiting.send("Notification", after: 60, ["notification_type": "idle_prompt"]), ["calmed"],
                    "Claude is idle only with no dialog up: the prompt was dismissed, and its banner goes")
        checkAgents(waiting.phase(), "idle")
    }

    static func testAFailedToolIsStillWorking() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PreToolUse", ["tool_name": "Bash"])
        checkAgents(rig.send("PostToolUseFailure", ["tool_name": "Bash"]), [], "a failing command is not news")
        checkAgents(rig.phase(), "working", "the turn goes on")
    }

    static func testStopOnlyAnnouncesATurnThatWasWorking() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        checkAgents(rig.send("Stop", after: 20, ["last_assistant_message": "All done"]), ["finished(All done,ok,20s)"],
                    "a turn that was working is announced")
        checkAgents(rig.phase(), "idle")
        checkAgents(rig.send("Stop"), [], "a second Stop announces nothing")

        var recovered = agentsRig()
        recovered.send("UserPromptSubmit")
        recovered.send("Notification", ["notification_type": "idle_prompt"])
        checkAgents(recovered.send("Stop"), [], "nor does one after the idle prompt already settled the turn")

        var denied = agentsRig()
        denied.send("UserPromptSubmit")
        denied.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(denied.send("Stop"), ["calmed"],
                    "the user refused: no announcement, and the request's notification is taken back")
        checkAgents(denied.phase(), "idle")

        var fresh = agentsRig()
        checkAgents(fresh.send("Stop"), [], "a Stop from a session the notch never saw start")
        checkAgents(fresh.phase(), "idle")
    }

    static func testAFailedTurnIsAnnouncedAsFailed() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        checkAgents(rig.send("StopFailure", after: 15, ["error": "rate_limit", "last_assistant_message": "API Error: rate limited"]),
                    ["finished(API Error: rate limited,failed,15s)"], "a failed turn")
        checkAgents(rig.phase(), "idle")

        var bare = agentsRig()
        bare.send("UserPromptSubmit")
        checkAgents(bare.send("StopFailure", ["error": "rate_limit"]), ["finished(rate_limit,failed,1s)"],
                    "with no message, the error says why")
    }

    static func testSubagentsLeaveTheirParentAlone() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PreToolUse", ["tool_name": "Task"])
        checkAgents(rig.send("PreToolUse", ["tool_name": "Grep", "agent_id": "sub-1"]), [], "a sub-agent's tool")
        checkAgents(rig.phase(), "working:Task", "does not change what the parent is doing")
        checkAgents(rig.send("PostToolUse", ["tool_name": "Grep", "agent_id": "sub-1"]), [], "or finish the parent's")
        checkAgents(rig.phase(), "working:Task")

        rig.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(rig.send("PostToolUse", ["tool_name": "Grep", "agent_id": "sub-1"]), [],
                    "a sub-agent carrying on does not answer the parent's own wait")
        checkAgents(rig.phase(), "waiting:approval:Bash")

        var other = agentsRig()
        other.send("UserPromptSubmit")
        other.send("PreToolUse", ["tool_name": "Read", "agent_id": "sub-1"])
        checkAgents(other.send("Stop", ["agent_id": "sub-1"]), [], "a sub-agent's Stop is not the parent's")
        checkAgents(other.phase(), "working")
    }

    static func testASubagentsRequestNeedsTheUserAndItsAnswerEndsTheWait() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PreToolUse", ["tool_name": "Bash", "agent_id": "sub-1"])
        checkAgents(rig.send("PermissionRequest", ["tool_name": "Bash", "agent_id": "sub-1"]), ["needs(approval:Bash)"],
                    "a sub-agent's permission request needs the user as much as the parent's")
        checkAgents(rig.phase(), "waiting:approval:Bash")
        checkAgents(rig.send("Notification", ["notification_type": "permission_prompt", "agent_id": "sub-1"]), [],
                    "and its notification is the same wait")

        checkAgents(rig.send("PostToolUse", ["tool_name": "Bash", "agent_id": "sub-2"]), [],
                    "a different sub-agent working says nothing about it")
        checkAgents(rig.phase(), "waiting:approval:Bash")
        checkAgents(rig.send("PostToolUse", ["tool_name": "Bash", "agent_id": "sub-1"]), ["calmed"],
                    "the sub-agent carries on, so it was answered")
        checkAgents(rig.phase(), "working")
    }

    static func testTheTurnIsNotOverWhileASubagentRuns() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("SubagentStart", ["agent_id": "sub-1", "agent_type": "Explore"])
        checkAgents(rig.send("Stop", after: 30), [], "the parent stopped while a sub-agent goes on")
        checkAgents(rig.phase(), "working", "so it is still working")
        checkAgents(rig.send("SubagentStop", ["agent_id": "sub-1"]), [], "the sub-agent finishing is not a turn ending")
        checkAgents(rig.phase(), "working")
        checkAgents(rig.send("Stop", after: 5, ["last_assistant_message": "Report"]), ["finished(Report,ok,37s)"],
                    "the next Stop, with nothing left running, ends it")
        checkAgents(rig.phase(), "idle")

        var next = agentsRig()
        next.send("UserPromptSubmit")
        next.send("PreToolUse", ["tool_name": "Read", "agent_id": "sub-1"])
        next.send("UserPromptSubmit")
        checkAgents(next.send("Stop"), ["finished(-,ok,1s)"], "a new prompt forgets the sub-agents of the old turn")

        var failed = agentsRig()
        failed.send("UserPromptSubmit")
        failed.send("PreToolUse", ["tool_name": "Read", "agent_id": "sub-1"])
        checkAgents(failed.send("StopFailure", ["error": "server_error"]), ["finished(server_error,failed,2s)"],
                    "a turn that failed is over, whatever else is running")
        checkAgents(failed.phase(), "idle")
    }

    static func testACodexTurnWithASubagentEnds() {
        // Codex's Stop carries no agent_id, so only its SubagentStop takes the sub-agent away.
        var rig = agentsRig(.codex)
        rig.send("UserPromptSubmit")
        rig.send("SubagentStart", ["agent_id": "sub-1"])
        rig.send("PreToolUse", ["tool_name": "Bash", "agent_id": "sub-1"])
        rig.send("PostToolUse", ["tool_name": "Bash", "agent_id": "sub-1"])
        checkAgents(rig.send("SubagentStop", ["agent_id": "sub-1"]), [], "the sub-agent finishing is not a turn ending")
        checkAgents(rig.send("Stop", after: 4), ["finished(-,ok,8s)"], "the parent's Stop ends the turn")
        checkAgents(rig.phase(), "idle")
    }

    static func testAnIdleSessionRemembersHowItsLastTurnEnded() {
        var rig = agentsRig()
        var lastTurn: AgentTurnOutcome? { rig.store.sessions.values.first?.lastTurn }
        rig.send("SessionStart")
        checkAgents(lastTurn, nil, "no turn yet")
        rig.send("UserPromptSubmit")
        rig.send("Stop")
        checkAgents(lastTurn, .finished, "a turn that finished")
        rig.send("Stop")
        checkAgents(lastTurn, .finished, "a stray Stop changes nothing")
        rig.send("UserPromptSubmit")
        checkAgents(lastTurn, nil, "a new turn forgets the old one")
        rig.send("StopFailure", ["error": "rate_limit"])
        checkAgents(lastTurn, .failed, "a turn that failed")
        rig.send("UserPromptSubmit")
        rig.send("PermissionRequest", ["tool_name": "Bash"])
        rig.send("Stop")
        checkAgents(lastTurn, .finished, "a turn that ended while waiting still ended")

        var codex = agentsRig(.codex)
        codex.send("UserPromptSubmit")
        codex.send("Interrupt")
        checkAgents(codex.store.sessions.values.first?.lastTurn, nil, "an interrupted turn did not end")
    }

    static func testInterruptAndSessionEnd() {
        var rig = agentsRig(.codex)
        rig.send("UserPromptSubmit")
        rig.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(rig.send("Interrupt"), ["calmed"], "an interrupt is not a turn finishing")
        checkAgents(rig.phase(), "idle")

        rig.send("UserPromptSubmit")
        checkAgents(rig.send("SessionEnd"), ["calmed"], "the session ended")
        checkAgents(rig.phase(), "gone", "and the notch forgets it")
        checkAgents(rig.send("SessionEnd"), ["calmed"], "ending what is already gone is harmless")

        var again = agentsRig()
        again.send("UserPromptSubmit")
        checkAgents(again.send("UserPromptSubmit"), ["calmed"], "a prompt withdraws any request left over from before a restart")
    }

    static func testAT3SessionIsCalledByItsThreadsTitle() {
        var rig = agentsRig(.claudeCode, headers: ["X-Agent-T3-Thread": "th-1"])
        rig.send("UserPromptSubmit", ["cwd": "/Users/dev/notch-channel-v2"])
        var session: AgentSession { rig.store.sessions[AgentSessionKey(agent: .claudeCode, sessionID: "s1")]! }
        checkAgents(session.title, "notch-channel-v2", "before T3 Code has said, the folder")
        checkAgents(session.titleDetail, nil, "with nothing after it")

        rig.store.setThreadTitles(["th-1": "Agent通知功能", "th-other": "Elsewhere"])
        checkAgents(session.title, "Agent通知功能", "then the thread's title")
        checkAgents(session.titleDetail, "notch-channel-v2", "with the folder after it")

        rig.agent = .codex
        rig.send("UserPromptSubmit", session: "codex-1", ["cwd": "/Users/dev/notch-channel-v2"])
        checkAgents(rig.store.sessions[AgentSessionKey(agent: .codex, sessionID: "codex-1")]?.title, "Agent通知功能",
                    "a session that joins the thread later is named at once")

        var plain = agentsRig()
        plain.send("UserPromptSubmit", ["cwd": "/Users/dev/api"])
        plain.store.setThreadTitles(["th-1": "Agent通知功能"])
        let outside = plain.store.sessions.values.first!
        checkAgents(outside.title, "api", "outside T3 the folder, as before")
        checkAgents(outside.titleDetail, nil)
    }

    static func testThreadTitlesAreAskedForOnceAndAgainOnlyWhileInATurn() {
        var rig = agentsRig(.claudeCode, headers: ["X-Agent-T3-Thread": "th-1"])
        rig.send("SessionStart")
        checkAgents(rig.store.takeThreadsDueForTitles(now: rig.now), ["th-1"], "a thread never asked about")
        checkAgents(rig.store.takeThreadsDueForTitles(now: rig.now), [], "is not asked about twice")
        rig.now.addTimeInterval(AgentStore.titleRefresh)
        checkAgents(rig.store.takeThreadsDueForTitles(now: rig.now), [], "an idle thread is not asked again")

        rig.send("UserPromptSubmit")
        checkAgents(rig.store.takeThreadsDueForTitles(now: rig.now), ["th-1"], "one in a turn is, once the wait is up")
        rig.now.addTimeInterval(AgentStore.titleRefresh - 1)
        checkAgents(rig.store.takeThreadsDueForTitles(now: rig.now), [], "and not before")

        var plain = agentsRig()
        plain.send("UserPromptSubmit")
        checkAgents(plain.store.takeThreadsDueForTitles(now: plain.now), [], "a session outside T3 has no thread to ask about")
    }

    static func testAgentsSharingAT3ThreadAreTwoSessions() {
        // A Claude session in a thread runs `codex exec`: Codex inherits the thread's environment.
        var rig = agentsRig(.claudeCode, headers: ["X-Agent-T3-Thread": "th-1", "X-Agent-T3-Environment": "env-1"])
        rig.send("UserPromptSubmit", session: "claude-1")
        rig.send("PreToolUse", session: "claude-1", ["tool_name": "Bash"])
        rig.agent = .codex
        rig.send("UserPromptSubmit", session: "codex-1")
        checkAgents(rig.store.sessions.count, 2, "two agents, two sessions")
        checkAgents(rig.store.summary.working, 2, "both working")

        checkAgents(rig.send("Stop", session: "codex-1").count, 1, "Codex finishing is its own turn")
        checkAgents(rig.store.summary.working, 1, "and leaves Claude working")
        let claude = rig.store.sessions[AgentSessionKey(raw: "claude-code:claude-1")]
        checkAgents(claude?.agent, .claudeCode, "Claude's session is untouched")
        checkAgents(claude?.host, .t3Code(threadID: "th-1", environmentID: "env-1"), "and still jumps to its thread")

        rig.send("SessionEnd", session: "codex-1")
        checkAgents(rig.store.sessions.count, 1, "Codex ending ends only Codex")
    }

    static func testTurnDurationIsMeasured() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        rig.send("PreToolUse", ["tool_name": "Bash"])
        rig.send("PermissionRequest", ["tool_name": "Bash"])
        rig.send("PostToolUse", after: 40, ["tool_name": "Bash"])
        checkAgents(rig.send("Stop", after: 59), ["finished(-,ok,101s)"],
                    "from the prompt to the Stop, a wait included")
        rig.send("UserPromptSubmit", after: 600)
        checkAgents(rig.send("Stop", after: 2), ["finished(-,ok,2s)"], "the next turn is timed from its own prompt")

        // Seen first in the middle of a turn, as after the notch restarted.
        var late = agentsRig()
        late.send("PreToolUse", ["tool_name": "Bash"])
        checkAgents(late.send("Stop", after: 8), ["finished(-,ok,8s)"], "measured from when the notch first heard of it")
    }

    // MARK: The store

    static func testTheSummaryCountsWhatIsActive() {
        var rig = agentsRig(.claudeCode, headers: ["X-Agent-Host-Bundle": "com.apple.Terminal"])
        checkAgents(rig.store.summary.isEmpty, "no sessions, nothing to show")

        rig.send("SessionStart", session: "idle-one")
        rig.send("UserPromptSubmit", session: "a", ["cwd": "/Users/dev/alpha"])
        rig.send("UserPromptSubmit", session: "b", ["cwd": "/Users/dev/beta"])
        rig.agent = .codex
        rig.send("UserPromptSubmit", session: "c", ["cwd": "/Users/dev/gamma"])
        rig.send("PermissionRequest", session: "c", ["tool_name": "Bash"])

        let summary = rig.store.summary
        checkAgents(summary.working, 2, "two are working")
        checkAgents(summary.waiting, 1, "one is waiting")
        checkAgents(summary.kinds, [.claudeCode, .codex], "both agents are at work")
        checkAgents(summary.leadKind, .claudeCode, "Claude has two sessions to Codex's one")
        checkAgents(rig.store.ordered.map(\.projectName), ["gamma", "beta", "alpha", ""],
                    "waiting first, then working newest first, then idle")

        var one = agentsRig(.codex)
        one.send("UserPromptSubmit")
        checkAgents(one.store.summary.kinds, [.codex], "a single kind")
        checkAgents(one.store.summary.leadKind, .codex, "and it leads")

        var tie = agentsRig(.codex)
        tie.send("UserPromptSubmit", session: "x")
        tie.agent = .pi
        tie.send("agent_start", session: "y")
        tie.agent = .claudeCode
        tie.send("UserPromptSubmit", session: "z")
        tie.send("Stop", session: "z")
        checkAgents(tie.store.summary.leadKind, .codex, "on a tie, the first in the stable order; idle ones do not count")
        tie.agent = .pi
        tie.send("agent_start", session: "w")
        checkAgents(tie.store.summary.leadKind, .pi, "until one kind has more")
    }

    static func testEachKindHasOneRowThatHoldsItsMark() {
        var rig = agentsRig()
        rig.send("UserPromptSubmit", session: "old")
        rig.send("UserPromptSubmit", session: "new")
        rig.agent = .codex
        rig.send("UserPromptSubmit", session: "cx")
        func key(_ agent: AgentKind, _ session: String) -> AgentSessionKey {
            AgentSessionKey(agent: agent, sessionID: session)
        }
        checkAgents(rig.store.markHolders, [key(.claudeCode, "new"), key(.codex, "cx")],
                    "of two Claude sessions only the first in the Inbox holds the mark, and Codex has its own")

        rig.agent = .claudeCode
        rig.send("PermissionRequest", session: "old", ["tool_name": "Bash"])
        checkAgents(rig.store.markHolders, [key(.claudeCode, "old"), key(.codex, "cx")],
                    "the mark moves to the session that rose to the top")
    }

    static func testSweepRemovesWhatHasExited() {
        var rig = agentsRig(.claudeCode, headers: ["X-Agent-Pid": "100"])
        rig.send("UserPromptSubmit", session: "a")
        rig.send("PermissionRequest", session: "a", ["tool_name": "Bash"])
        rig.headers = ["X-Agent-Pid": "200"]
        rig.send("UserPromptSubmit", session: "b")
        rig.headers = [:]
        rig.send("UserPromptSubmit", session: "c")
        checkAgents(rig.store.pids.sorted(), [100, 200], "the pids worth asking about")

        let started100 = Date(timeIntervalSince1970: 500)
        let started200 = Date(timeIntervalSince1970: 600)
        var effects = rig.store.sweep(asked: rig.store.pids, alive: [100: started100, 200: started200], now: rig.now)
        checkAgents(agentsDescribe(effects), [], "everything is there")
        checkAgents(rig.store.sessions.count, 3)

        effects = rig.store.sweep(asked: rig.store.pids, alive: [100: started100, 200: started200], now: rig.now)
        checkAgents(rig.store.sessions.count, 3, "and still there on the next look")

        effects = rig.store.sweep(asked: rig.store.pids, alive: [100: started100], now: rig.now)
        checkAgents(agentsDescribe(effects), ["calmed"], "the process of b exited")
        checkAgents(rig.phase("b"), "gone")
        checkAgents(rig.phase("c"), "working", "a session with no pid is not judged by its process")

        // The pid was reused by an unrelated process that started later.
        effects = rig.store.sweep(asked: rig.store.pids, alive: [100: Date(timeIntervalSince1970: 9_999)], now: rig.now)
        checkAgents(agentsDescribe(effects), ["calmed"], "a reused pid is not the agent")
        checkAgents(rig.phase("a"), "gone", "even when it was waiting")

        var unknown = agentsRig(.claudeCode, headers: ["X-Agent-Pid": "100"])
        unknown.send("UserPromptSubmit")
        checkAgents(agentsDescribe(unknown.store.sweep(asked: unknown.store.pids, alive: nil, now: unknown.now)), [],
                    "when liveness cannot be told, nothing is removed")
        checkAgents(unknown.phase(), "working")
    }

    static func testASweepJudgesOnlyThePidsItAskedAbout() {
        var rig = agentsRig(.claudeCode, headers: ["X-Agent-Pid": "100"])
        rig.send("UserPromptSubmit", session: "a")
        let asked = rig.store.pids

        // While the helper answers, a new session asks for approval.
        rig.headers = ["X-Agent-Pid": "200"]
        rig.send("UserPromptSubmit", session: "b")
        rig.send("PermissionRequest", session: "b", ["tool_name": "Bash"])

        let effects = rig.store.sweep(asked: asked, alive: [100: Date(timeIntervalSince1970: 500)], now: rig.now)
        checkAgents(agentsDescribe(effects), [], "the answer says nothing about a pid nobody asked about")
        checkAgents(rig.phase("b"), "waiting:approval:Bash", "so the new session and its banner stay")
        checkAgents(rig.phase("a"), "working")
    }

    static func testSweepSettlesAWorkingSessionThatWentQuiet() {
        let quarterHour: TimeInterval = 15 * 60

        var rig = agentsRig()
        rig.send("UserPromptSubmit")
        checkAgents(agentsDescribe(rig.store.sweep(asked: rig.store.pids, alive: [:], now: rig.now.addingTimeInterval(quarterHour - 5))), [],
                    "not yet")
        checkAgents(rig.phase(), "working")
        checkAgents(agentsDescribe(rig.store.sweep(asked: rig.store.pids, alive: [:], now: rig.now.addingTimeInterval(quarterHour + 1))), ["calmed"],
                    "quiet for a quarter of an hour with no process to be found: it stopped, silently")
        checkAgents(rig.phase(), "idle", "idle, and with no turn finished to announce")

        var waiting = agentsRig()
        waiting.send("UserPromptSubmit")
        waiting.send("PermissionRequest", ["tool_name": "Bash"])
        checkAgents(agentsDescribe(waiting.store.sweep(asked: waiting.store.pids, alive: [:], now: waiting.now.addingTimeInterval(3 * quarterHour))), [],
                    "a session waiting for the user waits as long as it takes")
        checkAgents(waiting.phase(), "waiting:approval:Bash")

        var alive = agentsRig(.claudeCode, headers: ["X-Agent-Pid": "100"])
        alive.send("UserPromptSubmit")
        let started = Date(timeIntervalSince1970: 500)
        _ = alive.store.sweep(asked: alive.store.pids, alive: [100: started], now: alive.now)
        checkAgents(agentsDescribe(alive.store.sweep(asked: alive.store.pids, alive: [100: started], now: alive.now.addingTimeInterval(2 * quarterHour))), [],
                    "a long command in a process that is still there is not a stall")
        checkAgents(alive.phase(), "working")

        var unknown = agentsRig(.claudeCode, headers: ["X-Agent-Pid": "100"])
        unknown.send("UserPromptSubmit")
        checkAgents(agentsDescribe(unknown.store.sweep(asked: unknown.store.pids, alive: nil, now: unknown.now.addingTimeInterval(quarterHour + 1))), ["calmed"],
                    "with liveness unknown, quiet alone settles it")
    }

    static func testSweepRemovesAnIdleSessionThatHasNoProcessAndWentQuiet() {
        let quarterHour: TimeInterval = 15 * 60

        var rig = agentsRig(.opencode)
        rig.send("session.created")
        rig.send("session.execution.started")
        rig.send("session.execution.succeeded", ["last_assistant_message": "Done."])
        checkAgents(rig.phase(), "idle")
        let quiet = rig.now.addingTimeInterval(quarterHour - 5)
        checkAgents(agentsDescribe(rig.store.sweep(asked: rig.store.pids, alive: [:], now: quiet)), [], "not yet")
        checkAgents(rig.phase(), "idle")
        checkAgents(agentsDescribe(rig.store.sweep(asked: rig.store.pids, alive: [:], now: rig.now.addingTimeInterval(quarterHour + 1))),
                    ["calmed"], "idle for a quarter of an hour, and nothing to ask about: it is let go")
        checkAgents(rig.phase(), "gone")
        rig.send("session.execution.started", after: quarterHour + 60)
        checkAgents(rig.phase(), "working", "and the next thing it says brings it back")

        var working = agentsRig(.opencode)
        working.send("session.execution.started")
        checkAgents(agentsDescribe(working.store.sweep(asked: [], alive: nil, now: working.now.addingTimeInterval(quarterHour - 5))), [],
                    "a working session is not idle")
        checkAgents(working.phase(), "working")

        var watched = agentsRig(.claudeCode, headers: ["X-Agent-Pid": "100"])
        watched.send("SessionStart")
        let started = Date(timeIntervalSince1970: 500)
        _ = watched.store.sweep(asked: watched.store.pids, alive: [100: started], now: watched.now)
        checkAgents(agentsDescribe(watched.store.sweep(asked: watched.store.pids, alive: [100: started],
                                                        now: watched.now.addingTimeInterval(3 * quarterHour))), [],
                    "an idle session whose process is there stays as long as it does")
        checkAgents(watched.phase(), "idle")
        checkAgents(agentsDescribe(watched.store.sweep(asked: watched.store.pids, alive: nil,
                                                        now: watched.now.addingTimeInterval(3 * quarterHour))), [],
                    "and when it cannot be told whether the process is there")
    }
}
