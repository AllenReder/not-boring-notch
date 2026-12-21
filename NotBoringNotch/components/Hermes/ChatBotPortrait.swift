import AppKit
import SwiftUI

/// One destination-aware avatar resolver for closed-notch portraits and banners.
/// A stale gateway always gets a visible generic mark, never the wrong person's avatar.
struct ChatBotPortrait: View {
    let destination: ChannelOpenTarget
    let size: CGFloat
    private var mausBot: MausBot? {
        guard case let .hermes(gatewayID, botID) = destination,
              ChatCoordinator.shared.provider == .mausBot,
              MausBotStore.shared.gatewayID == gatewayID else { return nil }
        return MausBotStore.shared.bots.first { $0.id == botID }
    }
    var borderRadius: CGFloat { size * (mausBot?.portraitBorderRadius ?? 0.5) }

    var body: some View {
        if case let .hermes(gatewayID, botID) = destination {
            if let bot = mausBot {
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

/// Share decoded photos across the chat, banners and settings.
struct MausBotAvatar: View {
    let bot: MausBot
    let size: CGFloat
    @State private var photo: (key: PictureKey, image: CGImage)?
    private struct PictureKey: Equatable {
        let account: UUID
        let url: String?
    }
    var body: some View {
        let store = MausBotStore.shared
        let key = PictureKey(account: store.mediaIdentity, url: bot.portraitPath)
        let picture = photo?.key == key ? photo?.image : key.url.flatMap(store.cachedAvatar)
        Group {
            if let picture {
                let rect = bot.portraitFrame(image: CGSize(width: picture.width, height: picture.height), side: size)
                Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .frame(width: size, height: size, alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: size * bot.portraitRadius, style: .circular))
            } else if let mascot = MausAvatarArt.shared.image(for: bot) {
                Image(nsImage: mascot).resizable().scaledToFit()
            } else {
                Image(systemName: "bubble.left.fill").resizable().scaledToFit().foregroundStyle(.mint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: store.online ? key : nil) {
            if photo?.key != key { photo = nil }
            guard store.online, let path = key.url, let image = await store.avatar(path),
                  !Task.isCancelled, key.account == store.mediaIdentity else { return }
            photo = (key, image)
        }
    }
}
