import Foundation
@testable import DictationCore

/// Groups law violations by root cause (file, line range, and short title) using both execution trace
/// and white-box pure-component diagnostics.
public struct CauseKey: Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let location: String
    public let law: TakeLaw

    public init(id: String, title: String, location: String, law: TakeLaw) {
        self.id = id
        self.title = title
        self.location = location
        self.law = law
    }
}

public enum CauseClassifier {
    public static func classify(
        _ spec: TakeSpec,
        result: TakeExecutionResult,
        violation: LawViolation
    ) -> CauseKey {
        let trace = result.trace
        let truth = spec.truth

        switch violation.law {
        case .noCrashNoEndlessWait:
            return CauseKey(
                id: "TIMEOUT",
                title: "Controller failed to settle to .idle in time",
                location: "DictationController.swift:2835-3800",
                law: violation.law
            )

        case .refusedStrangerNeverLeaks:
            // R1a: Partially timed cleaner or ordinary retry passes RefusedSound.allowed when all timed words survive!
            if !truth.refusedSampleRanges.isEmpty {
                if trace.cleanerUsed, spec.script.cleaner?.finishResult?.timingCoverage == .partialPrefix {
                    return CauseKey(
                        id: "R1a_CLEANER_PARTIAL_TIMING",
                        title: "Partially timed cleaner output returns full text including refused words",
                        location: "RefusedSound.swift:123-134, DictationController.swift:2570-2582",
                        law: violation.law
                    )
                }
                if trace.ordinaryRetryCalls > 0, spec.script.whisper?.ordinaryRetry?.timingCoverage == .partialPrefix {
                    return CauseKey(
                        id: "R1a_ORDINARY_PARTIAL_TIMING",
                        title: "Partially timed ordinary retry returns full text including refused words",
                        location: "RefusedSound.swift:123-134, DictationController+SecondEar.swift:856-874",
                        law: violation.law
                    )
                }
                // R2: Refused stretch supplies whisper/spoken voice proof for empty-owner prefix or ordinary retry!
                if trace.whisperVoiceCalls > 0 && truth.ownerWords.isEmpty {
                    if trace.ordinaryRetryCalls > 0 {
                        return CauseKey(
                            id: "R2_WHISPER_ORDINARY_REFUSED_PROOF",
                            title: "Ordinary retry accepts voice likeness confined to the refused stretch",
                            location: "DictationController+SecondEar.swift:850-874",
                            law: violation.law
                        )
                    }
                    if trace.englishPlainCalls > 0 || trace.russianPlainCalls > 0 || trace.russianLeadingCalls > 0 {
                        return CauseKey(
                            id: "R2_WHISPER_PREFIX_REFUSED_PROOF",
                            title: "Whisper prefix helper activates on whisper likeness confined to the refused stretch",
                            location: "DictationController+SecondEar.swift:807-845",
                            law: violation.law
                        )
                    }
                }
            }

            // D1 vs EN_UNTAUGHT_SHORT_STRANGER_RUN vs EN_TAUGHT_STRANGER_LEAK vs CAMERA
            if trace.englishWriterCalls > 0, truth.language == .english || truth.language == .strangerOnly {
                if spec.script.camera != nil {
                    return CauseKey(
                        id: "CAMERA_TAUGHT_ENGLISH_STRANGER_LEAK",
                        title: "Camera/taught English writer keeps short stranger tail under Voice Lock",
                        location: "LeadingEnglishSource.swift:128-156, LeadingEnglish.swift:37, 356-365",
                        law: violation.law
                    )
                }
                if let ew = spec.script.englishWriter, !ew.isTaught {
                    // Count stranger words actually excluded by Voice 5.1 (not leaked by Voice 5.1 itself).
                    let v51Set = Set(TakeLawChecker.canonicalTokens(spec.script.voice51Whole.text))
                    let excludedStrangerCount = truth.refusedStrangerWords.count { w in
                        let c = TakeLawChecker.canonicalTokens(w.text)
                        return !c.isEmpty && !c.allSatisfy(v51Set.contains)
                    }
                    // True D1: >= 4 excluded stranger words (or >= 3 beside an owner number/code) shortened below foreign=4.
                    let hasLongExcludedGap = excludedStrangerCount >= 4
                        || (excludedStrangerCount >= 3 && truth.ownerWords.contains(where: { $0.kind == .code || $0.kind == .year || $0.kind == .phone }))
                    if hasLongExcludedGap {
                        return CauseKey(
                            id: "D1_ENGLISH_GAP_SHORTENED_BY_NUMBERS",
                            title: "English writer leaks >=4-word stranger run around/with numbers past LeadingEnglish.cut",
                            location: "LeadingEnglish.swift:152-158, 369-428",
                            law: violation.law
                        )
                    }
                    return CauseKey(
                        id: "EN_UNTAUGHT_SHORT_STRANGER_RUN",
                        title: "Untaught English writer passes 1-3 refused stranger words under foreign=4 cutoff",
                        location: "LeadingEnglish.swift:37, 369-385",
                        law: violation.law
                    )
                }
                return CauseKey(
                    id: "EN_TAUGHT_STRANGER_LEAK",
                    title: "Taught English writer skips locked re-read and leaks short stranger tail",
                    location: "LeadingEnglishSource.swift:128-156, TaughtEnglish.swift:88-93, LeadingEnglish.swift:37",
                    law: violation.law
                )
            }

            // D2 (weak foreign digits via WholeNumbers) vs Russian quiet/filled/repaired stranger word leak
            if trace.russianLeadingCalls > 0 {
                if violation.tag == "refused_stranger_digits" {
                    return CauseKey(
                        id: "D2_RUSSIAN_WEAK_FOREIGN_DIGITS",
                        title: "Russian LeadingEar whole-number check borrows owner likeness or uses zero threshold",
                        location: "LeadingEar.swift:259-260, 267-299",
                        law: violation.law
                    )
                }
                if result.reports.contains(where: { $0.led == .quiet }) {
                    return CauseKey(
                        id: "RU_LEADING_QUIET_KEEPS_STRANGER",
                        title: "Russian LeadingEar quiet branch keeps Voice 5.1 text with stranger leak",
                        location: "LeadingEar.swift:260-262",
                        law: violation.law
                    )
                }
                return CauseKey(
                    id: "RU_LEADING_HOLE_OR_FILL_STRANGER_LEAK",
                    title: "Russian LeadingEar hole/fill check lets refused stranger word through (0.16s edge window)",
                    location: "LeadingEar.swift:256-259, 290-309, 448-453",
                    law: violation.law
                )
            }

            if trace.cleanerUsed {
                return CauseKey(
                    id: "CLEANER_STRANGER_LEAK",
                    title: "Voice cleaner reading leaks refused stranger words",
                    location: "DictationController.swift:2570-2582, VoiceCleaning.swift:109-126",
                    law: violation.law
                )
            }

            if trace.whisperVoiceCalls > 0 {
                return CauseKey(
                    id: "WHISPER_STRANGER_LEAK",
                    title: "Whisper mode path leaks refused stranger words",
                    location: "DictationController+SecondEar.swift:720-874, WhisperMode.swift:295-358",
                    law: violation.law
                )
            }

            if trace.cameraEyesCalls > 0 {
                return CauseKey(
                    id: "CAMERA_STRANGER_LEAK",
                    title: "Camera Eyes path leaks refused stranger words",
                    location: "EnglishEyesAnswer.swift:25-62, DictationController.swift:3615-3665",
                    law: violation.law
                )
            }

            return CauseKey(
                id: "LOCK_LEAK_\(violation.tag.uppercased())",
                title: "Refused stranger token survived into output (\(violation.tag))",
                location: "DictationController.swift:3205-3360",
                law: violation.law
            )

        case .criticalTokensPreservedAndOrdered, .agreedWordAppearsOnce, .allReadersRightProducesRightText:
            // D9: International phone "+" lost in English writer
            if violation.tag == "phone_plus_lost" || violation.tag == "all_right_phone_plus_lost" {
                if trace.englishWriterCalls > 0 {
                    return CauseKey(
                        id: "D9_ENGLISH_PHONE_PLUS_LOST",
                        title: "English writer drops leading '+' when replacing spoken international phone",
                        location: "LeadingEnglish.swift:464-467, 504-519",
                        law: violation.law
                    )
                }
            }

            // D7: Boundary cut deletes quantity word or echoes hyphenated suffix in long English take
            if truth.isLongTake && trace.englishWriterCalls > 0 {
                if result.trace.englishWriterReplies.contains(where: { $0 == nil }) {
                    return CauseKey(
                        id: "D6_ENGLISH_NIL_PIECE_DROPS_WORDS",
                        title: "Nil English writer piece creates number-only draft and drops neighbor words",
                        location: "LeadingEnglish.swift:152-187, 382-401",
                        law: violation.law
                    )
                }
                return CauseKey(
                    id: "D7_ENGLISH_CUT_BOUNDARY_NUMBER",
                    title: "English 30s piece cut deletes adjacent quantity or echoes hyphenated code tail",
                    location: "LeadingEnglish.swift:468-480",
                    law: violation.law
                )
            }

            // MixedEar drop / mismatch / duplication (check before Russian D4 so mixed boundary bugs stay grouped!)
            if truth.language == .mixed && trace.russianLeadingCalls > 0 {
                if violation.tag == "phone_plus_lost" || violation.tag == "all_right_phone_plus_lost" {
                    return CauseKey(
                        id: "MIXED_EAR_PHONE_PLUS_LOST",
                        title: "MixedEar drops leading '+' on international phone in English stretch",
                        location: "MixedEar.swift:190-248, DictationController+SecondEar.swift:600-620",
                        law: violation.law
                    )
                }
                if violation.tag == "agreed_word_duplicated" {
                    return CauseKey(
                        id: "MIXED_EAR_DUPLICATION",
                        title: "MixedEar duplicates word at language boundary",
                        location: "MixedEar.swift:160-210",
                        law: violation.law
                    )
                }
                return CauseKey(
                    id: "MIXED_EAR_WORD_LOSS_OR_CORRUPTION",
                    title: "MixedEar stretch cutting or unguarded English rewrite drops agreed words",
                    location: "MixedEar.swift:145-248, DictationController+SecondEar.swift:595-625",
                    law: violation.law
                )
            }

            // D4: Year/number duplicated or reordered due to timing shift
            if violation.tag == "agreed_word_duplicated" || violation.tag == "critical_token_reordered" {
                if trace.russianLeadingCalls > 0 {
                    return CauseKey(
                        id: "D4_TIMED_NUMBER_DUPLICATED_OR_MOVED",
                        title: "WholeNumbers.timed duplicates or moves a time-shifted number across a word",
                        location: "WholeNumbers.swift:58-87, 123-126, LeadingEar.swift:267-309",
                        law: violation.law
                    )
                }
                if trace.englishWriterCalls > 0 {
                    return CauseKey(
                        id: "D4_ENGLISH_NUMBER_DUPLICATED_OR_MOVED",
                        title: "LeadingEnglish.keepNumbers duplicates or moves a number across a word",
                        location: "WholeNumbers.swift:58-87, LeadingEnglish.swift:451-467",
                        law: violation.law
                    )
                }
            }

            // D3: Negation / "or" / "only" / "не" / "только" swallowed inside merged number span
            if violation.tag == "negation_dropped" || violation.tag == "logic_word_dropped" {
                if trace.russianLeadingCalls > 0 {
                    return CauseKey(
                        id: "D3_RUSSIAN_WHOLE_NUMBERS_EATS_WORD",
                        title: "WholeNumbers swallows negation or 'только'/'или' between or beside numbers",
                        location: "WholeNumbers.swift:57-87, 131-148, LeadingEar.swift:273-278",
                        law: violation.law
                    )
                }
                if trace.englishWriterCalls > 0 {
                    return CauseKey(
                        id: "D3_ENGLISH_WHOLE_NUMBERS_EATS_WORD",
                        title: "LeadingEnglish WholeNumbers swallows negation or 'or'/'only' between or beside numbers",
                        location: "WholeNumbers.swift:57-87, 131-148, LeadingEnglish.swift:451-467",
                        law: violation.law
                    )
                }
            }

            // Streamed / Overlapped joiner drop or mismatch
            if truth.isStreamed && spec.script.streamsUnbroken {
                return CauseKey(
                    id: "OVERLAPPED_JOINER_SEAM_ERROR",
                    title: "OverlappedTranscriptJoiner loses or alters words at valley seam",
                    location: "OverlappedTranscriptJoiner.swift:155-235",
                    law: violation.law
                )
            }

            // Whisper mode mismatch
            if trace.whisperVoiceCalls > 0 {
                return CauseKey(
                    id: "WHISPER_MODE_TEXT_ERROR",
                    title: "WhisperMode decision drops or alters words",
                    location: "WhisperMode.swift:295-358, DictationController+SecondEar.swift:720-780",
                    law: violation.law
                )
            }

            // Camera / Eyes mismatch
            if trace.cameraEyesCalls > 0 {
                return CauseKey(
                    id: "CAMERA_EYES_TEXT_ERROR",
                    title: "Camera Eyes / lips path drops or alters words",
                    location: "EnglishEyesAnswer.swift:25-62, DictationController.swift:3615-3675",
                    law: violation.law
                )
            }

            // General English writer vs Russian LeadingEar vs Pipeline
            if trace.englishWriterCalls > 0 {
                return CauseKey(
                    id: "EN_WRITER_\(violation.tag.uppercased())",
                    title: "LeadingEnglish writer alters or drops agreed/critical token (\(violation.tag))",
                    location: "LeadingEnglish.swift:152-187, 451-480, WholeNumbers.swift:48-87",
                    law: violation.law
                )
            }
            if trace.russianLeadingCalls > 0 {
                return CauseKey(
                    id: "RU_LEADING_\(violation.tag.uppercased())",
                    title: "LeadingEar alters or drops agreed/critical token (\(violation.tag))",
                    location: "LeadingEar.swift:240-315, WholeNumbers.swift:48-87",
                    law: violation.law
                )
            }
            return CauseKey(
                id: "PIPELINE_\(violation.tag.uppercased())",
                title: "Pipeline or controller alters or drops token (\(violation.tag))",
                location: "TextPipeline.swift:225-395, DictationController.swift:3390-3900",
                law: violation.law
            )

        case .noSpuriousDuplication:
            if violation.tag == "code_suffix_echo" && truth.isLongTake && trace.englishWriterCalls > 0 {
                return CauseKey(
                    id: "D7_HYPHENATED_CODE_SUFFIX_ECHO",
                    title: "LeadingEnglish boundary cut leaves spoken suffix echo after hyphenated code",
                    location: "LeadingEnglish.swift:468-480",
                    law: violation.law
                )
            }
            if (violation.tag == "duplicate_number" || violation.tag == "duplicate_number_nonadjacent")
                && trace.russianLeadingCalls > 0 {
                return CauseKey(
                    id: "D4_TIMED_NUMBER_DUPLICATED_OR_MOVED",
                    title: "WholeNumbers.timed duplicates or moves a time-shifted number across a word",
                    location: "WholeNumbers.swift:58-87, 123-126, LeadingEar.swift:267-309",
                    law: violation.law
                )
            }
            if (violation.tag == "duplicate_number" || violation.tag == "duplicate_number_nonadjacent")
                && trace.englishWriterCalls > 0 {
                return CauseKey(
                    id: "D4_ENGLISH_NUMBER_DUPLICATED_OR_MOVED",
                    title: "LeadingEnglish.keepNumbers duplicates or moves a number across a word",
                    location: "WholeNumbers.swift:58-87, LeadingEnglish.swift:451-467",
                    law: violation.law
                )
            }
            if truth.isStreamed && spec.script.streamsUnbroken {
                return CauseKey(
                    id: "OVERLAPPED_JOINER_DUPLICATION",
                    title: "OverlappedTranscriptJoiner duplicates word across valley seam",
                    location: "OverlappedTranscriptJoiner.swift:155-235",
                    law: violation.law
                )
            }
            if truth.language == .mixed && trace.russianLeadingCalls > 0 {
                return CauseKey(
                    id: "MIXED_EAR_DUPLICATION",
                    title: "MixedEar duplicates word at language boundary",
                    location: "MixedEar.swift:160-210",
                    law: violation.law
                )
            }
            return CauseKey(
                id: "DUPLICATION_\(violation.tag.uppercased())",
                title: "Spurious duplication (\(violation.tag))",
                location: trace.russianLeadingCalls > 0 ? "LeadingEar.swift:267-315" : (trace.englishWriterCalls > 0 ? "LeadingEnglish.swift:152-190" : "DictationController.swift"),
                law: violation.law
            )

        case .insertedMatchesHistory:
            return CauseKey(
                id: "PASTE_HISTORY_DIVERGENCE",
                title: "Inserted text and History callback text diverged",
                location: "DictationController.swift:3850-4300",
                law: violation.law
            )

        case .silentHelpersMatchVoice51:
            if trace.englishWriterCalls > 0 {
                return CauseKey(
                    id: "D6_ENGLISH_NIL_PIECE_DROPS_WORDS",
                    title: "Nil English writer piece creates number-only draft and drops neighbor words",
                    location: "LeadingEnglish.swift:152-187, 382-401, LeadingEnglishSource.swift:1050-1066",
                    law: violation.law
                )
            }
            if trace.russianLeadingCalls > 0 {
                return CauseKey(
                    id: "SILENT_RUSSIAN_HELPER_ALTERS_V51",
                    title: "Silent Russian helper alters Voice 5.1 text",
                    location: "LeadingEar.swift:235-258, DictationController+SecondEar.swift:380-450",
                    law: violation.law
                )
            }
            return CauseKey(
                id: "SILENT_HELPER_ALTERS_V51",
                title: "Silent helper alters Voice 5.1 text",
                location: "DictationController+SecondEar.swift:100-235",
                law: violation.law
            )

        case .wordOrderMatchesTimes:
            if trace.russianLeadingCalls > 0 {
                return CauseKey(
                    id: "D4_RUSSIAN_WORD_TIME_INVERSION",
                    title: "LeadingEar / WholeNumbers outputs words out of time order",
                    location: "WholeNumbers.swift:58-87, LeadingEar.swift:267-309",
                    law: violation.law
                )
            }
            if trace.englishWriterCalls > 0 {
                return CauseKey(
                    id: "EN_WRITER_WORD_TIME_INVERSION",
                    title: "LeadingEnglish outputs words out of time order",
                    location: "LeadingEnglish.swift:451-555",
                    law: violation.law
                )
            }
            if truth.isStreamed && spec.script.streamsUnbroken {
                return CauseKey(
                    id: "OVERLAPPED_JOINER_TIME_INVERSION",
                    title: "OverlappedTranscriptJoiner outputs words out of time order",
                    location: "OverlappedTranscriptJoiner.swift:155-235",
                    law: violation.law
                )
            }
            return CauseKey(
                id: "ORDER_TIME_INVERSION_\(violation.tag.uppercased())",
                title: "Word order disagrees with timestamps (\(violation.tag))",
                location: "DictationController+SecondEar.swift",
                law: violation.law
            )
        }
    }
}
