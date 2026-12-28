import XCTest
@testable import DictationCore

final class LipVoiceMatchGateTests: XCTestCase {
    private let gate = LipVoiceMatchGate()

    func testAllowsWhenMouthMatchesSoundAndOwnerVoiceCoOccurs() {
        // 2.0 s take: 50 visual frames at 25 Hz, 25 voice steps at 12.5 Hz (80 ms).
        let signal = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: 1.4, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: .init(stepSimilarities: [Float](repeating: 0.58, count: 25))
        )
        let decision = gate.evaluate(signal, requireOwnerVoice: true)
        XCTAssertTrue(decision.allowsLips)
        XCTAssertNil(decision.reason)
        XCTAssertEqual(decision.visibleFraction, 1.0, accuracy: 1e-9)
        XCTAssertEqual(decision.bestMouthMatch ?? 0, 1.4, accuracy: 1e-5)
        XCTAssertEqual(decision.bestCoOccurringVoiceLikeness ?? 0, 0.58, accuracy: 1e-5)
        XCTAssertGreaterThan(decision.combinedScore ?? 0, 0)
    }

    func testRejectsSomebodyElsesFaceEvenWhenOwnerVoiceIsStrong() {
        // Owner speaks clearly (voice likeness 0.75), but camera shows someone else's face
        // whose mouth does not match the sound (Light-ASD score -2.2).
        // A compensatory sum (-2.2 + 20 * (0.75 - 0.30) = +6.8) would have wrongly allowed lips!
        let signal = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: -2.2, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: .init(stepSimilarities: [Float](repeating: 0.75, count: 25))
        )
        let decision = gate.evaluate(signal, requireOwnerVoice: true)
        XCTAssertFalse(decision.allowsLips)
        XCTAssertEqual(decision.reason, .mouthDoesNotMatchSound)
    }

    func testRejectsStrangerTalkingDirectlyToCamera() {
        // Stranger's mouth matches the stranger's speech (+2.1), but Voice Lock likeness is low (0.12).
        let signal = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: 2.1, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: .init(stepSimilarities: [Float](repeating: 0.12, count: 25))
        )
        let decision = gate.evaluate(signal, requireOwnerVoice: true)
        XCTAssertFalse(decision.allowsLips)
        XCTAssertEqual(decision.reason, .voiceNotOwner)
    }

    func testRejectsTemporalSplitWhereStrangerMovesMouthFirstAndOwnerSpeaksLater() {
        // 4.0 s take (100 visual frames, 50 voice steps):
        // First 2.0 s: stranger on camera (mouth +2.0, voice 0.05).
        // Last 2.0 s: owner speaks off-camera while visible mouth is silent (mouth -2.0, voice 0.72).
        // Global maxima of both signals would pass separately, but they NEVER go together!
        let mouth = [Float](repeating: 2.0, count: 40) + [Float](repeating: -2.0, count: 60)
        let voice = [Float](repeating: 0.05, count: 25) + [Float](repeating: 0.72, count: 25)
        let signal = LipVoiceMatchGate.Signal(
            mouthMatch: mouth,
            faceSeen: [Bool](repeating: true, count: 100),
            ownerVoice: .init(stepSimilarities: voice)
        )
        let decision = gate.evaluate(signal, requireOwnerVoice: true)
        XCTAssertFalse(decision.allowsLips)
        XCTAssertEqual(decision.reason, .mouthAndVoiceNotTogether)
    }

    func testRejectsInsufficientFaceVisibilityAndSingleFrameSpike() {
        // Less than half of frames have a face seen.
        let lowVis = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: 2.0, count: 50),
            faceSeen: [Bool](repeating: true, count: 10) + [Bool](repeating: false, count: 40),
            ownerVoice: .init(stepSimilarities: [Float](repeating: 0.65, count: 25))
        )
        let visDecision = gate.evaluate(lowVis, requireOwnerVoice: true)
        XCTAssertFalse(visDecision.allowsLips)
        XCTAssertEqual(visDecision.reason, .insufficientFaceVisibility)

        // Single positive glitch frame (+1.5) inside a -1.0 background is damped by k=5 smoothing to -0.5.
        var spiked = [Float](repeating: -1.0, count: 50)
        spiked[25] = 1.5
        let spikeSignal = LipVoiceMatchGate.Signal(
            mouthMatch: spiked,
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: .init(stepSimilarities: [Float](repeating: 0.65, count: 25))
        )
        let spikeDecision = gate.evaluate(spikeSignal, requireOwnerVoice: true)
        XCTAssertFalse(spikeDecision.allowsLips)
        XCTAssertEqual(spikeDecision.reason, .mouthDoesNotMatchSound)
    }

    func testMissingOwnerVoiceFailsClosedWhenRequiredAndAllowsMouthOnlyWhenNotRequired() {
        let signal = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: 1.2, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: nil
        )
        XCTAssertEqual(gate.evaluate(signal, requireOwnerVoice: true).reason, .ownerVoiceUnavailable)
        XCTAssertFalse(gate.evaluate(signal, requireOwnerVoice: true).allowsLips)
        XCTAssertTrue(gate.evaluate(signal, requireOwnerVoice: false).allowsLips)

        let badMouth = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: -1.2, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: nil
        )
        XCTAssertFalse(gate.evaluate(badMouth, requireOwnerVoice: false).allowsLips)
        XCTAssertEqual(gate.evaluate(badMouth, requireOwnerVoice: false).reason, .mouthDoesNotMatchSound)
    }

    func testParsesFourColumnFDDTAndRejectsEmptyOrNonFiniteSignals() throws {
        // 25 rows x 4 columns: [sim_short, sim_long, rel_energy, voiced]
        var fddt: [Float] = []
        for _ in 0..<25 {
            fddt.append(contentsOf: [0.20, 0.55, 0.1, 1.0])
        }
        let voice = try XCTUnwrap(LipVoiceMatchGate.VoiceLikeness(fddt: fddt))
        XCTAssertEqual(voice.shortWindow.count, 25)
        XCTAssertEqual(voice.longWindow.count, 25)
        let signal = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: 0.9, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: voice
        )
        // max(sim_short=0.20, sim_long=0.55) = 0.55 >= 0.30 -> allowed.
        XCTAssertTrue(gate.evaluate(signal, requireOwnerVoice: true).allowsLips)

        // Malformed FDDT stride rejected.
        XCTAssertNil(LipVoiceMatchGate.VoiceLikeness(fddt: [0.5, 0.5, 0.5]))

        // Empty and non-finite signals rejected cleanly.
        let empty = LipVoiceMatchGate.Signal(mouthMatch: [], faceSeen: [])
        XCTAssertEqual(gate.evaluate(empty).reason, .noSignal)
        let nans = LipVoiceMatchGate.Signal(mouthMatch: [.nan, .infinity], faceSeen: [true, true])
        XCTAssertEqual(gate.evaluate(nans).reason, .noSignal)
    }

    func testCoordinatorSeamSkipsLipReaderWhenVoiceMatcherRejectsSomebodyElsesFace() async {
        struct StubAcoustics: LipAcousticClassifying {
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { .loudRoom }
        }
        struct StubCamera: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        final class SpyJoiner: LipPieceJoining, @unchecked Sendable {
            private let lock = NSLock()
            private var _readyCalls = 0
            private var _joinCalls = 0
            var readyCalls: Int { lock.withLock { _readyCalls } }
            var joinCalls: Int { lock.withLock { _joinCalls } }
            var isReady: Bool { lock.withLock { _readyCalls += 1; return true } }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                lock.withLock { _joinCalls += 1 }
                return LipPieceJoinResult(joinedText: "the cat sat")
            }
        }
        struct FixedMatcher: LipVoiceMatching {
            let signal: LipVoiceMatchGate.Signal?
            func match(
                samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot
            ) async -> LipVoiceMatchGate.Signal? { signal }
        }

        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(1)
        )
        let samples = [Float](repeating: 0.2, count: 32_000)
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let cuts = (0..<50).map { i in
            LipCutFrame(
                timestampSeconds: Double(i) / 25.0,
                lip: [UInt8](repeating: 10, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 10, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let snapshot = LipCutTakeSnapshot(cameraUID: "cam", audioStartTimestamp: 0, audioEndTimestamp: 2, cuts: cuts)

        // 1. Somebody else's face: rejected before touching joiner.isReady or joinPiece!
        let rejectedJoiner = SpyJoiner()
        let badSource = LipReadingSource(
            config: config,
            camera: StubCamera(),
            joiner: rejectedJoiner,
            acoustics: StubAcoustics(),
            voiceMatcher: FixedMatcher(signal: LipVoiceMatchGate.Signal(
                mouthMatch: [Float](repeating: -1.8, count: 50),
                faceSeen: [Bool](repeating: true, count: 50),
                ownerVoice: .init(stepSimilarities: [Float](repeating: 0.70, count: 25))
            ))
        )
        let rejected = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat",
            todayWords: words,
            samples: samples,
            engineRun: 1,
            usedVoiceLock: true,
            needsVoiceLock: true,
            pictures: { snapshot },
            source: badSource,
            sessionID: DictationSessionID()
        )
        XCTAssertEqual(rejected, .init(text: "the bat sat", source: .today, skipReason: .mouthVoiceMismatch))
        XCTAssertEqual(rejectedJoiner.readyCalls, 0, "mismatched face must never load or check lip reader")
        XCTAssertEqual(rejectedJoiner.joinCalls, 0)

        // 2. Owner's matching mouth + owner's voice: allowed to reach joiner.
        let allowedJoiner = SpyJoiner()
        let goodSource = LipReadingSource(
            config: config,
            camera: StubCamera(),
            joiner: allowedJoiner,
            acoustics: StubAcoustics(),
            voiceMatcher: FixedMatcher(signal: LipVoiceMatchGate.Signal(
                mouthMatch: [Float](repeating: 1.8, count: 50),
                faceSeen: [Bool](repeating: true, count: 50),
                ownerVoice: .init(stepSimilarities: [Float](repeating: 0.70, count: 25))
            ))
        )
        let allowed = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat",
            todayWords: words,
            samples: samples,
            engineRun: 1,
            usedVoiceLock: true,
            needsVoiceLock: true,
            pictures: { snapshot },
            source: goodSource,
            sessionID: DictationSessionID()
        )
        XCTAssertEqual(allowed, .init(text: "the cat sat", source: .joined, skipReason: nil))
        XCTAssertEqual(allowedJoiner.readyCalls, 1)
        XCTAssertEqual(allowedJoiner.joinCalls, 1)
    }

    func testNilAndUnavailableVoiceMatcherBehaveLetterForLetterIdenticalToToday() async {
        struct FixedAcoustics: LipAcousticClassifying {
            let condition: LipReadingPolicy.AcousticCondition
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { condition }
        }
        struct StubCamera: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        struct UnavailableMatcher: LipVoiceMatching {
            var isAvailable: Bool { false }
            func match(
                samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot
            ) async -> LipVoiceMatchGate.Signal? {
                XCTFail("unavailable matcher (missing weights) must never be called")
                return nil
            }
        }
        final class RecordingJoiner: LipPieceJoining, @unchecked Sendable {
            private let lock = NSLock()
            private var _crops: [LipCropSequence] = []
            var crops: [LipCropSequence] { lock.withLock { _crops } }
            var isReady: Bool { true }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                lock.withLock { _crops.append(request.crops) }
                return LipPieceJoinResult(joinedText: "the cat sat")
            }
        }

        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(1)
        )
        let samples = [Float](repeating: 0.2, count: 32_000)
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        let cuts = (0..<50).map { i in
            LipCutFrame(
                timestampSeconds: Double(i) / 25.0,
                lip: [UInt8](repeating: UInt8(i & 0xFF), count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: UInt8(i & 0xFF), count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let snapshot = LipCutTakeSnapshot(cameraUID: "cam", audioStartTimestamp: 0, audioEndTimestamp: 2, cuts: cuts)

        for cond in [LipReadingPolicy.AcousticCondition.quiet, .loudRoom, .whisper, .unknown] {
            let nilJoiner = RecordingJoiner()
            let unavailJoiner = RecordingJoiner()

            let nilSource = LipReadingSource(
                config: config, camera: StubCamera(), joiner: nilJoiner,
                acoustics: FixedAcoustics(condition: cond), voiceMatcher: nil
            )
            let unavailSource = LipReadingSource(
                config: config, camera: StubCamera(), joiner: unavailJoiner,
                acoustics: FixedAcoustics(condition: cond), voiceMatcher: UnavailableMatcher()
            )

            let resNil = await LipReadingCoordinator.resolveTake(
                todayText: "the bat sat", todayWords: words, samples: samples, engineRun: 1,
                usedVoiceLock: true, needsVoiceLock: true, pictures: { snapshot },
                source: nilSource, sessionID: DictationSessionID()
            )
            let resUnavail = await LipReadingCoordinator.resolveTake(
                todayText: "the bat sat", todayWords: words, samples: samples, engineRun: 1,
                usedVoiceLock: true, needsVoiceLock: true, pictures: { snapshot },
                source: unavailSource, sessionID: DictationSessionID()
            )
            XCTAssertEqual(resUnavail, resNil, "condition=\(cond) must match nil voiceMatcher letter for letter")
            XCTAssertEqual(unavailJoiner.crops, nilJoiner.crops, "crops for condition=\(cond) must match byte for byte")
        }
    }

    func testCoordinatorAppliesLockedCameraDelayAndPromotesSilentMouthing() async {
        struct FixedAcoustics: LipAcousticClassifying {
            let condition: LipReadingPolicy.AcousticCondition
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { condition }
        }
        struct StubCamera: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        struct FixedMatcher: LipVoiceMatching {
            let signal: LipVoiceMatchGate.Signal
            func match(
                samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot
            ) async -> LipVoiceMatchGate.Signal? { signal }
        }
        final class CapturingJoiner: LipPieceJoining, @unchecked Sendable {
            private let lock = NSLock()
            private var _firstLipPixels: [UInt8] = []
            var firstLipPixels: [UInt8] { lock.withLock { _firstLipPixels } }
            var isReady: Bool { true }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                let firstBytes = (0..<request.crops.frameCount).map {
                    request.crops.lip[$0 * LipCropSequence.pixelsPerFrame]
                }
                lock.withLock { _firstLipPixels = firstBytes }
                return LipPieceJoinResult(joinedText: "the cat sat")
            }
        }

        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(1)
        )
        let samples = [Float](repeating: 0.0, count: 32_000)
        let words = [
            ASRResult.Word(text: "the", start: 0.1, end: 0.4),
            ASRResult.Word(text: "bat", start: 0.5, end: 0.9),
            ASRResult.Word(text: "sat", start: 1.0, end: 1.4),
        ]
        // Stamp frame index k into cut k so we can verify exact +120 ms (3 frame) delay shift.
        let cuts = (0..<56).map { i in
            LipCutFrame(
                timestampSeconds: Double(i) / 25.0,
                lip: [UInt8](repeating: UInt8(i), count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: UInt8(i), count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let snapshot = LipCutTakeSnapshot(cameraUID: "cam", audioStartTimestamp: 0, audioEndTimestamp: 2.0, cuts: cuts)

        // 1. Locked +120 ms lag + silentMouthing promotes sound-only `.unknown` and shifts frame 0 to cut 3.
        let shiftedJoiner = CapturingJoiner()
        let shiftedSource = LipReadingSource(
            config: config,
            camera: StubCamera(),
            joiner: shiftedJoiner,
            acoustics: FixedAcoustics(condition: .unknown),
            voiceMatcher: FixedMatcher(signal: LipVoiceMatchGate.Signal(
                mouthMatch: [Float](repeating: -0.5, count: 50),
                faceSeen: [Bool](repeating: true, count: 50),
                cameraDelayMs: 120.0,
                delayLocked: true,
                acousticCondition: .silentMouthing,
                computeCostMs: 1.2
            ))
        )
        let shiftedRes = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: false, needsVoiceLock: false, pictures: { snapshot },
            source: shiftedSource, sessionID: DictationSessionID()
        )
        XCTAssertEqual(shiftedRes, .init(text: "the cat sat", source: .joined, skipReason: nil))
        XCTAssertEqual(shiftedJoiner.firstLipPixels.first, 3, "locked +120 ms camera lag must pull frame +3 onto slot 0")

        // 2. Unlocked lag must NOT shift frames.
        let unlockedJoiner = CapturingJoiner()
        let unlockedSource = LipReadingSource(
            config: config,
            camera: StubCamera(),
            joiner: unlockedJoiner,
            acoustics: FixedAcoustics(condition: .loudRoom),
            voiceMatcher: FixedMatcher(signal: LipVoiceMatchGate.Signal(
                mouthMatch: [Float](repeating: 1.5, count: 50),
                faceSeen: [Bool](repeating: true, count: 50),
                cameraDelayMs: 120.0,
                delayLocked: false,
                acousticCondition: .speech,
                computeCostMs: 1.1
            ))
        )
        let unlockedRes = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: false, needsVoiceLock: false, pictures: { snapshot },
            source: unlockedSource, sessionID: DictationSessionID()
        )
        XCTAssertEqual(unlockedRes, .init(text: "the cat sat", source: .joined, skipReason: nil))
        XCTAssertEqual(unlockedJoiner.firstLipPixels.first, 0, "unlocked lag must leave crop alignment untouched")

        // 3. Normal voiced speech in a quiet room must stay skipped (.quietRoom).
        let quietJoiner = CapturingJoiner()
        let quietSource = LipReadingSource(
            config: config,
            camera: StubCamera(),
            joiner: quietJoiner,
            acoustics: FixedAcoustics(condition: .quiet),
            voiceMatcher: FixedMatcher(signal: LipVoiceMatchGate.Signal(
                mouthMatch: [Float](repeating: 1.5, count: 50),
                faceSeen: [Bool](repeating: true, count: 50),
                acousticCondition: .speech
            ))
        )
        let quietRes = await LipReadingCoordinator.resolveTake(
            todayText: "the bat sat", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: false, needsVoiceLock: false, pictures: { snapshot },
            source: quietSource, sessionID: DictationSessionID()
        )
        XCTAssertEqual(quietRes, .init(text: "the bat sat", source: .today, skipReason: .quietRoom))
        XCTAssertTrue(quietJoiner.firstLipPixels.isEmpty)
    }

    func testSelectFacePicksFaceThatBelongsToVoice() async {
        struct MapMatcher: LipVoiceMatching {
            let scoresByFirstPixel: [UInt8: Float]
            func match(
                samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot
            ) async -> LipVoiceMatchGate.Signal? {
                let tag = crops.lip.first ?? 0
                let score = scoresByFirstPixel[tag] ?? -2.0
                return LipVoiceMatchGate.Signal(
                    mouthMatch: [Float](repeating: score, count: crops.frameCount),
                    faceSeen: crops.faceSeen,
                    ownerVoice: .init(stepSimilarities: [Float](repeating: 0.65, count: 25))
                )
            }
        }
        func makeCandidate(id: String, tag: UInt8) -> LipFaceCandidate {
            let n = 50
            let crops = LipCropSequence(
                frameCount: n,
                lip: [UInt8](repeating: tag, count: n * LipCropSequence.pixelsPerFrame),
                face: [UInt8](repeating: tag, count: n * LipCropSequence.pixelsPerFrame),
                faceSeen: [Bool](repeating: true, count: n),
                firstFrameTimestamp: 0
            )
            return LipFaceCandidate(id: id, crops: crops)
        }

        let matcher = MapMatcher(scoresByFirstPixel: [1: -1.8, 2: 2.1, 3: 0.4])
        let winner = await matcher.selectFace(
            samples: [Float](repeating: 0.1, count: 32_000),
            sampleRate: 16_000,
            candidates: [makeCandidate(id: "left", tag: 1), makeCandidate(id: "center", tag: 2), makeCandidate(id: "right", tag: 3)],
            snapshot: .empty,
            requireOwnerVoice: true
        )
        XCTAssertEqual(winner?.candidate.id, "center")
        XCTAssertEqual(winner?.decision.allowsLips, true)
    }

    func testSeeingLockRuleMatchesFrozenRound5PythonVectors() {
        let rule = LipVoiceMatchGate.SeeingLockRule.default
        let sigVis = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: 1.0, count: 50),
            faceSeen: [Bool](repeating: true, count: 50)
        )

        // High-likeness owner (enroll=0.72): vRef = 0.75*0.72 + 0.25*0.631822 = 0.697956.
        let hiNoCam = rule.calibrateTake(signal: nil, enrollmentLikeness: 0.72)
        XCTAssertTrue(hiNoCam.hasMark)
        XCTAssertFalse(hiNoCam.hasVisibleFace)
        XCTAssertEqual(hiNoCam.voiceRef, 0.697956, accuracy: 1e-5)
        XCTAssertEqual(
            rule.score(voiceLikeness: 0.10, mouthLogit: 0.0, faceSeen: false, anchor: hiNoCam),
            0.057013,
            accuracy: 1e-5
        )
        XCTAssertFalse(rule.keepWord(voiceLikeness: 0.10, mouthLogit: 0.0, faceSeen: false, anchor: hiNoCam))

        let hiCam = rule.calibrateTake(signal: sigVis, enrollmentLikeness: 0.72)
        XCTAssertTrue(hiCam.hasMark)
        XCTAssertTrue(hiCam.hasVisibleFace)
        XCTAssertEqual(
            rule.score(voiceLikeness: 0.16, mouthLogit: -2.5, faceSeen: true, anchor: hiCam),
            -0.018272,
            accuracy: 1e-5
        )
        XCTAssertFalse(rule.keepWord(voiceLikeness: 0.16, mouthLogit: -2.5, faceSeen: true, anchor: hiCam))
        XCTAssertEqual(
            rule.score(voiceLikeness: 0.14, mouthLogit: 1.5, faceSeen: true, anchor: hiCam),
            0.082434,
            accuracy: 1e-5
        )
        XCTAssertTrue(rule.keepWord(voiceLikeness: 0.14, mouthLogit: 1.5, faceSeen: true, anchor: hiCam))

        // Low-likeness owner (enroll=0.50): vRef = 0.75*0.50 + 0.25*0.631822 = 0.532956.
        let loNoCam = rule.calibrateTake(signal: nil, enrollmentLikeness: 0.50)
        XCTAssertEqual(loNoCam.voiceRef, 0.532956, accuracy: 1e-5)
        XCTAssertEqual(
            rule.score(voiceLikeness: 0.04, mouthLogit: 0.0, faceSeen: false, anchor: loNoCam),
            0.104263,
            accuracy: 1e-5
        )
        XCTAssertTrue(rule.keepWord(voiceLikeness: 0.04, mouthLogit: 0.0, faceSeen: false, anchor: loNoCam))

        let loCam = rule.calibrateTake(signal: sigVis, enrollmentLikeness: 0.50)
        XCTAssertEqual(
            rule.score(voiceLikeness: 0.06, mouthLogit: -2.5, faceSeen: true, anchor: loCam),
            -0.011022,
            accuracy: 1e-5
        )
        XCTAssertTrue(rule.keepWord(voiceLikeness: 0.06, mouthLogit: -2.5, faceSeen: true, anchor: loCam))
        XCTAssertEqual(
            rule.score(voiceLikeness: -0.02, mouthLogit: -2.5, faceSeen: true, anchor: loCam),
            -0.091022,
            accuracy: 1e-5
        )
        XCTAssertFalse(rule.keepWord(voiceLikeness: -0.02, mouthLogit: -2.5, faceSeen: true, anchor: loCam))
    }

    func testSeeingLockRuleWithoutMarkIsBitForBitIdenticalToToday() {
        let rule = LipVoiceMatchGate.SeeingLockRule.default
        let voiceThreshold = 0.025

        // Even with a visible closed-mouth face, nil enrollmentLikeness yields .noMark
        // (within-take I4 is removed) and stays bit-for-bit identical to Voice Lock alone.
        let visibleSig = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: -4.0, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: .init(stepSimilarities: [Float](repeating: 0.60, count: 25), enrollmentLikeness: nil)
        )
        let noMarkAnchor = rule.calibrateTake(signal: visibleSig, enrollmentLikeness: nil)
        XCTAssertFalse(noMarkAnchor.hasMark)
        XCTAssertEqual(noMarkAnchor, .noMark)

        let edgeValues: [Double] = [
            -0.5, -0.001, -0.0, 0.0, 1e-310, 0.018163, 0.018164, 0.024999,
            0.025, 0.025001, 0.12, 0.45, 0.99, .infinity, -.infinity,
        ]
        for v in edgeValues {
            let expectedKeep = v >= voiceThreshold
            let s = rule.score(voiceLikeness: v, mouthLogit: -4.2, faceSeen: true, anchor: noMarkAnchor)
            XCTAssertEqual(s.bitPattern, v.bitPattern, "without mark, score must match raw voiceLikeness bit-for-bit")
            XCTAssertEqual(
                rule.keepWord(voiceLikeness: v, mouthLogit: -4.2, faceSeen: true, anchor: noMarkAnchor, voiceOnlyThreshold: voiceThreshold),
                expectedKeep
            )
        }
    }

    func testSeeingLockRuleFilterWordsWithMarkWorksWithAndWithoutFaceAndLeavesUnmarkedUntouched() async {
        let rule = LipVoiceMatchGate.SeeingLockRule.default
        let words = [
            ASRResult.Word(text: "hey", start: 0.05, end: 0.30),
            ASRResult.Word(text: "stranger", start: 0.35, end: 0.65),
            ASRResult.Word(text: "open", start: 1.25, end: 1.55),
            ASRResult.Word(text: "notes", start: 1.60, end: 1.95),
        ]

        // 2.2 s take: first 1.2 s stranger (v=0.09, raw logit=-2.5), last 1.0 s owner (v=0.65, raw logit=+1.6).
        // For enroll=0.72:
        // - M_NoCam drops v=0.09 (v_cal=0.047 < 0.063814) and keeps v=0.65.
        // - Without mark (enrollmentLikeness == nil): keeps ALL words letter for letter!
        let rawLogits: [Float] = [Float](repeating: -2.5, count: 30) + [Float](repeating: 1.6, count: 25)
        let centeredMouth = rawLogits.map { $0 + 3.3 }
        var fddt: [Float] = []
        for s in 0..<28 {
            let sim: Float = s < 15 ? 0.09 : 0.65
            fddt.append(contentsOf: [sim, sim, 0.0, 1.0])
        }

        // 1. Without a mark (enrollmentLikeness == nil): letter-for-letter today's words (I4 removed!).
        let unmarkedVoice = LipVoiceMatchGate.VoiceLikeness(fddt: fddt, enrollmentLikeness: nil)!
        let unmarkedSig = LipVoiceMatchGate.Signal(
            mouthMatch: centeredMouth,
            faceSeen: [Bool](repeating: true, count: 55),
            ownerVoice: unmarkedVoice,
            rawOwnerLogit: rawLogits
        )
        let outUnmarked = rule.filterWords(words: words, signal: unmarkedSig)
        XCTAssertFalse(outUnmarked.anchor.hasMark)
        XCTAssertFalse(outUnmarked.didDropWords)
        XCTAssertFalse(outUnmarked.preventedEmptyTake)
        XCTAssertEqual(outUnmarked.keptIndices, [0, 1, 2, 3])

        // 2. With a mark and NO camera (`signal == nil`): M_NoCam works without a face!
        let markedVoice = LipVoiceMatchGate.VoiceLikeness(fddt: fddt, enrollmentLikeness: 0.72)!
        let outNoCam = rule.filterWords(words: words, ownerVoice: markedVoice, signal: nil)
        XCTAssertTrue(outNoCam.anchor.hasMark)
        XCTAssertFalse(outNoCam.anchor.hasVisibleFace)
        XCTAssertTrue(outNoCam.didDropWords)
        XCTAssertFalse(outNoCam.preventedEmptyTake)
        XCTAssertEqual(outNoCam.keptIndices, [2, 3])

        // 3. With a mark and NO face seen (`faceSeen` all false): same frozen M_NoCam behavior!
        let noFaceSig = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: -2.5, count: 55),
            faceSeen: [Bool](repeating: false, count: 55),
            ownerVoice: markedVoice,
            rawOwnerLogit: [Float](repeating: -2.5, count: 55)
        )
        let outNoFace = rule.filterWords(words: words, signal: noFaceSig)
        XCTAssertTrue(outNoFace.anchor.hasMark)
        XCTAssertFalse(outNoFace.anchor.hasVisibleFace)
        XCTAssertTrue(outNoFace.didDropWords)
        XCTAssertEqual(outNoFace.keptIndices, [2, 3])

        // 4. With a mark and visible face (`M_Cam`): drops closed-mouth stranger at v=0.16 that M_NoCam kept!
        var borderlineFDDT: [Float] = []
        for s in 0..<28 {
            let sim: Float = s < 15 ? 0.16 : 0.65
            borderlineFDDT.append(contentsOf: [sim, sim, 0.0, 1.0])
        }
        let borderlineVoice = LipVoiceMatchGate.VoiceLikeness(fddt: borderlineFDDT, enrollmentLikeness: 0.72)!
        let outBorderlineNoCam = rule.filterWords(words: words, ownerVoice: borderlineVoice, signal: nil)
        XCTAssertEqual(outBorderlineNoCam.keptIndices, [0, 1, 2, 3], "M_NoCam alone keeps v=0.16 (v_cal=0.117 >= 0.0638)")
        let borderlineCamSig = LipVoiceMatchGate.Signal(
            mouthMatch: centeredMouth,
            faceSeen: [Bool](repeating: true, count: 55),
            ownerVoice: borderlineVoice,
            rawOwnerLogit: rawLogits
        )
        let outBorderlineCam = rule.filterWords(words: words, signal: borderlineCamSig)
        XCTAssertTrue(outBorderlineCam.anchor.hasVisibleFace)
        XCTAssertTrue(outBorderlineCam.didDropWords)
        XCTAssertFalse(outBorderlineCam.preventedEmptyTake)
        XCTAssertEqual(outBorderlineCam.keptIndices, [2, 3], "M_Cam closed-mouth veto drops v=0.16 stranger")

        // 5. Never empty a take because of the mouth alone: all words kept by M_NoCam (v=0.16)
        //    but all vetoed by closed mouth (-2.5) -> restores M_NoCam words!
        var allBorderlineFDDT: [Float] = []
        for _ in 0..<28 { allBorderlineFDDT.append(contentsOf: [0.16, 0.16, 0.0, 1.0]) }
        let allMouthVetoSig = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: -2.5, count: 55),
            faceSeen: [Bool](repeating: true, count: 55),
            ownerVoice: LipVoiceMatchGate.VoiceLikeness(fddt: allBorderlineFDDT, enrollmentLikeness: 0.72),
            rawOwnerLogit: [Float](repeating: -2.5, count: 55)
        )
        let nonEmptyOut = rule.filterWords(words: words, signal: allMouthVetoSig)
        XCTAssertFalse(nonEmptyOut.didDropWords)
        XCTAssertTrue(nonEmptyOut.preventedEmptyTake)
        XCTAssertEqual(nonEmptyOut.keptIndices, [0, 1, 2, 3])

        // 6. Coordinator end-to-end in a quiet room:
        //    (a) unmarked -> letter-for-letter today's text (I4 removed)
        //    (b) marked + visible face -> drops strangers via M_Cam without touching joiner
        //    (c) marked + NO face -> drops strangers via M_NoCam without touching joiner
        //    (d) mouth alone would empty take -> keeps today's text
        struct QuietSound: LipAcousticClassifying {
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { .quiet }
        }
        struct NoCam: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        final class NeverCalledJoiner: LipPieceJoining, @unchecked Sendable {
            private let lock = NSLock()
            private var _calls = 0
            var calls: Int { lock.withLock { _calls } }
            var isReady: Bool { lock.withLock { _calls += 1; return true } }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                lock.withLock { _calls += 1 }
                return LipPieceJoinResult(joinedText: "should not run")
            }
        }
        struct FixedSigMatcher: LipVoiceMatching {
            let sig: LipVoiceMatchGate.Signal
            func match(samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot) async -> LipVoiceMatchGate.Signal? {
                sig
            }
        }

        let config = LipReadingPolicy.Configuration(
            isSwitchOn: true,
            developerModelPath: "/tmp/local-flare-q8.gguf",
            isModelFilePresent: true,
            isPlatformSupported: true,
            deadline: .seconds(1)
        )
        let samples = [Float](repeating: 0.05, count: 35_200)
        let cuts = (0..<55).map { i in
            LipCutFrame(
                timestampSeconds: Double(i) / 25.0,
                lip: [UInt8](repeating: 10, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 10, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
        let snapshot = LipCutTakeSnapshot(cameraUID: "cam", audioStartTimestamp: 0, audioEndTimestamp: 2.2, cuts: cuts)
        let noFaceSnapshot = LipCutTakeSnapshot(
            cameraUID: "cam", audioStartTimestamp: 0, audioEndTimestamp: 2.2,
            cuts: (0..<55).map { LipCutFrame.unseen(at: Double($0) / 25.0) }
        )

        let quietJoiner = NeverCalledJoiner()

        // (a) Unmarked -> untouched letter for letter.
        let srcUnmarked = LipReadingSource(
            config: config, camera: NoCam(), joiner: quietJoiner,
            acoustics: QuietSound(), voiceMatcher: FixedSigMatcher(sig: unmarkedSig)
        )
        let unmarkedRes = await LipReadingCoordinator.resolveTake(
            todayText: "hey stranger open notes", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: true, needsVoiceLock: true, pictures: { snapshot },
            source: srcUnmarked, sessionID: DictationSessionID()
        )
        XCTAssertEqual(unmarkedRes, .init(text: "hey stranger open notes", source: .today, skipReason: .quietRoom))

        // (b) Marked + visible face -> drops stranger words via M_Cam without touching joiner.
        let srcCam = LipReadingSource(
            config: config, camera: NoCam(), joiner: quietJoiner,
            acoustics: QuietSound(), voiceMatcher: FixedSigMatcher(sig: borderlineCamSig)
        )
        let camRes = await LipReadingCoordinator.resolveTake(
            todayText: "hey stranger open notes", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: true, needsVoiceLock: true, pictures: { snapshot },
            source: srcCam, sessionID: DictationSessionID()
        )
        XCTAssertEqual(camRes, .init(text: "open notes", source: .joined, skipReason: nil))

        // (c) Marked + NO face seen -> drops stranger words via M_NoCam without touching joiner!
        let srcNoFace = LipReadingSource(
            config: config, camera: NoCam(), joiner: quietJoiner,
            acoustics: QuietSound(),
            voiceMatcher: FixedSigMatcher(sig: borderlineCamSig),
            ownerVoiceProvider: { _, _ in markedVoice }
        )
        let noFaceRes = await LipReadingCoordinator.resolveTake(
            todayText: "hey stranger open notes", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: true, needsVoiceLock: true, pictures: { noFaceSnapshot },
            source: srcNoFace, sessionID: DictationSessionID()
        )
        XCTAssertEqual(noFaceRes, .init(text: "open notes", source: .joined, skipReason: nil))

        // (d) Mouth alone would empty take -> keeps today's text.
        let srcAllVeto = LipReadingSource(
            config: config, camera: NoCam(), joiner: quietJoiner,
            acoustics: QuietSound(), voiceMatcher: FixedSigMatcher(sig: allMouthVetoSig)
        )
        let emptyGuarded = await LipReadingCoordinator.resolveTake(
            todayText: "hey stranger open notes", todayWords: words, samples: samples, engineRun: 1,
            usedVoiceLock: true, needsVoiceLock: true, pictures: { snapshot },
            source: srcAllVeto, sessionID: DictationSessionID()
        )
        XCTAssertEqual(emptyGuarded, .init(text: "hey stranger open notes", source: .today, skipReason: .quietRoom))
        XCTAssertEqual(quietJoiner.calls, 0, "quiet SeeingLock filtering must never touch lip reader")
    }

    func testEnrollmentSelfLikenessMedianAndSyncWeightsCandidatesAndProfileCoding() throws {
        // 1. Median over voiced steps only (ignores unvoiced zeros).
        let fddt: [Float] = [
            0.0, 0.0, 0.0, 0.0,  // unvoiced -> ignored
            0.30, 0.40, 0.0, 1.0,
            0.50, 0.45, 0.0, 1.0,
            0.70, 0.60, 0.0, 1.0,
        ]
        let voice = try XCTUnwrap(LipVoiceMatchGate.VoiceLikeness(fddt: fddt))
        XCTAssertEqual(
            try XCTUnwrap(LipVoiceMatchGate.SeeingLockRule.enrollmentSelfLikeness(from: voice)),
            0.50,
            accuracy: 1e-6
        )

        // 2. Sync weights candidates sit beside the lip reader's model in the same local folder.
        let lipModel = try XCTUnwrap(LipReadingPolicy.LocalModelPath("/Users/dev/models/local-flare-q8.gguf"))
        let candidates = LipReadingPolicy.syncWeightsCandidates(beside: lipModel).map(\.path)
        XCTAssertEqual(candidates, ["/Users/dev/models/ore_sync.bin", "/Users/dev/models/bt_sync.bin"])

        // 3. VoiceLockProfile Codable backward compatibility with optional enrollmentSelfLikeness.
        let emb = [Float](repeating: 1.0 / 16.0, count: VoiceLockGate.embeddingDimension)
        let withoutEnroll = VoiceLockProfile(embedding: emb, enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic")
        let encodedNoEnroll = try JSONEncoder().encode(withoutEnroll)
        let decodedNoEnroll = try JSONDecoder().decode(VoiceLockProfile.self, from: encodedNoEnroll)
        XCTAssertNil(decodedNoEnroll.enrollmentSelfLikeness)

        let withEnroll = VoiceLockProfile(
            embedding: emb, enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic",
            enrollmentSelfLikeness: 0.58
        )
        let encodedWithEnroll = try JSONEncoder().encode(withEnroll)
        let decodedWithEnroll = try JSONDecoder().decode(VoiceLockProfile.self, from: encodedWithEnroll)
        XCTAssertEqual(decodedWithEnroll.enrollmentSelfLikeness ?? 0, 0.58, accuracy: 1e-12)

        // 4. Adding/removing extra marks (whispered / second language) and regime adaptation
        //    must preserve enrollmentSelfLikeness so M_Cam stays active.
        let whisperMark = VoiceLockPrototype(
            slot: .whispered, embedding: emb, voicedSeconds: 6, rmsDBFS: -38, immutable: false
        )
        let withWhisper = withEnroll.withMark(whisperMark)
        XCTAssertEqual(withWhisper.enrollmentSelfLikeness ?? 0, 0.58, accuracy: 1e-12)
        let afterRemove = withWhisper.removingMark(in: .whispered)
        XCTAssertEqual(afterRemove.enrollmentSelfLikeness ?? 0, 0.58, accuracy: 1e-12)

        let gate = VoiceLockGate()
        let cand = VoiceLockAdaptationCandidate(
            embedding: emb,
            firstHalfEmbedding: emb,
            secondHalfEmbedding: emb,
            stepSelfSimilarities: [Float](repeating: 0.72, count: 16),
            stats: VoiceLockAudioStats(rmsDBFS: -34, voicingRatio: 0.9, spectralFlatness: 0.1, voicedSeconds: 3.0),
            snrDB: 18.0,
            trigger: .automatic
        )
        if case let .success(outcome) = gate.admitPrototype(profile: withEnroll, candidate: cand, activeDeviceUID: "mic") {
            XCTAssertEqual(outcome.profile.enrollmentSelfLikeness ?? 0, 0.58, accuracy: 1e-12)
        } else {
            XCTFail("expected clean quietClose prototype admission to preserve enrollmentSelfLikeness")
        }
    }
}
