import AVFoundation
import HermesKit
import SwiftUI

/// One voice message in the visible chat. Another play button takes over playback,
/// and hiding the message releases its player.
struct HermesMediaVoice: View {
    let path: String
    let profile: String
    let transcript: String?
    @State private var player: AVAudioPlayer?
    @State private var elapsed: TimeInterval = 0
    @State private var levels: [CGFloat] = []
    @State private var playing = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var showingTranscript = false
    @MainActor private static weak var current: AVAudioPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: togglePlayback) {
                    ZStack {
                        Circle().fill(.white.opacity(0.16))
                        if failed {
                            Image(systemName: "arrow.clockwise")
                        } else if player == nil {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .offset(x: playing ? 0 : 1)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .disabled(player == nil && !failed)
                .accessibilityLabel(playLabel)
                .help(playLabel)
                VStack(spacing: 3) {
                    waveform
                    HStack(spacing: 6) {
                        if failed {
                            Text("Audio unavailable")
                        } else if let player {
                            Text(Self.clock(playing || elapsed > 0 ? elapsed : player.duration))
                                .monospacedDigit()
                        } else {
                            Text("Voice message")
                        }
                        Spacer()
                        if transcript != nil {
                            Button { showingTranscript.toggle() } label: {
                                Text(showingTranscript ? "Hide transcript" : "Show transcript")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
            }
            if let transcript, showingTranscript {
                Text(verbatim: transcript).textSelection(.enabled)
            }
        }
        .frame(width: 270, alignment: .leading)
        .padding(.vertical, 3)
        .task(id: attempt) { await load() }
        .task(id: playing) {
            guard playing, let player else { return }
            while player.isPlaying {
                elapsed = player.currentTime
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
            if !Task.isCancelled {
                playing = false
                elapsed = 0
                player.currentTime = 0
            }
        }
        .onDisappear {
            player?.stop()
            player = nil
            playing = false
            elapsed = 0
        }
    }

    private var playLabel: Text {
        if failed { return Text("Retry") }
        return playing ? Text("Pause voice message") : Text("Play voice message")
    }

    private var waveform: some View {
        Canvas { context, size in
            let progress = player.map { elapsed / $0.duration } ?? 0
            let count = max(levels.count, 1)
            let stride = size.width / CGFloat(count)
            for (index, sample) in levels.enumerated() {
                let height = max(3, size.height * sample)
                let bar = CGRect(x: CGFloat(index) * stride, y: (size.height - height) / 2,
                                 width: max(1, stride - 2), height: height)
                let passed = Double(index) / Double(count) < progress
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(.white.opacity(passed ? 1 : 0.48)))
            }
        }
        .frame(height: 23)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { event in
            guard let player else { return }
            // Width of the voice strip minus the play button and its spacing.
            seek(to: player.duration * event.location.x / (270 - 34 - 10))
        })
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(Self.clock(elapsed)))
        .accessibilityAdjustableAction { direction in
            seek(to: elapsed + (direction == .increment ? 5 : -5))
        }
    }

    private func seek(to time: TimeInterval) {
        guard let player else { return }
        elapsed = min(max(0, time), player.duration)
        player.currentTime = elapsed
    }

    private func togglePlayback() {
        if failed {
            attempt += 1
        } else if let player {
            if player.isPlaying {
                player.pause()
                elapsed = player.currentTime
                playing = false
            } else {
                if Self.current !== player { Self.current?.stop() }
                Self.current = player
                if player.currentTime >= player.duration { seek(to: 0) }
                playing = player.play()
                failed = !playing
            }
        }
    }

    private func load() async {
        guard player == nil || failed else { return }
        failed = false
        let media = HermesChatStore.shared.model.media
        do {
            let url: URL
            let remote = HermesMediaParts.webURL(path)
            if let remote {
                guard !media.isDemo else { throw GatewayError.disconnected }
                url = try await HermesMediaLoader.webFile(remote)
            } else {
                url = try await media.localFile(at: path, profile: profile)
            }
            defer { if remote != nil { try? FileManager.default.removeItem(at: url) } }
            try Task.checkCancellation()
            let waveform = await Self.waveform(url)
            try Task.checkCancellation()
            let clip = try AVAudioPlayer(contentsOf: url)
            guard clip.duration.isFinite, clip.duration > 0 else { throw GatewayError.invalidResponse }
            levels = waveform
            player = clip
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    /// Sample a bounded window per bar instead of decoding an entire long recording.
    nonisolated static func waveform(_ url: URL) async -> [CGFloat] {
        let count = 44
        let silent = Array(repeating: CGFloat(0.15), count: count)
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048)
        else { return silent }
        let step = max(1, file.length / Int64(count))
        let frames = AVAudioFrameCount(min(2048, step))
        var values: [CGFloat] = []
        for index in 0..<count {
            if Task.isCancelled { return silent }
            file.framePosition = min(file.length - 1, Int64(index) * step)
            guard (try? file.read(into: buffer, frameCount: frames)) != nil,
                  let samples = buffer.floatChannelData?[0] else { return silent }
            let window = UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))
            let energy = window.reduce(Float(0)) { $0 + $1 * $1 }
            values.append(sqrt(CGFloat(energy) / CGFloat(max(window.count, 1))))
        }
        guard let peak = values.max(), peak > 0, peak.isFinite else { return silent }
        return values.map { pow($0 / peak, 0.8) }
    }

    private static func clock(_ time: TimeInterval) -> String {
        let seconds = Int(time.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
