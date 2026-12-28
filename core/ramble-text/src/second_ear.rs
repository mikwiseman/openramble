//! A second recognizer that may respell a word the first one was unsure of.
//!
//! Port of `SecondEar` in
//! `Packages/DictationCore/Sources/DictationCore/SecondEar.swift`, which is the
//! specification and says why the rule is what it is. The numbers and the way
//! the two texts are laid side by side were measured together: a change to
//! either is another rule.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::hash::Hash;
use std::ops::Range;

use crate::cyrillic::{is_not_russian, is_russian_letter};
use crate::dictionary::{is_inflectable, DictionaryReplacement, ENDINGS};
use crate::letters::is_word_character;
use crate::shared_runs::shared_runs;

#[path = "second_ear_words.rs"]
mod words;

pub use words::keeps_only_known_words;

/// From this certainty of its least certain piece on, a word stays.
pub const CERTAIN: f64 = 0.98;
/// What means something by itself, unlike a comma or a hyphen.
const SIGNS: &str = "%$€£₽¥°№#@&+=_/\\*~^<>|";
/// How many words a place may grow by.
const GROWTH: usize = 2;
/// From this share of the letters on, fewer words are the same words.
const WHOLE: f64 = 0.9;
/// Words that turn a sentence around. "Don't" ends in one as well: see
/// [`Written::says_no`].
const NOES: [&str; 9] = [
    "не", "ни", "нет", "без", "not", "no", "never", "cannot", "without",
];
/// What they are inside a Russian word: "неправ", "никто", "бесполезно".
const BEGINNINGS_OF_NO: [&str; 4] = ["не", "ни", "без", "бес"];
/// How a recognizer marks the beginning of a word in its vocabulary.
const WORD_START: char = '\u{2581}';

/// A text of fewer words doesn't say which language it is in.
const FEWEST_ENGLISH_WORDS: usize = 4;

/// How much less likely than its own words the first recognizer may find those
/// of the second, in the sound of the place: natural logarithm, over all frames.
/// One limit for every language.
const REACH: f64 = 12.0;
/// Milliseconds in one frame of the first recognizer.
const FRAME: i64 = 80;
/// How long a place at the end of a take is listened to after the last word.
const AFTER: i64 = 1_600;

/// How many frames the first recognizer makes of a take of so many
/// milliseconds: one for every eight of its steps of 10 ms, and one for a rest.
const fn frames_in(milliseconds: i64) -> i64 {
    (milliseconds / 10 + 7) / 8
}

/// A language that has a second recognizer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Language {
    Russian,
    English,
}

/// One token of the recognizer as it is in its vocabulary.
#[derive(Debug, Clone, PartialEq)]
pub struct Piece {
    pub text: String,
    /// 0 to 1.
    pub certainty: f64,
}

/// One word of a take, in seconds.
#[derive(Debug, Clone, PartialEq)]
pub struct TimedWord {
    pub text: String,
    pub start: f64,
    pub end: f64,
}

/// One stretch of words that was written anew: which of the words that came
/// in, and which of the words that go out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Change {
    pub was: Range<usize>,
    pub now: Range<usize>,
}

/// The first recognizer as the judge: how well it finds a text in the take it
/// has just read.
///
/// It knows the person's voice, so a stranger's word scores far below what it
/// wrote itself, and the right word for one it was unsure of doesn't.
pub struct Listener<'a> {
    /// A text, from and to in milliseconds: the logarithm of its likelihood for
    /// each frame, or nothing.
    pub score: &'a dyn Fn(&str, i64, i64) -> Option<f32>,
    /// How long the take is, in milliseconds.
    pub length: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    /// The first one's text, byte for byte outside the changes.
    pub text: String,
    /// The same words, with their times. Empty when none came in.
    pub words: Vec<TimedWord>,
    pub changes: Vec<Change>,
    /// Whether the two texts had enough in common to be compared.
    pub heard_other: bool,
}

/// Whether the second recognizer has anything to say about `text`.
///
/// The measured rule asks it as soon as a Russian letter is there
/// ([`has_russian_letter`]). It knows Russian only, and Bulgarian words that
/// sound like Russian ones were respelled as those, so a text in another
/// language with the same letters is left alone.
pub fn asks(text: &str) -> bool {
    has_russian_letter(text) && !is_not_russian(text)
}

/// Whose second recognizer may be asked about `text`, if anybody's.
///
/// English shares its letters with twenty other languages, so a short text is
/// left alone, and for a longer one `is_english` decides, which the system can
/// tell better than a list of words.
pub fn language_of(text: &str, is_english: impl Fn(&str) -> bool) -> Option<Language> {
    if has_russian_letter(text) {
        return (!is_not_russian(text)).then_some(Language::Russian);
    }
    let is_long_enough = plain_words(text).len() >= FEWEST_ENGLISH_WORDS;
    let is_latin = text.chars().all(|c| !c.is_alphabetic() || is_latin(c));
    (is_long_enough && is_latin && is_english(text)).then_some(Language::English)
}

/// Desktop systems without Apple's language recognizer use the same signs
/// of English as cleanup. Latin letters or an English keyboard alone are
/// insufficient. The four-word and script checks still apply.
pub fn desktop_language(text: &str) -> Option<Language> {
    language_of(text, |text| {
        text.split_whitespace().any(|word| {
            let word = word
                .trim_matches(|c: char| !c.is_alphabetic())
                .to_ascii_lowercase();
            crate::clean::ENGLISH_MARKERS.contains(&word.as_str())
        })
    })
}

/// A letter of the Latin blocks, with or without a mark over it.
fn is_latin(letter: char) -> bool {
    matches!(letter, '\0'..='\u{24f}' | '\u{300}'..='\u{36f}' | '\u{1e00}'..='\u{1eff}')
}

/// Who is asked in the rule as it was measured.
fn has_russian_letter(text: &str) -> bool {
    text.chars().any(is_russian_letter)
}

/// The words of `text` that must not change, counted among its plain words:
/// every taught entry that stands there, spoken or written, and every word the
/// dictionary steps rewrite.
///
/// `after_dictionary` is what the pipeline made of the same text. A command at
/// the end is cut there, so it is kept too.
pub fn keeping(
    text: &str,
    after_dictionary: &str,
    taught: &[DictionaryReplacement],
) -> BTreeSet<usize> {
    let words = letters_of(text);
    let mut kept = BTreeSet::new();
    for step in steps(&words, &letters_of(after_dictionary)) {
        if !step.same {
            kept.extend(step.old);
        }
    }
    // A person may teach thousands of words and a take holds a few of them.
    let openings: HashSet<Opening> = words
        .iter()
        .map(|word| first_two(word.iter().copied()))
        .collect();
    for entry in taught {
        for form in [&entry.spoken, &entry.written] {
            if !openings.contains(&opening(form)) {
                continue;
            }
            for place in places_of(form, entry.inflects, &words) {
                kept.extend(place);
            }
        }
    }
    kept
}

/// Last check after *both* readings and the proposed correction have gone
/// through the same pipeline. Mirrors `SecondEarSource.mayReplace` with `other`.
pub fn may_replace(
    text: &str,
    first: &crate::Run,
    revised: &crate::Run,
    other: &crate::Run,
) -> bool {
    may_replace_opt(text, first, revised, Some(other))
}

/// Same as [`may_replace`], with an optional `other` run (`from: nil` when
/// called from `SecondEarSource.mayLead`).
pub fn may_replace_opt(
    text: &str,
    first: &crate::Run,
    revised: &crate::Run,
    other: Option<&crate::Run>,
) -> bool {
    let breaks = |s: &str| {
        s.matches([
            '\n', '\r', '\u{b}', '\u{c}', '\u{85}', '\u{2028}', '\u{2029}',
        ])
        .count()
    };
    let (a, b) = (&first.output, &revised.output);
    if a.command != b.command
        || breaks(&a.text) != breaks(&b.text)
        || a.text.is_empty() != b.text.is_empty()
    {
        return false;
    }
    let before = Written::of(&first.provenance.after_dictionary);
    let after = Written::of(&revised.provenance.after_dictionary);
    if !keeps_take_backs(&before, &after) {
        return false;
    }
    // Keep every replacement, in order, even a name inserted twice.
    let before = before.letters();
    let after = after.letters();
    let mut rest = &after[..];
    let raw = letters_of(text);
    let raw: Vec<&[char]> = raw.iter().map(Vec::as_slice).collect();
    for step in steps(&raw, &before) {
        if !step.same && !step.new.is_empty() {
            let name = &before[step.new];
            let Some(start) = rest.windows(name.len()).position(|words| words == name) else {
                return false;
            };
            rest = &rest[start + name.len()..];
        }
    }
    if let Some(other) = other {
        if !keeps_only_known_words(&b.text, &a.text, &other.output.text) {
            return false;
        }
    }
    true
}

