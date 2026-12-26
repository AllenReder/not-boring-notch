import AppKit
import SwiftUI
@testable import HermesKit

/// SwiftUI does not consistently expose selectable text as an AppKit accessibility
/// value across SDKs. Mark the laid-out message only in the offline test binary.
struct HermesHistoryMarker: NSViewRepresentable {
    let id: Int

    final class Marker: NSView {
        var messageID: Int?
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.messageID = id }
}

@Observable private final class PreviewState {
    var open = false
    var active = true
    var height: CGFloat = 260
    var measurements = 0
    var limit: CGFloat = 630
}

private struct PreviewHost: View {
    let preview: PreviewState
    let size: CGSize
    var body: some View {
        let height = preview.open ? (preview.active ? min(preview.height, preview.limit) : size.height) : 0
        ZStack {
            if preview.open {
                HermesChatView(onClose: { fatalError("Unexpected close") })
                    .environment(HermesAttachmentPicker()).environment(HermesImagePreview())
                    .environment(\.chatPreview, preview.active)
                    .environment(\.chatPreviewLimit, preview.limit)
                    .transition(.identity)
            }
        }
            .chatReveal(size: CGSize(width: preview.open ? size.width : 0, height: height), surfaceHeight: height)
            .measureChatPreview(\.surface, when: preview.active)
            .onPreferenceChange(ChatPreviewMetrics.self) { metrics in
                guard preview.active, let height = metrics.height else { return }
                preview.measurements += 1
                preview.height = height
            }
            .animation(.spring(response: 0.49, dampingFraction: 0.88), value: height)
            .frame(width: size.width, height: size.height, alignment: .top)
    }
}

