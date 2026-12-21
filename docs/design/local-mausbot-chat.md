# OpenMausBot chat backend (experimental)

The personal build's existing Chat tab has a backend picker under Settings → Chat.
The intended end state is one Telegram-style UI with two backend adapters. The
composer, message bubble, footer and avatar geometry, collapsed tool disclosure,
waiting indicator, text-send flight, roster strip, pending request panel, scroll
document, recording controls, media grouping, image preview and voice playback are
shared; backend-specific identities
and server payloads are translated at their adapter boundaries. Do not create a
second visual implementation for a different backend.
Hermes remains the default. Selecting OpenMausBot uses a separate device credential
in Keychain and drafts namespaced by server, paired device, and bot. Only the selected backend connects. Switching away pauses Hermes through HermesKit
or closes the MausBot session. The shared settings pages use separate notification
preferences for each backend. On first use, MausBot inherits the existing notification
settings to preserve preview privacy. Bot order, pins, hidden bots and the default bot
are scoped to the paired device. No server changes are required.

## Static bot portraits

Chat, settings, activity and notifications share the same portrait. A custom photo uses
the companion attachment route, crop, zoom and focal point. Mascots use the bundled
OpenMausBot outlines, face anchors and palette. Static expressions and gradients
approximate the live client without pointer tracking, animation or a WebView.

To update the catalog, run `node scripts/import-maus-avatars.mjs /path/to/OpenMausBot`
with Node 24 or newer and a trusted checkout. Commit the generated JSON and license
files together. The app build needs neither Node nor the checkout. Run
`Tests/MausAvatarTests.swift` through the standalone test suite to check rasterization.

## Test on macOS

From the feature branch, before replacing the installed build:

```sh
./scripts/prepare-hermeskit.sh
./scripts/check-sources.sh
./scripts/run-tests.sh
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
- Check the first page and Load earlier messages; reopen, reconnect, and ensure
  already loaded rows and the reading anchor survive an overlapping snapshot.
  Then send from Notch and the phone
  or desktop alternately. Compare message IDs and thread IDs, close and reopen the notch.
- Verify a plain text message moves from the editor into one outgoing bubble; the optimistic row is replaced by the server sendId, not duplicated. Check the shared avatar + waiting bubble and that consecutive tool calls collapse into one disclosure, including before a digest arrives.
- Check streamed replies, reply attachment playback, the closed-notch reply banner,
  and generic question/permission cards. Specialized cards and local computer approvals
  are to be completed in MausBot itself.
- Interrupt a send in bot A. Verify that its unconfirmed text remains visible, including
  after reopening the app, and that bot B can still send. Check the main conversation
  in MausBot before enabling another send in A. The app never retries automatically.
- Send an image, edit the caption while uploading, and switch bots. On return, the
  next draft should remain and the delivered image should be gone from the composer.
- Fail the first history request while SSE connects. Check that Retry history restores
  sending. Finish a reply elsewhere while disconnected and check that the waiting
  indicator clears after reconnecting.
- Pin, hide, reorder and mute bots. Check the visible order in Chat, keyboard shortcuts
  and Launcher. Confirm that notification previews can be configured independently.
- Switch back to Hermes; its account, draft, and prior interface should be unchanged.

Initial scope: text, replies/reactions, paged history, staged image/file sending, local WAV recording, received images and voice notes, generic pending cards, SSE connection, activity/reply banners, stop for an observed running turn, @ launcher and keyboard shortcuts. Full custom card parity, speech transcription, relay transport, advanced bot settings, and complete UI parity are follow-up work. Unsent attachments remain in memory until quitting; text drafts persist.
The first revision needs a macOS build and real device pairing before installing daily.

Install a verified committed feature build using the existing `scripts/install-local.sh`
and keep the previous version available with `scripts/install-local.sh --rollback`.
