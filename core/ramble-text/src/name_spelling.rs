//! Third pass of the dictionary: a name in the spelling the recognizer gave it.
//!
//! Ported from `NameSpelling.swift`.
//!
//! The recognizer hears "TestFlight" and writes "test flight", hears
//! "Antigravity" and writes "anti-gravity", hears "ElevenLabs" and writes
//! "11 labs". The letters are right; the spaces, the hyphen, the capitals and
//! the number are not. Take those away from both sides and the two are the same
//! string, so nobody has to teach each spelling by hand.
//!
//! The Cyrillic pass before this one ([`crate::phonetic`]) compares sounds. This
//! one compares letters, and only for names: written forms in Latin letters
//! that carry a capital. "rollback" is a word, and "roll back the release" must
//! stay a verb.
//!
//! Two kinds of spelling, and they are not trusted equally:
//!
//! - **One word** ("anti-gravity", "M-C-P", "11labs") is rewritten at once.
//! - **Separate words** ("test flight", "11 labs") can be ordinary speech: "the
//!   first test flight lasted nine minutes". They are joined only with a
//!   reason: the recognizer already gave them capitals ("Test Flight"), or
//!   another word from the dictionary stands close by. The dictionary is what a
//!   person talks about, so its words near a phrase say which reading is meant.
//!   Without a reason the text stays as it was, which is what happened before
//!   this pass existed.
//!
//! A rule a person wrote ("test flight" → "TestFlight") is applied by the exact
//! pass before any of this, always: what was taught is not second-guessed.

use crate::context_gate::AcousticVerifier;
use crate::dictionary::DictionaryReplacement;
use crate::span::ProtectedSpan;
use std::collections::{HashMap, HashSet};

/// How many words in a row one name may occupy.
const MAXIMUM_WINDOW: usize = 3;

/// The shortest word of a name written as separate words.
///
/// English is held together by words of one and two letters, and they add up to
/// names by accident: "to get her" has the letters of "Together". A number is
/// exempt: "11" is never a function word.
const MINIMUM_PART: usize = 3;

/// How many words on each side may give a reason.
const REACH: usize = 12;

/// The words for 0 to 20, by position.
const NUMBER_WORDS: [&str; 21] = [
    "zero",
    "one",
    "two",
    "three",
    "four",
    "five",
    "six",
    "seven",
    "eight",
    "nine",
    "ten",
    "eleven",
    "twelve",
    "thirteen",
    "fourteen",
    "fifteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
    "twenty",
];

#[derive(Default)]
struct Index {
    /// Squeezed spelling → how the dictionary writes the name.
    names: HashMap<String, String>,
    /// Every written form of the dictionary, in small letters.
    known: HashSet<String>,
}

/// A half-open range of character offsets.
pub(crate) type Range = (usize, usize);

pub(crate) fn ranges_overlap(a: Range, b: Range) -> bool {
    a.0 < b.1 && b.0 < a.1
}

pub fn apply(
    replacements: &[DictionaryReplacement],
    text: &str,
    spans: &[ProtectedSpan],
) -> String {
    let mut verifier = AcousticVerifier::new(&[], None, Default::default());
    apply_with_verifier(replacements, text, spans, &mut verifier)
}

