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
        XCTAssertFalse(may(voice: true), "with Everyone a known whisper changes nothing")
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

    // MARK: - A whisper at a desk

    private typealias Sign = VoiceOfferSignal.WhisperSign

    /// Over a MacBook on a desk a whisper stands only a little over the hiss: too little
    /// for a whisper at once, and enough to wait for the next one.
    func testAWhisperAtADeskMayBeOne() {
        func sign(over room: Double, voicing: Double, seconds: Double = 1.8, loudness: Double = -48) -> Sign {
            VoiceOfferSignal.whisperSign(
                stats: VoiceLockAudioStats(
                    rmsDBFS: loudness, voicingRatio: 0.4, spectralFlatness: 0.35, voicedSeconds: seconds
                ),
                whenToLook: WhenToLook.decide(voiceOverRoomDB: room, voicing: voicing, hasSignal: true)
            )
        }
        // As ever, and at once.
        XCTAssertEqual(sign(over: 18, voicing: 0.28), .clear)
        XCTAssertEqual(sign(over: 12, voicing: 0.40), .clear)
        // At the desk.
        XCTAssertEqual(sign(over: 7, voicing: 0.30), .possible)
        XCTAssertEqual(sign(over: 5, voicing: 0.34), .possible)
        // The room is as loud as the whisper, or there is half a voice in it.
        XCTAssertEqual(sign(over: 4.9, voicing: 0.30), .unclear)
        XCTAssertEqual(sign(over: 7, voicing: 0.35), .unclear)
        XCTAssertEqual(sign(over: 7, voicing: 0.40), .unclear)
        // Somebody speaks aloud, in a quiet room and in a loud one.
        XCTAssertEqual(sign(over: 20, voicing: 0.47), .spoken)
        XCTAssertEqual(sign(over: 6, voicing: 0.45), .spoken)
        // Too short or too soft to say anything.
        XCTAssertEqual(sign(over: 7, voicing: 0.30, seconds: 0.7), .unclear)
        XCTAssertEqual(sign(over: 7, voicing: 0.30, loudness: -68), .unclear)
        XCTAssertEqual(sign(over: 20, voicing: 0.80, seconds: 0.7), .unclear)
    }

    /// The same as sound: a whisper and an ordinary voice, both in the hiss of a desk.
    func testTheHissOfADeskDoesNotHideAWhisperAndDoesNotMakeOne() {
        let whisper = inHiss(makeWhisperSpeech(seconds: 3, amplitude: 0.08, sampleRate: 16_000))
        XCTAssertFalse(VoiceOfferSignal.soundsWhispered(samples: whisper), "what 0.72 says")
        XCTAssertEqual(VoiceOfferSignal.whisperSign(samples: whisper), .possible)
        let voice = inHiss(makeVoicedSpeech(seconds: 3, amplitude: 0.25, f0Hz: 110, sampleRate: 16_000))
        XCTAssertEqual(VoiceOfferSignal.whisperSign(samples: voice), .spoken)

        XCTAssertEqual(
            VoiceOfferSignal.whisperSign(samples: makeWhisperSpeech(seconds: 3, amplitude: 0.08, sampleRate: 16_000)),
            .clear
        )
        XCTAssertEqual(VoiceOfferSignal.whisperSign(samples: []), .unclear)
        XCTAssertEqual(VoiceOfferSignal.whisperSign(samples: [Float](repeating: 0, count: 48_000)), .unclear)
    }

    func testAPossibleWhisperCountsTheSecondTimeWithinAnHour() {
        var heard = WhispersHeard()
        XCTAssertFalse(heard.isWhisper(.possible, at: baseTime), "once can be a fan")
        XCTAssertTrue(heard.isWhisper(.possible, at: baseTime + 3_600))

        heard = WhispersHeard()
        XCTAssertFalse(heard.isWhisper(.possible, at: baseTime))
        XCTAssertFalse(heard.isWhisper(.possible, at: baseTime + 3_660), "it was too long ago")
        XCTAssertTrue(heard.isWhisper(.possible, at: baseTime + 3_720), "and that one counts for the next")

        // The clock was put back.
        heard = WhispersHeard()
        XCTAssertFalse(heard.isWhisper(.possible, at: baseTime))
        XCTAssertFalse(heard.isWhisper(.possible, at: baseTime - 60))
    }

    /// A click on a waiting whisper and whispers that went in by themselves lead to the same
    /// lesson. Whichever asks first, the other is quiet for a day.
    func testTwoWaysToTheWhisperLessonAreOneQuestionADay() {
        let now = Date(timeIntervalSince1970: 1_798_272_000)
        for first in [VoiceOfferKind.firstWhisper, .whisper] {
            var state = VoiceOfferState()
            state.recordShown(first, at: now)
            for kind in [VoiceOfferKind.firstWhisper, .whisper] {
                XCTAssertNotNil(VoiceOfferPolicy.canOffer(kind, state: state, now: now + 86_399), "\(kind) after \(first)")
            }
            XCTAssertNil(VoiceOfferPolicy.canOffer(.whisper, state: state, now: now + 86_400))
        }
    }

    // MARK: - "Only me"

    private func everybody(_ change: (inout VoiceOfferPolicy.Context) -> Void = { _ in }) -> VoiceOfferPolicy.Context {
        var context = VoiceOfferPolicy.Context(
            canTellVoices: true, hasTaughtVoice: true, hasWhisperedSample: true, anotherVoiceHeard: true,
            soundsWhispered: false, isOverFullScreenTalk: false, isRecording: false, isOnlyMe: false
        )
        change(&context)
        return context
    }

    /// Whoever writes everybody and has somebody talking beside them may want the switch.
    func testOnlyMeIsOfferedWhereAnotherVoiceWasHeardAndEverybodyIsWritten() {
        let state = VoiceOfferState()
        func decide(_ change: (inout VoiceOfferPolicy.Context) -> Void = { _ in }) -> VoiceOfferPolicy.Decision {
            VoiceOfferPolicy.decide(context: everybody(change), state: state, now: baseTime)
        }
        XCTAssertEqual(decide(), .offer(.onlyMe))
        XCTAssertEqual(decide { $0.hasWhisperedSample = false }, .offer(.onlyMe), "a voice beside them says nothing of whispers")
        XCTAssertEqual(decide { $0.isOnlyMe = true }, .suppress(.alreadyTaught), "it is on")
        XCTAssertEqual(decide { $0.hasTaughtVoice = false }, .offer(.voice), "the voice comes first")
        XCTAssertEqual(decide { $0.anotherVoiceHeard = false }, .suppress(.alreadyTaught))
        XCTAssertEqual(decide { $0.isOverFullScreenTalk = true }, .suppress(.fullScreenTalk))
        XCTAssertEqual(decide { $0.isOverlayBusy = true }, .suppress(.overlayBusy))
    }

    func testNotNowIsAnAnswerAboutOnlyMe() {
        var state = VoiceOfferState()
        state.recordShown(.onlyMe, at: baseTime)
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: everybody(), state: state, now: baseTime + 3_600), .suppress(.rateLimitedToday)
        )
        XCTAssertEqual(VoiceOfferPolicy.decide(context: everybody(), state: state, now: baseTime + 86_400), .offer(.onlyMe))
        state.recordNotNow(.onlyMe)
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: everybody(), state: state, now: baseTime + 86_400), .suppress(.dismissedTwice)
        )
    }

    /// They have just said that they want everybody.
    func testWhoTurnedOnlyMeOffIsNotAskedOnThatDay() {
        var state = VoiceOfferState()
        state.recordTurnedOff(at: baseTime)
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: everybody(), state: state, now: baseTime + 60), .suppress(.rateLimitedToday)
        )
        XCTAssertEqual(state.onlyMe.shownCount, 0)
        XCTAssertEqual(VoiceOfferPolicy.decide(context: everybody(), state: state, now: baseTime + 86_400), .offer(.onlyMe))
    }

    /// Settings of an older version don't know it yet.
    func testOlderSettingsKeepWhatTheyCounted() throws {
        let old = #"{"voice":{"shownCount":2,"notNowCount":1}}"#
        let state = try JSONDecoder().decode(VoiceOfferState.self, from: Data(old.utf8))
        XCTAssertEqual(state.voice.shownCount, 2)
        XCTAssertEqual(state.onlyMe, .init())
    }

    func testAClearWhisperCountsAtOnce() {
        var heard = WhispersHeard()
        XCTAssertTrue(heard.isWhisper(.clear, at: baseTime))
        // The small window was busy then. A soft one after it is enough.
        XCTAssertTrue(heard.isWhisper(.possible, at: baseTime + 60))
    }

    /// Beside a loud fan an ordinary voice passes for a possible whisper now and then. Whoever
    /// dictates there all day would have two in an hour, but not without speaking aloud between.
    func testSpeakingAloudTakesAPossibleWhisperBack() {
        var heard = WhispersHeard()
        for minute in stride(from: 0.0, to: 480, by: 6) {
            XCTAssertFalse(heard.isWhisper(.possible, at: baseTime + minute * 60))
            XCTAssertFalse(heard.isWhisper(.spoken, at: baseTime + (minute + 3) * 60))
        }
        // A cough or a word in between says nothing.
        XCTAssertFalse(heard.isWhisper(.possible, at: baseTime + 30_000))
        XCTAssertFalse(heard.isWhisper(.unclear, at: baseTime + 30_060))
        XCTAssertTrue(heard.isWhisper(.possible, at: baseTime + 30_120))
    }

    /// The worst that a mistake about an ordinary voice can do: the sentence is where it
    /// belongs, letter for letter, before anybody looks for a whisper in it, and the small
    /// window asks one question, once ever.
    @MainActor
    func testAnOrdinarySentenceTakenForAWhisperStaysAsItIs() async throws {
        let capture = FakeCapture(), inserter = FakeInserter(), overlay = FakeOverlay()
        let samples = inHiss(makeWhisperSpeech(seconds: 3, amplitude: 0.08, sampleRate: 16_000))
        let sentence = "Please check the draft before Friday."
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: sentence, audioDuration: 3, processingDuration: 0.01) },
            transcribeSamples: { _ in ASRResult(text: sentence, audioDuration: 3, processingDuration: 0.01) },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        var heard = WhispersHeard(), offers = VoiceOfferState(), now = baseTime
        var asked: [VoiceOfferPolicy.Decision] = [], finished = 0
        controller.onTakeFinishedAudio = { _, sound, notice in
            finished += 1
            XCTAssertEqual(controller.state, .idle)
            XCTAssertNil(notice)
            guard heard.isWhisper(VoiceOfferSignal.whisperSign(samples: sound), at: now) else { return }
            var context = self.whisperContext(hasTaughtVoice: false)
            context.isFirstWhisper = true
            asked.append(VoiceOfferPolicy.evaluateAndRecord(context: context, state: &offers, now: now))
        }
        // Every take of three days is mistaken, two a day.
        for take in 1...6 {
            await capture.setBufferedSamples(samples)
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stop()
            for _ in 0..<12_000 where finished < take { try await Task.sleep(for: .milliseconds(5)) }
            now += take.isMultiple(of: 2) ? 86_400 : 600
        }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, Array(repeating: sentence, count: 6))
        XCTAssertEqual(asked, [.offer(.firstWhisper), .suppress(.maxOffersReached), .suppress(.maxOffersReached)])
    }

    // MARK: - The better model

    /// Asked once, and once more on another day where nobody answered.
    func testABetterModelIsOfferedToWhoeverWhispersWithoutIt() {
        for language in SecondEar.Language.allCases { asksOnceForTheModel(of: language) }
    }

    private func asksOnceForTheModel(of language: SecondEar.Language) {
        let model = VoiceOfferKind(better: language)
        var state = VoiceOfferState(), context = whisperContext(hasTaughtVoice: false)
        context.lacksModel = language
        context.canTellVoices = false
        func ask(_ day: Double) -> VoiceOfferPolicy.Decision {
            VoiceOfferPolicy.evaluateAndRecord(context: context, state: &state, now: baseTime + day * 86_400)
        }
        XCTAssertEqual(ask(0), .offer(model), "it needs no taught voice and no model for voices")
        XCTAssertEqual(ask(0.5), .suppress(.rateLimitedToday))
        XCTAssertEqual(ask(1), .offer(model))
        XCTAssertEqual(ask(30), .suppress(.maxOffersReached))

        state = VoiceOfferState()
        XCTAssertEqual(ask(0), .offer(model))
        state.recordNotNow(model)
        XCTAssertEqual(ask(30), .suppress(.dismissedTwice), "one no is an answer")

        state = VoiceOfferState()
        context.isRecording = true
        XCTAssertEqual(ask(0), .suppress(.recording))
        context.isRecording = false
        context.soundsWhispered = false
        XCTAssertEqual(ask(0), .suppress(.cannotTellVoices), "an ordinary voice is asked nothing")
    }

    /// First the model that hears whispers better, and then the lesson that it learns from.
    func testTheDownloadComesBeforeTheLesson() {
        var context = whisperContext(hasTaughtVoice: true)
        context.lacksModel = .english
        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: .init(), now: baseTime), .offer(.betterEnglish))
        context.lacksModel = nil
        XCTAssertEqual(VoiceOfferPolicy.decide(context: context, state: .init(), now: baseTime), .offer(.whisper))
    }

    /// Whoever turned the English one down may still want the Russian one, on another day.
    func testOneModelIsNoAnswerAboutTheOther() {
        var state = VoiceOfferState(), context = whisperContext(hasTaughtVoice: true)
        state.recordShown(.betterEnglish, at: baseTime)
        state.recordNotNow(.betterEnglish)
        context.lacksModel = .russian
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: context, state: state, now: baseTime), .suppress(.rateLimitedToday)
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: context, state: state, now: baseTime + 86_400), .offer(.betterRussian)
        )
    }

    /// What an older version saved is still read.
    func testOffersSavedBeforeTheBetterEnglishStay() throws {
        let old = Data(#"{"voice":{"shownCount":2,"notNowCount":1},"whisper":{},"firstWhisper":{"shownCount":1}}"#.utf8)
        let state = try JSONDecoder().decode(VoiceOfferState.self, from: old)
        XCTAssertEqual(state.voice.shownCount, 2)
        XCTAssertEqual(state.firstWhisper.shownCount, 1)
        XCTAssertEqual(state.betterEnglish, .init())
        XCTAssertEqual(state.betterRussian, .init())
    }

    // MARK: - Persistence & privacy

    func testStateRoundTripsJSONAndStoresNothingAboutSpeechOrSpeaker() throws {
        var state = VoiceOfferState()
        state.recordShown(.voice, at: baseTime)
        state.recordNotNow(.voice)
        state.recordShown(.whisper, at: baseTime.addingTimeInterval(86_400))
        state.recordShown(.firstWhisper, at: baseTime.addingTimeInterval(2 * 86_400))
        state.recordShown(.betterEnglish, at: baseTime.addingTimeInterval(3 * 86_400))
        state.recordShown(.betterRussian, at: baseTime.addingTimeInterval(4 * 86_400))
        state.recordShown(.onlyMe, at: baseTime.addingTimeInterval(5 * 86_400))

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(VoiceOfferState.self, from: data)
        XCTAssertEqual(decoded, state)

        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // For each offer: how often it was shown, how often it was turned down,
        // and when it was shown last. README's privacy part says the same.
        XCTAssertEqual(Set(raw.keys), ["voice", "whisper", "onlyMe", "firstWhisper", "betterEnglish", "betterRussian"])
        for (offer, said) in raw {
            let counted = try XCTUnwrap(said as? [String: Any], offer)
            XCTAssertEqual(Set(counted.keys), ["shownCount", "notNowCount", "lastShownAt"], offer)
        }
    }

    // MARK: - Copy

    func testCopyMatchesJobSpecificationInEnglishAndRussian() {
        XCTAssertEqual(
            VoiceOfferCopy.message(for: .voice, language: .english),
            "Someone else was talking. Add your voice, and Ramble leaves out most of what others say."
        )
        XCTAssertEqual(
            VoiceOfferCopy.message(for: .voice, language: .russian),
            "Рядом говорил кто-то ещё. Добавьте свой голос, и Ramble не будет записывать большую часть чужих слов."
        )
        XCTAssertFalse(VoiceOfferCopy.message(for: .whisper, language: .english).isEmpty)
        XCTAssertFalse(VoiceOfferCopy.message(for: .whisper, language: .russian).isEmpty)
        let english = VoiceOfferCopy.message(for: .firstWhisper, language: .english)
        XCTAssertEqual(english, "Whispering? Ramble makes fewer mistakes once it knows your whisper.")
        XCTAssertEqual(
            VoiceOfferCopy.message(for: .onlyMe, language: .english), "Someone else was talking. Ramble can leave out most of that."
        )
        for kind in VoiceOfferKind.allCases {
            for language in AppLanguage.allCases where language != .english {
                XCTAssertNotEqual(
                    VoiceOfferCopy.message(for: kind, language: language),
                    VoiceOfferCopy.message(for: kind, language: .english), "\(kind) \(language)"
                )
            }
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
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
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
    func testControllerDeliversFinishedTakeAudioWhenVoiceLockDropsTheWords() async throws {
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
            sounds: sounds,
            recoveryForegroundGrace: .seconds(20)
        )
        controller.onTakeFinished = { _, _, _, _, _ in true }
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0.08) }

        var delivered: [(stateAtCallback: DictationState, count: Int, notice: DictationNotice?)] = []
        controller.onTakeFinishedAudio = { _, audio, notice in
            delivered.append((controller.state, audio.count, notice))
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        // Both come a moment after the take has ended.
        for _ in 0..<12_000 where delivered.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<12_000 where await overlay.notices.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        let said = L10n.tr("Your voice wasn’t heard. The recording is in Ramble.")
        let notices = await overlay.notices
        XCTAssertEqual(notices.map(\.message), [said])
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.stateAtCallback, .idle)
        XCTAssertEqual(delivered.first?.count, samples.count)
        XCTAssertEqual(delivered.first?.notice?.message, said)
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

    /// `voice` eight decibels over a steady hiss, as at a desk.
    private func inHiss(_ voice: [Float]) -> [Float] {
        let loud = voice.filter { abs($0) > 0.002 }
        let level = sqrt(loud.reduce(0) { $0 + $1 * $1 } / Float(max(1, loud.count)))
        var rng = LCG(state: 7)
        // White noise between -1 and 1 has a level of 0.577.
        return voice.map { $0 + rng.next() * level / 0.577 * pow(10, -8 / 20) }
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
