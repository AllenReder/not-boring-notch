import AppKit

extension MausBot {
    var portraitPath: String? {
        // Older companions supplied only the picture URL. An explicit mascot
        // choice keeps the saved photo on the server without displaying it.
        guard avatarCrop != "mascot", let path = avatarUrl,
              path == MausEndpoint.mediaRoute(path),
              ["png", "jpg", "gif", "webp"].contains((path as NSString).pathExtension) else { return nil }
        return path
    }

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

    func image(for bot: MausBot) -> NSImage? {
        let id = bot.mascotBody.flatMap { bodies[$0] == nil ? nil : $0 } ?? "cursor"
        guard let body = bodies[id] else { return nil }
        var color = Self.colors[bot.color ?? ""] ?? "#009957"
        if let hex = bot.mascotBodyColor, hex.utf8.count == 7,
           hex.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { color = hex }
        let override = ["white": "#ffffff", "black": "#000000"][bot.mascotFaceColor ?? ""]
        let ink = override ?? body.eyes.ink ?? "#151515"
        let mouthInk = override ?? body.eyes.mouthInk ?? ink
        let material = bot.mascotMaterial ?? (id == "cursor" ? "matte" : "flat")
        let expression = bot.mascotExpression ?? "happy"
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
        let sleepy = ["sleeping", "drowsy", "bored", "powering-down"].contains(expression)
        let surprised = ["alerting", "surprised", "notifying", "scared", "excited", "celebrate", "waking"].contains(expression)
        let height = sleepy ? e.h * 0.18 : surprised ? e.w * 1.3 : e.h
        let glance = expression == "thinking" ? e.w * 0.4 : 0
        for x in [e.x - e.dx, e.x + e.dx] {
            svg += "<rect x='\(x + glance - e.w / 2)' y='\(e.y - glance - height / 2)' width='\(e.w)' height='\(height)' rx='\(min(e.w, height)/2)' fill='\(ink)'/>"
        }
        if let y = e.mouth {
            let half = e.dx * (body.box == 100 ? 0.6 : 0.46)
            let bend = ["sad", "blocked", "worried"].contains(expression) ? -half : sleepy ? 0 : half * 0.8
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