/// What the take says once the second recognizer has been asked.
///
/// `words` is `text` cut at its white space, with times, or nothing. Words that
/// are not the text change nothing: their times would be wrong. `pieces` is
/// every token of the first recognizer in order, `other` what the second one
/// wrote, `language` whose second one that was, `kept` what [`keeping`] gave,
/// and `in_pieces` says whether the second one read the take piece by piece.
///
/// With a `listener` the first one decides by ear, and it doesn't matter
/// whether the words sound alike or the texts have much in common. Its own
/// words stay where the second one has fewer, as in pieces. It needs the times
/// of the words: without them the rule is the one without it.
#[allow(clippy::too_many_arguments)]
pub fn respell(
    text: &str,
    words: &[TimedWord],
    pieces: &[Piece],
    other: &str,
    language: Language,
    kept: &BTreeSet<usize>,
    in_pieces: bool,
    listener: Option<&Listener>,
) -> Outcome {
    // The engine times a mark it doesn't write, a dash between two words: that
    // word is empty and stands nowhere in the text.
    let words: Vec<TimedWord> = words
        .iter()
        .filter(|word| !word.text.trim().is_empty())
        .cloned()
        .collect();
    let words = words.as_slice();
    let unchanged = |heard_other| Outcome {
        text: text.to_string(),
        words: words.to_vec(),
        changes: Vec::new(),
        heard_other,
    };
    let runs = runs(text);
    let spelled = words.iter().map(|word| word.text.trim());
    if !words.is_empty() && !spelled.eq(runs.iter().map(|run| &text[run.clone()])) {
        return unchanged(false);
    }

    let (first, second) = (Written::of(text), Written::of(other));
    let steps = steps(&first.letters(), &second.letters());
    let shared: usize = steps.iter().filter(|s| s.same).map(|s| s.old.len()).sum();
    let is_near = language == Language::English && are_near(&first.letters(), &second.letters());
    let listener = listener.filter(|_| !words.is_empty());
    if listener.is_none() && !is_near && shared * 2 < first.words.len().max(1) {
        return unchanged(false);
    }

    let certainty = certainties(&first.words, pieces);
    let repeats = repeated_phrases(&steps, &first, &second);
    let last = steps.len().saturating_sub(1);
    let mut places: Vec<Step> = steps
        .into_iter()
        .enumerate()
        .filter(|(index, step)| {
            let may_change = !step.same
                && !step.old.is_empty()
                && !step.new.is_empty()
                && !step.old.clone().any(|word| kept.contains(&word))
                && certainty[step.old.clone()].iter().any(|&c| c < CERTAIN);
            if !may_change {
                return false;
            }
            let old = joined(&first.words[step.old.clone()]);
            if language == Language::Russian && old.iter().any(char::is_ascii_lowercase) {
                return false;
            }
            let new = joined(&second.words[step.new.clone()]);
            if first.has_number_or_sign(&step.old) || second.has_number_or_sign(&step.new) {
                return false;
            }
            if let Some(listener) = listener {
                return listener.hears(step, &second, &first, &runs, words);
            }
            if !is_near && step.new.len() > step.old.len() + GROWTH {
                return false;
            }
            // At either end of a take somebody else may have been heard.
            let is_inside = *index > 0 && *index < last;
            is_near && is_inside || sound_alike(&old, &new)
        })
        .map(|(_, step)| step)
        .collect();
    if in_pieces || listener.is_some() {
        places = places
            .into_iter()
            .flat_map(|place| without_losses(place, &second.words, &first.words))
            .collect();
    }
    places.retain(|place| {
        !loses_a_no(place, &second, &first) && !tears_a_word(place, &second, &first)
    });
    if places.is_empty()
        || places
            .iter()
            .any(|place| place.old.len() != place.new.len() && repeats.contains(&place.old.start))
    {
        return unchanged(true);
    }
    let result = write(&places, &second, &first, &runs, words);
    // Cleanup hears a command even with a hesitation between its words.
    if !keeps_take_backs(&first, &Written::of(&result.text)) {
        return unchanged(true);
    }
    result
}

/// When a match may be a different copy of a repeated phrase in each
/// reading, editing just one side can add a copy or remove one. Mark both
/// starting words and reject the revision if either still changes length.
fn repeated_phrases(steps: &[Step], first: &Written, second: &Written) -> HashSet<usize> {
    let mut keep = HashSet::new();
    for three in steps.windows(3) {
        let (left, shared, right) = (&three[0], &three[1], &three[2]);
        if !shared.same {
            continue;
        }
        let (before, after) =
            if left.old.len() > left.new.len() && right.old.len() < right.new.len() {
                (
                    &first.words[left.old.clone()],
                    &second.words[right.new.clone()],
                )
            } else if left.old.len() < left.new.len() && right.old.len() > right.new.len() {
                (
                    &second.words[left.new.clone()],
                    &first.words[right.old.clone()],
                )
            } else {
                continue;
            };
        let common = &first.words[shared.old.clone()];
        let n = left.old.len().abs_diff(left.new.len()).min(common.len());
        let m = right.old.len().abs_diff(right.new.len()).min(common.len());
        let same =
            |a: &[PlainWord], b: &[PlainWord]| a.iter().zip(b).all(|(x, y)| x.letters == y.letters);
        if n >= 2 && same(&before[before.len() - n..], &common[..n])
            || m >= 2 && same(&after[..m], &common[common.len() - m..])
        {
            keep.insert(left.old.start);
            keep.insert(right.old.start);
        }
    }
    keep
}

/// A spoken take-back: its words, the same counted within its sentence, and
/// which sentence that is.
struct CorrectionPlace {
    words: Range<usize>,
    within: Range<usize>,
    sentence: usize,
}

/// Two commands can trade places without changing the count. Anchor each
/// to its sentence so a word split in an earlier sentence remains harmless.
fn correction_places(text: &Written) -> Vec<CorrectionPlace> {
    let (commands, _) = crate::clean::correction_summary(
        text.words.iter().map(|word| word.letters.iter().collect()),
    );
    let (mut sentence, mut start, mut next) = (0, 0, 0);
    commands
        .into_iter()
        .map(|words| {
            while next <= words.start {
                if text.starts_sentence(next) {
                    sentence += 1;
                    start = next;
                }
                next += 1;
            }
            CorrectionPlace {
                within: words.start - start..words.end - start,
                words,
                sentence,
            }
        })
        .collect()
}

/// Whether every command stays: at the same place of the same sentence, or at
/// the same words. "Во время" before it can become "вовремя", and then it is
/// another word of its sentence.
fn commands_stay(
    old: &[CorrectionPlace],
    new: &[CorrectionPlace],
    first: &Written,
    revised: &Written,
) -> bool {
    if old.len() != new.len() {
        return false;
    }
    let moved: Vec<_> = old
        .iter()
        .zip(new)
        .filter(|(a, b)| a.sentence != b.sentence || a.within != b.within)
        .collect();
    if moved.is_empty() {
        return true;
    }
    let steps = steps(&first.letters(), &revised.letters());
    // It may cost no sentence: each keeps its beginning, and a changed place
    // lies within one.
    let starts = |text: &Written, words: &Range<usize>| -> Vec<usize> {
        let found = words.clone().filter(|&word| text.starts_sentence(word));
        found.map(|word| word - words.start).collect()
    };
    let whole = steps.iter().all(|step| {
        let found = starts(first, &step.old);
        found == starts(revised, &step.new) && (step.same || found.iter().all(|&at| at == 0))
    });
    if !whole {
        return false;
    }
    moved.into_iter().all(|(a, b)| {
        let at = steps.partition_point(|step| step.old.end <= a.words.start);
        let step = &steps[at];
        step.same
            && a.words.end <= step.old.end
            && a.words.len() == b.words.len()
            && a.words.start - step.old.start + step.new.start == b.words.start
    })
}

/// A stop can move while the command still opens the same numbered sentence.
/// Line up the words cleanup saw. A split or join is safe only within one
/// sentence, with every word taken back by the same command or kept.
fn keeps_take_backs(first: &Written, revised: &Written) -> bool {
    let (places, others) = (correction_places(first), correction_places(revised));
    if !commands_stay(&places, &others, first, revised) {
        return false;
    }
    if places.is_empty() {
        return true;
    }
    let old = crate::clean::through_last_correction(first.text);
    let new = crate::clean::through_last_correction(revised.text);
    fn spoken(words: &[crate::clean::CorrectionWord]) -> Vec<&str> {
        words.iter().map(|word| word.word.as_str()).collect()
    }
    for step in steps(&spoken(&old), &spoken(&new)) {
        let (left, right) = (&old[step.old], &new[step.new]);
        if left.is_empty() || right.is_empty() {
            return false;
        }
        if left.len() == right.len() {
            if left.iter().zip(right).any(|(a, b)| a.place != b.place) {
                return false;
            }
        } else if left.iter().chain(right).any(|w| w.place != left[0].place) {
            return false;
        }
    }
    true
}

// The rule by ear

impl Listener<'_> {
    /// Whether the second one's words for `place` are in the sound too: at most
    /// [`REACH`] less likely than the first one's, over the same frames and with
    /// one word on either side. A text it can't score is not heard.
    fn hears(
        &self,
        place: &Step,
        second: &Written,
        first: &Written,
        runs: &[Range<usize>],
        words: &[TimedWord],
    ) -> bool {
        let begin = first.run_of(place.old.start, runs, 0);
        let end = first.run_of(place.old.end - 1, runs, begin);
        let in_ms = |seconds: f64| (seconds * 1_000.0).round() as i64;
        let from = if begin > 0 {
            in_ms(words[begin - 1].start)
        } else {
            0
        };
        let to = match words.get(end + 2) {
            Some(word) => in_ms(word.start),
            None => in_ms(words[words.len() - 1].end) + AFTER,
        };
        let start = from / FRAME;
        let stop = ((to + FRAME - 1) / FRAME)
            .min(frames_in(self.length))
            .max(start + 1);

        let run = |index: usize| &first.text[runs[index].clone()];
        let left = begin.checked_sub(1).map(run);
        let right = (end + 1 < runs.len()).then(|| run(end + 1));
        let score = |middle: &str| {
            let text: Vec<&str> = left.into_iter().chain([middle]).chain(right).collect();
            (self.score)(
                &as_the_model_writes(&text.join(" ")),
                start * FRAME,
                stop * FRAME,
            )
            .map(|score| f64::from(score) * (stop - start) as f64)
        };
        let own = (begin..=end).map(run).collect::<Vec<_>>().join(" ");
        let Some(ours) = score(&own) else {
            return false;
        };
        ways_to_write(place, second, first, &own, &runs[begin], &runs[end])
            .iter()
            .filter_map(|way| score(way))
            .any(|theirs| ours - theirs <= REACH)
    }
}

/// The second one's words for a place as the first one could have written them:
/// with a small and with a large letter at the beginning and as the second one
/// did, each with the mark of the first one behind it, that of the second, and
/// none. What a run has around the place ("северо-" of "северо-запад") belongs
/// to it.
fn ways_to_write(
    place: &Step,
    second: &Written,
    first: &Written,
    own: &str,
    begin: &Range<usize>,
    end: &Range<usize>,
) -> Vec<String> {
    let around = |words: &[PlainWord], run: &Range<usize>| -> Vec<String> {
        let inside = words.iter().filter(|w| run.contains(&w.range.start));
        inside.map(|w| w.letters.iter().collect()).collect()
    };
    let before = around(&first.words[..place.old.start], begin);
    let after = around(&first.words[place.old.end..], end);
    let is_whole = before.is_empty() && after.is_empty();
    let new = &second.words[place.new.clone()];
    let theirs = new.iter().map(|w| w.letters.iter().collect());
    let plain: Vec<String> = before.into_iter().chain(theirs).chain(after).collect();
    let plain = plain.join(" ");

    let mut large = plain.chars();
    let mut heads = vec![plain.clone()];
    heads.extend(
        large
            .next()
            .map(|c| c.to_uppercase().chain(large).collect()),
    );
    let mut marks = vec![mark_behind(own)];
    if is_whole {
        let inside = &second.text[new[0].range.start..new[new.len() - 1].range.end];
        let rest = &second.text[new[new.len() - 1].range.end..];
        let spelled = inside.replace(
            |c: char| {
                !is_of_a_word(c) && !c.is_whitespace() && !matches!(c, '\'' | '\u{2019}' | '-')
            },
            " ",
        );
        heads.push(spelled.split_whitespace().collect::<Vec<_>>().join(" "));
        let next = rest.chars().next().filter(|c| MARKS.contains(c));
        marks.push(next.map(String::from).unwrap_or_default());
    }
    marks.push(String::new());

    let mut ways: Vec<String> = Vec::new();
    for head in &heads {
        for mark in &marks {
            let way = format!("{head}{mark}");
            if !ways.contains(&way) {
                ways.push(way);
            }
        }
    }
    ways
}

