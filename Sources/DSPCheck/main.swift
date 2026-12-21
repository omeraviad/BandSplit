// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import BandSplitDSP
import CoreAudio
import Foundation

// Offline checks for the crossover, multi-speaker routing, delay, 8D panning
// and the automatic calibration. Run: swift run -c release DSPCheck

var failures = 0
func check(_ ok: Bool, _ msg: String) {
    print((ok ? "PASS  " : "FAIL  ") + msg)
    if !ok { failures += 1 }
}

let fs = 44100.0

// MARK: 1. Crossover

func magnitudeDB(_ h: [Float], _ f: Double) -> Double {
    var re = 0.0, im = 0.0
    for (k, v) in h.enumerated() {
        let w = -2 * Double.pi * f * Double(k) / fs
        re += Double(v) * cos(w); im += Double(v) * sin(w)
    }
    return 20 * log10(max((re * re + im * im).squareRoot(), 1e-12))
}
var lp = LR4(), hp = LR4()
lp.configure(lowpass: true, frequency: 150, sampleRate: fs)
hp.configure(lowpass: false, frequency: 150, sampleRate: fs)
let n = 1 << 15
let low = (0..<n).map { lp.process($0 == 0 ? 1 : 0) }
let high = (0..<n).map { hp.process($0 == 0 ? 1 : 0) }
let sum = zip(low, high).map { $0 + $1 }
let maxDev = [20.0, 50, 100, 150, 200, 300, 1000, 5000, 15000].map { abs(magnitudeDB(sum, $0)) }.max()!
check(maxDev < 0.05, String(format: "crossover: bass + treble add back up flat (max deviation %.3f dB)", maxDev))
check(abs(magnitudeDB(low, 150) + 6.02) < 0.1 && abs(magnitudeDB(high, 150) + 6.02) < 0.1, "crossover: both bands -6 dB at 150 Hz (Linkwitz-Riley)")
check(magnitudeDB(low, 1200) < -65 && magnitudeDB(high, 40) < -40, "crossover: 24 dB/octave slopes")

// MARK: Helpers for buffer lists

func makeList(buffers: Int, frames: Int, channels: UInt32) -> UnsafeMutableAudioBufferListPointer {
    let list = AudioBufferList.allocate(maximumBuffers: buffers)
    for i in 0..<buffers {
        let bytes = frames * Int(channels) * 4
        let mem = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
        memset(mem, 0, bytes)
        list[i] = AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(bytes), mData: mem)
    }
    return list
}
func floats(_ list: UnsafeMutableAudioBufferListPointer, _ i: Int) -> UnsafeMutablePointer<Float> {
    list[i].mData!.assumingMemoryBound(to: Float.self)
}

// MARK: 2. Routing to 4 speakers (bass, treble, full, full+100 ms delay)

