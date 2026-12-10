#!/bin/sh
# Builds build/Tab Chat.app. Needs only the Xcode Command Line Tools (no Xcode project).
# The web UI is copied from ../tab-chat, so the extension and the app share one copy of panel.*.
set -eu
cd "$(dirname "$0")"
APP="build/Tab Chat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
swiftc -O -parse-as-library -target arm64-apple-macos13.0 \
  -o "$APP/Contents/MacOS/TabChat" TabChat/*.swift
cp TabChat/Info.plist "$APP/Contents/"
cp TabChat/chrome-shim.js "$APP/Contents/Resources/"
cp ../tab-chat/panel.html ../tab-chat/panel.css ../tab-chat/panel.js "$APP/Contents/Resources/web/"
codesign --force --sign - "$APP" # ad-hoc: runs on this Mac, not notarized
echo "Built $APP"
