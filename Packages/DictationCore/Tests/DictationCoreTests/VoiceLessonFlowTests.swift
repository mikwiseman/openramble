import Foundation
import XCTest
@testable import DictationCore

/// Pure flow transitions for the unified voice + whisper lesson (`VoiceLessonFlow`)
/// and Settings → "My voice" missing-whisper hint.
final class VoiceLessonFlowTests: XCTestCase {
    private func makeProfile(
        hasWhisper: Bool = false,
        anchorRMSDBFS: Double? = -24.0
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
                rmsDBFS: -38,
                immutable: false
            ))
        }
        return VoiceLockProfile(
            embedding: unit,
            enrolledSeconds: 12,
            sampleCount: 3,
            enrolledDeviceUID: "mic",
            prototypes: protos
        )
    }

    // MARK: - Spoken completion shows café proof first; whisper is explicit

    func testSpokenCompletionStaysOnSpokenTaughtFirstForCafeProofThenAllowsWhisper() {
        var flow = VoiceLessonFlow()
        XCTAssertEqual(flow.step, .spoken)
        XCTAssertFalse(flow.isWhisperContinuation)
        XCTAssertFalse(flow.isWhisperStep)

        flow.markSpokenListening()
        let action = flow.spokenCompleted(
            knowsVoice: true,
            hasWhisperedMark: false,
            isVoiceFromDictations: false
        )
        XCTAssertEqual(action, .stayOnSpokenTaught, "must show spoken taught + café proof first, never auto-jump past it")
        XCTAssertEqual(flow.step, .spoken)
        XCTAssertTrue(flow.didCompleteSpoken)
        XCTAssertFalse(flow.isWhisperContinuation)
        XCTAssertFalse(flow.isWhisperStep)
        XCTAssertFalse(flow.hasLearnedWhisper)

        // User explicitly chooses "Now whisper it" after seeing the café proof.
        flow.continueToWhisper()
        XCTAssertEqual(flow.step, .whisper(afterSpoken: true))
        XCTAssertTrue(flow.isWhisperContinuation)
        XCTAssertTrue(flow.isWhisperStep)

        // Finishing whisper returns to the spoken taught screen with both learned.
        XCTAssertTrue(flow.whisperCompleted())
        XCTAssertEqual(flow.step, .spoken)
        XCTAssertTrue(flow.hasLearnedWhisper)
        XCTAssertEqual(
            flow.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false),
            .stayOnSpokenTaught
        )
        flow.restartSpoken()
        XCTAssertFalse(flow.hasLearnedWhisper)
        XCTAssertFalse(flow.didCompleteSpoken)
    }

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

    func testManualWhisperFromSpokenTaughtReturnsToSpokenOnDismiss() {
        var flow = VoiceLessonFlow()
        flow.openExtra(.whispered)
        XCTAssertEqual(flow.step, .whisper(afterSpoken: false))
        XCTAssertEqual(flow.dismissExtraStep(), .returnToSpoken)
        XCTAssertEqual(flow.step, .spoken)
    }

    // MARK: - Non-auto-advance cases (already taught, from dictations, cafe preview)

    func testDoesNotAutoAdvanceWhenWhisperAlreadyTaughtOrLearnedFromDictationsOrCafePreview() {
        var withWhisper = VoiceLessonFlow()
        withWhisper.markSpokenListening()
        XCTAssertEqual(
            withWhisper.spokenCompleted(knowsVoice: true, hasWhisperedMark: true, isVoiceFromDictations: false),
            .stayOnSpokenTaught
        )
        XCTAssertEqual(withWhisper.step, .spoken)

        var fromDictations = VoiceLessonFlow()
        fromDictations.markSpokenListening()
        XCTAssertEqual(
            fromDictations.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: true),
            .stayOnSpokenTaught
        )
        XCTAssertEqual(fromDictations.step, .spoken)

        var cafeOnly = VoiceLessonFlow()
        XCTAssertEqual(
            cafeOnly.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false),
            .stayOnSpokenTaught,
            "opening directly to a completed/cafe screen without listening must not jump away"
        )

        var isOver = VoiceLessonFlow()
        isOver.markSpokenListening()
        XCTAssertEqual(
            isOver.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false, isOver: true),
            .stayOnSpokenTaught
        )
    }

    func testRestartingSpokenLessonReEnablesWhisperContinuation() {
        var flow = VoiceLessonFlow(requestedExtra: .whispered, knowsVoice: true)
        flow.restartSpoken()
        XCTAssertEqual(flow.step, .spoken)
        XCTAssertEqual(
            flow.spokenCompleted(knowsVoice: true, hasWhisperedMark: false, isVoiceFromDictations: false),
            .advanceToWhisper
        )
        XCTAssertTrue(flow.isWhisperContinuation)
    }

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
