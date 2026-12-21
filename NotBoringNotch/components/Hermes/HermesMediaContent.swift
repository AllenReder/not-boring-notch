import AppKit
import HermesKit
import ImageIO
import SwiftUI

/// Use HermesKit's attachment and speech metadata so restored conversations and live turns
/// present the same inline media. All paths (even absolute ones) belong to the Bot's gateway.
extension HermesMediaParts {
    @MainActor
    static func split(_ text: String, item: TranscriptItem, chat: ChatThread) -> (parts: [Self], transcripts: [String: String]) {
        let input = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        var transcripts: [String: String] = [:]
        var attachments: [AttachmentRef] = []
        var outgoing = false
        var index: Int?
        switch item.content {
        case .user: outgoing = true
        case .assistant: index = chat.state.items.lastIndex { $0.id == item.id }
        default: break
        }
        var body = reply(input, outgoing: outgoing) { source in
            let (caption, refs) = AttachmentRef.split(source)
            attachments = refs
            if let index { return SpokenAudio.delivered(caption, in: chat.state.items, replyAt: index) }
            return caption
        }
        if outgoing, case .text(let caption) = body.first,
           let ref = attachments.first(where: { VoiceNote.isVoiceNote($0.path) }) {
            let spoken = VoiceNote.split(caption)
            transcripts[ref.path] = spoken.transcript
            body = spoken.text.isEmpty ? [] : [.text(spoken.text)]
        }
        let parts = attachments.map { Self.attachment($0.path, image: $0.kind == .image) } + body
        if let index {
            let paths = parts.compactMap { part -> String? in
                if case .audio(let path) = part { return path }
                return nil
            }
            transcripts = SpokenAudio.transcripts(in: chat.state.items, replyAt: index, audioPaths: paths)
        }
        return (parts, transcripts)
    }

    @MainActor
    static func cleanText(_ text: String, item: TranscriptItem, chat: ChatThread) -> String {
        let (parts, transcripts) = split(text, item: item, chat: chat)
        return parts.compactMap { part -> String? in
            switch part {
            case .text(let words): return words
            case .audio(let path): return transcripts[path]
            default: return nil
            }
        }.joined(separator: "\n")
    }
}

/// A file belongs to the stored Bot Chat. Reconnecting to it can change the
/// live RPC session without changing the file or interrupting its playback.
struct HermesMediaFile: Hashable {
    let gateway: String
    let botID: String
    let profile: String
    let sessionID: String
    let path: String

    @MainActor var isCurrent: Bool {
        let store = HermesChatStore.shared
        return store.gatewayID == gateway && store.thread?.contactID == botID
            && store.thread?.storedSessionID == sessionID
    }
}

/// A media renderer knows only the owning source, its lifetime and how to read
/// bytes. Authentication, gateway paths and attachment ownership stay in adapters.
struct ChatMediaSource {
    enum ID: Hashable {
        case hermes(HermesMediaFile)
        case maus(account: UUID, thread: String, message: String, path: String)
    }
    let id: ID
    let path: String
    let webConsentPath: String?
    let isCurrent: @MainActor () -> Bool
    let data: @MainActor () async throws -> Data
}

extension HermesMediaFile {
    @MainActor func source(sent: Data? = nil) -> ChatMediaSource {
        ChatMediaSource(id: .hermes(self), path: path,
                        webConsentPath: HermesMediaParts.webURL(path) == nil ? nil : path,
                        isCurrent: { self.isCurrent },
                        data: {
            guard self.isCurrent else { throw GatewayError.disconnected }
            if let sent { return sent }
            let media = HermesChatStore.shared.model.media
            if let url = HermesMediaParts.webURL(path) {
                guard !media.isDemo else { throw GatewayError.disconnected }
                let temporary = try await HermesMediaLoader.webFile(url)
                defer { try? FileManager.default.removeItem(at: temporary) }
                return try Data(contentsOf: temporary, options: .mappedIfSafe)
            }
            return try await media.file(at: path, profile: profile, sessionID: sessionID)
        })
    }
}

struct HermesMediaContent<Words: View>: View {
    let parts: [HermesMediaParts]
    let transcripts: [String: String]
    let item: TranscriptItem
    let chat: ChatThread
    var partOffset = 0
    @ViewBuilder let words: (String) -> Words

