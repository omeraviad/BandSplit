// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Foundation

/// A point in the room, in metres. x = right, y = up, z = towards the back
/// (the front of the room, e.g. the desk, is -z).
public struct Point3: Codable, Equatable {
    public var x: Double, y: Double, z: Double
    public init(x: Double, y: Double, z: Double) { self.x = x; self.y = y; self.z = z }
    public func distance(to p: Point3) -> Double {
        ((x - p.x) * (x - p.x) + (y - p.y) * (y - p.y) + (z - p.z) * (z - p.z)).squareRoot()
    }
}

/// Works out each speaker's delay, volume and 8D direction for wherever the
/// listener is, from speaker positions plus what calibration measured at the
/// microphone. Sound travels 343 m/s (~2.9 ms per metre) and loses 6 dB
/// each time the distance doubles.
public enum RoomSolver {
    public static let speedOfSound = 343.0

    public struct Speaker {
        public let position: Point3
        public let role: SpeakerRole
        /// From calibration (nil if this speaker was never measured).
        public let measuredLatencyMs: Double?
        public let measuredLevelDB: Double?
        public init(position: Point3, role: SpeakerRole, measuredLatencyMs: Double?, measuredLevelDB: Double?) {
            self.position = position; self.role = role
            self.measuredLatencyMs = measuredLatencyMs; self.measuredLevelDB = measuredLevelDB
        }
    }

    public struct Result: Equatable {
        public let delayMs: Double
        public let gainDB: Double
        /// Direction from the listener, clockwise from the front.
        public let angleDeg: Double
        public let distance: Double
    }

    public static func solve(_ speakers: [Speaker], listener: Point3, mic: Point3) -> [Result] {
        guard !speakers.isEmpty else { return [] }
        func ms(_ metres: Double) -> Double { metres / speedOfSound * 1000 }
        func atten(_ metres: Double) -> Double { 20 * log10(max(metres, 0.3)) }

        // Electronic latency and source loudness, with the room taken out.
        var electronic = speakers.map { s -> Double? in s.measuredLatencyMs.map { $0 - ms(s.position.distance(to: mic)) } }
        var source = speakers.map { s -> Double? in s.measuredLevelDB.map { $0 + atten(s.position.distance(to: mic)) } }
        // Speakers never measured: assume they behave like the typical measured one.
        func median(_ v: [Double]) -> Double? {
            guard !v.isEmpty else { return nil }
            let s = v.sorted(); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        let typicalLatency = median(electronic.compactMap { $0 }) ?? 0
        let typicalLevel = median(source.compactMap { $0 }) ?? 0
        electronic = electronic.map { $0 ?? typicalLatency }
        source = source.map { $0 ?? typicalLevel }

        let distances = speakers.map { $0.position.distance(to: listener) }
        let arrival = speakers.indices.map { electronic[$0]! + ms(distances[$0]) }
        let atListener = speakers.indices.map { source[$0]! - atten(distances[$0]) }
        let latest = arrival.max()!
        var targets: [SpeakerRole: Double] = [:]
        for role in SpeakerRole.allCases {
            if let m = median(speakers.indices.filter { speakers[$0].role == role }.map { atListener[$0] }) { targets[role] = m }
        }
        return speakers.indices.map { i in
            let dx = speakers[i].position.x - listener.x, dz = speakers[i].position.z - listener.z
            var angle = atan2(dx, -dz) * 180 / Double.pi
            if angle < 0 { angle += 360 }
            let gain = min(max(targets[speakers[i].role]! - atListener[i], -12), 6)
            return Result(delayMs: ((latest - arrival[i]) * 10).rounded() / 10,
                          gainDB: (gain * 10).rounded() / 10,
                          angleDeg: angle,
                          distance: distances[i])
        }
    }
}
