import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Observation

struct ChatBackendSettings: View {
    let query: String
    private let store = MausBotStore.shared
    var body: some View {
        VStack(spacing: 0) {
            Picker("Chat backend", selection: Binding(get: { store.provider }, set: { store.use($0) })) {
                ForEach(ChatProvider.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(12)
            if store.provider == .hermes { HermesSettingsView(query: query) }
            else { MausBotSettings() }
        }
    }
}

struct MausBotSettings: View {
    private let store = MausBotStore.shared
    @State private var address = ""
    @State private var code = ""
    var body: some View {
        Form {
            Section("OpenMausBot") {
                if store.paired {
                    LabeledContent("Server", value: store.endpoint?.key ?? "")
                    Label(store.online ? "Connected" : "Disconnected", systemImage: store.online ? "checkmark.circle" : "wifi.slash")
                    Button("Reconnect") { store.reconnect() }
                    Button("Forget device on this Mac", role: .destructive) { store.signOut() }
                    Text("To revoke access on the server, remove this device in MausBot’s Devices settings.").font(.caption)
                } else {
                    TextField("Server address", text: $address, prompt: Text("https://mausbot.example.com"))
                    SecureField("Pairing code", text: $code)
                    Button("Pair device") {
                        let value = code; code = ""
                        Task { await store.connect(address: address, credential: value) }
                    }.disabled(address.isEmpty || code.isEmpty || store.pairing)
                    Text("In MausBot Settings → Devices, create a phone pairing code. Use the direct HTTPS address (or localhost companion address), not a Bot API key. Relay-only pairing is not supported.").font(.caption)
                }
                if let error = store.error { Text(error).foregroundStyle(.orange) }
            }
            HermesAppearanceSettings()
        }.formStyle(.grouped)
    }
}

struct PortableChatSlot: View {
    let active: Bool
    let onClose: () -> Void
    private let store = MausBotStore.shared
    var body: some View {
        if store.provider == .hermes { HermesChatSlot(active: active, onClose: onClose) }
        else if active { MausBotChatView(onClose: onClose).id(store.mediaIdentity) }
    }
}

struct MausBotChatView: View {
    let onClose: () -> Void
    private let store = MausBotStore.shared
    @State private var flight = HermesSendFlight()
    @State private var confirmResend = false
    @State private var follow = true
    @State private var recorder = MausRecorder()

    var body: some View {
        VStack(spacing: 10) {
            if !store.paired {
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 38)).foregroundStyle(.mint)
                Text("Chat with your OpenMausBot bots").font(.title3.weight(.semibold))
                Button("Open Chat Settings") { onClose(); SettingsWindowController.shared.showHermesSettings() }
                    .buttonStyle(.borderedProminent)
                Spacer()
            } else {
                if !HermesAppearance.shared.hideBotBar { botBar }
                if store.connecting { ProgressView("Connecting…").controlSize(.small) }
                else if !store.online { Button("Reconnect", systemImage: "wifi.slash") { store.reconnect() } }
                if store.selected == nil {
                    Spacer(); Text("No bots available").foregroundStyle(.secondary); Spacer()
                } else if store.thread == nil {
                    Spacer()
                    Text("Open or select this bot’s main conversation in MausBot first.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    history.layoutPriority(0)
                    if let error = store.error { Text(error).font(.caption).foregroundStyle(.orange) }
                    if store.uncertain {
                        HStack {
                            Button("Check history") { Task { await store.reload() } }
                            Button("Allow a new send…") { confirmResend = true }
                        }
                        .confirmationDialog("The original message may have arrived. Send again only after checking MausBot's history.", isPresented: $confirmResend) {
                            Button("Allow new send", role: .destructive) { store.acknowledgeUncertain() }
                        }
                    }
                    composer.layoutPriority(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 4)
        .environment(\.colorScheme, .dark)
        .hermesSendOverlay(flight)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, flight.textView?.window === window else { return }
            focusEditor()
        }
        .onChange(of: store.selectedID) { follow = true; recorder.cancel(); focusEditor() }
        .onDisappear { recorder.cancel() }
        .onChange(of: follow, initial: true) { _, value in store.setReadingLatest(value) }
        .background {
            ForEach(store.bots.prefix(9).enumerated(), id: \.element.id) { index, bot in
                Button(bot.name) { store.select(bot.id) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .focusable(false)
            }.frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
    }

    private var botBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(store.bots) { bot in
                    Button { store.select(bot.id) } label: {
                        VStack(spacing: 4) {
                            MausBotAvatar(bot: bot, size: 36)
                                .padding(3)
                                .overlay { Circle().strokeBorder(bot.id == store.selectedID ? Color.accentColor : .clear, lineWidth: 2) }
                            Text(bot.name).font(.caption).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                }
            }.frame(maxWidth: .infinity).padding(.horizontal, 12)
        }.scrollIndicators(.hidden).frame(height: 62)
    }

    private var history: some View {
        let rows = MausChatRow.project(store.displayMessages)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.hasMore {
                        Button {
                            let anchor = rows.first?.id
                            follow = false
                            Task {
                                await store.reload(older: true)
                                if let anchor { scroll.scrollTo(anchor, anchor: .top) }
                            }
                        } label: {
                            Label("Load earlier messages", systemImage: "chevron.up")
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.white.opacity(0.07), in: Capsule())
                        }.buttonStyle(.plain).disabled(store.loading).frame(maxWidth: .infinity)
                    }
                    ForEach(rows.enumerated(), id: \.element.id) { index, entry in
                        let previous = index > 0 ? rows[index - 1] : nil
                        let next = index + 1 < rows.count ? rows[index + 1] : nil
                        transcriptRow(entry, previous: previous, next: next)
                            .id(entry.id)
                            .offset(y: entry.flightID == flight.active?.target ? 0 : flight.historyOffset)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                index >= rows.count - 2 ? proxy.frame(in: .named(FlightSpace.chat)).maxY : 0
                            } action: { before, after in
                                if let id = next?.flightID, flight.active?.target == id, before > 0 {
                                    flight.moveHistory(by: before - after)
                                }
                            }
                    }
                    if !store.liveText.isEmpty || store.busy {
                        MausBubble(outgoing: false, bot: store.selected, date: nil) {
                            if !store.liveText.isEmpty {
                                HermesMarkdown(source: store.liveText)
                            } else {
                                HermesWorkingStatus(status: nil)
                            }
                        }.offset(y: flight.historyOffset)
                    }
                    Color.clear.frame(height: 1).id("maus-bottom")
                }.padding(.horizontal, 3).padding(.bottom, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FlightSpace.chat)) } action: { flight.viewport = $0 }
            .hermesFlightViewport()
            .defaultScrollAnchor(.bottom, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(follow && !flight.scrolling ? .bottom : nil, for: .sizeChanges)
            .onScrollPhaseChange { _, phase, _ in
                switch phase {
                case .tracking, .interacting, .decelerating:
                    flight.scrolling = true
                    flight.cancel()
                case .idle: flight.scrolling = false
                default: break
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 90
            } action: { _, close in
                flight.nearBottom = close
                if close || flight.scrolling { follow = close }
            }
            .onChange(of: rows.last?.id) { if follow { scroll.scrollTo("maus-bottom", anchor: .bottom) } }
            .onChange(of: store.liveText) { if follow { scroll.scrollTo("maus-bottom", anchor: .bottom) } }
            .onChange(of: store.selectedID) { flight.cancel(); scroll.scrollTo("maus-bottom", anchor: .bottom) }
            .overlay(alignment: .bottom) {
                if !follow {
                    Button { follow = true; scroll.scrollTo("maus-bottom", anchor: .bottom) } label: {
                        Label("Latest", systemImage: "arrow.down")
                            .font(.caption.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                    }.buttonStyle(.plain).padding(.bottom, 4)
                }
            }
        }
    }

    @ViewBuilder private func transcriptRow(_ entry: MausChatRow, previous: MausChatRow?, next: MausChatRow?) -> some View {
        switch entry {
        case .tools(let rows): MausToolSummary(rows: rows)
        case .message(let row):
            if row.kind == "digest" { MausToolSummary(rows: [row]) }
            else {
                MausMessageBubble(row: row, bot: store.selected,
                                  joined: MausChatRow.groups(previous, entry), joinsNext: MausChatRow.groups(entry, next))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reply = store.replyTo {
                HStack {
                    Label(reply.text ?? "Message", systemImage: "arrowshape.turn.up.left").lineLimit(1)
                    Spacer()
                    Button { store.reply(to: nil) } label: { Image(systemName: "xmark.circle.fill") }
                }.font(.caption)
            }
            if !store.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(store.files) { file in
                            HStack {
                                Image(systemName: file.image ? "photo" : file.mime.hasPrefix("audio/") ? "waveform" : "doc")
                                Text(file.name).lineLimit(1)
                                Button { store.removeFile(file.id) } label: { Image(systemName: "xmark.circle.fill") }
                            }.padding(6).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }.font(.caption)
                }.scrollIndicators(.hidden)
            }
            if let problem = recorder.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            if recorder.active {
                HStack(spacing: 8) {
                    TelegramComposerIcon(symbol: "xmark", label: "Cancel recording", size: 32) { recorder.cancel() }
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text("Recording…").font(.callout)
                    Spacer()
                    TelegramComposerIcon(symbol: "checkmark", label: "Finish recording", size: 32) { recorder.finish() }
                }.padding(5).composerGlass(in: .capsule)
            } else {
                input
            }
        }
        .padding([.horizontal, .bottom], HermesChatLayout.composerInset)
        .font(.system(size: 14))
        .buttonStyle(.plain)
    }