const MARKS: [char; 6] = ['.', ',', '?', '!', ':', ';'];

/// The marks `text` ends with, when the first of them is one of speech.
fn mark_behind(text: &str) -> String {
    let start = text.trim_end_matches(|c: char| !is_of_a_word(c) && !c.is_whitespace());
    let marks = &text[start.len()..];
    if marks.starts_with(MARKS) {
        marks.to_string()
    } else {
        String::new()
    }
}

fn is_of_a_word(character: char) -> bool {
    character.is_alphanumeric() || character == '_'
}

/// The letters the first one's vocabulary has: the engine puts ё, ς and ’ in
/// afterwards.
fn as_the_model_writes(text: &str) -> String {
    text.chars()
        .map(|character| match character {
            'ё' => 'е',
            'Ё' => 'Е',
            'ς' => 'σ',
            '\u{2019}' => '\'',
            other => other,
        })
        .collect()
}

// The rule

/// Whether half of the letters of both are the same letters in the same order.
fn sound_alike(old: &[char], new: &[char]) -> bool {
    shared_letters(old, new) * 4 >= old.len() + new.len()
}

/// How many letters both have in the same order.
fn shared_letters(old: &[char], new: &[char]) -> usize {
    let mut row = vec![0usize; new.len() + 1];
    for letter in old {
        let mut diagonal = 0;
        for (index, candidate) in new.iter().enumerate() {
            let above = row[index + 1];
            row[index + 1] = if letter == candidate {
                diagonal + 1
            } else {
                above.max(row[index])
            };
            diagonal = above;
        }
    }
    row[new.len()]
}

/// A place, or the parts of it that are left when no word may get lost.
///
/// In pieces the second one leaves small words out. It has "магазин" for "и в
/// магозин", and that is one place. Then each of its words, in order, stands
/// for the one word it sounds most like, and the others stay. Where nearly all
/// of the letters are there, no word is missing: the first had written one word
/// in two parts.
fn without_losses(place: Step, second: &[PlainWord], first: &[PlainWord]) -> Vec<Step> {
    let (old, new) = (&first[place.old.clone()], &second[place.new.clone()]);
    let letters = |words: &[PlainWord]| words.iter().map(|w| w.letters.len()).sum::<usize>() as f64;
    if new.len() >= old.len() || letters(new) >= WHOLE * letters(old) {
        return vec![place];
    }

    // best[i][j]: how well the first j new words stand for j of the first i
    // old ones. Below zero there is no way to do it.
    let mut none = vec![-1.0f64; new.len() + 1];
    none[0] = 0.0;
    let mut best = vec![none; old.len() + 1];
    for i in 1..=old.len() {
        for j in 1..=new.len() {
            best[i][j] = best[i - 1][j];
            if best[i - 1][j - 1] >= 0.0 {
                let (word, candidate) = (&old[i - 1].letters, &new[j - 1].letters);
                let alike =
                    shared_letters(word, candidate) as f64 / word.len().max(candidate.len()) as f64;
                best[i][j] = best[i][j].max(best[i - 1][j - 1] + alike);
            }
        }
    }
    let mut parts = Vec::new();
    let mut j = new.len();
    for i in (1..=old.len()).rev() {
        if j > 0 && best[i][j] != best[i - 1][j] {
            let (word, candidate) = (place.old.start + i - 1, place.new.start + j - 1);
            // The other reader can miss a word and join two more. Writing
            // that join over just one half would give "во вовремя".
            let joined_at = |at: usize| {
                old[at]
                    .letters
                    .iter()
                    .chain(&old[at + 1].letters)
                    .eq(&new[j - 1].letters)
            };
            let joined_left = i > 1 && joined_at(i - 2);
            let joined_right = i < old.len() && joined_at(i - 1);
            if !joined_left && !joined_right {
                parts.push(Step {
                    same: false,
                    old: word..word + 1,
                    new: candidate..candidate + 1,
                });
            }
            j -= 1;
        }
    }
    parts.reverse();
    parts
}

/// Whether a word that says no would be gone from a place: the second one has
/// fewer of them there than the first one. Without its "не" or its "not" a
/// sentence says the opposite, and so short a word is easily missed.
fn loses_a_no(place: &Step, second: &Written, first: &Written) -> bool {
    let said = place
        .old
        .clone()
        .filter(|&word| first.says_no(word))
        .count();
    let kept = place.new.clone().filter(|&word| {
        let letters: String = second.words[word].letters.iter().collect();
        second.says_no(word) || BEGINNINGS_OF_NO.iter().any(|no| letters.starts_with(no))
    });
    said > 0 && said > kept.count()
}

/// Whether a word with an apostrophe or a hyphen would be torn: "do't",
/// "who'is", "uh'is", "selling-driving", "well-I know", "uh-yes". A single
/// respelled half beside the same other half ("по-руски" / "по русски") keeps
/// its hyphen.
fn tears_a_word(place: &Step, second: &Written, first: &Written) -> bool {
    let (old, new) = (&place.old, &place.new);
    if first.apostrophe_before(old.start) && !second.apostrophe_before(new.start)
        || first.apostrophe_before(old.end) && !second.apostrophe_before(new.end)
    {
        return true;
    }
    if first.hyphen_before(old.start) && !second.hyphen_before(new.start) {
        let kept_half = new.len() == 1
            && new.start > 0
            && second.words[new.start - 1].letters == first.words[old.start - 1].letters
            && second.space_before(new.start);
        if !kept_half {
            return true;
        }
    }
    if first.hyphen_before(old.end) && !second.hyphen_before(new.end) {
        let kept_half = new.len() == 1
            && new.end < second.words.len()
            && second.words[new.end].letters == first.words[old.end].letters
            && second.space_before(new.end);
        if !kept_half {
            return true;
        }
    }
    // With as many words the marks between them stay: see `spelling`.
    old.len() == new.len()
        && (1..old.len()).any(|word| {
            first.joined_before(old.start + word)
                && !is_spelling(second.gap_before(new.start + word))
        })
}

/// Whether two texts are nearly the same: at most three words in ten have to
/// change, and the second is at most two words longer.
fn are_near(old: &[&[char]], new: &[&[char]]) -> bool {
    !old.is_empty() && new.len() <= old.len() + GROWTH && changes(old, new) * 10 <= old.len() * 3
}

/// How many words have to change, go or come to make `new` of `old`.
///
/// The table of all words against all words, 64 rows at a time (Myers 1999,
/// Hyyrö 2003): from one row to the next the count goes one up, one down or
/// stays, and a bit says which. Word by word a long take costs seconds.
fn changes(old: &[&[char]], new: &[&[char]]) -> usize {
    let mut numbers: HashMap<&[char], usize> = HashMap::new();
    let mut numbered = Vec::with_capacity(new.len());
    for word in new {
        let next = numbers.len();
        numbered.push(*numbers.entry(word).or_insert(next));
    }
    // How the count goes on along the last row that is done.
    let mut along = vec![1i64; new.len()];
    let mut places = vec![0u64; numbers.len()];
    for rows in old.chunks(64) {
        let known = |(row, word): (usize, &&[char])| Some((row, *numbers.get(*word)?));
        let known: Vec<(usize, usize)> = rows.iter().enumerate().filter_map(known).collect();
        for &(row, word) in &known {
            places[word] |= 1 << row;
        }
        let last = rows.len() - 1;
        let (mut up, mut down) = (u64::MAX, 0);
        for (&word, step) in numbered.iter().zip(&mut along) {
            let same = places[word] | u64::from(*step < 0);
            let level = ((same & up).wrapping_add(up) ^ up) | same;
            let (more, less) = (down | !(level | up), up & level);
            let (above, below) = (u64::from(*step > 0), u64::from(*step < 0));
            let kept = places[word] | down;
            *step = (more >> last & 1) as i64 - (less >> last & 1) as i64;
            up = (less << 1 | below) | !(kept | (more << 1 | above));
            down = (more << 1 | above) & kept;
        }
        for (_, word) in known {
            places[word] = 0;
        }
    }
    (old.len() as i64 + along.iter().sum::<i64>()) as usize
}

/// How sure the first recognizer was of each word: its least certain piece.
///
/// The engine writes some letters by itself (ё, ς, ’), and then the pieces do
/// not spell the text. Those words are matched by their order, and a word no
/// piece stands for counts as certain.
fn certainties(words: &[PlainWord], pieces: &[Piece]) -> Vec<f64> {
    let mut spelled: Vec<(String, f64)> = Vec::new();
    for piece in pieces {
        match spelled.last_mut() {
            Some((text, certainty)) if !piece.text.starts_with(WORD_START) => {
                text.push_str(&piece.text);
                *certainty = certainty.min(piece.certainty);
            }
            _ => spelled.push((
                piece.text.trim_start_matches(WORD_START).to_string(),
                piece.certainty,
            )),
        }
    }
    let mut known: Vec<Vec<char>> = Vec::new();
    let mut sure: Vec<f64> = Vec::new();
    for (text, certainty) in &spelled {
        for letters in letters_of(text) {
            known.push(letters);
            sure.push(*certainty);
        }
    }
    let known: Vec<&[char]> = known.iter().map(Vec::as_slice).collect();

    let mut result = vec![1.0; words.len()];
    let written: Vec<&[char]> = words.iter().map(|word| word.letters.as_slice()).collect();
    for step in steps(&known, &written) {
        if step.old.is_empty() {
            continue;
        }
        let least = sure[step.old.clone()].iter().copied().fold(1.0, f64::min);
        for (offset, index) in step.new.enumerate() {
            result[index] = if step.same {
                sure[step.old.start + offset]
            } else {
                least
            };
        }
    }
    result
}

// Writing it down

