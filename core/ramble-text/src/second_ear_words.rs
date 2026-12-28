//! Keeps the second ear from writing a word or a number that neither recognizer wrote.
//!
//! Port of `SecondEarWords.swift`, which is the specification.

use std::collections::HashSet;
use std::ops::Range;

use super::{spelling, Step, Written};
use crate::{en_numbers, ru_numbers};

/// Whether every word of `text` stands, letter for letter, in `first` or
/// `second` — allowing sentence-start case on a word whose other letters are
/// small, and a hyphen from `first` between words that `second` has side by
/// side.
pub fn keeps_only_known_words(text: &str, first: &str, second: &str) -> bool {
    let known = Known::of(first, second);
    whole_words(text).into_iter().all(|word| known.allows(word))
}

/// The places without those that would write a word or a number neither
/// recognizer wrote.
///
/// A place holds letters and digits only, and what joins them to the words
/// beside it stays the first one's. "I'm" with "am" for "m" would become
/// "I'am", "don't" with "do" for "don" would become "do't", and "двести
/// двадцать пять" with "сто" for "двести" would become "сто двадцать пять"
/// (125). There the first one's words stay — and for a broken number, the
/// first one's whole number stays.
pub(super) fn without_inventions(
    places: Vec<Step>,
    second: &Written,
    first: &Written,
    runs: &[Range<usize>],
) -> Vec<Step> {
    let places = without_word_inventions(places, second, first, runs);
    without_invented_numbers(places, second, first, runs)
}

/// Keeps only stretches whose rewritten words all come from `first` or
/// `second` (or `first`'s hyphen between words `second` has side by side).
fn without_word_inventions(
    places: Vec<Step>,
    second: &Written,
    first: &Written,
    runs: &[Range<usize>],
) -> Vec<Step> {
    if places.is_empty() {
        return places;
    }
    let known = Known::of(first.text, second.text);
    let mut left = Vec::with_capacity(places.len());
    let (mut rest, mut from) = (places.as_slice(), 0);
    while !rest.is_empty() {
        let (count, stretch) = next_stretch(rest, first, runs, from);
        let (here, later) = rest.split_at(count);
        let is_heard = |places: &[Step]| {
            let text = rewritten(places, second, first, &stretch, runs);
            whole_words(&text)
                .into_iter()
                .all(|word| known.allows(word))
        };
        if is_heard(here) {
            left.extend_from_slice(here);
        } else if count > 1 {
            let start = left.len();
            for place in here {
                left.push(place.clone());
                if !is_heard(&left[start..]) {
                    left.pop();
                }
            }
        }
        (rest, from) = (later, stretch.end);
    }
    left
}

/// Keeps only places that never make a number neither text has; where one
/// would, our whole number stays while places outside it still apply.
fn without_invented_numbers(
    places: Vec<Step>,
    second: &Written,
    first: &Written,
    runs: &[Range<usize>],
) -> Vec<Step> {
    if places.is_empty() {
        return places;
    }
    let has_number = first.words.iter().any(|w| is_core_number(first, w))
        || places.iter().any(|place| {
            place
                .new
                .clone()
                .any(|word| is_core_number(second, &second.words[word]))
        });
    if !has_number {
        return places;
    }

    let first_num = write_numbers(first.text);
    let second_num = write_numbers(second.text);
    let known = Known::of(&first_num, &second_num);
    let known_spoken = spoken_number_phrases(&first_num, &second_num);

    let is_valid = |candidate: &[Step]| {
        if candidate.is_empty() {
            return true;
        }
        let text = rewritten_full(candidate, second, first, runs);
        let numbered = write_numbers(&text);
        whole_words(&numbered)
            .into_iter()
            .all(|word| known.allows(word))
            && keeps_spoken_numbers(&numbered, &known_spoken)
    };
    if is_valid(&places) {
        return places;
    }

    let groups = number_groups(&places, second, first);
    let mut kept = Vec::with_capacity(places.len());
    for group in groups {
        if !group.is_number || is_valid(&group.places) {
            kept.extend(group.places);
        }
    }
    if is_valid(&kept) {
        return kept;
    }

    // Rare fallback: a place outside a number changed context that decides
    // whether a number is written in digits. Keep every place that stays valid.
    let mut safe = Vec::with_capacity(kept.len());
    for place in kept {
        safe.push(place);
        if !is_valid(&safe) {
            safe.pop();
        }
    }
    safe
}

// Known words and allowed hyphens

