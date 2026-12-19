// SOURCES: NotBoringNotch/components/Hermes/HermesLauncher.swift
import Foundation

@main
struct HermesLauncherTests {
    static func main() {
        func unexpected() -> [HermesLauncher.Bot] { fatalError("Ordinary searches must not read the roster") }
        precondition(HermesLauncher(query: "Finder", bots: unexpected()) == nil)
        let bots = [
            HermesLauncher.Bot(id: "three", name: "Hermes", profile: "research"),
            HermesLauncher.Bot(id: "two", name: "Hermes", profile: "default"),
            HermesLauncher.Bot(id: "one", name: "Research Lab", profile: "lab"),
            HermesLauncher.Bot(id: "four", name: "翻译", profile: "translations"),
        ]
        func search(_ query: String) -> HermesLauncher { HermesLauncher(query: query, bots: bots)! }
        for query in ["", "Safari", "mail@example.com"] {
            precondition(HermesLauncher(query: query, bots: bots) == nil)
        }
        precondition(search("@").matches == bots)
        precondition(search("@hermes").matches.map(\.profile) == ["research", "default"])
        // A specific match still ranks before an earlier Bot with a partial match.
        precondition(HermesLauncher(query: "@research", bots: bots.reversed())?.matches.map(\.id) == ["three", "one"])
        precondition(search("@RESEARCH hello").matches.map(\.id) == ["three", "one"])
        precondition(search("@翻  早上好\n你好").draft == "早上好\n你好")
        precondition(search("@翻").matches.first?.id == "four")
        precondition(search("@missing").matches.isEmpty)
        precondition(HermesLauncher(query: "@", bots: [])?.matches == [])
        print("Hermes launcher tests passed")
    }
}