/// Puts the second one's words into the first one's text, and gives every new
/// word its time. Marks around a place are the first one's; see [`spelling`]
/// for the inside.
fn write(
    places: &[Step],
    second: &Written,
    first: &Written,
    runs: &[Range<usize>],
    words: &[TimedWord],
) -> Outcome {
    let places = words::without_inventions(places.to_vec(), second, first, runs);
    if places.is_empty() {
        return Outcome {
            text: first.text.to_string(),
            words: words.to_vec(),
            changes: Vec::new(),
            heard_other: true,
        };
    }
    let places = places.as_slice();
    let run_of = |word: usize, from: usize| first.run_of(word, runs, from);
    let mut text = String::with_capacity(first.text.len());
    let mut written = Vec::with_capacity(words.len());
    let mut changes = Vec::new();
    let mut copied = 0;
    // Runs of the old text that are done, and of the new one.
    let (mut done, mut count) = (0, 0);

    let mut next = 0;
    while next < places.len() {
        // The runs this place stands in, and every place after it that stands
        // in the last of them as well: "северо-и-западный".
        let begin = run_of(places[next].old.start, done);
        let mut end = begin;
        let mut stretch = String::new();
        let mut cursor = runs[begin].start;
        while next < places.len() && run_of(places[next].old.start, end) == end {
            let old = &places[next].old;
            stretch.push_str(&first.text[cursor..first.words[old.start].range.start]);
            stretch.push_str(&spelling(&places[next], second, first));
            cursor = first.words[old.end - 1].range.end;
            end = run_of(old.end - 1, end);
            next += 1;
        }
        stretch.push_str(&first.text[cursor..runs[end].end]);

        text.push_str(&first.text[copied..runs[begin].start]);
        text.push_str(&stretch);
        copied = runs[end].end;

        let fresh: Vec<&str> = stretch.split_whitespace().collect();
        count += begin - done;
        changes.push(Change {
            was: begin..end + 1,
            now: count..count + fresh.len(),
        });
        if !words.is_empty() {
            written.extend_from_slice(&words[done..begin]);
            written.extend(timed(&fresh, &words[begin..=end]));
        }
        count += fresh.len();
        done = end + 1;
    }
    text.push_str(&first.text[copied..]);
    if !words.is_empty() {
        written.extend_from_slice(&words[done..]);
    }
    Outcome {
        text,
        words: written,
        changes,
        heard_other: true,
    }
}

/// As many words as before keep their times. Otherwise they share the time of
/// the place in equal parts.
fn timed(fresh: &[&str], old: &[TimedWord]) -> Vec<TimedWord> {
    let word = |text: &str, start, end| TimedWord {
        text: text.to_string(),
        start,
        end,
    };
    if fresh.len() == old.len() {
        return fresh
            .iter()
            .zip(old)
            .map(|(text, old)| word(text, old.start, old.end))
            .collect();
    }
    let (Some(first), Some(last)) = (old.first(), old.last()) else {
        return Vec::new();
    };
    let part = (last.end - first.start) / fresh.len() as f64;
    let at = |index: usize| first.start + part * index as f64;
    fresh
        .iter()
        .enumerate()
        .map(|(index, text)| {
            let end = if index + 1 == fresh.len() {
                last.end
            } else {
                at(index + 1)
            };
            word(text, at(index), end)
        })
        .collect()
}

/// The words of a place as they are written.
///
/// The second one spells: letters, hyphens, apostrophes. With as many words as
/// before, the marks between them stay the first one's. With another number
/// there is no telling which mark belongs where, so the inside is the second
/// one's as it stands.
fn spelling(place: &Step, second: &Written, first: &Written) -> String {
    let (new, old) = (place.new.start, place.old.start);
    let mut result = capital(second, new, first, old);
    if place.new.len() != place.old.len() {
        let rest = second.words[new].range.end..second.words[place.new.end - 1].range.end;
        result.push_str(&second.text[rest]);
        return result;
    }
    for offset in 1..place.new.len() {
        let mark = first.gap_before(old + offset);
        let spelled = second.gap_before(new + offset);
        result.push_str(if is_spelling(mark) && is_spelling(spelled) {
            spelled
        } else {
            mark
        });
        result.push_str(&capital(second, new + offset, first, old + offset));
    }
    result
}

/// White space, or a hyphen or an apostrophe that joins two words into one.
fn is_spelling(gap: &str) -> bool {
    gap.chars().all(char::is_whitespace)
        || gap
            .chars()
            .all(|c| matches!(c, '-' | '\u{2011}' | '\'' | '\u{2019}'))
}

/// A word of the second one with the right first letter.
///
/// The capital that begins a sentence belongs to the place, any other to the
/// word. So where either of the two begins a sentence, the first one's word
/// decides, and elsewhere the second one's stays as it is. A word with more
/// capitals ("МГУ", "iPhone") always does.
fn capital(second: &Written, new: usize, first: &Written, old: usize) -> String {
    let word = second.spelling(new);
    let mut rest = word.chars();
    if !first.starts_sentence(old) && !second.starts_sentence(new) {
        return word.to_string();
    }
    let (Some(letter), Some(model)) = (rest.next(), first.spelling(old).chars().next()) else {
        return word.to_string();
    };
    let rest = rest.as_str();
    if rest.contains(char::is_uppercase) {
        return word.to_string();
    }
    if model.is_uppercase() {
        return letter.to_uppercase().chain(rest.chars()).collect();
    }
    if model.is_lowercase() {
        return letter.to_lowercase().chain(rest.chars()).collect();
    }
    word.to_string()
}

// Words

/// A word as the two texts are compared: small letters and digits, е for ё.
pub(crate) struct PlainWord {
    letters: Vec<char>,
    /// Where it stands in its text, in bytes.
    range: Range<usize>,
}

/// A text and its plain words.
struct Written<'a> {
    text: &'a str,
    words: Vec<PlainWord>,
}

impl<'a> Written<'a> {
    fn of(text: &'a str) -> Self {
        Self {
            text,
            words: plain_words(text),
        }
    }

    fn letters(&self) -> Vec<&[char]> {
        self.words
            .iter()
            .map(|word| word.letters.as_slice())
            .collect()
    }

    fn spelling(&self, word: usize) -> &'a str {
        &self.text[self.words[word].range.clone()]
    }

    /// Which of `runs` a word begins in, looked for from `from` on.
    fn run_of(&self, word: usize, runs: &[Range<usize>], from: usize) -> usize {
        let start = self.words[word].range.start;
        (from..runs.len())
            .find(|&run| runs[run].contains(&start))
            .unwrap_or(from)
    }

    /// What stands between a word and the one before it.
    fn gap_before(&self, word: usize) -> &'a str {
        let start = if word == 0 {
            0
        } else {
            self.words[word - 1].range.end
        };
        &self.text[start..self.words[word].range.start]
    }

    /// Whether nothing but an apostrophe stands between a word and the one before
    /// it.
    fn apostrophe_before(&self, word: usize) -> bool {
        (1..self.words.len()).contains(&word) && matches!(self.gap_before(word), "'" | "\u{2019}")
    }

    /// Whether nothing but a hyphen stands between a word and the one before it.
    fn hyphen_before(&self, word: usize) -> bool {
        (1..self.words.len()).contains(&word) && matches!(self.gap_before(word), "-" | "\u{2011}")
    }

    /// Whether an apostrophe or a hyphen joins a word to the one before it.
    fn joined_before(&self, word: usize) -> bool {
        self.apostrophe_before(word) || self.hyphen_before(word)
    }

    /// Whether only white space stands between a word and the one before it.
    fn space_before(&self, word: usize) -> bool {
        if !(1..self.words.len()).contains(&word) {
            return false;
        }
        let mark = self.gap_before(word);
        !mark.is_empty() && mark.chars().all(char::is_whitespace)
    }

    /// A digit in these words, or a sign in them or right beside them: "62%",
    /// "$5", "AT&T", "C++", "first_name".
    fn has_number_or_sign(&self, place: &Range<usize>) -> bool {
        let words = &self.words[place.clone()];
        let (Some(first), Some(last)) = (words.first(), words.last()) else {
            return false;
        };
        let (before, rest) = self.text.split_at(first.range.start);
        let (inside, behind) = rest.split_at(last.range.end - first.range.start);
        let before = before.rsplit(char::is_whitespace).next().unwrap_or("");
        let behind = behind.split(char::is_whitespace).next().unwrap_or("");
        inside.contains(|c: char| c.is_ascii_digit())
            || [before, inside, behind]
                .iter()
                .any(|part| part.contains(|c| SIGNS.contains(c)))
    }

    /// "Don't" is two words here, and its "t" is the one that says no.
    fn says_no(&self, word: usize) -> bool {
        let letters: String = self.words[word].letters.iter().collect();
        if letters == "t" && word > 0 && self.words[word - 1].letters.last() == Some(&'n') {
            return self.apostrophe_before(word);
        }
        NOES.contains(&letters.as_str())
    }

    fn starts_sentence(&self, word: usize) -> bool {
        word == 0
            || self
                .gap_before(word)
                .contains(['.', '!', '?', '\u{2026}', '\n'])
    }
}

/// Letters and digits, whatever stands between them left out: "по-русски" is
/// two words here.
pub(crate) fn plain_words(text: &str) -> Vec<PlainWord> {
    let mut words: Vec<PlainWord> = Vec::new();
    let mut open = false;
    for (index, character) in text.char_indices() {
        if !is_word_character(character) {
            open = false;
            continue;
        }
        if !open {
            words.push(PlainWord {
                letters: Vec::new(),
                range: index..index,
            });
            open = true;
        }
        if let Some(word) = words.last_mut() {
            word.range.end = index + character.len_utf8();
            word.letters.extend(small(character));
        }
    }
    words
}

pub(crate) fn letters_of(text: &str) -> Vec<Vec<char>> {
    plain_words(text).into_iter().map(|w| w.letters).collect()
}

/// A letter or a digit in small, е for ё.
fn small(character: char) -> impl Iterator<Item = char> {
    character
        .to_lowercase()
        .map(|small| if small == 'ё' { 'е' } else { small })
}

/// The first two letters of a word.
type Opening = (Option<char>, Option<char>);

fn first_two(mut letters: impl Iterator<Item = char>) -> Opening {
    (letters.next(), letters.next())
}

/// Those of a dictionary form. Every place it stands in begins with them, with
/// a case ending too.
fn opening(form: &str) -> Opening {
    let word = form.trim_start_matches(|c: char| !c.is_alphanumeric());
    first_two(
        word.chars()
            .take_while(|c| c.is_alphanumeric())
            .flat_map(small),
    )
}

fn joined(words: &[PlainWord]) -> Vec<char> {
    words
        .iter()
        .flat_map(|word| word.letters.iter().copied())
        .collect()
}

/// What stands between white space.
fn runs(text: &str) -> Vec<Range<usize>> {
    text.split_whitespace()
        .map(|run| {
            let start = run.as_ptr() as usize - text.as_ptr() as usize;
            start..start + run.len()
        })
        .collect()
}

