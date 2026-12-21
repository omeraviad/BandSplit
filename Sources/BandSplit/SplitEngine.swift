// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AVFoundation
import BandSplitDSP
import CoreAudio
import Foundation
import os

struct CalibrationResult: Codable, Equatable {
    var heard: Bool
    var latencyMs: Double
    var levelDB: Double
    var spreadMs: Double
}

/// What the user sets per speaker. Delay, volume and 8D direction are then
/// worked out from the room (positions + calibration), plus these trims.
struct SpeakerConfig: Codable, Equatable {
    var enabled = true
    var role: SpeakerRole = .full
    var invert = false
    var eq = EQGains()
    var trimDB = 0.0
    var trimMs = 0.0

    init() {}
    enum CodingKeys: String, CodingKey { case enabled, role, invert, eq, trimDB, trimMs }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        role = try c.decodeIfPresent(SpeakerRole.self, forKey: .role) ?? .full
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        eq = try c.decodeIfPresent(EQGains.self, forKey: .eq) ?? EQGains()
        trimDB = try c.decodeIfPresent(Double.self, forKey: .trimDB) ?? 0
        trimMs = try c.decodeIfPresent(Double.self, forKey: .trimMs) ?? 0
    }
}

/// The 3D room: where you are, where each speaker is, and where the
/// microphone was during the last calibration (metres; front = -z).
struct RoomLayout: Codable, Equatable {
    var listener = Point3(x: 0, y: 1.2, z: 0)
    var mic: Point3?
    var positions: [String: Point3] = [:]

    static let defaultRadius = 1.5
    static let defaultSpeakerHeight = 1.0
}

enum EngineMode: Equatable {
    case idle, starting, calibrating, playing
}

/// Fast-changing display values, kept apart from the settings so the 30 Hz
/// meter updates redraw only the meters, not the whole window.
final class MeterStore: ObservableObject {
    @Published var input: Float = 0
    @Published var speakers: [String: Float] = [:]
    @Published var motion: [String: Float] = [:]
    @Published var phase = 0.0
    @Published var spectrum = [Float](repeating: 0, count: SpectrumMeter.bandCount)
    @Published var calibrationProgress = 0.0
    @Published var measuringUID: String?

    func reset() {
        input = 0; speakers = [:]; motion = [:]
        spectrum = [Float](repeating: 0, count: SpectrumMeter.bandCount)
        calibrationProgress = 0; measuringUID = nil
    }
}

/// Plays all system audio on any number of speakers at once. Settings live
/// here on the main thread; all Core Audio work runs on a background queue.
final class SplitEngine: ObservableObject {
    static let aggregateUIDPrefix = "com.bandsplit.aggregate."

    @Published private(set) var devices: [OutputDevice] = []
    @Published var configs: [String: SpeakerConfig] { didSet { settingsChanged() } }
    @Published var layout: RoomLayout { didSet { settingsChanged() } }
    @Published var mix: MixParams { didSet {
        if autoMode && !applyingAuto { pauseAutoIfUserChanged(oldValue) }
        if muted && mix.masterGainDB != oldValue.masterGainDB { muted = false }   // moving the volume unmutes, like macOS
        settingsChanged()
    } }
    @Published private(set) var solved: [String: RoomSolver.Result] = [:]
    @Published private(set) var mode: EngineMode = .idle { didSet { if mode != oldValue { updateVolumeKeys() } } }
    @Published private(set) var status = "Ready"
    @Published var errorMessage: String?
    @Published private(set) var noSignalHint = false
    @Published private(set) var calibration: [String: CalibrationResult] = [:]
    /// Auto mode: the brain picks EQ, bass and spatial settings for each song.
    @Published var autoMode = false { didSet { autoModeChanged() } }
    /// Muted with the keyboard's mute key (not saved: BandSplit never starts silent).
    @Published private(set) var muted = false { didSet { if muted != oldValue { processor?.setParams(mix: liveMix, speakers: activeUIDs.map { effective($0) }) } } }
    @Published private(set) var volumeKeys: VolumeKeysState = .off
    @Published private(set) var autoHeard = "Listening…"
    @Published private(set) var autoChose = ""
    @Published private(set) var autoNote: String?

