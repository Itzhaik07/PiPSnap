#!/bin/bash
# Builds PiPSnap.app next to this script. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

APP="PiPSnap.app"
# A fixed signing identity keeps the Accessibility permission across rebuilds.
# Override with SIGN_IDENTITY=...; falls back to ad-hoc if the identity is missing.
IDENTITY="${SIGN_IDENTITY:-CenterClick Local}"

# App icon (regenerated only when the drawing script changes).
if [ ! -f AppIcon.icns ] || [ Tools/make_icon.swift -nt AppIcon.icns ]; then
    WORK="$(mktemp -d)"
    swift Tools/make_icon.swift "$WORK/icon.png"
    SET="$WORK/AppIcon.iconset"
    mkdir "$SET"
    for s in 16 32 128 256 512; do
        sips -z $s $s "$WORK/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
        sips -z $((s * 2)) $((s * 2)) "$WORK/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$SET" -o AppIcon.icns
    rm -rf "$WORK"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Universal binary: Apple silicon and Intel, macOS 13 or later.
BIN="$(mktemp -d)"
for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" Sources/*.swift -o "$BIN/$arch"
done
lipo -create "$BIN/arm64" "$BIN/x86_64" -output "$APP/Contents/MacOS/PiPSnap"
rm -rf "$BIN"

if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
    codesign --force --sign "$IDENTITY" --identifier local.pipsnap "$APP"
    echo "Signed with \"$IDENTITY\""
else
    codesign --force --sign - --identifier local.pipsnap "$APP"
    echo "Identity \"$IDENTITY\" not found: signed ad-hoc (permission resets on each rebuild)"
fi
echo "Built $(pwd)/$APP"

# `./build.sh install` also copies the app to /Applications and relaunches it.
if [ "${1:-}" = "install" ]; then
    pkill -f "PiPSnap.app/Contents/MacOS/PiPSnap" || true
    rm -rf /Applications/PiPSnap.app
    cp -R "$APP" /Applications/PiPSnap.app
    open /Applications/PiPSnap.app
    echo "Installed /Applications/PiPSnap.app"
fi
