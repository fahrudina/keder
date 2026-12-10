#!/bin/sh
# Builds build/Tab Chat.app. Needs only the Xcode Command Line Tools (no Xcode project).
# The web UI is copied from ../tab-chat, so the extension and the app share one copy of panel.*.
set -eu
cd "$(dirname "$0")"
APP="build/Tab Chat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
swiftc -O -parse-as-library -target arm64-apple-macos14.0 \
  -o "$APP/Contents/MacOS/TabChat" TabChat/*.swift
cp TabChat/Info.plist "$APP/Contents/"
cp TabChat/chrome-shim.js "$APP/Contents/Resources/"
cp ../tab-chat/panel.html ../tab-chat/panel.css ../tab-chat/panel.js "$APP/Contents/Resources/web/"
codesign --force --sign - "$APP" # ad-hoc: runs on this Mac, not notarized
# An ad-hoc signature changes every build, and macOS ties the Accessibility and Screen Recording permissions
# to it: the old entries stay switched on but no longer work. Remove them, so the app asks again when needed.
for service in Accessibility ScreenCapture; do
  tccutil reset "$service" dev.keder.tabchat >/dev/null 2>&1 || echo "Note: remove Tab Chat from $service in System Settings and add it again."
done
echo "Built $APP"
