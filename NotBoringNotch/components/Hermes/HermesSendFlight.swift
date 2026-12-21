import AppKit
import HermesKit
import SwiftUI

/// Telegram for macOS, ChatTextSendFlight (46a3378). The horizontal motion
/// and the vertical, delayed spring have independent clocks.
struct HermesFlightMotion {
    static let duration = 0.67
    let horizontal: CGFloat
    let vertical: CGFloat
    let sourceAlpha: Double
    let bodyAlpha: Double
    let stampAlpha: Double

    init(seconds: TimeInterval) {
        func fade(_ duration: Double) -> Double {
            UnitCurve.easeInOut.value(at: min(1, max(0, seconds / duration)))
        }
        horizontal = fade(0.185)
        // Unit mass, stiffness 272, damping 33, at rest. The two roots
        // are -16 and -17. No bounce or scaling of the text.
        let t = max(0, seconds - 0.07)
        vertical = seconds >= Self.duration ? 1 : 1 - 17 * exp(-16 * t) + 16 * exp(-17 * t)
        sourceAlpha = 1 - fade(0.1)
        bodyAlpha = fade(0.08)
        stampAlpha = fade(0.25)
    }

    func frame(from source: CGRect, to target: CGRect) -> CGRect {
        CGRect(x: source.minX + horizontal * (target.minX - source.minX),
               y: source.minY + vertical * (target.minY - source.minY),
               width: source.width + horizontal * (target.width - source.width),
               height: source.height + vertical * (target.height - source.height))
    }
}

/// Stable destinations from the two backends. Server IDs and HermesKit IDs
/// never share the same namespace.
enum ChatFlightID: Equatable, Hashable {
    case hermes(TranscriptItem.ID)
    case maus(String)
}

/// Owned by one mounted conversation. Transport and retry state stay in the backend.
@MainActor @Observable
final class HermesSendFlight {
    struct Source {
        let target: ChatFlightID
        var itemID: TranscriptItem.ID? {
            if case let .hermes(id) = target { return id }
            return nil
        }
        let field: CGRect
        let editor: CGRect
        let image: NSImage
        let start = CACurrentMediaTime()
    }

    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored var field = CGRect.zero
    @ObservationIgnored var editor = CGRect.zero
    @ObservationIgnored var viewport = CGRect.zero
    @ObservationIgnored private var sliding = false
    @ObservationIgnored var nearBottom = true
    @ObservationIgnored var scrolling = false
    private(set) var active: Source?
    private(set) var historyOffset: CGFloat = 0

    func send(_ chat: ChatThread, submit: () -> Void) {
        cancel()
        let previous = chat.state.items.last?.id
        let start = field
        let text = editor
        let submitted = textView?.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = capture()
        submit()
        // A command, refusal, or queue operation can increment sends without
        // appending a bubble. Never project the draft as a second message.
        guard let snapshot, let last = chat.state.items.last, last.id != previous,
              case .user(let body) = last.content, body == submitted else { return }
        active = Source(target: .hermes(last.id), field: start, editor: text, image: snapshot)
    }

    /// Capture the editor before the companion's optimistic row clears it.
    /// Only a successful local reservation starts an animation.
    func send(target: ChatFlightID, submit: () -> Bool) {
        cancel()
        let start = field, text = editor
        let snapshot = capture()
        guard submit(), let snapshot else { return }
        active = Source(target: target, field: start, editor: text, image: snapshot)
    }

