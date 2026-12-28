//! The second recognizer's text leads, and the first one guards it.
//!
//! Port of `LeadingEar` in
//! `Packages/DictationCore/Sources/DictationCore/LeadingEar.swift`, which is
//! the specification and says why the rule is what it is. The numbers were
//! chosen together: a change to any of them is another rule.
//!
//! The text is assumed to be NFC, as the recognizers write it; the Mac composes
//! it first.

use std::collections::{BTreeSet, HashMap};

use crate::clean::SENTENCE_ENDING;
use crate::letters::is_word_character;
use crate::whole_numbers;

/// How much the voice in the first one's words must be the person's, when
/// nothing else was heard.
const OWNER: f64 = 0.08;
/// Decibels between the loud and the soft moments of a take: above it the place
/// is quiet.
const QUIET: f64 = 28.0;
/// Up to this share of different words the two heard the same sentence.
const HALF: f64 = 0.5;
/// How much of the likeness of the words both have a hole must reach.
const SAME_VOICE: f64 = 0.6;
/// How sure the first one must be of the words in a hole, on average.
const SURE: f64 = 0.8;
/// Words share a place when they overlap by more than this share of one.
const TOUCH: f64 = 0.3;
/// Seconds in one row of the Lock's numbers.
const STEP: f64 = 0.08;
/// How far around a word its voice is looked for, in seconds.
const EDGE: f64 = 0.16;
/// From this pause on, in seconds, the take is read in pieces.
const PAUSE: f64 = 1.5;
/// How much of a pause stays at each piece, in seconds.
const KEPT: f64 = 0.4;

/// One word of a recognizer, in seconds, and how sure it is of it: 0 to 1.
#[derive(Debug, Clone, PartialEq)]
pub struct HeardWord {
    pub text: String,
    pub start: f64,
    pub end: f64,
    /// Nothing where the recognizer doesn't say; that counts as sure.
    pub certainty: Option<f64>,
}

/// Which rule wrote the text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    /// There are no numbers of the Lock: today's text.
    Unlocked,
    /// The first one heard nothing.
    Silence,
    /// The second one heard nothing, the first one heard the person.
    Filled,
    /// The second one heard nothing, the first one somebody else.
    Stranger,
    /// A quiet place: today's text.
    Quiet,
    /// The second one's words.
    Led,
    /// The second one's words, and the first one's in its holes.
    Repaired,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    pub text: String,
    pub words: Vec<HeardWord>,
    pub reason: Reason,
}

/// The stretches of a take the second one reads, from and to in seconds: all of
/// it, or what is left without the pauses between the first one's words.
pub fn pieces(first: &[HeardWord], length: f64) -> Vec<(f64, f64)> {
    let words: Vec<&HeardWord> = first
        .iter()
        .filter(|word| !letters(&word.text).is_empty())
        .collect();
    let mut pieces = Vec::new();
    let mut start = 0.0_f64;
    for pair in words.windows(2) {
        if pair[1].start - pair[0].end > PAUSE {
            pieces.push((start, start.max(pair[0].end + KEPT)));
            start = pair[1].start - KEPT;
        }
    }
    pieces.push((start, start.max(length)));
    pieces
}

/// The same, and no stretch is longer than `longest`: a longer one is cut in the
/// widest gap between two words of its second half, or without words at the
/// limit.
pub fn pieces_up_to(first: &[HeardWord], length: f64, longest: f64) -> Vec<(f64, f64)> {
    let mut cut = Vec::new();
    for (mut start, end) in pieces(first, length) {
        while end - start > longest {
            let limit = start + longest;
            let mut widest: Option<(f64, f64)> = None;
            for pair in first.windows(2) {
                let middle = (pair[0].end + pair[1].start) / 2.0;
                let gap = pair[1].start - pair[0].end;
                if middle > start + longest / 2.0
                    && middle <= limit
                    && widest.is_none_or(|(wide, _)| gap > wide)
                {
                    widest = Some((gap, middle));
                }
            }
            let place = widest.map_or(limit, |(_, middle)| middle);
            cut.push((start, place));
            start = place;
        }
        cut.push((start, end));
    }
    cut
}

