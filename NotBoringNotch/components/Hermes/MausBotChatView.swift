import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Observation

struct ChatBackendSettings: View {
    let query: String
    private let store = ChatCoordinator.shared
    var body: some View {
        VStack(spacing: 0) {
            Picker("Chat backend", selection: Binding(get: { store.provider }, set: { store.use($0) })) {
                ForEach(ChatProvider.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(12)
            HermesSettingsView(query: query).id(store.provider)
        }
    }
}

struct MausBotSettings: View {
    private let store = MausBotStore.shared
    @AppStorage(MausBotStore.restartOnSendKey) private var restartOnSend = false
    @State private var address = ""
    @State private var code = ""
    var body: some View {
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
            Toggle(isOn: $restartOnSend) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Interrupt the current turn when sending")
                    Text("If your bot is busy, send the new message in a fresh turn instead of steering the current one. Work delegated by that turn also stops.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct PortableChatSlot: View {
    let active: Bool
    let onClose: () -> Void
    private let store = MausBotStore.shared
    var body: some View {
        if ChatCoordinator.shared.provider == .hermes { HermesChatSlot(active: active, onClose: onClose) }
        else if active { MausBotChatView(onClose: onClose).id(store.mediaIdentity) }
    }
}

struct MausBotChatView: View {
    let onClose: () -> Void
    private let store = MausBotStore.shared
    @State private var flight = HermesSendFlight()
    @State private var confirmResend = false
    @State private var recorder = ChatVoiceRecorder()
    @Environment(HermesImagePreview.self) private var preview
    @Environment(HermesAttachmentPicker.self) private var picker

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
                else if !store.online { ChatConnectionIndicator(status: connectionStatus) { store.reconnect() } }
                VStack(spacing: 10) {
                    if store.selected == nil {
                        Spacer()
                        if !store.bots.isEmpty && store.visibleBots.isEmpty {
                            Text("All bots are hidden on this Mac.").foregroundStyle(.secondary)
                            Button("Open Chat Settings") { onClose(); SettingsWindowController.shared.showHermesSettings() }
                        } else {
                            Text("No bots available").foregroundStyle(.secondary)
                        }
                        Spacer()
                    } else if store.thread == nil {
                        Spacer()
                        Text("Open or select this bot’s main conversation in MausBot first.").foregroundStyle(.secondary)
                        Spacer()
                    } else {
                        history.layoutPriority(0)
                        if let error = store.error { Text(error).font(.caption).foregroundStyle(.orange) }
                        if let problem = store.historyError {
                            HStack {
                                Text(problem).font(.caption).foregroundStyle(.orange)
                                Button("Retry history") { Task { await store.retryHistory() } }
                                    .disabled(store.loading)
                            }
                        }
                        if store.uncertain {
                            HStack {
                                Button("Check history") { Task { await store.reload() } }
                                Button("Allow a new send…") { confirmResend = true }
                            }
                            .confirmationDialog("The original message may have arrived. Send again only after checking MausBot's history.", isPresented: $confirmResend) {
                                Button("Allow new send", role: .destructive) { store.acknowledgeUncertain() }
                            }
                        }
                        pendingPanel.layoutPriority(1)
                        composer.layoutPriority(1)
                    }
                }
                .hermesSendOverlay(flight)
                .modifier(ChatConversationReveal())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 4)
        .environment(\.colorScheme, .dark)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, flight.textView?.window === window else { return }
            focusEditor()
        }
        .onChange(of: store.selectedID) { recorder.cancel(); picker.cancel(); preview.dismiss(); focusEditor() }
        .onDisappear { recorder.cancel(); picker.cancel(); preview.dismiss() }
        .background { TelegramBotShortcuts(bots: tabs.filter { !store.botOrder.hidden.contains($0.id) }) { store.select($0) } }
    }

    private var tabs: [ChatBotTab] {
        store.orderedBots.map { bot in
            let attention: ChatBotAttention = switch bot.mainActivity {
            case "working": .working
            case "waiting-on-you": .waiting
            default: bot.mainUnread ? .unread : .idle
            }
            return .init(id: bot.id, name: bot.name, handle: bot.id, attention: attention, borderRadius: bot.portraitBorderRadius)
        }
    }
    private var connectionStatus: ChatConnectionStatus {
        if store.online { return .online }
        if store.connecting { return .connecting }
        return .offline(store.error ?? "Disconnected")
    }
    private var botBar: some View {
        let gateway = store.gatewayID
        return TelegramBotBar(bots: tabs, order: Binding(
            get: { store.botOrder },
            set: { if gateway == store.gatewayID { store.setBotOrder($0) } }
        ), selected: store.selectedID, status: connectionStatus,
                      select: { store.select($0) }, reconnect: { store.reconnect() },
                      avatar: { tab in
            if let bot = store.bots.first(where: { $0.id == tab.id }) { MausBotAvatar(bot: bot, size: 36) }
        })
        .overlay(alignment: .bottom) { Divider().opacity(0.7).offset(y: 5) }
    }

    private var history: some View {
        let rows = MausChatRow.project(store.displayMessages, messagesOnly: HermesAppearance.shared.messagesOnly)
        let batches = ChatPhotoRuns(rows) { entry in
            guard case .message(let message) = entry, let time = message.at,
                  message.albumFiles != nil else { return nil }
            return .init(sender: message.role, turn: message.turnId, date: Date(timeIntervalSince1970: time / 1000))
        }
        return TelegramHistory(rows: batches.rows,
                        session: store.thread, sendRevision: store.sendRevision.uuidString,
                        hasEarlier: store.hasMore, loadingEarlier: store.loading,
                        hasLive: store.hasLiveText || store.busy,
                        isUser: { entry in
                            if case .message(let message) = entry { return message.outgoing }
                            return false
                        },
                        flightID: { $0.flightID },
                        loadEarlier: { await store.reload(older: true) },
                        onFollowing: store.setReadingLatest,
                        row: { entry, previous, next in
            if let batch = batches.albums[entry.id], let thread = store.thread {
                album(batch, thread: thread, previous: previous, next: next)
            } else { transcriptRow(entry, previous: previous, next: next) }
        },
                        live: {
            if store.hasLiveText {
                MausLiveReply(bot: store.selected).id(store.liveItem)
            } else {
                MausBubble(outgoing: false, bot: store.selected, date: nil) {
                    HermesWorkingStatus(status: nil)
                }
            }
        }, empty: {
            if rows.isEmpty && !store.hasLiveText && !store.busy && store.historyError == nil {
                if store.loading { ProgressView("Opening chat…") }
                else if !store.displayMessages.isEmpty {
                    Text("No messages on this page").foregroundStyle(.secondary).allowsHitTesting(false)
                } else if let bot = store.selected {
                    VStack(spacing: 9) {
                        MausBotAvatar(bot: bot, size: 58)
                        Text(bot.name).font(.headline)
                        Text("Start a conversation").foregroundStyle(.secondary)
                    }
                }
            }
        })
    }

    private func album(_ batch: [MausChatRow], thread: String, previous: MausChatRow?, next: MausChatRow?) -> some View {
        let photos = batch.flatMap { entry -> [ChatAlbumPhoto] in
            guard case .message(let row) = entry, let files = row.albumFiles else { return [] }
            return files.enumerated().map { index, file in
                row.photo(file, index: index, bot: store.selected, thread: thread, identity: store.mediaIdentity)
            }
        }
        let outgoing = batch.first.map { if case .message(let row) = $0 { row.outgoing } else { false } } ?? false
        return MausBubble(outgoing: outgoing, bot: store.selected, date: photos.last?.date,
                          joined: MausChatRow.groups(previous, batch.first), joinsNext: MausChatRow.groups(batch.last, next)) {
            ChatMediaAlbum(photos: photos)
        }
    }

    @ViewBuilder private func transcriptRow(_ entry: MausChatRow, previous: MausChatRow?, next: MausChatRow?) -> some View {
        switch entry {
        case .tools(let rows): MausToolSummary(rows: rows)
        case .message(let row):
            if row.kind == "digest" { MausToolSummary(rows: [row]) }
            else if let card = row.card, row.kind == "options", !row.outgoing,
                    row.attachments?.isEmpty != false, row.replyToId == nil,
                    let summary = card.receipt(botName: store.selected?.name ?? "Bot", chinese: chinese)
                        ?? card.decisionSummary(chinese: chinese) {
                MausChangeReceipt(card: card, summary: summary, chinese: chinese)
            } else {
                MausMessageBubble(row: row, bot: store.selected,
                                  joined: MausChatRow.groups(previous, entry), joinsNext: MausChatRow.groups(entry, next))
            }
        }
    }

    @Environment(\.locale) private var locale
    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }

