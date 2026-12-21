import AppKit
import HermesKit
import SwiftUI

extension EnvironmentValues {
    /// Only the content of an incoming bubble can opt into dark text.
    @Entry var hermesDarkInk = false
}

/// The tail lies inside the measured bounds so a send animation and its destination
/// have the same silhouette. Reserve its width even in the middle of a group.
struct HermesBubbleShape: Shape {
    let outgoing: Bool
    var joined = false
    var joinsNext = false

    static let tail: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let w = rect.width - Self.tail
        let h = rect.height
        guard w > 0, h > 0 else { return Path() }
        let radius = min(16, w / 2, h / 2)
        let inner = min(8, radius)
        var path = Path()
        path.move(to: CGPoint(x: radius, y: 0))
        path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: h),
                    radius: joined ? inner : radius)
        if joinsNext || radius < 14 {
            path.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: 0, y: h),
                        radius: joinsNext ? inner : radius)
        } else {
            path.addLine(to: CGPoint(x: w, y: h - radius))
            path.addCurve(to: CGPoint(x: w + 5.5, y: h - 1.5),
                          control1: CGPoint(x: w, y: h - 8), control2: CGPoint(x: w + 1, y: h - 5))
            path.addQuadCurve(to: CGPoint(x: w + 5, y: h), control: CGPoint(x: w + 6.5, y: h - 0.5))
            path.addQuadCurve(to: CGPoint(x: w - 4, y: h - 3), control: CGPoint(x: w, y: h))
            path.addQuadCurve(to: CGPoint(x: w - radius, y: h), control: CGPoint(x: w - 9, y: h))
        }
        path.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: .zero, radius: radius)
        path.addArc(tangent1End: .zero, tangent2End: CGPoint(x: w, y: 0), radius: radius)
        path.closeSubpath()
        return path.applying(CGAffineTransform(a: outgoing ? 1 : -1, b: 0, c: 0, d: 1,
                                              tx: outgoing ? rect.minX : rect.maxX, ty: rect.minY))
    }
}

/// The footer takes the actual width of the bubble. A short reply can have
/// a wider footer without forcing whitespace into the bubble itself.
private struct HermesBubbleColumn: Layout {
    let outgoing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
        guard subviews.count > 1 else { return row }
        let footer = subviews[1].sizeThatFits(.init(width: row.width, height: nil))
        return CGSize(width: max(row.width, footer.width), height: row.height + 1 + footer.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let x = outgoing ? bounds.maxX : bounds.minX
        subviews[0].place(at: CGPoint(x: x, y: bounds.minY), anchor: outgoing ? .topTrailing : .topLeading,
                          proposal: .init(width: proposal.width, height: nil))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                              proposal: .init(width: bounds.width, height: nil))
        }
    }
}

/// Both streaming and completed messages use the same margins and type metrics.
struct HermesBubble<Content: View>: View {
    let bot: HermesKit.Contact?
    let outgoing: Bool
    var joined = false
    var joinsNext = false
    var itemID: TranscriptItem.ID?
    var date: Date?
    var copySource: String?
    var reactions: String = ""
    @ViewBuilder let content: Content

    var body: some View {
        TelegramMessageBubble(outgoing: outgoing, joined: joined, joinsNext: joinsNext,
                              target: itemID.map(ChatFlightID.hermes), date: date,
                              copySource: copySource, reactions: reactions,
                              avatar: {
            if let bot { HermesAvatar(bot: bot, size: HermesAppearance.shared.avatarSize) }
            else { Color.clear }
        }, content: { content })
    }
}

/// Identical avatar, tail, timestamp, footer and animation geometry for both backends.
struct TelegramMessageBubble<Avatar: View, Content: View>: View {
    @Environment(\.replyElement) private var replyElement
    let outgoing: Bool
    var joined = false
    var joinsNext = false
    var target: ChatFlightID?
    var date: Date?
    var copySource: String?
    var reactions: String = ""
    @ViewBuilder let avatar: Avatar
    @ViewBuilder let content: Content

