// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import CoreAudio
import Foundation
import os

public enum SpeakerRole: String, Codable, CaseIterable {
    case full, bass, treble
}

/// Per-speaker settings.
public struct SpeakerParams: Equatable, Codable {
    public var enabled = true
    public var role: SpeakerRole = .full
    public var gainDB = 0.0
    public var delayMs = 0.0
    public var invert = false
    /// Where the speaker sits around you, clockwise from the front (degrees). Used by 8D.
    public var angleDeg = 0.0
    /// This speaker's own EQ.
    public var eq = EQGains()

    public init() {}

    // Tolerant decoding: settings saved by older versions still load.
    enum CodingKeys: String, CodingKey { case enabled, role, gainDB, delayMs, invert, angleDeg, eq }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SpeakerParams.init()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        role = try c.decodeIfPresent(SpeakerRole.self, forKey: .role) ?? d.role
        gainDB = try c.decodeIfPresent(Double.self, forKey: .gainDB) ?? d.gainDB
        delayMs = try c.decodeIfPresent(Double.self, forKey: .delayMs) ?? d.delayMs
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? d.invert
        angleDeg = try c.decodeIfPresent(Double.self, forKey: .angleDeg) ?? d.angleDeg
        eq = try c.decodeIfPresent(EQGains.self, forKey: .eq) ?? d.eq
    }
}

/// Settings shared by all speakers.
public struct MixParams: Equatable, Codable {
    public var crossoverHz = 150.0
    public var masterGainDB = -10.0
    public var monoBass = true
    /// 8D: the music (above the crossover) travels around the room from speaker to speaker.
    public var motion8D = false
    public var rotationSeconds = 12.0
    /// 0 = still, 1 = the sound sits fully on whichever speakers it is passing.
    public var motionDepth = 1.0
    /// Click once a second on every speaker, unfiltered, to check sync by ear.
    public var syncTest = false
    /// Master EQ, applied before the crossover.
    public var eq = EQGains()
    /// Immersive surround: direct sound in front, ambience all around (see Upmixer).
    public var immersive = false
    /// Half-width of the front stage for the direct sound (degrees).
    public var immersiveWidth = 45.0
    /// Ambience level around you (1 = natural).
    public var immersiveAmbience = 1.0

    public init() {}

    enum CodingKeys: String, CodingKey { case crossoverHz, masterGainDB, monoBass, motion8D, rotationSeconds, motionDepth, syncTest, eq, immersive, immersiveWidth, immersiveAmbience }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MixParams.init()
        crossoverHz = try c.decodeIfPresent(Double.self, forKey: .crossoverHz) ?? d.crossoverHz
        masterGainDB = try c.decodeIfPresent(Double.self, forKey: .masterGainDB) ?? d.masterGainDB
        monoBass = try c.decodeIfPresent(Bool.self, forKey: .monoBass) ?? d.monoBass
        motion8D = try c.decodeIfPresent(Bool.self, forKey: .motion8D) ?? d.motion8D
        rotationSeconds = try c.decodeIfPresent(Double.self, forKey: .rotationSeconds) ?? d.rotationSeconds
        motionDepth = try c.decodeIfPresent(Double.self, forKey: .motionDepth) ?? d.motionDepth
        syncTest = try c.decodeIfPresent(Bool.self, forKey: .syncTest) ?? d.syncTest
        eq = try c.decodeIfPresent(EQGains.self, forKey: .eq) ?? d.eq
        immersive = try c.decodeIfPresent(Bool.self, forKey: .immersive) ?? d.immersive
        immersiveWidth = try c.decodeIfPresent(Double.self, forKey: .immersiveWidth) ?? d.immersiveWidth
        immersiveAmbience = try c.decodeIfPresent(Double.self, forKey: .immersiveAmbience) ?? d.immersiveAmbience
    }
}

/// Delay storage for many channels in one preallocated block.
final class MultiDelay {
    private let buffer: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let mask: Int
    private var writeIndex = 0

