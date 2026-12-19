// SOURCES: NotBoringNotch/models/ReminderDate.swift
import Foundation

@main
struct ReminderDateTests {
    static func main() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let day = DateComponents(timeZone: utc, year: 2026, month: 3, day: 8)
        for zone in ["America/Los_Angeles", "Asia/Singapore", "Pacific/Kiritimati"] {
            var local = Calendar(identifier: .gregorian)
            local.timeZone = TimeZone(identifier: zone)!
            let date = day.reminderDate(in: local, fallbackTimeZone: utc)!
            precondition(local.component(.day, from: date) == 8 && local.component(.hour, from: date) == 0)
            var timed = day
            timed.hour = 0
            timed.minute = 30
            let instant = timed.reminderDate(in: local, fallbackTimeZone: local.timeZone)
            precondition(instant == ISO8601DateFormatter().date(from: "2026-03-08T00:30:00Z"))
            timed.timeZone = nil
            precondition(timed.reminderDate(in: local, fallbackTimeZone: utc) == instant)
        }
    }
}
