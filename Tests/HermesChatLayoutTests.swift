// SOURCES: NotBoringNotch/components/Hermes/HermesChatLayout.swift
import CoreGraphics
import Foundation

@main
struct HermesChatLayoutTests {
    static func main() {
        precondition(HermesChatLayout.size(on: nil) == .init(width: 760, height: 680))
        precondition(HermesChatLayout.size(on: .init(width: 1512, height: 982)) == HermesChatLayout.defaultSize)
        precondition(HermesChatLayout.size(on: .init(width: 1280, height: 720)).height == 576)
        precondition(HermesChatLayout.size(on: .init(width: 700, height: 900)).width == 658)
        precondition(HermesChatLayout.previewHeight(controls: 180, recent: 0) == 305)
        precondition(HermesChatLayout.previewHeight(controls: 180, recent: 92.5) == 279)
        precondition(HermesChatLayout.previewHeight(controls: 180, recent: 1250) == 1436)
        for (roles, live, expected) in [("ububb", false, 2), ("ubbbu", true, 4), ("bbb", true, 2),
                                        ("bbb", false, 1), ("", false, 0)] {
            precondition(HermesChatLayout.previewStart(in: Array(roles), hasLive: live, isUser: { $0 == "u" }) == expected)
        }
        var history = HermesHistoryWindow()
        precondition(history.start(for: 0) == 0 && history.start(for: 20) == 0)
        precondition(history.start(for: 256) == 236)
        history.pin(start: history.start(for: 256))
        precondition(history.start(for: 257) == 236)
        history.loadEarlier(before: history.start(for: 257))
        precondition(history.start(for: 257) == 216 && history.start(for: 10) == 0)
        history.reset()
        precondition(history.start(for: 21) == 1)
        history.loadEarlier(before: history.start(for: 21))
        precondition(history.start(for: 21) == 0)
        history.loadEarlier(before: 45)
        precondition(history.start(for: 100) == 25)
        let full = HermesChatLayout.maximum
        precondition(HermesChatLayout.size(on: nil, preferred: .zero) == .init(width: 640, height: 500))
        precondition(HermesChatLayout.size(on: nil, preferred: .init(width: 2000, height: 2000)) == full)
        let laptop = CGSize(width: 1512, height: 982)
        precondition(HermesChatLayout.size(on: laptop, preferred: full) == .init(width: 960, height: 785))
        let small = CGSize(width: 800, height: 600)
        precondition(HermesChatLayout.size(on: small, preferred: full) == .init(width: 752, height: 480))
        precondition(HermesChatLayout.size(on: small, preferred: .init(width: 640, height: 540))
                     == .init(width: 640, height: 480))
        precondition(HermesChatLayout.edgeInset + HermesChatLayout.composerInset == 12)

        let compact = HermesChatLayout.pickerSize(expanded: full, header: 32, bottomClearance: 0)
        precondition(compact == CGSize(width: full.width, height: 48))
        precondition(HermesChatLayout.pickerSize(expanded: .init(width: 600, height: 440),
                                                 header: 24, bottomClearance: 10) == .init(width: 600, height: 50))

        // A 692 pt chat uses symmetric 42 pt insets to keep the avatars centered during reconnects.
        let width: CGFloat = 608
        precondition(HermesChatLayout.botSlotWidth(count: 0, available: 0).isFinite)
        precondition(HermesChatLayout.botSlotWidth(count: 1, available: width) == 86)
        precondition(HermesChatLayout.botSlotWidth(count: 3, available: width) == 86)
        precondition(HermesChatLayout.botSlotWidth(count: 8, available: width) == 76)
        precondition(HermesChatLayout.botSlotWidth(count: 9, available: width) == 67)
        precondition(HermesChatLayout.botSlotWidth(count: 12, available: width) == 67)
        precondition(HermesChatLayout.botSlotWidth(count: 10, available: 502) == 71)
        precondition(HermesChatLayout.botSlotWidth(count: 8, available: 400) == 66)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 86_400)
        precondition(HermesChatLayout.separates(date, from: nil))
        precondition(HermesChatLayout.separates(date, from: date - 20, calendar: calendar))
        precondition(!HermesChatLayout.separates(date + 30, from: date, calendar: calendar))
        precondition(!HermesChatLayout.separates(date + 900, from: date, calendar: calendar))
        precondition(HermesChatLayout.canGroup(date, date + 599, calendar: calendar))
        precondition(!HermesChatLayout.canGroup(date, date + 600, calendar: calendar))
        precondition(!HermesChatLayout.canGroup(date - 1, date, calendar: calendar))
        precondition(!HermesChatLayout.canGroup(date + 1, date, calendar: calendar))
        precondition(!HermesChatLayout.canGroup(nil, date, calendar: calendar))
    }
}
