//! The custom dictionary: how a term was heard → how it should be written.
//!
//! Ported from `DictionaryReplacements.swift`.
//!
//! # Why there is no regular expression here
//!
//! The Swift version builds an `NSRegularExpression` per entry, using lookbehind
//! and lookahead for word boundaries. Rust's `regex` crate supports neither, and
//! reaching for a backtracking crate would buy a second regex engine whose
//! Unicode and alternation semantics differ from ICU's in ways nobody would
//! notice until a person's dictionary quietly stopped working on one platform.
//! Since both engines were only ever asked for one fixed pattern shape —
//! optional head words, a stem, an optional inflection ending, boundaries on
//! both sides — that shape is written out directly below. It is the same
//! decision either way, minus the risk that two engines disagree.

use crate::deletion;
use crate::letters::{first_small, is_word_character, same_letter};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

/// One replacement.
///
/// This is what a dictionary is for: the model does not know the names a person
/// lives with every day, and writes "sentry" where they meant Sentry.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DictionaryReplacement {
    /// Kept as the exact text that was stored rather than a parsed UUID, so a
    /// dictionary written by the Mac app round-trips through here byte for byte.
    pub id: String,
    /// What the model heard.
    pub spoken: String,
    /// What should appear in the text.
    pub written: String,
    /// Whether to expect Russian case endings on this entry.
    ///
    /// A property of the entry, not an inference from its letters. "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}" is a word
    /// and has cases. "\u{043A}\u{043E}\u{043C}\u{0435}\u{0442}" is not a word but a recognition artefact: it has no
    /// cases, but it does have "\u{043A}\u{043E}\u{043C}\u{0435}\u{0442}\u{0430}", which an inflecting stem would swallow along
    /// with the term.
    #[serde(default = "default_true")]
    pub inflects: bool,
    /// Whether to keep this term away from the acoustic prompt.
    ///
    /// A property of the entry, not a list in somebody else's file. Some terms
    /// sound exactly like an ordinary Russian word, and no threshold can
    /// separate the two — the honest word and the term produce the same text.
    #[serde(default)]
    pub no_acoustic_boost: bool,
    /// Whether this spelling may be used as a fuzzy phonetic candidate.
    ///
    /// Exact repairs are deliberately literal. Feeding a strangely merged phrase
    /// into the fuzzy matcher widens its blast radius past the measured output it
    /// was added for. A person's own entries keep the historical default of true.
    #[serde(default = "default_true")]
    pub allows_phonetic_matching: bool,
}

fn default_true() -> bool {
    true
}

impl DictionaryReplacement {
    /// This rule needs the neighbours of each occurrence before it can be used.
    pub fn needs_word_context(&self) -> bool {
        !crate::little_words::guarded_positions(&self.spoken, &self.written).is_empty()
    }

    /// An entry with the defaults a hand-written one gets.
    pub fn new(
        id: impl Into<String>,
        spoken: impl Into<String>,
        written: impl Into<String>,
    ) -> Self {
        Self {
            id: id.into(),
            spoken: spoken.into(),
            written: written.into(),
            inflects: true,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        }
    }
}

/// The first pass: exact matches, with Russian case endings.
///
/// Word boundaries are required. Without them a replacement of "код" → "code"
/// would rewrite the inside of "кодирование". Input case is ignored, because
/// recognition does not produce it consistently.
///
/// Replacements layer: a later rule may rewrite what an earlier one produced.
/// That is fixed by tests in the Swift suite and is not up for change.
pub fn apply_exact(replacements: &[DictionaryReplacement], text: &str) -> String {
    if replacements.is_empty() || text.is_empty() {
        return text.to_string();
    }

    // Longest spoken form first, or "pull" would fire inside "pull request".
    //
    // A *stable* sort, unlike Swift's `sorted(by:)`. Entries of equal length keep
    // their dictionary order here, while Swift's introsort may reorder them —
    // for two same-length entries that both match, the platforms could otherwise
    // produce different text. Pinning the order makes this side the defined one.
    let mut ordered: Vec<&DictionaryReplacement> = replacements.iter().collect();
    ordered.sort_by_key(|entry| std::cmp::Reverse(entry.spoken.chars().count()));

    let mut result = text.to_string();
    let mut openings = Openings::of(&result);
    for replacement in ordered {
        let spoken = replacement
            .spoken
            .trim_matches(|c: char| c == ' ' || c == '\t');
        if !openings.may_begin(spoken) {
            continue;
        }
        let replaced =
            replace_whole_words(spoken, &replacement.written, replacement.inflects, &result);
        if replaced != result {
            result = replaced;
            openings = Openings::of(&result);
        }
    }
    result
}

/// The first two characters of every place in a text where a match may begin.
///
/// A person's dictionary has thousands of entries and a text holds a few of
/// them. The others are ruled out here, before the text is read for each.
struct Openings {
    one: HashSet<char>,
    two: HashSet<(char, char)>,
}