    private var input: some View {
        let binding = Binding(get: { store.draft }, set: { store.editDraft($0) })
        let expanded = !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.files.isEmpty
        let inlineMic = expanded || store.busy
        let color = HermesAppearance.shared.color
        let accent = color == .blue ? Color(red: 40/255, green: 156/255, blue: 239/255) : color.fill
        return TelegramComposerLayout(draft: binding.wrappedValue, name: store.selected?.name ?? "MausBot",
                                      expanded: expanded, hasInline: inlineMic, flight: flight,
                                      attachment: {
            TelegramComposerIcon(symbol: "paperclip", label: "Attach files", action: pickFiles)
                .composerGlass(in: .circle, interactive: true)
                .disabled(store.sending)
        }, editor: {
            HermesEditor(text: binding, font: .systemFont(ofSize: HermesAppearance.shared.textSize),
                         submit: submit, cycle: { store.cycle($0) }, onClose: onClose,
                         paste: pasteFiles, commandKey: { _ in false })
        }, inline: {
            if inlineMic {
                TelegramComposerIcon(symbol: "mic", label: "Record voice message", size: 32) { recorder.start() }
                    .foregroundStyle(.white.opacity(0.8)).disabled(store.sending)
            }
        }, send: {
            TelegramComposerSend(accent: accent, enabled: store.canSend, action: submit)
        }, trailing: {
            if !expanded {
                if store.sending {
                    ProgressView().controlSize(.small).frame(width: 40, height: 40).composerGlass(in: .circle)
                } else if store.busy {
                    TelegramComposerIcon(symbol: "stop.fill", label: "Stop reply") { Task { await store.stop() } }
                        .composerGlass(in: .circle, interactive: true)
                        .disabled(!store.online || store.turnID == nil)
                } else {
                    TelegramComposerIcon(symbol: "mic", label: "Record voice message") { recorder.start() }
                        .composerGlass(in: .circle, interactive: true)
                }
            }
        })
    }

