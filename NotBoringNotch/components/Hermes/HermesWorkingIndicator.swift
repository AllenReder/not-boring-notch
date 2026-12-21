import SwiftUI

/// Replace only the generic wait message. Gateway status updates still say what is happening.
struct HermesWorkingStatus: View {
    let status: String?

    var body: some View {
        let style = HermesAppearance.shared.indicator
        let label = status ?? String(localized: "Working…")
        HStack(spacing: 8) {
            HermesWorkingIndicator(style: style)
            if status != nil || style == .system {
                Text(verbatim: label).font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
    }
}

struct HermesWorkingIndicator: View {
    let style: HermesAppearance.Indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.chatActive) private var active

    var body: some View {
        Group {
            if style == .system {
                if reduceMotion || !active {
                    Image(systemName: "ellipsis")
                } else {
                    ProgressView().controlSize(.small)
                }
            } else {
                // Keep redraws local to the icon. No timer lives in the conversation or store.
                TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || !active)) { tick in
                    HermesIndicatorFrame(style: style, time: reduceMotion ? 0.4 : tick.date.timeIntervalSinceReferenceDate)
                }
                .frame(width: 22, height: 22)
            }
        }
        .accessibilityHidden(true)
    }
}

/// All designs use a 24 × 24 coordinate space and a continuous time base.
struct HermesIndicatorFrame: View {
    let style: HermesAppearance.Indicator
    let time: Double
    @Environment(\.hermesDarkInk) private var darkInk
    private var sky: Color { darkInk ? .blue : Color(red: 0.41, green: 0.80, blue: 1) }
    private var ice: Color { darkInk ? .indigo : Color(red: 0.83, green: 0.98, blue: 1) }

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            switch style {
            case .orb: orb(&context)
            case .matrix: matrix(&context)
            case .globe: globe(&context)
            case .orbit: orbit(&context)
            case .dots, .system: dots(&context)
            }
        }
    }

    private func circle(_ x: Double, _ y: Double, _ radius: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    private func orb(_ context: inout GraphicsContext) {
        let phase = time * 2.6
        let radius = 9.8 + 0.48 * sin(phase)
        let disk = circle(0, 0, radius)
        context.fill(circle(0, 0, 12), with: .radialGradient(
            Gradient(colors: [.blue.opacity(0.68), .clear]), center: .zero, startRadius: radius - 1, endRadius: 12))
        let core = CGPoint(x: cos(phase) * 3, y: sin(phase) * 3)
        context.fill(disk, with: .radialGradient(
            Gradient(colors: [ice, .cyan, .blue, .indigo]), center: core, startRadius: 0, endRadius: 14))
        context.clip(to: disk)
        context.blendMode = .screen
        // Rotating, independently flexing bands catch the light at the rim.
        context.rotate(by: .radians(phase * 0.5))
        for i in 0..<3 {
            let t = phase + Double(i) * 2.1
            var ribbon = Path()
            ribbon.move(to: CGPoint(x: -11, y: -2))
            ribbon.addCurve(to: CGPoint(x: 10, y: 4),
                            control1: CGPoint(x: -3 + sin(t) * 5, y: -15),
                            control2: CGPoint(x: 10, y: cos(t) * 7))
            ribbon.addCurve(to: CGPoint(x: -11, y: -2),
                            control1: CGPoint(x: 7, y: 2 + cos(t) * 5),
                            control2: CGPoint(x: -1, y: -9 + sin(t) * 2))
            context.fill(ribbon, with: .linearGradient(Gradient(colors: [.clear, sky.opacity(0.82), .clear]),
                         startPoint: CGPoint(x: -10, y: 0), endPoint: CGPoint(x: 11, y: 0)))
            context.rotate(by: .degrees(120))
        }
        context.stroke(disk, with: .color(sky.opacity(0.6)), lineWidth: 1.6)
    }

    private func matrix(_ context: inout GraphicsContext) {
        for row in -2...2 {
            for column in -2...2 {
                let phase = time * 3.6 - Double(column + row) * 0.64
                let crest = pow(0.5 + 0.5 * cos(phase), 3)
                let side = 2.85 + 0.65 * crest
                let rect = CGRect(x: Double(column) * 4.45 - side / 2, y: Double(row) * 4.45 - side / 2,
                                  width: side, height: side)
                let color = Color(red: 0.20 + crest * 0.38, green: 0.55 + crest * 0.38, blue: 1)
                context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(color.opacity(0.35 + 0.65 * crest)))
            }
        }
    }

    private func globe(_ context: inout GraphicsContext) {
        // Equal-area latitude bands, separated by the golden angle.
        let count = 52
        for i in 0..<count {
            let y = 1 - (2 * Double(i) + 1) / Double(count)
            let radius = sqrt(1 - y * y)
            let angle = Double(i) * 2.39996323 + time * 1.6
            let x = radius * cos(angle)
            let z = radius * sin(angle)
            let depth = 0.5 + 0.5 * z
            let dot = circle(10.4 * (x * 0.94 - y * 0.34), 10.4 * (y * 0.94 + x * 0.34), 0.52 + depth * 0.66)
            context.fill(dot, with: .color(sky.opacity(0.26 + 0.74 * depth)))
        }
    }

    private func orbit(_ context: inout GraphicsContext) {
        context.rotate(by: .radians(time * 0.8))
        context.fill(circle(0, 0, 2), with: .color(ice))
        for index in 0..<3 {
            let ring = Path(ellipseIn: CGRect(x: -10, y: -3.6, width: 20, height: 7.2))
            context.stroke(ring, with: .color(sky.opacity(0.68)), lineWidth: 1)
            let phase = time * 3.2 + Double(index) * 2.3
            context.fill(circle(10 * cos(phase), 3.6 * sin(phase), 1.55), with: .color(ice))
            context.rotate(by: .degrees(60))
        }
    }

    private func dots(_ context: inout GraphicsContext) {
        for index in -1...1 {
            let lift = pow(max(0, sin(time * 4.8 - Double(index) * 0.95)), 2)
            let dot = circle(8 * Double(index), 2 - 5 * lift, 2.35 + 0.35 * lift)
            context.fill(dot, with: .color(.primary.opacity(0.5 + lift * 0.5)))
        }
    }
}
