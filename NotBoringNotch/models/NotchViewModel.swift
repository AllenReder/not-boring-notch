//
//  NotchViewModel.swift
//  NotBoringNotch
//
//  Created by Harsh Vardhan  Goswami  on 04/08/24.
//

import Combine
import Defaults
import SwiftUI

class NotchViewModel: NSObject, ObservableObject, ChatExpansionTarget {
    @ObservedObject var coordinator = NotchViewCoordinator.shared
    @ObservedObject var detector = FullscreenMediaDetector.shared

    let animationLibrary: NotchAnimations = .init()
    let animation: Animation?

    var surfaceChanged: ((CGSize) -> Void)?
    @Published var menuInsets = EdgeInsets()
    @Published private(set) var notchState: NotchState = .closed

    @Published var dragDetectorTargeting: Bool = false
    @Published var generalDropTargeting: Bool = false
    @Published var dropZoneTargeting: Bool = false
    @Published var dropEvent: Bool = false
    @Published var anyDropZoneTargeting: Bool = false
    var cancellables: Set<AnyCancellable> = []
    
    @Published var hideOnClosed: Bool = true

    @Published var edgeAutoOpenActive: Bool = false
    @Published var isHoveringCalendar: Bool = false
    @Published var isBatteryPopoverActive: Bool = false

    @Published var screenUUID: String?

    @Published var closedNotchSize: CGSize = getClosedNotchSize()
    /// The middle of the closed notch that content keeps out of: the camera housing and a margin.
    @Published var closedNotchGap: CGFloat = getClosedNotchGap()

    var currentView: NotchViews { coordinator.tabs.tab(on: self) }

    func owns(_ visit: NotchViewCoordinator.KeyboardVisit) -> Bool {
        notchState == .open && !coordinator.screenLocked && coordinator.tabs.owns(visit, on: self)
    }

    // Launcher and Inbox can occupy different screens at the same time.
    @Published private var measuredContent: (tab: NotchViews, height: CGFloat)?
    func measure(_ height: CGFloat, for tab: NotchViews) {
        guard notchState == .open, currentView == tab else { return }
        measuredContent = (tab, height)
    }

    let attachmentPicker = HermesAttachmentPicker()
    let imagePreview = HermesImagePreview()
    var presentingChatPanel: Bool {
        notchState == .open && currentView == .chat && (attachmentPicker.isActive || imagePreview.isActive)
    }

    @Published private(set) var chatExpanded = false
    @Published private var previewHeight: CGFloat = 300

    private var previewSession: String?
    private var previewRevision: String?
    private var sentDuringVisit = false

    func resetChatPreview() {
        previewRevision = nil
        sentDuringVisit = false
        // Reuse the measured height on rapid reopens instead of springing to
        // a placeholder and immediately changing the target again.
        if chatExpanded { chatExpanded = false }
    }

    func expandChat() {
        guard notchState == .open, currentView == .chat, !presentingChatPanel, !chatExpanded else { return }
        chatExpanded = true
    }

    func measureChat(_ layout: ChatPreviewMetrics) {
        guard notchState == .open, currentView == .chat, !chatExpanded, !presentingChatPanel,
              let height = layout.height else { return }
        if previewSession != layout.session {
            previewSession = layout.session
            sentDuringVisit = false
        } else if let previous = previewRevision, let revision = layout.sendRevision, previous != revision {
            sentDuringVisit = true
        }
        previewRevision = layout.sendRevision
        let target = min(chatLimit.height, sentDuringVisit ? max(previewHeight, height) : height)
        if target != previewHeight { previewHeight = target }
    }

    var chatLimit: CGSize {
        HermesChatLayout.size(on: getScreenFrame(screenUUID)?.size, preferred: HermesAppearance.shared.preferredSize)
    }

    var chatSize: CGSize {
        let limit = chatLimit
        return CGSize(width: limit.width, height: chatExpanded ? limit.height : min(limit.height, previewHeight))
    }

