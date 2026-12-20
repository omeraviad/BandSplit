// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Accelerate
import Foundation

/// A lock-free single-producer ring the audio thread writes the incoming
/// stereo music into, so analysis can read it on another thread.
public final class AnalysisRing {
    public let capacity: Int
    private let left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    /// Total frames ever written (monotonic). Read from other threads.
    public private(set) var written = 0

    public init(capacity: Int = 1 << 18) {
        self.capacity = capacity
        left = .allocate(capacity: capacity); left.initialize(repeating: 0, count: capacity)
        right = .allocate(capacity: capacity); right.initialize(repeating: 0, count: capacity)
    }
    deinit { left.deallocate(); right.deallocate() }

    @inline(__always)
    public func write(_ l: Float, _ r: Float) {
        let i = written & (capacity - 1)
        left[i] = l; right[i] = r
        written &+= 1
    }

    /// Copies frames [from, upTo) (if still in the ring) into the arrays.
    public func read(from: Int, upTo: Int, left l: inout [Float], right r: inout [Float]) {
        let start = max(from, upTo - capacity + 1024)
        l.removeAll(keepingCapacity: true); r.removeAll(keepingCapacity: true)
        guard upTo > start else { return }
        for f in start..<upTo { let i = f & (capacity - 1); l.append(left[i]); r.append(right[i]) }
    }
}

/// What the music sounds like, measured from the audio itself.
public struct MusicFeatures: Equatable {
    public var loudnessDB = -60.0     // RMS, dBFS
    public var crestDB = 0.0          // peak-to-RMS: high = dynamic, low = compressed
    public var bassRatio = 0.0        // share of energy below ~150 Hz
    public var brightness = 0.0       // share of energy above ~4 kHz
    public var width = 0.0            // 0 = mono, 1 = uncorrelated left/right
    public var tempoBPM = 0.0
    public var beatStrength = 0.0     // 0..1, how regular and strong the beat is
    public var onsetRate = 0.0        // note onsets per second
    public var energy: Double {       // 0..1 overall
        let loud = min(max((loudnessDB + 36) / 26, 0), 1)
        let busy = min(onsetRate / 6, 1)
        return min(max(0.35 * loud + 0.3 * busy + 0.25 * beatStrength + 0.1 * min(brightness * 6, 1), 0), 1)
    }
    public init() {}
}

