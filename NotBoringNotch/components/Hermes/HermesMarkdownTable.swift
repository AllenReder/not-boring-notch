import AppKit
import SwiftUI

struct HermesMarkdownTable: View {
    let rows: [[AttributedString]]
    let alignments: [PresentationIntent.TableColumn.Alignment]
    let textSize: CGFloat
    @Environment(\.hermesDarkInk) private var darkInk

    private var fontSize: CGFloat { max(12, textSize - 1) }
    private var ink: Color { darkInk ? .black : .white }
    private var rule: Color { ink.opacity(darkInk ? 0.12 : 0.08) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        let widths = columnWidths
        let large = rows.count > 24
        ViewThatFits(in: .horizontal) {
            table(widths, scrolling: false)
            // A horizontal-only scroller lays out its entire height. Give very
            // long, wide tables a viewport so offscreen rows stay lazy.
            ScrollView(large ? [.horizontal, .vertical] : .horizontal) {
                table(widths, scrolling: true)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .frame(height: large ? min(300, textSize * 18) : nil)
            .scrollBounceBehavior(.basedOnSize)
            .modifier(HermesMarkdownScrollEdges())
        }
        .frame(maxWidth: widths.reduce(0, +))
        .fixedSize(horizontal: false, vertical: true)
        .background(darkInk ? Color(red: 0.97, green: 0.98, blue: 1) : Color(red: 0.105, green: 0.11, blue: 0.129))
        .clipShape(shape)
        .overlay(shape.strokeBorder(ink.opacity(0.13)).allowsHitTesting(false))
        .font(.system(size: fontSize))
        .monospacedDigit()
        .tint(darkInk ? Color(red: 0.01, green: 0.15, blue: 0.34) : Color(red: 0.44, green: 0.79, blue: 1))
        .textSelection(.enabled)
    }

    // Bound the work as a reply streams in. A later or exceptionally long cell
    // wraps within its column without moving the other columns.
    private var columnWidths: [CGFloat] {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let count = rows.first?.count ?? 0
        return (0..<count).map { column in
            let measured = rows.prefix(24).reduce(CGFloat.zero) { width, row in
                guard row.indices.contains(column) else { return width }
                let sample = String(row[column].characters.prefix(60)) as NSString
                return max(width, sample.size(withAttributes: [.font: font]).width)
            }
            // Two 10 pt insets plus a little room for bold and fixed-width digits.
            return min(textSize * 21, max(textSize * 4, ceil(measured) + 26))
        }
    }

    private func table(_ widths: [CGFloat], scrolling: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                HStack(spacing: 0) {
                    ForEach(widths.indices, id: \.self) { column in
                        let value = row.indices.contains(column) ? row[column] : AttributedString()
                        // ViewThatFits tests the compressed ideal width. Once scrolling,
                        // use each column's measured width to avoid breaking short labels.
                        let width = widths[column]
                        let minimum = scrolling ? width : min(width, textSize * 5.8)
                        let align = alignments.indices.contains(column) ? alignments[column] : .left
                        Text(value)
                            .multilineTextAlignment(align == .right ? .trailing : align == .center ? .center : .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(minWidth: minimum, idealWidth: minimum, maxWidth: width, maxHeight: .infinity,
                                   alignment: align == .right ? .trailing : align == .center ? .center : .leading)
                            .overlay(alignment: .leading) {
                                if column > 0 { rule.frame(width: 1) }
                            }
                    }
                }
                .fontWeight(index == 0 ? .semibold : nil)
                .accessibilityAddTraits(index == 0 ? .isHeader : [])
                .background(index == 0 ? Color(red: 0.58, green: 0.73, blue: 0.98).opacity(0.15)
                                : ink.opacity(index.isMultiple(of: 2) ? 0.035 : 0), in: Rectangle())
                .overlay(alignment: .top) {
                    if index > 0 { rule.frame(height: 1) }
                }
            }
        }
    }
}
