import AppKit
import SwiftUI

/// Launcher and Chat share the same key window. Moving between them must not give
/// the keyboard back to the previous app in the middle of the transition.
struct KeyboardNotchTab: ViewModifier {
    let visit: NotchViewCoordinator.KeyboardVisit
    private var isChat: Bool { visit.tab == .chat }
    var isLaunching = false
    var onFocus: () -> Void = {}
    @EnvironmentObject private var vm: NotchViewModel
    @ObservedObject private var coordinator = NotchViewCoordinator.shared
    @State private var window: NSWindow?

    func body(content: Content) -> some View {
        content
            .onExitCommand { if vm.owns(visit) { vm.close() } }
            .background(WindowReader { attached in
                guard vm.owns(visit), window !== attached else { return }
                window = attached
                if !NSApp.isActive { NSApp.activate() }
                guard vm.owns(visit) else { return }
                if !attached.isKeyWindow { attached.makeKey() }
                guard vm.owns(visit) else { return }
                if isChat { if MausBotStore.shared.provider == .mausBot { MausBotStore.shared.setVisible(true, focused: attached.isKeyWindow) } else { HermesChatStore.shared.setVisible(true, focused: attached.isKeyWindow) } }
                onFocus()
            })
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
                guard isChat, vm.owns(visit), let active = $0.object as? NSWindow,
                      active === window, active.isKeyWindow else { return }
                if MausBotStore.shared.provider == .mausBot { MausBotStore.shared.setFocused(true) } else { HermesChatStore.shared.setFocused(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                guard isChat, vm.owns(visit), window?.isKeyWindow == true else { return }
                if MausBotStore.shared.provider == .mausBot { MausBotStore.shared.setFocused(true) } else { HermesChatStore.shared.setFocused(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
                guard let resigning = $0.object as? NSWindow, resigning === window,
                      !resigning.isKeyWindow else { return }
                closeIfUnfocused()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                guard !NSApp.isActive else { return }
                closeIfUnfocused()
            }
            .onDisappear {
                guard !isLaunching, NSApp.isActive, let window, coordinator.tabs.keyboard?.host == nil,
                      NSApp.keyWindow == nil || NSApp.keyWindow === window else { return }
                NSApp.deactivate()
            }
    }

    private func closeIfUnfocused() {
        // A hovered panel, sheet or picker can keep Chat mounted without the keyboard.
        guard vm.owns(visit) else { return }
        if isChat { if MausBotStore.shared.provider == .mausBot { MausBotStore.shared.setFocused(false) } else { HermesChatStore.shared.setFocused(false) } }
        guard !vm.isMouseHovering(),
              NSApp.modalWindow == nil, window?.attachedSheet == nil,
              !isChat || (!vm.presentingChatPanel && !HermesVoiceRecorder.requestingPermission && !MausRecorder.requestingPermission) else { return }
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
