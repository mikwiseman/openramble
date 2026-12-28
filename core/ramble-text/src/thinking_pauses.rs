//! Finds the full stops a thinking pause may have put into a Russian sentence,
//! and takes them back when a second listen does not write them.
//!
//! Who thinks aloud stops for seconds in the middle of a sentence. The
//! recognizer takes the quiet for the end: "Мы хотели. Поехать туда летом". A
//! long take is also cut there and its halves are heard one by one, so the
//! first half ends with a stop and the second begins with a capital.
//! [`crate::false_stops`] sees only the stop before a small letter.
//!
//! The cure is to hear the place again as one stretch, a few seconds on each
//! side, with the quiet shortened to half a second. Only the mark and the size
//! of the next letter are taken from that. The words stay as they were heard,
//! and where the second listen has other words there, nothing changes.
//!
//! In English the second listen takes real ends away and repairs next to
//! nothing, so only Russian words are looked at.
//!
//! Nothing is heard here: [`Pauses`] says which stretches are to be heard, and
//! whoever has the recognizer gives the words back. Ported from
//! `ThinkingPauses.swift` and `PauseListener.swift`, which has the measurements.

use crate::context_gate::TimedWordSpan;
use crate::false_stops;
use std::ops::Range;
use std::time::Duration;

/// The shortest quiet that is looked at, in milliseconds like all of these.
const SHORTEST: i64 = 700;
/// What is left of a longer quiet for the second listen.
const KEPT: i64 = 500;
/// How much is heard on each side.
const AROUND: i64 = 6_000;
/// The longest stretch that is heard at once, without its long pauses.
const LONGEST: i64 = 30_000;
/// The recognizer names a word up to this much before its sound.
const EARLY: i64 = 50;
const FRAME: i64 = 20;
/// With less sound than this after a pause the answer is not final.
const ENOUGH_AFTER: i64 = 3_000;

/// Mono sound, and from which sample value on somebody speaks.
#[derive(Clone, Copy)]
pub struct Sound<'a> {
    pub samples: &'a [f32],
    pub rate: u32,
    pub peak: f32,
}

impl Sound<'_> {
    fn count(&self, ms: i64) -> usize {
        usize::try_from(ms.max(0) * i64::from(self.rate) / 1_000).unwrap_or(usize::MAX)
    }

    fn at(&self, ms: i64) -> usize {
        self.count(ms).min(self.samples.len())
    }

    fn ms(&self, sample: usize) -> i64 {
        sample as i64 * 1_000 / i64::from(self.rate.max(1))
    }
}

/// A stop at a pause: the word after it, and where the quiet lies.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Doubt {
    word: usize,
    quiet: Range<usize>,
}

/// One stretch to hear again.
#[derive(Debug, Clone, PartialEq)]
pub struct Listen {
    pub samples: Vec<f32>,
    middles: Vec<Middle>,
}

impl Listen {
    /// Whether this hears every pause that `other` would hear.
    #[must_use]
    pub fn covers(&self, other: &Listen) -> bool {
        other.middles.iter().all(|other| {
            self.middles
                .iter()
                .any(|own| overlaps(&own.quiet, &other.quiet))
        })
    }
}

/// A pause in a [`Listen`].
#[derive(Debug, Clone, PartialEq, Eq)]
struct Middle {
    doubt: Doubt,
    /// Where its middle is in the shortened sound.
    at: i64,
    /// Where the quiet is in the whole take, and how much sound followed it.
    quiet: Range<i64>,
    after: i64,
}

/// What a second listen wrote at a pause.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Answer {
    has_comma: bool,
    /// Whether the next word begins small.
    goes_on: bool,
}

/// What the second listen has at one pause of the take.
#[derive(Debug)]
struct Heard {
    quiet: Range<i64>,
    words: Vec<TimedWordSpan>,
    after: i64,
}

/// The end of a recognized piece.
#[derive(Debug)]
struct Piece {
    /// Where the piece ends in the take, in samples.
    end: usize,
    samples: Vec<f32>,
    words: Vec<TimedWordSpan>,
}

