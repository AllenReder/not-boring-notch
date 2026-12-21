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
    @State private var photo: (key: PictureKey, image: NSImage)?
    private struct PictureKey: Equatable {
        let account: UUID
        let url: String?
    }
    var body: some View {
        let key = PictureKey(account: MausBotStore.shared.mediaIdentity, url: bot.portraitPath)
        Group {
            if let photo, photo.key == key {
                let rect = bot.portraitFrame(image: photo.image.size, side: size)
                Image(nsImage: photo.image).resizable().interpolation(.high)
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
        .task(id: key) {
            photo = nil
            guard let path = key.url, let data = await MausBotStore.shared.avatarData(path),
                  !Task.isCancelled, let image = AvatarImages.photo(data) else { return }
            photo = (key, image)
        }
    }
}
