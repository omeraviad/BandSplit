<p align="center"><img src="docs/images/icon.png" width="128" alt="BandSplit icon"></p>

<h1 align="center">BandSplit · v0.6</h1>

<p align="center"><b>Play your Mac's sound on many speakers at once — in sync, in 3D.</b></p>

<p align="center">Created by <b>Omer Aviad</b></p>

> **Install:** from **Releases**, download `BandSplit-<version>.pkg` and double-click it
> (or use the `.dmg` and drag BandSplit to Applications). See [INSTALL.md](INSTALL.md) for
> the one-time "Open Anyway" step and permissions. Build from source: `./build.sh`.

![BandSplit main window](docs/images/app.png)

Bluetooth, built-in, monitor, USB: every speaker plays together, timed to the millisecond,
placed in a 3D model of your room, with 8D motion, immersive surround, EQ, and Spotify's
now-playing and up-next.

## A look inside

| 3D room | Speakers and sound |
|:---:|:---:|
| <img src="docs/images/room-3d.png" width="420" alt="3D room"> | <img src="docs/images/controls.png" width="420" alt="Speakers, spatial and sound controls"> |
| You (gold sphere) and each speaker in a real 3D room. Lines show the distance and the delay BandSplit applies so every speaker reaches you at the same moment. | Each speaker after calibration: distance, volume, delay, role (Full / Bass / Treble) and its own EQ. Below: spatial mode, master volume and bass crossover. |

![10-band master EQ with presets](docs/images/eq.png)

*10-band master EQ with presets. Auto mode can move these for each song.*

## What it does

- **Every speaker, together.** Captures all system audio (Spotify, YouTube, anything) and
  plays it on every speaker you switch on. Your Mac's normal output is muted while it runs
  and comes back when you press Stop. Your default speaker setting is never changed.
- **Calibrate & Play.** Each speaker plays a short sweep in turn; the Mac's microphone
  times it and measures its loudness. Every speaker is then delayed to match the slowest
  and the volumes are levelled, and the music starts. No AI model or API key involved — an
  acoustic measurement (within 0.1 ms in a simulated room with echo and noise; real rooms
  are a little less exact). Calibration measures at the Mac's microphone.
- **3D room.** Place yourself and every speaker in a 3D room — distance, side, height
  (seated or standing). BandSplit re-times and re-levels the speakers for where *you* are:
  sound travels ~2.9 ms per metre and drops ~6 dB per doubling of distance, combined with
  what calibration measured. Delays glide smoothly, so moving things never clicks.
  Drag to move · ⌥-drag to raise/lower · drag empty space to turn the view · scroll to zoom.
- **Roles.** Each speaker is *Full*, *Bass* (below the crossover) or *Treble* (above it),
  with a Linkwitz-Riley crossover that adds back up to exactly the original sound.
- **Spatial: 8D Motion.** The music travels around you through the speakers you placed,
  at constant loudness; the bass stays put.
- **Spatial: Immersive.** Works on any stereo song. In every frequency band, the sound is
  split into *direct* (voices, instruments) and *ambience* (reverb, room) using the
  primary/ambient decomposition of Avendano & Jot (2004) in its PCA form (Goodwin & Jot
  2007). Direct sound is placed by direction across the speakers in front of you; ambience
  is decorrelated and spread around you, stronger from the sides and rear. Adds ~23 ms.
- **Auto mode (the "brain").** Listens on-device (no internet, no key) and picks the EQ
  curve, bass and spatial mode for each song. It combines Apple's built-in sound
  classifier (SoundAnalysis, 303 classes: synthesizer, guitars, drums, piano, orchestra,
  singing, rapping, speech…) with BandSplit's own measurements (tempo and beat strength,
  loudness, dynamics, bass, brightness, stereo width). Styles: Electronic, Hip-hop, Rock,
  Pop, Acoustic, Jazz, Classical, Ambient, Spoken word. For dance music, 8D turns once
  every 4 bars in time with the beat. A new style must hold for 8 s before it switches,
  and EQ changes glide over ~3 s. Touching the EQ or spatial controls hands control back
  to you. An open-source genre model (YAMNet or CED-tiny, Apache-2.0) could be added later.
- **EQ.** A 10-band master EQ with presets, and an EQ per speaker (the *EQ* button on
  each speaker).
- **Now Playing.** The current Spotify song and cover art, with no setup. Optional *Up
  next* after a one-time Spotify sign-in (see below).