/// The thinking pauses of one take, and what was heard at them.
#[derive(Debug, Default)]
pub struct Pauses {
    heard: Vec<Heard>,
    /// The last recognized piece, for the pause between it and the next.
    last: Option<Piece>,
    has_listened: bool,
    /// How long somebody has waited for them since the key came up. Whoever has
    /// the clock writes it down here.
    pub waited: Duration,
}

impl Pauses {
    /// Whether the engine heard anything for this take but the take itself.
    /// Then it cannot be asked any more how a word of the take sounded.
    #[must_use]
    pub fn has_listened(&self) -> bool {
        self.has_listened
    }

    /// The stretches to hear in a piece of the running take that begins at the
    /// sample `base`, and between it and the piece before. `is_kept` is false
    /// for a piece that may still grow.
    pub fn in_piece(
        &mut self,
        words: &[TimedWordSpan],
        sound: Sound<'_>,
        base: usize,
        is_kept: bool,
    ) -> Vec<Listen> {
        let before = self.last.as_ref().filter(|last| last.end == base);
        let head = before.map_or(0, |last| last.samples.len());
        let shift = sound.ms(head);
        let samples = [before.map_or(&[][..], |last| &last.samples), sound.samples].concat();
        let mut all = before.map_or_else(Vec::new, |last| last.words.clone());
        all.extend(words.iter().map(|word| moved(word, shift)));
        let joined = Sound {
            samples: &samples,
            ..sound
        };
        let start = sound.ms(base) - shift;

        let mut doubts = doubts(&all, joined);
        doubts.retain(|doubt| {
            let after = joined.ms(samples.len() - doubt.quiet.end);
            // The next piece brings more of what follows.
            if is_kept && after < ENOUGH_AFTER {
                return false;
            }
            self.known(&in_take(&doubt.quiet, joined, start))
                .is_none_or(|known| known.after < ENOUGH_AFTER && after >= ENOUGH_AFTER)
        });
        let listens = listens(&doubts, &all, joined, start);
        if is_kept {
            let from = sound.samples.len() - sound.at(2 * AROUND);
            let start = sound.ms(from);
            self.last = Some(Piece {
                end: base + sound.samples.len(),
                samples: sound.samples[from..].to_vec(),
                words: words
                    .iter()
                    .filter(|word| word.start_ms >= start)
                    .map(|word| moved(word, -start))
                    .collect(),
            });
        }
        listens
    }

    /// The stretches of the finished take that nobody has heard yet.
    #[must_use]
    pub fn left(&self, words: &[TimedWordSpan], take: Sound<'_>) -> Vec<Listen> {
        let mut doubts = doubts(words, take);
        doubts.retain(|doubt| self.known(&in_take(&doubt.quiet, take, 0)).is_none());
        listens(&doubts, words, take, 0)
    }

    /// Call this before `listen` is given to the engine, even if it may fail.
    pub fn begin(&mut self) {
        self.has_listened = true;
    }

    /// `words`: what the engine wrote for `listen`.
    pub fn keep(&mut self, listen: &Listen, words: &[TimedWordSpan]) {
        for middle in &listen.middles {
            self.heard
                .retain(|heard| !overlaps(&heard.quiet, &middle.quiet));
            self.heard.push(Heard {
                quiet: middle.quiet.clone(),
                words: around(middle.at, words).to_vec(),
                after: middle.after,
            });
        }
    }

