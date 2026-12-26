import CoreGraphics
import Foundation

struct NotchHitRegion {
    let frame: CGRect
    let protectedWidth: CGFloat

    static func acceptsPointer(at point: CGPoint, visible: CGRect, clipped: Bool, dragging: Bool) -> Bool {
        // Hover has a small tolerance. A drag must actually reach the surface.
        guard !visible.isEmpty else { return false }
        if dragging { return visible.contains(point) }
        return visible.insetBy(dx: clipped ? 0 : -2, dy: -4).contains(point)
    }

    // Keep the centre reachable even when the menu bar occupies both wings.
    func visible(at pointer: CGPoint, edges: [CGFloat]) -> CGRect {
        guard frame.insetBy(dx: -28, dy: -12).contains(pointer) else { return frame }
        var left = frame.minX
        var right = frame.maxX
        let half = min(frame.width, protectedWidth) / 2
        for index in stride(from: 0, to: edges.count - 1, by: 2) {
            let start = edges[index]
            let end = edges[index + 1]
            guard start < frame.maxX, end > frame.minX,
                  pointer.x >= start - 12, pointer.x <= end + 12 else { continue }
            if pointer.x < frame.midX - half {
                left = max(left, min(end + 3, frame.midX - half))
            } else if pointer.x > frame.midX + half {
                right = min(right, max(start - 3, frame.midX + half))
            }
        }
        return CGRect(x: left, y: frame.minY, width: right - left, height: frame.height)
    }
}
