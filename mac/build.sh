#!/bin/bash
# Builds "Floating Lyrics.app" next to this file and opens it.
#   bash build.sh         build and open
#   bash build.sh check   run the quick checks of the lyrics and window logic instead
# Needs Apple's free command line tools; nothing is downloaded or installed here.
set -euo pipefail
cd "$(dirname "$0")"

if ! xcode-select -p >/dev/null 2>&1; then
    echo "Apple's command line tools are missing. macOS is offering to install them now."
    echo "When that is done, run this again."
    xcode-select --install
    exit 1
fi

name="Floating Lyrics"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compile=(xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos12.0")

if [ "${1:-}" = "check" ]; then
    "${compile[@]}" -o "$work/checks" Sources/Core.swift Tests/CoreChecks.swift
    "$work/checks"
    exit
fi

echo "Building, this takes a minute or so..."
app="$work/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
"${compile[@]}" -O -o "$app/Contents/MacOS/FloatingLyrics" Sources/*.swift
cp Info.plist "$app/Contents/Info.plist"
cp AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

# Copied files can carry marks that signing refuses.
xattr -cr "$app"
# A signature for this Mac only. It lets macOS remember the permission to read Spotify.
codesign --force --sign - "$app"

# Replace the version that is running, if any.
pkill -x FloatingLyrics && sleep 1 || true
rm -rf "./$name.app"
mv "$app" "./$name.app"
open "./$name.app"
echo "Done: $PWD/$name.app"
echo "Drag it to your Applications folder if you want to keep it."
