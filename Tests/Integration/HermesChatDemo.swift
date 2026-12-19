import AppKit
import HermesKit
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
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = HermesChatStore.shared
        precondition(store.demo)
        store.start()
        store.select("atlas", prefill: "草稿")
        store.setVisible(true)
        guard let chat = store.thread else { fatalError("No demo conversation") }
        let count = chat.state.items.count
        precondition(count >= 160 && chat.contactID == "atlas")
        store.setVisible(false)
        precondition(store.model.visibleContactID == nil)
        store.select("forge")
        store.setVisible(true)
        precondition(store.thread?.approvals.isEmpty == false)
        store.setVisible(false)
        store.setVisible(true)
        precondition(store.thread?.contactID == "forge" && store.thread?.approvals.isEmpty == false)
        let forge = store.thread!
        let approvals = forge.approvals.count
        let prompt = forge.approvals[0]
        store.answer(forge) { forge.answer(prompt, with: .deny) }
        store.answer(forge) { forge.answer(prompt, with: .deny) }
        precondition(forge.approvals.count == approvals - 1)
        store.select("atlas", prefill: "继续")
        precondition(store.thread === chat && store.model.drafts["atlas"] == "草稿\n继续")
        precondition(store.model.drafts["forge"].isEmpty)
        let size = NSSize(width: 578, height: 396)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        var closed = false
        let host = NSHostingView(rootView: HermesChatView(onClose: { closed = true }).frame(width: size.width, height: size.height)
            .foregroundStyle(.white).background(.black))
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await wait(host) { findEditor(host) != nil }
        guard let editor = findEditor(host) else { fatalError("Composer did not mount") }
        precondition(editor.string == "草稿\n继续")
        // Atlas has a deliberately failed outbox item. New text must not silently queue behind it.
        guard let failed = chat.outbox.first else { fatalError("Missing outbox fixture") }
        precondition(!store.canSend(chat) && chat.canRetry(failed))
        chat.editUnsent(failed)
        try await wait(host) { editor.string.contains(failed.text) }
        precondition(store.canSend(chat) && editor.string == "草稿\n继续\n" + failed.text)
        if let path = ProcessInfo.processInfo.environment["NOTCH_DEMO_SCREENSHOT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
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
        print("Passed: \(count) history rows, switching, pending approval, reopening, drafts, IME, newline, sending and background reply")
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
