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
        precondition(style.color == .blue && style.avatarSize == 30 && style.textSize == 14)
        style.width = 940
        style.height = 540
        style.avatarSize = 38
        style.textSize = 18
        style.color = .teal
        let restored = HermesAppearance(defaults: defaults)
        precondition(!restored.isDefault && restored.preferredSize == CGSize(width: 940, height: 540))
        precondition(restored.avatarSize == 38 && restored.textSize == 18 && restored.color == .teal)
        let demo = HermesAppearance(defaults: nil)
        precondition(demo.isDefault)
        demo.color = .rose
        precondition(HermesAppearance(defaults: defaults).color == .teal)
        defaults.set(-100, forKey: "hermes.appearance.width")
        defaults.set(999, forKey: "hermes.appearance.text")
        defaults.set("unknown", forKey: "hermes.appearance.color")
        let invalid = HermesAppearance(defaults: defaults)
        precondition(invalid.width == 640 && invalid.textSize == 20 && invalid.color == .blue)
        restored.reset()
        precondition(HermesAppearance(defaults: defaults).isDefault)
        precondition(defaults.string(forKey: "hermes.other") == "keep")
        print("Hermes appearance persistence, isolation and reset tests passed")
    }
}
