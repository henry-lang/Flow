#!/bin/bash
set -euo pipefail

if [[ $(uname -s) != Darwin ]] || (( $(sw_vers -productVersion | cut -d. -f1) < 14 )); then
    echo 'Flow requires macOS 14 or later.' >&2
    exit 1
fi
if ! command -v cmake >/dev/null || ! xcrun --find swiftc >/dev/null 2>&1; then
    echo 'Install Xcode and CMake, then run this script again.' >&2
    exit 1
fi

destination=${1:-"$HOME/Applications"}
mkdir -p "$destination"
destination=$(cd "$destination" && pwd -P)
app="$destination/Flow.app"
if [[ -e $app || -L $app ]]; then
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
    if [[ -L $app || $bundle_id != local.offlinedictation.Dictation ]]; then
        printf 'A different app already exists at %s.\n' "$app" >&2
        exit 1
    fi
fi

cd "$(dirname "$0")"
git submodule update --init --depth 1
./scripts/setup-model
./scripts/setup-meetings
./scripts/setup-cleanup
./scripts/build

stage=$(mktemp -d "$destination/.flow-install.XXXXXX")
cleanup() {
    if [[ -d $stage/Previous.app ]]; then
        if [[ -e $app || -L $app ]] || ! mv "$stage/Previous.app" "$app"; then
            printf 'Previous copy kept at %s/Previous.app\n' "$stage" >&2
            return
        fi
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

ditto dist/Flow.app "$stage/Flow.app"
codesign --verify --deep --strict "$stage/Flow.app"
if [[ -d $app ]]; then
    mv "$app" "$stage/Previous.app"
fi
mv "$stage/Flow.app" "$app"
rm -rf "$stage/Previous.app"
printf 'Installed %s\n' "$app"
