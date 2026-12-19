import AppKit
import HermesKit
import ImageIO
import SwiftUI

/// The same identity in the recipient strip and beside each reply. HermesKit keeps profile
/// pictures up to date and restores them from the gateway's offline cache.
struct HermesAvatar: View {
    let bot: HermesKit.Contact
    let size: CGFloat

    static func tint(for bot: HermesKit.Contact) -> Color {
        let value = HermesAvatarStyle(id: bot.id, isMain: bot.isMainBot, tint: bot.tint).tint
        return Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    var body: some View {
        let photo = HermesChatStore.shared.model.pictures.data(for: bot.id)
        Circle()
            .fill(bot.isMainBot ? Color.white : Self.tint(for: bot).mix(with: .white, by: 0.68))
            .frame(width: size, height: size)
            .overlay {
                if let photo, let image = AvatarImages.photo(photo) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                } else if let image = AvatarImages.character(for: bot) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .scaleEffect(bot.isMainBot ? 1.04 : 1.15)
                        .offset(x: bot.isMainBot ? 0.03 * size : 0, y: bot.isMainBot ? 0.063 * size : 0)
                } else {
                    Image(systemName: "face.smiling")
                        .font(.system(size: size * 0.62, weight: .medium))
                        .foregroundStyle(.black.opacity(0.8))
                }
            }
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

/// Each visible message can show the same picture. Cache by contents so replacing a photo or
/// switching to a different gateway with the same profile name never reuses a stale portrait.
@MainActor
private enum AvatarImages {
    private static let photos: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func photo(_ data: Data) -> NSImage? {
        let key = data as NSData
        if let cached = photos.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: thumbnail, size: .zero)
        photos.setObject(image, forKey: key, cost: data.count + thumbnail.height * thumbnail.bytesPerRow)
        return image
    }

    private static var artwork: [String: NSImage] = [:]
    private static let directory: URL? = {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["NOTCH_HERMES_AVATARS"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return Bundle.main.resourceURL?.appendingPathComponent("HermesAvatars", isDirectory: true)
    }()

    static func character(for bot: HermesKit.Contact) -> NSImage? {
        let key = HermesAvatarStyle(id: bot.id, isMain: bot.isMainBot, tint: nil).resource
        if let cached = artwork[key] { return cached }
        guard let url = directory?.appendingPathComponent(key + ".png"),
              let image = NSImage(contentsOf: url) else { return nil }
        artwork[key] = image
        return image
    }
}
