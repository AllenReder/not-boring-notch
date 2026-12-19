#!/bin/bash
# Run after building Debug for the current Mac. No network or sign-in.
set -euo pipefail
cd "$(dirname "$0")/.."
derived=${1:-build/DerivedData}
products="$derived/Build/Products/Debug"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chat=NotBoringNotch/components/Hermes
taskpolicy -c utility swiftc -DDEBUG -DHERMES_INTEGRATION_TESTS -target "$(uname -m)-apple-macos26.0" \
    -I "$products" "$products/HermesKit.o" \
    "$chat"/{HermesChatStore,HermesChatPolicy,HermesBotOrder,HermesChatLayout,HermesPendingView,HermesChatView,HermesMessage,HermesSendFlight}.swift \
    "$chat"/{HermesComposer,HermesSlashCommands,HermesVoiceRecorder,HermesBotBar,HermesWorkingIndicator}.swift "$chat"/HermesAppearance*.swift "$chat"/HermesMarkdown*.swift "$chat"/HermesAvatar*.swift "$chat"/HermesMedia*.swift \
    Tests/Integration/{HermesChatDemo,HermesHistoryTests}.swift -o "$work/demo"
export NOTCH_HERMES_DEMO=1 NOTCH_HERMES_AVATARS="$PWD/Vendor/HermesKit/HermesAvatars"
"$work/demo"
taskpolicy -c utility swiftc -DDEBUG -target "$(uname -m)-apple-macos26.0" \
    -I "$products" "$products/HermesKit.o" "$chat"/{HermesChatPolicy,HermesChatStore,HermesBotOrder,HermesVoiceRecorder}.swift "$chat"/HermesMedia*.swift \
    Tests/Integration/HermesVoiceTests.swift -o "$work/voice"
"$work/voice"
taskpolicy -c utility swiftc -DDEBUG -target "$(uname -m)-apple-macos26.0" \
    -I "$products" "$products/HermesKit.o" "$chat"/{HermesChatPolicy,HermesChatStore,HermesBotOrder,HermesVoiceRecorder}.swift \
    Tests/Integration/HermesBotOrderStoreTests.swift -o "$work/order"
"$work/order"
