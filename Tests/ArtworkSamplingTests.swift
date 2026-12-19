// SOURCES: NotBoringNotch/extensions/NSImage+Extensions.swift NotBoringNotch/models/TintLegibility.swift
import AppKit

@main
struct ArtworkSamplingTests {
    static func main() async {
        for (width, height) in [(2048, 2048), (1, 4096), (4096, 1), (8, 8)] {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = NSImage(cgImage: context.makeImage()!, size: .zero)
            let color: NSColor? = await withCheckedContinuation { continuation in
                image.averageColor { continuation.resume(returning: $0) }
            }
            guard let rgb = color?.usingColorSpace(.sRGB) else { fatalError("No sampled color") }
            precondition(rgb.redComponent > 0.9 && rgb.greenComponent < 0.1 && rgb.blueComponent < 0.1)
        }
    }
}
