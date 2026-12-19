import HermesKit
import SwiftUI

struct HermesChatView: View {
    let outerRadius: CGFloat
    let onClose: () -> Void
    private let store = HermesChatStore.shared

    var body: some View {
        VStack(spacing: 10) {
            if store.model.isRestoring && !store.demo {
                ProgressView("Restoring sign-in…")
            } else if store.gatewayID == nil {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 38)).foregroundStyle(.mint)
                Text("Chat with your Hermes bots").font(.title3.weight(.semibold))
                Button("Open Hermes Settings") { showSettings() }
                    .controlSize(.large).buttonStyle(.borderedProminent)
            } else {
                HermesBotBar(onSettings: showSettings)
                Divider().opacity(0.7)
                if let chat = store.thread, let bot = store.bots.first(where: { $0.id == chat.contactID }) {
                    conversation(chat, bot: bot)
                        .id(ObjectIdentifier(chat))
                } else {
                    Spacer()
                    if case .connecting = store.model.link {
                        ProgressView("Connecting…")
                    } else if !store.allBots.isEmpty && store.bots.isEmpty {
                        Text("All bots are hidden on this Mac.").foregroundStyle(.secondary)
                        Button("Open Hermes Settings") { showSettings() }
                    } else {
                        Text("No bots available").foregroundStyle(.secondary)
                        Button("Reconnect") { store.model.reconnect() }
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 4)
        .environment(\.colorScheme, .dark)
        .onChange(of: store.selectedID, initial: true) { store.refreshChat() }
        .onChange(of: store.gatewayID) { store.refreshChat() }
        .onChange(of: store.model.link) { store.refreshChat() }
    }

    private func showSettings() {
        onClose()
        SettingsWindowController.shared.showHermesSettings()
    }

    @ViewBuilder
    private func conversation(_ chat: ChatThread, bot: HermesKit.Contact) -> some View {
        GeometryReader { area in
            VStack(spacing: 10) {
                HermesHistory(chat: chat, bot: bot)
                if !chat.sideQuestions.isEmpty {
                    HermesSideQuestions(chat: chat, maxHeight: min(132, area.size.height * 0.45))
                }
            }
        }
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
        HermesComposer(chat: chat, name: bot.name, onClose: onClose,
                       cornerRadius: HermesChatLayout.composerRadius(outerRadius: outerRadius))
            .layoutPriority(1)
            .onChange(of: chat.prefill, initial: true) {
                guard let text = chat.prefill, store.thread === chat else { return }
                store.appendDraft(text, to: chat.contactID)
                chat.prefill = nil
            }
    }
}

/// /btw questions are separate from the transcript and can finish during another reply.
private struct HermesSideQuestions: View {
    let chat: ChatThread
    let maxHeight: CGFloat

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(chat.sideQuestions.reversed()) { question in
                    HStack(alignment: .top, spacing: 9) {
                        Text(verbatim: "/btw")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .accessibilityLabel("Side question")
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: question.question)
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            switch question.answer {
                            case .waiting: HermesWorkingStatus(status: String(localized: "Working…"))
                            case .answered(let text): HermesMessage.inlineMarkdown(text)
                            case .failed(let reason):
                                Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                            @unknown default: Text("Failed").foregroundStyle(.orange)
                            }
                        }
                        .font(.system(size: HermesAppearance.shared.textSize))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button { chat.dismiss(question) } label: {
                            Image(systemName: "xmark").frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss side question")
                        .help("Dismiss side question")
                    }
                }
            }
            .padding(10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct HermesHistory: View {
    let chat: ChatThread
    let bot: HermesKit.Contact
    @State private var following = true
    @State private var position = ScrollPosition(edge: .bottom)

    var body: some View {
        let state = chat.state
        let items = state.items
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Keep history lazy, but measure the growing reply directly so a
                // large delta can't leave the scroll view with an estimated height.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items.enumerated(), id: \.element.id) { index, item in
                        HermesMessage(item: item, previous: index > 0 ? items[index - 1] : nil,
                                      chat: chat, bot: bot)
                    }
                }
                if !state.draft.isEmpty || state.isRunning {
                    HermesBubble(bot: bot, outgoing: false) {
                        if !state.draft.isEmpty {
                            // HermesKit announces the first visible word and completion, but
                            // deliberately skips most deltas. Sample only this visible bubble.
                            TimelineView(.animation(minimumInterval: 0.08, paused: !state.isRunning)) { _ in
                                Text(verbatim: chat.state.draft).textSelection(.enabled)
                            }
                        } else {
                            HermesWorkingStatus(status: state.live.status)
                        }
                    }
                }
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if items.isEmpty, !state.isRunning {
                switch chat.phase {
                case .loading: ProgressView("Opening chat…")
                case .ready:
                    VStack(spacing: 9) {
                        HermesAvatar(bot: bot, size: 58)
                        Text(bot.name).font(.headline)
                        Text("Start a conversation").foregroundStyle(.secondary)
                    }
                case .failed: EmptyView()
                }
            }
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentSize.height - geometry.containerSize.height
        } action: { previous, current in
            if following && current > max(previous, 0) { position.scrollTo(edge: .bottom) }
        }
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
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain).padding(.bottom, 4)
            }
        }
    }

    private func jumpToLatest() {
        following = true
        position.scrollTo(edge: .bottom)
    }
}