    let meters = MeterStore()
    private let brain = AutoBrain()
    private var applyingAuto = false
    private var eqTarget: EQGains?
    private var eqGlide: Timer?

    var isRunning: Bool { mode == .playing }
    var isBusy: Bool { mode != .idle }

    private let audioQueue = DispatchQueue(label: "bandsplit.audio", qos: .userInitiated)
    private let io = AudioIO()             // touched only on audioQueue
    private var generation = 0             // invalidates stale background results
    private var processor: MultiProcessor?
    private var runner: CalibrationRunner?
    private var activeUIDs: [String] = []
    private var timer: Timer?
    private var silentSince: Date?
    private var lastRenderCount = 0
    private var stalledTicks = 0
    private var lastLog = Date.distantPast
    private var saveWork: DispatchWorkItem?
    private var loading = true
    private var migratedV2: [String: SpeakerParams] = [:]
    private var watchdog: DispatchSourceTimer?
    private let heartbeat = AtomicDouble()
    private let defaults = UserDefaults.standard
    private let keyTap = VolumeKeyTap()
    private let volumeHUD = VolumeHUD()
    private var permissionPoll: Timer?
    private var volumeKeysHintClosed = UserDefaults.standard.bool(forKey: "volumeKeysHintClosed")

    init() {
        let firstRun = defaults.data(forKey: "configs") == nil && defaults.data(forKey: "speakers") == nil
        configs = (defaults.data(forKey: "configs").flatMap { try? JSONDecoder().decode([String: SpeakerConfig].self, from: $0) }) ?? [:]
        layout = (defaults.data(forKey: "layout").flatMap { try? JSONDecoder().decode(RoomLayout.self, from: $0) }) ?? RoomLayout()
        mix = (defaults.data(forKey: "mix").flatMap { try? JSONDecoder().decode(MixParams.self, from: $0) }) ?? MixParams()
        calibration = (defaults.data(forKey: "calibration").flatMap { try? JSONDecoder().decode([String: CalibrationResult].self, from: $0) }) ?? [:]
        mix.syncTest = false
        autoMode = defaults.bool(forKey: "autoMode")
        migrateFromV2()
        brain.onDecision = { [weak self] d in self?.applyAuto(d) }
        keyTap.onPress = { [weak self] press, fine in self?.volumeKey(press, fine: fine) }
        refreshDevices()
        if firstRun { spreadEvenly() }
        loading = false
        settingsChanged()
        keepMigratedLevels()
        listenForDeviceChanges()
        startWatchdog()
        Log.write("BandSplit launched. Speakers: " + devices.map(\.label).joined(separator: " | "))
    }

    /// Version 0.2 stored per-speaker params with angles; turn them into configs and positions.
    private func migrateFromV2() {
        guard configs.isEmpty, let data = defaults.data(forKey: "speakers"),
              let old = try? JSONDecoder().decode([String: SpeakerParams].self, from: data) else { return }
        var c: [String: SpeakerConfig] = [:]
        var l = layout
        for (uid, p) in old {
            var s = SpeakerConfig()
            s.enabled = p.enabled; s.role = p.role; s.invert = p.invert
            c[uid] = s
            l.positions[uid] = Self.position(angle: p.angleDeg, around: l.listener)
        }
        if !calibration.isEmpty { l.mic = l.listener }
        configs = c
        layout = l
        migratedV2 = old
    }

    /// After migrating, keep the volume and delay the user had dialled in
    /// (v0.2 stored final values) as trims on top of the room result.
    private func keepMigratedLevels() {
        guard !migratedV2.isEmpty else { return }
        var c = configs
        for (uid, old) in migratedV2 {
            guard let s = solved[uid] else { continue }
            c[uid]?.trimDB = ((old.gainDB - s.gainDB) * 10).rounded() / 10
            c[uid]?.trimMs = ((old.delayMs - s.delayMs) * 10).rounded() / 10
        }
        migratedV2 = [:]
        configs = c
        Log.write("Migrated v0.2 settings; kept your volumes and delays as trims.")
    }

