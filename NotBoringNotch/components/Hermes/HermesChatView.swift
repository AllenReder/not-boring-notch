import HermesKit
import SwiftUI

struct HermesChatView: View {
    let onClose: () -> Void
    private let store = HermesChatStore.shared

    var body: some View {
        VStack(spacing: 8) {
            if store.model.isRestoring && !store.demo {
                ProgressView("Restoring sign-in…")
            } else if store.gatewayID == nil {
                Image(systemName: "bubble.left.and.bubble.right").font(.largeTitle)
                Text("Chat with your Hermes bots").font(.headline)
                Button("Open Hermes Settings") { showSettings() }
            } else {
                botBar
                if let chat = store.thread, let bot = store.bots.first(where: { $0.id == chat.contactID }) {
                    conversation(chat, bot: bot)
                        .id(ObjectIdentifier(chat))
                } else {
                    Spacer()
                    if case .connecting = store.model.link {
                        ProgressView("Connecting…")
                    } else {
                        Text("No bots available").foregroundStyle(.secondary)
                        Button("Reconnect") { store.model.reconnect() }
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 6)
        .environment(\.colorScheme, .dark)
        .onChange(of: store.selectedID, initial: true) { store.refreshChat() }
        .onChange(of: store.gatewayID) { store.refreshChat() }
        .onChange(of: store.model.link) { store.refreshChat() }
    }

    private func showSettings() {
        onClose()
        SettingsWindowController.shared.showHermesSettings()
    }

    private var botBar: some View {
        let bots = store.bots
        let selectedID = store.selectedID
        let names = Dictionary(grouping: bots, by: \.name)
        return HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(bots) { bot in
                            let selected = selectedID == bot.id
                            let duplicate = names[bot.name]?.count ?? 0 > 1
                            Button { store.select(bot.id) } label: {
                                HStack(spacing: 6) {
                                    if bot.activity == .needsYou {
                                        Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                                    } else if bot.activity == .working {
                                        ProgressView().controlSize(.mini)
                                    } else if bot.hasUnread {
                                        Circle().fill(.cyan).frame(width: 6, height: 6)
                                    }
                                    Text(duplicate ? "\(bot.name) · @\(bot.id)" : bot.name).lineLimit(1)
                                }
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                .foregroundStyle(.white.opacity(selected ? 1 : 0.7))
                                .padding(.horizontal, 11)
                                .frame(height: 26)
                                .background(.white.opacity(selected ? 0.16 : 0.05), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(bot.id)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selectedID, initial: true) {
                    if let id = selectedID { proxy.scrollTo(id) }
                }
            }
            switch store.model.link {
            case .online: EmptyView()
            case .connecting: ProgressView().controlSize(.small)
            case .offline(let reason):
                Button { store.model.reconnect() } label: {
                    Label("Offline", systemImage: "wifi.slash").foregroundStyle(.orange)
                }
                .help(reason)
                .buttonStyle(.plain)
            }
            Button { showSettings() } label: {
                Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Hermes Settings")
            .accessibilityLabel("Hermes Settings")
        }
        .frame(height: 26)
    }

    @ViewBuilder
    private func conversation(_ chat: ChatThread, bot: HermesKit.Contact) -> some View {
        HermesHistory(chat: chat)
        if case .failed(let reason) = chat.phase {
            HStack {
                Text(reason).lineLimit(2).help(reason)
                Button("Retry") { store.refreshChat() }
            }
            .foregroundStyle(.orange)
        } else if let reason = chat.stopFailure ?? chat.banner {
            Text(reason).lineLimit(2).help(reason).foregroundStyle(.orange)
        }
        HermesPendingView(chat: chat)
        HermesComposer(chat: chat, name: bot.name, onClose: onClose)
            .onChange(of: chat.prefill, initial: true) {
                guard let text = chat.prefill, store.thread === chat else { return }
                store.appendDraft(text, to: chat.contactID)
                chat.prefill = nil
            }
    }
}

private struct HermesHistory: View {
    let chat: ChatThread
    @State private var following = true
    @State private var position = ScrollPosition(edge: .bottom)

    var body: some View {
        let state = chat.state
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(state.items) { item in
                    HermesMessage(item: item, chat: chat)
                }
                if !state.draft.isEmpty {
                    Text(verbatim: state.draft)
                        .textSelection(.enabled)
                } else if state.isRunning {
                    HStack {
                        ProgressView().controlSize(.mini)
                        Text(state.live.status ?? String(localized: "Working…"))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 5)
            .padding(.vertical, 6)
        }
        .overlay {
            if state.items.isEmpty, !state.isRunning {
                switch chat.phase {
                case .loading: ProgressView("Opening chat…")
                case .ready: Text("Start a conversation").foregroundStyle(.secondary)
                case .failed: EmptyView()
                }
            }
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 12
        } action: { _, atEnd in
            if atEnd || position.isPositionedByUser { following = atEnd }
        }
        .onChange(of: chat.sends) { jumpToLatest() }
        .overlay(alignment: .bottom) {
            if !following {
                Button { jumpToLatest() } label: {
                    Label("Latest", systemImage: "arrow.down")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func jumpToLatest() {
        following = true
        position.scrollTo(edge: .bottom)
    }
}

private struct HermesMessage: View {
    let item: TranscriptItem
    let chat: ChatThread

    var body: some View {
        content
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var content: some View {
        switch item.content {
        case .user(let text):
            Text(verbatim: text)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.blue.opacity(0.58), in: RoundedRectangle(cornerRadius: 14))
                .padding(.leading, 52)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .contextMenu {
                    Button("Copy to draft") {
                        let store = HermesChatStore.shared
                        if store.thread === chat { store.appendDraft(text, to: chat.contactID) }
                    }
                }
        case .assistant(let text), .member(_, let text):
            reply(text).padding(.trailing, 20)
        case .activity(let steps):
            if let step = steps.last {
                Label(steps.count > 1 ? "\(step.name) · \(steps.count)" : step.name, systemImage: "wrench")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .notice(let text), .viewNotice(let text, _):
            Text(verbatim: text).font(.caption).foregroundStyle(.secondary)
        case .output(let text):
            Text(verbatim: text).font(.system(.caption, design: .monospaced))
        case .background(let name, let text), .result(let name, let text),
             .routine(let name, let text), .botMessage(let name, let text, _):
            note(name, text)
        case .pluginCard(let card):
            note(card.pluginName, card.text)
        case .approvals(let approved):
            Text(AnsweredApproval.summary(of: approved)).font(.caption).foregroundStyle(.secondary)
        case .botAsk(let ask):
            note(ask.to.joined(separator: ", "), ask.message)
        case .botAnswer(let answers):
            ForEach(Array(answers.enumerated()), id: \.offset) { _, answer in
                switch answer.outcome {
                case .answered(let text), .failed(let text), .pending(let text): note(answer.from, text)
                case .lost, .silent: EmptyView()
                @unknown default: EmptyView()
                }
            }
        case .progress: EmptyView()
        @unknown default: EmptyView()
        }
    }

    private func reply(_ text: String) -> Text {
        // Preserve paragraph breaks and code blocks. Parse inline styling only on completed rows.
        if text.count < 16_384, !text.contains("```"),
           let styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(styled)
        }
        return Text(verbatim: text)
    }

    private func note(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if !text.isEmpty { Text(verbatim: text) }
        }
    }
}
