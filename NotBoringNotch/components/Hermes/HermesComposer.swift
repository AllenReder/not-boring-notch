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
        var panel: NSSavePanel?

        init(_ chat: ChatThread? = nil) { recipient = chat }
    }

    private var current: Request?

    var isActive: Bool { current != nil }

    /// Companion file dialogs use the same focus guard as the image picker.
    func present(_ panel: NSSavePanel, completion: @escaping @MainActor () async -> Void) {
        guard !isActive, !ChatVoiceRecorder.requestingPermission else { return }
        let request = Request()
        request.panel = panel
        current = request
        let owner = NSApp.keyWindow
        panel.begin { [weak self, weak request, weak owner] response in
            Task { @MainActor in
                guard let self, let request, self.current === request else { return }
                if response == .OK { await completion() }
                guard self.current === request else { return }
                self.current = nil
                guard let owner, owner.isVisible, NSApp.isActive,
                      NSApp.keyWindow == nil || NSApp.keyWindow === panel || NSApp.keyWindow === owner else { return }
                owner.makeKey()
            }
        }
    }

    func begin(for chat: ChatThread, canPresent: @escaping () -> Bool,
               present: @escaping (NSOpenPanel) -> Void) {
        guard !isActive, !ChatVoiceRecorder.requestingPermission,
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
    let bot: HermesKit.Contact
    let suggestions: HermesSlashSelection
    let onClose: () -> Void
    @Environment(HermesSendFlight.self) private var flight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store = HermesChatStore.shared
    private var accent: Color {
        let color = HermesAppearance.shared.color
        return color == .blue ? Color(red: 40/255, green: 156/255, blue: 239/255) : color.fill
    }
    private var files: HermesVoiceDraft { .forChat(chat) }
    @State private var recorder = ChatVoiceRecorder()
    @State private var discardEarlier = false
    @State private var player: AVAudioPlayer?
    @Environment(HermesAttachmentPicker.self) private var picker

    private struct CatalogRequest: Equatable {
        let target: ChatThread.AttachmentTarget?
        let refresh: Int
    }
    @State private var catalog: HermesSlashMenu.Catalog = .loading
    @State private var refresh = 0
    @State private var menuSpace: CGFloat = 0

    private var text: String { store.model.drafts[chat.contactID] }
    private var acceptsCommands: Bool {
        chat.canSend && !files.busy && files.attachments.isEmpty && !recorder.active && !picker.isActive
    }
    private var query: HermesSlashQuery? {
        acceptsCommands ? suggestions.query(in: text) : nil
    }
    private var matches: [SlashCommand] {
        query?.matches(in: chat.availableCommands) ?? []
    }
    private var showsMenu: Bool {
        guard let query else { return false }
        return !matches.isEmpty || query.word.isEmpty || (chat.commands.isEmpty && catalog != .ready)
    }

    private var canSend: Bool {
        guard !files.busy, !recorder.active, store.canSend(chat, hasAttachments: !files.attachments.isEmpty)
        else { return false }
        let message = text.drop(while: \.isWhitespace)
        guard files.attachments.isEmpty, message.first == "/" else { return true }
        // Never race the first commands.catalog request by sending the typed
        // command to the model as an ordinary message.
        let token = message.prefix { !$0.isWhitespace }
        if HermesSlashQuery(String(token)) == nil { return true }
        if chat.commands.isEmpty && (catalog == .loading || (catalog == .failed && showsMenu)) { return false }
        if token == "/" { return false }
        if let command = chat.commands.first(where: { $0.name.lowercased() == token.lowercased() }) {
            guard chat.availableCommands.contains(command) else { return false }
            if command.requiresArgument && message.dropFirst(token.count).allSatisfy(\.isWhitespace) { return false }
        }
        return true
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
                input
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(FlightSpace.chat)).minY } action: {
                        menuSpace = $0
                    }
                    .overlay(alignment: .top) { commandMenu }
            }
        }
        .padding([.horizontal, .bottom], HermesChatLayout.composerInset)
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .onChange(of: text) { _, value in
            suggestions.reset()
            if let editor = flight.textView, editor.string == value, !canComplete(in: editor) {
                suggestions.dismiss(value)
            }
        }
        .onChange(of: query != nil) { _, opened in
            if opened && catalog != .loading { refresh += 1 }
        }
        .task(id: CatalogRequest(target: chat.attachmentTarget, refresh: refresh)) {
            guard let target = chat.attachmentTarget else { return }
            catalog = .loading
            let loaded = await chat.loadCommands()
            guard !Task.isCancelled, chat.attachmentTarget == target else { return }
            catalog = loaded ? .ready : .failed
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { notice in
            guard let editor = notice.object as? NSTextView, editor === flight.textView,
                  editor.string == text, query != nil else { return }
            guard !canComplete(in: editor) else { return }
            // Assigning editor.string can briefly reset selection to the start.
            // Wait until AppKit has installed the final caret for this draft.
            let value = text
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor === flight.textView, editor.string == value,
                      text == value, !canComplete(in: editor) else { return }
                suggestions.dismiss(value)
            }
        }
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

    private var commandMenu: some View {
        ZStack {
            if showsMenu {
                HermesSlashMenu(bot: bot, items: matches, selection: suggestions, catalog: catalog,
                                maxHeight: min(248, menuSpace * 0.52), pick: complete, retry: { refresh += 1 })
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.12), value: showsMenu)
        .padding(.leading, 50) // Align with the text capsule, clear of the attachment control.
        .padding(.trailing, primaryAction == .send ? 0 : 50)
        .alignmentGuide(.top) { $0[.bottom] + 10 }
    }

    private func openCommands() {
        guard acceptsCommands, store.thread === chat, text.isEmpty,
              let editor = flight.textView, !editor.hasMarkedText() else { return }
        editor.window?.makeFirstResponder(editor)
        editor.insertText("/", replacementRange: NSRange(location: 0, length: 0))
    }

    private func canComplete(in editor: NSTextView) -> Bool {
        !editor.hasMarkedText() && editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0)
    }

    private func complete(_ command: SlashCommand) {
        guard store.thread === chat, let query, matches.contains(command),
              let editor = flight.textView, editor.string == text, canComplete(in: editor) else { return }
        editor.window?.makeFirstResponder(editor)
        editor.insertText(command.name + " ", replacementRange: query.range)
        suggestions.reset()
    }

    private func handleCommandKey(_ key: UInt16) -> Bool {
        guard [36, 76, 48, 53, 125, 126].contains(key), showsMenu,
              store.thread === chat, flight.textView?.string == text else { return false }
        if key == 53 {
            suggestions.dismiss(text)
            return true
        }
        let items = matches
        guard !items.isEmpty else { return false }
        switch key {
        case 125, 126: suggestions.move(key == 125 ? 1 : -1, in: items)
        case 36, 76, 48:
            if let command = suggestions.selected(in: items) { complete(command) }
        default: return false
        }
        return true
    }

    private var commandButton: some View {
        Button(action: openCommands) {
            Text(verbatim: "/").font(.system(size: 13, weight: .bold, design: .rounded))
                .frame(width: 18, height: 18)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(lineWidth: 1.4))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Commands and skills")
        .help("Commands and skills")
        .modifier(HermesGlassPress())
        .focusable(false)
    }

    private enum Action { case voice, stop, upload, send }

    private var primaryAction: Action {
        if files.busy || chat.isUploading { return .upload }
        let draft = store.model.drafts[chat.contactID]
        if chat.state.isRunning && !canSend && draft.drop(while: \.isWhitespace).first != "/" { return .stop }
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
        let showCommands = action == .voice && acceptsCommands && draft.wrappedValue.isEmpty
        // Keep recording available for a captioned note while typing or waiting for a reply.
        let inlineMic = (expanded || action == .stop) && files.voiceNote == nil
        return TelegramComposerLayout(draft: draft.wrappedValue, name: bot.name, expanded: expanded,
                                      hasInline: inlineMic || showCommands, flight: flight,
                                      attachment: {
            icon("paperclip", "Attach images", size: 40, action: chooseImages)
                .composerGlass(in: .circle, interactive: true)
                .disabled(!files.canAttach)
        }, editor: {
            HermesEditor(text: draft, font: .systemFont(ofSize: HermesAppearance.shared.textSize),
                         submit: { submit() }, cycle: store.cycle, onClose: onClose, paste: paste,
                         commandKey: handleCommandKey)
        }, inline: {
            if showCommands { commandButton }
            else if inlineMic {
                microphone(size: 32)
                    .foregroundStyle(.white.opacity(0.8))
                    .modifier(HermesGlassPress())
            }
        }, send: { sendButton }, trailing: { trailingControl(action) })
    }

    private func microphone(size: CGFloat) -> some View {
        icon("mic", "Record voice message", size: size) {
            HermesVoiceClip.pauseCurrent()
            guard files.canAttach, files.voiceNote == nil else { return }
            let draft = files
            recorder.start(format: .m4a) { data, duration in draft.addVoiceNote(data: data, duration: duration) }
        }
        .disabled(!files.canAttach)
    }

    @ViewBuilder
    private func trailingControl(_ action: Action) -> some View {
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
    }

    private var sendButton: some View {
        TelegramComposerSend(accent: accent, enabled: canSend || !matches.isEmpty) {
            if !handleCommandKey(36) { submit() }
        }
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
        TelegramRecordingBar(recorder: recorder)
    }

    private var previews: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(files.attachments) { item in
                    HStack(spacing: 4) {
                        if let thumbnail = files.thumbnails[item.id] {
                            ChatDraftImage(data: item.data, name: item.name, thumbnail: thumbnail)
                        } else if VoiceNote.isVoiceNote(item.name) {
                            icon(player == nil ? "play.fill" : "stop.fill",
                                 player == nil ? "Play recording" : "Stop playback") { preview(item) }
                                .foregroundStyle(accent)
                            Image(systemName: "waveform")
                            Text(ChatVoiceRecorder.clock(files.duration))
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
struct ChatDraftImage: View {
    let data: Data
    let name: String
    let thumbnail: NSImage
    @Environment(HermesImagePreview.self) private var preview
    @State private var commands = HermesImageCommands()

    private var asset: HermesImageAsset? {
        HermesImageAsset(data: data, path: name)
    }

    var body: some View {
        Image(nsImage: thumbnail)
            .resizable().scaledToFill().frame(width: 46, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .onTapGesture { open() }
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAction { open() }
            .help(Text(verbatim: name))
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

/// Shared Telegram-style composer geometry. Backend-specific state and callbacks
/// stay with the caller; both backends use the same editable AppKit field.
struct TelegramComposerLayout<Attachment: View, Editor: View, Inline: View, Send: View, Trailing: View>: View {
    let draft: String
    let name: String
    let expanded: Bool
    let hasInline: Bool
    let flight: HermesSendFlight
    @ViewBuilder let attachment: Attachment
    @ViewBuilder let editor: Editor
    @ViewBuilder let inline: Inline
    @ViewBuilder let send: Send
    @ViewBuilder let trailing: Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let collapsesLines = (flight.active?.field.height ?? 0) > 41
        let motion: Animation = expanded
            ? .timingCurve(0.35, 1.35, 0.5, 1, duration: 0.5)
            : .easeOut(duration: 0.22)
        HStack(alignment: .bottom, spacing: 10) {
            attachment
            editor
                .hermesFlightEditor()
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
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
                .padding(.trailing, (expanded ? 50 : 14) + (hasInline ? 32 : 0))
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(.rect(cornerRadius: 20))
                .composerGlass(in: .rect(cornerRadius: 20, style: .circular))
                .hermesFlightSource()
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 4) {
                        if hasInline { inline }
                        if expanded {
                            send.transition(.scale(scale: 0.65, anchor: .trailing).combined(with: .opacity))
                        }
                    }
                    .padding(.bottom, 4)
                    .padding(.trailing, expanded ? 4 : 6)
                }
                .modifier(HermesGlassPress(field: true, editableText: !draft.isEmpty,
                                           controlsWidth: expanded ? 86 : (hasInline ? 42 : 0)))
                .padding(.trailing, expanded ? 0 : 50)
                .animation(reduceMotion || collapsesLines ? nil : motion, value: expanded)
                .overlay(alignment: .bottomTrailing) { trailing }
        }
        .environment(flight)
    }
}

struct TelegramComposerIcon: View {
    let symbol: String
    let label: LocalizedStringKey
    var size: CGFloat = 40
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size == 40 ? 19 : 16, weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }.help(Text(label)).accessibilityLabel(Text(label)).focusable(false)
    }
}

struct TelegramComposerSend: View {
    let accent: Color
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 40, height: 32)
                .background {
                    Capsule().fill(accent.opacity(0.9))
                        .glassEffect(.regular.tint(accent).interactive(), in: .capsule)
                        .allowsHitTesting(false)
                }
                .overlay(Capsule().strokeBorder(.white.opacity(0.17), lineWidth: 0.7))
                .contentShape(Capsule())
        }
        .modifier(HermesGlassPress())
        .disabled(!enabled)
        .accessibilityLabel("Send")
        .help("Send")
        .focusable(false)
    }
}

