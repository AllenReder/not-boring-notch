// SOURCES: NotBoringNotch/components/Hermes/HermesAvatarStyle.swift
import Foundation

@main
struct HermesAvatarStyleTests {
    static func main() {
        func style(_ id: String = "atlas", tint: String? = nil) -> HermesAvatarStyle {
            HermesAvatarStyle(id: id, isMain: false, tint: tint)
        }
        precondition(style().resource == "avatar-miso" && style().tint == 0x6E7BFF)
        precondition(style("forge").resource == "avatar-quill" && style("forge").tint == 0x8B5CF6)
        precondition(style("小北").resource == "avatar-huddle")
        precondition(HermesAvatarStyle(id: "default", isMain: true, tint: nil).resource == "hermes-mark")
        precondition(style(tint: "#00AFdc").tint == 0x00AFDC)
        precondition(style(tint: "hsl(180 100% 50%)").tint == 0x00FFFF)
        precondition(style(tint: "hsla(-120, 100%, 50%, 0.4)").tint == 0x0000FF)
        for bad in ["", "#bad", "#abcdefg", "hsl(nan 100% 0%)", "hsla(120, 80%, 102%)"] {
            precondition(style(tint: bad).tint == style().tint)
        }
        print("Hermes avatar selection and profile colours passed")
    }
}
