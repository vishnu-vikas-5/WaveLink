#!/bin/bash
# Builds WaveLink.app around a compiled binary and packs it into a DMG whose window shows the
# app next to an Applications shortcut, so people can drag it in.
#
#   tools/make_mac_dmg.sh <path to the Wavelink binary> <output .dmg>
#
# Signing: with MACOS_SIGN_IDENTITY set (a "Developer ID Application: ..." identity in the
# keychain) the app is signed for distribution with the hardened runtime. Without it the app is
# ad-hoc signed, which runs but makes macOS warn after a download (see TESTING.md / site).
# Notarization: with MACOS_NOTARY_APPLE_ID, MACOS_NOTARY_TEAM_ID and MACOS_NOTARY_PASSWORD set
# (an app-specific password), the DMG is sent to Apple and the ticket is stapled to it.
set -euo pipefail
BIN="$1"
OUT="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$(mktemp -d)/WaveLink"
APP="$STAGE/WaveLink.app"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Wavelink"
chmod +x "$APP/Contents/MacOS/Wavelink"
cp "$ROOT/macOS/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$ROOT/macOS/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

if [ -n "${MACOS_SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$MACOS_SIGN_IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"

# The drag target: a shortcut to /Applications inside the DMG window.
ln -s /Applications "$STAGE/Applications"

rm -f "$OUT"
hdiutil create -volname "WaveLink" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT"

if [ -n "${MACOS_SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$MACOS_SIGN_IDENTITY" "$OUT"
fi
if [ -n "${MACOS_NOTARY_APPLE_ID:-}" ] && [ -n "${MACOS_NOTARY_TEAM_ID:-}" ] && [ -n "${MACOS_NOTARY_PASSWORD:-}" ]; then
  xcrun notarytool submit "$OUT" --apple-id "$MACOS_NOTARY_APPLE_ID" --team-id "$MACOS_NOTARY_TEAM_ID" \
    --password "$MACOS_NOTARY_PASSWORD" --wait
  xcrun stapler staple "$OUT"
fi

# Check the result: the app and the Applications shortcut are both in the image.
MNT="$(mktemp -d)"
hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$OUT" >/dev/null
trap 'hdiutil detach "$MNT" >/dev/null 2>&1 || true' EXIT
test -d "$MNT/WaveLink.app"
test -L "$MNT/Applications"
codesign --verify --strict "$MNT/WaveLink.app"
echo "DMG ready: $OUT (app + Applications shortcut, signature verified)"
