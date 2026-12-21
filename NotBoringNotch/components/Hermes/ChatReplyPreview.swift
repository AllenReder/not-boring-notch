import HermesKit
import SwiftUI

/// Resolve media only while its banner is visible. A background bot does not
/// have to become the selected conversation just to supply an attachment.
@MainActor
private extension ChannelNotification.ReplyPart {
    func media(path: String, gateway: String, bot: String) -> (ChatMediaSource, HermesVoiceClip.Key)? {
        let allowed = {
            !NotchViewCoordinator.shared.screenLocked &&
                HermesActivityBridge.shared.preferences.showPreviews &&
                ChatCoordinator.shared.botOrder.allowsAlert(bot, request: false) &&
                ChatCoordinator.shared.gatewayID == gateway
        }
        // Opening a web URL requires explicit consent in the conversation.
        guard allowed(), HermesMediaParts.webURL(path) == nil else { return nil }
        switch owner {
        case let .maus(account, thread):
            let store = MausBotStore.shared
            let current = {
                allowed() && store.mediaIdentity == account &&
                    store.bots.contains { $0.id == bot && $0.main == thread }
            }
            guard current(), MausEndpoint.mediaRoute(path) != nil else { return nil }
            let source = ChatMediaSource(id: .maus(account: account, thread: thread, message: id.message, path: path),
                                         path: path, webConsentPath: nil, isCurrent: current, data: {
                guard current() else { throw MausError.invalidRoute }
                return try await store.attachment(path, thread: thread)
            })
            return (source, .maus(source.id))
        case let .hermes(session, profile):
            guard let contact = HermesChatStore.shared.bot(for: bot, on: gateway),
                  let itemID = Int(id.message) else { return nil }
            let model = HermesChatStore.shared.model
            let thread = model.thread(for: contact)
            let current = { allowed() && model.owns(thread) && thread.storedSessionID == session }
            guard current() else { return nil }
            let file = HermesMediaFile(gateway: gateway, botID: bot, profile: profile, sessionID: session, path: path)
            let source = ChatMediaSource(id: .hermes(file), path: path, webConsentPath: nil, isCurrent: current, data: {
                guard current() else { throw GatewayError.disconnected }
                return try await model.media.file(at: path, profile: profile, sessionID: session)
            })
            let row = thread.state.items.last { $0.id == itemID }?.rowID
            return (source, .hermes(file: file, messageID: itemID, rowID: row))
        }
    }
}

extension ChannelNotification {
    var replyElements: Set<ReplyElement> {
        guard case let .hermes(_, bot) = open, chatReplyPreview != nil else { return [] }
        var elements: Set<ReplyElement> = [.avatar(bot), .name(bot)]
        for part in replyParts {
            elements.insert(.part(bot: bot, message: part.id.message, index: part.id.index))
        }
        return elements
    }

    var isSingleReplyImage: Bool {
        guard replyParts.count == 1, case .image = replyParts.first?.kind else { return false }
        return true
    }
}

struct ChatReplyPreview: View {
    let notification: ChannelNotification
    let gateway: String
    let bot: String
    private let appearance = HermesAppearance.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notification.replyGroups, id: \.first?.id) { group in
                if group.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(group.prefix(4)) { part in
                            let element = ReplyElement.part(bot: bot, message: part.id.message, index: part.id.index)
                            if case .image(let path) = part.kind,
                               let (source, _) = part.media(path: path, gateway: gateway, bot: bot) {
                                ReplyThumbnail(source: source, element: element, tile: true)
                                    .id(part.id)
                                    .overlay {
                                        if group.count > 4 && part.id == group[3].id {
                                            Text("+\(group.count - 4)").bold().foregroundStyle(.white)
                                                .padding(5).background(.black.opacity(0.65), in: Capsule())
                                        }
                                    }
                            } else {
                                Image(systemName: "photo").frame(width: 72, height: 72)
                            }
                        }
                    }
                } else if let part = group.first { preview(part) }
            }
        }
    }

    @ViewBuilder private func preview(_ part: ChannelNotification.ReplyPart) -> some View {
        let element = ReplyElement.part(bot: bot, message: part.id.message, index: part.id.index)
        switch part.kind {
        case .text(let text):
            Text(verbatim: text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "))
                .font(.system(size: 15, weight: .medium))
                .lineSpacing(2).lineLimit(notification.replyParts.count > 1 ? 2 : 3)
                .fixedSize(horizontal: false, vertical: true)
                .replyBubble()
                .replyOrigin(element)
        case .image(let path):
            if let (source, _) = part.media(path: path, gateway: gateway, bot: bot) {
                ReplyThumbnail(source: source, element: element).id(source.id)
            } else {
                Label("Image", systemImage: "photo").replyBubble()
            }
        case .voice(let path):
            if let (source, key) = part.media(path: path, gateway: gateway, bot: bot) {
                ChatMediaVoice(key: key, source: source, transcript: nil)
                    .environment(\.hermesBubbleFill, appearance.agentFill)
                    .environment(\.colorScheme, appearance.agentNeedsDarkText ? .light : .dark)
                    .environment(\.voicePreviewElement, element)
            } else {
                Label("Voice message", systemImage: "waveform").replyBubble()
            }
        case .file(let name):
            Label(name, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                .replyBubble().replyOrigin(element)
        }
    }
}

private struct ReplyThumbnail: View {
    let source: ChatMediaSource
    let element: ReplyElement
    var tile = false
    @Environment(\.replyMotion) private var motion
    @State private var loaded: ChatMediaImage.Loaded?
    @State private var failed = false

    var body: some View {
        Group {
            if let loaded {
                let image = loaded.thumbnail
                let scale = min(1, 218 / CGFloat(image.width), 104 / CGFloat(image.height))
                Image(decorative: image, scale: 1).resizable()
                    .aspectRatio(contentMode: loaded.transparent || !tile ? .fit : .fill)
                    .frame(width: tile ? 72 : CGFloat(image.width) * scale,
                           height: tile ? 72 : CGFloat(image.height) * scale)
                    .clipShape(RoundedRectangle(cornerRadius: loaded.transparent ? 0 : 12))
                    .accessibilityLabel("Image")
                    .replyOrigin(element)
            } else if failed {
                Label("Image unavailable", systemImage: "photo").replyBubble()
            } else {
                ProgressView().controlSize(.small).frame(width: 104, height: 80)
            }
        }
        .frame(width: tile ? 72 : nil, height: tile ? 72 : nil)
        .clipped()
        .task(id: source.id) {
            guard loaded == nil else { return }
            do {
                let result = try await ChatMediaImage.Loaded.read(source, maxPixels: tile ? 600 : 1200)
                motion?.thumbnails[source.id] = result
                loaded = result
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear {
            if motion?.flight == nil { motion?.thumbnails[source.id] = nil }
        }
    }
}

extension View {
    func replyBubble() -> some View {
        let appearance = HermesAppearance.shared
        return foregroundStyle(appearance.agentNeedsDarkText ? Color.black : .white)
            .environment(\.colorScheme, appearance.agentNeedsDarkText ? .light : .dark)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(appearance.agentFill, in: UnevenRoundedRectangle(
                topLeadingRadius: 5, bottomLeadingRadius: 15, bottomTrailingRadius: 15, topTrailingRadius: 15))
    }
}
