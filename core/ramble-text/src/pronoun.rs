//! Writes the English pronoun "I" with a capital where the recognizer left it
//! small: "all the recognitions, i think", "i'm ready".
//!
//! "i" is an ordinary word in other languages ("and" in Polish and Croatian,
//! "in" in Danish and Swedish, an article in Italian), so a bare one changes
//! only in a take with a word nothing but English writes, and never where it
//! names a variable ("for i in range", "the index i", "i, j"). The shortened
//! forms ("i'm", "i'll", "i've", "i'd") are English wherever they stand.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/EnglishPronoun.swift`.

use crate::clean::ENGLISH_MARKERS;
use crate::letters::{is_word_character, lowercase};
use crate::span::{self, ProtectedSpan};

/// Words that follow the pronoun and, in that place, are English only: "i want"
/// can be nothing else, while "i love" is Danish as well.
const FOLLOWERS: &[&str] = &[
    "am",
    "want",
    "wanted",
    "need",
    "needed",
    "can",
    "can't",
    "will",
    "won't",
    "had",
    "mean",
    "meant",
    "guess",
    "hope",
    "feel",
    "felt",
    "thought",
    "knew",
    "said",
    "tried",
    "went",
    "really",
    "agree",
    "didn't",
    "wouldn't",
    "shouldn't",
    "couldn't",
    "haven't",
    "wasn't",
];

/// What the speaker does besides [`FOLLOWERS`], in a take already known to be
/// English.
const SPEAKER_VERBS: &[&str] = &[
    "think", "know", "have", "was", "do", "don't", "did", "would", "could", "should", "just",
    "like", "love", "see", "saw", "get", "got", "say", "also",
];

/// What follows a small "i" that was said twice besides those, in an English take.
const DOUBLED_FOLLOWERS: &[&str] = &[
    "believe",
    "understand",
    "remember",
    "suppose",
    "wonder",
    "wish",
    "prefer",
    "use",
    "used",
    "go",
    "make",
    "made",
    "found",
    "asked",
    "never",
    "still",
    "only",
    "actually",
    "already",
    "might",
    "must",
    "may",
];

pub(crate) fn follows_a_doubled_one(word: &str) -> bool {
    [FOLLOWERS, SPEAKER_VERBS, DOUBLED_FOLLOWERS]
        .iter()
        .any(|list| list.contains(&word))
}

/// Words before a letter that is a name, not the speaker: "the index i".
pub(crate) const NAMING_WORDS: &[&str] = &[
    "variable",
    "index",
    "letter",
    "counter",
    "column",
    "row",
    "the",
    "a",
    "an",
    "small",
    "lowercase",
];

/// Words after a letter that is a name: "for i in range", "i equals zero".
const NAMED_FOLLOWERS: &[&str] = &["in", "equals", "plus", "minus", "is", "from", "to"];

const SHORTENED: &[&str] = &["i'm", "i'll", "i've", "i'd"];

pub fn capitalize(text: &str) -> String {
    if !text.contains('i') {
        return text.to_string();
    }
    let mut chars: Vec<char> = text.chars().collect();
    let spans = span::detect(text);
    let words = words(&chars);
    let is_protected = |index: usize| spans.iter().any(|s: &ProtectedSpan| s.contains(index));
    let reads_as_english = words
        .iter()
        .any(|word| ENGLISH_MARKERS.contains(&word.text.as_str()) && !is_protected(word.start));

    for (offset, word) in words.iter().enumerate() {
        if chars[word.start] != 'i' || is_protected(word.start) {
            continue;
        }
        if word.text != "i" {
            if SHORTENED.contains(&word.text.as_str()) {
                chars[word.start] = 'I';
            }
            continue;
        }
        if !stands_alone(&chars, word.start) {
            continue;
        }
        let before = offset.checked_sub(1).map(|i| words[i].text.as_str());
        let after = words.get(offset + 1).map(|w| w.text.as_str());
        let follows = after.is_some_and(|w| FOLLOWERS.contains(&w));
        if !reads_as_english && !follows {
            continue;
        }
        if let Some(after) = after {
            // "i, j and k": letters in a list.
            if after.chars().count() == 1 && after != "a" && after != "i" {
                continue;
            }
            if NAMED_FOLLOWERS.contains(&after) {
                continue;
            }
        }
        let speaks = follows || after.is_some_and(|w| SPEAKER_VERBS.contains(&w));
        if before.is_some_and(|w| NAMING_WORDS.contains(&w)) && !speaks {
            continue;
        }
        chars[word.start] = 'I';
    }
    chars.into_iter().collect()
}

struct Word {
    start: usize,
    /// Lowercased, with a straight apostrophe.
    text: String,
}

/// Runs of letters, digits and apostrophes.
fn words(chars: &[char]) -> Vec<Word> {
    let mut result = Vec::new();
    let mut index = 0;
    while index < chars.len() {
        if !is_word_character(chars[index]) {
            index += 1;
            continue;
        }
        let start = index;
        while index < chars.len()
            && (is_word_character(chars[index]) || is_apostrophe(chars[index]))
        {
            index += 1;
        }
        let text: String = chars[start..index]
            .iter()
            .map(|&c| if is_apostrophe(c) { '\'' } else { c })
            .collect();
        result.push(Word {
            start,
            text: lowercase(&text),
        });
    }
    result
}

/// Between spaces, marks or the ends of the text; not "i-th", "i/o", "i.e.".
fn stands_alone(chars: &[char], index: usize) -> bool {
    if index > 0 {
        let before = chars[index - 1];
        if !before.is_whitespace() && !"(\"“„«".contains(before) {
            return false;
        }
    }
    let Some(&after) = chars.get(index + 1) else {
        return true;
    };
    if after.is_whitespace() {
        return true;
    }
    ".,!?;:…)\"”»".contains(after) && !chars.get(index + 2).is_some_and(|&c| is_word_character(c))
}

fn is_apostrophe(c: char) -> bool {
    c == '\'' || c == '\u{2019}'
}

#[cfg(test)]
mod tests {
    use super::capitalize;

    #[test]
    fn the_english_pronoun_is_written_with_a_capital() {
        for (said, written) in [
            (
                "all the recognitions, i think",
                "all the recognitions, I think",
            ),
            (
                "from the i think all of them",
                "from the I think all of them",
            ),
            ("And then i want to go home", "And then I want to go home"),
            ("i'm ready and i'll call", "I'm ready and I'll call"),
            ("maybe i\u{2019}ve seen it", "maybe I\u{2019}ve seen it"),
            ("you know what (i do)", "you know what (I do)"),
            ("they agree and so do i.", "they agree and so do I."),
        ] {
            assert_eq!(capitalize(said), written);
        }
    }

    #[test]
    fn other_languages_keep_their_word() {
        for text in [
            "Kupiłem chleb i mleko",
            "Vi bor i København",
            "Jag bor i Stockholm just nu",
            "Ho visto i bambini",
            "Kruh i mlijeko su ovdje",
            "Han er i love og regler",
        ] {
            assert_eq!(capitalize(text), text);
        }
    }

    #[test]
    fn code_and_shortenings_keep_their_letter() {
        for text in [
            "The loop is for i in range, you know",
            "The variable i is what you need",
            "Use the index i there",
            "Swap i, j and k in the loop",
            "One of them, i.e. the first",
            "Run `for i in x` with this",
            "The i-th row of the table",
            "The i/o is what you think",
        ] {
            assert_eq!(capitalize(text), text);
        }
    }
}
