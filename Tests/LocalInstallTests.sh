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
codesign --sign - --entitlements NotBoringNotch/NotBoringNotch.entitlements "$bundle"

expect_failure() {
    if "$installer" "$@" >/dev/null 2>&1; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
}

[[ -z $("$installer" --status) && ! -e "$NOTCH_INSTALL_DIR" ]] || exit 1
expect_failure --rollback
"$installer" --from-app "$bundle"
expect_failure --rollback
[[ $("$installer" --status) == "$installed (1.0, prebuilt)" ]] || exit 1
[[ $(codesign -d --entitlements - --xml "$installed" 2>/dev/null |
    plutil -extract 'com\.apple\.security\.app-sandbox' raw -) == true ]] || exit 1

plutil -replace CFBundleShortVersionString -string 2.0 "$plist"
expect_failure --from-app "$bundle"  # Broken signature.
codesign --force --sign - "$bundle"
"$installer" --from-app "$bundle"
[[ $("$installer" --status) == "$installed (2.0, prebuilt)"*"(1.0, prebuilt)" ]] || exit 1
"$installer" --rollback
[[ $("$installer" --status) == "$installed (1.0, prebuilt)"*"(2.0, prebuilt)" ]] || exit 1

plutil -replace CFBundleIdentifier -string com.allenreder.notboringnotch "$plist"
codesign --force --sign - "$bundle"
expect_failure --from-app "$bundle"
mv "$installed" "$work/real.app"
ln -s "$work/real.app" "$installed"
expect_failure --rollback
[[ -L "$installed" ]] || exit 1
