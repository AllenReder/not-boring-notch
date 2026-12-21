import AppKit
@testable import HermesKit
import SwiftUI

/// Standalone, offline AppKit harness. Keep the app delegate, real user's
/// settings, global hotkeys, channel server and agent hooks out of this test.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    func showHermesSettings() { preconditionFailure("Unexpected settings request") }
}

@main
struct HermesChatDemo {
    @MainActor
    static func main() async throws {
        precondition(ProcessInfo.processInfo.environment["NOTCH_HERMES_DEMO"] == "1")
        checkTransition()
        checkMarkdownCopy()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let sample: [TranscriptItem.Content] = [
            .user("Question"), .activity([]), .notice("Stopped"), .progress(todos: [], helpers: []),
            .approvals([]), .output("Command output"), .assistant("Reply"), .routine(name: "News", output: "Result")
        ]
        let items = sample.enumerated().map { TranscriptItem(id: $0.offset, content: $0.element) }
        precondition(items.filter(\.isChatMessage).map(\.id) == [0, 6, 7])
        checkBubbleFooters()
        checkImageBackgrounds()
        try await checkSharedComposer()
        if ProcessInfo.processInfo.environment["NOTCH_COMPOSER_ONLY"] == "1" { return }
        let store = HermesChatStore.shared
        precondition(store.demo)
        store.start()
        store.select("atlas", prefill: "草稿")
        store.setVisible(true)
        guard let chat = store.thread else { fatalError("No demo conversation") }
        let gateway = store.gatewayID!
        precondition(store.bot(for: "forge", on: gateway)?.id == "forge" && store.selectedID == "atlas")
        precondition(store.bot(for: "forge", on: "other-gateway") == nil)
        precondition(store.bot(for: "unknown-bot", on: gateway) == nil)
        let originalContacts = store.model.contacts
        let originalHidden = store.model.hiddenBots
        let fish = Contact(id: "fish", name: "大肥鱼", details: AgentDetails(profile: "puffer"))
        store.model.contacts += [fish, Contact(id: "room", name: "大肥鱼", kind: .room(memberIDs: []))]
        precondition(store.sender(.displayName(" 大肥鱼 "), in: chat)?.id == "fish")
        precondition(store.sender(.displayName("Atlas"), in: chat) == nil)
        precondition(store.sender(.displayName("unlisted"), in: chat) == nil)
        precondition(store.sender(.profile("peer/puffer"), in: chat) == nil)
        precondition(store.sender(.profile(""), in: chat) == nil)
        store.model.hiddenBots.append(Contact(id: "fish2", name: "大肥鱼"))
        precondition(store.sender(.displayName("大肥鱼"), in: chat) == nil)
        precondition(store.sender(.profile("@puffer"), in: chat)?.id == "fish")
        store.model.contacts = originalContacts
        store.model.hiddenBots = originalHidden
        let count = chat.state.items.count
        precondition(count >= 160 && chat.contactID == "atlas")
        store.setVisible(false)
        precondition(store.model.visibleContactID == nil)
        precondition(store.sender(.displayName("Forge"), in: chat) == nil)
        store.select("forge")
        store.setVisible(true)
        precondition(store.thread?.approvals.isEmpty == false)
        store.setVisible(false)
        store.setVisible(true)
        precondition(store.thread?.contactID == "forge" && store.thread?.approvals.isEmpty == false)
        let forge = store.thread!
        let approvals = forge.approvals.count
        let prompt = forge.approvals[0]
        store.answer(forge, request: .approval(prompt.id)) { forge.answer(prompt, with: .deny) }
        store.answer(forge, request: .approval(prompt.id)) { forge.answer(prompt, with: .deny) }
        precondition(forge.approvals.count == approvals - 1)
        store.select("atlas", prefill: "继续")
        precondition(store.thread === chat && store.model.drafts["atlas"] == "草稿\n继续")
        precondition(store.model.drafts["forge"].isEmpty)
        // Simulate the open notch's 19 pt top corners and 42 pt header with stack spacing.
        let inset = HermesChatLayout.edgeInset
        let size = NSSize(width: HermesChatLayout.defaultSize.width - 2 * (19 + inset),
                          height: HermesChatLayout.defaultSize.height - 42 - inset)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        var closed = false
        let picker = HermesAttachmentPicker()
        let preview = HermesImagePreview()
        func chatHost(_ size: NSSize) -> NSView {
            NSHostingView(rootView: HermesChatView(onClose: { closed = true })
                .environment(picker)
                .environment(preview)
                .frame(width: size.width, height: size.height)
                .foregroundStyle(.white).background(.black))
        }
        let host = chatHost(size)
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await wait(host) { findEditor(host) != nil }
        // Exercise the actual key-equivalent path with the composer focused.
        func pressDigit(_ digit: String, code: UInt16, flags: NSEvent.ModifierFlags = .command) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: digit,
                charactersIgnoringModifiers: digit, isARepeat: false, keyCode: code)!
            _ = window.performKeyEquivalent(with: event)
        }
        window.makeFirstResponder(findEditor(host))
        let order = store.bots.map(\.id)
        precondition(order.count >= 3 && order.count < 9 && order[1] == "atlas")
        func transcriptHeight(_ view: NSView) -> CGFloat {
            if let scroll = view as? NSScrollView, scroll.bounds.width >= host.bounds.width - 1 {
                return scroll.bounds.height
            }
            return view.subviews.map(transcriptHeight).max() ?? 0
        }
        func tab(_ flags: NSEvent.ModifierFlags = []) {
            findEditor(host)?.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!)
        }
        let appearance = HermesAppearance.shared
        let originalEditor = findEditor(host)
        let originalHeight = transcriptHeight(host)
        precondition(!appearance.hideBotBar && originalHeight > 0)
        appearance.hideBotBar = true
        try await wait(host) { transcriptHeight(host) >= originalHeight + 80 }
        precondition(transcriptHeight(host) >= originalHeight + 80 && findEditor(host) === originalEditor,
                     "Hiding the avatar bar returns the whole header to history without remounting the editor")
        pressDigit("1", code: 18)
        try await wait(host) { store.selectedID == order[0] && findEditor(host) !== originalEditor }
        precondition(store.selectedID == order[0])
        tab()
        try await wait(host) { store.thread === chat && findEditor(host)?.string == "草稿\n继续" }
        precondition(store.thread === chat && findEditor(host)?.string == "草稿\n继续")
        tab(.shift)
        try await wait(host) { store.selectedID == order[0] }
        precondition(store.selectedID == order[0])
        pressDigit("2", code: 19)
        try await wait(host) { store.thread === chat && findEditor(host)?.string == "草稿\n继续" }
        precondition(store.thread === chat && chat.sends == 0)
        appearance.hideBotBar = false
        try await wait(host) { abs(transcriptHeight(host) - originalHeight) < 1 }
        precondition(abs(transcriptHeight(host) - originalHeight) < 1)
        print("Passed: avatar bar visibility, full height recovery, draft identity, Command digits and Tab cycling")
        pressDigit("9", code: 25)
        precondition(store.selectedID == "atlas", "Missing Bot must not switch")
        pressDigit("!", code: 18, flags: [.command, .shift])
        precondition(store.selectedID == "atlas", "Shift-Command-1 must not switch")
        pressDigit("1", code: 18, flags: [.command, .control])
        precondition(store.selectedID == "atlas", "Control-Command-1 must not switch")
        pressDigit("1", code: 18)
        try await wait(host) { store.selectedID == order[0] }
        precondition(store.selectedID == order[0], "Command-1 should open the first Bot")
        pressDigit("3", code: 20)
        try await wait(host) { store.selectedID == order[2] }
        precondition(store.selectedID == order[2])
        // The same key changes recipient as rows move or disappear in local settings.
        var local = HermesBotOrder()
        local.move(order[1], to: order[0], in: order)
        local.setAvatar(order[1], shown: false)
        store.setBotOrder(local, for: gateway)
        host.layoutSubtreeIfNeeded()
        pressDigit("1", code: 18)
        try await wait(host) { store.thread === chat }
        precondition(store.thread === chat, "Command-1 follows the local order even with the avatar off")
        local.toggleHidden(order[1], in: order)
        local.togglePin(order[2])
        store.setBotOrder(local, for: gateway)
        host.layoutSubtreeIfNeeded()
        pressDigit("2", code: 19)
        try await wait(host) { store.selectedID == order[0] }
        precondition(store.selectedID == order[0], "Shortcuts skip hidden bots and count pinned bots first")
        store.setBotOrder(.init(), for: gateway)
        // Reorder the roster to move Atlas into the ninth slot, off the initial screen.
        let atlas = originalContacts.first { $0.id == "atlas" }!
        let others = originalContacts.filter { $0.id != "atlas" }
        let extra = (order.count...10).map { Contact(id: "extra-\($0)", name: "Extra \($0)") }
        store.model.contacts = others + extra.prefix(9 - order.count) + [atlas] + extra.suffix(2)
        host.layoutSubtreeIfNeeded()
        precondition(store.bots[8].id == "atlas")
        pressDigit("9", code: 25)
        try await wait(host) { store.thread === chat }
        precondition(store.thread === chat, "Command-9 follows the displayed order")
        store.model.contacts = originalContacts
        host.layoutSubtreeIfNeeded()
        pressDigit("1", code: 18)
        try await wait(host) { store.selectedID == order[0] }
        precondition(store.selectedID == order[0])
        pressDigit("2", code: 19)
        try await wait(host) { store.thread === chat && findEditor(host)?.string == "草稿\n继续" }
        precondition(store.thread === chat && chat.sends == 0)
        guard let editor = findEditor(host) else { fatalError("Composer did not mount") }
        precondition(editor.string == "草稿\n继续")
        // Atlas has a deliberately failed outbox item. New text must not silently queue behind it.
        guard let failed = chat.outbox.first else { fatalError("Missing outbox fixture") }
        precondition(!store.canSend(chat) && chat.canRetry(failed))
        let files = HermesVoiceDraft.forChat(chat)
        files.edit(failed, in: chat, store: store)
        precondition(chat.outbox.first == failed && store.model.drafts[chat.contactID] == "草稿\n继续")
        store.model.drafts[chat.contactID] = ""
        files.edit(failed, in: chat, store: store)
        try await wait(host) { editor.string == failed.text }
        precondition(store.canSend(chat) && editor.string == failed.text)
        try await checkGlass(in: window, host: host, editor: editor, chat: chat)
        try await checkSlashCommands(in: window, host: host, editor: editor, chat: chat, store: store)
        precondition(!closed, "Escape dismisses the menu before the notch")
        try await checkPicker(picker, chat: chat, other: forge, store: store, host: host)
        precondition(findEditor(host) === editor && store.model.drafts[chat.contactID] == editor.string)
        checkProjection(editor: editor, chat: chat)
        func pressReturn(_ flags: NSEvent.ModifierFlags = []) {
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        }
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        precondition(closed && store.model.drafts["atlas"] == editor.string)
        let before = chat.sends
        pressReturn(.shift)
        precondition(chat.sends == before && store.model.drafts["atlas"].hasSuffix("\n"))
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText())
        pressReturn()
        precondition(chat.sends == before, "Return during composition must not send")
        editor.unmarkText()
        pressReturn()
        precondition(chat.sends == before + 1 && store.model.drafts["atlas"].isEmpty)
        try await wait(host) { editor.string.isEmpty }
        precondition(editor.string.isEmpty)
        window.orderOut(nil)
        window.contentView = nil
        store.setVisible(false)
        pressDigit("1", code: 18)
        precondition(store.selectedID == "atlas", "Closing Chat must remove its shortcuts")
        store.setVisible(true)
        precondition(store.thread === chat && chat.state.isRunning && chat.state.items.count > count)
        store.setVisible(false)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while chat.state.isRunning && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        store.setVisible(true)
        precondition(store.thread === chat && !chat.state.isRunning && chat.state.items.count >= count + 2)
        try await checkLiveReplies(in: window, host: host, chat: chat)
        try await HermesHistoryTests.run()
        try await HermesHistoryTests.checkSegmentedReply()
        try await HermesHistoryTests.checkReplyMotion()
        try await checkReopening(store: store, chat: chat)
        if let path = ProcessInfo.processInfo.environment["NOTCH_DEMO_SCREENSHOT"] {
            // Use a fresh view for the short documentation fixture. Its lazy row
            // estimates must never be shared with the long transcript under test.
            let size = NSSize(width: size.width, height: 688)
            let sample = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            sample.alphaValue = 0
            sample.ignoresMouseEvents = true
            sample.appearance = NSAppearance(named: .darkAqua)
            chat.sideQuestions = []
            store.model.drafts[chat.contactID] = ""
            let now = Date().timeIntervalSince1970
            chat.state = ThreadState(history: [
                HistoryMessage(role: "user", text: "搜索结果页改好了吗？发张截图给我看看。", timestamp: now - 150),
                HistoryMessage(role: "assistant", text: "改好了。筛选栏会自动换行，最后一条结果也不会被页脚挡住了。\nMEDIA:\(DemoPictures.desktopPath)", timestamp: now - 142),
                HistoryMessage(role: "user", text: "再用语音说下今天的巡检结果吧。", timestamp: now - 82),
                HistoryMessage(role: "assistant", text: "三台服务器都运行正常，需要留意一下数据库的磁盘空间。\nMEDIA:\(DemoMedia.voiceMemoPath)", timestamp: now - 75),
            ], running: false)
            let host = chatHost(size)
            sample.contentView = host
            sample.orderFrontRegardless()
            defer { sample.orderOut(nil) }
            try await Task.sleep(for: .seconds(2))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("No bitmap") }
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        print("Passed: \(count) history rows, Command-1/2/3/9 switching, pending approval, reopening, drafts, IME, newline, sending and background reply")
    }

    @MainActor @Observable fileprivate final class Presentation {
        var active = true
    }

    private struct ReopeningFixture: View {
        let presentation: Presentation
        @State private var picker = HermesAttachmentPicker()
        @State private var preview = HermesImagePreview()

        var body: some View {
            HermesChatSlot(active: presentation.active, onClose: {})
                .environment(picker)
                .environment(preview)
                .frame(width: 706, height: 630)
        }
    }

    @MainActor
    private static func checkReopening(store: HermesChatStore, chat: ChatThread) async throws {
        let presentation = Presentation()
        let host = NSHostingView(rootView: ReopeningFixture(presentation: presentation))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 706, height: 630),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        func history(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width >= 705 { return scroll }
            return view.subviews.lazy.compactMap { history($0) }.first
        }
        try await wait(host) { findEditor(host) != nil && history(host) != nil }
        guard let mounted = history(host) else { fatalError("No history") }
        let draft = store.model.drafts[chat.contactID]
        for _ in 0..<4 {
            store.setVisible(false)
            presentation.active = false
            try await wait(host) { findEditor(host) == nil }
            precondition(findEditor(host) == nil && store.thread == nil && store.model.visibleContactID == nil)
            try await Task.sleep(for: .milliseconds(60))
            presentation.active = true
            store.setVisible(true)
            try await wait(host) { findEditor(host) != nil }
            precondition(history(host) === mounted && store.thread === chat && findEditor(host)?.string == draft,
                         "Quick reopens should reuse the transcript and remount the editor")
        }
        presentation.active = false
        store.setVisible(false)
        try await wait(host) { history(host) == nil }
        precondition(history(host) == nil, "A closed chat must release its temporary layout")
        store.setVisible(true)
        print("Passed: rapid reopens, editor removal, read state and transcript cache expiry")
    }

    @MainActor
    private static func checkGlass(in window: NSWindow, host: NSView, editor: NSTextView, chat: ChatThread) async throws {
        let size = CGSize(width: 40, height: 40)
        let lifted = HermesGlassTransform(size: size, drag: .zero, field: false)
        let pulled = HermesGlassTransform(size: size, drag: CGSize(width: 100, height: 0), field: false)
        let neutral = HermesGlassTransform(size: size, drag: nil, field: false)
        precondition(lifted.scale.width > 1 && lifted.scale.height == lifted.scale.width)
        precondition(pulled.scale.width > lifted.scale.width && pulled.scale.height < lifted.scale.height)
        precondition((0...24).contains(pulled.offset.width) && pulled.offset.height == 0)
        precondition(neutral.scale == CGSize(width: 1, height: 1) && neutral.offset == .zero)

        // Exercise the actual send button without submitting or asking for permission.
        let text = editor.string
        let sends = chat.sends
        let point = NSPoint(x: host.bounds.width - HermesChatLayout.composerInset - 24,
                            y: HermesChatLayout.composerInset + 20)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let location = kind == .leftMouseDown ? point : NSPoint(x: point.x - 94, y: point.y + 56)
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            try await Task.sleep(for: .milliseconds(75))
        }
        precondition(chat.sends == sends && editor.string == text && findEditor(host) === editor)
    }

    @MainActor
    private static func checkSlashCommands(in window: NSWindow, host: NSView, editor: NSTextView,
                                           chat: ChatThread, store: HermesChatStore) async throws {
        let source = editor.string
        let sends = chat.sends
        let catalog = chat.availableCommands
        precondition(catalog.count > 6 && catalog.contains { $0.name == "/status" })
        for ordinary in ["https://example.org/docs", "/usr/bin", "1/2", "hello/", "//", "/status ", "/a\n"] {
            precondition(HermesSlashQuery(ordinary) == nil)
        }
        let query = HermesSlashQuery("帮我 📝 /Re")!
        let options = query.matches(in: catalog)
        precondition(options.first?.name == "/release-notes" && options.last?.name == "/compress")
        precondition(HermesSlashQuery("/status")!.matches(in: catalog).isEmpty)

        func draft(_ text: String) async throws {
            store.model.drafts[chat.contactID] = text
            try await wait(host) { editor.string == text }
            precondition(editor.string == text)
            window.makeFirstResponder(editor)
            try await Task.sleep(for: .milliseconds(70))
        }
        func key(_ code: UInt16, _ char: String, _ flags: NSEvent.ModifierFlags = []) {
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!)
        }
        try await draft("/")
        key(126, "\u{f700}")
        key(48, "\t")
        precondition(store.thread === chat && editor.string == catalog.last!.name + " ", "Up wraps and Tab completes, got \(editor.string.debugDescription), caret \(editor.selectedRange()), bot \(store.selectedID ?? "-")")
        try await draft("前文 📝 /rel")
        key(36, "\r")
        precondition(editor.string == "前文 📝 /release-notes " && chat.sends == sends)
        try await draft("/st")
        key(53, "\u{1b}")
        key(125, "\u{f701}")
        precondition(editor.string == "/st")
        try await draft("/bt")
        key(36, "\r")
        precondition(editor.string == "/btw " && chat.sends == sends)
        key(36, "\r")
        precondition(chat.sends == sends && editor.string == "/btw ", "An empty side question is not a prompt")
        try await draft("   /btw  ")
        key(36, "\r")
        precondition(chat.sends == sends && editor.string == "   /btw  ")
        try await draft("正文 /st")
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.insertText("字", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(70))
        key(126, "\u{f700}")
        precondition(editor.selectedRange().location == 0 && editor.string == "正字文 /st",
                     "Editing earlier text must leave the arrow keys with AppKit")
        try await draft("/st")
        key(36, "\r", .shift)
        precondition(chat.sends == sends && editor.string == "/st\n")
        try await draft("/st")
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        key(36, "\r")
        precondition(chat.sends == sends && !editor.string.hasSuffix("/status "))
        editor.unmarkText()
        try await draft(source)
        precondition(chat.sends == sends && store.thread === chat)
        print("Passed: per-agent slash commands, filtering, keyboard selection, IME, paths and argument handling")
    }

    /// Create panels without displaying them or interacting with the real desktop.
    @MainActor
    private static func checkPicker(_ picker: HermesAttachmentPicker, chat: ChatThread,
                                    other: ChatThread, store: HermesChatStore, host: NSView) async throws {
        let draft = HermesVoiceDraft.forChat(chat)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let data = DemoPictures.files[DemoPictures.desktopPath]!
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        func prepare() async throws -> NSOpenPanel {
            var result: NSOpenPanel?
            picker.begin(for: chat, canPresent: { store.thread === chat }) { result = $0 }
            precondition(picker.isActive && result == nil, "Claim the notch before touching AppKit")
            picker.begin(for: chat, canPresent: { true }) { _ in preconditionFailure("Duplicate picker") }
            try await wait(host) { result != nil }
            guard let result else { fatalError("Picker did not become ready") }
            return result
        }
        picker.begin(for: chat, canPresent: { true }) { _ in preconditionFailure("Cancelled during collapse") }
        picker.cancel(for: chat)
        precondition(!picker.isActive)
        picker.begin(for: chat, canPresent: { false }) { _ in preconditionFailure("Owner no longer active") }
        try await wait(host) { !picker.isActive }
        precondition(!picker.isActive)

        let first = try await prepare()
        picker.cancel(for: other)
        precondition(picker.isActive)
        let cancelled = await picker.finish(first, urls: [], store: store)
        precondition(cancelled && !picker.isActive && draft.attachments.isEmpty)

        let stale = try await prepare()
        picker.cancel(for: chat)
        let second = try await prepare()
        let refocus = await picker.finish(stale, urls: [url], store: store)
        precondition(!refocus && picker.isActive && draft.attachments.isEmpty)
        let ready = await picker.finish(second, urls: [url], store: store)
        precondition(ready && !picker.isActive && draft.attachments.count == 1 && draft.thumbnails.count == 1)
        draft.remove(draft.attachments[0])

        let unreadable = try await prepare()
        let missing = url.appendingPathExtension("missing")
        let failed = await picker.finish(unreadable, urls: [missing], store: store)
        precondition(failed && !picker.isActive && draft.attachments.isEmpty && draft.problem != nil)
        draft.problem = nil
        print("Passed: attachment picker cancellation, stale callbacks, preview and read failure")
    }

    @MainActor
    private static func checkMarkdownCopy() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let source = """
        ## 标题

        | 时间 | 动作 |
        | --- | --- |
        | 20:00 | **预览** |

        ![图](https://example.invalid/sample.png)

        ```swift
        print("Hermes")
        ```

        """
        precondition(HermesMessageClipboard.copyMarkdown(source, to: board))
        precondition(board.string(forType: .string) == source)
        precondition(!HermesMessageClipboard.copyMarkdown("", to: board))
        precondition(board.string(forType: .string) == source)
    }

    @MainActor
    private static func checkImageBackgrounds() {
        for outgoing in [false, true] {
            for transparent in [false, true] {
                let bubble = HermesBubble(bot: nil, outgoing: outgoing) {
                    Color.clear.frame(width: 80, height: 80)
                        .preference(key: ChatImageTransparency.self, value: transparent)
                }
                let renderer = ImageRenderer(content: bubble.frame(width: 480))
                guard let image = renderer.cgImage else { fatalError("Bubble did not render") }
                let bitmap = NSBitmapImageRep(cgImage: image)
                let x = outgoing ? bitmap.pixelsWide - 60 : 100
                let alpha = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)!.alphaComponent
                precondition(transparent ? alpha == 0 : alpha > 0, "Unexpected chat image fill")
            }
        }
    }

    @MainActor
    private static func checkBubbleFooters() {
        func height(withTime: Bool, width: CGFloat, locale: String) -> CGFloat {
            let bubble = HermesBubble(bot: nil, outgoing: false,
                                      date: withTime ? .now : nil, copySource: "Reply") {
                Color.clear.frame(width: width, height: 40)
            }
            return NSHostingView(rootView: bubble.frame(width: 570)
                .environment(\.locale, Locale(identifier: locale))).fittingSize.height
        }
        for width: CGFloat in [16, 270] {
            for locale in ["en_US", "zh_CN"] {
                let copyOnly = height(withTime: false, width: width, locale: locale)
                let stamped = height(withTime: true, width: width, locale: locale)
                precondition(copyOnly > 40 && stamped == copyOnly,
                             "A timestamp shares the existing copy row even on a short reply")
            }
        }
    }

    private static func checkTransition() {
        let from = CGRect(x: 54, y: 500, width: 648, height: 40)
        let to = CGRect(x: 530, y: 395, width: 172, height: 35)
        let start = HermesFlightMotion(seconds: 0)
        precondition(start.frame(from: from, to: to) == from)
        precondition(start.sourceAlpha == 1 && start.bodyAlpha == 0 && start.stampAlpha == 0)
        let hold = HermesFlightMotion(seconds: 0.07)
        precondition(hold.horizontal > 0 && hold.vertical == 0)
        let glide = HermesFlightMotion(seconds: 0.185)
        precondition(glide.horizontal == 1 && (0.55...0.6).contains(glide.vertical))
        precondition(glide.sourceAlpha == 0 && glide.bodyAlpha == 1 && glide.stampAlpha < 1)
        let finish = HermesFlightMotion(seconds: HermesFlightMotion.duration)
        precondition(finish.frame(from: from, to: to) == to && finish.stampAlpha == 1)
    }

    @MainActor
    private static func checkProjection(editor: NSTextView, chat: ChatThread) {
        let original = chat.state
        defer { chat.state = original }
        let flight = HermesSendFlight()
        flight.textView = editor
        flight.viewport = CGRect(x: 0, y: 0, width: 680, height: 360)
        flight.field = CGRect(x: 50, y: 370, width: 630, height: 40)
        flight.editor = CGRect(x: 64, y: 377, width: 500, height: 25)
        let draft = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!draft.isEmpty)
        flight.send(chat) {}
        precondition(flight.active == nil, "No echo for a refused submission")
        flight.send(chat) { chat.state.sendLocally("earlier queue entry") }
        precondition(flight.active == nil, "A released queue item must not inherit the new draft")
        flight.nearBottom = false
        flight.send(chat) { chat.state.sendLocally(draft) }
        precondition(flight.active == nil, "No animation while reading older messages")
        flight.nearBottom = true
        flight.send(chat) { chat.state.sendLocally(draft) }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(flight.active == nil)
        } else {
            precondition(flight.active?.itemID == chat.state.items.last?.id)
            flight.moveHistory(by: 123)
            flight.moveHistory(by: -35)
            precondition(flight.historyOffset == 88)
        }
        flight.cancel()
        precondition(flight.active == nil && flight.historyOffset == 0)
        flight.send(target: .maus("fixture-send")) { false }
        precondition(flight.active == nil, "Refused companion send cannot animate")
        flight.send(target: .maus("fixture-send")) { true }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(flight.active?.target == .maus("fixture-send"))
        }
        flight.cancel()
    }

    /// Measure the rendered transcript. The model receives every delta even when a
    /// stale bubble on screen is stuck displaying only the first word.
    @MainActor
    private static func checkLiveReplies(in window: NSWindow, host: NSView, chat: ChatThread) async throws {
        chat.sideQuestions = []
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        func event(_ type: String, _ payload: JSONValue = [:]) {
            chat.apply(GatewayEvent(type: type, sessionID: "fixture", seq: nil, payload: payload))
        }
        // Only the transcript and /btw panel span the full width of the chat.
        func panels(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView, scroll.bounds.width >= host.bounds.width - 1 { return [scroll] }
            return view.subviews.flatMap { panels($0) }
        }
        // Exercise actual wheel gestures with a large, mixed transcript. Lazy history
        // estimates change as rows scroll in. They must never drag the reader back.
        try await wait(host) { panels(host).first?.documentView?.bounds.height ?? 0 > 1_000 }
        guard let long = panels(host).first else { fatalError("Missing history") }
        func distance() -> CGFloat { long.documentView!.bounds.height - long.documentVisibleRect.maxY }
        // A locked macOS session delivers wheel phases but suppresses movement
        // even for a plain NSScrollView. Drive that same clip view during the
        // gesture in this case and keep the normal wheel path when unlocked.
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        func wheel(_ amount: Int32) async throws {
            for phase in [1, 2, 4] {
                let input = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: phase == 2 ? amount : 0, wheel2: 0, wheel3: 0)!
                input.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                long.scrollWheel(with: NSEvent(cgEvent: input)!)
                if locked && phase == 2 {
                    let clip = long.contentView
                    let bounds = clip.bounds.offsetBy(dx: 0, dy: -CGFloat(amount))
                    clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                    long.reflectScrolledClipView(clip)
                }
                try await Task.sleep(for: .milliseconds(55))
            }
        }
        event("message.start")
        event("message.delta", ["text": "## Streaming Markdown"])
        try await Task.sleep(for: .milliseconds(260))
        for word in ["Second", "Third"] {
            let delta = String(repeating: "\n- **" + word + "** \u{2014} 进度", count: 32)
            event("message.delta", ["text": .string(delta)])
            try await Task.sleep(for: .milliseconds(350))
        }
        for _ in 0..<12 { try await wheel(130) }
        try await Task.sleep(for: .milliseconds(350))
        precondition(distance() > 100, "Scrolling up must leave the end of a long streamed reply")
        event("message.delta", ["text": .string(String(repeating: "\nmore", count: 16))])
        try await Task.sleep(for: .milliseconds(270))
        precondition(distance() > 100, "New text must not take over while reading older messages")
        for _ in 0..<8 { try await wheel(-900) }
        try await wait(host) { distance() < 12 }
        precondition(distance() < 12, "User can scroll back to latest")
        event("message.complete", ["text": "Done", "status": "complete"])
        for count in [0, 1, 3] {
            chat.state = ThreadState(history: [], running: false)
            try await wait(host) { long.documentView!.bounds.height <= 30 }
            if count == 3 {
                chat.state = ThreadState(history: [HistoryMessage(role: "user", text: "Earlier"),
                                                   HistoryMessage(role: "assistant", text: "Previous reply")], running: false)
            }
            if count > 0 {
                chat.noteSent()
                chat.state.sendLocally("Question")
            }
            event("message.start")
            event("message.delta", ["text": "First"])
            try await wait(host) { long.documentView!.bounds.height >= 48 + CGFloat(count) * 25 }
            try await Task.sleep(for: .milliseconds(220))
            precondition(chat.state.items.count == count && long.documentView!.bounds.height < 350,
                         "Measure the first line with \(count) preceding rows")
            var text = "First"
            for word in ["Second", "Third"] {
                let previous = long.documentView!.bounds.height
                let delta = String(repeating: "\n" + word, count: 32)
                text += delta
                event("message.delta", ["text": .string(delta)])
                try await wait(host) { long.documentView!.bounds.height > previous + 200 && distance() <= 12 }
                let height = long.documentView!.bounds.height
                precondition(chat.state.isRunning && height > previous + 200,
                             "Streaming after \(count) rows stalled at \(height) pt")
                precondition(distance() <= 12, "Stream after \(count) rows missed bottom by \(distance()) pt")
            }
            event("message.complete", ["text": .string(text), "status": "complete"])
            try await Task.sleep(for: .milliseconds(240))
            try await wait(host) { long.documentView!.bounds.height > 1000 && distance() <= 12 }
            precondition(long.documentView!.bounds.height > 1000 && distance() <= 12,
                         "Completed reply after \(count) rows missed bottom by \(distance()) pt")
        }
        let transcript = long
        let history = chat.state.items
        chat.sideQuestions = [SideQuestion(id: "local-test", question: "Status?", answer: .waiting)]
        try await wait(host) { panels(host).count == 2 }
        precondition(panels(host).count == 2, "Show the pending /btw question")
        let answer = String(repeating: "A long response.\n", count: 20)
        event("btw.complete", ["task_id": "test", "question": "Status?", "text": .string(answer)])
        try await wait(host) {
            panels(host).contains { $0 !== transcript && ($0.documentView?.bounds.height ?? 0) > $0.bounds.height }
        }
        guard let side = panels(host).first(where: { $0 !== transcript }) else { fatalError("Missing answer") }
        precondition(side.documentView!.bounds.height > side.bounds.height, "Long side answers scroll independently")
        precondition(chat.state.items == history)
        chat.dismiss(chat.sideQuestions[0])
        try await wait(host) { panels(host).count == 1 }
        precondition(panels(host).count == 1)
        print("Passed: streaming Markdown, scrolling through long history, following the latest word and /btw answers")
    }

    /// Exercise the shared Telegram composer with the same editable binding and
    /// controls used by the MausBot backend, without an account or network.
    @MainActor @Observable
    final class ComposerDraft {
        private(set) var text = ""
        var sends = 0
        var echo: String?
        let flight = HermesSendFlight()
        func edit(_ value: String) { text = value }
        func submit() {
            flight.send(target: .maus("fixture-row")) {
                guard !text.isEmpty else { return false }
                echo = text; edit(""); sends += 1
                return true
            }
        }
    }

    private struct ComposerFixture: View {
        let draft: ComposerDraft
        var body: some View {
            let flight = draft.flight
            VStack {
                ScrollView {
                    if let echo = draft.echo {
                        TelegramMessageBubble(outgoing: true, target: .maus("fixture-row"), date: Date(),
                                              avatar: { Color.clear }, content: { Text(echo) })
                        TelegramMessageBubble(outgoing: false, avatar: {
                            Circle().fill(.blue)
                        }, content: { HermesWorkingStatus(status: nil) })
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FlightSpace.chat)) } action: { flight.viewport = $0 }
                .hermesFlightViewport()
                TelegramComposerLayout(draft: draft.text, name: "MausBot", expanded: !draft.text.isEmpty,
                                       hasInline: !draft.text.isEmpty, flight: flight,
                                       attachment: {
                    TelegramComposerIcon(symbol: "paperclip", label: "Attach files") {}
                        .composerGlass(in: .circle)
                }, editor: {
                    HermesEditor(text: Binding(get: { draft.text }, set: { draft.edit($0) }),
                                 font: .systemFont(ofSize: 14),
                                 submit: { draft.submit() }, cycle: { _ in }, onClose: {},
                                 paste: { _ in false }, commandKey: { _ in false })
                }, inline: {
                    TelegramComposerIcon(symbol: "mic", label: "Record", size: 32) {}
                }, send: {
                    TelegramComposerSend(accent: .blue, enabled: !draft.text.isEmpty) { draft.submit() }
                }, trailing: {
                    if draft.text.isEmpty { TelegramComposerIcon(symbol: "mic", label: "Record") {} }
                })
            }.hermesSendOverlay(flight).frame(width: 700, height: 250).background(.black)
        }
    }

    @MainActor
    private static func checkSharedComposer() async throws {
        let draft = ComposerDraft()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 250),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ComposerFixture(draft: draft))
        window.contentView = host
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await wait(host) { findEditor(host) != nil }
        guard let editor = findEditor(host) else { fatalError("Shared composer editor missing") }
        precondition(editor.bounds.width > 100 && editor.bounds.height >= 20)
        precondition(window.makeFirstResponder(editor))
        editor.insertText("hello", replacementRange: editor.selectedRange())
        try await wait(host) { draft.text == "hello" }
        precondition(draft.text == "hello")
        editor.insertText(" 昔涟", replacementRange: editor.selectedRange())
        try await wait(host) { draft.text == "hello 昔涟" }
        precondition(draft.text == "hello 昔涟")
        precondition(findEditor(host) === editor, "Send control must not replace the text editor")
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        precondition(draft.text.hasSuffix("\n") && draft.sends == 0)
        try await wait(host) { !draft.flight.field.isEmpty && !draft.flight.editor.isEmpty && !draft.flight.viewport.isEmpty }
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        precondition(draft.sends == 1 && draft.text.isEmpty && draft.echo?.hasPrefix("hello 昔涟") == true)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(draft.flight.active?.target == .maus("fixture-row"), "Companion send must use the shared flight")
        }
        print("Passed: shared Telegram composer input, control expansion, Chinese text, Shift-Return, Return and companion send flight")
    }

    @MainActor
    private static func wait(_ host: NSView, for condition: () -> Bool) async throws {
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor
    private static func findEditor(_ view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView, editor.isEditable { return editor }
        for child in view.subviews {
            if let editor = findEditor(child) { return editor }
        }
        return nil
    }
}
