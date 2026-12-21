import AppKit
import SwiftUI

/// Keep the original in memory. Previewing never writes the image to Downloads
/// or asks the gateway (or a third-party web server) for a second copy.
@MainActor @Observable
final class HermesImagePreview: NSObject, NSWindowDelegate {
    private(set) var panel: NSPanel?
    @ObservationIgnored private weak var owner: NSWindow?

    private let present: @MainActor (NSPanel) -> Void

    init(present: @escaping @MainActor (NSPanel) -> Void = { $0.makeKeyAndOrderFront(nil) }) {
        self.present = present
        super.init()
    }

    var isActive: Bool { panel != nil }

    @discardableResult
    func show(_ asset: HermesImageAsset, album: [HermesImageAsset] = [], index: Int = 0) -> Bool {
        let owner = self.owner ?? NSApp.keyWindow
        guard let image = NSImage(data: asset.data), image.isValid,
              image.size.width > 0, image.size.height > 0 else { return false }
        if panel != nil { dismiss() }
        let window = PreviewPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.title = asset.filename
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .windowBackgroundColor
        window.delegate = self
        if owner?.sharingType == NSWindow.SharingType.none { window.sharingType = .none }
        let screen = owner?.screen ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
        let pixels = asset.pixelSize
        let fit = min(1 / (screen?.backingScaleFactor ?? 1),
                      min(960, frame.width * 0.78) / pixels.width,
                      min(720, frame.height * 0.74 - PreviewPanel.toolbarHeight) / pixels.height)
        window.contentMinSize = NSSize(width: 380, height: 220)
        window.setContentSize(NSSize(width: max(420, ceil(pixels.width * fit)),
                                     height: max(260, ceil(pixels.height * fit) + PreviewPanel.toolbarHeight)))
        window.setFrameOrigin(CGPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        if album.count > 1, album.indices.contains(index) {
            window.album = album
            window.index = index
        }
        window.display(image, pixels: pixels, asset: asset)
        self.owner = owner
        panel = window
        present(window)
        return true
    }

    func dismiss() {
        // Leaving Chat or locking the screen must not reactivate the old notch.
        owner = nil
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        panel = nil
        defer { owner = nil }
        guard let owner, owner.isVisible, NSApp.isActive,
              NSApp.keyWindow == nil || NSApp.keyWindow === window else { return }
        owner.makeKey()
    }
}

private final class PreviewPanel: NSPanel {
    static let toolbarHeight: CGFloat = 46
    private weak var canvas: HermesPreviewCanvas?
    var album: [HermesImageAsset] = []
    var index = 0

    private func stepPhoto(_ delta: Int) {
        let next = index + delta
        guard album.indices.contains(next), let image = NSImage(data: album[next].data), image.isValid else { return }
        index = next
        contentView?.subviews.forEach { $0.removeFromSuperview() }
        display(image, pixels: album[next].pixelSize, asset: album[next])
    }

    func display(_ image: NSImage, pixels: CGSize, asset: HermesImageAsset) {
        guard let contentView else { return }
        if !album.isEmpty { title = "\(index + 1) / \(album.count)   \(asset.filename)" }
        let canvas = HermesPreviewCanvas(frame: contentView.bounds.divided(
            atDistance: Self.toolbarHeight, from: .minYEdge).remainder)
        self.canvas = canvas
        canvas.autoresizingMask = [.width, .height]
        contentView.addSubview(canvas)
        canvas.display(image, pixels: pixels)
        let controls = NSHostingView(rootView: PreviewToolbar(canvas: canvas, asset: asset))
        controls.sizingOptions = []
        controls.frame = CGRect(x: 0, y: 0, width: contentView.bounds.width, height: Self.toolbarHeight)
        controls.autoresizingMask = [.width]
        contentView.addSubview(controls)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        if flags.isEmpty, !album.isEmpty, event.keyCode == 123 || event.keyCode == 124 {
            stepPhoto(event.keyCode == 123 ? -1 : 1)
            return true
        }
        if flags == .command, let canvas {
            switch event.charactersIgnoringModifiers {
            case "=", "+": canvas.step(up: true)
            case "-": canvas.step(up: false)
            case "0": canvas.fit()
            case "1": canvas.zoom(to: 1)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            close()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// When the magnified document is smaller than the viewport, keep it centered
/// independently along each axis. On larger axes, preserve normal scrolling.
private final class PreviewClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = doc.frame.midX - rect.width / 2 }
        if rect.height > doc.frame.height { rect.origin.y = doc.frame.midY - rect.height / 2 }
        return rect
    }
}

/// NSImageView normally tracks a click for dragging the file out of the
/// window. Here a drag should pan the magnified picture instead.
private final class PreviewPhoto: NSImageView {
    private var grab: NSPoint?