    private func focusEditor() {
        DispatchQueue.main.async {
            guard let editor = flight.textView, let window = editor.window, window.isKeyWindow else { return }
            window.makeFirstResponder(editor)
        }
    }

    private func pickFiles() {
        let thread = store.thread, identity = store.mediaIdentity
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            Task { @MainActor in store.addFiles(panel.urls, expectedThread: thread, identity: identity) }
        }
    }
    private func pasteFiles(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            store.addFiles(urls, expectedThread: store.thread, identity: store.mediaIdentity)
            return true
        }
        if let data = board.data(forType: .png) {
            store.addFile(MausDraftFile(name: "Pasted image.png", mime: "image/png", bytes: data))
            return true
        }
        return false
    }
    private func submit() {
        guard store.canSend, !recorder.active else { return }
        follow = true
        let id = UUID().uuidString
        if store.files.isEmpty {
            flight.send(target: .maus(id)) { store.send(id: id) }
        } else {
            flight.cancel()
            store.send(id: id)
        }
    }
}

private struct MausBotAvatar: View {
    let bot: MausBot
    let size: CGFloat
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else {
                ZStack {
                    Circle().fill(.cyan.opacity(0.25))
                    Text(String(bot.name.prefix(1))).font(.system(size: size * 0.48, weight: .semibold))
                }
            }
        }.frame(width: size, height: size).clipShape(Circle())
            .task(id: bot.avatarUrl) {
                image = nil
                guard let path = bot.avatarUrl, let data = try? await MausBotStore.shared.media(path), !Task.isCancelled else { return }
                image = NSImage(data: data)
            }
    }
}