    var body: some View {
        let appearance = HermesAppearance.shared
        let avatarColumn = outgoing ? 0 : appearance.avatarSize + 4
        let width = 528 * appearance.width / HermesChatLayout.defaultSize.width
        HStack(alignment: .bottom, spacing: 4) {
            if outgoing { Spacer(minLength: 86) }
            HermesBubbleColumn(outgoing: outgoing) {
                // Align the avatar with the tail, not the timestamp.
                HStack(alignment: .bottom, spacing: 4) {
                    if !outgoing {
                        if !joinsNext {
                            avatar.frame(width: appearance.avatarSize, height: appearance.avatarSize)
                        } else {
                            Color.clear.frame(width: appearance.avatarSize, height: 1)
                        }
                    }
                    surface
                }
                if date != nil || copySource != nil || !reactions.isEmpty {
                    HStack(spacing: 4) {
                        if outgoing { Spacer(minLength: 0) }
                        if let copySource { CopyMarkdownButton(source: copySource) }
                        if !reactions.isEmpty { HermesReactions(symbols: reactions) }
                        if !outgoing { Spacer(minLength: 0) }
                        if let date { HermesMessageTime(date: date, target: outgoing ? target : nil) }
                    }
                    .padding(.leading, outgoing ? 0 : avatarColumn + HermesBubbleShape.tail + 5)
                    .padding(.trailing, outgoing ? HermesBubbleShape.tail + 6 : 10)
                    .frame(minHeight: 18)
                }
            }
            .frame(maxWidth: width + avatarColumn, alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: 42) }
        }
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, joined ? 3 : 9)
    }

    private var surface: some View {
        let appearance = HermesAppearance.shared
        let darkInk = !outgoing && appearance.agentNeedsDarkText
        let fill = outgoing ? appearance.color.fill : appearance.agentFill
        let shape = HermesBubbleShape(outgoing: outgoing, joined: joined, joinsNext: joinsNext)
        return VStack(alignment: .leading, spacing: 0) { content }
            .font(.system(size: appearance.textSize))
            .lineSpacing(2)
            .foregroundStyle(darkInk ? Color.black : .white)
            .environment(\.hermesDarkInk, darkInk)
            .environment(\.hermesBubbleFill, fill)
            .environment(\.colorScheme, darkInk ? .light : .dark)
            .padding(.horizontal, 12)
            .padding(outgoing ? .trailing : .leading, HermesBubbleShape.tail)
            .padding(.vertical, 10)
            .frame(minWidth: 46, minHeight: 35)
            .hermesFlightTarget(id: outgoing ? target : nil, shape: shape, color: fill)
            .replyLanding(replyElement)
    }
}

@MainActor
enum HermesMessageClipboard {
    /// Keep the original markup, including inline media and fenced code.
    @discardableResult
    static func copyMarkdown(_ source: String, to board: NSPasteboard = .general) -> Bool {
        guard !source.isEmpty else { return false }
        board.clearContents()
        return board.setString(source, forType: .string)
    }
}

private struct CopyMarkdownButton: View {
    let source: String
    @State private var hovering = false
    @State private var receipt: Receipt?

    private struct Receipt {
        let id = UUID()
        let copied: Bool
    }

    var body: some View {
        let label: Text = if let receipt {
            receipt.copied ? Text("Copied") : Text("Copy failed")
        } else {
            Text("Copy Markdown")
        }
        Button {
            receipt = Receipt(copied: HermesMessageClipboard.copyMarkdown(source))
        } label: {
            Group {
                if let receipt {
                    Image(systemName: receipt.copied ? "checkmark" : "exclamationmark.triangle")
                        .foregroundStyle(receipt.copied ? Color.mint : .orange)
                } else {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.56))
                }
            }
            .font(.system(size: 11, weight: .medium))
            .frame(width: 24, height: 21)
            .background(.white.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .onChange(of: source) { receipt = nil }
        .task(id: receipt?.id) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            receipt = nil
        }
    }
}

private struct HermesReactions: View {
    let symbols: String

    var body: some View {
        Text(symbols)
            .font(.system(size: 13)).padding(.horizontal, 7).padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
    }
}

struct HermesMessage: View {
    let item: TranscriptItem
    let previous: TranscriptItem?
    let next: TranscriptItem?
    let chat: ChatThread
    let bot: HermesKit.Contact

    var album: [TranscriptItem]?

    private var dividerDate: Date? {
        guard let date = item.date, HermesChatLayout.separates(date, from: previous?.date) else { return nil }
        return date
    }

    private func joins(_ earlier: TranscriptItem?, _ later: TranscriptItem?) -> Bool {
        guard let earlier, let later, HermesChatLayout.canGroup(earlier.date, later.date) else { return false }
        switch (earlier.content, later.content) {
        case (.user, .user), (.assistant, .assistant): return true
        case (.member(let a, _), .member(let b, _)):
            return a == b && !a.isEmpty
        case (.botMessage(let a, _, _), .botMessage(let b, _, _)):
            return a == b && HermesChatStore.shared.sender(.displayName(a), in: chat) != nil
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let date = dividerDate {
                Text(date.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.top, previous == nil ? 0 : 12)
            }
            if let album, let session = chat.storedSessionID, let gateway = HermesChatStore.shared.gatewayID {
                let profile = bot.details?.profile ?? chat.contactID
                let photos = album.flatMap { entry -> [ChatAlbumPhoto] in
                    let text: String
                    switch entry.content {
                    case .user(let body), .assistant(let body): text = body
                    default: return []
                    }
                    let media = HermesMediaParts.split(text, item: entry, chat: chat)
                    return media.parts.enumerated().compactMap { index, part in
                        guard case .image(let path) = part else { return nil }
                        let file = HermesMediaFile(gateway: gateway, botID: chat.contactID, profile: profile,
                                                   sessionID: session, path: path)
                        return ChatAlbumPhoto(source: file.source(sent: chat.sentImages[path]),
                            landing: isMine ? nil : .part(bot: chat.contactID, message: String(entry.id), index: index),
                            date: entry.date)
                    }
                }
                HermesBubble(bot: bot, outgoing: isMine, joined: joins(previous, item), joinsNext: joins(album.last, next),
                             itemID: item.id, date: album.last?.date) {
                    ChatMediaAlbum(photos: photos)
                }
            } else { row }
        }
        #if HERMES_INTEGRATION_TESTS
        .background(HermesHistoryMarker(id: item.id).allowsHitTesting(false))
        #endif
    }

