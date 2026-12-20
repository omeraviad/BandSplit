// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Accelerate
import Foundation

/// Immersive surround: turns stereo into a signal for every speaker.
///
/// Frequency-domain primary/ambient decomposition (after Avendano & Jot,
/// "A frequency-domain approach to multichannel upmix", JAES 2004, and the
/// PCA formulation of Goodwin & Jot 2007): in each STFT bin, the 2×2
/// covariance of L and R splits the sound into a *direct* part (correlated)
/// and an *ambient* part (uncorrelated: reverb, room, width). The direct part is
/// placed at the direction implied by the L/R level difference, using
/// pairwise constant-power panning over the real speaker layout (2-D VBAP).
/// The ambient part is decorrelated per speaker and spread around the
/// listener, weighted towards the sides and rear.
///
/// Streaming WOLA, 1024-point FFT, hop 256, sqrt-Hann windows. Latency is
/// exactly `latency` samples. Real-time safe after init.
public final class Upmixer {
    public static let fftSize = 1024
    public let latency = Upmixer.fftSize
    private let n = Upmixer.fftSize
    private let hop = Upmixer.fftSize / 4
    private let half = Upmixer.fftSize / 2
    private let log2n = vDSP_Length(10)
    public let slots: Int

    private let fft: FFTSetup
    private let window: UnsafeMutablePointer<Float>
    private let inL: UnsafeMutablePointer<Float>, inR: UnsafeMutablePointer<Float>
    private var inPos = 0
    private var hopCount = 0
    private let frame: UnsafeMutablePointer<Float>
    private let lRe: UnsafeMutablePointer<Float>, lIm: UnsafeMutablePointer<Float>
    private let rRe: UnsafeMutablePointer<Float>, rIm: UnsafeMutablePointer<Float>
    private let oRe: UnsafeMutablePointer<Float>, oIm: UnsafeMutablePointer<Float>
    private let out: UnsafeMutablePointer<Float>       // [slot][n] overlap-add queues
    private var outPos = 0

    // Smoothed per-bin statistics.
    private let pLL: UnsafeMutablePointer<Float>, pRR: UnsafeMutablePointer<Float>
    private let pLRre: UnsafeMutablePointer<Float>, pLRim: UnsafeMutablePointer<Float>
    private let smoothing: Float = 0.95

    // Layout: per-speaker angle, participation, panning table, ambience weights.
    private let angles: UnsafeMutablePointer<Double>
    private let active: UnsafeMutablePointer<Bool>
    private let panTable: UnsafeMutablePointer<Float>  // [degree 0..359][slot]
    private let ambL: UnsafeMutablePointer<Float>, ambR: UnsafeMutablePointer<Float>
    private let ambQueueL: UnsafeMutablePointer<Float>, ambQueueR: UnsafeMutablePointer<Float>
    private let aLRe: UnsafeMutablePointer<Float>, aLIm: UnsafeMutablePointer<Float>
    private let aRRe: UnsafeMutablePointer<Float>, aRIm: UnsafeMutablePointer<Float>
    // Per-speaker decorrelators: 3 Schroeder allpasses with distinct prime delays.
    private static let apStages = 3, apSize = 2048
    private let apBuf: UnsafeMutablePointer<Float>            // [slot][stage][apSize]
    private let apDelay: UnsafeMutablePointer<Int>            // [slot][stage]
    private var apPos = 0
    private let apGain: Float = 0.5
    private var layoutDirty = true
    private let sortAngle: UnsafeMutablePointer<Double>, sortSlot: UnsafeMutablePointer<Int>   // preallocated

    /// Half-width of the front stage the direct sound is spread over (degrees).
    public var stageWidth: Double = 45
    /// How loud the surrounding ambience is (1 = energy preserving).
    public var ambience: Float = 1

