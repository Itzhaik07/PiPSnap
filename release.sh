#!/bin/bash
# Makes a release: bash release.sh 1.2
# Sets the version, builds, and writes dist/PiPSnap-1.2.zip. If the GitHub CLI is installed
# and signed in, it also commits, pushes and publishes the release.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "Usage: bash release.sh <version>, e.g. 1.2"; exit 1; }

# Installed copies only accept updates signed with this certificate.
security find-identity -p codesigning | grep -q "\"${SIGN_IDENTITY:-CenterClick Local}\"" \
    || { echo "Signing certificate not found: existing copies would refuse this update."; exit 1; }

BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist) + 1 ))
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" Info.plist
bash build.sh
mkdir -p dist
ZIP="dist/PiPSnap-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --norsrc --keepParent PiPSnap.app "$ZIP"
echo "Packaged $ZIP"

if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
    git add -A
    git diff --cached --quiet || git commit -m "Release $VERSION"
    git push
    gh release create "v$VERSION" "$ZIP" --title "PiPSnap $VERSION" --generate-notes
else
    echo "To publish: push the code, then create a GitHub release tagged v$VERSION and attach $ZIP"
fi
