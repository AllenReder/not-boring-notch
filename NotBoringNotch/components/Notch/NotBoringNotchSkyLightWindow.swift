//
//  NotBoringNotchSkyLightWindow.swift
//  NotBoringNotch
//
//  Created by Alexander on 2025-10-20.
//

import Cocoa
import SkyLightWindow
import Defaults
import Combine
import SwiftUI

extension SkyLightOperator {
    func undelegateWindow(_ window: NSWindow) {
        typealias F_SLSRemoveWindowsFromSpaces = @convention(c) (Int32, CFArray, CFArray) -> Int32
        
        let handler = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW)
        guard let SLSRemoveWindowsFromSpaces = unsafeBitCast(
            dlsym(handler, "SLSRemoveWindowsFromSpaces"),
            to: F_SLSRemoveWindowsFromSpaces?.self
        ) else {
            return
        }
        
        // Remove the window from the SkyLight space
        _ = SLSRemoveWindowsFromSpaces(
            connection,
            [window.windowNumber] as CFArray,
            [space] as CFArray
        )
    }
}

class NotBoringNotchSkyLightWindow: NSPanel {
    private var isSkyLightEnabled: Bool = false
    private weak var model: NotchViewModel?
    private var surface: CGSize = .zero
    private var monitors: [Any] = []
    private var menuEdges: [CGFloat] = []
    private var checkingMenu = false
    private var lastCheck = Date.distantPast
    private var menuScreen: CGRect?

    func trackSurface(of model: NotchViewModel) {
        self.model = model
        model.surfaceChanged = { [weak self] size in
            self?.surface = size
            DispatchQueue.main.async { self?.refreshPointer() }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.refreshPointer()
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            // Deliver the final hover exit before making the panel transparent to clicks.
            DispatchQueue.main.async { self?.refreshPointer() }
            return event
        }) { monitors.append(local) }
    }

    override func close() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let model { model.coordinator.dismissKeyboard(on: model) }
        model?.surfaceChanged = nil
        model?.menuInsets = EdgeInsets()
        super.close()
    }

    func refreshPointer() {
        guard let model, surface.width > 0, surface.height > 0 else {
            ignoresMouseEvents = true
            return
        }
        let point = NSEvent.mouseLocation
        let dragging = NSEvent.pressedMouseButtons & 1 != 0
        let bounds = CGRect(x: frame.midX - surface.width / 2, y: frame.maxY - surface.height,
                            width: surface.width, height: surface.height)
        var visible = bounds
        if #available(macOS 27, *), model.notchState == .closed, !dragging,
           bounds.insetBy(dx: -96, dy: -60).contains(point), Defaults[.avoidMenuItems],
           let screen, let primary = NSScreen.screens.first {
            let display = CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
                                 width: screen.frame.width, height: screen.frame.height)
            if menuScreen != display {
                menuScreen = display
                menuEdges = []
                lastCheck = .distantPast
            }
            if !checkingMenu && Date().timeIntervalSince(lastCheck) > 0.8 {
                checkingMenu = true
                Task { [weak self] in
                    let edges = await XPCHelperClient.shared.menuItemEdges(display: display)
                    guard let self else { return }
                    self.checkingMenu = false
                    guard self.menuScreen == display else { return }
                    self.lastCheck = Date()
                    self.menuEdges = edges
                    self.refreshPointer()
                }
            }
            let region = NotchHitRegion(frame: bounds, protectedWidth: screen.safeAreaInsets.top > 0 ? model.closedNotchGap : 36)
            visible = region.visible(at: point, edges: menuEdges)
        }
        let insets = EdgeInsets(top: 0, leading: visible.minX - bounds.minX,
                                bottom: 0, trailing: bounds.maxX - visible.maxX)
        if model.menuInsets != insets { model.menuInsets = insets }
        // DragDetector opens the shelf for nearby content drags. Making the whole
        // backing panel interactive here would steal drops from windows underneath.
        let ignore = model.presentingChatPanel || !NotchHitRegion.acceptsPointer(
            at: point, visible: visible, clipped: visible != bounds, dragging: dragging
        )
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
    }

    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: backing,
            defer: flag
        )
        
        configureWindow()
        setupObservers()
    }
    
    private func configureWindow() {
        // Wait for SwiftUI to report the first surface before accepting events.
        ignoresMouseEvents = true
        isFloatingPanel = true
        isOpaque = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        isMovable = false
        level = .mainMenu + 3
        hasShadow = false
        isReleasedWhenClosed = false
        
        // Force dark appearance regardless of system setting
        appearance = NSAppearance(named: .darkAqua)
        
        collectionBehavior = [
            .fullScreenAuxiliary,
            .stationary,
            .canJoinAllSpaces,
            .ignoresCycle,
        ]
        
        // Apply initial sharing type setting
        updateSharingType()
    }
    
    private func setupObservers() {
        // Listen for changes to the hideFromScreenRecording setting
        Defaults.publisher(.hideFromScreenRecording)
            .sink { [weak self] _ in
                self?.updateSharingType()
            }
            .store(in: &observers)
    }
    
    private func updateSharingType() {
        if Defaults[.hideFromScreenRecording] {
            sharingType = .none
        } else {
            sharingType = .readWrite
        }
    }
    
    func enableSkyLight() {
        if !isSkyLightEnabled {
            SkyLightOperator.shared.delegateWindow(self)
            isSkyLightEnabled = true
        }
    }
    
    func disableSkyLight() {
        if isSkyLightEnabled {
            SkyLightOperator.shared.undelegateWindow(self)
            isSkyLightEnabled = false
        }
    }
    
    private var observers: Set<AnyCancellable> = []
    
    /// Answering yes for every state would let a click on the notch take the keyboard from the app
    /// the user is working in.
    override var canBecomeKey: Bool {
        guard let model, let visit = model.coordinator.tabs.keyboard else { return false }
        return model.owns(visit)
    }
    override var canBecomeMain: Bool { false }
}
