#!/bin/sh
# Builds Klang Drop.app.
#   ./build.sh                 → ~/Applications/Klang Drop.app, this Mac's architecture
#   ./build.sh --universal DIR → DIR/Klang Drop.app, Apple Silicon + Intel
set -e
cd "$(dirname "$0")"

DEST="$HOME/Applications"
UNIVERSAL=0
if [ "$1" = "--universal" ]; then UNIVERSAL=1; DEST="${2:-dist}"; fi

APP="$DEST/Klang Drop.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ $UNIVERSAL = 1 ]; then
    swift build -c release --arch arm64 --arch x86_64
    cp "$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/KlangDrop" "$APP/Contents/MacOS/KlangDrop"
else
    swift build -c release
    cp .build/release/KlangDrop "$APP/Contents/MacOS/KlangDrop"
fi
cp Info.plist "$APP/Contents/Info.plist"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# This Mac's build: signed with the developer certificate when there is one, so macOS keeps
# the app's permissions (local network) across rebuilds. Release builds are signed ad hoc.
IDENTITY="-"
if [ $UNIVERSAL = 0 ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')
    [ -n "$IDENTITY" ] || IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" "$APP"
if [ $UNIVERSAL = 0 ]; then
    # Let Finder and the Dock know about the app (Open With, the icon).
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" 2>/dev/null || true
fi
echo "Built $APP"
