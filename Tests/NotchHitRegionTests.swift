// SOURCES: NotBoringNotch/models/NotchHitRegion.swift
import CoreGraphics
import Foundation

@main
struct NotchHitRegionTests {
    static func main() {
        let frame = CGRect(x: -400, y: 80, width: 300, height: 30)
        let region = NotchHitRegion(frame: frame, protectedWidth: 160)
        let edges: [CGFloat] = [-420, -366, -140, -95]
        func visible(_ x: CGFloat, _ y: CGFloat = 90) -> CGRect {
            region.visible(at: CGPoint(x: x, y: y), edges: edges)
        }
        precondition(visible(-397).minX == -363 && visible(-397).maxX == -100)
        precondition(visible(-109).minX == -400 && visible(-109).maxX == -143)
        precondition(visible(-250) == frame && visible(-109, 60) == frame)
        precondition(region.visible(at: CGPoint(x: -125, y: 90), edges: []) == frame)
        precondition(region.visible(at: CGPoint(x: -125, y: 90), edges: [-205, -115]).maxX == -170)

        // The backing window reserves the largest chat size even when the notch is closed.
        let panel = CGRect(x: 480, y: 220, width: 960, height: 860)
        let closed = CGRect(x: 810, y: 1050, width: 300, height: 30)
        let shelf = CGRect(x: 640, y: 890, width: 640, height: 190)
        let calendar = CGPoint(x: 960, y: 540)
        func accepts(_ surface: CGRect, _ point: CGPoint, dragging: Bool = true) -> Bool {
            NotchHitRegion.acceptsPointer(at: point, visible: surface, clipped: false, dragging: dragging)
        }
        precondition(panel.contains(calendar))
        precondition(!accepts(closed, calendar) && !accepts(shelf, calendar))
        precondition(!accepts(.zero, .zero))
        precondition(accepts(closed, CGPoint(x: 960, y: 1060)))
        let file = CGPoint(x: 960, y: 960)
        precondition(!accepts(closed, file) && accepts(shelf, file))
        precondition(!accepts(shelf, CGPoint(x: 600, y: 960)))
        precondition(accepts(CGRect(x: 580, y: 400, width: 760, height: 680), calendar))

        let nearEdge = CGPoint(x: 809, y: 1060)
        precondition(accepts(closed, nearEdge, dragging: false) && !accepts(closed, nearEdge))
        precondition(!NotchHitRegion.acceptsPointer(at: CGPoint(x: -364, y: 90),
                                                   visible: visible(-397), clipped: true, dragging: false))
    }
}