    var body: some View {
        if case .text(let plain) = parts.first, parts.count == 1 {
            words(plain)
        } else {
            let store = HermesChatStore.shared
            let profile = store.model.contacts.first { $0.id == chat.contactID }?.details?.profile ?? chat.contactID
            if parts.count > 1, parts.allSatisfy(\.isImage),
               let gateway = store.gatewayID, let session = chat.storedSessionID {
                ChatMediaAlbum(photos: parts.enumerated().compactMap { index, part in
                    guard case .image(let path) = part else { return nil }
                    let file = HermesMediaFile(gateway: gateway, botID: chat.contactID, profile: profile,
                                               sessionID: session, path: path)
                    return ChatAlbumPhoto(source: file.source(sent: chat.sentImages[path]),
                                          landing: .part(bot: chat.contactID, message: String(item.id), index: partOffset + index))
                })
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        switch part {
                        case .text(let plain):
                            if !plain.isEmpty { words(plain) }
                        case .image(let path), .audio(let path):
                            if let gateway = store.gatewayID, let sessionID = chat.storedSessionID {
                                let file = HermesMediaFile(gateway: gateway, botID: chat.contactID, profile: profile,
                                                           sessionID: sessionID, path: path)
                                if case .image = part {
                                    ChatMediaImage(source: file.source(sent: chat.sentImages[path]))
                                        .id(file)
                                } else {
                                    let key = HermesVoiceClip.Key.hermes(file: file, messageID: item.id, rowID: item.rowID)
                                    ChatMediaVoice(key: key, source: file.source(), transcript: transcripts[path])
                                        .id(key)
                                }
                            } else {
                                // The offline transcript has no confirmed media owner until the first attach.
                                Label((path as NSString).lastPathComponent, systemImage: "icloud.slash")
                                    .font(.callout).lineLimit(1).truncationMode(.middle)
                            }
                        case .file(let path):
                            Label((path as NSString).lastPathComponent, systemImage: "doc")
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                                .contextMenu {
                                    Button("Copy file path") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(path, forType: .string)
                                    }
                                }
                        }
                    }
                }
            }
        }
    }
}

/// Only gateway media loads on appearance. A web URL in a message must never
/// announce that the user scrolled past it to an external host.
struct HermesMediaConsent<Content: View>: View {
    let path: String
    var available = false
    @ViewBuilder let content: () -> Content
    @State private var requested = false

    var body: some View {
        if !requested, !available, let host = HermesMediaParts.webURL(path)?.host {
            Button { requested = true } label: {
                Label("Load media from \(host)", systemImage: "arrow.down.circle")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .font(.callout)
            .disabled(HermesChatStore.shared.demo)
            .help(path)
        } else {
            content()
        }
    }
}

enum HermesMediaLoader {
    /// Web images should never carry the browser's cookies or the gateway's authorization.
    /// Demo conversations are entirely offline, even when they mention a real URL.
    static func webFile(_ url: URL) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 16 * 1024 * 1024 else {
            try? FileManager.default.removeItem(at: file)
            throw GatewayError.invalidResponse
        }
        return file
    }

    @concurrent static func thumbnail(_ data: Data, maxPixels: Int = 1200) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }
}

/// Only the decoded image can tell whether the bubble should show through.
/// A PNG may carry an alpha channel with every pixel fully opaque.
enum ChatImageTransparency: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }

    // Inspect the bounded thumbnail once off the main actor. Drawing to an
    // RGBA buffer handles indexed images and arbitrary channel order.
    @concurrent static func containsTransparency(_ image: CGImage) async -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for offset in stride(from: 3, to: context.bytesPerRow * height, by: 4) {
            if bytes[offset] < 255 { return true }
        }
        return false
    }
}

