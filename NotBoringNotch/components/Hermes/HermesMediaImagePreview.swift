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
    func show(_ asset: HermesImageAsset) -> Bool {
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
        let frame = owner?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
        let maxSize = CGSize(width: frame.width * 0.86, height: frame.height * 0.80)
        let fit = min(1, maxSize.width / image.size.width, maxSize.height / image.size.height)
        window.contentMinSize = NSSize(width: 360, height: 220)
        window.setContentSize(NSSize(width: max(420, image.size.width * fit),
                                     height: max(260, image.size.height * fit + 46)))
        window.setFrameOrigin(CGPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        window.contentView = NSHostingView(rootView: PreviewContent(image: image, asset: asset))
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
    override func cancelOperation(_ sender: Any?) { close() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            close()
        } else {
            super.keyDown(with: event)
        }
    }
}

private struct PreviewContent: View {
    let image: NSImage
    let asset: HermesImageAsset
    @State private var commands = HermesImageCommands()
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { bounds in
                let fit = min(1, bounds.size.width / image.size.width, bounds.size.height / image.size.height)
                let scale = fit * min(12, max(0.25, zoom * pinch))
                ScrollView([.horizontal, .vertical]) {
                    PreviewImage(image: image)
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .onTapGesture(count: 2) { zoom = zoom == 1 ? min(12, max(2, 1 / fit)) : 1 }
                }
                .defaultScrollAnchor(.center)
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in
                    state = value.magnification
                }.onEnded { value in
                    zoom = min(12, max(0.25, zoom * value.magnification))
                })
            }
            .background(.black)
            HStack(spacing: 14) {
                Button { zoom = max(0.25, zoom / 1.5) } label: {
                    Label("Zoom out", systemImage: "minus.magnifyingglass")
                }
                .disabled(zoom <= 0.25)
                .help("Zoom out")
                Button { zoom = 1 } label: {
                    Label("Fit to window", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .help("Fit to window")
                Button { zoom = min(12, zoom * 1.5) } label: {
                    Label("Zoom in", systemImage: "plus.magnifyingglass")
                }
                .disabled(zoom >= 12)
                .help("Zoom in")
                Spacer()
                HermesImageActions(asset: asset, commands: commands, inPreview: true)
            }
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .medium))
            .padding(.horizontal, 16)
            .frame(height: 46)
        }
        .environment(\.colorScheme, .dark)
    }
}

/// AppKit also plays animated image formats and respects orientation metadata.
private struct PreviewImage: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.image = image
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {}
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
