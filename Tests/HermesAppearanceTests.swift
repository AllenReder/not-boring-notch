// SOURCES: NotBoringNotch/components/Hermes/HermesAppearance.swift NotBoringNotch/components/Hermes/HermesChatLayout.swift
import CoreGraphics
import Foundation

@main
struct HermesAppearanceTests {
    @MainActor
    static func main() {
        let suite = "HermesAppearanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("keep", forKey: "hermes.other")
        let style = HermesAppearance(defaults: defaults)
        precondition(style.isDefault && style.preferredSize == CGSize(width: 760, height: 680))
        precondition(!style.messagesOnly)
        style.messagesOnly = true
        precondition(!style.isDefault && HermesAppearance(defaults: defaults).messagesOnly)
        precondition(!HermesAppearance(defaults: nil).messagesOnly)
        style.reset()
        precondition(style.isDefault && !HermesAppearance(defaults: defaults).messagesOnly)
        precondition(!style.hideBotBar)
        style.hideBotBar = true
        precondition(!style.isDefault && HermesAppearance(defaults: defaults).hideBotBar)
        precondition(!HermesAppearance(defaults: nil).hideBotBar)
        style.reset()
        precondition(style.isDefault && !HermesAppearance(defaults: defaults).hideBotBar)
        precondition(style.color == .blue && style.avatarSize == 30 && style.textSize == 14)
        precondition(style.agentColor == 0x273746 && !style.agentNeedsDarkText)
        for (rgb, dark) in [(0, false), (0xFFFFFF, true), (0x757575, false), (0x767676, true),
                            (0x0000FF, false), (0xFF0000, true), (0x00FF00, true)] {
            style.agentColor = rgb
            precondition(!style.isDefault && style.agentNeedsDarkText == dark)
            precondition(HermesAppearance(defaults: defaults).agentColor == rgb)
        }
        style.agentColor = HermesAppearance.standardAgentColor
        precondition(style.isDefault)
        precondition(style.indicator == .orb)
        for indicator in HermesAppearance.Indicator.allCases {
            style.indicator = indicator
            precondition(style.isDefault == (indicator == .orb))
            precondition(HermesAppearance(defaults: defaults).indicator == indicator)
        }
        style.width = 940
        style.height = 540
        style.avatarSize = 38
        style.textSize = 18
        style.color = .teal
        style.agentColor = 0x053A8F
        let restored = HermesAppearance(defaults: defaults)
        precondition(!restored.isDefault && restored.preferredSize == CGSize(width: 940, height: 540))
        precondition(restored.avatarSize == 38 && restored.textSize == 18 && restored.color == .teal)
        precondition(restored.agentRGB == (5.0 / 255, 58.0 / 255, 143.0 / 255))
        let demo = HermesAppearance(defaults: nil)
        precondition(demo.isDefault)
        demo.color = .rose
        demo.agentColor = 0xFFFFFF
        precondition(HermesAppearance(defaults: defaults).color == .teal)
        precondition(HermesAppearance(defaults: defaults).agentColor == 0x053A8F)
        for value in [-1, 0x1000000, "unknown", 12.5] as [Any] {
            defaults.set(value, forKey: "hermes.appearance.agentColor")
            precondition(HermesAppearance(defaults: defaults).agentColor == HermesAppearance.standardAgentColor)
        }
        defaults.set(-100, forKey: "hermes.appearance.width")
        defaults.set(999, forKey: "hermes.appearance.text")
        defaults.set("unknown", forKey: "hermes.appearance.color")
        defaults.set("unknown", forKey: "hermes.appearance.indicator")
        let invalid = HermesAppearance(defaults: defaults)
        precondition(invalid.width == 640 && invalid.textSize == 20 && invalid.color == .blue)
        precondition(invalid.indicator == .orb)
        restored.reset()
        precondition(HermesAppearance(defaults: defaults).isDefault)
        precondition(defaults.string(forKey: "hermes.other") == "keep")
        print("Hermes appearance persistence, isolation and reset tests passed")
    }
}
