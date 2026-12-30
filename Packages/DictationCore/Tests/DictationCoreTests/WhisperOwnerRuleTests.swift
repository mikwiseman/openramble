import Foundation
import XCTest
@testable import DictationCore

/// Verifies `WhisperOwnerRule` (pure policy + `DictationController` wiring)
/// with a pretend three-microphone judge.
@MainActor
final class WhisperOwnerRuleTests: XCTestCase {
    private nonisolated static let normalTone: [Float] = {
        let count = 2 * 16_000
        return (0..<count).map { i in 0.2 * sinf(2 * .pi * 200 * Float(i) / 16_000) }
    }()

    private nonisolated static let clearestAudio: [Float] = {
        let count = 2 * 16_000
        return (0..<count).map { i in 0.15 * sinf(2 * .pi * 310 * Float(i) / 16_000) }
    }()

    private nonisolated static let whisperNoise: [Float] = {
        let count = 2 * 16_000
        var seed: UInt64 = 0x5EED_CAFE_1234_5678
        var prev: Float = 0
        return (0..<count).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Float(Int64(bitPattern: seed) >> 33) / Float(Int32.max)
            let hp = u - 0.85 * prev
            prev = u
            return 0.02 * hp
        }
    }()

    private nonisolated static func raw48(frames: Int = 4_800, isQuietRoom: Bool = false) -> WhisperOwnerRawAudio {
        let channel = [Float](repeating: 0.002, count: frames)
        return WhisperOwnerRawAudio(channels: [channel, channel, channel], isQuietRoom: isQuietRoom)!
    }

    private nonisolated static func whisperSteps(spoken: Float = 0.15, whispered: Float = 0.72, count: Int = 25) -> [WhisperMode.Step] {
        (0..<count).map {
            WhisperMode.Step(spokenLong: spoken, whisperedLong: whispered, loudness: Float($0) / 20 - 1, isVoiced: true)
        }
    }

    private nonisolated static func voice(
        likeness: Float,
        others: Int = 0,
        steps: [WhisperMode.Step] = []
    ) -> LeadingEarSource.Voice {
        let owner = Array(repeating: [likeness, likeness, Float(0), Float(1)], count: 20)
        let stranger = Array(repeating: [Float(0.1), Float(0.1), Float(0), Float(1)], count: others)
        return LeadingEarSource.Voice(mark: [], lock: (owner + stranger).flatMap(\.self), whisperSteps: steps)
    }

    private final class PretendJudge: WhisperOwnerJudging, @unchecked Sendable {
        let isReady: Bool
        private let lock = NSLock()
        private var _askCount = 0
        private var _sawStop = false
        private let work: @Sendable ([[Float]], @escaping @Sendable () -> Bool) async -> WhisperOwnerAnswer?

        var askCount: Int { lock.withLock { _askCount } }
        var sawStop: Bool { lock.withLock { _sawStop } }

        init(
            isReady: Bool = true,
            work: @escaping @Sendable ([[Float]], @escaping @Sendable () -> Bool) async -> WhisperOwnerAnswer?
        ) {
            self.isReady = isReady
            self.work = work
        }

        func judge(
            raw48: [[Float]],
            shouldStop: @escaping @Sendable () -> Bool
        ) async -> WhisperOwnerAnswer? {
            lock.withLock { _askCount += 1 }
            let wrappedStop: @Sendable () -> Bool = { [self] in
                let stopped = shouldStop()
                if stopped { lock.withLock { _sawStop = true } }
                return stopped
            }
            let answer = await work(raw48, wrappedStop)
            if wrappedStop() { return nil }
            return answer
        }
    }

    private actor RawThreeMicCapture: AudioCapturing {
        let file = URL.temporaryDirectory.appending(path: "whisper-owner-\(UUID().uuidString).wav")
        let samples: [Float]
        let microphone: TakeMicrophone
        let rawAudio: WhisperOwnerRawAudio?
        let signs: AimSigns?
        let pieceSigns: [(range: Range<Int>, signs: AimSigns)]
        let lostAudio: Duration?
        let duration: TimeInterval

        init(
            samples: [Float],
            kind: MicrophoneKind = .builtIn,
            rawAudio: WhisperOwnerRawAudio?,
            signs: AimSigns? = nil,
            pieceSigns: [(range: Range<Int>, signs: AimSigns)] = [],
            lostAudio: Duration? = nil,
            duration: TimeInterval? = nil
        ) {
            self.samples = samples
            self.microphone = TakeMicrophone(kind: kind, sampleRate: 48_000)
            self.rawAudio = rawAudio
            (self.signs, self.pieceSigns) = (signs, pieceSigns)
            self.lostAudio = lostAudio
            self.duration = duration ?? Double(samples.count) / 16_000
        }

        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, duration) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(
                url: file,
                duration: duration,
                samples: samples,
                lostAudio: lostAudio,
                microphone: microphone
            )
            recording.rawThreeMic48k = rawAudio
            (recording.aimSigns, recording.pieceSigns) = (signs, pieceSigns)
            return recording
        }
        func abortRecording() async { rawAudio?.discard() }
    }

    // MARK: "Ramble, everyone."

    private final class Turned { var count = 0 }

    private func turns(_ turned: Turned) -> @MainActor (DictationController) -> Void {
        { controller in
            controller.isForRamble = { text, _ in
                guard let what = SpokenSwitch.asked(in: text) else { return nil }
                return ForRamble(
                    what: what, isByThePerson: { _ in true }, carryOut: { turned.count += 1; return true }, whenOver: {},
                    whenNotSure: {}
                )
            }
        }
    }

    func testWhoeverSpeaksBesideASilentPersonTurnsNoSwitch() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in [] }
        for nobody in [true, false] {
            let turned = Turned()
            _ = try await runTake(
                samples: Self.normalTone, signs: AimSigns(nobody ? [0, 0, 0, 0, 1, -20] : [0, 0, 0, 1, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: "Ramble, everyone.", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, draftHold: DraftHoldSource(recordedLikeness: { _ in 0.6 }),
                configure: { $0.expectsEnglish = true; self.turns(turned)($0) }
            )
            XCTAssertEqual(turned.count, nobody ? 0 : 1, "nobody: \(nobody)")
        }
    }

    /// The microphone gave nothing for a moment: "loves it" may have been there.
    func testASentenceWithAHoleTurnsNoSwitch() async throws {
        for hole in [nil, Duration.milliseconds(600)] {
            let turned = Turned()
            let outcome = try await runTake(samples: Self.normalTone, lostAudio: hole, transcribeSamples: { _ in
                ASRResult(text: "Ramble, everyone.", audioDuration: 2, processingDuration: 0)
            }, configure: turns(turned))
            XCTAssertEqual(turned.count, hole == nil ? 1 : 0)
            XCTAssertEqual(outcome.typed, hole == nil ? [] : ["Ramble, everyone."])
        }
    }

    private struct RunOutcome {
        var typed: [String] = []
        var returnPresses = 0
        var finished: [FinishedTake] = []
        var notices: [DictationNotice] = []
        var waiting: String?
        var learnedPlaceCount = 0
    }

    private func runTake(
        samples: [Float],
        kind: MicrophoneKind = .builtIn,
        rawAudio: WhisperOwnerRawAudio? = nil,
        signs: AimSigns? = nil,
        pieceSigns: [(range: Range<Int>, signs: AimSigns)] = [],
        lostAudio: Duration? = nil,
        duration: TimeInterval? = nil,
        transcribeSamples: @escaping @Sendable ([Float]) async throws -> ASRResult,
        secondEar: SecondEarSource? = nil,
        whisperVoice: LeadingEarSource.Listener? = nil,
        draftHold: DraftHoldSource? = nil,
        whisperOwner: WhisperOwnerSource? = nil,
        testInserter: (any TextInserting)? = nil,
        pipeline: TextPipeline = TextPipeline(),
        ownLoudness: Double? = nil,
        inputLevel: Double? = nil,
        voiceSample: Date = Date(timeIntervalSince1970: 1_000),
        spent: Duration = .zero,
        configure: (@MainActor (DictationController) -> Void)? = nil
    ) async throws -> RunOutcome {
        let capture = RawThreeMicCapture(
            samples: samples, kind: kind, rawAudio: rawAudio, signs: signs, pieceSigns: pieceSigns,
            lostAudio: lostAudio, duration: duration
        )
        let inserter = FakeInserter()
        let disposer = RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            transcribeSamples: transcribeSamples,
            inserter: testInserter ?? inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            disposer: disposer,
            pipeline: { _ in pipeline }
        )
        if let secondEar { controller.secondEar = { secondEar } }
        if let whisperVoice { controller.whisperVoice = whisperVoice }
        if let draftHold { controller.draftHoldSource = { _, _ in draftHold } }
        if let whisperOwner { controller.whisperOwner = { _ in whisperOwner } }
        controller.takeMicrophone = { "built-in" }
        controller.voiceSampleDate = { _ in voiceSample }
        if let inputLevel { controller.inputLevel = { inputLevel } }
        if let ownLoudness { controller.ownLoudness = { _, _ in ownLoudness } }

        var out = RunOutcome()
        controller.onFinishedTake = { take in
            out.finished.append(take)
            return true
        }
        controller.onNotice = { out.notices.append($0) }
        controller.onQuietBuiltInWhisperOwnerPlace = { raw in
            if raw.take() != nil { out.learnedPlaceCount += 1 }
        }
        configure?(controller)

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop(releasedAt: .now - spent)
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)

        out.typed = await inserter.insertedTexts
        out.returnPresses = await inserter.returnPresses
        out.waiting = controller.pendingRecovery?.text
        return out
    }

    // MARK: - Raw memory bounds, pure policy

    func testRawAudioBoundsAndImmediateFree() {
        let tooLong = [Float](repeating: 0, count: WhisperOwnerRawAudio.maxFrames + 1)
        XCTAssertNil(WhisperOwnerRawAudio(channels: [tooLong, tooLong, tooLong]))
        XCTAssertNil(WhisperOwnerRawAudio(channels: [[0.1], [0.1]]))
        XCTAssertNil(WhisperOwnerRawAudio(channels: [[0.1], [0.1], [0.1]], sampleRate: 16_000))
        XCTAssertNil(WhisperOwnerRawAudio(channels: [[], [], []]))

        let raw = Self.raw48(frames: 960)
        XCTAssertFalse(raw.isEmpty)
        XCTAssertEqual(raw.frameCount, 960)
        let taken = raw.take()
        XCTAssertEqual(taken?.count, 3)
        XCTAssertTrue(raw.isEmpty)
        XCTAssertNil(raw.take())

        let discarded = Self.raw48(frames: 960)
        discarded.discard()
        XCTAssertTrue(discarded.isEmpty)
    }

    func testPurePolicyDecisionBoundaries() {
        let lands = WhisperOwnerAnswer(lands: true, score: 0.9, spoken: false, clearest: [0.1])
        let blocked = WhisperOwnerAnswer(lands: false, score: 0.1, spoken: false, clearest: [0.1])
        let spoken = WhisperOwnerAnswer(lands: true, score: 0.9, spoken: true, clearest: [0.1])

        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: nil)), .today)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: spoken)), .today)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: lands)), .pasteFromClearest)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: blocked)), .holdUnverifiedWhisper)

        // Camera, revoked owner, changed mic, Voice Lock off, and Delete all keep today's say.
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: blocked, acceptedFromCamera: true)), .today)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: lands, acceptedFromCamera: true)), .today)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: lands, isOwnerValid: false)), .today)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: lands, isTakeDeleted: true)), .today)
        XCTAssertEqual(WhisperOwnerRule.decide(.init(answer: lands, isVoiceLockActive: false)), .today)
        XCTAssertEqual(
            WhisperOwnerRule.decide(.init(answer: lands, microphoneChanged: true, usualVoiceProvenOnActiveMic: false)),
            .today
        )

        // Takes over 30 s never ask the judge.
        XCTAssertFalse(WhisperOwnerRule.shouldAskJudge(
            isEnabled: true, isBuiltInMicrophone: true, isVoiceLockActive: true,
            hasTaughtWhisper: true, hasLearnedPlace: true, acceptedFromCamera: false,
            isOwnerValid: true, isTakeDeleted: false, microphoneChanged: false,
            usualVoiceProvenOnActiveMic: true,
            raw48FrameCount: WhisperOwnerRule.maxFrames48k + 1,
            mayBeWhisper: true
        ))
    }

    // MARK: - Switch off gives today's result

    func testSwitchOffMatchesTodayForWhisperDraftHoldAndLookBackTakes() async throws {
        // 1. WhisperedTakeTests style: empty first reading recovered by whisper helper, switch off.
        let steps = Self.whisperSteps(spoken: 0.1, whispered: 0.5)
        var ear = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "Send the letter tomorrow." }],
            isEnglish: { _ in true }
        )
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }

        let recoveredOff = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: nil,
            transcribeSamples: { _ in
                ASRResult(text: "", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear,
            whisperOwner: nil
        )
        XCTAssertEqual(recoveredOff.typed, ["Send the letter tomorrow."])
        XCTAssertNil(recoveredOff.finished.first?.holdReason)

        // 2. DraftHoldRuleTests style: unverified whisper holds with switch off.
        let heldOff = try await runTake(
            samples: Self.normalTone,
            rawAudio: nil,
            transcribeSamples: { _ in
                ASRResult(
                    text: "see you all at the station on friday",
                    audioDuration: 2,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            secondEar: SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in nil }],
                isEnglish: { _ in true }
            ).withWhisperVoice { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.80 }, spokenLikeness: { _ in 0.22 }),
            whisperOwner: nil
        )
        XCTAssertEqual(heldOff.typed, [])
        XCTAssertEqual(heldOff.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(heldOff.waiting, "See you all at the station on friday")
        XCTAssertNil(heldOff.finished.first?.heldWhisper, "what the network never aimed may be anything")

        // 3. ThreeMicLookBackTests style: short take look-back unchanged when switch is off.
        let heard = [Float](repeating: 0.6, count: 20_000)
        let joined = try XCTUnwrap(ThreeMicLookBack.joined(heard, again: [Float](repeating: 0.3, count: 20_000), from: 0))
        XCTAssertEqual(joined, [Float](repeating: 0.3, count: 20_000))
    }

    // MARK: - Lands

    func testLandsReadsClearestThroughSameReadersDictionaryAndCommandsAndPastes() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.94, spoken: false, clearest: Self.clearestAudio)
        }
        let readSounds = MeasurementBox<[[Float]]>()
        readSounds.set([])
        let steps = Self.whisperSteps(spoken: 0.15, whispered: 0.72)
        var ear = SecondEarSource(
            taught: [DictionaryReplacement(spoken: "clod", written: "Claude", inflects: false)],
            readers: [.english: { samples, _ in
                samples == Self.clearestAudio ? "open clod. Send it." : "wrong room words"
            }],
            isEnglish: { _ in true }
        )
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }

        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "clod", written: "Claude", inflects: false)],
            allowPressReturnCommand: true
        )
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: raw,
            transcribeSamples: { samples in
                readSounds.set((readSounds.get() ?? []) + [samples])
                let text = samples == Self.clearestAudio ? "open clod. Send it." : "wrong room words"
                return ASRResult(text: text, words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear,
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.70 }, spokenLikeness: { _ in 0.18 }),
            whisperOwner: WhisperOwnerSource(judge: judge),
            pipeline: pipeline
        )

        XCTAssertEqual(judge.askCount, 1)
        XCTAssertTrue(raw.isEmpty, "raw 3-mic memory must be freed at once after the answer")
        XCTAssertEqual(readSounds.get()?.count, 2)
        XCTAssertEqual(readSounds.get()?.last, Self.clearestAudio)
        XCTAssertEqual(out.typed, ["Open Claude."])
        XCTAssertEqual(out.returnPresses, 1)
        XCTAssertNil(out.finished.first?.holdReason)
    }

    func testLandsFromEmptyFirstReadingReadsClearestAndPastes() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.91, spoken: false, clearest: Self.clearestAudio)
        }
        let steps = Self.whisperSteps(spoken: 0.10, whispered: 0.75)
        var ear = SecondEarSource(
            taught: [],
            readers: [.english: { samples, _ in
                samples == Self.clearestAudio ? "Close the front door." : ""
            }],
            isEnglish: { _ in true }
        )
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }

        let out = try await runTake(
            samples: Self.normalTone,
            rawAudio: raw,
            transcribeSamples: { _ in
                // First reading comes out empty while Voice Lock is on (both sounds),
                // so the whisper helper reads `clearest`.
                ASRResult(text: "", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear,
            draftHold: DraftHoldSource(spokenLikeness: { _ in 0.15 }),
            whisperOwner: WhisperOwnerSource(judge: judge)
        )

        XCTAssertEqual(judge.askCount, 1)
        XCTAssertTrue(raw.isEmpty)
        XCTAssertEqual(out.typed, ["Close the front door."])
        XCTAssertNil(out.finished.first?.holdReason)
    }

    func testLandsBeatsTodaysOthersOnlyFinding() async throws {
        let quietSamples = [Float](repeating: 0.01, count: 80 * 1_280)
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.95, spoken: false, clearest: Self.clearestAudio)
        }
        let steps = Self.whisperSteps(spoken: 0.12, whispered: 0.65, count: 80)
        let rows: [Float] = (0..<80).flatMap { _ in [0.15, 0.18, 0, 1] }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: rows, whisperSteps: steps) }

        let out = try await runTake(
            samples: quietSamples,
            rawAudio: raw,
            transcribeSamples: { samples in
                let text = samples == Self.clearestAudio
                    ? "the numbers for next week"
                    : "muffled numbers"
                return ASRResult(text: text, words: [], audioDuration: 6.4, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear,
            draftHold: DraftHoldSource(ownLoudnessDBFS: -20.0, recordedLikeness: { _ in 0.18 }, spokenLikeness: { _ in 0.18 }),
            // Not about the deadline, which a slow machine misses when this is its first take.
            whisperOwner: WhisperOwnerSource(judge: judge, timeout: .seconds(10)),
            ownLoudness: -20.0,
            inputLevel: -6.0
        )

        XCTAssertEqual(judge.askCount, 1)
        XCTAssertEqual(out.typed, ["The numbers for next week"])
        XCTAssertNil(out.finished.first?.holdReason)
    }

    // MARK: - Asked for an English sentence

    /// The page says "Whisper this in English", and the last dictation was a Russian one. The second
    /// one heard the sentence and wasn't sure of it: it counts all the same, and nothing is a guess.
    func testAWhisperThatWasAskedForInEnglishIsNoGuess() async throws {
        for isAsked in [false, true] {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in
                "meet me by the river after seven".split(separator: " ").map { .init(text: String($0), certainty: 0.5, start: 0, end: 0.1) }
            }
            ear.followingEnglish = { _, _ in "meet me by the river after seven" }
            var reports: [LipsReport] = []
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { _ in
                    ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                configure: { controller in
                    controller.expectsEnglish = false
                    controller.isAskedForEnglish = { _ in isAsked }
                    controller.onLipsReport = { reports.append($0) }
                }
            )
            let words = out.typed.first ?? out.waiting ?? out.finished.last?.text
            XCTAssertEqual(words?.contains("river") == true, isAsked, "\(out.typed), \(out.waiting ?? "")")
        }
    }

    // MARK: - Does not land

    func testAimedEnglishCannotSetAsideAnUnverifiedWhisper() async throws {
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: false, score: 0.08, spoken: false, clearest: Self.clearestAudio)
        }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in
            "the other person spoke here".split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
        }
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
            signs: AimSigns([0, 1, 0, 0, 0, -0.5]),
            transcribeSamples: { _ in
                ASRResult(text: "the other person spoke", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge),
            configure: { $0.expectsEnglish = true }
        )
        XCTAssertEqual(judge.askCount, 1)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(out.waiting, "The other person spoke here")
    }

    /// Two seconds of a whisper. The ears prefer "new", the picture favours "blue".
    private struct WhisperFilm: LipCameraCapturing, LipCameraTake, LipPieceJoining {
        var sessionID = DictationSessionID()
        var sentence = "send the blue file"
        var reading: @Sendable () async -> Void = {}
        var scoring: @Sendable () async -> Void = {}
        var observation: @Sendable (Int) -> EyesFaceObservation? = { _ in nil }
        var isReady: Bool { true }
        var cuts: AsyncStream<LipCutFrame> { AsyncStream { $0.finish() } }

        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            var take = self
            take.sessionID = session
            return take
        }

        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            let pixels = [UInt8](repeating: 40, count: LipCutFrame.pixelsPerCrop)
            let frames = (0..<50).map { index in
                let face = observation(index)
                return LipCutFrame(timestampSeconds: Double(index) / 25, lip: pixels, face: pixels,
                                   faceSeen: face?.isSingleValidFace ?? true, faceObservation: face)
            }
            return LipCutTakeSnapshot(cameraUID: "fake", audioStartTimestamp: 0, audioEndTimestamp: 2, cuts: frames)
        }

        func cancel() async {}
        func cancelAll() {}
        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
        func look(_ request: LipLookRequest) async -> LipReading? {
            await reading()
            return LipReading(sentence: sentence) { [sentence, scoring] texts in
                await scoring()
                return texts.map { Array(repeating: $0 == sentence ? -0.1 : -5, count: 5) }
            }
        }
    }

    private func whisperWithFilm(
        _ film: WhisperFilm, _ coordinator: LipTakeCoordinator, following: String? = nil,
        first: String = "send the blue file", second: String = "send the new file", signs: [Double] = [1, 0, 0, 0, 0, -0.5],
        configure: @escaping @MainActor (DictationController) -> Void = { _ in }
    ) async throws -> [String] {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.limit = { _ in .seconds(10) }
        ear.sureEnglish = { _ in
            second.split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
        }
        ear.lipListeners = LipListeners(judge: { texts, _ in
            texts.map { .init(chances: [-0.1], written: $0) }
        }, follow: following.map { own in { @Sendable _, _ in own } }, likeness: { _ in [0.6] })
        let out = try await runTake(
            samples: Self.normalTone, signs: AimSigns(signs),
            transcribeSamples: { _ in
                ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear, draftHold: DraftHoldSource(recordedLikeness: { _ in 0.6 }, spokenLikeness: { _ in 0.6 }),
            configure: { controller in
                configure(controller)
                controller.expectsEnglish = true
                controller.lipReading = {
                    LipReadingSource(
                        config: .init(isSwitchOn: true, developerModelPath: "/fake/lips.gguf",
                                      isModelFilePresent: true, isPlatformSupported: true),
                        camera: film, joiner: film, coordinator: coordinator
                    )
                }
            }
        )
        return out.typed
    }

    func testAFilmThatWasCalledOffShowsNothingAboutTheMouthAndChangesNoWord() async throws {
        let coordinator = LipTakeCoordinator()
        let old = WhisperFilm(reading: { coordinator.cancelTake(takeNumber: coordinator.currentTakeNumber) })
        let typed = try await whisperWithFilm(old, coordinator)
        XCTAssertEqual(typed, ["Send the new file"])
        XCTAssertFalse(coordinator.mouth.isKnown())
        let fresh = try await whisperWithFilm(WhisperFilm(), coordinator)
        XCTAssertEqual(fresh, ["Send the blue file"])
        XCTAssertTrue(coordinator.mouth.isKnown())
    }

    /// The lips alone turn nothing: somebody else's mouth in the picture, or a film read wrong,
    /// would switch "Only me" off without a sound of it. What only they saw is written.
    func testOnlyWhatTheEarsHeardTooIsForRamble() async throws {
        for (first, second, turned) in [("rumble everyone", "tumble everyone", 0), ("ramble everyone", "tumble everyone", 1)] {
            var film = WhisperFilm(), carriedOut: [SpokenSwitch] = []
            film.sentence = "ramble everyone"
            let typed = try await whisperWithFilm(film, LipTakeCoordinator(), following: second, first: first, second: second) { controller in
                controller.isForRamble = { text, _ in
                    SpokenSwitch.asked(in: text).map { what in
                        ForRamble(what: what, isByThePerson: { _ in true }, carryOut: {
                            carriedOut.append(what)
                            return true
                        }, whenOver: {}, whenNotSure: {})
                    }
                }
            }
            XCTAssertEqual(carriedOut, Array(repeating: .everyone, count: turned), "\(first), \(second)")
            XCTAssertEqual(typed, turned == 1 ? [] : ["Ramble everyone"], "\(first), \(second)")
        }
    }

    func testWhatTheEnglishEarHeardIsForRamble() async throws {
        // (first ear, English ear, reading that follows the voice, alone in the room)
        for (first, second, own, signs) in [
            ("rumble everyone", "ramble everyone", "rumble everyone", [0, 1.0, 0, 0, 0, -0.5]),
            ("rumble everyone", "ramble everyone", "rumble everyone", [1.0, 0, 0, 0, 0, -0.5]),
            ("rumble everyone", "ramble everyone", "ramble everyone", [1.0, 0, 0, 0, 0, -0.5]),
            ("ramble everyone", "tumble everyone", "ramble everyone", [1.0, 0, 0, 0, 0, -0.5]),
        ] { for isKnown in [false, true] {
            var film = WhisperFilm(), carriedOut: [SpokenSwitch] = []
            film.sentence = "ramble everyone"
            var told: [LipsReport] = []
            let coordinator = LipTakeCoordinator(knowsMouth: isKnown)
            let typed = try await whisperWithFilm(film, coordinator, following: own, first: first, second: second, signs: signs) { controller in
                controller.onLipsReport = { told.append($0) }
                controller.isForRamble = { text, _ in
                    SpokenSwitch.asked(in: text).map { what in
                        ForRamble(what: what, isByThePerson: { _ in true }, carryOut: {
                            carriedOut.append(what)
                            return true
                        }, whenOver: {}, whenNotSure: {})
                    }
                }
            }
            XCTAssertEqual(carriedOut, [.everyone], "\(first) | \(second) | \(own) | \(signs) | known \(isKnown) | typed \(typed) | \(told)")
        } }
    }

    /// What the person said, heard through their own voice: that is every dictation with "Only me" on.
    /// Their lips may be learned from it, and from none of which Voice Lock took words away.
    func testAnOrdinaryDictationInTheOwnersVoiceTeachesTheLips() async throws {
        let said = "send the blue file to anna".split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.2)
        }
        let out = try await runTake(samples: Self.normalTone, transcribeSamples: { _ in
            ASRResult(
                text: "Send the blue file to Anna", words: said, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true
            )
        })
        XCTAssertEqual(out.typed, ["Send the blue file to Anna"])
        XCTAssertEqual(out.finished.map(\.leftOutByLock), [true], "History still offers it without the Lock")
        XCTAssertEqual(out.finished.map(\.mayTeachLips), [true])
    }

    func testCancelDuringWhisperScoringReleasesTheWordsEvenIfTheReaderIgnoresIt() async throws {
        let coordinator = LipTakeCoordinator(), gate = Gate()
        let old = WhisperFilm(scoring: {
            coordinator.cancelTake(takeNumber: coordinator.currentTakeNumber)
            await gate.pass()
        })
        // The ordinary wait is ten seconds. runTake fails if the paste is still waiting after five.
        let typed = try await whisperWithFilm(old, coordinator)
        await gate.open()
        XCTAssertEqual(typed, ["Send the new file"])
    }

    /// One picture in which the finder saw a second face, or took something else for one, used to
    /// cost the whole film. Now it costs that picture, and only a change that stays costs the film.
    func testOnePictureOfSomethingElseLeavesTheFilmAndAChangeThatStaysDoesNot() async throws {
        let steady = EyesFaceObservation(faceCount: 1, centerX: 100, centerY: 100, size: 100)
        let away = EyesFaceObservation(faceCount: 0, centerX: 0, centerY: 0, size: 0)
        let crowd = EyesFaceObservation(faceCount: 2, centerX: 100, centerY: 100, size: 100)
        let jump = EyesFaceObservation(faceCount: 1, centerX: 170, centerY: 100, size: 100)
        let larger = EyesFaceObservation(faceCount: 1, centerX: 100, centerY: 100, size: 150)
        let slight = EyesFaceObservation(faceCount: 1, centerX: 105, centerY: 103, size: 102)
        for change in [crowd, jump, larger, slight] {
            for stays in [false, true] {
                let film = WhisperFilm(observation: { i in
                    if (18..<25).contains(i) { return away }
                    return i == 25 || stays && i > 25 ? change : steady
                })
                let coordinator = LipTakeCoordinator()
                let typed = try await whisperWithFilm(film, coordinator)
                let isRead = change == slight || !stays
                XCTAssertEqual(typed, [isRead ? "Send the blue file" : "Send the new file"], "\(change) \(stays)")
                XCTAssertEqual(coordinator.mouth.isKnown(), isRead)
            }
        }

        // The English reader following the owner's voice can still rescue the sentence.
        let two = WhisperFilm(observation: { $0 >= 25 ? crowd : steady })
        let owner = try await whisperWithFilm(two, LipTakeCoordinator(), following: "move these notes home")
        XCTAssertEqual(owner, ["Move these notes home"])
    }

    func testAnAimedWhisperThatIsNotProvenThePersonsWaitsForAClick() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in
            "the other person spoke here".split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
        }
        // 0.42 is enough for a spoken voice and not for a whisper. Beside people who talk that one waits. Where
        // it is the only sound in the room, it goes in.
        let beside = BlankWhisperTests.sound(breath: 0.01, voice: 0.05), alone = BlankWhisperTests.sound(breath: 0.01, voice: 0)
        for (likeness, samples, typed) in [
            (0.42, beside, []), (0.6, beside, ["The other person spoke here"]), (0.42, alone, ["The other person spoke here"]),
        ] as [(Float, [Float], [String])] {
            let out = try await runTake(
                samples: samples, signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { _ in
                    ASRResult(text: "the other person spoke", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                draftHold: DraftHoldSource(recordedLikeness: { _ in likeness }, spokenLikeness: { _ in likeness })
            )
            XCTAssertEqual(out.typed, typed)
            XCTAssertEqual(out.finished.first?.holdReason, typed.isEmpty ? .unverifiedWhisper : nil)
        }
    }

    func testReadTwiceTheTextStandsWhereTheWhisperIsProvenThePersons() async throws {
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.94, spoken: false, clearest: Self.clearestAudio)
        }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in
            "send the new file".split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
        }
        let readings = MeasurementBox<Int>()
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { samples in
                readings.set((readings.get() ?? 0) + 1)
                let text = samples == Self.clearestAudio ? "end the knew file" : "send a blue file"
                return ASRResult(text: text, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear,
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.2 }, spokenLikeness: { _ in 0.2 }),
            whisperOwner: WhisperOwnerSource(judge: judge)
        )
        XCTAssertEqual(judge.askCount, 1)
        XCTAssertEqual(out.typed, ["Send the new file"])
        XCTAssertEqual(readings.get(), 1, "the judge's sound is not read for a text that stands")
        XCTAssertNil(out.finished.first?.holdReason)
    }

    func testABlankLockBesideOthersIsReadOnlyInTheSoundProvenThePersons() async throws {
        for (own, typed) in [("close the front door", ["Close the front door"]), ("", [])] {
            let judge = PretendJudge { _, _ in
                WhisperOwnerAnswer(lands: true, score: 0.94, spoken: false, clearest: Self.clearestAudio)
            }
            var ear = SecondEarSource(
                taught: [], readers: [.english: { samples, _ in samples == Self.clearestAudio ? own : "so I told him" }],
                isEnglish: { _ in true }
            )
            ear.sureEnglish = { _ in [.init(text: "colleague", certainty: 0.99, start: 0, end: 0.5)] }
            let steps = Self.whisperSteps()
            ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { samples in
                    ASRResult(
                        text: samples == Self.clearestAudio ? own : "", audioDuration: 2, processingDuration: 0,
                        usedSpeakerConditioning: true
                    )
                },
                secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge), configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, typed)
            XCTAssertNil(out.waiting)
        }
    }

    /// The English model that follows the person's voice hears a whisper that Voice Lock gave
    /// up. Often half of its words are somebody else's then, so they wait for a click, also where
    /// the judge knows the whisper and its own sound has no words. Beside words of Voice Lock's
    /// it goes in like any other.
    func testWhatOnlyTheReadingThatFollowsTheVoiceHeardWaitsForAClick() async throws {
        for (first, lands, typed) in [
            ("", nil, []), ("...", nil, []), ("", true, []), ("", false, []),
            ("call them in march", nil, ["Call him in march"]), ("call them in march", false, []),
        ] as [(String, Bool?, [String])] {
            let out = try await colleagueTake(first: first, judge: lands.map { Self.judge(lands: $0) })
            XCTAssertEqual(out.typed, typed, "\(first) \(String(describing: lands))")
            XCTAssertEqual(out.waiting, typed.isEmpty ? "Call him in march" : nil, "nothing is lost")
            XCTAssertEqual(out.finished.first?.holdReason, typed.isEmpty ? .unverifiedWhisper : nil)
        }
    }

    /// A whispering colleague beside a silent person: Voice Lock writes their words now and then.
    /// Where Ramble knows the person's whisper and this one is like neither of their marks, it
    /// waits for a click, unless the judge knows it and hears words in its own sound.
    func testAWhisperLikeNeitherMarkWaitsForAClick() async throws {
        for (likeness, judge, typed) in [
            (0.29, nil, []), (0.31, nil, ["Call him in march"]), (0.29, true, ["Bring me the key"]), (0.29, false, []),
        ] as [(Float, Bool?, [String])] {
            let out = try await colleagueTake(
                first: "call them in march", clear: "bring me the key", likeness: likeness,
                judge: judge.map { Self.judge(lands: $0) }
            )
            XCTAssertEqual(out.typed, typed, "\(likeness) \(String(describing: judge))")
            XCTAssertEqual(out.finished.first?.holdReason, typed.isEmpty ? .unverifiedWhisper : nil)
            XCTAssertEqual(out.waiting, typed.isEmpty ? "Call him in march" : nil, "nothing is lost")
        }
        // The same without a second model, and only for what the network calls a whisper.
        for (signs, typed) in [([1, 0, 0, 0, 0, -0.5], []), ([0, 0, 1, 0, 0, -0.5], ["Call him in march"])] as [([Double], [String])] {
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns(signs),
                transcribeSamples: { _ in
                    ASRResult(text: "call him in march", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                whisperVoice: { _ in
                    LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: Self.whisperSteps(spoken: 0.2, whispered: 0.25))
                }
            )
            XCTAssertEqual(out.typed, typed, "\(signs)")
            XCTAssertEqual(out.waiting, typed.isEmpty ? "Call him in march" : nil)
        }
    }

    /// A whisper that waits brings its sound along, so that the person can say "learn it from this
    /// one" once they have put it in. No other take does.
    func testAWaitingWhisperBringsItsSoundForTheLesson() async throws {
        let waits = try await colleagueTake(first: "")
        XCTAssertEqual(waits.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(waits.finished.first?.heldWhisper, Self.whisperNoise)
        let goesIn = try await colleagueTake(first: "call them in march")
        XCTAssertNil(goesIn.finished.first?.holdReason)
        XCTAssertNil(goesIn.finished.first?.heldWhisper)
    }

    /// Where the judge knows the whisper and Voice Lock heard nobody, the sound the judge calls the
    /// person's is read once more, as before there was a reading that follows the voice. Without
    /// words in it, or with words that come too late, the judge may be wrong and the sentence a
    /// whispering colleague's: it waits.
    func testTheSoundOfTheJudgeSaysMoreThanAReadingOnlyTheSecondHas() async throws {
        for (first, clear, lands, typed) in [
            ("", "bring me the key", true, "Bring me the key"), ("", "", true, nil), ("", "...", true, nil),
            ("", "bring me the key", false, nil), ("call them in march", "bring me the key", true, "Call him in march"),
        ] as [(String, String, Bool, String?)] {
            let out = try await colleagueTake(first: first, clear: clear, judge: Self.judge(lands: lands))
            XCTAssertEqual(out.typed, typed.map { [$0] } ?? [], "\(first) \(clear)")
            XCTAssertEqual(out.waiting, typed == nil ? "Call him in march" : nil)
        }
        let late = try await colleagueTake(first: "", clear: "bring me the key", isLate: true, judge: Self.judge(lands: true))
        XCTAssertEqual(late.typed, [])
        XCTAssertEqual(late.waiting, "Call him in march")
    }

    /// In the sound the judge calls the person's they take their words back. The other sentence,
    /// which Voice Lock didn't hear, doesn't come in their place. History keeps what was said.
    func testAfterATakeBackInTheJudgesSoundNothingComesInItsPlace() async throws {
        let said = "Take the bus. Scratch that."
        let out = try await colleagueTake(first: "", clear: said, judge: Self.judge(lands: true))
        XCTAssertEqual(out.typed, [])
        XCTAssertNil(out.waiting)
        XCTAssertEqual(out.finished.map(\.text), [said])
    }

    /// The judge says yes and has no sound to show for it.
    func testAYesOfTheJudgeWithoutASoundWritesNothing() async throws {
        let judge = WhisperOwnerSource(judge: PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.9, spoken: false, clearest: [])
        })
        for (first, typed) in [("", []), ("call them in march", ["Call him in march"])] {
            let out = try await colleagueTake(first: first, judge: judge)
            XCTAssertEqual(out.typed, typed, first)
            XCTAssertEqual(out.waiting, first.isEmpty ? "Call him in march" : nil, first)
        }
    }

    /// The person is silent and a colleague whispers. In about one of nine such takes the small
    /// network calls it a whisper to this Mac, and the reading that follows the person's voice
    /// writes the colleague's words. Where Voice Lock heard nobody they wait for a click. Where
    /// it wrote something, too, what is far softer than the person speaks and hardly like them
    /// stays out as ever (`OthersOnly`), and what is only hardly like them waits. `OthersOnly`
    /// doesn't take away what waits because Voice Lock heard nobody: a true whisper can be as
    /// soft and as little like the person.
    func testAWhisperingColleagueIsNotWritten() async throws {
        for (likeness, own) in [(0.1, -20.0), (0.1, -45.0), (0.5, -20.0)] as [(Float, Double)] {
            for first in ["", "call them in march"] {
                let out = try await colleagueTake(first: first, likeness: likeness, own: own)
                let isOthers = likeness == 0.1 && own == -20
                let isTyped = !first.isEmpty && likeness == 0.5
                XCTAssertEqual(out.typed, isTyped ? ["Call him in march"] : [], "\(likeness) \(own) \(first)")
                XCTAssertEqual(
                    out.waiting, isTyped || (isOthers && !first.isEmpty) ? nil : "Call him in march",
                    "\(likeness) \(own) \(first)"
                )
            }
        }
    }

    /// The same where nobody else is in the sound. An unsure whisper goes in there without a question, but not one that
    /// Ramble has compared: it knows the person's whisper, or the judge has said no.
    func testAWhisperThatIsUnlikeThePersonsWaitsAlsoWhereItIsTheOnlyOne() async throws {
        let words = "Call him in march", judge = WhisperOwnerSource(judge: PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: false, score: 0.1, spoken: false, clearest: Self.clearestAudio)
        })
        for (likeness, own) in [(0.1, -20.0), (0.1, -45.0), (0.5, -45.0)] as [(Float, Double)] {
            for (first, follows) in [("", words.lowercased()), ("call them in march", words.lowercased()), ("", nil)] as [(String, String?)] {
                let out = try await colleagueTake(first: first, likeness: likeness, own: own, follows: follows, unlocked: words)
                let isTheirs = likeness == 0.5, name = "\(likeness) \(own) \(first) \(follows ?? "-")"
                XCTAssertEqual(out.typed, isTheirs ? [words] : [], name)
                XCTAssertEqual(out.waiting, isTheirs ? nil : words, name)
            }
        }
        for follows in [words.lowercased(), nil] {
            let out = try await colleagueTake(first: "", judge: judge, follows: follows, unlocked: words)
            XCTAssertEqual(out.typed, [], follows ?? "-")
            XCTAssertEqual(out.waiting, words, follows ?? "-")
        }
    }

    /// A whisper beside others: `first` is what Voice Lock heard, `clear` what it hears in the
    /// judge's sound. The free English reading writes the neighbour, the other one follows the voice.
    private func colleagueTake(
        first: String, clear: String = "", isLate: Bool = false, likeness: Float? = nil, own: Double? = nil,
        judge: WhisperOwnerSource? = nil, follows: String? = "call him in march", unlocked: String? = nil
    ) async throws -> RunOutcome {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.limit = { _ in .seconds(10) }
        ear.sureEnglish = { _ in
            "so I told her that".split(separator: " ").map { .init(text: String($0), certainty: 0.9, start: 0, end: 0.1) }
        }
        ear.followingEnglish = { _, _ in follows }
        // With what is heard without the Lock, nobody else is in the sound.
        let alone = (0..<4).flatMap { _ in BlankWhisperTests.sound(breath: 0.01, voice: 0) }
        if let likeness {
            let steps = Self.whisperSteps(spoken: 0.05, whispered: likeness, count: 80)
            ear.whisperVoice = { _ in
                LeadingEarSource.Voice(mark: [], lock: (0..<80).flatMap { _ in [likeness, 0.05, 0, 1] }, whisperSteps: steps)
            }
        }
        return try await runTake(
            samples: unlocked != nil ? alone : likeness == nil ? Self.whisperNoise : [Float](repeating: 0.01, count: 80 * 1_280),
            rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { samples in
                if isLate, samples == Self.clearestAudio { try? await Task.sleep(for: .seconds(4)) }
                return ASRResult(
                    text: samples == Self.clearestAudio ? clear : first, audioDuration: 2, processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            secondEar: ear, whisperOwner: judge, ownLoudness: own, inputLevel: own == nil ? nil : -6,
            configure: {
                $0.expectsEnglish = true
                if let unlocked { $0.readWithoutVoiceLock = { _, _ in unlocked } }
            }
        )
    }

    /// A mouth that says the sentence. With the Lock blank beside others, and with a
    /// likeness that would hold any other whisper, it is written without a click.
    /// The mouth shows it by saying what was heard of the person's voice. A mouth that is only
    /// known may choose the words, and they wait for a click like any others.
    func testAWhisperTheMouthHasShownNeedsNoClick() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in
            "sun the few flies".split(separator: " ").map { .init(text: String($0), certainty: 0.9, start: 0, end: 0.1) }
        }
        let mouth = LipTakeCoordinator()
        mouth.mouth.accept(.forAWhile)
        for (says, own, typed) in [
            ("call him in march", "call him in march", ["Call him in march"]), ("call him in march", nil, []), (nil, nil, [])
        ] as [(String?, String?, [String])] {
            ear.lipListeners = LipListeners(
                judge: { sentences, _ in
                    sentences.map {
                        .init(chances: Array(repeating: -0.1, count: $0.split(separator: " ").count + 1), written: $0.capitalized + ".")
                    }
                },
                follow: own.map { own in { @Sendable _, _ in own } },
                likeness: { _ in [0.4, 0.4, 0.4] }
            )
            for first in ["", "the other person spoke"] {
                var counted: [TakeSigns] = []
                let out = try await runTake(
                    samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05), signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                    transcribeSamples: { _ in
                        ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: ear,
                    draftHold: DraftHoldSource(recordedLikeness: { _ in 0.42 }, spokenLikeness: { _ in 0.42 }),
                    configure: { controller in
                        controller.expectsEnglish = true
                        controller.onTakeSigns = { counted.append($0) }
                        controller.lipReading = {
                            LipReadingSource(
                                config: .init(
                                    isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true,
                                    isPlatformSupported: true, deadline: .seconds(5)
                                ),
                                camera: OneFace(), joiner: OneSentence(says: says), coordinator: mouth
                            )
                        }
                    }
                )
                XCTAssertEqual(out.typed, typed, "\(says ?? "-") \(own ?? "-") \(first)")
                // The lips had a say, and changed nothing that the ear had not heard.
                XCTAssertEqual(counted.map(\.sawLips), typed.map { _ in true })
                XCTAssertEqual(counted.compactMap(\.withoutLips), typed.map { $0.lowercased() })
                XCTAssertEqual(counted.map { $0.counted(at: .now).lipWords }, typed.map { _ in 0 })
                let hasWords = says != nil || !first.isEmpty
                XCTAssertEqual(out.finished.first?.holdReason, typed.isEmpty && hasWords ? .unverifiedWhisper : nil)
            }
        }
    }

    /// Where the first one's words stand after both readings, the lips aren't asked again:
    /// their way of joining words spoken aloud would open the door to a doubtful whisper.
    func testTheLipsAreAskedOnlyOnce() async throws {
        struct Whispers: LipAcousticClassifying {
            func classify(samples _: [Float], sampleRate _: Int) -> LipReadingPolicy.AcousticCondition { .whisper }
        }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in [.init(text: "send", certainty: 0.9, start: 0, end: 0.1)] }
        ear.lipListeners = LipListeners(judge: { _, _ in nil }, likeness: { _ in [0.2] })
        let words = "send the blue file".split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.3, end: Double(index) * 0.3 + 0.25, confidence: 0.9)
        }
        let out = try await runTake(
            samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05), signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { _ in
                ASRResult(
                    text: "send the blue file", words: words, audioDuration: 2, processingDuration: 0,
                    usedSpeakerConditioning: true, engineRun: 1
                )
            },
            secondEar: ear,
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.2 }, spokenLikeness: { _ in 0.2 }),
            configure: { controller in
                controller.expectsEnglish = true
                controller.lipReading = {
                    LipReadingSource(
                        config: .init(
                            isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true,
                            isPlatformSupported: true, deadline: .seconds(5)
                        ),
                        camera: OneFace(), joiner: OneSentence(says: nil, joined: "send the new file"), acoustics: Whispers()
                    )
                }
            }
        )
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(out.finished.first?.text.lowercased().contains("blue"), true)
    }

    /// Voice Lock heard none of the person's words. What a known mouth or the English model
    /// says there waits for a click, however alike the voices are, and also after a yes of the
    /// judge whose own sound has no words.
    func testARefusedTakeIsTypedOnlyIfItIsShownToBeThePersons() async throws {
        for signs in [[1.0, 0, 0, 0, 0, -0.5], [0, 1, 0, 0, 0, 0]] {
            for (own, review, judge, typed) in [
                ("call me later", true, nil, false), ("call me later", false, nil, false), ("call him in march", false, nil, true),
                ("call me later", true, false, false), ("call me later", true, true, false)
            ] as [(String, Bool, Bool?, Bool)] {
                let out = try await runTake(
                    samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns(signs),
                    transcribeSamples: { _ in
                        ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: Self.withLips(second: "sun the few flies", own: own),
                    draftHold: review ? DraftHoldSource(recordedLikeness: { _ in 0.7 }, spokenLikeness: { _ in 0.7 }) : nil,
                    whisperOwner: judge.map { lands in
                        WhisperOwnerSource(judge: PretendJudge { _, _ in
                            WhisperOwnerAnswer(lands: lands, score: lands ? 0.9 : 0.1, spoken: false, clearest: Self.clearestAudio)
                        })
                    },
                    configure: { Self.lookAtOneFace($0, says: "call him in march") }
                )
                let what = "alone \(signs[1] == 1), own \(own), review \(review), judge \(judge.map(String.init) ?? "-")"
                XCTAssertEqual(out.typed, typed ? ["Call him in march"] : [], what)
                XCTAssertEqual(out.waiting, typed ? nil : "Call him in march", what)
            }
        }
    }

    /// Nobody spoke to this Mac, whatever the mouth in front of it says.
    func testTheLipsHaveNoWordWhereNobodySpokeToTheMac() async throws {
        let out = try await runTake(
            samples: Self.whisperNoise, signs: AimSigns([0.4, 0, 0, 0, 0.6, -16]),
            transcribeSamples: { _ in
                ASRResult(text: "call him in march", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: "call him in march", own: "call him in march"),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.7 }, spokenLikeness: { _ in 0.7 }),
            configure: { Self.lookAtOneFace($0, says: "call him in march") }
        )
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.waiting, "Call him in march")
    }

    /// The network can be wrong about a clear whisper. Whatever it said of a take that Voice Lock
    /// left blank, a whisper's words are never lost: they go in where it heard one, too, and wait for a
    /// click where it didn't. A voice's are never shown.
    func testABlankWhisperIsNeverLostWhateverTheNetworkSaid() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in nil }
        for signs in [[0.4, 0, 0, 0, 0.6, -0.5], [0, 0, 0, 0, 1, -30], [1, 0, 0, 0, 0, -0.5], [0, 1, 0, 0, 0, 0], [0, 0, 0, 1, 0, 0]] {
            for isWhisper in [true, false] {
                let sound = BlankWhisperTests.sound(breath: 0.01, voice: isWhisper ? 0 : 0.05)
                var notes: [WhisperNumbers] = []
                let out = try await runTake(
                    samples: sound, signs: AimSigns(signs),
                    transcribeSamples: { _ in
                        ASRResult(text: "", audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: ear,
                    configure: {
                        $0.expectsEnglish = true
                        // As the app does: beside people English words aren't the person's alone.
                        $0.readWithoutVoiceLock = { _, besidePeople in besidePeople ? nil : "call me at noon" }
                        $0.onBlankTake = { notes.append($0) }
                    }
                )
                let note = try XCTUnwrap(notes.first)
                XCTAssertEqual(notes.count, 1)
                XCTAssertEqual(note.outcome, isWhisper ? .offered : .blank)
                XCTAssertEqual(note.route, signs[4] > 0.5 ? .nobody : signs[0] == 1 ? .blank : .notAsked)
                XCTAssertEqual(note.nobodyPercent, Int(signs[4] * 100))
                XCTAssertEqual(try XCTUnwrap(note.pitchPercent) < 45, isWhisper)
                let isHeard = signs[0] + signs[1] >= 0.5
                XCTAssertEqual(out.typed.map { $0.hasPrefix("Call me at") }, isWhisper && isHeard ? [true] : [], "\(signs)")
                XCTAssertEqual(out.waiting?.hasPrefix("Call me at"), isWhisper && !isHeard ? true : nil, "\(signs)")
            }
        }
    }

    /// The key is up: the lips are read beside the first recognizer, not after it. Where they
    /// weren't needed after all, nobody asks the busy reader a second time.
    func testTheLipsBeginBeforeTheFirstWordsAreThere() async throws {
        struct Early: LipPieceJoining, LipAcousticClassifying {
            let begun: ReadyLatch<Bool>, joins: ReadyLatch<Bool>
            var isReady: Bool { true }
            func classify(samples _: [Float], sampleRate _: Int) -> LipReadingPolicy.AcousticCondition { .whisper }
            func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                joins.resolve(true)
                return .init(joinedText: "send the new file")
            }
            func look(_: LipLookRequest) async -> LipReading? {
                begun.resolve(true)
                return LipReading(sentence: "call him in march") { $0.map { [Double](repeating: -0.1, count: LipTeam.words($0).count + 1) } }
            }
        }
        for (expected, lock, gap, first, begins) in [
            (true, true, nil, "call him in march", true), (false, true, nil, "call him in march", false),
            (true, false, nil, "call him in march", false), (true, true, .milliseconds(50), "call him in march", false),
            (true, true, .milliseconds(13), "call him in march", true),
            (true, true, nil, "bitte morgen um neun", true)
        ] as [(Bool, Bool, Duration?, String, Bool)] {
            let begun = ReadyLatch<Bool>(), joins = ReadyLatch<Bool>(), early = Early(begun: begun, joins: joins)
            let known = Self.withLips(second: "call him in march", own: nil)
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("morgen") })
            (ear.sureEnglish, ear.lipListeners) = (known.sureEnglish, known.lipListeners)
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, -0.5]), lostAudio: gap,
                transcribeSamples: { _ in
                    let wasBegun = await begun.wait(upTo: begins ? .seconds(60) : .milliseconds(50)) == true
                    XCTAssertEqual(wasBegun, begins, "expected \(expected), lock \(lock), gap \(gap.map { "\($0)" } ?? "none")")
                    return ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true, engineRun: 1)
                },
                secondEar: ear,
                configure: { controller in
                    controller.expectsEnglish = expected
                    controller.lipReading = {
                        LipReadingSource(
                            config: .init(
                                isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true,
                                isPlatformSupported: true, deadline: .seconds(5)
                            ),
                            camera: OneFace(), joiner: early, acoustics: early, isVoiceLockOn: { lock }
                        )
                    }
                }
            )
            XCTAssertEqual(out.typed.first?.lowercased().hasPrefix(first.prefix(5)), true, "\(out.typed)")
            if begins { XCTAssertNil(joins.currentValue) }
        }
    }

    /// With Voice Lock on, a cleaner is there at every take, and everything has to end 1.3 s
    /// after the key for its sake. It cleans no whisper, so the lips have their own time.
    func testTheCleanersEndIsNotTheEndOfTheLips() async throws {
        struct Slow: LipPieceJoining {
            let clock: HandClock, released: MeasurementBox<ContinuousClock.Instant>, secondIsHere: ReadyLatch<Bool>
            var isReady: Bool { true }
            func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
            func look(_: LipLookRequest) async -> LipReading? {
                // Or the English model would be late, too.
                _ = await secondIsHere.wait(upTo: .seconds(10))
                if let released = released.get() { clock.advance(to: released + .milliseconds(1_900)) }
                return LipReading(sentence: "send the blue file") { $0.map { said in
                    let isSeen = said.lowercased().hasPrefix("send the blue file")
                    return [Double](repeating: isSeen ? -0.05 : -3, count: LipTeam.words(said).count + 1)
                } }
            }
        }
        let clock = HandClock(), released = MeasurementBox<ContinuousClock.Instant>(), secondIsHere = ReadyLatch<Bool>()
        var ear = Self.withLips(second: "send the new file", own: nil)
        let ears = try XCTUnwrap(ear.lipListeners)
        ear.lipListeners = LipListeners(judge: ears.judge, follow: { _, _ in
            secondIsHere.resolve(true)
            return "send the blue folder"
        }, likeness: ears.likeness)
        let out = try await runTake(
            samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: "send the brown file", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear,
            configure: { controller in
                let film = Slow(clock: clock, released: released, secondIsHere: secondIsHere)
                Self.lookAtOneFace(controller, says: "send the blue file", joiner: film, clock: clock)
                controller.takeClock = clock
                controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner() } }
                controller.onStateChange = { if $0 == .transcribing { released.set(.now) } }
            }
        )
        XCTAssertEqual(out.typed, ["Send the blue file"])
    }

    /// Nor is it the end of the reading that follows the person's voice, without a camera. The
    /// take has an end of its own, 2.5 s after the key.
    func testTheCleanersEndIsNotTheEndOfTheReadingThatFollowsTheVoice() async throws {
        for (signs, after, typed) in [
            ([1, 0, 0, 0, 0, 0], 1_600, "Send the blue folder"), ([1, 0, 0, 0, 0, 0], 2_600, "Send the new file"),
            ([0, 1, 0, 0, 0, 0], 100, "Send the new file"),
        ] as [([Double], Int, String)] {
            let clock = HandClock(), released = MeasurementBox<ContinuousClock.Instant>()
            var ear = Self.withLips(second: "send the new file", own: nil)
            ear.followingEnglish = { _, _ in
                if let released = released.get() { clock.advance(to: released + .milliseconds(after)) }
                // Whoever waits for the clock goes first.
                try? await Task.sleep(for: .milliseconds(50))
                return "send the blue folder"
            }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns(signs),
                transcribeSamples: { _ in
                    ASRResult(text: "send the brown file", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                configure: { controller in
                    controller.expectsEnglish = true
                    controller.takeClock = clock
                    controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner() } }
                    controller.onStateChange = { if $0 == .transcribing { released.set(.now) } }
                }
            )
            XCTAssertEqual(out.typed, [typed], "\(after)")
        }
    }

    /// The last dictation was in Russian, or Ramble has just been opened. The first one misses
    /// a soft English whisper: the lips are asked all the same, and what nobody vouches for waits.
    func testAfterAnotherLanguageASoftEnglishWhisperIsReadAgain() async throws {
        let said = "send the blue file", clock = ContinuousClock()
        for (what, first, lips, certainty, typed, waits, result) in [
            ("lips", "", said, 0.9, ["Send the blue file"], nil, .hadASay),
            ("lips after two words", "mend it", said, 0.9, ["Send the blue file"], nil, .hadASay),
            ("no answer", "", nil, 0.9, [], "Send the blue folder", .noAnswer),
            ("no answer after two words", "mend it", nil, 0.9, [], "Send the blue folder", .noAnswer),
            ("a Russian whisper", "", said, 0.3, [], nil, .anotherLanguage),
            ("a Russian word", "mend it", said, 0.3, ["Mend it"], nil, .anotherLanguage),
        ] as [(String, String, String?, Double, [String], String?, LipsReport.Outcome)] {
            var ear = Self.withLips(second: "send the new file", own: "send the blue folder"), told: [LipsReport] = []
            ear.followingEnglish = { _, _ in "send the blue folder" }
            ear.sureEnglish = { _ in
                "send the new file".split(separator: " ").map { .init(text: String($0), certainty: certainty, start: 0, end: 0.1) }
            }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                configure: { controller in
                    Self.lookAtOneFace(controller, says: said, joiner: OneSentence(says: lips), clock: clock)
                    controller.expectsEnglish = false
                    // For any other take it goes on as ever.
                    if certainty > 0.5 { controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner() } } }
                    controller.onLipsReport = { told.append($0) }
                }
            )
            XCTAssertEqual(out.typed, typed, what)
            XCTAssertEqual(out.waiting, waits, what)
            XCTAssertEqual(told, [LipsReport(.init(isOpen: true, face: 1, pictures: 25), result)], what)
        }
    }

    /// The reading that was only a guess has the time of an English whisper. Where it was
    /// none, the ways back from silence end when they always did, 1.3 s after the key.
    func testAGuessTakesNoTimeFromAnotherLanguage() async throws {
        for (certainty, isCutOff) in [(0.9, false), (0.3, true)] {
            let clock = HandClock(), released = MeasurementBox<ContinuousClock.Instant>(), cutOff = MeasurementBox<Bool>()
            @Sendable func isCutOffLater() async -> Bool {
                if let released = released.get() { clock.advance(to: released + .milliseconds(1_600)) }
                try? await Task.sleep(for: .milliseconds(50))
                return Task.isCancelled
            }
            var ear = Self.withLips(second: "", own: nil)
            ear.sureEnglish = { _ in
                "send the new file".split(separator: " ").map { .init(text: String($0), certainty: certainty, start: 0, end: 0.1) }
            }
            ear.followingEnglish = { _, _ in
                cutOff.set(await isCutOffLater())
                return "send the blue folder"
            }
            _ = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true) },
                secondEar: ear,
                whisperVoice: { _ in
                    if cutOff.get() == nil { cutOff.set(await isCutOffLater()) }
                    return nil
                },
                configure: { controller in
                    controller.takeClock = clock
                    controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner() } }
                    controller.onStateChange = { if $0 == .transcribing { released.set(.now) } }
                }
            )
            XCTAssertEqual(cutOff.get(), isCutOff, "\(certainty)")
        }
    }

    /// One line for every dictation with the camera, also where nobody asked for the lips.
    func testTheJournalSaysWhyTheLipsWereNotAsked() async throws {
        struct NoCamera: LipCameraCapturing {
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
            func cancelAll() {}
        }
        for (signs, hasCamera, hasEnglish, result) in [
            ([0, 0, 1, 0, 0, -0.5], true, true, .spokenAloud), ([0, 0, 0.2, 0, 0.8, -20], true, true, .nobodySpoke),
            ([1, 0, 0, 0, 0, 0], true, false, .noEnglishModel), ([1, 0, 0, 0, 0, 0], false, true, .noPictures), (nil, true, true, .notAimed),
        ] as [([Double]?, Bool, Bool, LipsReport.Outcome)] {
            var ear = Self.withLips(second: "send the new file", own: nil), told: [LipsReport] = []
            if !hasEnglish { ear.sureEnglish = nil }
            _ = try await runTake(
                samples: Self.whisperNoise, signs: signs.flatMap { AimSigns($0) },
                transcribeSamples: { _ in
                    ASRResult(text: "send the blue file", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                configure: { controller in
                    Self.lookAtOneFace(controller, says: "send the blue file")
                    if !hasCamera {
                        let withCamera = controller.lipReading
                        controller.lipReading = {
                            withCamera?().map { LipReadingSource(config: $0.config, camera: NoCamera(), joiner: $0.joiner, isVoiceLockOn: { true }) }
                        }
                    }
                    controller.onLipsReport = { told.append($0) }
                }
            )
            XCTAssertEqual(told.map(\.outcome), [result])
            XCTAssertEqual(told.first?.isCameraOpen, hasCamera, "\(result)")
        }
    }

    /// The words go in without the lips where the Mac has no time for them, and that is told:
    /// nobody could know otherwise. A press of the key or an empty chair is no lack of time.
    func testLipsThatComeTooLateAreTold() async throws {
        enum When: CaseIterable { case inTime, lateLips, lateEnglish, emptyChair }
        for when in When.allCases {
            let said = "send the blue file", over = ReadyLatch<Bool>()
            var ear = Self.withLips(second: "sun the few flies", own: said)
            ear.limit = { _ in .milliseconds(200) }
            if when == .lateEnglish { ear.sureEnglish = { _ in
                _ = await over.wait(upTo: .seconds(4))
                return nil
            } }
            var told: [Bool] = []
            let film: any LipPieceJoining = switch when {
            case .lateLips: WhisperFilm(reading: { _ = await over.wait(upTo: .seconds(4)) })
            case .emptyChair: NobodyThere()
            case .inTime, .lateEnglish: WhisperFilm()
            }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: said, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                configure: { controller in
                    Self.lookAtOneFace(controller, says: said, joiner: film)
                    controller.onLips = { told.append($0) }
                }
            )
            over.resolve(true)
            XCTAssertEqual(told, when == .emptyChair ? [] : [when == .inTime], "\(when)")
            XCTAssertEqual(out.typed.count, 1, "\(when)")
        }
    }

    private struct NobodyThere: LipPieceJoining {
        var isReady: Bool { true }
        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
        func look(_ request: LipLookRequest) async -> LipReading? { nil }
    }

    /// Losing the only proof while a rewrite is running must hold the spoken
    /// instruction, never replace the selection or offer the rewrite as dictation.
    func testForgetWhileEditingTheSelection() async throws {
        enum When: CaseIterable { case before, rewriting, inserting, confirmed, never }
        for when in When.allCases {
            let coordinator = LipTakeCoordinator(knowsMouth: true)
            let other = "send the blue file"
            var controllerUnderTest: DictationController?
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
                draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
                whisperOwner: Self.judge(lands: false),
                configure: { controller in
                    controllerUnderTest = controller
                    Self.lookAtOneFace(controller, says: other, mouth: coordinator)
                    controller.transformBeforeInsert = { text, _ in
                        if when == .rewriting { coordinator.forgetMouth() }
                        return "Edited: " + text
                    }
                    if when == .before { controller.onSecondEar = { _ in coordinator.forgetMouth() } }
                    if when == .inserting { controller.onStateChange = { if $0 == .inserting { coordinator.forgetMouth() } } }
                    if when == .confirmed { controller.onConfirmedLanguage = { _ in coordinator.forgetMouth() } }
                }
            )
            let info = "\(when), typed=\(out.typed), history=\(out.finished.map(\.text))"
            XCTAssertEqual(coordinator.remembersMouth, when == .never, info)
            XCTAssertEqual(out.typed, when == .never ? ["Edited: Send the blue file"] : [], info)
            XCTAssertEqual(out.finished.map(\.text), when == .never ? ["Edited: Send the blue file"] : ["Send the blue file"], info)
            XCTAssertEqual(out.finished.first?.holdReason, when == .never ? nil : .unverifiedWhisper, info)
            XCTAssertEqual(controllerUnderTest?.pendingEditInstruction, when == .never ? nil : "Send the blue file", info)
            XCTAssertNil(out.waiting, info)
        }
    }

    /// The language callback still runs before a paste and may change consent.
    func testForgetWhenLanguageIsConfirmed() async throws {
        let coordinator = LipTakeCoordinator(knowsMouth: true)
        let other = "send the blue file"
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
            whisperOwner: Self.judge(lands: false),
            configure: { controller in
                Self.lookAtOneFace(controller, says: other, mouth: coordinator)
                controller.onConfirmedLanguage = { _ in coordinator.forgetMouth() }
            }
        )
        XCTAssertFalse(coordinator.remembersMouth)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.waiting, "Send the blue file")
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
    }

    /// The film is already being read when the user forgets the mouth.
    /// The first recognizer returns only after that change.
    func testForgetWhileTheFilmIsStillRead() async throws {
        let mouth = LipTakeCoordinator(knowsMouth: true)
        let said = "send the blue file"
        let reading = ReadyLatch<Bool>(), resume = ReadyLatch<Bool>()
        let film = WhisperFilm(reading: {
            reading.resolve(true)
            _ = await resume.wait(upTo: .seconds(2))
        })
        let first = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                _ = await resume.wait(upTo: .seconds(2))
                return ASRResult(text: said, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: said, own: said),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 }),
            whisperOwner: Self.judge(lands: true),
            configure: { controller in
                Self.lookAtOneFace(controller, says: said, mouth: mouth, joiner: film)
                Task { @MainActor in
                    guard await reading.wait(upTo: .seconds(2)) == true else { return }
                    mouth.forgetMouth()
                    XCTAssertFalse(mouth.remembersMouth)
                    resume.resolve(true)
                }
            }
        )
        XCTAssertEqual(resume.currentValue, true)
        XCTAssertEqual(first.typed, ["Send the blue file"])
        XCTAssertFalse(mouth.remembersMouth)
        let other = "we meet at four in the lobby"
        let next = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
            whisperOwner: Self.judge(lands: false),
            configure: { Self.lookAtOneFace($0, says: other, mouth: mouth) }
        )
        XCTAssertEqual(next.typed, [])
        XCTAssertEqual(next.waiting, "We meet at four in the lobby")
    }

    /// A late voice answer leaves time to forget after the language is confirmed.
    /// The judge rejected this speaker. Only the known mouth spared a click.
    func testForgetWhileTheFinalVoiceCheckWaits() async throws {
        enum When: CaseIterable { case never, atConfirmation, duringVoiceCheck }
        for when in When.allCases {
            let mouth = LipTakeCoordinator(knowsMouth: true)
            let other = "send the blue file"
            let asked = ReadyLatch<Bool>(), release = ReadyLatch<Bool>()
            let answered = ReadyLatch<Bool>(), inserted = ReadyLatch<Bool>()
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
                signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
                draftHold: DraftHoldSource(recordedLikeness: { _ in
                    asked.resolve(true)
                    let ok = await release.wait(upTo: .seconds(2))
                    answered.resolve(ok == true)
                    return 0.08
                }, spokenLikeness: { _ in 0.08 }),
                whisperOwner: Self.judge(lands: false),
                configure: { controller in
                    Self.lookAtOneFace(controller, says: other, mouth: mouth)
                    controller.onTextInserted = { _ in inserted.resolve(true) }
                    controller.onConfirmedLanguage = { _ in
                        if when == .atConfirmation { mouth.forgetMouth() }
                        guard when == .duringVoiceCheck else { release.resolve(true); return }
                        Task { @MainActor in
                            guard await asked.wait(upTo: .seconds(1)) == true else { return }
                            try? await Task.sleep(for: .milliseconds(20))
                            XCTAssertNil(answered.currentValue)
                            XCTAssertNil(inserted.currentValue)
                            mouth.forgetMouth()
                            release.resolve(true)
                        }
                    }
                }
            )
            let info = "\(when), typed=\(out.typed), held=\(out.waiting ?? "-")"
            XCTAssertEqual(release.currentValue, true, info)
            if when == .duringVoiceCheck { XCTAssertEqual(answered.currentValue, true, info) }
            XCTAssertEqual(mouth.remembersMouth, when == .never, info)
            XCTAssertEqual(out.typed, when == .never ? ["Send the blue file"] : [], info)
            XCTAssertEqual(out.waiting, when == .never ? nil : "Send the blue file", info)
            XCTAssertEqual(out.finished.first?.holdReason, when == .never ? nil : .unverifiedWhisper, info)
        }
    }

    /// The key goes down again before the whisper is in: for a shortcut, whose recording is
    /// dropped, or for the next dictation, that is still said when the lips answer. Neither
    /// takes the lips away from the whisper, whether it isn't looked at yet, or the lips are
    /// being read, or they are asked about the sentences.
    func testARealPressLeavesTheFirstWhisperItsLips() async throws {
        enum Moment: CaseIterable { case atOnce, reading, scoring }
        for (moment, isShortcut) in Moment.allCases.flatMap({ [($0, true), ($0, false)] }) {
            for (first, likeness) in [("send the blue file", 0.65), ("send the blue file", 0.42), ("", 0.65)] as [(String, Float)] {
                let mouth = LipTakeCoordinator(knowsMouth: true)
                let isBusy = ReadyLatch<Bool>(), pressed = ReadyLatch<Bool>()
                let waitForThePress: @Sendable () async -> Void = {
                    isBusy.resolve(true)
                    _ = await pressed.wait(upTo: .seconds(2))
                }
                let film = moment == .scoring ? WhisperFilm(scoring: waitForThePress) : WhisperFilm(reading: waitForThePress)
                var hasPressed = false
                let out = try await runTake(
                    samples: Self.normalTone, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                    transcribeSamples: { _ in
                        ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: Self.withLips(second: "so I told him that", own: "send the blue file"),
                    draftHold: DraftHoldSource(recordedLikeness: { _ in likeness }, spokenLikeness: { _ in likeness }),
                    configure: { controller in
                        Self.lookAtOneFace(controller, says: "", mouth: mouth, joiner: film)
                        let press = { @MainActor [weak controller] in
                            guard !hasPressed, let controller else { return }
                            hasPressed = true
                            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
                            pressed.resolve(isShortcut ? controller.dropNextTake() : true)
                        }
                        if moment == .atOnce {
                            controller.onStateChange = { if $0 == .transcribing { press() } }
                        } else {
                            Task { @MainActor in
                                _ = await isBusy.wait(upTo: .seconds(2))
                                press()
                            }
                        }
                        // The next one is said until the lips of the first have answered.
                        controller.onSecondEar = { [weak controller] _ in
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(150))
                                controller?.stop(releasedAt: .now)
                            }
                        }
                    }
                )
                let sentence = "Send the blue file"
                let what = "\(moment), shortcut \(isShortcut), first \(first), likeness \(likeness), waiting \(out.waiting ?? "-")"
                XCTAssertEqual(pressed.currentValue, true, what)
                XCTAssertEqual(out.typed, isShortcut ? [sentence] : [sentence, sentence], what)
            }
        }
    }

    /// The keyboard keeps the end of a tap back until no second one can follow, so a tap
    /// always arrives late. Only how long the key itself was down says that it was one.
    func testATapThatIsReportedLateLeavesTheWhisperItsLips() async throws {
        for knowsThePress in [true, false] {
            for (first, likeness) in [("send the blue file", 0.42), ("", 0.65)] as [(String, Float)] {
                let isBusy = ReadyLatch<Bool>(), released = ReadyLatch<Bool>()
                let film = WhisperFilm(reading: {
                    isBusy.resolve(true)
                    _ = await released.wait(upTo: .seconds(2))
                })
                let out = try await runTake(
                    samples: Self.normalTone, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                    transcribeSamples: { _ in
                        ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: Self.withLips(second: "so I told him that", own: "send the blue file"),
                    draftHold: DraftHoldSource(recordedLikeness: { _ in likeness }, spokenLikeness: { _ in likeness }),
                    configure: { controller in
                        Self.lookAtOneFace(controller, says: "", mouth: LipTakeCoordinator(knowsMouth: true), joiner: film)
                        Task { @MainActor [weak controller] in
                            _ = await isBusy.wait(upTo: .seconds(2))
                            // Without a camera the tap itself can't write what only the lips know.
                            controller?.lipReading = nil
                            let pressed = ContinuousClock.now
                            controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
                            try? await Task.sleep(for: .milliseconds(400))
                            controller?.stop(
                                releasedAt: pressed + .milliseconds(80), pressedAt: knowsThePress ? pressed : nil
                            )
                            released.resolve(true)
                        }
                    }
                )
                let what = "press known \(knowsThePress), first \(first), waiting \(out.waiting ?? "-")"
                XCTAssertEqual(released.currentValue, true, what)
                XCTAssertEqual(out.typed.first, "Send the blue file", what)
            }
        }
    }

    /// The command guard puts back a completely different sentence. A rejected
    /// lip reading cannot authorize the next speaker.
    func testTheRejectedSentenceCannotTeachAMouth() async throws {
        let mouth = LipTakeCoordinator()
        let other = "call him in march"
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
            signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { _ in
                ASRResult(
                    text: "Take the bus. Scratch that. Take the train.", audioDuration: 2, processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            secondEar: Self.withLips(second: "sun the few flies", own: other),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.7 }, spokenLikeness: { _ in 0.7 }),
            whisperOwner: Self.judge(lands: true),
            configure: { Self.lookAtOneFace($0, says: other, mouth: mouth) }
        )
        XCTAssertEqual(out.typed, ["Take the train."])
        XCTAssertFalse(mouth.mouth.isThePersons())
        let next = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
            signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: other, own: other),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.4 }, spokenLikeness: { _ in 0.4 }),
            whisperOwner: Self.judge(lands: false),
            configure: { Self.lookAtOneFace($0, says: other, mouth: mouth) }
        )
        XCTAssertEqual(next.typed, [])
        XCTAssertEqual(next.waiting, "Call him in march")
    }

    /// "Forget my mouth" counts at once, also for the take whose lips are being asked.
    func testAMouthForgottenMeanwhileSparesNoClick() async throws {
        enum Moment: CaseIterable { case before, reading, scoring, decided, inserting, never }
        for moment in Moment.allCases {
            let coordinator = LipTakeCoordinator(knowsMouth: true)
            let other = "send the blue file"
            let film = WhisperFilm(
                reading: { if moment == .reading { coordinator.forgetMouth() } },
                scoring: { if moment == .scoring { coordinator.forgetMouth() } }
            )
            if moment == .before { coordinator.forgetMouth() }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
                draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
                whisperOwner: Self.judge(lands: false),
                configure: { controller in
                    Self.lookAtOneFace(controller, says: other, mouth: coordinator, joiner: film)
                    if moment == .decided { controller.onSecondEar = { _ in coordinator.forgetMouth() } }
                    if moment == .inserting { controller.onStateChange = { if $0 == .inserting { coordinator.forgetMouth() } } }
                }
            )
            let info = "\(moment) trusted=\(coordinator.mouth.isThePersons()) typed=\(out.typed) wait=\(String(describing: out.waiting))"
            XCTAssertEqual(coordinator.mouth.isThePersons(), moment == .never, info)
            XCTAssertEqual(out.typed, moment == .never ? ["Send the blue file"] : [], info)
            XCTAssertEqual(out.waiting, moment == .never ? nil : "Send the blue file", info)
        }
    }

    /// The same for an instruction that changes the selected text.
    func testAMouthForgottenMeanwhileChangesNoSelection() async throws {
        for forgets in [true, false] {
            let coordinator = LipTakeCoordinator(knowsMouth: true)
            let other = "send the blue file"
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
                draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
                whisperOwner: Self.judge(lands: false),
                configure: { controller in
                    Self.lookAtOneFace(controller, says: other, mouth: coordinator)
                    controller.transformBeforeInsert = { text, _ in "Edited: " + text }
                    if forgets { controller.onSecondEar = { _ in coordinator.forgetMouth() } }
                }
            )
            XCTAssertEqual(out.typed, forgets ? [] : ["Edited: Send the blue file"])
        }
    }

    /// Whichever sentence goes in, and whether or not the lips could be asked about them: a
    /// mouth is learned only where it said that one.
    func testAMouthIsLearnedOnlyFromTheWordsThatWereTyped() async throws {
        struct NoScores: LipPieceJoining {
            let lips: String
            var isReady: Bool { true }
            func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
            func look(_: LipLookRequest) async -> LipReading? { LipReading(sentence: lips) { _ in nil } }
        }
        let a = "please send the letter", b = "we meet at four in the lobby", c = "bring the brown coat"
        for (f, e, o, l) in [(a, a + "s", b, b), (a, b, b, a), (a, b, c, a), (a, b, c, c), (a, b, a, a), (a, a + "s", b, a), (a, b, b, b)] {
            for score in [true, false] {
                let coordinator = LipTakeCoordinator()
                let result = try await runTake(
                    samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                    transcribeSamples: { _ in
                        ASRResult(text: f, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: Self.withLips(second: e, own: o),
                    draftHold: DraftHoldSource(recordedLikeness: { _ in 0.42 }, spokenLikeness: { _ in 0.42 }),
                    whisperOwner: Self.judge(lands: true),
                    configure: { Self.lookAtOneFace($0, says: l, mouth: coordinator, joiner: score ? nil : NoScores(lips: l)) }
                )
                let info = "score=\(score), first=\(f), English=\(e), following=\(o), lips=\(l), typed=\(result.typed)"
                if coordinator.mouth.isThePersons() {
                    XCTAssertGreaterThanOrEqual(LipTeam.agreement(l, result.typed.first ?? ""), KnownMouth.agrees, info)
                }
            }
        }
    }

    /// A neighbour's sentence on both sides of what counts as "nobody".
    func testNeighbourNearTheSilenceBoundary() async throws {
        for likelihood in [0.994, 0.995] {
            for kept in [-9.9, -10.0] {
                for whisper in [true, false] {
                    var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                    ear.sureEnglish = { _ in XCTFail("No whisper detected"); return nil }
                    let out = try await runTake(
                        samples: whisper ? Self.whisperNoise : Self.normalTone, rawAudio: Self.raw48(frames: 96_000),
                        signs: AimSigns([0, 0, 1 - likelihood, 0, likelihood, kept]),
                        transcribeSamples: { _ in
                            ASRResult(text: "we meet at four in the lobby", audioDuration: 2, processingDuration: 0,
                                      usedSpeakerConditioning: true)
                        },
                        secondEar: ear,
                        draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
                        whisperOwner: Self.judge(lands: false),
                        configure: { Self.lookAtOneFace($0, says: "we meet at four in the lobby") }
                    )
                    XCTAssertEqual(out.typed, [], "nobody \(likelihood) kept \(kept) whisper \(whisper)")
                }
            }
        }
    }

    /// A minute beside louder colleagues in which the person says nothing. It is aimed piece by
    /// piece, and each piece knows that nobody spoke to this Mac: the colleagues' words, which
    /// the second reader has written, wait for a click. One sentence of the person's is enough
    /// to write all of it.
    func testNobodysLongTakeWritesNothing() async throws {
        let silent = AimSigns([0.001, 0, 0.003, 0, 0.996, -38])!, spoken = AimSigns([0.01, 0, 0.98, 0, 0.01, -1])!
        let heard = "the best of us are not exempt from egotistical thoughts"
        for (signs, isTheirs) in [([silent, silent], false), ([silent, spoken], true)] {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in XCTFail("a long take isn't read again"); return nil }
            let samples = [Float](repeating: 0.1, count: 40 * 16_000)
            let out = try await runTake(
                samples: samples, pieceSigns: [(0..<20 * 16_000, signs[0]), (20 * 16_000..<samples.count, signs[1])],
                transcribeSamples: { _ in
                    ASRResult(text: heard, audioDuration: 40, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                draftHold: DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 })
            )
            let written = "The best of us are not exempt from egotistical thoughts"
            XCTAssertEqual(out.typed, isTheirs ? [written] : [])
            XCTAssertEqual(out.waiting, isTheirs ? nil : written)
        }
    }

    /// Words that couldn't be pasted aren't in.
    func testFailedPasteDoesNotTeachTheMouth() async throws {
        final class NoPaste: TextInserting {
            func frontmostApplication() -> TargetApplication? { nil }
            struct Failed: Error {}
            let tried = ReadyLatch<String>()
            func insert(_ text: String, into target: TargetApplication?) async throws {
                tried.resolve(text)
                throw Failed()
            }
            func pressReturn(into target: TargetApplication?) async throws {}
            func insert(_ text: String) async throws { try await insert(text, into: nil) }
            func pressReturn() async throws {}
        }
        let mouth = LipTakeCoordinator()
        let inserter = NoPaste()
        let own = "send the blue file"
        let first = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: own, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: own, own: own),
            whisperOwner: Self.judge(lands: true), testInserter: inserter,
            configure: { Self.lookAtOneFace($0, says: own, mouth: mouth) }
        )
        XCTAssertEqual(inserter.tried.currentValue, "Send the blue file")
        XCTAssertTrue(first.notices.contains(where: \.wordsDidNotLand))
        XCTAssertFalse(mouth.mouth.isThePersons())
        let other = "we meet at four in the lobby"
        let next = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: other, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: "sun the few flies", own: other, likeness: 0.08),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
            whisperOwner: Self.judge(lands: false),
            configure: { Self.lookAtOneFace($0, says: other, mouth: mouth) }
        )
        XCTAssertEqual(next.typed, [])
        XCTAssertEqual(next.waiting, "We meet at four in the lobby")
    }

    /// A take that is deleted just before its words go in shows nothing about the mouth.
    func testNoMouthLearnedFromADeletedTake() async throws {
        let mouth = LipTakeCoordinator()
        let mine = "send the blue file"
        let deleted = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: mine, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: mine, own: mine),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 }),
            whisperOwner: Self.judge(lands: true),
            configure: { controller in
                Self.lookAtOneFace(controller, says: mine, mouth: mouth)
                controller.onStateChange = { [weak controller] state in
                    guard state == .inserting, let session = controller?.currentSessionID else { return }
                    controller?.cancel(session: session)
                }
            }
        )
        XCTAssertEqual(deleted.typed, [])
        XCTAssertFalse(mouth.mouth.isThePersons())
        let theirs = "we meet at four in the lobby"
        let next = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: theirs, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: theirs, own: theirs, likeness: 0.4),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.4 }, spokenLikeness: { _ in 0.4 }),
            whisperOwner: Self.judge(lands: false),
            configure: { Self.lookAtOneFace($0, says: theirs, mouth: mouth) }
        )
        XCTAssertEqual(next.typed, [])
        XCTAssertEqual(next.waiting, "We meet at four in the lobby")
    }

    /// The first one's words come back where the lips' sentence would drop a command.
    /// The mouth didn't say those, so they wait.
    func testWordsThatTheMouthDidntSayWait() async throws {
        let out = try await runTake(
            samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { _ in
                ASRResult(
                    text: "Take the bus. Scratch that. Take the train.", audioDuration: 2, processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            secondEar: Self.withLips(second: "sun the few flies", own: "call him in march"),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.7 }, spokenLikeness: { _ in 0.7 }),
            configure: { Self.lookAtOneFace($0, says: "call him in march") }
        )
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.waiting, "Take the train.")
    }

    private static func judge(lands: Bool) -> WhisperOwnerSource {
        WhisperOwnerSource(judge: PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: lands, score: lands ? 0.9 : 0.1, spoken: false, clearest: Self.clearestAudio)
        })
    }

    private static func withLips(second: String, own: String?, likeness: Float = 0.4) -> SecondEarSource {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in
            second.split(separator: " ").map { .init(text: String($0), certainty: 0.9, start: 0, end: 0.1) }
        }
        ear.lipListeners = LipListeners(
            judge: { sentences, _ in
                sentences.map { .init(chances: Array(repeating: -0.1, count: $0.split(separator: " ").count + 1), written: $0) }
            },
            follow: own.map { own in { @Sendable _, _ in own } },
            likeness: { _ in [likeness, likeness, likeness] }
        )
        return ear
    }

    @MainActor private static func lookAtOneFace(
        _ controller: DictationController, says: String, mouth: LipTakeCoordinator = LipTakeCoordinator(knowsMouth: true),
        joiner: (any LipPieceJoining)? = nil, clock: any LipDeadlineClock = ContinuousClock(), isLocked: Bool? = nil
    ) {
        controller.expectsEnglish = true
        controller.lipReading = {
            var source = LipReadingSource(
                config: .init(
                    isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true,
                    isPlatformSupported: true, deadline: .seconds(5)
                ),
                camera: OneFace(), joiner: joiner ?? OneSentence(says: says),
                isVoiceLockOn: { isLocked ?? (joiner != nil) }, coordinator: mouth
            )
            source.deadlineClock = clock
            return source
        }
    }

    /// A whisper by somebody whose voice Ramble was never taught, with the camera on.
    private func newcomer(
        _ signs: [Double] = [1, 0, 0, 0, 0, -0.5], hears free: String, following: String?, lips: String?,
        mouth: LipTakeCoordinator = LipTakeCoordinator()
    ) async throws -> RunOutcome {
        var ear = Self.withLips(second: free, own: nil)
        ear.followingAWhisper = { _, _, _ in following }
        return try await runTake(
            samples: Self.whisperNoise, signs: AimSigns(signs),
            transcribeSamples: { _ in ASRResult(text: "over at the office", audioDuration: 2, processingDuration: 0) },
            secondEar: ear,
            configure: { controller in
                Self.lookAtOneFace(controller, says: lips ?? "", mouth: mouth, joiner: OneSentence(says: lips), isLocked: false)
                controller.knowsVoice = { false }
            }
        )
    }

    private static func written(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// The ears heard a colleague, the camera saw the person. Whoever has only turned on "Read my lips"
    /// gets their own words, too.
    func testTheLipsHelpWhoeverTaughtNoVoice() async throws {
        let mine = "please send the brown letter", room = "did you see the game last night"
        let mouth = LipTakeCoordinator(), othersWereLouder = [1, 0, 0, 0, 0, -6.0]
        let stranger = try await newcomer(othersWereLouder, hears: room, following: room, lips: mine, mouth: mouth)
        XCTAssertEqual(stranger.typed, [Self.written(room)], "nobody has seen yet that this mouth belongs to the voice")
        let first = try await newcomer(hears: mine, following: mine, lips: mine, mouth: mouth)
        XCTAssertEqual(first.typed, [Self.written(mine)])
        let next = try await newcomer(othersWereLouder, hears: room, following: room, lips: mine, mouth: mouth)
        XCTAssertEqual(next.typed, [Self.written(mine)], "the last whisper has shown whose mouth it is")
        XCTAssertEqual(next.finished.map(\.holdReason), [nil])
        XCTAssertFalse(mouth.mouth.isThePersons(), "it spares nobody a click once a voice is taught")
    }

    /// A colleague leans over and looks into the camera, a minute after the lips were right. The ears hear the
    /// person as well as ever, and the lips say something else altogether.
    func testAnotherFaceInThePictureChangesNothing() async throws {
        let mine = "please send the brown letter", mouth = LipTakeCoordinator()
        _ = try await newcomer(hears: mine, following: mine, lips: mine, mouth: mouth)
        XCTAssertTrue(mouth.mouth.isKnown())
        let visited = try await newcomer(hears: mine, following: mine, lips: "did you see the game last night", mouth: mouth)
        XCTAssertEqual(visited.typed, [Self.written(mine)])
        let helped = try await newcomer(
            hears: "please spend the town later", following: "please spend the town later", lips: mine, mouth: mouth
        )
        XCTAssertEqual(helped.typed, [Self.written(mine)], "a word or two they still put right")
    }

    /// A colleague talks into the camera, and both readers wrote that down. Nobody followed the person, so
    /// nobody knows whose mouth it was.
    func testWhatEverybodyHeardShowsNoMouth() async throws {
        let mine = "please send the brown letter", room = "did you see the game last night"
        let mouth = LipTakeCoordinator()
        let theirs = try await newcomer(hears: room, following: nil, lips: room, mouth: mouth)
        XCTAssertEqual(theirs.typed, [Self.written(room)])
        XCTAssertFalse(mouth.mouth.isKnown())
        let later = try await newcomer(
            [1, 0, 0, 0, 0, -6.0], hears: mine, following: mine, lips: "something nobody has said", mouth: mouth
        )
        XCTAssertEqual(later.typed, [Self.written(mine)])
    }

    /// Between two readings the lips decide at once: they say one of them.
    func testTheLipsChooseBetweenTwoReadingsOfSomebodyNew() async throws {
        let mine = "please send the brown letter", room = "did you see the game last night"
        for (free, led) in [(room, mine), (mine, room)] {
            let take = try await newcomer(hears: free, following: led, lips: mine)
            XCTAssertEqual(take.typed, [Self.written(mine)], "\(free), \(led)")
        }
        // What the whole room said may be a colleague's who stands in the picture.
        let mouth = LipTakeCoordinator()
        _ = try await newcomer(hears: mine, following: room, lips: mine, mouth: mouth)
        let later = try await newcomer(hears: room, following: room, lips: "something nobody has said", mouth: mouth)
        XCTAssertEqual(later.typed, [Self.written(room)])
    }

    /// Whoever follows the whisper may find one word of it. Of a short sentence that is a loss, and lips that saw
    /// no more than the same word don't bring it back.
    func testLipsBringBackNoPartThatWasTurnedDown() async throws {
        let whole = "send the new file today"
        for lips in ["today", "file today"] {
            for loud in [-0.5, -6.0] {
                let take = try await newcomer([1, 0, 0, 0, 0, loud], hears: whole, following: "today", lips: lips)
                XCTAssertEqual(take.typed, [Self.written(whole)], "\(lips), \(loud)")
            }
        }
    }

    /// No face, no words on the lips, or nobody else in the room: everything is as without a camera.
    func testWithoutLipsSomebodyNewIsHeardAsEver() async throws {
        let mine = "please send the brown letter", room = "did you see the game last night"
        for lips in [nil, ""] {
            let take = try await newcomer(hears: room, following: mine, lips: lips)
            XCTAssertEqual(take.typed, [Self.written(mine)])
        }
        let alone = try await newcomer([0, 1, 0, 0, 0, 0], hears: mine, following: room, lips: "somebody else's words here")
        XCTAssertEqual(alone.typed, [Self.written(mine)])
    }

    /// Two German words after an English dictation, beside others. The English model writes English for them, too. A
    /// camera that saw nobody changes nothing about whose words stand.
    func testACameraThatSawNobodyLeavesAnotherLanguageAlone() async throws {
        for hasCamera in [false, true] {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("Bitte") })
            (ear.sureEnglish, ear.lipListeners) = { ($0.sureEnglish, $0.lipListeners) }(Self.withLips(second: "please send it today", own: nil))
            ear.followingAWhisper = { _, _, _ in "please send it today" }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, -6]),
                transcribeSamples: { _ in ASRResult(text: "Bitte nicht", audioDuration: 2, processingDuration: 0) },
                secondEar: ear,
                configure: { controller in
                    controller.expectsEnglish = true
                    controller.knowsVoice = { false }
                    if hasCamera { Self.lookAtOneFace(controller, says: "", joiner: OneSentence(says: nil), isLocked: false) }
                }
            )
            XCTAssertEqual(out.typed, ["Bitte nicht"], "camera: \(hasCamera)")
        }
    }

    private struct OneFace: LipCameraCapturing {
        private struct Take: LipCameraTake {
            let sessionID: DictationSessionID
            let start: Double
            let cuts = AsyncStream<LipCutFrame> { $0.finish() }
            func cancel() async {}
            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                let crop = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop)
                return LipCutTakeSnapshot(
                    cameraUID: "one", audioStartTimestamp: start, audioEndTimestamp: audioEndTimestamp,
                    cuts: (0..<60).map { .init(timestampSeconds: start + Double($0) / 25, lip: crop, face: crop, faceSeen: true) }
                )
            }
        }
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            Take(sessionID: session, start: audioStartTimestamp)
        }
        func cancelAll() {}
    }

    private struct OneSentence: LipPieceJoining {
        let says: String?
        var joined: String?
        var sureness = -Double.infinity
        var isReady: Bool { true }
        func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { joined.map { .init(joinedText: $0) } }
        func look(_: LipLookRequest) async -> LipReading? {
            says.map { says in
                LipReading(sentence: says, sureness: sureness) { sentences in
                    sentences.map { text in Array(repeating: text == says ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
                }
            }
        }
    }

    /// The same, and the lips are sure of their own sentence. That says nothing for the one that came back, and
    /// what waits for a click sends no message.
    func testLipsThatAreSureOfARejectedSentenceSendNothing() async throws {
        let inserter = FakeInserter()
        let out = try await runTake(
            samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { _ in
                ASRResult(
                    text: "Please ship it on Friday. Send it.", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true
                )
            },
            secondEar: Self.withLips(second: "sun the few flies", own: "call him in march"),
            testInserter: inserter, pipeline: TextPipeline(allowPressReturnCommand: true),
            configure: { Self.lookAtOneFace($0, says: "call him in march", joiner: SureSentence(says: "call him in march")) }
        )
        let typed = await inserter.insertedTexts, returns = await inserter.returnPresses
        XCTAssertEqual(typed, [])
        XCTAssertEqual(returns, 0)
        XCTAssertEqual(out.waiting, "Please ship it on Friday.")
    }

    private struct SureSentence: LipPieceJoining {
        let says: String
        var isReady: Bool { true }
        func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
        func look(_: LipLookRequest) async -> LipReading? {
            LipReading(sentence: says, sureness: -0.2) { [says] sentences in
                sentences.map { text in Array(repeating: text == says ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
            }
        }
    }

    /// A later, timed join must respect the same refusal and gap as readTwice.
    func testLateLipJoinRespectsNobodyAndIncompleteAudio() async throws {
        struct Room: LipAcousticClassifying, LipPieceJoining {
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { .loudRoom }
            var isReady: Bool { true }
            func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                LipPieceJoinResult(joinedText: "send the new file", lipsBest: "send the new file")
            }
        }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in XCTFail("no second reading"); return nil }
        for (nobody, gap) in [(true, false), (true, true), (false, true), (false, false)] {
            let coordinator = LipTakeCoordinator()
            let out = try await runTake(
                samples: Self.normalTone,
                signs: AimSigns(nobody ? [0, 0, 0, 0, 1, -16] : gap ? [1, 0, 0, 0, 0, 0] : [0, 0, 1, 0, 0, 0]),
                lostAudio: gap ? .milliseconds(60) : nil,
                transcribeSamples: { _ in
                    let text = "send the blue file"
                    let words = text.split(separator: " ").enumerated().map { index, word in
                        ASRResult.Word(text: String(word), start: Double(index) * 0.3 + 0.1, end: Double(index) * 0.3 + 0.3)
                    }
                    return ASRResult(text: text, words: words, audioDuration: 2, processingDuration: 0,
                                     usedSpeakerConditioning: true, engineRun: 1)
                }, secondEar: ear, draftHold: DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 }),
                configure: { controller in
                    controller.expectsEnglish = true
                    controller.lipReading = {
                        LipReadingSource(
                            config: .init(isSwitchOn: true, developerModelPath: "/fake/lips.gguf",
                                          isModelFilePresent: true, isPlatformSupported: true, deadline: .seconds(5)),
                            camera: OneFace(), joiner: Room(), acoustics: Room(), coordinator: coordinator
                        )
                    }
                }
            )
            XCTAssertEqual(out.typed, nobody ? [] : [gap ? "Send the blue file" : "Send the new file"])
            XCTAssertEqual(out.waiting, nobody ? "Send the blue file" : nil)
            XCTAssertEqual(coordinator.mouth.isKnown(), !nobody && !gap, "only an eligible take may teach the next one")
        }
    }

    /// Colleagues talk beside a silent person whose voice Ramble was never taught. A face in the picture sets none of
    /// their words free.
    func testTheLipsSetNobodysWordsFree() async throws {
        struct Room: LipAcousticClassifying, LipPieceJoining {
            func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { .loudRoom }
            var isReady: Bool { true }
            func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
                LipPieceJoinResult(joinedText: "send the new file", lipsBest: "send the new file")
            }
        }
        for (nobody, typed) in [(true, []), (false, ["Send the new file"])] as [(Bool, [String])] {
            let out = try await runTake(
                samples: Self.normalTone, signs: AimSigns(nobody ? [0, 0, 0.001, 0, 0.999, -60] : [0, 0, 1, 0, 0, 0]),
                transcribeSamples: { _ in
                    let text = "send the blue file"
                    let words = text.split(separator: " ").enumerated().map { index, word in
                        ASRResult.Word(text: String(word), start: Double(index) * 0.3 + 0.1, end: Double(index) * 0.3 + 0.3)
                    }
                    return ASRResult(text: text, words: words, audioDuration: 2, processingDuration: 0, engineRun: 1)
                },
                configure: { controller in
                    controller.expectsEnglish = true
                    controller.knowsVoice = { false }
                    controller.lipReading = {
                        LipReadingSource(
                            config: .init(isSwitchOn: true, developerModelPath: "/fake/lips.gguf",
                                          isModelFilePresent: true, isPlatformSupported: true, deadline: .seconds(5)),
                            camera: OneFace(), joiner: Room(), acoustics: Room(), isVoiceLockOn: { false }
                        )
                    }
                }
            )
            XCTAssertEqual(out.typed, typed)
            XCTAssertEqual(out.finished.map(\.holdReason), [nobody ? .unverifiedWhisper : nil])
        }
    }

    /// A known mouth proposed different words, but the command guard kept
    /// the first sentence. The rejected sentence changed no words.
    func testDoNotCountARejectedLipSentence() async throws {
        let first = "Please ship it Friday. Send it."
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in
            "sun the few flies".split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
        }
        let scored = MeasurementBox<Bool>()
        ear.lipListeners = LipListeners(judge: { texts, _ in
            scored.set(true)
            return texts.map { .init(chances: [-0.1], written: $0) }
        }, likeness: { _ in [0.65] })
        var counted: [TakeSigns] = []
        let out = try await runTake(
            samples: Self.normalTone, signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear, pipeline: TextPipeline(allowPressReturnCommand: true),
            configure: { controller in
                controller.onTakeSigns = { counted.append($0) }
                controller.lipReading = {
                    LipReadingSource(
                        config: .init(isSwitchOn: true, developerModelPath: "/fake/lips.gguf",
                                      isModelFilePresent: true, isPlatformSupported: true, deadline: .seconds(5)),
                        camera: OneFace(), joiner: OneSentence(says: "move these notes home"),
                        coordinator: LipTakeCoordinator(knowsMouth: true)
                    )
                }
            }
        )
        XCTAssertEqual(scored.get(), true)
        XCTAssertEqual(out.typed, ["Please ship it Friday."])
        let signs = try XCTUnwrap(counted.first)
        XCTAssertEqual(signs.counted(at: .now).lipWords, 0)
    }

    /// Words that go in without a question can be taken back, and a sent message can't. So they never press
    /// Return, whoever vouches for them, and what is said to Ramble itself is only written.
    func testWhatGoesInUnaskedNeverPressesReturn() async throws {
        let alone = BlankWhisperTests.sound(breath: 0.01, voice: 0), beside = BlankWhisperTests.sound(breath: 0.01, voice: 0.05)
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in nil }
        let doubt = DraftHoldSource(recordedLikeness: { _ in 0.42 }, spokenLikeness: { _ in 0.42 })
        func take(
            _ first: String, in sound: [Float], ear: SecondEarSource, hold: DraftHoldSource? = nil, unlocked: String? = nil, says: String? = nil
        ) async throws -> (RunOutcome, unsure: Int) {
            var unsure = 0
            let out = try await runTake(
                samples: sound, signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { _ in
                    ASRResult(text: first, audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, draftHold: hold, pipeline: TextPipeline(allowPressReturnCommand: true),
                configure: {
                    $0.expectsEnglish = true
                    $0.readWithoutVoiceLock = { _, _ in unlocked }
                    $0.onUnsureWordsWritten = { _, _ in unsure += 1 }
                    if let says { Self.lookAtOneFace($0, says: says, joiner: OneSentence(says: says, sureness: -0.2)) }
                }
            )
            return (out, unsure)
        }
        // Nobody knows whose whisper it is, with words from Voice Lock and without.
        for (first, hold, unlocked) in [("Please call me back. Send it.", doubt, nil), ("", nil, "Please call me back. Send it.")] as [(String, DraftHoldSource?, String?)] {
            let (out, unsure) = try await take(first, in: alone, ear: ear, hold: hold, unlocked: unlocked)
            XCTAssertEqual(out.typed.map { $0.hasPrefix("Please call me back.") }, [true], first)
            XCTAssertEqual(out.returnPresses, 0, first)
            XCTAssertEqual(unsure, 1, first)
        }
        // The lips are sure of another sentence, but it would take the command away, so the ear's stands. They
        // don't vouch for that one: beside people who talk it waits.
        let lost = Self.withLips(second: "sun the few flies", own: nil)
        let (kept, unsure) = try await take("Please ship it on Friday. Send it.", in: beside, ear: lost, hold: doubt, says: "call him in march")
        XCTAssertEqual(kept.typed, [])
        XCTAssertEqual(kept.waiting?.hasPrefix("Please ship it on Friday."), true)
        XCTAssertEqual([kept.returnPresses, unsure], [0, 0])
        // A voice that is surely the person's still sends.
        let sure = DraftHoldSource(recordedLikeness: { _ in 0.6 }, spokenLikeness: { _ in 0.6 })
        let (sent, asked) = try await take("Please call me back. Send it.", in: alone, ear: ear, hold: sure)
        XCTAssertEqual(sent.typed, ["Please call me back."])
        XCTAssertEqual([sent.returnPresses, asked], [1, 0])
    }

    /// The same where the ears heard them and only their voice is in doubt.
    func testUnsureWordsBringNoLineIntoATerminal() async throws {
        let alone = BlankWhisperTests.sound(breath: 0.01, voice: 0)
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in nil }
        for (app, end) in [("com.apple.Terminal", ""), ("com.apple.Notes", "\n")] {
            let inserter = FakeInserter()
            inserter.frontmost = TargetApplication(bundleIdentifier: app, processIdentifier: 7, localizedName: "")
            _ = try await runTake(
                samples: alone, signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { _ in
                    ASRResult(text: "Please call me back. New line.", audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, draftHold: DraftHoldSource(recordedLikeness: { _ in 0.42 }, spokenLikeness: { _ in 0.42 }),
                testInserter: inserter, configure: { $0.expectsEnglish = true }
            )
            let texts = await inserter.insertedTexts
            XCTAssertEqual(texts, ["Please call me back." + end], app)
        }
    }

    /// The lips have answered, and only then the camera goes off or the key goes down for the
    /// next take. The words stand, and wait for a click where they waited before. A colleague
    /// is heard by the free reading only, so nothing else may be written in their place.
    func testWhatTheLipsHaveSaidStands() async throws {
        enum Moment: CaseIterable { case reported, inserting, confirmed }
        let seen = "send the blue file"
        for moment in Moment.allCases {
            for isPress in [true, false] {
                for (first, likeness) in [(seen, 0.42), (seen, 0.65), ("", 0.65)] as [(String, Float)] {
                    var happened = false, counted: [TakeSigns] = []
                    let mouth = LipTakeCoordinator(knowsMouth: true)
                    let out = try await runTake(
                        samples: Self.normalTone, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                        transcribeSamples: { _ in
                            ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                        },
                        secondEar: Self.withLips(second: "so I told him that", own: seen),
                        draftHold: DraftHoldSource(recordedLikeness: { _ in likeness }, spokenLikeness: { _ in likeness }),
                        configure: { controller in
                            Self.lookAtOneFace(controller, says: seen, mouth: mouth)
                            controller.onTakeSigns = { counted.append($0) }
                            let happens: @MainActor () -> Void = { [weak controller] in
                                happened = true
                                if isPress { _ = mouth.beginTake(sessionID: .init()) } else { controller?.cancelLipReadingCamera() }
                            }
                            switch moment {
                            case .reported: controller.onSecondEar = { _ in happens() }
                            case .inserting: controller.onStateChange = { if $0 == .inserting { happens() } }
                            case .confirmed: controller.onConfirmedLanguage = { _ in happens() }
                            }
                        }
                    )
                    let what = "\(moment), press \(isPress), first \(first), likeness \(likeness)"
                    XCTAssertTrue(happened, what)
                    XCTAssertEqual(out.typed, ["Send the blue file"], what)
                    XCTAssertEqual(counted.map(\.sawLips), [true], what)
                }
            }
        }
    }

    /// The same with real presses, one after the other, each before the words of the last are in.
    func testNextPressAfterTheLipsAnswered() async throws {
        let seen = "send the blue file"
        var reports = 0
        let out = try await runTake(
            samples: Self.normalTone, signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: "send the new file", own: "send the blue folder"),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 }),
            configure: { controller in
                Self.lookAtOneFace(controller, says: seen)
                controller.onSecondEar = { [weak controller] _ in
                    reports += 1
                    guard reports < 3, let controller else { return }
                    controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        controller.stop(releasedAt: .now)
                    }
                }
            }
        )
        XCTAssertEqual(reports, 3)
        XCTAssertEqual(out.typed, Array(repeating: "Send the blue file", count: 3))
    }

    /// The next take was spoken already, and the lips of this one still aren't through. Now
    /// somebody waits, so this one goes in as it does without a camera. The next key is held
    /// long enough for a dictation: a tap says nothing that would have to wait.
    func testTheNextReleaseEndsTheWaitForTheLips() async throws {
        let gate = Gate(), reading = ReadyLatch<Bool>()
        let film = WhisperFilm(reading: {
            reading.resolve(true)
            await gate.pass()
        })
        let out = try await runTake(
            samples: Self.normalTone, signs: AimSigns([1, 0, 0, 0, 0, 0]),
            transcribeSamples: { _ in
                ASRResult(text: "send the blue file", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: Self.withLips(second: "send the new file", own: "send the new file"),
            configure: { controller in
                Self.lookAtOneFace(controller, says: "", joiner: film)
                Task { @MainActor [weak controller] in
                    _ = await reading.wait(upTo: .seconds(10))
                    controller?.lipReading = nil
                    controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
                    try? await Task.sleep(for: .milliseconds(500))
                    controller?.stop(releasedAt: .now)
                }
            }
        )
        await gate.open()
        XCTAssertEqual(out.typed, ["Send the new file", "Send the new file"])
    }

    /// Beside a loud neighbour the free reading writes the neighbour. When the next dictation
    /// is said before the lips are through, the reading that follows the person's voice counts,
    /// and the judge says as ever whether it needs a click. Where Voice Lock heard nothing it
    /// needs one: the judge's sound isn't read any more then.
    func testTheNextReleaseLeavesTheWordsInThePersonsVoice() async throws {
        for (first, isThePersons) in [("so I told him", true), ("", true), ("so I told him", false), ("", false)] {
            let gate = Gate(), reading = ReadyLatch<Bool>()
            let film = WhisperFilm(reading: {
                reading.resolve(true)
                await gate.pass()
            })
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: "so I told him that", own: "send the blue file"),
                draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
                whisperOwner: Self.judge(lands: isThePersons),
                configure: { controller in
                    Self.lookAtOneFace(controller, says: "", joiner: film)
                    Task { @MainActor [weak controller] in
                        _ = await reading.wait(upTo: .seconds(10))
                        controller?.lipReading = nil
                        controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
                        try? await Task.sleep(for: .milliseconds(500))
                        controller?.stop(releasedAt: .now)
                    }
                }
            )
            await gate.open()
            let what = "\(first), the person's \(isThePersons), typed \(out.typed)"
            XCTAssertEqual(out.finished.first?.text, "Send the blue file", what)
            XCTAssertEqual(out.finished.first?.holdReason, isThePersons && !first.isEmpty ? nil : .unverifiedWhisper, what)
        }
    }

    /// Everybody in this room is a neighbour: the only face, the voice and both readings. The
    /// judge says so, and the voice is nothing like the person's. Whatever is known about the
    /// mouth that usually sits there, the words wait. And the neighbour's mouth learns nothing
    /// from it, however often they speak.
    func testANeighboursWordsWaitForAClick() async throws {
        let theirs = "we meet at four in the lobby"
        for knowsMouth in [false, true] {
            for (first, isJudged) in [(theirs, true), (theirs, false), ("", true), ("", false)] {
                let mouth = LipTakeCoordinator(knowsMouth: knowsMouth)
                for take in 1...2 {
                    let out = try await runTake(
                        samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                        transcribeSamples: { _ in
                            ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                        },
                        secondEar: Self.withLips(second: theirs, own: theirs, likeness: 0.08),
                        draftHold: DraftHoldSource(recordedLikeness: { _ in 0.08 }, spokenLikeness: { _ in 0.08 }),
                        whisperOwner: isJudged ? Self.judge(lands: false) : nil,
                        configure: { Self.lookAtOneFace($0, says: theirs, mouth: mouth) }
                    )
                    let what = "known \(knowsMouth), first \(first), judged \(isJudged), take \(take)"
                    XCTAssertEqual(out.typed, [], what)
                    XCTAssertEqual(out.waiting, "We meet at four in the lobby", what)
                    XCTAssertEqual(mouth.mouth.isThePersons(), knowsMouth, what)
                }
            }
        }
    }

    /// A mouth is believed about the words as soon as it says what was heard. It spares a
    /// click only once a take was typed for the voice alone while the lips said the same.
    func testAMouthSparesAClickOnlyOnceTheVoiceHasShownWhoseItIs() async throws {
        let theirs = "send the blue file"
        func take(_ mouth: LipTakeCoordinator, lands: Bool, says: String? = nil) async throws -> RunOutcome {
            try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: theirs, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: "sun the few flies", own: theirs),
                draftHold: DraftHoldSource(recordedLikeness: { _ in 0.42 }, spokenLikeness: { _ in 0.42 }),
                whisperOwner: Self.judge(lands: lands),
                configure: { Self.lookAtOneFace($0, says: says ?? theirs, mouth: mouth) }
            )
        }
        let mouth = LipTakeCoordinator()
        for _ in 0..<2 {
            let doubted = try await take(mouth, lands: false)
            XCTAssertEqual(doubted.typed, [])
            XCTAssertEqual(doubted.waiting, "Send the blue file", "not known yet")
        }
        let known = try await take(mouth, lands: true)
        XCTAssertEqual(known.typed, ["Send the blue file"])
        XCTAssertTrue(mouth.mouth.isThePersons())
        XCTAssertFalse(mouth.remembersMouth, "both ears have to hear the same for that")
        let spared = try await take(mouth, lands: false)
        XCTAssertEqual(spared.typed, ["Send the blue file"], "a known mouth")
        // Somebody else's mouth has no say at all.
        let other = try await take(mouth, lands: false, says: "bring me the other cable")
        XCTAssertEqual(other.typed, [])
        XCTAssertEqual(other.waiting, "Send the blue file")
        XCTAssertFalse(mouth.mouth.isThePersons())
    }

    /// "Leave out other people’s whispers" is off, or knows no place yet: a whisper of which Voice
    /// Lock heard words goes in at once and shows whose mouth it is. Nobody needs that switch.
    func testWithoutTheJudgeAWhisperGoesInAndTeachesTheMouth() async throws {
        for second in ["send the blue file", "sun the few flies"] {
            let mouth = LipTakeCoordinator()
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: "send the blue file", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: Self.withLips(second: second, own: "send the blue file"),
                configure: { Self.lookAtOneFace($0, says: "send the blue file", mouth: mouth) }
            )
            XCTAssertEqual(out.typed, ["Send the blue file"], second)
            XCTAssertNil(out.waiting)
            XCTAssertTrue(mouth.mouth.isThePersons(), second)
        }
    }

    /// The film was read at the key's release and nobody asked for it: the take went another
    /// way. The reader still has every picture of it then, and gives them back.
    func testUnusedEarlyReadingReleasesItsPictures() async throws {
        struct Reader: LipPieceJoining {
            let read: ReadyLatch<Bool>, freed: ReadyLatch<DictationSessionID>
            var isReady: Bool { true }
            func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
            func look(_ request: LipLookRequest) async -> LipReading? {
                read.resolve(true)
                return LipReading(sentence: "send the blue file") { $0.map { _ in [-0.1] } }
            }
            func cancelTake(session: DictationSessionID) async { freed.resolve(session) }
        }
        for first in ["bitte morgen um neun", "send the blue file"] {
            let read = ReadyLatch<Bool>(), freed = ReadyLatch<DictationSessionID>()
            let known = Self.withLips(second: "send the blue file", own: nil)
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("morgen") })
            (ear.sureEnglish, ear.lipListeners) = (known.sureEnglish, known.lipListeners)
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    _ = await read.wait(upTo: .seconds(60))
                    return ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear,
                configure: { Self.lookAtOneFace($0, says: "", joiner: Reader(read: read, freed: freed)) }
            )
            XCTAssertEqual(out.typed.count, 1)
            let session = await freed.wait(upTo: .seconds(10))
            XCTAssertNotNil(session, first)
        }
    }

    func testNobodyCannotLendTheJudgesProofToTheRejectedRoomText() async throws {
        for review in [true, false] {
            for clear in ["please close the door", ""] {
                let judge = PretendJudge { _, _ in WhisperOwnerAnswer(lands: true, clearest: Self.clearestAudio) }
                var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                ear.sureEnglish = { _ in XCTFail("nobody spoke to the Mac"); return nil }
                let out = try await runTake(
                    samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
                    signs: AimSigns([0.1, 0, 0, 0, 0.9, -16]),
                    transcribeSamples: { samples in
                        ASRResult(text: samples == Self.clearestAudio ? clear : "words from the next desk. Send it.",
                                  audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: ear, draftHold: review ? DraftHoldSource(spokenLikeness: { _ in 0.2 }) : nil,
                    whisperOwner: WhisperOwnerSource(judge: judge), pipeline: TextPipeline(allowPressReturnCommand: true)
                )
                XCTAssertEqual(judge.askCount, 1)
                // The network and the judge stand against each other: a click decides, and
                // the judge's own sound is what the person is shown.
                XCTAssertEqual(out.typed, [], "review = \(review)")
                XCTAssertEqual(
                    out.waiting?.hasPrefix(clear.isEmpty ? "Words from the next desk" : "Please close the door"), true,
                    "review = \(review): \(out.waiting ?? "nothing waits")"
                )
                XCTAssertEqual(out.returnPresses, 0)
            }
        }
    }

    /// Whenever the person's voice is forgotten, before, during or after the judge and the
    /// readings, a take in which nobody was heard types nothing.
    func testForgettingTheVoiceAtAnyMomentReleasesNoWordsWhereNobodyWasHeard() async throws {
        for (first, lands) in [("tell him it is late", true), ("tell him it is late", false), ("", true), ("...", true)] {
            for review in [false, true] {
                for moment in 0...12 {
                    let looks = MeasurementBox<Int>()
                    let judge = PretendJudge { _, _ in
                        WhisperOwnerAnswer(lands: lands, score: lands ? 0.94 : 0.08, spoken: false, clearest: Self.clearestAudio)
                    }
                    var ear = SecondEarSource(
                        taught: [], readers: [.english: { _, _ in "words from the next desk" }], isEnglish: { _ in true }
                    )
                    ear.sureEnglish = { _ in XCTFail("nobody spoke to the Mac"); return nil }
                    let out = try await runTake(
                        samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000), signs: AimSigns([0.2, 0, 0, 0, 0.8, -20]),
                        transcribeSamples: { samples in
                            ASRResult(
                                text: samples == Self.clearestAudio ? "close the front door" : first, audioDuration: 2,
                                processingDuration: 0, usedSpeakerConditioning: true
                            )
                        },
                        secondEar: ear,
                        draftHold: review ? DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 }) : nil,
                        whisperOwner: WhisperOwnerSource(judge: judge, isOwnerValid: {
                            looks.set((looks.get() ?? 0) + 1)
                            return (looks.get() ?? 0) <= moment
                        }),
                        configure: { $0.expectsEnglish = true }
                    )
                    let what = "first \"\(first)\", lands \(lands), review \(review), forgotten after \(moment) of \(looks.get() ?? 0)"
                    XCTAssertEqual(out.typed, [], what)
                    if moment == 12 {
                        let waits = lands ? "Close the front door" : first.isEmpty ? nil : "Tell him it is late"
                        XCTAssertEqual(out.waiting, waits, what)
                    }
                }
            }
        }
    }

    func testShortAimedSpeechRespectsNobody() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in [] }
        for nobody in [true, false] {
            let out = try await runTake(
                samples: Self.normalTone, signs: AimSigns(nobody ? [0, 0, 0, 0, 1, -20] : [0, 0, 0, 1, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: "send it", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, draftHold: DraftHoldSource(recordedLikeness: { _ in 0.6 }),
                configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, nobody ? [] : ["Send it"])
            XCTAssertEqual(out.waiting, nobody ? "Send it" : nil)
        }
    }

    /// The person speaks in a very quiet room, and the network says that nobody does: the
    /// sentence is typed as without the network, whether or not other voices wait for a click.
    /// A stranger who speaks while the person is silent is still kept out.
    func testOnlyASoundThatTheNetworkTookAwayIsNobodys() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in XCTFail("it was spoken aloud"); return nil }
        for review in [false, true] {
            for (nobody, kept, isOwn) in [
                (0.9, -0.4, true), (0.994, -4, true), (0.9, -14, false), (1, -85, false), (0.997, -0.6, false)
            ] {
                let out = try await runTake(
                    samples: Self.normalTone, signs: AimSigns([0, 0, 0, 1 - nobody, nobody, kept]),
                    transcribeSamples: { _ in
                        ASRResult(text: "please bring the blue folder back", audioDuration: 2, processingDuration: 0,
                                  usedSpeakerConditioning: true)
                    },
                    secondEar: ear, draftHold: review ? DraftHoldSource(recordedLikeness: { _ in 0.6 }) : nil,
                    configure: { $0.expectsEnglish = true }
                )
                let what = "nobody \(nobody), kept \(kept), review \(review)"
                XCTAssertEqual(out.typed, isOwn ? ["Please bring the blue folder back"] : [], what)
                XCTAssertEqual(out.waiting, !isOwn && review ? "Please bring the blue folder back" : nil, what)
            }
        }
    }

    func testAimedWhisperStillNeedsConfirmationWithoutAnEnglishAnswer() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in nil }
        for source in [ear, nil] {
            for likeness: Float in [0.42, 0.6] {
                let out = try await runTake(
                    samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05), signs: AimSigns([1, 0, 0, 0, 0, 0]),
                    transcribeSamples: { _ in
                        ASRResult(text: "please bring the blue folder", audioDuration: 2,
                                  processingDuration: 0, usedSpeakerConditioning: true)
                    },
                    secondEar: source,
                    draftHold: DraftHoldSource(recordedLikeness: { _ in likeness }, spokenLikeness: { _ in likeness })
                )
                XCTAssertEqual(out.typed, likeness < 0.5 ? [] : ["Please bring the blue folder"])
                XCTAssertEqual(out.waiting, likeness < 0.5 ? "Please bring the blue folder" : nil)
                XCTAssertEqual(out.finished.first?.holdReason, likeness < 0.5 ? .unverifiedWhisper : nil)
            }
        }
    }

    func testMissingFramesCannotReopenAnAimedRefusal() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in "please bring it back" }],
                                  isEnglish: { _ in true })
        ear.sureEnglish = { _ in XCTFail("never replace a take with a gap"); return nil }
        ear.whisperVoice = { _ in Self.voice(likeness: 0.7, steps: Self.whisperSteps()) }
        for (signs, expected) in [
            ([1, 0, 0, 0, 0, 0], []), ([0, 0, 0, 0, 1, -16], []), ([0, 1, 0, 0, 0, 0], ["Please bring it back"])
        ] as [([Double], [String])] {
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns(signs), lostAudio: .milliseconds(60),
                transcribeSamples: { _ in
                    ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, expected, "\(signs)")
        }
    }

    func testAnAimedSecondSentenceCannotInventOrUndoACorrection() async throws {
        for (first, other, expected) in [
            ("Please ship it Friday.", "Please ship it Friday. Scratch that.", "Please ship it Friday."),
            ("Take the bus. Scratch that. Take the train.", "Take the bus. Scratch hat. Take the train.", "Take the train."),
            ("Please ship it Friday.", "Please ship it Monday.", "Please ship it Monday.")
        ] {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in
                other.split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
            }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear
            )
            XCTAssertEqual(out.typed, [expected])
        }
    }

    func testAimedSentenceRetainsADictionaryExpansionAcrossPunctuation() async throws {
        let entry = DictionaryReplacement(spoken: "week end", written: "WeekEnd", inflects: false)
        let pipeline = TextPipeline(replacements: [entry])
        for (other, expected) in [
            ("open week. End tomorrow", "Open WeekEnd tomorrow"),
            ("open week end today", "Open WeekEnd today")
        ] {
            var ear = SecondEarSource(taught: [entry], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in
                other.split(separator: " ").map { .init(text: String($0), certainty: 0.99, start: 0, end: 0.1) }
            }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: "open week end tomorrow", audioDuration: 2, processingDuration: 0,
                              usedSpeakerConditioning: true)
                },
                secondEar: ear, pipeline: pipeline
            )
            XCTAssertEqual(out.typed, [expected])
        }
    }

    func testAimedWhisperKeepsATaughtNameAlreadyWrittenByTheFirstReader() async throws {
        let entry = DictionaryReplacement(spoken: "week end", written: "WeekEnd", inflects: false)
        for (first, other, expected) in [
            ("open week end tomorrow", "ouvrir le dossier demain", "Open WeekEnd tomorrow"),
            ("open WeekEnd again tomorrow", "ouvrir le dossier demain", "Open WeekEnd again tomorrow"),
            ("open WeekEnd again tomorrow", "Ouvrir WeekEnd demain", "Ouvrir WeekEnd demain")
        ] {
            var ear = SecondEarSource(taught: [entry], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in XCTFail("the French reader answered"); return nil }
            ear.whisperVoice = { _ in Self.voice(likeness: 0.7, steps: Self.whisperSteps()) }
            ear.tongue = WhisperTongue(personal: ["en", "fr"], judge: { text, _ in
                text.contains("demain") ? "fr" : "en"
            }) { _, _, _, _ in other }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: first, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, pipeline: TextPipeline(replacements: [entry])
            )
            XCTAssertEqual(out.typed, [expected], first)
        }
    }

    /// The lips are read in English only. A French whisper beside the camera stays French,
    /// and where the second one hears no French, they have their say as ever.
    func testTheLipsDoNotTurnAFrenchWhisperIntoEnglish() async throws {
        for (french, expected) in [("Appelle le demain matin", "Appelle le demain matin"), (nil, "Call him in march")] {
            var ear = Self.withLips(second: "call him in march", own: "call him in march")
            ear.whisperVoice = { _ in Self.voice(likeness: 0.7, steps: Self.whisperSteps()) }
            ear.tongue = WhisperTongue(personal: ["en", "fr"], judge: { text, _ in
                text.contains("demain") ? "fr" : "en"
            }) { _, _, _, _ in french }
            let out = try await runTake(
                samples: Self.whisperNoise, signs: AimSigns([1, 0, 0, 0, 0, 0]),
                transcribeSamples: { _ in
                    ASRResult(text: "apple the man in march", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, configure: { Self.lookAtOneFace($0, says: "call him in march") }
            )
            XCTAssertEqual(out.typed, [expected])
        }
    }

    func testClearestFallbackCannotAddReturnAfterThePrimaryVeto() async throws {
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.94, spoken: false, clearest: Self.clearestAudio)
        }
        for allowed in [false, true] {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in
                "Please call me back. Send it.".split(separator: " ").map {
                    .init(text: String($0), certainty: 0.99, start: 0, end: 0.1)
                }
            }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
                signs: AimSigns([0, 1, 0, 0, 0, 0]),
                transcribeSamples: { sound in
                    let first = allowed ? "Please call me back. Send it." : "Please call me back."
                    return ASRResult(text: sound == Self.clearestAudio ? "Scratch that." : first,
                                     audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge),
                pipeline: TextPipeline(allowPressReturnCommand: true)
            )
            XCTAssertEqual(out.returnPresses, allowed ? 1 : 0)
            XCTAssertEqual(out.typed, ["Please call me back."])
        }
    }

    func testASecondHearingCannotReplaceTheWordsRecoveredAfterABlankLock() async throws {
        for lands in [true, false] {
            let judge = PretendJudge { _, _ in WhisperOwnerAnswer(lands: lands, clearest: Self.clearestAudio) }
            var ear = SecondEarSource(
                taught: [], readers: [.english: { _, _ in "words from the next desk" }], isEnglish: { _ in true }
            )
            ear.sureEnglish = { _ in XCTFail("blank beside others"); return nil }
            ear.whisperVoice = { _ in Self.voice(likeness: 0.7, others: 5, steps: Self.whisperSteps()) }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
                signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { samples in
                    ASRResult(text: samples == Self.clearestAudio ? "close the front door" : "",
                              audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge), configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, lands ? ["Close the front door"] : [])
            XCTAssertEqual(out.waiting, lands ? nil : "Close the front door")
        }
    }

    func testBlankBesideOthersNeedsALockedReadingEvenInTheJudgesSound() async throws {
        for clear in ["", "the other speaker"] {
            let judge = PretendJudge { _, _ in WhisperOwnerAnswer(lands: true, clearest: Self.clearestAudio) }
            var ear = SecondEarSource(
                taught: [], readers: [.english: { _, _ in "the other speaker" }], isEnglish: { _ in true }
            )
            ear.sureEnglish = { _ in XCTFail("blank beside others"); return nil }
            ear.whisperVoice = { _ in Self.voice(likeness: 0.7, others: 5, steps: Self.whisperSteps()) }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
                signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { samples in
                    ASRResult(text: samples == Self.clearestAudio ? clear : "", audioDuration: 2,
                              processingDuration: 0, usedSpeakerConditioning: samples != Self.clearestAudio)
                },
                secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge), configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, [])
        }
    }

    func testRevokingTheJudgeCannotReleaseWordsReadOnlyForReview() async throws {
        let valid = MeasurementBox<Bool>()
        valid.set(true)
        let judge = PretendJudge { _, _ in WhisperOwnerAnswer(lands: false, clearest: Self.clearestAudio) }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in XCTFail("blank beside others"); return nil }
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
            signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
            transcribeSamples: { samples in
                if samples == Self.clearestAudio { valid.set(false) }
                return ASRResult(text: samples == Self.clearestAudio ? "from the next desk" : "", audioDuration: 2,
                                 processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge, isOwnerValid: { valid.get() == true }),
            configure: { $0.expectsEnglish = true }
        )
        XCTAssertEqual(valid.get(), false)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.waiting, "From the next desk")
    }

    func testABlankLockWithOnlyDotsIsStillBlank() async throws {
        for miss in [true, false] {
            let judge = PretendJudge { _, _ in miss ? WhisperOwnerAnswer(lands: false, clearest: Self.clearestAudio) : nil }
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in XCTFail("blank beside others"); return nil }
            let out = try await runTake(
                samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
                signs: AimSigns([1, 0, 0, 0, 0, -0.5]),
                transcribeSamples: { samples in
                    ASRResult(text: samples == Self.clearestAudio ? "a quiet word" : "...",
                              audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge), configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.waiting, miss ? "A quiet word" : nil)
        }
    }

    func testAloneABlankWhisperCanStillBeFoundByTheSpokenMark() async throws {
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, clearest: Self.clearestAudio)
        }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in XCTFail("a blank whisper alone goes as ever"); return nil }
        ear.whisperVoice = { samples in
            guard samples == Self.whisperNoise else { return nil }
            return .init(mark: [], lock: [], whisperSteps: Self.whisperSteps(spoken: 0.6, whispered: 0.8),
                         spokenWholeSimilarity: 0.6)
        }
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
            signs: AimSigns([0, 1, 0, 0, 0, -0.5]),
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: ear, whisperOwner: WhisperOwnerSource(judge: judge),
            configure: { controller in
                controller.expectsEnglish = true
                controller.transcribeOrdinarySamples = { samples in
                    XCTAssertTrue(samples == Self.whisperNoise)
                    return ASRResult(text: "close the door", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                }
            }
        )
        XCTAssertEqual(out.typed, ["Close the door"])
    }

    func testABlankLockBesideOthersCannotRecoverABystander() async throws {
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.sureEnglish = { _ in [] }
        let lock = (0..<24).flatMap { i -> [Float] in [0.3, 0.3, i.isMultiple(of: 2) ? -1 : 0, 1] }
        let voice = LeadingEarSource.Voice(mark: [1], lock: lock)
        XCTAssertTrue(BlankTake.mayBeAWhisper(voice))
        ear.leadingEnglish = LeadingEnglishSource(
            voice: { _ in voice }, hearAhead: { _, _ in }, read: { _, _, _ in "someone else" }
        )
        // The last one is no aimed take: there the English reader does find the bystander.
        for (signs, typed) in [
            ([0, 0, 0.1, 0, 0.9, -6], []), ([1, 0, 0, 0, 0, -0.5], []), (nil, ["Someone else"])
        ] as [([Double]?, [String])] {
            let out = try await runTake(
                samples: Self.whisperNoise, signs: signs.flatMap(AimSigns.init),
                transcribeSamples: { _ in
                    ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                secondEar: ear, configure: { $0.expectsEnglish = true }
            )
            XCTAssertEqual(out.typed, typed)
            XCTAssertNil(out.waiting)
        }
    }

    func testClearestCannotPutBackWordsRemovedByVoiceLock() async throws {
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.94, spoken: false, clearest: Self.clearestAudio)
        }
        let out = try await runTake(
            samples: Self.whisperNoise, rawAudio: Self.raw48(frames: 96_000),
            transcribeSamples: { _ in
                ASRResult(text: "mine theirs", words: [
                    .init(text: "mine", start: 0, end: 0.8, confidence: 1),
                    .init(text: "theirs", start: 1, end: 1.8, confidence: 1)
                ], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: false)
            },
            whisperVoice: { _ in Self.voice(likeness: 0.7, steps: Self.whisperSteps()) },
            whisperOwner: WhisperOwnerSource(judge: judge),
            configure: { controller in
                controller.filterVoiceLockWords = { _, _ in .keepSubset(keptIndices: [0]) }
            }
        )
        XCTAssertEqual(out.typed, ["Mine"])
        XCTAssertNil(out.waiting)
    }

    func testABlankWhisperAloneIsNeverWrittenByTheAimedEnglish() async throws {
        for (text, english) in [
            ("please open that window", true),
            ("откройте окно в комнате", false),
            ("תפתח את החלון בבקשה", false),
            ("apri la finestra per favore", false)
        ] {
            let capture = RawThreeMicCapture(
                samples: Self.whisperNoise, rawAudio: nil, signs: AimSigns([0, 1, 0, 0, 0, 0])
            )
            let result = MeasurementBox<ASRResult>()
            let words = text.split(separator: " ").enumerated().map { index, word in
                let t = Double(index) * 0.3
                var w = ASRResult.Word(text: String(word), start: t, end: t + 0.2, confidence: 1)
                w.letters = .init(certainty: 1, first: t, last: t + 0.2)
                return w
            }
            result.set(ASRResult(text: text, words: words, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true))
            let inserter = FakeInserter()
            let controller = DictationController(
                capture: capture, transcribe: { _ in result.get()! }, transcribeSamples: { _ in result.get()! },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                disposer: RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 }),
                pipeline: { _ in TextPipeline() }
            )
            controller.expectsEnglish = !english
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in english }
                )
                source.sureEnglish = { _ in
                    [TwoReaders.Word(text: "reply", certainty: 0.99, start: 0, end: 0.5)]
                }
                return source
            }
            for _ in 0..<2 {
                controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
                for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
                XCTAssertEqual(controller.state, .listening)
                controller.stop()
                for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
                XCTAssertEqual(controller.state, .idle)
                result.set(ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true))
            }
            let typed = await inserter.insertedTexts
            XCTAssertEqual(Array(typed.dropFirst()), [], text)
        }
    }

    func testDoesNotLandHoldsTodaysTextEvenWhenDraftHoldIsOffOrSpokenLikenessIsHigh() async throws {
        for useDraftHold in [false, true] {
            let raw = Self.raw48()
            let judge = PretendJudge { _, _ in
                WhisperOwnerAnswer(lands: false, score: 0.08, spoken: false, clearest: Self.clearestAudio)
            }
            let out = try await runTake(
                samples: Self.whisperNoise,
                rawAudio: raw,
                transcribeSamples: { samples in
                    let text = samples == Self.clearestAudio ? "from clearest" : "colleague whisper words"
                    return ASRResult(text: text, words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
                },
                draftHold: useDraftHold
                    ? DraftHoldSource(recordedLikeness: { _ in 0.65 }, spokenLikeness: { _ in 0.65 })
                    : nil,
                whisperOwner: WhisperOwnerSource(judge: judge)
            )

            XCTAssertEqual(judge.askCount, 1)
            XCTAssertTrue(raw.isEmpty)
            XCTAssertEqual(out.typed, [], "colleague whisper must never auto-paste")
            XCTAssertEqual(out.finished.first?.text, "Colleague whisper words")
            XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
            XCTAssertEqual(out.waiting, "Colleague whisper words")
        }
    }

    func testDoesNotLandReadsClearestWhenTodaysTextIsEmptySoNothingIsThrownAway() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: false, score: 0.10, spoken: false, clearest: Self.clearestAudio)
        }
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: raw,
            transcribeSamples: { samples in
                let text = samples == Self.clearestAudio ? "whispered draft from clearest" : ""
                return ASRResult(text: text, words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            whisperOwner: WhisperOwnerSource(judge: judge)
        )

        XCTAssertEqual(judge.askCount, 1)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.text, "Whispered draft from clearest")
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(out.waiting, "Whispered draft from clearest")
    }

    // MARK: - Spoken, late, failing, empty clearest

    func testSpokenAnswerUsesTodaysWay() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.99, spoken: true, spokenScore: 0.95, clearest: Self.clearestAudio)
        }
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: raw,
            transcribeSamples: { samples in
                let text = samples == Self.clearestAudio ? "should not be read" : "today spoken text"
                return ASRResult(text: text, words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.25 }),
            whisperOwner: WhisperOwnerSource(judge: judge)
        )

        XCTAssertEqual(judge.askCount, 1)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.text, "Today spoken text")
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
    }

    func testLateJudgeFallsBackToTodaysWay() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return WhisperOwnerAnswer(lands: true, score: 0.98, spoken: false, clearest: Self.clearestAudio)
        }
        let started = ContinuousClock.now
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: raw,
            transcribeSamples: { _ in
                ASRResult(text: "today whisper text", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.20 }),
            whisperOwner: WhisperOwnerSource(judge: judge, timeout: .milliseconds(600))
        )

        XCTAssertLessThan(started.duration(to: .now), .seconds(4))
        XCTAssertEqual(judge.askCount, 1)
        XCTAssertTrue(raw.isEmpty)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)

        // Key already released past 400 ms: judge is not even asked.
        let lateJudge = PretendJudge { _, _ in
            XCTFail("judge must not be asked after key-up budget is gone")
            return nil
        }
        let exhausted = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            transcribeSamples: { _ in
                ASRResult(text: "today whisper text", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.20 }),
            whisperOwner: WhisperOwnerSource(judge: lateJudge),
            spent: .milliseconds(500)
        )
        XCTAssertEqual(lateJudge.askCount, 0)
        XCTAssertEqual(exhausted.finished.first?.holdReason, .unverifiedWhisper)
    }

    func testFailingJudgeFallsBackToTodaysWay() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in nil }
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: raw,
            transcribeSamples: { _ in
                ASRResult(text: "today whisper text", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.20 }),
            whisperOwner: WhisperOwnerSource(judge: judge)
        )

        XCTAssertEqual(judge.askCount, 1)
        XCTAssertTrue(raw.isEmpty)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(out.waiting, "Today whisper text")
    }

    func testEmptyClearestSoundKeepsTodaysText() async throws {
        // Case 1: Judge returned an empty clearest array.
        let emptyArrayJudge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.92, spoken: false, clearest: [])
        }
        let out1 = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            transcribeSamples: { _ in
                ASRResult(text: "todays whisper words", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(spokenLikeness: { _ in 0.15 }),
            whisperOwner: WhisperOwnerSource(judge: emptyArrayJudge)
        )
        XCTAssertEqual(out1.typed, ["Todays whisper words"])
        XCTAssertNil(out1.finished.first?.holdReason)

        // Case 2: Clearest has samples, but reading clearest comes out empty while today's text has words.
        let silentReadJudge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.92, spoken: false, clearest: Self.clearestAudio)
        }
        let out2 = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            transcribeSamples: { samples in
                let text = samples == Self.clearestAudio ? "" : "todays whisper words"
                return ASRResult(text: text, words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(spokenLikeness: { _ in 0.15 }),
            whisperOwner: WhisperOwnerSource(judge: silentReadJudge)
        )
        XCTAssertEqual(out2.typed, ["Todays whisper words"])
        XCTAssertNil(out2.finished.first?.holdReason)
    }

    // MARK: - Cancel, ordinary take, long take

    func testCancelWhileJudgeWorksReturnsPromptlyAndFreesRawAudio() async throws {
        let raw = Self.raw48()
        let started = ReadyLatch<Bool>()
        let gate = Gate()
        let judge = PretendJudge { _, shouldStop in
            started.resolve(true)
            await gate.pass()
            _ = shouldStop()
            return WhisperOwnerAnswer(lands: true, score: 0.95, spoken: false, clearest: Self.clearestAudio)
        }
        let capture = RawThreeMicCapture(samples: Self.whisperNoise, rawAudio: raw)
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "cancelled whisper", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.whisperOwner = { _ in WhisperOwnerSource(judge: judge, timeout: .seconds(5)) }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        controller.stop()

        let entered = await started.wait(upTo: .seconds(2))
        XCTAssertEqual(entered, true)

        let cancelAt = ContinuousClock.now
        controller.cancel()
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(controller.state, .idle)
        XCTAssertLessThan(cancelAt.duration(to: .now), .milliseconds(250), "judge must never hold up a cancel")
        XCTAssertTrue(raw.isEmpty)
        let typed = await inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)

        await gate.open()
        for _ in 0..<200 where !judge.sawStop { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(judge.sawStop)
    }

    func testOrdinarySpokenTakeNeverAsksJudge() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            XCTFail("ordinary spoken take must never ask the judge")
            return nil
        }
        let spokenSteps = Self.whisperSteps(spoken: 0.72, whispered: 0.25)
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: spokenSteps) }

        let out = try await runTake(
            samples: Self.normalTone,
            rawAudio: raw,
            transcribeSamples: { _ in
                ASRResult(
                    text: "see you all at the station on friday",
                    words: [],
                    audioDuration: 2,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            secondEar: ear,
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.72 }, spokenLikeness: { _ in 0.72 }),
            whisperOwner: WhisperOwnerSource(judge: judge)
        )

        XCTAssertEqual(judge.askCount, 0)
        XCTAssertTrue(raw.isEmpty, "raw audio must be freed at end of take")
        XCTAssertEqual(out.typed, ["See you all at the station on friday"])
    }

    func testLongTakeOverThirtySecondsNeverAsksJudge() async throws {
        let judge = PretendJudge { _, _ in
            XCTFail("take longer than 30 s must never ask the judge")
            return nil
        }
        // `WhisperOwnerRawAudio` itself refuses > 30 s, and a recording over 30 s
        // also never asks the judge even if a shorter raw buffer were attached.
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            duration: 31.0,
            transcribeSamples: { _ in
                ASRResult(
                    text: "a long whisper over thirty seconds",
                    words: [],
                    audioDuration: 31.0,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.20 }),
            whisperOwner: WhisperOwnerSource(judge: judge)
        )

        XCTAssertEqual(judge.askCount, 0)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.first?.holdReason, .unverifiedWhisper)
    }

    // MARK: - Changed microphone, non-built-in mic, revoked owner, Voice Lock off, camera

    func testChangedMicNonBuiltInMicRevokedOwnerAndVoiceLockOffKeepTodaysSay() async throws {
        // 1. Unproven changed microphone: judge must not override hold.
        let changedJudge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: true, score: 0.99, spoken: false, clearest: Self.clearestAudio)
        }
        let changedOut = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            transcribeSamples: { _ in
                ASRResult(text: "changed mic whisper", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false,
                recordedLikeness: { _ in 0.30 },
                spokenLikeness: { _ in 0.65 }
            ),
            whisperOwner: WhisperOwnerSource(
                judge: changedJudge,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )
        )
        XCTAssertEqual(changedJudge.askCount, 0)
        XCTAssertEqual(changedOut.typed, [])
        XCTAssertEqual(changedOut.finished.first?.holdReason, .unverifiedWhisper)

        // 2. Non-built-in microphone (Bluetooth): never asks judge.
        let btJudge = PretendJudge { _, _ in
            XCTFail("non-built-in mic must never ask judge")
            return nil
        }
        let btOut = try await runTake(
            samples: Self.whisperNoise,
            kind: .bluetooth,
            rawAudio: Self.raw48(),
            transcribeSamples: { _ in
                ASRResult(text: "bluetooth whisper", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.20 }),
            whisperOwner: WhisperOwnerSource(judge: btJudge)
        )
        XCTAssertEqual(btJudge.askCount, 0)
        XCTAssertEqual(btOut.finished.first?.holdReason, .unverifiedWhisper)

        // 3. Revoked owner mid-take: judge answer is ignored, today's way decides.
        let ownerAlive = MeasurementBox<Bool>()
        ownerAlive.set(true)
        let revokedJudge = PretendJudge { _, _ in
            ownerAlive.set(false)
            return WhisperOwnerAnswer(lands: true, score: 0.99, spoken: false, clearest: Self.clearestAudio)
        }
        let revokedOut = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            transcribeSamples: { _ in
                ASRResult(text: "revoked owner whisper", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.30 }, spokenLikeness: { _ in 0.20 }),
            whisperOwner: WhisperOwnerSource(judge: revokedJudge, isOwnerValid: { ownerAlive.get() == true })
        )
        XCTAssertEqual(revokedOut.typed, [])
        XCTAssertEqual(revokedOut.finished.first?.holdReason, .unverifiedWhisper)

        // 4. Voice Lock off: never asks judge and pastes as today.
        let unlockedJudge = PretendJudge { _, _ in
            XCTFail("Voice Lock off must never ask judge")
            return nil
        }
        let unlockedOut = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: Self.raw48(),
            transcribeSamples: { _ in
                ASRResult(text: "unlocked whisper", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: false)
            },
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.10 }, spokenLikeness: { _ in 0.10 }),
            whisperOwner: WhisperOwnerSource(judge: unlockedJudge)
        )
        XCTAssertEqual(unlockedJudge.askCount, 0)
        XCTAssertEqual(unlockedOut.typed, ["Unlocked whisper"])
    }

    private final class NullCamera: LipCameraCapturing, @unchecked Sendable {
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
        func cancelAll() {}
    }

    private final class AcceptedHintsProvider: TakeEncoderHintsProviding, @unchecked Sendable {
        let sessionID: DictationSessionID
        init(sessionID: DictationSessionID) { self.sessionID = sessionID }
        func keyUp(at monotonicSeconds: Double) {}
        func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
            EncoderHints(takeID: sessionID, dimension: 4, values: [Float](repeating: 0.5, count: 16), hasNonZeroValues: true)
        }
        func learningCapture() async -> EyesLearningCapture? { nil }
        func end() {}
    }

    private final class CameraAcceptedCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let isOwnerValid = true
        let text: String
        let samples: [Float]
        init(text: String, samples: [Float]) { (self.text, self.samples) = (text, samples) }
        func hear(_ samples: [Float]) {}
        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            CleanedTakeReading(
                result: ASRResult(text: text, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true),
                cleanedSamples: samples,
                lips: .init(door: 0.5)
            )
        }
        func likeness(of samples: [Float]) async -> Float? { 0.10 }
        func cancel() {}
    }

    func testCameraThatAlreadyAcceptedKeepsTodaysSay() async throws {
        let raw = Self.raw48()
        let judge = PretendJudge { _, _ in
            WhisperOwnerAnswer(lands: false, score: 0.05, spoken: false, clearest: Self.clearestAudio)
        }
        let cleaner = CameraAcceptedCleaner(text: "Camera confirmed whisper.", samples: Self.whisperNoise)
        let out = try await runTake(
            samples: Self.whisperNoise,
            rawAudio: raw,
            transcribeSamples: { _ in
                ASRResult(text: "camera confirmed whisper", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            secondEar: SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true }),
            draftHold: DraftHoldSource(recordedLikeness: { _ in 0.10 }, spokenLikeness: { _ in 0.10 }),
            whisperOwner: WhisperOwnerSource(judge: judge),
            configure: { controller in
                controller.isEnglish = { _ in true }
                controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
                controller.encoderHints = {
                    EyesTakeSource(
                        config: EyesHintsPolicy.Configuration(
                            isSwitchOn: true,
                            isPlatformSupported: true,
                            modelHasEncoderHints: true,
                            modelHintDimension: 4,
                            eyesModelPath: "/tmp/whisper-owner-test.eyes",
                            isEyesModelFilePresent: true,
                            keyUpWaitLimit: .milliseconds(500)
                        ),
                        camera: NullCamera(),
                        makeLiveEngine: { nil },
                        customTake: { AcceptedHintsProvider(sessionID: $0) },
                        isEnglish: { _ in true }
                    )
                }
            }
        )

        XCTAssertEqual(out.typed, ["Camera confirmed whisper."])
        XCTAssertNil(out.finished.first?.holdReason)
        XCTAssertTrue(raw.isEmpty)
    }

    // MARK: - "Delete all" in the middle

    func testDeleteAllInTheMiddleStopsJudgeFreesRawAudioAndBlocksPlaceAndHoldArchive() async throws {
        let raw = Self.raw48(isQuietRoom: true)
        let started = ReadyLatch<Bool>()
        let gate = Gate()
        let judge = PretendJudge { _, shouldStop in
            started.resolve(true)
            await gate.pass()
            _ = shouldStop()
            return WhisperOwnerAnswer(lands: false, score: 0.05, spoken: false, clearest: Self.clearestAudio)
        }
        let capture = RawThreeMicCapture(samples: Self.whisperNoise, rawAudio: raw)
        let inserter = FakeInserter()
        let disposer = RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            transcribeSamples: { _ in
                UsualVoice.Reading.current?.record(Self.voice(likeness: 0.65))
                return ASRResult(text: "deleted mid judge", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            disposer: disposer
        )
        controller.takeMicrophone = { "built-in" }
        controller.voiceSampleDate = { _ in Date(timeIntervalSince1970: 1_000) }
        controller.draftHoldSource = { _, _ in DraftHoldSource(recordedLikeness: { _ in 0.20 }, spokenLikeness: { _ in 0.15 }) }
        controller.whisperOwner = { _ in WhisperOwnerSource(judge: judge, timeout: .seconds(5)) }

        var finished: [FinishedTake] = []
        var learnedPlace = 0
        controller.onFinishedTake = { finished.append($0); return true }
        controller.onQuietBuiltInWhisperOwnerPlace = { if $0.take() != nil { learnedPlace += 1 } }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        controller.stop()

        let entered = await started.wait(upTo: .seconds(2))
        XCTAssertEqual(entered, true)

        // User triggers "Delete all" while the judge is running.
        controller.deleteTakesLeftForRecovery { _ in }
        XCTAssertTrue(raw.isEmpty, "Delete all must free raw 3-mic audio at once")

        await gate.open()
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(judge.sawStop)
        XCTAssertEqual(learnedPlace, 0)
        XCTAssertTrue(finished.isEmpty, "deleted held take must not archive into History")
        let typed = await inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)

        // Also check Delete all while raw 3-mic audio is still held during primary recognition.
        let spokenRaw = Self.raw48(isQuietRoom: true)
        let asrStarted = ReadyLatch<Bool>()
        let asrGate = Gate()
        let spokenController = DictationController(
            capture: RawThreeMicCapture(samples: Self.normalTone, rawAudio: spokenRaw),
            transcribe: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0) },
            transcribeSamples: { _ in
                asrStarted.resolve(true)
                await asrGate.pass()
                UsualVoice.Reading.current?.record(Self.voice(likeness: 0.70))
                return ASRResult(text: "deleted mid recognition", words: [], audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            disposer: disposer
        )
        spokenController.takeMicrophone = { "built-in" }
        spokenController.voiceSampleDate = { _ in Date(timeIntervalSince1970: 1_000) }
        var spokenLearned = 0
        spokenController.onQuietBuiltInWhisperOwnerPlace = { if $0.take() != nil { spokenLearned += 1 } }

        spokenController.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where spokenController.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        spokenController.stop()
        let enteredASR = await asrStarted.wait(upTo: .seconds(2))
        XCTAssertEqual(enteredASR, true)
        XCTAssertFalse(spokenRaw.isEmpty)

        spokenController.deleteTakesLeftForRecovery { _ in }
        XCTAssertTrue(spokenRaw.isEmpty, "Delete all must free retained raw 3-mic audio at once")
        await asrGate.open()
        for _ in 0..<20_000 where spokenController.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(spokenLearned, 0)
    }

    // MARK: - Place learning only from verified takes

    func testPlaceIsLearnedOnlyFromVerifiedQuietBuiltInSpokenTakes() async throws {
        func checkLearns(
            voice: LeadingEarSource.Voice,
            samples: [Float] = Self.normalTone,
            kind: MicrophoneKind = .builtIn,
            isQuietRoom: Bool = true,
            usedConditioning: Bool = true,
            whisperVoice: LeadingEarSource.Listener? = nil
        ) async throws -> Int {
            let raw = Self.raw48(isQuietRoom: isQuietRoom)
            let out = try await runTake(
                samples: samples,
                kind: kind,
                rawAudio: raw,
                transcribeSamples: { _ in
                    UsualVoice.Reading.current?.record(voice)
                    return ASRResult(
                        text: "today is friday",
                        words: [],
                        audioDuration: 2,
                        processingDuration: 0,
                        usedSpeakerConditioning: usedConditioning
                    )
                },
                whisperVoice: whisperVoice
            )
            XCTAssertTrue(raw.isEmpty)
            return out.learnedPlaceCount
        }

        // Verified solo owner, quiet room, built-in mic, spoken -> learns place!
        let verified = try await checkLearns(voice: Self.voice(likeness: 0.65))
        XCTAssertEqual(verified, 1)

        // Mixed speech beside somebody else -> does NOT learn.
        let mixed = try await checkLearns(voice: Self.voice(likeness: 0.65, others: 20))
        XCTAssertEqual(mixed, 0)

        // Unverified / low likeness -> does NOT learn.
        let unlike = try await checkLearns(voice: Self.voice(likeness: 0.20))
        XCTAssertEqual(unlike, 0)

        // Non-built-in microphone -> does NOT learn.
        let otherMicrophone = try await checkLearns(voice: Self.voice(likeness: 0.65), kind: .bluetooth)
        XCTAssertEqual(otherMicrophone, 0)

        // Loud room -> does NOT learn.
        let loud = try await checkLearns(voice: Self.voice(likeness: 0.65), isQuietRoom: false)
        XCTAssertEqual(loud, 0)

        // Acoustic whisper -> does NOT learn.
        let acousticWhisper = try await checkLearns(voice: Self.voice(likeness: 0.65), samples: Self.whisperNoise)
        XCTAssertEqual(acousticWhisper, 0)

        // Whisper Mode take -> does NOT learn.
        let wSteps = Self.whisperSteps(spoken: 0.15, whispered: 0.72)
        let whispered = try await checkLearns(
            voice: Self.voice(likeness: 0.65, steps: wSteps),
            whisperVoice: { _ in Self.voice(likeness: 0.65, steps: wSteps) }
        )
        XCTAssertEqual(whispered, 0)

        // Voice Lock off -> does NOT learn.
        let lockOff = try await checkLearns(voice: Self.voice(likeness: 0.65), usedConditioning: false)
        XCTAssertEqual(lockOff, 0)
    }
}

private extension SecondEarSource {
    func withWhisperVoice(_ listener: @escaping LeadingEarSource.Listener) -> SecondEarSource {
        var copy = self
        copy.whisperVoice = listener
        return copy
    }
}