/// Exercise the live scroll view and its real paging button without reading the desktop.
@MainActor
enum HermesHistoryTests {
    static func run() async throws {
        let store = HermesChatStore.shared
        guard store.demo, let chat = store.thread else { fatalError("Expected a visible demo chat") }
        let history = chat.state
        let questions = chat.sideQuestions
        defer {
            chat.state = history
            chat.sideQuestions = questions
        }
        let messages = (1...55).map { number in
            // The second prepend also removes the paging button and adds rows
            // of different heights, so a fixed row-height estimate cannot pass.
            let extra = number <= 15 ? String(repeating: "\nMore text", count: number % 3) : ""
            return HistoryMessage(role: number > 51 || number.isMultiple(of: 2) ? "assistant" : "user",
                                  text: "Message \(number) 第\(number)条消息" + extra)
        }
        chat.sideQuestions = []
        chat.state = ThreadState(history: messages, running: false)
        var rows = Dictionary(uniqueKeysWithValues: chat.state.items.enumerated().map { ($0.element.id, $0.offset + 1) })
        let size = CGSize(width: 706, height: 630)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let preview = PreviewState()
        let host = NSHostingView(rootView: PreviewHost(preview: preview, size: size))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        func descendants(_ root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap { descendants($0) }
        }
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            if condition() { return }
            guard let scroll = transcript(), let document = scroll.documentView else {
                preconditionFailure("No transcript mounted", line: line)
            }
            let remaining = document.bounds.maxY - scroll.documentVisibleRect.maxY
            preconditionFailure("Paged history timed out. Visible rows \(visibleRows(in: scroll)), " +
                                "distance to bottom \(remaining), " +
                                "viewport \(scroll.documentVisibleRect), document \(document.bounds)", line: line)
        }
        func transcript() -> NSScrollView? {
            descendants(host).compactMap { $0 as? NSScrollView }.first { $0.bounds.width >= size.width - 1 }
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        preview.open = true
        try await wait { (transcript()?.documentView?.bounds.height ?? 0) > 0 }
        guard let scroll = transcript(), let document = scroll.documentView else { fatalError("Missing history") }

        func visibleRows(in scroll: NSScrollView, minimumHeight: CGFloat = 1) -> [Int] {
            guard let document = scroll.documentView else { return [] }
            let viewport = scroll.documentVisibleRect
            return descendants(document).compactMap { view -> (Int, CGFloat)? in
                guard let marker = view as? HermesHistoryMarker.Marker, !marker.isHiddenOrHasHiddenAncestor,
                      let id = marker.messageID, let row = rows[id] else { return nil }
                let bounds = document.convert(view.bounds, from: view)
                return viewport.intersection(bounds).height > minimumHeight ? (row, bounds.minY) : nil
            }.sorted { $0.1 < $1.1 }.map(\.0)
        }

        func showsLatestTurn() -> Bool {
            // Classic scrollers can expose a sliver of the prior footer as
            // the lazy document settles. Allow only the 6 pt bottom inset.
            let gap = document.bounds.maxY - scroll.documentVisibleRect.maxY
            return abs(gap) <= 6 && visibleRows(in: scroll, minimumHeight: 6) == [51, 52, 53, 54, 55]
        }

        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        func wheel(_ phase: Int64, _ amount: Int32 = 0) {
            let input = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: amount, wheel2: 0, wheel3: 0)!
            input.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            scroll.scrollWheel(with: NSEvent(cgEvent: input)!)
            // A locked session receives wheel phases but suppresses movement.
            if locked && phase == 2 {
                let clip = scroll.contentView
                let bounds = clip.bounds.offsetBy(dx: 0, dy: -CGFloat(amount))
                clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                scroll.reflectScrolledClipView(clip)
            }
        }
        func scrollToEdge(top: Bool) async throws {
            for _ in 0..<12 {
                let viewport = scroll.documentVisibleRect
                let remaining = top ? viewport.minY : document.bounds.maxY - viewport.maxY
                if remaining <= 1 { break }
                let amount = Int32(min(500, ceil(remaining))) * (top ? 1 : -1)
                for phase in [1, 2, 4] {
                    wheel(Int64(phase), phase == 2 ? amount : 0)
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }

        func atLatest() -> Bool {
            document.bounds.maxY - scroll.documentVisibleRect.maxY <= 12 && visibleRows(in: scroll).last == 55
        }
        for _ in 0..<12 {
            let frame = scroll.convert(scroll.bounds, to: host)
            precondition(abs(frame.midX - host.bounds.midX) < 1 && abs(frame.width - size.width) < 1,
                         "Transcript drifted during reveal: \(frame)")
            try await Task.sleep(for: .milliseconds(16))
        }
        try await wait(atLatest)
        try await wait { preview.measurements > 0 && showsLatestTurn() }
        try await Task.sleep(for: .milliseconds(350))
        precondition(preview.measurements < 12 && showsLatestTurn())
        let bottom = scroll.convert(scroll.bounds, to: nil).minY
        preview.active = false
        try await wait { atLatest() && visibleRows(in: scroll).count > 5 }
        // The scroll document is already full size while its presentation moves.
        let expandedHeight = scroll.bounds.height
        try await Task.sleep(for: .milliseconds(550))
        precondition(abs(scroll.bounds.height - expandedHeight) < 1 && atLatest())
        precondition(scroll.convert(scroll.bounds, to: nil).minY < bottom - 100)
        for first in [36, 16] {
            try await scrollToEdge(top: true)
            try await wait { scroll.documentVisibleRect.minY <= 1 && visibleRows(in: scroll).first == first }
            let previousHeight = document.bounds.height
            let point = document.convert(NSPoint(x: document.bounds.midX, y: document.bounds.minY + 17), to: nil)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await wait { document.bounds.height > previousHeight + scroll.bounds.height }
            try await Task.sleep(for: .milliseconds(350))
            let visible = visibleRows(in: scroll)
            precondition(abs((visible.first ?? 0) - first) <= 1,
                         "Loading history lost the reading position at row \(first), now showing \(visible)")
        }
        try await scrollToEdge(top: true)
        try await wait { scroll.documentVisibleRect.minY <= 1 && visibleRows(in: scroll).first == 1 }
        try await scrollToEdge(top: false)
        try await wait(atLatest)
        preview.active = true
        try await wait { showsLatestTurn() }
        // Deliver the same gesture across the resize. The former preview
        // prepended older rows mid-gesture, sometimes jumping to row one.
        func scrollThroughExpansion() async throws {
            wheel(1)
            preview.active = false
            for frame in 0..<32 {
                if frame < 9 { wheel(2, 8) }
                if frame == 9 { wheel(4) }
                try await Task.sleep(for: .milliseconds(16))
                host.layoutSubtreeIfNeeded()
                let gap = document.bounds.maxY - scroll.documentVisibleRect.maxY
                precondition(gap < 150 && gap >= -12, "Unexpected jump during expansion: \(gap)")
            }
            let distance = document.bounds.maxY - scroll.documentVisibleRect.maxY
            precondition(distance > 20, "Expansion discarded the scroll gesture: \(distance)")
        }
        try await scrollThroughExpansion()
        preview.active = true
        try await wait { showsLatestTurn() }
        preview.limit = 250
        try await wait { scroll.bounds.height < 150 && atLatest() && visibleRows(in: scroll).first != 51 }
        let longReply = HistoryMessage(role: "assistant", text: String(repeating: "Long reply\n", count: 60))
        chat.state = ThreadState(history: Array(messages.prefix(51)) + [longReply], running: false)
        rows = Dictionary(uniqueKeysWithValues: chat.state.items.enumerated().map { ($0.element.id, $0.offset + 1) })
        preview.limit = size.height
        try await wait {
            scroll.bounds.height > 400 && visibleRows(in: scroll) == [52] &&
                abs(document.bounds.maxY - scroll.documentVisibleRect.maxY) <= 6
        }
        try await scrollThroughExpansion()
        precondition(visibleRows(in: scroll) == [52])
        // Open a fresh scroll view directly into the oversized reply.
        preview.open = false
        try await wait { transcript() == nil }
        preview.height = 260
        preview.active = true
        preview.open = true
        try await wait {
            guard let fresh = transcript(), let doc = fresh.documentView else { return false }
            return fresh.bounds.height > 400 && visibleRows(in: fresh) == [52] &&
                abs(doc.bounds.maxY - fresh.documentVisibleRect.maxY) <= 6
        }
        // A long turn of many short bubbles should not force the whole
        // transcript to mount just to discover that the last turn overflows.
        preview.open = false
        try await wait { transcript() == nil }
        let many = [HistoryMessage(role: "user", text: "Question")] +
            (1...60).map { HistoryMessage(role: "assistant", text: "Reply \($0)") }
        chat.state = ThreadState(history: many, running: false)
        rows = Dictionary(uniqueKeysWithValues: chat.state.items.enumerated().map { ($0.element.id, $0.offset + 1) })
        preview.height = 260
        preview.open = true
        try await wait {
            guard let fresh = transcript(), let doc = fresh.documentView else { return false }
            return fresh.bounds.height > 400 && visibleRows(in: fresh).last == 61 &&
                abs(doc.bounds.maxY - fresh.documentVisibleRect.maxY) <= 6
        }
        let mounted = descendants(host).compactMap { $0 as? HermesHistoryMarker.Marker }
        precondition(mounted.count < 40, "Mounted \(mounted.count) messages for a bounded viewport")
        print("Passed: bounded initial layout for a long multi-message turn")
        print("Passed: whole short turn, oversized reply at bottom, wheel continuity, reopening and anchored pagination")

        // Sample during both springs. Checking only the final frames misses a bar
        // that slides out of the notch and comes back to the same position.
        try await Task.sleep(for: .milliseconds(600))
        func botBar() -> NSScrollView? {
            descendants(host).compactMap { $0 as? NSScrollView }.first {
                abs($0.bounds.width - (size.width - 84)) < 1
            }
        }
        guard let bar = botBar() else { fatalError("Missing bot bar") }
        let top = bar.convert(bar.bounds, to: host).minY
        func checkBar() async throws {
            for _ in 0..<36 {
                try await Task.sleep(for: .milliseconds(16))
                host.layoutSubtreeIfNeeded()
                let y = bar.convert(bar.bounds, to: host).minY
                precondition(botBar() === bar && !bar.isHiddenOrHasHiddenAncestor && abs(y - top) < 1,
                             "Bot bar moved from \(top) to \(y) while switching conversations")
            }
        }
        preview.limit = 250
        _ = window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "1", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18)!)
        try await checkBar()
        precondition(store.selectedID == store.bots.first?.id && store.thread !== chat)
        guard let compact = transcript()?.bounds.height, compact < 150,
              let index = store.bots.firstIndex(where: { $0.id == chat.contactID }) else {
            fatalError("Expected a compact chat and a visible return tab")
        }
        preview.limit = size.height
        let slot = HermesChatLayout.botSlotWidth(count: store.bots.count, available: bar.bounds.width)
        let x = bar.bounds.midX + slot * (CGFloat(index) + 0.5 - CGFloat(store.bots.count) / 2)
        let point = bar.convert(NSPoint(x: x, y: bar.bounds.midY), to: nil)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        try await checkBar()
        precondition(store.thread === chat && (transcript()?.bounds.height ?? 0) > compact + 50,
                     "Clicking the avatar should return to the taller conversation")
        print("Passed: bot bar stays pinned during shortcut and avatar switches")
    }
}

