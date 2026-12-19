import AppKit
import SwiftUI

/// Launcher and Chat share the same key window. Moving between them must not give
/// the keyboard back to the previous app in the middle of the transition.
struct KeyboardNotchTab: ViewModifier {
    let tab: NotchViews
    var isLaunching = false
    var onFocus: () -> Void = {}
    @EnvironmentObject private var vm: NotchViewModel
    @ObservedObject private var coordinator = NotchViewCoordinator.shared
    @State private var window: NSWindow?

    func body(content: Content) -> some View {
        content
            .onExitCommand { vm.close() }
            .background(WindowReader { attached in
                guard coordinator.currentView == tab, vm.notchState == .open else { return }
                window = attached
                NSApp.activate()
                attached.makeKey()
                onFocus()
            })
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
                guard let resigning = $0.object as? NSWindow, resigning === window else { return }
                closeIfUnfocused()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                closeIfUnfocused()
            }
            .onDisappear {
                guard !isLaunching, !coordinator.currentView.usesKeyboard,
                      NSApp.keyWindow == nil || NSApp.keyWindow === window else { return }
                NSApp.deactivate()
            }
    }

    private func closeIfUnfocused() {
        guard vm.notchState == .open, coordinator.currentView == tab, !vm.isMouseHovering(),
              NSApp.modalWindow == nil, window?.attachedSheet == nil,
              tab != .chat || !HermesComposer.presentingPanel else { return }
        vm.close()
    }
}

private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { Reader(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Reader: NSView {
        private let onWindow: (NSWindow) -> Void

        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
