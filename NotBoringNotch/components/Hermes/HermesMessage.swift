import HermesKit
import SwiftUI

/// Both streaming and completed messages use the same margins and type metrics.
struct HermesBubble<Content: View>: View {
    let bot: HermesKit.Contact?
    let outgoing: Bool
    var joined = false
    @ViewBuilder let content: Content

    var body: some View {
        let appearance = HermesAppearance.shared
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: !outgoing && joined ? 6 : 19, bottomLeadingRadius: outgoing ? 19 : 6,
            bottomTrailingRadius: outgoing ? 6 : 19, topTrailingRadius: outgoing && joined ? 6 : 19)
        HStack(alignment: .bottom, spacing: 9) {
            if outgoing {
                Spacer(minLength: 86)
            } else if let bot {
                HermesAvatar(bot: bot, size: appearance.avatarSize)
            } else {
                // Preserve the incoming text column when Hermes can't identify the sender.
                Color.clear.frame(width: appearance.avatarSize, height: 1)
            }
            content
                .font(.system(size: appearance.textSize))
                .lineSpacing(2)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(outgoing ? appearance.color.fill
                                      : Color(red: 0.13, green: 0.135, blue: 0.155), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.055)))
                .frame(maxWidth: 528 * appearance.width / HermesChatLayout.defaultSize.width,
                       alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: 42) }
        }
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, joined ? 5 : 12)
    }
}

struct HermesMessage: View {
    let item: TranscriptItem
    let previous: TranscriptItem?
    let chat: ChatThread
    let bot: HermesKit.Contact

    private var dividerDate: Date? {
        guard let date = item.date, HermesChatLayout.separates(date, from: previous?.date) else { return nil }
        return date
    }

    private var joined: Bool {
        guard dividerDate == nil, let previous else { return false }
        switch (previous.content, item.content) {
        case (.user, .user), (.assistant, .assistant): return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let date = dividerDate {
                Text(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.top, previous == nil ? 0 : 12)
            }
            row
            if !item.reactions.isEmpty {
                Text(item.reactions.map(\.emoji).joined(separator: " "))
                    .font(.system(size: 13)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
                    .padding(.leading, HermesAppearance.shared.avatarSize + 18).padding(.trailing, 10).padding(.top, -4)
            }
        }
    }

    private var isMine: Bool {
        if case .user = item.content { return true }
        return false
    }

    @ViewBuilder
    private var row: some View {
        switch item.content {
        case .user(let text), .assistant(let text):
            message(text)
        case .member(let id, let text):
            message(text, title: id, source: .profile(id))
        case .activity(let steps):
            if let last = steps.last {
                DisclosureGroup {
                    ForEach(steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: step.state == .failed ? "exclamationmark.circle" : "chevron.right")
                            Text(step.name).fontWeight(.medium)
                            Text(verbatim: step.summary ?? step.context).lineLimit(3).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } label: {
                    Label(steps.count > 1 ? "\(last.name) · \(steps.count)" : last.name, systemImage: "wrench.and.screwdriver")
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.leading, HermesAppearance.shared.avatarSize + 9).padding(.top, 10)
            }
        case .notice(let text), .viewNotice(let text, _):
            notice(text)
        case .output(let text):
            HermesBubble(bot: bot, outgoing: false) {
                Text(verbatim: text)
                    .font(.system(size: HermesAppearance.shared.textSize - 1, design: .monospaced))
                    .textSelection(.enabled)
            }
        case .background(let title, let text), .result(let title, let text),
             .routine(let title, let text):
            message(text, title: title)
        case .botMessage(let from, let text, _):
            message(text, title: from, source: .displayName(from))
        case .pluginCard(let card):
            message(card.text, title: card.pluginName)
        case .approvals(let approved):
            notice(AnsweredApproval.summary(of: approved))
        case .botAsk(let ask):
            message(ask.message, title: ask.to.joined(separator: ", "))
        case .botAnswer(let answers):
            ForEach(Array(answers.enumerated()), id: \.offset) { _, answer in
                switch answer.outcome {
                case .answered(let text), .failed(let text), .pending(let text):
                    message(text, title: answer.from, source: .profile(answer.from))
                case .lost, .silent: EmptyView()
                @unknown default: EmptyView()
                }
            }
        case .progress: EmptyView()
        @unknown default: EmptyView()
        }
    }

    private func notice(_ text: String) -> some View {
        Text(verbatim: text).textSelection(.enabled).font(.caption)
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.top, 10)
    }

    private func message(_ text: String, title: String? = nil, source: HermesChatStore.Sender? = nil) -> some View {
        let author: HermesKit.Contact?
        if let source {
            author = HermesChatStore.shared.sender(source, in: chat)
        } else {
            author = bot
        }
        let heading = source == nil ? title : author?.name ?? title
        return HermesBubble(bot: author, outgoing: isMine, joined: joined) {
            VStack(alignment: .leading, spacing: 5) {
                if let heading, !heading.isEmpty {
                    Text(verbatim: heading).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(author.map { HermesAvatar.tint(for: $0) } ?? Color.secondary)
                }
                HermesMediaContent(text: text, item: item, chat: chat) { words in
                    (isMine ? Text(verbatim: words) : Self.inlineMarkdown(words)).textSelection(.enabled)
                }
            }
            .contextMenu {
                Button("Copy to draft") {
                    let store = HermesChatStore.shared
                    if store.thread === chat {
                        store.appendDraft(HermesMediaParts.cleanText(text, item: item, chat: chat), to: chat.contactID)
                    }
                }
            }
        }
    }

    static func inlineMarkdown(_ text: String) -> Text {
        if text.utf8.count < 32_768, !text.contains("```"),
           let styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(styled)
        }
        return Text(verbatim: text)
    }
}
