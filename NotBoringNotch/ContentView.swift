//
//  ContentView.swift
//  NotBoringNotchApp
//
//  Created by Harsh Vardhan Goswami  on 02/08/24
//  Modified by Richard Kunkli on 24/08/2024.
//

import AVFoundation
import Combine
import Defaults
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect

/// The two facts the notch's surface animation reacts to. They travel together so that a tab
/// asking for a different size and the notch opening or closing cannot install two competing
/// animations on the same frame.
private struct NotchSurface: Equatable {
    let isOpen: Bool
    let size: CGSize
}

// A plain frame inherits the surface's single geometry animation even with a
// scoped transaction. Interpolate the horizontal aperture independently.
private struct NotchWidth: AnimatableModifier {
    var animatableData: CGFloat
    let open: Bool

    func body(content: Content) -> some View {
        content.frame(width: open ? max(0, animatableData) : nil)
    }
}

@MainActor
struct ContentView: View {
    @EnvironmentObject var vm: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var webcamManager = WebcamManager.shared

    @ObservedObject var coordinator = NotchViewCoordinator.shared
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var channel = NotchChannel.shared
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var brightnessManager = BrightnessManager.shared
    @ObservedObject var volumeManager = VolumeManager.shared
    @State private var hoverTask: Task<Void, Never>?
    @State private var isHovering: Bool = false
    @State private var anyDropDebounceTask: Task<Void, Never>?

    @State private var replyMotion = ReplyMotion()
    @State private var closedSurface: CGSize?
    @State private var gestureProgress: CGFloat = .zero

    @State private var haptics: Bool = false

    @Namespace var albumArtNamespace
    @Namespace var agentMarkNamespace

    @Default(.useMusicVisualizer) var useMusicVisualizer

    @Default(.showNotHumanFace) var showNotHumanFace
    @Default(.musicAheadOfAgents) var musicAheadOfAgents
    @Default(.openSpeed) private var openSpeed
    @Default(.preventAutoClose) var preventAutoClose

