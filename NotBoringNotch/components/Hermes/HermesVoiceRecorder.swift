import AppKit
import AVFoundation
import HermesKit
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Recording stays local until the user explicitly submits the finished note.
@MainActor @Observable
final class ChatVoiceRecorder {
    private(set) var seconds: TimeInterval = 0
    private(set) var levels: [CGFloat] = []
    private(set) var active = false
    private(set) var denied = false
    var problem: String?
    private static let limit: TimeInterval = 300
    private(set) static var requestingPermission = false

    @ObservationIgnored private var input: AVAudioRecorder?
    @ObservationIgnored private var session: Task<Void, Never>?
    @ObservationIgnored private var completion: ((Data, TimeInterval) -> Void)?

    enum Format {
        case m4a, wav
        var suffix: String { self == .m4a ? "m4a" : "wav" }
        var settings: [String: Any] {
            switch self {
            case .m4a: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000,
                        AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000]
            case .wav: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                        AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
            }
        }
    }

    func start(format: Format, completion: @escaping (Data, TimeInterval) -> Void) {
        guard !active, !Self.requestingPermission else { return }
        self.completion = completion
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
                self.completion = nil
                return
            }
            let file = URL.temporaryDirectory.appending(path: "notch-\(UUID()).\(format.suffix)")
            do {
                let recorder = try AVAudioRecorder(url: file, settings: format.settings)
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
                if !Task.isCancelled { finish() }
            } catch {
                active = false
                self.completion = nil
                try? FileManager.default.removeItem(at: file)
                problem = String(localized: "Could not start the microphone. Check your input device.")
            }
        }
    }

    func finish() {
        guard let input else { return cancel() }
        let duration = max(seconds, input.currentTime)
        let url = input.url
        let delivered = completion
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
        delivered?(data, duration)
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
        completion = nil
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
        draft.owner = chat
        drafts.setObject(draft, forKey: chat)
        return draft
    }

    /// Only the gateway's verified rename path may transfer a draft. A new Bot
    /// with the old name must get a fresh composer.
    static func move(from old: ChatThread, to new: ChatThread) {
        guard let draft = drafts.object(forKey: old), drafts.object(forKey: new) == nil else { return }
        drafts.removeObject(forKey: old)
        drafts.setObject(draft, forKey: new)
        draft.owner = new
    }

    @ObservationIgnored private weak var owner: ChatThread?

    /// Before the gateway has file references, a changed caption must never
    /// silently adopt the previous upload. Keep the whole attempt together.
    struct Unuploaded {
        let caption: String
        let files: [Attachment]
        let thumbnails: [Attachment.ID: NSImage]
        let duration: TimeInterval
    }
    private(set) var unuploaded: Unuploaded?
    var canAttach: Bool { !busy && unuploaded == nil }

    func restoreUnuploaded(in chat: ChatThread, store: HermesChatStore) {
        guard let saved = unuploaded, owner === chat, store.thread === chat, !busy, attachments.isEmpty,
              store.model.drafts[chat.contactID].isEmpty else { return }
        store.model.drafts[chat.contactID] = saved.caption
        attachments = saved.files
        thumbnails = saved.thumbnails
        duration = saved.duration
        unuploaded = nil
        problem = nil
    }

    func discardUnuploaded() { unuploaded = nil }

    /// Editing a file-bearing entry always restores its caption and files as
    /// one unit. Never pair those files with text typed after the original send.
    func edit(_ item: QueuedMessage, in chat: ChatThread, store: HermesChatStore) {
        guard store.thread === chat, owner === chat, canAttach, attachments.isEmpty,
              store.model.drafts[chat.contactID].isEmpty, item.canEdit, chat.canChange(item),
              chat.outbox.contains(item) else { return }
        chat.editUnsent(item)
        guard let text = chat.prefill else { return }
        chat.prefill = nil
        attachments = chat.returnedAttachments
        chat.returnedAttachments = []
        for file in attachments where file.kind == .image {
            thumbnails[file.id] = NSImage(data: file.data)
        }
        if let voiceNote {
            duration = (try? AVAudioPlayer(data: voiceNote.data).duration) ?? 0
            store.model.drafts[chat.contactID] = VoiceNote.split(text).text
        } else {
            store.model.drafts[chat.contactID] = text
        }
        problem = nil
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
        guard canAttach, voiceNote == nil else { return }
        self.duration = duration
        attachments.append(Attachment(name: VoiceNote.fileName, data: data))
    }

    func importImages(_ urls: [URL]) async {
        guard !sending, unuploaded == nil else { return }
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
        guard !sending, unuploaded == nil else { return }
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
        guard canAttach, owner === chat, !attachments.isEmpty, store.canSend(chat, hasAttachments: true),
              let gateway = store.gatewayID, let target = chat.attachmentTarget,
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
            var transferred = false
            defer {
                sending = false
                // No handoff means no uploaded message in the outbox yet.
                // Only detach the failed attempt if a different draft replaced it.
                if !transferred, let owner, store.gatewayID == gateway,
                   drafts[owner.contactID] != draft {
                    unuploaded = Unuploaded(caption: draft, files: files, thumbnails: thumbnails, duration: duration)
                    attachments = []
                    thumbnails = [:]
                    transcriptionFailed = false
                    problem = nil
                }
            }
            let unavailable = String(localized: "Could not send the attachments. Try again.")
            guard store.canFinishUpload(chat, gateway: gateway, target: target) else {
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
            guard store.canFinishUpload(chat, gateway: gateway, target: target) else {
                problem = unavailable
                return
            }
            let accepted = await chat.send(text, attachments: files, target: target) {
                // The SDK has taken ownership of this exact submission. Its outbox
                // is responsible for a lost receipt or a refusal from this point.
                transferred = true
                attachments.removeAll()
                thumbnails.removeAll()
                if store.gatewayID == gateway, owner === chat, drafts.edits(of: chat.contactID) == edits {
                    drafts[chat.contactID] = ""
                }
                drafts.save()
            }
            if !accepted && !transferred { problem = unavailable }
        }
    }
}
