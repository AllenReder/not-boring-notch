import AppKit
import AVFoundation
import HermesKit
import SwiftUI
import UniformTypeIdentifiers

struct HermesComposer: View {
    let chat: ChatThread
    let name: String
    let onClose: () -> Void
    let cornerRadius: CGFloat
    private let store = HermesChatStore.shared
    private var accent: Color {
        let color = HermesAppearance.shared.color
        return color == .blue ? Color(red: 55/255, green: 123/255, blue: 244/255) : color.fill
    }
    private var files: HermesVoiceDraft { .forChat(chat) }
    @State private var recorder = HermesVoiceRecorder()
    @State private var discardEarlier = false
    @State private var player: AVAudioPlayer?
    @State private var picker: NSOpenPanel?
    private static var choosingPhotos = false
    static var presentingPanel: Bool { choosingPhotos || HermesVoiceRecorder.requestingPermission }

    private var canSend: Bool {
        !files.busy && !recorder.active && store.canSend(chat, hasAttachments: !files.attachments.isEmpty)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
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
            VStack(spacing: 6) {
                if !files.attachments.isEmpty {
                    previews
                }
                if recorder.active {
                    recording
                } else {
                    input
                }
            }
            .padding(8)
            .background(Color(red: 32/255, green: 33/255, blue: 37/255), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08)))
        }
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .onDisappear {
            recorder.cancel()
            stopPreview()
            picker?.cancel(nil)
        }
        .task(id: player.map(ObjectIdentifier.init)) {
            guard let current = player else { return }
            while current.isPlaying && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
            }
            if current === player { player = nil }
        }
    }

    private var input: some View {
        let draft = Binding<String>(
            get: { store.model.drafts[chat.contactID] },
            set: { if store.thread === chat { store.model.drafts[chat.contactID] = $0 } }
        )
        return HStack(alignment: .bottom, spacing: 8) {
            icon("plus", "Attach images", action: chooseImages)
                .background(.white.opacity(0.09), in: Circle())
                .disabled(!files.canAttach)
            HermesEditor(text: draft, font: .systemFont(ofSize: HermesAppearance.shared.textSize),
                         submit: { submit() }, cycle: store.cycle, onClose: onClose, paste: paste)
                .overlay(alignment: .topLeading) {
                    if draft.wrappedValue.isEmpty {
                        Text("Message \(name)")
                            .font(.system(size: HermesAppearance.shared.textSize))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                            .allowsHitTesting(false)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityLabel("Message \(name)")
            if files.voiceNote == nil {
                icon("mic", "Record voice message") {
                    HermesVoiceClip.pauseCurrent()
                    recorder.start(into: files)
                }
                .disabled(!files.canAttach)
            }
            if files.busy || chat.isUploading {
                ProgressView().controlSize(.small).frame(width: 30, height: 30)
            } else if chat.state.isRunning && !canSend {
                icon("stop.fill", "Stop reply") { chat.stop() }
                    .background(.white.opacity(0.15), in: Circle())
                    .disabled(!chat.canSend)
            } else {
                icon("arrow.up", "Send") { submit() }
                    .background(canSend ? accent : .white.opacity(0.11), in: Circle())
                    .disabled(!canSend)
            }
        }
    }

    private func icon(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 30, height: 30)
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
                            Image(nsImage: thumbnail)
                                .resizable().scaledToFill().frame(width: 46, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                                .help(item.name)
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
            store.send(chat)
        } else {
            stopPreview()
            files.send(chat: chat, audioOnly: audioOnly, store: store)
        }
    }

    private func chooseImages() {
        guard !Self.presentingPanel else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let owner = NSApp.keyWindow
        picker = panel
        Self.choosingPhotos = true
        panel.begin { response in
            picker = nil
            Self.choosingPhotos = false
            guard store.thread === chat else { return }
            owner?.makeKey()
            if response == .OK { Task { await files.importImages(panel.urls) } }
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

private struct HermesEditor: NSViewRepresentable {
    @Binding var text: String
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