impl Openings {
    fn of(text: &str) -> Self {
        let characters: Vec<char> = text.chars().collect();
        let places = (0..characters.len()).filter(|&at| boundary_before(&characters, at));
        let (mut one, mut two) = (HashSet::new(), HashSet::new());
        for at in places {
            let first = rough(characters[at]);
            one.insert(first);
            if let Some(&second) = characters.get(at + 1) {
                two.insert((first, rough(second)));
            }
        }
        Openings { one, two }
    }

    /// `false` only when `spoken` is nowhere in the text.
    fn may_begin(&self, spoken: &str) -> bool {
        let mut characters = spoken.chars();
        let Some(first) = characters.next().map(rough) else {
            return false;
        };
        match characters.next() {
            // Between two words of an entry any white space may stand.
            Some(second) if !second.is_whitespace() => self.two.contains(&(first, rough(second))),
            _ => self.one.contains(&first),
        }
    }
}

/// The same for any two characters that `eq_ignoring_case` takes for equal.
fn rough(character: char) -> char {
    first_small(fold_yo(character))
}

/// Case endings Russian adds to a borrowed word.
///
/// The list is closed and short on purpose: these are not "similar words" but
/// exactly the tails that make an exact match never fire. Order matters —
/// longest first, so the longest ending wins, matching the alternation order the
/// Swift pattern relies on.
pub(crate) const ENDINGS: &[&str] = &[
    "\u{0430}\u{043C}\u{0438}",
    "\u{044F}\u{043C}\u{0438}",
    "\u{043E}\u{0439}",
    "\u{0435}\u{0439}",
    "\u{043E}\u{043C}",
    "\u{0435}\u{043C}",
    "\u{043E}\u{0432}",
    "\u{0435}\u{0432}",
    "\u{0430}\u{043C}",
    "\u{044F}\u{043C}",
    "\u{0430}\u{0445}",
    "\u{044F}\u{0445}",
    "\u{0430}",
    "\u{0435}",
    "\u{0438}",
    "\u{044B}",
    "\u{0443}",
    "\u{044E}",
    "\u{044F}",
];

/// Is a case ending worth expecting?
///
/// Only for Cyrillic, and only from four letters up: on shorter words the tail is
/// too often the start of another word.
///
/// Words ending in a vowel ("\u{0444}\u{0438}\u{0433}\u{043C}\u{0430}" → "\u{0444}\u{0438}\u{0433}\u{043C}\u{0435}") deliberately do not qualify. Catching
/// them would mean trimming the final vowel — and then "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}" reduces to the stem
/// "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}", and "\u{0432} \u{0446}\u{0435}\u{043D}\u{0442}\u{0440}\u{0435} \u{0433}\u{043E}\u{0440}\u{043E}\u{0434}\u{0430}" turns into "\u{0432} Sentry \u{0433}\u{043E}\u{0440}\u{043E}\u{0434}\u{0430}". The price is that
/// such an entry only fires in the exact form it was written in.
pub(crate) fn is_inflectable(needle: &str) -> bool {
    let Some(last) = needle.split(' ').rfind(|w| !w.is_empty()) else {
        return false;
    };
    if last.chars().count() < 4 {
        return false;
    }
    needle.chars().all(|character| {
        // The hyphen is part of the term: the model writes "\u{0442}\u{0430}\u{0439}\u{043F}\u{0441}\u{043A}\u{0440}\u{0438}\u{043F}\u{0442}" as one word,
        // and only its tail inflects anyway.
        character == ' ' || character == '-' || ('\u{0400}'..='\u{04FF}').contains(&character)
    })
}

/// Case-insensitive character comparison, with "\u{0435}" and "\u{0451}" as one letter.
///
/// The model never writes "\u{0451}"; people write it in names ("\u{0421}\u{0435}\u{043C}\u{0451}\u{043D}"). An entry
/// that could not match what the model writes would be an entry that does
/// nothing, so the two stand for each other on both sides — the same thing the
/// Swift pattern does with a `[\u{0435}\u{0451}]` class.
fn eq_ignoring_case(a: char, b: char) -> bool {
    same_letter(fold_yo(a), fold_yo(b))
}

fn fold_yo(character: char) -> char {
    match character {
        '\u{0451}' => '\u{0435}',
        '\u{0401}' => '\u{0415}',
        other => other,
    }
}

/// Consonants a Russian noun can end in before its case ending.
const CYRILLIC_CONSONANTS: &[char] = &[
    '\u{0431}', '\u{0432}', '\u{0433}', '\u{0434}', '\u{0436}', '\u{0437}', '\u{043A}', '\u{043B}',
    '\u{043C}', '\u{043D}', '\u{043F}', '\u{0440}', '\u{0441}', '\u{0442}', '\u{0444}', '\u{0445}',
    '\u{0446}', '\u{0447}', '\u{0448}', '\u{0449}',
];

