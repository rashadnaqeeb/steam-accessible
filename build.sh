#!/bin/sh
# Builds build/Steam Accessible.app, signed with Developer ID and the hardened runtime.
#
#   ./build.sh            build and sign
#   ./build.sh --install  also replace /Applications/Steam Accessible.app
#   ./build.sh --release  also notarize, staple, and zip to dist/Steam-Accessible-<version>.zip
#
# SIGN_IDENTITY overrides the signing identity ("-" signs ad hoc, for building without a
# Developer ID; such a build cannot be released). NOTARY_PROFILE names the notarytool
# keychain profile (default "notary").
set -eu
cd "$(dirname "$0")"

APP_NAME="Steam Accessible"
VERSION=$(cat VERSION)
IDENTITY=${SIGN_IDENTITY:-"Developer ID Application"}
NOTARY_PROFILE=${NOTARY_PROFILE:-notary}
APP="build/$APP_NAME.app"
MODE=${1:-}

case "$MODE" in
  ""|--install|--release) ;;
  *) echo "usage: $0 [--install|--release]" >&2; exit 2 ;;
esac

rm -rf build
mkdir -p build

echo "build: compiling the applet"
osacompile -o "$APP" src/main.applescript
sed "s/__VERSION__/$VERSION/g" src/Info.plist > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
cp src/steam-a11y.sh "$APP/Contents/Resources/steam-a11y.sh"
chmod 755 "$APP/Contents/Resources/steam-a11y.sh"

echo "build: compiling set-url-handler for Apple silicon and Intel"
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos12" -o "build/set-url-handler-$arch" src/set-url-handler.swift
done
lipo -create -output "$APP/Contents/Resources/set-url-handler" build/set-url-handler-arm64 build/set-url-handler-x86_64
rm build/set-url-handler-arm64 build/set-url-handler-x86_64

echo "build: compiling the focus guard for Apple silicon and Intel"
clang -dynamiclib -fobjc-arc -O2 -Wall -arch arm64 -arch x86_64 -mmacosx-version-min=12.0 \
  -framework Cocoa -o "$APP/Contents/Resources/focus-guard.dylib" src/focus-guard.m

echo "build: signing as \"$IDENTITY\""
sign() {
  if [ "$IDENTITY" = "-" ]; then
    codesign --force --sign - "$@"
  else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"
  fi
}
sign "$APP/Contents/Resources/set-url-handler"
sign "$APP/Contents/Resources/focus-guard.dylib"
sign --entitlements src/entitlements.plist "$APP"
codesign --verify --deep --strict "$APP"
echo "build: $APP ($VERSION)"

case "$MODE" in
  --install)
    rm -rf "/Applications/$APP_NAME.app"
    ditto "$APP" "/Applications/$APP_NAME.app"
    echo "build: installed to /Applications"
    ;;
  --release)
    [ "$IDENTITY" != "-" ] || { echo "build: an ad hoc build cannot be notarized" >&2; exit 1; }
    mkdir -p dist
    SUBMISSION="build/submission.zip"
    ditto -c -k --keepParent "$APP" "$SUBMISSION"
    echo "build: submitting to Apple's notary service (this waits for the verdict)"
    xcrun notarytool submit "$SUBMISSION" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    rm -f "$SUBMISSION"
    ZIP="dist/Steam-Accessible-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "build: notarized and stapled; $ZIP"
    ;;
esac
