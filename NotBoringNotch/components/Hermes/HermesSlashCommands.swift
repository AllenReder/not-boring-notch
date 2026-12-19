import HermesKit
import SwiftUI

/// Complete only the final, independent slash word. A name mentioned after
/// prose stays a reference. Only a command at the start is dispatched by Hermes.
struct HermesSlashQuery: Equatable {
    let range: NSRange
    let word: String

    init?(_ text: String) {
        guard let slash = text.lastIndex(of: "/"),
              slash == text.startIndex || text[text.index(before: slash)].isWhitespace else { return nil }
        let name = text[text.index(after: slash)...]
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        range = NSRange(slash..<text.endIndex, in: text)
        word = String(name)
    }

    /// Prefer prefixes, then substrings, preserving catalog order within each.
    func matches(in commands: [SlashCommand]) -> [SlashCommand] {
        if word.isEmpty { return commands }
        let search = word.lowercased()
        var starts: [SlashCommand] = []
        var contains: [SlashCommand] = []
        for command in commands {
            let name = command.name.dropFirst().lowercased()
            // A bare /btw or /bg still needs a space and an argument.
            if name == search { return command.requiresArgument ? [command] : [] }
            if name.hasPrefix(search) { starts.append(command) }
            else if name.contains(search) { contains.append(command) }
        }
        return starts + contains
    }
}

/// Selection is by name so a late catalog refresh cannot pick the wrong row.
@MainActor @Observable
final class HermesSlashSelection {
    var highlighted: String?
    private var dismissed: String?
    @ObservationIgnored private var pointer = NSEvent.mouseLocation

    /// A newly shown or keyboard-scrolled row can arrive under a stationary
    /// pointer. Do not let those hover events undo keyboard selection.
    func hover(_ name: String) {
        let location = NSEvent.mouseLocation
        guard location != pointer else { return }
        pointer = location
        highlighted = name
    }

    func reset() {
        pointer = NSEvent.mouseLocation
        highlighted = nil
        dismissed = nil
    }

    func dismiss(_ text: String) {
        highlighted = nil
        dismissed = text
    }

    func query(in text: String) -> HermesSlashQuery? {
        guard text != dismissed else { return nil }
        return HermesSlashQuery(text)
    }

    func selected(in items: [SlashCommand]) -> SlashCommand? {
        items.first { $0.name == highlighted } ?? items.first
    }

    func move(_ step: Int, in items: [SlashCommand]) {
        guard !items.isEmpty else { return }
        pointer = NSEvent.mouseLocation
        let i = items.firstIndex { $0.name == highlighted } ?? 0
        highlighted = items[(i + step + items.count) % items.count].name
    }
}

struct HermesSlashMenu: View {
    enum Catalog { case loading, ready, failed }

    let bot: HermesKit.Contact
    let items: [SlashCommand]
    let selection: HermesSlashSelection
    let catalog: Catalog
    let maxHeight: CGFloat
    let pick: (SlashCommand) -> Void
    let retry: () -> Void

    private let rowHeight: CGFloat = 40

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Group {
            if items.isEmpty {
                status
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            } else {
                rows
                    .frame(height: min(CGFloat(items.count) * rowHeight, max(rowHeight, maxHeight - 8)))
            }
        }
        .padding(4)
        .clipShape(shape)
        .background(Color(red: 0.092, green: 0.108, blue: 0.137).opacity(0.97), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.75).allowsHitTesting(false))
        .glassEffect(.regular, in: shape)
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands and skills")
    }

    @ViewBuilder
    private var status: some View {
        switch catalog {
        case .loading:
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("Loading commands…")
            }
        case .failed:
            HStack {
                Text("Could not load commands")
                Spacer()
                Button("Retry", action: retry).foregroundStyle(.cyan)
            }
        case .ready:
            Text("No commands available right now").foregroundStyle(.secondary)
        }
    }

    private var rows: some View {
        let selected = selection.selected(in: items)?.name
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { command in
                        let active = command.name == selected
                        Button { pick(command) } label: {
                            HStack(spacing: 10) {
                                HermesAvatar(bot: bot, size: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: command.name)
                                            .font(.system(size: 13, weight: .semibold))
                                        if command.kind == .skill {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(.cyan)
                                                .accessibilityLabel("Skill")
                                        }
                                    }
                                    if !command.description.isEmpty {
                                        Text(verbatim: command.description)
                                            .font(.system(size: 13))
                                            .foregroundStyle(.white.opacity(active ? 0.88 : 0.68))
                                    }
                                }
                                .lineLimit(1)
                                Spacer(minLength: 4)
                                if active {
                                    Image(systemName: "return")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.leading, 6)
                            .padding(.trailing, 12)
                            .frame(height: rowHeight)
                            .background(active ? Color.accentColor.opacity(0.42) : .clear,
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .onContinuousHover { phase in
                            if case .active = phase { selection.hover(command.name) }
                        }
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .help(Text(verbatim: command.description.isEmpty ? command.name : command.description))
                        .id(command.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selected, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }
}
