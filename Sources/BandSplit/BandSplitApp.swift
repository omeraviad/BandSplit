// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AppKit
import BandSplitDSP
import SceneKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = SplitEngine()
    let spotify = SpotifyLink()

    func applicationWillTerminate(_ notification: Notification) {
        engine.shutdown()  // destroys the tap and aggregate, restores sample rates, saves
    }

    // Keep running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["BANDSPLIT_STRESS"] != nil { runStress(); return }
        // Developer aid: BANDSPLIT_HUD_SNAPSHOT=/path/prefix renders the volume display and the
        // volume-keys notice to PNGs.
        if let prefix = ProcessInfo.processInfo.environment["BANDSPLIT_HUD_SNAPSHOT"] { renderVolumeSnapshots(prefix) }
        // Developer aid: BANDSPLIT_SNAPSHOT=/path/out.png renders the window to a PNG and quits.
        guard let path = ProcessInfo.processInfo.environment["BANDSPLIT_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if let view = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                // Metal-drawn 3D views don't appear in cacheDisplay: paint their snapshots in.
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                func paint(_ v: NSView) {
                    if let stage = v as? StageSCNView, let owner = stage.owner {
                        Log.write("Drag self-test: " + owner.selfTest())
                    }
                    if let scn = v as? SCNView {
                        var r = scn.convert(scn.bounds, to: view)
                        if view.isFlipped { r.origin.y = view.bounds.height - r.maxY }
                        scn.snapshot().draw(in: r)
                    }
                    v.subviews.forEach(paint)
                }
                paint(view)
                NSGraphicsContext.restoreGraphicsState()
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }
}

extension AppDelegate {
    @MainActor func renderVolumeSnapshots(_ prefix: String) {
        func write(_ view: some View, _ name: String) {
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: prefix + name))
            }
        }
        for (db, muted, name) in [(-12.0, false, "-hud.png"), (6.0, false, "-hud-max.png"), (-12.0, true, "-hud-muted.png")] {
            let m = VolumeHUDModel(); m.db = db; m.level = MediaKeys.level(db); m.muted = muted
            write(VolumeHUDView(model: m).padding(20).background(Color.gray), name)
        }
        write(VolumeKeysNotice(state: .needsPermission, onAllow: {}, onClose: {}).frame(width: 1132).padding(20).background(Color.black), "-notice.png")
    }

    /// Developer aid: drives UI-affecting changes at 60 Hz and logs window stalls per phase.
    func runStress() {
        let e = engine
        var phase = 0, tick = 0
        let names = ["EQ fader", "speaker volume trim", "move listener (direct)", "move speaker (3D drag path)", "spatial sliders", "deliberate 600 ms freeze (detector check)", "idle"]
        Log.write("STRESS start")
        let stage = { () -> Stage3DScene? in
            func find(_ v: NSView) -> StageSCNView? { if let s = v as? StageSCNView { return s }; for c in v.subviews { if let s = find(c) { return s } }; return nil }
            return NSApp.windows.compactMap { $0.contentView.flatMap(find) }.first?.owner
        }
        var phaseStart = Date()
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { t in
            tick += 1
            let x = sin(Double(tick) / 20)
            switch phase {
            case 0: e.mix.eq[3] = (x * 8).rounded()
            case 1: if let d = e.enabledDevices.first { e.updateConfig(d.uid) { $0.trimDB = x * 6 } }
            case 2: e.moveListener(to: Point3(x: x, y: 1.2, z: 0.3 * x))
            case 3: if let d = e.enabledDevices.first, let s = stage() { s.move(.speaker(d.uid), to: Point3(x: -1.5 + 0.5 * x, y: 1, z: 0.2 * x)) }
            case 4: e.mix.immersiveAmbience = 1 + 0.5 * x
            case 5: if tick == 60 { Thread.sleep(forTimeInterval: 0.6) }
            default: break
            }
            if Date().timeIntervalSince(phaseStart) > 4 {
                Log.write("STRESS phase done: \(names[phase]) (\(tick) ticks)")
                phase += 1; tick = 0; phaseStart = Date()
                if phase < names.count { Log.write("STRESS phase: \(names[phase])") }
                if phase == names.count { t.invalidate(); Log.write("STRESS end"); NSApp.terminate(nil) }
            }
        }
        Log.write("STRESS phase: \(names[0])")
    }
}

@main
struct BandSplitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("BandSplit", id: "main") {
            ContentView(engine: delegate.engine, spotify: delegate.spotify)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarMenu(engine: delegate.engine)
        } label: {
            MenuBarLabel(engine: delegate.engine)
        }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var engine: SplitEngine
    var body: some View {
        Image(systemName: engine.isBusy ? "hifispeaker.2.fill" : "hifispeaker.2")
    }
}

struct MenuBarMenu: View {
    @ObservedObject var engine: SplitEngine
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(engine.status)
        if engine.isBusy {
            Button("Stop") { engine.stop() }
        } else {
            Button("Calibrate & Play") { engine.calibrateAndPlay() }
            Button("Play") { engine.play() }
        }
        Toggle("8D Motion", isOn: $engine.mix.motion8D)
        if engine.volumeKeys == .needsPermission {
            Button("Use Volume Keys for All Speakers…") { engine.allowVolumeKeys() }
        }
        Divider()
        Button("Show BandSplit…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit BandSplit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