    init(lines: Int, maxSamples: Int) {
        var cap = 1
        while cap < maxSamples + 1 { cap <<= 1 }
        capacity = cap
        mask = cap - 1
        buffer = .allocate(capacity: cap * max(lines, 1))
        buffer.initialize(repeating: 0, count: cap * max(lines, 1))
    }

    deinit { buffer.deallocate() }

    var maxDelay: Int { mask }

    @inline(__always)
    func push(_ line: Int, _ x: Float, delay: Int) -> Float {
        let base = line * capacity
        buffer[base + writeIndex] = x
        return buffer[base + ((writeIndex - delay) & mask)]
    }

    /// Fractional delay (linear interpolation), for smoothly gliding delays.
    @inline(__always)
    func push(_ line: Int, _ x: Float, delay: Double) -> Float {
        let base = line * capacity
        buffer[base + writeIndex] = x
        let whole = Int(delay)
        let frac = Float(delay - Double(whole))
        let a = buffer[base + ((writeIndex - whole) & mask)]
        if frac == 0 { return a }
        let b = buffer[base + ((writeIndex - whole - 1) & mask)]
        return a + (b - a) * frac
    }

    @inline(__always)
    func advance() { writeIndex = (writeIndex + 1) & mask }
}

/// Plays one stereo source on any number of speakers. Each speaker gets a
/// band (full, bass below the crossover, treble above it), gain, polarity
/// and its own delay; 8D mode moves the treble around the speakers by angle
/// with constant total power. Real-time safe: all storage is preallocated,
/// and settings are handed over with a try-lock.
public final class MultiProcessor {
    public let sampleRate: Double
    public let slotCount: Int
    private let tapInput: Range<Int>
    private let outRanges: [Range<Int>]

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var pendingMix: MixParams
    private var activeMix: MixParams
    private let pendingSpk: UnsafeMutablePointer<SpeakerParams>
    private let activeSpk: UnsafeMutablePointer<SpeakerParams>

    private var lpL = LR4(), lpR = LR4(), hpL = LR4(), hpR = LR4()
    private var configuredHz = -1.0
    private let delay: MultiDelay
    private let gainCur: UnsafeMutablePointer<Float>, gainTarget: UnsafeMutablePointer<Float>
    private let panCur: UnsafeMutablePointer<Float>, panTarget: UnsafeMutablePointer<Float>
    private let panRaw: UnsafeMutablePointer<Double>
    private let delaySamples: UnsafeMutablePointer<Int>
    private let delayCur: UnsafeMutablePointer<Double>
    private let masterEQ: GraphicEQ
    private let speakerEQ: [GraphicEQ]
    private let upmixer: Upmixer
    private let upOut: UnsafeMutablePointer<Float>
    private let lowAlignL: DelayLine, lowAlignR: DelayLine   // keep bass in step with the upmixer
    private let peaks: UnsafeMutablePointer<Float>
    private let outPtr: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let outChannels: UnsafeMutablePointer<Int>
    private let smooth: Float

    private var phase = 0.0
    private var clickPhase = 0
    private let meter: SpectrumMeter

    /// The incoming music, for the auto-mode analysis thread.
    public let ring = AnalysisRing()
    public private(set) var peakIn: Float = 0
    public private(set) var renderCount = 0
    /// Current 8D position, 0..1 of a full turn clockwise from the front.
    public var motionPhase: Double { phase }

