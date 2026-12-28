//! Mac v140 chain rule tests ported directly from the Swift tests in
//! `Packages/DictationCore/Tests/DictationCoreTests/`:
//! - `EncoderHintsControllerTests.swift` (camera + helper order & guards)
//! - `LeadingEarTakeTests.swift` (Russian <= 30 s leads, > 30 s is 5.1's at once)
//! - `WhisperedTakeTests.swift` (whispers keep 120 s & 2500 ms patience)
//! - `VoiceCleanerControllerTests.swift` (NO half-cleaned sound for Russian LeadingEar or whispers)
//! - `LeadingEnglishTakeTests.swift` (English > 30 s: 5.1 skips cleaned re-read & person waits once)
//! - `EnglishWritingTests.swift` (`hearAhead` for <= 20 s even when early has begun)
//! - `TaughtEnglishTests.swift` (stranger suppression vs camera)

use ramble_core::chain::{
    choose_writer, choose_writer_with_camera, english_deadline_for_take_ms, english_deadline_ms,
    is_whisper_eligible, may_lead_russian, may_suppress_as_somebody_else,
    russian_leading_uses_half_cleaned, should_cancel_cleaner_when_english_written,
    should_hear_ahead, should_run_cleaner_for_take, whisper_deadline_ms, CleanerRefusal,
    CleanerTakeCheck, EnglishWritingState, FirstSnapshot, SettleAction, WhoWrites,
    ENGLISH_PATIENCE_MS, LEADING_EAR_LONGEST_SAMPLES, LONGEST_WHISPER_SAMPLES, SAMPLE_RATE,
    SECOND_EAR_LONGEST_SAMPLES, WHISPER_PATIENCE_MS,
};

fn snap(words: &[&str], locked: bool, english: bool) -> FirstSnapshot {
    FirstSnapshot {
        words: words.iter().map(|s| (*s).to_string()).collect(),
        used_speaker_conditioning: locked,
        is_english: english,
    }
}

// MARK: - 2(a): Camera + helper order and guards (EncoderHintsControllerTests)

/// Mirrors `EncoderHintsControllerTests.testTheSecondOneIsHeldAgainstTheLipsWords`
/// and `testTheSecondOneHasItsChanceFirst`:
/// Even after `begin(..., is_final: true)` settled the plain words, `settle_from_lips`
/// overrides the settled snapshot so the helper's text is held against the lips' words.
/// Without a camera (`is_from_lips = false`), the form is identical to before.
#[test]
fn camera_lips_settle_overrides_and_guards_helper_while_without_camera_stays_identical() {
    // 1. Without a camera: once settled by `begin(is_final: true)`, `settle` is ignored.
    let mut no_cam = EnglishWritingState::new();
    let plain = snap(
        &["has", "anybody", "seen", "where", "the", "bus", "stops"],
        true,
        true,
    );
    let lips_words = snap(
        &["we", "should", "call", "the", "printer", "tomorrow"],
        true,
        true,
    );
    assert_eq!(
        no_cam.begin(plain.clone(), true),
        SettleAction::StartReading
    );
    no_cam.mark_read(no_cam.generation(), true);
    assert!(no_cam.is_accepted());
    assert_eq!(no_cam.settle(lips_words.clone()), SettleAction::Ignore);
    assert!(no_cam.is_accepted());
    assert_eq!(no_cam.active_snapshot(), Some(&plain));

    // 2. With a camera: `settle_with_source(..., true)` overrides settled plain words
    //    and invalidates the previous reading until re-validated against lips' words.
    let mut with_cam = EnglishWritingState::new();
    assert_eq!(
        with_cam.begin(plain.clone(), true),
        SettleAction::StartReading
    );
    let gen1 = with_cam.generation();
    with_cam.mark_read(gen1, true);
    assert!(with_cam.is_accepted());

    assert_eq!(
        with_cam.settle_with_source(lips_words.clone(), true),
        SettleAction::RevalidateAgainstLast
    );
    assert!(!with_cam.is_accepted());
    assert_eq!(with_cam.active_snapshot(), Some(&lips_words));
    // Stale completion against plain words is ignored.
    with_cam.mark_read(gen1, true);
    assert!(!with_cam.is_accepted());
    // Re-validation against lips' words succeeds -> helper comes first!
    with_cam.mark_read(with_cam.generation(), true);
    assert!(with_cam.is_accepted());
    assert!(with_cam.finish(100, 350).is_ok());

    // 3. `settle_with_source(..., true)` arriving BEFORE `begin(..., is_final: true)`
    //    still keeps the lips' words (unlike non-lips `settle`, where `is_final: true` uses `first`).
    let mut pre_lips = EnglishWritingState::new();
    assert_eq!(
        pre_lips.settle_with_source(lips_words.clone(), true),
        SettleAction::RememberedLast
    );
    assert_eq!(
        pre_lips.begin(plain.clone(), true),
        SettleAction::StartReading
    );
    assert_eq!(pre_lips.active_snapshot(), Some(&lips_words));

    // Contrast without camera: `settle` before `begin(..., is_final: true)` keeps `plain`.
    let mut pre_no_cam = EnglishWritingState::new();
    assert_eq!(
        pre_no_cam.settle(lips_words.clone()),
        SettleAction::RememberedLast
    );
    assert_eq!(
        pre_no_cam.begin(plain.clone(), true),
        SettleAction::StartReading
    );
    assert_eq!(pre_no_cam.active_snapshot(), Some(&plain));
}