private extension MausChatRow {
    var flightID: ChatFlightID? {
        guard case let .message(row) = self, row.outgoing, let id = row.sendId else { return nil }
        return .maus(id)
    }
    static func groups(_ first: Self?, _ second: Self?) -> Bool {
        guard case let .message(a)? = first, case let .message(b)? = second,
              a.kind == "text", b.kind == "text", a.role == b.role else { return false }
        return HermesChatLayout.canGroup(a.at.map { Date(timeIntervalSince1970: $0 / 1000) },
                                         b.at.map { Date(timeIntervalSince1970: $0 / 1000) })
    }
}

/// Only the avatar loader differs: all geometry and animations live in the
/// shared Telegram bubble already used by Hermes.
private struct MausBubble<Content: View>: View {
    let outgoing: Bool
    let bot: MausBot?
    let date: Date?
    var joined = false
    var joinsNext = false
    var target: ChatFlightID?
    var copySource: String?
    var reactions = ""
    @ViewBuilder let content: Content
    var body: some View {
        TelegramMessageBubble(outgoing: outgoing, joined: joined, joinsNext: joinsNext,
                              target: target, date: date, copySource: copySource, reactions: reactions,
                              avatar: {
            if let bot { MausBotAvatar(bot: bot, size: HermesAppearance.shared.avatarSize) }
            else { Color.clear }
        }, content: { content })
    }
}

private struct MausMessageBubble: View {
    let row: MausMessage
    let bot: MausBot?
    let joined: Bool
    let joinsNext: Bool
    var body: some View {
        let parts = MausTranscript(text: row.text ?? "")
        let thread = MausBotStore.shared.thread, identity = MausBotStore.shared.mediaIdentity
        MausBubble(outgoing: row.outgoing, bot: bot, date: row.at.map { Date(timeIntervalSince1970: $0 / 1000) },
                   joined: joined, joinsNext: joinsNext, target: row.outgoing ? row.sendId.map(ChatFlightID.maus) : nil,
                   copySource: row.text?.isEmpty == false ? row.text : nil, reactions: row.reactions?.map(\.emoji).joined(separator: " ") ?? "") {
            if let replyTo = row.replyToId {
                let quoted = MausBotStore.shared.messages.first(where: { $0.id == replyTo })?.text ?? "Earlier message"
                Label(quoted, systemImage: "arrowshape.turn.up.left").font(.caption).lineLimit(2)
            }
            if !parts.text.isEmpty {
                if row.outgoing { Text(parts.text).textSelection(.enabled) }
                else { HermesMarkdown(source: parts.text) }
            }
            ForEach(Array(parts.files.enumerated()), id: \.offset) { _, attachment in
                MausAttachmentView(attachment: attachment, messageID: row.id, thread: thread, identity: identity)
            }
            ForEach(Array((row.attachments ?? []).enumerated()), id: \.offset) { _, attachment in
                MausAttachmentView(attachment: attachment, messageID: row.id, thread: thread, identity: identity)
            }
            if let card = row.card { MausCardView(card: card, thread: MausBotStore.shared.thread, identity: MausBotStore.shared.mediaIdentity) }
            if (row.text ?? "").isEmpty && row.attachments?.isEmpty != false && row.card == nil {
                Text("View this item in OpenMausBot").font(.caption).foregroundStyle(.secondary)
            }
        }.contextMenu {
            if let text = row.text { Button("Copy", systemImage: "doc.on.doc") { HermesMessageClipboard.copyMarkdown(text) } }
            if !row.localEcho { Button("Reply", systemImage: "arrowshape.turn.up.left") { MausBotStore.shared.reply(to: row) } }
            if !row.outgoing {
                ForEach(["👍", "👎", "❤️", "😂", "🎉", "👀"], id: \.self) { emoji in
                    Button(emoji) { Task { await MausBotStore.shared.react(emoji, to: row, thread: thread, identity: identity) } }
                }
            }
        }
    }
}