let frames = 512
var spk = [SpeakerParams](repeating: SpeakerParams(), count: 4)
spk[0].role = .bass; spk[1].role = .treble; spk[2].role = .full; spk[3].role = .full; spk[3].delayMs = 100
var mix = MixParams(); mix.monoBass = false; mix.masterGainDB = 0
let outputs: [Range<Int>] = [0..<1, 1..<2, 2..<3, 3..<4]
let proc = MultiProcessor(sampleRate: fs, tapInput: 0..<1, outputs: outputs, mix: mix, speakers: spk)
let input = makeList(buffers: 1, frames: frames, channels: 2)
let output = makeList(buffers: 4, frames: frames, channels: 2)
var history = [[Float]](repeating: [], count: 4)
for block in 0..<60 {
    for i in 0..<frames {
        let t = Double(block * frames + i) / fs
        floats(input, 0)[2 * i] = Float(sin(2 * Double.pi * 60 * t))        // L: 60 Hz bass
        floats(input, 0)[2 * i + 1] = Float(sin(2 * Double.pi * 5000 * t))  // R: 5 kHz treble
    }
    proc.render(input: input.unsafePointer, output: output.unsafeMutablePointer)
    for s in 0..<4 { for i in 0..<frames { history[s].append(floats(output, s)[2 * i]) ; history[s].append(floats(output, s)[2 * i + 1]) } }
}
// Last 4410 frames = whole cycles of both 60 Hz and 5 kHz.
func rms(_ s: Int, channel: Int) -> Double {
    let h = history[s]; var acc = 0.0; var c = 0
    for i in stride(from: h.count - 2 * 4410 + channel, to: h.count, by: 2) { acc += Double(h[i] * h[i]); c += 1 }
    return (acc / Double(c)).squareRoot()
}
check(rms(0, channel: 0) > 0.6 && rms(0, channel: 1) < 0.001, String(format: "routing: bass speaker plays 60 Hz (%.3f), not 5 kHz (%.5f)", rms(0, channel: 0), rms(0, channel: 1)))
check(rms(1, channel: 1) > 0.6 && rms(1, channel: 0) < 0.05, String(format: "routing: treble speaker plays 5 kHz (%.3f), little 60 Hz (%.4f)", rms(1, channel: 1), rms(1, channel: 0)))
check(rms(2, channel: 0) > 0.65 && rms(2, channel: 1) > 0.65, "routing: full-range speaker plays both")
let shift = 4410 * 2
var maxDiff: Float = 0
for i in shift..<history[2].count { maxDiff = max(maxDiff, abs(history[3][i] - history[2][i - shift])) }
check(maxDiff < 1e-6, "delay: speaker 4 is speaker 3 exactly 100 ms later")

// MARK: 3. 8D panning keeps constant power and visits every speaker

var ring = [SpeakerParams](repeating: SpeakerParams(), count: 5)
for i in 0..<4 { ring[i].role = .treble; ring[i].angleDeg = Double(i) * 90 }
ring[4].role = .bass
var mix8 = MixParams(); mix8.motion8D = true; mix8.rotationSeconds = 2; mix8.masterGainDB = 0
let proc8 = MultiProcessor(sampleRate: fs, tapInput: 0..<1, outputs: (0..<5).map { $0..<($0 + 1) }, mix: mix8, speakers: ring)
let in8 = makeList(buffers: 1, frames: frames, channels: 2)
let out8 = makeList(buffers: 5, frames: frames, channels: 2)
var powerDev = 0.0, maxG = [Float](repeating: 0, count: 4), minG = [Float](repeating: 1, count: 4), bassMoved = false
for _ in 0..<Int(2 * fs) / frames {
    proc8.render(input: in8.unsafePointer, output: out8.unsafeMutablePointer)
    let g = proc8.panGains()
    powerDev = max(powerDev, abs(g[0..<4].reduce(0) { $0 + Double($1 * $1) } - 4))  // same power as 4 speakers at gain 1
    for i in 0..<4 { maxG[i] = max(maxG[i], g[i]); minG[i] = min(minG[i], g[i]) }
    if g[4] != 1 { bassMoved = true }
}
check(powerDev < 1e-3, String(format: "8D: as loud as normal mode, constant through a full turn (max error %.6f)", powerDev))
check(maxG.allSatisfy { $0 > 1.8 } && minG.allSatisfy { $0 < 0.1 }, "8D: sound reaches every speaker and leaves it again")
check(!bassMoved, "8D: bass speaker stays still")

// MARK: 4. Automatic calibration in a simulated room