    /// Logs any moment the window really stops responding for more than ~0.3 s.
    /// A heartbeat timer runs on the main thread in common modes (so it keeps
    /// ticking while a slider is held, unlike the main dispatch queue); a
    /// background check notices when the heartbeat stops.
    private func startWatchdog() {
        let beat = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.heartbeat.set(Date().timeIntervalSince1970) }
        RunLoop.main.add(beat, forMode: .common)
        heartbeat.set(Date().timeIntervalSince1970)
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        var stallStart: Double?
        t.schedule(deadline: .now() + 1, repeating: 0.1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let last = self.heartbeat.get(), now = Date().timeIntervalSince1970
            if now - last > 0.3 {
                if stallStart == nil { stallStart = last }
            } else if let s = stallStart {
                Log.write(String(format: "UI stall: window unresponsive for %.0f ms", (last - s) * 1000))
                stallStart = nil
            }
        }
        t.resume()
        watchdog = t
    }

    static func position(angle: Double, around listener: Point3, radius: Double = RoomLayout.defaultRadius) -> Point3 {
        let a = angle * Double.pi / 180
        return Point3(x: listener.x + radius * sin(a), y: RoomLayout.defaultSpeakerHeight, z: listener.z - radius * cos(a))
    }

    // MARK: - Speakers and room

    func refreshDevices() {
        devices = OutputDevice.all()
        var c = configs, l = layout
        var changed = false
        for (i, d) in devices.enumerated() {
            if c[d.uid] == nil {
                var s = SpeakerConfig()
                s.enabled = d.isBluetooth || d.isBuiltIn
                c[d.uid] = s
                changed = true
            }
            if l.positions[d.uid] == nil {
                l.positions[d.uid] = Self.position(angle: Double(i) * 360 / Double(max(devices.count, 1)), around: l.listener)
                changed = true
            }
        }
        if changed { configs = c; layout = l }
    }

    func config(_ uid: String) -> SpeakerConfig { configs[uid] ?? SpeakerConfig() }

    func updateConfig(_ uid: String, _ change: (inout SpeakerConfig) -> Void) {
        var c = config(uid)
        let wasEnabled = c.enabled
        change(&c)
        configs[uid] = c
        // The set of speakers in use is fixed while playing: restart to apply.
        if wasEnabled != c.enabled, isRunning { stop(); start() }
    }

    var enabledDevices: [OutputDevice] { devices.filter { config($0.uid).enabled } }

    func position(_ uid: String) -> Point3 { layout.positions[uid] ?? Self.position(angle: 0, around: layout.listener) }

    func moveSpeaker(_ uid: String, to p: Point3) { layout.positions[uid] = clampToRoom(p) }
    func moveListener(to p: Point3) { layout.listener = clampToRoom(p) }

    private func clampToRoom(_ p: Point3) -> Point3 {
        Point3(x: min(max(p.x, -4), 4), y: min(max(p.y, 0.1), 3), z: min(max(p.z, -4), 4))
    }

    /// Place the speakers evenly on a circle around you (2 = left and right).
    func spreadEvenly() {
        let list = enabledDevices
        let n = max(list.count, 1)
        let offset = n == 2 ? 270.0 : (n % 2 == 0 ? 180.0 / Double(n) : 0)
        var l = layout
        for (i, d) in list.enumerated() {
            l.positions[d.uid] = Self.position(angle: offset + Double(i) * 360 / Double(n), around: l.listener)
        }
        layout = l
    }

    /// The values the audio engine uses for a speaker: room result + trims.
    func effective(_ uid: String) -> SpeakerParams {
        let c = config(uid)
        var p = SpeakerParams()
        p.enabled = c.enabled
        p.role = c.role
        p.invert = c.invert
        p.eq = c.eq
        let s = solved[uid]
        p.delayMs = min(max((s?.delayMs ?? 0) + c.trimMs, 0), 900)
        p.gainDB = (s?.gainDB ?? 0) + c.trimDB
        p.angleDeg = s?.angleDeg ?? 0
        return p
    }

    private func settingsChanged() {
        guard !loading else { return }
        let list = enabledDevices
        let input = list.map { d -> RoomSolver.Speaker in
            let cal = calibration[d.uid].flatMap { $0.heard ? $0 : nil }
            return RoomSolver.Speaker(position: position(d.uid), role: config(d.uid).role,
                                      measuredLatencyMs: cal?.latencyMs, measuredLevelDB: cal?.levelDB)
        }
        let results = RoomSolver.solve(input, listener: layout.listener, mic: layout.mic ?? layout.listener)
        var s: [String: RoomSolver.Result] = [:]
        for (i, d) in list.enumerated() { s[d.uid] = results[i] }
        if s != solved { solved = s }
        processor?.setParams(mix: liveMix, speakers: activeUIDs.map { effective($0) })
        scheduleSave()
    }

    private func listenForDeviceChanges() {
        var addr = CA.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(CA.system, &addr, DispatchQueue.main) { [weak self] _, _ in
            guard let self else { return }
            self.refreshDevices()
            let present = Set(self.devices.map(\.uid))
            if self.isBusy, self.activeUIDs.contains(where: { !present.contains($0) }) {
                self.stop()
                self.errorMessage = "A speaker was disconnected, so BandSplit stopped. Press Play to continue with the others."
                Log.write(self.errorMessage!)
            }
        }
    }

    // MARK: - Play / stop

    func play() {
        errorMessage = nil
        start()
    }

    func start() {
        guard mode == .idle else { return }
        refreshDevices()
        let list = enabledDevices
        guard !list.isEmpty else { errorMessage = "Switch on at least one speaker first."; return }
        let micRates = InputDevice.calibrationMic()?.sampleRates
        let mixNow = mix
        var params: [String: SpeakerParams] = [:]
        for d in list { params[d.uid] = effective(d.uid) }
        generation += 1
        let gen = generation
        mode = .starting
        status = "Starting…"
        audioQueue.async { [self] in
            do {
                let (proc, info) = try io.startPlaying(list, micRates: micRates, mix: mixNow, params: params)
                DispatchQueue.main.async { [self] in
                    guard gen == generation else { audioQueue.async { self.io.teardown() }; return }
                    processor = proc
                    activeUIDs = info.uids
                    proc.setParams(mix: liveMix, speakers: activeUIDs.map { effective($0) })  // catch changes made while starting
                    mode = .playing
                    noSignalHint = false
                    status = "Playing on \(info.uids.count) speaker\(info.uids.count == 1 ? "" : "s") · \(String(format: "%.1f", info.sampleRate / 1000)) kHz"
                    Log.write(info.description)
                    startTimer()
                    if autoMode { brain.start(processor: proc) }
                }
            } catch {
                io.teardown()
                DispatchQueue.main.async { [self] in
                    guard gen == generation else { return }
                    mode = .idle
                    status = "Ready"
                    errorMessage = error.localizedDescription
                    Log.write("Start failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func stop() {
        brain.stop()
        generation += 1
        timer?.invalidate(); timer = nil
        let wasBusy = isBusy
        processor = nil
        runner = nil
        activeUIDs = []
        mode = .idle
        status = "Ready"
        noSignalHint = false
        meters.reset()
        audioQueue.async { [self] in io.teardown() }
        if wasBusy { Log.write("Stopped.") }
    }

    /// Synchronous teardown for app quit.
    func shutdown() {
        stop()
        keyTap.stop()
        audioQueue.sync {}
        saveNow()
    }

    // MARK: - Volume keys

    /// What the processor gets: the mix, silenced while muted.
    private var liveMix: MixParams {
        var m = mix
        if muted { m.masterGainDB = -120 }
        return m
    }

    /// Developer runs (snapshot, stress test, preview copies) never touch the keyboard.
    private var volumeKeysAllowed: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["BANDSPLIT_SNAPSHOT"] == nil && env["BANDSPLIT_STRESS"] == nil
            && !(Bundle.main.bundleIdentifier ?? "").hasSuffix(".preview")
    }

    /// While BandSplit plays (or calibrates), the volume keys belong to it.
    private func updateVolumeKeys() {
        guard volumeKeysAllowed else { return }
        if !isBusy {
            keyTap.stop()
            permissionPoll?.invalidate(); permissionPoll = nil
            muted = false
            volumeKeys = .off
            return
        }
        if keyTap.isRunning { volumeKeys = .on; return }
        if VolumeKeyTap.hasPermission {
            if keyTap.start() {
                volumeKeys = .on
                permissionPoll?.invalidate(); permissionPoll = nil
                Log.write("Volume keys: BandSplit controls all speakers.")
            } else {
                volumeKeys = .needsRelaunch
                Log.write("Volume keys: allowed, but macOS refused the key tap (reopen BandSplit).")
            }
        } else {
            volumeKeys = .needsPermission
            if permissionPoll == nil {
                // Notice the moment it's allowed in System Settings.
                permissionPoll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    guard let self, VolumeKeyTap.hasPermission else { return }
                    self.permissionPoll?.invalidate(); self.permissionPoll = nil
                    self.updateVolumeKeys()
                }
            }
        }
    }

    var showVolumeKeysHint: Bool {
        !volumeKeysHintClosed && (volumeKeys == .needsPermission || volumeKeys == .needsRelaunch)
    }

    func allowVolumeKeys() { VolumeKeyTap.requestPermission() }

    func closeVolumeKeysHint() {
        volumeKeysHintClosed = true
        defaults.set(true, forKey: "volumeKeysHintClosed")   // the menu-bar menu still offers it
        objectWillChange.send()
    }

    private func volumeKey(_ press: MediaKeys.Press, fine: Bool) {
        guard mode == .playing else { return }          // during calibration: swallowed, ignored
        switch press.key {
        case .volumeUp:
            if muted { muted = false }
            mix.masterGainDB = MediaKeys.stepped(mix.masterGainDB, up: true, fine: fine)
        case .volumeDown:
            if muted { break }
            if mix.masterGainDB <= MediaKeys.range.lowerBound { muted = true }   // past the bottom: silent, like macOS
            else { mix.masterGainDB = MediaKeys.stepped(mix.masterGainDB, up: false, fine: fine) }
        case .mute:
            if !press.isRepeat { muted.toggle() }
        }
        volumeHUD.show(db: mix.masterGainDB, muted: muted)
        Log.write("Volume key: \(press.key) → " + (muted ? "muted" : String(format: "%+.1f dB", mix.masterGainDB)))
    }

    // MARK: - Auto mode

    private func autoModeChanged() {
        if autoMode {
            autoNote = nil
            autoHeard = "Listening…"
            autoChose = ""
            brain.onDecision = { [weak self] d in self?.applyAuto(d) }
            if let p = processor { brain.start(processor: p) }
            Log.write("Auto mode on")
        } else {
            brain.stop()
            eqGlide?.invalidate(); eqGlide = nil
            Log.write("Auto mode off")
        }
        scheduleSave()
    }

    private func applyAuto(_ d: MusicBrain.Decision) {
        guard autoMode else { return }
        if autoHeard != d.summary { autoHeard = d.summary }
        if autoChose != d.actions { autoChose = d.actions; Log.write("Auto: \(d.summary) → \(d.actions)") }
        var m = mix
        m.motion8D = d.spatial == 1
        m.immersive = d.spatial == 2
        m.rotationSeconds = (d.rotationSeconds * 10).rounded() / 10
        m.motionDepth = (d.motionDepth * 100).rounded() / 100
        m.immersiveWidth = d.immersiveWidth
        m.immersiveAmbience = d.immersiveAmbience
        if m != mix { applyingAuto = true; mix = m; applyingAuto = false }
        glideEQ(to: d.eq)
    }

    /// Move the EQ to a new curve over ~3 s, so style changes are smooth.
    private func glideEQ(to target: EQGains) {
        guard target != eqTarget else { return }
        eqTarget = target
        eqGlide?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self, self.autoMode, let target = self.eqTarget else { timer.invalidate(); return }
            var m = self.mix
            var done = true
            for i in 0..<EQGains.count {
                let diff = target[i] - m.eq[i]
                if abs(diff) > 0.05 { done = false; m.eq[i] += max(min(diff, 0.25), -0.25) } else { m.eq[i] = target[i] }
            }
            self.applyingAuto = true; self.mix = m; self.applyingAuto = false
            if done { timer.invalidate() }
        }
        RunLoop.main.add(t, forMode: .common)
        eqGlide = t
    }

    /// Touching the EQ or spatial controls hands control back to you.
    private func pauseAutoIfUserChanged(_ old: MixParams) {
        let m = mix
        if m.eq != old.eq || m.motion8D != old.motion8D || m.immersive != old.immersive || m.rotationSeconds != old.rotationSeconds
            || m.motionDepth != old.motionDepth || m.immersiveWidth != old.immersiveWidth || m.immersiveAmbience != old.immersiveAmbience {
            DispatchQueue.main.async { [self] in
                autoMode = false
                autoNote = "Auto mode paused because you changed the sound yourself."
            }
        }
    }

    // MARK: - Calibrate & Play

    func calibrateAndPlay() {
        stop()
        errorMessage = nil
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginCalibration()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    if granted { self.beginCalibration() } else { self.errorMessage = Self.micDenied }
                }
            }
        default:
            errorMessage = Self.micDenied
        }
    }

    private static let micDenied = "Calibration needs the microphone. Allow BandSplit in System Settings › Privacy & Security › Microphone."

    private func beginCalibration() {
        refreshDevices()
        let list = enabledDevices
        guard !list.isEmpty else { errorMessage = "Switch on at least one speaker first."; return }
        guard let mic = InputDevice.calibrationMic() else {
            errorMessage = "No usable microphone found for calibration (Bluetooth mics can't be used)."
            return
        }
        generation += 1
        let gen = generation
        mode = .calibrating
        status = "Calibrating · getting ready"
        audioQueue.async { [self] in
            do {
                let (r, info) = try io.startCalibration(list, mic: mic)
                DispatchQueue.main.async { [self] in
                    guard gen == generation else { audioQueue.async { self.io.teardown() }; return }
                    runner = r
                    activeUIDs = info.uids
                    Log.write(info.description)
                    startTimer()
                }
            } catch {
                io.teardown()
                DispatchQueue.main.async { [self] in
                    guard gen == generation else { return }
                    mode = .idle
                    status = "Ready"
                    errorMessage = error.localizedDescription
                    Log.write("Calibration failed to start: \(error.localizedDescription)")
                }
            }
        }
    }

    private func finishCalibration() {
        guard let r = runner else { return }
        timer?.invalidate(); timer = nil
        runner = nil
        let uids = activeUIDs
        let gen = generation
        status = "Measuring…"
        meters.measuringUID = nil
        audioQueue.async { [self] in
            io.teardown()
            let measured = Calibration.analyze(recording: r.recordedSamples(), sweep: r.sweep, slots: r.slots,
                                               starts: r.starts, slotCount: uids.count, sampleRate: r.sampleRate)
            DispatchQueue.main.async { [self] in
                guard gen == generation else { return }
                apply(measured, uids: uids, micPeak: r.micPeak)
            }
        }
    }

    private func apply(_ measured: [Calibration.Measurement], uids: [String], micPeak: Float) {
        var results = calibration
        var c = configs
        for m in measured {
            let uid = uids[m.slot]
            results[uid] = CalibrationResult(heard: m.heard, latencyMs: m.latencyMs, levelDB: m.levelDB, spreadMs: m.spreadMs)
            if m.heard { c[uid]?.trimDB = 0; c[uid]?.trimMs = 0 }
            Log.write(String(format: "Calibration %@: heard=%@ latency=%.1f ms level=%.1f dB spread=%.1f ms conf=%.0f",
                             devices.first { $0.uid == uid }?.name ?? uid, m.heard ? "yes" : "no",
                             m.latencyMs, m.levelDB, m.spreadMs, m.confidence))
        }
        Log.write(String(format: "Calibration mic peak %.4f (%.1f dBFS)", micPeak, 20 * log10(max(Double(micPeak), 1e-9))))
        loading = true
        calibration = results
        configs = c
        layout.mic = layout.listener      // measured from where you are sitting now
        loading = false
        settingsChanged()
        mode = .idle
        status = "Ready"
        let heard = measured.filter(\.heard).count
        if heard == 0 {
            errorMessage = micPeak < 1e-4
                ? "The microphone recorded silence. Check that BandSplit may use the microphone, then try again."
                : "The microphone didn't hear the speakers. Turn them up, bring them closer, and try again."
            return
        }
        if heard < measured.count {
            errorMessage = "\(measured.count - heard) speaker(s) weren't heard and keep their old settings. Check they're on and turned up."
        }
        start()
    }

    // MARK: - Meters, progress, health

    private func startTimer() {
        timer?.invalidate()
        silentSince = Date()
        lastRenderCount = 0
        stalledTicks = 0
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)   // keeps meters alive while a slider is dragged
        timer = t
    }

    private func tick() {
        if let r = runner {
            let uid = r.currentSlot.map { activeUIDs[$0] }
            meters.calibrationProgress = r.progress
            if meters.measuringUID != uid {
                meters.measuringUID = uid
                let name = uid.flatMap { u in devices.first { $0.uid == u }?.name }
                status = name.map { "Calibrating · listening to \($0)" } ?? "Calibrating · getting ready"
            }
            if r.isFinished { finishCalibration() }
            return
        }
        guard let p = processor else { return }
        meters.input = p.peakIn
        var levels: [String: Float] = [:], gains: [String: Float] = [:]
        let pan = p.panGains()
        for (slot, uid) in activeUIDs.enumerated() {
            levels[uid] = p.peak(slot)
            gains[uid] = pan[slot]
        }
        meters.speakers = levels
        meters.motion = gains
        meters.phase = p.motionPhase
        meters.spectrum = p.spectrum()

        let silent = !(p.peakIn > 1e-5 || mix.syncTest)
        if !silent {
            silentSince = nil
            if noSignalHint { noSignalHint = false }
        } else if let since = silentSince {
            if Date().timeIntervalSince(since) > 6, !noSignalHint { noSignalHint = true }
        } else {
            silentSince = Date()
        }
        if p.renderCount == lastRenderCount {
            stalledTicks += 1
            if stalledTicks == 60 { Log.write("Warning: audio callback has not run for 2 seconds.") }
        } else {
            stalledTicks = 0
        }
        lastRenderCount = p.renderCount
        if Date().timeIntervalSince(lastLog) > 3 {
            lastLog = Date()
            Log.write(String(format: "levels in=%.4f ", p.peakIn) + activeUIDs.indices.map { String(format: "%.4f", p.peak($0)) }.joined(separator: " ")
                      + " callbacks=\(p.renderCount)")
        }
    }

    // MARK: - Saving (debounced, so dragging a slider doesn't hit the disk 60×/s)

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func saveNow() {
        var m = mix
        m.syncTest = false
        let enc = JSONEncoder()
        if let d = try? enc.encode(m) { defaults.set(d, forKey: "mix") }
        if let d = try? enc.encode(configs) { defaults.set(d, forKey: "configs") }
        if let d = try? enc.encode(layout) { defaults.set(d, forKey: "layout") }
        if let d = try? enc.encode(calibration) { defaults.set(d, forKey: "calibration") }
        defaults.set(autoMode, forKey: "autoMode")
    }
}

enum VolumeKeysState { case off, on, needsPermission, needsRelaunch }

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/BandSplit.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    private static let queue = DispatchQueue(label: "bandsplit.log")

    static func write(_ line: String) {
        let text = "\(formatter.string(from: Date()))  \(line)\n"
        queue.async {
            guard let data = text.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile(); handle.write(data); try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}

/// A Double shared between threads.
final class AtomicDouble {
    private var value = 0.0
    private var lock = os_unfair_lock()
    func set(_ v: Double) { os_unfair_lock_lock(&lock); value = v; os_unfair_lock_unlock(&lock) }
    func get() -> Double { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return value }
}
