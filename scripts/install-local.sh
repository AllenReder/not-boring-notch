#!/bin/bash
# Install one committed personal build, retaining the previous bundle for rollback.
set -euo pipefail
cd "$(dirname "$0")/.."
name="Not Boring Notch Local"
identifier=com.allenreder.notboringnotch.local
dest=${NOTCH_INSTALL_DIR:-"$HOME/Applications"}
mode=${1:-install}
die() { echo "$*" >&2; exit 1; }
case "$mode:$#" in
    install:0|--status:1|--rollback:1|--from-app:2) ;;
    *) die "Usage: $0 [--status | --rollback | --from-app path/to/build.app]" ;;
esac
[[ "$dest" == /* ]] || die "NOTCH_INSTALL_DIR must be an absolute path."
if [[ "$mode" != --status ]]; then mkdir -p "$dest"; fi
if [[ -d "$dest" ]]; then dest=$(cd "$dest" && pwd -P); fi
app="$dest/$name.app"
previous="$dest/.$name.previous"

verify() {
    local helper entitlements key
    local required=(app-sandbox network.client network.server device.audio-input files.user-selected.read-write)
    # Existing installs and the rollback copy can predate one-click image downloads.
    if [[ ${2:-existing} == new ]]; then required+=(files.downloads.read-write); fi
    [[ -d "$1" && ! -L "$1" ]] || die "Missing or invalid app: $1"
    [[ $(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist") == "$identifier" ]] ||
        die "Unexpected bundle ID at $1"
    codesign --verify --deep --strict "$1"
    helper="$1/Contents/XPCServices/NotBoringNotchXPCHelper.xpc"
    [[ -d "$helper" && ! -L "$helper" &&
       $(plutil -extract CFBundleIdentifier raw "$helper/Contents/Info.plist") == "$identifier.NotBoringNotchXPCHelper" ]] ||
        die "Missing or unexpected personal XPC helper at $1"
    entitlements=$(codesign -d --entitlements - --xml "$1" 2>/dev/null) ||
        die "Cannot read signed entitlements at $1"
    for key in "${required[@]}"; do
        [[ $(plutil -extract "com\.apple\.security\.${key//./\\.}" raw -expect bool - \
            <<< "$entitlements" 2>/dev/null) == true ]] || die "Missing signed entitlement $key at $1"
    done
}
if [[ "$mode" == --status ]]; then
    for bundle in "$app" "$previous"; do
        [[ -e "$bundle" || -L "$bundle" ]] || continue
        verify "$bundle"
        plist="$bundle/Contents/Info.plist"
        version=$(plutil -extract CFBundleShortVersionString raw "$plist")
        revision=$(plutil -extract NotBoringNotchCommit raw "$plist" 2>/dev/null || echo prebuilt)
        echo "$bundle ($version, $revision)"
    done
    exit 0
fi

check_idle() {
    [[ -e "$app" ]] || return 0
    local executable
    executable=$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")
    if ps -axww -o comm= | grep -Fx "$app/Contents/MacOS/$executable" >/dev/null; then
        die "Quit $name before replacing it."
    fi
}
lock="$dest/.not-boring-notch-install.lock"
mkdir "$lock" || die "Another install may be running. Check $lock."
work=
cleanup() {
    if [[ -n "$work" && -d "$work/old" ]]; then
        if [[ ! -e "$app" && ! -L "$app" ]]; then mv "$work/old" "$app"; fi
        echo "Install interrupted. Check $work." >&2
    elif [[ -n "$work" ]]; then
        rm -rf "$work"
    fi
    rmdir "$lock"
}
trap cleanup EXIT
work=$(mktemp -d "$dest/.not-boring-notch-XXXXXXXX")
new="$work/$name.app"
if [[ -e "$app" || -L "$app" ]]; then verify "$app"; fi
if [[ -e "$previous" || -L "$previous" || "$mode" == --rollback ]]; then verify "$previous"; fi
check_idle

if [[ "$mode" == --rollback ]]; then
    ditto "$previous" "$new"
else
    if [[ "$mode" == --from-app ]]; then
        verify "$2" new
        ditto "$2" "$new"
        if [[ -f Vendor/HermesKit/LICENSE && ! -e "$new/Contents/Resources/HermesKit-LICENSE" ]]; then
            mkdir -p "$new/Contents/Resources"
            cp Vendor/HermesKit/LICENSE "$new/Contents/Resources/HermesKit-LICENSE"
        fi
    else
        revision=$(git rev-parse HEAD)
        echo "Building $revision from Git. Uncommitted files are excluded."
        mkdir "$work/src"
        git archive "$revision" | tar -xf - -C "$work/src"
        "$work/src/scripts/prepare-hermeskit.sh"
        taskpolicy -c utility xcodebuild build -quiet \
            -project "$work/src/NotBoringNotch.xcodeproj" -scheme NotBoringNotch \
            -configuration Release -destination 'platform=macOS' -derivedDataPath "$work/build"
        mv "$work/build/Build/Products/Release/Not Boring Notch.app" "$new"
        cp "$work/src/Vendor/HermesKit/LICENSE" "$new/Contents/Resources/HermesKit-LICENSE"
        plutil -insert NotBoringNotchCommit -string "$revision" "$new/Contents/Info.plist"
    fi
    plist="$new/Contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$plist"
    plutil -replace CFBundleDisplayName -string "$name" "$plist"
    # See RELEASING.md. Keep sandbox entitlements and let the ad-hoc framework load.
    codesign --force --deep --sign - --preserve-metadata=entitlements "$new"
fi

if [[ "$mode" == --rollback ]]; then verify "$new"; else verify "$new" new; fi
check_idle
if [[ -d "$app" ]]; then mv "$app" "$work/old"; fi
mv "$new" "$app"
if [[ -d "$work/old" ]]; then
    if [[ -d "$previous" ]]; then mv "$previous" "$work/discard"; fi
    mv "$work/old" "$previous"
fi
echo "Installed $app"