pub(crate) fn apply_with_verifier(
    replacements: &[DictionaryReplacement],
    text: &str,
    spans: &[ProtectedSpan],
    verifier: &mut AcousticVerifier<'_>,
) -> String {
    let index = make_index(replacements);
    if index.names.is_empty() || text.is_empty() {
        return text.to_string();
    }

    let characters: Vec<char> = text.chars().collect();
    let protected: Vec<Range> = spans
        .iter()
        .filter(|span| span.end <= characters.len())
        .map(|span| (span.start, span.end))
        .collect();
    let words = word_ranges(&characters);
    if words.is_empty() {
        return text.to_string();
    }
    // A protected word is never rewritten, but it still says what the talk is
    // about: "TestFlight" written right is itself a protected identifier.
    let open: Vec<bool> = words
        .iter()
        .map(|word| !protected.iter().any(|range| ranges_overlap(*range, *word)))
        .collect();

    let mut result = String::with_capacity(text.len());
    let mut cursor = 0;
    let mut start = 0;

    while start < words.len() {
        let mut matched = false;
        let mut size = MAXIMUM_WINDOW.min(words.len() - start);

        while size >= 1 {
            if let Some(written) = lookup(start, size, &words, &open, &characters, &index) {
                let raw: String = characters[words[start].0..words[start + size - 1].1]
                    .iter()
                    .collect();
                let heard_tokens: Vec<String> = words[start..start + size]
                    .iter()
                    .map(|&(lo, hi)| characters[lo..hi].iter().collect::<String>().to_lowercase())
                    .collect();
                if verifier.accepts(&raw, written, &heard_tokens, start) {
                    result.extend(&characters[cursor..words[start].0]);
                    result.push_str(written);
                    cursor = words[start + size - 1].1;
                    start += size;
                    matched = true;
                    break;
                }
            }
            size -= 1;
        }

        if !matched {
            start += 1;
        }
    }

    result.extend(&characters[cursor..]);
    result
}

fn make_index(replacements: &[DictionaryReplacement]) -> Index {
    let mut index = Index::default();
    let mut ambiguous: HashSet<String> = HashSet::new();

    for replacement in replacements {
        let written = &replacement.written;
        if written.is_empty() {
            continue;
        }
        index.known.insert(written.to_lowercase());

        if !replacement.allows_phonetic_matching || !is_name(written) {
            continue;
        }
        let key = squeezed(written.chars());
        if let Some(existing) = index.names.get(&key) {
            if existing != written {
                ambiguous.insert(key.clone());
            }
        }
        index.names.insert(key, written.clone());
    }

    // One spelling for two different names is not a choice, it is a guess.
    for key in ambiguous {
        index.names.remove(&key);
    }
    index
}

/// Latin letters, digits, spaces and hyphens, with a capital somewhere.
///
/// The capital is what separates a name from a word. Any other sign ("Node.js",
/// "C++") has no spelling this pass could take apart.
fn is_name(written: &str) -> bool {
    let (Some(first), Some(last)) = (written.chars().next(), written.chars().last()) else {
        return false;
    };
    if !first.is_ascii_alphanumeric() || !last.is_ascii_alphanumeric() {
        return false;
    }
    if !written
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == ' ' || c == '-')
    {
        return false;
    }
    written.chars().any(|c| c.is_ascii_uppercase())
}

/// The letters and digits of a spelling, small, without spaces or hyphens, and
/// with a number from 0 to 20 always as its word.
///
/// The recognizer writes small numbers either way ("nine minutes", "9
/// minutes"), so "11 labs" and "eleven labs" must come to the same string.
fn squeezed(text: impl Iterator<Item = char>) -> String {
    fn close_number(digits: &mut String, result: &mut String) {
        if digits.is_empty() {
            return;
        }
        let word = NUMBER_WORDS
            .iter()
            .enumerate()
            .find(|(number, _)| number.to_string() == *digits)
            .map(|(_, word)| *word);
        result.push_str(word.unwrap_or(digits));
        digits.clear();
    }

    let mut result = String::new();
    let mut digits = String::new();

    for character in text {
        if character.is_ascii_digit() {
            digits.push(character);
            continue;
        }
        // A space or a hyphen ends a number: "7 11" is seven and eleven.
        close_number(&mut digits, &mut result);
        if character == ' ' || character == '-' {
            continue;
        }
        result.extend(character.to_lowercase());
    }
    close_number(&mut digits, &mut result);
    result
}

fn is_word_character(character: char) -> bool {
    character.is_alphabetic() || character.is_numeric()
}

/// The text's words: letters and digits, with hyphens inside.
pub(crate) fn word_ranges(characters: &[char]) -> Vec<Range> {
    let mut ranges = Vec::new();
    let mut index = 0;

    while index < characters.len() {
        if !is_word_character(characters[index]) {
            index += 1;
            continue;
        }
        let mut end = index;
        loop {
            while end < characters.len() && is_word_character(characters[end]) {
                end += 1;
            }
            if end + 1 < characters.len()
                && characters[end] == '-'
                && is_word_character(characters[end + 1])
            {
                end += 1;
                continue;
            }
            break;
        }
        ranges.push((index, end));
        index = end;
    }

    ranges
}

