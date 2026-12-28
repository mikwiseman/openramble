//! The few words a result shows: around the place that was found, on one line.

use std::collections::HashSet;
use std::ops::Range;

use crate::find::Clues;
use crate::text::{fold, Folded};
use crate::{Document, Hit};

/// A passage begins at the start of the sentence holding the first found
/// word, unless that sentence began more than this many characters earlier;
/// then it begins at a word about [`LEAD`] characters before it. A row shows
/// two short lines, and the found word has to stand in them.
const SENTENCE: usize = 36;
const LEAD: usize = 24;
/// How much is shown after the first found word.
const TRAIL: usize = 150;

/// Around the unique spoken pair, otherwise the first of the folded terms.
pub(crate) fn exact(document: &Document, terms: &[String], adjacent: bool) -> Hit {
    let text = Folded::new(&document.text);
    let mut first = terms
        .iter()
        .filter_map(|term| Some((text.ranges(term).next()?, term)))
        .min_by_key(|(range, _)| range.start);
    if adjacent {
        if let Some(pair) = unique_pair(document, &text, terms) {
            first = Some((pair, &terms[0]));
        }
    }
    // Found by its title: the words themselves start at the beginning.
    let Some((range, term)) = first else {
        return opening(document, &text);
    };
    let snippet = snippet(&text.characters, &range);
    let shown = Folded::new(&snippet);
    let marks = terms.iter().flat_map(|term| shown.ranges(term)).collect();
    Hit {
        id: document.id.clone(),
        matches: in_units(&shown.characters, merged(marks)),
        start_ms: start_ms(term, range.start, document, &text),
        snippet,
    }
}

/// Prefer the first word of the only intact phrase in a timed transcript.
/// A space or tab can join its words, but never a line break.
fn unique_pair(document: &Document, text: &Folded, terms: &[String]) -> Option<Range<usize>> {
    let [one, two] = terms else { return None };
    if document.spans.is_empty()
        || one == two
        || !terms.iter().all(|t| t.chars().all(char::is_alphanumeric))
    {
        return None;
    }
    let chars = &text.characters;
    // A soft hyphen or an invisible joiner can sit inside a word.
    let in_word = |c: &char| {
        c.is_alphanumeric()
            || matches!(
                c,
                '_' | '\u{ad}' | '\u{200b}'..='\u{200d}' | '\u{2060}' | '\u{feff}'
            )
    };
    // A folded match can end halfway through a letter ("gros" in "groß").
    let whole =
        |r: &Range<usize>, term: &str| fold(&chars[r.clone()].iter().collect::<String>()) == term;
    let mut following = text.ranges(two).peekable();
    let mut found = None;
    for first in text.ranges(one) {
        while following.peek().is_some_and(|r| r.start <= first.end) {
            following.next();
        }
        let Some(second) = following.peek() else {
            break;
        };
        if chars[..first.start].last().is_some_and(in_word)
            || chars.get(second.end).is_some_and(in_word)
            || !chars[first.end..second.start]
                .iter()
                .all(|c| matches!(c, ' ' | '\t'))
            || !whole(&first, one)
            || !whole(second, two)
        {
            continue;
        }
        if found.replace(first).is_some() {
            return None;
        }
    }
    let first = found?;
    // A variant can keep the earlier start, never supply a new one.
    let earlier = fold(&chars[..first.start].iter().collect::<String>());
    for line in earlier.split(|c| is_newline(c) || ends(c)) {
        let words = line.split(|c: char| !c.is_alphanumeric() && !matches!(c, '\'' | '’'));
        let mut after_first = false;
        for word in words.filter(|word| !word.is_empty()) {
            if after_first && variant(word, two) {
                return None;
            }
            after_first = variant(word, one);
        }
    }
    let mut rest = document.text.as_str();
    for (i, span) in document.spans.iter().enumerate() {
        if i > 0 {
            rest = rest.strip_prefix('\n')?;
        }
        rest = rest.strip_prefix(&span.text)?;
    }
    rest.is_empty().then_some(first)
}

/// Allow attached Hebrew prefixes and changes to a Russian ending (й folds to и).
fn variant(word: &str, term: &str) -> bool {
    if word.starts_with(term) {
        return true;
    }
    if let Some(prefix) = word.strip_suffix(term) {
        return prefix.chars().all(|c| "משהוכלב".contains(c));
    }
    let same = word
        .chars()
        .zip(term.chars())
        .take_while(|(a, b)| a == b)
        .count();
    same >= 3
        && term.chars().count() <= same + 2
        && term.chars().skip(same).all(|c| "аеиоуыэюяь".contains(c))
}

