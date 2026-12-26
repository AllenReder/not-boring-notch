import AppKit
import HermesKit
import SwiftUI

/// Keep just this display's last conversation warm across a quick close/open.
/// The parent removes the slot on lock, a tab switch or a change of display owner.
struct HermesChatSlot: View {
    let active: Bool
    let onClose: () -> Void
    private let store = HermesChatStore.shared
    private struct Recent {
        weak var thread: ChatThread?
        let session: String?
    }

    @State private var recent: Recent?
    @State private var size: CGSize = .zero

    private var reusable: ChatThread? {
        guard let recent, let chat = recent.thread, store.model.owns(chat),
              store.selectedID == chat.contactID, chat.storedSessionID == recent.session else { return nil }
        return chat
    }

    private func remember() {
        guard active, let thread = store.thread else { return }
        recent = Recent(thread: thread, session: thread.storedSessionID)
    }

    var body: some View {
        let cached = reusable
        if active || cached != nil {
            HermesChatView(onClose: onClose, active: active, cached: cached)
                .environment(\.chatActive, active)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { measured in
                    if active, measured.width > 0 && measured.height > 0 { size = measured }
                }
                .frame(width: active ? nil : size.width, height: active ? nil : size.height)
                .opacity(active ? 1 : 0)
                .frame(width: active ? nil : 0, height: active ? nil : 0)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
                .transaction(value: active) { $0.animation = nil }
                .onChange(of: store.thread.map(ObjectIdentifier.init), initial: true) { remember() }
                .onChange(of: store.thread?.storedSessionID) { remember() }
                .onDisappear { recent = nil }
                .task(id: active) {
                    guard !active else { return }
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    if !Task.isCancelled { recent = nil }
                }
        }
    }
}

struct HermesChatView: View {
    let onClose: () -> Void
    var active = true
    var cached: ChatThread?
    @Environment(HermesImagePreview.self) private var preview
    private let store = HermesChatStore.shared

    var body: some View {
        VStack(spacing: 10) {
            if store.model.isRestoring && !store.demo {
                ProgressView("Restoring sign-in…")
            } else if store.gatewayID == nil {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 38)).foregroundStyle(.mint)
                Text("Chat with your Hermes bots").font(.title3.weight(.semibold))
                Button("Open Hermes Settings") { showSettings() }
                    .controlSize(.large).buttonStyle(.borderedProminent)
            } else {
                if !HermesAppearance.shared.hideBotBar {
                    HermesBotBar()
                    Divider().opacity(0.7)
                } else if store.thread != nil {
                    switch store.model.link {
                    case .online: EmptyView()
                    case .connecting: ProgressView("Connecting…").controlSize(.small)
                    case .offline(let reason):
                        Button("Reconnect", systemImage: "wifi.slash") { store.model.reconnect() }
                            .help(reason).controlSize(.small)
                    }
                }
                VStack(spacing: 10) {
                    if let chat = store.thread ?? cached, let bot = store.bots.first(where: { $0.id == chat.contactID }) {
                        HermesConversation(chat: chat, bot: bot, active: active, onClose: onClose)
                            .id(ObjectIdentifier(chat))
                    } else {
                        Spacer()
                        if case .connecting = store.model.link {
                            ProgressView("Connecting…")
                        } else if !store.allBots.isEmpty && store.bots.isEmpty {
                            Text("All bots are hidden on this Mac.").foregroundStyle(.secondary)
                            Button("Open Hermes Settings") { showSettings() }
                        } else {
                            Text("No bots available").foregroundStyle(.secondary)
                            Button("Reconnect") { store.model.reconnect() }
                        }
                        Spacer()
                    }
                }
                .modifier(ChatConversationReveal())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 4)
        .background {
            if active, store.gatewayID != nil { HermesBotShortcuts() }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: store.thread.map(ObjectIdentifier.init)) { preview.dismiss() }
        .onChange(of: store.thread?.storedSessionID) { preview.dismiss() }
        .onDisappear { preview.dismiss() }
        .onChange(of: store.selectedID, initial: true) { store.refreshChat() }
        .onChange(of: store.gatewayID) { store.refreshChat() }
        .onChange(of: store.model.link) { store.refreshChat() }
    }

    private func showSettings() {
        onClose()
        SettingsWindowController.shared.showHermesSettings()
    }
}

