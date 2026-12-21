// SOURCES: NotBoringNotch/components/Hermes/MausBotTransport.swift
import Foundation

@main
struct MausBotTransportTests {
    static func main() throws {
        let endpoint = try MausEndpoint("https://example.com/")
        precondition(endpoint.key == "https://example.com")
        let route = try endpoint.url("/api/threads/t1/messages", query: [.init(name: "before", value: "a+b")])
        precondition(route.host == "example.com")
        precondition(URLComponents(url: route, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "a+b")
        for address in ["http://example.com", "https://user:pass@example.com", "https://example.com/secret", "https://example.com?x=1"] {
            precondition((try? MausEndpoint(address)) == nil)
        }
        precondition((try? MausEndpoint("http://127.0.0.1:8810")) != nil)
        precondition((try? endpoint.url("//evil.example/api/events")) == nil)
        precondition((try? endpoint.url("/api/../secret")) == nil)
        precondition(MausEndpoint.mediaRoute("/api/attachments/abc-123.mp3") == "/api/attachments/abc-123.mp3")
        precondition(MausEndpoint.mediaRoute("/api/attachments/password.txt") == nil)
        let roster = try JSONDecoder().decode(MausRoster.self, from: Data("""
        {"cursor":"epoch:12","bots":[{"id":"b","name":"Bot","threadId":"other","mainThreadId":"main","avatarUrl":null,"replyStyle":"conversational",
        "tasks":[{"threadId":"main","busy":true,"activity":"working"}]}]}
        """.utf8))
        precondition(roster.bots[0].main == "main" && roster.bots[0].conversational)
        precondition(roster.bots[0].mainActivity == "working")
        let event = try JSONDecoder().decode(MausEvent.self, from: Data("""
        {"kind":"message","threadId":"main","message":{"id":"m","role":"bot","kind":"text","text":"hello",
        "attachments":[{"kind":"audio","path":"abc-123.mp3","mime":"audio/mpeg","durationMs":2300,"text":"hello"}]}}
        """.utf8))
        precondition(event.message?.attachments?.first?.kind == "audio")
        // Match the companion's conversational UI: same history record, different
        // rendered segments; never split an outgoing or quoted message.
        let words = "找到啦。\n\n- 第一项\n\n- 第二项\n\n再试试？"
        let expected = ["找到啦。", "- 第一项\n\n- 第二项", "再试试？"]
        precondition(event.message!.replySegments(words, conversational: true) == expected)
        precondition(event.message!.replySegments(words, conversational: false) == [words])
        precondition(MausMessage.provisional(id: "send", text: words, replyTo: nil, at: 0)
            .replySegments(words, conversational: true) == [words])
        let quoted = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"quoted","role":"bot","kind":"text","replyToId":"m","text":"reply"}
        """.utf8))
        precondition(quoted.replySegments(words, conversational: true) == [words])
        precondition(MausReplyStyle.segments("one\nnext") == ["one\nnext"])
        precondition(MausReplyStyle.segments("  \n\n ") == [])
        precondition(MausReplyStyle.segments("Here.\n\n\nNext.") == ["Here.", "Next."])
        let code = "```ts\nconst a = 1;\n\nconst b = 2;\n```"
        precondition(MausReplyStyle.segments("Here.\n\n" + code + "\n\nDone.") == ["Here.", code, "Done."])
        let unclosed = "```py\nx = 1\n\ny = 2"
        precondition(MausReplyStyle.segments("Done.\n\n" + unclosed) == ["Done.", unclosed])
        let longFence = "````md\n```\n\ncode\n````"
        precondition(MausReplyStyle.segments(longFence + "\n\nNext.") == [longFence, "Next."])
        let table = "| A | B |\n\n| -- | -- |\n\n| 1 | 2 |"
        precondition(MausReplyStyle.segments(table + "\n\nDone") == [table, "Done"])
        let indented = "    npm test"
        precondition(MausReplyStyle.segments("Run:\n\n" + indented + "\n\nDone?") == ["Run:", indented, "Done?"])
        precondition(MausTranscript(text: indented).text == indented)
        let unicodeList = "- 🌸 昔涟  \n\n\n- 第二项"
        precondition(MausReplyStyle.segments(unicodeList + "\n\nFinish") == [unicodeList, "Finish"])
        let queuedReceipt = try JSONDecoder().decode(MausReceipt.self, from: Data(#"{"queued":true,"queueId":"q"}"#.utf8))
        let snapshot = try JSONDecoder().decode(MausRoster.self, from: Data(#"{"bots":[],"botQueuedMessages":{"t":[{"queueId":"q"}]}}"#.utf8))
        let cancelled = try JSONDecoder().decode(MausEvent.self, from: Data(#"{"kind":"bot.queued","queues":{}}"#.utf8))
        precondition(queuedReceipt.queueId == "q" && snapshot.botQueuedMessages?["t"]?.first?.queueId == "q")
        precondition(cancelled.queues?.isEmpty == true)
        let delta = try JSONDecoder().decode(MausEvent.self, from: Data("""
        {"kind":"runtime","event":{"type":"content.delta","threadId":"main","streamKind":"assistant_text","delta":"hi","itemId":"i"}}
        """.utf8))
        precondition(delta.event?.delta == "hi")
        let client = MausTransport(endpoint: endpoint, token: "test-fixture")
        for restart in [false, true] {
            for reply in [nil, "r"] {
                let payload = MausTransport.messageBody(threadID: "main", text: "sample", sendID: "test-id",
                                                        replyToID: reply, restartOnSend: restart)
                let request = try client.request("/api/bots/b/messages", method: "POST", body: payload)
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-fixture")
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: String]
                var expected = ["threadId": "main", "sendId": "test-id", "text": "sample"]
                expected["replyToId"] = reply
                expected["followUp"] = restart ? "restart" : nil
                precondition(body == expected)
            }
        }
        let file = MausDraftFile(name: "A & B.png", mime: "image/png", bytes: Data([1,2,3]))
        let uploaded = MausUploadedFile(path: "/api/attachments/abc.png", mime: "image/png", bytes: 3, name: nil)
        let rendered = MausTranscript(text: "caption\n" + uploaded.tag(for: file))
        precondition(rendered.text == "caption" && rendered.files.first?.name == "A & B.png")
        func photoRow(_ extra: String) throws -> MausMessage {
            try JSONDecoder().decode(MausMessage.self, from: Data("""
            {"id":"photo","role":"bot","kind":"text","attachments":[{"kind":"image","path":"a.png","mime":"image/png"}]\(extra)}
            """.utf8))
        }
        let photos = try ["", #","text":"caption""#, #","replyToId":"other""#,
                          #","reactions":[{"emoji":"👀","by":"user"}]"#].map(photoRow)
        precondition(photos[0].albumFiles?.count == 1)
        precondition(photos.dropFirst().allSatisfy { $0.albumFiles == nil })
        let literal = MausTranscript(text: "```xml\n" + uploaded.tag(for: file) + "\n```")
        precondition(literal.files.isEmpty)
        let digest = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"digest","role":"bot","kind":"digest","turnId":"turn","text":"[digest] duplicate reply",
        "digest":{"tools":[{"name":"browser_read","count":3,"failed":0}],"toolCalls":3,"durationMs":400}}
        """.utf8))
        precondition(digest.kind == "digest" && digest.digest?.tools.first?.count == 3)
        precondition(digest.turnId == "turn")
        let activity = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"tool","role":"bot","kind":"activity","turnId":"turn","tool":{"name":"browser_read","ok":true}}
        """.utf8))
        precondition(MausMessage.visibleRows([activity, event.message!]).map(\.id) == ["tool", "m"])
        precondition(MausMessage.visibleRows([activity, event.message!, digest]).map(\.id) == ["m", "digest"])
        let echo = MausMessage.provisional(id: "send-123", text: "Hello", replyTo: nil, at: 1234)
        let committed = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"server-id","role":"user","kind":"text","text":"Hello","sendId":"send-123"}
        """.utf8))
        precondition(echo.localEcho && !committed.localEcho && echo.displayID == committed.displayID)
        let otherTool = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"tool-2","role":"bot","kind":"activity","turnId":"turn","tool":{"name":"bash","ok":true}}
        """.utf8))
        let liveGroup = MausChatRow.project([echo, activity, otherTool])
        precondition(liveGroup.count == 2)
        if case let .tools(tools) = liveGroup[1] { precondition(tools.count == 2) }
        else { preconditionFailure("Consecutive tools must collapse into one row") }
        precondition(MausChatRow.project([committed, activity, otherTool, event.message!, digest]).count == 3)
        let earlier = MausMessage.provisional(id: "older", text: "older", replyTo: nil, at: 0)
        let extra = MausMessage.provisional(id: "newer", text: "newer", replyTo: nil, at: 2)
        let page = MausPage(messages: [committed, event.message!], hasMore: true)
        let merged = MausHistoryPages.merge(page: page, before: [earlier, committed], current: [earlier, committed, extra],
                                            previousHasMore: false, older: false)
        precondition(merged.rows.map(\.id) == [earlier.id, committed.id, event.message!.id, extra.id] && !merged.hasMore)
        let paged = MausHistoryPages.merge(page: MausPage(messages:[earlier], hasMore: false),
                                            before: [committed], current: [committed, extra], previousHasMore: true, older: true)
        precondition(paged.rows.map(\.id) == [earlier.id, committed.id, extra.id] && !paged.hasMore)
        let partial = try JSONDecoder().decode(MausBot.self, from: Data("""
        {"id":"b","name":"Bot","threadId":"other","mainThreadId":"main","tasks":[{"threadId":"other","busy":false,"unread":true}]}
        """.utf8))
        precondition(partial.mergingTasks(from: roster.bots[0]).mainActivity == "working")
        precondition(!partial.conversational, "Absent style is default")
        let updatedStyle = try JSONDecoder().decode(MausBot.self, from: Data("""
        {"id":"b","name":"Bot","threadId":"other","mainThreadId":"main","replyStyle":"default"}
        """.utf8))
        precondition(!updatedStyle.mergingTasks(from: roster.bots[0]).conversational)
        let pending = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"pending","role":"bot","kind":"options","card":{"title":"approve","subtitle":"test","options":["Allow"],"requestId":"r1","requestType":"permission"}}
        """.utf8))
        let answered = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"answer","role":"bot","kind":"options","card":{"title":"approve","subtitle":"test","options":["Allow"],"requestId":"r1","requestType":"permission","answered":"allow"}}
        """.utf8))
        let question = try JSONDecoder().decode(MausMessage.Card.self, from: Data(#"""
        {"title":"Your bot has a question","subtitle":"Choose","options":[],"answered":"A"}
        """#.utf8))
        precondition(question.displayTitle(botName: "小星") == "小星 have a question")
        precondition(question.displayTitle(botName: nil) == question.title)
        precondition(pending.card?.displayTitle(botName: "小星") == "approve")
        precondition(MausMessage.pendingCards([pending]).count == 1)
        precondition(MausMessage.pendingCards([pending, answered]).isEmpty)
        let applied = #"""
        {"title":"Update “构建提醒”?","subtitle":"Instructions: long private text","options":[],
         "requestId":"r","autoApplied":true,"answered":"allow","dismissed":true,
         "routineRequest":{"operation":{"action":"update"},"undo":{"name":"构建提醒",
         "schedule":{"type":"interval","everyMinutes":10}}}}
        """#
        func receipt(_ json: String) throws -> String? {
            let card = try JSONDecoder().decode(MausMessage.Card.self, from: Data(json.utf8))
            return card.receipt(botName: "Atlas", chinese: true)
        }
        let summary = try receipt(applied)
        precondition(summary == "Atlas 更改了自动化：构建提醒，每 10 分钟")
        for replacement in [#""held":"Waiting""#, #""requestType":"question""#, #""expired":true"#] {
            let hidden = try receipt(applied.replacingOccurrences(of: #""autoApplied":true"#, with: #""autoApplied":true,"# + replacement))
            precondition(hidden == nil)
        }
        let manual = try receipt(applied.replacingOccurrences(of: #""autoApplied":true"#, with: #""autoApplied":false"#))
        let undone = try receipt(applied.replacingOccurrences(of: #""dismissed":true"#, with: #""undone":true"#))
        precondition(manual == nil && undone?.hasSuffix("已撤销") == true)
        precondition(pending.card?.receipt(botName: "Bot", chinese: false) == nil)
        func option(_ fields: String) throws -> MausMessage.Card {
            let json = #"{"title":"Review","subtitle":"Full details","options":["A"],\#(fields)}"#
            return try JSONDecoder().decode(MausMessage.Card.self, from: Data(json.utf8))
        }
        let changes = [
            (#""skillRequest":{"action":"disable","name":"Search"}"#, "Atlas 停用了技能：Search"),
            (#""modelRequest":{"selection":{"model":"demo"},"botId":"b","targetBotId":"t","targetName":"Tea"}"#, "Atlas 更改了默认模型：@Tea · demo"),
            (#""webhookRequest":{"operation":{"action":"create","webhook":{"name":"Build"}}}"#, "Atlas 创建了自动化：Build"),
            (#""appSettingRequest":{"label":"Voice"}"#, "Atlas 更改了设置：Voice"),
            (#""waitRequest":{"settled":"expired","label":"Build"}"#, "Atlas 等待超时：Build")
        ]
        for (fields, expected) in changes {
            let card = try option(#""autoApplied":true,"answered":"allow","# + fields)
            precondition(card.receipt(botName: "Atlas", chinese: true) == expected)
        }
        let denied = try option(#""requestType":"permission","answered":"deny""#)
        precondition(denied.decisionSummary(chinese: true) == "已拒绝 · Review")
        precondition(answered.card?.decisionSummary(chinese: false) == "Allowed · approve")
        let fixed = try option(#""requestType":"question","fixedOptions":true,"answered":"allow""#)
        precondition(!fixed.acceptsFreeText && fixed.decisionSummary(chinese: true) == nil)
        let free = try option(#""requestType":"question","requestId":"q""#)
        precondition(free.acceptsFreeText && free.pending)
        let questionRow = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"q","role":"bot","kind":"options","card":{"title":"Choose","subtitle":"","options":["A"],"requestType":"question","answered":"A"}}
        """.utf8))
        let mixed = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"mixed","role":"bot","kind":"text","attachments":[
        {"kind":"image","path":"trace.png","mime":"image/png","fromTool":true},
        {"kind":"image","path":"photo.png","mime":"image/png"}]}
        """.utf8))
        let toolOnly = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"trace","role":"bot","kind":"text","attachments":[{"kind":"image","path":"trace.png","mime":"image/png","fromTool":true}]}
        """.utf8))
        let transcript = [echo, activity, digest, pending, answered, questionRow, toolOnly, mixed, event.message!]
        let clean = MausChatRow.project(transcript, messagesOnly: true)
        precondition(clean.map(\.id) == [echo.displayID, "q", "mixed", "m"])
        precondition(mixed.chatMessage?.attachments?.map(\.path) == ["photo.png"])
        precondition(mixed.attachments?.count == 2 && toolOnly.chatMessage == nil)
        precondition(MausChatRow.project(transcript).contains { $0.id == digest.id })
        precondition(MausMessage.pendingCards([pending]).count == 1)
        print("MausBot transport fixtures passed")
    }
}