struct Known<'a> {
    words: HashSet<&'a str>,
    /// Hyphen edges present in `first`: `("по", '-')` and `('-', "руски")` for
    /// `"по-руски"`.
    first_left: HashSet<(&'a str, char)>,
    first_right: HashSet<(char, &'a str)>,
    /// Maximal runs of words in `second` separated only by whitespace (len >= 2).
    second_runs: Vec<Vec<&'a str>>,
}

impl<'a> Known<'a> {
    fn of(first: &'a str, second: &'a str) -> Self {
        let first_words = whole_words(first);
        let second_spans = whole_word_spans(second);

        let mut words: HashSet<&'a str> =
            HashSet::with_capacity(first_words.len() + second_spans.len());
        let mut first_left = HashSet::new();
        let mut first_right = HashSet::new();
        for word in first_words {
            words.insert(word);
            if let Some((parts, hyphens)) = split_hyphens(word) {
                for (index, &hyphen) in hyphens.iter().enumerate() {
                    first_left.insert((parts[index], hyphen));
                    first_right.insert((hyphen, parts[index + 1]));
                }
            }
        }
        for span in &second_spans {
            words.insert(span.word);
        }

        let mut second_runs = Vec::new();
        let mut current: Vec<&'a str> = Vec::new();
        for (index, span) in second_spans.iter().enumerate() {
            if index > 0 {
                let gap = &second[second_spans[index - 1].range.end..span.range.start];
                let side_by_side = !gap.is_empty() && gap.chars().all(char::is_whitespace);
                if !side_by_side {
                    if current.len() >= 2 {
                        second_runs.push(std::mem::take(&mut current));
                    } else {
                        current.clear();
                    }
                }
            }
            current.push(span.word);
        }
        if current.len() >= 2 {
            second_runs.push(current);
        }

        Self {
            words,
            first_left,
            first_right,
            second_runs,
        }
    }

    fn allows(&self, word: &str) -> bool {
        is_known_word(word, &self.words) || self.is_our_hyphen_side_by_side(word)
    }

    /// Whether `word` puts `first`'s hyphen between words that `second` has
    /// side by side (e.g. "по-руски" + "по русски" -> "по-русски").
    fn is_our_hyphen_side_by_side(&self, word: &str) -> bool {
        let Some((parts, hyphens)) = split_hyphens(word) else {
            return false;
        };
        let has_our_hyphens = hyphens.iter().enumerate().all(|(index, &hyphen)| {
            let left = parts[index];
            let right = parts[index + 1];
            self.has_first_left(left, hyphen, index == 0)
                || self.first_right.contains(&(hyphen, right))
        });
        if !has_our_hyphens {
            return false;
        }
        self.second_runs.iter().any(|run| {
            run.windows(parts.len()).any(|window| {
                same_with_start_case(parts[0], window[0])
                    && parts[1..]
                        .iter()
                        .zip(&window[1..])
                        .all(|(part, other)| part == other)
            })
        })
    }

    fn has_first_left(&self, part: &str, hyphen: char, allow_start_case: bool) -> bool {
        if self.first_left.contains(&(part, hyphen)) {
            return true;
        }
        if !allow_start_case {
            return false;
        }
        let Some(twin) = flipped_first_letter(part) else {
            return false;
        };
        self.first_left.contains(&(twin.as_str(), hyphen))
    }
}

/// Splits `word` on ASCII `-` and non-breaking `\u{2011}` if it has at least
/// one hyphen and no empty part (so `"a--b"` returns `None`).
fn split_hyphens(word: &str) -> Option<(Vec<&str>, Vec<char>)> {
    if !word.contains(['-', '\u{2011}']) {
        return None;
    }
    let mut parts = Vec::new();
    let mut hyphens = Vec::new();
    let mut start = 0;
    for (index, character) in word.char_indices() {
        if matches!(character, '-' | '\u{2011}') {
            let part = &word[start..index];
            if part.is_empty() {
                return None;
            }
            parts.push(part);
            hyphens.push(character);
            start = index + character.len_utf8();
        }
    }
    let tail = &word[start..];
    if tail.is_empty() || hyphens.is_empty() {
        return None;
    }
    parts.push(tail);
    Some((parts, hyphens))
}

/// Whether a word stands among `known`. It may begin with a small or a large
/// letter when its other letters are all small: that depends on where the
/// sentence begins. In "iPhone" or "МГУ" it doesn't.
fn is_known_word(word: &str, known: &HashSet<&str>) -> bool {
    if known.contains(word) {
        return true;
    }
    let Some(other) = flipped_first_letter(word) else {
        return false;
    };
    known.contains(other.as_str())
}

/// Whether `a` and `b` are the same word, allowing a difference only in the
/// case of the first letter when the remaining letters have no uppercase.
fn same_with_start_case(a: &str, b: &str) -> bool {
    if a == b {
        return true;
    }
    let Some(twin) = flipped_first_letter(a) else {
        return false;
    };
    twin == b
}

/// `word` with its first character's case flipped, if none of the remaining
/// characters is uppercase.
fn flipped_first_letter(word: &str) -> Option<String> {
    let mut rest = word.chars();
    let letter = rest.next()?;
    let rest = rest.as_str();
    if rest.contains(char::is_uppercase) {
        return None;
    }
    if letter.is_uppercase() {
        Some(letter.to_lowercase().chain(rest.chars()).collect())
    } else if letter.is_lowercase() {
        Some(letter.to_uppercase().chain(rest.chars()).collect())
    } else {
        None
    }
}

struct WordSpan<'a> {
    word: &'a str,
    range: Range<usize>,
}