    // Confine the transparency grid to the image. Opaque pixels cover it,
    // and the surrounding canvas stays black when the picture is fitted.
    private static let grid = NSColor(patternImage: NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
        NSColor(white: 0.23, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.32, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 10, height: 10).fill()
        NSRect(x: 10, y: 10, width: 10, height: 10).fill()
        return true
    })

    override func draw(_ dirtyRect: NSRect) {
        Self.grid.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let canvas = enclosingScrollView as? HermesPreviewCanvas {
            grab = nil
            canvas.toggleZoom(at: canvas.contentView.convert(event.locationInWindow, from: nil))
        } else {
            grab = convert(event.locationInWindow, from: nil)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab, let clip = enclosingScrollView?.contentView else { return }
        let point = convert(event.locationInWindow, from: nil)
        let desired = clip.bounds.offsetBy(dx: grab.x - point.x, dy: grab.y - point.y)
        clip.scroll(to: clip.constrainBoundsRect(desired).origin)
    }

    override func mouseUp(with event: NSEvent) { grab = nil }
}

/// One document unit per pixel. AppKit handles both panning and magnification.
/// A 100% zoom maps each image pixel to one physical display pixel, even on Retina.
final class HermesPreviewCanvas: NSScrollView, ObservableObject {
    @Published private(set) var scale: CGFloat = 1
    private var fitting = true
    private var backing: CGFloat { window?.backingScaleFactor ?? 1 }
    private var fitScale: CGFloat {
        guard let doc = documentView, !doc.frame.isEmpty else { return 1 }
        let viewport = contentView.frame.size
        return min(1, backing * viewport.width / doc.frame.width, backing * viewport.height / doc.frame.height)
    }

    func display(_ image: NSImage, pixels: CGSize) {
        contentView = PreviewClip(frame: bounds)
        drawsBackground = true
        backgroundColor = .black
        allowsMagnification = true
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        let photo = PreviewPhoto(frame: CGRect(origin: .zero, size: pixels))
        photo.imageScaling = .scaleProportionallyUpOrDown
        photo.animates = true
        photo.image = image
        photo.setAccessibilityLabel(window?.title)
        documentView = photo
        fit()
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        let current = magnification * backing
        if documentView != nil, abs(current - scale) > 0.00001 { scale = current }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fitting, documentView != nil, !bounds.isEmpty { fit() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard documentView != nil else { return }
        if fitting { fit() } else { zoom(to: scale) }
    }

    func fit() {
        fitting = true
        setScale(fitScale, at: nil)
    }

    func zoom(to requested: CGFloat, at point: NSPoint? = nil) {
        fitting = false
        setScale(requested, at: point)
    }

    private func setScale(_ requested: CGFloat, at point: NSPoint?) {
        let viewport = contentView.bounds
        let center = point ?? NSPoint(x: viewport.midX, y: viewport.midY)
        minMagnification = min(0.05, fitScale / 4) / backing
        maxMagnification = 12 / backing
        let target = min(maxMagnification, max(minMagnification, requested / backing))
        setMagnification(target, centeredAt: center)
        contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
        reflectScrolledClipView(contentView)
    }

    func step(up: Bool) {
        zoom(to: scale * (up ? 1.25 : 0.8))
    }

    fileprivate func toggleZoom(at point: NSPoint) {
        if abs(scale - fitScale) < 0.001 {
            zoom(to: fitScale < 0.99 ? 1 : 2, at: point)
        } else {
            fit()
        }
    }

    override func magnify(with event: NSEvent) {
        fitting = false
        super.magnify(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        // Trackpad scrolling pans, a mouse wheel or Command-scroll zooms.
        guard event.scrollingDeltaY != 0,
              !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) else {
            return super.scrollWheel(with: event)
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.16)
        zoom(to: scale * exp(max(-0.5, min(0.5, delta))),
             at: contentView.convert(event.locationInWindow, from: nil))
    }
}

private struct PreviewToolbar: View {
    @ObservedObject var canvas: HermesPreviewCanvas
    let asset: HermesImageAsset
    @State private var commands = HermesImageCommands()