    // Shared interactive spring for movement/resizing to avoid conflicting animations
    private let animationSpring = Animation.interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)

    /// These tabs scroll lists of their own, so the two-finger swipe up belongs to the list
    /// while it is on screen.
    ///
    /// Read by the gesture's handler rather than by the modifier that installs it: a modifier that
    /// comes and goes with the tab gives the surface a new identity on every switch, and a surface
    /// with a new identity does not animate its size — it only fades.
    private var swipeUpBelongsToTheList: Bool {
        vm.currentView.usesKeyboard || vm.currentView == .inbox
    }

    private var topCornerRadius: CGFloat {
       ((vm.notchState == .open) && Defaults[.cornerRadiusScaling])
                ? cornerRadiusInsets.opened.top
                : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        ((vm.notchState == .open) && Defaults[.cornerRadiusScaling])
            ? cornerRadiusInsets.opened.bottom
            : cornerRadiusInsets.closed.bottom
    }

    // The notch's straight side walls begin where the top curves end.
    private var wallInset: CGFloat {
        guard vm.notchState == .open else { return cornerRadiusInsets.closed.bottom }
        if vm.currentView == .chat { return topCornerRadius }
        return Defaults[.cornerRadiusScaling] ? cornerRadiusInsets.opened.top : cornerRadiusInsets.opened.bottom
    }

    private var contentInset: CGFloat {
        guard vm.notchState == .open else { return 0 }
        return vm.currentView == .chat ? HermesChatLayout.edgeInset : openNotchBottomPadding
    }

    private var currentNotchShape: NotchShape {
        NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
    }

    /// A banner follows the notch's display rule, so it appears wherever the notch's content does.
    private var screenBanner: ChannelNotification? {
        guard let banner = channel.visibleBanner,
              coordinator.showsBanner(on: vm.screenUUID) else { return nil }
        return banner
    }

    /// The banner the closed notch may draw. One that arrives while fullscreen hides the notch
    /// stays queued and unlit — its clock only starts when it is actually on screen — unless it is
    /// time-sensitive, which is what time-sensitive is for.
    private var drawableBanner: ChannelNotification? {
        guard let banner = screenBanner else { return nil }
        guard !vm.hideOnClosed || banner.level == .timeSensitive else { return nil }
        return banner
    }

    /// Fullscreen is holding back the banner whose turn it is, while a time-sensitive one waits
    /// behind it — which it must not.
    private var timeSensitiveIsHeldBack: Bool {
        vm.notchState == .closed && vm.hideOnClosed && screenBanner != nil && drawableBanner == nil
            && channel.hasTimeSensitiveWaiting
    }

    /// Everything the closed notch's content depends on, for the arbiter to decide from.
    private var closedSituation: ClosedNotchSituation {
        var s = ClosedNotchSituation()
        s.helloRunning = coordinator.helloAnimationRunning
        s.batteryNotice = coordinator.expandingView.show && coordinator.expandingView.type == .battery
            && Defaults[.showPowerStatusNotifications]
        s.inlineHUD = coordinator.sneakPeek.show && Defaults[.inlineHUD]
            && coordinator.sneakPeek.type != .music && coordinator.sneakPeek.type != .battery
        s.banner = drawableBanner
        s.otherExpansion = coordinator.expandingView.show && coordinator.expandingView.type != .music
        s.musicExpansion = coordinator.expandingView.show && coordinator.expandingView.type == .music
        s.musicAnnounced = coordinator.sneakPeek.show && coordinator.sneakPeek.type == .music
        s.musicPresent = (musicManager.isPlaying || !musicManager.isPlayerIdle)
            && coordinator.musicLiveActivityEnabled
        s.playerIdle = !musicManager.isPlaying && musicManager.isPlayerIdle
        s.faceEnabled = Defaults[.showNotHumanFace]
        s.hideOnClosed = vm.hideOnClosed
        s.agents = coordinator.showsBanner(on: vm.screenUUID) ? channel.agents.summary.presence : .none
        s.musicFirst = musicAheadOfAgents
        return s
    }

    /// What the closed notch shows, or nil while it is open.
    private var closedContent: ClosedNotchContent? {
        vm.notchState == .closed ? ClosedNotchArbiter.resolve(closedSituation) : nil
    }

    private var computedChinWidth: CGFloat {
        let base = vm.closedNotchSize.width
        let gap = vm.closedNotchGap
        let squareWings = 2 * max(0, vm.effectiveClosedNotchHeight - 12) + 40

        var content = closedContent
        if content == .inlineHUD {
            // The HUD draws in the notch itself and claims no chin of its own; the chin stays the
            // width of whatever it is drawn over, as it always has.
            var beneath = closedSituation
            beneath.inlineHUD = false
            content = ClosedNotchArbiter.resolve(beneath)
        }

        switch content {
        case .batteryNotice:
            return 640
        case .banner(let banner):
            return BannerView.width(for: banner, gap: gap)
        case .residents(.agents, _):
            return gap + 2 * AgentCompactView.wingWidth(for: channel.agents.summary)
        case .residents, .face:
            return gap + squareWings
        default:
            return base
        }
    }

    private var expansionSpeed: Double { min(2, max(0.5, openSpeed)) }

    private var replyTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(insertion: .opacity,
                           removal: .opacity.animation(.easeInOut(duration: 0.14 / expansionSpeed)))
    }

    var body: some View {
        let chatOpen = vm.notchState == .open && vm.currentView == .chat && !coordinator.screenLocked
        let isOpen = vm.notchState == .open
        let surface = vm.notchSize
        let previewing = chatOpen && !vm.chatExpanded && !vm.presentingChatPanel
        let speed = expansionSpeed
        let closeAnimation = Animation.spring(response: 0.45, dampingFraction: 1, blendDuration: 0)
        let widthAnimation = Animation.spring(response: 0.32 / speed, dampingFraction: 0.86)
        // Calculate scale based on gesture progress only
        let gestureScale: CGFloat = {
            guard gestureProgress != 0 else { return 1.0 }
            let scaleFactor = 1.0 + gestureProgress * 0.01
            return max(0.6, scaleFactor)
        }()
        
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                let mainLayout = NotchLayout()
                    .frame(alignment: .top)
                    .padding(.horizontal, wallInset)
                    .padding([.horizontal, .bottom], contentInset)
                    .frame(height: chatOpen ? surface.height - vm.bottomClearance : nil, alignment: .top)
                    .overlay(alignment: .top) {
                        // The reply already extends below the camera. Start the
                        // composer at the edge the user actually clicked.
                        chatLayer(open: chatOpen, surface: isOpen ? surface : (closedSurface ?? surface))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.20 / speed).delay((replyMotion.flight == nil ? 0.045 : 0.105) / speed)) {
                                $0.opacity(showingReply ? 0 : 1)
                            }
                    }
                    // Keep the content at its destination width while the surface
                    // opens, so text and bubble measurements don't reflow each frame.
                    .frame(width: vm.notchState == .open ? surface.width : nil)
                    .animation(reduceMotion ? nil : (vm.notchState == .open ? widthAnimation : closeAnimation)) {
                        $0.modifier(NotchWidth(animatableData: vm.notchState == .open
                            ? surface.width : (closedSurface?.width ?? vm.closedNotchSize.width),
                            open: vm.notchState == .open))
                    }
                    .allowsHitTesting(!vm.presentingChatPanel)
                    .background {
                        let ambientColor = (musicManager.isPlaying && Defaults[.playerColorTinting]) ? musicManager.avgColor.map { Color(nsColor: $0) } : nil
                        LiquidGlassNotchBackground(
                            shape: currentNotchShape,
                            topRadius: topCornerRadius,
                            bottomRadius: bottomCornerRadius,
                            closedNotchHeight: vm.effectiveClosedNotchHeight,
                            ambientColor: ambientColor
                        )
                    }
                    .clipShape(currentNotchShape)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(.black)
                            .frame(height: 1)
                            .padding(.horizontal, topCornerRadius)
                    }
                    .shadow(
                        color: ((vm.notchState == .open || isHovering) && Defaults[.enableShadow])
                            ? .black.opacity(0.7) : .clear, radius: Defaults[.cornerRadiusScaling] ? 6 : 4
                    )
                    .padding(.bottom, vm.bottomClearance)
                
                mainLayout
                    .frame(height: vm.notchState == .open ? surface.height : nil, alignment: .top)
                    .environment(\.chatPreview, chatOpen && !vm.chatExpanded)
                    .measureChatPreview(\.surface, when: previewing)
                    .onPreferenceChange(ChatPreviewMetrics.self) { vm.measureChat($0) }
                    // The panel hit region uses the destination while open.
                    // Avoid rechecking the pointer on every width interpolation.
                    .onGeometryChange(for: CGSize.self) { proxy in
                        isOpen ? surface : proxy.size
                    } action: { size in
                        if !isOpen && size.width > 0 { closedSurface = size }
                        vm.surfaceChanged?(size)
                    }
                    .mask {
                        Rectangle()
                            .padding(.vertical, -32)
                            .padding(.leading, vm.menuInsets.leading == 0 ? -32 : vm.menuInsets.leading)
                            .padding(.trailing, vm.menuInsets.trailing == 0 ? -32 : vm.menuInsets.trailing)
                            .animation(.easeOut(duration: 0.12), value: vm.menuInsets)
                    }
                    .conditionalModifier(true) { view in
                        let openAnimation = Animation.spring(response: (chatOpen ? 0.49 : 0.42) / speed, dampingFraction: 0.88)
                        let resizing = chatOpen && vm.attachmentPicker.isActive ? Animation.easeInOut(duration: 0.24) : openAnimation
                        
                        return view
                            .animation(
                                reduceMotion ? nil : (vm.notchState == .open ? resizing : closeAnimation),
                                value: NotchSurface(isOpen: vm.notchState == .open, size: surface)
                            )
                            .animation(.smooth, value: gestureProgress)
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        handleHover(hovering && vm.menuInsets == EdgeInsets())
                    }
                    .onChange(of: isHovering && showingReply, initial: true) { _, reading in
                        channel.setReadingReply(reading, on: vm)
                    }
                    .onDisappear { channel.setReadingReply(false, on: vm) }
                    .onChange(of: vm.menuInsets) { _, insets in
                        if insets != EdgeInsets() { handleHover(false) }
                    }
                    .onTapGesture {
                        handleClosedTap()
                    }
                    .conditionalModifier(Defaults[.enableGestures]) { view in
                        view
                            .panGesture(direction: .down) { translation, phase in
                                handleDownGesture(translation: translation, phase: phase)
                            }
                    }
                    .conditionalModifier(Defaults[.closeGestureEnabled] && Defaults[.enableGestures]) { view in
                        view
                            .panGesture(direction: .up) { translation, phase in
                                handleUpGesture(translation: translation, phase: phase)
                            }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .sharingDidFinish)) { _ in
                        if vm.notchState == .open && !isHovering && !vm.isBatteryPopoverActive {
                            hoverTask?.cancel()
                            hoverTask = Task {
                                try? await Task.sleep(for: .milliseconds(100))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    if !self.vm.currentView.usesKeyboard && self.vm.notchState == .open && !self.isHovering && !self.vm.isBatteryPopoverActive && !SharingStateManager.shared.preventNotchClose {
                                        self.vm.close()
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: vm.notchState) { _, newState in
                        if newState == .closed && isHovering {
                            withAnimation {
                                isHovering = false
                            }
                        }
                        followBanner(into: newState)
                    }
                    .onChange(of: timeSensitiveIsHeldBack, initial: true) { _, heldBack in
                        if heldBack { channel.letTimeSensitiveThrough() }
                    }
                    .onChange(of: vm.isBatteryPopoverActive) {
                        if !vm.isBatteryPopoverActive && !isHovering && vm.notchState == .open && !SharingStateManager.shared.preventNotchClose && !Defaults[.preventAutoClose] {
                            hoverTask?.cancel()
                            hoverTask = Task {
                                try? await Task.sleep(for: .milliseconds(100))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    if !self.vm.currentView.usesKeyboard && !self.vm.isBatteryPopoverActive && !self.isHovering && self.vm.notchState == .open && !SharingStateManager.shared.preventNotchClose && !Defaults[.preventAutoClose] {
                                        self.vm.close()
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: preventAutoClose) { _, isPinned in
                        if isPinned {
                            withAnimation(animationSpring) {
                                vm.open()
                            }
                        } else {
                            if !isHovering {
                                withAnimation(animationSpring) {
                                    vm.close()
                                }
                            }
                        }
                    }
                    .sensoryFeedback(.alignment, trigger: haptics)
                    .contextMenu {
                        Button("Settings") {
                            DispatchQueue.main.async {
                                SettingsWindowController.shared.showWindow()
                            }
                        }
                        .keyboardShortcut(KeyEquivalent(","), modifiers: .command)
                        //                    Button("Edit") { // Doesnt work....
                        //                        let dn = DynamicNotch(content: EditPanelView())
                        //                        dn.toggle()
                        //                    }
                        //                    .keyboardShortcut("E", modifiers: .command)
                    }
                if vm.chinHeight > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.01))
                        .frame(width: computedChinWidth, height: vm.chinHeight)
                }
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .replyOverlay(replyMotion, enabled: chatOpen && !reduceMotion)
        .compositingGroup()
        .scaleEffect(
            x: gestureScale,
            y: gestureScale,
            anchor: .top
        )
        .animation(.smooth, value: gestureProgress)
        .background(alignment: .top) { dragDetector }
        .preferredColorScheme(.dark)
        .environmentObject(vm)
        .environment(\.agentMarkNamespace, agentMarkNamespace)
        .onChange(of: chatOpen) { _, open in
            // A closing tab can remain mounted until its exit animation ends.
            if !open {
                vm.attachmentPicker.cancel()
                replyMotion.end()
                vm.resetChatPreview()
            }
        }
        .onChange(of: vm.anyDropZoneTargeting) { _, isTargeted in
            anyDropDebounceTask?.cancel()

            if isTargeted {
                if vm.notchState == .closed {
                    coordinator.select(.shelf, on: vm)
                    doOpen()
                }
                return
            }

            anyDropDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }

                if vm.dropEvent {
                    vm.dropEvent = false
                    return
                }

                vm.dropEvent = false
                if !SharingStateManager.shared.preventNotchClose && !vm.currentView.usesKeyboard {
                    vm.close()
                }
            }
        }
    }

    private func chatLayer(open: Bool, surface: CGSize) -> some View {
        let keyboard = coordinator.tabs.keyboard
        let chatVisit = keyboard.flatMap { $0.tab == .chat && vm.owns($0) ? $0 : nil }
        let top = vm.notchHeaderHeight + 8
        let size = open && vm.presentingChatPanel ? vm.chatSize : (open ? surface : .zero)
        return ZStack {
            // Only retain the previous screen's chat while completely closed.
            // A new keyboard visit always gets a fresh focus handler and editor.
            if !coordinator.screenLocked && (chatVisit != nil || (vm.notchState == .closed && keyboard == nil)) {
                PortableChatSlot(active: chatVisit != nil) {
                    if let chatVisit, vm.owns(chatVisit) { vm.close() }
                }
                .background {
                    if chatVisit != nil && !vm.chatExpanded && !vm.presentingChatPanel {
                        ChatScrollTrigger { vm.expandChat() }
                    }
                }
                .environment(vm.attachmentPicker)
                .environment(vm.imagePreview)
                .opacity(vm.presentingChatPanel ? 0 : 1)
                .accessibilityHidden(vm.presentingChatPanel || chatVisit == nil)
                .background {
                    if let chatVisit {
                        Color.clear
                            .modifier(KeyboardNotchTab(visit: chatVisit))
                            .id(ObjectIdentifier(chatVisit))
                    }
                }
                .transition(.identity)
            }
        }
        .chatReveal(size: CGSize(width: max(0, size.width - 2 * (wallInset + contentInset)),
                                 height: max(0, size.height - top - contentInset - vm.bottomClearance)),
                    surfaceHeight: surface.height)
        .padding(.top, top)
    }

    @ViewBuilder
    func NotchLayout() -> some View {
        VStack(alignment: .leading, spacing: vm.notchState == .open ? nil : 0) {
            VStack(alignment: .leading) {
                if coordinator.helloAnimationRunning {
                    Spacer()
                    HelloAnimation(onFinish: {
                        vm.closeHello()
                    }).frame(
                        width: getClosedNotchSize().width,
                        height: 80
                    )
                    .padding(.top, 40)
                    Spacer()
                } else {
                    if vm.notchState == .open {
                        NotchHeader()
                            .frame(height: vm.notchHeaderHeight)
                            .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
                    } else {
                        let content = closedContent ?? .nothing
                        switch content {
                        case .batteryNotice:
                            HStack(spacing: 0) {
                                HStack {
                                    Text(batteryModel.statusText)
                                        .font(.subheadline)
                                        .foregroundStyle(.white)
                                }

                                Rectangle()
                                    .fill(.black)
                                    .frame(width: vm.closedNotchSize.width + 10)

                                HStack {
                                    NotchBatteryView(
                                        batteryWidth: 30,
                                        isCharging: batteryModel.isCharging,
                                        isInLowPowerMode: batteryModel.isInLowPowerMode,
                                        isPluggedIn: batteryModel.isPluggedIn,
                                        levelBattery: batteryModel.levelBattery,
                                        isForNotification: true
                                    )
                                }
                                .frame(width: 76, alignment: .trailing)
                            }
                            .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
                        case .inlineHUD:
                            InlineHUD(type: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon, hoverAnimation: $isHovering, gestureProgress: $gestureProgress)
                                .transition(.opacity)
                        case .banner(let banner):
                            BannerView(notification: banner)
                                .id(banner.id)
                                .frame(alignment: .center)
                                .transition(banner.chatReplyPreview == nil ? .opacity : replyTransition)
                        case let .residents(.music, secondary):
                            MusicLiveActivity(trailingAgents: secondary == .agents ? channel.agents.summary : nil)
                                .frame(alignment: .center)
                        case .residents(.agents, _):
                            let summary = channel.agents.summary
                            AgentCompactView(summary: summary)
                                .overlay(alignment: .leading) {
                                    if content.sharesMusicWithAgents(summary) {
                                        closedAlbumArt(maximum: 20).padding(.leading, 8)
                                    }
                                }
                                .transition(.opacity)
                        case .face:
                            NotchFaceAnimation()
                        case .hello, .nothing:
                            Rectangle().fill(.clear).frame(width: vm.closedNotchGap, height: vm.effectiveClosedNotchHeight)
                        }
                    }

                      if coordinator.sneakPeek.show {
                          if (coordinator.sneakPeek.type != .music) && (coordinator.sneakPeek.type != .battery) && !Defaults[.inlineHUD] && vm.notchState == .closed {
                              SystemEventIndicatorModifier(
                                  eventType: $coordinator.sneakPeek.type,
                                  value: $coordinator.sneakPeek.value,
                                  icon: $coordinator.sneakPeek.icon,
                                  sendEventBack: { newVal in
                                      switch coordinator.sneakPeek.type {
                                      case .volume:
                                          VolumeManager.shared.setAbsolute(Float32(newVal))
                                      case .brightness:
                                          BrightnessManager.shared.setAbsolute(value: Float32(newVal))
                                      default:
                                          break
                                      }
                                  }
                              )
                              .padding(.bottom, 10)
                              .padding(.leading, 4)
                              .padding(.trailing, 8)
                          }
                          // Old sneak peek music
                          else if coordinator.sneakPeek.type == .music {
                              if vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard {
                                  HStack(alignment: .center) {
                                      Image(systemName: "music.note")
                                      GeometryReader { geo in
                                          MarqueeText(.constant(musicManager.songTitle + " - " + musicManager.artistName),  textColor: Defaults[.playerColorTinting] ? (musicManager.avgColor.map { Color(nsColor: $0).withMinimumBrightness(0.6) } ?? .gray) : .gray, minDuration: 1, frameWidth: geo.size.width)
                                      }
                                  }
                                  .foregroundStyle(.gray)
                                  .padding(.bottom, 10)
                              }
                          }
                      }
                  }
              }
              .conditionalModifier((coordinator.sneakPeek.show && (coordinator.sneakPeek.type == .music) && vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard) || (coordinator.sneakPeek.show && (coordinator.sneakPeek.type != .music) && (vm.notchState == .closed))) { view in
                  view
                      .fixedSize()
              }
              .zIndex(2)
            if vm.notchState == .open && vm.currentView != .chat {
                VStack {
                    Group {
                        switch vm.currentView {
                        case .home:
                            NotchHomeView(albumArtNamespace: albumArtNamespace)
                        case .shelf:
                            ShelfView()
                        case .launcher:
                            if let visit = coordinator.tabs.keyboard, vm.owns(visit) {
                                LauncherView(visit: visit)
                                    .id(ObjectIdentifier(visit))
                                    .transition(.identity)
                            }
                        case .chat:
                            EmptyView() // The chat keeps a stable position across rapid toggles.
                        case .performance:
                            PerformanceView()
                        case .inbox:
                            InboxView()
                        }
                    }
                    .transition(.opacity)
                }
                // The surface already springs to size. Scaling its contents too
                // makes AppKit remeasure the editor on every animation frame.
                // Retire keyboard views immediately so a second open has one editor.
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.16)),
                    removal: vm.currentView.usesKeyboard ? .identity : .opacity.animation(.easeIn(duration: 0.12))
                ))
                .zIndex(1)
                .allowsHitTesting(vm.notchState == .open)
                .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
            }
        }
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], delegate: GeneralDropTargetDelegate(isTargeted: $vm.generalDropTargeting))
    }

    @ViewBuilder
    func NotchFaceAnimation() -> some View {
        HStack {
            HStack {
                Rectangle()
                    .fill(.clear)
                    .frame(
                        width: max(0, vm.effectiveClosedNotchHeight - 12),
                        height: max(0, vm.effectiveClosedNotchHeight - 12)
                    )
                Rectangle()
                    .fill(.black)
                    .frame(width: vm.closedNotchGap)
                MinimalFaceFeatures()
            }
        }.frame(
            height: vm.effectiveClosedNotchHeight,
            alignment: .center
        )
    }

    private func closedAlbumArt(maximum: CGFloat = .infinity) -> some View {
        let side = min(maximum, max(0, vm.effectiveClosedNotchHeight - 12))
        return Image(nsImage: musicManager.albumArt)
            .resizable()
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: MusicPlayerImageSizes.cornerRadiusInset.closed))
            .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
            .frame(width: side, height: side)
    }

    @ViewBuilder
    /// `trailingAgents` takes the right wing instead of the spectrum: the music holds compact, the
    /// agents minimal.
    func MusicLiveActivity(trailingAgents: AgentSummary?) -> some View {
        HStack {
            closedAlbumArt()

            Rectangle()
                .fill(.black)
                .overlay(
                    HStack(alignment: .top) {
                        if coordinator.expandingView.show
                            && coordinator.expandingView.type == .music
                        {
                            MarqueeText(
                                .constant(musicManager.songTitle),
                                textColor: Defaults[.coloredSpectrogram]
                                    ? (musicManager.avgColor.map { Color(nsColor: $0).withMinimumBrightness(0.6) } ?? Color.gray) : Color.gray,
                                minDuration: 0.4,
                                frameWidth: 100
                            )
                            .opacity(
                                (coordinator.expandingView.show
                                    && Defaults[.sneakPeekStyles] == .inline)
                                    ? 1 : 0
                            )
                            Spacer(minLength: vm.closedNotchSize.width)
                            // Song Artist
                            Text(musicManager.artistName)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(
                                    Defaults[.coloredSpectrogram]
                                        ? (musicManager.avgColor.map { Color(nsColor: $0).withMinimumBrightness(0.6) } ?? Color.gray)
                                        : Color.gray
                                )
                                .opacity(
                                    (coordinator.expandingView.show
                                        && coordinator.expandingView.type == .music
                                        && Defaults[.sneakPeekStyles] == .inline)
                                        ? 1 : 0
                                )
                        }
                    }
                )
                .frame(
                    width: (coordinator.expandingView.show
                        && coordinator.expandingView.type == .music
                        && Defaults[.sneakPeekStyles] == .inline)
                        ? 380
                        : vm.closedNotchSize.width
                            + -cornerRadiusInsets.closed.top
                )

            HStack {
                if let trailingAgents {
                    AgentMinimalView(summary: trailingAgents)
                } else if useMusicVisualizer {
                    Rectangle()
                        .fill(
                            Defaults[.coloredSpectrogram]
                                ? (musicManager.avgColor.map { Color(nsColor: $0) } ?? Color.gray).gradient
                                : Color.gray.gradient
                        )
                        .frame(width: 50, alignment: .center)
                        .matchedGeometryEffect(id: "spectrum", in: albumArtNamespace)
                        .mask {
                            AudioSpectrumView(isPlaying: $musicManager.isPlaying)
                                .frame(width: 16, height: 12)
                        }
                } else {
                    LottieAnimationContainer()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(
                width: max(
                    0,
                    vm.effectiveClosedNotchHeight - 12
                        + gestureProgress / 2
                ),
                height: max(
                    0,
                    vm.effectiveClosedNotchHeight - 12
                ),
                alignment: .center
            )
        }
        .frame(
            height: vm.effectiveClosedNotchHeight,
            alignment: .center
        )
    }

    @ViewBuilder
    var dragDetector: some View {
        if Defaults[.notchShelf] && vm.notchState == .closed {
            Color.clear
                // The window is sized for the tallest tab. The drop target stays the height of
                // the standard surface so a taller window does not swallow clicks and drags
                // well below the notch.
                .frame(maxWidth: .infinity, maxHeight: openNotchSize.height + shadowPadding)
                .contentShape(Rectangle())
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $vm.dragDetectorTargeting) { providers in
            vm.dropEvent = true
            ShelfStateViewModel.shared.load(providers)
            return true
        }
        } else {
            EmptyView()
        }
    }

    private func doOpen() {
        withAnimation(animationSpring) {
            vm.open()
        }
    }

    private func handleClosedTap() {
        guard vm.notchState == .closed, !vm.currentView.usesKeyboard else { return }
        if case let .banner(banner) = closedContent, channel.openHermes(banner, on: vm) {
            if !reduceMotion { replyMotion.begin(elements: banner.replyElements, speed: expansionSpeed) }
            doOpen()
        } else {
            openAtPointer(tapped: true)
        }
    }

    /// Hover and swipe can open the Inbox without taking focus. Only an explicit
    /// tap on a single Hermes portrait enters the keyboard-driven Chat tab.
    private func openAtPointer(tapped: Bool = false) {
        guard !vm.currentView.usesKeyboard else { return }
        let content = closedContent ?? .nothing
        let split = content.sharesMusicWithAgents(channel.agents.summary)
        if split, let screen = getScreenFrame(vm.screenUUID), NSEvent.mouseLocation.x < screen.midX {
            coordinator.select(.home, on: vm)
        } else if tapped && (split || content.residents.first == .agents) {
            let active = channel.agents.ordered.filter { $0.phase != .idle }
            if active.count == 1, let only = active.first, only.agent == .hermes {
                channel.jump(to: only, on: vm)
            } else {
                coordinator.select(.inbox, on: vm)
            }
        } else if split {
            coordinator.select(.inbox, on: vm)
        }
        doOpen()
    }

    /// Opening the notch over a banner is reaching for it, as pulling down a banner is on iOS: the
    /// notch opens on the Inbox with that notification in view, and the banner has been seen once
    /// the notch closes again. An opening that already chose its tab — the launcher's key, a file
    /// dragged toward the shelf — keeps it.
    private func followBanner(into state: NotchState) {
        switch state {
        case .open:
            // An opening that chose its own tab is not the user reaching for the banner, and does
            // not count as seeing it.
            guard !vm.currentView.usesKeyboard, !vm.anyDropZoneTargeting else { return }
            // The banner the closed notch was drawing a moment ago — not merely the one whose turn
            // it is, which a HUD or the battery notice may have been covering.
            guard case let .banner(shown) = ClosedNotchArbiter.resolve(closedSituation),
                  channel.notchOpened(showingBanner: shown) else { return }
            coordinator.select(.inbox, on: vm)
        case .closed:
            channel.notchClosed()
        }
    }

    // MARK: - Hover Management

    private var showingReply: Bool {
        guard case let .banner(banner) = closedContent else { return false }
        return banner.chatReplyPreview != nil
    }

    private func handleHover(_ hovering: Bool) {
        if coordinator.firstLaunch { return }
        hoverTask?.cancel()
        
        if hovering {
            withAnimation(animationSpring) {
                isHovering = true
            }
            
            if vm.notchState == .closed && Defaults[.enableHaptics] {
                haptics.toggle()
            }
            
            guard vm.notchState == .closed,
                  !coordinator.sneakPeek.show,
                  !showingReply, Defaults[.openNotchOnHover] else { return }
            
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(Defaults[.minimumHoverDuration]))
                guard !Task.isCancelled else { return }
                
                await MainActor.run {
                    guard self.vm.notchState == .closed,
                          self.isHovering, self.vm.menuInsets == EdgeInsets(),
                          !self.showingReply, !self.coordinator.sneakPeek.show else { return }
                    
                    self.openAtPointer()
                }
            }
        } else {
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                
                await MainActor.run {
                    withAnimation(animationSpring) {
                        self.isHovering = false
                    }
                    
                    // A keyboard tab closes on Escape or focus loss, even if the pointer leaves.
                    if self.vm.notchState == .open && !self.vm.isBatteryPopoverActive && !SharingStateManager.shared.preventNotchClose && !Defaults[.preventAutoClose] && !self.vm.currentView.usesKeyboard {
                        self.vm.close()
                    }
                }
            }
        }
    }

    // MARK: - Gesture Handling

    private func handleDownGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .closed else { return }

        if phase == .ended {
            withAnimation(animationSpring) { gestureProgress = .zero }
            return
        }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * 20
        }

        if translation > Defaults[.gestureSensitivity] {
            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
            openAtPointer()
        }
    }

    private func handleUpGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard !swipeUpBelongsToTheList else { return }
        guard vm.notchState == .open && !vm.isHoveringCalendar else { return }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * -20
        }

        if phase == .ended {
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
        }

        if translation > Defaults[.gestureSensitivity] {
            withAnimation(animationSpring) {
                isHovering = false
            }
            if !SharingStateManager.shared.preventNotchClose { 
                gestureProgress = .zero
                vm.close()
            }

            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
        }
    }
}

struct GeneralDropTargetDelegate: DropDelegate {
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        return DropProposal(operation: .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        return false
    }
}

#Preview {
    let vm = NotchViewModel()
    vm.open()
    return ContentView()
        .environmentObject(vm)
        .frame(width: vm.notchSize.width, height: vm.notchSize.height)
}

/// Observe the first vertical wheel movement even when the recent messages
/// fit without scrolling. Leave the event intact for the native scroll view.
private struct ChatScrollTrigger: NSViewRepresentable {
    let expand: () -> Void

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak view] event in
            guard let view, let window = view.window, event.window === window,
                  event.momentumPhase.isEmpty,
                  abs(event.scrollingDeltaY) > max(0.2, abs(event.scrollingDeltaX)),
                  view.visibleRect.contains(view.convert(event.locationInWindow, from: nil)) else { return event }
            expand()
            return event
        }
        return view
    }

    func updateNSView(_ view: Observer, context: Context) {}
    static func dismantleNSView(_ view: Observer, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Observer: NSView {
        var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