    var bottomClearance: CGFloat { effectiveClosedNotchHeight == 0 ? 10 : 0 }

    /// The surface the notch is drawing: the closed notch, or the size the open tab asks for.
    /// Derived, so the open state and the tab can never disagree about it.
    var notchSize: CGSize {
        guard notchState == .open else { return closedNotchSize }
        if currentView == .chat {
            guard presentingChatPanel else { return chatSize }
            return HermesChatLayout.pickerSize(expanded: chatSize, header: notchHeaderHeight,
                                               bottomClearance: bottomClearance)
        }
        let declared = currentView.expandedSize
        // A tab that knows how tall what it is showing is asks for that instead of the whole
        // surface: the header and the padding below the content are the notch's, not the tab's.
        guard let content = measuredContent, content.tab == currentView else { return declared }
        let height = notchHeaderHeight + content.height + openNotchBottomPadding
        // Never taller than the tab declared: that height is what the window was sized for.
        return CGSize(width: declared.width, height: min(height, declared.height))
    }

    /// The strip above a tab's content, which carries the tab bar.
    var notchHeaderHeight: CGFloat { max(24, effectiveClosedNotchHeight) }
    
    let webcamManager = WebcamManager.shared
    @Published var isCameraExpanded: Bool = false
    @Published var isRequestingAuthorization: Bool = false
    
    deinit {
        destroy()
    }

    func destroy() {
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }

    init(screenUUID: String? = nil) {
        animation = animationLibrary.animation

        super.init()
        
        self.screenUUID = screenUUID
        closedNotchSize = getClosedNotchSize(screenUUID: screenUUID)
        closedNotchGap = getClosedNotchGap(screenUUID: screenUUID)

        Publishers.CombineLatest3($dropZoneTargeting, $dragDetectorTargeting, $generalDropTargeting)
            .map { shelf, drag, general in
                shelf || drag || general
            }
            .assign(to: \.anyDropZoneTargeting, on: self)
            .store(in: &cancellables)
        
        setupDetectorObserver()
    }
    
