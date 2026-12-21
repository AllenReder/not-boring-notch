//
//  NotchChannel.swift
//  NotBoringNotch
//
//  The notch's end of the Notch Channel: the banner on screen, the ones waiting, the Inbox, and
//  the listener an external process delivers to.
//

import AppKit
import Combine
import Defaults
import Foundation
import Intents
import SwiftUI

/// The Notch Channel: a loopback HTTP port an external process posts notifications to.
///
/// The ordering policy lives in `BannerQueue`, what is kept in `NotificationInbox`, and the wire
/// contract in `ChannelNotification`; this type owns the parts that are none of those — the
/// listener's lifecycle, the Channel Token, the discovery file, the Inbox on disk, and the clock
/// that ends a banner's turn.
@MainActor
final class NotchChannel: ObservableObject {
    static let shared = NotchChannel()

    enum Status: Equatable {
        case off
        case listening(port: UInt16)
        /// Why the channel is not listening, ready to show in Settings.
        case failed(String)
    }

    /// What the sender is told it can reach, and with what.
    struct Discovery: Codable {
        let port: Int
        let token: String
        /// The v1 endpoint, which every client written before v2 reads.
        let endpoint: String
        /// Where every v2 route hangs from.
        let baseURL: String

        enum CodingKeys: String, CodingKey {
            case port, token, endpoint
            case baseURL = "base_url"
        }
    }

    @Published private var banners = BannerQueue()
    @Published private(set) var inbox = NotificationInbox()
    /// The agent sessions the hooks and the pi extension have told the notch about.
    @Published private(set) var agents = AgentStore()
    @Published private(set) var status: Status = .off
    /// Where the port and token are published for clients to read, once the channel is up.
    @Published private(set) var discoveryPath: String?
    /// The notification the Inbox should bring into view when it next appears: the banner the
    /// user opened the notch over.
    @Published var focusedID: String?

    /// The banner the closed notch is showing, if any.
    var visibleBanner: ChannelNotification? { banners.visible }

    /// Whether the Inbox tab is on screen right now. Anything delivered while it is goes straight
    /// into the list the user is looking at, rather than into a banner they would see on close.
    var isInboxOnScreen = false {
        didSet {
            if isInboxOnScreen { markInboxRead() }
        }
    }

    private let server = ChannelServer()
    private var focusWatch: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var replyReaders = Set<ObjectIdentifier>()
    private var deadline: ContinuousClock.Instant?
    private var remaining: Duration = .zero
    /// The banner whose clock is running, so that drawing the same one again does not refund its
    /// duration.
    private var clocked: ChannelNotification?
    /// The banner that was on screen when the user opened the notch. Opening it is looking at it.
    private var seenBannerID: String?
    private var cancellables = Set<AnyCancellable>()
    private var started = false
    /// Runs while there are sessions to watch.
    private var agentSweepTask: Task<Void, Never>?
    let approvals = AgentApprovalGate()

    /// How the notch learns which agent processes still exist: given their pids, the start time of
    /// each one that does. A pid left out has exited.
    ///
    /// This is the hook point for the XPC helper, which can look at processes the sandbox cannot.
    /// Until something sets it, liveness is unknown and no session is removed on its account.
    var agentLiveness: (([Int32]) async -> [Int32: Date]?)?

    /// How the notch learns what T3 Code calls its threads: given thread ids, the title of each one
    /// T3 Code could name. The hook point for the XPC helper, which can run T3 Code's CLI.
    var t3ThreadTitles: (([String]) async -> [String: String])?

    /// How often the sessions are checked against the processes behind them.
    static let agentSweepInterval: Duration = .seconds(10)

    private init() {}