/// Whether the rule is for this take at all: not where it is mostly Latin
/// letters.
pub fn is_for(first: &[HeardWord]) -> bool {
    let words = words_with_letters(first);
    !words.is_empty() && !is_latin(&words)
}

/// Whether the Lock's numbers say that the take was spoken in a quiet place,
/// where the text of today is asked first.
pub fn is_quiet(lock: &[f32]) -> bool {
    Voice::new(lock).spread() > QUIET
}

/// A missing helper cannot justify deleting individual words. Every word
/// needs two voiced stranger rows and no owner signal anywhere in the take.
pub fn only_strangers(words: &[HeardWord], lock: &[f32]) -> bool {
    if words.is_empty() || lock.is_empty() || !lock.chunks_exact(4).remainder().is_empty() {
        return false;
    }
    let rows = lock.len() / 4;
    if !lock
        .chunks_exact(4)
        .all(|r| (f64::from(r[0]) + f64::from(r[1])) / 2.0 < OWNER)
    {
        return false;
    }
    words.iter().all(|word| {
        if !(word.start >= 0.0 && word.end > word.start && word.end <= rows as f64 * STEP) {
            return false;
        }
        let begin = (word.start / STEP + 1e-9).floor() as usize;
        let end = rows.min((word.end / STEP - 1e-9).ceil() as usize);
        (begin..end).filter(|&i| lock[4 * i + 3] > 0.0).count() >= 2
    })
}

/// Average wide likeness among the loudest fifth of voiced 80 ms steps.
/// Include all steps tied at the interpolated 80th percentile.
pub(crate) fn loudest(lock: &[f32], voiced_above: f32) -> Option<f64> {
    let voiced = lock.chunks_exact(4).filter(|r| r[3] > voiced_above);
    let mut levels = voiced.clone().map(|r| f64::from(r[2])).collect::<Vec<_>>();
    levels.sort_by(f64::total_cmp);
    let last = levels.len().checked_sub(1)?;
    let place = 0.8 * last as f64;
    let i = place as usize;
    let part = place - i as f64;
    let (a, b) = (levels[i], levels[(i + 1).min(last)]);
    let border = if part >= 0.5 {
        b - (1.0 - part) * (b - a)
    } else {
        a + part * (b - a)
    };
    let mut count = 0;
    let mut sum = 0.0;
    for row in voiced.filter(|row| f64::from(row[2]) >= border) {
        count += 1;
        sum += f64::from(row[1]);
    }
    (count > 0).then(|| sum / count as f64)
}

pub fn is_drowned_out(lock: &[f32]) -> bool {
    loudest(lock, 0.).is_some_and(|level| level <= 0.4)
}

pub fn is_person(likeness: f32) -> bool {
    likeness.is_finite() && likeness >= 0.5
}

/// The second one's words from all pieces, made ready for `write`: a piece ends
/// no sentence where the first one goes on, and the first one's words at the
/// places of `keeping` stand where the second one writes what it hears.
pub fn prepared(
    pieces: &[Vec<HeardWord>],
    first: &[HeardWord],
    keeping: &BTreeSet<usize>,
) -> Vec<HeardWord> {
    let mut leading: Vec<Word> = Vec::new();
    let mut ends = Vec::new();
    for piece in pieces {
        let words = words_with_letters(piece);
        if !words.is_empty() && !leading.is_empty() {
            ends.push(leading.len() - 1);
        }
        leading.extend(words);
    }
    if !ends.is_empty() || !keeping.is_empty() {
        let guarding = words_with_letters(first);
        let stands: Vec<bool> = first
            .iter()
            .enumerate()
            .filter(|(_, word)| !letters(&word.text).is_empty())
            .map(|(place, _)| keeping.contains(&place))
            .collect();
        let pairs = pairs(&leading, &guarding);
        join(&mut leading, &guarding, &ends, &pairs);
        keep(&stands, &guarding, &mut leading, &pairs);
    }
    leading.into_iter().map(|word| word.heard).collect()
}

