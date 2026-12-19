import AppKit
import HermesKit
import SwiftUI

/// Never suggest a recipient for a draft with contradictory identity information.
struct HermesRecoveredDrafts: View {
    private let drafts = HermesChatStore.shared.model.drafts
    @State private var deleting: UUID?

    var body: some View {
        if !drafts.recoveredDrafts.isEmpty {
            Section("Unassigned drafts") {
                Text("The gateway reused a Bot name. Export these drafts and verify the recipient before sending anything.")
                    .foregroundStyle(.secondary)
                ForEach(drafts.recoveredDrafts) { item in
                    HStack {
                        Text(verbatim: item.profile)
                        Spacer()
                        Button("Export draft…") { export(item.id) }
                        Button("Discard", role: .destructive) { deleting = item.id }
                    }
                }
            }
            .confirmationDialog("Discard this draft and its pending messages?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                presenting: deleting) { id in
                Button("Discard", role: .destructive) { drafts.discardRecoveredDraft(id) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func export(_ id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.begin { result in
            guard result == .OK, let folder = panel.url,
                  let draft = drafts.recoveredDrafts.first(where: { $0.id == id }) else { return }
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        let directory = folder.appending(component: "Hermes-" + UUID().uuidString)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                        try encoder.encode(draft).write(to: directory.appending(component: "draft.json"),
                                                       options: .withoutOverwriting)
                        for (index, file) in draft.attachments.enumerated() {
                            let name = (file.name as NSString).lastPathComponent
                            try file.data.write(to: directory.appending(component: "\(index + 1)-\(name)"),
                                                options: .withoutOverwriting)
                        }
                    }.value
                } catch { NSApp.presentError(error) }
            }
        }
    }
}
