// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import BandSplitDSP
import SwiftUI

final class Flag: ObservableObject { @Published var on = false }

/// Lets buttons outside the 3D view talk to it.
final class StageController: ObservableObject {
    weak var scene: Stage3DScene?
}

struct ContentView: View {
    @ObservedObject var engine: SplitEngine
    @ObservedObject var spotify: SpotifyLink
    @StateObject private var stage = StageController()
    @StateObject private var spotifySheet = Flag()

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: GridSize.gap) {
                header
                notices
                // Top row: Room on the left, exactly as tall as the right-hand stack.
                HStack(alignment: .top, spacing: GridSize.gap) {
                    roomCard.frame(width: GridSize.left)
                    VStack(spacing: GridSize.gap) {
                        AutoPanel(engine: engine).frame(height: GridSize.auto)
                        speakerList
                        HStack(spacing: GridSize.gap) {
                            spatialCard
                            soundCard
                        }
                        .frame(height: GridSize.controls)
                    }
                }
                .frame(height: GridSize.topRow)
                // Bottom row: Now Playing and Master EQ, same height.
                HStack(alignment: .top, spacing: GridSize.gap) {
                    NowPlayingCard(spotify: spotify) { spotifySheet.on = true }.frame(width: GridSize.left)
                    eqCard
                }
                .frame(height: GridSize.bottomRow)
            }
            .padding(.horizontal, GridSize.margin)
            .padding(.top, 4)        // the hidden title bar already leaves room for the window buttons
            .padding(.bottom, GridSize.margin)
        }
        .fixedSize(horizontal: false, vertical: true)   // the window is exactly as tall as the layout
        .frame(width: GridSize.window)
        .background(LuxBackground())
        .preferredColorScheme(.dark)
        .tint(Lux.gold)
        .sheet(isPresented: $spotifySheet.on) { SpotifySetupView(spotify: spotify) { spotifySheet.on = false } }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            LogoMark(active: engine.isBusy)
            VStack(alignment: .leading, spacing: 3) {
                Text("BandSplit")
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .foregroundStyle(Lux.goldGradient)
                Text("MULTI-SPEAKER SOUND STUDIO")
                    .font(.system(size: 9.5, weight: .medium)).tracking(3.4)
                    .foregroundStyle(Lux.muted)
            }
            Spacer()
            if engine.mode == .calibrating || engine.mode == .starting {
                Button("Stop") { engine.stop() }.buttonStyle(OutlineButtonStyle())
            } else {
                Button(engine.isRunning ? "Stop" : "Play") {
                    engine.isRunning ? engine.stop() : engine.play()
                }
                .buttonStyle(OutlineButtonStyle())
                .keyboardShortcut(.space, modifiers: [])
                Button {
                    engine.calibrateAndPlay()
                } label: {
                    Label("Calibrate & Play", systemImage: "waveform.badge.mic")
                }
                .buttonStyle(GoldButtonStyle())
                .help("Plays a short sweep on each speaker, measures it with the microphone, sets every delay and volume, then starts the music.")
            }
        }
        .frame(height: 50)
        .overlay(StatusPill(text: engine.status, active: engine.isBusy))
    }

    private var eqCard: some View {
        LuxCard(title: "Master EQ", trailing: AnyView(
            Text(engine.autoMode ? "Set by Auto mode" : "Drag a fader · double-click to reset")
                .font(.system(size: 10.5)).foregroundStyle(engine.autoMode ? Lux.gold : Lux.faint))) {
            EQPanel(gains: $engine.mix.eq, faderHeight: 84,
                    backdrop: AnyView(SpectrumView(meters: engine.meters, showLabels: false).opacity(0.3)))
        }
    }

    @ViewBuilder private var notices: some View {
        if let error = engine.errorMessage {
            Notice(text: error, color: Color(red: 0.95, green: 0.45, blue: 0.4)) { engine.errorMessage = nil }
        }
        if engine.noSignalHint {
            Notice(text: "No sound is coming in. Play some music. If it stays silent, allow BandSplit in System Settings › Privacy & Security › Screen & System Audio Recording (“System Audio Recording Only”), then press Stop and Play.",
                   color: Lux.gold, onClose: nil)
        }
        if engine.showVolumeKeysHint {
            VolumeKeysNotice(state: engine.volumeKeys, onAllow: engine.allowVolumeKeys, onClose: engine.closeVolumeKeysHint)
        }
    }

    // MARK: Room

    private var roomCard: some View {
        LuxCard(title: "Room", trailing: AnyView(HStack(spacing: 8) {
            Button("Reset view") { stage.scene?.resetView() }.buttonStyle(SmallTextButtonStyle())
            Button("Spread evenly") { engine.spreadEvenly() }.buttonStyle(SmallTextButtonStyle())
                .help("Place the speakers on a circle around you.")
        })) {
            ZStack(alignment: .bottomLeading) {
                Stage3DContainer(engine: engine, controller: stage)
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Lux.hairline, lineWidth: 1))
                Text("Drag you or a speaker · ⌥-drag to raise or lower · drag empty space to turn · scroll to zoom")
                    .font(.system(size: 9.5)).foregroundStyle(Lux.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                MicroLabel("You")
                Picker("", selection: Binding(get: { engine.layout.listener.y > 1.45 ? 1 : 0 },
                                              set: { engine.layout.listener.y = $0 == 1 ? 1.65 : 1.2 })) {
                    Text("Seated").tag(0)
                    Text("Standing").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 150).controlSize(.small)
                Spacer()
                Text(String(format: "x %.2f m · depth %.2f m · head %.2f m",
                            engine.layout.listener.x, engine.layout.listener.z, engine.layout.listener.y))
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Lux.muted)
            }
        }
    }

    // MARK: Speakers

    private var speakerList: some View {
        let enabled = engine.enabledDevices.count
        return LuxCard(title: "Speakers", trailing: AnyView(
            HStack(spacing: 10) {
                Text("\(enabled) of \(engine.devices.count) in use").font(.system(size: 11)).foregroundStyle(Lux.muted)
                Button("Refresh") { engine.refreshDevices() }.buttonStyle(SmallTextButtonStyle())
            })) {
            ScrollView {
                VStack(spacing: 8) {
                    if engine.devices.isEmpty {
                        Text("No speakers found. Connect a Bluetooth speaker and press Refresh.")
                            .font(.callout).foregroundStyle(Lux.muted).padding()
                    }
                    ForEach(engine.devices) { device in
                        SpeakerRow(engine: engine, device: device)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: 8D and sound

    private var spatialMode: Binding<Int> {
        Binding(get: { engine.mix.immersive ? 2 : (engine.mix.motion8D ? 1 : 0) },
                set: { v in var m = engine.mix; m.motion8D = v == 1; m.immersive = v == 2; engine.mix = m })
    }

    private var spatialCard: some View {
        LuxCard(title: "Spatial") {
            Picker("", selection: spatialMode) {
                Text("Off").tag(0)
                Text("8D Motion").tag(1)
                Text("Immersive").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            .help("8D Motion: the music circles you through your speakers. Immersive: voices stay in front, the song's ambience surrounds you.")
            switch spatialMode.wrappedValue {
            case 1:
                LabeledSlider(label: "One turn", value: $engine.mix.rotationSeconds, range: 3...40,
                              text: String(format: "%.0f s", engine.mix.rotationSeconds))
                LabeledSlider(label: "Depth", value: $engine.mix.motionDepth, range: 0...1,
                              text: String(format: "%.0f%%", engine.mix.motionDepth * 100))
            case 2:
                LabeledSlider(label: "Front stage", value: $engine.mix.immersiveWidth, range: 15...90,
                              text: String(format: "±%.0f°", engine.mix.immersiveWidth))
                LabeledSlider(label: "Ambience", value: $engine.mix.immersiveAmbience, range: 0...2,
                              text: String(format: "%.0f%%", engine.mix.immersiveAmbience * 100))
            default:
                caption("Plain stereo on every speaker. 8D Motion moves the music around you; Immersive surrounds you with each song's ambience.")
            }
        }
        .disabled(engine.mix.syncTest)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Lux.muted).fixedSize(horizontal: false, vertical: true)
    }

    private var soundCard: some View {
        LuxCard(title: "Sound") {
            LabeledSlider(label: "Master", value: $engine.mix.masterGainDB, range: -40...6,
                          text: engine.muted ? "Muted" : String(format: "%+.0f dB", engine.mix.masterGainDB))
            LabeledSlider(label: "Crossover", value: crossoverBinding, range: log2(40.0)...log2(1000.0),
                          text: "\(Int(engine.mix.crossoverHz)) Hz")
            HStack(spacing: 16) {
                Toggle("Mono bass", isOn: $engine.mix.monoBass).toggleStyle(.switch).controlSize(.small)
                Toggle("Sync click", isOn: $engine.mix.syncTest).toggleStyle(.switch).controlSize(.small)
                    .help("A click once a second on every speaker. In sync, you hear one click; out of sync, a flam.")
            }
            .font(.system(size: 12)).foregroundStyle(Lux.text)
        }
    }

    private var crossoverBinding: Binding<Double> {
        Binding(get: { log2(engine.mix.crossoverHz) },
                set: { engine.mix.crossoverHz = (pow(2, $0) / 5).rounded() * 5 })
    }
}

struct Stage3DContainer: View {
    @ObservedObject var engine: SplitEngine
    let controller: StageController

    var body: some View {
        Stage3DViewWithController(engine: engine, meters: engine.meters, controller: controller)
    }
}

/// Wraps Stage3DView so the controller gets the scene.
struct Stage3DViewWithController: NSViewRepresentable {
    @ObservedObject var engine: SplitEngine
    @ObservedObject var meters: MeterStore
    let controller: StageController

    func makeCoordinator() -> Stage3DScene { Stage3DScene() }

    func makeNSView(context: Context) -> StageSCNView {
        context.coordinator.engine = engine
        controller.scene = context.coordinator
        return context.coordinator.view
    }

    func updateNSView(_ view: StageSCNView, context: Context) {
        context.coordinator.engine = engine
        context.coordinator.sync(engine: engine, meters: meters)
    }
}

// MARK: - Speaker row

struct SpeakerRow: View {
    @ObservedObject var engine: SplitEngine
    let device: OutputDevice
    @StateObject private var eqPopover = Flag()   // @State needs Xcode's macro plugin; this doesn't

    private var c: SpeakerConfig { engine.config(device.uid) }
    private func binding<T>(_ key: WritableKeyPath<SpeakerConfig, T>) -> Binding<T> {
        Binding(get: { engine.config(device.uid)[keyPath: key] },
                set: { v in engine.updateConfig(device.uid) { $0[keyPath: key] = v } })
    }

    var body: some View {
        let eff = engine.effective(device.uid)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("", isOn: binding(\.enabled)).toggleStyle(.switch).labelsHidden().controlSize(.small)
                ZStack {
                    Circle().fill(Color.black.opacity(0.5))
                    Circle().strokeBorder(Lux.gold.opacity(c.enabled ? 0.6 : 0.2), lineWidth: 1)
                    Image(systemName: device.symbol).font(.system(size: 13)).foregroundStyle(c.enabled ? Lux.goldLight : Lux.faint)
                }
                .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Lux.text).lineLimit(1)
                    subtitle
                }
                Spacer(minLength: 8)
                if c.enabled {
                    Button { eqPopover.on.toggle() } label: {
                        Text("EQ").font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(PresetButtonStyle(selected: !c.eq.isFlat))
                    .help("This speaker's own equalizer")
                    .popover(isPresented: $eqPopover.on, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(device.name.uppercased()) · EQ").font(.system(size: 10.5, weight: .semibold)).tracking(2.4).foregroundStyle(Lux.gold)
                            EQPanel(gains: binding(\.eq))
                        }
                        .padding(16).frame(width: 470)
                        .background(Lux.card)
                        .preferredColorScheme(.dark)
                    }
                }
                Picker("", selection: binding(\.role)) {
                    Text("Full").tag(SpeakerRole.full)
                    Text("Bass").tag(SpeakerRole.bass)
                    Text("Treble").tag(SpeakerRole.treble)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 168).controlSize(.small)
            }
            if c.enabled {
                HStack(spacing: 14) {
                    HStack(spacing: 8) {
                        MicroLabel("Vol")
                        Slider(value: binding(\.trimDB), in: -24...12).controlSize(.small)
                            .help("Your adjustment on top of the automatic level")
                        Text(String(format: "%+.1f dB", eff.gainDB)).font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Lux.text).frame(width: 54, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        MicroLabel("Delay")
                        Text(String(format: "%.1f ms", eff.delayMs)).font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Lux.text).frame(width: 60, alignment: .trailing)
                        Stepper("", value: binding(\.trimMs), in: -900...900, step: 1).labelsHidden().controlSize(.small)
                            .help("Nudge this speaker's delay by 1 ms")
                    }
                    Toggle("Invert", isOn: binding(\.invert)).toggleStyle(.checkbox).controlSize(.small)
                        .font(.system(size: 11)).foregroundStyle(Lux.muted)
                        .help("Flip polarity. Try it on a bass speaker if the bass sounds thin where the speakers overlap.")
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            if c.enabled { RowMeter(meters: engine.meters, uid: device.uid).padding(.horizontal, 12).padding(.bottom, 1) }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
        .overlay(MeasuringOutline(meters: engine.meters, uid: device.uid))
        .opacity(c.enabled ? 1 : 0.55)
    }

    @ViewBuilder private var subtitle: some View {
        let dist = engine.solved[device.uid].map { String(format: " · %.2f m away", $0.distance) } ?? ""
        if let cal = engine.calibration[device.uid] {
            if cal.heard {
                Text(String(format: "✓ Calibrated%@%@", dist, cal.spreadMs > 3 ? String(format: " · unsteady ±%.0f ms", cal.spreadMs / 2) : ""))
                    .font(.system(size: 10.5)).foregroundStyle(Lux.gold)
            } else {
                Text("✕ Not heard in last calibration" + dist).font(.system(size: 10.5)).foregroundStyle(Color(red: 0.95, green: 0.5, blue: 0.45))
            }
        } else {
            Text("\(device.kind) · not calibrated yet" + dist).font(.system(size: 10.5)).foregroundStyle(Lux.muted)
        }
    }
}

struct RowMeter: View {
    @ObservedObject var meters: MeterStore
    let uid: String
    var body: some View { GlowMeter(level: meters.speakers[uid] ?? 0, height: 2) }
}

struct InputMeter: View {
    @ObservedObject var meters: MeterStore
    var body: some View { GlowMeter(level: meters.input) }
}

struct MeasuringOutline: View {
    @ObservedObject var meters: MeterStore
    let uid: String
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(meters.measuringUID == uid ? Lux.gold.opacity(0.85) : Color.white.opacity(0.05), lineWidth: 1)
    }
}

// MARK: - Spectrum

struct SpectrumView: View {
    @ObservedObject var meters: MeterStore
    var showLabels = true

    var body: some View {
        VStack(spacing: 6) {
            Canvas { ctx, size in
                let n = meters.spectrum.count
                let gap: CGFloat = 5
                let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                var bars = Path()
                for (i, level) in meters.spectrum.enumerated() {
                    let db = 20 * log10(max(Double(level), 1e-6))
                    let h = size.height * CGFloat(min(max((db + 54) / 54, showLabels ? 0.03 : 0), 1))
                    let rect = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
                    bars.addRoundedRect(in: rect, cornerSize: CGSize(width: w / 2, height: min(w / 2, h / 2)))
                }
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [Lux.goldDeep, Lux.gold, Lux.goldLight]),
                    startPoint: CGPoint(x: 0, y: size.height), endPoint: CGPoint(x: 0, y: 0))
                var glow = ctx
                glow.addFilter(.blur(radius: 6))
                glow.opacity = 0.6
                glow.fill(bars, with: shading)
                ctx.fill(bars, with: shading)
            }
            if showLabels { HStack {
                ForEach(["40", "160", "640", "2.5k", "16k"], id: \.self) { t in
                    Text(t).font(.system(size: 8.5).monospacedDigit()).foregroundStyle(Lux.faint)
                    if t != "16k" { Spacer() }
                } }
            }
        }
    }
}