/// The marks of the first one where a piece ends inside its sentence.
fn join(leading: &mut [Word], guarding: &[Word], ends: &[usize], pairs: &[(usize, usize)]) {
    let partner: HashMap<usize, usize> = pairs.iter().copied().collect();
    for &end in ends {
        let (Some(&before), Some(&after)) = (partner.get(&end), partner.get(&(end + 1))) else {
            continue;
        };
        if after != before + 1
            || leading[end + 1].letters != guarding[after].letters
            || ends_sentence(&guarding[before].heard.text)
            || !ends_sentence(&leading[end].heard.text)
        {
            continue;
        }
        let (word, _) = split_marks(&leading[end].heard.text);
        let (_, marks) = split_marks(&guarding[before].heard.text);
        leading[end].heard.text = format!("{word}{marks}");
        let goes_on = guarding[after]
            .heard
            .text
            .chars()
            .find(|&c| is_word_character(c))
            .is_some_and(char::is_lowercase);
        if goes_on {
            leading[end + 1].heard.text = with_small_letter(&leading[end + 1].heard.text);
        }
    }
}

/// Guarding words that `stands` say must stay take the place of what the
/// leading ones have there.
fn keep(stands: &[bool], guarding: &[Word], leading: &mut Vec<Word>, pairs: &[(usize, usize)]) {
    let mut places = Vec::new();
    let mut index = 0;
    while index < guarding.len() {
        if !stands[index] {
            index += 1;
            continue;
        }
        let begin = index;
        while index < guarding.len() && stands[index] {
            index += 1;
        }
        let from = pairs
            .iter()
            .rfind(|&&(_, g)| g < begin)
            .map_or(0, |&(l, _)| l + 1);
        let to = pairs
            .iter()
            .find(|&&(_, g)| g >= index)
            .map_or(leading.len(), |&(l, _)| l);
        let is_there = |place: usize| {
            pairs
                .iter()
                .any(|&(l, g)| l == place && (begin..index).contains(&g))
                || guarding[begin..index]
                    .iter()
                    .any(|word| shares_a_place(&leading[place], word))
        };
        let there: Vec<usize> = (from..to.max(from))
            .filter(|&place| is_there(place))
            .collect();
        let (Some(&low), Some(&high)) = (there.first(), there.last()) else {
            continue;
        };
        let same = leading[low..=high]
            .iter()
            .map(|word| &word.letters)
            .eq(guarding[begin..index].iter().map(|word| &word.letters));
        if !same {
            places.push((low..high + 1, begin..index));
        }
    }
    for (old, new) in places.into_iter().rev() {
        leading.splice(old, guarding[new].iter().cloned());
    }
}

/// What is written.
///
/// `second` are the words of the second recognizer, taught the voice; `first`
/// those of the first one with Voice Lock, with certainties; `lock` the Lock's
/// four numbers for every 80 ms: likeness to the person near and wide, loudness
/// as a power of ten, voice or not. `today` is the text as it is written
/// without this rule, with its words.
pub fn write(
    second: &[HeardWord],
    first: &[HeardWord],
    lock: &[f32],
    today: &str,
    todays_words: &[HeardWord],
) -> Outcome {
    let todays = |reason| Outcome {
        text: today.to_string(),
        words: todays_words.to_vec(),
        reason,
    };
    if lock.len() < 4 {
        return todays(Reason::Unlocked);
    }
    let guarding = words_with_letters(first);
    let mut leading = words_with_letters(second);
    if guarding.is_empty() {
        return nothing(Reason::Silence);
    }
    if is_latin(&leading) && !is_latin(&guarding) {
        leading.clear();
    }
    let voice = Voice::new(lock);
    if leading.is_empty() {
        return if voice.likeness(guarding.iter()) >= OWNER {
            outcome(guarding.iter(), Reason::Filled)
        } else {
            nothing(Reason::Stranger)
        };
    }
    if voice.spread() > QUIET && !today.trim().is_empty() && difference(&leading, today) <= HALF {
        return todays(Reason::Quiet);
    }
    repaired(&leading, &guarding, &voice)
}

