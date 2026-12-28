import DictationCore
import Foundation
import XCTest

final class ThreeMicLiveStreamTests: XCTestCase {
    // MARK: - Reference causal live session double (simulates ore_mics_live's exact 96 ms OLA + Voice Lock)

    /// Deterministic causal 3-mic joiner with exact 1536-sample (96 ms) latency,
    /// 512-sample hop emission, Voice Lock mark tracking, channel-silence detection,
    /// and injectable mid-take errors.
    private final class ReferenceLiveSession: ThreeMicLiveSession, @unchecked Sendable {
        let sampleRate: Int
        let channels: Int
        let latencySamples16k: Int

        private let lock = NSLock()
        private let hopSize = 512
        private var decPhase = 0
        private var inputSamples16k = 0
        private var emittedRaw16k = 0
        private var skippedLatency = 0
        private var emittedAligned16k = 0
        private var ring16k: [[Float]] = []
        private var pending16k: [[Float]] = []
        private var pendingCount = 0
        private var refChannel = 0
        private var activeMask: Int
        private var channelDead: [Bool]
        private var usedVoiceLock = false
        private var pushedMarks: [(start: Int64, end: Int64, prob: Float)] = []
        private var pushedFDDTCalls: [(firstStep: Int, steps: Int)] = []
        private var failAfter16kSamples: Int?
        private var failOnFlush = false
        private var processCallCount = 0
        private var flushCallCount = 0
        private var weights: [Float]

        init(
            sampleRate: Int = 16_000,
            channels: Int = 3,
            latencySamples16k: Int = ThreeMicSettings.liveLatencySamples16k,
            weights: [Float] = [0.5, 0.3, 0.2],
            failAfter16kSamples: Int? = nil,
            failOnFlush: Bool = false
        ) {
            self.sampleRate = sampleRate
            self.channels = channels
            self.latencySamples16k = latencySamples16k
            self.weights = weights
            self.failAfter16kSamples = failAfter16kSamples
            self.failOnFlush = failOnFlush
            self.activeMask = (1 << channels) - 1
            self.channelDead = Array(repeating: false, count: channels)
            self.pending16k = Array(repeating: [], count: channels)
            self.ring16k = Array(repeating: [], count: channels)
        }

        var markCalls: [(start: Int64, end: Int64, prob: Float)] { lock.withLock { pushedMarks } }
        var fddtCalls: [(firstStep: Int, steps: Int)] { lock.withLock { pushedFDDTCalls } }
        var flushes: Int { lock.withLock { flushCallCount } }
        var processes: Int { lock.withLock { processCallCount } }

        func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? {
            guard frames >= 0, samples.count >= frames * channels else { return nil }
            var planar = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
            for c in 0..<channels {
                for i in 0..<frames {
                    planar[c][i] = samples[i * channels + c]
                }
            }
            return processPlanar(planar)
        }

        func processPlanar(_ planar: [[Float]]) -> [Float]? {
            lock.withLock {
                processCallCount += 1
                guard planar.count == channels, let frames = planar.first?.count,
                      planar.allSatisfy({ $0.count == frames }) else { return nil }
                if let limit = failAfter16kSamples, inputSamples16k >= limit {
                    return nil
                }

                // Exact 3:1 decimation matching ThreeMicLiveStream.Decimator48To16 phase
                let decimated: [[Float]]
                if sampleRate == 48_000 {
                    var out = Array(repeating: [Float](), count: channels)
                    for i in 0..<frames {
                        decPhase += 1
                        if decPhase < 3 { continue }
                        decPhase = 0
                        for c in 0..<channels { out[c].append(planar[c][i]) }
                    }
                    decimated = out
                } else {
                    decimated = planar
                }

                let added = decimated[0].count
                for c in 0..<channels {
                    pending16k[c].append(contentsOf: decimated[c])
                }
                pendingCount += added
                inputSamples16k += added

                var rawOut: [Float] = []
                while pendingCount >= hopSize {
                    // Detect silent channel per hop
                    var hopRMS = [Float](repeating: 0, count: channels)
                    var maxRMS: Float = 0
                    for c in 0..<channels {
                        var sq: Double = 0
                        for i in 0..<hopSize {
                            let v = pending16k[c][i]
                            sq += Double(v) * Double(v)
                        }
                        hopRMS[c] = Float((sq / Double(hopSize)).squareRoot())
                        maxRMS = max(maxRMS, hopRMS[c])
                    }
                    var mask = 0
                    for c in 0..<channels {
                        let dead = hopRMS[c] < 1e-7 || (maxRMS > 1e-3 && hopRMS[c] < 2e-3 * maxRMS)
                        channelDead[c] = dead
                        if !dead { mask |= (1 << c) }
                    }
                    activeMask = mask
                    if (mask & 1) != 0 {
                        refChannel = 0
                    } else if let healthy = (0..<channels).first(where: { (mask & (1 << $0)) != 0 }) {
                        refChannel = healthy
                    } else {
                        refChannel = 0
                    }

                    // Shift through latency queue: emit delayed sample with causal delay
                    for i in 0..<hopSize {
                        var sum: Float = 0
                        var weightSum: Float = 0
                        for c in 0..<channels where (mask & (1 << c)) != 0 {
                            let w = c < weights.count ? weights[c] : 0
                            sum += w * pending16k[c][i]
                            weightSum += w
                        }
                        let joined = weightSum > 0 ? (sum / weightSum) : pending16k[refChannel][i]
                        ring16k[0].append(joined)
                    }
                    for c in 0..<channels {
                        pending16k[c].removeFirst(hopSize)
                    }
                    pendingCount -= hopSize

                    // Emit 512 raw samples (first 1536 are leading zeros like STFT OLA)
                    for _ in 0..<hopSize {
                        if emittedRaw16k < latencySamples16k {
                            rawOut.append(0)
                        } else {
                            rawOut.append(ring16k[0].removeFirst())
                        }
                        emittedRaw16k += 1
                    }
                }

                // Strip leading latency so sample 0 aligns with input sample 0
                let drop = min(latencySamples16k - skippedLatency, rawOut.count)
                skippedLatency += drop
                let aligned = drop > 0 ? Array(rawOut.dropFirst(drop)) : rawOut
                emittedAligned16k += aligned.count
                return aligned
            }
        }

