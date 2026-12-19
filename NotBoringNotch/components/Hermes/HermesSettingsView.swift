import AppKit
import HermesKit
import KeyboardShortcuts
import SwiftUI

struct HermesSettingsView: View {
    private let store = HermesChatStore.shared
    @State private var confirmingSignOut = false

    var body: some View {
        @Bindable var model = store.model
        Form {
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
            Section {
                KeyboardShortcuts.Recorder("Toggle Hermes Chat", name: .toggleHermesChat)
                LabeledContent("Select a bot by position", value: "⌘1 – ⌘9")
                LabeledContent("Next / previous bot", value: "Tab / ⇧Tab")
                LabeledContent("Send / new line", value: "↩ / ⇧↩")
            } header: {
                Text("Keyboard shortcuts")
            } footer: {
                Text("In Chat, ⌘1 through ⌘9 select the first nine bots from left to right. Hover over a bot to see its shortcut.")
            }
        }
        .navigationTitle("Hermes")
        .onAppear { store.start() }
    }

    private func signIn() {
        guard case .signedOut = store.model.session else { return }
        store.model.signIn(presenter: HermesBrowserPresenter())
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