// Four speakers: built-in (27 ms), two Bluetooth (242 ms, 204 ms), one switched off.
let trueLatency = [1190, 10668, 9000, 2000]          // samples, sweep sent -> heard at mic
let loudness: [Float] = [1.0, 0.5, 0.25, 0.0]        // 0 dB, -6 dB, -12 dB, silent
let runner = CalibrationRunner(sampleRate: fs, micInput: 0..<1, outputs: (0..<4).map { $0..<($0 + 1) })
var room = [Float](repeating: 0, count: runner.totalFrames + 20000)
let micIn = makeList(buffers: 1, frames: frames, channels: 1)
let spkOut = makeList(buffers: 4, frames: frames, channels: 2)
var rng = SystemRandomNumberGenerator()
while !runner.isFinished {
    let pos = runner.position
    for i in 0..<frames {
        let noise = Float.random(in: -1...1, using: &rng) * 0.003   // about -50 dB room noise
        floats(micIn, 0)[i] = (pos + i < room.count ? room[pos + i] : 0) + noise
    }
    runner.render(input: micIn.unsafePointer, output: spkOut.unsafeMutablePointer)
    for s in 0..<4 {
        for i in 0..<frames {
            // Speaker 2 (Bluetooth) swallows its first sweep, as BT speakers can after silence.
            let swallowed = s == 1 && pos + i < runner.starts[4]
            let v = swallowed ? 0 : floats(spkOut, s)[2 * i] * loudness[s]
            guard v != 0 else { continue }
            let at = pos + i + trueLatency[s]
            if at < room.count { room[at] += v }
            if at + 176 < room.count { room[at + 176] += 0.4 * v }     // wall reflection 4 ms later
        }
    }
}
let measured = Calibration.analyze(recording: runner.recordedSamples(), sweep: runner.sweep, slots: runner.slots,
                                   starts: runner.starts, slotCount: 4, sampleRate: fs)
for m in measured {
    print(String(format: "      speaker %d: heard=%@ delay=%.2f ms (true %.2f) level=%.2f dB conf=%.0f spread=%.2f ms",
                 m.slot + 1, m.heard ? "yes" : "no", m.latencyMs, Double(trueLatency[m.slot]) / fs * 1000, m.levelDB, m.confidence, m.spreadMs))
}
check((0..<3).allSatisfy { abs(measured[$0].latencyMs - Double(trueLatency[$0]) / fs * 1000) < 0.1 }, "calibration: each speaker's delay found within 0.1 ms")
check(abs(measured[0].levelDB - 0) < 0.6 && abs(measured[1].levelDB + 6) < 0.6 && abs(measured[2].levelDB + 12) < 0.6, "calibration: loudness found within 0.6 dB, despite a reflection")
check(measured[0].heard && measured[1].heard && measured[2].heard && !measured[3].heard, "calibration: the silent speaker is reported as not heard")
check(measured[1].heard && measured[1].spreadMs == 0, "calibration: a Bluetooth speaker that swallowed its first sweep is still measured from the second")
let plan = Calibration.plan(measured, roles: [.full, .full, .full, .full])
if let a0 = plan[0], let a1 = plan[1], let a2 = plan[2] {
    print(String(format: "      plan: delays %.1f / %.1f / %.1f ms, gains %+.1f / %+.1f / %+.1f dB", a0.delayMs, a1.delayMs, a2.delayMs, a0.gainDB, a1.gainDB, a2.gainDB))
    check(abs(a1.delayMs) < 0.05 && abs(a0.delayMs - (10668 - 1190) / fs * 1000) < 0.15 && abs(a2.delayMs - (10668 - 9000) / fs * 1000) < 0.15,
          "calibration: slowest speaker gets 0 ms, others delayed to match it")
    check(abs(a0.gainDB + 6) < 0.6 && abs(a1.gainDB) < 0.6 && abs(a2.gainDB - 6) < 0.6, "calibration: volumes levelled to the middle speaker")
} else {
    check(false, "calibration: plan produced settings for heard speakers")
}
check(plan[3] == nil, "calibration: no settings invented for the silent speaker")

// MARK: 5. Room model

