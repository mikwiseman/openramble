//! Writes "today", "tonight" and "tomorrow" as one word where the recognizer
//! left them in two: "help you to day", "to-night at eight", "To morrow we
//! start". Capital letters stay.
//!
//! "To day" and "to night" can also be meant as they are: "from day to day",
//! "to day 3", "to night mode", "used to day shifts". So they are joined only
//! when the phrase ends there or goes on with one of `GOES_ON`, and never
//! after one of `TAKES_TO`. "To morrow" is nothing else. English takes only.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/SplitTimeWords.swift`.

use crate::clean::ENGLISH_MARKERS;
use crate::letters::{is_letter, lowercase};
use crate::pipeline::bare_words;
use crate::written::{Piece, Pieces};
use std::collections::HashSet;

const SECOND_PARTS: &[&str] = &["day", "night", "morrow"];

/// The small words that follow "today" and "tonight" most in open talk.
/// Without "to" and "in": "when it comes to day to day work", "to day in and
/// day out".
#[rustfmt::skip]
const GOES_ON: &[&str] = &[
    "i", "we", "and", "is", "so", "you", "but", "that", "the", "it", "with", "because", "as", "for", "on", "if", "are",
    "they", "what", "he", "this", "at", "was", "a", "or", "there", "which", "about", "just", "will", "my", "when",
    "she", "not", "have", "from", "where", "has", "than", "your",
];

/// Words whose own "to" it is: "used to day", "gives way to night", "morning
/// to night".
#[rustfmt::skip]
const TAKES_TO: &[&str] = &[
    "used", "forward", "way", "turn", "turns", "turned", "turning", "switch", "switched", "transition",
    "transitioning", "day", "night", "morning", "noon", "evening", "midnight", "dawn", "dusk", "sunrise", "sunset",
];

/// Whether one of these words is such a one in two: "to" and "night's", or "to-night".
pub fn are_split(words: &[String]) -> bool {
    let is_second = |word: &str| {
        let core = word
            .strip_suffix("'s")
            .or_else(|| word.strip_suffix("’s"))
            .unwrap_or(word);
        SECOND_PARTS.contains(&core)
    };
    words
        .iter()
        .any(|word| word.strip_prefix("to-").is_some_and(is_second))
        || words
            .windows(2)
            .any(|pair| pair[0] == "to" && is_second(&pair[1]))
}

/// The places of the pieces that say one of these phrases. Joined, a phrase
/// would no longer be found, and its "Send it" would be taken for the command.
fn places(phrases: &[Vec<String>], items: &[Piece]) -> HashSet<usize> {
    if phrases.is_empty() {
        return HashSet::new();
    }
    let said: Vec<(usize, String)> = items
        .iter()
        .enumerate()
        .flat_map(|(place, item)| {
            bare_words(&item.text)
                .into_iter()
                .map(move |word| (place, word))
        })
        .collect();
    phrases
        .iter()
        .filter(|phrase| !phrase.is_empty())
        .flat_map(|phrase| {
            said.windows(phrase.len())
                .filter(|words| words.iter().map(|(_, word)| word).eq(phrase.iter()))
                .flatten()
        })
        .map(|(place, _)| *place)
        .collect()
}

