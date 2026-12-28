//! Mac v140 text-rule tests ported directly from Swift tests in
//! `Packages/DictationCore/Tests/DictationCoreTests/`:
//! - `TaughtEnglishTests.swift` (`TaughtEnglish` + `LeadingEnglish.take(..., isTaught:)`)
//! - `LeadingEnglishTests.swift` (`testWordsBeforeACutAreNotLost` — `owed`/`pay`)
//! - `MixedEarTests.swift` (`testBorrowedWordsAreNoSecondLanguage` — `MixedEar.isMixed`)

use std::collections::BTreeSet;

use ramble_text::leading_ear::HeardWord;
use ramble_text::leading_english::{
    self, is_mixed_ru_en, taught_is_near, taught_is_somebody_elses, taught_likeness, Border,
    LeadingEnglish,
};

fn words(text: &str) -> Vec<HeardWord> {
    text.split_whitespace()
        .enumerate()
        .map(|(i, w)| HeardWord {
            text: w.to_string(),
            start: i as f64 * 0.4,
            end: i as f64 * 0.4 + 0.3,
            certainty: Some(0.5),
        })
        .collect()
}

/// Three steps with a voice, and one without, repeated `times` times
/// (`TaughtEnglishTests.voice(_:voiced:times:)`).
fn voice(likeness: f32, voiced: f32, times: usize) -> Vec<f32> {
    (0..times)
        .flat_map(|_| {
            [
                likeness - 0.1,
                likeness + 0.1,
                0.0,
                voiced,
                likeness,
                likeness,
                0.0,
                2.0 * voiced,
                1.0,
                1.0,
                0.0,
                0.0,
                likeness,
                likeness,
                0.0,
                voiced,
            ]
        })
        .collect()
}

// MARK: - TaughtEnglishTests

#[test]
fn taught_english_is_near_matches_swift() {
    let five = ["One", "two,", "three", "four", "–", "five."];
    assert!(taught_is_near("one two six seven eight", &five));
    assert!(!taught_is_near("one six seven eight nine", &five));
    assert!(!taught_is_near(
        "one two three four five a b c d e f g h",
        &five
    ));
    assert!(taught_is_near("anything", &["–"]));
    assert!(!taught_is_near(" … ", &five));
    assert!(taught_is_near("cafe\u{301} it's", &["Caf\u{e9}", "its"]));
}

#[test]
fn taught_english_voice_likeness_and_stranger_detection_match_swift() {
    let l = taught_likeness(&voice(0.5, 1.0, 5)).expect("voiced steps");
    assert!((l - 0.5).abs() < 1e-6);
    assert!(taught_likeness(&voice(0.5, 0.0, 5)).is_none());
    assert!(taught_likeness(&[]).is_none());

    assert!(taught_is_somebody_elses("", &voice(0.29, 1.0, 5)));
    assert!(!taught_is_somebody_elses(" . ", &voice(0.31, 1.0, 5)));
    assert!(!taught_is_somebody_elses("yes", &voice(0.1, 1.0, 5)));
    assert!(!taught_is_somebody_elses("", &voice(0.1, 0.0, 5)));
    assert!(!taught_is_somebody_elses("", &voice(0.1, 1.0, 4)));
}

#[test]
fn taught_english_words_stand_as_is_and_far_text_falls_back_to_guards() {
    let printer = "we should call the printer tomorrow and ask about the paper";
    let run = |second: Option<&str>, is_taught: bool| -> Option<String> {
        let mut writer = LeadingEnglish::new(words(printer), 6.0);
        assert!(writer.piece().is_some());
        writer.take_with_taught(second, true, is_taught, Border::Open);
        writer.outcome(&BTreeSet::new()).map(|o| o.text)
    };

    let more =
        "We should call the printer tomorrow, and ask about the paper and also the blue folders.";
    assert_eq!(run(Some(more), true).as_deref(), Some(more));
    assert_eq!(
        run(Some(more), false).as_deref(),
        Some("We should call the printer tomorrow, and ask about the paper.")
    );

    let less = "We should call the paper.";
    assert_eq!(run(Some(less), true).as_deref(), Some(less));
    assert_eq!(run(Some(less), false), None);

    let other = "Has anybody seen where the bus to the station stops on a Sunday?";
    assert_eq!(run(Some(other), true), None);
    assert_eq!(run(Some(""), true), None);
    assert_eq!(run(None, true), None);
}

// MARK: - LeadingEnglishTests.testWordsBeforeACutAreNotLost (v140 owed/pay)

#[test]
fn words_before_a_cut_are_not_lost() {
    let spoken = "so we should call the printer tomorrow because the paper is gone but i am going to ask the office for the key to the cellar and then bring two lamps up";
    let w = words(spoken);
    let second: Vec<&str> = spoken.split_whitespace().collect();

    for behind in [Some(Border::Cut), None] {
        let mut writer = LeadingEnglish::new(w.clone(), w.last().unwrap().end);
        assert_eq!(writer.piece_until(6.4), Some(0..16));
        writer.take(Some(&second[..12].join(" ")), false, Border::Cut);
        if let Some(ending) = behind {
            // The next one was read behind the cut, too: owed words [12..16] must be paid back.
            assert_eq!(writer.piece_until(10.4), Some(12..26));
            writer.take(Some(&second[16..26].join(" ")), false, ending);
        }
        while let Some(piece) = writer.piece() {
            let expected_start = if behind.is_none() { 12 } else { 26 };
            assert_eq!(piece.words, expected_start..w.len());
            writer.take(Some(&second[piece.words].join(" ")), false, Border::Open);
        }
        let outcome = writer.outcome(&BTreeSet::new()).expect("outcome");
        assert_eq!(outcome.text, spoken);
    }
}

// MARK: - MixedEarTests.testBorrowedWordsAreNoSecondLanguage

#[test]
fn mixed_ru_en_detection_matches_swift() {
    assert!(!is_mixed_ru_en(&words("мы купим билеты")));
    assert!(!is_mixed_ru_en(&words("we will buy the tickets")));
    assert!(!is_mixed_ru_en(&words("открой pull request и посмотри")));
    assert!(!is_mixed_ru_en(&words(
        "we will buy билеты tomorrow morning"
    )));
    assert!(is_mixed_ru_en(&words(
        "мы купим билеты and then we go home"
    )));
    assert!(is_mixed_ru_en(&words("we go home а потом купим билеты")));
    assert!(!is_mixed_ru_en(&[]));
    // Keep unused import check clean while verifying module re-export
    let _ = leading_english::HOLE;
}
