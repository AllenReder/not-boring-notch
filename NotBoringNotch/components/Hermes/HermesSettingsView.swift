import AppKit
import HermesKit
import KeyboardShortcuts
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let showHermesSettings = Notification.Name("showHermesSettings")
}

enum HermesSettingsPage: String, CaseIterable {
    case general = "General"
    case bots = "Bots"
    case notifications = "Notifications"
    case appearance = "Appearance"

    var terms: [String] {
        switch self {
        case .general: ["Gateway", "Chat", "Keyboard shortcuts", "Toggle Hermes Chat", "Sign in with browser",
                        "Unverified drafts", "Unassigned drafts"]
        case .bots: ["Manage bots", "Reply banners", "Show avatar in chat bar", "Bot order", "Default bot", "Pin", "Hide bot", "Hidden bots", "Agents"]
        case .notifications: ["Show active bots on the notch", "Replies and completed tasks", "Approvals and questions",
                              "Show reply previews", "Muted bots", "Reply banner duration"]
        case .appearance: ["Chat appearance", "Chat width", "Maximum chat height", "Hide top avatar bar", "Show messages only",
                           "Hide tool calls, activity summaries and past approvals. Pending requests stay above the composer.",
                           "Message text size",
                           "Message avatar size", "Sent bubble color", "Agent bubble color", "Working indicator"]
        }
    }

    static func matching(_ query: String) -> Self? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        return allCases.first { page in
            ([page.rawValue] + page.terms).contains {
                $0.localizedStandardContains(term) || NSLocalizedString($0, comment: "").localizedStandardContains(term)
            }
        }
    }
}

struct HermesSettingsView: View {
    private let store = HermesChatStore.shared
    @State private var confirmingSignOut = false
    @State private var page: HermesSettingsPage
    let query: String

    init(query: String) {
        self.query = query
        _page = State(initialValue: HermesSettingsPage.matching(query)
            ?? (ChatCoordinator.shared.gatewayID == nil ? .general : .bots))
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Chat Settings", selection: $page) {
                ForEach(HermesSettingsPage.allCases, id: \.self) { tab in
                    Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)

            Form {
                switch page {
                case .general:
                    if ChatCoordinator.shared.provider == .hermes { general }
                    else { MausBotSettings() }
                    shortcuts
                case .bots: HermesBotOrderSettings()
                case .notifications: HermesNotificationSettings()
                case .appearance: HermesAppearanceSettings()
                }
            }
            .formStyle(.grouped)
            .id(page)
        }
        .navigationTitle(ChatCoordinator.shared.provider.rawValue)
        .onReceive(NotificationCenter.default.publisher(for: .showHermesSettings)) { _ in
            if ChatCoordinator.shared.gatewayID == nil { page = .general }
        }
        .onChange(of: query) {
            if let match = HermesSettingsPage.matching(query) { page = match }
        }
        .onChange(of: ChatCoordinator.shared.gatewayID) { _, gateway in
            if gateway == nil { page = .general }
        }
    }

    @ViewBuilder
    private var general: some View {
        @Bindable var model = store.model
        Section("Hermes Gateway") {
            if model.isRestoring && !store.demo {
                ProgressView("Restoring sign-in…")
            } else {
                switch model.session {
                case .signedOut:
                    TextField("Gateway address", text: $model.gatewayInput, prompt: Text("https://hermes.example.com"))
                        .onSubmit { signIn() }
                    if let problem = model.problem {
                        Text(problem).foregroundStyle(.red).textSelection(.enabled)
                    }
                    Button("Sign in with browser") { signIn() }
                        .disabled(model.gatewayInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                case .signingIn(let gateway):
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Signing in to \(gateway.displayName)…")
                        Spacer()
                        Button("Cancel") { model.cancelSignIn() }
                    }
                case .signedIn(let gateway):
                    LabeledContent("Gateway", value: gateway.baseURL.absoluteString)
                    switch model.link {
                    case .online:
                        Label(store.demo ? "Offline demo" : "Connected", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .connecting: ProgressView("Connecting…")
                    case .offline(let reason):
                        Label(reason, systemImage: "wifi.slash").foregroundStyle(.orange)
                    }
                    if !store.demo {
                        HStack {
                            Button("Reconnect") { model.reconnect() }
                            Spacer()
                            Button("Sign out…", role: .destructive) { confirmingSignOut = true }
                                .confirmationDialog("Sign out of Hermes?", isPresented: $confirmingSignOut) {
                                    Button("Sign out", role: .destructive) { model.signOut() }
                                } message: {
                                    Text("This removes this app’s local drafts and cached messages for this gateway.")
                                }
                        }
                    }
                }
            }
        }
        if store.gatewayID != nil { HermesRecoveredDrafts() }
        if !store.demo, !model.isRestoring, let gateway = try? GatewayAddress(parsing: model.gatewayInput),
           model.drafts.hasUnverifiedFiles(for: gateway) {
            HermesUnverifiedDrafts(gateway: gateway, drafts: model.drafts)
                .id(gateway)
        }
    }

    private var shortcuts: some View {
        Section {
            KeyboardShortcuts.Recorder("Toggle Chat", name: .toggleHermesChat)
            LabeledContent("Select a bot by position", value: "⌘1 – ⌘9")
            LabeledContent("Next / previous bot", value: "Tab / ⇧Tab")
            LabeledContent("Send / new line", value: "↩ / ⇧↩")
        } header: {
            Text("Keyboard shortcuts")
        } footer: {
            if HermesAppearance.shared.hideBotBar {
                Text("You can still switch bots with ⌘1–9 or Tab when the avatar bar is hidden.")
            } else {
                Text("In Chat, ⌘1 through ⌘9 select the first nine bots from left to right. Hover over a bot to see its shortcut.")
            }
        }
    }

    private func signIn() {
        guard case .signedOut = store.model.session else { return }
        store.model.signIn(presenter: HermesBrowserPresenter())
    }
}