    /// The finished take without the stops that no second listen wrote, or
    /// nothing where it stays as it is. `text` is `words` with a space between.
    #[must_use]
    pub fn settled(
        &self,
        text: &str,
        words: &[TimedWordSpan],
    ) -> Option<(String, Vec<TimedWordSpan>)> {
        if !text
            .split_whitespace()
            .eq(words.iter().map(|word| word.text.as_str()))
        {
            return None;
        }
        if self.heard.is_empty() {
            return None;
        }
        // "Не забудь это" is negated. "Удали последнее сообщение" has an
        // object. Keep the indices, including hesitations, for real commands.
        let (_, kept) = crate::clean::correction_summary(words.iter().enumerate().map(|(i, w)| {
            if i > 0 && words[i - 1].text.to_lowercase() == "не" {
                return String::new();
            }
            let word = bare(&w.text).to_lowercase();
            if matches!(word.as_str(), "последнее" | "это")
                && w.text.ends_with(char::is_alphabetic)
                && i + 1 < words.len()
                && is_russian(bare(&words[i + 1].text))
                && !crate::clean::is_only_hesitation(&words[i + 1].text)
                && !false_stops::opens_its_own_sentence(
                    words[i + 1..].iter().take(3).map(|w| w.text.as_str()),
                )
            {
                return String::new();
            }
            word
        }));
        let answers: Vec<(usize, Answer)> = self
            .heard
            .iter()
            .filter_map(|known| {
                let next = word_after((known.quiet.start + known.quiet.end) / 2, words)?;
                if next <= kept {
                    return None;
                }
                let (before, after) = (&words[next - 1].text, &words[next].text);
                Some((next, answer(&known.words, before, after)?))
            })
            .collect();
        if answers.is_empty() {
            return None;
        }
        let words = applying(&answers, words);
        let text: Vec<&str> = words.iter().map(|word| word.text.as_str()).collect();
        Some((text.join(" "), words))
    }

    fn known(&self, quiet: &Range<i64>) -> Option<&Heard> {
        self.heard
            .iter()
            .find(|heard| overlaps(&heard.quiet, quiet))
    }
}

fn overlaps(one: &Range<i64>, other: &Range<i64>) -> bool {
    one.start < other.end && other.start < one.end
}

fn in_take(quiet: &Range<usize>, sound: Sound<'_>, start: i64) -> Range<i64> {
    start + sound.ms(quiet.start)..start + sound.ms(quiet.end)
}

fn moved(word: &TimedWordSpan, by: i64) -> TimedWordSpan {
    TimedWordSpan {
        text: word.text.clone(),
        start_ms: word.start_ms + by,
        end_ms: word.end_ms + by,
    }
}

// Which stops

/// The stops in `words` at a pause that a second listen may take back.
fn doubts(words: &[TimedWordSpan], sound: Sound<'_>) -> Vec<Doubt> {
    (1..words.len())
        .filter(|&index| may_be_false(words, index))
        .filter_map(|index| {
            // The quiet between the two words, looked for a little further.
            let (before, next) = (words[index - 1].start_ms, words[index].start_ms);
            let range = sound.at(before - 500)..sound.at(next + 500);
            let runs = quiet_runs(sound, range, SHORTEST);
            let mut between = runs.iter().filter(|run| {
                let middle = sound.ms(run.start + run.len() / 2);
                middle > before + EARLY && middle <= next + EARLY
            });
            let first = between.next()?;
            let last = between.next_back().unwrap_or(first);
            Some(Doubt {
                word: index,
                quiet: first.start..last.end,
            })
        })
        .collect()
}

/// Whether the words around `index` have a stop between them that could be
/// wrong: a Russian word that is not shortened, and a Russian word with a
/// capital that opens no command, correction or hesitation.
fn may_be_false(words: &[TimedWordSpan], index: usize) -> bool {
    let before = &words[index - 1].text;
    let (last, next) = (bare(before), bare(&words[index].text));
    before.ends_with(['.', '?', '…'])
        && last.chars().count() >= 2
        && is_russian(last)
        && is_russian(next)
        && next.starts_with(char::is_uppercase)
        && !false_stops::is_shortened(last)
        && !false_stops::ends_with_a_command(
            words[index.saturating_sub(3)..index]
                .iter()
                .map(|word| bare(&word.text)),
        )
        && !false_stops::opens_its_own_sentence(
            words[index..].iter().take(3).map(|word| word.text.as_str()),
        )
}

/// The word after a pause with its middle at `middle`, if the stop before it
/// could be wrong.
fn word_after(middle: i64, words: &[TimedWordSpan]) -> Option<usize> {
    words
        .iter()
        .position(|word| word.start_ms + EARLY >= middle)
        .filter(|&next| next > 0 && may_be_false(words, next))
}