do {
    // Speakers measured from the listening spot (mic = listener), 1.5 m away.
    let L = Point3(x: 0, y: 1.2, z: 0)
    let a = Point3(x: -1.5, y: 1.2, z: 0), b = Point3(x: 1.5, y: 1.2, z: 0), c = Point3(x: 0, y: 1.2, z: -1.5)
    let lat = [503.4, 528.6, 529.3], lvl = [-14.1, -28.0, -6.6]
    let room = [a, b, c].indices.map { RoomSolver.Speaker(position: [a, b, c][$0], role: .full, measuredLatencyMs: lat[$0], measuredLevelDB: lvl[$0]) }
    let atMic = RoomSolver.solve(room, listener: L, mic: L)
    let measuredAtL = [a, b, c].indices.map { Calibration.Measurement(slot: $0, heard: true, latencyMs: lat[$0], levelDB: lvl[$0], spreadMs: 0, confidence: 100) }
    let plan = Calibration.plan(measuredAtL, roles: [.full, .full, .full]).map { $0! }
    check(zip(atMic, plan).allSatisfy { abs($0.delayMs - $1.delayMs) < 0.11 && abs($0.gainDB - $1.gainDB) < 0.11 },
          "room: listening at the calibration spot gives exactly the calibration result")
    check(abs(atMic[0].angleDeg - 270) < 0.01 && abs(atMic[1].angleDeg - 90) < 0.01 && abs(atMic[2].angleDeg) < 0.01,
          "room: directions are left 270°, right 90°, front 0°")
    // Walk 1 m to the left: closer to A (0.5 m), further from B (2.5 m).
    let moved = RoomSolver.solve(room, listener: Point3(x: -1, y: 1.2, z: 0), mic: L)
    let expectedShift = 2.0 / 343 * 1000   // A is 1 m closer, B 1 m further: their gap grows by 2 m of travel
    let gapBefore = atMic[0].delayMs - atMic[1].delayMs, gapAfter = moved[0].delayMs - moved[1].delayMs
    print(String(format: "      walk 1 m left: A delay %.1f→%.1f ms, B %.1f→%.1f ms, A gain %+.1f→%+.1f dB",
                 atMic[0].delayMs, moved[0].delayMs, atMic[1].delayMs, moved[1].delayMs, atMic[0].gainDB, moved[0].gainDB))
    check(abs((gapAfter - gapBefore) - expectedShift) < 0.15, String(format: "room: moving 1 m re-times the speakers by the travel time (%.2f ms)", expectedShift))
    check(moved[0].gainDB < atMic[0].gainDB - 3, "room: the speaker you walk up to is turned down")
    // Height: listener standing (1.7 m) vs seated, speaker overhead.
    let high = [RoomSolver.Speaker(position: Point3(x: 0, y: 2.5, z: 0), role: .full, measuredLatencyMs: nil, measuredLevelDB: nil),
                RoomSolver.Speaker(position: Point3(x: 0, y: 1.2, z: -2), role: .full, measuredLatencyMs: nil, measuredLevelDB: nil)]
    let seated = RoomSolver.solve(high, listener: L, mic: L), standing = RoomSolver.solve(high, listener: Point3(x: 0, y: 1.7, z: 0), mic: L)
    check(abs(seated[0].distance - 1.3) < 1e-9 && abs(standing[0].distance - 0.8) < 1e-9, "room: height counts in the distance")
}

// MARK: 6. EQ and gliding delay

do {
    var eqMix = MixParams(); eqMix.masterGainDB = 0; eqMix.eq[5] = 6   // +6 dB at 1 kHz
    var one = [SpeakerParams()]; one[0].role = .full
    let pe = MultiProcessor(sampleRate: fs, tapInput: 0..<1, outputs: [0..<1], mix: eqMix, speakers: one)
    let inE = makeList(buffers: 1, frames: 8192, channels: 2), outE = makeList(buffers: 1, frames: 8192, channels: 2)
    floats(inE, 0)[0] = 1; floats(inE, 0)[1] = 1
    pe.render(input: inE.unsafePointer, output: outE.unsafeMutablePointer)
    let ir = (0..<8192).map { floats(outE, 0)[2 * $0] }
    let at1k = magnitudeDB(ir, 1000), at100 = magnitudeDB(ir, 100), at10k = magnitudeDB(ir, 10000)
    check(abs(at1k - 6) < 0.3 && abs(at100) < 0.5 && abs(at10k) < 0.5,
          String(format: "EQ: +6 dB at 1 kHz gives %.2f dB there, %.2f at 100 Hz, %.2f at 10 kHz", at1k, at100, at10k))

    // Change a delay by 20 ms while a tone plays: no sample-to-sample jump.
    var gm = MixParams(); gm.masterGainDB = 0
    var gs = [SpeakerParams()]; gs[0].role = .treble
    let pg = MultiProcessor(sampleRate: fs, tapInput: 0..<1, outputs: [0..<1], mix: gm, speakers: gs)
    let inG = makeList(buffers: 1, frames: 512, channels: 2), outG = makeList(buffers: 1, frames: 512, channels: 2)
    var last: Float = 0, maxJump: Float = 0
    for block in 0..<200 {
        if block == 40 { gs[0].delayMs = 20; pg.setParams(mix: gm, speakers: gs) }
        for i in 0..<512 { let v = Float(sin(2 * Double.pi * 2000 * Double(block * 512 + i) / fs)); floats(inG, 0)[2 * i] = v; floats(inG, 0)[2 * i + 1] = v }
        pg.render(input: inG.unsafePointer, output: outG.unsafeMutablePointer)
        for i in 0..<512 { let v = floats(outG, 0)[2 * i]; if block > 30 { maxJump = max(maxJump, abs(v - last)) }; last = v }
    }
    let toneStep = Float(2 * sin(Double.pi * 2000 / fs))   // largest step a clean 2 kHz tone makes
    check(maxJump < toneStep * 1.1, String(format: "delay change glides smoothly (largest step %.3f vs clean tone %.3f)", maxJump, toneStep))
}

