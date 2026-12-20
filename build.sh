#!/bin/bash
# BandSplit · Created by Omer Aviad · © 2026 Omer Aviad. All rights reserved.
# Builds BandSplit.app next to this script. Needs Xcode or the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --product BandSplit
APP="BandSplit.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/BandSplit "$APP/Contents/MacOS/BandSplit"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Support/Credits.rtf "$APP/Contents/Resources/Credits.rtf"   # "Created by Omer Aviad" in About
codesign --force --sign - "$APP"   # ad-hoc signature, fine for your own Mac
echo "Built $(pwd)/$APP"