    private func capture() -> NSImage? {
        guard nearBottom, !scrolling, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !editor.isEmpty, !field.isEmpty, !viewport.isEmpty,
              let textView, textView.window != nil, !textView.hasMarkedText(),
              let scroll = textView.enclosingScrollView, !scroll.bounds.isEmpty,
              let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else { return nil }
        scroll.cacheDisplay(in: scroll.bounds, to: rep)
        let image = NSImage(size: scroll.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    func moveHistory(by delta: CGFloat) {
        guard let active, !sliding, abs(delta) > 0.5,
              abs(historyOffset + delta) <= viewport.height else { return }
        // LazyVStack can refine its estimated height more than once while the
        // new message and working indicator are being laid out. Move by the net
        // displacement of the previous row, once the layout pass has settled.
        let scheduled = historyOffset != 0
        historyOffset += delta
        if scheduled { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active?.start == active.start else { return }
            self.sliding = true
            withAnimation(.interpolatingSpring(stiffness: 272, damping: 33)) {
                self.historyOffset = 0
            }
        }
    }

    func cancel() {
        active = nil
        sliding = false
        historyOffset = 0
    }
}

private struct FlightDestination {
    var viewport: Anchor<CGRect>?
    let bounds: Anchor<CGRect>
    let bubble: AnyView
    let shape: HermesBubbleShape
}

private enum DestinationKey: PreferenceKey {
    static var defaultValue: FlightDestination? { nil }
    static func reduce(value: inout FlightDestination?, nextValue: () -> FlightDestination?) {
        if let next = nextValue() { value = next }
    }
}

/// Only the measured message and its Markdown travel from the editor.
/// The avatar, timestamp and controls stay in the transcript.
private struct Destination<Content: View>: View {
    @Environment(HermesSendFlight.self) private var flight: HermesSendFlight?
    let id: ChatFlightID?
    let content: Content
    let shape: HermesBubbleShape
    let color: Color

    var body: some View {
        let moving = id != nil && id == flight?.active?.target
        content
            .backgroundPreferenceValue(ChatImageTransparency.self) { transparent in
                if !transparent { shape.fill(color) }
            }
            .opacity(moving ? 0 : 1)
            .anchorPreference(key: DestinationKey.self, value: .bounds) {
                moving ? FlightDestination(bounds: $0, bubble: AnyView(content), shape: shape) : nil
            }
    }
}

/// Stay at the final footer position and fade in with the outgoing message.
struct HermesMessageTime: View {
    let date: Date
    let target: ChatFlightID?
    @Environment(HermesSendFlight.self) private var flight: HermesSendFlight?

    var body: some View {
        let time = Text(date, format: .dateTime.hour().minute())
            .font(.system(size: 10.5).monospacedDigit())
            .foregroundStyle(.white.opacity(0.60))
            .fixedSize()
        if let target, let source = flight?.active, source.target == target {
            TimelineView(.animation) { _ in
                time.opacity(HermesFlightMotion(seconds: CACurrentMediaTime() - source.start).stampAlpha)
            }
        } else {
            time
        }
    }
}

private struct SourceBounds: ViewModifier {
    @Environment(HermesSendFlight.self) private var flight
    let editor: Bool

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(FlightSpace.chat))
        } action: { rect in
            if editor { flight.editor = rect } else { flight.field = rect }
        }
    }
}

enum FlightSpace { case chat }

extension View {
    func hermesFlightViewport() -> some View {
        transformAnchorPreference(key: DestinationKey.self, value: .bounds) { item, bounds in
            item?.viewport = bounds
        }
    }

    func hermesFlightSource() -> some View { modifier(SourceBounds(editor: false)) }
    func hermesFlightEditor() -> some View { modifier(SourceBounds(editor: true)) }
    func hermesFlightTarget(id: ChatFlightID?, shape: HermesBubbleShape, color: Color) -> some View {
        Destination(id: id, content: self, shape: shape, color: color)
    }

    func hermesSendOverlay(_ flight: HermesSendFlight) -> some View {
        coordinateSpace(name: FlightSpace.chat)
            .overlayPreferenceValue(DestinationKey.self) { destination in
                if let source = flight.active, let destination {
                    GeometryReader { geometry in
                        let end = geometry[destination.bounds]
                        let clip = destination.viewport.map { geometry[$0] } ?? flight.viewport
                        if clip.insetBy(dx: -1, dy: -1).contains(end) {
                            FlightOverlay(source: source, target: end, destination: destination)
                        } else {
                            Color.clear.onAppear { flight.cancel() }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transaction { $0.animation = nil }
                }
            }
            .task(id: flight.active?.start) {
                guard let start = flight.active?.start else { return }
                try? await Task.sleep(for: .seconds(HermesFlightMotion.duration))
                if flight.active?.start == start { flight.cancel() }
            }
            .onDisappear { flight.cancel() }
            .environment(flight)
    }
}

private struct FlightOverlay: View {
    let source: HermesSendFlight.Source
    let target: CGRect
    let destination: FlightDestination

    var body: some View {
        TimelineView(.animation) { _ in
            let motion = HermesFlightMotion(seconds: CACurrentMediaTime() - source.start)
            let frame = motion.frame(from: source.field, to: target)
            let shape = destination.shape
            // Center the source glyphs on the same baseline as the destination.
            // Taller Markdown blocks keep the first line at the top text inset.
            let inset = CGPoint(x: 12, y: min(5, max(2, (target.height - source.editor.height) / 2)))
            let dx = (source.editor.minX - source.field.minX - inset.x) * (1 - motion.horizontal)
            let dy = (source.editor.minY - source.field.minY - inset.y) * (1 - motion.vertical)
            ZStack(alignment: .topLeading) {
                shape.fill(HermesAppearance.shared.color.fill).opacity(1 - motion.sourceAlpha)
                destination.bubble
                    .frame(width: target.width, height: target.height)
                    .offset(x: dx, y: dy)
                    .opacity(motion.bodyAlpha)
                Image(nsImage: source.image)
                    .fixedSize()
                    .offset(x: inset.x + dx, y: inset.y + dy)
                    .opacity(motion.sourceAlpha)
            }
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .clipShape(shape)
            .position(x: frame.midX, y: frame.midY)
        }
    }
}
