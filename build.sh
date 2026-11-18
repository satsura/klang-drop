#!/bin/sh
# Builds ~/Applications/Klang Drop.app.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Klang Drop.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swift build -c release
cp .build/release/KlangDrop "$APP/Contents/MacOS/KlangDrop"
cp Info.plist "$APP/Contents/Info.plist"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
# Let Finder and the Dock know about the app (Open With, the icon).
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" 2>/dev/null || true
echo "Built $APP"
