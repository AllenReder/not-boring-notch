import SwiftUI

/// Scoped to one notch window. The source and the conversation may be in
/// different scroll views, so animate above both clips in window coordinates.
enum ReplyElement: Hashable {
    case viewport, avatar(String), name(String)
    case part(bot: String, message: String, index: Int)
}

@MainActor @Observable
final class ReplyMotion {
    struct Source {
        let token: UUID
        let frame: CGRect
        let view: AnyView
    }
    struct Flight {
        let id = UUID()
        let sources: [ReplyElement: Source]
        let duration: Double
    }

    @ObservationIgnored var sources: [ReplyElement: Source] = [:]
    @ObservationIgnored var thumbnails: [ChatMediaSource.ID: ChatMediaImage.Loaded] = [:]
    @ObservationIgnored var audio: [HermesVoiceClip.Key: HermesVoiceClip] = [:]
    private(set) var flight: Flight?
    @ObservationIgnored var startedAt: CFTimeInterval?

    func begin(elements: Set<ReplyElement>, speed: Double) {
        // A previous banner may still be fading out on the same display.
        let visible = sources.filter { elements.contains($0.key) }
        guard !visible.isEmpty else { return }
        startedAt = nil
        flight = Flight(sources: visible, duration: 0.38 / speed)
    }

    func end() {
        flight = nil
        thumbnails.removeAll()
        audio.removeAll()
    }
}

extension EnvironmentValues {
    @Entry var replyMotion: ReplyMotion?
    @Entry var replyElement: ReplyElement?
}

private struct ReplyOrigin: ViewModifier {
    @Environment(\.replyMotion) private var motion
    @State private var token = UUID()
    let id: ReplyElement
    let replica: AnyView

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("reply-window")) } action: { frame in
                guard !frame.isEmpty else { return }
                motion?.sources[id] = .init(token: token, frame: frame, view: replica)
            }
            .onDisappear {
                if motion?.sources[id]?.token == token { motion?.sources[id] = nil }
            }
    }
}

private struct ReplyTargets: PreferenceKey {
    static var defaultValue: [ReplyElement: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [ReplyElement: Anchor<CGRect>], nextValue: () -> [ReplyElement: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}

private struct ReplyLanding: ViewModifier {
    @Environment(\.replyMotion) private var motion
    let id: ReplyElement?
    func body(content: Content) -> some View {
        let flight = motion?.flight
        let match = id.flatMap { key -> ReplyElement? in
            guard let flight, key == .viewport || flight.sources[key] != nil else { return nil }
            return key
        }
        content.transformAnchorPreference(key: ReplyTargets.self, value: .bounds) { targets, bounds in
            if let match { targets[match] = bounds }
        }
    }
}

extension View {
    func replyOrigin(_ id: ReplyElement) -> some View {
        modifier(ReplyOrigin(id: id, replica: AnyView(self)))
    }

    @ViewBuilder func optionalReplyOrigin(_ id: ReplyElement?) -> some View {
        if let id { replyOrigin(id) } else { self }
    }

    func replyLanding(_ id: ReplyElement?) -> some View {
        modifier(ReplyLanding(id: id))
    }

    func replyOverlay(_ motion: ReplyMotion, enabled: Bool) -> some View {
        coordinateSpace(name: "reply-window")
            .environment(\.replyMotion, motion)
            .overlayPreferenceValue(ReplyTargets.self) { targets in
                if enabled, let flight = motion.flight {
                    GeometryReader { proxy in
                        TimelineView(.animation) { _ in
                            let now = CACurrentMediaTime()
                            let elapsed = (now - (motion.startedAt ?? now)) / flight.duration
                            ForEach(Array(flight.sources.keys), id: \.self) { id in
                                if let source = flight.sources[id] {
                                    let destination = targets[id].map { proxy[$0] }
                                    let viewport = targets[.viewport].map { proxy[$0] }
                                    ReplyTravel(source: source, target: destination, viewport: viewport,
                                                element: id, progress: elapsed)
                                }
                            }
                        }
                    }
                    .id(flight.id)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transaction { $0.animation = nil }
                    .task(id: flight.id) {
                        // Begin on mount. Time spent creating the transcript is not
                        // part of the transition and must not skip its first frames.
                        motion.startedAt = CACurrentMediaTime()
                        try? await Task.sleep(for: .seconds(flight.duration))
                        if !Task.isCancelled, motion.flight?.id == flight.id { motion.end() }
                    }
                }
            }
    }
}

private struct ReplyTravel: View {
    let source: ReplyMotion.Source
    let target: CGRect?
    let viewport: CGRect?
    let element: ReplyElement
    let progress: Double

    @State private var departed: Double?
    @State private var destination: CGRect?
    @State private var missed = false

    private var landing: CGRect? {
        guard !missed, let target, !target.isEmpty else { return nil }
        if case .part = element {
            guard let viewport, viewport.contains(CGPoint(x: target.midX, y: target.midY)) else { return nil }
        }
        return target
    }

    var body: some View {
        let from = source.frame
        let to = landing ?? destination ?? from
        let p = min(1, max(0, progress))
        let start = departed ?? p
        let travel = max(0, (p - start) / max(0.01, 1 - start))
        let t = 1 - pow(1 - travel, 3)
        let scale = min(2.2, min(to.width / from.width, to.height / from.height))
        let fade = destination == nil ? (p - 0.20) / 0.32 : (travel - 0.25) / 0.68
        source.view
            .frame(width: from.width, height: from.height)
            .scaleEffect(1 + (scale - 1) * t)
            .position(x: from.midX + (to.midX - from.midX) * t,
                      y: from.midY + (to.midY - from.midY) * t)
            .opacity(1 - min(1, max(0, fade)))
            .onChange(of: landing, initial: true) { before, after in
                if after != nil, departed == nil { departed = p }
                // If scrolling removes a target, fade at its last position.
                // Avoid writing view state for every frame of a moving target.
                if after == nil, let before {
                    destination = before
                    missed = true
                }
            }
            .onChange(of: p >= 0.20, initial: true) { _, pastStart in
                // A late network response must not resurrect a faded element.
                if pastStart && landing == nil { missed = true }
            }
    }
}

extension EnvironmentValues {
    @Entry var voicePreviewElement: ReplyElement?
}
