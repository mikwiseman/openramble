import Foundation
import XCTest
@testable import DictationCore

/// Pure rule tests for offering the whisper lesson after an empty take with
/// Voice Lock on (`UntaughtWhisperTake`), plus controller integration and
/// once-a-day / two-"Not now" throttling via `VoiceOfferPolicy`.
final class UntaughtWhisperTakeTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_798_272_000)

    /// Builds 16 kHz mono samples where each 80 ms step has exact RMS amplitude
    /// corresponding to `stepDBFS[step]`.
    private func makeAudio(stepDBFS: [Double]) -> [Float] {
        var samples = [Float]()
        samples.reserveCapacity(stepDBFS.count * UntaughtWhisperTake.stepSamples)
        for db in stepDBFS {
            let amp = db <= -120 ? Float(0) : Float(pow(10.0, db / 20.0))
            // Constant alternating polarity has exact RMS == amp and is finite.
            for idx in 0..<UntaughtWhisperTake.stepSamples {
                samples.append(idx.isMultiple(of: 2) ? amp : -amp)
            }
        }
        return samples
    }

    /// Builds an FDDT buffer (`[sim_short, sim_long, rel_energy, voiced]`) from
    /// per-step long-window likenesses. `voiced` is deliberately varied to prove
    /// the rule never depends on the voiced share.
    private func makeFDDT(longLikeness: [Float], voiced: Float = 1.0) -> [Float] {
        longLikeness.flatMap { simLong in
            [simLong, simLong, 0.0, voiced]
        }
    }

    private func makeProfile(
        hasWhisper: Bool = false,
        anchorRMSDBFS: Double? = -24.0,
        deviceUID: String? = "built-in-mic"
    ) -> VoiceLockProfile {
        let unit = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        var protos: [VoiceLockPrototype] = []
        if let rms = anchorRMSDBFS {
            protos.append(VoiceLockPrototype(
                slot: .anchorClean,
                embedding: unit,
                voicedSeconds: 12,
                rmsDBFS: rms,
                immutable: true
            ))
        }
        if hasWhisper {
            protos.append(VoiceLockPrototype(
                slot: .whispered,
                embedding: unit,
                voicedSeconds: 12,
                rmsDBFS: -38.0,
                immutable: false
            ))
        }
        return VoiceLockProfile(
            embedding: unit,
            enrolledSeconds: 12,
            sampleCount: 3,
            enrolledDeviceUID: deviceUID,
            prototypes: protos
        )
    }

    /// What the rule says of 2.4 s, all of it alike.
    private func heard(
        _ likeness: Float, _ decibels: Double, lesson: UntaughtWhisperTake.Lesson = .sameInput(-24),
        isLockOn: Bool = true, knowsWhisper: Bool = false, words: Int = 0, steps: Int = 30, voiced: Float = 1
    ) -> UntaughtWhisperTake.Assessment {
        UntaughtWhisperTake.evaluate(
            isVoiceLockOn: isLockOn, hasWhisperedMark: knowsWhisper, wordCount: words,
            samples: makeAudio(stepDBFS: Array(repeating: decibels, count: steps)),
            fddt: makeFDDT(longLikeness: Array(repeating: likeness, count: steps), voiced: voiced), lesson: lesson
        )
    }

    // MARK: - What a whisper is

    func testNothingElseIsOne() {
        for (what, isOne, why) in [
            (heard(0, -120, voiced: 0), false, UntaughtWhisperTake.Reason.silence),
            (heard(0.35, -85), false, .silence),
            (heard(0.35, -38, steps: 18), false, .tooShort),
            (heard(0.52, -38), false, .likenessOutOfRange),
            (heard(0.35, -35), false, .notSofterThanLesson),
            (heard(0.12, -38), false, .likenessOutOfRange),
            (heard(0.24, -25), false, .notSofterThanLesson),
            (heard(0.35, -38, words: 1), false, .notEmpty),
            (heard(0.35, -38, isLockOn: false), false, .voiceLockOff),
            (heard(0.35, -38, knowsWhisper: true), false, .whisperAlreadyTaught),
        ] {
            XCTAssertEqual(what.mayBeWhisper, isOne)
            XCTAssertEqual(what.reason, why)
            XCTAssertFalse(what.offersLesson(at: baseTime, lastTime: baseTime))
        }
        // "Longer than 1.5 s", and exactly that isn't.
        XCTAssertFalse(UntaughtWhisperTake.hasEnoughDuration(samples: [Float](repeating: 0.01, count: 24_000)))
        XCTAssertTrue(UntaughtWhisperTake.hasEnoughDuration(samples: [Float](repeating: 0.01, count: 24_001)))
    }

    // MARK: - Colleagues alone, and an ordinary voice in a cafe

    /// Of empty takes in which only colleagues talk 3 of 100 are as much like the person
    /// as a clear whisper, and 11 to 13 may be one. Those count when it happens again.
    func testATakeThatOnlyMayBeAWhisperCountsTheSecondTime() {
        for likeness: Float in [0.20, 0.22, 0.24, 0.48] {
            let maybe = heard(likeness, -38)
            XCTAssertEqual(maybe.reason, .possibleWhisper)
            XCTAssertFalse(maybe.offersLesson(at: baseTime, lastTime: nil))
            XCTAssertTrue(maybe.offersLesson(at: baseTime + 60, lastTime: baseTime))
            XCTAssertTrue(maybe.offersLesson(at: baseTime + 3_600, lastTime: baseTime))
            XCTAssertFalse(maybe.offersLesson(at: baseTime + 3_601, lastTime: baseTime))
            XCTAssertFalse(maybe.offersLesson(at: baseTime - 60, lastTime: baseTime), "a clock that was set back")
        }
        XCTAssertTrue(heard(0.25, -38).offersLesson(at: baseTime, lastTime: nil))
    }

    /// Nobody knows how far the input is turned up, as for every voice taught before that
    /// was kept: an ordinary voice in a cafe is a little unlike the person, too, but loud.
    func testAnOrdinaryVoiceInACafeIsToldByItsLoudness() {
        XCTAssertEqual(heard(0.35, -28, lesson: .sameMicrophone(-24)).reason, .notSofterThanLesson)
        XCTAssertEqual(heard(0.35, -38, lesson: .sameMicrophone(-24)).reason, .clearWhisper)
        XCTAssertFalse(heard(0.24, -38, lesson: .sameMicrophone(-24)).mayBeWhisper)
        XCTAssertFalse(heard(0.48, -38, lesson: .sameMicrophone(-24)).mayBeWhisper)
        // On another microphone nothing can be compared, so once is not enough.
        XCTAssertEqual(heard(0.35, -28, lesson: .unknown).reason, .possibleWhisper)
        XCTAssertFalse(heard(0.24, -38, lesson: .unknown).mayBeWhisper)
    }

    func testWhatIsKnownOfTheLesson() {
        let known = makeProfile()
        XCTAssertEqual(UntaughtWhisperTake.lesson(of: known, on: "built-in-mic", sameInput: -22), .sameInput(-22))
        XCTAssertEqual(UntaughtWhisperTake.lesson(of: known, on: "built-in-mic", sameInput: nil), .sameMicrophone(-24))
        XCTAssertEqual(UntaughtWhisperTake.lesson(of: known, on: "airpods-mic", sameInput: nil), .unknown)
        XCTAssertEqual(UntaughtWhisperTake.lesson(of: known, on: nil, sameInput: nil), .unknown)
        // Earlier versions kept no loudness; the stand-in that fills the gap is not one.
        let older = makeProfile(anchorRMSDBFS: nil)
        XCTAssertEqual(UntaughtWhisperTake.lesson(of: older, on: "built-in-mic", sameInput: nil), .unknown)
        XCTAssertEqual(
            UntaughtWhisperTake.lesson(of: makeProfile(deviceUID: nil), on: "built-in-mic", sameInput: nil), .unknown
        )
    }

    /// The input turned down by 20 dB makes an ordinary voice as soft as a whisper, and turned
    /// up it hides one.
    func testTheLessonIsHeardAsTheInputIsNow() {
        var known = makeProfile()
        XCTAssertEqual(lesson(of: known, at: -20), .sameMicrophone(-24), "taught before the level was kept")
        known.keepInputLevel(0)
        XCTAssertEqual(lesson(of: known, at: -20), .sameMicrophone(-44))
        XCTAssertEqual(lesson(of: known, at: 9), .sameMicrophone(-15))
        XCTAssertEqual(lesson(of: known, at: nil), .sameMicrophone(-24))
        XCTAssertEqual(lesson(of: known, at: .nan), .sameMicrophone(-24))
        XCTAssertEqual(UntaughtWhisperTake.lesson(of: known, on: "airpods-mic", sameInput: nil, level: -20), .unknown)
        XCTAssertEqual(
            UntaughtWhisperTake.lesson(of: known, on: "built-in-mic", sameInput: -22, level: -20), .sameInput(-22)
        )
    }

    private func lesson(of profile: VoiceLockProfile, at level: Double?) -> UntaughtWhisperTake.Lesson {
        UntaughtWhisperTake.lesson(of: profile, on: "built-in-mic", sameInput: nil, level: level)
    }

    // MARK: - Once a day & never again after "Not now" twice

    func testOnceADayAndNeverAgainAfterNotNowTwice() {
        var state = VoiceOfferState()
        let context = VoiceOfferPolicy.Context(
            canTellVoices: true,
            hasTaughtVoice: true,
            hasWhisperedSample: false,
            anotherVoiceHeard: false,
            soundsWhispered: true,
            isRecording: false
        )

        // Day 1: offers once, suppresses rest of day.
        XCTAssertEqual(VoiceOfferPolicy.evaluateAndRecord(context: context, state: &state, now: baseTime), .offer(.whisper))
        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: state, now: baseTime + 60), .suppress(.rateLimitedToday))
        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: state, now: baseTime + 86_399), .suppress(.rateLimitedToday))
        state.whisper.notNowCount += 1

        // Day 2: offers once more; second "Not now" silences forever.
        let day2 = baseTime + 86_400
        XCTAssertEqual(VoiceOfferPolicy.evaluateAndRecord(context: context, state: &state, now: day2), .offer(.whisper))
        state.whisper.notNowCount += 1

        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: state, now: day2 + 86_400), .suppress(.dismissedTwice))
        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: state, now: day2 + 30 * 86_400), .suppress(.dismissedTwice))
    }

    // MARK: - DictationController replaces empty-take notice and keeps History

    @MainActor
    func testAnEmptyTakeThatWasNoWhisperGetsTheUsualNotice() async throws {
        let capture = FakeCapture()
        let samples = makeAudio(stepDBFS: Array(repeating: -25.0, count: 30))
        await capture.setBufferedSamples(samples)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2.4, processingDuration: 0.01) },
            transcribeSamples: { _ in ASRResult(text: "", audioDuration: 2.4, processingDuration: 0.01) },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
        )
        var reportedNotices: [DictationNotice] = []
        controller.onNotice = { reportedNotices.append($0) }
        controller.onTakeFinished = { _, _, _, _, _ in true }
        var offeredCount = 0
        controller.isUntaughtWhisper = { _, _, _ in false }
        controller.offerWhisperLesson = { _ in offeredCount += 1 }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<1000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<1000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<200 {
            if await !overlay.notices.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(offeredCount, 0)
        XCTAssertEqual(reportedNotices.map(\.topic), [.nothingRecognized])
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.topic), [.nothingRecognized])
    }

    /// The question took too long, or recordings aren't kept.
    @MainActor
    func testTheUsualNoticeStandsWhereNobodyKnowsThatItWasAWhisper() async throws {
        for way in ["slow", "not kept"] {
            let (controller, overlay, _) = try await emptyTake { controller in
                controller.isUntaughtWhisper = { _, _, _ in
                    if way == "slow" { try? await Task.sleep(for: .seconds(30)) }
                    return true
                }
                controller.offerWhisperLesson = { _ in XCTFail("offered: \(way)") }
                controller.historyEndsWithApp = { way == "not kept" }
            }
            try await until { controller.state == .idle }
            for _ in 0..<12_000 {
                if await !overlay.notices.isEmpty { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let said = await overlay.notices
            XCTAssertEqual(said.map(\.topic), [.nothingRecognized], way)
        }
    }

    /// Two and a half seconds in which nothing is recognized, up to the released key.
    @MainActor
    private func emptyTake(
        _ prepare: (DictationController) -> Void
    ) async throws -> (DictationController, FakeOverlay, FakeCapture) {
        let capture = FakeCapture(), overlay = FakeOverlay()
        await capture.setBufferedSamples(makeAudio(stepDBFS: Array(repeating: -38, count: 30)))
        let nothing = ASRResult(text: "", audioDuration: 2.4, processingDuration: 0.01)
        let controller = DictationController(
            capture: capture, transcribe: { _ in nothing }, transcribeSamples: { _ in nothing },
            inserter: FakeInserter(), overlay: overlay, sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.onTakeFinished = { _, _, _, _, _ in true }
        prepare(controller)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        return (controller, overlay, capture)
    }

    @MainActor
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<12_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }

    // MARK: - 26-language copy for all new whisper texts
}
