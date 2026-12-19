// Character catalogue, ID mapping and palette adapted from Usual Bot (usual-labs/usual-bot
// e133e93, UsualUI/Avatar/AvatarStyle.swift and Theme/Theme.swift), Apache-2.0.
// Changes for Notch: resolve the resource name and profile tint together, including the main Bot.

import Foundation

struct HermesAvatarStyle {
    private static let characters = [
        "pip", "mallow", "rook", "tinker", "orbit", "moss", "quill", "nori", "pebble", "zippy",
        "tempo", "lumen", "bento", "fable", "tally", "echo", "patch", "sprocket", "puddle", "seal",
        "bramble", "dot", "kite", "tuck", "finch", "miso", "crumb", "wisp", "atlas", "doodle",
        "glint", "pogo", "sift", "knoll", "loop", "peris", "hush", "sprig", "toggle", "loom",
        "nova", "drift", "fizz", "puck", "stitch", "huddle", "nudge", "vellum", "riff", "mote",
    ]
    private static let palette: [UInt32] = [0x6E7BFF, 0x1FA971, 0xF2A30F, 0xF0565E, 0x8B5CF6, 0x0EA5E9]

    let resource: String
    let tint: UInt32

    init(id: String, isMain: Bool, tint: String?) {
        // Match Usual Bot across launches even when a contact's display name changes.
        let hash = id.utf8.reduce(UInt32(0x811C9DC5)) { ($0 ^ UInt32($1)) &* 0x01000193 }
        let character = Self.characters[Int(hash >> 8) % Self.characters.count]
        resource = isMain ? "hermes-mark" : "avatar-" + character
        self.tint = tint.flatMap(Self.rgb) ?? Self.palette[Int(hash) % Self.palette.count]
    }

    // The gateway sends both hex and CSS hsl()/hsla() profile colours. Avatar backgrounds
    // set their own opacity, so ignore the optional alpha.
    private static func rgb(_ value: String) -> UInt32? {
        let text = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.hasPrefix("#") ? text.dropFirst() : text[...]
        if digits.count == 6, digits.allSatisfy(\.isHexDigit) { return UInt32(digits, radix: 16) }
        guard text.hasSuffix(")"), text.hasPrefix("hsl(") || text.hasPrefix("hsla("),
              let start = text.firstIndex(of: "(") else { return nil }
        let parts = text[start...].dropFirst().dropLast().split { $0.isWhitespace || $0 == "," || $0 == "/" }
        guard (3...4).contains(parts.count),
              let degrees = Double(parts[0]), degrees.isFinite,
              parts[1].hasSuffix("%"), let saturation = Double(parts[1].dropLast()),
              parts[2].hasSuffix("%"), let lightness = Double(parts[2].dropLast()),
              (0...100).contains(saturation), (0...100).contains(lightness) else { return nil }
        let hue = degrees.truncatingRemainder(dividingBy: 360) / 30 + 12
        let light = lightness / 100
        let amplitude = saturation / 100 * min(light, 1 - light)
        func channel(_ offset: Double) -> UInt32 {
            let k = (hue + offset).truncatingRemainder(dividingBy: 12)
            let intensity = light - amplitude * max(-1, min(k - 3, 9 - k, 1))
            return UInt32((intensity * 255).rounded())
        }
        return channel(0) << 16 | channel(8) << 8 | channel(4)
    }
}
