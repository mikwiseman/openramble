//! A second recognizer that may respell a word the first one was unsure of.
//!
//! Port of `SecondEar` in
//! `Packages/DictationCore/Sources/DictationCore/SecondEar.swift`, which is the
//! specification and says why the rule is what it is. The numbers and the way
//! the two texts are laid side by side were measured together: a change to
//! either is another rule.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::ops::Range;

use crate::cyrillic::{is_not_russian, is_russian_letter};
use crate::dictionary::{is_inflectable, DictionaryReplacement, ENDINGS};

/// From this certainty of its least certain piece on, a word stays.
const CERTAIN: f64 = 0.98;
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
const fn reach(language: Language) -> f64 {
    match language {
        Language::English => 12.0,
        Language::Russian => 20.0,
    }
}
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

/// What the take says once the second recognizer has been asked.
///
/// `words` is `text` cut at its white space, with times, or nothing. Words that
/// are not the text change nothing: their times would be wrong. `pieces` is
/// every token of the first recognizer in order, `other` what the second one
/// wrote, `language` whose second one that was, `kept` what [`keeping`] gave,
/// and `in_pieces` says whether the second one read the take piece by piece.
///
/// With a `listener` the first one decides by ear, and it doesn't matter
/// whether the words sound alike or the texts have much in common. It needs
/// the times of the words: without them the rule is the one without it.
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
                return listener.hears(step, &second, &first, &runs, words, reach(language));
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
    if in_pieces || listener.is_some() && language == Language::Russian {
        places = places
            .into_iter()
            .flat_map(|place| without_losses(place, &second.words, &first.words))
            .collect();
    }
    places.retain(|place| !loses_a_no(place, &second, &first));
    if places.is_empty() {
        return unchanged(true);
    }
    let result = write(&places, &second, &first, &runs, words);
    // Cleanup hears a command even with a hesitation between its words.
    if !keeps_take_backs(&first, &Written::of(&result.text)) {
        return unchanged(true);
    }
    result
}

/// Two commands can trade places without changing the count. Anchor each
/// to its sentence so a word split in an earlier sentence remains harmless.
fn correction_places(text: &Written) -> Vec<(usize, Range<usize>)> {
    let (commands, _) = crate::clean::correction_summary(
        text.words.iter().map(|word| word.letters.iter().collect()),
    );
    let (mut sentence, mut start, mut next) = (0, 0, 0);
    commands
        .into_iter()
        .map(|command| {
            while next <= command.start {
                if text.starts_sentence(next) {
                    sentence += 1;
                    start = next;
                }
                next += 1;
            }
            (sentence, command.start - start..command.end - start)
        })
        .collect()
}

