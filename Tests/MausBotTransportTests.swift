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
        {"cursor":"epoch:12","bots":[{"id":"b","name":"Bot","threadId":"other","mainThreadId":"main","avatarUrl":null,
        "tasks":[{"threadId":"main","busy":true,"activity":"working"}]}]}
        """.utf8))
        precondition(roster.bots[0].main == "main")
        precondition(roster.bots[0].mainActivity == "working")
        let event = try JSONDecoder().decode(MausEvent.self, from: Data("""
        {"kind":"message","threadId":"main","message":{"id":"m","role":"bot","kind":"text","text":"hello",
        "attachments":[{"kind":"audio","path":"abc-123.mp3","mime":"audio/mpeg","durationMs":2300,"text":"hello"}]}}
        """.utf8))
        precondition(event.message?.attachments?.first?.kind == "audio")
        let delta = try JSONDecoder().decode(MausEvent.self, from: Data("""
        {"kind":"runtime","event":{"type":"content.delta","threadId":"main","streamKind":"assistant_text","delta":"hi","itemId":"i"}}
        """.utf8))
        precondition(delta.event?.delta == "hi")
        let client = MausTransport(endpoint: endpoint, token: "test-fixture")
        let request = try client.request("/api/bots/b/messages", method: "POST",
                                         body: ["threadId":"main","sendId":"test-id","text":"sample"])
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-fixture")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: String]
        precondition(body["threadId"] == "main" && body["sendId"] == "test-id")
        let file = MausDraftFile(name: "A & B.png", mime: "image/png", bytes: Data([1,2,3]))
        let uploaded = MausUploadedFile(path: "/api/attachments/abc.png", mime: "image/png", bytes: 3, name: nil)
        let rendered = MausTranscript(text: "caption\n" + uploaded.tag(for: file))
        precondition(rendered.text == "caption" && rendered.files.first?.name == "A & B.png")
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
        let pending = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"pending","role":"bot","kind":"options","card":{"title":"approve","subtitle":"test","options":["Allow"],"requestId":"r1","requestType":"permission"}}
        """.utf8))
        let answered = try JSONDecoder().decode(MausMessage.self, from: Data("""
        {"id":"answer","role":"bot","kind":"options","card":{"title":"approve","subtitle":"test","options":["Allow"],"requestId":"r1","requestType":"permission","answered":"allow"}}
        """.utf8))
        precondition(MausMessage.pendingCards([pending]).count == 1)
        precondition(MausMessage.pendingCards([pending, answered]).isEmpty)
        print("MausBot transport fixtures passed")
    }
}
