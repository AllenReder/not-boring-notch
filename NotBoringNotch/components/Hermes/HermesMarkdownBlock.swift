import Foundation

/// Foundation gives us a run per inline style and a presentation intent per
/// block. Keep the structure, including list ancestry and sparse table cells.
struct HermesMarkdownBlock: Sendable {
    enum Content: Sendable {
        case text(AttributedString)
        case heading(Int, AttributedString)
        case code(String, language: String?)
        case table([[AttributedString]], [PresentationIntent.TableColumn.Alignment])
        case divider
    }

    enum Marker: Equatable, Sendable {
        case bullet, number(Int), task(Bool)
    }

    var content: Content
    var marker: Marker?
    var listDepth = 0
    var quote: Int?

    static func parse(_ source: String) -> [Self] {
        guard !source.isEmpty else { return [] }
        let plain = { [Self(content: .text(AttributedString(source)))] }
        guard let document = try? AttributedString(markdown: source) else { return plain() }

        var blocks: [Self] = []
        var markedItems = Set<Int>()
        var table: Table?
        func flushTable() {
            guard let current = table else { return }
            blocks.append(Self(content: .table(current.rows, current.columns),
                               listDepth: current.depth, quote: current.quote))
            table = nil
        }

        for (intent, range) in document.runs[\.presentationIntent] {
            let intentPath = intent?.components ?? []
            var quote: Int?
            var depth = 0
            var item: Int?
            var ordinal: Int?
            var numbered = false
            var row = 0
            var column = 0
            var inTable = false
            // Innermost intent first. Only the first block of a list item has a marker.
            for component in intentPath {
                switch component.kind {
                case .blockQuote: quote = component.identity
                case .listItem(let index):
                    if item == nil { item = component.identity; ordinal = index }
                    depth += 1
                case .orderedList where depth == 1: numbered = true
                case .tableCell(let index): column = index
                case .tableRow(let index): row = index
                case .table(let columns):
                    if table?.id != component.identity {
                        flushTable()
                        table = Table(id: component.identity, columns: columns.map(\.alignment))
                    }
                    inTable = true
                default: break
                }
            }
            let slice = document[range]
            if inTable {
                table?.depth = depth
                table?.quote = quote
                table?.set(inline(slice), row: row, column: column)
                continue
            }
            flushTable()
            var marker: Marker?
            if let item, let ordinal, markedItems.insert(item).inserted {
                marker = numbered ? .number(ordinal) : .bullet
            }
            let content: Content
            switch intentPath.first?.kind {
            case .codeBlock(let hint):
                var code = String(slice.characters)
                // CommonMark supplies a final newline, even for an open streaming fence.
                if code.last == "\n" { code.removeLast() }
                let language = hint?.split(whereSeparator: \.isWhitespace).first.map(String.init)
                content = .code(code, language: language)
            case .thematicBreak:
                content = .divider
            case .header(let level):
                content = .heading(level, inline(slice))
            default:
                var text = inline(slice)
                if marker != nil, !text.characters.isEmpty, text.runs.first?.inlinePresentationIntent == nil {
                    let prefix = String(text.characters.prefix(4)).lowercased()
                    if prefix == "[ ] " || prefix == "[x] " {
                        marker = .task(prefix == "[x] ")
                        text.removeSubrange(text.startIndex..<text.characters.index(text.startIndex, offsetBy: 4))
                    }
                }
                content = .text(text)
            }
            blocks.append(Self(content: content, marker: marker, listDepth: depth, quote: quote))
        }
        flushTable()
        return blocks.isEmpty ? plain() : blocks
    }

    private struct Table {
        let id: Int
        let columns: [PresentationIntent.TableColumn.Alignment]
        var rows: [[AttributedString]] = []
        var depth = 0
        var quote: Int?

        mutating func set(_ text: AttributedString, row: Int, column: Int) {
            guard columns.indices.contains(column) else { return }
            while rows.count <= row { rows.append(Array(repeating: AttributedString(), count: columns.count)) }
            rows[row][column] = text
        }
    }

    /// Preserve the sender's line breaks. Inline images are handled by the
    /// consent-gated media view; an unexpanded image here only shows its label.
    private static func inline(_ input: AttributedSubstring) -> AttributedString {
        var result = AttributedString()
        for run in input.runs {
            let intent = run.inlinePresentationIntent
            let value = String(input[run.range].characters)
            if intent?.contains(.softBreak) == true ||
                (intent?.contains(.inlineHTML) == true && ["<br>", "<br/>", "<br />"].contains(value.lowercased())) {
                result.append(AttributedString("\n"))
                continue
            }
            var fragment = AttributedString(value == "\u{fffc}" ? (run.imageURL?.lastPathComponent ?? value) : value)
            fragment.inlinePresentationIntent = intent
            if let url = run.link, let scheme = url.scheme?.lowercased(),
               (["https", "http"].contains(scheme) && url.host != nil) || scheme == "mailto" {
                fragment.link = url
            }
            result.append(fragment)
        }
        return result
    }
}
