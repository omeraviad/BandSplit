// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Foundation

/// A light 16-band analyzer (constant-Q band-pass filters, 40 Hz to 16 kHz)
/// that drives the visualizer from the real music. Real-time safe.
public final class SpectrumMeter {
    public static let bandCount = 16
    private var b0 = [Double](), a1 = [Double](), a2 = [Double]()
    private var z1: UnsafeMutablePointer<Double>, z2: UnsafeMutablePointer<Double>
    private let peaks: UnsafeMutablePointer<Float>
    private let sampleRate: Double

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let n = Self.bandCount
        z1 = .allocate(capacity: n); z1.initialize(repeating: 0, count: n)
        z2 = .allocate(capacity: n); z2.initialize(repeating: 0, count: n)
        peaks = .allocate(capacity: n); peaks.initialize(repeating: 0, count: n)
        let q = 2.5
        for i in 0..<n {
            let f = 40 * pow(16000.0 / 40, Double(i) / Double(n - 1))
            let w0 = 2 * Double.pi * min(f, sampleRate * 0.45) / sampleRate
            let alpha = sin(w0) / (2 * q)
            let a0 = 1 + alpha
            b0.append(alpha / a0); a1.append(-2 * cos(w0) / a0); a2.append((1 - alpha) / a0)
        }
    }

    deinit { z1.deallocate(); z2.deallocate(); peaks.deallocate() }

    /// Band-pass (b0, 0, -b0) in transposed direct form II.
    @inline(__always)
    public func process(_ x: Float) {
        let xd = Double(x)
        for i in 0..<Self.bandCount {
            let y = b0[i] * xd + z1[i]
            z1[i] = -a1[i] * y + z2[i]
            z2[i] = -b0[i] * xd - a2[i] * y
            let m = Float(abs(y))
            if m > peaks[i] { peaks[i] = m }
        }
    }

    /// Call once per block: lets the bars fall smoothly.
    public func decay(frames: Int) {
        let d = Float(pow(0.5, Double(frames) / (sampleRate * 0.12)))
        for i in 0..<Self.bandCount { peaks[i] *= d }
    }

    public func levels() -> [Float] { (0..<Self.bandCount).map { peaks[$0] } }
}