/// The words of a text as somebody reads them: "don't", "по-русски", "node.js",
/// "1,500", "C++". The marks around them are left out.
fn whole_words(text: &str) -> Vec<&str> {
    whole_word_spans(text).into_iter().map(|s| s.word).collect()
}

/// Like [`whole_words`], keeping each word's byte range in `text`.
fn whole_word_spans(text: &str) -> Vec<WordSpan<'_>> {
    let mut raw = Vec::new();
    let (mut start, mut before) = (0, None);
    let mut characters = text.char_indices().peekable();
    while let Some((index, character)) = characters.next() {
        let after = characters.peek().map(|&(_, after)| after);
        let joins = |both: fn(char) -> bool| before.is_some_and(both) && after.is_some_and(both);
        let parts = match character {
            '.' => !joins(char::is_alphanumeric),
            ',' | ':' => !joins(char::is_numeric),
            '!' | '?' | ';' | '\u{2026}' | '\u{2013}'..='\u{2015}' => true,
            '"' | '\u{ab}' | '\u{bb}' | '\u{2018}' | '\u{201c}'..='\u{201e}' => true,
            '(' | ')' | '[' | ']' | '{' | '}' | '<' | '>' => true,
            other => other.is_whitespace(),
        };
        if parts {
            raw.push(start..index);
            start = index + character.len_utf8();
        }
        before = Some(character);
    }
    raw.push(start..text.len());

    const TRIM: [char; 5] = ['\'', '\u{2019}', '-', '\u{2011}', '*'];
    raw.into_iter()
        .filter_map(|range| {
            let slice = &text[range.clone()];
            let trimmed_start = slice.len() - slice.trim_start_matches(TRIM).len();
            let trimmed = slice[trimmed_start..].trim_end_matches(TRIM);
            if !trimmed.contains(char::is_alphanumeric) {
                return None;
            }
            let start = range.start + trimmed_start;
            Some(WordSpan {
                word: trimmed,
                range: start..start + trimmed.len(),
            })
        })
        .collect()
}

// Rewriting stretches

/// The first places that are written as one: how many, and the runs they stand
/// in. A place may stand in several, and every place after it that begins in
/// the last of them belongs to it: "северо-и-западный".
fn next_stretch(
    places: &[Step],
    first: &Written,
    runs: &[Range<usize>],
    from: usize,
) -> (usize, Range<usize>) {
    let begin = first.run_of(places[0].old.start, runs, from);
    let (mut end, mut count) = (begin, 0);
    while count < places.len() && first.run_of(places[count].old.start, runs, end) == end {
        end = first.run_of(places[count].old.end - 1, runs, end);
        count += 1;
    }
    (count, begin..end + 1)
}

/// The runs of one stretch with the second one's words in its places.
fn rewritten(
    places: &[Step],
    second: &Written,
    first: &Written,
    stretch: &Range<usize>,
    runs: &[Range<usize>],
) -> String {
    let mut text = String::new();
    let mut cursor = runs[stretch.start].start;
    for place in places {
        text.push_str(&first.text[cursor..first.words[place.old.start].range.start]);
        text.push_str(&spelling(place, second, first));
        cursor = first.words[place.old.end - 1].range.end;
    }
    text.push_str(&first.text[cursor..runs[stretch.end - 1].end]);
    text
}

