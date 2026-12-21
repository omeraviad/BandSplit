// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AppKit
import ApplicationServices
import BandSplitDSP
import SwiftUI

/// While BandSplit plays, the keyboard's volume keys would only change the one speaker macOS
/// thinks is "the" output (the tap mutes the rest of the system's routing). This catches the
/// volume up / down / mute keys with an event tap and sends them to BandSplit's master
/// volume instead, so they turn every speaker up or down together. Every other key passes
/// straight through. Needs the Accessibility permission (macOS's rule for any app that
/// handles keys meant for another).
///
/// The tap runs on its own thread, so a busy window never delays a key press anywhere.
final class VolumeKeyTap {
    /// Called on the main thread for each volume-key press (down and repeats). `fine` = ⌥⇧ held.
    var onPress: ((MediaKeys.Press, _ fine: Bool) -> Void)?

    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private let lock = NSLock()

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return port != nil }

    static var hasPermission: Bool { AXIsProcessTrusted() }

    /// Opens macOS's "allow in Accessibility" prompt.
    static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Starts catching volume keys. Returns false if macOS refused the tap.
    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        let systemDefined = CGEventType(rawValue: 14)!   // NX_SYSDEFINED: media keys
        let mask = CGEventMask(1) << CGEventMask(systemDefined.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: VolumeKeyTap.callback, userInfo: me)
        else { return false }
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            self?.lock.lock(); self?.runLoop = CFRunLoopGetCurrent(); self?.lock.unlock()
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        t.name = "BandSplit volume keys"
        t.qualityOfService = .userInteractive
        lock.lock(); port = tap; thread = t; lock.unlock()
        t.start()
        _ = ready.wait(timeout: .now() + 1)
        return true
    }

    func stop() {
        lock.lock()
        let tap = port, rl = runLoop
        port = nil; runLoop = nil; thread = nil
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let rl { CFRunLoopStop(rl) }
    }

    private func reenable() {
        lock.lock(); let tap = port; lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private static let callback: CGEventTapCallBack = { _, type, event, info in
        guard let info else { return Unmanaged.passUnretained(event) }
        let me = Unmanaged<VolumeKeyTap>.fromOpaque(info).takeUnretainedValue()
        // macOS switches a tap off if it ever runs slow; switch it straight back on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            me.reenable()
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.type == .systemDefined,
              let press = MediaKeys.decode(subtype: ns.subtype.rawValue, data1: ns.data1)
        else { return Unmanaged.passUnretained(event) }       // not a volume key: leave it alone
        let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
        if press.isDown {
            DispatchQueue.main.async { me.onPress?(press, fine) }
        }
        return nil                                            // swallow the press and its release
    }
}

// MARK: - On-screen volume

final class VolumeHUDModel: ObservableObject {
    @Published var level = 0.5
    @Published var db = 0.0
    @Published var muted = false
}

/// A small black-and-gold volume display at the top right of the screen, like macOS's own.
/// It never takes focus or clicks from the app you're in.
final class VolumeHUD {
    private let model = VolumeHUDModel()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let size = NSSize(width: 300, height: 66)

    func show(db: Double, muted: Bool) {
        model.db = db
        model.level = MediaKeys.level(db)
        model.muted = muted
        let p = panel ?? makePanel()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 14, y: vf.maxY - size.height - 10))
        }
        if !p.isVisible || p.alphaValue < 1 {
            p.alphaValue = 1
            p.orderFrontRegardless()
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                self?.panel?.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.panel?.alphaValue == 0 { self?.panel?.orderOut(nil) }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: VolumeHUDView(model: model))
        host.frame = NSRect(origin: .zero, size: size)
        p.contentView = host
        panel = p
        return p
    }
}

struct VolumeHUDView: View {
    @ObservedObject var model: VolumeHUDModel
    private let notches = 16

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Lux.goldGradient)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("ALL SPEAKERS").font(.system(size: 9.5, weight: .semibold)).tracking(2).foregroundStyle(Lux.gold)
                    Spacer()
                    Text(model.muted ? "Muted" : String(format: "%+.0f dB", model.db))
                        .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Lux.muted)
                }
                HStack(spacing: 3) {
                    ForEach(0..<notches, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(lit(i) ? AnyShapeStyle(Lux.goldGradient) : AnyShapeStyle(Color.white.opacity(0.12)))
                            .frame(height: 6)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(width: 300, height: 66)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.07).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Lux.gold.opacity(0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var icon: String {
        if model.muted { return "speaker.slash.fill" }
        return model.level < 0.34 ? "speaker.wave.1.fill" : model.level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private func lit(_ i: Int) -> Bool {
        !model.muted && Double(i) < (model.level * Double(notches)).rounded()
    }
}
