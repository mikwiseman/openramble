import DictationAudio
import DictationCore
import XCTest

/// The tap fails by succeeding, so its health is an inference — and this is
/// the table the inference is made from.
final class CaptureHealthTests: XCTestCase {
    private let now = ContinuousClock.now

    private func health(
        buffers: Bool = true, audibleSecondsAgo: TimeInterval? = nil
    ) -> MeetingCapture.ChannelHealth {
        MeetingCapture.ChannelHealth(
            everDeliveredBuffers: buffers,
            everDeliveredAudio: audibleSecondsAgo != nil,
            lastBlockAt: buffers ? now : nil,
            lastAudibleAt: audibleSecondsAgo.map { now - .seconds($0) }
        )
    }

    private func make(
        supported: Bool = true, requested: Bool = true, failure: String? = nil,
        elapsed: TimeInterval, health: MeetingCapture.ChannelHealth
    ) -> CaptureHealth {
        CaptureHealth.make(
            isSupported: supported, requested: requested, startFailure: failure,
            elapsed: elapsed, health: health, now: now
        )
    }

    func testSpokenRecordingErrorsKeepCodesAndUnknownDetails() {
        let reason = "couldn't convert 44100 Hz / 2 ch to 16 kHz mono"
        let wrapped = String(describing: AudioCaptureError.unsupportedAudioFormat(reason))
        let status = "the audio tap could not be started (-107)"
        let other = "system 100% (124)"
        XCTAssertEqual(CaptureHealth.localizedDetail(wrapped, language: .english), wrapped)
        for language in AppLanguage.allCases where language != .english {
            let format = CaptureHealth.localizedDetail(wrapped, language: language)
            XCTAssertEqual(format, CaptureHealth.localizedDetail(reason, language: language))
            XCTAssertFalse(format.contains("couldn't convert"))
            XCTAssertTrue(format.contains("44100") && format.contains("2"))
            let failure = CaptureHealth.localizedDetail(status, language: language)
            XCTAssertNotEqual(failure, status)
            XCTAssertTrue(failure.contains("-107"))
            XCTAssertEqual(CaptureHealth.localizedDetail(other, language: language), other)
        }
    }

    func testAnOldMacAndAVoiceNoteAreNotFailures() {
        XCTAssertEqual(make(supported: false, elapsed: 100, health: health(buffers: false)), .unsupported)
        XCTAssertEqual(make(requested: false, elapsed: 100, health: health(buffers: false)), .notRequested)
        XCTAssertNil(CaptureHealth.notRequested.title)
        XCTAssertFalse(CaptureHealth.notRequested.marksRecordingDegraded)
    }

    func testTheFirstThreeSecondsMeanNothingYet() {
        XCTAssertEqual(make(elapsed: 1, health: health(buffers: false)), .verifying)
        XCTAssertEqual(make(elapsed: 2.9, health: health(buffers: true)), .verifying)
        XCTAssertNil(CaptureHealth.verifying.title)
    }

    func testNotEvenTheProbeArrivingIsAnUnheardTapWhateverTheBuffersSay() {
        // Buffers of silence are what a denied tap delivers; they prove nothing.
        XCTAssertEqual(make(elapsed: 3.5, health: health(buffers: true)), .unheard(elapsed: 3.5))
        XCTAssertEqual(make(elapsed: 3.5, health: health(buffers: false)), .unheard(elapsed: 3.5))
        let state = CaptureHealth.unheard(elapsed: 3.5)
        XCTAssertTrue(state.title?.contains("Mac") == true)
        XCTAssertEqual(state.title, CaptureHealth.unavailable(reason: "tap").title)
        XCTAssertEqual(state.role, .attention)
        XCTAssertTrue(state.marksRecordingDegraded)
        XCTAssertTrue(state.announcement?.contains("Mac") == true)
        XCTAssertFalse(state.announcement?.contains("microphone") == true)
        XCTAssertTrue(state.detail?.contains("open Ramble again") ?? false, "a grant to a running process needs a relaunch")
    }

    func testTheProbeOrAVoiceHeardMeansCapturingAndSilenceHasToAge() {
        XCTAssertEqual(make(elapsed: 2, health: health(audibleSecondsAgo: 0.1)), .capturing(secondsSinceSound: 0.1))
        let quiet = make(elapsed: 600, health: health(audibleSecondsAgo: 45))
        XCTAssertEqual(quiet, .capturing(secondsSinceSound: 45), "nobody talking for 45 s is a meeting, not a failure")
        XCTAssertNil(quiet.title)
        XCTAssertFalse(quiet.marksRecordingDegraded)
    }

