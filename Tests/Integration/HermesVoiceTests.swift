// Offline integration check using the Debug HermesKit.o built by Xcode.
// swiftc -DDEBUG -target "$(uname -m)-apple-macos26.0" -I "$products" "$products/HermesKit.o" \
//   NotBoringNotch/components/Hermes/{HermesChatPolicy,HermesChatStore,HermesBotOrder,HermesVoiceRecorder,HermesMedia*}.swift \
//   Tests/Integration/HermesVoiceTests.swift -o "$work/voice"
// NOTCH_HERMES_DEMO=1 "$work/voice"
import AVFoundation
import AppKit
@testable import HermesKit
import SwiftUI

@main
struct HermesVoiceTests {
    @MainActor
    static func main() async throws {
        precondition(ProcessInfo.processInfo.environment["NOTCH_HERMES_DEMO"] == "1")
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let store = HermesChatStore.shared
        precondition(store.demo)
        store.start()
        store.select("atlas", prefill: "Listen")
        store.setVisible(true)
        try await playbackAcrossClose(store)
        let chat = store.thread!
        let files = HermesVoiceDraft.forChat(chat)
        precondition(HermesVoiceRecorder.clock(70.5) == "1:10")
        await files.appendImage(data: Data("bad image".utf8), name: "broken.png")
        precondition(files.attachments.isEmpty && files.problem != nil)
        let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32)!
        pixel.bitmapData!.initialize(repeating: 255, count: 4)
        await files.appendImage(data: pixel.representation(using: .png, properties: [:])!, name: "Sample")
        precondition(files.attachments.count == 1 && files.thumbnails.count == 1 && files.problem == nil)
        let silence = try syntheticNote()
        files.addVoiceNote(data: silence, duration: 1)
        precondition(files.attachments.count == 2 && files.voiceNote?.data == silence)
        // Atlas has a failed outbox item, which prevents sending files until resolved.
        let before = chat.sends
        await files.send(chat: chat)
        precondition(chat.sends == before && files.attachments.count == 2)
        chat.deleteUnsent(chat.outbox.first!)
        precondition(store.canSend(chat, hasAttachments: true))
        let inFlight = Task { await files.send(chat: chat) }
        for _ in 0..<100 where !files.busy { try await Task.sleep(for: .milliseconds(10)) }
        precondition(files.busy)
        store.select("forge")
        precondition(HermesVoiceDraft.forChat(store.thread!).attachments.isEmpty)
        await inFlight.value
        precondition(chat.sends == before && files.attachments.count == 2)
        store.select("atlas")
        precondition(HermesVoiceDraft.forChat(store.thread!) === files)
        let sending = Task { await files.send(chat: chat) }
        for _ in 0..<100 where !files.busy { try await Task.sleep(for: .milliseconds(10)) }
        precondition(files.busy)
        store.model.drafts[chat.contactID] = "next message"
        await sending.value
        precondition(chat.sends == before + 1 && files.attachments.isEmpty && files.thumbnails.isEmpty)
        precondition(store.model.drafts[chat.contactID] == "next message")
        guard case let .user(raw) = chat.state.items.last?.content else { fatalError("No outgoing message") }
        let message = AttachmentRef.split(raw)
        let split = VoiceNote.split(message.text)
        precondition(split.text == "Listen" && split.transcript != nil)
        precondition(message.attachments.count == 2 && message.attachments[0].kind == .image)
        precondition(VoiceNote.isVoiceNote(message.attachments[1].name))
        print("Passed: image conversion, preview, voice message, simulated transcription, draft and Bot isolation")
    }

    /// Click a real SwiftUI voice button, unmount the bubble, then rebuild it. The
    /// window is invisible and receives only events directed to it by this test.
    @MainActor
    private static func playbackAcrossClose(_ store: HermesChatStore) async throws {
        let gateway = store.gatewayID!
        let path = "/demo/voice-test.m4a"
        let key = HermesVoiceClip.Key(gateway: gateway, botID: "atlas", profile: "atlas", path: path,
                                      messageID: 7, rowID: 99)
        store.model.media.demoFiles[path] = try syntheticNote(seconds: 5)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 270, height: 52),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        defer { window.orderOut(nil) }
        func mount() {
            window.contentView = NSHostingView(rootView: HermesMediaVoice(key: key, transcript: nil)
                .frame(width: 270, height: 52))
            window.orderFrontRegardless()
        }
        func press() {
            window.contentView!.layoutSubtreeIfNeeded()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: .init(x: 17, y: 26),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
        }
        mount()
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            if HermesVoiceClip.active(for: key) != nil { break }
            press()
        }
        precondition(HermesVoiceClip.active(for: key)?.playing == true)
        let before = HermesVoiceClip.active(for: key)!.elapsed
        window.contentView = nil
        store.setVisible(false)
        try await Task.sleep(for: .milliseconds(350))
        guard let clip = HermesVoiceClip.active(for: key) else { fatalError("Lost playback on close") }
        precondition(clip.playing && clip.elapsed > before && clip.levels.count == 44)
        precondition(HermesVoiceClip.active(for: .init(gateway: gateway, botID: "atlas", profile: "atlas",
            path: path, messageID: 8, rowID: 99)) === clip)
        precondition(HermesVoiceClip.active(for: .init(gateway: "other", botID: "atlas", profile: "atlas",
            path: path, messageID: 7, rowID: 99)) == nil)
        store.setVisible(true)
        mount()
        try await Task.sleep(for: .milliseconds(140))
        press()
        try await Task.sleep(for: .milliseconds(100))
        precondition(!clip.playing && clip.elapsed > 0, "Reopened button must pause the same player")
        clip.seek(to: clip.duration - 0.4)
        press()
        try await Task.sleep(for: .milliseconds(100))
        precondition(clip.playing && clip.elapsed > 4)
        window.contentView = nil
        for _ in 0..<40 where clip.playing { try await Task.sleep(for: .milliseconds(50)) }
        precondition(clip.elapsed == 0 && !clip.playing && HermesVoiceClip.active(for: key) == nil)

        clip.toggle()
        HermesVoiceClip.pauseCurrent()
        precondition(!clip.playing && HermesVoiceClip.active(for: key) === clip)
        clip.toggle()
        let second = HermesVoiceClip(key: .init(gateway: gateway, botID: "forge", profile: "forge",
            path: path, messageID: 7, rowID: 99), player: try AVAudioPlayer(data: syntheticNote()), levels: [])
        second.toggle()
        precondition(!clip.playing && second.playing && HermesVoiceClip.active(for: key) == nil)
        HermesVoiceClip.stopCurrent()
        precondition(!second.playing && second.elapsed == 0)
        print("Passed: background playback, reattached pause, seek, completion and switching voice messages")
    }

    // Encode silence without requesting microphone access.
    private static func syntheticNote(seconds: AVAudioFrameCount = 1) throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: seconds * 16_000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].initialize(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
        file.close()
        return try Data(contentsOf: url)
    }
}
