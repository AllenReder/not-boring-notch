// SOURCES: NotBoringNotch/components/Hermes/HermesMediaParts.swift
import Foundation

@main
enum HermesMediaTests {
    static func main() {
        typealias Part = HermesMediaParts
        precondition(Part.reply("Your chart\r\nMEDIA: `/tmp/with spaces.PNG`\r\nRead on") ==
            [.text("Your chart"), .image("/tmp/with spaces.PNG"), .text("Read on")])
        precondition(Part.reply("[[audio_as_voice]]\nMEDIA:/tmp/test.opus") == [.audio("/tmp/test.opus")])
        precondition(Part.reply("MEDIA: \"attachments/voice note.M4A\"") == [.audio("attachments/voice note.M4A")])
        precondition(Part.reply("MEDIA:cover.pdf\n[[as_document]]") == [.file("cover.pdf")])
        precondition(Part.reply("one ![alt](https://example.com/a(b).png?v=1) two ![](</tmp/a b.jpg>)") ==
            [.text("one"), .image("https://example.com/a(b).png?v=1"), .text("two"), .image("/tmp/a b.jpg")])
        precondition(Part.reply("![](attachments/a%20b.heic)") == [.image("attachments/a b.heic")])
        precondition(Part.reply("![test](file:///tmp/demo.png)") == [.image("/tmp/demo.png")])
        precondition(Part.reply("/tmp/a.webp") == [.image("/tmp/a.webp")])
        precondition(Part.attachment("https://example.com/voice.mp3?tag=abc") == .audio("https://example.com/voice.mp3?tag=abc"))
        precondition(Part.attachment("opaque", image: true) == .image("opaque"))
        for text in ["```swift\nMEDIA:/a.png\n```", "`![](/a.png)`", "Image: MEDIA:", "![a](broken",
                     "![nested](javascript:alert(1))", "No media", "~~~\n![](https://example.com)\n~~~"] {
            precondition(Part.reply(text) == [.text(text)], text)
        }
        print("Hermes media tests passed")
    }
}