private struct HermesConversation: View {
    let chat: ChatThread
    let bot: HermesKit.Contact
    let active: Bool
    let onClose: () -> Void
    private let store = HermesChatStore.shared
    @State private var flight = HermesSendFlight()
    @State private var suggestions = HermesSlashSelection()
    @State private var controlsHeight: CGFloat = 40

    var body: some View {
        VStack(spacing: 10) {
            main
        }
        .hermesSendOverlay(flight)
        .onChange(of: active) { _, shown in
            if !shown {
                flight.cancel()
                suggestions.reset()
            }
        }
    }

    @ViewBuilder
    private var main: some View {
        GeometryReader { area in
            VStack(spacing: 10) {
                HermesHistory(chat: chat, bot: bot)
                if !chat.sideQuestions.isEmpty {
                    HermesSideQuestions(chat: chat, maxHeight: min(132, area.size.height * 0.45))
                }
            }
        }
        .simultaneousGesture(TapGesture().onEnded {
            let draft = store.model.drafts[chat.contactID]
            if suggestions.query(in: draft) != nil { suggestions.dismiss(draft) }
        })
        // Tear down focus, recording, input shortcuts and prompts immediately.
        // A spacer keeps the transcript's viewport stable while it is parked.
        if active {
            VStack(spacing: 10) { controls }
                .layoutPriority(1)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        } else {
            Color.clear.frame(height: controlsHeight)
        }
    }

    @ViewBuilder
    private var controls: some View {
        if case .failed(let reason) = chat.phase {
            HStack {
                Text(reason).lineLimit(2).help(reason)
                Button("Retry") { store.refreshChat() }
            }
            .foregroundStyle(.orange)
        } else if let reason = chat.stopFailure ?? chat.banner {
            Text(reason).lineLimit(2).help(reason).foregroundStyle(.orange)
        }
        HermesPendingView(chat: chat)
        HermesComposer(chat: chat, bot: bot, suggestions: suggestions, onClose: onClose)
            .layoutPriority(1)
            .onChange(of: chat.prefill, initial: true) {
                guard let text = chat.prefill, store.thread === chat else { return }
                store.appendDraft(text, to: chat.contactID)
                chat.prefill = nil
            }
    }
}