/// Measures tempo, beat, loudness, bass, brightness and width from a stream.
/// Feed it chunks with `push`; call `features()` whenever you like.
/// Not real-time code: runs on an analysis queue.
public final class MusicAnalyzer {
    public let sampleRate: Double
    private let n = 1024, hop = 512
    private let log2n = vDSP_Length(10)
    private let fft: FFTSetup
    private var window = [Float]()
    private var mono = [Float]()            // pending samples for the STFT
    private var prevMag = [Float]()
    private var flux = [Float]()            // onset envelope, ~86 frames/s at 44.1 kHz
    private var bandLow = [Double](), bandHigh = [Double](), bandAll = [Double]()
    private var recentL = [Float](), recentR = [Float]()
    private let fluxSeconds = 8.0, levelSeconds = 3.0

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        prevMag = [Float](repeating: 0, count: n / 2)
    }
    deinit { vDSP_destroy_fftsetup(fft) }

    public var frameRate: Double { sampleRate / Double(hop) }

    public func push(left: [Float], right: [Float]) {
        let maxRecent = Int(levelSeconds * sampleRate)
        recentL += left; recentR += right
        if recentL.count > maxRecent { recentL.removeFirst(recentL.count - maxRecent); recentR.removeFirst(recentR.count - maxRecent) }
        for i in 0..<left.count { mono.append(0.5 * (left[i] + right[i])) }
        var re = [Float](repeating: 0, count: n / 2), im = re, frame = [Float](repeating: 0, count: n)
        while mono.count >= n {
            for i in 0..<n { frame[i] = mono[i] * window[i] }
            mono.removeFirst(hop)
            frame.withUnsafeBufferPointer { fp in
                fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { c in
                    re.withUnsafeMutableBufferPointer { rp in
                        im.withUnsafeMutableBufferPointer { ip in
                            var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                            vDSP_ctoz(c, 2, &split, 1, vDSP_Length(n / 2))
                            vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        }
                    }
                }
            }
            re[0] = 0; im[0] = 0
            var f: Float = 0
            var low = 0.0, high = 0.0, all = 0.0
            let binHz = sampleRate / Double(n)
            for k in 1..<(n / 2) {
                let p = re[k] * re[k] + im[k] * im[k]
                let mag = log1p(1000 * sqrt(p))           // compressed magnitude
                let d = mag - prevMag[k]
                if d > 0 { f += d }
                prevMag[k] = mag
                let hz = Double(k) * binHz
                all += Double(p)
                if hz < 150 { low += Double(p) } else if hz > 4000 { high += Double(p) }
            }
            flux.append(f)
            bandLow.append(low); bandHigh.append(high); bandAll.append(all)
            let maxFrames = Int(fluxSeconds * frameRate)
            if flux.count > maxFrames {
                let extra = flux.count - maxFrames
                flux.removeFirst(extra); bandLow.removeFirst(extra); bandHigh.removeFirst(extra); bandAll.removeFirst(extra)
            }
        }
    }

    public func features() -> MusicFeatures {
        var f = MusicFeatures()
        // Loudness, dynamics, width from the last few seconds.
        if !recentL.isEmpty {
            var sum = 0.0, peak: Float = 0, sl = 0.0, sr = 0.0, slr = 0.0
            for i in 0..<recentL.count {
                let l = Double(recentL[i]), r = Double(recentR[i]), m = 0.5 * (l + r)
                sum += m * m; peak = max(peak, abs(recentL[i]), abs(recentR[i]))
                sl += l * l; sr += r * r; slr += l * r
            }
            let rms = (sum / Double(recentL.count)).squareRoot()
            f.loudnessDB = 20 * log10(max(rms, 1e-6))
            f.crestDB = 20 * log10(max(Double(peak), 1e-6) / max(rms, 1e-6))
            let corr = slr / max((sl * sr).squareRoot(), 1e-12)
            f.width = min(max(1 - corr, 0), 1)
        }
        let total = bandAll.reduce(0, +)
        if total > 1e-9 {
            f.bassRatio = bandLow.reduce(0, +) / total
            f.brightness = bandHigh.reduce(0, +) / total
        }
        // Tempo: autocorrelation of the onset envelope over 70–180 BPM, with a
        // gentle preference for 90–140 BPM (where most music sits).
        let m = flux.count
        guard m > Int(3 * frameRate) else { return f }
        let mean = flux.reduce(0, +) / Float(m)
        let e = flux.map { max($0 - mean, 0) }
        let energy0 = e.reduce(0) { $0 + Double($1 * $1) }
        guard energy0 > 1e-9 else { return f }
        var best = 0.0, bestLag = 0
        let fr = frameRate
        let minLag = Int(fr * 60 / 180), maxLag = min(Int(fr * 60 / 70), m / 2)
        var acf = [Double](repeating: 0, count: maxLag + 2)
        for lag in max(minLag - 1, 1)...(maxLag + 1) where lag < m {
            var s = 0.0
            for i in lag..<m { s += Double(e[i] * e[i - lag]) }
            acf[lag] = s / energy0
        }
        for lag in minLag...maxLag {
            let bpm = 60 * fr / Double(lag)
            let prior = exp(-0.5 * pow(log2(bpm / 118) / 0.6, 2))
            let score = acf[lag] * (0.6 + 0.4 * prior)
            if score > best { best = score; bestLag = lag }
        }
        if bestLag > 0 {
            // Parabolic refinement of the lag.
            var lag = Double(bestLag)
            let a = acf[bestLag - 1], b = acf[bestLag], c = acf[bestLag + 1]
            let d = a - 2 * b + c
            if d < 0 { lag += 0.5 * (a - c) / d }
            f.tempoBPM = 60 * fr / lag
            f.beatStrength = min(max(acf[bestLag] * 1.6, 0), 1)
        }
        // Onsets per second: local maxima of the envelope well above its mean.
        var peaks = 0
        let thresh = mean * 1.6
        if m > 2 { for i in 1..<(m - 1) where flux[i] > thresh && flux[i] >= flux[i - 1] && flux[i] > flux[i + 1] { peaks += 1 } }
        f.onsetRate = Double(peaks) / (Double(m) / fr)
        return f
    }
}

