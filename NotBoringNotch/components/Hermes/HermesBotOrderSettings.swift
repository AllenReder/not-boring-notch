import HermesKit
import SwiftUI
import UniformTypeIdentifiers

struct HermesBotOrderSettings: View {
    private let store = HermesChatStore.shared

    var body: some View {
        let bots = store.allBots
        if let gateway = store.gatewayID, !bots.isEmpty {
            BotOrderEditor(gateway: gateway, bots: bots, order: store.botOrder)
                .id(gateway)
        } else if store.gatewayID == nil {
            Section {
                Label("Sign in on the General tab to organize your bots.", systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section {
                Label("No bots available", systemImage: "person.2").foregroundStyle(.secondary)
            }
        }
    }
}

/// A drag belongs only to the open editor. No names, addresses or credentials
/// are shared with other apps, and a drop after switching gateways is ignored.
private struct BotDrag: Codable, Transferable {
    let editor: UUID
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

private struct BotOrderEditor: View {
    let gateway: String
    let bots: [HermesKit.Contact]
    let order: HermesBotOrder
    @State private var editor = UUID()
    @State private var target: String?

    var body: some View {
        let visible = bots.filter { !order.hidden.contains($0.id) }
        let hidden = bots.filter { order.hidden.contains($0.id) }
        Section {
            Picker("Default bot", selection: Binding(
                get: { visible.first { $0.id == order.defaultID }?.id },
                set: { id in update { $0.setDefault(id) } }
            )) {
                Text("Last used bot").tag(String?.none)
                ForEach(visible) { bot in
                    Text(verbatim: "\(bot.name) · @\(bot.details?.profile ?? bot.id)").tag(Optional(bot.id))
                }
            }
        }

        Section {
            ForEach(visible.enumerated(), id: \.element.id) { index, bot in
                row(bot, at: index, in: visible)
            }
        } header: {
            HStack {
                Text("Bot order")
                Spacer()
                Button("Reset") { update { $0 = .init() } }
                    .disabled(order == .init())
                    .buttonStyle(.link)
            }
        } footer: {
            Text("Drag to reorder. Pinned bots come first. Hiding a bot removes it from Chat and Launcher on this Mac without muting it.")
        }

        if !hidden.isEmpty {
            Section("Hidden bots") {
                ForEach(hidden) { bot in
                    HStack(spacing: 10) {
                        identity(bot)
                        Button("Show") { toggleHidden(bot) }
                    }
                }
            }
        }
    }

    private func row(_ bot: HermesKit.Contact, at index: Int, in visible: [HermesKit.Contact]) -> some View {
        let pinned = order.pinned.contains(bot.id)
        return HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                identity(bot)
            }
            .contentShape(Rectangle())
            .draggable(BotDrag(editor: editor, id: bot.id)) {
                Label(bot.name, systemImage: "bubble.left.fill").padding(8)
            }
            if index < 9 {
                Text(verbatim: "⌘\(index + 1)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
            Button { update { $0.togglePin(bot.id) } } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .foregroundStyle(pinned ? Color.accentColor : .secondary)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .help(pinned ? Text("Unpin") : Text("Pin"))
            .accessibilityLabel(pinned ? Text("Unpin") : Text("Pin"))
            Button { toggleHidden(bot) } label: {
                Image(systemName: "eye")
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .help(visible.count > 1 ? Text("Hide bot") : Text("Keep at least one bot visible."))
            .accessibilityLabel("Hide bot")
            .disabled(visible.count < 2)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .background {
            if target == bot.id {
                RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.14)).padding(-4)
            }
        }
        .dropDestination(for: BotDrag.self, isEnabled: visible.count > 1) { items, session in
            target = nil
            guard session.localSession != nil, let item = items.first, item.editor == editor else { return }
            move(item.id, to: bot.id)
        }
        .onDropSessionUpdated { session in
            switch session.phase {
            case .entering, .active: if session.localSession != nil { target = bot.id }
            default: if target == bot.id { target = nil }
            }
        }
        .contextMenu {
            Button("Move up") { move(bot.id, to: visible[index - 1].id) }.disabled(index == 0)
            Button("Move down") { move(bot.id, to: visible[index + 1].id) }.disabled(index + 1 == visible.count)
        }
    }

    private func identity(_ bot: HermesKit.Contact) -> some View {
        HStack(spacing: 10) {
            HermesAvatar(bot: bot, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: bot.name).fontWeight(.medium)
                Text(verbatim: "@" + (bot.details?.profile ?? bot.id))
                    .font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func update(_ edit: (inout HermesBotOrder) -> Void) {
        var value = HermesChatStore.shared.botOrder
        edit(&value)
        withAnimation(.snappy) { HermesChatStore.shared.setBotOrder(value, for: gateway) }
    }

    private func toggleHidden(_ bot: HermesKit.Contact) {
        update { $0.toggleHidden(bot.id, in: bots.map(\.id)) }
    }

    private func move(_ id: String, to target: String) {
        update { $0.move(id, to: target, in: bots.map(\.id)) }
    }
}