/// A gateway may omit the account ID. Let the Mac owner recover the local
/// content explicitly without importing it into whichever login comes next.
private struct HermesUnverifiedDrafts: View {
    let gateway: GatewayAddress
    let drafts: Drafts
    @State private var available = true
    @State private var confirming = false
    @State private var busy = false

    var body: some View {
        if available {
            Section("Unverified drafts") {
                Text("This gateway did not identify the previous account. Verify your Mac login to export its local drafts and unsent messages as JSON. Nothing will be sent.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Export drafts…") { manage(exporting: true) }
                    Spacer()
                    Button("Delete drafts…", role: .destructive) { confirming = true }
                        .confirmationDialog("Delete unverified drafts and unsent messages from this Mac?",
                                            isPresented: $confirming) {
                            Button("Remove", role: .destructive) { manage(exporting: false) }
                        }
                }
                .disabled(busy)
            }
        }
    }

    private func manage(exporting: Bool) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let action: Drafts.UnverifiedAction
                if exporting {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "Hermes-Drafts.json"
                    panel.allowedContentTypes = [.json]
                    guard await panel.begin() == .OK, let url = panel.url else { return }
                    action = .export(url)
                } else {
                    action = .delete
                }
                try await drafts.manageUnverifiedFiles(
                    for: gateway, action: action, reason: String(localized: "Manage unverified Hermes drafts on this Mac"))
                available = drafts.hasUnverifiedFiles(for: gateway)
            } catch {
                NSApp.presentError(error)
            }
        }
    }
}

@MainActor
private final class HermesBrowserPresenter: SignInPresenter {
    func present(_ url: URL, onCancel: @escaping @MainActor () -> Void) {
        if !NSWorkspace.shared.open(url) { onCancel() }
    }

    func dismiss() {
        NSApp.activate()
    }
}
