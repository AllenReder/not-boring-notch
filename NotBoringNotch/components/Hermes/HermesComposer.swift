import AppKit
import AVFoundation
import HermesKit
import SwiftUI
import UniformTypeIdentifiers

/// One picker belongs to one notch, even when several screens show a panel.
/// Keep the session alive through thumbnail generation, without changing the
/// user's preferred height or unmounting the composer that presented it.
@MainActor @Observable
final class HermesAttachmentPicker {
    private final class Request {
        weak var recipient: ChatThread?
        var panel: NSOpenPanel?

        init(_ chat: ChatThread) { recipient = chat }
    }

    private var current: Request?

    var isActive: Bool { current != nil }

    func begin(for chat: ChatThread, canPresent: @escaping () -> Bool,
               present: @escaping (NSOpenPanel) -> Void) {
        guard !isActive, !HermesVoiceRecorder.requestingPermission,
              HermesVoiceDraft.forChat(chat).canAttach else { return }
        let request = Request(chat)
        // ContentView supplies the surface animation. Even constructing an open
        // panel can block AppKit, so wait for that transaction to finish first.
        withAnimation(nil, completionCriteria: .removed) {
            current = request
        } completion: { [weak self, weak request] in
            Task { @MainActor in
                guard let self, let request, self.current === request else { return }
                guard canPresent() else { self.current = nil; return }
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.image]
                panel.allowsMultipleSelection = true
                panel.canChooseDirectories = false
                guard self.current === request else { return }
                request.panel = panel
                present(panel)
            }
        }
    }

    /// A stale panel can finish after a new thread (or a new panel) took over.
    func finish(_ panel: NSOpenPanel, urls: [URL], store: HermesChatStore) async -> Bool {
        guard let request = current, request.panel === panel else { return false }
        if let recipient = request.recipient, store.thread === recipient, !urls.isEmpty {
            await HermesVoiceDraft.forChat(recipient).importImages(urls)
        }
        guard current === request else { return false }
        current = nil
        return request.recipient != nil && store.thread === request.recipient
    }

    func cancel(for chat: ChatThread) {
        guard current?.recipient === chat else { return }
        cancel()
    }

    func cancel() {
        guard let request = current else { return }
        current = nil
        request.panel?.cancel(nil)
    }
}

struct HermesComposer: View {
    let chat: ChatThread
    let name: String
    let onClose: () -> Void
    @Environment(HermesSendFlight.self) private var flight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store = HermesChatStore.shared
    private var accent: Color {
        let color = HermesAppearance.shared.color
        return color == .blue ? Color(red: 40/255, green: 156/255, blue: 239/255) : color.fill
    }
    private var files: HermesVoiceDraft { .forChat(chat) }
    @State private var recorder = HermesVoiceRecorder()
    @State private var discardEarlier = false
    @State private var player: AVAudioPlayer?
    @Environment(HermesAttachmentPicker.self) private var picker

    private var canSend: Bool {
        !files.busy && !recorder.active && store.canSend(chat, hasAttachments: !files.attachments.isEmpty)
    }