// MARK: - Small pieces

struct LabeledSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                MicroLabel(label)
                Spacer()
                Text(text).font(.system(size: 11).monospacedDigit()).foregroundStyle(Lux.text)
            }
            Slider(value: $value, in: range).controlSize(.small)
        }
    }
}

struct LogoMark: View {
    let active: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.14), Color(white: 0.03)], startPoint: .top, endPoint: .bottom))
            Circle().strokeBorder(Lux.gold.opacity(0.28), lineWidth: 0.8).padding(5)
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Lux.goldGradient, lineWidth: 1)
            Text("BS")
                .font(.custom("Didot-Bold", size: 22))
                .kerning(-1.2)
                .foregroundStyle(Lux.goldGradient)
                .shadow(color: Lux.gold.opacity(0.6), radius: 4)
        }
        .frame(width: 50, height: 50)
        .shadow(color: Lux.gold.opacity(active ? 0.6 : 0.2), radius: active ? 14 : 6)
    }
}

struct StatusPill: View {
    let text: String
    let active: Bool
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(active ? Lux.goldLight : Lux.faint).frame(width: 7, height: 7)
                .shadow(color: active ? Lux.gold : .clear, radius: 5)
            Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(active ? Lux.text : Lux.muted).lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .overlay(Capsule().strokeBorder(Lux.hairline, lineWidth: 1))
        .frame(maxWidth: 330)
    }
}