// MARK: 7. Immersive surround (upmixer)

do {
    func runUpmix(angles: [Double], seconds: Double, _ source: (Int) -> (Float, Float)) -> (out: [[Float]], inL: [Float], inR: [Float]) {
        let up = Upmixer(slots: angles.count)
        for (i, a) in angles.enumerated() { up.setLayout(slot: i, angleDeg: a, active: true) }
        let total = Int(seconds * fs)
        var outs = [[Float]](repeating: [Float](repeating: 0, count: total), count: angles.count)
        var li = [Float](repeating: 0, count: total), ri = li
        let dst = UnsafeMutablePointer<Float>.allocate(capacity: angles.count); defer { dst.deallocate() }
        for t in 0..<total {
            let (l, r) = source(t); li[t] = l; ri[t] = r
            up.process(l, r, into: dst)
            for s in 0..<angles.count { outs[s][t] = dst[s] }
        }
        return (outs, li, ri)
    }
    func rmsOf(_ x: [Float], from: Int) -> Double { (x[from...].reduce(0) { $0 + Double($1 * $1) } / Double(x.count - from)).squareRoot() }
    let lat = Upmixer.fftSize
    let settle = Int(fs * 0.5)

    // A centred voice (L = R) on a left/right pair comes out of both, unchanged, exactly `latency` later.
    let centre = runUpmix(angles: [315, 45], seconds: 1.5) { t in let v = Float(0.5 * sin(2 * Double.pi * 1000 * Double(t) / fs)); return (v, v) }
    var maxErr: Float = 0
    for t in settle..<centre.inL.count { maxErr = max(maxErr, abs(centre.out[0][t] - centre.inL[t - lat]), abs(centre.out[1][t] - centre.inL[t - lat])) }
    check(maxErr < 0.01, String(format: "immersive: centred sound plays from both front speakers, exact copy %d samples later (max error %.4f)", lat, maxErr))

    // A hard-left guitar stays on the left speaker (not mistaken for ambience).
    let left = runUpmix(angles: [315, 45, 135, 225], seconds: 1.5) { t in (Float(0.5 * sin(2 * Double.pi * 1500 * Double(t) / fs)), 0) }
    let lRms = (0..<4).map { rmsOf(left.out[$0], from: settle) }
    print(String(format: "      hard-left source → FL %.3f  FR %.3f  RR %.3f  RL %.3f", lRms[0], lRms[1], lRms[2], lRms[3]))
    check(lRms[0] > 0.33 && lRms[1] < 0.02 && lRms[2] < 0.02 && lRms[3] < 0.02, "immersive: a hard-left instrument stays on the front-left speaker")

    // Uncorrelated L/R (pure ambience) wraps around you: rear speakers louder than front; energy kept.
    var g = SystemRandomNumberGenerator()
    let wide = runUpmix(angles: [315, 45, 135, 225], seconds: 3) { _ in (Float.random(in: -0.5...0.5, using: &g), Float.random(in: -0.5...0.5, using: &g)) }
    let wRms = (0..<4).map { rmsOf(wide.out[$0], from: settle) }
    let inE = rmsOf(wide.inL, from: settle) * rmsOf(wide.inL, from: settle) + rmsOf(wide.inR, from: settle) * rmsOf(wide.inR, from: settle)
    let outE = wRms.reduce(0) { $0 + $1 * $1 }
    print(String(format: "      ambience → FL %.3f  FR %.3f  RR %.3f  RL %.3f   energy out/in %.2f dB", wRms[0], wRms[1], wRms[2], wRms[3], 10 * log10(outE / inE)))
    check(wRms[2] > wRms[1] * 1.15 && wRms[3] > wRms[0] * 1.15, "immersive: ambience surrounds you, stronger from the sides and rear")
    check(abs(10 * log10(outE / inE)) < 1.5, "immersive: overall loudness is kept (within 1.5 dB)")
}