/// The auto-mode "brain": turns what's playing (Apple's on-device sound
/// classifier) plus how it sounds (MusicFeatures) into sound decisions.
public enum MusicBrain {
    public enum Style: String, CaseIterable {
        case electronic = "Electronic", hiphop = "Hip-hop", rock = "Rock", pop = "Pop",
             acoustic = "Acoustic", jazz = "Jazz", classical = "Classical", ambient = "Ambient", spoken = "Spoken word"
    }

    public struct Decision: Equatable {
        public var style: Style
        public var eq: EQGains
        public var eqName: String
        public var spatial: Int            // 0 off, 1 8D, 2 immersive
        public var rotationSeconds: Double
        public var motionDepth: Double
        public var immersiveWidth: Double
        public var immersiveAmbience: Double
        public var summary: String         // what the brain heard
        public var actions: String         // what it chose
    }

    /// Classifier labels grouped into musical cues (confidences 0..1).
    public static func cues(_ c: [String: Double]) -> [String: Double] {
        func mx(_ keys: [String]) -> Double { keys.map { c[$0] ?? 0 }.max() ?? 0 }
        return [
            "speech": mx(["speech"]),
            "music": mx(["music"]),
            "vocals": mx(["singing", "choir_singing", "humming"]),
            "rap": mx(["rapping"]),
            "synth": mx(["synthesizer", "electronic_organ", "electric_piano"]),
            "eguitar": mx(["electric_guitar", "steel_guitar_slide_guitar"]),
            "drums": mx(["drum_kit", "drum", "snare_drum", "bass_drum", "cymbal"]),
            "acoustic": mx(["acoustic_guitar", "guitar_strum", "ukulele", "banjo", "plucked_string_instrument", "harp"]),
            "piano": mx(["piano", "harpsichord"]),
            "orchestra": mx(["orchestra", "violin_fiddle", "cello", "bowed_string_instrument", "timpani", "brass_instrument", "bassoon", "flute"]),
            "jazz": mx(["saxophone", "trumpet", "double_bass", "vibraphone"]),
        ]
    }

    /// Score every style (higher = more likely).
    public static func scores(cues q: [String: Double], features f: MusicFeatures) -> [Style: Double] {
        let beat = f.beatStrength, bass = f.bassRatio
        let danceTempo = (f.tempoBPM >= 112 && f.tempoBPM <= 140) ? 1.0 : 0.0
        let hipTempo = (f.tempoBPM >= 70 && f.tempoBPM <= 105) ? 1.0 : 0.0
        let q0: (String) -> Double = { q[$0] ?? 0 }
        return [
            .spoken: 1.6 * q0("speech") - 1.2 * q0("music") - 0.6 * q0("vocals"),
            .hiphop: 1.4 * q0("rap") + 0.25 * hipTempo * beat + 0.3 * min(bass * 2, 1) * beat,
            .electronic: 1.2 * q0("synth") + 0.35 * danceTempo * beat + 0.25 * min(bass * 2, 1) - 0.4 * q0("acoustic"),
            .rock: 1.3 * q0("eguitar") + 0.3 * q0("drums") * beat,
            .classical: 1.4 * q0("orchestra") + 0.2 * min(f.crestDB / 20, 1) - 0.4 * beat,
            .jazz: 1.3 * q0("jazz") + 0.2 * q0("piano") - 0.2 * q0("synth"),
            .acoustic: 1.2 * q0("acoustic") + 0.6 * q0("piano") - 0.3 * q0("drums") - 0.3 * q0("synth"),
            .ambient: 0.5 * (1 - beat) * min(f.width * 2, 1) + 0.3 * q0("synth") * (1 - min(f.onsetRate / 4, 1)) - 0.5 * q0("vocals"),
            .pop: 0.6 * q0("vocals") + 0.25 * beat + 0.1 * q0("synth"),
        ]
    }

