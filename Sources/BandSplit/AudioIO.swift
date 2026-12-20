// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import BandSplitDSP
import CoreAudio
import Foundation

/// All Core Audio setup and teardown. Used only on the engine's background
/// audio queue, so the window never waits for devices.
final class AudioIO {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var originalRates: [AudioObjectID: Double] = [:]

    struct Started {
        let uids: [String]
        let sampleRate: Double
        let description: String
    }

    // MARK: Music

    func startPlaying(_ list: [OutputDevice], micRates: [Double]?, mix: MixParams,
                      params: [String: SpeakerParams]) throws -> (MultiProcessor, Started) {
        let rate = try prepareSampleRate(list, micRates: micRates, micID: nil)
        let ordered = clockOrdered(list)
        let tapUUID = try createTap()
        let subInputs = ordered.reduce(0) { $0 + CA.streamChannels($1.id, kAudioObjectPropertyScopeInput).count }
        let aggregate = try createAggregate(ordered, extraInputUID: nil, tapUUID: tapUUID, rate: rate, expectInputs: subInputs + 1)
        let inStreams = CA.streamChannels(aggregate, kAudioObjectPropertyScopeInput)
        let actualRate = CA.nominalRate(aggregate)
        let proc = MultiProcessor(sampleRate: actualRate, tapInput: subInputs..<inStreams.count,
                                  outputs: outputRanges(ordered), mix: mix,
                                  speakers: ordered.map { params[$0.uid] ?? SpeakerParams() })
        try startIO(aggregate) { input, output in proc.render(input: input, output: output) }
        let info = "Playing: \(ordered.map(\.label)) inputs=\(inStreams) outputs=\(CA.streamChannels(aggregate, kAudioObjectPropertyScopeOutput)) tap=\(subInputs..<inStreams.count)"
        return (proc, Started(uids: ordered.map(\.uid), sampleRate: actualRate, description: info))
    }

    // MARK: Calibration

    func startCalibration(_ list: [OutputDevice], mic: InputDevice) throws -> (CalibrationRunner, Started) {
        let rate = try prepareSampleRate(list, micRates: mic.sampleRates, micID: mic.id)
        let ordered = clockOrdered(list)
        let tapUUID = try createTap()   // mutes other sound while measuring
        let speakerInputs = ordered.reduce(0) { $0 + CA.streamChannels($1.id, kAudioObjectPropertyScopeInput).count }
        let aggregate = try createAggregate(ordered, extraInputUID: mic.uid, tapUUID: tapUUID, rate: rate,
                                            expectInputs: speakerInputs + mic.inputStreams + 1)
        let micRange = speakerInputs..<(speakerInputs + mic.inputStreams)
        let actualRate = CA.nominalRate(aggregate)
        let runner = CalibrationRunner(sampleRate: actualRate, micInput: micRange, outputs: outputRanges(ordered))
        try startIO(aggregate) { input, output in runner.render(input: input, output: output) }
        let info = "Calibration started: \(ordered.map(\.name)) mic=\(mic.name) rate=\(actualRate) inputs=\(CA.streamChannels(aggregate, kAudioObjectPropertyScopeInput)) micRange=\(micRange)"
        return (runner, Started(uids: ordered.map(\.uid), sampleRate: actualRate, description: info))
    }

    // MARK: Teardown

    func teardown() {
        if let procID = ioProcID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            ioProcID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        for (dev, rate) in originalRates { _ = CA.setNominalRate(dev, rate) }
        originalRates = [:]
    }

    // MARK: Plumbing

    /// One sample rate for every speaker (and the mic): Bluetooth speakers
    /// usually allow only one, so theirs wins.
    private func prepareSampleRate(_ list: [OutputDevice], micRates: [Double]?, micID: AudioObjectID?) throws -> Double {
        var common = Set(list[0].sampleRates)
        for d in list.dropFirst() { common.formIntersection(d.sampleRates) }
        if let m = micRates, !m.isEmpty, !common.intersection(m).isEmpty { common.formIntersection(m) }
        guard !common.isEmpty else {
            throw CoreAudioError("These speakers have no sample rate in common: "
                                 + list.map { "\($0.name) \($0.sampleRates.map { Int($0) })" }.joined(separator: ", "))
        }
        let preferred = list.filter(\.isBluetooth).map { CA.nominalRate($0.id) } + [48000, 44100]
        let rate = preferred.first { common.contains($0) } ?? common.max()!
        var ids = list.map(\.id)
        if let micID { ids.append(micID) }
        for id in ids where CA.nominalRate(id) != rate {
            if !CA.sampleRates(id).contains(rate) { continue }
            originalRates[id] = originalRates[id] ?? CA.nominalRate(id)
            let err = CA.setNominalRate(id, rate)
            guard err == noErr else { throw CoreAudioError("Could not set a speaker to \(Int(rate)) Hz", err) }
            waitUntil(timeout: 2) { CA.nominalRate(id) == rate }
        }
        return rate
    }

