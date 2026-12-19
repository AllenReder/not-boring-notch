import AppKit
import HermesKit
import SwiftUI

struct HermesComposer: View {
    let chat: ChatThread
    let name: String
    let onClose: () -> Void
    private let store = HermesChatStore.shared

    var body: some View {
        let draft = Binding<String>(
            get: { store.model.drafts[chat.contactID] },
            set: { if store.thread === chat { store.model.drafts[chat.contactID] = $0 } }
        )
        let canSend = store.canSend(chat)
        HStack(alignment: .bottom, spacing: 8) {
            HermesEditor(text: draft, submit: { store.send(chat) }, cycle: store.cycle, onClose: onClose)
                .overlay(alignment: .topLeading) {
                    if draft.wrappedValue.isEmpty {
                        Text("Message \(name)")
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                            .allowsHitTesting(false)
                            .lineLimit(1)
                    }
                }
                .accessibilityLabel("Message \(name)")
            if chat.state.isRunning {
                Button { chat.stop() } label: {
                    Image(systemName: "stop.circle").font(.system(size: 22))
                }
                .disabled(!chat.canSend)
                .help("Stop reply")
                .accessibilityLabel("Stop reply")
            }
            Button { store.send(chat) } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(canSend ? Color.white : Color.white.opacity(0.24))
            }
            .disabled(!canSend)
            .help("Send")
            .accessibilityLabel("Send")
        }
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .padding(.vertical, 7)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 15))
    }
}

private struct HermesEditor: NSViewRepresentable {
    @Binding var text: String
    let submit: () -> Void
    let cycle: (Bool) -> Void
    let onClose: () -> Void
    private let font = NSFont.systemFont(ofSize: 14)

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Editor()
        editor.font = font
        editor.textColor = .white
        editor.insertionPointColor = .white
        editor.drawsBackground = false
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.allowsUndo = true
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = .width
        editor.textContainerInset = NSSize(width: 0, height: 4)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        editor.submit = submit
        editor.cycle = cycle
        editor.onClose = onClose
        editor.edited = { text = $0 }
        if !editor.hasMarkedText(), editor.string != text {
            editor.string = text
            editor.undoManager?.removeAllActions(withTarget: editor)
            let end = NSRange(location: (text as NSString).length, length: 0)
            editor.setSelectedRange(end)
            editor.scrollRangeToVisible(end)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let bounds = (text + " ").boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return CGSize(width: width, height: min(80, max(25, ceil(bounds.height) + 8)))
    }

    private final class Editor: NSTextView {
        var submit: (() -> Void)?
        var cycle: ((Bool) -> Void)?
        var onClose: (() -> Void)?
        var edited: ((String) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }

        override func didChangeText() {
            super.didChangeText()
            edited?(string)
        }

        override func keyDown(with event: NSEvent) {
            // Ask before AppKit interprets Return. After an IME commits, the marked range is gone.
            guard !hasMarkedText(), event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
                return super.keyDown(with: event)
            }
            switch event.keyCode {
            case 36, 76: // Return, keypad Enter
                if event.modifierFlags.contains(.shift) { insertNewline(nil) }
                else if !event.isARepeat { submit?() }
            case 53: onClose?() // Escape outside IME composition
            case 48: cycle?(event.modifierFlags.contains(.shift))
            default: super.keyDown(with: event)
            }
        }
    }
}
