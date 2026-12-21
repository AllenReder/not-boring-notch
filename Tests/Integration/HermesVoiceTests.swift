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
        try await companionPlayback()
        let chat = store.thread!
        let files = HermesVoiceDraft.forChat(chat)
        precondition(ChatVoiceRecorder.clock(70.5) == "1:10")
        await files.appendImage(data: Data("bad image".utf8), name: "broken.png")
        precondition(files.attachments.isEmpty && files.problem != nil)
        let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32)!
        pixel.bitmapData!.initialize(repeating: 255, count: 4)
        // Identical PNG metadata, different pixels. A fully opaque alpha
        // channel must not remove the background of a regular photo.
        for opacity: UInt8 in [0, 128, 255] {
            pixel.bitmapData!.initialize(repeating: opacity, count: 4)
            let data = pixel.representation(using: .png, properties: [:])!
            guard let decoded = await HermesMediaLoader.thumbnail(data) else { fatalError("Missing PNG thumbnail") }
            let transparent = await ChatImageTransparency.containsTransparency(decoded)
            precondition(transparent == (opacity < 255))
        }
        try await imageActions(pixel)
        try await imagePreview(in: chat)
        try await imagePreview(in: chat, companion: true)
        await files.appendImage(data: pixel.representation(using: .png, properties: [:])!, name: "Sample")
        precondition(files.attachments.count == 1 && files.thumbnails.count == 1 && files.problem == nil)
        let silence = try syntheticNote()
        files.addVoiceNote(data: silence, duration: 1)
        precondition(files.attachments.count == 2 && files.voiceNote?.data == silence)
        // Atlas has a failed outbox item, which prevents sending files until resolved.
        let before = chat.sends
        precondition(files.send(chat: chat, store: store) == nil)
        precondition(chat.sends == before && files.attachments.count == 2)
        chat.deleteUnsent(chat.outbox.first!)
        precondition(store.canSend(chat, hasAttachments: true))
        let inFlight = files.send(chat: chat, store: store)!
        precondition(files.busy && files.send(chat: chat, store: store) == nil)
        try await Task.sleep(for: .milliseconds(50))
        store.setVisible(false)
        store.model.drafts[chat.contactID] = "next message"
        await inFlight.value
        precondition(store.thread == nil && !files.busy)
        store.select("forge")
        store.setVisible(true)
        precondition(HermesVoiceDraft.forChat(store.thread!).attachments.isEmpty)
        store.select("atlas")
        precondition(HermesVoiceDraft.forChat(store.thread!) === files)
        precondition(chat.sends == before + 1 && files.attachments.isEmpty && files.thumbnails.isEmpty)
        precondition(store.model.drafts[chat.contactID] == "next message")
        guard case let .user(raw) = chat.state.items.last?.content else { fatalError("No outgoing message") }
        let message = AttachmentRef.split(raw)
        let split = VoiceNote.split(message.text)
        precondition(split.text == "Listen" && split.transcript != nil)
        precondition(message.attachments.count == 2 && message.attachments[0].kind == .image)
        precondition(VoiceNote.isVoiceNote(message.attachments[1].name))
        let media = HermesMediaParts.split(raw, item: chat.state.items.last!, chat: chat)
        let voice = message.attachments[1].path
        precondition(HermesMediaParts.bubbles(media.parts) == [
            [.image(message.attachments[0].path)], [.audio(voice)], [.text("Listen")],
        ])
        precondition(media.transcripts[voice] == split.transcript)
        print("Passed: image conversion, preview, voice message, simulated transcription, draft and Bot isolation")
    }

    @MainActor
    private static func imageActions(_ pixel: NSBitmapImageRep) async throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        precondition(HermesImageAsset(data: Data("not an image".utf8), path: "file.png") == nil)
        let png = pixel.representation(using: .png, properties: [:])!
        let asset = HermesImageAsset(data: png, path: "https://example.invalid/folder/map%201.jpg?key=private")!
        precondition(asset.filename == "map 1.png" && asset.copy(to: board))
        precondition(board.data(forType: .png) == png && NSImage(pasteboard: board) != nil)
        precondition(board.string(forType: .string) == nil)
        let jpeg = pixel.representation(using: .jpeg, properties: [:])!
        let photo = HermesImageAsset(data: jpeg, path: "/home/bot/海边.jpg")!
        precondition(photo.filename == "海边.jpg" && photo.copy(to: board))
        precondition(board.data(forType: .init("public.jpeg")) == jpeg && NSImage(pasteboard: board) != nil)

        let original = directory.appending(component: asset.filename)
        try jpeg.write(to: original)
        async let first = asset.download(to: directory)
        async let second = asset.download(to: directory)
        let downloads = try await [first, second]
        precondition(Set(downloads.map(\.lastPathComponent)) == ["map 1 2.png", "map 1 3.png"])
        precondition((try? Data(contentsOf: original)) == jpeg)
        for file in downloads { precondition((try? Data(contentsOf: file)) == png) }
        let unsafe = "https://example.invalid/..%2F..%2Fhidden%3A%5C" + String(repeating: "图", count: 100) + ".app"
        let safe = HermesImageAsset(data: png, path: unsafe)!
        precondition(safe.filename.utf8.count < 255 && safe.filename.hasSuffix(".png"))
        precondition(!safe.filename.hasPrefix(".") && safe.filename.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil)
        print("Passed: original image clipboard, format-aware names and collision-safe downloads")
    }

    /// Use the same thumbnail, gesture recognizers and preview as the live chat.
    /// No network, visible windows or system-wide mouse events.
    @MainActor
    private static func imagePreview(in chat: ChatThread, companion: Bool = false) async throws {
        let path = DemoPictures.desktopPath
        let body = "MEDIA:" + path
        let message = TranscriptItem(id: 1001, content: .assistant(body))
        let preview = HermesImagePreview { panel in
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 420),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        let media = HermesMediaParts.split(body, item: message, chat: chat)
        let image: AnyView
        if companion {
            let demo = HermesChatStore.shared.model.media
            let data = try await demo.file(at: path, profile: chat.contactID, sessionID: chat.storedSessionID!)
            let source = ChatMediaSource(id: .maus(account: UUID(), thread: "main", message: "image", path: path),
                                         path: "companion.png", webConsentPath: nil, isCurrent: { true }, data: { data })
            image = AnyView(ChatMediaImage(source: source))
        } else {
            image = AnyView(HermesMediaContent(parts: media.parts, transcripts: media.transcripts,
                                              item: message, chat: chat) { Text(verbatim: $0) })
        }
        var imageSize = CGSize.zero
        var observedHeights: [CGFloat] = []
        window.contentView = NSHostingView(rootView:
            ScrollView {
                LazyVStack(spacing: 0) {
                    Color.clear.frame(height: 200)
                    image.onGeometryChange(for: CGSize.self) { $0.size } action: {
                        imageSize = $0
                        observedHeights.append($0.height)
                    }
                }
            }
            .defaultScrollAnchor(.bottom)
            .frame(width: 540, height: 420)
            .environment(preview))
        window.orderFrontRegardless()
        defer { preview.dismiss(); window.orderOut(nil) }
        func click(_ count: Int) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 270, y: 75),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: count,
                    clickCount: count, pressure: 1)!)
            }
        }
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(100))
            window.contentView?.layoutSubtreeIfNeeded()
            if imageSize.height > 130 { break }
        }
        func settle() async throws {
            // A transparent window can coalesce all layout passes on a CI
            // runner. Drive layout throughout click recognition and resizing.
            let deadline = ContinuousClock.now.advanced(by: .seconds(NSEvent.doubleClickInterval + 0.55))
            repeat {
                try await Task.sleep(for: .milliseconds(16))
                window.contentView?.layoutSubtreeIfNeeded()
                window.contentView?.displayIfNeeded()
            } while ContinuousClock.now < deadline
        }
        let collapsed = imageSize
        precondition(collapsed.height > 130 && collapsed.height <= 180)
        func checkFrames(from: CGFloat, to: CGFloat) {
            let low = min(from, to), high = max(from, to)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                precondition(observedHeights.contains { $0 > low + 2 && $0 < high - 2 },
                             "Expected intermediate sizes between \(from) and \(to), got \(observedHeights)")
            }
            var previous = from
            for height in observedHeights {
                precondition(height >= low - 1 && height <= high + 1, "No blank or overshooting image frame")
                precondition(to > from ? height >= previous - 1 : height <= previous + 1,
                             "Image must resize monotonically")
                previous = height
            }
        }
        for _ in 0..<3 {
            observedHeights.removeAll()
            click(1)
            try await settle()
            let large = imageSize.height
            precondition(!preview.isActive && large > collapsed.height + 20,
                         "Single click must expand inline")
            checkFrames(from: collapsed.height, to: large)
            observedHeights.removeAll()
            click(1)
            try await settle()
            precondition(!preview.isActive && abs(imageSize.height - collapsed.height) < 1,
                         "Second single click must restore the original thumbnail")
            checkFrames(from: large, to: collapsed.height)
        }
        click(1)
        try await Task.sleep(for: .milliseconds(40))
        click(2)
        try await Task.sleep(for: .milliseconds(100))
        guard let panel = preview.panel else { fatalError("Double click must open the image") }
        precondition(panel.title == (companion ? "companion.png" : "search-desktop.png"))
        checkZoom(panel)
        panel.cancelOperation(nil)
        precondition(!preview.isActive)
        print("Passed: inline click, double-click image preview and Escape (\(companion ? "companion" : "Hermes"))")
    }

    /// Measure the image's actual screen rect, not just the frame SwiftUI
    /// proposed for it. The old wrapper clipped an intrinsic-size NSImageView.
    @MainActor
    private static func checkZoom(_ panel: NSPanel) {
        guard let canvas = panel.contentView?.subviews.compactMap({ $0 as? HermesPreviewCanvas }).first,
              let image = canvas.documentView as? NSImageView else { fatalError("Missing image canvas") }

        func drawn() -> CGRect { image.convert(image.bounds, to: canvas) }
        func checkFit() {
            let rect = drawn()
            precondition(canvas.bounds.insetBy(dx: -1, dy: -1).contains(rect), "Show the entire picture")
            precondition(abs(canvas.bounds.midX - rect.midX) < 1 && abs(canvas.bounds.midY - rect.midY) < 1)
            precondition(canvas.scale <= 1.001 && canvas.scale > 0)
            precondition(abs(rect.width * panel.backingScaleFactor / image.bounds.width - canvas.scale) < 0.001)
        }
        func shortcut(_ key: String, code: UInt16) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
            precondition(panel.performKeyEquivalent(with: event))
        }
        checkFit()
        let initial = drawn().width
        shortcut("-", code: 27)
        precondition(drawn().width < initial)
        shortcut("+", code: 24)
        precondition(abs(drawn().width - initial) < 1)
        shortcut("1", code: 18)
        precondition(abs(drawn().width * panel.backingScaleFactor - image.bounds.width) < 1)
        panel.setContentSize(CGSize(width: 400, height: 230))
        precondition(abs(canvas.scale - 1) < 0.001, "Manual zoom survives a resize")
        shortcut("0", code: 29)
        checkFit()
        let fitted = canvas.scale
        panel.setContentSize(CGSize(width: 550, height: 360))
        checkFit()
        precondition(canvas.scale >= fitted, "Fit mode follows the viewport")
        let current = canvas.scale
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
        canvas.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        precondition(canvas.scale > current)
        print("Passed: preview fit, pixel scale, zoom shortcuts, wheel and window resize")
    }

    /// Click a real SwiftUI voice button, unmount the bubble, then rebuild it. The
    /// window is invisible and receives only events directed to it by this test.
    @MainActor
    private static func playbackAcrossClose(_ store: HermesChatStore) async throws {
        let gateway = store.gatewayID!
        let path = "/demo/voice-test.m4a"
        let session = store.thread!.storedSessionID!
        func keyFor(_ gatewayID: String, _ sessionID: String, bot: String = "atlas", message: Int = 7) -> HermesVoiceClip.Key {
            let file = HermesMediaFile(gateway: gatewayID, botID: bot, profile: bot, sessionID: sessionID, path: path)
            return .hermes(file: file, messageID: message, rowID: 99)
        }
        let key = keyFor(gateway, session)
        let source = HermesMediaFile(gateway: gateway, botID: "atlas", profile: "atlas", sessionID: session, path: path).source()
        store.model.media.demoFiles[path] = try syntheticNote(seconds: 5)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 270, height: 52),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        defer { window.orderOut(nil) }
        var playerHeight: CGFloat = 0
        func mount(transcript: String? = nil) {
            playerHeight = 0
            window.contentView = NSHostingView(rootView: ChatMediaVoice(key: key, source: source, transcript: transcript)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { playerHeight = $0 }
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
        precondition(playerHeight == 34, "The duration must not move the player off center")
        let before = HermesVoiceClip.active(for: key)!.elapsed
        window.contentView = nil
        store.setVisible(false)
        try await Task.sleep(for: .milliseconds(350))
        guard let clip = HermesVoiceClip.active(for: key) else { fatalError("Lost playback on close") }
        precondition(clip.playing && clip.elapsed > before && clip.levels.count == 44)
        precondition(HermesVoiceClip.active(for: keyFor(gateway, session, message: 8)) === clip)
        precondition(HermesVoiceClip.active(for: keyFor("other", session)) == nil)
        let replacement = keyFor(gateway, "replacement")
        precondition(!HermesMediaFile(gateway: gateway, botID: "atlas", profile: "atlas", sessionID: "replacement", path: path).isCurrent && HermesVoiceClip.active(for: replacement) == nil,
                     "Same Bot, path and row in a different stored chat must not reuse this clip")
        store.setVisible(true)
        mount(transcript: "Voice transcript")
        try await Task.sleep(for: .milliseconds(140))
        press()
        try await Task.sleep(for: .milliseconds(100))
        precondition(!clip.playing && clip.elapsed > 0, "Reopened button must pause the same player")
        precondition(playerHeight == 34, "The transcript button must not add a second row")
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
        let companion = ChatMediaSource.ID.maus(account: UUID(), thread: "main", message: "voice", path: path)
        let companionKey = HermesVoiceClip.Key.maus(companion)
        precondition(!companionKey.matches(key))
        let second = HermesVoiceClip(key: companionKey,
                                      player: try AVAudioPlayer(data: syntheticNote()), levels: [])
        second.toggle()
        precondition(!clip.playing && second.playing && HermesVoiceClip.active(for: key) == nil)
        HermesVoiceClip.stopCurrent()
        precondition(!second.playing && second.elapsed == 0)
        print("Passed: background playback, reattached pause, seek, completion and switching voice messages")
    }

    /// A companion attachment uses the same visible waveform, seek and playback
    /// lifetime, even after the bubble is unmounted. No server or microphone.
    @MainActor
    private static func companionPlayback() async throws {
        let identity = ChatMediaSource.ID.maus(account: UUID(), thread: "main", message: "audio", path: "note.m4a")
        let key = HermesVoiceClip.Key.maus(identity)
        let bytes = try syntheticNote(seconds: 5)
        let source = ChatMediaSource(id: identity, path: "note.m4a", webConsentPath: nil,
                                     isCurrent: { true }, data: { bytes })
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 270, height: 52),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        defer { HermesVoiceClip.stopCurrent(); window.orderOut(nil) }
        func mount() {
            window.contentView = NSHostingView(rootView: ChatMediaVoice(key: key, source: source, transcript: "test")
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
        guard let clip = HermesVoiceClip.active(for: key) else { fatalError("Missing companion player") }
        precondition(clip.playing && clip.levels.count == 44)
        window.contentView = nil
        try await Task.sleep(for: .milliseconds(250))
        precondition(clip.playing && clip.elapsed > 0)
        mount()
        try await Task.sleep(for: .milliseconds(140))
        press()
        try await Task.sleep(for: .milliseconds(100))
        precondition(!clip.playing)
        print("Passed: companion shared waveform, playback and pause across close")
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
