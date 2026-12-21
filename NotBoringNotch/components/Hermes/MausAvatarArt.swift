import AppKit

extension MausBot {
    var portraitPath: String? {
        // A saved URL may outlive the user's choice to switch back to a mascot.
        guard let avatarCrop, ["circle", "rounded", "square"].contains(avatarCrop), let path = avatarUrl,
              path == MausEndpoint.mediaRoute(path),
              ["png", "jpg", "gif", "webp"].contains((path as NSString).pathExtension) else { return nil }
        return path
    }

    var portraitBorderRadius: CGFloat { portraitPath == nil ? 0.28 : portraitRadius }

    var portraitRadius: CGFloat {
        switch avatarCrop {
        case "rounded": 0.22
        case "square": 0
        default: 0.5
        }
    }

    // Object-fit cover with the same focal point for positioning and zoom.
    func portraitFrame(image: CGSize, side: CGFloat) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = side / min(image.width, image.height) * min(3, max(1, avatarZoom ?? 1))
        let width = image.width * scale, height = image.height * scale
        return CGRect(x: (side - width) * min(1, max(0, avatarFocusX ?? 0.5)),
                      y: (side - height) * min(1, max(0, avatarFocusY ?? 0.5)), width: width, height: height)
    }
}

/// Only the bundled catalog supplies path data. Wire values select known styles
/// or a validated RGB color. No remote markup or external resources are loaded.
@MainActor
final class MausAvatarArt {
    static let shared = MausAvatarArt(catalog: Bundle.main.url(forResource: "MausBodies", withExtension: "json"))
    private struct Body: Decodable {
        struct Part: Decodable { let d, fill: String }
        struct Eyes: Decodable {
            let x, y, dx, w, h: Double
            let mouth: Double?
            let ink, mouthInk: String?
        }
        let box: Int
        let paint, bone: String?
        let parts: [Part]
        let eyes: Eyes
    }
    private let bodies: [String: Body]
    private let images = NSCache<NSString, NSImage>()
    private static let colors = [
        "green": "#009957", "blue": "#2a7df3", "red": "#e44048", "orange": "#f58423",
        "purple": "#7e4fd0", "cyan": "#00aed4", "pink": "#e2458a", "yellow": "#e5ad1c",
        "teal": "#00a593", "coral": "#f05b43", "silver": "#a7adb5", "chrome": "#b2bac5"
    ]

    init(catalog: URL?) {
        let data = catalog.flatMap { try? Data(contentsOf: $0) }
        bodies = data.flatMap { try? JSONDecoder().decode([String: Body].self, from: $0) } ?? [:]
        images.countLimit = 96
    }

