import Foundation

extension DateComponents {
    var isAllDayReminder: Bool {
        hour == nil && minute == nil && second == nil
    }

    func reminderDate(in calendar: Calendar, fallbackTimeZone: TimeZone?) -> Date? {
        var reminderCalendar = calendar
        if isAllDayReminder {
            reminderCalendar = Calendar(identifier: .gregorian)
            reminderCalendar.timeZone = calendar.timeZone
        }

        var components = self
        components.calendar = reminderCalendar

        if isAllDayReminder {
            components.timeZone = reminderCalendar.timeZone
            components.hour = 0
            components.minute = 0
            components.second = 0
        } else if components.timeZone == nil {
            components.timeZone = fallbackTimeZone ?? reminderCalendar.timeZone
        }

        return reminderCalendar.date(from: components)
    }
}
