//! From sound to the finished text: does a word that somebody taught arrive?
//!
//! The recognizer writes "клод", the engine respells English words the way people
//! type them, and the person's dictionary makes "Claude" of "клод". It can only do
//! that where the engine has left "клод" alone.
//!
//! No model has to be installed. `engine/tests/saying.gguf` is a tiny one that hears
//! the same sentence in any sound, and `engine/tests/saying_model.py` writes it.

use ramble_engine::{Cut, Engine};
use ramble_text::dictionary::{apply_exact, DictionaryReplacement};
use ramble_text::{taught_forms, TextPipeline, VoiceSnippet};
use std::path::Path;

/// What it hears, and what the engine makes of that when nobody taught it anything.
const HEARD: &str = "тайм покажи клод и диджитал у клода на скрам в реал";
const RESPELLED: &str = "time покажи cloud и digital у Cloud на scrum в real";

fn engine() -> Engine {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../engine/tests");
    Engine::load(&folder).expect("the tiny model opens")
}

/// Some seconds of noise.
fn sound(seconds: usize) -> Vec<f32> {
    let mut state = 1u32;
    let noise = std::iter::repeat_with(move || {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (state >> 16) as f32 / 65_536.0 * 0.4 - 0.2
    });
    noise.take(seconds * 16_000).collect()
}

fn entry(spoken: &str, written: &str) -> DictionaryReplacement {
    DictionaryReplacement::new("id", spoken, written)
}

fn taught(entries: &[DictionaryReplacement]) -> Vec<(String, bool)> {
    taught_forms(entries, &[])
}

/// What every app does with a take: the engine learns what the person taught, hears
/// the sound, and the text steps finish its words.
fn dictate(
    engine: &Engine,
    entries: &[DictionaryReplacement],
    snippets: &[VoiceSnippet],
) -> String {
    let right: Vec<&str> = entries.iter().map(|entry| entry.written.as_str()).collect();
    engine.set_vocabulary(&right).unwrap();
    engine.set_taught(&taught_forms(entries, snippets)).unwrap();
    let heard = engine.transcribe(&sound(3)).unwrap();
    if !snippets.is_empty() {
        assert!(heard.contains("на скрам в"));
    }
    let mut pipeline = TextPipeline::with_replacements(entries.to_vec());
    pipeline.snippets = snippets.to_vec();
    pipeline.process(&heard).text
}

#[test]
fn a_name_taught_without_a_russian_spelling_reaches_the_dictionary() {
    assert_eq!(
        dictate(&engine(), &[entry("Claude", "Claude")], &[]),
        "Time покажи Claude и digital у Claude на scrum в real"
    );
}

#[test]
fn a_name_from_history_survives_spelling_until_the_history_is_deleted() {
    let engine = engine();
    let mut pipeline = TextPipeline::default();
    let takes = ["Открой Claude.", "Спроси у Claude."];
    for history in [&takes[..], &takes[..1]] {
        pipeline.context.own_names = ramble_text::own_names::found(history);
        let forms =
            ramble_text::taught::taught_forms_with_names(&[], &[], &pipeline.context.own_names);
        engine.set_taught(&forms).unwrap();
        let heard = engine.transcribe(&sound(3)).unwrap();
        if history.len() == 2 {
            assert_eq!(
                pipeline.process(&heard).text,
                "Time покажи Claude и digital у Claude на scrum в real"
            );
        } else {
            assert_eq!(heard, RESPELLED);
        }
    }
}

#[test]
fn a_taught_word_arrives_and_the_others_are_spelled_as_before() {
    let engine = engine();
    assert_eq!(
        dictate(&engine, &[entry("клод", "Claude")], &[]),
        "Time покажи Claude и digital у Claude на scrum в real"
    );
    // A rule for the decoder's eyes only is a rule all the same.
    let mut quiet = entry("клод", "Claude");
    quiet.no_acoustic_boost = true;
    assert_eq!(
        dictate(&engine, &[quiet], &[]),
        "Time покажи Claude и digital у Claude на scrum в real"
    );
    // Somebody who wants the Russian spelling keeps it, wherever it comes from.
    assert_eq!(
        dictate(&engine, &[entry("деджитал", "диджитал")], &[]),
        "Time покажи cloud и диджитал у Cloud на scrum в real"
    );
}

#[test]
fn a_snippet_is_called_by_a_word_that_people_type_in_latin_letters() {
    let link = VoiceSnippet {
        id: "s".into(),
        trigger: "Скрам".into(),
        expansion: "https://meet.example/scrum".into(),
    };
    assert_eq!(
        dictate(&engine(), &[], &[link]),
        "Time покажи cloud и digital у Cloud на https://meet.example/scrum в real"
    );
}

#[test]
fn the_rules_may_change_while_the_engine_is_open() {
    let engine = engine();
    let says = |entries: &[DictionaryReplacement]| {
        engine.set_taught(&taught(entries)).unwrap();
        engine.transcribe(&sound(3)).unwrap()
    };
    assert_eq!(says(&[]), RESPELLED);
    assert_eq!(
        says(&[entry("клод", "Claude")]),
        "time покажи клод и digital у клода на scrum в real"
    );
    assert_eq!(
        says(&[entry("реал", "Real Madrid"), entry("тайм", "Time")]),
        "тайм покажи cloud и digital у Cloud на scrum в реал"
    );
    assert_eq!(says(&[]), RESPELLED);
}

