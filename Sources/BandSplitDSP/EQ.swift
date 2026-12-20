// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Foundation

/// Ten-band graphic EQ gains in dB (fixed size, so it is safe to copy on
/// the audio thread).
public struct EQGains: Equatable, Codable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let labels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    public static let count = 10

    public var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0
    public var b5 = 0.0, b6 = 0.0, b7 = 0.0, b8 = 0.0, b9 = 0.0

    public init() {}

    public subscript(i: Int) -> Double {
        get {
            switch i {
            case 0: return b0; case 1: return b1; case 2: return b2; case 3: return b3; case 4: return b4
            case 5: return b5; case 6: return b6; case 7: return b7; case 8: return b8; default: return b9
            }
        }
        set {
            switch i {
            case 0: b0 = newValue; case 1: b1 = newValue; case 2: b2 = newValue; case 3: b3 = newValue; case 4: b4 = newValue
            case 5: b5 = newValue; case 6: b6 = newValue; case 7: b7 = newValue; case 8: b8 = newValue; default: b9 = newValue
            }
        }
    }

    public var isFlat: Bool { (0..<Self.count).allSatisfy { abs(self[$0]) < 0.05 } }

    public static let presets: [(String, EQGains)] = {
        func make(_ v: [Double]) -> EQGains { var g = EQGains(); for i in 0..<count { g[i] = v[i] }; return g }
        return [
            ("Flat", make([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
            ("Warm", make([3, 3, 2, 1, 0, -0.5, -1, -1, -1.5, -2])),
            ("Club", make([5, 4.5, 3, 0.5, -1, -0.5, 0.5, 1.5, 2.5, 3])),
            ("Vocal", make([-2, -1.5, -1, 0.5, 2, 3, 3, 2, 0.5, 0])),
            ("Bright", make([-1, -1, -0.5, 0, 0, 0.5, 1.5, 3, 4, 4.5])),
            ("Late night", make([-4, -3, -1.5, 0, 0.5, 1, 1, 0.5, -0.5, -1.5])),
        ]
    }()
}

/// Stereo 10-band peaking EQ. Bands at 0 dB are skipped (no CPU cost).
/// Coefficients are recomputed only when gains change. Real-time safe.
public final class GraphicEQ {
    private let sampleRate: Double
    private var current = EQGains()
    private var active = [Bool](repeating: false, count: EQGains.count)
    private var b0 = [Double](repeating: 1, count: EQGains.count), b1 = [Double](repeating: 0, count: EQGains.count)
    private var b2 = [Double](repeating: 0, count: EQGains.count), a1 = [Double](repeating: 0, count: EQGains.count)
    private var a2 = [Double](repeating: 0, count: EQGains.count)
    private let state: UnsafeMutablePointer<Double>   // [band][channel][z1,z2]
    public private(set) var isBypassed = true

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        state = .allocate(capacity: EQGains.count * 4)
        state.initialize(repeating: 0, count: EQGains.count * 4)
    }

    deinit { state.deallocate() }

    /// Cheap when nothing changed.
    public func set(_ g: EQGains) {
        guard g != current else { return }
        current = g
        let q = 1.1
        for i in 0..<EQGains.count {
            let db = g[i]
            active[i] = abs(db) >= 0.05
            let f = min(EQGains.frequencies[i], sampleRate * 0.45)
            let w0 = 2 * Double.pi * f / sampleRate
            let A = pow(10, db / 40)
            let alpha = sin(w0) / (2 * q)
            let cosw = cos(w0)
            let a0 = 1 + alpha / A
            b0[i] = (1 + alpha * A) / a0
            b1[i] = -2 * cosw / a0
            b2[i] = (1 - alpha * A) / a0
            a1[i] = -2 * cosw / a0
            a2[i] = (1 - alpha / A) / a0
        }
        isBypassed = !active.contains(true)
    }

    @inline(__always)
    public func process(_ x: Float, channel: Int) -> Float {
        if isBypassed { return x }
        var v = Double(x)
        for i in 0..<EQGains.count where active[i] {
            let s = state + (i * 4 + channel * 2)
            let y = b0[i] * v + s[0]
            s[0] = b1[i] * v - a1[i] * y + s[1]
            s[1] = b2[i] * v - a2[i] * y
            v = y
        }
        return Float(v)
    }
}
