#!/bin/bash
# Use the app's Debug HermesKit build and its in-memory gateway test transports.
set -euo pipefail
cd "$(dirname "$0")/../.."
products="${1:-build/DerivedData}/Build/Products/Debug"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
taskpolicy -c utility swiftc -DDEBUG -target "$(uname -m)-apple-macos26.0" \
    -I "$products" "$products/HermesKit.o" Vendor/HermesKit/Tests/HermesKitTests/Fakes.swift \
    NotBoringNotch/components/Hermes/Hermes{ChatStore,ChatPolicy,BotOrder,VoiceRecorder}.swift \
    scripts/testing/HermesConversationTests.swift -o "$work/smoke"
TMPDIR="$work/" "$work/smoke"
taskpolicy -c utility swiftc -DDEBUG -target "$(uname -m)-apple-macos26.0" \
    -I "$products" "$products/HermesKit.o" Vendor/HermesKit/Tests/HermesKitTests/Fakes.swift \
    NotBoringNotch/components/Hermes/Hermes{ChatStore,ChatPolicy,BotOrder,VoiceRecorder}.swift \
    scripts/testing/Hermes{Submission,MediaIsolation,GatewaySwitch,Answer,TextRecovery}Tests.swift -o "$work/submission"
TMPDIR="$work/" "$work/submission"