    public init(slots: Int) {
        self.slots = max(slots, 1)
        let s = self.slots
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        func buf(_ count: Int, _ v: Float = 0) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: count); p.initialize(repeating: v, count: count); return p
        }
        window = buf(n)
        for i in 0..<n { window[i] = Float(sqrt(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n)))) }
        inL = buf(n); inR = buf(n); frame = buf(n)
        lRe = buf(half); lIm = buf(half); rRe = buf(half); rIm = buf(half); oRe = buf(half); oIm = buf(half)
        out = buf(s * n)
        pLL = buf(half + 1, 1e-9); pRR = buf(half + 1, 1e-9); pLRre = buf(half + 1, 1e-9); pLRim = buf(half + 1)
        angles = .allocate(capacity: s); angles.initialize(repeating: 0, count: s)
        active = .allocate(capacity: s); active.initialize(repeating: false, count: s)
        panTable = buf(360 * s)
        ambL = buf(s); ambR = buf(s)
        sortAngle = .allocate(capacity: s); sortAngle.initialize(repeating: 0, count: s)
        sortSlot = .allocate(capacity: s); sortSlot.initialize(repeating: 0, count: s)
        ambQueueL = buf(n); ambQueueR = buf(n)
        aLRe = buf(half); aLIm = buf(half); aRRe = buf(half); aRIm = buf(half)
        apBuf = buf(s * Self.apStages * Self.apSize)
        apDelay = .allocate(capacity: s * Self.apStages)
        let primes = [127, 179, 233, 283, 337, 389, 443, 499, 557, 613, 673, 733, 787, 853, 907, 967,
                      1031, 1093, 1153, 1213, 1277, 1327, 1399, 1451, 1511, 1567, 1619, 1693, 1747, 1801]
        for slot in 0..<s {
            for st in 0..<Self.apStages {
                apDelay[slot * Self.apStages + st] = primes[(slot * 7 + st * 11) % primes.count]
            }
        }
    }

    deinit {
        vDSP_destroy_fftsetup(fft)
        [window, inL, inR, frame, lRe, lIm, rRe, rIm, oRe, oIm, out, pLL, pRR, pLRre, pLRim, panTable, ambL, ambR,
         ambQueueL, ambQueueR, aLRe, aLIm, aRRe, aRIm, apBuf].forEach { $0.deallocate() }
        angles.deallocate(); active.deallocate(); apDelay.deallocate(); sortAngle.deallocate(); sortSlot.deallocate()
    }

    /// Set which speakers take part and where they are (clockwise from front).
    /// Cheap if nothing changed.
    public func setLayout(slot: Int, angleDeg: Double, active isActive: Bool) {
        guard slot < slots else { return }
        if angles[slot] != angleDeg || active[slot] != isActive {
            angles[slot] = angleDeg; active[slot] = isActive; layoutDirty = true
        }
    }

    /// Feed one stereo sample and receive one sample per speaker in `dst`
    /// (the output is the input from exactly `latency` samples earlier).
    @inline(__always)
    public func process(_ l: Float, _ r: Float, into dst: UnsafeMutablePointer<Float>) {
        let ambLs = ambQueueL[outPos] * ambience, ambRs = ambQueueR[outPos] * ambience
        for s in 0..<slots {
            var x = ambL[s] * ambLs + ambR[s] * ambRs
            if x != 0 || active[s] {
                for st in 0..<Self.apStages {
                    let line = apBuf + (s * Self.apStages + st) * Self.apSize
                    let d = apDelay[s * Self.apStages + st]
                    let delayed = line[(apPos - d) & (Self.apSize - 1)]
                    let v = x + apGain * delayed           // Schroeder allpass
                    line[apPos] = v
                    x = delayed - apGain * v
                }
            }
            dst[s] = out[s * n + outPos] + x
        }
        apPos = (apPos + 1) & (Self.apSize - 1)
        outPos += 1
        inL[inPos] = l; inR[inPos] = r
        inPos = (inPos + 1) & (n - 1)
        hopCount += 1
        if hopCount == hop {
            hopCount = 0
            processFrame()   // shifts the queues by one hop and resets outPos
        }
    }

    private func rebuildLayout() {
        layoutDirty = false
        // Active speakers sorted by angle (insertion sort into preallocated storage).
        var count = 0
        for s in 0..<slots where active[s] {
            let a = (angles[s].truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            var i = count
            while i > 0 && sortAngle[i - 1] > a { sortAngle[i] = sortAngle[i - 1]; sortSlot[i] = sortSlot[i - 1]; i -= 1 }
            sortAngle[i] = a; sortSlot[i] = s
            count += 1
        }
        for i in 0..<(360 * slots) { panTable[i] = 0 }
        if count == 1 {
            for d in 0..<360 { panTable[d * slots + sortSlot[0]] = 1 }
        } else if count >= 2 {
            for d in 0..<360 {
                let th = Double(d)
                // Find the adjacent pair (a, b) going clockwise that encloses th.
                var a = count - 1, b = 0
                for i in 0..<count where sortAngle[i] <= th { a = i; b = (i + 1) % count }
                let pa = sortAngle[a]
                var span = sortAngle[b] - pa; if span <= 0 { span += 360 }
                var off = th - pa; if off < 0 { off += 360 }
                let t = min(max(off / span, 0), 1)
                panTable[d * slots + sortSlot[a]] = Float(cos(t * Double.pi / 2))
                panTable[d * slots + sortSlot[b]] += Float(sin(t * Double.pi / 2))
            }
        }
        // Ambience: left ambience to the left half, right to the right half,
        // louder towards the sides and rear; normalised to keep its energy.
        var sumL: Float = 0, sumR: Float = 0
        for s in 0..<slots {
            guard active[s] else { ambL[s] = 0; ambR[s] = 0; continue }
            let a = angles[s] * Double.pi / 180
            let rear = Float(0.35 + 0.65 * (1 - cos(a)) / 2)
            let side = Float(sin(a))
            ambL[s] = rear * sqrt(max((1 - side) / 2, 0))
            ambR[s] = rear * sqrt(max((1 + side) / 2, 0))
            sumL += ambL[s] * ambL[s]; sumR += ambR[s] * ambR[s]
        }
        let kL = sumL > 1e-9 ? 1 / sqrt(sumL) : 0, kR = sumR > 1e-9 ? 1 / sqrt(sumR) : 0
        for s in 0..<slots { ambL[s] *= kL; ambR[s] *= kR }
    }

    private func processFrame() {
        if layoutDirty { rebuildLayout() }
        // Shift the overlap-add queues by one hop.
        for s in 0..<slots {
            let q = out + s * n
            memmove(q, q + hop, (n - hop) * MemoryLayout<Float>.size)
            (q + n - hop).initialize(repeating: 0, count: hop)
        }
        memmove(ambQueueL, ambQueueL + hop, (n - hop) * MemoryLayout<Float>.size)
        (ambQueueL + n - hop).initialize(repeating: 0, count: hop)
        memmove(ambQueueR, ambQueueR + hop, (n - hop) * MemoryLayout<Float>.size)
        (ambQueueR + n - hop).initialize(repeating: 0, count: hop)
        outPos = 0

        analyze(inL, re: lRe, im: lIm)
        analyze(inR, re: rRe, im: rIm)

        let a = smoothing, b = 1 - smoothing
        let width = stageWidth
        // Update the smoothed per-bin statistics. Bin 0 packs DC (re) and
        // Nyquist (im); it is sent to the front centre.
        for k in 1..<half {
            let lr = lRe[k], li = lIm[k], rr = rRe[k], ri = rIm[k]
            let eL = lr * lr + li * li, eR = rr * rr + ri * ri
            pLL[k] = a * pLL[k] + b * eL
            pRR[k] = a * pRR[k] + b * eR
            pLRre[k] = a * pLRre[k] + b * (lr * rr + li * ri)
            pLRim[k] = a * pLRim[k] + b * (li * rr - lr * ri)
        }
        // Ambience (energy-preserving share of each channel), synthesised once.
        for k in 1..<half {
            let total = pLL[k] + pRR[k]
            let diff = 0.5 * (pLL[k] - pRR[k])
            let crossSq = pLRre[k] * pLRre[k] + pLRim[k] * pLRim[k]
            let lambda2 = max(0.5 * total - sqrt(diff * diff + crossSq), 0)
            let gA = sqrt(min(2 * lambda2 / (total + 1e-20), 1))
            aLRe[k] = gA * lRe[k]; aLIm[k] = gA * lIm[k]
            aRRe[k] = gA * rRe[k]; aRIm[k] = gA * rIm[k]
        }
        aLRe[0] = 0; aLIm[0] = 0; aRRe[0] = 0; aRIm[0] = 0
        memcpy(oRe, aLRe, half * 4); memcpy(oIm, aLIm, half * 4); synthesize(into: ambQueueL)
        memcpy(oRe, aRRe, half * 4); memcpy(oIm, aRIm, half * 4); synthesize(into: ambQueueR)

        // Direct sound, panned per bin onto the speaker layout.
        for s in 0..<slots {
            guard active[s] else { continue }
            let g0 = panTable[s]
            oRe[0] = g0 * 0.5 * (lRe[0] + rRe[0])
            oIm[0] = g0 * 0.5 * (lIm[0] + rIm[0])
            for k in 1..<half {
                let lr = lRe[k], li = lIm[k], rr = rRe[k], ri = rIm[k]
                // PCA model: L = a·P + A_L, R = b·P + A_R, ambience uncorrelated
                // and equal in both channels. The smaller eigenvalue of the 2×2
                // covariance is the ambient power per channel. A hard-panned
                // source (silent other channel) is correctly direct sound.
                let total = pLL[k] + pRR[k]
                let diff = 0.5 * (pLL[k] - pRR[k])
                let crossSq = pLRre[k] * pLRre[k] + pLRim[k] * pLRim[k]
                let lambda2 = max(0.5 * total - sqrt(diff * diff + crossSq), 0)
                let gP = sqrt(1 - min(2 * lambda2 / (total + 1e-20), 1))
                // Direct part: magnitude of both channels, phase of their sum.
                let sr = lr + rr, si = li + ri
                let sumMag = sqrt(sr * sr + si * si)
                let mag = sqrt(lr * lr + li * li + rr * rr + ri * ri)
                var ur: Float, ui: Float
                if sumMag > 1e-12 { ur = sr / sumMag; ui = si / sumMag }
                else { let lm = sqrt(lr * lr + li * li) + 1e-20; ur = lr / lm; ui = li / lm }
                // Direction from the level difference of the direct part.
                let psi = min(max((pLL[k] - pRR[k]) / (total - 2 * lambda2 + 1e-20), -1), 1)
                var deg = Int((-Double(psi) * width).rounded())
                if deg < 0 { deg += 360 }
                let g = gP * mag * panTable[(deg % 360) * slots + s]
                oRe[k] = g * ur
                oIm[k] = g * ui
            }
            synthesize(into: out + s * n)
        }
    }

    private func analyze(_ src: UnsafeMutablePointer<Float>, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        // Oldest sample first, windowed.
        for i in 0..<n { frame[i] = src[(inPos + i) & (n - 1)] * window[i] }
        frame.withMemoryRebound(to: DSPComplex.self, capacity: half) { cplx in
            var split = DSPSplitComplex(realp: re, imagp: im)
            vDSP_ctoz(cplx, 2, &split, 1, vDSP_Length(half))
            vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        }
    }

    private func synthesize(into queue: UnsafeMutablePointer<Float>) {
        var split = DSPSplitComplex(realp: oRe, imagp: oIm)
        vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_INVERSE))
        frame.withMemoryRebound(to: DSPComplex.self, capacity: half) { cplx in
            vDSP_ztoc(&split, 1, cplx, 2, vDSP_Length(half))
        }
        // zrip forward gives 2× and inverse n×; sqrt-Hann² at 75% overlap sums to 2.
        let scale = 1 / (2 * Float(n) * 2)
        for i in 0..<n { queue[i] += frame[i] * window[i] * scale }
    }
}
