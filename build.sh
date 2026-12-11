#!/bin/bash
# Builds build/Folio.app. Pass "install" to also copy it to /Applications.
# Signs ad hoc unless --bundle-id or --cert IDENTITY is given.
set -euo pipefail
cd "$(dirname "$0")"

USAGE="Usage: $0 [install] [--adhoc | --bundle-id | --cert IDENTITY]"
INSTALL=false
# Signing: ad hoc by default. Permissions (Accessibility, Keychain) are tied to the designated requirement:
#   --adhoc      the build's hash, so they are lost on every rebuild
#   --bundle-id  ad hoc, with the bundle identifier as the requirement
#   --cert       IDENTITY, a certificate in the keychain
SIGN_MODE=adhoc
SIGN_IDENTITY=
while [[ $# -gt 0 ]]; do
    case "$1" in
        install) INSTALL=true ;;
        --adhoc) SIGN_MODE=adhoc ;;
        --bundle-id) SIGN_MODE=bundle-id ;;
        --cert)
            [[ $# -ge 2 ]] || { echo "$USAGE" >&2; exit 2; }
            SIGN_MODE=cert
            SIGN_IDENTITY=$2
            shift
            ;;
        *) echo "$USAGE" >&2; exit 2 ;;
    esac
    shift
done

# Signs the bundle or binary $1 as SIGN_MODE says; further arguments go to codesign.
sign() {
    local target=$1
    shift
    case "$SIGN_MODE" in
        adhoc) codesign --force --sign - "$@" "$target" ;;
        cert) codesign --force --sign "$SIGN_IDENTITY" "$@" "$target" ;;
        bundle-id)
            local id="" args=("$@") i
            if [[ -d "$target" ]]; then
                id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$target/Contents/Info.plist")
            fi
            for ((i = 0; i < ${#args[@]}; i++)); do
                [[ "${args[i]}" == --identifier ]] && id=${args[i + 1]}
            done
            codesign --force --sign - --requirements "=designated => identifier \"$id\"" "$@" "$target"
            ;;
    esac
}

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

# Folio Viewer: opens photos from Finder, as a separate app so it never affects Folio.
# Shares every source file except Folio's entry point.
VIEWER="$APP/Contents/Helpers/Folio Viewer.app"
mkdir -p "$VIEWER/Contents/MacOS" "$VIEWER/Contents/Resources"
cp "$APP/Contents/Resources/AppIcon.icns" "$VIEWER/Contents/Resources/"
SHARED=()
for f in Sources/*.swift; do [[ "$f" == Sources/FolioApp.swift ]] || SHARED+=("$f"); done
xcrun swiftc "${SWIFT_FLAGS[@]}" "${SHARED[@]}" Viewer/*.swift -o "$VIEWER/Contents/MacOS/FolioViewer"
cp Viewer/Info.plist "$VIEWER/Contents/Info.plist"
sign "$VIEWER"

xcrun swiftc "${SWIFT_FLAGS[@]}" Sources/*.swift -o "$APP/Contents/MacOS/Folio"
cp Info.plist "$APP/Contents/Info.plist"
sign "$APP"
echo "Built $APP"

if $INSTALL; then
    pkill -x Folio || true
    pkill -x FolioViewer || true
    rm -rf /Applications/Folio.app
    cp -R "$APP" /Applications/
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f \
        "/Applications/Folio.app/Contents/Helpers/Folio Viewer.app"
    echo "Installed /Applications/Folio.app"
fi