    /// Applies the current settings, then keeps applying them as they change.
    func start() {
        guard !started else { return }
        started = true

        let center = INFocusStatusCenter.default
        if center.authorizationStatus == .notDetermined {
            center.requestAuthorization { _ in
                Task { @MainActor in self.silenceIfFocused() }
            }
        }

        // A request accepted just before the channel was turned off arrives here just after. The
        // check is made on arrival, so turning the channel off cannot be undone by a late delivery.
        server.onNotification = { [weak self] notification in
            Task { @MainActor in
                guard let self, self.isEnabled else { return }
                self.deliver(notification)
            }
        }
        server.onWithdraw = { [weak self] id in
            Task { @MainActor in
                guard let self, self.isEnabled else { return }
                self.withdraw(id: id)
            }
        }
        server.onAgentEvent = { [weak self] envelope in
            // Queued on the main queue itself rather than through a Task: the hooks of one session
            // are a state machine's input, and their order is the point.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled else { return }
                    self.handle(envelope)
                }
            }
        }
        server.onStateChange = { [weak self] state in
            Task { @MainActor in self?.apply(state) }
        }

        // `options` defaults to `[.initial]`, which fires the moment we subscribe — applying the same
        // settings a second and then a third time, back to back. `[]` means "only when the value
        // actually changes", so the explicit call at the end of this method is the only initial
        // application. Starting a listener twice in a row is what cost the channel its port (see
        // ChannelServerTests).
        Defaults.publisher(.notchChannelEnabled, options: []).sink { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }.store(in: &cancellables)

        // Every keystroke in the port field is a change, and each one would stop and restart the
        // listener. Only the value the user settles on should cause a rebind.
        Defaults.publisher(.notchChannelPort, options: [])
            .debounce(for: .milliseconds(600), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.applySettings() }
            }
            .store(in: &cancellables)

        Defaults.publisher(.notchChannelKeepsHistory, options: []).sink { [weak self] change in
            Task { @MainActor in
                guard let self else { return }
                if change.newValue {
                    self.saveInbox()
                } else {
                    self.removeInboxFile()
                }
            }
        }.store(in: &cancellables)

        loadInbox()
        applySettings()
    }

    /// When the app quits. The files that point clients at the listener go with it, so a hook
    /// finds no notch instead of sending its payload and the token to whatever takes the port next.
    func stop() {
        focusWatch?.cancel()
        approvals.cancelAll()
        server.stop()
        removeDiscoveryFiles()
    }

    // MARK: - Settings

    var port: Int { Defaults[.notchChannelPort] }
    var token: String { Defaults[.notchChannelToken] }
    var isEnabled: Bool { Defaults[.notchChannelEnabled] }

    /// Stopping the external listener hides its Inbox history without losing it.
    var visibleInbox: NotificationInbox { isEnabled ? inbox : inbox.hermesOnly }

    var hasHermesActivity: Bool {
        agents.sessions.values.contains { $0.agent == .hermes }
            || inbox.items.contains { $0.open?.isHermes == true }
    }

    var endpoint: String { Self.baseURL(port: port) + "/v2/notifications" }

    private static func baseURL(port: Int) -> String {
        "http://127.0.0.1:\(port)"
    }

    func regenerateToken() {
        Defaults[.notchChannelToken] = Self.newToken()
        applySettings()

        // The socket does not change for a new token, so nothing will report `.ready` again. The
        // discovery file has to be rewritten here, or a client would keep reading a retired token.
        if case let .listening(port) = status {
            writeDiscoveryFiles(port: port)
        }
    }

    private func applySettings() {
        guard started else { return }

        guard Defaults[.notchChannelEnabled] else {
            server.stop()
            // Hermes reaches the notch in-process and does not use this listener.
            if banners.visible?.open?.isHermes != true {
                resetClock()
                seenBannerID = nil
            }
            approvals.cancelAll()
            agentSweepTask?.cancel()
            agentSweepTask = nil
            withAnimation(.smooth(duration: 0.35)) {
                banners.update { $0.open?.isHermes == true ? $0 : nil }
                var remaining = AgentStore()
                remaining.replaceHermesSessions(agents.sessions.values.filter { $0.agent == .hermes })
                agents = remaining
            }
            status = .off
            removeDiscoveryFiles()
            return
        }

        server.start(port: UInt16(clamping: Defaults[.notchChannelPort]), token: currentToken())
    }

    private func apply(_ state: ChannelServer.State) {
        switch state {
        case let .ready(port):
            status = .listening(port: port)
            writeDiscoveryFiles(port: port)
        case let .failed(reason):
            status = .failed(reason)
            removeDiscoveryFiles()
        }
    }

    /// The token is created on first use and kept, so a client that has read the discovery file
    /// keeps working across launches.
    private func currentToken() -> String {
        let existing = Defaults[.notchChannelToken]
        guard existing.isEmpty else { return existing }
        let token = Self.newToken()
        Defaults[.notchChannelToken] = token
        return token
    }

    private static func newToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    // MARK: - Files

    /// `Application Support/NotBoringNotch/` is the directory the app keeps its own state in; the
    /// shelf lives beside it.
    private static let directoryName = "NotBoringNotch"

    /// The discovery file's current name, and the name v1 clients were told to read. Both are
    /// written with the same content, so neither kind of client has to change.
    private static let discoveryFileNames = ["notch-channel.json", "reminder-channel.json"]
    private static let inboxFileName = "notch-channel-inbox.json"

    private static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    private func writeDiscoveryFiles(port: UInt16) {
        guard let directory = Self.directory else { return }
        let discovery = Discovery(port: Int(port), token: token,
                                  endpoint: Self.baseURL(port: Int(port)) + "/reminder",
                                  baseURL: Self.baseURL(port: Int(port)))
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(discovery)
            for name in Self.discoveryFileNames {
                try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            }
            discoveryPath = directory.appendingPathComponent(Self.discoveryFileNames[0]).path
        } catch {
            discoveryPath = nil
        }
    }

    private func removeDiscoveryFiles() {
        guard let directory = Self.directory else { return }
        for name in Self.discoveryFileNames {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        discoveryPath = nil
    }

    /// Writes happen off the main thread, in order, so a burst of deliveries cannot reorder them.
    private let inboxWriter = DispatchQueue(label: "com.allenreder.notboringnotch.notch-channel.inbox")

    private func loadInbox() {
        guard Defaults[.notchChannelKeepsHistory],
              let url = Self.directory?.appendingPathComponent(Self.inboxFileName),
              let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(NotificationInbox.self, from: data) else {
            return
        }
        inbox = stored
    }

    private func saveInbox(unlessUnchangedFrom previous: NotificationInbox? = nil) {
        guard Defaults[.notchChannelKeepsHistory], let directory = Self.directory else { return }
        let stored = inbox.forPersistence
        guard previous?.forPersistence != stored, let data = try? JSONEncoder().encode(stored) else { return }
        let url = directory.appendingPathComponent(Self.inboxFileName)
        inboxWriter.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func removeInboxFile() {
        guard let url = Self.directory?.appendingPathComponent(Self.inboxFileName) else { return }
        inboxWriter.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Delivery

    /// Custom notch banners don't pass through Notification Center. Check
    /// Focus at delivery and again before drawing a previously queued banner.
    @discardableResult
    private func silenceIfFocused() -> Bool {
        let center = INFocusStatusCenter.default
        // Keep arrivals quiet while the system permission sheet is open.
        guard center.authorizationStatus == .notDetermined ||
                center.focusStatus.isFocused == true else { return false }
        if banners.visible != nil {
            resetClock()
            seenBannerID = nil
            replyReaders.removeAll()
            banners.removeAll()
        }
        return true
    }

    // Check for a change while a banner is visible, including while its
    // dismissal clock is paused. Idle windows don't need a polling timer.
    private func watchFocusWhilePresenting() {
        guard focusWatch == nil else { return }
        focusWatch = Task { [weak self] in
            defer { self?.focusWatch = nil }
            while self?.banners.visible != nil {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, self.banners.visible != nil else { return }
                if self.silenceIfFocused() { return }
            }
        }
    }

    func deliver(_ notification: ChannelNotification) {
        let previous = inbox
        let delivery = BannerQueue.Delivery(notification, focused: silenceIfFocused(), inboxOpen: isInboxOnScreen)
        let leavesTheBanner = delivery != .banner
        if leavesTheBanner, banners.visible?.id == notification.id { resetClock() }

        withAnimation(.smooth(duration: 0.35)) {
            inbox.deliver(notification, read: isInboxOnScreen)

            if leavesTheBanner {
                // Either it never asked for a banner, or the user is already reading the list it
                // just landed in. A banner it may have had under this id goes too.
                banners.remove(id: notification.id)
            } else {
                banners.enqueue(notification)
            }
        }

        if delivery == .inboxSound { playAlert() }
        if delivery == .banner { watchFocusWhilePresenting() }
        saveInbox(unlessUnchangedFrom: previous)
    }

    /// The sender took it back: it leaves the banner and the Inbox alike.
    func withdraw(id: String) {
        let previous = inbox
        if banners.visible?.id == id { resetClock() }
        withAnimation(.smooth(duration: 0.35)) {
            banners.remove(id: id)
            inbox.remove(id: id)
        }
        saveInbox(unlessUnchangedFrom: previous)
    }

    // MARK: - Agents

    /// A hook from an agent. What it changes about the session is `AgentReducer`'s business; what
    /// the user should hear about it goes through the same pipeline as any notification.
    func handle(_ envelope: AgentEnvelope) {
        approvals.receive(envelope, session: agents.sessions[envelope.key]) { [weak self] event in
            self?.applyAgentEvent(event, now: Date())
        }
    }

    private func applyAgentEvent(_ envelope: AgentEnvelope, now: Date) {
        let effects = withAnimation(.smooth(duration: 0.35)) {
            agents.apply(envelope, now: now)
        }
        carryOut(effects, now: now)
        scheduleAgentSweep()
        askThreadTitles(now: now)
    }

    /// Checks the sessions against their processes once, and settles the ones that have gone.
    func sweepAgents(now: Date = Date()) async {
        // Hooks keep arriving while the helper answers, so the answer covers only what was asked.
        let asked = agents.pids
        let alive = await agentLiveness?(asked) ?? nil
        let effects = withAnimation(.smooth(duration: 0.35)) {
            agents.sweep(asked: asked, alive: alive, now: now)
        }
        for case let .calmed(key) in effects { approvals.cancel(key) }
        carryOut(effects, now: now)
        askThreadTitles(now: now)
    }

    /// Asks T3 Code for the titles of the threads that are due. A notification already delivered
    /// keeps the title it had.
    private func askThreadTitles(now: Date) {
        guard let lookup = t3ThreadTitles else { return }
        let due = agents.takeThreadsDueForTitles(now: now)
        guard !due.isEmpty else { return }
        Task { [weak self] in
            let titles = await lookup(due)
            guard let self, !titles.isEmpty else { return }
            withAnimation(.smooth(duration: 0.35)) { self.agents.setThreadTitles(titles) }
        }
    }

    private func carryOut(_ effects: [AgentEffect], now: Date) {
        for effect in effects {
            switch AgentNotifications.outcome(for: effect, now: now) {
            case let .deliver(notification):
                deliver(notification)
            case let .withdraw(id):
                // Most sessions never waited, so most withdrawals have nothing to take back.
                let isShown = inbox.notification(id: id) != nil || banners.visible?.id == id
                    || banners.waiting.contains { $0.id == id }
                if isShown { withdraw(id: id) }
            }
        }
    }

    /// Sessions are watched only while there are some.
    private func scheduleAgentSweep() {
        guard agentSweepTask == nil, agents.needsSweep else { return }
        agentSweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.agentSweepInterval)
                guard !Task.isCancelled, let self else { return }
                await self.sweepAgents()
                if !self.agents.needsSweep {
                    self.agentSweepTask = nil
                    return
                }
            }
        }
    }

    /// Brings the user back to the session: its T3 thread, or the app it runs in.
    func jump(to session: AgentSession, on model: NotchViewModel) {
        guard let target = session.jumpTarget else { return }
        perform(target, on: model)
    }

    // MARK: - In-process chats

    func replaceHermesSessions(_ active: [AgentSession]) {
        var updated = agents
        updated.replaceHermesSessions(active)
        guard updated != agents else { return }
        withAnimation(.smooth(duration: 0.35)) { agents = updated }
    }

    /// Also check the banner queue. A pinned request can outlive its row in a full Inbox.
    func clearHermesAlerts(botID: String? = nil, requestID: String? = nil) {
        updateNotifications { notification in
            guard case let .hermes(_, bot) = notification.open else { return notification }
            if let botID, botID != bot { return notification }
            if let requestID, notification.id != HermesActivity.waitID(requestID) { return notification }
            return nil
        }
    }

    /// Update all copies together so changing preview settings also protects queued banners.
    /// Hermes notifications are never persisted by the channel.
    func updateNotifications(_ transform: (ChannelNotification) -> ChannelNotification?) {
        var queue = banners
        queue.update(transform)
        if queue.visible != banners.visible {
            resetClock()
            if queue.visible?.id != seenBannerID { seenBannerID = nil }
        }
        if queue.visible != banners.visible || queue.waiting != banners.waiting { banners = queue }
        var rows = inbox
        rows.update(transform)
        if rows != inbox { inbox = rows }
    }

    /// A direct click on the banner goes straight to Chat.
    func openHermes(_ notification: ChannelNotification, on model: NotchViewModel) -> Bool {
        guard case let .hermes(gatewayID, botID) = notification.open,
              HermesActivityBridge.shared.open(gatewayID: gatewayID, botID: botID, on: model) else { return false }
        remove(id: notification.id)
        return true
    }

    // MARK: - The banner

    /// Called by the view drawing the banner, which is the one place its clock can start. A banner
    /// that arrives while the notch is hidden keeps its whole duration for when it appears. Drawing
    /// it again does not restart the clock; a sender replacing its content under the same id does.
    func startShowing(_ notification: ChannelNotification) {
        guard banners.visible == notification, clocked != notification, !silenceIfFocused() else { return }
        clocked = notification

        if notification.sound == .standard {
            playAlert()
        }

        dismissTask?.cancel()
        deadline = nil
        remaining = .seconds(notification.duration)
        if replyReaders.isEmpty || notification.chatReplyPreview == nil {
            scheduleDismissal(of: notification)
        }
    }

    func setReadingReply(_ reading: Bool, on model: NotchViewModel) {
        let owner = ObjectIdentifier(model)
        if reading {
            guard replyReaders.insert(owner).inserted, let deadline,
                  let clocked, clocked.chatReplyPreview != nil else { return }
            remaining = max(.zero, ContinuousClock.now.duration(to: deadline))
            self.deadline = nil
            dismissTask?.cancel()
            dismissTask = nil
        } else if replyReaders.remove(owner) != nil, replyReaders.isEmpty,
                  deadline == nil, let clocked, clocked == banners.visible, clocked.chatReplyPreview != nil {
            scheduleDismissal(of: clocked)
        }
    }

    private func scheduleDismissal(of notification: ChannelNotification) {
        let end = ContinuousClock.now.advanced(by: remaining)
        deadline = end
        dismissTask = Task { [weak self] in
            try? await Task.sleep(until: end, clock: .continuous)
            // Only the clock of the banner still on screen ends a turn. One whose banner was
            // replaced or withdrawn meanwhile must not end its successor's.
            guard !Task.isCancelled, let self, self.clocked == notification,
                  self.banners.visible == notification else { return }
            self.endTurn()
        }
    }

    /// The notch is hiding ordinary banners (fullscreen). A time-sensitive one waiting behind an
    /// ordinary one that cannot be shown is let through instead of waiting for fullscreen to end.
    /// Only a banner whose clock has not started steps back: one already on screen has been seen.
    func letTimeSensitiveThrough() {
        guard let visible = banners.visible, clocked?.id != visible.id else { return }
        withAnimation(.smooth(duration: 0.35)) {
            _ = banners.yieldToTimeSensitive()
        }
    }

    /// Whether a time-sensitive banner is waiting behind the one on screen.
    var hasTimeSensitiveWaiting: Bool {
        banners.waiting.contains { $0.level == .timeSensitive }
    }

    private func endTurn() {
        dismissTask = nil
        withAnimation(.smooth(duration: 0.35)) {
            banners.turnEnded()
        }
        if banners.visible?.id != clocked?.id {
            clocked = nil
        }
    }

    func dismissVisibleBanner() {
        resetClock()
        withAnimation(.smooth(duration: 0.35)) {
            banners.dismissVisible()
        }
    }

    private func resetClock() {
        deadline = nil
        dismissTask?.cancel()
        dismissTask = nil
        clocked = nil
    }

    /// The notch opened over a banner: the user is looking at it, and the Inbox should show it.
    /// Returns whether there was one, so the caller can switch to the Inbox.
    @discardableResult
    func notchOpened(showingBanner banner: ChannelNotification?) -> Bool {
        guard let banner, banner.id == banners.visible?.id else { return false }
        seenBannerID = banner.id
        focusedID = banner.id
        return true
    }

    /// The notch closed. A banner the user opened it over has been seen, and gives way.
    func notchClosed() {
        defer { seenBannerID = nil }
        guard let seen = seenBannerID, seen == banners.visible?.id else { return }
        dismissVisibleBanner()
    }

    // MARK: - The Inbox

    func markInboxRead() {
        let previous = inbox
        let unread = visibleInbox.unread
        guard !unread.isEmpty else { return }
        inbox.markRead(unread)
        saveInbox(unlessUnchangedFrom: previous)
    }

    /// The notification's default action, as a click on it performs. A notification acted on is
    /// done, as on iOS: it leaves the Inbox. One with nowhere to go stays.
    func open(_ notification: ChannelNotification, on model: NotchViewModel) {
        guard let target = notification.clickTarget else { return }
        perform(target, on: model)
        remove(id: notification.id)
    }

    func perform(_ action: ChannelAction, of notification: ChannelNotification) {
        switch action.kind {
        case let .url(url):
            NSWorkspace.shared.open(url)
        case let .copy(text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        remove(id: notification.id)
    }

    /// The user cleared it.
    func remove(id: String) {
        let previous = inbox
        if banners.visible?.id == id { resetClock() }
        withAnimation(.smooth(duration: 0.35)) {
            banners.remove(id: id)
            inbox.remove(id: id)
        }
        saveInbox(unlessUnchangedFrom: previous)
    }

    func clearInbox() {
        let previous = inbox
        guard isEnabled else { return clearHermesAlerts() }
        resetClock()
        withAnimation(.smooth(duration: 0.35)) {
            banners.removeAll()
            inbox.removeAll()
        }
        saveInbox(unlessUnchangedFrom: previous)
    }

    private func perform(_ target: ChannelOpenTarget, on model: NotchViewModel) {
        switch target {
        case let .hermes(gatewayID, botID):
            HermesActivityBridge.shared.open(gatewayID: gatewayID, botID: botID, on: model)
        case let .url(url):
            NSWorkspace.shared.open(url)
        case let .app(identifier):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
                return
            }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func playAlert() {
        guard Bundle.main.url(forResource: "notch", withExtension: "m4a") != nil else { return }
        AudioPlayer().play(fileName: "notch", fileExtension: "m4a")
    }
}