// What to hear again

/// The stretches around `doubts`. Pauses near each other are heard at once.
fn listens(doubts: &[Doubt], words: &[TimedWordSpan], sound: Sound<'_>, start: i64) -> Vec<Listen> {
    let around = sound.count(AROUND);
    let mut groups: Vec<(Range<usize>, Vec<Doubt>)> = Vec::new();
    for doubt in doubts {
        let from = doubt.quiet.start.saturating_sub(around);
        let to = (doubt.quiet.end + around).min(sound.samples.len());
        if let Some((range, group)) = groups.last_mut().filter(|(range, _)| from < range.end) {
            let quiet: usize = group.iter().map(|other| other.quiet.len()).sum();
            if (to - range.start).saturating_sub(quiet + doubt.quiet.len()) <= sound.count(LONGEST)
            {
                range.end = to;
                group.push(doubt.clone());
                continue;
            }
        }
        groups.push((from..to, vec![doubt.clone()]));
    }
    groups
        .into_iter()
        .map(|(range, group)| {
            let range = between_words(range, &group, words, sound);
            listen(range, &group, sound, start)
        })
        .collect()
}

/// Moves the ends of a stretch so that they cut no word in two.
fn between_words(
    range: Range<usize>,
    doubts: &[Doubt],
    words: &[TimedWordSpan],
    sound: Sound<'_>,
) -> Range<usize> {
    let (Some(first), Some(last)) = (doubts.first(), doubts.last()) else {
        return range;
    };
    let (mut from, mut to) = (range.start, range.end);
    if from > 0 {
        let quiet = sound.ms(first.quiet.start);
        if let Some(word) = words[..first.word]
            .iter()
            .find(|word| word.start_ms >= sound.ms(from) && word.start_ms < quiet - 1_000)
        {
            from = sound.at(word.start_ms - 80);
        }
    }
    if to < sound.samples.len() {
        let quiet = sound.ms(last.quiet.end);
        if let Some(word) = words[last.word..]
            .iter()
            .rfind(|word| word.start_ms > quiet + 1_000 && word.start_ms <= sound.ms(to))
        {
            to = sound.at(word.start_ms - 20);
        }
    }
    from..to
}

/// The sound of `range` with every quiet shortened.
fn listen(range: Range<usize>, doubts: &[Doubt], sound: Sound<'_>, start: i64) -> Listen {
    let half = sound.count(KEPT) / 2;
    let mut samples = Vec::with_capacity(range.len());
    let mut middles: Vec<Middle> = Vec::new();
    let mut copied = range.start;
    for run in quiet_runs(sound, range.clone(), KEPT) {
        samples.extend_from_slice(&sound.samples[copied..run.start + half]);
        copied = run.end - half;
        let doubt = doubts
            .iter()
            .find(|doubt| doubt.quiet.start < run.end && run.start < doubt.quiet.end);
        if let Some(doubt) = doubt {
            if middles.last().is_none_or(|middle| middle.doubt != *doubt) {
                middles.push(Middle {
                    doubt: doubt.clone(),
                    at: sound.ms(samples.len()),
                    quiet: in_take(&doubt.quiet, sound, start),
                    after: sound.ms(sound.samples.len() - doubt.quiet.end),
                });
            }
        }
    }
    samples.extend_from_slice(&sound.samples[copied..range.end]);
    Listen { samples, middles }
}

// What the second listen says

/// Use the pair straddling the shortened pause. If even the first word
/// starts late, the first pair is the only one the old window could offer.
fn around(middle: i64, words: &[TimedWordSpan]) -> &[TimedWordSpan] {
    match words
        .iter()
        .position(|word| word.start_ms >= middle - EARLY)
    {
        Some(0) => &words[..words.len().min(2)],
        Some(next) => &words[next - 1..=next],
        None => &[],
    }
}

