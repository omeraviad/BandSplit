// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Foundation

/// Second-order IIR section (transposed direct form II), Double precision so
/// low crossover frequencies stay clean.
public struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0

    @inline(__always)
    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    /// Butterworth (Q = 1/sqrt 2) low-pass or high-pass, RBJ cookbook form.
    mutating func setButterworth(lowpass: Bool, frequency: Double, sampleRate: Double) {
        let f = min(max(frequency, 10), sampleRate * 0.45)
        let w0 = 2 * Double.pi * f / sampleRate
        let cosw = cos(w0)
        let alpha = sin(w0) / (2 * (1 / 2.0.squareRoot()))
        let a0 = 1 + alpha
        if lowpass {
            b0 = (1 - cosw) / 2 / a0
            b1 = (1 - cosw) / a0
            b2 = b0
        } else {
            b0 = (1 + cosw) / 2 / a0
            b1 = -(1 + cosw) / a0
            b2 = b0
        }
        a1 = -2 * cosw / a0
        a2 = (1 - alpha) / a0
    }
}

/// 4th-order Linkwitz-Riley filter (two cascaded Butterworth sections).
/// An LR4 low-pass and LR4 high-pass at the same frequency sum to a flat
/// magnitude response, so the two speakers add back up to the original.
public struct LR4 {
    var s1 = Biquad(), s2 = Biquad()

    public init() {}

    public mutating func configure(lowpass: Bool, frequency: Double, sampleRate: Double) {
        s1.setButterworth(lowpass: lowpass, frequency: frequency, sampleRate: sampleRate)
        s2 = Biquad(b0: s1.b0, b1: s1.b1, b2: s1.b2, a1: s1.a1, a2: s1.a2, z1: s2.z1, z2: s2.z2)
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        Float(s2.process(s1.process(Double(x))))
    }
}

/// Fixed-capacity circular delay line for one channel.
public final class DelayLine {
    private let buffer: UnsafeMutablePointer<Float>
    private let mask: Int
    private var writeIndex = 0

    public init(maxSamples: Int) {
        var cap = 1
        while cap < maxSamples + 1 { cap <<= 1 }
        buffer = .allocate(capacity: cap)
        buffer.initialize(repeating: 0, count: cap)
        mask = cap - 1
    }

    deinit { buffer.deallocate() }

    public var maxDelay: Int { mask }

    @inline(__always)
    public func process(_ x: Float, delay: Int) -> Float {
        buffer[writeIndex] = x
        let y = buffer[(writeIndex - delay) & mask]
        writeIndex = (writeIndex + 1) & mask
        return y
    }
}