    public init(sampleRate: Double, tapInput: Range<Int>, outputs: [Range<Int>],
                mix: MixParams, speakers: [SpeakerParams], maxDelaySeconds: Double = 1.0) {
        precondition(outputs.count == speakers.count)
        self.sampleRate = sampleRate
        self.tapInput = tapInput
        self.outRanges = outputs
        slotCount = outputs.count
        let n = max(slotCount, 1)

        lock = .allocate(capacity: 1); lock.initialize(to: os_unfair_lock())
        pendingMix = mix; activeMix = mix
        pendingSpk = .allocate(capacity: n); pendingSpk.initialize(repeating: SpeakerParams(), count: n)
        activeSpk = .allocate(capacity: n); activeSpk.initialize(repeating: SpeakerParams(), count: n)
        for (i, s) in speakers.enumerated() { pendingSpk[i] = s; activeSpk[i] = s }

        delay = MultiDelay(lines: 2 * n, maxSamples: Int(sampleRate * maxDelaySeconds))
        func floats(_ v: Float) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: n); p.initialize(repeating: v, count: n); return p
        }
        gainCur = floats(0); gainTarget = floats(0); panCur = floats(1); panTarget = floats(1); peaks = floats(0)
        panRaw = .allocate(capacity: n); panRaw.initialize(repeating: 0, count: n)
        delaySamples = .allocate(capacity: n); delaySamples.initialize(repeating: 0, count: n)
        delayCur = .allocate(capacity: n); delayCur.initialize(repeating: 0, count: n)
        masterEQ = GraphicEQ(sampleRate: sampleRate)
        speakerEQ = (0..<n).map { _ in GraphicEQ(sampleRate: sampleRate) }
        upmixer = Upmixer(slots: n)
        upOut = .allocate(capacity: n); upOut.initialize(repeating: 0, count: n)
        lowAlignL = DelayLine(maxSamples: Upmixer.fftSize + 8); lowAlignR = DelayLine(maxSamples: Upmixer.fftSize + 8)
        outPtr = .allocate(capacity: n); outPtr.initialize(repeating: nil, count: n)
        outChannels = .allocate(capacity: n); outChannels.initialize(repeating: 0, count: n)
        smooth = Float(1 - exp(-1 / (0.02 * sampleRate)))
        meter = SpectrumMeter(sampleRate: sampleRate)

        applySettings(force: true)
        updatePan(frames: 0)
        for s in 0..<slotCount { gainCur[s] = gainTarget[s]; panCur[s] = panTarget[s]; delayCur[s] = Double(delaySamples[s]) }
    }

    deinit {
        lock.deinitialize(count: 1); lock.deallocate()
        pendingSpk.deallocate(); activeSpk.deallocate()
        gainCur.deallocate(); gainTarget.deallocate(); panCur.deallocate(); panTarget.deallocate()
        panRaw.deallocate(); delaySamples.deallocate(); delayCur.deallocate(); peaks.deallocate(); upOut.deallocate()
        outPtr.deallocate(); outChannels.deallocate()
    }

    /// Called from the UI thread. `speakers` must have `slotCount` entries.
    public func setParams(mix: MixParams, speakers: [SpeakerParams]) {
        os_unfair_lock_lock(lock)
        pendingMix = mix
        for i in 0..<min(slotCount, speakers.count) { pendingSpk[i] = speakers[i] }
        os_unfair_lock_unlock(lock)
    }

    public func peak(_ slot: Int) -> Float { slot < slotCount ? peaks[slot] : 0 }

    /// 16 band levels of the music, low to high (for the visualizer).
    public func spectrum() -> [Float] { meter.levels() }

    private func applySettings(force: Bool = false) {
        if os_unfair_lock_trylock(lock) {
            activeMix = pendingMix
            for i in 0..<slotCount { activeSpk[i] = pendingSpk[i] }
            os_unfair_lock_unlock(lock)
        } else if !force {
            return
        }
        if activeMix.crossoverHz != configuredHz {
            configuredHz = activeMix.crossoverHz
            lpL.configure(lowpass: true, frequency: configuredHz, sampleRate: sampleRate)
            lpR.configure(lowpass: true, frequency: configuredHz, sampleRate: sampleRate)
            hpL.configure(lowpass: false, frequency: configuredHz, sampleRate: sampleRate)
            hpR.configure(lowpass: false, frequency: configuredHz, sampleRate: sampleRate)
        }
        for s in 0..<slotCount {
            let p = activeSpk[s]
            gainTarget[s] = p.enabled ? Float(pow(10, (activeMix.masterGainDB + p.gainDB) / 20)) * (p.invert ? -1 : 1) : 0
            delaySamples[s] = min(max(Int((p.delayMs / 1000 * sampleRate).rounded()), 0), delay.maxDelay - 2)
            speakerEQ[s].set(p.eq)
            upmixer.setLayout(slot: s, angleDeg: p.angleDeg, active: p.enabled && p.role != .bass)
        }
        masterEQ.set(activeMix.eq)
        upmixer.stageWidth = min(max(activeMix.immersiveWidth, 10), 120)
        upmixer.ambience = Float(min(max(activeMix.immersiveAmbience, 0), 2))
    }

    /// Equal-power panning of a virtual source travelling clockwise around
    /// the speakers that carry treble.
    private func updatePan(frames: Int) {
        let mix = activeMix
        guard mix.motion8D, !mix.syncTest, !mix.immersive else {
            for s in 0..<slotCount { panTarget[s] = 1 }
            return
        }
        phase += Double(frames) / (max(mix.rotationSeconds, 0.5) * sampleRate)
        phase -= phase.rounded(.down)
        let phi = 2 * Double.pi * phase
        var sum = 0.0, moving = 0
        for s in 0..<slotCount {
            let p = activeSpk[s]
            guard p.enabled, p.role != .bass else { panRaw[s] = 0; continue }
            let w = (1 + cos(phi - p.angleDeg * Double.pi / 180)) / 2
            panRaw[s] = w * w
            sum += panRaw[s] * panRaw[s]
            moving += 1
        }
        let norm = sum > 1e-12 ? 1 / sum.squareRoot() : (moving > 0 ? 1 / Double(moving).squareRoot() : 0)
        let depth = min(max(mix.motionDepth, 0), 1)
        // Normal mode plays treble at gain 1 on each of the `moving` speakers
        // (total power = moving). Scale so 8D has the same total power, with
        // each speaker capped at +6 dB.
        let loudness = Double(max(moving, 1)).squareRoot()
        for s in 0..<slotCount {
            guard activeSpk[s].enabled, activeSpk[s].role != .bass else { panTarget[s] = 1; continue }  // bass stays put
            let g = min((sum > 1e-12 ? panRaw[s] * norm : norm) * loudness, 2)
            panTarget[s] = Float((1 - depth) + depth * g)
        }
    }

    /// Pan gain targets right now (for tests and the room view).
    public func panGains() -> [Float] { (0..<slotCount).map { panTarget[$0] } }

    /// Aggregate-device IOProc body: tap input (interleaved float) to every speaker.
    public func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        for b in outList { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }

        var srcL: UnsafePointer<Float>?, strideL = 1
        var srcR: UnsafePointer<Float>?, strideR = 1
        var frames = Int.max
        for idx in tapInput where idx < inList.count {
            let b = inList[idx]
            guard let d = b.mData, b.mNumberChannels > 0 else { continue }
            let ch = Int(b.mNumberChannels)
            let p = UnsafePointer(d.assumingMemoryBound(to: Float.self))
            frames = min(frames, Int(b.mDataByteSize) / (4 * ch))
            if srcL == nil {
                srcL = p; strideL = ch
                if ch >= 2 { srcR = p + 1; strideR = ch }
            } else if srcR == nil {
                srcR = p; strideR = ch
            }
        }
        for s in 0..<slotCount {
            outPtr[s] = nil
            guard let idx = outRanges[s].first, idx < outList.count, let d = outList[idx].mData else { continue }
            let ch = max(Int(outList[idx].mNumberChannels), 1)
            outPtr[s] = d.assumingMemoryBound(to: Float.self)
            outChannels[s] = ch
            frames = min(frames, Int(outList[idx].mDataByteSize) / (4 * ch))
        }
        guard let left = srcL, frames != Int.max, frames > 0 else { return }
        let right = srcR ?? left
        if srcR == nil { strideR = strideL }

        applySettings()
        let mix = activeMix
        let test = mix.syncTest
        let immersive = mix.immersive && !test
        let mono = mix.monoBass, motion = mix.motion8D && !test && !immersive
        let clickPeriod = Int(sampleRate), clickLength = Int(sampleRate * 0.004)
        var pkIn: Float = 0
        for s in 0..<slotCount { peaks[s] *= Float(pow(0.5, Double(frames) / (sampleRate * 0.15))) }
        meter.decay(frames: frames)

        var start = 0
        while start < frames {
            let n = min(256, frames - start)
            updatePan(frames: n)
            for i in start..<(start + n) {
                var l = left[i * strideL], r = right[i * strideR]
                pkIn = max(pkIn, abs(l), abs(r))
                meter.process(0.5 * (l + r))
                ring.write(l, r)
                if test {
                    var c: Float = 0
                    if clickPhase < clickLength {
                        let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(clickPhase) / Double(clickLength))
                        c = Float(0.6 * w * sin(2 * Double.pi * 1500 * Double(clickPhase) / sampleRate))
                    }
                    clickPhase += 1
                    if clickPhase >= clickPeriod { clickPhase = 0 }
                    l = c; r = c
                }
                if !test { l = masterEQ.process(l, channel: 0); r = masterEQ.process(r, channel: 1) }
                let lowL = lpL.process(l), lowR = lpR.process(r)
                let highL = hpL.process(l), highR = hpR.process(r)
                let lowM = 0.5 * (lowL + lowR), highM = 0.5 * (highL + highR)
                var bL = mono ? lowM : lowL, bR = mono ? lowM : lowR
                if immersive {
                    upmixer.process(highL, highR, into: upOut)
                    bL = lowAlignL.process(bL, delay: Upmixer.fftSize)
                    bR = lowAlignR.process(bR, delay: Upmixer.fftSize)
                }

                for s in 0..<slotCount {
                    gainCur[s] += (gainTarget[s] - gainCur[s]) * smooth
                    panCur[s] += (panTarget[s] - panCur[s]) * smooth
                    var sL: Float, sR: Float
                    if test {
                        sL = l; sR = r
                    } else {
                        switch activeSpk[s].role {
                        case .bass:
                            sL = bL; sR = bR
                        case .treble:
                            if immersive { sL = upOut[s]; sR = upOut[s] }
                            else if motion { let m = highM * panCur[s]; sL = m; sR = m } else { sL = highL; sR = highR }
                        case .full:
                            if immersive { sL = bL + upOut[s]; sR = bR + upOut[s] }
                            else if motion { let m = highM * panCur[s]; sL = bL + m; sR = bR + m } else { sL = lowL + highL; sR = lowR + highR }
                        }
                    }
                    if !test {
                        let eq = speakerEQ[s]
                        if !eq.isBypassed { sL = eq.process(sL, channel: 0); sR = eq.process(sR, channel: 1) }
                    }
                    let g = gainCur[s]
                    // Glide toward the target delay (max 0.5% speed change, about
                    // 9 cents of pitch) so moving speakers or the listener never clicks.
                    let target = Double(delaySamples[s])
                    var d = delayCur[s]
                    if d != target { d += max(min(target - d, 0.005), -0.005); delayCur[s] = d }
                    sL = delay.push(2 * s, sL * g, delay: d)
                    sR = delay.push(2 * s + 1, sR * g, delay: d)
                    if let out = outPtr[s] {
                        let ch = outChannels[s]
                        if ch == 1 { out[i] = 0.5 * (sL + sR) } else { out[i * ch] = sL; out[i * ch + 1] = sR }
                    }
                    peaks[s] = max(peaks[s], abs(sL), abs(sR))
                }
                delay.advance()
            }
            start += n
        }
        peakIn = max(pkIn, peakIn * Float(pow(0.5, Double(frames) / (sampleRate * 0.15))))
        renderCount &+= 1
    }
}
