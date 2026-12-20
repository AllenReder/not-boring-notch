# OpenMausBot chat backend (experimental)

The personal build's existing Chat tab now has a backend picker under Settings → Chat.
Hermes remains the default. Selecting OpenMausBot uses a separate device credential
in Keychain and drafts namespaced by server, paired device, and bot. No changes to the
MausBot server or Hermes gateway are required.

## Test on macOS

From the feature branch, before replacing the installed build:

```sh
./scripts/prepare-hermeskit.sh
./scripts/check-sources.sh
swiftc NotBoringNotch/components/Hermes/MausBotTransport.swift Tests/MausBotTransportTests.swift -o /tmp/mausbot-transport-tests
/tmp/mausbot-transport-tests
xcodebuild build -project NotBoringNotch.xcodeproj -scheme NotBoringNotch -configuration Debug -destination 'platform=macOS' -derivedDataPath /tmp/notch-mausbot-build
open "/tmp/notch-mausbot-build/Build/Products/Debug/Not Boring Notch.app"
```

Use a test bot. On MausBot, open Settings → Devices and issue a direct phone pairing
code. In Notch Settings → Chat, choose OpenMausBot and enter its direct HTTPS origin
(or the local companion's loopback address) and code. This uses the companion
`POST /api/pair`, not the restricted hooks Bot API. Host-only HTTPS and loopback HTTP
are supported; no relay-only pairing or arbitrary redirects.

- Ensure the bot has a main thread; the client deliberately does not send to whichever
  task happens to be selected in another client.
- Check the first page and Load earlier messages, then send from Notch and the phone
  or desktop alternately. Compare message IDs and thread IDs, close and reopen the notch.
- Check streamed replies, reply attachment playback, the closed-notch reply banner,
  and generic question/permission cards. Specialized cards and local computer approvals
  are to be completed in MausBot itself.
- Test network loss during send: the original draft remains and a retry is not automatic.
  Verify the main thread in MausBot before explicitly enabling another send.
- Switch back to Hermes; its account, draft, and prior interface should be unchanged.

Initial scope: text, replies/reactions, paged history, staged image/file sending, local WAV recording, received images and voice notes, generic pending cards, SSE connection, activity/reply banners, stop for an observed running turn, @ launcher and keyboard shortcuts. Full custom card parity, speech transcription, relay transport, advanced bot settings, and complete UI parity are follow-up work. Unsent attachments remain in memory until quitting; text drafts persist.
The first revision needs a macOS build and real device pairing before installing daily.

Install a verified committed feature build using the existing `scripts/install-local.sh`
and keep the previous version available with `scripts/install-local.sh --rollback`.
