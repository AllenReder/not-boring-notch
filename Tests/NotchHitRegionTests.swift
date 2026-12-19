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
    }
}