/// `words` with the long numbers of the guarding ones (`whole_numbers`); nothing
/// where nothing is exchanged. Only an added number is looked at for the voice,
/// so `usual` has to come from the words as they were heard.
fn with_whole_numbers(
    words: &[Word],
    guarding: &[Word],
    voice: &Voice,
    usual: f64,
) -> Option<Vec<Word>> {
    let mut partners = vec![None; words.len()];
    for (place, partner) in pairs(words, guarding) {
        partners[place] = Some(partner);
    }
    let mut places = whole_numbers::places(&plain(words), &partners, &plain(guarding), |number| {
        voice.likeness(number.iter().map(|&token| &guarding[token])) >= SAME_VOICE * usual
    });
    places.retain(|place| !place.is_same);
    if places.is_empty() {
        return None;
    }
    let mut whole = words.to_vec();
    for place in places {
        let number: Vec<&Word> = place.number.iter().map(|&token| &guarding[token]).collect();
        let said: Vec<&str> = number.iter().map(|word| word.heard.text.as_str()).collect();
        let old: Vec<&Word> = words[place.words.clone()].iter().collect();
        let written: Vec<&str> = old.iter().map(|word| word.heard.text.as_str()).collect();
        let (texts, is_in_place) = whole_numbers::texts(&said, &written);
        // A code replacing its last fragment cannot start before the
        // intervening word. Retain the fragment's clock only in that case.
        let index = place.words.start;
        let slot = (!is_in_place
            && number.len() == 1
            && old.len() == 1
            && index > 0
            && number[0].heard.start < words[index - 1].heard.start
            && old[0].heard.start >= words[index - 1].heard.start)
            .then(|| (old[0].heard.start, old[0].heard.end));
        let number = if is_in_place { old } else { number };
        let number = number.into_iter().zip(texts).map(|(word, text)| {
            let mut heard = word.heard.clone();
            if let Some((start, end)) = slot {
                heard.start = start;
                heard.end = end;
            }
            Word {
                letters: letters(&text),
                heard: HeardWord { text, ..heard },
            }
        });
        whole.splice(place.words, number);
    }
    Some(whole)
}

fn plain(words: &[Word]) -> Vec<whole_numbers::Word> {
    words
        .iter()
        .map(|word| whole_numbers::Word {
            letters: word.letters.clone(),
            time: (word.heard.start, word.heard.end.max(word.heard.start)),
            is_amount: whole_numbers::is_amount(&word.heard.text),
        })
        .collect()
}

