//! LeadingPartsTests.swift, with text and synthetic timings only.
use ramble_text::leading_ear::{HeardWord, Reason};
use ramble_text::leading_parts::{write, Part};
use std::collections::BTreeSet;

fn words(text: &str, start: f64, step: f64, width: f64) -> Vec<HeardWord> {
    text.split_whitespace()
        .enumerate()
        .map(|(i, t)| {
            let at = start + i as f64 * step;
            HeardWord {
                text: t.to_owned(),
                start: at,
                end: at + width,
                certainty: Some(0.9),
            }
        })
        .collect()
}
fn say(text: &str, at: f64) -> Vec<HeardWord> {
    words(text, at, 0.5, 0.4)
}
fn part(start: usize, words: Vec<HeardWord>) -> Part {
    Part {
        range: start * 16000..(start + 20) * 16000,
        pieces: vec![words],
        lock: [0.6, 0.6, -0.5, 1.].repeat(250),
    }
}

#[test]
fn a_late_rest_keeps_the_settled_prefix_and_the_first_readers_tail() {
    let first = [say("мы идем на высадку", 0.), say("потом на вакзал", 20.)].concat();
    let parts = [part(0, say("мы идём на выставку", 0.))];
    let out = write(&parts, &first, &BTreeSet::new()).unwrap();
    assert_eq!(out.reason, Reason::Led);
    assert_eq!(out.text, "мы идём на выставку потом на вакзал");
    assert_eq!(out.words[4].start, 20.);
    assert!(write(&[], &first, &BTreeSet::new()).is_none());
}

#[test]
fn a_missing_middle_never_erases_words_or_changes_their_clock() {
    let first = [
        say("мы идем на высадку", 0.),
        say("потом на вакзал", 20.),
        say("и дамой", 40.),
    ]
    .concat();
    let parts = [
        part(0, say("мы идём на выставку", 0.)),
        part(40, say("и домой", 0.)),
    ];
    let out = write(&parts, &first, &BTreeSet::new()).unwrap();
    assert_eq!(out.text, "мы идём на выставку потом на вакзал и домой");
    assert_eq!(out.words[7].start, 40.);
}

#[test]
fn repeated_words_are_paired_in_order_and_an_ambiguous_cut_uses_voice() {
    for (left, right, initial, expected) in [
        ("да да", "да да", "там", "да да"),
        ("да да", "да", "да вот", "да вот"),
    ] {
        let say = |text: &str, t: f64| words(text, t - 0.055, 0.22, 0.11);
        let first = [say("начало", 17.5), say(initial, 18.8), say("конец", 20.5)].concat();
        let parts = [
            part(0, [say("начало", 17.5), say(left, 18.8)].concat()),
            part(20, [say(right, -1.09), say("конец", 0.5)].concat()),
        ];
        let out = write(&parts, &first, &BTreeSet::new()).unwrap();
        assert_eq!(out.text, format!("начало {expected} конец"));
    }
}

#[test]
fn a_whole_run_of_strangers_is_a_decision_not_a_timeout() {
    let first = say("не я говорю", 0.);
    let mut other = part(0, vec![]);
    other.lock = [0., 0., -0.5, 1.].repeat(250);
    let out = write(&[other], &first, &BTreeSet::new()).unwrap();
    assert_eq!(out.reason, Reason::Stranger);
    assert!(out.words.is_empty());
}