    var body: some View {
        VStack(spacing: 6) {
            if let problem = recorder.problem ?? files.problem {
                HStack {
                    Text(problem).lineLimit(2)
                    Spacer()
                    if recorder.denied, recorder.problem != nil {
                        Button("Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    Button("Dismiss") { recorder.problem = nil; files.problem = nil }
                }
                .foregroundStyle(.orange)
                .font(.caption)
            }
            if let saved = files.unuploaded {
                HStack(spacing: 7) {
                    Label("Upload paused", systemImage: "paperclip").foregroundStyle(.orange)
                    Text(verbatim: saved.caption.isEmpty ? saved.files[0].name : saved.caption)
                        .lineLimit(1).help(saved.caption)
                    Spacer(minLength: 0)
                    Button("Restore draft") { files.restoreUnuploaded(in: chat, store: store) }
                        .disabled(!store.model.drafts[chat.contactID].isEmpty)
                        .help("Clear the message box before restoring this draft.")
                    Button("Discard…") { discardEarlier = true }
                        .confirmationDialog("Discard the previous draft and its attachments?", isPresented: $discardEarlier) {
                            Button("Discard", role: .destructive) { files.discardUnuploaded() }
                        }
                }
                .font(.caption)
                .controlSize(.small)
            }
            if files.transcriptionFailed {
                HStack {
                    Text("Voice transcription unavailable.").foregroundStyle(.orange)
                    Spacer()
                    Button("Send without transcript") { submit(audioOnly: true) }
                    Button("Retry") { submit() }
                }
                .disabled(!canSend)
                .font(.caption)
            }
            if !files.attachments.isEmpty {
                previews
            }
            if recorder.active {
                recording
                    .padding(5)
                    .composerGlass(in: .capsule)
            } else {
                GlassEffectContainer(spacing: 6) { input }
            }
        }
        .padding([.horizontal, .bottom], HermesChatLayout.composerInset)
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .onDisappear {
            recorder.cancel()
            stopPreview()
            picker.cancel(for: chat)
        }
        .task(id: player.map(ObjectIdentifier.init)) {
            guard let current = player else { return }
            while current.isPlaying && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
            }
            if current === player { player = nil }
        }
    }

    private enum Action { case voice, stop, upload, send }

    private var primaryAction: Action {
        if files.busy || chat.isUploading { return .upload }
        if chat.state.isRunning && !canSend { return .stop }
        let draft = store.model.drafts[chat.contactID]
        return files.attachments.isEmpty && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .voice : .send
    }

    private var input: some View {
        let draft = Binding<String>(
            get: { store.model.drafts[chat.contactID] },
            set: { if store.thread === chat { store.model.drafts[chat.contactID] = $0 } }
        )
        let action = primaryAction
        let expanded = action == .send
        // Keep recording available for a captioned note while typing or waiting for a reply.
        let inlineMic = (expanded || action == .stop) && files.voiceNote == nil
        // When several lines disappear, the outer stack already relocates the
        // editor. A second vertical interpolation here detaches it from the buttons.
        let collapsesLines = (flight.active?.field.height ?? 0) > 41
        let motion: Animation = expanded
            ? .timingCurve(0.35, 1.35, 0.5, 1, duration: 0.5)
            : .easeOut(duration: 0.22)
        return HStack(alignment: .bottom, spacing: 10) {
            icon("paperclip", "Attach images", size: 40, action: chooseImages)
                .composerGlass(in: .circle, interactive: true)
                .disabled(!files.canAttach)
            HermesEditor(text: draft, font: .systemFont(ofSize: HermesAppearance.shared.textSize),
                         submit: { submit() }, cycle: store.cycle, onClose: onClose, paste: paste)
                .hermesFlightEditor()
                .overlay(alignment: .topLeading) {
                    if draft.wrappedValue.isEmpty {
                        Text("Message \(name)")
                            .font(.system(size: HermesAppearance.shared.textSize))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                            .allowsHitTesting(false)
                            .lineLimit(1)
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    }
                }
                .accessibilityLabel("Message \(name)")
                .padding(.vertical, 4)
                .padding(.leading, 14)
                .padding(.trailing, (expanded ? 50 : 14) + (inlineMic ? 32 : 0))
                .frame(maxWidth: .infinity, minHeight: 40)
                .composerGlass(in: .rect(cornerRadius: 20, style: .circular))
                .hermesFlightSource()
                .overlay(alignment: .bottomTrailing) {
                    if inlineMic {
                        microphone(size: 32)
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.bottom, 4)
                            .padding(.trailing, expanded ? 48 : 6)
                    }
                }
                // Grow over the 40 pt voice control and its 10 pt gap without replacing the editor.
                .padding(.trailing, expanded ? 0 : 50)
                .animation(reduceMotion || collapsesLines ? nil : motion, value: expanded)
                .overlay(alignment: .bottomTrailing) {
                    controls(action)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: action)
                }
        }
    }

    private func microphone(size: CGFloat) -> some View {
        icon("mic", "Record voice message", size: size) {
            HermesVoiceClip.pauseCurrent()
            recorder.start(into: files)
        }
        .disabled(!files.canAttach)
    }

    private func controls(_ action: Action) -> some View {
        let send = action == .send
        return ZStack {
            switch action {
            case .voice:
                microphone(size: 40).composerGlass(in: .circle, interactive: true)
            case .stop:
                icon("stop.fill", "Stop reply", size: 40) { chat.stop() }
                    .composerGlass(in: .circle, interactive: true)
                    .disabled(!chat.canSend)
            case .upload:
                ProgressView().controlSize(.small).frame(width: 40, height: 40)
                    .composerGlass(in: .circle)
            case .send:
                EmptyView()
            }
            Button { submit() } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .offset(x: send ? 0 : -22, y: send ? 0 : 18)
                    .animation(reduceMotion || !send ? nil :
                        .interpolatingSpring(stiffness: 555.027, damping: 47.118), value: send)
                    .frame(width: 40, height: 32)
                    .background(accent)
                    .clipShape(Capsule())
                    .contentShape(Capsule())
            }
            .disabled(!send || !canSend)
            .allowsHitTesting(send)
            .accessibilityHidden(!send)
            .accessibilityLabel("Send")
            .help("Send")
            .opacity(send ? 1 : 0)
        }
        .frame(height: 40)
        .padding(.trailing, send ? 4 : 0)
    }

    private func icon(_ symbol: String, _ label: LocalizedStringKey, size: CGFloat = 30,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size == 40 ? 19 : 16, weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }

    private var recording: some View {
        HStack(spacing: 10) {
            icon("xmark", "Discard recording") { recorder.cancel() }
            Circle().fill(.red).frame(width: 8, height: 8)
            Text(HermesVoiceRecorder.clock(recorder.seconds)).monospacedDigit()
            Canvas { context, size in
                let samples = recorder.levels.suffix(Int(size.width / 4))
                for (index, sample) in samples.enumerated() {
                    let height = max(3, sample * size.height)
                    let rect = CGRect(x: CGFloat(index) * 4, y: (size.height-height)/2, width: 2.5, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.25), with: .color(.white.opacity(0.84)))
                }
            }
            .frame(height: 24)
            .background(Color.white.opacity(0.15).frame(height: 1))
            icon("stop.fill", "Finish recording") { recorder.finish(into: files) }
                .background(.red, in: Circle())
        }
    }

    private var previews: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(files.attachments) { item in
                    HStack(spacing: 4) {
                        if let thumbnail = files.thumbnails[item.id] {
                            HermesDraftImage(attachment: item, thumbnail: thumbnail)
                        } else if VoiceNote.isVoiceNote(item.name) {
                            icon(player == nil ? "play.fill" : "stop.fill",
                                 player == nil ? "Play recording" : "Stop playback") { preview(item) }
                                .foregroundStyle(accent)
                            Image(systemName: "waveform")
                            Text(HermesVoiceRecorder.clock(files.duration))
                                .monospacedDigit()
                                .padding(.horizontal, 4)
                        }
                        icon("xmark.circle.fill", "Remove attachment") {
                            if item.id == files.voiceNote?.id { stopPreview() }
                            files.remove(item)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .frame(height: 40)
                    .padding(3)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .scrollIndicators(.hidden)
        .disabled(files.busy)
    }

    private func preview(_ item: Attachment) {
        if player != nil { return stopPreview() }
        HermesVoiceClip.pauseCurrent()
        guard let audio = try? AVAudioPlayer(data: item.data), audio.play() else {
            files.problem = String(localized: "Could not play this recording.")
            return
        }
        player = audio
    }

    private func stopPreview() {
        player?.stop()
        player = nil
    }

    private func submit(audioOnly: Bool = false) {
        guard canSend else { return }
        if files.attachments.isEmpty {
            flight.send(chat) { store.send(chat) }
        } else {
            stopPreview()
            files.send(chat: chat, audioOnly: audioOnly, store: store)
        }
    }

    private func chooseImages() {
        guard store.thread === chat, let owner = flight.textView?.window ?? NSApp.keyWindow else { return }
        let session = picker
        session.begin(for: chat, canPresent: { [weak owner] in
            store.thread === chat && owner?.isKeyWindow == true && NSApp.isActive
        }) { [weak owner] panel in
            panel.begin { [weak panel] response in
                guard let panel else { return }
                let urls = response == .OK ? panel.urls : []
                Task { @MainActor in
                    guard await session.finish(panel, urls: urls, store: store),
                          let owner, owner.isVisible, NSApp.isActive,
                          NSApp.keyWindow == nil || NSApp.keyWindow === panel || NSApp.keyWindow === owner else { return }
                    owner.makeKey()
                }
            }
        }
    }

    private func paste(_ board: NSPasteboard) -> Bool {
        guard files.canAttach, store.thread === chat else { return false }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty, urls.allSatisfy({ UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }) {
            Task { await files.importImages(urls) }
            return true
        }
        // Spreadsheet selections commonly include an image alongside the text.
        guard board.availableType(from: [.string]) == nil else { return false }
        for type in [UTType.png, .jpeg, .heic, .gif, .webP, .bmp, .tiff] {
            if let data = board.data(forType: NSPasteboard.PasteboardType(type.identifier)) {
                Task { await files.appendImage(data: data, name: "Image") }
                return true
            }
        }
        return false
    }
}

/// A draft uses the same bytes that will be sent, even when the original
/// file was pasted or converted to another format during import.
private struct HermesDraftImage: View {
    let attachment: Attachment
    let thumbnail: NSImage
    @Environment(HermesImagePreview.self) private var preview
    @State private var commands = HermesImageCommands()

    private var asset: HermesImageAsset? {
        HermesImageAsset(data: attachment.data, path: attachment.name)
    }

    var body: some View {
        Image(nsImage: thumbnail)
            .resizable().scaledToFill().frame(width: 46, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { open() }
            .accessibilityLabel(Text(verbatim: attachment.name))
            .accessibilityAction { open() }
            .help(Text(verbatim: attachment.name))
            .contextMenu {
                if let asset {
                    HermesImageMenu(asset: asset, commands: commands, preview: preview)
                }
            }
            .overlay {
                if let result = commands.receipt {
                    Image(systemName: result.failed ? "exclamationmark.triangle" : "checkmark")
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.68), in: Circle())
                        .help(result.label)
                }
            }
    }

    private func open() {
        guard let asset else { return commands.report(.previewFailed) }
        commands.open(asset, in: preview)
    }
}