/// Where a dictionary form stands among `words`, with the case endings the
/// exact pass knows.
fn places_of(form: &str, inflects: bool, words: &[Vec<char>]) -> Vec<Range<usize>> {
    let form = form.trim_matches([' ', '\t']);
    let wanted = letters_of(form);
    let Some((last, head)) = wanted.split_last() else {
        return Vec::new();
    };
    let declines = inflects && is_inflectable(form);
    let stem = last.strip_suffix(&['й']).unwrap_or(last);
    let declined = |word: &Vec<char>| {
        word.strip_prefix(stem)
            .is_some_and(|tail| ENDINGS.iter().any(|e| e.chars().eq(tail.iter().copied())))
    };
    words
        .windows(wanted.len())
        .enumerate()
        .filter(|(_, place)| {
            let word = &place[head.len()];
            place[..head.len()] == *head && (word == last || declines && declined(word))
        })
        .map(|(start, place)| start..start + place.len())
        .collect()
}

// Side by side

/// A stretch of two word lists: the same words, or what each has instead.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Step {
    pub(crate) same: bool,
    pub(crate) old: Range<usize>,
    pub(crate) new: Range<usize>,
}

/// Lays two word lists side by side: the longest run of words both have, the
/// earliest of several, then the same again on either side of it.
///
/// This is not the shortest list of edits, and it must not become one: the rule
/// was measured with exactly these places.
pub(crate) fn steps<W: Hash + Eq>(old: &[W], new: &[W]) -> Vec<Step> {
    let mut shared = shared_runs(old, new);
    shared.sort_unstable();
    shared.push((old.len(), new.len(), 0));

    let mut steps: Vec<Step> = Vec::new();
    let (mut i, mut j) = (0, 0);
    for (from, to, count) in shared {
        if i < from || j < to {
            steps.push(Step {
                same: false,
                old: i..from,
                new: j..to,
            });
        }
        (i, j) = (from + count, to + count);
        if count == 0 {
            continue;
        }
        match steps.last_mut() {
            Some(last) if last.same => {
                last.old.end = i;
                last.new.end = j;
            }
            _ => steps.push(Step {
                same: true,
                old: from..i,
                new: to..j,
            }),
        }
    }
    steps
}

#[cfg(test)]
mod tests {
    //! The same cases as `SecondEarTests.swift`. Every sentence is invented.
    use super::*;
    use crate::pipeline::TextPipeline;

    #[test]
    fn desktop_requires_evidence_of_english() {
        assert_eq!(
            desktop_language("The cat is here."),
            Some(Language::English)
        );
        assert_eq!(desktop_language("they are here"), None);
        // The shared rule counts the two parts of a contraction separately.
        assert_eq!(desktop_language("we're here, now"), Some(Language::English));
        assert_eq!(desktop_language("nous allons au marché"), None);
        assert_eq!(desktop_language("toto je dobrý nápad"), None);
        assert_eq!(desktop_language("пора"), Some(Language::Russian));
        assert_eq!(desktop_language("the answer is שלום"), None);
    }

    #[test]
    fn finished_words_commands_and_take_backs_survive_the_second_pipeline() {
        let pipe = TextPipeline::default();
        let allowed = |a: &str, b: &str, candidate: &str| {
            may_replace(a, &pipe.run(a), &pipe.run(candidate), &pipe.run(b))
        };
        assert!(!allowed(
            "Мы пиши думаем ем. Дом стоит там",
            "Мы пиши эм дом стоит там",
            "Мы пиши думаем эм. Дом стоит там"
        ));
        assert!(allowed(
            "скажи по-руски, это",
            "скажи по русски это",
            "скажи по-русски, это"
        ));
        for (a, b) in [
            ("мы идем туда новая страка", "мы идем туда новая строка"),
            (
                "Take the bus. Scratch, uh, hat. Take the train.",
                "Take the bus. Scratch, uh, that. Take the train.",
            ),
            (
                "Запиши адрес. Забудь это. Запиши время. Забудь, эм, лето. Жди осень.",
                "Запиши адрес. Забудь лето. Запиши время. Забудь, эм, это. Жди осень.",
            ),
            (
                "Купи молако сиводня. Па звани маме. Забудь это. Жди осень.",
                "Купи молоко. Сегодня позвони маме. Забудь это. Жди осень.",
            ),
            ("ама", ""),
        ] {
            assert!(!allowed(a, b, b), "{a}");
            assert!(!allowed(b, a, a), "{b}");
        }
    }

    #[test]
    fn names_put_in_by_the_dictionary_must_stay_in_order() {
        let pipe = TextPipeline::default();
        let first = pipe.run("call Lina then Olga then Lina");
        let text = "call her then her then her";
        for candidate in ["call Lina then Olga", "call Olga then Lina then Lina"] {
            let revised = pipe.run(candidate);
            assert!(!may_replace(text, &first, &revised, &revised));
        }
        assert!(may_replace(text, &first, &first, &first));
    }

    /// A take in which every word is one piece, half a second long.
    fn hear(text: &str, other: &str, sure: f64, kept: &[usize]) -> Outcome {
        hear_as(text, other, sure, kept, false)
    }

    fn hear_as(text: &str, other: &str, sure: f64, kept: &[usize], in_pieces: bool) -> Outcome {
        let written: Vec<&str> = text.split_whitespace().collect();
        let words: Vec<TimedWord> = written
            .iter()
            .enumerate()
            .map(|(index, word)| TimedWord {
                text: word.to_string(),
                start: index as f64,
                end: index as f64 + 0.5,
            })
            .collect();
        let pieces: Vec<Piece> = written
            .iter()
            .map(|word| piece(&format!("\u{2581}{word}"), sure))
            .collect();
        respell(
            text,
            &words,
            &pieces,
            other,
            Language::Russian,
            &kept.iter().copied().collect(),
            in_pieces,
            None,
        )
    }

    fn piece(text: &str, certainty: f64) -> Piece {
        Piece {
            text: text.to_string(),
            certainty,
        }
    }

    fn text(text: &str, other: &str) -> String {
        hear(text, other, 0.5, &[]).text
    }

    fn spelled(outcome: &Outcome) -> Vec<&str> {
        outcome
            .words
            .iter()
            .map(|word| word.text.as_str())
            .collect()
    }

    #[test]
    fn respelling_cannot_add_or_remove_a_hesitant_take_back() {
        let original = "Запиши адрес. Забудь, эм, лето. Жди осень.";
        let command = "Запиши адрес. Забудь, эм, это. Жди осень.";
        assert_eq!(text(original, command), original);
        assert_eq!(text(command, original), command);
        assert_eq!(TextPipeline::default().process(command).text, "Жди осень.");
    }

    #[test]
    fn respelling_cannot_move_a_take_back_to_another_sentence() {
        let first = "Запиши адрес. Забудь это. Запиши время. Забудь, эм, лето. Жди осень.";
        let other = "Запиши адрес. Забудь лето. Запиши время. Забудь, эм, это. Жди осень.";
        assert_eq!(text(first, other), first);
    }

    #[test]
    fn a_command_across_a_hesitation_cannot_trade_places_with_a_direct_one() {
        let first = "Запиши адрес. Забудь лето, забудь, эм, это. Жди осень.";
        let other = "Запиши адрес. Забудь это, забудь, эм, лето. Жди осень.";
        assert_eq!(text(first, other), first);
        assert_eq!(text(other, first), other);
    }

    #[test]
    fn equal_take_back_counts_do_not_identify_the_sentence() {
        for cue in ["Забудь", "Забудь, эм,"] {
            let first = format!("Запиши адрес. {cue} это. Запиши время. {cue} лето. Жди осень.");
            let other = format!("Запиши адрес. {cue} лето. Запиши время. {cue} это. Жди осень.");
            let result = hear(&first, &other, 0.5, &[]);
            assert_eq!(result.text, first);
            assert!(result.changes.is_empty());
            assert_eq!(text(&other, &first), other);
        }
    }

    #[test]
    fn a_respelling_cannot_move_a_stop_before_a_take_back() {
        let first = "Купи молако сиводня. Па звани маме.";
        let other = "Купи молоко. Сегодня позвони маме.";
        for last in [" Забудь это. Жди осень.", " Забудь, эм, это. Жди осень."]
        {
            let (a, b) = (format!("{first}{last}"), format!("{other}{last}"));
            let result = hear(&a, &b, 0.5, &[]);
            assert_eq!(result.text, a);
            assert!(result.changes.is_empty());
            assert_eq!(text(&b, &a), b);
        }
        for (start, end) in [
            ("", " Жди осень."),
            ("", " Не забудь это летом."),
            ("Запиши адрес. Забудь это. ", ""),
        ] {
            let other = format!("{start}{other}{end}");
            assert_eq!(text(&format!("{start}{first}{end}"), &other), other);
        }
    }

    #[test]
    fn a_take_back_cannot_reach_past_a_new_hesitation() {
        let first = "Купи молоко. Ем. Забудь это. Жди осень.";
        let other = "Купи молоко. Эм. Забудь это. Жди осень.";
        assert_eq!(text(first, other), first);
        assert_eq!(text(other, first), other);
    }

    #[test]
    fn an_earlier_word_can_split_without_moving_a_take_back() {
        let first = "Вот нисомной тут. Запиши адрес. Забудь это. Жди осень.";
        let other = "Вот не со мной тут. Запиши адрес. Забудь это. Жди осень.";
        assert_eq!(text(first, other), other);
    }

    /// The command stands at the same words, but a sentence would be gone, or
    /// two would be one.
    #[test]
    fn a_reading_with_a_moved_command_costs_no_sentence() {
        for (first, other) in [
            (
                "Стой! Во время позвони и не забудь это.",
                "Вовремя позвони и не забудь это.",
            ),
            (
                "Приходи во время, забудь это. Стой! Даждись меня на вокзале.",
                "Приходи вовремя, забудь это. Дождись меня на вокзале.",
            ),
            (
                "Стой! Во время пазвани и не забудь это.",
                "Вовремя. Позвони и не забудь это.",
            ),
            (
                "Мы придом. Во время он позвал и не забудь это.",
                "Мы придём вовремя он позвал и не забудь это.",
            ),
        ] {
            assert_eq!(text(first, other), first);
        }
    }

