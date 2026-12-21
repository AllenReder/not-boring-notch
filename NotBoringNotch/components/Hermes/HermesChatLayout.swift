import Foundation

enum HermesChatLayout {
    static let defaultSize = CGSize(width: 760, height: 680)
    static let widthRange: ClosedRange<CGFloat> = 640...960
    static let heightRange: ClosedRange<CGFloat> = 500...840
    static let maximum = CGSize(width: widthRange.upperBound, height: heightRange.upperBound)

    // The macOS composer sits 12 points from the notch on all three sides.
    static let edgeInset: CGFloat = 8
    static let composerInset: CGFloat = 12 - edgeInset

    /// Keep the notch anchored to the top and leave room for the desktop below it.
    static func size(on screen: CGSize?, preferred: CGSize = defaultSize) -> CGSize {
        let width = min(maximum.width, max(widthRange.lowerBound, preferred.width))
        let height = min(maximum.height, max(heightRange.lowerBound, preferred.height))
        guard let screen, screen.width > 0, screen.height > 0 else { return CGSize(width: width, height: height) }
        return CGSize(width: min(width, floor(screen.width * 0.94)),
                      height: min(height, floor(screen.height * 0.8)))
    }

    // Start at the last user turn. Proactive bot conversations without a
    // user message retain the two most recent entries, including a live reply.
    static func previewStart<Row>(in rows: [Row], hasLive: Bool, isUser: (Row) -> Bool) -> Int {
        rows.lastIndex(where: isUser) ?? max(0, rows.count - (hasLive ? 1 : 2))
    }

    // The view model caps the measured turn at the configured screen limit.
    static func previewHeight(controls: CGFloat, recent: CGFloat) -> CGFloat {
        ceil(controls + (recent > 0 ? recent + 6 : 125))
    }

    /// Leave only the top controls visible while the file picker owns the keyboard.
    /// No minimum chat height applies to this temporary state.
    static func pickerSize(expanded: CGSize, header: CGFloat, bottomClearance: CGFloat) -> CGSize {
        CGSize(width: expanded.width, height: min(expanded.height, header + 2 * edgeInset + bottomClearance))
    }

    /// Fit whole tabs before scrolling. A short list stays together and a long
    /// list scrolls before labels and tap targets get too narrow.
    static func botSlotWidth(count: Int, available: CGFloat) -> CGFloat {
        let minimum: CGFloat = 66
        let visible = max(1, min(CGFloat(count), floor(available / minimum)))
        return min(86, max(minimum, floor(available / visible)))
    }

    static func separates(_ date: Date, from previous: Date?, calendar: Calendar = .current) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(date, inSameDayAs: previous)
    }

    static func canGroup(_ first: Date?, _ second: Date?, calendar: Calendar = .current) -> Bool {
        guard let first, let second, (0..<600).contains(second.timeIntervalSince(first)) else { return false }
        return calendar.isDate(first, inSameDayAs: second)
    }
}

/// Window into either backend's loaded transcript. Live arrivals must not evict
/// the rows being read while the user is looking back.
struct HermesHistoryWindow {
    static let pageSize = 20
    private var pinnedStart: Int?

    func start(for count: Int) -> Int {
        let recent = max(0, count - Self.pageSize)
        return min(pinnedStart ?? recent, recent)
    }

    mutating func pin(start: Int) {
        pinnedStart = start
    }

    mutating func loadEarlier(before start: Int) {
        pinnedStart = max(0, start - Self.pageSize)
    }

    mutating func reset() {
        pinnedStart = nil
    }
}
