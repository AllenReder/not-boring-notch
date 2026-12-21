import Foundation
import Observation

/// Local to this Mac. The offline demo can exercise every control without reading or
/// overwriting the user's preferences.
@MainActor @Observable
final class HermesAppearance {
    static let shared: HermesAppearance = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NOTCH_HERMES_DEMO"] == "1" {
            return HermesAppearance(defaults: nil)
        }
        #endif
        return HermesAppearance(defaults: .standard)
    }()

    enum BubbleColor: String, CaseIterable { case blue, purple, teal, rose, graphite }
    enum Indicator: String, CaseIterable { case orb, matrix, globe, orbit, dots, system }

    static let textRange: ClosedRange<CGFloat> = 12...20
    static let avatarRange: ClosedRange<CGFloat> = 22...42
    static let standardText: CGFloat = 14
    static let standardAvatar: CGFloat = 30
    static let standardAgentColor = 0x273746

    private enum Key {
        static let width = "hermes.appearance.width"
        static let height = "hermes.appearance.height"
        static let messagesOnly = "hermes.appearance.messagesOnly"
        static let hideBotBar = "hermes.appearance.hideBotBar"
        static let text = "hermes.appearance.text"
        static let avatar = "hermes.appearance.avatar"
        static let color = "hermes.appearance.color"
        static let agentColor = "hermes.appearance.agentColor"
        static let indicator = "hermes.appearance.indicator"
    }

    private let defaults: UserDefaults?
    var width: CGFloat { didSet { defaults?.set(Double(width), forKey: Key.width) } }
    var height: CGFloat { didSet { defaults?.set(Double(height), forKey: Key.height) } }
    var messagesOnly: Bool { didSet { defaults?.set(messagesOnly, forKey: Key.messagesOnly) } }
    var hideBotBar: Bool { didSet { defaults?.set(hideBotBar, forKey: Key.hideBotBar) } }
    var textSize: CGFloat { didSet { defaults?.set(Double(textSize), forKey: Key.text) } }
    var avatarSize: CGFloat { didSet { defaults?.set(Double(avatarSize), forKey: Key.avatar) } }
    var color: BubbleColor { didSet { defaults?.set(color.rawValue, forKey: Key.color) } }
    /// Opaque sRGB, stored as 0xRRGGBB. Zero is a valid custom color.
    var agentColor: Int { didSet { defaults?.set(agentColor, forKey: Key.agentColor) } }
    var indicator: Indicator { didSet { defaults?.set(indicator.rawValue, forKey: Key.indicator) } }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        func read(_ key: String, in range: ClosedRange<CGFloat>, fallback: CGFloat) -> CGFloat {
            guard let number = defaults?.object(forKey: key) as? NSNumber,
                  number.doubleValue.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, CGFloat(number.doubleValue)))
        }
        width = read(Key.width, in: HermesChatLayout.widthRange, fallback: HermesChatLayout.defaultSize.width)
        height = read(Key.height, in: HermesChatLayout.heightRange, fallback: HermesChatLayout.defaultSize.height)
        messagesOnly = defaults?.bool(forKey: Key.messagesOnly) ?? false
        hideBotBar = defaults?.bool(forKey: Key.hideBotBar) ?? false
        textSize = read(Key.text, in: Self.textRange, fallback: Self.standardText)
        avatarSize = read(Key.avatar, in: Self.avatarRange, fallback: Self.standardAvatar)
        color = (defaults?.string(forKey: Key.color)).flatMap(BubbleColor.init(rawValue:)) ?? .blue
        if let rgb = defaults?.object(forKey: Key.agentColor) as? Int, (0...0xFFFFFF).contains(rgb) {
            agentColor = rgb
        } else {
            agentColor = Self.standardAgentColor
        }
        indicator = defaults?.string(forKey: Key.indicator).flatMap(Indicator.init(rawValue:)) ?? .orb
    }

    var preferredSize: CGSize { CGSize(width: width, height: height) }

    var agentRGB: (red: Double, green: Double, blue: Double) {
        (Double(agentColor >> 16) / 255, Double((agentColor >> 8) & 255) / 255, Double(agentColor & 255) / 255)
    }

    var agentLuminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let rgb = agentRGB
        return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
    }

    var agentNeedsDarkText: Bool {
        let luminance = agentLuminance + 0.05
        return luminance / 0.05 > 1.05 / luminance
    }

    var isDefault: Bool {
        width == HermesChatLayout.defaultSize.width && height == HermesChatLayout.defaultSize.height &&
            !messagesOnly && !hideBotBar && textSize == Self.standardText && avatarSize == Self.standardAvatar && color == .blue &&
            agentColor == Self.standardAgentColor && indicator == .orb
    }

    func reset() {
        width = HermesChatLayout.defaultSize.width
        height = HermesChatLayout.defaultSize.height
        messagesOnly = false
        hideBotBar = false
        textSize = Self.standardText
        avatarSize = Self.standardAvatar
        color = .blue
        agentColor = Self.standardAgentColor
        indicator = .orb
    }
}