/// The leading words, with the guarding ones where they left a hole.
fn repaired(leading: &[Word], guarding: &[Word], voice: &Voice) -> Outcome {
    let pairs = pairs(leading, guarding);
    let partner: HashMap<usize, usize> = pairs.iter().map(|&(l, g)| (g, l)).collect();
    let usual = if pairs.is_empty() {
        voice
            .likeness(leading.iter())
            .max(voice.likeness(guarding.iter()))
    } else {
        voice.likeness(pairs.iter().map(|&(l, _)| &leading[l]))
    };
    let long = whole_numbers::long(&plain(guarding), &plain(leading));
    // A filled word tied with its following neighbour goes just before it.
    let mut placed: Vec<(f64, isize, &Word)> = leading
        .iter()
        .map(|word| (word.heard.start, 0, word))
        .collect();
    let mut is_repaired = false;
    let mut index = 0;
    while index < guarding.len() {
        if partner.contains_key(&index) {
            index += 1;
            continue;
        }
        let begin = index;
        while index < guarding.len() && !partner.contains_key(&index) {
            index += 1;
        }
        let places: Vec<usize> = (begin..index)
            .filter(|&place| {
                let is_there = |other| shares_a_place(&guarding[place], other);
                !leading.iter().any(is_there)
            })
            .collect();
        let missing: Vec<&Word> = places.iter().map(|&place| &guarding[place]).collect();
        let is_sure = |missing: &[&Word]| {
            let sum: f64 = missing
                .iter()
                .map(|word| word.heard.certainty.unwrap_or(1.0))
                .sum();
            sum / missing.len() as f64 >= SURE
        };
        if missing.is_empty()
            || voice.likeness(missing.iter().copied()) < SAME_VOICE * usual
            || !is_sure(&missing)
        {
            continue;
        }
        // It is looked at as it was heard. A long number in it has a rule of its
        // own.
        let hole: Vec<&Word> = places
            .into_iter()
            .filter(|place| !long.contains(place))
            .map(|place| &guarding[place])
            .collect();
        if hole.is_empty() {
            continue;
        }
        is_repaired = true;
        // Between its neighbours that both have, whatever the times say.
        let after = pairs
            .iter()
            .filter(|&&(_, g)| g < begin)
            .map(|&(l, _)| leading[l].heard.end)
            .reduce(f64::max)
            .unwrap_or(-1.0);
        let before = pairs
            .iter()
            .filter(|&&(_, g)| g >= index)
            .map(|&(l, _)| leading[l].heard.start)
            .reduce(f64::min)
            .unwrap_or(1e9);
        let count = hole.len() as isize;
        for (number, word) in hole.into_iter().enumerate() {
            let time = word.heard.start.max(after).min(before);
            let rank = if time == before && after < before {
                number as isize - count
            } else {
                number as isize + 1
            };
            placed.push((time, rank, word));
        }
    }
    placed.sort_by(|one, other| one.0.total_cmp(&other.0).then(one.1.cmp(&other.1)));
    // Keep actual overlapping words. A filled word needs its sort time
    // only if its original start would run backwards across a neighbour.
    let mut words: Vec<Word> = Vec::with_capacity(placed.len());
    for (i, &(time, rank, word)) in placed.iter().enumerate() {
        let mut copy = word.clone();
        if rank != 0
            && (words
                .last()
                .is_some_and(|w| w.heard.start > word.heard.start)
                || placed
                    .get(i + 1)
                    .is_some_and(|next| word.heard.start > next.0))
        {
            copy.heard.start = time;
            copy.heard.end = time + (word.heard.end - word.heard.start).max(0.0);
        }
        words.push(copy);
    }
    let whole = with_whole_numbers(&words, guarding, voice, usual);
    let reason = if is_repaired || whole.is_some() {
        Reason::Repaired
    } else {
        Reason::Led
    };
    outcome(whole.as_ref().unwrap_or(&words).iter(), reason)
}

fn shares_a_place(word: &Word, other: &Word) -> bool {
    let (one, other) = (&word.heard, &other.heard);
    one.end.min(other.end) - one.start.max(other.start) > TOUCH * (one.end - one.start)
}

fn nothing(reason: Reason) -> Outcome {
    Outcome {
        text: String::new(),
        words: Vec::new(),
        reason,
    }
}

fn outcome<'a>(words: impl Iterator<Item = &'a Word>, reason: Reason) -> Outcome {
    let words: Vec<HeardWord> = words.map(|word| word.heard.clone()).collect();
    let texts: Vec<&str> = words.iter().map(|word| word.text.as_str()).collect();
    Outcome {
        text: texts.join(" "),
        words,
        reason,
    }
}

#[derive(Clone)]
struct Word {
    heard: HeardWord,
    letters: Vec<char>,
}

fn words_with_letters(words: &[HeardWord]) -> Vec<Word> {
    words
        .iter()
        .map(|word| Word {
            heard: word.clone(),
            letters: letters(&word.text),
        })
        .filter(|word| !word.letters.is_empty())
        .collect()
}

/// The word up to its last letter, and the marks behind it.
pub(crate) fn split_marks(word: &str) -> (&str, &str) {
    let end = word
        .char_indices()
        .rfind(|&(_, c)| is_word_character(c))
        .map_or(0, |(place, c)| place + c.len_utf8());
    word.split_at(end)
}

