// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Accelerate
import CoreAudio
import Foundation

/// Automatic sync and balance. Each speaker in turn plays a short sweep;
/// the Mac's microphone records everything on the same clock. Matching the
/// recording against the sweep gives each speaker's arrival time (its total
/// delay, Bluetooth included) and how loud it is at the microphone.
public enum Calibration {
    public static let sweepSeconds = 0.2
    public static let spacingSeconds = 1.0     // time between sweeps
    public static let leadInSeconds = 1.0      // lets Bluetooth links settle
    public static let searchSeconds = 0.7      // longest delay we look for
    public static let level: Float = 0.3       // sweep amplitude (about -10 dBFS)

    /// Logarithmic sweep 150 Hz to 12 kHz with soft edges.
    public static func sweep(sampleRate: Double) -> [Float] {
        let n = Int(sweepSeconds * sampleRate)
        let f0 = 150.0, f1 = min(12000.0, sampleRate * 0.45), T = sweepSeconds
        let k = log(f1 / f0)
        let fade = Int(0.01 * sampleRate)
        return (0..<n).map { i in
            let t = Double(i) / sampleRate
            let phase = 2 * Double.pi * f0 * T / k * (exp(t / T * k) - 1)
            var w = 1.0
            if i < fade { w = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fade)) }
            if i >= n - fade { w = 0.5 - 0.5 * cos(Double.pi * Double(n - 1 - i) / Double(fade)) }
            return Float(sin(phase) * w)
        }
    }

    /// Two rounds for small setups (more reliable), one round for big ones (faster).
    public static func rounds(for speakers: Int) -> Int { speakers <= 6 ? 2 : 1 }

    public static func estimatedSeconds(speakers: Int) -> Double {
        leadInSeconds + Double(speakers * rounds(for: speakers)) * spacingSeconds + 0.5
    }

    public struct Measurement: Equatable {
        public let slot: Int
        public let heard: Bool
        /// Arrival time after the sweep was sent, in ms. Includes a constant
        /// microphone offset that is the same for every speaker.
        public let latencyMs: Double
        /// Loudness at the microphone relative to what was sent, in dB.
        public let levelDB: Double
        /// How much the delay varied between rounds (Bluetooth jitter), in ms.
        public let spreadMs: Double
        /// Peak-to-noise ratio of the match. Below ~20 means "not heard".
        public let confidence: Double

        public init(slot: Int, heard: Bool, latencyMs: Double, levelDB: Double, spreadMs: Double, confidence: Double) {
            self.slot = slot; self.heard = heard; self.latencyMs = latencyMs
            self.levelDB = levelDB; self.spreadMs = spreadMs; self.confidence = confidence
        }
    }

    /// Finds each speaker's sweep in the recording.
    public static func analyze(recording: [Float], sweep: [Float], slots: [Int], starts: [Int],
                               slotCount: Int, sampleRate: Double) -> [Measurement] {
        let p = sweep.count
        let w = Int(searchSeconds * sampleRate)
        let energy = sweep.reduce(0) { $0 + Double($1) * Double($1) }
        var corr = [Float](repeating: 0, count: w)
        var perSlot = [[(lat: Double, level: Double, conf: Double)]](repeating: [], count: slotCount)

        for (k, start) in starts.enumerated() {
            guard start + w + p - 1 <= recording.count else { continue }
            recording.withUnsafeBufferPointer { rec in
                sweep.withUnsafeBufferPointer { sw in
                    vDSP_conv(rec.baseAddress! + start, 1, sw.baseAddress!, 1, &corr, 1, vDSP_Length(w), vDSP_Length(p))
                }
            }
            var mags = corr.map { abs($0) }
            var peakValue: Float = 0
            vDSP_maxv(mags, 1, &peakValue, vDSP_Length(w))
            // Direct sound arrives first: take the earliest strong peak, so a
            // loud wall reflection does not win.
            let first = mags.firstIndex { $0 >= 0.5 * peakValue } ?? 0
            var best = first
            for i in first..<min(first + 64, w) where mags[i] > mags[best] { best = i }
            // Sub-sample refinement (parabolic).
            var lat = Double(best)
            if best > 0, best < w - 1 {
                let a = Double(mags[best - 1]), b = Double(mags[best]), c = Double(mags[best + 1])
                let d = a - 2 * b + c
                if d != 0 { lat += 0.5 * (a - c) / d }
            }
            let strided = stride(from: 0, to: w, by: 16).map { mags[$0] }.sorted()
            mags.removeAll()
            let noise = Double(strided[strided.count / 2]) + 1e-12
            let conf = Double(peakValue) / noise
            let gain = Double(corr[best]) / energy / Double(level)
            perSlot[slots[k]].append((lat, 20 * log10(max(abs(gain), 1e-9)), conf))
        }

        return (0..<slotCount).map { s in
            // Bluetooth speakers can swallow a sweep (e.g. the first after silence):
            // keep only the clean rounds, and require at least one.
            let rows = perSlot[s].filter { $0.conf >= 20 }
            guard !rows.isEmpty else {
                return Measurement(slot: s, heard: false, latencyMs: 0, levelDB: -120, spreadMs: 0,
                                   confidence: perSlot[s].map(\.conf).max() ?? 0)
            }
            let lats = rows.map(\.lat).sorted()
            let median = lats.count % 2 == 1 ? lats[lats.count / 2] : (lats[lats.count / 2 - 1] + lats[lats.count / 2]) / 2
            return Measurement(slot: s, heard: true,
                               latencyMs: median / sampleRate * 1000,
                               levelDB: rows.map(\.level).reduce(0, +) / Double(rows.count),
                               spreadMs: (lats.last! - lats.first!) / sampleRate * 1000,
                               confidence: rows.map(\.conf).min()!)
        }
    }

    public struct Adjustment: Equatable {
        public let delayMs: Double
        public let gainDB: Double
    }

    /// Turns measurements into settings: delay every speaker to match the
    /// slowest one, and level speakers of the same role to the group median
    /// (cut up to 12 dB, boost up to 6 dB). Unheard speakers get nil.
    public static func plan(_ measurements: [Measurement], roles: [SpeakerRole]) -> [Adjustment?] {
        let heard = measurements.filter(\.heard)
        guard let slowest = heard.map(\.latencyMs).max() else { return measurements.map { _ in nil } }
        var targets: [SpeakerRole: Double] = [:]
        for role in SpeakerRole.allCases {
            let levels = heard.filter { roles[$0.slot] == role }.map(\.levelDB).sorted()
            if !levels.isEmpty { targets[role] = levels[levels.count / 2] }
        }
        return measurements.map { m in
            guard m.heard, let target = targets[roles[m.slot]] else { return nil }
            return Adjustment(delayMs: ((slowest - m.latencyMs) * 10).rounded() / 10,
                              gainDB: (min(max(target - m.levelDB, -12), 6) * 10).rounded() / 10)
        }
    }
}