    // 58pt × 2 Retina × 3 zoom needs 348 pixels on the short edge.
    @concurrent static func decodePhoto(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 768
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func pose(_ value: String?) -> String {
        switch value {
        case "sleeping", "powering-down": "sleeping"
        case "sleepy", "drowsy", "bored": "drowsy"
        case "alerting", "surprised", "notifying", "scared", "excited", "celebrate", "waking", "worried": "surprised"
        case "working", "focused", "writing", "loading": "working"
        case "skeptical", "suspicious": "suspicious"
        case "sad", "blocked": "sad"
        case "happy", "friendly", "laughing", "proud", "playful", "mischievous": "happy"
        case "thinking": "thinking"
        case "curious": "curious"
        case "listening": "listening"
        default: "idle"
        }
    }

    func image(for bot: MausBot) -> NSImage? {
        let id = bot.mascotBody.flatMap { bodies[$0] == nil ? nil : $0 } ?? "cursor"
        guard let body = bodies[id] else { return nil }
        var color = Self.colors[bot.color ?? ""] ?? "#009957"
        if body.paint == nil, let hex = bot.mascotBodyColor, hex.utf8.count == 7,
           hex.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { color = hex.lowercased() }
        let override = ["white": "#ffffff", "black": "#000000"][bot.mascotFaceColor ?? ""]
        let ink = override ?? body.eyes.ink ?? "#151515"
        let mouthInk = override ?? body.eyes.mouthInk ?? ink
        let material: String
        if body.paint != nil { material = "flat" }
        else if let style = bot.mascotMaterial, ["matte", "metallic", "fluffy"].contains(style) { material = style }
        else { material = id == "cursor" ? "matte" : "flat" }
        let expression = Self.pose(bot.mascotExpression)
        let key = [id, color, ink, mouthInk, material, expression].joined(separator: "|") as NSString
        if let image = images.object(forKey: key) { return image }

        let origin = body.box == 100 ? 0 : -14
        let box = "\(origin) \(origin) \(body.box) \(body.box)"
        var svg = "<svg xmlns='http://www.w3.org/2000/svg' width='160' height='160' viewBox='\(box)'>"
        let shading = Self.shading(material, color: color)
        svg += shading
        let fill = shading.isEmpty ? color : "url(#body)"
        for part in body.parts {
            let paint: String
            switch part.fill {
            case "body" where body.paint == "bone": paint = body.bone ?? "#f1ede6"
            case "body" where body.paint == "pale": paint = Self.mix(color, white: 0.86)
            case "body": paint = fill
            case "accent": paint = color
            default: paint = part.fill
            }
            svg += "<path fill='\(paint)' d='\(part.d)'/>"
        }
        let e = body.eyes
        let sleepy = expression == "sleeping" || expression == "drowsy"
        let surprised = expression == "surprised"
        let glance = expression == "thinking" ? e.w * 0.25 : 0
        for x in [e.x - e.dx, e.x + e.dx] {
            let height: Double = switch expression {
            case "sleeping": e.h * 0.18
            case "drowsy": e.h * 0.45
            case "surprised": e.w * 1.3
            case "suspicious": e.h * 0.58
            case "curious" where x < e.x: e.h * 0.65
            case "listening": e.h * 0.88
            default: e.h
            }
            if expression == "happy" {
                svg += "<path d='M\(x - e.w * 0.65) \(e.y) q\(e.w * 0.65) \(-e.w * 1.5) \(e.w * 1.3) 0' fill='none' stroke='\(ink)' stroke-width='\(e.w * 0.56)' stroke-linecap='round'/>"
                continue
            }
            svg += "<rect x='\(x + glance - e.w / 2)' y='\(e.y - glance - height / 2)' width='\(e.w)' height='\(height)' rx='\(min(e.w, height)/2)' fill='\(ink)'/>"
        }
        if let y = e.mouth {
            let half = e.dx * (body.box == 100 ? 0.6 : 0.46)
            let bend = expression == "sad" ? -half : (sleepy || expression == "working") ? 0 : half * 0.8
            if surprised {
                svg += "<circle cx='\(e.x)' cy='\(y)' r='\(half * 0.55)' fill='\(mouthInk)'/>"
            } else {
                svg += "<path d='M\(e.x - half) \(y) Q\(e.x) \(y + bend) \(e.x + half) \(y)' fill='none' stroke='\(mouthInk)' stroke-width='\(e.w * 0.45)' stroke-linecap='round'/>"
            }
        }
        svg += "</svg>"
        guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
        images.setObject(image, forKey: key)
        return image
    }

    private static func mix(_ hex: String, white amount: Double) -> String {
        let rgb = Int(hex.dropFirst(), radix: 16) ?? 0
        return "#" + [16, 8, 0].map { shift in
            let channel = Double((rgb >> shift) & 255)
            let value = channel * (1 - abs(amount)) + 255 * max(0, amount)
            return String(format: "%02x", Int(value.rounded()))
        }.joined()
    }

    // Static lighting approximates the companion's animated surface materials.
    private static func shading(_ material: String, color: String) -> String {
        let stops: [Double]
        switch material {
        case "metallic": stops = [0.45, 0.8, -0.35, 0.15, -0.45]
        case "matte": stops = [0.32, 0, -0.46]
        case "fluffy": stops = [0.52, 0.12, -0.22]
        default: return ""
        }
        let type = material == "metallic" ? "linearGradient" : "radialGradient"
        let position = material == "metallic" ? "x2='0' y2='1'" : "cx='32%' cy='23%' r='80%'"
        let colors = stops.enumerated().map { index, amount in
            "<stop offset='\(100 * index / (stops.count - 1))%' stop-color='\(mix(color, white: amount))'/>"
        }.joined()
        return "<defs><\(type) id='body' \(position)>\(colors)</\(type)></defs>"
    }
}