/// The whole of `first.text` with `places` rewritten.
fn rewritten_full(
    places: &[Step],
    second: &Written,
    first: &Written,
    runs: &[Range<usize>],
) -> String {
    let mut text = String::with_capacity(first.text.len());
    let mut copied = 0;
    let mut done = 0;
    let mut rest = places;
    while !rest.is_empty() {
        let (here, stretch) = next_stretch(rest, first, runs, done);
        let fresh = rewritten(&rest[..here], second, first, &stretch, runs);
        rest = &rest[here..];
        text.push_str(&first.text[copied..runs[stretch.start].start]);
        text.push_str(&fresh);
        copied = runs[stretch.end - 1].end;
        done = stretch.end;
    }
    text.push_str(&first.text[copied..]);
    text
}

// Number words

/// Applies the app's Russian and English number-word writers.
fn write_numbers(text: &str) -> String {
    en_numbers::write(&ru_numbers::write(text))
}

fn is_core_number(written: &Written, word: &super::PlainWord) -> bool {
    let raw = written.text[word.range.clone()].to_lowercase();
    is_core_number_str(&raw)
}

fn is_core_number_str(word: &str) -> bool {
    word.bytes().any(|b| b.is_ascii_digit())
        || ru_numbers::is_number_word(word)
        || en_numbers::is_number_word(word)
}

fn is_number_glue(word: &str) -> bool {
    matches!(
        word,
        "and"
            | "point"
            | "и"
            | "с"
            | "половиной"
            | "четвертью"
            | "целых"
            | "целая"
            | "десятых"
            | "сотых"
            | "тысячных"
            | "точка"
            | "запятая"
            | "a"
            | "an"
            | "o"
            | "to"
            | "past"
            | "half"
            | "quarter"
    )
}

fn is_number_prefix(word: &str) -> bool {
    matches!(
        word,
        "минус" | "плюс" | "minus" | "plus" | "в" | "at" | "от" | "до" | "по"
    )
}

fn is_number_suffix(word: &str) -> bool {
    matches!(
        word,
        "percent"
            | "процент"
            | "процента"
            | "процентов"
            | "dollar"
            | "dollars"
            | "euro"
            | "euros"
            | "pound"
            | "pounds"
            | "cent"
            | "cents"
            | "рубль"
            | "рубля"
            | "рублей"
            | "доллар"
            | "доллара"
            | "долларов"
            | "евро"
            | "am"
            | "pm"
            | "m"
            | "p"
            | "clock"
            | "половиной"
            | "четвертью"
            | "десятых"
            | "сотых"
            | "тысячных"
            | "целых"
    )
}

fn breaks_number_gap(gap: &str) -> bool {
    gap.contains([',', ';', ':', '!', '?', '.', '\u{2026}', '\n'])
}

struct PlaceGroup {
    is_number: bool,
    places: Vec<Step>,
}

/// Partitions `places` so every place inside the same spoken number in `first`
/// is tested as a single group, while places outside numbers stand on their
/// own.
fn number_groups(places: &[Step], second: &Written, first: &Written) -> Vec<PlaceGroup> {
    let count = first.words.len();
    let lower: Vec<String> = first
        .words
        .iter()
        .map(|w| first.text[w.range.clone()].to_lowercase())
        .collect();
    let mut is_num: Vec<bool> = lower.iter().map(|w| is_core_number_str(w)).collect();
    for place in places {
        let touches = place
            .new
            .clone()
            .any(|word| is_core_number(second, &second.words[word]));
        if touches {
            for word in place.old.clone() {
                is_num[word] = true;
            }
        }
    }

    // Bridge words standing between two number words (e.g. "three hundred and
    // ten", "два с половиной") join their span.
    let mut in_span = is_num.clone();
    for i in 0..count {
        if in_span[i] {
            continue;
        }
        let w = lower[i].as_str();
        if i + 1 < count
            && is_num[i + 1]
            && !breaks_number_gap(first.gap_before(i + 1))
            && is_number_prefix(w)
        {
            in_span[i] = true;
            continue;
        }
        if i > 0 && is_num[i - 1] && !breaks_number_gap(first.gap_before(i)) && is_number_suffix(w)
        {
            in_span[i] = true;
            continue;
        }
        if is_number_glue(w) {
            let mut left = i;
            while left > 0
                && !breaks_number_gap(first.gap_before(left))
                && !is_num[left - 1]
                && is_number_glue(&lower[left - 1])
            {
                left -= 1;
            }
            let has_left =
                left > 0 && !breaks_number_gap(first.gap_before(left)) && is_num[left - 1];
            let mut right = i;
            while right + 1 < count
                && !breaks_number_gap(first.gap_before(right + 1))
                && !is_num[right + 1]
                && is_number_glue(&lower[right + 1])
            {
                right += 1;
            }
            let has_right = right + 1 < count
                && !breaks_number_gap(first.gap_before(right + 1))
                && is_num[right + 1];
            if has_left && has_right {
                in_span[i] = true;
            }
        }
    }

    let mut span_id: Vec<Option<usize>> = vec![None; count];
    let mut next_id = 0usize;
    for i in 0..count {
        if !in_span[i] {
            continue;
        }
        let continues =
            i > 0 && span_id[i - 1].is_some() && !breaks_number_gap(first.gap_before(i));
        if continues {
            span_id[i] = span_id[i - 1];
        } else {
            span_id[i] = Some(next_id);
            next_id += 1;
        }
    }

    let mut groups: Vec<PlaceGroup> = Vec::new();
    let mut group_by_span: Vec<Option<usize>> = vec![None; next_id];
    for place in places {
        let touched: Vec<usize> = place.old.clone().filter_map(|word| span_id[word]).collect();
        let Some(&first_span) = touched.first() else {
            groups.push(PlaceGroup {
                is_number: false,
                places: vec![place.clone()],
            });
            continue;
        };
        let target = if let Some(existing) = group_by_span[first_span] {
            existing
        } else {
            let idx = groups.len();
            groups.push(PlaceGroup {
                is_number: true,
                places: Vec::new(),
            });
            idx
        };
        groups[target].places.push(place.clone());
        for id in touched {
            if let Some(other) = group_by_span[id] {
                if other != target {
                    let moved = std::mem::take(&mut groups[other].places);
                    groups[target].places.extend(moved);
                    for slot in &mut group_by_span {
                        if *slot == Some(other) {
                            *slot = Some(target);
                        }
                    }
                }
            }
            group_by_span[id] = Some(target);
        }
    }
    groups
        .into_iter()
        .filter(|group| !group.places.is_empty())
        .collect()
}

