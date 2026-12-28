import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Verifies `OreLipVoiceMatcher` wired through `LocalASR` onto `ORE`'s C11
/// `ore_sync` engine, using synthetic made-up weights of true shape (`192,640` B).
final class OreLipVoiceMatcherTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        let baseTmp: URL
        if let envTmp = ProcessInfo.processInfo.environment["TMPDIR"], !envTmp.isEmpty {
            baseTmp = URL(fileURLWithPath: envTmp, isDirectory: true)
        } else {
            baseTmp = FileManager.default.temporaryDirectory
        }
        tempDir = baseTmp
            .appending(path: "ore-sync-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Synthetic true-shape BTS1 weights (zero external files)

    private static func makeSyntheticBTS1(
        structuredSync: Bool = true,
        whisperSensitive: Bool = false
    ) -> Data {
        let headerBytes = 80
        let nFloats = 48_140
        let totalBytes = OreLipVoiceMatcher.weightBytes
        precondition(headerBytes + nFloats * 4 == totalBytes)

        var data = Data(count: totalBytes)
        data.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            base[0] = UInt8(ascii: "B")
            base[1] = UInt8(ascii: "T")
            base[2] = UInt8(ascii: "S")
            base[3] = UInt8(ascii: "1")

            let hdr: [UInt32] = [1, 24, 40, 24, 24, 8, 56, 44, 22, 20, 11, 6, 9, 0, 0]
            for (i, v) in hdr.enumerated() {
                var le = v.littleEndian
                memcpy(base.advanced(by: 4 + i * 4), &le, 4)
            }
            let thrs: [Float] = [-1.0, 0.5, 0.5, 0.55]
            for (i, v) in thrs.enumerated() {
                var bits = v.bitPattern.littleEndian
                memcpy(base.advanced(by: 64 + i * 4), &bits, 4)
            }

            let w = raw.baseAddress!.advanced(by: headerBytes).assumingMemoryBound(to: Float.self)
            guard structuredSync else { return }

            var off = 0
            off += 24 * 252 + 8 * 234 + 8 * 60

            // v_sync: row 0 passes lip opening (v_sync_in[0]) -> emb[0]
            let vsWin = w.advanced(by: off); off += 40 * 56
            let vsBin = w.advanced(by: off); off += 40
            let vsGin = w.advanced(by: off); off += 40
            vsWin[0] = 2.0
            vsBin[0] = 1.5
            for i in 0..<40 { vsGin[i] = 1.0 }
            for _ in 0..<3 {
                let g = w.advanced(by: off); off += 40
                for i in 0..<40 { g[i] = 1.0 }
                off += 40 * 120 + 40
            }
            let vsGout = w.advanced(by: off); off += 40
            let vsWemb = w.advanced(by: off); off += 24 * 40
            off += 24
            for i in 0..<40 { vsGout[i] = 1.0 }
            vsWemb[0] = 3.0

            // a_sync: row 0 passes speech mel bands 4..10 -> emb[0]
            let asWin = w.advanced(by: off); off += 40 * 44
            let asBin = w.advanced(by: off); off += 40
            let asGin = w.advanced(by: off); off += 40
            for b in 4...10 { asWin[b] = 0.6 }
            asBin[0] = 1.5
            for i in 0..<40 { asGin[i] = 1.0 }
            for _ in 0..<3 {
                let g = w.advanced(by: off); off += 40
                for i in 0..<40 { g[i] = 1.0 }
                off += 40 * 120 + 40
            }
            let asGout = w.advanced(by: off); off += 40
            let asWemb = w.advanced(by: off); off += 24 * 40
            off += 24
            for i in 0..<40 { asGout[i] = 1.0 }
            asWemb[0] = 3.0

            // art_net: positive bias on vs so mouth rhythm is high when mouth moves
            let arWin = w.advanced(by: off); off += 24 * 22
            let arBin = w.advanced(by: off); off += 24
            let arGin = w.advanced(by: off); off += 24
            if whisperSensitive {
                arWin[0] = 2.0  // |v_aux[0]| (opening modulation)
                arBin[0] = 0.5
            }
            for i in 0..<24 { arGin[i] = 1.0 }
            for _ in 0..<2 {
                let g = w.advanced(by: off); off += 24
                for i in 0..<24 { g[i] = 1.0 }
                off += 24 * 72 + 24
            }
            let arGout = w.advanced(by: off); off += 24
            for i in 0..<24 { arGout[i] = 1.0 }
            let arWvs = w.advanced(by: off); off += 24
            if whisperSensitive {
                arWvs[0] = 2.0
                w[off] = 1.5
            } else {
                w[off] = 2.0
            }
            off += 1
            off += 24 + 1  // vf

            // word head: strongly driven by 1s & 2s sync scores (s25=idx 1, s50=idx 2)
            let wordW = w.advanced(by: off); off += 20
            wordW[1] = 4.0
            wordW[2] = 4.0
            w[off] = -1.5  // word_b (thr_word = -1.0 -> centered > 0 only when sync > ~0.06)
            off += 1

            // vad head
            let vadW = w.advanced(by: off); off += 11
            vadW[5] = 1.5  // snr_sp
            w[off] = -0.5; off += 1

            // aud head
            let audW = w.advanced(by: off); off += 6
            audW[0] = 1.5  // snr_sp
            w[off] = -0.5; off += 1

            // voiced head: driven by vo_mod (idx 0) and sync (idx 7)
            let voW = w.advanced(by: off); off += 9
            if whisperSensitive {
                voW[0] = 8.0   // high voiced audio modulation -> voiced
                voW[7] = 6.0   // positive AV sync -> voiced
                w[off] = -2.5  // silent audio -> p_voiced low -> whisper/silent triggers
            } else {
                w[off] = 2.0   // speech active
            }
            off += 1
            precondition(off == nFloats)
        }
        return data
    }

    private static func makeSpeechTake(
        frameCount: Int,
        lagFrames: Int,
        audioScale: Float = 1.0,
        mouthScale: Float = 1.0,
        seed: UInt32 = 0x9e3779b9
    ) -> (samples: [Float], crops: LipCropSequence, snapshot: LipCutTakeSnapshot) {
        var s = seed
        var rawEnv = [Float](repeating: 0, count: frameCount)
        for t in 0..<frameCount {
            s = s &* 1664525 &+ 1013904223
            let r = Float(s >> 16) / 65536.0
            rawEnv[t] = r > 0.55 ? 1.0 : 0.05
        }
        var env = [Float](repeating: 0, count: frameCount)
        for t in 0..<frameCount {
            let a = rawEnv[max(0, t - 1)]
            let b = rawEnv[t]
            let c = rawEnv[min(frameCount - 1, t + 1)]
            env[t] = 0.25 * a + 0.5 * b + 0.25 * c
        }

        let hop = OreLipVoiceMatcher.hopSamples
        var samples = [Float](repeating: 0, count: frameCount * hop)
        var cuts: [LipCutFrame] = []
        cuts.reserveCapacity(frameCount)

        for t in 0..<frameCount {
            let ta = t - lagFrames
            let vEnv = (ta >= 0 && ta < frameCount) ? env[ta] : 0.05
            let aEnv = env[t]

            for i in 0..<hop {
                let sec = Float(t * hop + i) / 16000.0
                samples[t * hop + i] = audioScale * aEnv * (
                    0.45 * sinf(2 * .pi * 320 * sec)
                    + 0.35 * sinf(2 * .pi * 780 * sec)
                    + 0.20 * sinf(2 * .pi * 1450 * sec)
                )
            }

            let opening = Float(0.01 + 0.05 * vEnv * mouthScale)
            let width = Float(0.24 + 0.005 * cosf(0.15 * Float(t)))
            let pxVal = UInt8(clamping: Int(130.0 - 60.0 * vEnv * mouthScale))
            let lip96 = [UInt8](repeating: pxVal, count: LipCutFrame.pixelsPerCrop)
            let face96 = [UInt8](repeating: 120, count: LipCutFrame.pixelsPerCrop)
            let pts = LipMouthPoints(opening: opening, width: width)
            cuts.append(LipCutFrame(
                timestampSeconds: Double(t) / 25.0,
                lip: lip96,
                face: face96,
                faceSeen: true,
                mouthPoints: pts
            ))
        }

        let duration = Double(frameCount) / 25.0
        let snapshot = LipCutTakeSnapshot(
            cameraUID: "cam",
            audioStartTimestamp: 0,
            audioEndTimestamp: duration,
            cuts: cuts
        )
        let crops = LipCropAligner.align(cuts: cuts, windowStart: 0, windowEnd: duration, gridStart: 0)!
        return (samples, crops, snapshot)
    }

    // MARK: - Tests

    /// What Learn my lips and the words the lips left out are judged by is the same
    /// number, without the crops: three quarters of the pictures stay under it.
    func testTheScorerSaysWhatTheMatcherSays() async throws {
        let path = tempDir.appending(path: "ore_sync.bin")
        try Self.makeSyntheticBTS1().write(to: path)
        let weights = try XCTUnwrap(LipReadingPolicy.LocalModelPath(path.path))
        let matcher = OreLipVoiceMatcher(weightsPath: weights)
        let scorer = OreLipSyncScorer(weightsPath: weights)
        for (lag, scale) in [(0, Float(1)), (9, 1), (0, 0)] {
            let take = Self.makeSpeechTake(frameCount: 150, lagFrames: lag, audioScale: scale)
            var frames: [EyesLearningCapture.SyncFrame] = []
            var cuts: [LipCutFrame] = []
            for (index, cut) in take.snapshot.cuts.enumerated() {
                // No picture is like the one before, or it would count as standing still.
                let mouth = (0..<LipMouthPoints.mouthPixels).map { cut.lip[0] &+ UInt8(($0 + index * 7) % 32) }
                let points = try XCTUnwrap(cut.mouthPoints)
                frames.append(.init(
                    timestampSeconds: cut.timestampSeconds, seen: true, mouth18x14: mouth,
                    opening: points.opening, width: points.width
                ))
                cuts.append(LipCutFrame(
                    timestampSeconds: cut.timestampSeconds, lip: cut.lip, face: cut.face, faceSeen: true,
                    mouthPoints: LipMouthPoints(opening: points.opening, width: points.width, mouth18x14: mouth)
                ))
            }
            let crops = try XCTUnwrap(LipCropAligner.align(cuts: cuts, windowStart: 0, windowEnd: 6, gridStart: 0))
            let match = await matcher.match(samples: take.samples, sampleRate: 16_000, crops: crops, snapshot: take.snapshot)
            let signal = try XCTUnwrap(match)
            let score = try XCTUnwrap(scorer.score(samples: take.samples, sampleRate: 16_000, capture: EyesLearningCapture(
                cameraUID: nil, halfInputs: [], halfInputDimension: 0, totalSteps: 0, baseStep: 0, audioStepShift: 0,
                stepSeenMask: [], audioStartTime: 0, syncFrames: frames
            )))
            let seen = zip(signal.mouthMatch, signal.faceSeen).filter(\.1).map { Double($0.0) }
            XCTAssertEqual(seen.count, 150)
            XCTAssertEqual(score.mouthMatchScore, try XCTUnwrap(OreLipSyncScorer.upperQuarter(of: seen)), accuracy: 1e-4)
        }
        XCTAssertEqual(try XCTUnwrap(OreLipSyncScorer.upperQuarter(of: [4, 1, 2])), 3)
        XCTAssertEqual(OreLipSyncScorer.upperQuarter(of: [7]), 7)
        XCTAssertNil(OreLipSyncScorer.upperQuarter(of: []))
    }

    func testNilOrMissingWeightsBehavesLetterForLetterAsToday() async throws {
        // 1. Nil path -> factory returns nil, matcher reports unavailable.
        XCTAssertNil(makeOreLipVoiceMatcher(weightsPath: nil))
        let nilMatcher = OreLipVoiceMatcher(weightsPath: nil)
        XCTAssertFalse(nilMatcher.isAvailable)

        // 2. Missing file -> factory returns nil, matcher reports unavailable.
        let missingPath = try XCTUnwrap(
            LipReadingPolicy.LocalModelPath(tempDir.appending(path: "missing_sync.bin").path)
        )
        XCTAssertNil(makeOreLipVoiceMatcher(weightsPath: missingPath))
        let missingMatcher = OreLipVoiceMatcher(weightsPath: missingPath)
        XCTAssertFalse(missingMatcher.isAvailable)

        // 3. Corrupt file -> unavailable.
        let badURL = tempDir.appending(path: "bad.bin")
        try Data("not a sync model".utf8).write(to: badURL)
        let badPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(badURL.path))
        XCTAssertNil(makeOreLipVoiceMatcher(weightsPath: badPath))

        // 4. Coordinator with missing-weights matcher behaves letter-for-letter identically to voiceMatcher == nil.
        struct FixedAcoustics: LipAcousticClassifying {
            let condition: LipReadingPolicy.AcousticCondition
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { condition }
        }
        struct NoCam: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        struct FixedJoiner: LipPieceJoining {
            var isReady: Bool { true }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                LipPieceJoinResult(joinedText: "the cat sat")
            }
        }

        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(1)
        )
        let take = Self.makeSpeechTake(frameCount: 50, lagFrames: 0)
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]

        for cond in [LipReadingPolicy.AcousticCondition.quiet, .loudRoom, .whisper, .unknown] {
            let srcNil = LipReadingSource(
                config: config, camera: NoCam(), joiner: FixedJoiner(),
                acoustics: FixedAcoustics(condition: cond), voiceMatcher: nil
            )
            let srcMissing = LipReadingSource(
                config: config, camera: NoCam(), joiner: FixedJoiner(),
                acoustics: FixedAcoustics(condition: cond), voiceMatcher: missingMatcher
            )
            let rNil = await LipReadingCoordinator.resolveTake(
                todayText: "the bat sat", todayWords: words, samples: take.samples, engineRun: 1,
                usedVoiceLock: true, needsVoiceLock: true, pictures: { take.snapshot },
                source: srcNil, sessionID: DictationSessionID()
            )
            let rMissing = await LipReadingCoordinator.resolveTake(
                todayText: "the bat sat", todayWords: words, samples: take.samples, engineRun: 1,
                usedVoiceLock: true, needsVoiceLock: true, pictures: { take.snapshot },
                source: srcMissing, sessionID: DictationSessionID()
            )
            XCTAssertEqual(rMissing, rNil, "missing weights must match nil voiceMatcher letter for letter (\(cond))")
        }
    }

    func testLocksMeasuredCameraDelayReportsCostAndPicksMatchingFace() async throws {
        let weights = Self.makeSyntheticBTS1(structuredSync: true, whisperSensitive: false)
        let weightsURL = tempDir.appending(path: "sync.bin")
        try weights.write(to: weightsURL)
        let weightsPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(weightsURL.path))

        let matcher = try XCTUnwrap(makeOreLipVoiceMatcher(weightsPath: weightsPath) as? OreLipVoiceMatcher)
        XCTAssertTrue(matcher.isAvailable)
        XCTAssertGreaterThan(matcher.arenaBytes, 0)

        // 10 s take with +120 ms camera lag (+3 frames).
        let take = Self.makeSpeechTake(frameCount: 250, lagFrames: 3)
        let rawSignal = await matcher.match(
            samples: take.samples, sampleRate: 16_000, crops: take.crops, snapshot: take.snapshot
        )
        let signal = try XCTUnwrap(rawSignal)

        XCTAssertTrue(signal.delayLocked, "sync engine must lock on +120 ms camera lag")
        XCTAssertEqual(try XCTUnwrap(signal.cameraDelayMs), 120.0, accuracy: 20.0)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(signal.computeCostMs), 0.0)
        XCTAssertLessThan(try XCTUnwrap(signal.computeCostMs), 250.0, "10 s sync pass must stay fast")
        XCTAssertEqual(signal.acousticCondition, .speech)
        XCTAssertEqual(matcher.lastStats?.frameCount, 250)

        // Multi-face selection: right face (matching speech) beats wrong face (different speaker rhythm).
        let wrongTake = Self.makeSpeechTake(frameCount: 250, lagFrames: 0, seed: 0xdeadbeef)
        let winner = await matcher.selectFace(
            samples: take.samples,
            sampleRate: 16_000,
            candidates: [
                LipFaceCandidate(id: "stranger", crops: wrongTake.crops),
                LipFaceCandidate(id: "speaker", crops: take.crops),
            ],
            snapshot: take.snapshot,
            requireOwnerVoice: false
        )
        XCTAssertEqual(winner?.candidate.id, "speaker")
    }

    func testDetectsSilentMouthingAndHandsItToLipReadingPolicy() async throws {
        let weights = Self.makeSyntheticBTS1(structuredSync: true, whisperSensitive: true)
        let matcher = OreLipVoiceMatcher(weightsData: weights)
        XCTAssertTrue(matcher.isAvailable)

        // Moving mouth in speech rhythm with completely silent audio -> .silentMouthing.
        let silentTake = Self.makeSpeechTake(frameCount: 100, lagFrames: 0, audioScale: 0.0, mouthScale: 1.0)
        let rawSilent = await matcher.match(
            samples: silentTake.samples, sampleRate: 16_000, crops: silentTake.crops, snapshot: silentTake.snapshot
        )
        let signal = try XCTUnwrap(rawSilent)
        XCTAssertEqual(signal.acousticCondition, .silentMouthing)
        XCTAssertTrue(LipReadingPolicy.AcousticCondition.silentMouthing.warrantsLips)

        // Moving mouth with audible unvoiced whisper breath (low-voicing high-frequency hiss) -> .whisper.
        var whisperSamples = [Float](repeating: 0, count: silentTake.samples.count)
        var rng: UInt32 = 0x13572468
        for i in 0..<whisperSamples.count {
            rng = rng &* 1664525 &+ 1013904223
            let u = Float(rng >> 8) / 16777216.0 - 0.5
            whisperSamples[i] = u * 0.06  // steady breathy hiss (RMS ~ 0.017, unmodulated low-band)
        }
        let rawWhisp = await matcher.match(
            samples: whisperSamples, sampleRate: 16_000, crops: silentTake.crops, snapshot: silentTake.snapshot
        )
        let whispSig = try XCTUnwrap(rawWhisp)
        XCTAssertEqual(whispSig.acousticCondition, .whisper)
        XCTAssertTrue(LipReadingPolicy.AcousticCondition.whisper.warrantsLips)

        // End-to-end through LipReadingCoordinator: sound-only `.unknown` gets promoted to `.silentMouthing`.
        struct SilentSound: LipAcousticClassifying {
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { .unknown }
        }
        struct NoCam: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        struct FixedJoiner: LipPieceJoining {
            var isReady: Bool { true }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                LipPieceJoinResult(joinedText: "hello world")
            }
        }
        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(1)
        )
        let source = LipReadingSource(
            config: config, camera: NoCam(), joiner: FixedJoiner(),
            acoustics: SilentSound(), voiceMatcher: matcher
        )
        let words = [
            ASRResult.Word(text: "hello", start: 0.2, end: 0.8),
            ASRResult.Word(text: "word", start: 1.0, end: 1.6),
        ]
        let resolution = await LipReadingCoordinator.resolveTake(
            todayText: "hello word", todayWords: words, samples: silentTake.samples, engineRun: 1,
            usedVoiceLock: false, needsVoiceLock: false, pictures: { silentTake.snapshot },
            source: source, sessionID: DictationSessionID()
        )
        XCTAssertEqual(resolution, .init(text: "hello world", source: .joined, skipReason: nil))
    }

    func testRunsOnCrop96WithoutPointsAndWithOreMouthLandmarks() async throws {
        let weights = Self.makeSyntheticBTS1(structuredSync: true, whisperSensitive: false)
        let matcher = OreLipVoiceMatcher(weightsData: weights)
        XCTAssertTrue(matcher.isAvailable)

        let base = Self.makeSpeechTake(frameCount: 60, lagFrames: 0)
        // 1. Crop-only 96x96 sequence with nil mouthPoints (proxy fallback in ore_sync_step_crop96).
        let cropOnly = LipCropSequence(
            frameCount: base.crops.frameCount,
            lip: base.crops.lip,
            face: base.crops.face,
            faceSeen: base.crops.faceSeen,
            firstFrameTimestamp: base.crops.firstFrameTimestamp,
            mouthPoints: nil
        )
        let rawProxy = await matcher.match(
            samples: base.samples, sampleRate: 16_000, crops: cropOnly, snapshot: base.snapshot
        )
        let sigProxy = try XCTUnwrap(rawProxy)
        XCTAssertEqual(sigProxy.mouthMatch.count, 60)
        XCTAssertTrue(sigProxy.mouthMatch.allSatisfy(\.isFinite))

        // 2. Landmark points converted via LipMouthPoints.fromLandmarks (ore_mouth_* seam).
        let pts = (0..<60).map { t in
            LipMouthPoints.fromLandmarks(
                leftX: 25, leftY: 50, rightX: 75, rightY: 50,
                innerTopX: 50, innerTopY: 48 - Float(t % 5), innerBottomX: 50, innerBottomY: 52 + Float(t % 5),
                faceWidth: 200, faceHeight: 200
            )
        }
        let withLandmarks = LipCropSequence(
            frameCount: base.crops.frameCount,
            lip: base.crops.lip,
            face: base.crops.face,
            faceSeen: base.crops.faceSeen,
            firstFrameTimestamp: base.crops.firstFrameTimestamp,
            mouthPoints: pts
        )
        let rawPts = await matcher.match(
            samples: base.samples, sampleRate: 16_000, crops: withLandmarks, snapshot: base.snapshot
        )
        let sigPts = try XCTUnwrap(rawPts)
        XCTAssertEqual(sigPts.mouthMatch.count, 60)
        XCTAssertEqual(sigPts.rawOwnerLogit?.count, 60)
        // rawOwnerLogit preserves unshifted owner_logit (mouthMatch = rawOwnerLogit - thrWord, thrWord = -1.0).
        if let raw = sigPts.rawOwnerLogit {
            for t in 0..<60 {
                XCTAssertEqual(sigPts.mouthMatch[t], raw[t] - (-1.0), accuracy: 1e-5)
            }
        }
        XCTAssertTrue(sigPts.mouthMatch.allSatisfy(\.isFinite))
        XCTAssertNotNil(sigPts.computeCostMs)
    }
}