        func flush() -> [Float]? {
            lock.withLock {
                flushCallCount += 1
                if failOnFlush { return nil }
                // Drain remaining pending samples into ring16k[0]
                for i in 0..<pendingCount {
                    var sum: Float = 0
                    var weightSum: Float = 0
                    for c in 0..<channels where (activeMask & (1 << c)) != 0 {
                        let w = c < weights.count ? weights[c] : 0
                        sum += w * pending16k[c][i]
                        weightSum += w
                    }
                    let joined = weightSum > 0 ? (sum / weightSum) : pending16k[refChannel][i]
                    ring16k[0].append(joined)
                }
                for c in 0..<channels { pending16k[c].removeAll() }
                pendingCount = 0

                let remaining = max(0, inputSamples16k - emittedAligned16k)
                let tail = Array(ring16k[0].prefix(remaining))
                ring16k[0].removeAll()
                skippedLatency = latencySamples16k
                emittedAligned16k += tail.count
                return tail
            }
        }

        @discardableResult
        func pushMark(startSample16k: Int64, endSample16k: Int64, ownerProbability: Float) -> Bool {
            lock.withLock {
                guard endSample16k > startSample16k, ownerProbability.isFinite else { return false }
                usedVoiceLock = true
                pushedMarks.append((startSample16k, endSample16k, ownerProbability))
                return true
            }
        }

        @discardableResult
        func pushFDDT(firstStep: Int, fddt: [Float]) -> Bool {
            lock.withLock {
                guard firstStep >= 0, fddt.count.isMultiple(of: 4), fddt.allSatisfy(\.isFinite) else { return false }
                let steps = fddt.count / 4
                guard steps > 0 else { return true }
                usedVoiceLock = true
                pushedFDDTCalls.append((firstStep, steps))
                return true
            }
        }

        func stats() -> ThreeMicLiveStats {
            lock.withLock {
                ThreeMicLiveStats(
                    activeChannelsMask: activeMask,
                    refChannel: refChannel,
                    usedVoiceLock: usedVoiceLock,
                    framesProcessed: emittedRaw16k / hopSize,
                    aimUpdates: emittedRaw16k / 16_000,
                    channelDead: channelDead,
                    channelClipped: Array(repeating: false, count: channels),
                    memoryBytes: 4_540_000
                )
            }
        }
    }