struct Notice: View {
    let text: String
    let color: Color
    var onClose: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3)
            Text(text).font(.system(size: 12)).foregroundStyle(Lux.text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Lux.muted)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.25), lineWidth: 1))
    }
}

/// Asks for the Accessibility permission that lets the keyboard's volume keys drive all speakers.
struct VolumeKeysNotice: View {
    let state: VolumeKeysState
    let onAllow: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(Lux.gold).frame(width: 3)
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(Lux.goldGradient)
            Text(state == .needsRelaunch
                 ? "Volume keys are allowed. Quit BandSplit (menu-bar icon › Quit) and open it again to finish."
                 : "Use your keyboard's volume keys for all speakers: allow BandSplit in System Settings › Privacy & Security › Accessibility. Already on after an update? Remove it with − and allow it again.")
                .font(.system(size: 12)).foregroundStyle(Lux.text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if state == .needsPermission {
                Button("Allow…", action: onAllow).buttonStyle(OutlineButtonStyle())
            }
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(Lux.muted)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Lux.gold.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Lux.gold.opacity(0.25), lineWidth: 1))
    }
}

/// Auto mode: the brain's on/off switch and what it heard and chose.
struct AutoPanel: View {
    @ObservedObject var engine: SplitEngine

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().fill(Color.black.opacity(0.5))
                Circle().strokeBorder(Lux.goldGradient, lineWidth: 1)
                Image(systemName: "brain.head.profile").font(.system(size: 16)).foregroundStyle(engine.autoMode ? Lux.goldLight : Lux.faint)
            }
            .frame(width: 38, height: 38)
            .shadow(color: Lux.gold.opacity(engine.autoMode ? 0.6 : 0), radius: 8)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("AUTO MODE").font(.system(size: 10.5, weight: .semibold)).tracking(2.6).foregroundStyle(Lux.gold)
                    Text("on-device, no internet").font(.system(size: 9.5)).foregroundStyle(Lux.faint)
                }
                if engine.autoMode {
                    Text(engine.isRunning ? engine.autoHeard : "Press Play — the brain listens while music plays.")
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Lux.text).lineLimit(1)
                    if !engine.autoChose.isEmpty {
                        Text(engine.autoChose).font(.system(size: 10.5)).foregroundStyle(Lux.muted).lineLimit(1)
                    }
                } else {
                    Text(engine.autoNote ?? "Let BandSplit choose the EQ, bass and spatial mode for every song.")
                        .font(.system(size: 11.5)).foregroundStyle(Lux.muted).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $engine.autoMode).toggleStyle(.switch).labelsHidden()
        }
        .padding(.horizontal, GridSize.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: GridSize.radius, style: .continuous)
            .fill(LinearGradient(colors: [Lux.cardHighlight, Lux.card], startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(engine.autoMode ? Lux.gold.opacity(0.55) : Lux.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }
}
