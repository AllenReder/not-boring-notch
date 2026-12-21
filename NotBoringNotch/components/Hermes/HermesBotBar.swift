import HermesKit
import SwiftUI

enum ChatBotAttention: Equatable {
    case idle, unread, working, waiting
    var indicator: Color? {
        switch self {
        case .idle: nil
        case .unread: .cyan
        case .working: .mint
        case .waiting: .orange
        }
    }
    var accessibilityStatus: Text {
        switch self {
        case .idle: Text("")
        case .unread: Text("Unread")
        case .working: Text("Working…")
        case .waiting: Text("Needs your attention")
        }
    }
}
struct ChatBotTab: Identifiable {
    let id: String
    let name: String
    let handle: String
    let attention: ChatBotAttention
}

enum ChatConnectionStatus {
    case online, connecting, offline(String)
}

struct ChatConnectionIndicator: View {
    let status: ChatConnectionStatus
    let reconnect: () -> Void
    var body: some View {
        switch status {
        case .online: EmptyView()
        case .connecting: ProgressView().controlSize(.small).frame(width: 32)
        case let .offline(reason):
            Button(action: reconnect) {
                Image(systemName: "wifi.slash").foregroundStyle(.orange)
                    .frame(width: 30, height: 30).contentShape(Circle())
            }.accessibilityLabel("Reconnect").help(reason)
        }
    }
}

/// One recipient bar, including unread/working markers and connection control.
struct TelegramBotBar<Avatar: View>: View {
    let bots: [ChatBotTab]
    let selected: String?
    let status: ChatConnectionStatus
    let select: (String) -> Void
    let reconnect: () -> Void
    @ViewBuilder let avatar: (ChatBotTab) -> Avatar

    var body: some View {
        let byName = Dictionary(grouping: bots, by: \.name)
        GeometryReader { geometry in
            let width = geometry.size.width
            let slot = HermesChatLayout.botSlotWidth(count: bots.count, available: width)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(bots.enumerated(), id: \.element.id) { index, bot in
                            TelegramBotTab(bot: bot, position: index + 1, width: slot, selected: selected == bot.id,
                                           duplicate: (byName[bot.name]?.count ?? 0) > 1,
                                           select: { select(bot.id) }, avatar: { avatar(bot) })
                        }
                    }.frame(minWidth: width, alignment: .center)
                }
                .scrollIndicators(.hidden)
                .onChange(of: selected, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                .onChange(of: bots.map(\.id)) { if let selected { proxy.scrollTo(selected) } }
                .onChange(of: width) { if let selected { proxy.scrollTo(selected) } }
            }
        }
        .padding(.horizontal, 42)
        .overlay(alignment: .leading) { ChatConnectionIndicator(status: status, reconnect: reconnect) }
        .buttonStyle(.plain)
        .frame(height: 62)
    }
}

struct TelegramBotShortcuts: View {
    let bots: [ChatBotTab]
    let select: (String) -> Void
    var body: some View {
        ForEach(bots.prefix(9).enumerated(), id: \.element.id) { index, bot in
            Button(bot.name) { select(bot.id) }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .focusable(false)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TelegramBotTab<Avatar: View>: View {
    let bot: ChatBotTab
    let position: Int
    let width: CGFloat
    let selected: Bool
    let duplicate: Bool
    let select: () -> Void
    @ViewBuilder let avatar: Avatar
    @State private var hovering = false

    var body: some View {
        let handle = "@" + bot.handle
        let title = duplicate ? handle : bot.name
        let hint = position <= 9 ? "   ⌘\(position)" : ""
        Button(action: select) {
            VStack(spacing: 3) {
                avatar
                    .replyLanding(selected ? .avatar(bot.id) : nil)
                    .padding(4)
                    .overlay {
                        Circle().strokeBorder(selected ? Color.accentColor : .white.opacity(hovering ? 0.42 : 0), lineWidth: 2)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let indicator = bot.attention.indicator {
                            Circle().fill(indicator).frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(.black, lineWidth: 1.8)).padding(2)
                        }
                    }
                Text(verbatim: title)
                    .replyLanding(selected ? .name(bot.id) : nil)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .foregroundStyle(selected ? Color.accentColor : .white.opacity(hovering ? 1 : 0.65))
            }
            .frame(width: width, height: 62)
            .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .help(Text(verbatim: "\(bot.name) · \(handle)\(hint)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(bot.attention.accessibilityStatus)
    }
}

extension HermesKit.Contact {
    var chatTab: ChatBotTab {
        let attention: ChatBotAttention = switch activity {
        case .needsYou: .waiting
        case .working: .working
        case .idle: hasUnread ? .unread : .idle
        }
        return .init(id: id, name: name, handle: details?.profile ?? id, attention: attention)
    }
}
struct HermesBotBar: View {
    private let store = HermesChatStore.shared
    var body: some View {
        let status: ChatConnectionStatus = switch store.model.link {
        case .online: .online
        case .connecting: .connecting
        case .offline(let reason): .offline(reason)
        }
        TelegramBotBar(bots: store.bots.map(\.chatTab), selected: store.selectedID, status: status,
                      select: { store.select($0) }, reconnect: { store.model.reconnect() },
                      avatar: { tab in
            if let bot = store.bots.first(where: { $0.id == tab.id }) { HermesAvatar(bot: bot, size: 36) }
        })
    }
}
struct HermesBotShortcuts: View {
    private let store = HermesChatStore.shared
    var body: some View { TelegramBotShortcuts(bots: store.bots.map(\.chatTab)) { store.select($0) } }
}
