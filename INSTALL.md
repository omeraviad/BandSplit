# Installing BandSplit

*BandSplit is created by Omer Aviad.*

BandSplit plays your Mac's sound on several speakers at once (Bluetooth, built-in, monitor,
USB), in sync, with 8D, immersive surround, EQ and an on-device auto mode.

**Requirements:** macOS 14.2 (Sonoma) or later · Apple-silicon or Intel Mac.

---

## Option A — Installer package, double-click (easiest)

Every version has its own installer: `BandSplit-<version>.pkg`.

1. Open this repository's **Releases** page and download the latest `BandSplit-<version>.pkg`.
2. Double-click it. The first time, macOS says it *can't verify* the installer → click
   **Done**, then open **System Settings › Privacy & Security**, scroll down and click
   **Open Anyway** next to *"BandSplit-<version>.pkg was blocked"*. Confirm with your
   password or Touch ID.
3. Click **Continue → Install**, enter your password, then **Close**.
   BandSplit is now in **Applications** (an older version there is replaced; your settings
   are kept).
4. Open BandSplit from Applications or Launchpad. If macOS asks again, use the same
   **Open Anyway** step below.

## Option A2 — Disk image, drag to Applications

1. Open this repository's **Releases** page and download the latest `BandSplit-<version>.dmg`.
2. Double-click the DMG. In the window that opens, **drag BandSplit onto the Applications folder**.
3. Eject the DMG (the ⏏ next to "BandSplit" in Finder's sidebar).

### First launch (once)

BandSplit is not yet signed with an Apple Developer ID, so macOS asks you to confirm it once:

1. Open **Applications** and double-click **BandSplit**.
2. macOS says it *can't verify* BandSplit → click **Done** (not *Move to Trash*).
3. Open **System Settings › Privacy & Security**, scroll down to
   *"BandSplit was blocked to protect your Mac"* and click **Open Anyway**.
4. Confirm with your password or Touch ID. BandSplit opens; from now on it opens normally.

### Permissions (first time you press *Calibrate & Play*)

| macOS asks for | Why |
|---|---|
| **Microphone** | Only during calibration, to time and level each speaker. |
| **System Audio Recording** | To play your Mac's sound through all your speakers. |
| **Accessibility** (optional) | So the keyboard's volume keys turn all speakers up and down. BandSplit shows an **Allow…** button the first time you press Play; then switch BandSplit on in System Settings › Privacy & Security › Accessibility. Only the volume keys are used. |

If music stays silent: **System Settings › Privacy & Security › Screen & System Audio
Recording**, make sure BandSplit is on (under *System Audio Recording Only*), then press
Stop and Play in BandSplit.

### Updating

Quit BandSplit from its menu-bar icon, then double-click the new version's `.pkg` (or
drag the new DMG's app to Applications and choose **Replace**). macOS may ask for the
permissions again. If the volume keys stop controlling BandSplit after an update, open
System Settings › Privacy & Security › Accessibility, remove BandSplit with **−**, and allow
it again from BandSplit's **Allow…** button.

### Uninstalling

Quit BandSplit, drag it from Applications to the Trash. Optional clean-up:
`~/Library/Preferences/local.bandsplit.BandSplit.plist` and `~/Library/Logs/BandSplit.log`.

---

## Option B — Build from source

Needs Apple's Command Line Tools (`xcode-select --install`) or Xcode. No other dependencies.

```bash
git clone https://github.com/omeraviad/BandSplit.git
cd BandSplit
./build.sh            # builds BandSplit.app in this folder
open BandSplit.app
```

Run the offline test suite (crossover, delays, 8D, immersive, calibration, auto mode):

```bash
swift run -c release DSPCheck
```

Make a distributable installer (universal app + drag-to-install DMG in `dist/`):

```bash
./release.sh
```

With an Apple Developer ID, the same script signs and notarizes so users skip "Open Anyway":

```bash
xcrun notarytool store-credentials bandsplit     # once
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=bandsplit ./release.sh
```

---

## Getting started

1. Switch on the speakers you want in **Speakers** and give each a role (Full / Bass / Treble).
2. Set each Bluetooth speaker's own volume to about 70%.
3. Sit where you listen, keep the room quiet, press **Calibrate & Play** (≈2 s per speaker).
4. In **Room**, drag the speakers to where they really are (⌥-drag sets height), then drag *you*.
5. Pick **Spatial**: 8D Motion or Immersive — or turn on **Auto mode** and let BandSplit choose.

BandSplit keeps running in the menu bar when you close its window. Log for troubleshooting:
`~/Library/Logs/BandSplit.log`.