private extension View {
    func composerGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        // Keep an edge against a black notch even when the glass has no detail to sample.
        background(Color(red: 0.18, green: 0.23, blue: 0.28).opacity(0.52), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.75).allowsHitTesting(false))
            .glassEffect(.regular.interactive(interactive), in: shape)
    }
}

private struct HermesEditor: NSViewRepresentable {
    @Binding var text: String
    @Environment(HermesSendFlight.self) private var flight
    let font: NSFont
    let submit: () -> Void
    let cycle: (Bool) -> Void
    let onClose: () -> Void
    let paste: (NSPasteboard) -> Bool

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
        flight.textView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        if !editor.hasMarkedText(), editor.font != font { editor.font = font }
        editor.submit = submit
        editor.cycle = cycle
        editor.onClose = onClose
        editor.attachFrom = paste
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
        // Keep four lines visible even at the largest chat font, then scroll.
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let limit = max(80, lineHeight * 4 + 8)
        return CGSize(width: width, height: min(limit, max(25, ceil(bounds.height) + 8)))
    }

    private final class Editor: NSTextView {
        var submit: (() -> Void)?
        var cycle: ((Bool) -> Void)?
        var onClose: (() -> Void)?
        var edited: ((String) -> Void)?
        var attachFrom: ((NSPasteboard) -> Bool)?

        override func paste(_ sender: Any?) {
            if attachFrom?(.general) != true { super.paste(sender) }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self,
               event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "v",
               attachFrom?(.general) == true { return true }
            return super.performKeyEquivalent(with: event)
        }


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