// MARK: 8. Auto-mode brain

do {
    // A drum-machine-like track: kick on every beat, hi-hat off-beats, at a given tempo.
    func beatTrack(bpm: Double, seconds: Double, bass: Bool = true, wide: Bool = false) -> ([Float], [Float]) {
        let total = Int(seconds * fs), period = 60 / bpm * fs
        var l = [Float](repeating: 0, count: total), r = l
        var g = SystemRandomNumberGenerator()
        for t in 0..<total {
            let ph = Double(t).truncatingRemainder(dividingBy: period)
            var v: Double = 0
            if ph < 0.12 * fs, bass { v += 0.8 * exp(-ph / (0.04 * fs)) * sin(2 * Double.pi * 55 * ph / fs) }    // kick
            let off = (Double(t) + period / 2).truncatingRemainder(dividingBy: period)
            if off < 0.03 * fs { v += 0.25 * exp(-off / (0.008 * fs)) * Double.random(in: -1...1, using: &g) } // hat
            l[t] = Float(v)
            r[t] = wide ? Float(v * 0.3 + 0.2 * Double.random(in: -1...1, using: &g)) : Float(v)
        }
        return (l, r)
    }
    func analyze(_ lr: ([Float], [Float])) -> MusicFeatures {
        let a = MusicAnalyzer(sampleRate: fs)
        var i = 0
        while i < lr.0.count { let e = min(i + 4410, lr.0.count); a.push(left: Array(lr.0[i..<e]), right: Array(lr.1[i..<e])); i = e }
        return a.features()
    }
    let f124 = analyze(beatTrack(bpm: 124, seconds: 10))
    let f90 = analyze(beatTrack(bpm: 90, seconds: 10))
    print(String(format: "      124 BPM track → %.1f BPM, beat %.2f, bass %.2f, width %.2f, energy %.2f", f124.tempoBPM, f124.beatStrength, f124.bassRatio, f124.width, f124.energy))
    print(String(format: "       90 BPM track → %.1f BPM, beat %.2f", f90.tempoBPM, f90.beatStrength))
    check(abs(f124.tempoBPM - 124) < 2 && abs(f90.tempoBPM - 90) < 2, "brain: finds the tempo of a 124 BPM and a 90 BPM track (±2 BPM)")
    check(f124.beatStrength > 0.4, "brain: a steady drum beat reads as a strong beat")
    check(f124.bassRatio > 0.3 && f124.width < 0.05, "brain: kick-heavy mono track reads as bass-heavy and narrow")
    let wide = analyze(beatTrack(bpm: 124, seconds: 6, bass: false, wide: true))
    check(wide.width > 0.5 && wide.bassRatio < 0.1, "brain: a wide, bass-free mix reads as wide and light")

    // Decisions.
    let clubCues = MusicBrain.cues(["music": 0.9, "synthesizer": 0.7, "singing": 0.2])
    var st = MusicBrain.Stabilizer()
    let clubStyle = st.update(MusicBrain.scores(cues: clubCues, features: f124), time: 0)
    let club = MusicBrain.decide(style: clubStyle, features: f124, cues: clubCues)
    print("      club: \(club.summary) → \(club.actions)")
    check(clubStyle == .electronic && club.spatial == 1 && abs(club.rotationSeconds - 16 * 60 / f124.tempoBPM) < 0.01,
          "brain: synth + 124 BPM → Electronic, 8D turning once every 4 bars")
    let talk = MusicBrain.cues(["speech": 0.9, "music": 0.1])
    var st2 = MusicBrain.Stabilizer()
    let talkStyle = st2.update(MusicBrain.scores(cues: talk, features: MusicFeatures()), time: 0)
    check(talkStyle == .spoken && MusicBrain.decide(style: talkStyle, features: MusicFeatures(), cues: talk).spatial == 0,
          "brain: a podcast → Spoken word, spatial off, voice EQ")
    var calm = MusicFeatures(); calm.crestDB = 18; calm.beatStrength = 0.1; calm.width = 0.4
    let orch = MusicBrain.cues(["music": 0.9, "orchestra": 0.8, "violin_fiddle": 0.6])
    var st3 = MusicBrain.Stabilizer()
    let orchStyle = st3.update(MusicBrain.scores(cues: orch, features: calm), time: 0)
    let orchD = MusicBrain.decide(style: orchStyle, features: calm, cues: orch)
    check(orchStyle == .classical && orchD.spatial == 2 && orchD.immersiveAmbience >= 1.3,
          "brain: orchestra → Classical, Immersive with a big concert-hall ambience")
    // Stability: one contrary moment doesn't flip the style; a sustained change does.
    var s4 = MusicBrain.Stabilizer(hold: 8)
    _ = s4.update(MusicBrain.scores(cues: clubCues, features: f124), time: 0)
    let blip = s4.update(MusicBrain.scores(cues: talk, features: MusicFeatures()), time: 3)
    let later = s4.update(MusicBrain.scores(cues: talk, features: MusicFeatures()), time: 12)
    check(blip == .electronic && later == .spoken, "brain: ignores a brief change, follows a lasting one (8 s)")
}