/// /btw questions are separate from the transcript and can finish during another reply.
private struct HermesSideQuestions: View {
    let chat: ChatThread
    let maxHeight: CGFloat

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(chat.sideQuestions.reversed()) { question in
                    HStack(alignment: .top, spacing: 9) {
                        Text(verbatim: "/btw")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .accessibilityLabel("Side question")
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: question.question)
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            switch question.answer {
                            case .waiting: HermesWorkingStatus(status: String(localized: "Working…"))
                            case .answered(let text): HermesMarkdown(source: text)
                            case .failed(let reason):
                                Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                            @unknown default: Text("Failed").foregroundStyle(.orange)
                            }
                        }
                        .font(.system(size: HermesAppearance.shared.textSize))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button { chat.dismiss(question) } label: {
                            Image(systemName: "xmark").frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss side question")
                        .help("Dismiss side question")
                    }
                }
            }
            .padding(10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension TranscriptItem {
    var isChatMessage: Bool {
        switch content {
        case .activity, .notice, .viewNotice, .output, .progress, .approvals, .botAsk, .botAnswer:
            false
        case .user, .assistant, .member, .botMessage, .background, .result, .routine, .pluginCard:
            true
        @unknown default: true
        }
    }
}

private struct HermesHistory: View {
    let chat: ChatThread
    let bot: HermesKit.Contact

    private static func isUser(_ item: TranscriptItem) -> Bool {
        if case .user = item.content { return true }
        return false
    }

    var body: some View {
        let state = chat.state
        let messagesOnly = HermesAppearance.shared.messagesOnly
        let items = messagesOnly ? state.items.filter(\.isChatMessage) : state.items
        let batches = ChatPhotoRuns(items) { item in
            guard item.reactions.isEmpty, let date = item.date, chat.storedSessionID != nil else { return nil }
            let text: String, sender: String
            switch item.content {
            case .assistant(let body): text = body; sender = "assistant"
            case .user(let body): text = body; sender = "user"
            default: return nil
            }
            // Only inspect explicit media lines. Ordinary history stays cheap.
            guard text.hasPrefix("@image:") || text.hasPrefix("MEDIA:") ||
                    text.hasPrefix("![") || text.hasPrefix("[Image attached at:") else { return nil }
            let parts = HermesMediaParts.split(text, item: item, chat: chat).parts
            guard !parts.isEmpty, parts.allSatisfy(\.isImage) else { return nil }
            return .init(sender: sender, turn: nil, date: date)
        }
        TelegramHistory(rows: batches.rows, session: chat.storedSessionID,
                        sendRevision: String(chat.sends), hasEarlier: false, loadingEarlier: false,
                        hasLive: !state.draft.isEmpty || state.isRunning,
                        isUser: Self.isUser, flightID: { .hermes($0.id) },
                        loadEarlier: {}, onFollowing: { _ in },
                        row: { item, previous, next in
            HermesMessage(item: item, previous: previous, next: next, chat: chat, bot: bot, album: batches.albums[item.id])
        }, live: {
            HermesBubble(bot: bot, outgoing: false) {
                if !state.draft.isEmpty {
                    HermesStreamingMarkdown(chat: chat).id(chat.turnsEnded)
                } else {
                    HermesWorkingStatus(status: messagesOnly ? nil : state.live.status)
                }
            }
        }, empty: {
            if items.isEmpty, !state.isRunning {
                switch chat.phase {
                case .loading: ProgressView("Opening chat…")
                case .ready:
                    VStack(spacing: 9) {
                        HermesAvatar(bot: bot, size: 58)
                        Text(bot.name).font(.headline)
                        Text("Start a conversation").foregroundStyle(.secondary)
                    }
                case .failed: EmptyView()
                }
            }
        })
    }
}

/// Keep the spring mounted even while closed. The bot bar stays at the top
/// while only the conversation follows the moving bottom edge of the notch.
private struct ChatReveal: ViewModifier, Animatable {
    let height: CGFloat
    var animatableData: CGFloat

    init(height: CGFloat) {
        self.height = height
        animatableData = height
    }

    func body(content: Content) -> some View {
        content.environment(\.chatRevealOffset, animatableData - height)
    }
}

/// Clip the moving transcript and composer below the fixed header. Keep their
/// layout and send-animation coordinates at the destination size throughout.
struct ChatConversationReveal: ViewModifier {
    @Environment(\.chatRevealOffset) private var offset

    func body(content: Content) -> some View {
        content
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
            .offset(y: offset)
            .clipped()
    }
}

extension View {
    func chatReveal(size: CGSize, surfaceHeight: CGFloat) -> some View {
        frame(width: size.width, height: size.height)
            // Keep a constant center even when the closed slot has zero width.
            // Both frames must be inside the non-animated layout transaction.
            .frame(width: HermesChatLayout.maximum.width)
            .transaction(value: size) { $0.animation = nil }
            .modifier(ChatReveal(height: surfaceHeight))
            .clipped()
    }
}

// Collected in one layout pass so resizing the viewport never counts as
// a change in the height of the editor, bot bar or other controls.
struct ChatPreviewMetrics: PreferenceKey, Equatable {
    var surface: CGFloat = 0
    var viewport: CGFloat = 0
    var recent: CGFloat = 0
    var hasMessages = false
    var session: String?
    var sendRevision: String?
    static let defaultValue = Self()

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.surface += next.surface
        value.viewport += next.viewport
        value.recent += next.recent
        value.session = next.session ?? value.session
        value.sendRevision = next.sendRevision ?? value.sendRevision
        value.hasMessages = value.hasMessages || next.hasMessages
    }

    var height: CGFloat? {
        // Keep the current target until the message heights are available.
        guard viewport > 0, surface > viewport, !hasMessages || recent > 0 else { return nil }
        return HermesChatLayout.previewHeight(controls: surface - viewport, recent: recent)
    }
}

protocol ChatExpansionTarget: AnyObject { @MainActor func expandChat() }

extension EnvironmentValues {
    @Entry fileprivate var chatRevealOffset: CGFloat = 0
    @Entry var chatPreview = false
    @Entry var chatPreviewLimit = HermesChatLayout.maximum.height
    @Entry var expandTranscript: (any ChatExpansionTarget)? = nil
    @Entry var chatActive = true
}