    /// "Во время" is two words and "вовремя" one, so the command is another
    /// word of its sentence. It stands at the same words all the same.
    #[test]
    fn a_joined_or_split_word_in_the_sentence_of_a_command_is_respelled() {
        for (first, other) in [
            (
                "Приходи во время и не забудь это.",
                "Приходи вовремя и не забудь это.",
            ),
            (
                "Приходи во время, забудь, эм, это. Жди осень.",
                "Приходи вовремя, забудь, эм, это. Жди осень.",
            ),
            (
                "Вот нисомной не забудь это. Запиши адрес. Приходи во время, забудь это. Жди осень.",
                "Вот не со мной не забудь это. Запиши адрес. Приходи вовремя, забудь это. Жди осень.",
            ),
        ] {
            assert_eq!(text(first, other), other);
            assert_eq!(text(other, first), first);
        }
    }

    /// The same words, but they would take back another sentence, or none.
    #[test]
    fn a_joined_word_cannot_change_what_a_command_takes_back() {
        for (first, other) in [
            (
                "Запиши адрес. Не т, забудь это. Жди осень.",
                "Запиши адрес. Нет, забудь это. Жди осень.",
            ),
            (
                "Запиши адрес. Не т забудь это. Жди осень.",
                "Запиши адрес. Нет забудь это. Жди осень.",
            ),
            (
                "Приходи во время, забудь лето, забудь, эм, это. Жди осень.",
                "Приходи вовремя, забудь это, забудь, эм, лето. Жди осень.",
            ),
        ] {
            assert_eq!(text(first, other), first);
            assert_eq!(text(other, first), other);
        }
    }

    #[test]
    fn it_is_asked_as_soon_as_a_russian_letter_is_there() {
        assert!(asks("Привет, world") && asks("Ё"));
        for other in ["Hello, world.", "12", " ", ""] {
            assert!(!asks(other) && !has_russian_letter(other), "{other}");
        }
    }

    /// The measured rule would ask here, the app does not.
    #[test]
    fn it_is_not_asked_about_another_language_with_the_same_letters() {
        for other in ["Ще се видим в сряда.", "Зустрінемося в середу."]
        {
            assert!(has_russian_letter(other) && !asks(other), "{other}");
        }
    }

    #[test]
    fn a_place_is_respelled_only_by_the_measured_rule() {
        for (said, other, expected) in [
            // Sounds alike, and does not.
            (
                "мы идем в магозин утром",
                "Мы идем в магазин утром.",
                "мы идем в магазин утром",
            ),
            (
                "мы идем в школу утром",
                "мы идем в магазин утром",
                "мы идем в школу утром",
            ),
            // Half of the words in common, and less.
            ("дамик стоит", "домик стоит", "домик стоит"),
            ("дамик стаял там", "домик стоял там", "дамик стаял там"),
            // Words only one of them has.
            (
                "мы идем домой",
                "алло мы идем скорее домой пока",
                "мы идем домой",
            ),
            (
                "мы сегодня идем домой",
                "мы идем домой",
                "мы сегодня идем домой",
            ),
            // Latin letters.
            (
                "это deploy завтра",
                "это деплой завтра",
                "это deploy завтра",
            ),
            (
                "это depлой завтра",
                "это деплой завтра",
                "это depлой завтра",
            ),
            // Exactly half alike, and less.
            ("вот аб тут", "вот бг тут", "вот бг тут"),
            ("вот аб тут", "вот бгд тут", "вот аб тут"),
            // Two words more, and three.
            (
                "вот нисомной тут",
                "вот не со мной тут",
                "вот не со мной тут",
            ),
            (
                "вот нисомнойтам тут",
                "вот не со мной там тут",
                "вот нисомнойтам тут",
            ),
            ("мы идем", "", "мы идем"),
        ] {
            assert_eq!(text(said, other), expected, "{said} | {other}");
        }
    }

    #[test]
    fn matching_different_copies_cannot_write_a_third_one() {
        let twice = "Позвони во время, идём в магозин. идём в магозин, ни слова потом домой";
        let revised = "Позвони вовремя, идём в магазин. идём в магозин, слова потом домой";
        assert_eq!(hear(twice, revised, 0.5, &[]).text, twice);
    }

    #[test]
    fn an_incomplete_reading_does_not_write_a_join_over_half_a_word() {
        let text = "Приходи во время. Забудь это. Позвони во время ни слова потом домой";
        let other = "Приходи вовремя. Забудь это. Позвони вовремя слова потом домой";
        assert_eq!(
            hear_as(text, other, 0.5, &[], true).text,
            "Приходи вовремя. Забудь это. Позвони во время ни слова потом домой"
        );
        let split = "Потом и мага зин закрыт до утра";
        assert_eq!(
            hear_as(split, "Потом магазин закрыт до утра", 0.5, &[], true).text,
            split
        );
    }

    /// Read in pieces the second one leaves words out, read whole it hardly does.
    #[test]
    fn a_take_read_in_pieces_loses_no_word() {
        let both = |text: &str, other: &str| {
            [false, true].map(|in_pieces| hear_as(text, other, 0.5, &[], in_pieces).text)
        };
        assert_eq!(
            both("мы идем и в магозин утром", "Мы идем магазин утром."),
            ["мы идем магазин утром", "мы идем и в магазин утром"]
        );
        // Each word stands for the one it sounds most like, in their order.
        assert_eq!(
            both(
                "ну вот, и потом дамик стаял там весь год",
                "ну вот домик стоял там весь год"
            ),
            [
                "ну вот, домик стоял там весь год",
                "ну вот, и потом домик стоял там весь год"
            ]
        );
        // One word written in two parts, and a place that grows, stay whole.
        assert_eq!(
            both("иду в мага зин утром", "иду в магазин утром"),
            ["иду в магазин утром"; 2]
        );
        assert_eq!(
            both("идем вмагазин утром", "идем в магазин утром"),
            ["идем в магазин утром"; 2]
        );
    }

    #[test]
    fn a_word_the_first_was_certain_of_stays() {
        let hear = |sure| hear("мой дамик", "мой домик", sure, &[]).text;
        assert_eq!(hear(0.98), "мой дамик");
        assert_eq!(hear(0.979999), "мой домик");
    }

    #[test]
    fn the_least_certain_piece_decides() {
        let outcome = |last| {
            let pieces = [
                piece("\u{2581}маг", 0.999),
                piece("оз", last),
                piece("ин", 0.999),
                piece("\u{2581}открыт", 0.999),
            ];
            respell(
                "магозин открыт",
                &[],
                &pieces,
                "магазин открыт",
                Language::Russian,
                &BTreeSet::new(),
                false,
                None,
            )
            .text
        };
        assert_eq!(outcome(0.6), "магазин открыт");
        assert_eq!(outcome(0.99), "магозин открыт");
    }

    #[test]
    fn letters_the_engine_added_do_not_lose_the_certainty() {
        let outcome = |certainty| {
            let pieces = [
                piece("\u{2581}е", 0.999),
                piece("\u{2581}дамик", certainty),
                piece("\u{2581}стоит", 0.999),
            ];
            respell(
                "её дамик стоит",
                &[],
                &pieces,
                "ее домик стоит",
                Language::Russian,
                &BTreeSet::new(),
                false,
                None,
            )
            .text
        };
        assert_eq!(outcome(0.5), "её домик стоит");
        assert_eq!(outcome(0.99), "её дамик стоит");
        // Two such words in a row share the certainty of the less certain one.
        let pieces = [piece("\u{2581}лка", 0.5), piece("\u{2581}е", 0.99)];
        let both = respell(
            "ёлка её",
            &[],
            &pieces,
            "елка ей",
            Language::Russian,
            &BTreeSet::new(),
            false,
            None,
        );
        assert_eq!(both.text, "ёлка ей");
        let bare = respell(
            "мой дамик",
            &[],
            &[],
            "мой домик",
            Language::Russian,
            &BTreeSet::new(),
            false,
            None,
        );
        assert_eq!(bare.text, "мой дамик");
    }

    /// Without its "не" or its "not" a sentence says the opposite.
    #[test]
    fn a_word_that_says_no_stays() {
        use Language::{English, Russian};
        for (language, said, other, expected) in [
            // Nearly as many letters, so no word seemed to be missing.
            (
                Russian,
                "прошу не оплачивать этот счет",
                "прошу оплачивайте этот счет",
                "прошу не оплачивать этот счет",
            ),
            (
                English,
                "please do not open this door today",
                "please do opening this door today",
                "please do not open this door today",
            ),
            // As many words, but none of them says no.
            (
                Russian,
                "это не лучшие процедуры для нас",
                "это наилучшие из процедур для нас",
                "это не лучшие процедуры для нас",
            ),
            (
                English,
                "we do not know them at all here",
                "we do now know them at all here",
                "we do not know them at all here",
            ),
            (
                English,
                "we don't know them at all here",
                "we do know them at all here",
                "we don't know them at all here",
            ),
            // With fewer letters, `without_losses` keeps the "not" and respells its neighbour.
            (
                English,
                "please do not pay this bill today",
                "please do paid this bill today",
                "please do not paid this bill today",
            ),
            // It says no as well, in other words.
            (
                Russian,
                "это не которые из нас",
                "это некоторые из нас",
                "это некоторые из нас",
            ),
            (
                English,
                "we can not come to the harbor today",
                "we cannot come to the harbor today",
                "we cannot come to the harbor today",
            ),
            // The number stays as in English.
            (
                Russian,
                "с вас 15,50 в магозине утром",
                "с вас 1550 в магазине утром",
                "с вас 15,50 в магазине утром",
            ),
        ] {
            let words: Vec<TimedWord> = said
                .split(' ')
                .enumerate()
                .map(|(index, word)| TimedWord {
                    text: word.to_string(),
                    start: index as f64,
                    end: index as f64 + 0.5,
                })
                .collect();
            let pieces: Vec<Piece> = words
                .iter()
                .map(|word| piece(&format!("\u{2581}{}", word.text), 0.5))
                .collect();
            let listener = Listener {
                score: &|_, _, _| Some(-1.0),
                length: 9_000,
            };
            let kept = BTreeSet::new();
            let ear = Some(&listener);
            let outcome = respell(said, &words, &pieces, other, language, &kept, false, ear);
            assert_eq!(outcome.text, expected);
        }
    }

    /// A take in which every word is unsure. By ear the first one finds what the
    /// second one wrote so many points less likely than its own words.
    fn hear_by_ear(said: &str, other: &str, language: Language, behind: Option<f64>) -> String {
        let words: Vec<TimedWord> = said
            .split_whitespace()
            .enumerate()
            .map(|(index, word)| TimedWord {
                text: word.to_string(),
                start: index as f64,
                end: index as f64 + 0.5,
            })
            .collect();
        let pieces: Vec<Piece> = words
            .iter()
            .map(|word| piece(&format!("\u{2581}{}", word.text), 0.5))
            .collect();
        let own = as_the_model_writes(said);
        let score = |text: &str, from: i64, to: i64| {
            let frames = ((to - from) / FRAME) as f64;
            let behind = behind.filter(|_| !own.contains(text)).unwrap_or(0.0);
            Some((-1.0 - behind / frames) as f32)
        };
        let listener = Listener {
            score: &score,
            length: 20_000,
        };
        let ear = behind.map(|_| &listener);
        let kept = BTreeSet::new();
        respell(said, &words, &pieces, other, language, &kept, false, ear).text
    }

