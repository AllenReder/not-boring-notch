import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Actions use the exact bytes already retrieved for this bubble, including
/// animation and metadata that the chat thumbnail doesn't contain.
struct HermesImageAsset: Sendable {
    let data: Data
    let filename: String
    private let type: UTType

    init?(data: Data, path: String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let preferred = type.preferredFilenameExtension else { return nil }
        self.data = data
        self.type = type

        // The gateway path is a label only. A decoded web filename can itself
        // contain separators. Keep the extension only when it matches the bytes.
        let leaf = HermesMediaParts.webURL(path)?.lastPathComponent ?? (path as NSString).lastPathComponent
        let ext = (leaf as NSString).pathExtension
        let suffix = type.tags[.filenameExtension]?.contains(ext.lowercased()) == true ? ext : preferred
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let clean = (leaf as NSString).deletingPathExtension.components(separatedBy: invalid).joined(separator: "_")
        var stem = ""
        for character in clean {
            guard stem.utf8.count + character.utf8.count <= 200 else { break }
            stem.append(character)
        }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        filename = (stem.isEmpty ? "Image" : stem) + "." + suffix
    }

    @MainActor
    func copy(to board: NSPasteboard = .general) -> Bool {
        board.clearContents()
        guard board.setData(data, forType: .init(type.identifier)) else { return false }
        // AppKit automatically supplies TIFF for common image types. Offer it
        // explicitly when a receiver can't consume the original format.
        if board.availableType(from: [.png, .tiff]) == nil,
           let tiff = NSImage(data: data)?.tiffRepresentation {
            board.setData(tiff, forType: .tiff)
        }
        return true
    }

    nonisolated func download(to directory: URL = .downloadsDirectory) async throws -> URL {
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var number = 1
        while true {
            try Task.checkCancellation()
            let name = number == 1 ? filename : "\(stem) \(number).\(ext)"
            let destination = directory.appending(component: name)
            do {
                // Exclusive creation also handles two simultaneous downloads.
                try data.write(to: destination, options: .withoutOverwriting)
                return destination
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }
}
