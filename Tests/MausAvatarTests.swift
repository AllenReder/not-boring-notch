// SOURCES: NotBoringNotch/components/Hermes/MausBotTransport.swift NotBoringNotch/components/Hermes/MausAvatarArt.swift
import AppKit

@main
struct MausAvatarTests {
    @MainActor static func main() async throws {
        let url = URL(fileURLWithPath: "NotBoringNotch/components/Hermes/MausAvatars/MausBodies.json")
        let art = MausAvatarArt(catalog: url)
        func bot(_ fields: [String: Any]) throws -> MausBot {
            var json: [String: Any] = ["id": "b", "threadId": "t", "name": "Test"]
            json.merge(fields) { _, new in new }
            return try JSONDecoder().decode(MausBot.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let path = "/api/attachments/a.png"
        let photo = try bot(["avatarUrl": path, "avatarCrop": "rounded", "avatarZoom": 2,
                             "avatarFocusX": 0.25, "avatarFocusY": 1])
        precondition(photo.portraitPath == path && photo.portraitRadius == 0.22)
        precondition(photo.portraitFrame(image: .init(width: 200, height: 100), side: 40)
                     == CGRect(x: -30, y: -40, width: 160, height: 80))
        let square = try bot(["avatarUrl": path, "avatarCrop": "square", "avatarZoom": 8, "avatarFocusX": -1])
        precondition(square.portraitRadius == 0 && square.portraitFrame(image: .init(width: 1, height: 1), side: 10)
                     == CGRect(x: 0, y: -10, width: 30, height: 30))
        let legacy = try bot(["avatarUrl": path])
        let unknown = try bot(["avatarUrl": path, "avatarCrop": "hexagon"])
        let circle = try bot(["avatarUrl": path, "avatarCrop": "circle"])
        precondition(legacy.portraitPath == nil && unknown.portraitPath == nil)
        precondition(circle.portraitPath == path && circle.portraitBorderRadius == 0.5)
        precondition(square.portraitBorderRadius == 0 && photo.portraitBorderRadius == 0.22)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 900,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let thumbnail = await MausAvatarArt.decodePhoto(bitmap.representation(using: .png, properties: [:])!)
        precondition(thumbnail?.width == 768 && thumbnail!.height >= 348)
        let external = try bot(["avatarCrop": "circle", "avatarUrl": "https://example.org" + path])
        let mascot = try bot(["avatarUrl": path, "avatarCrop": "mascot", "mascotBody": "obj-rocket", "color": "orange"])
        precondition(external.portraitPath == nil && mascot.portraitPath == nil)
        let merged = mascot.mergingTasks(from: photo)
        precondition(merged.mascotBody == "obj-rocket" && merged.color == "orange")
        let invalid = try bot(["mascotBody": "missing", "mascotBodyColor": "'/>", "color": "unknown"])
        precondition(art.image(for: invalid) === art.image(for: legacy))
        let festival = try bot(["mascotBody": "pumpkin"])
        let tinted = try bot(["mascotBody": "pumpkin", "mascotBodyColor": "#ffffff", "mascotMaterial": "metallic"])
        precondition(art.image(for: festival) === art.image(for: tinted))
        let sleepy = try bot(["mascotExpression": "sleepy", "mascotBodyColor": "#aAbBcC"])
        let drowsy = try bot(["mascotExpression": "drowsy", "mascotBodyColor": "#aabbcc"])
        precondition(art.image(for: sleepy) === art.image(for: drowsy))
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        precondition(catalog.count == 51)
        var images = Set<Data>()
        for id in catalog.keys {
            let profile = try bot(["mascotBody": id, "color": "green"])
            let image = art.image(for: profile)!
            precondition(art.image(for: profile) === image)
            let pixels = NSBitmapImageRep(data: image.tiffRepresentation!)!
            precondition(pixels.colorAt(x: 0, y: 0)!.alphaComponent < 0.1)
            images.insert(pixels.representation(using: .png, properties: [:])!)
        }
        precondition(images.count == catalog.count)
        let variants = try ["flat", "matte", "metallic", "fluffy"].map { material in
            let profile = try bot(["mascotBody": "obj-palette", "mascotBodyColor": "#e64512",
                                   "mascotFaceColor": "white", "mascotMaterial": material])
            return art.image(for: profile)!.tiffRepresentation!
        }
        precondition(Set(variants).count == 4)
        let expressions = try ["happy", "sleeping", "thinking", "surprised", "sad"].map { expression in
            let profile = try bot(["mascotBody": "obj-chat", "mascotExpression": expression])
            return art.image(for: profile)!.tiffRepresentation!
        }
        precondition(Set(expressions).count == expressions.count)
        print("MausBot photo crops, fallback, cache, 51 distinct mascots and materials passed")
    }
}