    #[test]
    fn by_ear_no_word_gets_lost_in_either_language() {
        for (language, said, other, expected) in [
            (
                Language::English,
                "we walked down to the harber at noon",
                "we walked harbor at noon",
                "we walked down to the harbor at noon",
            ),
            (
                Language::Russian,
                "мы идем и в магозин утром",
                "мы идем магазин утром",
                "мы идем и в магазин утром",
            ),
        ] {
            assert_eq!(hear_by_ear(said, other, language, Some(1.0)), expected);
        }
    }

    #[test]
    fn by_ear_one_limit_serves_both_languages() {
        for (language, said, other) in [
            (
                Language::English,
                "we met the plumber at noon",
                "we met the doctor at noon",
            ),
            (
                Language::Russian,
                "мы ждем маляра до утра",
                "мы ждем слесаря до утра",
            ),
        ] {
            assert_eq!(hear_by_ear(said, other, language, Some(11.9)), other);
            assert_eq!(hear_by_ear(said, other, language, Some(12.1)), said);
        }
    }

    /// "Don't" and "who's" are two words to the rule and one to the person.
    #[test]
    fn a_word_with_an_apostrophe_is_not_torn() {
        for (said, other, whole, by_ear) in [
            // Without a word lost it would be "do't".
            (
                "I don't think so at all",
                "I do think so at all",
                "I don't think so at all",
                "I don't think so at all",
            ),
            // Its second half alone would be "who'is".
            (
                "who's coming to the harbor",
                "who is coming to the harbor",
                "who's coming to the harbor",
                "who's coming to the harbor",
            ),
            (
                "the captain\u{2019}s ship is here",
                "the captain Scarlet ship is here",
                "the captain\u{2019}s ship is here",
                "the captain\u{2019}s ship is here",
            ),
            // The comma can't go where the apostrophe is: "uh'is".
            (
                "well it's a ship from the harbor",
                "well uh, is a ship from the harbor",
                "well it's a ship from the harbor",
                "well it's a ship from the harbor",
            ),
            // One written word for another.
            (
                "well it's a ship from the harbor",
                "well its a ship from the harbor",
                "well its a ship from the harbor",
                "well its a ship from the harbor",
            ),
            // The half that both have joined stays joined.
            (
                "we can't come to the harbor",
                "we don't come to the harbor",
                "we don't come to the harbor",
                "we don't come to the harbor",
            ),
            (
                "you're coat is in the harbor",
                "your coat is in the harbor",
                "your coat is in the harbor",
                "you're coat is in the harbor",
            ),
        ] {
            let hear = |behind| hear_by_ear(said, other, Language::English, behind);
            assert_eq!(hear(None), whole, "without an ear: {said}");
            assert_eq!(hear(Some(1.0)), by_ear, "by ear: {said}");
        }
    }

    /// A hyphenated word is not torn by a lost half, several words, a stop, or
    /// an apostrophe, while one respelled half beside the same other half keeps
    /// its hyphen.
    #[test]
    fn a_word_with_a_hyphen_is_not_torn() {
        for (said, other, whole, by_ear) in [
            (
                "we saw self-driving cars at noon",
                "we saw selling cars at noon",
                "we saw selling cars at noon",
                "we saw self-driving cars at noon",
            ),
            (
                "we saw self-driving cars at noon",
                "we saw diving cars at noon",
                "we saw diving cars at noon",
                "we saw self-driving cars at noon",
            ),
            (
                "this is a well-known fact at noon",
                "this is a well I know fact at noon",
                "this is a well-known fact at noon",
                "this is a well-known fact at noon",
            ),
            (
                "this is a well-known fact at noon",
                "this is a we do known fact at noon",
                "this is a well-known fact at noon",
                "this is a well-known fact at noon",
            ),
            (
                "this is a well-known fact at noon",
                "this is a well, now fact at noon",
                "this is a well-known fact at noon",
                "this is a well-known fact at noon",
            ),
            (
                "this is a well-known fact at noon",
                "this is a uh, yes fact at noon",
                "this is a well-known fact at noon",
                "this is a well-known fact at noon",
            ),
            (
                "we-are coming to the harbor at noon",
                "we're coming to the harbor at noon",
                "we-are coming to the harbor at noon",
                "we-are coming to the harbor at noon",
            ),
            (
                "this is a well-known fact at noon",
                "this is a well-to-do fact at noon",
                "this is a well-to-do fact at noon",
                "this is a well-to-do fact at noon",
            ),
            (
                "this is a well-knon fact at noon",
                "this is a well known fact at noon",
                "this is a well-known fact at noon",
                "this is a well-known fact at noon",
            ),
            (
                "they filed counter-claims at noon today",
                "they filed counterclaims at noon today",
                "they filed counterclaims at noon today",
                "they filed counterclaims at noon today",
            ),
        ] {
            let hear = |behind| hear_by_ear(said, other, Language::English, behind);
            assert_eq!(hear(None), whole, "without an ear: {said}");
            assert_eq!(hear(Some(1.0)), by_ear, "by ear: {said}");
        }
    }

    #[test]
    fn another_take_is_not_heard_at_all() {
        let outcome = hear("мы идем в магозин утром", "вы видели магазин", 0.5, &[]);
        assert!(!outcome.heard_other && outcome.changes.is_empty());
        assert!(hear("мы идем домой", "алло мы идем домой", 0.5, &[]).heard_other);
        assert!(!hear("", "кто-то говорит", 0.5, &[]).heard_other);
    }

    /// The count of the table, without the table.
    #[test]
    fn the_changes_are_counted_as_word_by_word() {
        let mut seed = 0x2545_F491_4F6C_DD1Du64;
        for case in 0..400usize {
            let mut text = |length: usize| -> Vec<Vec<char>> {
                (0..length)
                    .map(|_| {
                        seed ^= seed << 13;
                        seed ^= seed >> 7;
                        seed ^= seed << 17;
                        vec![char::from(b'a' + (seed >> 20) as u8 % (1 + case as u8 % 5))]
                    })
                    .collect()
            };
            let (old, new) = (text(case * 7 % 200), text(case * 11 % 200));
            let mut row: Vec<usize> = (0..=new.len()).collect();
            for (index, word) in old.iter().enumerate() {
                let mut diagonal = row[0];
                row[0] = index + 1;
                for (place, other) in new.iter().enumerate() {
                    let above = row[place + 1];
                    row[place + 1] = if word == other {
                        diagonal
                    } else {
                        diagonal.min(above).min(row[place]) + 1
                    };
                    diagonal = above;
                }
            }
            let (old, new): (Vec<&[char]>, Vec<&[char]>) = (
                old.iter().map(Vec::as_slice).collect(),
                new.iter().map(Vec::as_slice).collect(),
            );
            assert_eq!(changes(&old, &new), row[new.len()], "{case}");
        }
    }

    #[test]
    fn the_steps_are_the_ones_the_rule_was_measured_with() {
        let list = |text: &str| -> Vec<Vec<char>> {
            text.split_whitespace()
                .map(|w| w.chars().collect())
                .collect()
        };
        for (old, new, expected) in [
            ("a b c a b", "a b a b c", "+0,0,0,2 =0,3,2,5 -3,5,5,5"),
            (
                "a x b x c",
                "x a x c x",
                "+0,0,0,1 =0,2,1,3 ~2,3,3,4 =3,4,4,5 -4,5,5,5",
            ),
            ("a a a", "a a", "=0,2,0,2 -2,3,2,2"),
            ("a b", "b a", "+0,0,0,1 =0,1,1,2 -1,2,2,2"),
            (
                "q a b x c d",
                "a b y c d f",
                "-0,1,0,0 =1,3,0,2 ~3,4,2,3 =4,6,3,5 +6,6,5,6",
            ),
            ("", "a", "+0,0,0,1"),
            ("", "", ""),
        ] {
            let actual: Vec<String> = steps(&list(old), &list(new))
                .iter()
                .map(|step| {
                    let kind = match (step.same, step.old.is_empty(), step.new.is_empty()) {
                        (true, ..) => '=',
                        (_, true, _) => '+',
                        (_, _, true) => '-',
                        _ => '~',
                    };
                    let (old, new) = (&step.old, &step.new);
                    format!("{kind}{},{},{},{}", old.start, old.end, new.start, new.end)
                })
                .collect();
            assert_eq!(actual.join(" "), expected, "{old} | {new}");
        }
    }

    #[test]
    fn marks_and_capitals_survive_a_changed_word() {
        for (said, other, expected) in [
            (
                "Мы идем в «магозин», утром!",
                "мы идем в магазин. Утром?",
                "Мы идем в «магазин», утром!",
            ),
            // Marks between as many words, and between another number of them.
            (
                "вот дамик, стаял там давно",
                "вот домик стоял там давно",
                "вот домик, стоял там давно",
            ),
            (
                "вот дамик стаял там давно",
                "вот домик, стоял там давно",
                "вот домик стоял там давно",
            ),
            (
                "вот нетда тут давно",
                "вот нет, да тут давно",
                "вот нет, да тут давно",
            ),
            // A hyphen is spelling.
            ("вот какойто дом", "вот какой-то дом", "вот какой-то дом"),
            (
                "вот какои токи дом",
                "вот какой-таки дом",
                "вот какой-таки дом",
            ),
            (
                "вот какои-токи дом",
                "вот какой таки дом",
                "вот какой таки дом",
            ),
            (
                "скажи по-руски, это",
                "скажи по русски это",
                "скажи по-русски, это",
            ),
            // A capital inside a sentence is the word's.
            (
                "вчера наста пришла домой",
                "Вчера Настя пришла домой.",
                "вчера Настя пришла домой",
            ),
            (
                "вчера Расса выпала утром",
                "вчера роса выпала утром",
                "вчера роса выпала утром",
            ),
            // The capital of a sentence is the place's.
            (
                "Да. Дамик стоит там",
                "да, домик стоит там",
                "Да. Домик стоит там",
            ),
            (
                "да, дамик стоит там",
                "Да. Домик стоит там",
                "да, домик стоит там",
            ),
            ("Дамик стоит там", "домик стоит там", "Домик стоит там"),
            (
                "Нисомной он там стоит",
                "не со мной он там стоит",
                "Не со мной он там стоит",
            ),
            (
                "да, мгк стоит там",
                "Да. МГУ стоит там",
                "да, МГУ стоит там",
            ),
            // ё and е are one letter to the rule, and the spelling is kept.
            ("вот чюрный дом", "вот чёрный дом", "вот чёрный дом"),
            ("вот черный дом", "вот чёрный дом", "вот черный дом"),
            // Everything outside a place, byte for byte.
            (
                "  Мы\u{A0}идем — в  магозин…\nутром ",
                "Мы идем в магазин утром",
                "  Мы\u{A0}идем — в  магазин…\nутром ",
            ),
        ] {
            assert_eq!(text(said, other), expected, "{said} | {other}");
        }
    }

