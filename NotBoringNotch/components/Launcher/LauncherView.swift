//
//  LauncherView.swift
//  NotBoringNotch
//

import AppKit
import Defaults
import SwiftUI

/// Search apps, or start with @ to compose a draft for a Hermes Bot.
struct LauncherView: View {
    let visit: NotchViewCoordinator.KeyboardVisit
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var coordinator = NotchViewCoordinator.shared
    @ObservedObject private var recents = LauncherRecents.shared
    @StateObject private var model = LauncherModel()
    @Default(.launcherRowHeight) private var rowHeight: CGFloat
    @Default(.launcherRecentsLimit) private var recentsLimit: Int

    @State private var query = ""
    @State private var selection = 0
    /// The row the last command asked the list to bring into view, cleared once it has.
    @State private var scrollTarget: String?
    /// Set when Return opened an app: that app takes focus, so nothing here gives it back.
    @State private var isLaunching = false
    @FocusState private var isSearching: Bool

    /// The top of the list, so a new query starts above the Recent header rather than below it.
    private static let topAnchor = "launcher.top"

    private var metrics: LauncherMetrics { LauncherMetrics(rowHeight: rowHeight) }

    private enum Results {
        case apps(LauncherList)
        case bots(HermesLauncher)

        var ids: [String] {
            switch self {
            case .apps(let list): list.rows.map(\.id)
            case .bots(let search): search.matches.map(\.id)
            }
        }
    }

    private var results: Results {
        let bots = MausBotStore.shared.provider == .mausBot ? MausBotStore.shared.bots.map { HermesLauncher.Bot(id: $0.id, name: $0.name, profile: $0.id) } : HermesChatStore.shared.launcherBots.map {
            HermesLauncher.Bot(id: $0.id, name: $0.name, profile: $0.details?.profile ?? $0.id)
        }
        if let search = HermesLauncher(query: query, bots: bots) {
            return .bots(search)
        }
        return .apps(LauncherList(apps: model.apps, recents: recentApps, query: query, metrics: metrics))
    }

    private func height(for results: Results) -> CGFloat {
        switch results {
        case .apps(let list): list.neededHeight
        case .bots(let search):
            metrics.field + 2 * metrics.spacing + CGFloat(max(1, search.matches.count)) * metrics.row
        }
    }

    var body: some View {
        let results = results
        VStack(spacing: metrics.spacing) {
            searchField(results)
            rows(results)
        }
        .padding(.horizontal, 6)
        .onAppear { model.refresh() }
        .modifier(KeyboardNotchTab(visit: visit, isLaunching: isLaunching) { isSearching = true })
        // A new query is a new list: it starts at the top, on its first row.
        .onChange(of: query) { _, _ in
            selection = 0
            scrollTarget = Self.topAnchor
        }
        // The surface follows what is on it: a search with two matches has no reason to be the
        // height of a list it is not showing. The window was sized for the maximum already.
        .onChange(of: height(for: results), initial: true) { _, height in
            if vm.owns(visit) { vm.measure(height, for: .launcher) }
        }
    }

    // MARK: - Field

