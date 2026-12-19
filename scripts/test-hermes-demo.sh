#!/bin/bash
# Run after building Debug for the current Mac. No network or sign-in.
set -euo pipefail
cd "$(dirname "$0")/.."
derived=${1:-build/DerivedData}
products="$derived/Build/Products/Debug"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chat=NotBoringNotch/components/Hermes
taskpolicy -c utility swiftc -DDEBUG -target "$(uname -m)-apple-macos26.0" \
    -I "$products" "$products/HermesKit.o" \
    "$chat"/{HermesChatStore,HermesChatPolicy,HermesComposer,HermesPendingView,HermesChatView}.swift \
    Tests/Integration/HermesChatDemo.swift -o "$work/demo"
NOTCH_HERMES_DEMO=1 "$work/demo"