    private func setupDetectorObserver() {
        // Publisher for the user’s fullscreen detection setting
        let enabledPublisher = Defaults
            .publisher(.hideNotchOption)
            .map(\.newValue)
            .map { $0 != .never }
            .removeDuplicates()

        // Publisher for the current screen UUID (non-nil, distinct)
        let screenPublisher = $screenUUID
            .compactMap { $0 }
            .removeDuplicates()

        // Publisher for fullscreen status dictionary
        let fullscreenStatusPublisher = detector.$fullscreenStatus
            .removeDuplicates()

        // Combine all three: screen UUID, fullscreen status, and enabled setting
        Publishers.CombineLatest3(screenPublisher, fullscreenStatusPublisher, enabledPublisher)
            .map { screenUUID, fullscreenStatus, enabled in
                let isFullscreen = fullscreenStatus[screenUUID] ?? false
                return enabled && isFullscreen
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] shouldHide in
                withAnimation(.smooth) {
                    self?.hideOnClosed = shouldHide
                }
            }
            .store(in: &cancellables)
    }

    // Computed property for effective notch height
    var effectiveClosedNotchHeight: CGFloat {
        let currentScreen = screenUUID.flatMap { NSScreen.screen(withUUID: $0) }
        let noNotchAndFullscreen = hideOnClosed && (currentScreen?.safeAreaInsets.top ?? 0 <= 0 || currentScreen == nil)
        return noNotchAndFullscreen ? 0 : closedNotchSize.height
    }

    var chinHeight: CGFloat {
        if !Defaults[.hideTitleBar] {
            return 0
        }

        guard let currentScreen = screenUUID.flatMap({ NSScreen.screen(withUUID: $0) }) else {
            return 0
        }

        if notchState == .open { return 0 }

        let menuBarHeight = currentScreen.frame.maxY - currentScreen.visibleFrame.maxY
        let currentHeight = effectiveClosedNotchHeight

        if currentHeight == 0 { return 0 }

        return max(0, menuBarHeight - currentHeight)
    }

    func toggleCameraPreview() {
        if isRequestingAuthorization {
            return
        }

        switch webcamManager.authorizationStatus {
        case .authorized:
            if webcamManager.isSessionRunning {
                webcamManager.stopSession()
                isCameraExpanded = false
            } else if webcamManager.cameraAvailable {
                webcamManager.startSession()
                isCameraExpanded = true
            } else {
                let alert = NSAlert()
                alert.messageText = String(localized: "Selected camera unavailable")
                alert.addButton(withTitle: String(localized: "Open Camera Settings"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                if alert.runModal() == .alertFirstButtonReturn {
                    SettingsWindowController.shared.showWindow()
                    NotificationCenter.default.post(name: .showCameraSettings, object: nil)
                }
            }

        case .denied, .restricted:
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)

                let alert = NSAlert()
                alert.messageText = "Camera Access Required"
                alert.informativeText = "Please allow camera access in System Settings."
                alert.addButton(withTitle: "Open Settings")
                alert.addButton(withTitle: "Cancel")

                if alert.runModal() == .alertFirstButtonReturn {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }

                NSApp.setActivationPolicy(.accessory)
                NSApp.deactivate()
            }

        case .notDetermined:
            isRequestingAuthorization = true
            webcamManager.checkAndRequestVideoAuthorization()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.isRequestingAuthorization = false
            }

        default:
            break
        }
    }
    
    func isMouseHovering(position: NSPoint = NSEvent.mouseLocation) -> Bool {
        let screenFrame = getScreenFrame(screenUUID)
        if let frame = screenFrame {
            
            let baseY = frame.maxY - notchSize.height
            let baseX = frame.midX - notchSize.width / 2
            
            return position.y >= baseY && position.x >= baseX && position.x <= baseX + notchSize.width
        }
        
        return false
    }

    func open() {
        self.notchState = .open
        
        // Force music information update when notch is opened
        MusicManager.shared.forceUpdate()
    }

    func toggleKeyboardTab(_ tab: NotchViews) {
        guard tab.usesKeyboard, !coordinator.screenLocked else { return }
        if notchState == .open, currentView == tab {
            close()
            return
        }
        coordinator.select(tab, on: self)
        open()
    }

    func close() {
        // Do not close while a share picker or sharing service is active
        if SharingStateManager.shared.preventNotchClose {
            return
        }
        self.closedNotchSize = getClosedNotchSize(screenUUID: self.screenUUID)
        self.closedNotchGap = getClosedNotchGap(screenUUID: self.screenUUID)
        if isCameraExpanded {
            webcamManager.stopSession()
            isCameraExpanded = false
        }
        self.notchState = .closed
        measuredContent = nil
        self.isBatteryPopoverActive = false
        self.edgeAutoOpenActive = false
        // Background windows are also laid out and closed on a display change.
        // Closing them must not reset the editor on the active display.
        if let owner = coordinator.tabs.keyboard?.host, owner !== self { return }
        self.coordinator.sneakPeek.show = false

        // Set the current view to shelf if it contains files and the user enables openShelfByDefault
        // Otherwise, if the user has not enabled openLastShelfByDefault, set the view to home
        if !ShelfStateViewModel.shared.isEmpty && Defaults[.openShelfByDefault] {
            coordinator.select(.shelf, on: self)
        } else if !coordinator.openLastTabByDefault || currentView.usesKeyboard {
            // Hovering over the notch must never take focus from the active app.
            coordinator.select(.home, on: self)
        }
    }

    func closeHello() {
        Task { @MainActor in
            withAnimation(animationLibrary.animation) {
                coordinator.helloAnimationRunning = false
                close()
            }
        }
    }
}
