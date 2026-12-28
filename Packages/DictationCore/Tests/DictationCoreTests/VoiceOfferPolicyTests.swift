import Foundation
import XCTest
@testable import DictationCore

final class VoiceOfferPolicyTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_798_272_000) // 2026-12-26 08:00:00 UTC

    private func voiceContext(
        canTellVoices: Bool = true,
        hasTaughtVoice: Bool = false,
        hasWhisperedSample: Bool = false,
        anotherVoiceHeard: Bool = true,
        soundsWhispered: Bool = false,
        isOverFullScreenTalk: Bool = false,
        isRecording: Bool = false,
        isOverlayBusy: Bool = false
    ) -> VoiceOfferPolicy.Context {
        VoiceOfferPolicy.Context(
            canTellVoices: canTellVoices,
            hasTaughtVoice: hasTaughtVoice,
            hasWhisperedSample: hasWhisperedSample,
            anotherVoiceHeard: anotherVoiceHeard,
            soundsWhispered: soundsWhispered,
            isOverFullScreenTalk: isOverFullScreenTalk,
            isRecording: isRecording,
            isOverlayBusy: isOverlayBusy
        )
    }

    private func whisperContext(
        canTellVoices: Bool = true,
        hasTaughtVoice: Bool = true,
        hasWhisperedSample: Bool = false,
        anotherVoiceHeard: Bool = false,
        soundsWhispered: Bool = true,
        isOverFullScreenTalk: Bool = false,
        isRecording: Bool = false,
        isOverlayBusy: Bool = false
    ) -> VoiceOfferPolicy.Context {
        VoiceOfferPolicy.Context(
            canTellVoices: canTellVoices,
            hasTaughtVoice: hasTaughtVoice,
            hasWhisperedSample: hasWhisperedSample,
            anotherVoiceHeard: anotherVoiceHeard,
            soundsWhispered: soundsWhispered,
            isOverFullScreenTalk: isOverFullScreenTalk,
            isRecording: isRecording,
            isOverlayBusy: isOverlayBusy
        )
    }

    // MARK: - Eligibility and triggers

    func testOffersVoiceWhenAnotherVoiceHeardAndNoVoiceTaughtYet() {
        let state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: voiceContext(), state: state, now: baseTime),
            .offer(.voice)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(anotherVoiceHeard: false),
                state: state,
                now: baseTime
            ),
            .suppress(.noSignal)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(canTellVoices: false),
                state: state,
                now: baseTime
            ),
            .suppress(.cannotTellVoices)
        )
    }

    func testDoesNotOfferVoiceWhenVoiceIsAlreadyTaught() {
        let state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(hasTaughtVoice: true, hasWhisperedSample: false, anotherVoiceHeard: true),
                state: state,
                now: baseTime
            ),
            .suppress(.noSignal)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(hasTaughtVoice: true, hasWhisperedSample: true, anotherVoiceHeard: true),
                state: state,
                now: baseTime
            ),
            .suppress(.alreadyTaught)
        )
    }

    func testOffersWhisperWhenVoiceTaughtWithoutWhisperSampleAndTakeSoundsWhispered() {
        let state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: whisperContext(), state: state, now: baseTime),
            .offer(.whisper)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(soundsWhispered: false),
                state: state,
                now: baseTime
            ),
            .suppress(.noSignal)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(hasWhisperedSample: true),
                state: state,
                now: baseTime
            ),
            .suppress(.alreadyTaught)
        )
        // Without a taught spoken voice, the whisper lesson cannot start yet.
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(hasTaughtVoice: false, anotherVoiceHeard: false, soundsWhispered: true),
                state: state,
                now: baseTime
            ),
            .suppress(.noSignal)
        )
    }

    // MARK: - Somebody's first whisper

    func testTheFirstWhisperIsSpokenOfOnceWithAndWithoutATaughtVoice() {
        for hasTaughtVoice in [false, true] {
            var context = whisperContext(hasTaughtVoice: hasTaughtVoice)
            context.isFirstWhisper = true
            var state = VoiceOfferState()
            XCTAssertEqual(
                VoiceOfferPolicy.evaluateAndRecord(context: context, state: &state, now: baseTime), .offer(.firstWhisper)
            )
            let muchLater = baseTime.addingTimeInterval(90 * 86_400)
            XCTAssertEqual(
                VoiceOfferPolicy.decide(context: context, state: state, now: muchLater), .suppress(.maxOffersReached)
            )
            // An empty take can still ask for the lesson, and the voice offer keeps its three.
            XCTAssertNil(VoiceOfferPolicy.canOffer(.whisper, state: state, now: muchLater))
            XCTAssertNil(VoiceOfferPolicy.canOffer(.voice, state: state, now: muchLater))
            XCTAssertEqual(VoiceOfferPolicy.canOffer(.voice, state: state, now: baseTime + 60), .rateLimitedToday)
        }
    }

    func testTheFirstWhisperWaitsForAFreeMoment() {
        var context = whisperContext(hasTaughtVoice: false, isOverFullScreenTalk: true)
        context.isFirstWhisper = true
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: context, state: .init(), now: baseTime), .suppress(.fullScreenTalk)
        )
        (context.isOverFullScreenTalk, context.isOverlayBusy) = (false, true)
        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: .init(), now: baseTime), .suppress(.overlayBusy))
    }

    func testOnlyWhereTheLessonWouldHelpIsAWhisperLookedAt() {
        func may(
            tells: Bool = true, voice: Bool = false, whisper: Bool = false, onlyMe: Bool = false, english: Bool = true
        ) -> Bool {
            VoiceOfferPolicy.mayOfferFirstWhisper(
                canTellVoices: tells, hasTaughtVoice: voice, hasWhisperedSample: whisper, isOnlyMe: onlyMe,
                writesEnglish: english
            )
        }
        XCTAssertTrue(may())
        XCTAssertTrue(may(voice: true, onlyMe: true))
        XCTAssertFalse(may(voice: true), "with Everyone here a known whisper changes nothing")
        XCTAssertFalse(may(voice: true, whisper: true, onlyMe: true))
        XCTAssertFalse(may(english: false))
        XCTAssertFalse(may(tells: false))
    }

    func testOffersFromBeforeTheFirstWhisperAreRead() throws {
        let old = Data(#"{"voice":{"shownCount":2,"notNowCount":1},"whisper":{"shownCount":1,"notNowCount":0}}"#.utf8)
        let state = try JSONDecoder().decode(VoiceOfferState.self, from: old)
        XCTAssertEqual(state.voice.shownCount, 2)
        XCTAssertEqual(state.firstWhisper, .init())
    }

    // MARK: - At most once a day

    func testOffersAtMostOnceADayWithClockParameter() {
        var state = VoiceOfferState()
        let first = VoiceOfferPolicy.evaluateAndRecord(
            context: voiceContext(),
            state: &state,
            now: baseTime
        )
        XCTAssertEqual(first, .offer(.voice))
        XCTAssertEqual(state.voice.shownCount, 1)
        XCTAssertEqual(state.voice.lastShownAt, baseTime)

        // Same moment, 1 hour later, and 1 second before 24 hours are all suppressed.
        for offset: TimeInterval in [0, 3_600, 86_399] {
            XCTAssertEqual(
                VoiceOfferPolicy.decide(
                    context: voiceContext(),
                    state: state,
                    now: baseTime.addingTimeInterval(offset)
                ),
                .suppress(.rateLimitedToday),
                "expected suppression at +\(offset)s"
            )
        }

        // Clock jump backwards never causes a burst.
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(),
                state: state,
                now: baseTime.addingTimeInterval(-600)
            ),
            .suppress(.rateLimitedToday)
        )

        // Exactly 24 hours later is allowed again.
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(),
                state: state,
                now: baseTime.addingTimeInterval(86_400)
            ),
            .offer(.voice)
        )
    }

    func testDailyLimitAppliesAcrossVoiceAndWhisperOffers() {
        var state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(context: voiceContext(), state: &state, now: baseTime),
            .offer(.voice)
        )
        // User immediately teaches spoken voice and whispers an hour later: wait until next day.
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(),
                state: state,
                now: baseTime.addingTimeInterval(3_600)
            ),
            .suppress(.rateLimitedToday)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(),
                state: state,
                now: baseTime.addingTimeInterval(86_400)
            ),
            .offer(.whisper)
        )
    }

    // MARK: - At most three times in all

    func testOffersAtMostThreeTimesInAll() {
        var state = VoiceOfferState()
        for day in 0..<3 {
            let now = baseTime.addingTimeInterval(Double(day) * 86_400)
            XCTAssertEqual(
                VoiceOfferPolicy.evaluateAndRecord(context: voiceContext(), state: &state, now: now),
                .offer(.voice),
                "day \(day) should offer"
            )
        }
        XCTAssertEqual(state.voice.shownCount, 3)

        // Day 4 and far future stay suppressed forever.
        for day in [3, 10, 365] {
            let now = baseTime.addingTimeInterval(Double(day) * 86_400)
            XCTAssertEqual(
                VoiceOfferPolicy.evaluateAndRecord(context: voiceContext(), state: &state, now: now),
                .suppress(.maxOffersReached)
            )
        }
        XCTAssertEqual(state.voice.shownCount, 3)

        // Exhausting voice offers does not consume the whisper offer budget once voice is taught.
        let later = baseTime.addingTimeInterval(4 * 86_400)
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: whisperContext(), state: state, now: later),
            .offer(.whisper)
        )
    }

    func testWhisperOffersAtMostThreeTimesInAll() {
        var state = VoiceOfferState()
        for day in 0..<3 {
            let now = baseTime.addingTimeInterval(Double(day) * 86_400)
            XCTAssertEqual(
                VoiceOfferPolicy.evaluateAndRecord(context: whisperContext(), state: &state, now: now),
                .offer(.whisper)
            )
        }
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(),
                state: state,
                now: baseTime.addingTimeInterval(5 * 86_400)
            ),
            .suppress(.maxOffersReached)
        )
    }

    // MARK: - Never again after "Not now" twice

    func testNeverAgainAfterNotNowTwice() {
        var state = VoiceOfferState()
        let day1 = baseTime
        let day2 = baseTime.addingTimeInterval(86_400)
        let day3 = baseTime.addingTimeInterval(2 * 86_400)

        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(context: voiceContext(), state: &state, now: day1),
            .offer(.voice)
        )
        state.recordNotNow(.voice)
        XCTAssertEqual(state.voice.notNowCount, 1)

        // After one "Not now", still allowed once on the next day.
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(context: voiceContext(), state: &state, now: day2),
            .offer(.voice)
        )
        state.recordNotNow(.voice)
        XCTAssertEqual(state.voice.notNowCount, 2)
        XCTAssertEqual(state.voice.shownCount, 2)

        // After the second "Not now", never again (even though shownCount is only 2 < 3).
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: voiceContext(), state: state, now: day3),
            .suppress(.dismissedTwice)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: voiceContext(),
                state: state,
                now: baseTime.addingTimeInterval(100 * 86_400)
            ),
            .suppress(.dismissedTwice)
        )

        // Dismissing voice twice does not silence whisper offers after user teaches voice manually.
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: whisperContext(), state: state, now: day3),
            .offer(.whisper)
        )
    }

    func testWhisperNeverAgainAfterNotNowTwice() {
        var state = VoiceOfferState()
        for day in 0..<2 {
            let now = baseTime.addingTimeInterval(Double(day) * 86_400)
            XCTAssertEqual(
                VoiceOfferPolicy.evaluateAndRecord(context: whisperContext(), state: &state, now: now),
                .offer(.whisper)
            )
            state.recordNotNow(.whisper)
        }
        XCTAssertEqual(
            VoiceOfferPolicy.decide(
                context: whisperContext(),
                state: state,
                now: baseTime.addingTimeInterval(10 * 86_400)
            ),
            .suppress(.dismissedTwice)
        )
    }

    // MARK: - Never over a full-screen talk or while something records

    func testNeverOverFullScreenTalkAndDoesNotSpendOfferSlot() {
        var state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(
                context: voiceContext(isOverFullScreenTalk: true),
                state: &state,
                now: baseTime
            ),
            .suppress(.fullScreenTalk)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(
                context: whisperContext(isOverFullScreenTalk: true),
                state: &state,
                now: baseTime
            ),
            .suppress(.fullScreenTalk)
        )
        XCTAssertEqual(state, VoiceOfferState(), "suppressed checks must not burn a slot or day")

        // Immediately eligible once the full-screen talk ends.
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: voiceContext(), state: state, now: baseTime),
            .offer(.voice)
        )
    }

    func testNeverWhileRecordingAndDoesNotSpendOfferSlot() {
        var state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(
                context: voiceContext(isRecording: true),
                state: &state,
                now: baseTime
            ),
            .suppress(.recording)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(
                context: whisperContext(isRecording: true),
                state: &state,
                now: baseTime
            ),
            .suppress(.recording)
        )
        XCTAssertEqual(state, VoiceOfferState())
    }

    func testNeverWhenOverlayIsBusyAndDoesNotSpendOfferSlot() {
        var state = VoiceOfferState()
        XCTAssertEqual(
            VoiceOfferPolicy.evaluateAndRecord(
                context: voiceContext(isOverlayBusy: true),
                state: &state,
                now: baseTime
            ),
            .suppress(.overlayBusy)
        )
        XCTAssertEqual(state, VoiceOfferState())
    }

    // MARK: - SpeakerVoiceCounts signal (without a taught voice)

    func testAnotherVoiceClearlyHeardFromVoiceCounts() {
        // Solo voice -> false.
        XCTAssertFalse(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 50, one: 50, mixed: 0)
        ))
        // Too short (< 19 voiced steps, ~1.5 s) -> false.
        XCTAssertFalse(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 18, one: 0, mixed: 0)
        ))
        // Empty -> false.
        XCTAssertFalse(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 0, one: 0, mixed: 0)
        ))
        // Another voice beside the person (20 of 50 steps = 40%) -> true.
        XCTAssertTrue(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 50, one: 30, mixed: 0)
        ))
        // Another voice talking over the person (mixed = 24 of 50 steps = 48%) -> true.
        XCTAssertTrue(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 50, one: 50, mixed: 24)
        ))
        // Combined beside + over (10 beside + 10 mixed = 20 of 80 = 25%) -> true.
        XCTAssertTrue(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 80, one: 70, mixed: 10)
        ))
        // Tiny other share below 20% in a long take (19 of 200 = 9.5%) -> false.
        XCTAssertFalse(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 200, one: 181, mixed: 0)
        ))
        // Boundary: exact 12 steps out of 60 (20.0%) -> true; 11 out of 55 (20.0% but < 12 steps) -> false.
        XCTAssertTrue(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 60, one: 48, mixed: 0)
        ))
        XCTAssertFalse(VoiceOfferSignal.anotherVoiceClearlyHeard(
            SpeakerVoiceCounts(voiced: 55, one: 44, mixed: 0)
        ))
    }

    func testSpeakerVoiceCountsClampsMalformedInputs() {
        let clamped = SpeakerVoiceCounts(voiced: -5, one: 10, mixed: 4)
        XCTAssertEqual(clamped.voiced, 0)
        XCTAssertEqual(clamped.one, 0)
        XCTAssertEqual(clamped.mixed, 0)
        XCTAssertNil(clamped.otherVoiceShare)

        let over = SpeakerVoiceCounts(voiced: 40, one: 60, mixed: 80)
        XCTAssertEqual(over.voiced, 40)
        XCTAssertEqual(over.one, 40)
        XCTAssertEqual(over.mixed, 40)
    }

    // MARK: - Whisper signal

    func testWhisperSignalRejectsOrdinaryVoiceAndSilenceAndAcceptsWhisper() {
        let sampleRate = 16_000
        let voiced = makeVoicedSpeech(seconds: 2.4, amplitude: 0.25, f0Hz: 150.0, sampleRate: sampleRate)
        let whisper = makeWhisperSpeech(seconds: 2.4, amplitude: 0.08, sampleRate: sampleRate)
        let silence = [Float](repeating: 0, count: 2 * sampleRate)
        let shortBurst = makeWhisperSpeech(seconds: 0.4, amplitude: 0.08, sampleRate: sampleRate)

        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(samples: voiced, sampleRate: sampleRate))
        XCTAssertTrue(VoiceOfferSignal.soundsWhispered(samples: whisper, sampleRate: sampleRate))
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(samples: silence, sampleRate: sampleRate))
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(samples: shortBurst, sampleRate: sampleRate))
    }

    func testWhisperSignalPureThresholdsAndSameMicHumFallback() {
        let goodStats = VoiceLockAudioStats(
            rmsDBFS: -48, voicingRatio: 0.4, spectralFlatness: 0.35, voicedSeconds: 1.8
        )
        let quietWhisper = WhenToLook.decide(voiceOverRoomDB: 18.0, voicing: 0.28, hasSignal: true)
        XCTAssertTrue(VoiceOfferSignal.soundsWhispered(stats: goodStats, whenToLook: quietWhisper))

        // Ordinary quiet voice (voicing 0.47 >= 0.45) is never treated as a whisper.
        let quietVoice = WhenToLook.decide(voiceOverRoomDB: 20.0, voicing: 0.47, hasSignal: true)
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(stats: goodStats, whenToLook: quietVoice))

        // Too short (< 1.0 s voiced) is ignored.
        let shortStats = VoiceLockAudioStats(
            rmsDBFS: -48, voicingRatio: 0.4, spectralFlatness: 0.35, voicedSeconds: 0.7
        )
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(stats: shortStats, whenToLook: quietWhisper))

        // Too quiet (< -62 dBFS) is ignored.
        let tooQuiet = VoiceLockAudioStats(
            rmsDBFS: -68, voicingRatio: 0.4, spectralFlatness: 0.35, voicedSeconds: 1.8
        )
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(stats: tooQuiet, whenToLook: quietWhisper))

        // Noisy unvoiced room without a matching same-mic spoken profile stays off.
        let noisyUnvoiced = WhenToLook.decide(voiceOverRoomDB: 6.0, voicing: 0.28, hasSignal: true)
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(stats: goodStats, whenToLook: noisyUnvoiced))

        // Same-mic spoken profile confirms a whisper even when MacBook hum lowers SNR below 11 dB.
        let anchor = VoiceLockPrototype(
            slot: .anchorClean,
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            voicedSeconds: 12,
            rmsDBFS: -22.0,
            snrDB: nil,
            immutable: true,
            updatedAt: baseTime
        )
        let profile = VoiceLockProfile(
            embedding: anchor.embedding,
            enrolledSeconds: 12,
            sampleCount: 3,
            enrolledDeviceUID: "built-in-mic",
            updatedAt: baseTime,
            prototypes: [anchor],
            spokenVoicingRatio: 200.0
        )
        let whisperSigns = VoiceLockWhisperSigns(
            voiceBandDBFS: -48.0,
            voicingRatio: 12.0,
            breathRiseDB: 8.0
        )
        XCTAssertTrue(VoiceOfferSignal.soundsWhispered(
            stats: goodStats,
            whenToLook: noisyUnvoiced,
            signs: whisperSigns,
            profile: profile,
            sameMicrophone: true
        ))
        // Different microphone does not compare RMS against another mic's anchor.
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(
            stats: goodStats,
            whenToLook: noisyUnvoiced,
            signs: whisperSigns,
            profile: profile,
            sameMicrophone: false
        ))
    }

    // MARK: - Persistence & privacy

    func testStateRoundTripsJSONAndStoresNothingAboutSpeechOrSpeaker() throws {
        var state = VoiceOfferState()
        state.recordShown(.voice, at: baseTime)
        state.recordNotNow(.voice)
        state.recordShown(.whisper, at: baseTime.addingTimeInterval(86_400))
        state.recordShown(.firstWhisper, at: baseTime.addingTimeInterval(2 * 86_400))

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(VoiceOfferState.self, from: data)
        XCTAssertEqual(decoded, state)

        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // For each offer: how often it was shown, how often it was turned down,
        // and when it was shown last. README's privacy part says the same.
        XCTAssertEqual(Set(raw.keys), ["voice", "whisper", "firstWhisper"])
        for (offer, said) in raw {
            let counted = try XCTUnwrap(said as? [String: Any], offer)
            XCTAssertEqual(Set(counted.keys), ["shownCount", "notNowCount", "lastShownAt"], offer)
        }
    }

    // MARK: - Copy

    func testCopyMatchesJobSpecificationInEnglishAndRussian() {
        XCTAssertEqual(
            VoiceOfferCopy.message(for: .voice, language: .english),
            "Someone else was talking. Teach Ramble your voice, and it writes only you."
        )
        XCTAssertEqual(
            VoiceOfferCopy.message(for: .voice, language: .russian),
            "Рядом говорил кто-то ещё. Научите Ramble своему голосу, и он запишет только вас."
        )
        XCTAssertFalse(VoiceOfferCopy.message(for: .whisper, language: .english).isEmpty)
        XCTAssertFalse(VoiceOfferCopy.message(for: .whisper, language: .russian).isEmpty)
        let english = VoiceOfferCopy.message(for: .firstWhisper, language: .english)
        XCTAssertEqual(english, "Whispering? Ramble makes fewer mistakes once it knows your whisper.")
        for language in AppLanguage.allCases where language != .english {
            XCTAssertNotEqual(VoiceOfferCopy.message(for: .firstWhisper, language: language), english, "\(language)")
        }
    }

    // MARK: - DictationController post-take audio hook

    @MainActor
    func testControllerDeliversFinishedTakeAudioOnlyAfterReturningToIdle() async throws {
        let capture = FakeCapture()
        let samples = makeVoicedSpeech(seconds: 2.0, amplitude: 0.2, f0Hz: 145.0, sampleRate: 16_000)
        await capture.setBufferedSamples(samples)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "Please check the draft.", audioDuration: 2.0, processingDuration: 0.01) },
            transcribeSamples: { _ in ASRResult(text: "Please check the draft.", audioDuration: 2.0, processingDuration: 0.01) },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds
        )

        var delivered: [(stateAtCallback: DictationState, count: Int, notice: DictationNotice?)] = []
        controller.onTakeFinishedAudio = { _, audio, notice in
            delivered.append((controller.state, audio.count, notice))
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<1000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<1000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }

        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.stateAtCallback, .idle)
        XCTAssertEqual(delivered.first?.count, samples.count)
        XCTAssertNil(delivered.first?.notice)
    }

    @MainActor
    func testControllerDeliversFinishedTakeAudioWhenVoiceLockSilentlyDropsWhisper() async throws {
        let capture = FakeCapture()
        let samples = makeWhisperSpeech(seconds: 2.4, amplitude: 0.08, sampleRate: 16_000)
        await capture.setBufferedSamples(samples)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2.4, processingDuration: 0.01) },
            transcribeSamples: { _ in
                ASRResult(text: "Please check the draft.", audioDuration: 2.4, processingDuration: 0.01)
            },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds
        )
        controller.onTakeFinished = { _, _, _, _, _ in true }
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0.08) }

        var delivered: [(stateAtCallback: DictationState, count: Int, notice: DictationNotice?)] = []
        controller.onTakeFinishedAudio = { _, audio, notice in
            delivered.append((controller.state, audio.count, notice))
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<1000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<1000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }

        let notices = await overlay.notices
        XCTAssertTrue(notices.isEmpty)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.stateAtCallback, .idle)
        XCTAssertEqual(delivered.first?.count, samples.count)
        XCTAssertNil(delivered.first?.notice)
        XCTAssertTrue(VoiceOfferSignal.soundsWhispered(samples: samples))
    }

    // MARK: - Synthetic audio fixtures (no real recordings)

    private struct LCG {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let bits = Double(state >> 11) / Double(1 << 53)
            return Float(bits * 2.0 - 1.0)
        }
    }

    private func makeVoicedSpeech(seconds: Double, amplitude: Float, f0Hz: Double, sampleRate: Int) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let cycle = t.truncatingRemainder(dividingBy: 0.40)
            if cycle < 0.25 {
                let env = Float(sin(Double.pi * cycle / 0.25))
                let harm = 0.50 * sin(2 * .pi * f0Hz * t)
                    + 0.30 * sin(2 * .pi * 2 * f0Hz * t)
                    + 0.20 * sin(2 * .pi * 3 * f0Hz * t)
                out[i] = amplitude * env * Float(harm)
            }
        }
        return out
    }

    private func makeWhisperSpeech(seconds: Double, amplitude: Float, sampleRate: Int) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var out = [Float](repeating: 0, count: count)
        var rng = LCG()
        var prev: Float = 0
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let cycle = t.truncatingRemainder(dividingBy: 0.40)
            let white = rng.next()
            let highPassed = white - 0.65 * prev
            prev = white
            if cycle < 0.25 {
                let env = Float(sin(Double.pi * cycle / 0.25))
                out[i] = amplitude * env * highPassed
            } else {
                out[i] = 0.0005 * white
            }
        }
        return out
    }

    /// The lesson's own page has just asked for the whisper.
    func testNoWhisperOfferOnTheDayOfALesson() {
        var state = VoiceOfferState()
        let lesson = Date(timeIntervalSince1970: 1_000_000)
        state.recordLesson(at: lesson)
        XCTAssertEqual(VoiceOfferPolicy.canOffer(.whisper, state: state, now: lesson + 60), .rateLimitedToday)
        XCTAssertEqual(VoiceOfferPolicy.canOffer(.whisper, state: state, now: lesson + 86_399), .rateLimitedToday)
        XCTAssertNil(VoiceOfferPolicy.canOffer(.whisper, state: state, now: lesson + 86_401))
        XCTAssertEqual(state.whisper.shownCount, 0, "a lesson is no offer")
        XCTAssertEqual(state.voice.shownCount, 0)
    }
}