extension View {
    func composerGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        // An AppKit text view and a sibling glass container can composite above
        // SwiftUI overlays. Only the backdrop belongs in the glass surface.
        background {
            shape.fill(Color(red: 0.18, green: 0.23, blue: 0.28).opacity(0.38))
                .glassEffect(.regular.interactive(interactive), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                .allowsHitTesting(false)
        }
        .modifier(HermesGlassPress(enabled: interactive))
    }
}

/// Telegram macOS GlassTouchEffect uses separate lift and release springs.
/// Only transform presentation. The editor and buttons retain their layout bounds.
private struct HermesGlassPress: ViewModifier {
    var enabled = true
    var field = false
    var editableText = false
    var controlsWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var size: CGSize = .zero
    @GestureState(resetTransaction: Transaction(animation:
        .interpolatingSpring(mass: 2, stiffness: 460, damping: 21.8))) private var pull: CGSize?

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled && !reduceMotion {
            let effect = HermesGlassTransform(size: size, drag: isEnabled ? pull : nil, field: field)
            content
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .scaleEffect(effect.scale)
                .offset(effect.offset)
                .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($pull) { drag, state, transaction in
                        guard isEnabled else { return }
                        let start = drag.startLocation
                        // Let the trailing buttons lift independently, and keep
                        // the text immobile while AppKit positions or drags a selection.
                        if field {
                            guard start.x < size.width - controlsWidth else { return }
                            if editableText && start.x >= 14 && start.y >= 5 && start.y <= size.height - 5 { return }
                        }
                        if state == nil {
                            transaction.animation = .interpolatingSpring(mass: 1.36, stiffness: 568, damping: 39.7)
                        }
                        state = drag.translation
                    })
        } else {
            content
        }
    }
}

