#!/bin/sh
# Builds a universal app, packs it into a DMG and publishes a GitHub release.
#   ./release.sh 1.0.0
set -e
cd "$(dirname "$0")"
VERSION="$1"
[ -n "$VERSION" ] || { echo "usage: ./release.sh <version>"; exit 1; }

swift test
rm -rf dist
./build.sh --universal dist
APP="dist/Klang Drop.app"
# The version goes into the build's Info.plist, not the source one.
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="dist/KlangDrop-$VERSION.dmg"
hdiutil create -volname "Klang Drop $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -r "$STAGE"
echo "Created $DMG"

git tag "v$VERSION"
git push origin "v$VERSION"
gh release create "v$VERSION" "$DMG" --title "Klang Drop $VERSION" --notes-file - <<NOTES
Universal build (Apple Silicon and Intel), macOS 14 or later.

The app is not notarized. On first launch right-click it and choose Open,
or run: xattr -dr com.apple.quarantine "/Applications/Klang Drop.app"

For OGG, Opus, APE, WMA, CUE images and the instant start, install ffmpeg: brew install ffmpeg
NOTES
