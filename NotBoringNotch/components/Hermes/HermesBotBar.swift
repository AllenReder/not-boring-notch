import HermesKit
import SwiftUI

struct HermesBotBar: View {
    let onSettings: () -> Void
    private let store = HermesChatStore.shared

    var body: some View {
        let bots = store.bots
        let selected = store.selectedID
        let byName = Dictionary(grouping: bots, by: \.name)
        HStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(bots) { bot in
                            BotTab(bot: bot, selected: selected == bot.id,
                                   duplicate: (byName[bot.name]?.count ?? 0) > 1) {
                                store.select(bot.id)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selected, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            switch store.model.link {
            case .online: EmptyView()
            case .connecting: ProgressView().controlSize(.small)
            case .offline(let reason):
                Button { store.model.reconnect() } label: {
                    Image(systemName: "wifi.slash").foregroundStyle(.orange)
                        .frame(width: 30, height: 30).contentShape(Circle())
                }
                .accessibilityLabel("Reconnect")
                .help(reason)
            }
            Button(action: onSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.065), in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Hermes Settings")
            .help("Hermes Settings")
        }
        .buttonStyle(.plain)
        .frame(height: 62)
    }
}

private struct BotTab: View {
    let bot: HermesKit.Contact
    let selected: Bool
    let duplicate: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        let handle = "@" + (bot.details?.profile ?? bot.id)
        let title = duplicate ? handle : bot.name
        Button(action: select) {
            VStack(spacing: 3) {
                HermesAvatar(bot: bot, size: 36)
                    .padding(4)
                    .overlay {
                        Circle().strokeBorder(.white.opacity(selected ? 0.96 : (hovering ? 0.42 : 0)), lineWidth: 2)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let indicator {
                            Circle()
                                .fill(indicator)
                                .frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(.black, lineWidth: 1.8))
                                .padding(2)
                        }
                    }
                Text(verbatim: title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(selected || hovering ? 1 : 0.65))
            }
            .frame(width: 66, height: 62)
            .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .help(Text(verbatim: "\(bot.name) · \(handle)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(accessibilityStatus)
    }

    private var indicator: Color? {
        switch bot.activity {
        case .needsYou: .orange
        case .working: .mint
        case .idle: bot.hasUnread ? .cyan : nil
        }
    }

    private var accessibilityStatus: Text {
        switch bot.activity {
        case .needsYou: Text("Needs your attention")
        case .working: Text("Working…")
        case .idle: bot.hasUnread ? Text("Unread") : Text("")
        }
    }
}