/// What `heard`, the words around the pause in the second listen, has between
/// `before` and `after`. Nothing where the stop stays or the words are others.
fn answer(heard: &[TimedWordSpan], before: &str, after: &str) -> Option<Answer> {
    let pair = heard
        .windows(2)
        .find(|pair| is_same_word(&pair[0].text, before) && is_same_word(&pair[1].text, after))?;
    let goes_on = pair[1]
        .text
        .chars()
        .find(|c| c.is_alphabetic())
        .is_some_and(char::is_lowercase);
    let end = pair[0]
        .text
        .chars()
        .rfind(|c| !matches!(c, '"' | '»' | '”' | ')'))?;
    if matches!(end, '.' | '?' | '!' | '…') {
        return None;
    }
    // Where Russian always writes a comma it is written here too.
    let has_comma =
        !end.is_alphanumeric() || goes_on && false_stops::wants_a_comma(bare(before), bare(after));
    Some(Answer { has_comma, goes_on })
}

/// `words` with `answers`, by the index of the word after the pause.
fn applying(answers: &[(usize, Answer)], words: &[TimedWordSpan]) -> Vec<TimedWordSpan> {
    let mut words = words.to_vec();
    for &(index, answer) in answers {
        let last = &mut words[index - 1].text;
        last.truncate(last.trim_end_matches(['.', '?', '!', '…']).len());
        if answer.has_comma {
            last.push(',');
        }
        let next = &mut words[index].text;
        let letter = next.char_indices().find(|(_, c)| c.is_alphabetic());
        if let Some((at, letter)) = letter.filter(|&(at, letter)| {
            answer.goes_on && !next[at + letter.len_utf8()..].contains(char::is_uppercase)
        }) {
            next.replace_range(
                at..at + letter.len_utf8(),
                &letter.to_lowercase().to_string(),
            );
        }
    }
    words
}

// Small things

/// Stretches of `range` in which no fiftieth of a second reaches the peak,
/// between two that do.
fn quiet_runs(sound: Sound<'_>, range: Range<usize>, at_least: i64) -> Vec<Range<usize>> {
    let frame = sound.count(FRAME).max(1);
    let at_least = sound.count(at_least);
    let mut runs = Vec::new();
    let mut spoken_until: Option<usize> = None;
    if range.start >= range.end {
        return runs;
    }
    for (index, samples) in sound.samples[range.clone()].chunks_exact(frame).enumerate() {
        if samples.iter().any(|sample| sample.abs() >= sound.peak) {
            let start = range.start + index * frame;
            if let Some(from) = spoken_until.filter(|from| start - from >= at_least) {
                runs.push(from..start);
            }
            spoken_until = Some(start + frame);
        }
    }
    runs
}

/// The same word, a letter or two apart, whatever its marks.
fn is_same_word(one: &str, other: &str) -> bool {
    let (one, other) = (letters(one), letters(other));
    let length = one.len().max(other.len());
    length > 0 && distance(&one, &other) * 5 <= length * 2
}

fn letters(word: &str) -> Vec<char> {
    word.to_lowercase()
        .chars()
        .filter(|c| c.is_alphanumeric())
        .map(|c| if c == 'ё' { 'е' } else { c })
        .collect()
}

fn distance(one: &[char], other: &[char]) -> usize {
    let mut row: Vec<usize> = (0..=other.len()).collect();
    for (i, left) in one.iter().enumerate() {
        let mut next = vec![i + 1];
        for (j, right) in other.iter().enumerate() {
            let swapped = row[j] + usize::from(left != right);
            next.push(swapped.min(row[j + 1] + 1).min(next[j] + 1));
        }
        row = next;
    }
    row[other.len()]
}

/// The word without the marks around it.
fn bare(word: &str) -> &str {
    word.trim_matches(|c: char| !c.is_alphanumeric())
}

fn is_russian(word: &str) -> bool {
    !word.is_empty()
        && word
            .to_lowercase()
            .chars()
            .all(|c| matches!(c, 'а'..='я' | 'ё' | '-'))
}

#[cfg(test)]
mod tests {
    // The cases of `ThinkingPausesTests.swift`.
    use super::*;

    const RATE: u32 = 16_000;

