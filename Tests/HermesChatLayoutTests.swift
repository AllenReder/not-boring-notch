// SOURCES: NotBoringNotch/components/Hermes/HermesChatLayout.swift
import CoreGraphics
import Foundation

@main
struct HermesChatLayoutTests {
    static func main() {
        precondition(HermesChatLayout.size(on: nil) == .init(width: 760, height: 680))
        precondition(HermesChatLayout.size(on: .init(width: 1512, height: 982)) == HermesChatLayout.maximum)
        precondition(HermesChatLayout.size(on: .init(width: 1280, height: 720)).height == 576)
        precondition(HermesChatLayout.size(on: .init(width: 700, height: 900)).width == 658)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 86_400)
        precondition(HermesChatLayout.separates(date, from: nil))
        precondition(HermesChatLayout.separates(date, from: date - 20, calendar: calendar))
        precondition(!HermesChatLayout.separates(date + 30, from: date, calendar: calendar))
        precondition(HermesChatLayout.separates(date + 900, from: date))
    }
}