/// Around the sentence that says the most of what was asked.
pub(crate) fn related(document: &Document, clues: &Clues) -> Hit {
    let text = Folded::new(&document.text);
    let mut best: Option<(Range<usize>, f64)> = None;
    let mut said = HashSet::new();
    let mut first: Option<Range<usize>> = None;
    let mut score = 0.0;
    let words = text.words();
    let weights = clues.weigh(&words);
    for ((word, range), weight) in words.into_iter().zip(weights) {
        let ended = first
            .as_ref()
            .is_some_and(|first| ends_sentence(&text.characters[first.end..range.start]));
        if ended {
            if best.as_ref().is_none_or(|(_, most)| score > *most) {
                best = first.take().map(|first| (first, score));
            }
            said.clear();
            first = None;
            score = 0.0;
        }
        if weight == 0.0 {
            continue;
        }
        first.get_or_insert(range);
        if said.insert(word) {
            score += weight;
        }
    }
    if let Some(first) = first {
        if best.as_ref().is_none_or(|(_, most)| score > *most) {
            best = Some((first, score));
        }
    }
    let Some((range, _)) = best else {
        return opening(document, &text);
    };
    let found: String = text.characters[range.clone()].iter().collect();
    let snippet = snippet(&text.characters, &range);
    let shown = Folded::new(&snippet);
    let words = shown.words();
    let weights = clues.weigh(&words);
    let marks = words.into_iter().zip(weights);
    let marks = marks.filter(|(_, weight)| *weight > 0.0);
    Hit {
        id: document.id.clone(),
        matches: in_units(&shown.characters, marks.map(|((_, at), _)| at).collect()),
        start_ms: start_ms(&fold(&found), range.start, document, &text),
        snippet,
    }
}

fn opening(document: &Document, text: &Folded) -> Hit {
    let end = TRAIL.min(text.characters.len());
    let mut snippet = one_line(&text.characters[..end]);
    if end < text.characters.len() {
        snippet.push('…');
    }
    Hit {
        id: document.id.clone(),
        snippet,
        matches: Vec::new(),
        start_ms: None,
    }
}

/// The start of the span holding the same occurrence of `term` as the text
/// does at `place`. When the text was changed since it was spoken, the two no
/// longer count alike and there is no time to give.
fn start_ms(term: &str, place: usize, document: &Document, text: &Folded) -> Option<u64> {
    if document.spans.is_empty() {
        return None;
    }
    let occurrences: Vec<_> = text.ranges(term).collect();
    let wanted = occurrences.iter().position(|range| range.start == place)?;
    let mut seen = 0;
    let mut start = None;
    for span in &document.spans {
        seen += fold(&span.text).matches(term).count();
        if start.is_none() && seen > wanted {
            start = Some(span.start_ms);
        }
    }
    start.filter(|_| seen == occurrences.len())
}

fn snippet(text: &[char], found: &Range<usize>) -> String {
    let mut start = sentence_start(text, found.start);
    if found.start - start > SENTENCE {
        start = found.start.saturating_sub(LEAD);
        // Begin at a whole word, not in the middle of one.
        while start > 0 && start < found.start && !text[start - 1].is_whitespace() {
            start += 1;
        }
    }
    let end = (found.end + TRAIL).min(text.len());
    let mut snippet = one_line(&text[start..end]);
    if start > 0 && sentence_start(text, start + 1) != start {
        snippet.insert(0, '…');
    }
    if end < text.len() {
        snippet.push('…');
    }
    snippet
}

fn one_line(text: &[char]) -> String {
    let text: String = text.iter().collect();
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn is_newline(character: char) -> bool {
    matches!(
        character,
        '\n' | '\r' | '\u{b}' | '\u{c}' | '\u{85}' | '\u{2028}' | '\u{2029}'
    )
}

fn ends(mark: char) -> bool {
    ".!?…".contains(mark)
}

/// Where the sentence holding `index` begins: after the last full stop,
/// question or exclamation mark and the space after it, or after a line break.
fn sentence_start(text: &[char], index: usize) -> usize {
    (1..=index)
        .rev()
        .find(|at| {
            let previous = text[at - 1];
            is_newline(previous) || (previous.is_whitespace() && *at > 1 && ends(text[at - 2]))
        })
        .unwrap_or(0)
}

fn ends_sentence(between: &[char]) -> bool {
    let mark = between.iter().rposition(|character| ends(*character));
    between.iter().any(|character| is_newline(*character))
        || mark.is_some_and(|mark| between[mark..].iter().any(|c| c.is_whitespace()))
}

/// In reading order, and never overlapping: "to" inside "tomorrow" when both
/// were typed.
fn merged(mut ranges: Vec<Range<usize>>) -> Vec<Range<usize>> {
    ranges.sort_by_key(|range| range.start);
    let mut merged: Vec<Range<usize>> = Vec::new();
    for range in ranges {
        match merged.last_mut() {
            Some(last) if range.start < last.end => last.end = last.end.max(range.end),
            _ => merged.push(range),
        }
    }
    merged
}

/// Character positions as UTF-16 ones.
fn in_units(text: &[char], ranges: Vec<Range<usize>>) -> Vec<(usize, usize)> {
    let units = |range: Range<usize>| text[range].iter().map(|c| c.len_utf16()).sum::<usize>();
    let mut at = 0;
    let mut end = 0;
    ranges
        .into_iter()
        .map(|range| {
            let from = at + units(end..range.start);
            at = from + units(range.clone());
            end = range.end;
            (from, at)
        })
        .collect()
}
