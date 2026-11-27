#!/bin/bash
# Builds build/Folio.app. Pass "install" to also copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

# SwiftUI's macros (@State etc.) ship with Xcode, not the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

APP=build/Folio.app
SWIFT_FLAGS=(-O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0")

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" Tools/IconRenderer/main.swift -o build/icon-renderer
build/icon-renderer build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

xcrun swiftc "${SWIFT_FLAGS[@]}" Sources/*.swift -o "$APP/Contents/MacOS/Folio"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    pkill -x Folio || true
    rm -rf /Applications/Folio.app
    cp -R "$APP" /Applications/
    echo "Installed /Applications/Folio.app"
fi