/// Bound concurrent thumbnail buffers, including the temporary RGBA pass.
/// The original data is still used for downloads and the full-size viewer.
private actor ThumbnailQueue {
    static let shared = ThumbnailQueue()
    private var slots = 3
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func decode(_ data: Data, path: String, maxPixels: Int) async throws -> ChatMediaImage.Loaded {
        if slots == 0 {
            await withCheckedContinuation { waiting.append($0) }
        } else { slots -= 1 }
        defer {
            if waiting.isEmpty { slots += 1 }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard let decoded = await HermesMediaLoader.thumbnail(data, maxPixels: maxPixels),
              let original = HermesImageAsset(data: data, path: path) else { throw GatewayError.invalidResponse }
        let transparent = await ChatImageTransparency.containsTransparency(decoded)
        return .init(thumbnail: decoded, transparent: transparent, original: original)
    }
}

struct ChatMediaImage: View {
    let source: ChatMediaSource
    var tile = false
    var gallery: ChatAlbumPage?
    var siblings: [ChatMediaSource.ID] = []
    var reply: (() -> Void)?
    var react: ((String) -> Void)?

    struct Loaded {
        let thumbnail: CGImage
        let transparent: Bool
        let original: HermesImageAsset

        @MainActor static func read(_ source: ChatMediaSource, maxPixels: Int = 1200) async throws -> Self {
            guard source.isCurrent() else { throw GatewayError.disconnected }
            let data = try await source.data()
            try Task.checkCancellation()
            let result = try await ThumbnailQueue.shared.decode(data, path: source.path, maxPixels: maxPixels)
            try Task.checkCancellation()
            guard source.isCurrent() else { throw GatewayError.disconnected }
            return result
        }
    }
    @Environment(\.replyMotion) private var motion

    @Environment(HermesImagePreview.self) private var preview
    @Environment(\.displayScale) private var displayScale
    @State private var commands = HermesImageCommands()
    @State private var hovering = false
    @State private var image: Loaded?
    @State private var expanded = false
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        HermesMediaConsent(path: source.webConsentPath ?? "", available: image != nil) {
            content.task(id: source.isCurrent() ? attempt : nil) { await load() }
        }
        .onDisappear {
            gallery?.assets[source.id] = nil
        }
    }

    private var content: some View {
        Group {
            if let image {
                photo(image)
            } else if failed {
                Button { attempt += 1 } label: {
                    Label("Image unavailable", systemImage: "arrow.clockwise")
                }
                .font(.callout)
                .buttonStyle(.plain)
                .help("Retry")
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.primary.opacity(0.07))
                    .frame(width: tile ? nil : 240, height: tile ? nil : 130)
                    .overlay { ProgressView().controlSize(.small) }
            }
        }
    }

    private func load() async {
        guard source.isCurrent() else { return }
        if let image {
            gallery?.assets[source.id] = image.original
            return
        }
        failed = false
        do {
            if let warmed = motion?.thumbnails[source.id] {
                image = warmed
            } else {
                image = try await Loaded.read(source, maxPixels: tile ? min(900, Int(300 * displayScale)) : 1200)
            }
            gallery?.assets[source.id] = image?.original
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func photo(_ loaded: Loaded) -> some View {
        let image = loaded.thumbnail
        let asset = loaded.original
        let size = CGSize(width: image.width, height: image.height)
        let collapsedScale = min(272 / size.width, 180 / size.height, 1)
        let expandedScale = min(450 / size.width, 350 / size.height, 1)
        let scale = expanded ? expandedScale : collapsedScale
        let crop = tile && !loaded.transparent && (0.65...1.65).contains(size.width / size.height)
        let open = {
            let assets = siblings.compactMap { gallery?.assets[$0] }
            let index = siblings.prefix { $0 != source.id }.filter { gallery?.assets[$0] != nil }.count
            if !preview.show(asset, album: assets, index: index) { commands.report(.previewFailed) }
        }
        let visible = hovering || commands.receipt != nil || commands.saving
        let shape = RoundedRectangle(cornerRadius: loaded.transparent ? 0 : 12)
        return Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(size, contentMode: crop ? .fill : .fit)
            .frame(maxWidth: tile ? .infinity : size.width * scale, maxHeight: tile ? .infinity : size.height * scale)
            .clipShape(shape)
            .overlay { if !loaded.transparent { shape.strokeBorder(.primary.opacity(0.12)) } }
            .preference(key: ChatImageTransparency.self, value: loaded.transparent)
            .contentShape(shape)
            .onTapGesture(perform: open)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: asset.filename))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .accessibilityAction(named: Text("Copy image")) { commands.copy(asset) }
            .accessibilityAction(named: Text("Download image")) { commands.download(asset) }
            .help("Preview image")
            .contextMenu {
                HermesImageMenu(asset: asset, commands: commands, preview: preview)
                if !tile {
                    Button(expanded ? "Reduce image size" : "Enlarge inline") { expanded.toggle() }
                }
                if let reply { Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply) }
                if let react {
                    ForEach(["👍", "👎", "❤️", "😂", "🎉", "👀"], id: \.self) { emoji in
                        Button(emoji) { react(emoji) }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                HermesImageActions(asset: asset, commands: commands)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 3)
                    .background(.black.opacity(0.68), in: Capsule())
                    .padding(6)
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
                    .animation(.easeOut(duration: 0.12), value: visible)
            }
            .onHover { hovering = $0 }
    }
}