    private var reactions: String { item.reactions.map(\.emoji).joined(separator: " ") }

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
            TelegramActivityRow(steps: steps.map { step in
                .init(id: String(describing: step.id), name: step.name,
                      detail: step.summary ?? step.context, failed: step.state == .failed)
            })
        case .notice(let text), .viewNotice(let text, _):
            notice(text)
        case .output(let text):
            HermesBubble(bot: bot, outgoing: false, date: item.date,
                         copySource: text.isEmpty ? nil : text, reactions: reactions) {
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
                case .answered(let text):
                    message(text, title: answer.from, source: .profile(answer.from))
                case .failed(let text), .pending(let text):
                    message(text, title: answer.from, source: .profile(answer.from), copyable: false)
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

    @ViewBuilder
    private func message(_ text: String, title: String? = nil, source: HermesChatStore.Sender? = nil,
                         copyable: Bool = true) -> some View {
        let author: HermesKit.Contact? = if let source {
            HermesChatStore.shared.sender(source, in: chat)
        } else {
            bot
        }
        let heading = source == nil ? title : author?.name ?? title
        let joined = joins(previous, item)
        let media = HermesMediaParts.split(text, item: item, chat: chat)
        let groups = HermesMediaParts.bubbles(media.parts)
        ForEach(groups.indices, id: \.self) { index in
            let first = index == 0
            let last = index == groups.count - 1
            let offset = groups.prefix(index).reduce(0) { $0 + $1.count }
            let album = groups[index].count > 1 && groups[index].allSatisfy(\.isImage)
            HermesBubble(bot: author, outgoing: isMine, joined: !first || joined,
                         joinsNext: !last || joins(item, next),
                         itemID: first ? item.id : nil, date: last ? item.date : nil,
                         copySource: last && !isMine && copyable && !text.isEmpty ? text : nil,
                         reactions: last ? reactions : "") {
                VStack(alignment: .leading, spacing: 5) {
                    if first, !joined, let heading, !heading.isEmpty {
                        let accent = author.map { HermesAvatar.tint(for: $0) } ?? Color.secondary
                        Text(verbatim: heading).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(!groups[index][0].isImage && HermesAppearance.shared.agentNeedsDarkText
                                ? accent.mix(with: .black, by: 0.72) : accent.mix(with: .white, by: 0.28))
                    }
                    HermesMediaContent(parts: groups[index], transcripts: media.transcripts,
                                       item: item, chat: chat, partOffset: offset) { words in
                        HermesMarkdown(source: words, outgoing: isMine)
                    }
                }
                .contextMenu {
                    Button("Copy Markdown") { HermesMessageClipboard.copyMarkdown(text) }
                    Button("Copy to draft") {
                        let store = HermesChatStore.shared
                        if store.thread === chat {
                            store.appendDraft(HermesMediaParts.cleanText(text, item: item, chat: chat), to: chat.contactID)
                        }
                    }
                }
            }
            .environment(\.replyElement, isMine || album ? nil : .part(bot: chat.contactID, message: String(item.id), index: offset))
        }
    }
}

/// A compact, collapsed tool list; one common presentation for both protocols.
struct TelegramActivityStep: Identifiable {
    let id: String
    let name: String
    let detail: String
    let failed: Bool
}
struct TelegramActivityRow: View {
    let steps: [TelegramActivityStep]
    var title: String? = nil
    @State private var expanded = false
    var body: some View {
        if let last = steps.last {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: step.failed ? "exclamationmark.circle" : "chevron.right")
                        Text(step.name).fontWeight(.medium)
                        Text(verbatim: step.detail).lineLimit(3).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } label: {
                Label(title ?? (steps.count > 1 ? "\(last.name) · \(steps.count)" : last.name), systemImage: "wrench.and.screwdriver")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.leading, HermesAppearance.shared.avatarSize + 9).padding(.top, 10)
        }
    }
}
