import AppKit
import HermesKit
import SwiftUI

private extension HermesAppearance.Indicator {
    var label: LocalizedStringKey {
        switch self {
        case .orb: "Glowing orb"
        case .matrix: "Pixel wave"
        case .globe: "Particle globe"
        case .orbit: "Orbits"
        case .dots: "Bouncing dots"
        case .system: "System spinner and text"
        }
    }
}

extension HermesAppearance {
    var agentFill: Color {
        get {
            let rgb = agentRGB
            return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        set {
            guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            func byte(_ channel: CGFloat) -> Int {
                Int((min(1, max(0, channel)) * 255).rounded())
            }
            agentColor = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        }
    }
}

extension HermesAppearance.BubbleColor {
    /// Each swatch uses white message text in the dark notch.
    var fill: Color {
        switch self {
        case .blue: Color(red: 0.20, green: 0.41, blue: 0.69)
        case .purple: Color(red: 0.43, green: 0.29, blue: 0.78)
        case .teal: Color(red: 0.02, green: 0.45, blue: 0.45)
        case .rose: Color(red: 0.72, green: 0.20, blue: 0.37)
        case .graphite: Color(red: 0.33, green: 0.35, blue: 0.41)
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .blue: "Blue"
        case .purple: "Purple"
        case .teal: "Teal"
        case .rose: "Rose"
        case .graphite: "Graphite"
        }
    }
}

struct HermesAppearanceSettings: View {
    @Bindable private var appearance = HermesAppearance.shared

    var body: some View {
        Section {
            preview
            slider("Chat width", $appearance.width, range: HermesChatLayout.widthRange, step: 20)
            slider("Maximum chat height", $appearance.height, range: HermesChatLayout.heightRange, step: 20)
            Toggle(isOn: $appearance.hideBotBar) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide top avatar bar")
                    Text("You can still switch bots with ⌘1–9 or Tab when the avatar bar is hidden.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $appearance.messagesOnly) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show messages only")
                    Text("Hide tool calls, activity summaries and past approvals. Pending requests stay above the composer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            slider("Message text size", $appearance.textSize, range: HermesAppearance.textRange, step: 1)
            slider("Message avatar size", $appearance.avatarSize, range: HermesAppearance.avatarRange, step: 2)
            LabeledContent("Sent bubble color") {
                HStack(spacing: 8) {
                    ForEach(HermesAppearance.BubbleColor.allCases, id: \.self) { color in
                        Button { appearance.color = color } label: {
                            Circle()
                                .fill(color.fill)
                                .frame(width: 24, height: 24)
                                .overlay {
                                    if color == appearance.color {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help(Text(color.label))
                        .accessibilityLabel(Text(color.label))
                        .accessibilityAddTraits(color == appearance.color ? .isSelected : [])
                    }
                }
            }
            LabeledContent("Agent bubble color") {
                HStack(spacing: 10) {
                    Text(verbatim: String(format: "#%06X", appearance.agentColor))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    ColorPicker("Agent bubble color", selection: $appearance.agentFill, supportsOpacity: false)
                        .labelsHidden()
                    Button("Reset") { appearance.agentColor = HermesAppearance.standardAgentColor }
                        .controlSize(.small)
                        .disabled(appearance.agentColor == HermesAppearance.standardAgentColor)
                }
            }
            LabeledContent("Working indicator") {
                HStack(spacing: 7) {
                    ForEach(HermesAppearance.Indicator.allCases, id: \.self) { style in
                        let selected = appearance.indicator == style
                        Button { appearance.indicator = style } label: {
                            HermesWorkingIndicator(style: style)
                                .environment(\.colorScheme, .dark)
                                .frame(width: 34, height: 34)
                                .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 9))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.2),
                                                      lineWidth: selected ? 2 : 1)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(Text(style.label))
                        .accessibilityLabel(Text(style.label))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            Button("Reset appearance") { appearance.reset() }
                .disabled(appearance.isDefault)
        } header: {
            Text("Chat appearance")
        } footer: {
            Text("The chat shrinks to fit smaller displays.")
        }
    }

    private func slider(_ title: LocalizedStringKey, _ value: Binding<CGFloat>,
                        range: ClosedRange<CGFloat>, step: CGFloat) -> some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: value, in: range, step: step) { Text(title) }
                    .labelsHidden()
                    .frame(maxWidth: 165)
                Text(verbatim: "\(Int(value.wrappedValue)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }

    /// The live chat's actual bubbles, with sample text instead of private messages.
    private var preview: some View {
        VStack(spacing: 0) {
            HermesBubble(bot: nil, outgoing: true) { Text("Hello, Hermes!") }
            HermesBubble(bot: Contact(id: "default", name: "Hermes"), outgoing: false) {
                Text("How can I help?")
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .background(.black, in: RoundedRectangle(cornerRadius: 15))
        .environment(\.colorScheme, .dark)
    }
}
