// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AVFoundation
import BandSplitDSP
import Foundation
import SoundAnalysis

/// Auto mode: listens to the music on a background queue with Apple's
/// on-device sound classifier plus BandSplit's own music analysis, and
/// hands a decision to the main thread every couple of seconds.
final class AutoBrain: NSObject, SNResultsObserving {
    private let queue = DispatchQueue(label: "bandsplit.brain", qos: .utility)
    private var timer: DispatchSourceTimer?
    private weak var processor: MultiProcessor?
    private var analyzer: MusicAnalyzer?
    private var stream: SNAudioStreamAnalyzer?
    private var format: AVAudioFormat?
    private var readPos = 0
    private var framePos: AVAudioFramePosition = 0
    private var cueLevels: [String: Double] = [:]     // smoothed classifier confidences
    private var resultCount = 0
    private var stabilizer = MusicBrain.Stabilizer(hold: 8)
    private var clock = 0.0
    private var lastDecision = 0.0
    private var l = [Float](), r = [Float]()
    var onDecision: ((MusicBrain.Decision) -> Void)?

    func start(processor p: MultiProcessor) {
        stop()
        queue.async { [self] in
            processor = p
            analyzer = MusicAnalyzer(sampleRate: p.sampleRate)
            format = AVAudioFormat(standardFormatWithSampleRate: p.sampleRate, channels: 1)
            if let format, let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) {
                request.overlapFactor = 0.5
                let s = SNAudioStreamAnalyzer(format: format)
                try? s.add(request, withObserver: self)
                stream = s
            }
            readPos = p.ring.written
            framePos = 0; clock = 0; lastDecision = -10
            cueLevels = [:]; resultCount = 0
            stabilizer = MusicBrain.Stabilizer(hold: 8)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.5, repeating: 0.5)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            stream?.completeAnalysis(); stream = nil
            processor = nil; analyzer = nil
        }
    }

    private func tick() {
        guard let p = processor, let analyzer, let format else { return }
        let upTo = p.ring.written
        p.ring.read(from: readPos, upTo: upTo, left: &l, right: &r)
        readPos = upTo
        clock += 0.5
        guard !l.isEmpty else { return }
        analyzer.push(left: l, right: r)
        if let stream, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(l.count)) {
            buf.frameLength = AVAudioFrameCount(l.count)
            let dst = buf.floatChannelData![0]
            for i in 0..<l.count { dst[i] = 0.5 * (l[i] + r[i]) }
            stream.analyze(buf, atAudioFramePosition: framePos)
            framePos += AVAudioFramePosition(l.count)
        }
        // Decide every 2 s, once there are a few seconds of music.
        guard clock - lastDecision >= 2, clock >= 4 else { return }
        lastDecision = clock
        let f = analyzer.features()
        guard f.loudnessDB > -55 else { return }          // silence: keep the current settings
        let cues = MusicBrain.cues(cueLevels)
        let style = stabilizer.update(MusicBrain.scores(cues: cues, features: f), time: clock)
        let d = MusicBrain.decide(style: style, features: f, cues: cues)
        DispatchQueue.main.async { [weak self] in self?.onDecision?(d) }
    }

    // MARK: SNResultsObserving (called on the brain queue)

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let c = result as? SNClassificationResult else { return }
        // Running average at first (fast warm-up), then an exponential
        // average over ~30 s (results arrive every ~1.5 s).
        resultCount += 1
        let a = max(0.05, 1 / Double(resultCount))
        var seen = Set<String>()
        for item in c.classifications where item.confidence > 0.01 {
            cueLevels[item.identifier] = (1 - a) * (cueLevels[item.identifier] ?? 0) + a * item.confidence
            seen.insert(item.identifier)
        }
        for key in cueLevels.keys where !seen.contains(key) { cueLevels[key]! *= (1 - a) }
    }
}
