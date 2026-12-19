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
        // Concentric corners in both radius settings.
        precondition(HermesChatLayout.composerRadius(outerRadius: 24) == 16)
        precondition(HermesChatLayout.composerRadius(outerRadius: 14) == 6)
        precondition(HermesChatLayout.composerRadius(outerRadius: 4) == 0)

        // A 692 pt chat reserves 42 pt on either side for connection status and Settings.
        let width: CGFloat = 608
        precondition(HermesChatLayout.botSlotWidth(count: 0, available: 0).isFinite)
        precondition(HermesChatLayout.botSlotWidth(count: 1, available: width) == 86)
        precondition(HermesChatLayout.botSlotWidth(count: 3, available: width) == 86)
        precondition(HermesChatLayout.botSlotWidth(count: 8, available: width) == 76)
        precondition(HermesChatLayout.botSlotWidth(count: 9, available: width) == 67)
        precondition(HermesChatLayout.botSlotWidth(count: 12, available: width) == 66)
        precondition(HermesChatLayout.botSlotWidth(count: 8, available: 400) == 66)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 86_400)
        precondition(HermesChatLayout.separates(date, from: nil))
        precondition(HermesChatLayout.separates(date, from: date - 20, calendar: calendar))
        precondition(!HermesChatLayout.separates(date + 30, from: date, calendar: calendar))
        precondition(HermesChatLayout.separates(date + 900, from: date))
    }
}
