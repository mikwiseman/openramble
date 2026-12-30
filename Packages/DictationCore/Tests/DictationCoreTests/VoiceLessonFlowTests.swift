import Foundation
import XCTest
@testable import DictationCore

/// Pure flow transitions for the unified voice + whisper lesson (`VoiceLessonFlow`)
/// and Settings → "My voice" missing-whisper hint.
final class VoiceLessonFlowTests: XCTestCase {
    // MARK: - Spoken completion shows café proof first; whisper is explicit

    func testAWhisperAskedForByItselfKeepsItsOwnLastPage() {
        var direct = VoiceLessonFlow(requestedExtra: .whispered, knowsVoice: true)
        XCTAssertFalse(direct.whisperCompleted())
        XCTAssertEqual(direct.step, .whisper(afterSpoken: false))
        // Read aloud first, then whispered: it is still the whisper that was asked for.
        direct.restartSpoken()
        XCTAssertEqual(
            direct.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false),
            .advanceToWhisper
        )
        XCTAssertFalse(direct.whisperCompleted())
        XCTAssertTrue(direct.isWhisperStep)
        var clicked = VoiceLessonFlow()
        clicked.openExtra(.whispered)
        XCTAssertFalse(clicked.whisperCompleted())
        XCTAssertFalse(clicked.hasLearnedWhisper)
    }

    // MARK: - Later flow: the voice lesson ends as it always did

    func testLaterOnWhisperContinuationReturnsToSpokenTaughtScreen() {
        var flow = VoiceLessonFlow()
        flow.markSpokenListening()
        XCTAssertEqual(
            flow.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false),
            .stayOnSpokenTaught
        )
        flow.continueToWhisper()
        XCTAssertEqual(flow.dismissExtraStep(), .returnToSpoken)
        XCTAssertEqual(flow.step, .spoken)
        XCTAssertFalse(flow.hasLearnedWhisper)
        XCTAssertEqual(
            flow.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false),
            .stayOnSpokenTaught, "it must not go to the whisper again"
        )
    }

    func testLaterOnDirectWhisperEntryLeavesWindowWithoutReturningToSpoken() {
        var flow = VoiceLessonFlow(requestedExtra: .whispered, knowsVoice: true)
        XCTAssertEqual(flow.step, .whisper(afterSpoken: false))
        XCTAssertFalse(flow.isWhisperContinuation)
        XCTAssertTrue(flow.isWhisperStep)
        XCTAssertEqual(flow.dismissExtraStep(), .leaveKeepingVoice)
    }

    // MARK: - Non-auto-advance cases (already taught, from dictations, cafe preview)

    // MARK: - Old lesson without whisper ("My voice" quiet line)

    func testOldLessonWithoutWhisperShowsQuietMissingWhisperHintAtMyVoice() {
        XCTAssertTrue(VoiceLessonFlow.showsMissingWhisperHint(
            isDiarizationModelAvailable: true,
            isVoiceModelMissing: false,
            knowsVoice: true,
            hasWhisperedMark: false
        ))
        XCTAssertFalse(VoiceLessonFlow.showsMissingWhisperHint(
            isDiarizationModelAvailable: true,
            isVoiceModelMissing: false,
            knowsVoice: true,
            hasWhisperedMark: true
        ))
        XCTAssertFalse(VoiceLessonFlow.showsMissingWhisperHint(
            isDiarizationModelAvailable: true,
            isVoiceModelMissing: false,
            knowsVoice: false,
            hasWhisperedMark: false
        ))
        XCTAssertFalse(VoiceLessonFlow.showsMissingWhisperHint(
            isDiarizationModelAvailable: true,
            isVoiceModelMissing: true,
            knowsVoice: true,
            hasWhisperedMark: false
        ))
        XCTAssertFalse(VoiceLessonFlow.showsMissingWhisperHint(
            isDiarizationModelAvailable: false,
            isVoiceModelMissing: false,
            knowsVoice: true,
            hasWhisperedMark: false
        ))
    }
}
