#!/bin/bash
# Generate the personal build's local Swift package from a pinned public snapshot.
set -euo pipefail
cd "$(dirname "$0")/.."
upstream=https://github.com/usual-labs/usual-bot.git
commit=e133e93cc49e04a7eb58d2a756bcbec9e84fb07e
package=Vendor/HermesKit
patches=(scripts/hermeskit-patches/*.patch)
stamp="$commit $(git hash-object scripts/prepare-hermeskit.sh "${patches[@]}")"
# Check generated files as well as the inputs. Local edits and partial copies
# (including a missing avatar) must not be mistaken for a prepared package.
fingerprint() (
    cd "$1"
    export LC_ALL=C
    find -s Sources Tests HermesAvatars Package.swift LICENSE -type f -exec shasum -a 256 {} + | shasum -a 256
)
if [[ -f "$package/HermesAvatars/hermes-mark.png" && -f "$package/Package.swift" && -f "$package/.notch-source" &&
      $(cat "$package/.notch-source") == "$stamp" && -f "$package/.notch-files" &&
      $(cat "$package/.notch-files") == "$(fingerprint "$package")" ]]; then
    exit 0
fi
if [[ -L "$package" || ( -e "$package" && ! -f "$package/.notch-source" ) ]]; then
    echo "Please move the unmanaged $package out of the way." >&2
    exit 1
fi

mkdir -p Vendor
work=$(mktemp -d Vendor/.hermeskit-XXXXXXXX)
cleanup() {
    if [[ -d "$work/old" && ! -e "$package" ]]; then
        if ! mv "$work/old" "$package"; then
            echo "Could not restore the previous package. It remains in $work/old." >&2
            return 1
        fi
    fi
    rm -rf "$work"
}
trap cleanup EXIT
repo=${USUAL_BOT_REPO:-}
if [[ -z "$repo" ]]; then
    repo="$work/upstream"
    git init -q "$repo"
    git -C "$repo" fetch --quiet --depth=1 --no-tags "$upstream" "$commit"
fi
art=Packages/UsualUI/Sources/UsualUI/Resources
git -C "$repo" archive "$commit" Packages/HermesKit LICENSE "$art/Avatars" "$art/hermes-mark.png" | tar -xf - -C "$work"
new="$work/Packages/HermesKit"
mv "$work/LICENSE" "$new/"
mv "$work/$art/Avatars" "$new/HermesAvatars"
mv "$work/$art/hermes-mark.png" "$new/HermesAvatars/"
cp "$new/LICENSE" "$new/HermesAvatars/LICENSE"
echo "Avatar illustrations by Usual Bot (usual-labs/usual-bot), $commit, Apache 2.0." > "$new/HermesAvatars/CREDITS.txt"

# Isolate even file-based Keychain entries, which have no per-app access group on Mac.
sources="$new/Sources/HermesKit"
find "$sources" "$new/Tests/HermesKitTests/MediaStoreTests.swift" -name '*.swift' -exec sed -E -i '' \
    -e 's/"Usual Bot (gateway sign-in|push relay|app lock|phone access)"/"Not Boring Notch Local \1"/g' \
    -e 's/"UsualBot(Demo|\/Drafts|-playback-)/"NotBoringNotchLocal\1/g' \
    -e 's/cachesDirectory.appending\(path: "UsualBot"/cachesDirectory.appending(path: "NotBoringNotchLocal"/g' {} +
for service in "gateway sign-in" "push relay" "app lock" "phone access"; do
    grep -rFq "\"Not Boring Notch Local $service\"" "$sources" || {
        echo "Check HermesKit's keychain service for $service." >&2
        exit 1
    }
done
# The same preparation runs in a checkout and inside the installer's git archive.
# Keep git apply rooted in the extracted package, away from any enclosing checkout.
for patch in "${patches[@]}"; do
    GIT_CEILING_DIRECTORIES="$(cd "$new/.." && pwd -P)" \
        git -C "$new" apply --whitespace=error "$PWD/$patch"
done
fingerprint "$new" > "$new/.notch-files"
echo "$stamp" > "$new/.notch-source"
if [[ -d "$package" ]]; then mv "$package" "$work/old"; fi
mv "$new" "$package"
echo "Prepared $package from $upstream at $commit"