/// Mirrors `DictationController+SecondEar.swift:87-98`, `LeadingEnglishSource.swift:514`,
/// and `DictationController.swift:2789`:
/// - With a camera (`has_lips = true`), the English helper comes FIRST when accepted;
///   when refused, lips' cleaned reading stands (NO fallback to `SecondEarRespell`).
/// - Nobody overrules what the mouth was seen saying (`may_suppress_as_somebody_else` is false).
/// - With camera hints, cleaner/lips reading is NOT cancelled when English helper finishes early.
/// - Without a camera (`has_lips = false`), every single decision keeps the exact prior form.
#[test]
fn camera_writer_routing_and_guards_keep_no_camera_form_identical() {
    // Without camera: exact same priority as `choose_writer`.
    for le in [false, true] {
        for se in [false, true] {
            for cl in [false, true] {
                assert_eq!(
                    choose_writer_with_camera(le, se, cl, false),
                    choose_writer(le, se, cl),
                    "without camera must match choose_writer({le}, {se}, {cl})"
                );
            }
        }
    }

    // With camera: helper comes first when accepted; otherwise lips' cleaned reading stands
    // (never falls through to SecondEarRespell or PlainFirst).
    assert_eq!(
        choose_writer_with_camera(true, true, true, true),
        WhoWrites::LeadingEnglish
    );
    assert_eq!(
        choose_writer_with_camera(false, true, true, true),
        WhoWrites::CleanedFirst
    );
    assert_eq!(
        choose_writer_with_camera(false, false, true, true),
        WhoWrites::CleanedFirst
    );

    // Stranger suppression from TaughtEnglish is blocked when lips saw the mouth speak.
    assert!(may_suppress_as_somebody_else(true, false));
    assert!(!may_suppress_as_somebody_else(true, true));
    assert!(!may_suppress_as_somebody_else(false, false));

    // Cleaner cancellation when English helper already wrote: allowed without camera, blocked with camera.
    assert!(should_cancel_cleaner_when_english_written(false));
    assert!(!should_cancel_cleaner_when_english_written(true));

    // `should_run_cleaner_for_take` with camera hints does NOT skip cleaner even when `english_written_soon` is true.
    let base = CleanerTakeCheck {
        has_plain_text: true,
        has_camera_hints: false,
        whisper_recovered: false,
        owner_valid: true,
        russian_helper_may_lead: false,
        is_whispered: false,
        has_english_writing: true,
        is_english: true,
        sample_count: 8 * SAMPLE_RATE,
        english_written_soon: true,
    };
    assert_eq!(
        should_run_cleaner_for_take(base),
        Err(CleanerRefusal::AlreadyWrittenByEnglish)
    );
    let mut with_cam = base;
    with_cam.has_camera_hints = true;
    assert_eq!(should_run_cleaner_for_take(with_cam), Ok(()));
    // Empty plain text is allowed into cleaner ONLY with camera hints.
    let mut empty_plain = base;
    empty_plain.has_plain_text = false;
    empty_plain.english_written_soon = false;
    assert_eq!(
        should_run_cleaner_for_take(empty_plain),
        Err(CleanerRefusal::EmptyPlainText)
    );
    empty_plain.has_camera_hints = true;
    assert_eq!(should_run_cleaner_for_take(empty_plain), Ok(()));
}

// MARK: - 2(b): Russian <= 30 s leads, > 30 s is 5.1's at once, whispers keep 120 s, NO half-cleaned sound