extension View {
    func measureChatPreview(_ metric: WritableKeyPath<ChatPreviewMetrics, CGFloat>, when enabled: Bool) -> some View {
        background {
            if enabled {
                GeometryReader { proxy in
                    let value = ChatPreviewMetrics.measuring(metric, height: proxy.size.height)
                    Color.clear.preference(key: ChatPreviewMetrics.self, value: value)
                }
            }
        }
    }
}

private extension ChatPreviewMetrics {
    static func measuring(_ metric: WritableKeyPath<Self, CGFloat>, height: CGFloat) -> Self {
        var result = Self()
        result[keyPath: metric] = height
        return result
    }
}

/// The single scroll document for both chat backends. The adapter supplies
/// currently projected rows and the next page; AppKit anchor preservation,
/// follow behavior and send-flight geometry have no backend-specific branches.
struct TelegramHistory<Row: Identifiable, RowContent: View, LiveContent: View, EmptyContent: View>: View where Row.ID: Sendable {
    let rows: [Row]
    let session: String?
    let sendRevision: String
    let hasEarlier: Bool
    let loadingEarlier: Bool
    let hasLive: Bool
    let isUser: (Row) -> Bool
    let flightID: (Row) -> ChatFlightID?
    let loadEarlier: () async -> Void
    let onFollowing: (Bool) -> Void
    @ViewBuilder let row: (Row, Row?, Row?) -> RowContent
    @ViewBuilder let live: () -> LiveContent
    @ViewBuilder let empty: () -> EmptyContent
    @Environment(HermesSendFlight.self) private var flight
    @Environment(\.chatPreview) private var previewing
    @Environment(\.expandTranscript) private var expand
    @Environment(\.chatPreviewLimit) private var previewLimit
    @State private var tailCount = 5
    @State private var measuredTurn: CGFloat = 0
    @State private var history = HermesHistoryWindow()
    @State private var following = true
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var pageAnchor: Row.ID?
    @State private var scrolling = false
    @State private var bottomAtGestureStart: CGFloat?
    @State private var pageTask: Task<Void, Never>?

    private static func atEnd(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentSize.height <= geometry.containerSize.height ||
            geometry.visibleRect.maxY >= geometry.contentSize.height - 12
    }