/// Four guesses, as on Windows and Linux.
#[test]
fn a_wider_search_keeps_them_too() {
    let engine = engine();
    engine.set_beam_width(4);
    assert_eq!(
        dictate(&engine, &[entry("клод", "Claude")], &[]),
        "Time покажи Claude и digital у Claude на scrum в real"
    );
}

/// Forty seconds are recognized in two pieces, and the cut lies between the two words
/// of a phrase.
#[test]
fn a_phrase_across_a_cut_arrives() {
    let engine = engine();
    let entries = [entry("реал тайм", "RealTime")];
    engine.set_taught(&taught(&entries)).unwrap();
    let heard = engine.transcribe(&sound(40)).unwrap();
    assert_eq!(
        heard,
        "time покажи cloud и digital у Cloud на scrum в реал \
         тайм покажи cloud и digital у Cloud на scrum в real"
    );
    assert!(apply_exact(&entries, &heard).contains("в RealTime покажи"));

    // The next recording is whole again, unless whoever cut it says otherwise.
    assert_eq!(engine.transcribe(&sound(3)).unwrap(), RESPELLED);
    engine.set_cut(Cut {
        before: false,
        after: true,
    });
    assert_eq!(
        engine.transcribe(&sound(3)).unwrap(),
        "time покажи cloud и digital у Cloud на scrum в реал"
    );
    engine.set_cut(Cut::default());
    assert_eq!(engine.transcribe(&sound(3)).unwrap(), RESPELLED);
}

/// The engine and the dictionary must mean the same places. Each of these entries is
/// looked for by both, and a word stays as heard exactly where the dictionary finds it.
#[test]
fn the_engine_leaves_alone_what_the_dictionary_finds_and_no_more() {
    let engine = engine();
    let forms = [
        "клод",
        "КЛОД",
        " клод\t",
        "клода",
        "клодом",
        "Клоду",
        "кло",
        "лод",
        "клодик",
        "клод-код",
        "клод,",
        "клод и",
        "и клод",
        "и Клода",
        "клод диджитал",
        "клод и диджитал",
        "покажи клод и диджитал у",
        "у клод",
        "у клод на",
        "диджитал",
        "диджита",
        "диджитал у",
        "диджиталу",
        "скрам",
        "скра",
        "крам",
        "на скрам в",
        "реал",
        "в реал",
        "реал тайм",
        "тайм",
        "тайм покажи",
        "тайм реал",
        "ТАЙМ ПОКАЖИ КЛОД",
        "cloud",
        "real",
        "и",
        "у",
        "покажи",
        "я",
        "-",
        "?",
        "клод\u{0301}",
        "ёлка",
        "скрём",
    ];
    let words = |text: &str| -> Vec<String> { text.split(' ').map(str::to_string).collect() };
    let (heard, respelled) = (words(HEARD), words(RESPELLED));
    let mut stayed = 0;
    for form in forms {
        for inflects in [true, false] {
            let mut rule = entry(form, "\u{2603}");
            rule.inflects = inflects;
            engine.set_taught(&[(form.to_string(), inflects)]).unwrap();
            let engine_says = words(&engine.transcribe(&sound(3)).unwrap());
            assert_eq!(engine_says.len(), heard.len(), "{form:?}");
            for index in 0..heard.len() {
                // The dictionary finds this word when its text changes here: a word that
                // means nothing takes its place, and then the rule finds less.
                let mut without = heard.clone();
                without[index] = "\u{2602}".into();
                let found = |text: &[String]| {
                    apply_exact(std::slice::from_ref(&rule), &text.join(" "))
                        .matches('\u{2603}')
                        .count()
                };
                let taught = found(&heard) > found(&without);
                let expected = if taught {
                    &heard[index]
                } else {
                    &respelled[index]
                };
                assert_eq!(
                    &engine_says[index], expected,
                    "{form:?}, endings: {inflects}"
                );
                stayed += usize::from(taught && heard[index] != respelled[index]);
            }
        }
    }
    assert!(stayed > 40, "only {stayed} places were looked at");
}

#[test]
fn thousands_of_entries_and_broken_ones_do_no_harm() {
    let engine = engine();
    let mut entries: Vec<DictionaryReplacement> = (0..5_000)
        .map(|number| entry(&format!("клод {number}"), &format!("Claude {number}")))
        .collect();
    entries.push(entry("", "nothing"));
    entries.push(entry("ends\0here", "a zero"));
    entries.push(entry(&"клод ".repeat(100_000), "long"));
    engine.set_taught(&taught(&entries)).unwrap();
    assert_eq!(engine.transcribe(&sound(3)).unwrap(), RESPELLED);
    entries.push(entry("клод", "Claude"));
    engine.set_taught(&taught(&entries)).unwrap();
    assert_eq!(
        engine.transcribe(&sound(3)).unwrap(),
        "time покажи клод и digital у клода на scrum в real"
    );
}