fn ends_sentence(word: &str) -> bool {
    split_marks(word).1.contains(SENTENCE_ENDING)
}

fn with_small_letter(word: &str) -> String {
    match word.char_indices().find(|&(_, c)| is_word_character(c)) {
        Some((place, c)) => {
            let small: String = c.to_lowercase().collect();
            format!("{}{small}{}", &word[..place], &word[place + c.len_utf8()..])
        }
        None => word.to_string(),
    }
}

/// Small letters and digits without marks, "ё" as "е"; a hyphen stays between
/// two of them.
pub(crate) fn letters(word: &str) -> Vec<char> {
    let all: Vec<char> = word.to_lowercase().replace('ё', "е").chars().collect();
    let is_letter =
        |place: usize| -> bool { all.get(place).is_some_and(|&c| is_word_character(c)) };
    (0..all.len())
        .filter(|&place| {
            is_letter(place)
                || all[place] == '-' && place > 0 && is_letter(place - 1) && is_letter(place + 1)
        })
        .map(|place| all[place])
        .collect()
}

/// More than half of the words have a letter from a to z.
fn is_latin(words: &[Word]) -> bool {
    let latin = words
        .iter()
        .filter(|word| word.letters.iter().any(char::is_ascii_lowercase))
        .count();
    latin * 2 > words.len()
}

/// The share of words in which a text differs from the leading ones.
fn difference(words: &[Word], text: &str) -> f64 {
    let own: Vec<&[char]> = words.iter().map(|word| word.letters.as_slice()).collect();
    let other: Vec<Vec<char>> = text
        .split_whitespace()
        .map(letters)
        .filter(|word| !word.is_empty())
        .collect();
    let other: Vec<&[char]> = other.iter().map(Vec::as_slice).collect();
    distance(&own, &other) as f64 / own.len().max(other.len()).max(1) as f64
}

/// The fewest replacements, insertions and deletions between the two.
pub(crate) fn distance<T: PartialEq>(one: &[T], other: &[T]) -> usize {
    let mut row: Vec<usize> = (0..=other.len()).collect();
    for (i, element) in one.iter().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        for (j, candidate) in other.iter().enumerate() {
            let above = row[j + 1];
            row[j + 1] = (above + 1)
                .min(row[j] + 1)
                .min(diagonal + usize::from(element != candidate));
            diagonal = above;
        }
    }
    row[other.len()]
}

/// Which words of the two stand for the same place, in order and one to one:
/// first the leading one, then the guarding one. The letters count; the time
/// breaks ties.
#[allow(clippy::float_cmp)] // the way back asks which sum was taken, not which is close
fn pairs(leading: &[Word], guarding: &[Word]) -> Vec<(usize, usize)> {
    let values: Vec<Vec<f64>> = leading
        .iter()
        .map(|word| guarding.iter().map(|other| value(word, other)).collect())
        .collect();
    let mut best = vec![vec![0.0_f64; guarding.len() + 1]; leading.len() + 1];
    for i in 0..leading.len() {
        for j in 0..guarding.len() {
            best[i + 1][j + 1] = best[i][j + 1]
                .max(best[i + 1][j])
                .max(best[i][j] + values[i][j]);
        }
    }
    let mut pairs = Vec::new();
    let (mut i, mut j) = (leading.len(), guarding.len());
    while i > 0 && j > 0 {
        let value = values[i - 1][j - 1];
        if value > 0.0 && best[i][j] == best[i - 1][j - 1] + value {
            pairs.push((i - 1, j - 1));
            i -= 1;
            j -= 1;
        } else if best[i][j] == best[i - 1][j] {
            i -= 1;
        } else {
            j -= 1;
        }
    }
    pairs.reverse();
    pairs
}