/// Words that stand in a row with nothing but spaces between them: "test,
/// flight" is two places of a phrase, not a name broken in two.
fn stand_together(window: &[Range], characters: &[char]) -> bool {
    window.windows(2).all(|pair| {
        let gap = &characters[pair[0].1..pair[1].0];
        !gap.is_empty() && gap.iter().all(|&c| c == ' ')
    })
}

/// How these words should be written, if they are in fact a name.
fn lookup<'a>(
    start: usize,
    size: usize,
    words: &[Range],
    open: &[bool],
    characters: &[char],
    index: &'a Index,
) -> Option<&'a str> {
    let window = &words[start..start + size];
    if !open[start..start + size].iter().all(|&is_open| is_open) {
        return None;
    }
    if !stand_together(window, characters) {
        return None;
    }

    let whole = &characters[window[0].0..window[size - 1].1];
    if !whole.iter().all(char::is_ascii) {
        return None;
    }
    let written = index.names.get(&squeezed(whole.iter().copied()))?;
    // Capitals alone are for the exact pass to decide: "swift" is a word even
    // when the dictionary writes "Swift".
    let heard: String = whole.iter().collect();
    if heard.to_lowercase() == written.to_lowercase() {
        return None;
    }

    if size == 1 {
        // A bare number is a number, whatever name spells like it.
        if whole.iter().all(char::is_ascii_digit) {
            return None;
        }
        // A glued word is never split into the words of a name: it is more
        // often an address or a handle than a slip of the recognizer.
        if written.contains(' ') && !whole.contains(&'-') {
            return None;
        }
        return Some(written);
    }

    for &(lower, upper) in window {
        let part = &characters[lower..upper];
        if part.len() < MINIMUM_PART && !part.iter().all(char::is_ascii_digit) {
            return None;
        }
    }

    // A capital on the first word is how any sentence starts; a capital further
    // in is the recognizer saying it heard a name.
    let capitals = window[1..]
        .iter()
        .any(|&(lower, _)| characters[lower].is_uppercase());
    if !capitals && !has_known_word_nearby(start, size, words, characters, index) {
        return None;
    }
    Some(written)
}

