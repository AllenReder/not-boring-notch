import Foundation

enum HermesChatLayout {
    static let maximum = CGSize(width: 760, height: 680)

    // The outer panel supplies all three insets around the bottom of the composer.
    static let edgeInset: CGFloat = 8

    static func composerRadius(outerRadius: CGFloat) -> CGFloat {
        max(0, outerRadius - edgeInset)
    }

    /// Keep the notch anchored to the top and leave room for the desktop below it.
    static func size(on screen: CGSize?) -> CGSize {
        guard let screen, screen.width > 0, screen.height > 0 else { return maximum }
        return CGSize(width: min(maximum.width, floor(screen.width * 0.94)),
                      height: min(maximum.height, floor(screen.height * 0.8)))
    }

    /// Bound the distance between avatar centers. A short list stays together
    /// and a long list scrolls before labels and tap targets get too narrow.
    static func botSlotWidth(count: Int, available: CGFloat) -> CGFloat {
        min(86, max(66, floor(available / CGFloat(max(1, count)))))
    }

    static func separates(_ date: Date, from previous: Date?, calendar: Calendar = .current) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(date, inSameDayAs: previous) || date.timeIntervalSince(previous) >= 900
    }
}