/// Match a companion reply that starts live and commits as several bubbles
/// under one message ID. Measure the rendered frames, including the code view.
private struct SegmentedHistory: View {
    struct Row: Identifiable { let id: Int }
    @Observable final class State {
        var sent = false
        var committed = false
        var expanded = false
    }

    let state: State
    @SwiftUI.State private var flight = HermesSendFlight()

    private var reply: some View {
        let parts = ["Here is the script", "```\n" + (1...10).map { "Line " + String($0) }.joined(separator: "\n") + "\n```",
                     "A second bubble after the code block.\nThis must stay below the last line."]
        return ForEach(parts.indices, id: \.self) { index in
            HermesBubble(bot: nil, outgoing: false, joined: index > 0, joinsNext: index < 2) {
                HermesMarkdown(source: parts[index])
            }
            .background(HermesHistoryMarker(id: index))
        }
    }

    var body: some View {
        let height: CGFloat = state.expanded ? 620 : 160
        TelegramHistory(rows: (1...(state.committed ? 52 : state.sent ? 51 : 50)).map(Row.init),
                        session: "segmented", sendRevision: String(state.sent),
                        hasEarlier: false, loadingEarlier: false, hasLive: state.sent && !state.committed,
                        isUser: { $0.id <= 51 }, flightID: { _ in nil }, loadEarlier: {}, onFollowing: { _ in },
                        row: { item, _, _ in
            if item.id == 52 { reply }
            else { HermesBubble(bot: nil, outgoing: true) { Text("Message \(item.id)") } }
        }, live: { reply }, empty: { EmptyView() })
        .environment(\.chatPreview, !state.expanded)
        .hermesSendOverlay(flight)
        .modifier(ChatConversationReveal())
        .chatReveal(size: CGSize(width: 706, height: height), surfaceHeight: height)
        .animation(.spring(response: 0.49, dampingFraction: 0.88), value: height)
        .frame(width: 706, height: 620, alignment: .top)
    }
}

