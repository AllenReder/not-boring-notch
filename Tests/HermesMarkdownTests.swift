// SOURCES: NotBoringNotch/components/Hermes/HermesMarkdownBlock.swift
import Foundation

@main
struct HermesMarkdownTests {
    static func main() {
        typealias Block = HermesMarkdownBlock
        let mixed = Block.parse("""
        ## 更新 **说明**
        第一行
        第二行里有 **粗体**、*斜体*、~~旧值~~、`inline` 和 [文档](https://example.org/guide)。

        3. 标题
           - [x] 完成
           - [ ] 下一步
        4. 收尾

        > 第一段
        >
        > **第二段**

        ---

        ```swift extra
        let value = "**literal**"
            // 保留缩进
        ```
        """)
        precondition(mixed.count == 10)
        guard case .heading(2, let title) = mixed[0].content, case .text(let body) = mixed[1].content
        else { fatalError("Expected heading and body") }
        precondition(String(title.characters) == "更新 说明")
        precondition(String(body.characters) == "第一行\n第二行里有 粗体、斜体、旧值、inline 和 文档。")
        for style: InlinePresentationIntent in [.stronglyEmphasized, .emphasized, .strikethrough, .code] {
            precondition(body.runs.contains { $0.inlinePresentationIntent?.contains(style) == true })
        }
        precondition(body.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/guide"])
        precondition(mixed[2...5].map(\.marker) == [.number(3), .task(true), .task(false), .number(4)])
        precondition(mixed[2...5].map(\.listDepth) == [1, 2, 2, 1])
        precondition(mixed[6].quote != nil && mixed[6].quote == mixed[7].quote)
        guard case .divider = mixed[8].content,
              case .code(let code, let language) = mixed[9].content else { fatalError("Missing rule/code") }
        precondition(language == "swift" && code == "let value = \"**literal**\"\n    // 保留缩进")

        let grid = Block.parse("""
        | 项目 | 状态 | 数量 |
        | :--- | :---: | ---: |
        | ab\\|cd | | **42** |
        | `x` | ok | 1 |
        """)
        guard case .table(let rows, let columns) = grid.first?.content else { fatalError("Missing table") }
        precondition(grid.count == 1 && columns == [.left, .center, .right])
        precondition(rows.count == 3 && rows[1].map { String($0.characters) } == ["ab|cd", "", "42"])
        precondition(rows[2][0].runs.first?.inlinePresentationIntent == .code)

        let open = Block.parse("~~~python\r\nprint('hello')")
        guard case .code("print('hello')", "python") = open.first?.content else { fatalError("Open fence") }
        let long = String(repeating: "你好世界", count: 3200)
        guard case .text(let text) = Block.parse("**" + long + "**").first?.content else { fatalError() }
        precondition(String(text.characters) == long && text.runs.first?.inlinePresentationIntent == .stronglyEmphasized)
        let links = Block.parse("[file](file:///tmp/test) ![demo](https://example.org/demo.png)")
        guard case .text(let label) = links.first?.content else { fatalError() }
        precondition(String(label.characters) == "file demo" && label.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
        print("Passed: mixed Markdown, tasks, nested lists, inline links, tables, code and long replies")
    }
}