    var body: some View {
        HStack(spacing: 6) {
            Button { canvas.step(up: false) } label: {
                Image(systemName: "minus.magnifyingglass").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .help("Zoom out").accessibilityLabel("Zoom out")
            Button { canvas.zoom(to: 1) } label: {
                Text(canvas.scale, format: .percent.precision(.fractionLength(0...1)))
                    .monospacedDigit().font(.system(size: 12, weight: .medium))
                    .frame(minWidth: 58, minHeight: 26)
                    .background(Color(white: 0.23), in: RoundedRectangle(cornerRadius: 7))
            }
            .help("Actual pixels").accessibilityLabel("Actual pixels")
            Button { canvas.step(up: true) } label: {
                Image(systemName: "plus.magnifyingglass").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .help("Zoom in").accessibilityLabel("Zoom in")
            Divider().frame(height: 16).padding(.horizontal, 5)
            Button { canvas.fit() } label: {
                Label("Fit to window", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12, weight: .medium))
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .help("Fit to window")
            Spacer(minLength: 3)
            HermesImageActions(asset: asset, commands: commands, inPreview: true)
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .font(.system(size: 15, weight: .medium))
        .environment(\.colorScheme, .dark)
    }
}

@MainActor @Observable
final class HermesImageCommands {
    enum Receipt {
        case copied, saved, copyFailed, downloadFailed, previewFailed

        var label: Text {
            switch self {
            case .copied: Text("Copied")
            case .saved: Text("Saved to Downloads")
            case .copyFailed: Text("Copy failed")
            case .downloadFailed: Text("Could not save image")
            case .previewFailed: Text("Could not preview image")
            }
        }

        var failed: Bool { self != .copied && self != .saved }
    }

    private(set) var saving = false
    private(set) var receipt: Receipt?
    @ObservationIgnored private var dismissal: Task<Void, Never>?

    func report(_ result: Receipt) {
        dismissal?.cancel()
        receipt = result
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.receipt = nil
        }
    }

    func open(_ asset: HermesImageAsset, in preview: HermesImagePreview) {
        if !preview.show(asset) { report(.previewFailed) }
    }

    func copy(_ asset: HermesImageAsset) {
        report(asset.copy() ? .copied : .copyFailed)
    }

    func download(_ asset: HermesImageAsset) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await asset.download()
                report(.saved)
            } catch {
                report(.downloadFailed)
            }
        }
    }
}

struct HermesImageMenu: View {
    let asset: HermesImageAsset
    let commands: HermesImageCommands
    let preview: HermesImagePreview

    var body: some View {
        Button("Preview image", systemImage: "eye") { commands.open(asset, in: preview) }
        Button("Copy image", systemImage: "doc.on.doc") { commands.copy(asset) }
        Button("Download image", systemImage: "arrow.down.to.line") { commands.download(asset) }
            .disabled(commands.saving)
    }
}

struct HermesImageActions: View {
    let asset: HermesImageAsset
    let commands: HermesImageCommands
    var inPreview = false

    var body: some View {
        HStack(spacing: 2) {
            if let result = commands.receipt {
                result.label.font(.caption.weight(.medium))
                    .foregroundStyle(result.failed ? Color.orange : .white)
                    .lineLimit(1)
                    .padding(.leading, 6)
            }
            Button { commands.copy(asset) } label: {
                Image(systemName: commands.receipt == .copied ? "checkmark" : "doc.on.doc")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .keyboardShortcut(inPreview ? KeyboardShortcut("c", modifiers: .command) : nil)
            .help("Copy image")
            .accessibilityLabel("Copy image")
            Button { commands.download(asset) } label: {
                Image(systemName: commands.receipt == .saved ? "checkmark" : "arrow.down.to.line")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .disabled(commands.saving)
            .help("Download image")
            .accessibilityLabel("Download image")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }
}