- **Volume keys.** While BandSplit plays, the keyboard's volume up / down / mute keys turn
  *every* speaker up or down together (normally they'd only change one), with a gold volume
  display at the top right. ⌥⇧ + volume key = fine steps. Needs the Accessibility
  permission (allow it again after installing an update); all other keys pass through untouched. The volume slider in Control Center
  still controls only macOS's own output.
- **Live spectrum and meters**, and a menu-bar icon so it keeps running with the window closed.

## Requirements

- macOS 14.2 or later (Core Audio process taps; tested on macOS 27). Apple's Command Line
  Tools or Xcode to build.

## Build and run

```bash
./build.sh
open BandSplit.app
```

macOS asks for: **Microphone** (calibration only) and **System Audio Recording** (to
capture what you play). Each rebuild gives the app a new ad-hoc signature, so macOS may ask
again; if music stays silent, open System Settings › Privacy & Security › Screen & System
Audio Recording, remove BandSplit, then Play again and allow it.

## Using it

1. Switch on your speakers and pick a role for each.
2. Turn each Bluetooth speaker's own volume to about 70%.
3. Sit where you listen with the Mac near you, keep the room quiet, press **Calibrate & Play**
   (about 2 s per speaker; 1 s each for 7 or more).
4. In the **Room**, drag the speakers to where they really are and set their height
   (⌥-drag). Then move yourself — delays and levels follow you. The small laptop marks
   where calibration happened.
5. Choose **Spatial**: 8D Motion or Immersive. Shape the sound with the **EQ**.
6. **Sync click** plays a click on all speakers: one click = in sync; a "flam" = not.

Plain **Play** without calibrating uses the room positions and macOS's own latency
handling (it already offsets most Bluetooth delay); calibrate for real sync.
The calibration sweeps play at a fixed level (about −10 dB), not affected by Master.

### Spotify "Up next" (optional, one time)

Now playing works by itself. The queue is only available through Spotify's Web API:
1. At <https://developer.spotify.com/dashboard> choose **Create app**.
2. Add the Redirect URI `http://127.0.0.1:43821/callback`, tick **Web API**, save.
3. Paste the app's **Client ID** into BandSplit (Now Playing › *Show up next…*) and press Connect.

Spotify's **Personal tier** rules (Feb/Dec 2026): the account that owns the developer app
needs **Spotify Premium**, and up to **5** users can use it. Sign-in uses PKCE (no secret);
the refresh token is kept in your Keychain. Sources:
[migration guide](https://developer.spotify.com/documentation/web-api/tutorials/february-2026-migration-guide),
[Feb 2026 update](https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security),
[Dec 2026 update](https://developer.spotify.com/blog/2026-12-08-updates-to-spotify-for-developers),
[redirect URIs](https://developer.spotify.com/documentation/web-api/concepts/redirect_uri),
[Get queue](https://developer.spotify.com/documentation/web-api/reference/get-queue).

## Making a download for other Macs

```bash
./release.sh
```

This builds one app for Apple-silicon and Intel Macs (macOS 14.2+) and two downloads for
the version in `Support/Info.plist`:

- `dist/BandSplit-<version>.pkg`: a double-click installer (Continue → Install) that puts
  BandSplit in /Applications, replacing an older version. Its welcome and finish pages are in
  `Support/pkg/`.
- `dist/BandSplit-<version>.dmg`: a drag-to-install disk image with BandSplit, an
  Applications shortcut and "How to install BandSplit.txt".

Attach both to a GitHub release (`gh release create v<version> dist/BandSplit-<version>.*`).

- **Without a Developer ID (today):** the app is ad-hoc signed. The first time a user opens a
  downloaded copy, macOS says it can't verify it; they click Done, then System Settings ›
  Privacy & Security › **Open Anyway** (once). The instructions file explains this.
- **With a Developer ID ($99/year Apple Developer Program, no App Store needed):** the same
  script signs with the hardened runtime, notarizes and staples, and BandSplit opens with no
  warning:
  `DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=bandsplit ./release.sh`
  (first run `xcrun notarytool store-credentials bandsplit`). Add
  `INSTALLER_ID="Developer ID Installer: Your Name (TEAMID)"` to sign and notarize the .pkg
  too. Entitlements:
  `Support/BandSplit.entitlements` (audio input).
- The Intel build is included but has not been run (this Mac has no Rosetta).

## App icon

`Support/make-icon.swift` draws the gold Didot "BS" monogram (1024 px master
`Support/AppIcon-1024.png`); `Support/AppIcon.icns` is built from it with `iconutil`.

## Mac App Store and the iPhone app (not planned for now)

- **Needs:** Xcode 26 (free, Mac App Store) and the Apple Developer Program ($99/year).
- **Biggest unknown:** whether the App Sandbox allows everything BandSplit does. System-audio
  taps and aggregate devices in the sandbox *likely* work (one developer reports it with the
  `com.apple.security.device.audio-input` entitlement), but no Apple source confirms the full
  setup (several speakers + Bluetooth + tap + mic, muting other apps, changing sample rates).
  First step: a signed, sandboxed test build. Entitlements: app-sandbox, device.audio-input,
  network.client (+ network.server for the Spotify sign-in, or switch it to
  ASWebAuthenticationSession). App Review watch-outs: 2.4.4/2.5.9 (muting other apps and
  changing sample rates must clearly be the app's purpose; restore everything on quit).
- **iPhone app:** iOS can't capture other apps' sound or play different signals to several
  speakers, so the phone can't run BandSplit's engine. Its job: a remote control over Wi-Fi,
  and "Follow me" — its mic times test chirps from where you sit and the Mac re-syncs.

## Honest limits

- **Lip-sync:** everything is delayed to match the slowest speaker (Bluetooth), so video is
  late; Immersive adds ~23 ms more.
- **Many Bluetooth speakers:** a Mac's built-in Bluetooth streams to only about 2–3
  speakers reliably. For 10–20, use USB Bluetooth audio transmitters (each is its own speaker
  device), speakers with a party/multi-link mode, or wired/HDMI/USB speakers.
- **AirPlay speakers can't be synced:** ~2 s delay, beyond the calibration window.
- **Bluetooth delay can change** on reconnect or codec change — recalibrate if the sync
  click flams.
- The 3D room is only as accurate as where you place things; measure roughly with a tape.
- More than 3 speakers, several Bluetooth speakers at once, and Spotify "Up next" have not
  yet been tested on real hardware.

## Troubleshooting

Log: `~/Library/Logs/BandSplit.log` (speaker layout, calibration per speaker, levels).

## How it works

```mermaid
flowchart LR
    A["All apps<br/>(Spotify, YouTube, …)"] --> T["Core Audio<br/>process tap"]
    T --> AG["Private aggregate device<br/>one clock, drift-compensated"]
    AG --> MP

    subgraph MP["MultiProcessor (real-time)"]
        direction LR
        EQ["Master EQ"] --> X["Crossover"]
        X -->|"bass"| G
        X -->|"mids + highs"| SP{"Spatial"}
        SP -->|"Off"| G
        SP -->|"8D"| P8["8D pan"] --> G
        SP -->|"Immersive"| UP["Upmixer<br/>direct + ambience"] --> G
        G["Per speaker:<br/>EQ → gain → delay"]
    end

    MP --> S1["🔊 Speaker 1"]
    MP --> S2["🔊 Speaker 2"]
    MP --> SN["🔊 Speaker N"]

    RS["RoomSolver<br/>3D positions + calibration"] -. "delay, gain,<br/>direction" .-> G
    BR["Auto mode brain<br/>on-device analysis"] -. "EQ, bass,<br/>spatial mode" .-> EQ
```

**Calibrate & Play**, in short:

```mermaid
sequenceDiagram
    participant B as BandSplit
    participant S as Each speaker
    participant M as Mac microphone
    loop one speaker at a time
        B->>S: short sweep (150 Hz – 12 kHz)
        S->>M: sound travels through the room
        M->>B: recording
        B->>B: matched filter → arrival time and loudness
    end
    B->>B: delay every speaker to match the slowest, level the volumes
    B->>S: music starts, in sync
```

| File | What it holds |
|---|---|
| `Sources/BandSplitDSP/MultiProcessor.swift` | Real-time engine for N speakers, 8D, routing |
| `Sources/BandSplitDSP/Upmixer.swift` | Immersive surround (STFT primary/ambient, VBAP, decorrelators) |
| `Sources/BandSplitDSP/RoomSolver.swift` | 3D room → delay, level, direction per speaker |
| `Sources/BandSplitDSP/Calibration.swift` | Sweep, recorder, matched-filter analysis |
| `Sources/BandSplitDSP/EQ.swift`, `Filters.swift`, `SpectrumMeter.swift` | EQ, crossover, delays, analyzer |
| `Sources/BandSplitDSP/MusicBrain.swift` | Tempo/beat/bass/width analysis and the auto-mode decisions |
| `Sources/BandSplit/AutoBrain.swift` | Live analysis with Apple's on-device sound classifier |
| `Sources/BandSplit/AudioIO.swift` | Core Audio tap and aggregate device (background queue) |
| `Sources/BandSplit/SplitEngine.swift` | Settings, room, calibrate & play flow |
| `Sources/BandSplit/VolumeKeys.swift`, `Sources/BandSplitDSP/MediaKeys.swift` | Volume keys for all speakers, on-screen volume |
| `Sources/BandSplit/Stage3D.swift` | SceneKit 3D room with drag, orbit, zoom |
| `Sources/BandSplit/SpotifyLink.swift`, `NowPlaying.swift` | Spotify now playing, up next, sign-in |
| `Sources/BandSplit/ContentView.swift`, `EQViews.swift`, `Theme.swift` | The black-and-gold interface |
| `Sources/DSPCheck/main.swift` | 38 offline checks (`swift run -c release DSPCheck`) |

## Author

BandSplit is created by **Omer Aviad**.
© 2026 Omer Aviad. All rights reserved.
