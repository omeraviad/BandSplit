// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import CoreAudio
import Foundation

struct CoreAudioError: LocalizedError {
    let message: String
    init(_ message: String, _ status: OSStatus? = nil) {
        if let s = status { self.message = "\(message) (\(fourCC(s)))" } else { self.message = message }
    }
    var errorDescription: String? { message }
}

func fourCC(_ status: OSStatus) -> String {
    let n = UInt32(bitPattern: status)
    let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xFF) }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }), let s = String(bytes: bytes, encoding: .ascii) { return "'\(s)'" }
    return "\(status)"
}

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default def: T) -> T {
        var a = address(selector, scope)
        var v = def
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : def
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &s) == noErr, let v = s else { return nil }
        return v.takeRetainedValue() as String
    }

    static func ids(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &out) == noErr else { return [] }
        return out
    }

    static func sampleRates(_ id: AudioObjectID) -> [Double] {
        var a = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &ranges) == noErr else { return [] }
        let common: [Double] = [44100, 48000, 88200, 96000, 32000, 176400, 192000]
        var result = Set<Double>()
        for r in ranges {
            if r.mMinimum == r.mMaximum { result.insert(r.mMinimum) }
            else { common.filter { $0 >= r.mMinimum && $0 <= r.mMaximum }.forEach { result.insert($0) } }
        }
        return result.sorted()
    }

    static func nominalRate(_ id: AudioObjectID) -> Double {
        value(id, kAudioDevicePropertyNominalSampleRate, default: 0.0)
    }

    static func setNominalRate(_ id: AudioObjectID, _ rate: Double) -> OSStatus {
        var a = address(kAudioDevicePropertyNominalSampleRate)
        var v = rate
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Double>.size), &v)
    }

    /// Channel count of each stream (buffer) in the given scope.
    static func streamChannels(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> [Int] {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    /// Output latency as macOS reports it (device + safety offset + stream + buffer).
    static func outputLatencySeconds(_ id: AudioObjectID) -> Double {
        let rate = nominalRate(id)
        guard rate > 0 else { return 0 }
        let device: UInt32 = value(id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, default: 0)
        let safety: UInt32 = value(id, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput, default: 0)
        let buffer: UInt32 = value(id, kAudioDevicePropertyBufferFrameSize, default: 0)
        var stream: UInt32 = 0
        if let s = ids(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).first {
            stream = value(s, kAudioStreamPropertyLatency, default: 0)
        }
        return Double(device + safety + buffer + stream) / rate
    }

    static func deviceID(uid: String) -> AudioObjectID? {
        ids(system, kAudioHardwarePropertyDevices).first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    static func processObject(pid: pid_t) -> AudioObjectID {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return err == noErr ? obj : AudioObjectID(kAudioObjectUnknown)
    }

    static func isFloat32(streamsOf id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        for s in ids(id, kAudioDevicePropertyStreams, scope) {
            let f: AudioStreamBasicDescription = value(s, kAudioStreamPropertyVirtualFormat, default: AudioStreamBasicDescription())
            if f.mFormatID != kAudioFormatLinearPCM || f.mFormatFlags & kAudioFormatFlagIsFloat == 0 || f.mBitsPerChannel != 32
                || f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 {
                return false
            }
        }
        return true
    }
}

struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32
    let latencyMs: Double
    let sampleRates: [Double]

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    var kind: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        default: return "Other"
        }
    }

    var label: String { "\(name) · \(kind) · ~\(Int(latencyMs.rounded())) ms" }

    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }

    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "hifispeaker.fill"
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI: return "display"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "speaker.wave.2.fill"
        }
    }

    /// All physical output devices (skips virtual and aggregate devices,
    /// including this app's own private aggregate).
    static func all() -> [OutputDevice] {
        CA.ids(CA.system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !CA.streamChannels(id, kAudioObjectPropertyScopeOutput).isEmpty,
                  let uid = CA.string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(SplitEngine.aggregateUIDPrefix) else { return nil }
            let transport: UInt32 = CA.value(id, kAudioDevicePropertyTransportType, default: 0)
            if transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate
                || transport == kAudioDeviceTransportTypeAutoAggregate { return nil }
            return OutputDevice(id: id, uid: uid, name: CA.string(id, kAudioObjectPropertyName) ?? uid,
                                transport: transport, latencyMs: CA.outputLatencySeconds(id) * 1000,
                                sampleRates: CA.sampleRates(id))
        }
    }
}

struct InputDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
    let sampleRates: [Double]
    let inputStreams: Int

    /// The microphone used for calibration: the Mac's built-in mic if there
    /// is one, otherwise the default input, but never a Bluetooth mic (using
    /// it would drop that Bluetooth device into low-quality call mode).
    static func calibrationMic() -> InputDevice? {
        let candidates = CA.ids(CA.system, kAudioHardwarePropertyDevices).filter {
            !CA.streamChannels($0, kAudioObjectPropertyScopeInput).isEmpty
        }
        func transport(_ id: AudioObjectID) -> UInt32 { CA.value(id, kAudioDevicePropertyTransportType, default: 0) }
        let defaultInput: AudioObjectID = CA.value(CA.system, kAudioHardwarePropertyDefaultInputDevice, default: 0)
        let pick = candidates.first { transport($0) == kAudioDeviceTransportTypeBuiltIn }
            ?? candidates.first {
                $0 == defaultInput && ![kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                                        kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate].contains(transport($0))
            }
        guard let id = pick, let uid = CA.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        return InputDevice(id: id, uid: uid, name: CA.string(id, kAudioObjectPropertyName) ?? uid,
                           sampleRates: CA.sampleRates(id),
                           inputStreams: CA.streamChannels(id, kAudioObjectPropertyScopeInput).count)
    }
}