extension HermesHistoryTests {
    static func checkSegmentedReply() async throws {
        let state = SegmentedHistory.State()
        let host = NSHostingView(rootView: SegmentedHistory(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 706, height: 620),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        func markers(_ view: NSView) -> [HermesHistoryMarker.Marker] {
            if let marker = view as? HermesHistoryMarker.Marker { return [marker] }
            return view.subviews.flatMap { markers($0) }
        }
        try await Task.sleep(for: .milliseconds(150))
        state.sent = true
        try await Task.sleep(for: .milliseconds(120))
        guard let transcript = markers(host).first?.enclosingScrollView else {
            preconditionFailure("Missing streaming reply")
        }
        func wheel(_ phase: Int64, _ delta: Int32) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: delta, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            transcript.scrollWheel(with: NSEvent(cgEvent: event)!)
        }
        wheel(1, 0)
        wheel(2, 18)
        state.expanded = true
        var samples = 0
        for step in 0..<40 {
            if step == 4 { state.committed = true }
            if step < 8 { wheel(2, 8) }
            if step == 8 { wheel(4, 0) }
            try await Task.sleep(for: .milliseconds(16))
            host.layoutSubtreeIfNeeded()
            let frames = markers(host).filter { !$0.isHiddenOrHasHiddenAncestor }
                .sorted { ($0.messageID ?? -1) < ($1.messageID ?? -1) }
                .map { $0.convert($0.bounds, to: host) }
            guard frames.count == 3 else { continue }
            precondition(frames[1].height > 150 && frames[0].maxY <= frames[1].minY + 1 &&
                         frames[1].maxY <= frames[2].minY + 1, "Overlapping reply bubbles: \(frames)")
            samples += 1
        }
        precondition(samples >= 10, "Missing reply after expansion")
        print("Passed: segmented live reply, code block and following bubble stay separate on expansion")
    }
}