/// A stop can move while the command still opens the same numbered sentence.
/// Line up the words cleanup saw. A split or join is safe only within one
/// sentence, with every word taken back by the same command or kept.
fn keeps_take_backs(first: &Written, revised: &Written) -> bool {
    let places = correction_places(first);
    if places != correction_places(revised) {
        return false;
    }
    if places.is_empty() {
        return true;
    }
    let old = crate::clean::through_last_correction(first.text);
    let new = crate::clean::through_last_correction(revised.text);
    let letters = |words: &[crate::clean::CorrectionWord]| -> Vec<Vec<char>> {
        words.iter().map(|w| w.word.chars().collect()).collect()
    };
    for step in steps(&letters(&old), &letters(&new)) {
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
    /// `reach` less likely than the first one's, over the same frames and with
    /// one word on either side. A text it can't score is not heard.
    fn hears(
        &self,
        place: &Step,
        second: &Written,
        first: &Written,
        runs: &[Range<usize>],
        words: &[TimedWord],
        reach: f64,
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
            .any(|theirs| ours - theirs <= reach)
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
            parts.push(Step {
                same: false,
                old: word..word + 1,
                new: candidate..candidate + 1,
            });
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

/// Whether two texts are nearly the same: at most three words in ten have to
/// change, and the second is at most two words longer.
fn are_near(old: &[Vec<char>], new: &[Vec<char>]) -> bool {
    if old.is_empty() || new.len() > old.len() + GROWTH {
        return false;
    }
    let mut row: Vec<usize> = (0..=new.len()).collect();
    for (index, word) in old.iter().enumerate() {
        let mut diagonal = row[0];
        row[0] = index + 1;
        for (place, candidate) in new.iter().enumerate() {
            let above = row[place + 1];
            row[place + 1] = if word == candidate {
                diagonal
            } else {
                diagonal.min(above).min(row[place]) + 1
            };
            diagonal = above;
        }
    }
    row[new.len()] * 10 <= old.len() * 3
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

    let mut result = vec![1.0; words.len()];
    let written: Vec<Vec<char>> = words.iter().map(|word| word.letters.clone()).collect();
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
/// capitals ("МГУ") is never made small.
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
    if model.is_uppercase() {
        return letter.to_uppercase().chain(rest.chars()).collect();
    }
    if model.is_lowercase() && !rest.chars().any(char::is_uppercase) {
        return letter.to_lowercase().chain(rest.chars()).collect();
    }
    word.to_string()
}

// Words

/// A word as the two texts are compared: small letters and digits, е for ё.
struct PlainWord {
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

    fn letters(&self) -> Vec<Vec<char>> {
        self.words.iter().map(|word| word.letters.clone()).collect()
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
            return matches!(self.gap_before(word), "'" | "\u{2019}");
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
fn plain_words(text: &str) -> Vec<PlainWord> {
    let mut words: Vec<PlainWord> = Vec::new();
    let mut open = false;
    for (index, character) in text.char_indices() {
        if !character.is_alphanumeric() {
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

fn letters_of(text: &str) -> Vec<Vec<char>> {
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
struct Step {
    same: bool,
    old: Range<usize>,
    new: Range<usize>,
}

/// Lays two word lists side by side: the longest run of words both have, the
/// earliest of several, then the same again on either side of it.
///
/// This is not the shortest list of edits, and it must not become one: the rule
/// was measured with exactly these places.
fn steps(old: &[Vec<char>], new: &[Vec<char>]) -> Vec<Step> {
    let mut positions: HashMap<&[char], Vec<usize>> = HashMap::new();
    for (index, word) in new.iter().enumerate() {
        positions.entry(word).or_default().push(index);
    }

    // Start in the old list, start in the new one, how many.
    let mut shared: Vec<(usize, usize, usize)> = Vec::new();
    let mut open = vec![(0..old.len(), 0..new.len())];
    while let Some((left, right)) = open.pop() {
        let mut best = (left.start, right.start, 0);
        let mut ending: HashMap<usize, usize> = HashMap::new();
        for index in left.clone() {
            let mut longer = HashMap::new();
            for &position in positions.get(old[index].as_slice()).into_iter().flatten() {
                if !right.contains(&position) {
                    continue;
                }
                let before = position.checked_sub(1).and_then(|p| ending.get(&p));
                let count = before.copied().unwrap_or(0) + 1;
                longer.insert(position, count);
                if count > best.2 {
                    best = (index + 1 - count, position + 1 - count, count);
                }
            }
            ending = longer;
        }
        if best.2 == 0 {
            continue;
        }
        shared.push(best);
        open.push((left.start..best.0, right.start..best.1));
        open.push((best.0 + best.2..left.end, best.1 + best.2..right.end));
    }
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
            // As many words, but none of them says no.
            (
                Russian,
                "это не лучшие процедуры для нас",
                "это наилучшие из процедур для нас",
                "это не лучшие процедуры для нас",
            ),
            (
                English,
                "we don't know them at all here",
                "we do know them at all here",
                "we don't know them at all here",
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

    #[test]
    fn another_take_is_not_heard_at_all() {
        let outcome = hear("мы идем в магозин утром", "вы видели магазин", 0.5, &[]);
        assert!(!outcome.heard_other && outcome.changes.is_empty());
        assert!(hear("мы идем домой", "алло мы идем домой", 0.5, &[]).heard_other);
        assert!(!hear("", "кто-то говорит", 0.5, &[]).heard_other);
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