// MARK: Volume keys
do {
    func data1(_ code: Int, down: Bool, repeating: Bool = false) -> Int { (code << 16) | ((down ? 0x0A : 0x0B) << 8) | (repeating ? 1 : 0) }
    let up = MediaKeys.decode(subtype: 8, data1: data1(0, down: true))
    let downRelease = MediaKeys.decode(subtype: 8, data1: data1(1, down: false))
    let muteHeld = MediaKeys.decode(subtype: 8, data1: data1(7, down: true, repeating: true))
    let others = [2, 3, 16, 17, 21].compactMap { MediaKeys.decode(subtype: 8, data1: data1($0, down: true)) }  // brightness, play, keyboard light
    check(up == .init(key: .volumeUp, isDown: true, isRepeat: false)
          && downRelease == .init(key: .volumeDown, isDown: false, isRepeat: false)
          && muteHeld == .init(key: .mute, isDown: true, isRepeat: true)
          && others.isEmpty && MediaKeys.decode(subtype: 7, data1: data1(0, down: true)) == nil,
          "volume keys: up / down / mute recognised; brightness, play and other keys left alone")
    var db = -40.0, ups = 0
    while db < MediaKeys.range.upperBound { db = MediaKeys.stepped(db, up: true, fine: false); ups += 1 }
    var back = db
    for _ in 0..<16 { back = MediaKeys.stepped(back, up: false, fine: false) }
    let fine = MediaKeys.stepped(-10, up: true, fine: true) - (-10)
    check(ups == 16 && abs(back + 40) < 1e-9 && MediaKeys.stepped(6, up: true, fine: false) == 6
          && MediaKeys.stepped(-40, up: false, fine: false) == -40 && fine > 0 && fine < MediaKeys.step / 2,
          String(format: "volume keys: 16 presses span −40…+6 dB (%.2f dB each), clamped, ⌥⇧ = quarter step", MediaKeys.step))
}

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
