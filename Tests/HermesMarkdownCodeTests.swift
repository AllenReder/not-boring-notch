// SOURCES: NotBoringNotch/components/Hermes/HermesMarkdownCode.swift
import SwiftUI

@main
struct HermesMarkdownCodeTests {
    static func main() {
        let sample = "let 标题 = \"🌙 # // 42\" // func\n\tprint(标题)\n"
        let styled = HermesCodeSyntax("Swift linenums").highlight(sample)
        precondition(String(styled.characters) == sample)
        func color(_ text: String) -> Color? { styled[styled.range(of: text)!].foregroundColor }
        precondition(color("let") != nil && color("print") != nil && color("let") != color("print"))
        precondition(color("42") == color("🌙") && color("42") != nil)
        precondition(color("func") != nil && color("func") != color("42") && color("func") != color("let"))
        for (language, snippet) in [
            ("ts", "const url = 'https://example.com'"),
            ("py", "print(\"未完成"), ("sh", "git add -- file"), ("json", "{\"ok\": true}"),
            ("sql", "SELECT * FROM events"), ("diff", "@@ -1 +1 @@\n-old\n+new"),
        ] {
            let result = HermesCodeSyntax(language).highlight(snippet)
            precondition(String(result.characters) == snippet && result.runs.contains { $0.foregroundColor != nil })
        }
        precondition(HermesCodeSyntax(nil).title == nil)
        precondition(HermesCodeSyntax(" py  extra").title == "Python")
        for language in [nil, "", "unknown"] {
            precondition(HermesCodeSyntax(language).highlight(sample) == AttributedString(sample))
        }
        let long = String(repeating: sample, count: 400)
        precondition(HermesCodeSyntax("swift").highlight(long) == AttributedString(long))
        print("Passed: code palettes, Unicode, partial snippets, whitespace and literal fallback")
    }
}
