import AVFoundation
import Observation

/// A mounted bubble owns its prepared audio. Only the current message (playing or
/// paused) also survives the bubble, so closing the notch needs no background UI.
@MainActor @Observable
final class HermesVoiceClip: NSObject, AVAudioPlayerDelegate {
    struct Key: Hashable {
        let gateway: String
        let botID: String
        let profile: String
        let path: String
        let messageID: Int
        let rowID: Int?

        // History can be re-indexed on reconnect. Live messages only have a local
        // ID until the gateway supplies its stored row.
        func matches(_ other: Key) -> Bool {
            guard gateway == other.gateway, botID == other.botID,
                  profile == other.profile, path == other.path else { return false }
            if let rowID, let stored = other.rowID { return rowID == stored }
            return messageID == other.messageID
        }
    }

    private static var current: HermesVoiceClip?

    static func active(for key: Key) -> HermesVoiceClip? {
        guard let current, current.key.matches(key) else { return nil }
        return current
    }

    static func stopCurrent() { current?.stop() }
    static func pauseCurrent() { current?.pause() }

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

    func toggle() {
        if playing { return pause() }
        if Self.current !== self { Self.stopCurrent() }
        if player.currentTime >= duration { seek(to: 0) }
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
