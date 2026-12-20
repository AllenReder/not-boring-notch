import AppKit
import AVFoundation
import SwiftUI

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
                    history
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
                    composer
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 4)
        .environment(\.colorScheme, .dark)
        .onChange(of: store.selectedID) { follow = true }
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
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if store.hasMore {
                        Button("Load earlier messages") {
                            let anchor = store.messages.first(where: \.shown)?.id
                            follow = false
                            Task {
                                await store.reload(older: true)
                                if let anchor { scroll.scrollTo(anchor, anchor: .top) }
                            }
                        }.disabled(store.loading).frame(maxWidth: .infinity)
                    }
                    ForEach(store.messages.filter(\.shown)) { row in
                        MausMessageBubble(row: row, bot: store.selected).id(row.id)
                    }
                    if !store.liveText.isEmpty {
                        MausBubble(outgoing: false, bot: store.selected, date: nil) {
                            HermesMarkdown(source: store.liveText)
                        }
                    }
                    if store.busy { HermesWorkingStatus(status: nil) }
                    Color.clear.frame(height: 1).id("maus-bottom")
                }.padding(.horizontal, 12)
            }
            .defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 90
            } action: { _, close in follow = close }
            .onChange(of: store.messages.last?.id) { if follow { scroll.scrollTo("maus-bottom", anchor: .bottom) } }
            .onChange(of: store.liveText) { if follow { scroll.scrollTo("maus-bottom", anchor: .bottom) } }
            .onChange(of: store.selectedID) { scroll.scrollTo("maus-bottom", anchor: .bottom) }
            .overlay(alignment: .bottomTrailing) {
                if !follow {
                    Button { follow = true; scroll.scrollTo("maus-bottom", anchor: .bottom) } label: {
                        Image(systemName: "arrow.down.circle.fill").font(.title2)
                    }.buttonStyle(.plain).padding(8).help("Latest message")
                }
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HermesEditor(text: Binding(get: { store.draft }, set: { store.editDraft($0) }),
                         font: .systemFont(ofSize: HermesAppearance.shared.textSize),
                         submit: submit, cycle: { store.cycle($0) }, onClose: onClose,
                         paste: { _ in false }, commandKey: { _ in false })
                .environment(flight)
            if store.busy {
                Button { Task { await store.stop() } } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .help("Stop current turn").disabled(!store.online || store.turnID == nil)
            }
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(store.canSend ? Color.accentColor : .gray)
            }.disabled(!store.canSend)
        }
        .buttonStyle(.plain).padding(10)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
        .padding([.horizontal, .bottom], 10)
    }
    private func submit() {
        guard store.canSend else { return }
        follow = true
        Task { await store.send() }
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

private struct MausBubble<Content: View>: View {
    let outgoing: Bool
    let bot: MausBot?
    let date: Date?
    @ViewBuilder let content: Content
    var body: some View {
        let appearance = HermesAppearance.shared
        let dark = !outgoing && appearance.agentNeedsDarkText
        let fill = outgoing ? appearance.color.fill : appearance.agentFill
        HStack(alignment: .bottom, spacing: 4) {
            if outgoing { Spacer(minLength: 70) }
            if !outgoing, let bot { MausBotAvatar(bot: bot, size: appearance.avatarSize) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) { content }
                    .font(.system(size: appearance.textSize))
                    .foregroundStyle(dark ? Color.black : .white)
                    .environment(\.hermesDarkInk, dark)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .padding(outgoing ? .trailing : .leading, HermesBubbleShape.tail)
                    .background(fill, in: HermesBubbleShape(outgoing: outgoing))
                if let date { Text(date, style: .time).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 10) }
            }
            if !outgoing { Spacer(minLength: 45) }
        }.frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading).padding(.top, 7)
    }
}

private struct MausMessageBubble: View {
    let row: MausMessage
    let bot: MausBot?
    var body: some View {
        MausBubble(outgoing: row.outgoing, bot: bot, date: row.at.map { Date(timeIntervalSince1970: $0 / 1000) }) {
            if let text = row.text, !text.isEmpty {
                if row.outgoing { Text(text).textSelection(.enabled) }
                else { HermesMarkdown(source: text) }
            }
            ForEach(Array((row.attachments ?? []).enumerated()), id: \.offset) { _, attachment in
                MausAttachmentView(attachment: attachment)
            }
            if let card = row.card { MausCardView(card: card, thread: MausBotStore.shared.thread, identity: MausBotStore.shared.mediaIdentity) }
            if (row.text ?? "").isEmpty && row.attachments?.isEmpty != false && row.card == nil {
                Text("View this item in OpenMausBot").font(.caption).foregroundStyle(.secondary)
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
            Label(attachment.name ?? "File (open in MausBot)", systemImage: "doc").font(.caption)
        }
    }
}
