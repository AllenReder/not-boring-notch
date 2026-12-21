import SwiftUI

struct HermesBotOrderSettings: View {
    private let store = ChatCoordinator.shared

    var body: some View {
        let bots = store.allBots
        if let gateway = store.gatewayID, !bots.isEmpty {
            BotOrderEditor(gateway: gateway, bots: bots, order: store.botOrder)
                .id(gateway)
        } else if store.gatewayID == nil {
            Section {
                Label("Connect on the General tab to organize your bots.", systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section {
                Label("No bots available", systemImage: "person.2").foregroundStyle(.secondary)
            }
        }
    }
}

private struct BotOrderEditor: View {
    let gateway: String
    let bots: [ChatSettingsBot]
    let order: HermesBotOrder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var list
    @State private var frames: [String: CGRect] = [:]
    @GestureState private var drag: (id: String, location: CGPoint)?

    private func destination(at point: CGPoint, in visible: [ChatSettingsBot]) -> Int? {
        guard let first = visible.first, let last = visible.last,
              let top = frames[first.id], let bottom = frames[last.id],
              point.x >= top.minX - 8, point.x <= top.maxX + 8 else { return nil }
        if point.y < top.minY { return 0 }
        if point.y > bottom.maxY { return visible.count - 1 }
        return visible.indices.first { index in
            guard let frame = frames[visible[index].id] else { return false }
            return frame.insetBy(dx: -8, dy: -1).contains(point)
        }
    }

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
                    Text(verbatim: "\(bot.name) · @\(bot.handle)").tag(Optional(bot.id))
                }
            }
        }

        Section {
            // One coordinate space even when Form hosts each child in a separate cell.
            VStack(spacing: 0) {
                ForEach(visible.enumerated(), id: \.element.id) { index, bot in
                    if index > 0 { Divider() }
                    row(bot, at: index, in: visible)
                        .padding(.vertical, 9)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(list)) } action: {
                            frames[bot.id] = $0
                        }
                        .opacity(drag?.id == bot.id ? 0.5 : 1)
                        .overlay {
                            if let drag, let from = visible.firstIndex(where: { $0.id == drag.id }),
                               from != index, destination(at: drag.location, in: visible) == index {
                                Capsule().fill(Color.accentColor).frame(height: 2)
                                    .frame(maxHeight: .infinity, alignment: index < from ? .top : .bottom)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
            .coordinateSpace(name: list)
        } header: {
            HStack {
                Text("Manage bots")
                Spacer()
                Button("Reset") { update { $0 = .init() } }
                    .disabled(order == .init())
                    .buttonStyle(.link)
            }
        } footer: {
            Text("Drag to reorder. Turn off reply banners or hide just the avatar. Hidden bots disappear from Chat and Launcher and send no alerts on this Mac.")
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

    private func row(_ bot: ChatSettingsBot, at index: Int, in visible: [ChatSettingsBot]) -> some View {
        let pinned = order.pinned.contains(bot.id)
        return HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                identity(bot)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(list))
                    .updating($drag) { value, state, _ in state = (bot.id, value.location) }
                    .onEnded { value in
                        guard let to = destination(at: value.location, in: visible), to != index else { return }
                        move(bot.id, to: visible[to].id)
                    }
            )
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
            let previews = order.allowsAlert(bot.id, request: false)
            let avatar = order.showsAvatar(bot.id)
            Button { update { $0.setPreviews(bot.id, enabled: !previews) } } label: {
                Image(systemName: previews ? "text.bubble.fill" : "text.bubble")
                    .foregroundStyle(previews ? Color.accentColor : .secondary)
                    .frame(width: 22, height: 24).contentShape(Rectangle())
            }
            .help(previews ? Text("Turn off reply banners") : Text("Turn on reply banners"))
            .accessibilityLabel("Reply banners")
            .accessibilityValue(previews ? Text("On") : Text("Off"))
            Button { update { $0.setAvatar(bot.id, shown: !avatar) } } label: {
                Image(systemName: avatar ? "person.crop.circle.fill" : "person.crop.circle")
                    .foregroundStyle(avatar ? Color.accentColor : .secondary)
                    .frame(width: 22, height: 24).contentShape(Rectangle())
            }
            .help(avatar ? Text("Hide avatar in chat bar") : Text("Show avatar in chat bar"))
            .accessibilityLabel("Show avatar in chat bar")
            .accessibilityValue(avatar ? Text("On") : Text("Off"))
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
        .accessibilityActions {
            if index > 0 { Button("Move up") { move(bot.id, to: visible[index - 1].id) } }
            if index + 1 < visible.count { Button("Move down") { move(bot.id, to: visible[index + 1].id) } }
        }
        .contextMenu {
            Button("Move up") { move(bot.id, to: visible[index - 1].id) }.disabled(index == 0)
            Button("Move down") { move(bot.id, to: visible[index + 1].id) }.disabled(index + 1 == visible.count)
        }
    }

    private func identity(_ bot: ChatSettingsBot) -> some View {
        HStack(spacing: 10) {
            ChatBotPortrait(destination: .hermes(gatewayID: gateway, botID: bot.id), size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: bot.name).fontWeight(.medium)
                Text(verbatim: "@" + (bot.handle))
                    .font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func update(_ edit: (inout HermesBotOrder) -> Void) {
        var value = ChatCoordinator.shared.botOrder
        edit(&value)
        withAnimation(reduceMotion ? nil : .snappy) { ChatCoordinator.shared.setBotOrder(value, for: gateway) }
    }

    private func toggleHidden(_ bot: ChatSettingsBot) {
        update { $0.toggleHidden(bot.id, in: bots.map(\.id)) }
    }

    private func move(_ id: String, to target: String) {
        update { $0.move(id, to: target, in: bots.map(\.id)) }
    }
}