    var body: some View {
        // Keep a small, exactly measured suffix mounted even if the opening
        // viewport is only one line tall. Grow it only for short rows in a
        // longer turn. Older pages never participate in preview measurement.
        let turnStart = HermesChatLayout.previewStart(in: rows, hasLive: hasLive, isUser: isUser)
        let tail = max(0, rows.count - tailCount)
        let start = min(history.start(for: rows.count), tail)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if start > 0 || hasEarlier {
                    Button {
                        guard !loadingEarlier else { return }
                        // A whole server page can consist of filtered activity.
                        // Keep paging available even without a row to anchor.
                        guard rows.indices.contains(start) else {
                            pageTask?.cancel()
                            pageTask = Task { await loadEarlier() }
                            return
                        }
                        let anchor = rows[start].id
                        following = false
                        pageAnchor = anchor
                        pageTask?.cancel()
                        history.loadEarlier(before: start)
                        pageTask = Task {
                            if start == 0 { await loadEarlier() }
                            guard !Task.isCancelled, pageAnchor == anchor else { return }
                            position.scrollTo(id: anchor, anchor: .top)
                        }
                    } label: {
                        Label("Load earlier messages", systemImage: "chevron.up")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.white.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain).disabled(loadingEarlier)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4).padding(.bottom, 6)
                }
                if start == tail {
                    recentRows(from: tail, start: start, turnStart: turnStart)
                        .scrollTargetLayout()
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows.enumerated().dropFirst(start).prefix(tail - start), id: \.element.id) { index, item in
                            message(index, item, start: start, measure: false)
                        }
                        recentRows(from: tail, start: start, turnStart: turnStart)
                    }
                    .scrollTargetLayout()
                }
            }
            .padding(.horizontal, 3).padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .measureChatPreview(\.viewport, when: previewing)
        .transformPreference(ChatPreviewMetrics.self) { metrics in
            // LazyVStack can discard preferences when its visible children
            // change. Publish the completed measurement from the viewport.
            metrics.recent = previewing ? measuredTurn : 0
            metrics.session = session
            metrics.sendRevision = sendRevision
            metrics.hasMessages = previewing && (!rows.isEmpty || hasLive)
        }
        .background { if let expand { ChatScrollTrigger(expand: expand.expandChat) } }
        .accessibilityActions {
            if let expand { Button("Expand chat", action: expand.expandChat) }
        }
        .overlay { empty() }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FlightSpace.chat)) } action: { frame in
            let resized = frame.height != flight.viewport.height
            flight.viewport = frame
            // AppKit can resize the clip without publishing new scroll geometry.
            if resized && previewing && following && !scrolling { position.scrollTo(edge: .bottom) }
        }
        .hermesFlightViewport()
        .replyLanding(.viewport)
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(previewing || (following && !scrolling) ? .bottom : nil, for: .sizeChanges)
        .onScrollPhaseChange { _, phase, context in
            switch phase {
            case .tracking, .interacting, .decelerating:
                pageAnchor = nil
                if !scrolling { bottomAtGestureStart = Self.atEnd(context.geometry) ? context.geometry.visibleRect.maxY : nil }
                flight.scrolling = true
                flight.cancel()
                scrolling = true
            case .idle:
                if scrolling {
                    following = Self.atEnd(context.geometry)
                    if !following, let bottomAtGestureStart,
                       context.geometry.visibleRect.maxY > bottomAtGestureStart { jumpToLatest() }
                }
                bottomAtGestureStart = nil
                flight.scrolling = false
                scrolling = false
            default: break
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            previewing ? max(0, geometry.contentSize.height - geometry.visibleRect.maxY) : 0
        } action: { _, gap in
            if previewing, gap > 1, following, !scrolling, pageAnchor == nil {
                position.scrollTo(edge: .bottom)
            }
        }
        .onScrollGeometryChange(for: Bool.self) { Self.atEnd($0) } action: { _, atEnd in
            flight.nearBottom = atEnd
            if atEnd || scrolling { following = atEnd }
        }
        .onChange(of: following, initial: true) { _, latest in
            if !latest { history.pin(start: start) }
            onFollowing(latest)
        }
        .onChange(of: previewing) { _, showing in
            if showing { resetPosition() }
            else { flight.cancel() }
        }
        .onChange(of: session) { measuredTurn = 0; tailCount = 5; history.reset(); resetPosition() }
        .onChange(of: HermesAppearance.shared.messagesOnly) { history.reset(); resetPosition() }
        .onChange(of: rows.isEmpty) { _, empty in if empty { history.reset(); resetPosition() } }
        .onChange(of: sendRevision) { jumpToLatest() }
        .onChange(of: rows.last?.id) {
            if let active = flight.active, rows.last.flatMap(flightID) != active.target { flight.cancel() }
        }
        .onDisappear { pageTask?.cancel() }
        .overlay(alignment: .bottom) {
            if !following {
                Button { jumpToLatest() } label: {
                    Label("Latest", systemImage: "arrow.down")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain).padding(.bottom, 4)
            }
        }
    }

    private func recentRows(from tail: Int, start: Int, turnStart: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows.enumerated().dropFirst(tail), id: \.element.id) { index, item in
                message(index, item, start: start, measure: previewing && index >= turnStart)
            }
            if hasLive {
                VStack(alignment: .leading, spacing: 0) { live() }
                    .fixedSize(horizontal: false, vertical: true)
                    .measureChatPreview(\.recent, when: previewing)
                    .offset(y: flight.historyOffset)
                    .background {
                        LiveReplyAnchor { following && !scrolling }.allowsHitTesting(false)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previous, current in
                        if following && !scrolling && current > previous { position.scrollTo(edge: .bottom) }
                    }
            }
        }
        .onPreferenceChange(ChatPreviewMetrics.self) { measured in
            guard previewing else { return }
            if tail > turnStart, measured.recent < previewLimit {
                // Estimate only the next batch size. The viewport is always
                // sized from real layout, even for wildly different row heights.
                let average = max(1, measured.recent / CGFloat(tailCount))
                let batch = min(tailCount, Int(ceil((previewLimit - measured.recent) / average)))
                tailCount = min(rows.count - turnStart, tailCount + batch)
            } else if measured.recent > 0 || rows.isEmpty {
                measuredTurn = measured.recent
            }
        }
    }

    private func message(_ index: Int, _ item: Row, start: Int, measure: Bool) -> some View {
        let next = index + 1 < rows.count ? rows[index + 1] : nil
        // A single message can produce several bubbles (including
        // nested code scroll views). Give the stack one stable
        // child and one measured height per message ID.
        return VStack(alignment: .leading, spacing: 0) {
            row(item, index > start ? rows[index - 1] : nil, next)
        }
            .fixedSize(horizontal: false, vertical: true)
            .measureChatPreview(\.recent, when: measure)
            .background {
                if pageAnchor == item.id { PageAnchor(id: item.id, pending: $pageAnchor).allowsHitTesting(false) }
            }
            .offset(y: flightID(item) == flight.active?.target ? 0 : flight.historyOffset)
            .onGeometryChange(for: CGFloat.self) { proxy in
                index >= rows.count - 2 ? proxy.frame(in: .named(FlightSpace.chat)).maxY : 0
            } action: { before, after in
                if let next, let id = flightID(next), flight.active?.target == id, before > 0 {
                    flight.moveHistory(by: before - after)
                }
            }
    }

    private func resetPosition() {
        pageTask?.cancel()
        pageAnchor = nil
        flight.scrolling = false
        flight.cancel()
        scrolling = false
        bottomAtGestureStart = nil
        jumpToLatest()
    }

    private func jumpToLatest() {
        pageAnchor = nil
        following = true
        position.scrollTo(edge: .bottom)
    }
}
/// SwiftUI can bring the requested ID into view at the bottom when rows are
/// prepended. Measure the actual row after AppKit commits the new document.
private struct PageAnchor<ID: Hashable>: NSViewRepresentable {
    let id: ID
    @Binding var pending: ID?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            guard pending == id, let view, view.window != nil, !view.bounds.isEmpty,
                  let scroll = view.enclosingScrollView, let document = scroll.documentView else { return }
            let top = document.convert(view.bounds, from: view).minY
            let clip = scroll.contentView
            guard abs(top - scroll.documentVisibleRect.minY) > 1 else { return }
            var bounds = clip.bounds
            bounds.origin.y = top
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }
}