/// Runs inside the calibration aggregate's IOProc: plays the sweep on one
/// speaker at a time and records the microphone. Real-time safe.
public final class CalibrationRunner {
    public let sampleRate: Double
    public let slotCount: Int
    public let sweep: [Float]
    public let slots: [Int]     // which speaker plays the k-th sweep
    public let starts: [Int]    // when (frame index) the k-th sweep starts
    public let totalFrames: Int
    private let micInput: Range<Int>
    private let outRanges: [Range<Int>]
    private let spacing: Int
    private let lead: Int
    private let recording: UnsafeMutablePointer<Float>
    private let outPtr: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let outChannels: UnsafeMutablePointer<Int>
    public private(set) var position = 0
    public private(set) var micPeak: Float = 0

    public init(sampleRate: Double, micInput: Range<Int>, outputs: [Range<Int>]) {
        self.sampleRate = sampleRate
        self.micInput = micInput
        outRanges = outputs
        slotCount = outputs.count
        sweep = Calibration.sweep(sampleRate: sampleRate)
        spacing = Int(Calibration.spacingSeconds * sampleRate)
        lead = Int(Calibration.leadInSeconds * sampleRate)
        var sl: [Int] = []
        for _ in 0..<Calibration.rounds(for: slotCount) { sl += Array(0..<slotCount) }
        slots = sl
        starts = sl.indices.map { Int(Calibration.leadInSeconds * sampleRate) + $0 * Int(Calibration.spacingSeconds * sampleRate) }
        totalFrames = lead + sl.count * spacing + Int(0.5 * sampleRate)
        recording = .allocate(capacity: totalFrames)
        recording.initialize(repeating: 0, count: totalFrames)
        let n = max(slotCount, 1)
        outPtr = .allocate(capacity: n); outPtr.initialize(repeating: nil, count: n)
        outChannels = .allocate(capacity: n); outChannels.initialize(repeating: 0, count: n)
    }

    deinit { recording.deallocate(); outPtr.deallocate(); outChannels.deallocate() }

    public var isFinished: Bool { position >= totalFrames }
    public var progress: Double { min(Double(position) / Double(totalFrames), 1) }

    /// The speaker currently playing its sweep, if any.
    public var currentSlot: Int? {
        let g = position - lead
        guard g >= 0 else { return nil }
        let k = g / spacing
        return k < slots.count ? slots[k] : nil
    }

    public func recordedSamples() -> [Float] { Array(UnsafeBufferPointer(start: recording, count: totalFrames)) }

    public func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        for b in outList { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }

        var frames = Int.max
        var mic: UnsafePointer<Float>?, micStride = 1
        if let idx = micInput.first, idx < inList.count, let d = inList[idx].mData {
            micStride = max(Int(inList[idx].mNumberChannels), 1)
            mic = UnsafePointer(d.assumingMemoryBound(to: Float.self))
            frames = min(frames, Int(inList[idx].mDataByteSize) / (4 * micStride))
        }
        for s in 0..<slotCount {
            outPtr[s] = nil
            guard let idx = outRanges[s].first, idx < outList.count, let d = outList[idx].mData else { continue }
            let ch = max(Int(outList[idx].mNumberChannels), 1)
            outPtr[s] = d.assumingMemoryBound(to: Float.self)
            outChannels[s] = ch
            frames = min(frames, Int(outList[idx].mDataByteSize) / (4 * ch))
        }
        guard frames != Int.max, frames > 0 else { return }

        let sweepLength = sweep.count
        var pk: Float = 0
        for i in 0..<frames {
            let g = position + i
            guard g < totalFrames else { break }
            if let mic {
                let v = mic[i * micStride]
                recording[g] = v
                pk = max(pk, abs(v))
            }
            let rel = g - lead
            guard rel >= 0 else { continue }
            let k = rel / spacing, offset = rel - k * spacing
            guard k < slots.count, offset < sweepLength, let out = outPtr[slots[k]] else { continue }
            let v = sweep[offset] * Calibration.level
            let ch = outChannels[slots[k]]
            if ch == 1 { out[i] = v } else { out[i * ch] = v; out[i * ch + 1] = v }
        }
        micPeak = max(pk, micPeak * 0.9)
        position += frames
    }
}