    private func searchField(_ results: Results) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.gray)
            TextField("Search apps or type @ for a bot", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(.white)
                .focused($isSearching)
                .onSubmit { openSelection(in: results) }
                .onKeyPress(.upArrow) { move(by: -1, in: results) }
                .onKeyPress(.downArrow) { move(by: 1, in: results) }
        }
        .padding(.horizontal, 10)
        .frame(height: metrics.field)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.08))
        )
    }

    // MARK: - Rows

    /// The apps the user switched to most recently, resolved to what the list can draw and cut to
    /// the setting. Resolved before the cut: an app that has since been uninstalled should not eat
    /// one of the rows the setting asked for.
    private var recentApps: [LauncherApp] {
        Array(recents.bundleIDs.compactMap(model.app(withBundleID:)).prefix(recentsLimit))
    }

    private func rows(_ results: Results) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.topAnchor)
                    switch results {
                    case .apps(let list): appRows(list)
                    case .bots(let search): botRows(search)
                    }
                }
                .padding(.bottom, metrics.spacing)
            }
            // Only a command moves the list. The pointer never scrolls it: dragging the row out
            // from under the pointer would drag the selection along with it.
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.smooth) { proxy.scrollTo(target, anchor: .center) }
                scrollTarget = nil
            }
        }
    }

    @ViewBuilder
    private func appRows(_ list: LauncherList) -> some View {
        let selectedID = list.selected(selection)?.id
        if !list.recentRows.isEmpty {
            header("Recent")
            ForEach(list.recentRows) { appRow($0, selected: $0.id == selectedID) }
            if !list.otherRows.isEmpty { separator }
        }
        ForEach(list.otherRows) { appRow($0, selected: $0.id == selectedID) }
        if list.isEmpty {
            // Two literals rather than one ternary: `Text` only localizes what it can
            // see as a literal, and a String built in code is drawn verbatim.
            Group {
                if list.typed.isEmpty {
                    Text("No apps found")
                } else {
                    Text("No app matches “\(list.typed)”")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.gray)
            .frame(height: metrics.row, alignment: .bottomLeading)
            .padding(.horizontal, 8)
        }
    }

    @ViewBuilder
    private func botRows(_ search: HermesLauncher) -> some View {
        if search.matches.isEmpty {
            Group {
                if MausBotStore.shared.provider == .mausBot ? !MausBotStore.shared.paired : HermesChatStore.shared.gatewayID == nil {
                    Button("Open Chat Settings…") {
                        guard vm.owns(visit) else { return }
                        vm.close()
                        SettingsWindowController.shared.showHermesSettings()
                    }.buttonStyle(.plain)
                } else {
                    Text("No matching bots")
                }
            }
            .foregroundStyle(.secondary)
            .frame(height: metrics.row)
            .padding(.horizontal, 8)
        }
        ForEach(Array(search.matches.enumerated()), id: \.element.id) { index, bot in
            HStack(spacing: 9) {
                Image(systemName: "bubble.left.fill").foregroundStyle(.cyan)
                    .frame(width: metrics.icon)
                Text(bot.name).fontWeight(.medium)
                Text(verbatim: "@" + bot.profile).foregroundStyle(.secondary)
                Spacer()
                if index == selection {
                    Text("Open draft").foregroundStyle(.secondary)
                    Image(systemName: "return")
                }
            }
            .font(.system(size: metrics.name))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: metrics.row)
            .background(RoundedRectangle(cornerRadius: metrics.corner)
                .fill(index == selection ? .white.opacity(0.16) : .clear))
            .contentShape(Rectangle())
            .onHover { if $0 { selection = index } }
            .onTapGesture { compose(to: bot, draft: search.draft) }
            .id(bot.id)
        }
    }

    /// Takes a key rather than a String so the title is localized; `Text(String)` is drawn
    /// verbatim.
    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.gray)
            .frame(height: metrics.header, alignment: .bottomLeading)
            .padding(.horizontal, 8)
    }

    /// A hairline in the middle of the space the list reserves for it.
    private var separator: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
            .frame(height: 1)
            .frame(height: metrics.separator)
            .padding(.horizontal, 8)
    }

    private func appRow(_ row: LauncherList.Row, selected: Bool) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: model.icon(for: row.app))
                .resizable()
                .frame(width: metrics.icon, height: metrics.icon)
            Text(row.app.name)
                .font(.system(size: metrics.name, weight: .medium))
                .foregroundStyle(selected ? .white : .white.opacity(0.85))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: metrics.row)
        .background(
            RoundedRectangle(cornerRadius: metrics.corner, style: .continuous)
                .fill(selected ? .white.opacity(0.16) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { open(row.app) }
        // The pointer is the same cursor as the arrow keys: whatever is under it is what Return
        // opens. Leaving does not move the selection back, so the pointer can leave to type.
        .onHover { inside in
            guard inside else { return }
            selection = row.index
        }
    }

    // MARK: - Actions

    private func move(by delta: Int, in results: Results) -> KeyPress.Result {
        let ids = results.ids
        guard !ids.isEmpty else { return .handled }
        selection = min(max(selection + delta, 0), ids.count - 1)
        scrollTarget = ids[selection]
        return .handled
    }

    private func openSelection(in results: Results) {
        switch results {
        case .apps(let list):
            open(list.selected(selection)?.app)
        case .bots(let search):
            guard search.matches.indices.contains(selection) else { return }
            compose(to: search.matches[selection], draft: search.draft)
        }
    }

    private func compose(to bot: HermesLauncher.Bot, draft: String) {
        guard vm.owns(visit) else { return }
        if MausBotStore.shared.provider == .mausBot {
            MausBotStore.shared.select(bot.id, prefill: draft)
            coordinator.select(.chat, on: vm)
            return
        }
        let store = HermesChatStore.shared
        guard store.launcherBots.contains(where: { $0.id == bot.id }) else { return }
        store.select(bot.id, prefill: draft)
        coordinator.select(.chat, on: vm)
    }

    /// Launches, and leaves focus to the app that opens: this surface is done.
    private func open(_ app: LauncherApp?) {
        guard vm.owns(visit), let app else { return }
        isLaunching = true
        NSWorkspace.shared.openApplication(
            at: app.url, configuration: NSWorkspace.OpenConfiguration())
        vm.close()
    }
}

// MARK: - Model

/// The installed apps, and the icons the list draws for them.
@MainActor
final class LauncherModel: ObservableObject {
    @Published private(set) var apps: [LauncherApp] = []

    /// Decoding an icon costs more than the row it lands in, so each one is decoded once.
    private var icons: [String: NSImage] = [:]
    private var isScanning = false

    /// Re-reads the app folders. Cheap enough to run on every open, which is what makes an app
    /// installed a minute ago findable now.
    func refresh() {
        guard !isScanning else { return }
        isScanning = true
        Task.detached(priority: .userInitiated) {
            let found = LauncherAppScanner.scan()
            await MainActor.run {
                self.apps = found
                self.isScanning = false
            }
        }
    }

    /// A recent app is not necessarily in the scanned folders, so the system is asked as well.
    func app(withBundleID bundleID: String) -> LauncherApp? {
        if let known = apps.first(where: { $0.bundleID == bundleID }) { return known }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return LauncherApp(
            url: url, name: LauncherAppScanner.displayName(of: url), bundleID: bundleID)
    }

    func icon(for app: LauncherApp) -> NSImage {
        if let cached = icons[app.id] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        icons[app.id] = icon
        return icon
    }
}

#Preview {
    let vm = NotchViewModel()
    let _ = vm.coordinator.select(.launcher, on: vm)
    if let visit = vm.coordinator.tabs.keyboard {
        LauncherView(visit: visit)
            .environmentObject(vm)
            .frame(width: 578, height: 396)
            .padding()
            .background(.black)
    }
}