/// What a case ending is attached to when the written form is itself Russian.
///
/// A person teaches the dictionary a colleague's surname and then says it in the
/// dative: the surname must come out in the dative too, not be put back in the
/// nominative. So when the written form ends the way the spoken one does — in a
/// consonant, or in the short i that the ending replaces — the ending that was
/// said is kept. `None` means the written form does not decline this way (a
/// Latin term, a vowel, a soft sign), and the match is replaced whole, as before.
pub(crate) fn declining_stem(written: &str, replacing_short_i: bool) -> Option<String> {
    let last = written.chars().next_back()?;
    let mut lowered = last.to_lowercase();
    let (Some(lowered), None) = (lowered.next(), lowered.next()) else {
        return None;
    };
    if replacing_short_i {
        return (lowered == '\u{0439}')
            .then(|| written[..written.len() - last.len_utf8()].to_string());
    }
    CYRILLIC_CONSONANTS
        .contains(&lowered)
        .then(|| written.to_string())
}

fn boundary_before(text: &[char], position: usize) -> bool {
    position == 0 || !is_word_character(text[position - 1])
}

fn boundary_after(text: &[char], position: usize) -> bool {
    position >= text.len() || !is_word_character(text[position])
}

/// Match a literal sequence case-insensitively, returning the position after it.
fn match_literal(text: &[char], position: usize, literal: &[char]) -> Option<usize> {
    if position + literal.len() > text.len() {
        return None;
    }
    for (offset, &expected) in literal.iter().enumerate() {
        if !eq_ignoring_case(text[position + offset], expected) {
            return None;
        }
    }
    Some(position + literal.len())
}

/// Consume one or more whitespace characters, as `\s+` would.
fn match_whitespace(text: &[char], position: usize) -> Option<usize> {
    let mut cursor = position;
    while cursor < text.len() && text[cursor].is_whitespace() {
        cursor += 1;
    }
    (cursor > position).then_some(cursor)
}

/// Replace every whole-word occurrence of `needle`.
fn replace_whole_words(needle: &str, replacement: &str, inflected: bool, text: &str) -> String {
    let characters: Vec<char> = text.chars().collect();
    let words: Vec<Vec<char>> = needle
        .split(' ')
        .filter(|w| !w.is_empty())
        .map(|w| w.chars().collect())
        .collect();

    // The literal branch takes the needle exactly as written, single spaces and
    // all, matching the Swift pattern that escapes the whole string.
    let use_inflection = inflected && !words.is_empty() && is_inflectable(needle);
    let literal: Vec<char> = needle.chars().collect();

    // For the inflecting branch: head words joined by whitespace, then the stem,
    // then an optional ending.
    //
    // A word ending in "\u{0439}" has that letter replaced by the ending rather than
    // followed by it ("\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}" → "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{044F}"), so it is trimmed off the stem and
    // added back to the list of tails — otherwise the word would stop matching
    // itself.
    let has_short_i =
        use_inflection && words.last().and_then(|last| last.last()) == Some(&'\u{0439}');
    // A Cyrillic spelling declines like the word it replaces, so the case ending
    // that was said stays on it. A Latin spelling does not: there the ending
    // goes, as it always has.
    let declining = if use_inflection {
        declining_stem(replacement, has_short_i)
    } else {
        None
    };

    let (head, stem, tails): (Vec<Vec<char>>, Vec<char>, Vec<Vec<char>>) = if use_inflection {
        let last = words.last().expect("checked non-empty");
        let stem = if has_short_i {
            last[..last.len() - 1].to_vec()
        } else {
            last.clone()
        };
        let mut tails: Vec<Vec<char>> = Vec::with_capacity(ENDINGS.len() + 1);
        if has_short_i {
            tails.push(vec!['\u{0439}']);
        }
        tails.extend(ENDINGS.iter().map(|e| e.chars().collect::<Vec<char>>()));
        (words[..words.len() - 1].to_vec(), stem, tails)
    } else {
        (Vec::new(), Vec::new(), Vec::new())
    };

    let guarded = crate::little_words::guarded_positions(needle, replacement);
    let deletes = replacement.is_empty();
    let mut result = String::with_capacity(text.len());
    let mut index = 0;
    // Where in `result` the word stands that gets the capital of a deleted one.
    let mut owes_a_capital: Option<usize> = None;

    while index < characters.len() {
        // Where the match ends, and where its case ending begins.
        let matched = if !boundary_before(&characters, index) {
            None
        } else if use_inflection {
            match_inflected(&characters, index, &head, &stem, &tails)
        } else {
            match_literal(&characters, index, &literal)
                .filter(|&end| boundary_after(&characters, end))
                .map(|end| (end, end))
        };

        match matched {
            Some((ending, end))
                if end > index
                    && !(deletes
                        && crate::little_words::touches_joining(&characters, index, end, true))
                    && (guarded.is_empty()
                        || guarded_words_allowed(
                            &guarded,
                            replacement,
                            &characters,
                            index,
                            end,
                        )) =>
            {
                if deletes {
                    let owed = pay_capital(&mut result, owes_a_capital.take());
                    // The word that opened the sentence leaves its capital to
                    // the next one.
                    let owes = deletion::opens_sentence(&result)
                        && (characters[index].is_uppercase() || owed);
                    index = deletion::take(&characters, end, &mut result);
                    owes_a_capital = owes.then_some(result.len());
                    continue;
                }
                match &declining {
                    Some(declining) => {
                        result.push_str(declining);
                        result.extend(&characters[ending..end]);
                    }
                    None => result.push_str(replacement),
                }
                index = end;
            }
            _ => {
                result.push(characters[index]);
                index += 1;
            }
        }
    }

    pay_capital(&mut result, owes_a_capital);
    result
}

