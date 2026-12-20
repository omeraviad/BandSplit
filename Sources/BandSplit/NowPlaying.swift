// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AppKit
import SwiftUI

/// Album art, song, up next, and the live spectrum.
struct NowPlayingCard: View {
    @ObservedObject var spotify: SpotifyLink
    let onSetup: () -> Void

    var body: some View {
        LuxCard(title: "Now Playing", trailing: AnyView(trailing)) {
            HStack(spacing: 14) {
                Artwork(url: spotify.now?.artworkURL, size: 76)
                VStack(alignment: .leading, spacing: 4) {
                    if let t = spotify.now {
                        Text(t.name).font(.system(size: 16, weight: .semibold, design: .serif)).foregroundStyle(Lux.text).lineLimit(1)
                        Text(t.artist).font(.system(size: 12)).foregroundStyle(Lux.muted).lineLimit(1)
                        HStack(spacing: 6) {
                            Image(systemName: spotify.isPlaying ? "waveform" : "pause.fill").font(.system(size: 9))
                            Text(spotify.isPlaying ? "PLAYING ON SPOTIFY" : "PAUSED").font(.system(size: 8.5, weight: .semibold)).tracking(1.6)
                        }
                        .foregroundStyle(Lux.gold)
                    } else {
                        Text("Nothing from Spotify yet").font(.system(size: 14, weight: .medium, design: .serif)).foregroundStyle(Lux.text)
                        Text("Play or skip a song in the Spotify app and it appears here.").font(.system(size: 11)).foregroundStyle(Lux.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            if !spotify.upNext.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    MicroLabel("Up next")
                    ForEach(spotify.upNext.prefix(3)) { t in
                        HStack(spacing: 8) {
                            Artwork(url: t.artworkURL, size: 22)
                            Text(t.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Lux.text).lineLimit(1)
                            Text(t.artist).font(.system(size: 11)).foregroundStyle(Lux.muted).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            if let m = spotify.message {
                Text(m).font(.system(size: 10.5)).foregroundStyle(Color(red: 0.95, green: 0.6, blue: 0.5)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if spotify.connected {
            Button("Spotify ✓") { onSetup() }.buttonStyle(SmallTextButtonStyle())
        } else {
            Button("Show up next…") { onSetup() }.buttonStyle(SmallTextButtonStyle())
        }
    }
}

struct Artwork: View {
    let url: URL?
    let size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.14, style: .continuous).fill(Color.black.opacity(0.5))
            if let url {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
            } else {
                Image(systemName: "music.note").font(.system(size: size * 0.38)).foregroundStyle(Lux.gold.opacity(0.7))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous).strokeBorder(Lux.hairline, lineWidth: 1))
        .shadow(color: Lux.gold.opacity(size > 40 ? 0.25 : 0), radius: 10)
    }
}

/// One-time setup for "up next" (Spotify Web API sign-in).
struct SpotifySetupView: View {
    @ObservedObject var spotify: SpotifyLink
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Show what's playing next").font(.system(size: 24, weight: .semibold, design: .serif)).foregroundStyle(Lux.goldGradient)
            Text("The song playing now appears without any setup. Spotify shares your queue only through its official web service, which needs a one-time sign-in with your own free Spotify developer app (about two minutes).")
                .font(.system(size: 12)).foregroundStyle(Lux.muted).fixedSize(horizontal: false, vertical: true)

            step(1, "Open the Spotify developer dashboard, sign in, and choose Create app.") {
                Button("Open dashboard") { NSWorkspace.shared.open(SpotifyLink.dashboardURL) }.buttonStyle(SmallTextButtonStyle())
            }
            step(2, "Give it any name. Under Redirect URIs add exactly the address on the right, tick “Web API”, and save.") {
                HStack(spacing: 6) {
                    Text(SpotifyLink.redirectURI).font(.system(size: 11, design: .monospaced)).foregroundStyle(Lux.goldLight).textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(SpotifyLink.redirectURI, forType: .string)
                    }.buttonStyle(SmallTextButtonStyle())
                }
            }
            step(3, "Copy the app's Client ID (not the secret) and paste it here.") {
                TextField("Client ID", text: $spotify.clientID).textFieldStyle(.roundedBorder).frame(width: 260)
            }
            step(4, "Press Connect and allow access in your browser.") { EmptyView() }

            Text("Spotify's Personal tier: the account that owns the developer app needs Spotify Premium, and up to 5 Spotify users can use it.")
                .font(.system(size: 10.5)).foregroundStyle(Lux.faint).fixedSize(horizontal: false, vertical: true)
            if let m = spotify.message {
                Text(m).font(.system(size: 11)).foregroundStyle(Color(red: 0.95, green: 0.6, blue: 0.5)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if spotify.connected {
                    Button("Disconnect") { spotify.disconnect() }.buttonStyle(OutlineButtonStyle())
                }
                Spacer()
                Button("Close") { close() }.buttonStyle(OutlineButtonStyle())
                Button(spotify.connected ? "Connected ✓" : (spotify.connecting ? "Waiting for browser…" : "Connect")) { spotify.connect() }
                    .buttonStyle(GoldButtonStyle())
                    .disabled(spotify.connected || spotify.connecting)
            }
        }
        .padding(26)
        .frame(width: 560)
        .background(LuxBackground())
        .preferredColorScheme(.dark)
        .tint(Lux.gold)
    }

    private func step<Accessory: View>(_ n: Int, _ text: String, @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.black.opacity(0.85))
                .frame(width: 22, height: 22).background(Circle().fill(Lux.goldGradient))
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(size: 12.5)).foregroundStyle(Lux.text).fixedSize(horizontal: false, vertical: true)
                accessory()
            }
        }
    }
}