    /// Seconds of speech and, below zero, seconds of quiet.
    fn sound(parts: &[f32]) -> Vec<f32> {
        parts
            .iter()
            .flat_map(|&part| {
                let count = (part.abs() * RATE as f32) as usize;
                (0..count).map(move |at| match (part > 0.0, at % 40 < 20) {
                    (true, true) => 0.2,
                    (true, false) => -0.2,
                    _ => 0.001,
                })
            })
            .collect()
    }

    fn heard(samples: &[f32]) -> Sound<'_> {
        Sound {
            samples,
            rate: RATE,
            peak: 0.02,
        }
    }

    fn words(list: &[(&str, i64)]) -> Vec<TimedWordSpan> {
        list.iter()
            .map(|&(text, start)| TimedWordSpan {
                text: text.into(),
                start_ms: start,
                end_ms: start + 300,
            })
            .collect()
    }

    fn doubted(list: &[(&str, i64)], samples: &[f32]) -> Vec<usize> {
        doubts(&words(list), heard(samples))
            .iter()
            .map(|doubt| doubt.word)
            .collect()
    }

    #[test]
    fn a_stop_at_a_long_pause_before_a_capital_is_doubted() {
        let list = words(&[
            ("Мы", 100),
            ("хотели.", 500),
            ("Поехать", 3_100),
            ("туда.", 3_600),
        ]);
        let expected = Doubt {
            word: 2,
            quiet: 16_000..48_000,
        };
        assert_eq!(doubts(&list, heard(&sound(&[1.0, -2.0, 1.0]))), [expected]);
        let short = [("Мы", 100), ("хотели.", 500), ("Поехать", 1_600)];
        assert!(doubted(&short, &sound(&[1.0, -0.5, 1.0])).is_empty());
        // A click in a pause is still one pause.
        let clicked = [("Мы", 100), ("хотели.", 500), ("Поехать", 4_100)];
        assert_eq!(doubted(&clicked, &sound(&[1.0, -1.4, 0.1, -1.5, 1.0])), [2]);
    }

    #[test]
    fn only_russian_sentences_are_doubted() {
        for (last, next) in [
            ("wanted.", "To"),
            ("хотели.", "Raycast"),
            ("хотели", "Поехать"),
            ("хотели,", "Поехать"),
            ("хотели.", "поехать"),
            ("хотели!", "Поехать"),
            ("тыс.", "Рублей"),
            ("г.", "Москва"),
            ("2026.", "Потом"),
            ("вторник.", "Нет,"),
            ("вторник.", "Точнее,"),
            ("абзац.", "Поехать"),
            ("вторник.", "Ну"),
        ] {
            let list = [("Новый", 100), (last, 500), (next, 3_100), ("пункт", 3_600)];
            let found = doubted(&list, &sound(&[1.0, -2.0, 1.0]));
            assert!(found.is_empty(), "{last} {next}");
        }
    }

    #[test]
    fn capitalized_openers_with_commas_keep_their_stop() {
        let samples = sound(&[1.0, -2.0, 1.0]);
        for opener in ["Первое,", "Затем,"] {
            let take = [
                ("План", 100),
                ("готов.", 500),
                (opener, 3_100),
                ("позвонить.", 3_600),
            ];
            assert!(doubted(&take, &samples).is_empty(), "{opener}");
        }
    }

    #[test]
    fn a_pause_is_shortened_and_near_ones_are_heard_at_once() {
        let near = words(&[
            ("Мы", 100),
            ("хотели.", 500),
            ("Поехать", 3_100),
            ("туда.", 3_500),
            ("Летом", 6_100),
        ]);
        let samples = sound(&[1.0, -2.0, 1.0, -2.0, 1.0]);
        let once = Pauses::default().left(&near, heard(&samples));
        assert_eq!(once.len(), 1);
        assert_eq!(once[0].samples.len(), 4 * 16_000);
        let middles: Vec<_> = once[0]
            .middles
            .iter()
            .map(|middle| (middle.doubt.word, middle.at))
            .collect();
        assert_eq!(middles, [(2, 1_250), (4, 2_750)]);

        let far = words(&[
            ("Мы", 100),
            ("хотели.", 500),
            ("Поехать", 3_100),
            ("туда.", 32_500),
            ("Летом", 35_100),
        ]);
        let samples = sound(&[1.0, -2.0, 30.0, -2.0, 1.0]);
        let twice = Pauses::default().left(&far, heard(&samples));
        assert_eq!(twice.len(), 2);
        assert!(twice[0].samples.len() < 9 * 16_000);
    }

    #[test]
    fn the_second_listen_gives_the_mark_and_never_a_word() {
        let ask = |last, next, list: &[&str]| {
            let list: Vec<_> = list.iter().map(|&text| (text, 0)).collect();
            answer(&words(&list), last, next).map(|a| (a.has_comma, a.goes_on))
        };
        let wanted = "хотели.";
        assert_eq!(
            ask(wanted, "Поехать", &["мы", "хотели", "поехать", "туда"]),
            Some((false, true))
        );
        assert_eq!(
            ask(wanted, "Поехать", &["хотели,", "поехать"]),
            Some((true, true))
        );
        assert_eq!(
            ask(wanted, "Мария", &["хотели", "Мария"]),
            Some((false, false))
        );
        // A word or two letters apart is the same word.
        assert_eq!(
            ask(wanted, "Поехать", &["хотела", "поехать"]),
            Some((false, true))
        );
        assert_eq!(
            ask("город.", "Который", &["город", "который"]),
            Some((true, true))
        );
        assert_eq!(
            ask("потому.", "Что", &["потому", "что"]),
            Some((false, true))
        );
        for other in [
            &["хотели.", "Поехать"][..],
            &["хотели?", "Поехать"],
            &["хотели", "и", "поехать"],
            &["думали", "поехать"],
            &[],
        ] {
            assert_eq!(ask(wanted, "Поехать", other), None);
        }
    }

    #[test]
    fn only_the_mark_and_the_letter_change() {
        let list = words(&[
            ("Мы", 0),
            ("хотели...", 1_000),
            ("Поехать", 4_000),
            ("туда.", 5_000),
            ("«Летом»", 8_000),
        ]);
        let goes_on = |has_comma| Answer {
            has_comma,
            goes_on: true,
        };
        let changed = applying(&[(2, goes_on(false)), (4, goes_on(true))], &list);
        let texts: Vec<&str> = changed.iter().map(|word| word.text.as_str()).collect();
        assert_eq!(texts, ["Мы", "хотели", "поехать", "туда,", "«летом»"]);
        assert!(changed
            .iter()
            .zip(&list)
            .all(|(new, old)| new.start_ms == old.start_ms));
    }

    /// A take cut at a pause: the halves are heard one by one, and the pause
    /// between them again when the second half is there.
    #[test]
    fn the_pause_at_a_cut_is_heard_with_the_second_half() {
        let mut pauses = Pauses::default();
        let first = words(&[("Мы", 100), ("долго", 1_000), ("хотели.", 6_500)]);
        let head = sound(&[7.0, -1.0]);
        assert!(pauses.in_piece(&first, heard(&head), 0, true).is_empty());
        let second = words(&[("Поехать", 1_100), ("туда", 2_000), ("летом.", 6_500)]);
        let tail = sound(&[-1.0, 6.0]);
        let listens = pauses.in_piece(&second, heard(&tail), head.len(), true);
        assert_eq!(listens.len(), 1);
        assert!(!pauses.has_listened());
        pauses.begin();
        assert!(pauses.has_listened());
        let at = listens[0].middles[0].at;
        let again = words(&[
            ("хотели", at - 700),
            ("поехать", at + 300),
            ("туда", at + 1_200),
        ]);
        pauses.keep(&listens[0], &again);

        let whole = words(&[
            ("Мы", 100),
            ("долго", 1_000),
            ("хотели.", 6_500),
            ("Поехать", 9_100),
            ("туда", 10_000),
            ("летом.", 14_500),
        ]);
        let take = sound(&[7.0, -2.0, 6.0]);
        assert!(pauses.left(&whole, heard(&take)).is_empty());
        let text = "Мы долго хотели. Поехать туда летом.";
        let (settled, _) = pauses.settled(text, &whole).unwrap();
        assert_eq!(settled, "Мы долго хотели поехать туда летом.");
        // Another text than the words is nobody's sentence.
        assert!(pauses.settled("Мы хотели.", &whole).is_none());
    }

    #[test]
    fn ordinary_words_after_a_pause_take_nothing_back() {
        let mut pauses = Pauses::default();
        let start = words(&[
            ("Мы", 100),
            ("хотели.", 500),
            ("Поехать", 3_100),
            ("туда.", 3_600),
        ]);
        for listen in pauses.left(&start, heard(&sound(&[1.0, -2.0, 4.0]))) {
            pauses.keep(&listen, &words(&[("хотели", 500), ("поехать", 1_600)]));
        }
        for end in [
            "Удали последнее сообщение.",
            "Не забудь это.",
            "Сотри последнее слово.",
        ] {
            let mut take = start.clone();
            take.extend(words(
                &end.split_whitespace()
                    .zip([4500, 4900, 5300])
                    .collect::<Vec<_>>(),
            ));
            let text = format!("Мы хотели. Поехать туда. {end}");
            let settled = pauses.settled(&text, &take).map_or(text, |(s, _)| s);
            assert_eq!(settled, format!("Мы хотели поехать туда. {end}"));
            assert_eq!(
                crate::TextPipeline::default().process(&settled).text,
                settled
            );
        }
    }

    #[test]
    fn taking_back_a_sentence_cannot_cross_a_stop_that_was_heard_first() {
        let mut pauses = Pauses::default();
        let take = words(&[
            ("Встреча", 100),
            ("в", 500),
            ("десять.", 800),
            ("Договор", 3_100),
            ("готов.", 3_500),
            ("Удали", 4_000),
            ("последнее.", 4_500),
        ]);
        let text = "Встреча в десять. Договор готов. Удали последнее.";
        for listen in pauses.left(&take, heard(&sound(&[1.0, -2.0, 2.0]))) {
            pauses.keep(&listen, &words(&[("десять,", 800), ("договор", 1_600)]));
        }
        let settled = pauses.settled(text, &take);
        let written = settled.as_ref().map_or(text, |(s, _)| s.as_str());
        assert_eq!(written, text);
        assert_eq!(
            crate::TextPipeline::default().process(written).text,
            "Встреча в 10."
        );
    }

    #[test]
    fn the_pair_at_the_pause_decides_even_when_the_previous_pair_fits() {
        let mut pauses = Pauses::default();
        let take = words(&[
            ("Проверка", 100),
            ("проекта.", 500),
            ("Проект", 3_100),
            ("готов.", 3_600),
        ]);
        let again = words(&[
            ("Проверка", 100),
            ("проекта.", 500),
            ("Проект", 1_600),
            ("готов.", 2_100),
        ]);
        for listen in pauses.left(&take, heard(&sound(&[1.0, -2.0, 1.0]))) {
            pauses.keep(&listen, &again);
        }
        assert!(pauses
            .settled("Проверка проекта. Проект готов.", &take)
            .is_none());
    }

    #[test]
    fn a_late_first_word_still_has_its_pair_at_a_cut() {
        let again = words(&[("хотели", 6_500), ("поехать", 7_600), ("туда", 8_500)]);
        assert_eq!(around(6_250, &again), &again[..2]);
    }

    #[test]
    fn a_take_nobody_heard_again_stays() {
        let list = words(&[("Мы", 100), ("хотели.", 500), ("Поехать", 3_100)]);
        let samples = sound(&[1.0, -2.0, 1.0]);
        let pauses = Pauses::default();
        assert_eq!(pauses.left(&list, heard(&samples)).len(), 1);
        assert!(pauses.settled("Мы хотели. Поехать", &list).is_none());
        assert!(pauses.left(&[], heard(&[])).is_empty());
    }
}
