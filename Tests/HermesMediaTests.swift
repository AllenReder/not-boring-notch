// SOURCES: NotBoringNotch/components/Hermes/HermesMediaParts.swift
import Foundation
import CoreGraphics

@main
enum HermesMediaTests {
    static func main() {
        typealias Part = HermesMediaParts
        let mixed: [Part] = [.text("Intro"), .image("photo.png"), .audio("one.m4a"),
                             .audio("two.opus"), .file("notes.pdf"), .text("End")]
        precondition(Part.bubbles(mixed) == [
            [.text("Intro")], [.image("photo.png")], [.audio("one.m4a")],
            [.audio("two.opus")], [.file("notes.pdf"), .text("End")],
        ])
        let first = Part.image("1.png"), second = Part.image("2.png")
        let caption = Part.text("caption")
        precondition(Part.bubbles([first, second, caption, first, second, .audio("voice.wav"), first])
            == [[first, second], [caption], [first, second], [.audio("voice.wav")], [first]])
        for count in 1...9 {
            for width in [CGFloat(220), 320, 400] {
                let frames = ChatAlbumLayout.frames(count: count, width: width)
                precondition(frames.count == count)
                for (i, frame) in frames.enumerated() {
                    precondition(frame.width > 0 && frame.height > 0 && frame.minX >= 0 && frame.maxX <= width + 0.01)
                    precondition(frame.minY >= 0 && frame.maxY <= 380)
                    precondition(!frames.prefix(i).contains { $0.intersects(frame) })
                }
            }
        }
        struct Row: Identifiable { let id: Int }
        let rows = (0..<10).map(Row.init)
        let batches = ChatPhotoRuns(rows) { row in
            if row.id == 3 { return nil }
            return .init(sender: row.id < 2 ? "user" : "bot", turn: row.id < 6 ? "a" : "b",
                         date: Date(timeIntervalSince1970: Double(row.id < 8 ? row.id : row.id + 10)))
        }
        precondition(batches.rows.map(\.id) == [0, 2, 3, 4, 6, 8])
        precondition(batches.albums[0]?.map(\.id) == [0, 1])
        precondition(batches.albums[6]?.map(\.id) == [6, 7])
        precondition(Part.bubbles([]).isEmpty)
        precondition(Part.bubbles([.audio("one.m4a")]) == [[.audio("one.m4a")]])
        let reply = Part.reply("**Ready**\nMEDIA:note.m4a")
        precondition(Part.bubbles(reply) == [[.text("**Ready**")], [.audio("note.m4a")]])
        let code = "```text\nMEDIA:note.m4a\n```"
        precondition(Part.bubbles(Part.reply(code)) == [[.text(code)]])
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
        let examples = [
            "````markdown\n```\nMEDIA:/sample.png\n[[audio_as_voice]]\n```\n````",
            "~~~~text\n~~~\n![](https://example.com/pic.png)\n~~~~",
            "```swift\n```not-a-closing-fence\n/tmp/readme.mp3\n`````",
            "> ```md\n> ![test](x.png)\n> ```",
            "    MEDIA:/sample.png\n    ![alt](/pic.png)",
            "\t/tmp/sample.jpg\n\t[[as_document]]",
            "前缀 ``code ` ![](/inline.png)``", "`/tmp/photo.png`",
            "`first\nMEDIA: /sample.jpg\nlast`",
            "| 名称 | 示例 |\n|---|---|\n| 图片 | `![](image.png)` |"
        ]
        for text in examples {
            precondition(Part.reply(text) == [.text(text)], text)
            precondition(Part.reply(text + "\n\nMEDIA:/real.png") == [.text(text), .image("/real.png")], text)
        }
        precondition(Part.reply("```\nMEDIA:/unfinished.png") == [.text("```\nMEDIA:/unfinished.png")])
        precondition(Part.reply("``![](example.jpg)`` ![real](/pic.jpg)") ==
            [.text("``![](example.jpg)``"), .image("/pic.jpg")])
        precondition(Part.reply("MEDIA:/a.jpg\n\n    /sample.png\n\nMEDIA:/real.mp3") ==
            [.image("/a.jpg"), .text("    /sample.png"), .audio("/real.mp3")])
        precondition(Part.reply("/btw inspect /tmp/photo.jpg") == [.text("/btw inspect /tmp/photo.jpg")])
        precondition(Part.reply("/tmp/file with spaces.png") == [.image("/tmp/file with spaces.png")])
        precondition(Part.reply("\"/tmp/file with spaces.png\"") == [.image("/tmp/file with spaces.png")])
        precondition(Part.reply("![](//example.com/remote.png)") == [.text("![](//example.com/remote.png)")])
        let several = "/tmp/`code`.png\n\n`![](/sample.jpg)`"
        precondition(Part.reply(several) == [.text(several)])
        let phrase = "`/tmp/tts_20261102_071502_118204.m4a`"
        let parts = Part.reply(phrase) { source in
            precondition(!source.contains("tts_"), "Keep speech examples out of delivery detection")
            return source + "\nMEDIA:/real.m4a"
        }
        precondition(parts == [.text(phrase), .audio("/real.m4a")])
        precondition(Part.reply("MEDIA:/example.png", outgoing: true) == [.text("MEDIA:/example.png")])
        print("Hermes media tests passed")
    }
}