    private var pendingPanel: some View {
        let pending = MausMessage.pendingCards(store.messages)
        return TelegramPendingPanel(count: pending.count, enabled: store.online) {
            ForEach(pending, id: \.requestId) { card in
                MausCardView(card: card, botName: store.selected?.name, thread: store.thread, identity: store.mediaIdentity)
                Divider()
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
                                if file.image {
                                    MausDraftThumbnail(file: file)
                                } else {
                                    Image(systemName: file.mime.hasPrefix("audio/") ? "waveform" : "doc")
                                    Text(file.name).lineLimit(1)
                                }
                                Button { store.removeFile(file.id) } label: { Image(systemName: "xmark.circle.fill") }.disabled(store.sending)
                            }.padding(6).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }.font(.caption)
                }.scrollIndicators(.hidden)
            }
            if let problem = recorder.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            if recorder.active {
                TelegramRecordingBar(recorder: recorder)
                    .padding(5).composerGlass(in: .capsule)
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
                TelegramComposerIcon(symbol: "mic", label: "Record voice message", size: 32) { startRecording() }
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
                    TelegramComposerIcon(symbol: "mic", label: "Record voice message") { startRecording() }
                        .composerGlass(in: .circle, interactive: true)
                }
            }
        })
    }

    private func startRecording() {
        guard !store.sending else { return }
        let thread = store.thread, identity = store.mediaIdentity
        HermesVoiceClip.pauseCurrent()
        recorder.start(format: .wav) { data, _ in
            guard store.thread == thread, store.mediaIdentity == identity else { return }
            store.addFile(MausDraftFile(name: "Voice message.wav", mime: "audio/wav", bytes: data))
        }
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
        picker.present(panel) {
            await store.addFiles(panel.urls, expectedThread: thread, identity: identity)
        }
    }
    private func pasteFiles(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let thread = store.thread, identity = store.mediaIdentity
            Task { await store.addFiles(urls, expectedThread: thread, identity: identity) }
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
        let id = UUID().uuidString
        if store.files.isEmpty {
            flight.send(target: .maus(id)) { store.send(id: id) }
        } else {
            flight.cancel()
            store.send(id: id)
        }
    }
}