    /// Wired/built-in speaker first: it is the clock; the rest get drift compensation.
    private func clockOrdered(_ list: [OutputDevice]) -> [OutputDevice] {
        guard let main = list.first(where: { !$0.isBluetooth }) ?? list.first else { return list }
        return [main] + list.filter { $0.uid != main.uid }
    }

    private func outputRanges(_ ordered: [OutputDevice]) -> [Range<Int>] {
        var start = 0
        return ordered.map { d in
            let n = CA.streamChannels(d.id, kAudioObjectPropertyScopeOutput).count
            defer { start += n }
            return start..<(start + n)
        }
    }

    private func createTap() throws -> String {
        let me = CA.processObject(pid: getpid())
        guard me != kAudioObjectUnknown else { throw CoreAudioError("Could not identify BandSplit to exclude it from capture.") }
        let d = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        d.uuid = UUID()
        d.name = "BandSplit system audio"
        d.isPrivate = true
        d.muteBehavior = .mutedWhenTapped   // original sound is silent while we play it
        var tap = AudioObjectID(kAudioObjectUnknown)
        let err = AudioHardwareCreateProcessTap(d, &tap)
        guard err == noErr else { throw CoreAudioError("Could not create the system audio tap", err) }
        tapID = tap
        return d.uuid.uuidString
    }

    private func createAggregate(_ ordered: [OutputDevice], extraInputUID: String?, tapUUID: String,
                                 rate: Double, expectInputs: Int) throws -> AudioObjectID {
        var subs: [[String: Any]] = ordered.enumerated().map { i, d in
            i == 0 ? [kAudioSubDeviceUIDKey: d.uid] : [kAudioSubDeviceUIDKey: d.uid, kAudioSubDeviceDriftCompensationKey: true]
        }
        if let mic = extraInputUID { subs.append([kAudioSubDeviceUIDKey: mic, kAudioSubDeviceDriftCompensationKey: true]) }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "BandSplit",
            kAudioAggregateDeviceUIDKey: SplitEngine.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: ordered[0].uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subs,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUUID, kAudioSubTapDriftCompensationKey: true]],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let err = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard err == noErr else { throw CoreAudioError("Could not create the aggregate device", err) }
        aggregateID = aggregate
        let expectOutputs = ordered.reduce(0) { $0 + CA.streamChannels($1.id, kAudioObjectPropertyScopeOutput).count }
        waitUntil(timeout: 3) {
            CA.streamChannels(aggregate, kAudioObjectPropertyScopeOutput).count >= expectOutputs
                && CA.streamChannels(aggregate, kAudioObjectPropertyScopeInput).count >= expectInputs
        }
        if CA.nominalRate(aggregate) != rate { _ = CA.setNominalRate(aggregate, rate) }
        waitUntil(timeout: 1) { CA.nominalRate(aggregate) == rate }
        let outs = CA.streamChannels(aggregate, kAudioObjectPropertyScopeOutput).count
        let ins = CA.streamChannels(aggregate, kAudioObjectPropertyScopeInput).count
        guard outs >= expectOutputs else {
            throw CoreAudioError("Not every speaker joined (\(outs) of \(expectOutputs) outputs). Too many Bluetooth speakers for this Mac?")
        }
        guard ins >= expectInputs else { throw CoreAudioError("The system audio capture or microphone did not attach.") }
        guard CA.isFloat32(streamsOf: aggregate, kAudioObjectPropertyScopeOutput),
              CA.isFloat32(streamsOf: aggregate, kAudioObjectPropertyScopeInput) else {
            throw CoreAudioError("Unexpected audio format on the aggregate device.")
        }
        return aggregate
    }

    private func startIO(_ aggregate: AudioObjectID,
                         _ body: @escaping (UnsafePointer<AudioBufferList>, UnsafeMutablePointer<AudioBufferList>) -> Void) throws {
        var procID: AudioDeviceIOProcID?
        var err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil) { _, input, _, output, _ in body(input, output) }
        guard err == noErr, let procID else { throw CoreAudioError("Could not create the audio callback", err) }
        ioProcID = procID
        err = AudioDeviceStart(aggregate, procID)
        guard err == noErr else { throw CoreAudioError("Could not start audio", err) }
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
    }
}
