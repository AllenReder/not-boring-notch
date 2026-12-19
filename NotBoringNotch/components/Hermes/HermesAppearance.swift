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

    private enum Key {
        static let width = "hermes.appearance.width"
        static let height = "hermes.appearance.height"
        static let text = "hermes.appearance.text"
        static let avatar = "hermes.appearance.avatar"
        static let color = "hermes.appearance.color"
        static let indicator = "hermes.appearance.indicator"
    }

    private let defaults: UserDefaults?
    var width: CGFloat { didSet { defaults?.set(Double(width), forKey: Key.width) } }
    var height: CGFloat { didSet { defaults?.set(Double(height), forKey: Key.height) } }
    var textSize: CGFloat { didSet { defaults?.set(Double(textSize), forKey: Key.text) } }
    var avatarSize: CGFloat { didSet { defaults?.set(Double(avatarSize), forKey: Key.avatar) } }
    var color: BubbleColor { didSet { defaults?.set(color.rawValue, forKey: Key.color) } }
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
        textSize = read(Key.text, in: Self.textRange, fallback: Self.standardText)
        avatarSize = read(Key.avatar, in: Self.avatarRange, fallback: Self.standardAvatar)
        color = (defaults?.string(forKey: Key.color)).flatMap(BubbleColor.init(rawValue:)) ?? .blue
        indicator = defaults?.string(forKey: Key.indicator).flatMap(Indicator.init(rawValue:)) ?? .orb
    }

    var preferredSize: CGSize { CGSize(width: width, height: height) }

    var isDefault: Bool {
        width == HermesChatLayout.defaultSize.width && height == HermesChatLayout.defaultSize.height &&
            textSize == Self.standardText && avatarSize == Self.standardAvatar && color == .blue && indicator == .orb
    }

    func reset() {
        width = HermesChatLayout.defaultSize.width
        height = HermesChatLayout.defaultSize.height
        textSize = Self.standardText
        avatarSize = Self.standardAvatar
        color = .blue
        indicator = .orb
    }
}
