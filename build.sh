#!/bin/bash
# Builds "IndicatorSweeper.app" next to this script. Needs the Xcode Command Line Tools.
# bash build.sh            -> builds the app
# bash build.sh --install  -> also puts it in /Applications and opens it
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift isn't installed. Run:  xcode-select --install   then run this again."
  exit 1
fi

APP="IndicatorSweeper.app"
ARCH="$(uname -m)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
xcrun --sdk macosx swiftc -O -swift-version 5 \
  -target "${ARCH}-apple-macos14.0" \
  -framework AppKit -framework ApplicationServices -framework ServiceManagement \
  -o "$APP/Contents/MacOS/IndicatorSweeper" \
  Sources/main.swift

cp Info.plist "$APP/Contents/Info.plist"

if [ -f AppIcon.png ]; then
  echo "Making icon…"
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz AppIcon.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) AppIcon.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# With the "AniBehave Signing" certificate, every build keeps the same signature, so the
# permission you grant survives rebuilds. Without it, each build is signed ad hoc and the
# permission has to be granted again.
CERT_NAME="${SIGN_CERT:-AniBehave Signing}"
CERT_HASH="$(security find-identity -p codesigning 2>/dev/null \
  | awk -v name="\"$CERT_NAME\"" 'index($0, name) { print $2; exit }' || true)"
if [ -n "$CERT_HASH" ] && codesign --force --deep --sign "$CERT_HASH" "$APP"; then
  echo "Signed with \"$CERT_NAME\"."
else
  echo "Signed ad hoc."
  codesign --force --deep --sign - "$APP"
fi
echo "Done: $(pwd)/$APP"

if [ "${1:-}" = "--install" ]; then
  echo "Installing…"
  pkill -x IndicatorSweeper 2>/dev/null || true
  sleep 0.5
  rm -rf "/Applications/IndicatorSweeper.app"
  ditto "$APP" "/Applications/IndicatorSweeper.app"
  open "/Applications/IndicatorSweeper.app"
  echo "Installed and opened: /Applications/IndicatorSweeper.app"
else
  echo "Move it to /Applications, then open it. (Or run: bash build.sh --install)"
fi
