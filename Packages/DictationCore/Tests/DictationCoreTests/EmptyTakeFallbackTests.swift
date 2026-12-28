import Foundation
import XCTest
@testable import DictationCore

/// Pure policy tests for `EmptyTakeFallback`:
/// - Whisper mode fallback to an ordinary reading that fits the owner (and never for strangers)
/// - Camera / Eyes lips guard (`mouthProvedOwner`)
/// - Voice Lock stranger & unavailable rejections
/// - Cleaner, English helper, Russian helper, mixed languages, streamed tail, late/failed models, cleanup
/// - Stranger-only invariance across EVERY cause (never weakens stranger rejection).
final class EmptyTakeFallbackTests: XCTestCase {
    private func words(_ text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { idx, token in
            ASRResult.Word(
                text: String(token),
                start: Double(idx) * 0.35,
                end: Double(idx) * 0.35 + 0.28,
                confidence: 0.9
            )
        }
    }

    private func whisperStep(
        spoken: Float, whispered: Float, loudness: Float, voiced: Bool = true
    ) -> WhisperMode.Step {
        WhisperMode.Step(spokenLong: spoken, whisperedLong: whispered, loudness: loudness, isVoiced: voiced)
    }

    // MARK: - Final text already non-empty

    func testNonEmptyFinalTextAlwaysStands() {
        for cause in EmptyTakeFallback.EmptyCause.allCases {
            let decision = EmptyTakeFallback.decide(
                finalText: "Keep this sentence.",
                cause: cause,
                isVoiceLockOn: true,
                candidates: [
                    .init(kind: .ordinaryVoice51, text: "earlier text", ownerEvidence: .spokenLikeness(whole: 0.7, maxSubWindow: 0.8)),
                ]
            )
            XCTAssertEqual(decision.action, .keepFinal, "\(cause)")
            XCTAssertEqual(decision.text, "Keep this sentence.", "\(cause)")
            XCTAssertEqual(decision.reason, .finalNonEmpty, "\(cause)")
            XCTAssertFalse(decision.keepInHistoryForUnlock, "\(cause)")
        }
    }

    func testBarePunctuationAndWhitespaceCountAsEmpty() {
        XCTAssertFalse(EmptyTakeFallback.hasSpokenContent(""))
        XCTAssertFalse(EmptyTakeFallback.hasSpokenContent("   \n\t "))
        XCTAssertFalse(EmptyTakeFallback.hasSpokenContent("..."))
        XCTAssertFalse(EmptyTakeFallback.hasSpokenContent("— , . %"))
        XCTAssertTrue(EmptyTakeFallback.hasSpokenContent("hello"))
        XCTAssertTrue(EmptyTakeFallback.hasSpokenContent("42"))
        XCTAssertTrue(EmptyTakeFallback.hasSpokenContent("$"))
    }

    // MARK: - Whisper mode first

