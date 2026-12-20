#!/bin/bash
# BandSplit · Created by Omer Aviad · © 2026 Omer Aviad. All rights reserved.
# Builds a universal (Apple silicon + Intel) BandSplit.app, a drag-to-install DMG and a
# double-click installer package (.pkg) for this version.
#
#   ./release.sh                       ad-hoc signed (users click "Open Anyway" once)
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=bandsplit ./release.sh
#                                      signed + notarized + stapled (opens with no warning)
#   INSTALLER_ID="Developer ID Installer: Name (TEAMID)" also signs (and notarizes) the .pkg
#   (create the notary profile once with: xcrun notarytool store-credentials bandsplit)
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
OUT="dist"
APP="$OUT/BandSplit.app"
DMG="$OUT/BandSplit-$VERSION.dmg"
PKG="$OUT/BandSplit-$VERSION.pkg"

echo "Building universal binary…"
swift build -c release --product BandSplit --arch arm64 --arch x86_64
BIN=$(swift build -c release --product BandSplit --arch arm64 --arch x86_64 --show-bin-path)/BandSplit

rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BandSplit"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Support/Credits.rtf "$APP/Contents/Resources/Credits.rtf"   # "Created by Omer Aviad" in About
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
echo "Making installer package…"
PKGWORK=$(mktemp -d)
mkdir -p "$PKGWORK/root" "$PKGWORK/res"
cp -R "$APP" "$PKGWORK/root/"
# Always install into /Applications: never "upgrade" some other copy found elsewhere on disk.
pkgbuild --analyze --root "$PKGWORK/root" "$PKGWORK/component.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Delete :0:BundleIsRelocatable" "$PKGWORK/component.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$PKGWORK/component.plist"
pkgbuild --root "$PKGWORK/root" --component-plist "$PKGWORK/component.plist" \
    --identifier local.bandsplit.BandSplit.pkg --version "$VERSION" \
    --install-location /Applications "$PKGWORK/BandSplit-component.pkg" >/dev/null
sed "s/__VERSION__/$VERSION/" Support/pkg/welcome.html > "$PKGWORK/res/welcome.html"
cp Support/pkg/conclusion.html "$PKGWORK/res/"
cat > "$PKGWORK/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>BandSplit $VERSION</title>
    <welcome file="welcome.html" mime-type="text/html"/>
    <conclusion file="conclusion.html" mime-type="text/html"/>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <domains enable_localSystem="true" enable_anywhere="false" enable_currentUserHome="false"/>
    <volume-check><allowed-os-versions><os-version min="14.2"/></allowed-os-versions></volume-check>
    <choices-outline><line choice="default"><line choice="app"/></line></choices-outline>
    <choice id="default"/>
    <choice id="app" visible="false"><pkg-ref id="local.bandsplit.BandSplit.pkg"/></choice>
    <pkg-ref id="local.bandsplit.BandSplit.pkg" version="$VERSION" onConclusion="none">BandSplit-component.pkg</pkg-ref>
</installer-gui-script>
XML
SIGN_PKG=()
if [[ -n "${INSTALLER_ID:-}" ]]; then SIGN_PKG=(--sign "$INSTALLER_ID" --timestamp); fi
productbuild --distribution "$PKGWORK/distribution.xml" --resources "$PKGWORK/res" \
    --package-path "$PKGWORK" ${SIGN_PKG[@]+"${SIGN_PKG[@]}"} "$PKG" >/dev/null
rm -rf "$PKGWORK"
if [[ -n "${INSTALLER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    echo "Notarizing the installer…"
    xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$PKG"
fi

echo "Done:"
echo "  $(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"
echo "  $(pwd)/$PKG ($(du -h "$PKG" | cut -f1))"
