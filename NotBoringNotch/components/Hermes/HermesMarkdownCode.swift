import AppKit
import SwiftUI

struct HermesMarkdownCode: View {
    let source: String
    let language: String?
    let textSize: CGFloat

    var body: some View {
        let syntax = HermesCodeSyntax(language)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .foregroundStyle(Color(red: 0.56, green: 0.75, blue: 1))
                    .accessibilityHidden(true)
                if let title = syntax.title {
                    Text(verbatim: title).truncationMode(.tail)
                } else {
                    Text("Code")
                }
                Spacer(minLength: 8)
                CopyCodeButton(source: source).fixedSize()
            }
            .font(.system(size: min(15, max(11, textSize - 2)), weight: .medium))
            .foregroundStyle(.white.opacity(0.78))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(.white.opacity(0.055))
            .textSelection(.disabled)

            ScrollView(.horizontal) {
                Text(syntax.highlight(source))
                    .font(.system(size: max(11, textSize - 1), design: .monospaced))
                    .foregroundStyle(Color(red: 0.88, green: 0.90, blue: 0.94))
                    .lineSpacing(3)
                    .lineLimit(nil)
                    .fixedSize()
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .environment(\.layoutDirection, .leftToRight)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(HermesMarkdownScrollEdges())
        }
        .background(Color(red: 0.069, green: 0.075, blue: 0.098))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.085)).allowsHitTesting(false))
        // Syntax colors and scroll controls share this opaque dark surface,
        // even when the enclosing bubble uses a light appearance.
        .environment(\.colorScheme, .dark)
    }
}

/// Indicate horizontal overflow even when macOS hides the scroll bar.
struct HermesMarkdownScrollEdges: ViewModifier {
    @State private var overflow: Edge.Set = []

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Edge.Set.self) { geometry in
                var edges: Edge.Set = []
                if geometry.visibleRect.minX > 1 { edges.insert(.leading) }
                if geometry.visibleRect.maxX + 1 < geometry.contentSize.width { edges.insert(.trailing) }
                return edges
            } action: { _, edges in overflow = edges }
            .mask {
                HStack(spacing: 0) {
                    if overflow.contains(.leading) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 9)
                    }
                    Color.black
                    if overflow.contains(.trailing) {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 9)
                    }
                }
            }
    }
}

private struct CopyCodeButton: View {
    let source: String
    @State private var receipt: UUID?

    var body: some View {
        Button {
            let board = NSPasteboard.general
            board.clearContents()
            if board.setString(source, forType: .string) { receipt = UUID() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: receipt == nil ? "doc.on.doc" : "checkmark")
                Text(receipt == nil ? "Copy" : "Copied")
            }
            .foregroundStyle(receipt == nil ? Color.white.opacity(0.66) : .mint)
            .frame(minHeight: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(source.isEmpty)
        .help("Copy code")
        .accessibilityLabel(receipt == nil ? Text("Copy code") : Text("Copied"))
        .onChange(of: source) { receipt = nil }
        .task(id: receipt) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            receipt = nil
        }
    }
}

/// Small lexical palettes for common chat snippets. Unknown fences stay verbatim.
struct HermesCodeSyntax {
    let title: String?
    private let lexer: Lexer?

    init(_ info: String?) {
        let name = info?.split(whereSeparator: \.isWhitespace).first.map(String.init)
        switch name?.lowercased() {
        case "swift": (title, lexer) = ("Swift", .cFamily)
        case "js", "javascript": (title, lexer) = ("JavaScript", .cFamily)
        case "ts", "typescript": (title, lexer) = ("TypeScript", .cFamily)
        case "jsx", "tsx": (title, lexer) = (name?.uppercased(), .cFamily)
        case "go": (title, lexer) = ("Go", .cFamily)
        case "rs", "rust": (title, lexer) = ("Rust", .cFamily)
        case "java": (title, lexer) = ("Java", .cFamily)
        case "cpp", "c++": (title, lexer) = ("C++", .cFamily)
        case "c": (title, lexer) = ("C", .cFamily)
        case "py", "python", "python3": (title, lexer) = ("Python", .python)
        case "sh", "shell", "bash", "zsh": (title, lexer) = (name, .shell)
        case "json", "jsonc": (title, lexer) = (name?.uppercased(), .json)
        case "sql": (title, lexer) = ("SQL", .sql)
        case "diff", "patch": (title, lexer) = ("Diff", .diff)
        default: (title, lexer) = (name, nil)
        }
    }