/// Bound the display rate independently of transport throughput. Reuse
/// completed conversational paragraphs when only the last one is growing.
private struct MausLiveReply: View {
    let bot: MausBot?
    @State private var paragraphs: [[HermesMarkdownBlock]] = []

    var body: some View {
        VStack(spacing: 0) {
            ForEach(paragraphs.indices, id: \.self) { index in
                MausBubble(outgoing: false, bot: bot, date: nil,
                           joined: index > 0, joinsNext: index + 1 < paragraphs.count) {
                    HermesMarkdownBody(blocks: paragraphs[index])
                }
            }
        }
        .task(id: bot?.conversational) {
            let conversational = bot?.conversational == true
            var last = ""
            var cache: [String: [HermesMarkdownBlock]] = [:]
            while !Task.isCancelled {
                let source = MausBotStore.shared.liveText
                if source != last {
                    let (segments, parsed) = await Self.parse(source, conversational: conversational, cache: cache)
                    guard !Task.isCancelled else { return }
                    last = source
                    cache = parsed
                    paragraphs = segments.compactMap { parsed[$0] }
                }
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            }
        }
    }

    @concurrent private static func parse(_ source: String, conversational: Bool,
                                          cache: [String: [HermesMarkdownBlock]]) async
        -> ([String], [String: [HermesMarkdownBlock]]) {
        let segments = conversational ? MausReplyStyle.segments(source) : [source]
        var parsed: [String: [HermesMarkdownBlock]] = [:]
        for segment in segments where parsed[segment] == nil {
            parsed[segment] = cache[segment] ?? HermesMarkdownBlock.parse(segment)
        }
        return (segments, parsed)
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
    private enum Part {
        case quote(String), text(String, separate: Bool), media(MausMessage.Attachment), card(MausMessage.Card), unavailable
        var image: Bool {
            if case .media(let attachment) = self { return attachment.kind == "image" }
            return false
        }
        var separate: Bool {
            switch self {
            case .text(_, let separate): separate
            case .media(let attachment): attachment.kind == "audio" || attachment.kind == "image"
            default: false
            }
        }
    }
    private var projected: [[Part]] {
        let parsed = MausTranscript(text: row.text ?? "")
        let attachments = parsed.files + (row.attachments ?? [])
        var parts: [Part] = []
        if let replyTo = row.replyToId {
            parts.append(.quote(MausBotStore.shared.messages.first(where: { $0.id == replyTo })?.text ?? "Earlier message"))
        }
        if row.outgoing { parts += attachments.map(Part.media) }
        let segments = row.replySegments(parsed.text, conversational: bot?.conversational == true)
        parts += segments.map { .text($0, separate: segments.count > 1) }
        if !row.outgoing { parts += attachments.map(Part.media) }
        if let card = row.card { parts.append(.card(card)) }
        if parts.isEmpty { parts.append(.unavailable) }
        return TelegramBubbleGrouping.separate(parts, image: \.image, when: \.separate)
    }
    var body: some View {
        let groups = projected
        let thread = MausBotStore.shared.thread, identity = MausBotStore.shared.mediaIdentity
        ForEach(groups.indices, id: \.self) { index in
            let first = index == 0, last = index == groups.count - 1
            // Notifications enumerate raw text segments and attachments, without the quoted header.
            let offset = max(0, groups.prefix(index).reduce(0) { $0 + $1.count } - (row.replyToId == nil ? 0 : 1))
            let album = groups[index].count > 1 && groups[index].allSatisfy(\.image)
            MausBubble(outgoing: row.outgoing, bot: bot, date: last ? row.at.map { Date(timeIntervalSince1970: $0 / 1000) } : nil,
                       joined: !first || joined, joinsNext: !last || joinsNext,
                       target: first && row.outgoing ? row.sendId.map(ChatFlightID.maus) : nil,
                       copySource: last && !row.outgoing && row.text?.isEmpty == false ? row.text : nil,
                       reactions: last ? row.reactions?.map(\.emoji).joined(separator: " ") ?? "" : "") {
                if album, let thread {
                    ChatMediaAlbum(photos: groups[index].enumerated().compactMap { position, part in
                        guard case .media(let file) = part else { return nil }
                        return row.photo(file, index: offset + position, bot: bot, thread: thread, identity: identity)
                    })
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(groups[index].enumerated()), id: \.offset) { _, part in
                            switch part {
                            case .quote(let words): Label(words, systemImage: "arrowshape.turn.up.left").font(.caption).lineLimit(2)
                            case .text(let words, _): HermesMarkdown(source: words, outgoing: row.outgoing)
                            case .media(let attachment):
                                MausAttachmentView(attachment: attachment, messageID: row.id, thread: thread, identity: identity)
                            case .card(let card):
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(card.displayTitle(botName: bot?.name)).fontWeight(.semibold)
                                    if !card.subtitle.isEmpty { Text(card.subtitle).font(.caption) }
                                    if card.pending { Label("Waiting for you", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(.orange) }
                                    else if let answer = card.answeredText ?? card.answered { Text(answer).font(.caption) }
                                }
                            case .unavailable: Text("View this item in OpenMausBot").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }.contextMenu {
                if let text = row.text { Button("Copy Markdown", systemImage: "doc.on.doc") { HermesMessageClipboard.copyMarkdown(text) } }
                if let text = row.text, !MausTranscript(text: text).text.isEmpty {
                    Button("Copy to draft") {
                        let words = MausTranscript(text: text).text
                        let draft = MausBotStore.shared.draft
                        MausBotStore.shared.editDraft(draft.isEmpty ? words : draft + "\n" + words)
                    }
                }
                if !row.localEcho { Button("Reply", systemImage: "arrowshape.turn.up.left") { MausBotStore.shared.reply(to: row) } }
                if !row.outgoing {
                    ForEach(["👍", "👎", "❤️", "😂", "🎉", "👀"], id: \.self) { emoji in
                        Button(emoji) { Task { await MausBotStore.shared.react(emoji, to: row, thread: thread, identity: identity) } }
                    }
                }
            }
            .environment(\.replyElement, row.outgoing || album ? nil : bot.map { .part(bot: $0.id, message: row.id, index: offset) })
        }
    }
}

private struct MausChangeReceipt: View {
    let card: MausMessage.Card
    let summary: String
    let chinese: Bool
    @State private var expanded = false
    private var symbol: String {
        if card.undone == true { return "arrow.uturn.backward" }
        if card.expired == true || card.waitRequest?.settled == "expired" { return "clock" }
        if card.stopped == true || card.answered != "allow" || card.waitRequest?.settled == "cancelled" { return "xmark" }
        if let wait = card.waitRequest, wait.settled == nil { return "hourglass" }
        return "checkmark"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .foregroundStyle(symbol == "checkmark" ? Color.mint : .secondary)
                Text(verbatim: summary).lineLimit(expanded ? nil : 2)
                Button {
                    expanded.toggle()
                } label: {
                    Text(verbatim: expanded ? (chinese ? "收起" : "Hide") : (chinese ? "详情" : "Details"))
                        .font(.caption).fixedSize().padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay(Capsule().stroke(.secondary.opacity(0.35)))
                }.buttonStyle(.plain)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: card.title).fontWeight(.medium)
                    Text(verbatim: card.subtitle)
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).padding(10)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 9)
    }
}