struct HermesGlassTransform {
    var scale = CGSize(width: 1, height: 1)
    var offset: CGSize = .zero

    init(size: CGSize, drag: CGSize?, field: Bool) {
        guard let drag, size.width > 0, size.height > 0 else { return }
        let lift = 1 + 4 / max(size.width, size.height)
        let x = drag.width * (field ? 0.5 : size.height / size.width)
        let y = drag.height
        let distance = hypot(x, y)
        let tension = distance / (distance + 5 * (field ? size.height : size.width))
        let direction = distance == 0 ? 0 : (abs(x) - abs(y)) / distance
        let stretch = 1 + (field ? 12 / size.width : 16 / size.height) * abs(direction) * tension
        let horizontal = direction > 0 ? stretch : 1 / stretch
        let verticalLift = field ? 1 + 3 / size.height : lift
        scale = CGSize(width: lift * horizontal, height: verticalLift / horizontal)
        if distance > 0 {
            let amount = (field ? 12 : 24) * tension / distance
            offset = CGSize(width: x * amount, height: y * amount)
        }
    }
}

struct HermesEditor: NSViewRepresentable {
    @Binding var text: String
    @Environment(HermesSendFlight.self) private var flight
    let font: NSFont
    let submit: () -> Void
    let cycle: (Bool) -> Void
    let onClose: () -> Void
    let paste: (NSPasteboard) -> Bool
    let commandKey: (UInt16) -> Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Editor(frame: NSRect(x: 0, y: 0, width: 100, height: 25))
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
        editor.commandKey = commandKey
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
        var commandKey: ((UInt16) -> Bool)?
        var submit: (() -> Void)?
        var cycle: ((Bool) -> Void)?
        var onClose: (() -> Void)?
        var edited: ((String) -> Void)?
        var attachFrom: ((NSPasteboard) -> Bool)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if let window, !window.isKeyWindow, window.canBecomeKey { window.makeKey() }
            window?.makeFirstResponder(self)
            super.mouseDown(with: event)
        }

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
            if !event.modifierFlags.contains(.shift), !event.isARepeat || [125, 126].contains(event.keyCode),
               commandKey?(event.keyCode) == true { return }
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


/// The original Telegram-style recording waveform and control row.
struct TelegramRecordingBar: View {
    let recorder: ChatVoiceRecorder
    var body: some View {
        HStack(spacing: 10) {
            TelegramComposerIcon(symbol: "xmark", label: "Discard recording", size: 30) { recorder.cancel() }
            Circle().fill(.red).frame(width: 8, height: 8)
            Text(ChatVoiceRecorder.clock(recorder.seconds)).monospacedDigit()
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
            TelegramComposerIcon(symbol: "stop.fill", label: "Finish recording", size: 30) { recorder.finish() }
                .background(.red, in: Circle())
        }
    }
}