private struct MausCardView: View {
    let card: MausMessage.Card
    let thread: String?
    let identity: UUID
    @State private var answering = false
    @State private var response = ""
    @State private var confirmAllow = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.title).fontWeight(.semibold)
            Text(card.subtitle).font(.caption).textSelection(.enabled)
            if let answer = card.answeredText ?? card.answered { Text(answer).font(.caption) }
            else if card.pending && card.approvalScope != "local-computer" {
                if card.requestType == "question" {
                    ForEach(card.options, id: \.self) { option in
                        Button(option) { resolve("answer", message: option) }.disabled(answering)
                    }
                    TextField("Answer", text: $response)
                    Button("Send answer") { resolve("answer", message: response) }.disabled(answering || response.isEmpty)
                } else if card.requestType == "permission" {
                    HStack {
                        Button("Allow once…") { confirmAllow = true }.disabled(answering)
                        Button("Deny", role: .destructive) { resolve("deny") }.disabled(answering)
                    }.confirmationDialog("Allow this request once?", isPresented: $confirmAllow) {
                        Button("Allow once") { resolve("allow") }
                    }
                } else {
                    Text("Review this card in OpenMausBot.").font(.caption)
                }
            } else if card.pending { Text("Review this card in OpenMausBot.").font(.caption) }
        }
    }
    private func resolve(_ behavior: String, message: String? = nil) {
        answering = true
        Task { await MausBotStore.shared.answer(card, thread: thread, identity: identity, behavior: behavior, message: message); answering = false }
    }
}

private struct MausAttachmentView: View {
    let attachment: MausMessage.Attachment
    let messageID: String
    let thread: String?
    let identity: UUID
    @State private var image: NSImage?
    @State private var player: AVAudioPlayer?
    @State private var problem = false
    @State private var loading = false
    @State private var playback: Task<Void, Never>?
    var body: some View {
        content.onDisappear { playback?.cancel(); player?.stop() }
    }
    @ViewBuilder private var content: some View {
        if attachment.kind == "image" {
            if let image { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 360, maxHeight: 250) }
            else if problem { Text("Image unavailable").font(.caption) }
            else { ProgressView().task {
                do {
                    let bytes = try await MausBotStore.shared.media(attachment.path)
                    if !Task.isCancelled { image = NSImage(data: bytes); problem = image == nil }
                } catch { if !Task.isCancelled { problem = true } }
            } }
        } else if attachment.kind == "audio" {
            HStack {
                Button("Play voice message", systemImage: "play.circle") {
                    guard !loading else { return }
                    loading = true; problem = false
                    playback = Task {
                        defer { loading = false }
                        do {
                            let bytes = try await MausBotStore.shared.media(attachment.path)
                            guard !Task.isCancelled else { return }
                            let audio = try AVAudioPlayer(data: bytes)
                            player?.stop(); player = audio; audio.play()
                        } catch { problem = true }
                    }
                }.disabled(loading)
                Button("Stop", systemImage: "stop.circle") { playback?.cancel(); player?.stop() }.labelStyle(.iconOnly)
                if let duration = attachment.durationMs { Text("\(Int(duration / 1000))s").font(.caption) }
            }
            if let text = attachment.text { DisclosureGroup("Transcript") { Text(text).textSelection(.enabled) } }
            if problem { Text("Audio unavailable").font(.caption) }
        } else {
            Button(attachment.name ?? "Download file", systemImage: "arrow.down.doc") {
                guard let thread else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = ((attachment.name ?? "Attachment") as NSString).lastPathComponent
                panel.begin { result in
                    guard result == .OK, let target = panel.url else { return }
                    Task { @MainActor in
                        do {
                            let data = try await MausBotStore.shared.download(attachment.path, message: messageID, thread: thread, identity: identity)
                            let scoped = target.startAccessingSecurityScopedResource()
                            defer { if scoped { target.stopAccessingSecurityScopedResource() } }
                            try data.write(to: target, options: .atomic)
                        } catch { problem = true }
                    }
                }
            }.font(.caption)
            if problem { Text("Download unavailable").font(.caption) }
        }
    }
}