/// Gives the text from `from` on the capital it is owed. Whether one was owed.
fn pay_capital(result: &mut String, from: Option<usize>) -> bool {
    if let Some(from) = from {
        let tail = result.split_off(from);
        result.push_str(&deletion::capitalized(&tail));
    }
    from.is_some()
}

fn guarded_words_allowed(
    guarded: &[usize],
    replacement: &str,
    text: &[char],
    start: usize,
    end: usize,
) -> bool {
    let mut words = Vec::new();
    let mut cursor = start;
    while cursor < end {
        while cursor < end && text[cursor].is_whitespace() {
            cursor += 1;
        }
        let word_start = cursor;
        while cursor < end && !text[cursor].is_whitespace() {
            cursor += 1;
        }
        if word_start < cursor {
            words.push((word_start, cursor));
        }
    }
    guarded.iter().all(|&pos| {
        words.get(pos).is_some_and(|&(w_start, w_end)| {
            let word: String = text[w_start..w_end].iter().collect();
            crate::little_words::allows_match(&word, replacement, text, w_start, w_end)
        })
    })
}

/// Where the case ending starts and where the whole match ends.
fn match_inflected(
    text: &[char],
    start: usize,
    head: &[Vec<char>],
    stem: &[char],
    tails: &[Vec<char>],
) -> Option<(usize, usize)> {
    let mut cursor = start;
    for word in head {
        cursor = match_literal(text, cursor, word)?;
        cursor = match_whitespace(text, cursor)?;
    }
    cursor = match_literal(text, cursor, stem)?;

    // Alternatives in order, longest ending first, then the empty one — the same
    // order the Swift pattern's alternation resolves in, with the trailing
    // boundary deciding which one survives.
    for tail in tails {
        if let Some(end) = match_literal(text, cursor, tail) {
            if boundary_after(text, end) {
                return Some((cursor, end));
            }
        }
    }
    boundary_after(text, cursor).then_some((cursor, cursor))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(spoken: &str, written: &str) -> DictionaryReplacement {
        DictionaryReplacement::new("id", spoken, written)
    }

    /// Whatever is ruled out early would not have matched: the same text comes
    /// out as when it is read for every entry.
    #[test]
    fn a_long_dictionary_rules_out_only_what_is_not_there() {
        let mut dictionary = crate::starter::developer();
        for (spoken, written) in [
            (
                "\u{0432} \u{043F}\u{0440}\u{043E}\u{0434}\u{0435}",
                "in prod",
            ),
            (
                "\u{0441}\u{0435}\u{043C}\u{0451}\u{043D}\u{043E}\u{0432}",
                "\u{0421}\u{0435}\u{043C}\u{0451}\u{043D}\u{043E}\u{0432}",
            ),
            (".net", ".NET"),
            ("x", "eks"),
            ("\u{0130}zmir", "Izmir"),
        ] {
            dictionary.push(entry(spoken, written));
        }
        let for_every_entry = |text: &str| {
            let mut ordered: Vec<&DictionaryReplacement> = dictionary.iter().collect();
            ordered.sort_by_key(|entry| std::cmp::Reverse(entry.spoken.chars().count()));
            ordered.into_iter().fold(text.to_string(), |text, entry| {
                replace_whole_words(entry.spoken.trim(), &entry.written, entry.inflects, &text)
            })
        };
        for known in &dictionary {
            let spoken = &known.spoken;
            for text in [
                spoken.clone(),
                format!("({}) x {}\u{0430}", spoken.to_uppercase(), spoken),
                format!("a\u{2029}{}, .NET", spoken.replace(' ', " \u{00A0}\n")),
                format!("un{spoken} 4{spoken}").replace('\u{0435}', "\u{0451}"),
            ] {
                assert_eq!(apply_exact(&dictionary, &text), for_every_entry(&text));
            }
        }
    }

    fn rigid(spoken: &str, written: &str) -> DictionaryReplacement {
        let mut replacement = entry(spoken, written);
        replacement.inflects = false;
        replacement
    }

    #[test]
    fn a_replacement_fires_on_a_whole_word_only() {
        let dictionary = vec![rigid("\u{043A}\u{043E}\u{0434}", "code")];
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{043A}\u{043E}\u{0434}"
            ),
            "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} code"
        );
        // Not inside another word: "\u{043A}\u{043E}\u{0434}\u{0438}\u{0440}\u{043E}\u{0432}\u{0430}\u{043D}\u{0438}\u{0435}" must survive intact.
        assert_eq!(apply_exact(&dictionary, "\u{043A}\u{043E}\u{0434}\u{0438}\u{0440}\u{043E}\u{0432}\u{0430}\u{043D}\u{0438}\u{0435}"), "\u{043A}\u{043E}\u{0434}\u{0438}\u{0440}\u{043E}\u{0432}\u{0430}\u{043D}\u{0438}\u{0435}");
    }

    #[test]
    fn the_input_case_does_not_matter() {
        let dictionary = vec![rigid("sentry", "Sentry")];
        assert_eq!(apply_exact(&dictionary, "SeNtRy is down"), "Sentry is down");
    }

    /// The reason inflection exists: a person says "\u{0434}\u{043E} \u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{0430}" and expects
    /// "\u{0434}\u{043E} release" — an exact match would never fire.
    #[test]
    fn a_cyrillic_term_matches_through_its_case_endings() {
        let dictionary = vec![entry("\u{0440}\u{0435}\u{043B}\u{0438}\u{0437}", "release")];
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0434}\u{043E} \u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{0430}"
            ),
            "\u{0434}\u{043E} release"
        );
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0432} \u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{0435}"
            ),
            "\u{0432} release"
        );
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{0430}\u{043C}\u{0438}"
            ),
            "release"
        );
        assert_eq!(
            apply_exact(&dictionary, "\u{0440}\u{0435}\u{043B}\u{0438}\u{0437}"),
            "release"
        );
    }

    /// A word ending in "\u{0439}" has that letter replaced by the ending, so it has to be
    /// trimmed from the stem and handed back as a tail — or the word stops
    /// matching itself.
    #[test]
    fn a_word_ending_in_short_i_still_matches_itself_and_its_cases() {
        let dictionary = vec![entry(
            "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}",
            "deploy",
        )];
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}"
            ),
            "deploy"
        );
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{044F}"
            ),
            "deploy"
        );
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0435}\u{043C}"
            ),
            "deploy"
        );
    }

    /// A Latin term in Russian speech does not decline, and an extra tail there
    /// would mean a different word.
    #[test]
    fn a_latin_term_gets_no_inflection() {
        let dictionary = vec![entry("python", "Python")];
        assert_eq!(
            apply_exact(&dictionary, "\u{0432} python"),
            "\u{0432} Python"
        );
        // "pythona" is not a case form of anything.
        assert_eq!(apply_exact(&dictionary, "pythona"), "pythona");
    }

    #[test]
    fn short_words_do_not_inflect_because_the_tail_starts_another_word() {
        let dictionary = vec![entry("\u{043F}\u{0440}", "PR")];
        assert_eq!(apply_exact(&dictionary, "\u{043F}\u{0440}"), "PR");
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{043F}\u{0440}\u{043E}\u{0441}\u{0442}\u{043E}"
            ),
            "\u{043F}\u{0440}\u{043E}\u{0441}\u{0442}\u{043E}"
        );
    }

    #[test]
    fn a_longer_entry_wins_over_a_shorter_one_it_contains() {
        let dictionary = vec![
            rigid("pull", "\u{0442}\u{044F}\u{043D}\u{0443}\u{0442}\u{044C}"),
            rigid("pull request", "PR"),
        ];
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} pull request"
            ),
            "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} PR"
        );
    }

    #[test]
    fn a_multi_word_entry_matches_across_whitespace() {
        let dictionary = vec![entry(
            "\u{043A}\u{043E}\u{0434} \u{0440}\u{0435}\u{0432}\u{044C}\u{044E}",
            "code review",
        )];
        assert_eq!(apply_exact(&dictionary, "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{043A}\u{043E}\u{0434} \u{0440}\u{0435}\u{0432}\u{044C}\u{044E}"), "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} code review");
    }

    #[test]
    fn an_empty_dictionary_or_text_changes_nothing() {
        assert_eq!(apply_exact(&[], "text"), "text");
        assert_eq!(apply_exact(&[entry("a", "b")], ""), "");
        // A blank spoken side is skipped rather than matching everywhere.
        assert_eq!(apply_exact(&[entry("   ", "x")], "text"), "text");
    }

    /// The empty written side is how a filler word gets struck out.
    #[test]
    fn an_empty_written_side_deletes_the_word() {
        let dictionary = vec![rigid("\u{044D}\u{044D}", "")];
        assert_eq!(
            apply_exact(
                &dictionary,
                "\u{043D}\u{0443} \u{044D}\u{044D} \u{0434}\u{0430}"
            ),
            "\u{043D}\u{0443}  \u{0434}\u{0430}"
        );
    }

    #[test]
    fn every_occurrence_is_replaced_not_only_the_first() {
        let dictionary = vec![rigid("sentry", "Sentry")];
        assert_eq!(
            apply_exact(&dictionary, "sentry and sentry"),
            "Sentry and Sentry"
        );
    }

    #[test]
    fn a_dictionary_written_by_the_mac_app_round_trips() {
        // Fields the Mac added later are absent from older files; their defaults
        // are what the Swift decoder uses, and getting them backwards would
        // silently change how every old entry behaves.
        let json =
            r#"{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","spoken":"релиз","written":"release"}"#;
        let parsed: DictionaryReplacement = serde_json::from_str(json).unwrap();
        assert!(parsed.inflects, "a missing 'inflects' means it inflects");
        assert!(!parsed.no_acoustic_boost, "a missing flag means boosting");
        assert!(parsed.allows_phonetic_matching);
        assert_eq!(parsed.id, "E621E1F8-C36C-495A-93FC-0C247A3E6E5F");
    }

    #[test]
    fn a_taught_russian_word_keeps_the_case_it_was_said_in() {
        // The add-a-word path stores the same word on both sides. Said in the
        // dative it must come out in the dative, not go back to the nominative.
        let dictionary = vec![entry(
            "\u{0448}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}",
            "\u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}",
        )];
        assert_eq!(
            apply_exact(&dictionary, "\u{043F}\u{0435}\u{0440}\u{0435}\u{0434}\u{0430}\u{0439} \u{0448}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}\u{0443} \u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}"),
            "\u{043F}\u{0435}\u{0440}\u{0435}\u{0434}\u{0430}\u{0439} \u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}\u{0443} \u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}"
        );
        assert_eq!(
            apply_exact(&dictionary, "\u{0448}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432} \u{0443}\u{0436}\u{0435} \u{043F}\u{0440}\u{0438}\u{0448}\u{0435}\u{043B}"),
            "\u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432} \u{0443}\u{0436}\u{0435} \u{043F}\u{0440}\u{0438}\u{0448}\u{0435}\u{043B}"
        );
        assert_eq!(
            apply_exact(&dictionary, "\u{043F}\u{0438}\u{0441}\u{044C}\u{043C}\u{043E} \u{043E}\u{0442} \u{0448}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}\u{0430}"),
            "\u{043F}\u{0438}\u{0441}\u{044C}\u{043C}\u{043E} \u{043E}\u{0442} \u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}\u{0430}"
        );
    }

    #[test]
    fn a_russian_word_ending_in_short_i_keeps_its_case_too() {
        let dictionary = vec![entry(
            "\u{0430}\u{043D}\u{0434}\u{0440}\u{0435}\u{0439}",
            "\u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{0439}",
        )];
        assert_eq!(apply_exact(&dictionary, "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{0430}\u{043D}\u{0434}\u{0440}\u{0435}\u{044E}"), "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{044E}");
        assert_eq!(apply_exact(&dictionary, "\u{0432}\u{0441}\u{0442}\u{0440}\u{0435}\u{0447}\u{0430} \u{0441} \u{0430}\u{043D}\u{0434}\u{0440}\u{0435}\u{0435}\u{043C}"), "\u{0432}\u{0441}\u{0442}\u{0440}\u{0435}\u{0447}\u{0430} \u{0441} \u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{0435}\u{043C}");
        assert_eq!(apply_exact(&dictionary, "\u{0430}\u{043D}\u{0434}\u{0440}\u{0435}\u{0439} \u{043D}\u{0430} \u{0441}\u{0432}\u{044F}\u{0437}\u{0438}"), "\u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{0439} \u{043D}\u{0430} \u{0441}\u{0432}\u{044F}\u{0437}\u{0438}");
    }

    #[test]
    fn a_written_form_that_does_not_decline_is_still_replaced_whole() {
        // Latin: the ending goes, as it always has.
        assert_eq!(
            apply_exact(&[entry("\u{0440}\u{0435}\u{043B}\u{0438}\u{0437}", "release")], "\u{043F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{0430}"),
            "\u{043F}\u{043E}\u{0441}\u{043B}\u{0435} release"
        );
        // A vowel on the written side: nothing safe to hang the ending on.
        assert_eq!(
            apply_exact(&[entry("\u{0430}\u{043B}\u{0435}\u{043A}\u{0441}\u{0430}\u{043D}\u{0434}\u{0440}", "\u{0421}\u{0430}\u{0448}\u{0430}")], "\u{043F}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438} \u{0430}\u{043B}\u{0435}\u{043A}\u{0441}\u{0430}\u{043D}\u{0434}\u{0440}\u{0443}"),
            "\u{043F}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438} \u{0421}\u{0430}\u{0448}\u{0430}"
        );
        // Short i on one side only.
        assert_eq!(
            apply_exact(&[entry("\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}", "\u{0412}\u{044B}\u{043A}\u{0430}\u{0442}")], "\u{043F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{044F}"),
            "\u{043F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0412}\u{044B}\u{043A}\u{0430}\u{0442}"
        );
    }

    #[test]
    fn yo_and_ye_are_one_letter_when_matching() {
        // The model never writes the letter yo; the entry may have it.
        let dictionary = vec![entry(
            "\u{0441}\u{0435}\u{043C}\u{0451}\u{043D}",
            "\u{0421}\u{0435}\u{043C}\u{0451}\u{043D}",
        )];
        assert_eq!(apply_exact(&dictionary, "\u{043F}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438} \u{0441}\u{0435}\u{043C}\u{0435}\u{043D}\u{0443}"), "\u{043F}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438} \u{0421}\u{0435}\u{043C}\u{0451}\u{043D}\u{0443}");
        assert_eq!(apply_exact(&dictionary, "\u{0441}\u{0435}\u{043C}\u{0435}\u{043D} \u{043D}\u{0430} \u{0441}\u{0432}\u{044F}\u{0437}\u{0438}"), "\u{0421}\u{0435}\u{043C}\u{0451}\u{043D} \u{043D}\u{0430} \u{0441}\u{0432}\u{044F}\u{0437}\u{0438}");
        // And the other way round: an entry without it, text with it.
        assert_eq!(
            apply_exact(&[rigid("\u{0432}\u{0441}\u{0435} \u{0440}\u{0430}\u{0432}\u{043D}\u{043E}", "\u{0432}\u{0441}\u{0451} \u{0440}\u{0430}\u{0432}\u{043D}\u{043E}")], "\u{043C}\u{043D}\u{0435} \u{0432}\u{0441}\u{0451} \u{0440}\u{0430}\u{0432}\u{043D}\u{043E}"),
            "\u{043C}\u{043D}\u{0435} \u{0432}\u{0441}\u{0451} \u{0440}\u{0430}\u{0432}\u{043D}\u{043E}"
        );
    }

    #[test]
    fn learned_little_word_phrases_still_recheck_neighbours_when_applied() {
        for (spoken, written, ordinary) in [
            ("это I модель", "это AI модель", "это I think"),
            ("the I model", "the AI model", "Look at the I in ITEM"),
            ("the it team", "the IT team", "Check the it works example"),
        ] {
            let rules = crate::correction_learning::propose(spoken, written, &[], &[]);
            assert_eq!(rules.len(), 1, "{spoken} -> {written}");
            assert_eq!(apply_exact(&rules, spoken), written);
            assert_eq!(apply_exact(&rules, ordinary), ordinary);
        }
    }

    #[test]
    fn existing_phrases_recheck_each_changed_little_word_at_its_actual_position() {
        for (spoken, written, text) in [
            ("this I", "this AI", "this I think"),
            ("this I model", "this AI model", "this I model"),
            ("это I", "это AI", "это I think"),
            ("это I", "это AI Lab", "это I think"),
            ("the I", "the AI", "Look at the I in ITEM"),
            ("the I", "The AI", "Look at the I in ITEM"),
            ("the I", "the AI", "Keep the I\u{2019}m example"),
            ("look at the I", "look at the AI", "look at the I in ITEM"),
            ("это I think", "это AI think", "это I think"),
            ("I think", "AI think", "Well, I think so."),
            ("новое по", "новое ПО", "новое по праву"),
        ] {
            let rule = rigid(spoken, written);
            assert_eq!(
                apply_exact(&[rule], text),
                text,
                "{spoken} -> {written} in {text}"
            );
        }
        assert_eq!(
            apply_exact(&[rigid("новое по", "новое ПО")], "новое по."),
            "новое ПО."
        );
        let saved = entry("the I", "the AI");
        assert_eq!(
            apply_exact(&[saved], "Look at the I in ITEM and the I model"),
            "Look at the I in ITEM and the AI model"
        );
    }

    #[test]
    fn context_words_that_did_not_change_are_not_guarded() {
        let rules = vec![
            entry("in the cloud", "in the CloudKit"),
            entry("open a", "OpenAI"),
        ];
        assert_eq!(
            apply_exact(&rules, "open a file in the cloud"),
            "OpenAI file in the CloudKit"
        );
    }

    #[test]
    fn personal_phrases_with_starter_dictionary_and_term_pack() {
        let mut learned =
            crate::correction_learning::propose("the I model", "the AI model", &[], &[]);
        learned.extend(crate::correction_learning::propose(
            "это I модель",
            "это AI модель",
            &[],
            &[],
        ));
        let starter = crate::starter::developer();
        assert!(!starter
            .iter()
            .any(DictionaryReplacement::needs_word_context));
        assert_eq!(learned.iter().filter(|r| r.needs_word_context()).count(), 2);
        let known: HashSet<String> = learned.iter().map(|r| r.spoken.to_lowercase()).collect();
        let mut replacements: Vec<DictionaryReplacement> = starter
            .into_iter()
            .filter(|r| !known.contains(&r.spoken.to_lowercase()))
            .collect();
        replacements.extend(learned);
        let mut pipeline = crate::pipeline::TextPipeline {
            replacements,
            ..Default::default()
        };
        pipeline.context.use_built_in_pack = true;
        assert_eq!(
            pipeline
                .run("Look at the I in ITEM and the I model")
                .provenance
                .after_dictionary,
            "Look at the I in ITEM and the AI model"
        );
        assert_eq!(
            pipeline.run("это I think").provenance.after_dictionary,
            "это I think"
        );
        assert_eq!(
            pipeline.run("это I модель").provenance.after_dictionary,
            "это AI модель"
        );
    }

    #[test]
    fn job5_four_speech_groups_are_fixed_while_repairs_stay_intact() {
        let rules = vec![
            entry("I", "AI"),
            entry("it", "IT"),
            entry("us", "US"),
            entry("or", "OR"),
            entry("по", "ПО"),
            rigid("the I", "the AI"),
            rigid("новое по", "новое ПО"),
        ];

        // 1. Russian "по" after oblique/neuter modifier.
        for untouched in [
            "Мы перенесли встречу из-за нового по плану аудита.",
            "Для нашего по сути дела небольшого проекта это лишнее.",
            "После нового по форме отчёта попросили справку.",
            "Для нашего по характеру спокойного коллектива это редкость.",
            "Из-за нового по смыслу требования перечитали договор.",
            "Это наше по праву и новое по закону решение.",
        ] {
            assert_eq!(apply_exact(&rules, untouched), untouched, "{untouched}");
        }
        for (input, expected) in [
            (
                "установка нового по на сервер",
                "установка нового ПО на сервер",
            ),
            ("обновление нашего по.", "обновление нашего ПО."),
            ("новое по работает", "новое ПО работает"),
            ("новое по не тормозит", "новое ПО не тормозит"),
            ("новое по уже установили", "новое ПО уже установили"),
            (
                "Обновление нашего по прошло спокойно.",
                "Обновление нашего ПО прошло спокойно.",
            ),
        ] {
            assert_eq!(apply_exact(&rules, input), expected, "{input}");
        }

        // 2. English "the us" / "the or" / "the it" + clause or keyword.
        for untouched in [
            "We need to drop the us versus them attitude.",
            "We debated the us or them framing in the draft.",
            "Nobody liked the us first slogan.",
            "Honestly, the or condition timed out the dashboard.",
            "Is that block the or gate on the diagram?",
            "Please don't give me the it depends answer again.",
            "Why does the it feels right argument keep returning?",
            "Tell the it happens crowd that data loss matters.",
            "Ignore the it just works slogan and check logs.",
            "Fix the it crashed again bug before release.",
            "He keeps repeating the I told you so line.",
        ] {
            assert_eq!(apply_exact(&rules, untouched), untouched, "{untouched}");
        }
        for (input, expected) in [
            (
                "Check the us market forecast today.",
                "Check the US market forecast today.",
            ),
            (
                "Ask the it team to reset access.",
                "Ask the IT team to reset access.",
            ),
            (
                "Check the it systems and the it guys.",
                "Check the IT systems and the IT guys.",
            ),
            (
                "The or nurse checked the or schedule.",
                "The OR nurse checked the OR schedule.",
            ),
        ] {
            assert_eq!(apply_exact(&rules, input), expected, "{input}");
        }

        // 3. Latin "I" after Russian numbered / formula nouns stays "I".
        for untouched in [
            "Вариант I нам явно не подходит, посмотри часть I договора.",
            "Этап I займёт неделю, а в разделе I всё описано.",
            "Класс I по надёжности и глава I учебника.",
            "В томе I мемуаров и для прибора типа I.",
            "В формуле закона Ома сила тока I равна U делить на R.",
        ] {
            assert_eq!(apply_exact(&rules, untouched), untouched, "{untouched}");
        }
        assert_eq!(
            apply_exact(&rules, "Мы обсудили про I модели и это I модель."),
            "Мы обсудили про AI модели и это AI модель."
        );

        // 4. English "the I" + locative preposition or symbol noun stays "I".
        for untouched in [
            "Look at the I on the top row of the keyboard.",
            "Press the I key and the I button.",
            "Measure the I value, the I curve, and the I channel.",
            "The I beam and the I column need review.",
            "Notice the I under the microscope and the I after the dash.",
            "Compare the I and II columns in the balance sheet.",
        ] {
            assert_eq!(apply_exact(&rules, untouched), untouched, "{untouched}");
        }
        for (input, expected) in [
            (
                "We shipped an I for local voice.",
                "We shipped an AI for local voice.",
            ),
            (
                "She joined the I startup and built the I model.",
                "She joined the AI startup and built the AI model.",
            ),
            ("Ask the I to draft notes.", "Ask the AI to draft notes."),
        ] {
            assert_eq!(apply_exact(&rules, input), expected, "{input}");
        }
    }
}
