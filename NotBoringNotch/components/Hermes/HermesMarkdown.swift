import SwiftUI

/// Keep parsing independent of appearance changes and table scroll position.
struct HermesMarkdown: View {
    let source: String
    var outgoing = false

    var body: some View {
        HermesMarkdownBody(blocks: HermesMarkdownBlock.parse(source), outgoing: outgoing)
    }
}

struct HermesMarkdownBody: View {
    private typealias Block = HermesMarkdownBlock
    let blocks: [HermesMarkdownBlock]
    var outgoing = false
    @Environment(\.hermesDarkInk) private var darkInk
    private var size: CGFloat { HermesAppearance.shared.textSize }
    private var ink: Color { darkInk ? .black : .white }
    private var accent: Color {
        if outgoing { return .white }
        return darkInk ? Color(red: 0.01, green: 0.15, blue: 0.34) : Color(red: 0.47, green: 0.75, blue: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                let previous = index == 0 ? nil : blocks[index - 1]
                let next = index + 1 < blocks.count ? blocks[index + 1] : nil
                row(block, previous: previous, next: next)
                    .padding(.top, space(before: block, after: previous))
            }
        }
        .font(.system(size: size))
        .lineSpacing(max(2, size * 0.19))
        .foregroundStyle(ink.opacity(darkInk ? 1 : 0.96))
        .tint(accent)
        .multilineTextAlignment(.leading)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func space(before block: Block, after previous: Block?) -> CGFloat {
        guard let previous else { return 0 }
        if let quote = block.quote, previous.quote == quote { return 0 }
        if case .heading = block.content { return size }
        if case .heading = previous.content { return size * 0.45 }
        if block.listDepth > 0 && previous.listDepth > 0 { return size * 0.3 }
        return size * 0.65
    }

    @ViewBuilder
    private func row(_ block: Block, previous: Block?, next: Block?) -> some View {
        let quoted = block.quote != nil
        let start = previous?.quote != block.quote
        let end = next?.quote != block.quote
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let marker = block.marker {
                symbol(marker)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(accent)
                    .fixedSize()
                    .frame(minWidth: size, alignment: .leading)
                    .padding(.trailing, 5)
            }
            content(block.content)
        }
        .padding(.leading, CGFloat(min(6, max(0, block.listDepth - (block.marker == nil ? 0 : 1)))) * (size + 5))
        .padding(.horizontal, quoted ? 12 : 0)
        .padding(.top, quoted ? (start ? 8 : 5) : 0)
        .padding(.bottom, quoted ? (end ? 8 : 4) : 0)
        .frame(maxWidth: quoted && (!start || !end) ? .infinity : nil, alignment: .leading)
        .background {
            if quoted {
                let top: CGFloat = start ? 8 : 0
                let bottom: CGFloat = end ? 8 : 0
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: bottom, topTrailingRadius: top)
                    .fill(darkInk ? Color(red: 0.8, green: 0.88, blue: 1).opacity(0.3) : accent.opacity(0.075))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(accent.opacity(0.84)).frame(width: 3)
                    }
            }
        }
    }

    @ViewBuilder
    private func symbol(_ marker: Block.Marker) -> some View {
        switch marker {
        case .bullet:
            Text(verbatim: "•").frame(width: size)
        case .number(let number):
            Text(verbatim: "\(number).").monospacedDigit()
        case .task(let completed):
            let checked = darkInk ? Color(red: 0, green: 0.21, blue: 0.15) : (outgoing ? .white : .mint)
            Image(systemName: completed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: size - 1, weight: .medium))
                .foregroundStyle(completed ? checked : ink.opacity(darkInk ? 0.72 : 0.5))
                .accessibilityLabel(completed ? Text("Completed") : Text("Incomplete"))
        }
    }

    @ViewBuilder
    private func content(_ content: Block.Content) -> some View {
        switch content {
        case .text(let body):
            Text(styled(body))
        case .heading(let level, let heading):
            let scale: CGFloat = switch level {
            case 1: 1.38
            case 2: 1.23
            case 3: 1.11
            default: 1
            }
            let headingSize = (size * scale).rounded()
            Text(styled(heading, headingSize: headingSize))
                .font(.system(size: headingSize, weight: level < 3 ? .bold : .semibold))
                .foregroundStyle(ink)
                .accessibilityAddTraits(.isHeader)
        case .divider:
            Rectangle().fill(ink.opacity(0.17)).frame(height: 1).padding(.vertical, 3)
        case .code(let code, let language):
            HermesMarkdownCode(source: code, language: language, textSize: size)
        case .table(let rows, let columns):
            HermesMarkdownTable(rows: rows.map { row in row.map { styled($0) } }, alignments: columns, textSize: size)
        }
    }

    private func styled(_ input: AttributedString, headingSize: CGFloat? = nil) -> AttributedString {
        var result = input
        for run in input.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                let fontSize = max(11, (headingSize ?? size) - 1)
                result[run.range].font = .system(size: fontSize, weight: headingSize == nil ? .medium : .semibold,
                                                design: .monospaced)
                let code = darkInk ? Color(red: 0.13, green: 0.06, blue: 0.33) : Color(red: 0.78, green: 0.82, blue: 1)
                result[run.range].foregroundColor = outgoing ? .white : code
                if headingSize == nil {
                    let chip = darkInk ? Color(red: 0.83, green: 0.85, blue: 1).opacity(0.45) : Color.indigo.opacity(0.16)
                    result[run.range].backgroundColor = outgoing ? Color.black.opacity(0.16) : chip
                }
            }
            if run.link != nil {
                result[run.range].foregroundColor = accent
                result[run.range].underlineStyle = .single
            }
        }
        return result
    }
}
