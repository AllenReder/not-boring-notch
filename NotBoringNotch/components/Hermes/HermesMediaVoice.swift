import AVFoundation
import HermesKit
import SwiftUI

extension EnvironmentValues {
    @Entry var hermesBubbleFill: Color = .clear
}

struct ChatMediaVoice: View {
    private static let width: CGFloat = 270
    private static let buttonSize: CGFloat = 34
    private static let controlSpacing: CGFloat = 10

    @Environment(\.replyMotion) private var motion
    @Environment(\.voicePreviewElement) private var previewElement
    @Environment(\.hermesBubbleFill) private var bubbleFill

    let key: HermesVoiceClip.Key
    let source: ChatMediaSource
    let transcript: String?
    @State private var clip: HermesVoiceClip?
    @State private var loadFailed = false
    @State private var attempt = 0
    @State private var showingTranscript = false

    init(key: HermesVoiceClip.Key, source: ChatMediaSource, transcript: String?) {
        self.key = key
        self.source = source
        self.transcript = transcript
        _clip = State(initialValue: HermesVoiceClip.active(for: key))
    }

    private var playing: Bool { clip?.playing == true }
    private var failed: Bool { loadFailed || clip?.failed == true }

    var body: some View {
        // Reusing the current clip never makes a new request to a web host.
        HermesMediaConsent(path: source.webConsentPath ?? "", available: clip != nil) {
            Group {
                if let previewElement {
                    controls.padding(.horizontal, 12).padding(.vertical, 9)
                        .background(bubbleFill, in: RoundedRectangle(cornerRadius: 15))
                        .replyOrigin(previewElement)
                        .id(clip != nil)
                } else {
                    controls
                }
            }
            .task(id: source.isCurrent() ? attempt : nil) { await load() }
            .onDisappear {
                if previewElement != nil && motion?.flight == nil { motion?.audio[key] = nil }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: Self.controlSpacing) {
                Button(action: togglePlayback) {
                    ZStack {
                        Circle().fill(Color.primary.opacity(0.16))
                        if failed {
                            Image(systemName: "arrow.clockwise")
                        } else if clip == nil {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .offset(x: playing ? 0 : 1)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: Self.buttonSize, height: Self.buttonSize)
                }
                .buttonStyle(.plain)
                .disabled(clip == nil && !failed)
                .accessibilityLabel(playLabel)
                .help(playLabel)
                TimelineView(.animation(minimumInterval: 0.08, paused: !playing)) { _ in
                    details(elapsed: clip?.elapsed ?? 0)
                }
            }
            if let transcript, showingTranscript {
                Text(verbatim: transcript).textSelection(.enabled)
            }
        }
        .frame(width: Self.width, alignment: .leading)
    }

    private func details(elapsed: TimeInterval) -> some View {
        waveform(elapsed: elapsed)
            .frame(height: Self.buttonSize)
            // Labels use the bubble's lower inset, never the height of the player.
            .overlay(alignment: .bottom) {
                HStack(spacing: 6) {
                    if transcript != nil {
                        Button { showingTranscript.toggle() } label: {
                            badge(Text(showingTranscript ? "Hide transcript" : "Show transcript"))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    badge(durationLabel(elapsed: elapsed))
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, -5)
                .offset(y: 5)
            }
    }

    private func durationLabel(elapsed: TimeInterval) -> Text {
        if failed { return Text("Audio unavailable") }
        guard let clip else { return Text("Voice message") }
        return Text(verbatim: Self.clock(playing || elapsed > 0 ? elapsed : clip.duration))
    }

    private func badge(_ label: Text) -> some View {
        label
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.primary.opacity(0.76))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(bubbleFill, in: Capsule())
    }

    private var playLabel: Text {
        if failed { return Text("Retry") }
        return playing ? Text("Pause voice message") : Text("Play voice message")
    }

    private func waveform(elapsed: TimeInterval) -> some View {
        let levels = clip?.levels ?? []
        let progress = clip.map { elapsed / $0.duration } ?? 0
        return Canvas { context, size in
            let count = max(levels.count, 1)
            let stride = size.width / CGFloat(count)
            for (index, sample) in levels.enumerated() {
                let height = max(3, size.height * sample)
                let width = max(1, stride - 2)
                let bar = CGRect(x: CGFloat(index) * stride + (stride - width) / 2, y: (size.height - height) / 2,
                                 width: width, height: height)
                let passed = Double(index) / Double(count) < progress
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(.primary.opacity(passed ? 1 : 0.55)))
            }
        }
        .frame(height: 23)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { event in
            guard let clip else { return }
            let width = Self.width - Self.buttonSize - Self.controlSpacing
            clip.seek(to: clip.duration * event.location.x / width)
        })
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(Self.clock(elapsed)))
        .accessibilityAdjustableAction { direction in
            clip?.seek(to: elapsed + (direction == .increment ? 5 : -5))
        }
    }

    private func togglePlayback() {
        if failed {
            clip = nil
            attempt += 1
        } else {
            clip?.toggle()
        }
    }

    private func load() async {
        guard clip == nil, source.isCurrent() else { return }
        if let ready = motion?.audio[key] {
            clip = ready
            return
        }
        loadFailed = false
        do {
            let bytes = try await source.data()
            try Task.checkCancellation()
            // Decode exactly the retrieved bytes, with an ephemeral file only
            // for the bounded waveform sampler. The player owns its data.
            let ext = (source.path as NSString).pathExtension.lowercased()
            let suffix = ["wav", "mp3", "m4a", "aac", "ogg", "opus", "flac"].contains(ext) ? ext : "m4a"
            let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
            defer { try? FileManager.default.removeItem(at: url) }
            try bytes.write(to: url, options: .withoutOverwriting)
            let waveform = await Self.waveform(url)
            try Task.checkCancellation()
            guard source.isCurrent() else { return }
            let player = try AVAudioPlayer(data: bytes)
            guard player.duration.isFinite, player.duration > 0 else { throw GatewayError.invalidResponse }
            clip = HermesVoiceClip(key: key, player: player, levels: waveform)
            if previewElement != nil { motion?.audio[key] = clip }
        } catch {
            if !Task.isCancelled { loadFailed = true }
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