    #[test]
    fn a_changed_word_keeps_its_times() {
        let outcome = hear(
            "мы идем в магозин, утром",
            "мы идем в магазин утром",
            0.5,
            &[],
        );
        assert_eq!(spelled(&outcome), ["мы", "идем", "в", "магазин,", "утром"]);
        assert_eq!((outcome.words[3].start, outcome.words[3].end), (3.0, 3.5));
        assert_eq!(
            outcome.changes,
            [Change {
                was: 3..4,
                now: 3..4
            }]
        );
    }

    #[test]
    fn as_many_words_as_before_keep_the_pause_between_them() {
        let said = "вот дамик стаял там давно";
        let outcome = hear(said, "вот домик стоял там давно", 0.5, &[]);
        assert_eq!(
            outcome.changes,
            [Change {
                was: 1..3,
                now: 1..3
            }]
        );
        assert_eq!((outcome.words[1].end, outcome.words[2].start), (1.5, 2.0));
    }

    #[test]
    fn another_number_of_words_shares_the_time() {
        let more = hear("вот нисомной тут", "вот не со мной тут", 0.5, &[]);
        assert_eq!(spelled(&more), ["вот", "не", "со", "мной", "тут"]);
        assert_eq!(
            more.changes,
            [Change {
                was: 1..2,
                now: 1..4
            }]
        );
        assert_eq!((more.words[1].start, more.words[3].end), (1.0, 1.5));
        assert!((more.words[2].start - (1.0 + 0.5 / 3.0)).abs() < 1e-9);
        assert_eq!(more.words[4].start, 2.0);

        let fewer = hear("вот не ту да там", "вот не туда там", 0.5, &[]);
        assert_eq!(spelled(&fewer), ["вот", "не", "туда", "там"]);
        assert_eq!((fewer.words[2].start, fewer.words[2].end), (2.0, 3.5));
        assert_eq!(
            fewer.changes,
            [Change {
                was: 2..4,
                now: 2..3
            }]
        );
    }

    #[test]
    fn two_places_in_one_word_are_one_change() {
        let outcome = hear(
            "вот северо-и-запатный ветер и дождь",
            "вот севера-и-западный ветер и дождь",
            0.5,
            &[],
        );
        assert_eq!(outcome.text, "вот севера-и-западный ветер и дождь");
        assert_eq!(
            outcome.changes,
            [Change {
                was: 1..2,
                now: 1..2
            }]
        );
        assert_eq!(spelled(&outcome).join(" "), outcome.text);
    }

    #[test]
    fn words_that_are_not_the_text_change_nothing() {
        let words = [TimedWord {
            text: "мой".into(),
            start: 0.0,
            end: 1.0,
        }];
        let pieces = [piece("\u{2581}мой", 0.5), piece("\u{2581}дамик", 0.5)];
        let outcome = respell(
            "мой дамик",
            &words,
            &pieces,
            "мой домик",
            Language::Russian,
            &BTreeSet::new(),
            false,
            None,
        );
        assert_eq!(outcome.text, "мой дамик");
        assert!(!outcome.heard_other);
    }

    fn entry(spoken: &str, written: &str, inflects: bool) -> DictionaryReplacement {
        DictionaryReplacement {
            id: String::new(),
            spoken: spoken.into(),
            written: written.into(),
            inflects,
            no_acoustic_boost: false,
            allows_phonetic_matching: inflects,
        }
    }

    fn kept(text: &str, dictionary: &[DictionaryReplacement]) -> Vec<usize> {
        let pipeline = TextPipeline {
            replacements: dictionary.to_vec(),
            ..Default::default()
        };
        let after = pipeline.run(text).provenance.after_dictionary;
        keeping(text, &after, dictionary).into_iter().collect()
    }

    #[test]
    fn a_kept_word_holds_its_whole_place() {
        let hear = |kept: usize| {
            hear(
                "вот дамик стаял там давно",
                "вот домик стоял там давно",
                0.5,
                &[kept],
            )
            .text
        };
        assert_eq!(hear(2), "вот дамик стаял там давно");
        assert_eq!(hear(3), "вот домик стоял там давно");
    }

    #[test]
    fn taught_words_names_and_commands_are_kept() {
        let company = [entry("вайваи", "Вайвай", true)];
        assert_eq!(kept("это вайваи сегодня", &company), [1]);
        assert_eq!(kept("это Вайвай, сегодня", &company), [1]);
        assert!(kept("это другое слово", &company).is_empty());
        // In its cases.
        assert_eq!(
            kept("отдай Гришину письмо", &[entry("Гришин", "Гришин", true)]),
            [1]
        );
        assert!(kept("отдай Гришину письмо", &[entry("Гришин", "Гришин", false)]).is_empty());
        assert_eq!(
            kept("деплоем займись", &[entry("деплой", "деплой", true)]),
            [0]
        );
        // As a whole only.
        let phrase = [entry("пул в мастер", "пул в мастер", true)];
        assert_eq!(kept("сделай пул в мастер сегодня", &phrase), [1, 2, 3]);
        assert!(kept("мы живем в городе", &phrase).is_empty());
        // What the name step puts in.
        assert_eq!(
            kept(
                "поставь рейкост вместо поиска",
                &[entry("Raycast", "Raycast", true)]
            ),
            [1]
        );
        // A command, and nothing at all.
        assert_eq!(kept("Мы идем домой. Новая строка", &[]), [3, 4]);
        assert!(kept("Мы идём в магазин.", &[]).is_empty());
        assert!(kept("", &[]).is_empty());
    }

    /// The early look at the first two letters rules out no entry that is there.
    #[test]
    fn every_entry_of_a_dictionary_is_found() {
        let mut dictionary = crate::starter::developer();
        dictionary.push(entry("семёнов", "Семёнов", true));
        dictionary.push(entry(".net", ".NET", true));
        dictionary.push(entry("x", "икс", true));
        for known in &dictionary {
            for form in [&known.spoken, &known.written] {
                let words = letters_of(form).len();
                for text in [
                    format!("вот {form} там"),
                    format!("вот ({}), там", form.to_uppercase()),
                ] {
                    let kept = keeping(&text, &text, std::slice::from_ref(known));
                    assert!((1..=words).all(|word| kept.contains(&word)));
                }
            }
        }
    }

    /// Two hours of the same sentence and the same command. Every copy of a word
    /// could be compared with every other one, for each word that changes.
    #[test]
    fn a_take_that_repeats_its_commands_costs_no_more_than_a_long_one() {
        for (language, said, heard, changes) in [
            (
                Language::Russian,
                "Запиши адрис. Забудь это.",
                "Запиши адрес. Забудь это.",
                1,
            ),
            (
                Language::English,
                "Use this adress. Scratch that.",
                "Use this address. Scratch that.",
                1,
            ),
            // Most of the words, in another order.
            (
                Language::English,
                "Call Anna now. Scratch that.",
                "Call me Anna. Scratch that.",
                0,
            ),
        ] {
            // The first length shows it in seconds, the second takes hours.
            for (copies, limit) in [(200, 1_000), (4_000, 5_000)] {
                let text = [said].repeat(copies).join(" ");
                let other = [heard].repeat(copies).join(" ");
                let pieces: Vec<Piece> = text
                    .split(' ')
                    .map(|word| piece(&format!("\u{2581}{word}"), 0.5))
                    .collect();
                let kept = BTreeSet::new();
                let start = std::time::Instant::now();
                let outcome = respell(&text, &[], &pieces, &other, language, &kept, false, None);
                let took = start.elapsed();
                assert_eq!(outcome.changes.len(), copies * changes, "{said}");
                // Unoptimized code is slower by about ten times, and gets ten
                // times what it takes on a quiet machine.
                let limit = std::time::Duration::from_millis(limit);
                let share = if cfg!(debug_assertions) { 1 } else { 10 };
                assert!(took < limit / share, "{copies} copies of {said}: {took:?}");
            }
        }
    }

    /// The rule stands between a person and their words, so on thirty seconds
    /// of speech and two thousand taught words it may take a millisecond.
    #[test]
    fn a_long_take_costs_a_millisecond_at_most() {
        let said = "мы вчера долго говорили про новый дамик у озера и решили что крыша \
                    течёт а значит надо звать мастера который всё починит до зимы";
        let heard = said.replace("дамик", "домик").replace("долго", "долга");
        let text = [said; 3].join(" ");
        let other = [heard.as_str(); 3].join(" ");
        let words: Vec<TimedWord> = text
            .split(' ')
            .enumerate()
            .map(|(index, word)| TimedWord {
                text: word.to_string(),
                start: index as f64 * 0.4,
                end: index as f64 * 0.4 + 0.3,
            })
            .collect();
        let pieces: Vec<Piece> = text
            .split(' ')
            .map(|word| piece(&format!("\u{2581}{word}"), 0.5))
            .collect();
        let parts = [
            "ба", "во", "гу", "де", "жи", "за", "ку", "ло", "ми", "ну", "по", "ра", "се",
        ];
        let taught: Vec<DictionaryReplacement> = (0..2_000)
            .map(|n| {
                let word = [n % 13, n / 13 % 13, n / 169 % 13].map(|part| parts[part]);
                entry(&word.concat(), &word.concat(), true)
            })
            .collect();

        let best = (0..20)
            .map(|_| {
                let start = std::time::Instant::now();
                let kept = keeping(&text, &text, &taught);
                let outcome = respell(
                    &text,
                    &words,
                    &pieces,
                    &other,
                    Language::Russian,
                    &kept,
                    true,
                    None,
                );
                assert_eq!(outcome.changes.len(), 6);
                start.elapsed()
            })
            .min()
            .unwrap_or_default();
        // Unoptimized code is slower by ten to thirty times.
        let limit = if cfg!(debug_assertions) { 30 } else { 1 };
        assert!(
            best < std::time::Duration::from_millis(limit),
            "it took {best:?}"
        );
    }
}