    func highlight(_ source: String) -> AttributedString {
        // Bound work on a growing response, without truncating its contents.
        guard let lexer, source.utf8.count <= 16_384 else { return AttributedString(source) }
        return lexer.highlight(source)
    }

    private struct Lexer {
        private let expression: NSRegularExpression?
        private let colors: [Color]

        // Each rule forms one capture. A matched comment or string consumes its
        // entire span, so keywords and comment markers inside it remain literal.
        init(_ rules: [(String, Color)]) {
            let pattern = rules.map { "(" + $0.0 + ")" }.joined(separator: "|")
            expression = try? NSRegularExpression(pattern: pattern)
            colors = rules.map(\.1)
        }

        func highlight(_ source: String) -> AttributedString {
            var result = AttributedString(source)
            expression?.enumerateMatches(in: source, range: NSRange(source.startIndex..., in: source)) { match, _, _ in
                guard let match, let span = Range(match.range, in: result) else { return }
                for index in colors.indices where match.range(at: index + 1).location != NSNotFound {
                    result[span].foregroundColor = colors[index]
                    break
                }
            }
            return result
        }

        private static let comment = Color(red: 0.56, green: 0.61, blue: 0.69)
        private static let string = Color(red: 0.65, green: 0.86, blue: 0.62)
        private static let keyword = Color(red: 0.81, green: 0.66, blue: 1)
        private static let literal = Color(red: 1, green: 0.72, blue: 0.51)
        private static let name = Color(red: 0.52, green: 0.78, blue: 1)
        private static let type = Color(red: 0.45, green: 0.85, blue: 0.81)
        private static let quoted = (#""(?:\\.|[^"\\\r\n])*"?|'(?:\\.|[^'\\\r\n])*'?"#, string)
        private static let number = (#"\b(?:0[xX][a-fA-F0-9_]+|\d[\d_]*(?:\.\d+)?(?:[Ee][+-]?\d+)?)\b"#, literal)
        private static let call = (#"\b[A-Za-z_]\w*(?=[ \t]*\()"#, name)
        private static let hashComment = (#"#[^\r\n]*"#, comment)
        private static let cComment = (#"//[^\r\n]*|/\*(?:[^*]|\*(?!/))*(?:\*/|\z)"#, comment)
        private static let boolean = (#"\b(?:true|false|null|nil|undefined|True|False|None)\b"#, literal)

        static let cFamily = Lexer([
            cComment, quoted, (#"`(?:\\.|[^`\\])*`?"#, string), number, boolean,
            (#"\b(?:as|async|await|break|case|catch|class|const|continue|default|do|else|enum|export|extends|fn|for|func|function|guard|if|import|in|interface|let|new|package|private|protocol|public|return|self|static|struct|switch|this|throw|throws|try|type|var|void|while)\b"#, keyword),
            (#"\b[A-Z]\w*"#, type), call,
        ])
        static let python = Lexer([
            hashComment, quoted, number, boolean,
            (#"\b(?:and|as|assert|async|await|break|class|continue|def|elif|else|except|finally|for|from|if|import|in|is|lambda|not|or|pass|raise|return|try|while|with|yield)\b"#, keyword), call,
        ])
        static let shell = Lexer([
            (#"(?<!\S)#[^\r\n]*"#, comment), quoted, (#"\$\{?\w+\}?"#, type),
            (#"(?m)^[ \t]*[\w./-]+"#, name), (#"(?<!\S)--?[\w-]+"#, keyword), number,
        ])
        static let json = Lexer([
            cComment, (#""(?:\\.|[^"\\\r\n])*"(?=\s*:)"#, name), quoted, number, boolean,
        ])
        static let sql = Lexer([
            (#"--[^\r\n]*"#, comment), quoted, number,
            (#"(?i:\b(?:and|as|asc|by|count|create|delete|desc|distinct|from|group|having|in|insert|into|is|join|left|limit|not|null|on|or|order|select|set|table|update|values|where|with)\b)"#, keyword),
        ])
        static let diff = Lexer([
            (#"(?m)^@@.*"#, name), (#"(?m)^\+.*"#, string),
            (#"(?m)^-.*"#, Color(red: 1, green: 0.59, blue: 0.59)),
        ])
    }
}
