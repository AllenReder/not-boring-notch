#!/bin/bash
# Exercise real macOS signing, replacement and rollback without installing or launching Notch.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
export NOTCH_INSTALL_DIR="$work/Applications"
installer=scripts/install-local.sh
bundle="$work/Build.app"
installed="$NOTCH_INSTALL_DIR/Not Boring Notch Local.app"
mkdir -p "$bundle/Contents/MacOS"
echo 'int main(void) { return 0; }' | cc -x c - -o "$bundle/Contents/MacOS/Fixture"
plist="$bundle/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleExecutable -string Fixture "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert CFBundleIdentifier -string com.allenreder.notboringnotch.local "$plist"
plutil -insert CFBundleShortVersionString -string 1.0 "$plist"
helper="$bundle/Contents/XPCServices/NotBoringNotchXPCHelper.xpc"
mkdir -p "$helper/Contents/MacOS"
cp "$bundle/Contents/MacOS/Fixture" "$helper/Contents/MacOS/Fixture"
helper_plist="$helper/Contents/Info.plist"
cp "$plist" "$helper_plist"
plutil -replace CFBundlePackageType -string 'XPC!' "$helper_plist"
sign_fixture() {
    plutil -replace CFBundleIdentifier -string "$1" "$helper_plist"
    codesign --force --sign - "$helper"
    codesign --force --sign - --entitlements NotBoringNotch/NotBoringNotch.entitlements "$bundle"
}

expect_failure() {
    if "$installer" "$@" >/dev/null 2>&1; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
}

[[ -z $("$installer" --status) && ! -e "$NOTCH_INSTALL_DIR" ]] || exit 1
expect_failure --rollback
sign_fixture com.allenreder.notboringnotch.NotBoringNotchXPCHelper
expect_failure --from-app "$bundle"
helper_id=com.allenreder.notboringnotch.local.NotBoringNotchXPCHelper
sign_fixture "$helper_id"
codesign --force --sign - "$bundle"
expect_failure --from-app "$bundle"  # Valid signature, absent entitlements.
cp NotBoringNotch/NotBoringNotch.entitlements "$work/partial.plist"
plutil -replace 'com\.apple\.security\.device\.audio-input' -bool false "$work/partial.plist"
codesign --force --sign - --entitlements "$work/partial.plist" "$bundle"
expect_failure --from-app "$bundle"
cp NotBoringNotch/NotBoringNotch.entitlements "$work/legacy.plist"
plutil -remove 'com\.apple\.security\.files\.downloads\.read-write' "$work/legacy.plist"
codesign --force --sign - --entitlements "$work/legacy.plist" "$bundle"
expect_failure --from-app "$bundle"
[[ ! -e "$installed" ]] || exit 1
sign_fixture "$helper_id"
"$installer" --from-app "$bundle"
expect_failure --rollback
[[ $("$installer" --status) == "$installed (1.0, prebuilt)" ]] || exit 1
[[ $(codesign -d --entitlements - --xml "$installed" 2>/dev/null |
    plutil -extract 'com\.apple\.security\.app-sandbox' raw -) == true ]] || exit 1

# The installer must still upgrade from, inspect and roll back to an older signed version.
codesign --force --sign - --entitlements "$work/legacy.plist" "$installed"
"$installer" --status
plutil -replace CFBundleShortVersionString -string 2.0 "$plist"
expect_failure --from-app "$bundle"  # Broken signature.
sign_fixture "$helper_id"
"$installer" --from-app "$bundle"
[[ $("$installer" --status) == "$installed (2.0, prebuilt)"*"(1.0, prebuilt)" ]] || exit 1
"$installer" --rollback
[[ $("$installer" --status) == "$installed (1.0, prebuilt)"*"(2.0, prebuilt)" ]] || exit 1

plutil -replace CFBundleIdentifier -string com.allenreder.notboringnotch "$plist"
sign_fixture "$helper_id"
expect_failure --from-app "$bundle"
mv "$installed" "$work/real.app"
ln -s "$work/real.app" "$installed"
expect_failure --rollback
[[ -L "$installed" ]] || exit 1