/// Whether a word of the dictionary stands within reach of the window: a
/// written form as it is, or a name in a one-word spelling of its own
/// ("anti-gravity builds go to test flight").
fn has_known_word_nearby(
    start: usize,
    size: usize,
    words: &[Range],
    characters: &[char],
    index: &Index,
) -> bool {
    let before = start.saturating_sub(REACH)..start;
    let after = (start + size)..words.len().min(start + size + REACH);

    for side in [before, after] {
        for first in side.clone() {
            let word = &characters[words[first].0..words[first].1];
            if word.iter().all(char::is_ascii)
                && !word.iter().all(char::is_ascii_digit)
                && index.names.contains_key(&squeezed(word.iter().copied()))
            {
                return true;
            }
            let mut phrase = String::new();
            for last in first..side.end.min(first + MAXIMUM_WINDOW) {
                if last > first {
                    if !stand_together(&words[last - 1..=last], characters) {
                        break;
                    }
                    phrase.push(' ');
                }
                let word: String = characters[words[last].0..words[last].1].iter().collect();
                phrase.push_str(&word.to_lowercase());
                if index.known.contains(&phrase) {
                    return true;
                }
            }
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::span;

    fn name(written: &str) -> DictionaryReplacement {
        DictionaryReplacement::new("id", written, written)
    }

    fn spell(names: &[&str], text: &str) -> String {
        let dictionary: Vec<DictionaryReplacement> = names.iter().map(|n| name(n)).collect();
        apply(&dictionary, text, &span::detect(text))
    }

    #[test]
    fn a_hyphenated_spelling_becomes_the_name() {
        assert_eq!(
            spell(
                &["Antigravity"],
                "Open the project in anti-gravity and run it."
            ),
            "Open the project in Antigravity and run it."
        );
        assert_eq!(
            spell(&["Claude Code"], "Ask Claude-Code to fix it."),
            "Ask Claude Code to fix it."
        );
        assert_eq!(
            spell(&["MCP"], "The M-C-P server is up."),
            "The MCP server is up."
        );
    }

    #[test]
    fn a_number_may_be_digits_or_a_word() {
        assert_eq!(
            spell(&["ElevenLabs"], "Made with 11-labs."),
            "Made with ElevenLabs."
        );
        assert_eq!(
            spell(&["1Password"], "Open one-password."),
            "Open 1Password."
        );
        // A bare number is a number, whatever name spells like it.
        assert_eq!(
            spell(&["Eleven", "build"], "The build has 11 files."),
            "The build has 11 files."
        );
    }

    #[test]
    fn separate_words_are_joined_beside_another_dictionary_word() {
        assert_eq!(
            spell(
                &["TestFlight", "build"],
                "Upload the new build to test flight."
            ),
            "Upload the new build to TestFlight."
        );
        assert_eq!(
            spell(&["ElevenLabs", "Whisper"], "Compare Whisper with 11 labs."),
            "Compare Whisper with ElevenLabs."
        );
        assert_eq!(
            spell(
                &["RedMadRobot", "pull request"],
                "The pull request from red mad robot is ready."
            ),
            "The pull request from RedMadRobot is ready."
        );
    }

    #[test]
    fn separate_words_without_a_reason_stay_as_they_were() {
        let ordinary = "The first test flight lasted nine minutes.";
        assert_eq!(spell(&["TestFlight", "build"], ordinary), ordinary);
        let far = "The build is ready and after that we all went home and slept and then the first test flight began.";
        assert_eq!(spell(&["TestFlight", "build"], far), far);
    }

    #[test]
    fn the_name_written_right_nearby_is_a_reason_though_it_is_protected() {
        assert_eq!(
            spell(
                &["TestFlight"],
                "It is in TestFlight. Open test flight and check."
            ),
            "It is in TestFlight. Open TestFlight and check."
        );
    }

    #[test]
    fn capitals_from_the_recognizer_are_a_reason() {
        assert_eq!(
            spell(&["OpenRamble"], "I tried Open Ramble today."),
            "I tried OpenRamble today."
        );
        let sentence = "Test flight went well.";
        assert_eq!(spell(&["TestFlight"], sentence), sentence);
    }

    #[test]
    fn short_words_and_commas_never_make_a_name() {
        let short = "I want to get her into the build.";
        assert_eq!(spell(&["Together", "build"], short), short);
        let comma = "The build passed the test, flight is tomorrow.";
        assert_eq!(spell(&["TestFlight", "build"], comma), comma);
    }

    #[test]
    fn what_is_not_a_spelling_of_a_name_is_left_alone() {
        let glued = "See producthunt for the build.";
        assert_eq!(spell(&["Product Hunt", "build"], glued), glued);
        let word = "We need to roll back the release.";
        assert_eq!(spell(&["rollback", "release"], word), word);
        let signs = "Use node-js for the build.";
        assert_eq!(spell(&["Node.js", "build"], signs), signs);
        let two = "Open ai-gid for the build.";
        assert_eq!(spell(&["AiGid", "AI gid", "build"], two), two);

        let case = [DictionaryReplacement::new(
            "id",
            "\u{0441}\u{0432}\u{0438}\u{0444}\u{0442}",
            "Swift",
        )];
        assert_eq!(
            apply(&case, "A swift reply came.", &[]),
            "A swift reply came."
        );

        let mut opted_out = name("Antigravity");
        opted_out.allows_phonetic_matching = false;
        assert_eq!(
            apply(&[opted_out], "Open anti-gravity.", &[]),
            "Open anti-gravity."
        );
    }

    #[test]
    fn nothing_inside_a_protected_piece_is_touched() {
        let code = "Run `cd anti-gravity` first.";
        assert_eq!(spell(&["Antigravity"], code), code);
        let path = "Open ~/code/anti-gravity/main.py now.";
        assert_eq!(spell(&["Antigravity"], path), path);
    }
}
