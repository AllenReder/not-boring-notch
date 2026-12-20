import SwiftUI

struct HermesNotificationSettings: View {
    @ObservedObject private var bridge = HermesActivityBridge.shared
    private let store = ChatCoordinator.shared
    @State private var expanded = false

    var body: some View {
        let bots = store.allBots
        Section {
            Toggle("Show active bots on the notch", isOn: $bridge.preferences.showActivity)
            Toggle("Replies and completed tasks", isOn: $bridge.preferences.notifyReplies)
            Toggle("Approvals and questions", isOn: $bridge.preferences.notifyRequests)
            Toggle("Show reply previews", isOn: $bridge.preferences.showPreviews)
                .disabled(!bridge.preferences.notifyReplies)
            LabeledContent("Reply banner duration") {
                HStack(spacing: 8) {
                    Text("\(bridge.preferences.replySeconds) s").monospacedDigit().foregroundStyle(.secondary)
                    Stepper("Reply banner duration", value: $bridge.preferences.replySeconds, in: 1...60)
                        .labelsHidden()
                }
            }
            .disabled(!bridge.preferences.notifyReplies)
            if let gateway = store.gatewayID, !bots.isEmpty {
                mutedBots(gateway: gateway, bots: bots)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("These settings apply only on this Mac. Muted bots still receive messages in Chat, but don’t show activity or alerts on the notch.")
        }
    }

    private func mutedBots(gateway: String, bots: [ChatSettingsBot]) -> some View {
        let count = bots.filter { bridge.preferences.isMuted($0.id, on: gateway) }.count
        return DisclosureGroup(isExpanded: $expanded) {
            ForEach(bots) { bot in
                Toggle(isOn: Binding(
                    get: { bridge.preferences.isMuted(bot.id, on: gateway) },
                    set: { bridge.preferences.setMuted($0, for: bot.id, on: gateway) }
                )) {
                    HStack(spacing: 8) {
                        ChatBotPortrait(destination: .hermes(gatewayID: gateway, botID: bot.id), size: 24)
                        Text(verbatim: bot.name).lineLimit(1)
                        Text(verbatim: "@" + (bot.handle))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        } label: {
            LabeledContent("Muted bots") {
                Text("\(count) / \(bots.count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}