/// Mirrors `LeadingEarTakeTests.testATakeOfHalfAMinuteIsLed`,
/// `testInALongTakeNobodyIsAsked`, and `testEveryOtherTakeIsWrittenAsWithoutALesson`.
#[test]
fn russian_helper_leads_up_to_30s_and_longer_is_first_recognizers_at_once() {
    assert_eq!(LEADING_EAR_LONGEST_SAMPLES, 30 * SAMPLE_RATE);
    assert_eq!(LEADING_EAR_LONGEST_SAMPLES, SECOND_EAR_LONGEST_SAMPLES);

    // 5 s, 29 s, exact 30 s: leads when locked, Russian, and eligible words.
    assert!(may_lead_russian(true, true, true, 5 * SAMPLE_RATE, true));
    assert!(may_lead_russian(true, true, true, 29 * SAMPLE_RATE, true));
    assert!(may_lead_russian(true, true, true, 30 * SAMPLE_RATE, true));

    // Over 30 s (30 s + 1 sample, 31 s, 60 s): Voice 5.1's at once.
    assert!(!may_lead_russian(
        true,
        true,
        true,
        30 * SAMPLE_RATE + 1,
        true
    ));
    assert!(!may_lead_russian(true, true, true, 31 * SAMPLE_RATE, true));
    assert!(!may_lead_russian(true, true, true, 60 * SAMPLE_RATE, true));

    // Unlocked, missing leading ear, non-Russian, or neither LeadingEar.isFor nor MixedEar.isMixed.
    assert!(!may_lead_russian(false, true, true, 5 * SAMPLE_RATE, true));
    assert!(!may_lead_russian(true, false, true, 5 * SAMPLE_RATE, true));
    assert!(!may_lead_russian(true, true, false, 5 * SAMPLE_RATE, true));
    assert!(!may_lead_russian(true, true, true, 5 * SAMPLE_RATE, false));
}

/// Mirrors `WhisperedTakeTests.testAWhisperOfAMinuteIsStillTheSecondOnes`
/// and `testAWhisperIsWaitedForLongerThanAnOrdinaryTake`.
#[test]
fn whispers_keep_120s_and_2500ms_patience() {
    assert_eq!(LONGEST_WHISPER_SAMPLES, 120 * SAMPLE_RATE);
    assert_eq!(WHISPER_PATIENCE_MS, 2_500);

    assert!(is_whisper_eligible(5 * SAMPLE_RATE));
    assert!(is_whisper_eligible(30 * SAMPLE_RATE));
    assert!(is_whisper_eligible(60 * SAMPLE_RATE));
    assert!(is_whisper_eligible(120 * SAMPLE_RATE));
    assert!(!is_whisper_eligible(120 * SAMPLE_RATE + 1));

    // Ordinary limit for 2 s is 780 ms, but whisper patience extends deadline to 2500 ms.
    assert_eq!(whisper_deadline_ms(1_000, 2 * SAMPLE_RATE), 3_500);
    // 60 s whisper caps limit lookup at 30 s (1900 ms) and still gets at least 2500 ms.
    assert_eq!(whisper_deadline_ms(1_000, 60 * SAMPLE_RATE), 3_500);
}

/// Mirrors `VoiceCleanerControllerTests.testATakeTheSecondEarLeadsIsReadAsRecorded`
/// and `testAWhisperedTakeIsNotCleaned`: NO half-cleaned sound for Russian LeadingEar or whispers.
#[test]
fn no_half_cleaned_sound_for_russian_leading_ear_or_whispers() {
    assert!(!russian_leading_uses_half_cleaned());

    let ru_lead = CleanerTakeCheck {
        has_plain_text: true,
        has_camera_hints: false,
        whisper_recovered: false,
        owner_valid: true,
        russian_helper_may_lead: true,
        is_whispered: false,
        has_english_writing: false,
        is_english: false,
        sample_count: 10 * SAMPLE_RATE,
        english_written_soon: false,
    };
    assert_eq!(
        should_run_cleaner_for_take(ru_lead),
        Err(CleanerRefusal::RussianHelperLeads)
    );

    let mut whisper = ru_lead;
    whisper.russian_helper_may_lead = false;
    whisper.is_whispered = true;
    assert_eq!(
        should_run_cleaner_for_take(whisper),
        Err(CleanerRefusal::WhisperMode)
    );

    // Ordinary spoken Russian without leading ear still runs cleaner as before.
    let mut ordinary_ru = ru_lead;
    ordinary_ru.russian_helper_may_lead = false;
    assert_eq!(should_run_cleaner_for_take(ordinary_ru), Ok(()));
}

// MARK: - 2(c): English over 30 s: 5.1 skips cleaned re-read & person waits once

