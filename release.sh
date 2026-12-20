#!/bin/bash
# Builds a universal (Apple silicon + Intel) BandSplit.app and a drag-to-install DMG.
#
#   ./release.sh                       ad-hoc signed (users click "Open Anyway" once)
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=bandsplit ./release.sh
#                                      signed + notarized + stapled (opens with no warning)
#   (create the notary profile once with: xcrun notarytool store-credentials bandsplit)
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
OUT="dist"
APP="$OUT/BandSplit.app"
DMG="$OUT/BandSplit-$VERSION.dmg"

echo "Building universal binary…"
swift build -c release --product BandSplit --arch arm64 --arch x86_64
BIN=$(swift build -c release --product BandSplit --arch arm64 --arch x86_64 --show-bin-path)/BandSplit

rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BandSplit"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
lipo -info "$APP/Contents/MacOS/BandSplit"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "Signing with $DEVELOPER_ID (hardened runtime)…"
    codesign --force --timestamp --options runtime --entitlements Support/BandSplit.entitlements --sign "$DEVELOPER_ID" "$APP"
else
    echo "Signing ad-hoc (no Developer ID)…"
    codesign --force --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"

echo "Making disk image…"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "Support/How to install BandSplit.txt" "$STAGE/"
cp Support/AppIcon.icns "$STAGE/.VolumeIcon.icns"
hdiutil create -volname "BandSplit $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$OUT/tmp.dmg" >/dev/null
# Give the mounted disk the BandSplit icon, then compress.
MNT=$(hdiutil attach -nobrowse -noautoopen "$OUT/tmp.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}')
if command -v SetFile >/dev/null; then SetFile -a C "$MNT"; fi
hdiutil detach "$MNT" -quiet
hdiutil convert "$OUT/tmp.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$OUT/tmp.dmg"; rm -rf "$STAGE"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "Notarizing (a few minutes)…"
        xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
    fi
fi
echo "Done: $(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"
