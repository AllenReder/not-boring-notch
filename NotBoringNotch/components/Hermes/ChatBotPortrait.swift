import AppKit
import SwiftUI

/// One destination-aware avatar resolver for closed-notch portraits and banners.
/// A stale gateway always gets a visible generic mark, never the wrong person's avatar.
struct ChatBotPortrait: View {
    let destination: ChannelOpenTarget
    let size: CGFloat
    var body: some View {
        if case let .hermes(gatewayID, botID) = destination {
            if ChatCoordinator.shared.provider == .mausBot,
               MausBotStore.shared.gatewayID == gatewayID,
               let bot = MausBotStore.shared.bots.first(where: { $0.id == botID }) {
                MausBotAvatar(bot: bot, size: size)
            } else if ChatCoordinator.shared.provider == .hermes,
                      let bot = HermesChatStore.shared.bot(for: botID, on: gatewayID) {
                HermesAvatar(bot: bot, size: size)
            } else {
                fallback
            }
        } else {
            fallback
        }
    }
    private var fallback: some View {
        Image(systemName: "bubble.left.and.text.bubble.right.fill")
            .resizable().scaledToFit().foregroundStyle(.mint)
            .frame(width: size, height: size)
    }
}

/// MausBot's profile image shares the same thumbnail cache as Hermes. The
/// backend coalesces network fetches; scrolling or breathing can't refetch it.
struct MausBotAvatar: View {
    let bot: MausBot
    let size: CGFloat
    @State private var image: NSImage?
    private struct PictureKey: Equatable {
        let account: UUID
        let url: String?
    }
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high).scaledToFill() }
            else {
                ZStack {
                    Circle().fill(.cyan.opacity(0.25))
                    Text(String(bot.name.prefix(1))).font(.system(size: size * 0.48, weight: .semibold))
                }
            }
        }.frame(width: size, height: size).clipShape(Circle())
            .accessibilityHidden(true)
            .task(id: PictureKey(account: MausBotStore.shared.mediaIdentity, url: bot.avatarUrl)) {
                image = nil
                guard let path = bot.avatarUrl,
                      let data = await MausBotStore.shared.avatarData(path),
                      !Task.isCancelled else { return }
                image = AvatarImages.photo(data)
            }
    }
}