/// Voice input is staged locally as an ordinary attached WAV. No microphone data
/// leaves the Mac until Send. No dependency on a cloud speech recognizer.
@MainActor @Observable
final class MausRecorder {
    private(set) static var requestingPermission = false
    private(set) var active = false
    var problem: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var thread: String?
    @ObservationIgnored private var identity: UUID?
    func start() {
        guard !active, !Self.requestingPermission, MausBotStore.shared.thread != nil else { return }
        active = true; problem = nil
        thread = MausBotStore.shared.thread; identity = MausBotStore.shared.mediaIdentity
        task = Task { [weak self] in
            Self.requestingPermission = true
            let allowed = await AVAudioApplication.requestRecordPermission()
            Self.requestingPermission = false
            guard !Task.isCancelled, let self else { return }
            guard allowed else { self.problem = "Microphone permission is required."; self.active = false; return }
            let url = URL.temporaryDirectory.appending(path: "maus-\(UUID()).wav")
            do {
                let recording = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                    AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
                ])
                guard recording.record(forDuration: 300) else { throw CocoaError(.fileWriteUnknown) }
                self.recorder = recording
                while !Task.isCancelled && recording.isRecording { try? await Task.sleep(for: .milliseconds(200)) }
                if !Task.isCancelled { self.finish() }
            } catch { self.problem = "Could not record audio."; self.active = false; try? FileManager.default.removeItem(at: url) }
        }
    }
    func finish() {
        guard let recorder else { cancel(); return }
        let url = recorder.url
        recorder.stop()
        defer { cancel() }
        guard thread == MausBotStore.shared.thread, identity == MausBotStore.shared.mediaIdentity,
              let data = try? Data(contentsOf: url), data.count > 16_000 else { problem = "Voice message is too short."; return }
        MausBotStore.shared.addFile(MausDraftFile(name: "Voice message.wav", mime: "audio/wav", bytes: data))
    }
    func cancel() {
        task?.cancel(); task = nil
        if let recorder { recorder.stop(); try? FileManager.default.removeItem(at: recorder.url) }
        recorder = nil; active = false
    }
}

/// Tool evidence is a disclosure row in the transcript, never a bot text bubble.
/// The digest's plain-text fallback includes the reply preview; don't render that
/// duplicate as if Cyrene had sent it.
private struct MausToolSummary: View {
    let rows: [MausMessage]
    var body: some View {
        if let digestRow = rows.first, digestRow.kind == "digest" {
            let steps = digestRow.digest?.tools.map {
                TelegramActivityStep(id: $0.name, name: "\($0.name) ×\($0.count)", detail: $0.sample ?? "", failed: $0.failed > 0)
            } ?? []
            let count = digestRow.digest?.toolCalls ?? digestRow.digest?.tools.reduce(0) { $0 + $1.count } ?? 0
            if !steps.isEmpty {
                TelegramActivityRow(steps: steps, title: "What I did · \(count) tool calls")
            } else if count > 0 {
                TelegramActivityRow(steps: [.init(id: digestRow.id, name: "Tool details unavailable", detail: "", failed: false)],
                                    title: "What I did · \(count) tool calls")
            }
        } else {
            TelegramActivityRow(steps: rows.compactMap { row in
                guard let tool = row.tool else { return nil }
                return .init(id: row.id, name: tool.label ?? tool.name,
                             detail: String((tool.summary ?? tool.input ?? "").prefix(400)), failed: tool.ok == false)
            })
        }
    }
}
