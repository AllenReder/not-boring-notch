import SwiftUI

struct ChatAlbumPhoto {
    let source: ChatMediaSource
    let landing: ReplyElement?
    var date: Date?
    var reply: (() -> Void)?
    var react: ((String) -> Void)?
}

/// The gallery only knows about authorized, already-loaded assets. In
/// particular, arrow keys must never fetch an unapproved external URL.
@MainActor final class ChatAlbumPage {
    var assets: [ChatMediaSource.ID: HermesImageAsset] = [:]
}

struct ChatMediaAlbum: View {
    let photos: [ChatAlbumPhoto]
    @State private var page = 0
    @State private var gallery = ChatAlbumPage()

    var body: some View {
        let start = min(page * 9, max(0, photos.count - 1) / 9 * 9)
        let tiles = Array(photos.dropFirst(start).prefix(9))
        let remaining = photos.count - start - tiles.count
        AlbumGrid {
            ForEach(tiles.indices, id: \.self) { index in
                let tile = tiles[index]
                ChatMediaImage(source: tile.source, tile: true, gallery: gallery, siblings: tiles.map { $0.source.id },
                               reply: tile.reply, react: tile.react)
                    .id(tile.source.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .replyLanding(tile.landing)
                    .overlay(alignment: .bottomTrailing) {
                        if index == tiles.count - 1, remaining > 0 {
                            Button("+\(remaining)") { page = start / 9 + 1 }
                                .accessibilityLabel("More photos")
                                .albumControl()
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if index == 0, start > 0 {
                            Button { page = start / 9 - 1 } label: { Image(systemName: "chevron.left") }
                                .accessibilityLabel("Previous photos")
                                .albumControl()
                        }
                    }
                    .help(tile.date?.formatted() ?? tile.source.path)
            }
        }
        .frame(maxWidth: 400)
        .preference(key: ChatImageTransparency.self, value: true)
    }
}

private extension View {
    func albumControl() -> some View {
        buttonStyle(.plain).font(.headline).foregroundStyle(.white)
            .padding(8).background(.black.opacity(0.7), in: Capsule()).padding(6)
    }
}

private struct AlbumGrid: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(400, proposal.width ?? 400)
        let frames = ChatAlbumLayout.frames(count: subviews.count, width: width)
        return CGSize(width: width, height: frames.last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = ChatAlbumLayout.frames(count: subviews.count, width: bounds.width)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}