    public static let curves: [Style: (String, [Double])] = [
        .electronic: ("Club", [5, 4.5, 3, 0.5, -1, -0.5, 0.5, 1.5, 2.5, 3]),
        .hiphop: ("Hip-hop", [5, 4.5, 2.5, 0, -1, 0, 1, 1.5, 1, 1.5]),
        .rock: ("Rock", [3, 2.5, 1, -0.5, -1, 0, 1, 2, 2.5, 2]),
        .pop: ("Pop", [1.5, 1.5, 1, 0, -0.5, 0.5, 1.5, 2, 1.5, 1]),
        .acoustic: ("Warm", [2, 2, 1.5, 1, 0, -0.5, 0, 0.5, 0.5, 0]),
        .jazz: ("Jazz", [2, 1.5, 1, 1, 0, -0.5, 0, 1, 1.5, 1.5]),
        .classical: ("Concert hall", [1, 1, 0.5, 0, 0, 0, 0, 0.5, 1, 1.5]),
        .ambient: ("Spacious", [2, 1.5, 1, 0, -0.5, -0.5, 0, 1, 2, 2.5]),
        .spoken: ("Voice", [-4, -3, -1.5, 0.5, 2, 3, 3, 2, 0.5, -0.5]),
    ]

    /// Decide everything for a style, adapting bass and motion to the track.
    public static func decide(style: Style, features f: MusicFeatures, cues q: [String: Double]) -> Decision {
        let (name, curve) = curves[style]!
        var eq = EQGains()
        for i in 0..<EQGains.count { eq[i] = curve[i] }
        // Don't pile more bass onto a track that already has lots; give thin tracks a lift.
        let bassAdjust = f.bassRatio > 0.45 ? -2.0 : (f.bassRatio < 0.12 && style != .spoken ? 1.5 : 0)
        eq[0] += bassAdjust; eq[1] += bassAdjust * 0.75
        // Beat-synced 8D: one full turn every 4 bars (16 beats).
        let bpm = f.tempoBPM > 0 ? f.tempoBPM : 120
        let turn = min(max(16 * 60 / bpm, 4), 30)
        let energy = f.energy
        var d = Decision(style: style, eq: eq, eqName: name, spatial: 2, rotationSeconds: turn,
                         motionDepth: 0.6 + 0.4 * energy, immersiveWidth: 45, immersiveAmbience: 1, summary: "", actions: "")
        switch style {
        case .spoken: d.spatial = 0
        case .electronic: d.spatial = 1
        case .hiphop: d.immersiveWidth = 35; d.immersiveAmbience = 0.8
        case .rock: d.immersiveWidth = 55; d.immersiveAmbience = 0.9
        case .pop: d.immersiveWidth = 45; d.immersiveAmbience = 1.0
        case .acoustic: d.immersiveWidth = 40; d.immersiveAmbience = 1.1
        case .jazz: d.immersiveWidth = 50; d.immersiveAmbience = 1.15
        case .classical: d.immersiveWidth = 65; d.immersiveAmbience = 1.4
        case .ambient: d.immersiveWidth = 70; d.immersiveAmbience = 1.6
        }
        var heard = [style.rawValue]
        if f.tempoBPM > 0 && f.beatStrength > 0.2 { heard.append("\(Int(f.tempoBPM.rounded())) BPM") }
        heard.append(energy > 0.66 ? "high energy" : (energy > 0.33 ? "medium energy" : "calm"))
        if (q["rap"] ?? 0) > 0.3 { heard.append("rap") } else if (q["vocals"] ?? 0) > 0.3 { heard.append("vocals") }
        d.summary = heard.joined(separator: " · ")
        var acts = ["\(name) EQ"]
        if bassAdjust != 0 { acts.append(String(format: "bass %+.1f dB", bassAdjust)) }
        switch d.spatial {
        case 1: acts.append(String(format: "8D synced to the beat (a turn every %.1f s)", turn))
        case 2: acts.append(String(format: "Immersive, ambience %.0f%%", d.immersiveAmbience * 100))
        default: acts.append("spatial off for clear speech")
        }
        d.actions = acts.joined(separator: " · ")
        return d
    }

    /// Keeps the chosen style steady: a new style must lead for `hold` seconds.
    public struct Stabilizer {
        public private(set) var current: Style?
        private var challenger: Style?
        private var challengerSince = 0.0
        public var hold: Double
        public init(hold: Double = 8) { self.hold = hold }

        public mutating func update(_ scores: [Style: Double], time: Double) -> Style {
            let best = scores.max { $0.value < $1.value }!.key
            guard let cur = current else { current = best; return best }
            if best == cur || (scores[best]! - scores[cur]!) < 0.15 { challenger = nil; return cur }
            if challenger != best { challenger = best; challengerSince = time }
            if time - challengerSince >= hold { current = best; challenger = nil }
            return current!
        }
    }
}