/// What it is worth to take two words for the same; below nothing: never.
fn value(one: &Word, other: &Word) -> f64 {
    let apart =
        (one.heard.start.max(other.heard.start) - one.heard.end.min(other.heard.end)).max(0.0);
    if apart >= 1.2 {
        return -1.0;
    }
    let alike = if one.letters == other.letters {
        1.0
    } else {
        let longest = one.letters.len().max(other.letters.len());
        1.0 - distance(&one.letters, &other.letters) as f64 / longest as f64
    };
    if alike >= 0.5 || apart < 0.12 {
        alike + 0.3 - 0.3 * apart
    } else {
        -1.0
    }
}

/// The Lock's numbers, one row for every 80 ms.
struct Voice {
    rows: Vec<[f64; 4]>,
}

impl Voice {
    fn new(lock: &[f32]) -> Self {
        let rows = lock
            .chunks_exact(4)
            .map(|row| [row[0], row[1], row[2], row[3]].map(f64::from))
            .collect();
        Self { rows }
    }

    /// How much the voice in these words is the person's: the middle of the
    /// near and the wide likeness over their voiced moments.
    fn likeness<'a>(&self, words: impl Iterator<Item = &'a Word>) -> f64 {
        let mut moments = BTreeSet::new();
        for word in words {
            let begin = ((word.heard.start - EDGE) / STEP) as i64;
            let end = ((word.heard.end + EDGE) / STEP) as i64 + 1;
            moments.extend(begin.max(0) as usize..self.rows.len().min(end.max(0) as usize));
        }
        let all: Vec<&[f64; 4]> = moments
            .into_iter()
            .map(|moment| &self.rows[moment])
            .collect();
        let voiced: Vec<&[f64; 4]> = all.iter().copied().filter(|row| row[3] > 0.0).collect();
        let heard = if voiced.is_empty() { all } else { voiced };
        if heard.is_empty() {
            return 0.0;
        }
        let average =
            |column: usize| heard.iter().map(|row| row[column]).sum::<f64>() / heard.len() as f64;
        (average(0) + average(1)) / 2.0
    }

    /// Decibels between the loud moments (95 of 100) and the soft ones (10).
    fn spread(&self) -> f64 {
        let mut sorted: Vec<f64> = self.rows.iter().map(|row| row[2]).collect();
        sorted.sort_by(f64::total_cmp);
        let Some(last) = sorted.len().checked_sub(1) else {
            return 0.0;
        };
        let percentile = |share: f64| {
            let place = last as f64 * share;
            let below = place as usize;
            let above = sorted[(below + 1).min(last)];
            sorted[below] + (above - sorted[below]) * (place - below as f64)
        };
        20.0 * (percentile(0.95) - percentile(0.10))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_strangers_requires_voice_at_every_word() {
        let words = [0.0, 0.5].map(|start| HeardWord {
            text: "слово".into(),
            start,
            end: start + 0.4,
            certainty: None,
        });
        let mut lock = [0.02, 0.02, -0.5, 1.0].repeat(12);
        assert!(only_strangers(&words, &lock));
        for row in lock[24..].chunks_exact_mut(4) {
            row[3] = 0.0;
        }
        assert!(!only_strangers(&words, &lock));
        assert!(!only_strangers(&words, &lock[..24]));
        assert!(!only_strangers(&[], &lock));
        lock[0] = 0.7;
        lock[1] = 0.7;
        assert!(!only_strangers(&words[..1], &lock));
    }

    #[test]
    fn an_ordinal_does_not_split_the_following_code() {
        let word = |text: &str, start, end| HeardWord {
            text: text.into(),
            start,
            end,
            certainty: Some(0.95),
        };
        let first = [
            word("первый", 0.54, 0.80),
            word("пять", 0.89, 0.95),
            word("шесть", 0.95, 1.01),
            word("семь", 1.01, 1.07),
            word("восемь", 1.07, 1.13),
        ];
        let second = [word("первый", 0.95, 1.20), word("5678", 1.22, 1.47)];
        let lock = [0.7, 0.7, -0.5, 1.0].repeat(24);
        let answer = write(&second, &first, &lock, "", &[]);
        assert_eq!(answer.text, "первый 5678");
        let part = write(&second, &first[..2], &lock, "", &[]);
        assert_eq!(part.text, "первый пять 5678");
    }
}