/// Spoken compound-number phrases (`["two", "hundred", "five"]`) that appear
/// inside `first_num` or `second_num`, catching rare numbers that the digit
/// writers leave in words (such as two English numbers side by side).
fn spoken_number_phrases(first_num: &str, second_num: &str) -> HashSet<Vec<String>> {
    let mut phrases = HashSet::new();
    for text in [first_num, second_num] {
        collect_spoken_number_phrases(text, &mut phrases);
    }
    phrases
}

fn keeps_spoken_numbers(numbered: &str, known: &HashSet<Vec<String>>) -> bool {
    let mut phrases = HashSet::new();
    collect_spoken_number_phrases(numbered, &mut phrases);
    phrases.iter().all(|phrase| known.contains(phrase))
}

/// Maximal compound-number phrases of length >= 2 (e.g. `["three", "hundred",
/// "five"]`), skipping `"and"` / `"и"` / `"point"` / `"точка"` / `"запятая"`
/// between parts when no clause punctuation separates them.
fn collect_spoken_number_phrases(text: &str, out: &mut HashSet<Vec<String>>) {
    let written = Written::of(text);
    let words: Vec<String> = written
        .words
        .iter()
        .map(|w| written.text[w.range.clone()].to_lowercase())
        .collect();
    let mut current: Vec<String> = Vec::new();
    for (i, word) in words.iter().enumerate() {
        if i > 0 && breaks_number_gap(written.gap_before(i)) {
            if current.len() >= 2 {
                out.insert(std::mem::take(&mut current));
            } else {
                current.clear();
            }
        }
        let is_spoken = !word.bytes().any(|b| b.is_ascii_digit())
            && (ru_numbers::is_number_word(word) || en_numbers::is_number_word(word));
        if is_spoken {
            if let Some(earlier) = current.last() {
                if !can_compound(earlier, word) {
                    if current.len() >= 2 {
                        out.insert(std::mem::take(&mut current));
                    } else {
                        current.clear();
                    }
                }
            }
            current.push(word.clone());
        } else if !matches!(
            word.as_str(),
            "and" | "point" | "и" | "с" | "точка" | "запятая"
        ) {
            if current.len() >= 2 {
                out.insert(std::mem::take(&mut current));
            } else {
                current.clear();
            }
        }
    }
    if current.len() >= 2 {
        out.insert(current);
    }
}

/// Whether two spoken number words can belong to the same number (ruling out
/// a unit `< 10` followed by tens `>= 20`, like `"five"` + `"twenty"` in
/// `"two hundred and five twenty-one"`).
fn can_compound(earlier: &str, later: &str) -> bool {
    if let (Some(a), Some(b)) = (en_numbers::small(earlier), en_numbers::small(later)) {
        return a >= 20 && b < 10;
    }
    true
}
