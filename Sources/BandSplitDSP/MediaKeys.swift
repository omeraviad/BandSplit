// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import Foundation

/// The keyboard's volume keys (F10/F11/F12 or the Touch Bar), as they arrive in a
/// "system-defined" event (subtype 8), and how a press steps BandSplit's master volume.
/// Pure logic, so it can be tested without a keyboard.
public enum MediaKeys {
    public enum Key: Equatable { case volumeUp, volumeDown, mute }

    public struct Press: Equatable {
        public let key: Key
        public let isDown: Bool
        public let isRepeat: Bool
        public init(key: Key, isDown: Bool, isRepeat: Bool) { self.key = key; self.isDown = isDown; self.isRepeat = isRepeat }
    }

    /// NSEvent subtype for media keys (NX_SUBTYPE_AUX_CONTROL_BUTTONS).
    public static let auxControlSubtype: Int16 = 8

    // NX_KEYTYPE_SOUND_UP / _SOUND_DOWN / _MUTE
    static let soundUp = 0, soundDown = 1, muteKey = 7

    /// Decodes `data1` of a system-defined event. Returns nil for every other media key
    /// (brightness, play/pause, keyboard light…), which are left alone.
    public static func decode(subtype: Int16, data1: Int) -> Press? {
        guard subtype == auxControlSubtype else { return nil }
        let code = (data1 & 0xFFFF_0000) >> 16
        let flags = data1 & 0xFFFF
        let state = (flags & 0xFF00) >> 8          // 0x0A = key down, 0x0B = key up
        let key: Key
        switch code {
        case soundUp: key = .volumeUp
        case soundDown: key = .volumeDown
        case muteKey: key = .mute
        default: return nil
        }
        return Press(key: key, isDown: state == 0x0A, isRepeat: flags & 0x1 != 0)
    }

    /// The master slider's range, in dB.
    public static let range: ClosedRange<Double> = -40...6
    /// One press, like macOS: 16 presses cover the whole range. ⌥⇧ gives quarter steps.
    public static let step = (range.upperBound - range.lowerBound) / 16

    public static func stepped(_ db: Double, up: Bool, fine: Bool) -> Double {
        let s = fine ? step / 4 : step
        let raw = db + (up ? s : -s)
        // Land on the grid, so going up and down again returns to the same values.
        let grid = (raw - range.lowerBound) / s
        let snapped = range.lowerBound + grid.rounded() * s
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    /// 0…1 across the range, for the on-screen level.
    public static func level(_ db: Double) -> Double {
        min(max((db - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }
}