private struct MausCardView: View {
    let card: MausMessage.Card
    let botName: String?
    let thread: String?
    let identity: UUID
    @State private var answering = false
    @State private var response = ""
    @State private var confirmAllow = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.displayTitle(botName: botName)).fontWeight(.semibold)
            Text(card.subtitle).font(.caption).textSelection(.enabled)
            if let answer = card.answeredText ?? card.answered { Text(answer).font(.caption) }
            else if card.pending && card.approvalScope != "local-computer" {
                if card.requestType == "question" {
                    ForEach(card.options, id: \.self) { option in
                        Button(option) { resolve("answer", message: option) }.disabled(answering)
                    }
                    if card.acceptsFreeText {
                        TextField("Answer", text: $response)
                        Button("Send answer") { resolve("answer", message: response) }.disabled(answering || response.isEmpty)
                    }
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

private extension MausMessage {
    @MainActor func photo(_ attachment: Attachment, index: Int, bot: MausBot?, thread: String, identity: UUID) -> ChatAlbumPhoto {
        var photo = ChatAlbumPhoto(source: attachment.source(messageID: id, thread: thread, identity: identity),
                                   landing: outgoing ? nil : bot.map { .part(bot: $0.id, message: id, index: index) },
                                   date: at.map { Date(timeIntervalSince1970: $0 / 1000) })
        if !localEcho { photo.reply = { MausBotStore.shared.reply(to: self) } }
        if !outgoing {
            photo.react = { emoji in
                Task { await MausBotStore.shared.react(emoji, to: self, thread: thread, identity: identity) }
            }
        }
        return photo
    }
}

private extension MausMessage.Attachment {
    @MainActor func source(messageID: String, thread: String, identity: UUID) -> ChatMediaSource {
        let attachment = self
        return ChatMediaSource(id: .maus(account: identity, thread: thread, message: messageID, path: attachment.path),
                                         path: attachment.name ?? attachment.path, webConsentPath: nil,
                                         isCurrent: {
                MausBotStore.shared.mediaIdentity == identity && MausBotStore.shared.thread == thread
            }, data: {
                guard MausBotStore.shared.mediaIdentity == identity && MausBotStore.shared.thread == thread else { throw MausError.invalidRoute }
                // The authenticated attachment store, not a URL embedded by the bot.
                return try await MausBotStore.shared.attachment(attachment.path, thread: thread)
            })
    }
}

private struct MausAttachmentView: View {
    @Environment(HermesAttachmentPicker.self) private var picker
    let attachment: MausMessage.Attachment
    let messageID: String
    let thread: String?
    let identity: UUID
    @concurrent private static func save(_ data: Data, to target: URL) async throws {
        let scoped = target.startAccessingSecurityScopedResource()
        defer { if scoped { target.stopAccessingSecurityScopedResource() } }
        try data.write(to: target, options: .atomic)
    }

    @State private var problem = false
    var body: some View {
        if let thread, attachment.kind == "image" || attachment.kind == "audio" {
            let source = attachment.source(messageID: messageID, thread: thread, identity: identity)
            if attachment.kind == "image" { ChatMediaImage(source: source).id(source.id) }
            else { ChatMediaVoice(key: .maus(source.id), source: source, transcript: attachment.text).id(source.id) }
        } else {
            Button(attachment.name ?? "Download file", systemImage: "arrow.down.doc") {
                guard let thread else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = ((attachment.name ?? "Attachment") as NSString).lastPathComponent
                picker.present(panel) {
                    guard let target = panel.url else { return }
                    do {
                        let data = try await MausBotStore.shared.download(attachment.path, message: messageID, thread: thread, identity: identity)
                        try await Self.save(data, to: target)
                    } catch { problem = true }
                }
            }.font(.caption)
            if problem { Text("Download unavailable").font(.caption) }
        }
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
            let title = count == 1 ? "What I did · 1 tool call" : "What I did · \(count) tool calls"
            if !steps.isEmpty {
                TelegramActivityRow(steps: steps, title: title)
            } else if count > 0 {
                TelegramActivityRow(steps: [.init(id: digestRow.id, name: "Tool details unavailable", detail: "", failed: false)],
                                    title: title)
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

private struct MausDraftThumbnail: View {
    let file: MausDraftFile
    @State private var thumbnail: NSImage?

    var body: some View {
        Group {
            if let thumbnail {
                ChatDraftImage(data: file.bytes, name: file.name, thumbnail: thumbnail)
            } else {
                Label(file.name, systemImage: "photo").lineLimit(1)
            }
        }.task(id: file.id) {
            guard let image = await HermesMediaLoader.thumbnail(file.bytes), !Task.isCancelled else { return }
            thumbnail = NSImage(cgImage: image, size: .zero)
        }
    }
}