/// Join every split word in `text`, but none in a phrase that is saved as it
/// stands (`saved`, in bare words).
pub fn join(text: &str, saved: &[Vec<String>]) -> String {
    let has_second_part = text.split(|c: char| !c.is_ascii_alphabetic()).any(|word| {
        SECOND_PARTS
            .iter()
            .any(|part| word.eq_ignore_ascii_case(part))
    });
    if !has_second_part {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    let is_english = pieces
        .items
        .iter()
        .any(|piece| !piece.locked && ENGLISH_MARKERS.contains(&piece.word().as_str()));
    if !is_english {
        return text.to_string();
    }

    let mut changed = false;
    let kept = places(saved, &pieces.items);
    for index in (0..pieces.items.len()).rev() {
        let Some((written, count)) = joined(&pieces.items, index) else {
            continue;
        };
        if (index..index + count).any(|place| kept.contains(&place)) {
            continue;
        }
        pieces.items[index].text = written;
        pieces.items.drain(index + 1..index + count);
        changed = true;
    }
    if changed {
        pieces.rendered()
    } else {
        text.to_string()
    }
}

/// The word that begins at `index`, and how many pieces it takes: two for "to
/// day", one for "to-day".
fn joined(items: &[Piece], index: usize) -> Option<(String, usize)> {
    let first = &items[index];
    let word = first.word();
    if first.locked || !word.starts_with("to") {
        return None;
    }
    let (to, second, count) = if word.starts_with("to-") {
        (&first.text[..2], &first.text[3..], 1)
    } else {
        let second = items.get(index + 1)?;
        if word != "to" || !first.tail().is_empty() || second.locked || second.separator != " " {
            return None;
        }
        (first.text.as_str(), second.text.as_str(), 2)
    };

    let last = &items[index + count - 1];
    let whole = &second[..second.len() - last.tail().len()];
    let core = whole
        .strip_suffix("'s")
        .or_else(|| whole.strip_suffix("’s"))
        .unwrap_or(whole);
    let small = lowercase(core);
    // "talk to Day" is a name, and "To Day" may be one.
    let is_shouted = [to, core].iter().all(|part| *part == part.to_uppercase());
    if !SECOND_PARTS.contains(&small.as_str()) || (core != small && !is_shouted) {
        return None;
    }
    let written = Some((format!("{to}{second}"), count));
    if small == "morrow" {
        return written;
    }

    let before = index.checked_sub(1).map(|at| &items[at]);
    if before.is_some_and(|it| it.tail().is_empty() && TAKES_TO.contains(&it.word().as_str())) {
        return None;
    }
    // The next number may be in the next stretch: "from day four to day | five".
    if index >= 3
        && items[index - 3].word() == "from"
        && items[index - 2].word() == small
        && items[index - 2].tail().is_empty()
        && items[index - 1].tail().is_empty()
    {
        return None;
    }
    let next = match items.get(index + count) {
        Some(next) if whole == core && last.tail().is_empty() => next.word(),
        _ => return written,
    };
    // "we'll" goes on like "we". "to day and night" is not today.
    let word = &next[..next.find(|c| !is_letter(c)).unwrap_or(next.len())];
    let is_pair = matches!(word, "and" | "or")
        && items
            .get(index + count + 1)
            .is_some_and(|after| SECOND_PARTS.contains(&after.word().as_str()));
    (GOES_ON.contains(&word) && !is_pair)
        .then_some(written)
        .flatten()
}

#[cfg(test)]
mod tests {
    use crate::{PromptMode, TextPipeline, ToneProfile};

    // The same examples are in `SplitTimeWordsTests.swift`.

    fn join(text: &str) -> String {
        super::join(text, &[])
    }

    #[test]
    fn joins_what_was_split() {
        for (said, written) in [
            ("How may I help you to day?", "How may I help you today?"),
            (
                "They will call you to night.",
                "They will call you tonight.",
            ),
            (
                "Again, his birthday is to morrow it is his gift.",
                "Again, his birthday is tomorrow it is his gift.",
            ),
            (
                "They come either to day or to morrow, um, maybe.",
                "They come either today or tomorrow, um, maybe.",
            ),
            (
                "The office is closed to-day, and to-morrow too.",
                "The office is closed today, and tomorrow too.",
            ),
            (
                "What's on to-night at eight?",
                "What's on tonight at eight?",
            ),
            (
                "I think to day we'll finish.",
                "I think today we'll finish.",
            ),
            (
                "That is to day's plan and to night’s game.",
                "That is today's plan and tonight’s game.",
            ),
            (
                "Welcome back to day, all of you.",
                "Welcome back today, all of you.",
            ),
            ("You want to to day.", "You want to today."),
        ] {
            assert_eq!(join(said), written);
            assert_eq!(join(written), written, "twice is the same as once");
        }
    }

    #[test]
    fn capital_letters_stay() {
        for (said, written) in [
            (
                "To day we ship what you made.",
                "Today we ship what you made.",
            ),
            ("To night is the launch.", "Tonight is the launch."),
            (
                "Then we rest. To morrow we test.",
                "Then we rest. Tomorrow we test.",
            ),
            ("To-morrow they start.", "Tomorrow they start."),
            ("WE SHIP THIS TO DAY.", "WE SHIP THIS TODAY."),
        ] {
            assert_eq!(join(said), written);
        }
    }

    #[test]
    fn leaves_day_and_night_that_are_meant() {
        for text in [
            "Roads are a main part of the day to day lives.",
            "This changes from day to day.",
            "The noise differs from night to night.",
            "When it comes to day to day work, they are good.",
            "Our day-to-day work and the night-to-night noise.",
            "The answer is from day four to day",
            "They went from night 1 to night.",
            "Skip to day 3 of the plan.",
            "Then we go back to day one.",
            "Switch the phone to night mode.",
            "She moved to night shift.",
            "They went to night school.",
            "They moved the patient to day surgery.",
            "He's used to day and she isn't.",
            "I'm looking forward to night and the stars.",
            "They work from morning to night.",
            "Then the light turns to night, and this gives way to day.",
            "That slow moment of transitioning to night.",
            "What you give yourself to day in and day out matters.",
            "We give our time to day and night care.",
            "They talk to Day about it.",
            "Read what To Day wrote.",
        ] {
            assert_eq!(join(text), text);
        }
    }

    #[test]
    fn marks_between_the_two_parts_keep_them_apart() {
        for text in [
            "What do they listen to, day after day?",
            "That is what we came to. Day by day it grows.",
            "We had to, night or not, go there.",
            "They know what to. Night fell.",
            "They had to; morrow or not.",
            "This is what we came to\nday and night.",
        ] {
            assert_eq!(join(text), text);
        }
    }

    #[test]
    fn leaves_other_languages_and_code() {
        for text in [
            "To day jest po angielsku.",
            "Co to night znaczy?",
            "Das Lied heißt to night und ist schön.",
            "Vi ses to night i byen.",
            "Песня называется to day, она старая.",
            "Run `move to day` with this flag.",
        ] {
            assert_eq!(join(text), text);
        }
    }

    #[test]
    fn runs_with_the_other_steps_and_never_in_literal() {
        let said = "How may I help you to day?";
        let written = |mode, tone_profile| {
            let pipeline = TextPipeline {
                mode,
                tone_profile,
                ..Default::default()
            };
            pipeline.process(said).text
        };
        let joined = "How may I help you today?";
        assert_eq!(written(PromptMode::Prose, None), joined);
        assert_eq!(written(PromptMode::Verbatim, None), joined);
        assert_eq!(
            written(PromptMode::Verbatim, Some(ToneProfile::Literal)),
            said
        );
    }
}