    func testAMinuteOfSilenceAfterSoundIsWorthSaying() {
        let state = make(elapsed: 600, health: health(audibleSecondsAgo: 125))
        XCTAssertEqual(state, .wentSilent(secondsSinceSound: 125))
        XCTAssertTrue(state.title?.contains(RecordingTime.brief(125)) == true)
        XCTAssertTrue(state.announcement?.contains("Mac") == true)
        XCTAssertEqual(state.role, .attention)
        XCTAssertTrue(state.marksRecordingDegraded)
    }

    func testResumingDoesNotCountTheRequestedPauseAsMissingAudio() {
        let beforePause = health(audibleSecondsAgo: 125)
        XCTAssertEqual(make(elapsed: 2, health: beforePause), .capturing(secondsSinceSound: 2))
        XCTAssertEqual(
            MicrophoneHealth.make(startFailure: nil, elapsed: 2, health: beforePause, now: now),
            .capturing(secondsSinceSound: 2)
        )
        XCTAssertTrue(make(elapsed: 61, health: beforePause).marksRecordingDegraded,
                      "continued silence after resume still needs attention")
    }

    func testATapThatCouldNotStartSaysWhy() {
        let state = make(failure: "the audio tap could not be created (-1)", elapsed: 0, health: health(buffers: false))
        XCTAssertEqual(state, .unavailable(reason: "the audio tap could not be created (-1)"))
        XCTAssertEqual(state.detail, "the audio tap could not be created (-1)")
        XCTAssertTrue(state.marksRecordingDegraded)
    }

    func testNothingHereIsEverRed() {
        let states: [CaptureHealth] = [
            .unsupported, .notRequested, .verifying, .capturing(secondsSinceSound: 1),
            .unheard(elapsed: 10), .wentSilent(secondsSinceSound: 100), .unavailable(reason: "x"),
        ]
        for state in states { XCTAssertNotEqual(state.role, .recording, "\(state)") }
    }

    func testASilentMicrophoneAfterTheGraceIsUnheard() {
        let silent = MeetingCapture.ChannelHealth(
            everDeliveredBuffers: true, everDeliveredAudio: false, lastBlockAt: now
        )
        XCTAssertEqual(
            MicrophoneHealth.make(startFailure: nil, elapsed: 1, health: silent, now: now),
            .verifying
        )
        let unheard = MicrophoneHealth.make(startFailure: nil, elapsed: 3.5, health: silent, now: now)
        XCTAssertEqual(unheard, .unheard(elapsed: 3.5))
        XCTAssertEqual(unheard.title, "Your microphone isn’t being recorded")
        XCTAssertTrue(unheard.marksRecordingDegraded)
        XCTAssertEqual(unheard.announcement, "Your microphone isn’t being recorded.")
        XCTAssertTrue(unheard.detail?.contains("another app is using it") ?? false)
        XCTAssertFalse(unheard.detail?.contains("call") == true, "also shown for a voice note")
    }

    func testAHeardMicrophoneIsCapturingAndSilenceHasToAge() {
        let heard = MeetingCapture.ChannelHealth(
            everDeliveredBuffers: true,
            everDeliveredAudio: true,
            lastBlockAt: now,
            lastAudibleAt: now - .seconds(0.1)
        )
        XCTAssertEqual(
            MicrophoneHealth.make(startFailure: nil, elapsed: 2, health: heard, now: now),
            .capturing(secondsSinceSound: 0.1)
        )
        XCTAssertNil(MicrophoneHealth.capturing(secondsSinceSound: 0.1).title)
        XCTAssertNil(MicrophoneHealth.capturing(secondsSinceSound: 0.1).announcement)
        let quiet = MeetingCapture.ChannelHealth(
            everDeliveredBuffers: true,
            everDeliveredAudio: true,
            lastBlockAt: now,
            lastAudibleAt: now - .seconds(45)
        )
        XCTAssertEqual(
            MicrophoneHealth.make(startFailure: nil, elapsed: 600, health: quiet, now: now),
            .capturing(secondsSinceSound: 45)
        )
    }

    func testAMicrophoneStartFailureIsUnavailableImmediately() {
        let state = MicrophoneHealth.make(
            startFailure: "another app has exclusive access to the microphone",
            elapsed: 0,
            health: .none,
            now: now
        )
        XCTAssertEqual(
            state,
            .unavailable(reason: "another app has exclusive access to the microphone")
        )
        XCTAssertTrue(state.marksRecordingDegraded)
        XCTAssertEqual(state.detail, "another app has exclusive access to the microphone")
    }

    func testAnUnrequestedMicrophoneStaysIdle() {
        let state = MicrophoneHealth.make(
            requested: false,
            startFailure: nil,
            elapsed: 100,
            health: .none,
            now: now
        )
        XCTAssertEqual(state, .idle)
        XCTAssertNil(state.title)
        XCTAssertFalse(state.marksRecordingDegraded)
    }
}
