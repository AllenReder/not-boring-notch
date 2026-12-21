import AVFoundation
import Observation

/// A mounted bubble owns its prepared audio. Only the current message (playing or
/// paused) also survives the bubble, so closing the notch needs no background UI.
@MainActor @Observable
final class HermesVoiceClip: NSObject, AVAudioPlayerDelegate {
    enum Key: Hashable {
        case hermes(file: HermesMediaFile, messageID: Int, rowID: Int?)
        case maus(ChatMediaSource.ID)

        // Hermes history can be re-indexed; the companion exposes stable message IDs.
        func matches(_ other: Key) -> Bool {
            switch (self, other) {
            case let (.hermes(file, message, row), .hermes(otherFile, otherMessage, otherRow)):
                guard file == otherFile else { return false }
                if let row, let otherRow { return row == otherRow }
                return message == otherMessage
            case let (.maus(id), .maus(otherID)): return id == otherID
            default: return false
            }
        }
    }

    private static var current: HermesVoiceClip?

    static func active(for key: Key) -> HermesVoiceClip? {
        guard let current, current.key.matches(key) else { return nil }
        return current
    }

    static func stopPreviewIfNeeded(_ allowed: (String) -> Bool) {
        if let bot = current?.previewBot, !allowed(bot) { stopCurrent() }
    }

    static func stopCurrent() { current?.stop() }
    static func pauseCurrent() { current?.pause() }

    private var previewBot: String?
    private let key: Key
    private let player: AVAudioPlayer
    let levels: [CGFloat]
    private(set) var playing = false
    private(set) var failed = false
    private var pausedAt: TimeInterval = 0

    var duration: TimeInterval { player.duration }
    var elapsed: TimeInterval { playing ? player.currentTime : pausedAt }

    init(key: Key, player: AVAudioPlayer, levels: [CGFloat]) {
        self.key = key
        self.player = player
        self.levels = levels
        super.init()
        player.delegate = self
    }

    func toggle(previewBot: String? = nil) {
        if playing { return pause() }
        if Self.current !== self { Self.stopCurrent() }
        if player.currentTime >= duration { seek(to: 0) }
        self.previewBot = previewBot
        playing = player.play()
        failed = !playing
        Self.current = playing ? self : nil
    }

    func seek(to time: TimeInterval) {
        pausedAt = min(max(0, time), duration)
        player.currentTime = pausedAt
    }

    private func pause() {
        guard playing else { return }
        player.pause()
        pausedAt = player.currentTime
        playing = false
    }

    private func stop() {
        if Self.current === self { Self.current = nil }
        player.stop()
        playing = false
        seek(to: 0)
    }

    // Completion belongs to this specific clip, even when the bubble is offscreen.
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.playing, !self.player.isPlaying else { return }
            self.failed = !flag
            self.stop()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.failed = true
            self?.stop()
        }
    }
}
