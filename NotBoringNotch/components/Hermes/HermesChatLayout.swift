import Foundation

enum HermesChatLayout {
    static let maximum = CGSize(width: 760, height: 680)

    /// Keep the notch anchored to the top and leave room for the desktop below it.
    static func size(on screen: CGSize?) -> CGSize {
        guard let screen, screen.width > 0, screen.height > 0 else { return maximum }
        return CGSize(width: min(maximum.width, floor(screen.width * 0.94)),
                      height: min(maximum.height, floor(screen.height * 0.8)))
    }

    static func separates(_ date: Date, from previous: Date?, calendar: Calendar = .current) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(date, inSameDayAs: previous) || date.timeIntervalSince(previous) >= 900
    }
}
