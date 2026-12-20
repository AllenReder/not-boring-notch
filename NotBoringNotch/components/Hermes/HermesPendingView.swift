import HermesKit
import SwiftUI

/// Keep the transcript readable even when several parallel tools need attention.
struct HermesPendingView: View {
    let chat: ChatThread
    private let store = HermesChatStore.shared
    @State private var discard: QueuedMessage?

    private var count: Int { chat.approvals.count + chat.questions.count }

    var body: some View {
        if let message = chat.outbox.first {
            let files = HermesVoiceDraft.forChat(chat)
            let canEdit = files.canAttach && files.attachments.isEmpty && store.model.drafts[chat.contactID].isEmpty
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    if chat.needsReview(message) {
                        Text("Delivery uncertain. Check the chat history.").foregroundStyle(.orange)
                    } else if let reason = message.failure {
                        Text("Not sent · \(reason)").foregroundStyle(.orange).help(reason)
                    } else {
                        Text("Outbox (\(chat.outbox.count))").foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        if !message.files.isEmpty { Image(systemName: "paperclip") }
                        Text(verbatim: message.text.isEmpty ? (message.files.first?.path as NSString?)?.lastPathComponent ?? "" : message.text)
                            .help(message.text)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if chat.canChange(message), message.canEdit {
                    Button("Edit") { files.edit(message, in: chat, store: store) }
                        .disabled(!canEdit)
                        .help(canEdit ? Text("Edit") : Text("Clear the message box before restoring this draft."))
                }
                if chat.canRetry(message) {
                    Button("Retry") { store.retry(message, in: chat) }
                        .disabled(!store.canRetry(message, in: chat))
                }
                if chat.canChange(message) {
                    Button("Discard…") { discard = message }
                        .confirmationDialog("Discard this local copy?", isPresented: Binding(
                            get: { discard != nil }, set: { if !$0 { discard = nil } }
                        ), presenting: discard) { item in
                            Button("Discard", role: .destructive) {
                                if chat.outbox.contains(item) { chat.deleteUnsent(item) }
                            }
                        }
                }
            }
            .font(.caption)
            .controlSize(.small)
            .disabled(store.thread !== chat)
        }
        if store.model.drafts.saveFailed {
            HStack {
                Text("Drafts and unsent messages could not be saved on this Mac.")
                Spacer()
                Button("Retry") { store.model.drafts.save() }
            }
            .font(.caption)
            .foregroundStyle(.orange)
        }
        if let problem = store.firstProblem(in: chat) {
            HStack {
                Text(problem.message).lineLimit(2).help(problem.message)
                Spacer()
                Button("Dismiss") { store.dismissProblem(problem) }
            }
            .font(.caption)
            .foregroundStyle(.orange)
        }
        TelegramPendingPanel(count: count, enabled: chat.canSend && store.model.link.isOnline) {
            ForEach(chat.approvals) { prompt in
                approval(prompt)
                Divider()
            }
            ForEach(chat.questions) { prompt in
                HermesQuestions(prompt: prompt) { answers in
                    store.answer(chat, request: .question(prompt.id)) { chat.answer(prompt, with: answers) }
                }
                Divider()
            }
        }
        if !chat.secrets.isEmpty || !chat.vaultPrompts.isEmpty || chat.connection != nil {
            Text("Open Usual Bot to finish this secure request.")
                .foregroundStyle(.orange)
        }
        if !chat.lostTurns.isEmpty {
            Text("Delivery uncertain. Review the interrupted turn in Usual Bot before sending more.")
                .foregroundStyle(.orange)
        }
    }

    private func approval(_ prompt: ApprovalPrompt) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            switch prompt.kind {
            case .command: Text("Run this command?")
            case .folder(let writing):
                if writing { Text("Allow reading and writing this folder?") }
                else { Text("Allow reading this folder?") }
            case .site: Text("Allow access to this site?")
            }
            Text(verbatim: prompt.command)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !prompt.description.isEmpty {
                Text(prompt.description).foregroundStyle(.secondary)
            }
            HStack {
                Button("Deny", role: .destructive) {
                    store.answer(chat, request: .approval(prompt.id)) { chat.answer(prompt, with: .deny) }
                }
                if prompt.choices.contains(.once), !prompt.command.isEmpty {
                    Button("Allow once") {
                        store.answer(chat, request: .approval(prompt.id)) { chat.answer(prompt, with: .once) }
                    }
                } else {
                    Text("Open Usual Bot for more options.").font(.caption)
                }
            }
        }
        .controlSize(.small)
    }
}

private struct HermesQuestions: View {
    let prompt: ClarifyPrompt
    let submit: ([String: [String]]) -> Void
    @State private var picked: [String: [String]] = [:]
    @State private var typed: [String: String] = [:]

    private var answers: [String: [String]] {
        var answers = picked
        for question in prompt.questions {
            let custom = typed[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty {
                if question.allowsMultiple { answers[question.id, default: []].append(custom) }
                else { answers[question.id] = [custom] }
            }
        }
        return answers
    }

    var body: some View {
        ForEach(prompt.questions) { question in
            Text(question.text).fontWeight(.medium)
            ForEach(Array(question.choices.enumerated()), id: \.offset) { _, choice in
                let selected = picked[question.id, default: []].contains(choice)
                Button {
                    if selected {
                        picked[question.id]?.removeAll { $0 == choice }
                    } else if question.allowsMultiple {
                        picked[question.id, default: []].append(choice)
                    } else {
                        typed[question.id] = nil
                        picked[question.id] = [choice]
                    }
                } label: {
                    Label(choice, systemImage: selected ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(.plain)
            }
            TextField("Your answer", text: Binding(
                get: { typed[question.id, default: ""] },
                set: { answer in
                    typed[question.id] = answer
                    if !question.allowsMultiple, !answer.isEmpty { picked[question.id] = nil }
                }
            ))
        }
        Button("Send answers") { submit(answers) }
            .disabled(!prompt.questions.allSatisfy { answers[$0.id]?.isEmpty == false })
    }
}


/// Both backends display live requests in one collapsed, height-bounded panel.
struct TelegramPendingPanel<Content: View>: View {
    let count: Int
    let enabled: Bool
    @ViewBuilder let content: Content
    @State private var expanded = false
    var body: some View {
        if count > 0 {
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { content }
                        .padding(.trailing, 6)
                        .disabled(!enabled)
                }.frame(maxHeight: 135)
            } label: {
                Button { expanded.toggle() } label: {
                    Label("Waiting for you (\(count))", systemImage: "hand.raised.fill")
                        .fontWeight(.medium).foregroundStyle(.orange)
                }.buttonStyle(.plain)
            }.padding(8).background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