/// Mirrors `LeadingEnglishTakeTests.testALongTakeIsNotReadOnceMoreByTheFirstOne`.
#[test]
fn english_over_30s_skips_first_recognizer_cleaned_reread() {
    let base = CleanerTakeCheck {
        has_plain_text: true,
        has_camera_hints: false,
        whisper_recovered: false,
        owner_valid: true,
        russian_helper_may_lead: false,
        is_whispered: false,
        has_english_writing: true,
        is_english: true,
        sample_count: 30 * SAMPLE_RATE,
        english_written_soon: false,
    };
    // Exact 30 s still allows cleaner re-read if helper hasn't finished yet.
    assert_eq!(should_run_cleaner_for_take(base), Ok(()));

    // Over 30 s (30 s + 1 sample, 60 s, 88 s): Voice 5.1 does NOT read the cleaned take a second time.
    let mut over_30 = base;
    over_30.sample_count = 30 * SAMPLE_RATE + 1;
    assert_eq!(
        should_run_cleaner_for_take(over_30),
        Err(CleanerRefusal::LongEnglishTake)
    );

    let mut take_88s = base;
    take_88s.sample_count = 88 * SAMPLE_RATE;
    assert_eq!(
        should_run_cleaner_for_take(take_88s),
        Err(CleanerRefusal::LongEnglishTake)
    );

    // Non-English over 30 s (or without English writing active) is not blocked by LongEnglishTake.
    let mut non_en = take_88s;
    non_en.is_english = false;
    assert_eq!(should_run_cleaner_for_take(non_en), Ok(()));
}

/// Mirrors `LeadingEnglishTakeTests.testOfALongTakeAPersonWaitsOnce`.
#[test]
fn english_over_30s_waits_once_for_helper() {
    // 88 s take, patience = 3000 ms, waiting started at t=1000 before `hasBegun()`,
    // voice look took 2000 ms so `hearAgain` is called at `asked = 3000`.
    // Total deadline must be 1000 + 3000 = 4000 (only 1000 ms left), NOT 3000 + 3000 = 6000!
    assert_eq!(
        english_deadline_for_take_ms(3_000, Some(1_000), 88 * SAMPLE_RATE, 3_000, None),
        4_000
    );
    // Exact boundary: 30 s + 1 sample anchors to `waiting_since_ms`.
    assert_eq!(
        english_deadline_for_take_ms(
            1_200,
            Some(1_000),
            30 * SAMPLE_RATE + 1,
            ENGLISH_PATIENCE_MS,
            None
        ),
        1_350
    );
    // Short/medium take (<= 30 s) anchors to `asked_ms`, matching `english_deadline_ms`.
    assert_eq!(
        english_deadline_for_take_ms(
            1_200,
            Some(1_000),
            30 * SAMPLE_RATE,
            ENGLISH_PATIENCE_MS,
            None
        ),
        english_deadline_ms(1_200, ENGLISH_PATIENCE_MS, None)
    );
    // Still bounded by cleaner deadline when one exists.
    assert_eq!(
        english_deadline_for_take_ms(3_000, Some(1_000), 60 * SAMPLE_RATE, 3_000, Some(2_300)),
        2_300
    );
}

/// Mirrors `EnglishWritingTests.testItHearsAheadWhatItReadsInOnePiece` (v140 change):
/// Takes <= 20 s (`readsWhole`) pre-encode even when `EarlyEnglish` has begun.
#[test]
fn hear_ahead_runs_for_reads_whole_even_when_early_begun() {
    assert!(should_hear_ahead(8 * SAMPLE_RATE, false, true));
    assert!(should_hear_ahead(8 * SAMPLE_RATE, true, true));
    assert!(should_hear_ahead(20 * SAMPLE_RATE, true, true));
    assert!(should_hear_ahead(24 * SAMPLE_RATE, false, true));
    assert!(!should_hear_ahead(24 * SAMPLE_RATE, true, true));
    assert!(!should_hear_ahead(31 * SAMPLE_RATE, false, true));
    assert!(!should_hear_ahead(8 * SAMPLE_RATE, false, false));
}

/// Mirrors `TaughtEnglishTests.testWhereItHearsNobodyTheVoiceDecides` for state transitions.
#[test]
fn english_writing_state_tracks_taught_somebody_elses() {
    let mut st = EnglishWritingState::new();
    st.begin(
        snap(&["we", "should", "call", "the", "printer"], true, true),
        true,
    );
    let gen = st.generation();
    st.mark_somebody_elses(gen);
    assert!(st.is_accepted());
    assert!(st.is_somebody_elses());
    assert!(st.finish(100, 350).is_ok());
}