/// On macOS 26 a bottom-aligned reply can outgrow its viewport before
/// AppKit commits the new scroll range. Check the real document after layout,
/// only on growth of the live bubble and never while reading older text.
private struct LiveReplyAnchor: NSViewRepresentable {
    let following: () -> Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.following = following }

    final class Anchor: NSView {
        var following: () -> Bool = { false }

        override func setFrameSize(_ size: NSSize) {
            let grew = size.height > frame.height
            super.setFrameSize(size)
            guard grew else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, following(),
                      let scroll = enclosingScrollView, let document = scroll.documentView,
                      scroll.documentVisibleRect.maxY < document.bounds.maxY - 12 else { return }
                document.scrollToVisible(NSRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
            }
        }
    }
}

/// HermesKit announces the first word and completion but skips most delta
/// notifications. A single visible bubble samples the latest snapshot. Slow
/// parses coalesce incoming deltas instead of keeping a queue of stale frames.
private struct HermesStreamingMarkdown: View {
    let chat: ChatThread
    @Environment(\.chatActive) private var active
    @State private var blocks: [HermesMarkdownBlock] = []

    var body: some View {
        HermesMarkdownBody(blocks: blocks)
            .task(id: active) {
                guard active else { return }
                var last: String?
                while !Task.isCancelled {
                    let source = chat.state.draft
                    if last != source {
                        let snapshot = await Task.detached(priority: .userInitiated) {
                            HermesMarkdownBlock.parse(source)
                        }.value
                        guard !Task.isCancelled else { return }
                        last = source
                        blocks = snapshot
                    }
                    guard chat.state.isRunning else { return }
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }
    }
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
            // A nested code block owns its scroll gesture.
            if let root = window.contentView,
               let hit = root.hitTest(root.convert(event.locationInWindow, from: nil)),
               let inner = hit.enclosingScrollView, inner.enclosingScrollView != nil { return event }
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