@Observable @MainActor private final class PreviewMotionState {
    var open = false
    let motion = ReplyMotion()
}

private struct MotionMarker: NSViewRepresentable {
    let name: String
    final class Marker: NSView { var name = "" }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ v: Marker, context: Context) { v.name = name }
}

private struct MotionFixture: View {
    let model: PreviewMotionState
    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.open {
                VStack(alignment: .leading, spacing: 24) {
                    Color.clear.frame(width: 30, height: 30).replyLanding(.avatar("bot"))
                    ScrollView {
                        VStack(spacing: 24) {
                            Color.clear.frame(width: 220, height: 50).replyLanding(.part(bot: "bot", message: "a", index: 0))
                            Color.clear.frame(width: 170, height: 140).replyLanding(.part(bot: "bot", message: "b", index: 0))
                        }
                    }.frame(width: 250, height: 250).replyLanding(.viewport)
                }.frame(width: 300, height: 320).offset(x: 120, y: 40)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    MotionMarker(name: "avatar").frame(width: 18, height: 18).replyOrigin(.avatar("bot"))
                    MotionMarker(name: "text").frame(width: 135, height: 28).replyOrigin(.part(bot: "bot", message: "a", index: 0))
                    MotionMarker(name: "image").frame(width: 84, height: 64).replyOrigin(.part(bot: "bot", message: "b", index: 0))
                }
            }
            Color.clear.frame(width: 560, height: 400)
        }.replyOverlay(model.motion, enabled: model.open)
    }
}

extension HermesHistoryTests {
    /// AppKit markers verify that each element actually moves through the
    /// window, including the targets nested inside a clipped scroll view.
    static func checkReplyMotion() async throws {
        let state = PreviewMotionState()
        let host = NSHostingView(rootView: MotionFixture(model: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        func markers(_ view: NSView) -> [MotionMarker.Marker] {
            if let marker = view as? MotionMarker.Marker { return [marker] }
            return view.subviews.flatMap { markers($0) }
        }
        for _ in 0..<30 where state.motion.sources.count < 3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(state.motion.sources.count == 3)
        state.motion.begin(elements: Set(state.motion.sources.keys), speed: 0.5)
        state.open = true
        var moved = Set<String>()
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
            if state.motion.flight == nil { break }
            for marker in markers(host) where marker.convert(marker.bounds, to: host).minX > 60 {
                moved.insert(marker.name)
            }
        }
        precondition(moved == ["avatar", "text", "image"] && state.motion.flight == nil)
        print("Passed: preview avatar, text and image travel to separate conversation targets")
    }
}
