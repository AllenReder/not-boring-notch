import AppKit
import AVFoundation
import HermesKit
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Recording stays local until the user explicitly submits the finished note.
@MainActor @Observable
final class HermesVoiceRecorder {
    private(set) var seconds: TimeInterval = 0
    private(set) var levels: [CGFloat] = []
    private(set) var active = false
    private(set) var denied = false
    var problem: String?
    private static let limit: TimeInterval = 300
    private(set) static var requestingPermission = false

    @ObservationIgnored private var input: AVAudioRecorder?
    @ObservationIgnored private var session: Task<Void, Never>?

    func start(into draft: HermesVoiceDraft) {
        guard !active, !Self.requestingPermission, !draft.busy, draft.voiceNote == nil else { return }
        problem = nil
        denied = false
        seconds = 0
        levels = []
        active = true
        session = Task { [weak self] in
            Self.requestingPermission = true
            let allowed = await AVAudioApplication.requestRecordPermission()
            Self.requestingPermission = false
            guard !Task.isCancelled, let self else { return }
            guard allowed else {
                problem = String(localized: "Allow microphone access to record a voice message.")
                denied = true
                active = false
                return
            }
            let file = URL.temporaryDirectory.appending(path: "notch-\(UUID()).m4a")
            do {
                let recorder = try AVAudioRecorder(url: file, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 16_000,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 48_000,
                ])
                recorder.isMeteringEnabled = true
                guard recorder.record(forDuration: Self.limit) else { throw CocoaError(.fileWriteUnknown) }
                input = recorder
                while !Task.isCancelled, recorder.isRecording {
                    seconds = recorder.currentTime
                    recorder.updateMeters()
                    let level = CGFloat(pow(10, recorder.averagePower(forChannel: 0) / 40))
                    levels.append(min(1, max(0.05, level)))
                    if levels.count > 120 { levels.removeFirst() }
                    try? await Task.sleep(for: .milliseconds(90))
                }
                if !Task.isCancelled { finish(into: draft) }
            } catch {
                active = false
                try? FileManager.default.removeItem(at: file)
                problem = String(localized: "Could not start the microphone. Check your input device.")
            }
        }
    }

    func finish(into draft: HermesVoiceDraft) {
        guard let input else { return cancel() }
        let duration = max(seconds, input.currentTime)
        let url = input.url
        stop()
        defer { try? FileManager.default.removeItem(at: url) }
        guard duration >= 0.5 else {
            problem = String(localized: "Voice message too short. Try recording again.")
            return
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            problem = String(localized: "Could not read the voice message.")
            return
        }
        draft.addVoiceNote(data: data, duration: duration)
    }

    func cancel() {
        let url = input?.url
        stop()
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    private func stop() {
        session?.cancel()
        session = nil
        input?.stop()
        input = nil
        active = false
    }

    static func clock(_ time: TimeInterval) -> String {
        let total = max(0, Int(time))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Attachments follow the Bot Chat across tab switches. Weak keys release the data
/// when HermesKit drops the thread, including on sign-out.
@MainActor @Observable
final class HermesVoiceDraft {
    private static let drafts = NSMapTable<ChatThread, HermesVoiceDraft>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func forChat(_ chat: ChatThread) -> HermesVoiceDraft {
        if let draft = drafts.object(forKey: chat) { return draft }
        let draft = HermesVoiceDraft()
        drafts.setObject(draft, forKey: chat)
        return draft
    }

    private(set) var attachments: [Attachment] = []
    private(set) var thumbnails: [Attachment.ID: NSImage] = [:]
    private(set) var duration: TimeInterval = 0
    private var sending = false
    private var pendingReads = 0
    var busy: Bool { sending || pendingReads > 0 }
    private(set) var transcriptionFailed = false
    var problem: String?
    var voiceNote: Attachment? { attachments.first { VoiceNote.isVoiceNote($0.name) } }

    func remove(_ attachment: Attachment) {
        guard !busy else { return }
        if attachment.id == voiceNote?.id { transcriptionFailed = false }
        attachments.removeAll { $0.id == attachment.id }
        thumbnails[attachment.id] = nil
        problem = nil
    }

    func addVoiceNote(data: Data, duration: TimeInterval) {
        guard !busy, voiceNote == nil else { return }
        self.duration = duration
        attachments.append(Attachment(name: VoiceNote.fileName, data: data))
    }

    func importImages(_ urls: [URL]) async {
        guard !sending else { return }
        pendingReads += 1
        defer { pendingReads -= 1 }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? await Task.detached(operation: {
                try Data(contentsOf: url)
            }).value else {
                problem = String(localized: "Could not read the image.")
                continue
            }
            await appendImage(data: data, name: url.lastPathComponent)
        }
    }

    func appendImage(data: Data, name: String) async {
        guard !sending else { return }
        pendingReads += 1
        defer { pendingReads -= 1 }
        problem = nil
        let image = await Task.detached { () -> (Attachment, CGImage)? in
            let file = Attachment.converting(name: name, data: data)
            guard file.kind == .image, !file.isTooLarge,
                  let source = CGImageSourceCreateWithData(file.data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 144,
                  ] as CFDictionary) else { return nil }
            return (file, thumbnail)
        }.value
        guard let (file, thumbnail) = image else {
            problem = String(localized: "Choose a supported image up to 25 MB.")
            return
        }
        thumbnails[file.id] = NSImage(cgImage: thumbnail, size: .zero)
        attachments.append(file)
    }

    /// Take a snapshot on the button press, before any await or view teardown.
    @discardableResult
    func send(chat: ChatThread, audioOnly: Bool = false,
              store: HermesChatStore) -> Task<Void, Never>? {
        guard !busy, !attachments.isEmpty, store.canSend(chat, hasAttachments: true),
              let gateway = store.gatewayID,
              let recipient = store.bot(for: chat.contactID, on: gateway) else { return nil }
        sending = true
        problem = nil
        transcriptionFailed = false
        let drafts = store.model.drafts
        let edits = drafts.edits(of: chat.contactID)
        let draft = drafts[chat.contactID]
        let files = attachments
        let voice = voiceNote
        return Task {
            defer { sending = false }
            let unavailable = String(localized: "Could not send the attachments. Try again.")
            guard store.canFinishUpload(chat, gateway: gateway, chatID: recipient.chatID) else {
                problem = unavailable
                return
            }
            var text = draft
            if let voice, !audioOnly {
                do {
                    let words = try await store.model.transcriber.transcribe(
                        voice.data, mimeType: "audio/m4a", profile: recipient.details?.profile ?? chat.contactID)
                    guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        transcriptionFailed = true
                        return
                    }
                    text = VoiceNote.message(draft, transcript: words)
                } catch {
                    transcriptionFailed = true
                    return
                }
            }
            guard store.canFinishUpload(chat, gateway: gateway, chatID: recipient.chatID),
                  await chat.send(text, attachments: files) else {
                problem = unavailable
                return
            }
            attachments.removeAll()
            thumbnails.removeAll()
            if store.gatewayID == gateway, drafts.edits(of: chat.contactID) == edits {
                drafts[chat.contactID] = ""
            }
        }
    }
}