    func testWhisperModeEmptyFallsBackToOrdinaryReadingWhenOwnerFitsSpokenMeasure() {
        // Known scenario: whisper mode active (meanWhisperedLong = 0.38,
        // margin = 0.14 > 0.07), Voice 5.1 whisper-conditioned wrote nothing, the
        // helper gave nothing, but the ordinary reading had 32 words and the owner's
        // spoken voice fits (>= 0.20 theta).
        let thirtyTwoWords = (1...32).map { "word\($0)" }.joined(separator: " ")
        let ordinaryWords = words(thirtyTwoWords)

        // The quarter most like the owner is whispered, while a softly spoken step reaches
        // spokenLong = 0.25 >= 0.20.
        let steps = [
            whisperStep(spoken: 0.25, whispered: 0.23, loudness: 0.4),
            whisperStep(spoken: 0.24, whispered: 0.38, loudness: 0.5),
            whisperStep(spoken: 0.12, whispered: 0.23, loudness: 0.7),
            whisperStep(spoken: 0.14, whispered: 0.23, loudness: 0.9),
        ]
        XCTAssertTrue(WhisperMode.assess(hasWhisperedMark: true, steps: steps).isActive)

        let evidence = EmptyTakeFallback.OwnerEvidence.fromWhisperSteps(steps)
        let decision = EmptyTakeFallback.decide(
            finalText: "",
            cause: .whisperMode,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .ordinaryVoice51,
                    text: thirtyTwoWords,
                    words: ordinaryWords,
                    usedSpeakerConditioning: true,
                    ownerEvidence: evidence
                ),
            ]
        )
        XCTAssertEqual(decision.action, .useCandidate)
        XCTAssertEqual(decision.text, thirtyTwoWords)
        XCTAssertEqual(decision.words, ordinaryWords)
        XCTAssertEqual(decision.chosenKind, .ordinaryVoice51)
        XCTAssertEqual(decision.reason, .whisperOrdinaryOwnerMatched)
        XCTAssertFalse(decision.keepInHistoryForUnlock)
    }

    func testWhisperModeEmptyFallsBackWhenWholeSpokenSimilarityMeetsOrdinaryTheta() {
        // Every 1.6 s sliding step is 0.14 (< 0.20), while utterance-level spoken
        // similarity is 0.24 (>= 0.20 VoiceLockGate.defaultTheta).
        let steps = [
            whisperStep(spoken: 0.14, whispered: 0.23, loudness: 0.2),
            whisperStep(spoken: 0.14, whispered: 0.23, loudness: 0.8),
        ]
        let evidence = EmptyTakeFallback.OwnerEvidence.fromWhisperSteps(steps, wholeSpokenSimilarity: 0.24)
        let decision = EmptyTakeFallback.decide(
            finalText: "",
            cause: .whisperMode,
            isVoiceLockOn: true,
            candidates: [
                .init(kind: .ordinaryVoice51, text: "Send the draft tonight.", ownerEvidence: evidence),
            ]
        )
        XCTAssertEqual(decision.action, .useCandidate)
        XCTAssertEqual(decision.text, "Send the draft tonight.")
        XCTAssertEqual(decision.reason, .whisperOrdinaryOwnerMatched)
    }

    func testWhisperModeEmptyKeepsOnlyOwnerSubsetWhenViterbiSplitsMixedTake() {
        let mixed = words("stranger chatter please send the report")
        let decision = EmptyTakeFallback.decide(
            finalText: "",
            cause: .whisperMode,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .ordinaryVoice51,
                    text: "stranger chatter please send the report",
                    words: mixed,
                    ownerEvidence: .wordFilter(.keepSubset(keptIndices: [2, 3, 4, 5]))
                ),
            ]
        )
        XCTAssertEqual(decision.action, .useCandidate)
        XCTAssertEqual(decision.text, "please send the report")
        XCTAssertEqual(decision.words.map(\.text), ["please", "send", "the", "report"])

        // Unconditioned reading with low whole likeness cannot pass on a single sub-window spike.
        let unconditionedSpike = EmptyTakeFallback.decide(
            finalText: "",
            cause: .whisperMode,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .ordinaryVoice51,
                    text: "stranger with brief owner overlap",
                    usedSpeakerConditioning: false,
                    ownerEvidence: .spokenLikeness(whole: 0.06, maxSubWindow: 0.30)
                ),
            ]
        )
        XCTAssertEqual(unconditionedSpike.action, .stayEmpty)
        XCTAssertEqual(unconditionedSpike.reason, .strangerSuppressed)
        XCTAssertTrue(unconditionedSpike.keepInHistoryForUnlock)
    }

    func testWhisperModeEmptyNeverAcceptsUnlockedHelperOrFailOpenReasons() {
        // An unlocked helper cannot override an empty whisper take.
        let helperOnly = EmptyTakeFallback.decide(
            finalText: "",
            cause: .whisperMode,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .helper,
                    text: "helper heard somebody",
                    ownerEvidence: .spokenLikeness(whole: 0.6, maxSubWindow: 0.6)
                ),
            ]
        )
        XCTAssertEqual(helperOnly.action, .stayEmpty)
        XCTAssertEqual(helperOnly.reason, .strangerSuppressed)
        XCTAssertTrue(helperOnly.keepInHistoryForUnlock)

        // Fail-open Voice Lock reasons must NEVER rescue a whisper take (otherwise
        // a short/quiet/whispering stranger would leak through).
        let failOpenReasons: [VoiceLockKeepReason] = [
            .profileNotReady, .microphoneChanged, .tooShort, .tooQuiet, .whisperProfile, .similarityUnavailable,
        ]
        for reason in failOpenReasons {
            let gateDecision = EmptyTakeFallback.decide(
                finalText: "",
                cause: .whisperMode,
                isVoiceLockOn: true,
                candidates: [
                    .init(kind: .ordinaryVoice51, text: "stranger words", ownerEvidence: .voiceGate(.keep(reason))),
                ]
            )
            XCTAssertEqual(gateDecision.action, .stayEmpty, "voiceGate fail-open \(reason) must not override whisper")

            let filterDecision = EmptyTakeFallback.decide(
                finalText: "",
                cause: .whisperMode,
                isVoiceLockOn: true,
                candidates: [
                    .init(kind: .ordinaryVoice51, text: "stranger words", ownerEvidence: .wordFilter(.passThrough(reason))),
                ]
            )
            XCTAssertEqual(filterDecision.action, .stayEmpty, "wordFilter fail-open \(reason) must not override whisper")
        }
    }

    // MARK: - Camera / Eyes door (`LIPS-RULE`)

    func testEyesLipsEmptyRestoresPlainOnlyWhenMouthProvesOwner() {
        let proved = EmptyTakeFallback.decide(
            finalText: "",
            cause: .eyesLips,
            isVoiceLockOn: true,
            candidates: [
                .init(kind: .plainVoice51, text: "We should call the painter.", ownerEvidence: .mouthProvedOwner(true)),
            ]
        )
        XCTAssertEqual(proved.action, .useCandidate)
        XCTAssertEqual(proved.text, "We should call the painter.")
        XCTAssertEqual(proved.reason, .mouthProvedOwner)

        // Closed mouth, missing sync weights, or voice-only likeness without mouth proof -> stays empty.
        for evidence in [
            EmptyTakeFallback.OwnerEvidence.mouthProvedOwner(false),
            .unavailable,
            .spokenLikeness(whole: 0.45, maxSubWindow: 0.50),
        ] {
            let blocked = EmptyTakeFallback.decide(
                finalText: "",
                cause: .eyesLips,
                isVoiceLockOn: true,
                candidates: [
                    .init(kind: .plainVoice51, text: "Stranger words.", usedSpeakerConditioning: true, ownerEvidence: evidence),
                ]
            )
            XCTAssertEqual(blocked.action, .stayEmpty, "eyesLips must stay empty for \(evidence)")
            XCTAssertEqual(blocked.reason, .strangerSuppressed)
            XCTAssertTrue(blocked.keepInHistoryForUnlock)
        }
    }

    // MARK: - Stranger-only invariance across EVERY cause

    func testStrangerOnlyTakeStaysEmptyExactlyAsTodayForEveryCause() {
        let strangerSteps = [
            whisperStep(spoken: 0.04, whispered: 0.18, loudness: -0.2),
            whisperStep(spoken: 0.04, whispered: 0.18, loudness: 0.6),
            whisperStep(spoken: 0.05, whispered: 0.19, loudness: 1.0),
        ]
        let borderlineStranger = EmptyTakeFallback.OwnerEvidence.spokenLikeness(whole: 0.19, maxSubWindow: 0.199)
        let strangerEvidences: [EmptyTakeFallback.OwnerEvidence] = [
            EmptyTakeFallback.OwnerEvidence.fromWhisperSteps(strangerSteps, wholeSpokenSimilarity: 0.04),
            borderlineStranger,
            .voiceGate(.suppressStranger(score: 0.08)),
            .wordFilter(.suppressAll(score: 0.09)),
            .wordFilter(.keepSubset(keptIndices: [])),
            .wordFilter(.unavailable),
            .mouthProvedOwner(false),
            .unlocked,
            .unavailable,
        ]

        let strangerGuardedCauses: [EmptyTakeFallback.EmptyCause] = [
            .whisperMode,
            .voiceLockStranger,
            .voiceLockUnavailable,
            .eyesLips,
            .russianHelperStranger,
            .streamedTail,
            .modelFailedOrLate,
        ]

        for cause in strangerGuardedCauses {
            for evidence in strangerEvidences {
                let decision = EmptyTakeFallback.decide(
                    finalText: "",
                    cause: cause,
                    isVoiceLockOn: true,
                    candidates: [
                        .init(
                            kind: .ordinaryVoice51,
                            text: "stranger leaked words",
                            words: words("stranger leaked words"),
                            usedSpeakerConditioning: true,
                            ownerEvidence: evidence
                        ),
                        .init(
                            kind: .plainVoice51,
                            text: "stranger plain words",
                            words: words("stranger plain words"),
                            usedSpeakerConditioning: true,
                            ownerEvidence: evidence
                        ),
                        .init(
                            kind: .committedStreamed,
                            text: "stranger streamed words",
                            words: words("stranger streamed words"),
                            usedSpeakerConditioning: true,
                            ownerEvidence: evidence
                        ),
                        .init(
                            kind: .helper,
                            text: "stranger helper words",
                            words: words("stranger helper words"),
                            usedSpeakerConditioning: false,
                            ownerEvidence: evidence
                        ),
                    ]
                )
                XCTAssertEqual(
                    decision.action,
                    .stayEmpty,
                    "stranger leaked in cause=\(cause) evidence=\(evidence)"
                )
                XCTAssertEqual(decision.text, "", "cause=\(cause) evidence=\(evidence)")
                XCTAssertTrue(decision.keepInHistoryForUnlock, "cause=\(cause) evidence=\(evidence)")
            }
        }

        // Even on non-stranger helper/cleaner failures, explicit stranger evidence blocks fallback.
        let explicitStrangerEvidences: [EmptyTakeFallback.OwnerEvidence] = [
            .spokenLikeness(whole: 0.04, maxSubWindow: 0.05),
            .voiceGate(.suppressStranger(score: 0.08)),
            .wordFilter(.suppressAll(score: 0.09)),
            .mouthProvedOwner(false),
        ]
        for cause in [
            EmptyTakeFallback.EmptyCause.voiceCleaner, .englishHelper, .russianOrMixedHelper, .legacyLips,
        ] {
            for evidence in explicitStrangerEvidences {
                let decision = EmptyTakeFallback.decide(
                    finalText: "",
                    cause: cause,
                    isVoiceLockOn: true,
                    candidates: [
                        .init(
                            kind: .plainVoice51,
                            text: "stranger words",
                            usedSpeakerConditioning: true,
                            ownerEvidence: evidence
                        ),
                    ]
                )
                XCTAssertEqual(decision.action, .stayEmpty, "cause=\(cause) evidence=\(evidence)")
            }
        }
    }

    // MARK: - Cleaner, helpers, streamed tail, cleanup, lock unavailable

    func testHelperCleanerAndLipsFailuresKeepEarlierReading() {
        for cause in [
            EmptyTakeFallback.EmptyCause.voiceCleaner, .englishHelper, .russianOrMixedHelper, .legacyLips,
        ] {
            // Locked take where plain Voice 5.1 already ran with native Voice Lock.
            let locked = EmptyTakeFallback.decide(
                finalText: "",
                cause: cause,
                isVoiceLockOn: true,
                candidates: [
                    .init(
                        kind: .plainVoice51,
                        text: "Ship the release tomorrow.",
                        usedSpeakerConditioning: true,
                        ownerEvidence: .unavailable
                    ),
                ]
            )
            XCTAssertEqual(locked.action, .useCandidate, "\(cause)")
            XCTAssertEqual(locked.text, "Ship the release tomorrow.", "\(cause)")
            XCTAssertEqual(locked.reason, .lockedEarlierOwnerMatched, "\(cause)")

            // Unlocked take keeps plain text without needing speaker proof.
            let unlocked = EmptyTakeFallback.decide(
                finalText: "",
                cause: cause,
                isVoiceLockOn: false,
                candidates: [
                    .init(kind: .plainVoice51, text: "Unlocked note.", ownerEvidence: .unlocked),
                ]
            )
            XCTAssertEqual(unlocked.action, .useCandidate, "\(cause)")
            XCTAssertEqual(unlocked.text, "Unlocked note.", "\(cause)")
            XCTAssertEqual(unlocked.reason, .unlockedEarlierReading, "\(cause)")
        }
    }

    func testStreamedTailCollapseKeepsUnlockedSegmentAndRequiresOwnerProofWhenLocked() {
        // Unlocked streamed segment restores immediately.
        let unlocked = EmptyTakeFallback.decide(
            finalText: "",
            cause: .streamedTail,
            isVoiceLockOn: false,
            candidates: [
                .init(kind: .committedStreamed, text: "First twenty seconds.", ownerEvidence: .unlocked),
            ]
        )
        XCTAssertEqual(unlocked.action, .useCandidate)
        XCTAssertEqual(unlocked.text, "First twenty seconds.")

        // Locked streamed segment with owner proof restores.
        let lockedOwner = EmptyTakeFallback.decide(
            finalText: "",
            cause: .streamedTail,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .committedStreamed,
                    text: "First twenty seconds.",
                    usedSpeakerConditioning: true,
                    ownerEvidence: .fromLockRows([0.4, 0.45, -0.5, 1.0, 0.4, 0.42, -0.4, 1.0])
                ),
            ]
        )
        XCTAssertEqual(lockedOwner.action, .useCandidate)
        XCTAssertEqual(lockedOwner.text, "First twenty seconds.")

        // Locked streamed segment without owner proof stays empty (stranger safety).
        let lockedUnproved = EmptyTakeFallback.decide(
            finalText: "",
            cause: .streamedTail,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .committedStreamed,
                    text: "Possible stranger.",
                    usedSpeakerConditioning: true,
                    ownerEvidence: .unavailable
                ),
            ]
        )
        XCTAssertEqual(lockedUnproved.action, .stayEmpty)
        XCTAssertTrue(lockedUnproved.keepInHistoryForUnlock)
    }

    func testCleanupEmptiedAndLockUnavailableStayEmptyWithCorrectHistoryFlag() {
        let cleanup = EmptyTakeFallback.decide(
            finalText: "",
            cause: .cleanupEmptied,
            isVoiceLockOn: false,
            candidates: [.init(kind: .plainVoice51, text: "um uh scratch that", ownerEvidence: .unlocked)]
        )
        XCTAssertEqual(cleanup.action, .stayEmpty)
        XCTAssertEqual(cleanup.reason, .cleanupEmptied)
        XCTAssertFalse(cleanup.keepInHistoryForUnlock)

        let unavailable = EmptyTakeFallback.decide(
            finalText: "",
            cause: .voiceLockUnavailable,
            isVoiceLockOn: true,
            candidates: [
                .init(kind: .plainVoice51, text: "Can I get a latte?", ownerEvidence: .spokenLikeness(whole: 0.9, maxSubWindow: 0.9)),
            ]
        )
        XCTAssertEqual(unavailable.action, .stayEmpty)
        XCTAssertEqual(unavailable.reason, .lockUnavailable)
        XCTAssertTrue(unavailable.keepInHistoryForUnlock)
    }

    func testFromLockRowsIgnoresUnvoicedAndNonFiniteSteps() {
        // Only voiced finite steps contribute to maxSubWindow.
        let rows: [Float] = [
            0.9, 0.95, -2.0, 0.0,   // unvoiced high spike -> ignored
            0.1, .nan, -0.5, 1.0,   // NaN -> ignored
            0.1, 0.12, -0.5, 1.0,   // voiced stranger step -> 0.12 < 0.20
        ]
        let evidence = EmptyTakeFallback.OwnerEvidence.fromLockRows(rows)
        XCTAssertFalse(EmptyTakeFallback.fitsOwner(evidence))
        XCTAssertEqual(evidence, .spokenLikeness(whole: nil, maxSubWindow: 0.12))

        // Exact theta boundary (0.20) fits, matching VoiceLockGate.evaluate.
        let boundary = EmptyTakeFallback.OwnerEvidence.fromLockRows([0.15, 0.20, -0.5, 1.0])
        XCTAssertTrue(EmptyTakeFallback.fitsOwner(boundary))
    }
}
