//! Source cases from LeadingEnglish, EarlyEnglish and TaughtEnglish in DictationCore.
use ramble_text::leading_ear::HeardWord;
use ramble_text::leading_english::{Border, LeadingEnglish};

fn word(text: &str, start: f64, end: f64) -> HeardWord {
    HeardWord {
        text: text.into(),
        start,
        end,
        certainty: None,
    }
}

#[test]
fn last_quiet_word_must_end_inside_the_pause() {
    let mut writer = LeadingEnglish::new(vec![word("quiet", 0., 0.4), word("end", 1., 1.4)], 1.8);
    assert_eq!(writer.piece_until(1.39), None);
    assert!(writer.is_untouched());
    assert_eq!(writer.piece_until(1.4), Some(0..2));
}

#[test]
fn extra_token_between_overlapping_words_has_zero_time_at_the_right_boundary() {
    let mut writer = LeadingEnglish::new(
        vec![
            word("we", 0., 0.6),
            word("know", 0.4, 0.8),
            word("why", 0.9, 1.1),
        ],
        1.2,
    );
    writer.piece().unwrap();
    writer.take(Some("we both know why"), false, Border::Open);
    let result = writer.outcome(&Default::default()).unwrap();
    let added = &result.words[1];
    assert_eq!(added.text, "both");
    assert_eq!((added.start, added.end), (0.4, 0.4));
}

#[test]
fn the_loudest_fifth_uses_float_boundaries_and_only_a_whole_take_can_retry() {
    use ramble_text::leading_english::{
        english_lesson, nearer_to_first, reconsider, EnglishLesson::*,
    };
    let rows = |level| [0., level, 0., 1.].repeat(19);
    assert_eq!(english_lesson(&rows(0.2), true), Locked);
    assert_eq!(english_lesson(&rows(0.45), true), Unsure);
    assert_eq!(english_lesson(&rows(0.46), true), Free);
    assert_eq!(english_lesson(&rows(0.1), false), Free);
    assert_eq!(english_lesson(&rows(0.1)[..72], true), Free);
    let mut mixed = rows(0.6);
    for row in mixed.chunks_exact_mut(4).take(4) {
        row[1] = 0.1;
        row[2] = 1.;
    }
    assert_eq!(english_lesson(&mixed, true), Locked);
    assert!(ramble_text::leading_ear::is_drowned_out(&mixed));
    assert!(!ramble_text::leading_ear::is_drowned_out(&[]));
    assert!(ramble_text::leading_ear::is_person(0.5));
    assert!(reconsider(Unsure, 192_000, "Which one?", "we know"));
    assert!(!reconsider(Unsure, 192_001, "Which one?", "we know"));
    assert!(!reconsider(Unsure, 192_000, "Which one?", "which ONE"));
    assert!(nearer_to_first("which one", "we know", "Which one?"));
    assert!(!nearer_to_first(
        "one two three four five",
        "one two three four six",
        "one two three four five"
    ));
}

#[test]
fn a_symbol_counts_as_speech_but_dots_do_not() {
    use ramble_text::leading_english::{has_spoken_content, runaway};
    assert!(has_spoken_content(" + "));
    assert!(has_spoken_content("я"));
    assert!(!has_spoken_content(" … — ! "));
    assert!(!runaway("one two", 4_000));
    assert!(runaway("one two", 3_999));
}