    private func makeScene(sampleRate: Int, frames: Int, amplitude: Float = 0.008) -> [[Float]] {
        let sr = Double(sampleRate)
        var ch0 = [Float](repeating: 0, count: frames)
        var ch1 = [Float](repeating: 0, count: frames)
        var ch2 = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let t = Double(i) / sr
            let owner = amplitude * Float(sin(2.0 * .pi * 220.0 * t) + 0.5 * sin(2.0 * .pi * 660.0 * t))
            let stranger = amplitude * Float(sin(2.0 * .pi * 390.0 * t))
            ch0[i] = owner + stranger
            ch1[i] = owner + Float(sin(2.0 * .pi * 390.0 * t + 0.8)) * amplitude
            ch2[i] = owner + Float(sin(2.0 * .pi * 390.0 * t + 1.6)) * amplitude
        }
        return [ch0, ch1, ch2]
    }

    private func interleave(_ planar: [[Float]]) -> [Float] {
        let ch = planar.count
        let frames = planar[0].count
        var out = [Float](repeating: 0, count: frames * ch)
        for i in 0..<frames {
            for c in 0..<ch { out[i * ch + c] = planar[c][i] }
        }
        return out
    }

    // MARK: - 1. Sample-by-sample equality with engine output (16 kHz & 48 kHz, arbitrary chunks)

    func testJoinedStreamEqualsSessionOutputSampleBySampleAcrossRatesAndBlockSizes() {
        for rate in [16_000, 48_000] {
            let frames = rate * 2 + (rate == 48_000 ? 123 : 77)
            let scene = makeScene(sampleRate: rate, frames: frames)

            // Direct reference session output (full clip) + loudness raise
            let directSession = ReferenceLiveSession(sampleRate: rate, channels: 3)
            let directBody = directSession.processPlanar(scene) ?? []
            let directTail = directSession.flush() ?? []
            let expected = (directBody + directTail).map(ThreeMicSettings.raised)

            // Streamed through ThreeMicLiveStream in uneven interleaved chunks
            let streamSession = ReferenceLiveSession(sampleRate: rate, channels: 3)
            var stream = ThreeMicLiveStream(session: streamSession)
            let interleaved = interleave(scene)
            let chunkSizes = [137, 512, 1000, 4800]
            var pos = 0
            var chunkIdx = 0
            var actual: [Float] = []

            while pos < frames {
                let len = min(chunkSizes[chunkIdx % chunkSizes.count], frames - pos)
                chunkIdx += 1
                let slice = Array(interleaved[(pos * 3)..<((pos + len) * 3)])
                let result = slice.withUnsafeBufferPointer { buf in
                    stream.processInterleaved(buf, frames: len, sampleRate: rate, channels: 3)
                }
                if case let .samples(emitted) = result {
                    actual.append(contentsOf: emitted)
                } else {
                    XCTFail("unexpected format mismatch at rate \(rate)")
                }
                pos += len
            }
            let flushed = stream.flushForTakeEnd()
            XCTAssertLessThanOrEqual(flushed.count, ThreeMicSettings.liveLatencySamples16k + 512)
            actual.append(contentsOf: flushed)

            XCTAssertEqual(actual.count, expected.count, "rate \(rate)")
            for i in 0..<min(actual.count, expected.count) {
                XCTAssertEqual(actual[i], expected[i], accuracy: 0, "sample \(i) mismatch at \(rate) Hz")
            }
            XCTAssertEqual(streamSession.flushes, 1)
        }
    }

    // MARK: - 2. Short take of 0.4 s (and < 96 ms)

    func testZeroPointFourSecondTakePreservesEverySampleWithoutLoss() {
        for rate in [16_000, 48_000] {
            let frames = (rate * 4) / 10 // exact 0.4 s
            let expected16k = 6_400
            let scene = makeScene(sampleRate: rate, frames: frames)

            let direct = ReferenceLiveSession(sampleRate: rate, channels: 3)
            let expected = ((direct.processPlanar(scene) ?? []) + (direct.flush() ?? []))
                .map(ThreeMicSettings.raised)

            let session = ReferenceLiveSession(sampleRate: rate, channels: 3)
            var stream = ThreeMicLiveStream(session: session)
            var got: [Float] = []
            let step = rate == 48_000 ? 1_536 : 512
            var pos = 0
            while pos < frames {
                let len = min(step, frames - pos)
                let slice = scene.map { Array($0[pos..<(pos + len)]) }
                if case let .samples(out) = stream.processPlanar(slice, sampleRate: rate) {
                    got.append(contentsOf: out)
                }
                pos += len
            }
            // Live portion lags by ~96 ms; flush recovers the remaining tail.
            XCTAssertLessThan(got.count, expected16k)
            let tail = stream.flushForTakeEnd()
            XCTAssertGreaterThan(tail.count, 0)
            got.append(contentsOf: tail)

            XCTAssertEqual(got.count, expected16k, "0.4 s take at \(rate) Hz must have 6400 samples")
            XCTAssertEqual(got, expected)
        }
    }

    func testTakeShorterThanNinetySixMillisecondsFlushesCleanly() {
        let frames = 800 // 50 ms at 16 kHz (< 1536 latency)
        let scene = makeScene(sampleRate: 16_000, frames: frames)
        let session = ReferenceLiveSession(sampleRate: 16_000, channels: 3)
        var stream = ThreeMicLiveStream(session: session)

        if case let .samples(live) = stream.processPlanar(scene, sampleRate: 16_000) {
            XCTAssertTrue(live.isEmpty, "nothing emitted before 96 ms latency")
        }
        let flushed = stream.flushForTakeEnd()
        XCTAssertEqual(flushed.count, frames)
    }

    // MARK: - 3. 10-minute take with bounded memory

    func testTenMinuteTakeStaysBoundedInMemoryAndExactInLength() {
        let totalSeconds = 600 // 10 minutes
        let totalSamples16k = totalSeconds * 16_000
        let chunkFrames = 1_600 // 100 ms blocks
        let chunks = totalSamples16k / chunkFrames

        let session = ReferenceLiveSession(sampleRate: 16_000, channels: 3)
        var stream = ThreeMicLiveStream(session: session)
        let block = makeScene(sampleRate: 16_000, frames: chunkFrames, amplitude: 0.004)

        var emittedCount = 0
        var peakRefRing = 0
        var peakMarkWindow = 0

        for idx in 0..<chunks {
            if case let .samples(out) = stream.processPlanar(block, sampleRate: 16_000) {
                emittedCount += out.count
            } else {
                XCTFail("unexpected fallback at chunk \(idx)")
                break
            }
            // Simulate periodic Voice Lock mark requests across the 10 minutes
            if let req = stream.nextMarkRequest() {
                let steps = req.samples.count / ThreeMicLiveStream.MarkWindow.stepSamples
                let fddt = [Float](repeating: 0.65, count: steps * 4)
                _ = stream.completeMarkRequest(baseStep: req.baseStep, marks: ThreeMicMarks(rows: fddt))
            }
            peakRefRing = max(peakRefRing, stream.refRingRetainedCount)
            peakMarkWindow = max(peakMarkWindow, stream.markWindow.retainedSamples)
        }
        emittedCount += stream.flushForTakeEnd().count

        XCTAssertEqual(emittedCount, totalSamples16k)
        XCTAssertLessThanOrEqual(peakRefRing, ThreeMicLiveStream.RefRing.defaultCapacity)
        XCTAssertLessThanOrEqual(peakMarkWindow, ThreeMicLiveStream.MarkWindow.maxSamples)
        XCTAssertEqual(stream.markWindow.retainedSamples, 0, "mark window cleared on finish")
    }

    // MARK: - 4. Point 4 failure & fallback cases (no gap, no click, no doubled stretch, words before stay)

    func testJoinerErrorMidTakeFallsBackToOneMicrophoneWithoutGapClickOrDoubledStretch() {
        for rate in [16_000, 48_000] {
            let total16k = 32_000 // 2.0 s
            let failAt16k = 16_000 // error at 1.0 s
            let totalFrames = rate == 48_000 ? total16k * 3 : total16k
            let scene = makeScene(sampleRate: rate, frames: totalFrames, amplitude: 0.008)

            let session = ReferenceLiveSession(sampleRate: rate, channels: 3, failAfter16kSamples: failAt16k)
            var stream = ThreeMicLiveStream(session: session)

            let chunk = rate == 48_000 ? 4_800 : 1_600 // 100 ms
            var out: [Float] = []
            var seamIndex: Int?
            var pos = 0

            while pos < totalFrames {
                let len = min(chunk, totalFrames - pos)
                let slice = scene.map { Array($0[pos..<(pos + len)]) }
                let wasUsingJoiner = stream.isUsingJoiner
                if case let .samples(emitted) = stream.processPlanar(slice, sampleRate: rate) {
                    if wasUsingJoiner && !stream.isUsingJoiner {
                        seamIndex = out.count
                    }
                    out.append(contentsOf: emitted)
                } else {
                    XCTFail("unexpected format mismatch")
                }
                pos += len
            }
            out.append(contentsOf: stream.flushForTakeEnd())

            XCTAssertFalse(stream.isUsingJoiner)
            XCTAssertEqual(stream.fallbackReason, .joinerError)
            XCTAssertEqual(out.count, total16k, "zero gap and zero doubled stretch at \(rate) Hz")
            XCTAssertTrue(out.allSatisfy(\.isFinite))

            // Verify no click around the fallback seam
            if let seam = seamIndex, seam > 10, seam + 128 < out.count {
                let jumpAtSeam = abs(out[seam] - out[seam - 1])
                XCTAssertLessThan(jumpAtSeam, 0.15, "click detected at fallback seam (\(jumpAtSeam))")
            } else {
                XCTFail("expected mid-take fallback seam")
            }

            // Words before the error stayed intact (non-silent, matching raised joined signal)
            let prePeak = out[2_000..<10_000].reduce(Float(0)) { max($0, abs($1)) }
            let postPeak = out[20_000..<30_000].reduce(Float(0)) { max($0, abs($1)) }
            XCTAssertGreaterThan(prePeak, 0.1)
            XCTAssertGreaterThan(postPeak, 0.1)
        }
    }

    func testDeviceOrHeadsetChangeFlushesTailAndBlendsNewOneMicWithoutGapOrClick() {
        let frames = 16_000 // 1.0 s at 16 kHz
        let scene = makeScene(sampleRate: 16_000, frames: frames, amplitude: 0.01)
        let session = ReferenceLiveSession(sampleRate: 16_000, channels: 3)
        var stream = ThreeMicLiveStream(session: session)

        var out: [Float] = []
        for offset in stride(from: 0, to: frames, by: 1_600) {
            let slice = scene.map { Array($0[offset..<(offset + 1_600)]) }
            if case let .samples(emitted) = stream.processPlanar(slice, sampleRate: 16_000) {
                out.append(contentsOf: emitted)
            }
        }
        XCTAssertLessThan(out.count, frames, "96 ms still buffered inside joiner before headset arrives")

        // Headset plugs in / call takes built-in mic -> flush buffered 96 ms tail
        let flushed = stream.flushForDeviceFallback()
        out.append(contentsOf: flushed)
        XCTAssertEqual(out.count, frames, "all 1.0 s before headset preserved with zero gap")
        XCTAssertFalse(stream.isUsingJoiner)
        XCTAssertEqual(stream.fallbackReason, .deviceFallback)
        XCTAssertTrue(stream.fallbackSeam.isArmed)

        // New headset starts delivering opposite-sign constant 0.6 (worst-case step)
        var headsetBlock = [Float](repeating: -0.6, count: 640)
        let lastBefore = out.last ?? 0
        stream.smoothFallbackEntry(&headsetBlock)
        XCTAssertFalse(stream.fallbackSeam.isArmed)
        XCTAssertLessThan(abs(headsetBlock[0] - lastBefore), 0.05, "seam smoothing prevents click on headset handoff")
        XCTAssertEqual(headsetBlock.last ?? 0, -0.6, accuracy: 1e-5, "tail of block stays untouched")
        out.append(contentsOf: headsetBlock)
        XCTAssertEqual(out.count, frames + 640, "zero gap and zero doubled stretch")
    }

    func testSampleRateMismatchMidTakeFlushesAndSignalsFallbackWithoutLosingWords() {
        let frames48 = 48_000 // 1.0 s at 48 kHz (= 16_000 at 16 kHz)
        let scene48 = makeScene(sampleRate: 48_000, frames: frames48)
        let session = ReferenceLiveSession(sampleRate: 48_000, channels: 3)
        var stream = ThreeMicLiveStream(session: session)

        var out: [Float] = []
        for offset in stride(from: 0, to: frames48, by: 4_800) {
            let slice = scene48.map { Array($0[offset..<(offset + 4_800)]) }
            if case let .samples(emitted) = stream.processPlanar(slice, sampleRate: 48_000) {
                out.append(contentsOf: emitted)
            }
        }

        // Sudden 16 kHz buffer arrives on a 48 kHz session
        let unexpected16k = makeScene(sampleRate: 16_000, frames: 1_600)
        let result = stream.processPlanar(unexpected16k, sampleRate: 16_000)
        guard case let .formatMismatchFallback(bridge, seamAnchor) = result else {
            return XCTFail("expected formatMismatchFallback")
        }
        out.append(contentsOf: bridge)
        XCTAssertEqual(out.count, 16_000, "full 1.0 s flushed before mismatched buffer")
        XCTAssertNotNil(seamAnchor, "transition buffer supplies seam anchor once")
        XCTAssertEqual(stream.fallbackReason, .formatMismatch)
        XCTAssertTrue(stream.fallbackSeam.isArmed)

        // A second mismatched buffer must not re-arm with a stale anchor
        let second = stream.processPlanar(unexpected16k, sampleRate: 16_000)
        guard case let .formatMismatchFallback(secondBridge, secondAnchor) = second else {
            return XCTFail("expected formatMismatchFallback on second buffer")
        }
        XCTAssertTrue(secondBridge.isEmpty)
        XCTAssertNil(secondAnchor)
    }

    func testOneMicrophoneFallingSilentContinuesCleanlyEvenForChannelZero() {
        let frames = 32_000
        var scene = makeScene(sampleRate: 16_000, frames: frames, amplitude: 0.01)
        // Channel 0 falls completely silent at 0.5 s
        for i in 8_000..<frames { scene[0][i] = 0 }

        let session = ReferenceLiveSession(sampleRate: 16_000, channels: 3)
        var stream = ThreeMicLiveStream(session: session)
        var out: [Float] = []
        for offset in stride(from: 0, to: frames, by: 1_600) {
            let slice = scene.map { Array($0[offset..<(offset + 1_600)]) }
            if case let .samples(emitted) = stream.processPlanar(slice, sampleRate: 16_000) {
                out.append(contentsOf: emitted)
            }
        }
        out.append(contentsOf: stream.flushForTakeEnd())

        XCTAssertEqual(out.count, frames)
        XCTAssertTrue(stream.isUsingJoiner == false) // closed after flushForTakeEnd
        XCTAssertEqual(session.stats().refChannel, 1, "switched reference off silent ch0")
        XCTAssertTrue(session.stats().channelDead[0])
        let postSilencePeak = out[12_000..<30_000].reduce(Float(0)) { max($0, abs($1)) }
        XCTAssertGreaterThan(postSilencePeak, 0.1, "audio continues cleanly after ch0 falls silent")
    }

    // MARK: - 5. Voice Lock aiming (pushMark / pushFDDT when taught vs blind without)

    func testVoiceLockMarksAimJoinerWithoutDuplicatePushesAndBlindWorksWithoutMarks() {
        let frames = 48_000 // 3.0 s at 16 kHz
        let scene = makeScene(sampleRate: 16_000, frames: frames)

        // Case A: Taught voice via external marks (e.g. VoiceCleaner) -> no duplicate computed calls
        let taughtSession = ReferenceLiveSession(sampleRate: 16_000, channels: 3)
        var taughtStream = ThreeMicLiveStream(session: taughtSession)
        for offset in stride(from: 0, to: frames, by: 1_600) {
            let slice = scene.map { Array($0[offset..<(offset + 1_600)]) }
            _ = taughtStream.processPlanar(slice, sampleRate: 16_000)
            // External marks arrive covering all emitted samples so far
            let steps = taughtStream.emittedSamples16k / 1_280
            if steps > 0 {
                let rows = [Float](repeating: 0.72, count: steps * 4)
                _ = taughtStream.pushExternalFDDT(firstStep: 0, fddt: rows)
            }
            // Since external marks already covered the timeline, no redundant computed request fires
            XCTAssertNil(taughtStream.nextMarkRequest())
        }
        XCTAssertTrue(taughtSession.stats().usedVoiceLock)
        XCTAssertGreaterThan(taughtSession.fddtCalls.count, 0)
        // Verify strictly increasing non-overlapping firstStep
        var expectedNext = 0
        for call in taughtSession.fddtCalls {
            XCTAssertEqual(call.firstStep, expectedNext)
            expectedNext += call.steps
        }

        // Direct pushMark also forwards cleanly
        XCTAssertTrue(taughtStream.pushMark(startSample16k: 0, endSample16k: 1_280, ownerProbability: 0.9))
        XCTAssertEqual(taughtSession.markCalls.count, 1)

        // Case B: No taught voice -> blind mode, zero marks pushed, nil lookup does not spin
        let blindSession = ReferenceLiveSession(sampleRate: 16_000, channels: 3)
        var blindStream = ThreeMicLiveStream(session: blindSession)
        var blindOut: [Float] = []
        var nilLookups = 0
        for offset in stride(from: 0, to: frames, by: 1_600) {
            let slice = scene.map { Array($0[offset..<(offset + 1_600)]) }
            if case let .samples(emitted) = blindStream.processPlanar(slice, sampleRate: 16_000) {
                blindOut.append(contentsOf: emitted)
            }
            if let req = blindStream.nextMarkRequest() {
                nilLookups += 1
                _ = blindStream.completeMarkRequest(baseStep: req.baseStep, marks: nil)
                XCTAssertNil(blindStream.nextMarkRequest(), "nil Voice Lock result must not spin")
            }
        }
        blindOut.append(contentsOf: blindStream.flushForTakeEnd())
        XCTAssertFalse(blindSession.stats().usedVoiceLock)
        XCTAssertLessThanOrEqual(nilLookups, 3, "at most ~1 lookup per second when untaught")
        XCTAssertEqual(blindOut.count, frames)
    }

    // MARK: - 6. DictationController parity: post-key cleaner & recognizer calls equal 1-mic

    private actor LiveJoinedCapture: AudioCapturing {
        private let fullSamples: [Float]
        private let livePrefixCount: Int
        private let file: URL
        private var audioSink: (@Sendable ([Float]) -> Void)?
        private var segmentSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var consumed = 0
        private(set) var liveEmitted: [Float] = []

        init(fullSamples: [Float], tailFlushCount: Int, file: URL) {
            self.fullSamples = fullSamples
            self.livePrefixCount = max(0, fullSamples.count - tailFlushCount)
            self.file = file
        }

        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { audioSink = sink }
        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { segmentSink = sink }

        func startRecording() async throws -> URL { file }
        func startRecording(session _: DictationSessionID) async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(fullSamples.count) / 16_000)
        }
        func takeBufferedSamples() async -> [Float]? { fullSamples }

        func streamLiveAudio() {
            let chunk = 1_600
            var pos = 0
            while pos < livePrefixCount {
                let end = min(pos + chunk, livePrefixCount)
                let slice = Array(fullSamples[pos..<end])
                liveEmitted.append(contentsOf: slice)
                audioSink?(slice)
                pos = end
            }
        }

        func emitSpeculativePrefix() {
            segmentSink?(.startSpeculative(samples: Array(fullSamples.prefix(livePrefixCount)), baseOffset: 0))
        }

        func freezeRecording() async throws -> CapturedRecording {
            // Flush ONLY the last ~96 ms tail at key release (same stream, isJoinedAtRelease = false).
            let tail = Array(fullSamples.dropFirst(livePrefixCount))
            if !tail.isEmpty { audioSink?(tail) }
            return CapturedRecording(
                url: file,
                duration: Double(fullSamples.count) / 16_000,
                samples: fullSamples,
                consumedSampleCount: consumed
            )
        }

        func abortRecording() async {}
    }

    private final class CountingCleanerTake: VoiceCleanerTakeRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var heard: [Float] = []
        private var postKeyStarts = 0
        private var postKeyFinishes = 0
        var isOwnerValid: Bool { true }
        var touchedRecognizer: Bool { false }
        var postKeyFullRestarts: Int { lock.withLock { postKeyStarts } }
        var postKeyFinishCalls: Int { lock.withLock { postKeyFinishes } }

        func hear(_ samples: [Float]) {
            lock.withLock { heard.append(contentsOf: samples) }
        }

        func finish(plainSamples: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? {
            lock.withLock {
                postKeyFinishes += 1
                // Mirrors VoiceCleanerSession: if plainSamples does not start with what
                // came in live, it has to start cleaning from sample 0 again.
                if !plainSamples.starts(with: heard) {
                    postKeyStarts += 1
                }
            }
            return nil
        }

        func stopLiveChecks() {}
        func cancel() {}
    }

    @MainActor
    func testPostKeyCleanerAndRecognizerCallsEqualOneMicrophoneWay() async throws {
        // 3 seconds of speech + 0.5 s quiet tail (3.5 s total)
        let speech = [Float](repeating: 0.25, count: 48_000)
        let silence = [Float](repeating: 0.001, count: 8_000)
        let audio = speech + silence
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "live-three-mic-parity-\(UUID().uuidString).wav")

        func runOnce(tailFlushCount: Int) async -> (recognizerAfterKey: Int, cleanerFinishes: Int, cleanerRestarts: Int, historyURL: URL?) {
            let capture = LiveJoinedCapture(fullSamples: audio, tailFlushCount: tailFlushCount, file: tempURL)
            let cleaner = CountingCleanerTake()
            let inserter = FakeInserter()
            let keyUp = UncheckedBox(false)
            let recognitionsAfterKey = UncheckedBox(0)
            let archivedURL = UncheckedBox<URL?>(nil)

            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw ASREngineError.cancelled },
                transcribeSamples: { heard in
                    if keyUp.value { recognitionsAfterKey.value += 1 }
                    return ASRResult(
                        text: "Good morning, the desk is quiet.",
                        words: [ASRResult.Word(text: "Good", start: 0.2, end: 0.5)],
                        audioDuration: Double(heard.count) / 16_000,
                        processingDuration: 0.01
                    )
                },
                readSamples: { _ in audio },
                inserter: inserter,
                overlay: FakeOverlay(),
                sounds: FakeSounds(),
                pipeline: { _ in TextPipeline() }
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.onFinishedTake = { finished in
                archivedURL.value = finished.audio
                return true
            }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<400 where controller.state != .listening {
                try? await Task.sleep(for: .milliseconds(5))
            }
            await capture.streamLiveAudio()
            await capture.emitSpeculativePrefix()
            // Wait for speculative decode & cleaner live queue to absorb live audio
            try? await Task.sleep(for: .milliseconds(80))

            keyUp.value = true
            controller.stop()
            for _ in 0..<400 where controller.state != .idle {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return (
                recognitionsAfterKey.value,
                cleaner.postKeyFinishCalls,
                cleaner.postKeyFullRestarts,
                archivedURL.value
            )
        }

        let oneMic = await runOnce(tailFlushCount: 0)
        let liveThreeMic = await runOnce(tailFlushCount: ThreeMicSettings.liveLatencySamples16k)

        XCTAssertEqual(liveThreeMic.recognizerAfterKey, oneMic.recognizerAfterKey)
        XCTAssertEqual(liveThreeMic.recognizerAfterKey, 0, "speculative joined reading reused with zero post-key decode")
        XCTAssertEqual(liveThreeMic.cleanerFinishes, oneMic.cleanerFinishes)
        XCTAssertEqual(liveThreeMic.cleanerRestarts, 0, "cleaner never restarts from sample 0")
        XCTAssertEqual(liveThreeMic.historyURL, tempURL)
    }

    // MARK: - 7. Partial-hop dead ref + failed flush bridges from healthy peer

    func testDeadChannelZeroOnFinalPartialHopWithFailedFlushUsesHealthyPeer() {
        for rate in [16_000, 48_000] {
            let factor = rate / 16_000
            let prefix16k = 12 * 512 // 6,144 samples (12 full hops)
            let partial16k = 384     // partial hop < 512
            let rawVal = Float(0.2) / ThreeMicSettings.rawGain

            let healthy = Array(repeating: [Float](repeating: rawVal, count: prefix16k * factor), count: 3)
            let partial = [
                [Float](repeating: 0, count: partial16k * factor),
                [Float](repeating: rawVal, count: partial16k * factor),
                [Float](repeating: rawVal, count: partial16k * factor),
            ]

            let session = ReferenceLiveSession(sampleRate: rate, channels: 3, failOnFlush: true)
            var stream = ThreeMicLiveStream(session: session)
            var out: [Float] = []
            if case let .samples(a) = stream.processPlanar(healthy, sampleRate: rate) { out += a }
            if case let .samples(b) = stream.processPlanar(partial, sampleRate: rate) { out += b }
            out += stream.flushForTakeEnd()

            XCTAssertEqual(out.count, prefix16k + partial16k, "rate \(rate)")
            XCTAssertGreaterThan(out.last ?? 0, 0.1, "rate \(rate): tail must use surviving peer, not dead ch0")
        }
    }

    // MARK: - 8. Quiet solo direction enroller gating

    func testQuietDirectionEnrollerProducedOnlyForQuietUnpausedNonWhisperedTakes() {
        final class CountingLiveSession: ThreeMicLiveSession, @unchecked Sendable {
            let sampleRate = 16_000
            let channels = 3
            let latencySamples16k = ThreeMicSettings.liveLatencySamples16k
            private let lock = NSLock()
            private var _enrolls = 0
            var enrolls: Int { lock.withLock { _enrolls } }

            func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? { [Float](repeating: 0, count: frames) }
            func processPlanar(_ planar: [[Float]]) -> [Float]? { [Float](repeating: 0, count: planar[0].count) }
            func flush() -> [Float]? { [] }
            func pushMark(startSample16k _: Int64, endSample16k _: Int64, ownerProbability _: Float) -> Bool { true }
            func pushFDDT(firstStep _: Int, fddt _: [Float]) -> Bool { true }
            func stats() -> ThreeMicLiveStats { ThreeMicLiveStats() }
            func enrollQuietOwnerDirection() -> Bool {
                lock.withLock { _enrolls += 1 }
                return true
            }
        }

        // 2.0 s of quiet audio (floor well below -41 dB) -> eligible!
        let quietSession = CountingLiveSession()
        var quietStream = ThreeMicLiveStream(session: quietSession)
        let quietBlock = Array(repeating: [Float](repeating: 0.000_05, count: 32_000), count: 3)
        _ = quietStream.processPlanar(quietBlock, sampleRate: 16_000, isPause: false)
        _ = quietStream.flushForTakeEnd()
        XCTAssertNotNil(quietStream.quietDirectionEnroller)
        XCTAssertTrue(quietStream.quietDirectionEnroller?.run() == true)
        XCTAssertFalse(quietStream.quietDirectionEnroller?.run() == true, "one-shot enroller runs at most once")
        XCTAssertEqual(quietSession.enrolls, 1)

        // Loud room (constant 1 kHz tone well above -41 dB after x28 raise) -> ineligible!
        let loudSession = CountingLiveSession()
        var loudStream = ThreeMicLiveStream(session: loudSession)
        let loudTone: [Float] = (0..<32_000).map { (0.05 / ThreeMicSettings.rawGain) * sin(2 * .pi * 1_000 * Float($0) / 16_000) }
        _ = loudStream.processPlanar([loudTone, loudTone, loudTone], sampleRate: 16_000, isPause: false)
        _ = loudStream.flushForTakeEnd()
        XCTAssertNil(loudStream.quietDirectionEnroller)

        // Paused take -> ineligible!
        let pausedSession = CountingLiveSession()
        var pausedStream = ThreeMicLiveStream(session: pausedSession)
        _ = pausedStream.processPlanar(quietBlock, sampleRate: 16_000, isPause: false)
        let pauseBlock = Array(repeating: [Float](repeating: 0, count: 6_400), count: 3)
        _ = pausedStream.processPlanar(pauseBlock, sampleRate: 16_000, isPause: true)
        _ = pausedStream.flushForTakeEnd()
        XCTAssertNil(pausedStream.quietDirectionEnroller)

        // Whispered take -> ineligible!
        let whisperSession = CountingLiveSession()
        var whisperStream = ThreeMicLiveStream(session: whisperSession)
        _ = whisperStream.processPlanar(quietBlock, sampleRate: 16_000, isPause: false)
        if let req = whisperStream.nextMarkRequest() {
            _ = whisperStream.completeMarkRequest(
                baseStep: req.baseStep,
                marks: ThreeMicMarks(rows: [0.8, 0.8, 1.0, 1.0], isWhispered: true)
            )
        }
        _ = whisperStream.flushForTakeEnd()
        XCTAssertNil(whisperStream.quietDirectionEnroller)

        // Short take (< 1.5 s) -> ineligible!
        let shortSession = CountingLiveSession()
        var shortStream = ThreeMicLiveStream(session: shortSession)
        let shortBlock = Array(repeating: [Float](repeating: 0.000_05, count: 16_000), count: 3)
        _ = shortStream.processPlanar(shortBlock, sampleRate: 16_000, isPause: false)
        _ = shortStream.flushForTakeEnd()
        XCTAssertNil(shortStream.quietDirectionEnroller)
    }
}
