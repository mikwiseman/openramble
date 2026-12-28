//! The first recognizer's long numbers stand in the second one's text.
//!
//! Port of `WholeNumbers` in
//! `Packages/DictationCore/Sources/DictationCore/WholeNumbers.swift`, which says
//! why. Digits are exchanged for digits and nothing else: no word goes, comes or
//! moves. It knows letters and places only, no language and no recognizer.

use std::collections::BTreeSet;
use std::ops::Range;

use crate::leading_ear::{distance, letters, split_marks};
use crate::{en_numbers, ru_numbers};

/// Digits belong to one number up to this pause between them, in seconds.
const NEXT_DIGIT: f64 = 1.0;
/// So many digits in a row are a code, a phone number or a year.
pub(crate) const CODE: usize = 4;
/// Words share a place when they overlap by more than this share of one.
const TOUCH: f64 = 0.3;
/// A digit said as a word, one row for each digit: `SpokenDigit` on the Mac.
const SPOKEN: [&[&str]; 10] = [
    &["ноль", "zero", "oh"],
    &["один", "одна", "one"],
    &["два", "две", "two"],
    &["три", "three"],
    &["четыре", "four"],
    &["пять", "five"],
    &["шесть", "six"],
    &["семь", "seven"],
    &["восемь", "eight"],
    &["девять", "nine"],
];

pub(crate) struct Word {
    /// Small letters and digits without marks (`leading_ear::letters`).
    pub letters: Vec<char>,
    /// From and to, in seconds.
    pub time: (f64, f64),
    /// Whether a point or a comma stands between its digits, as in "129,99".
    pub is_amount: bool,
}

/// The digits of the leading recognizer, a row without a word in it or none, in
/// whose place digits of the first one go, or none.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Place {
    pub words: Range<usize>,
    pub number: Vec<usize>,
    /// Both have the same digits, perhaps one of them as words: nothing has to
    /// be exchanged.
    pub is_same: bool,
}

/// Where digits of `first` must stand, the last place first, so that each can
/// be put in without moving the others.
///
/// `partners` has for each word of `leading` the one of `first` in the same
/// place, in order. `is_person` says whether these words of `first` are the
/// person's, and not a stranger's.
pub(crate) fn places(
    leading: &[Word],
    partners: &[Option<usize>],
    first: &[Word],
    is_person: impl Fn(&[usize]) -> bool,
) -> Vec<Place> {
    let numbers = rows(first);
    let said_at: Vec<(f64, f64)> = numbers
        .iter()
        .map(|row| span(&first[row.clone()]))
        .collect();
    let his = rows_as_said(leading, &said_at);
    let written: Vec<Vec<char>> = his
        .iter()
        .map(|row| digits_in(&leading[row.clone()]))
        .collect();
    let his_time = |place: usize| span(&leading[his[place].clone()]);
    let mut heard: Vec<Vec<usize>> = vec![Vec::new(); his.len()];
    let mut fragments = heard.clone();
    let mut places = Vec::new();
    let mut same = BTreeSet::new();
    let mut again = BTreeSet::new();
    // Each word of the first one, how long its number is, and the places for it.
    let mut tokens: Vec<(usize, usize, Vec<Candidate>, Vec<usize>)> = Vec::new();
    for (row, time) in numbers.into_iter().zip(said_at) {
        let number = digits_in(&first[row.clone()]);
        let gap = gap(&row, leading, partners);
        let there: Vec<usize> = (0..his.len())
            .filter(|&place| gap.contains(&his[place].start))
            .collect();
        let near: Vec<usize> = there
            .iter()
            .copied()
            .filter(|&place| apart(his_time(place), time) < NEXT_DIGIT)
            .collect();
        // The same number is left alone, wherever the two heard it.
        if near.is_empty() {
            if there.iter().any(|&place| written[place] == number) || number.len() < CODE {
                continue;
            }
            // Only where nothing else is written.
            let is_taken = leading.iter().any(|word| {
                row.clone().any(|token| {
                    shares_a_place(first[token].time, word.time)
                        || shares_a_place(word.time, first[token].time)
                })
            });
            let is_in_words = leading[gap.clone()]
                .iter()
                .any(|word| is_number(word) && apart(word.time, time) < NEXT_DIGIT);
            let number: Vec<usize> = row.collect();
            if is_taken || is_in_words || !is_person(&number) {
                continue;
            }
            let before = leading.iter().filter(|word| word.time.0 < time.0).count();
            let at = before.max(gap.start).min(gap.end);
            if his.iter().any(|row| row.start < at && at < row.end) {
                continue;
            }
            places.push(Place {
                words: at..at,
                number,
                is_same: false,
            });
            continue;
        }
        if near
            .iter()
            .flat_map(|&place| written[place].iter())
            .eq(&number)
        {
            same.extend(near.iter().copied());
        }
        // Only two close code matches separated by a word in the second
        // reading can divide a first-reader run, and only between its words.
        let split = (|| {
            let &[left, right] = near.as_slice() else {
                return None;
            };
            let a = &written[left];
            let b = &written[right];
            if row.len() < 2
                || his[left].end >= his[right].start
                || first[row.clone()].iter().any(|w| w.is_amount)
                || leading[his[left].clone()].iter().any(|w| w.is_amount)
                || leading[his[right].clone()].iter().any(|w| w.is_amount)
                || a.len().min(b.len()) < CODE
                || number.len() != a.len() + b.len()
                || distance(a, &number[..a.len()]) > 1
                || distance(b, &number[a.len()..]) > 1
            {
                return None;
            }
            let mut count = 0;
            for index in row.clone() {
                count += digits(&first[index]).len();
                if count == a.len() {
                    return Some(index + 1);
                }
            }
            None
        })();
        for token in row.clone() {
            let choices = split.map_or(near.as_slice(), |boundary| {
                if token < boundary {
                    &near[..1]
                } else {
                    &near[1..]
                }
            });
            let own = digits(&first[token]);
            // Whether another code was said there.
            let is_taken = |place: usize| {
                row.clone().any(|other| {
                    let said = digits(&first[other]);
                    said.len() >= CODE
                        && said != own
                        && shares_a_place(his_time(place), first[other].time)
                })
            };
            let inside: Vec<usize> = choices
                .iter()
                .copied()
                .filter(|&place| shares_a_place(his_time(place), first[token].time))
                .collect();
            // Two long numbers aren't one.
            let is_long = |place: &&usize| written[**place].len() >= CODE;
            if inside.iter().filter(is_long).count() > 1 {
                continue;
            }
            // A word in the text divides what the first one has in one row.
            let candidates = choices.iter().map(|&place| Candidate {
                place,
                is_same: own.len() >= CODE && written[place] == own && !is_taken(place),
                distance: if inside.contains(&place) {
                    -100.0 - f64::from(u32::try_from(written[place].len()).unwrap_or(u32::MAX))
                } else {
                    apart(his_time(place), first[token].time)
                },
            });
            tokens.push((token, number.len(), candidates.collect(), inside));
        }
    }
    let nearest = nearest_in_order(tokens.iter().map(|(_, _, near, _)| near.as_slice()));
    for ((token, length, _, inside), nearest) in tokens.into_iter().zip(nearest) {
        let Some(nearest) = nearest else { continue };
        // Two short ones with a word between them are no code because a short one is
        // written there.
        if length < CODE && written[nearest].len() < CODE - 1 {
            continue;
        }
        heard[nearest].push(token);
        let own = digits(&first[token]);
        let all = |parts: &[usize]| -> Vec<char> {
            parts
                .iter()
                .flat_map(|&place| written[place].iter().copied())
                .collect()
        };
        let (before, after): (Vec<usize>, Vec<usize>) = inside
            .into_iter()
            .filter(|&place| place != nearest)
            .partition(|&place| place < nearest);
        if own.starts_with(&all(&before)) {
            fragments[nearest].extend(before);
        }
        if own.ends_with(&all(&after)) {
            fragments[nearest].extend(after);
        }
    }
    for (place, row) in his.iter().enumerate() {
        let (tokens, written) = (&heard[place], &written[place]);
        if tokens.is_empty() {
            continue;
        }
        if digits_at(tokens, first) == *written {
            if written.len() >= CODE {
                places.push(Place {
                    words: row.clone(),
                    number: tokens.clone(),
                    is_same: true,
                });
            }
            continue;
        }
        if same.contains(&place) {
            continue;
        }
        let number = known(tokens, first, &leading[row.clone()], &is_person);
        let said = digits_at(&number, first);
        let stands = if is_part(&said, written) {
            said.len() >= CODE
                && said.len() < written.len()
                && is_repeating(written, &said)
                && !leading[row.clone()].iter().any(|word| word.is_amount)
        } else {
            // With less than half of the digits it hasn't heard the number.
            said.len() >= CODE && (is_part(written, &said) || said.len() * 2 >= written.len())
        };
        if !stands {
            continue;
        }
        places.push(Place {
            words: row.clone(),
            number,
            is_same: false,
        });
        again.extend(
            fragments[place]
                .iter()
                .filter(|&&other| heard[other].is_empty()),
        );
    }
    // Parts of a number that the text has once more, beside a word misheard in
    // between.
    places.extend(again.into_iter().map(|place: usize| Place {
        words: his[place].clone(),
        number: Vec::new(),
        is_same: false,
    }));
    // From the last to the first, also two numbers that come to the same place.
    places.sort_by_key(|place| {
        std::cmp::Reverse((
            place.words.start,
            place.words.end,
            place.number.first().copied(),
        ))
    });
    places
}

/// A place for one word of the first one: whether it has the same code, and how far it is.
struct Candidate {
    place: usize,
    is_same: bool,
    distance: f64,
}

/// Up to a word: how many have a place, how many of these the same code, and how far all
/// of them are. More of the first two is better, then less of the third.
#[derive(Clone, Copy, Default)]
struct Way {
    placed: usize,
    same: usize,
    far: f64,
    last: Option<usize>,
    is_taken: bool,
    place: Option<usize>,
    before: usize,
}

impl Way {
    fn is_better(&self, other: &Self) -> bool {
        (self.placed, self.same)
            .cmp(&(other.placed, other.same))
            .then(other.far.total_cmp(&self.far))
            .then(other.last.cmp(&self.last))
            .is_gt()
    }
}

/// The nearest place for each word of the first one, in the order they were said: what
/// was said later never stands before what was said earlier, or "3131 not 7891" becomes
/// "not 3131 7891". A code that stands there already takes the place for one word only,
/// so of "4831 or 4831" each one has its own. Nothing where none is left for a word.
fn nearest_in_order<'a>(words: impl Iterator<Item = &'a [Candidate]>) -> Vec<Option<usize>> {
    let mut all = vec![vec![Way::default()]];
    for word in words {
        let mut ways: Vec<Way> = Vec::new();
        // The best one for each end.
        let mut add = |way: Way| {
            let there = ways
                .iter_mut()
                .find(|other| (other.last, other.is_taken) == (way.last, way.is_taken));
            match there {
                Some(other) if way.is_better(other) => *other = way,
                Some(_) => {}
                None => ways.push(way),
            }
        };
        for (index, before) in all[all.len() - 1].iter().enumerate() {
            add(Way {
                place: None,
                before: index,
                ..*before
            });
            for candidate in word {
                let place = Some(candidate.place);
                if before.last > place {
                    continue;
                }
                let is_taken = before.last == place && before.is_taken;
                let is_same = candidate.is_same && !is_taken;
                add(Way {
                    placed: before.placed + 1,
                    same: before.same + usize::from(is_same),
                    far: before.far + candidate.distance,
                    last: place,
                    is_taken: is_same || is_taken,
                    place,
                    before: index,
                });
            }
        }
        all.push(ways);
    }
    let last = &all[all.len() - 1];
    let mut way = (0..last.len()).fold(0, |best, index| {
        if last[index].is_better(&last[best]) {
            index
        } else {
            best
        }
    });
    let mut places: Vec<Option<usize>> = all[1..]
        .iter()
        .rev()
        .map(|ways| {
            let one = ways[way];
            way = one.before;
            one.place
        })
        .collect();
    places.reverse();
    places
}

pub(crate) fn is_amount(text: &str) -> bool {
    let characters: Vec<char> = text.chars().collect();
    characters.windows(3).any(|three| {
        matches!(three[1], '.' | ',') && three[0].is_numeric() && three[2].is_numeric()
    })
}

/// What is written for `number` in place of the words `place`: all that is no
/// digit in them stays, "SU" and "+" before it and the mark behind it.
///
/// With as many digits on both sides only these change in the words that are
/// there, and the second value says so: "$12.98" stays a price.
pub(crate) fn texts(number: &[&str], place: &[&str]) -> (Vec<String>, bool) {
    let mut texts: Vec<String> = number.iter().map(ToString::to_string).collect();
    let (Some(last), Some(old)) = (number.last(), place.last()) else {
        return (texts, false);
    };
    let is_digit = |c: char| c.is_ascii_digit();
    let said: Vec<char> = number
        .iter()
        .flat_map(|text| digits_of(&letters(text)))
        .collect();
    if place.concat().chars().filter(char::is_ascii_digit).count() == said.len() {
        let mut left = said.into_iter();
        let mut texts: Vec<String> = place
            .iter()
            .map(|text| {
                let exchange = |c: char| {
                    if is_digit(c) {
                        left.next().unwrap_or(c)
                    } else {
                        c
                    }
                };
                text.chars().map(exchange).collect()
            })
            .collect();
        if number[0].starts_with('+') && !texts[0].starts_with('+') {
            texts[0].insert(0, '+');
        }
        return (texts, true);
    }
    let (bare, _) = split_marks(last);
    let end = if old.contains(is_digit) && bare.ends_with(is_digit) {
        old.rfind(is_digit).map_or("", |place| &old[place + 1..])
    } else {
        split_marks(old).1
    };
    texts[number.len() - 1] = format!("{bare}{end}");
    if let Some(begin) = place[0].find(is_digit) {
        if texts[0].starts_with(is_digit) {
            texts[0].insert_str(0, &place[0][..begin]);
        }
    }
    (texts, false)
}

/// The words of `first` that belong to a long number: they are written as one,
/// or not at all.
pub(crate) fn long(first: &[Word], other: &[Word]) -> BTreeSet<usize> {
    rows_confirmed_by(first, other)
        .into_iter()
        .filter(|row| digits_in(&first[row.clone()]).len() >= CODE)
        .flatten()
        .collect()
}

/// Without the digits that somebody else said right before or behind the
/// person's: those that are written already are found once, and what is left on
/// either side is looked at by itself, wherever its time lies.
fn known(
    tokens: &[usize],
    first: &[Word],
    written: &[Word],
    is_person: &impl Fn(&[usize]) -> bool,
) -> Vec<usize> {
    let (old, time) = (digits_in(written), span(written));
    let rank = |part: &Range<usize>| {
        let from = first[tokens[part.start]].time.0;
        let to = first[tokens[part.end - 1]].time.1.max(from);
        (
            distance(&digits_at(&tokens[part.clone()], first), &old),
            part.len(),
            apart((from, to), time),
        )
    };
    let found = (0..tokens.len())
        .flat_map(|low| (low..tokens.len()).map(move |high| low..high + 1))
        .min_by(|one, other| {
            let (one, other) = (rank(one), rank(other));
            (one.0, one.1)
                .cmp(&(other.0, other.1))
                .then(one.2.total_cmp(&other.2))
        })
        .unwrap_or(0..0);
    let mut known = Vec::new();
    for (part, is_found) in [
        (&tokens[..found.start], false),
        (&tokens[found.clone()], true),
        (&tokens[found.end..], false),
    ] {
        if !part.is_empty() && (is_found || is_person(part)) {
            known.extend_from_slice(part);
        }
    }
    known
}

/// The leading words between the nearest ones before and behind `row` that both
/// have. Digits don't count: the same one is said again and again.
fn gap(row: &Range<usize>, leading: &[Word], partners: &[Option<usize>]) -> Range<usize> {
    let both = |place: usize, is_there: &dyn Fn(usize) -> bool| {
        partners[place].is_some_and(is_there) && digits(&leading[place]).is_empty()
    };
    let from = (0..leading.len())
        .rfind(|&place| both(place, &|partner| partner < row.start))
        .map_or(0, |place| place + 1);
    let to = (0..leading.len())
        .find(|&place| both(place, &|partner| partner >= row.end))
        .unwrap_or(leading.len());
    from..to.max(from)
}

/// Where digits stand one after the other, and no word between them. "Two
/// thousand and ten" has none: what is next to such a word is a part of it, and
/// a single one also with a word between.
fn rows(words: &[Word]) -> Vec<Range<usize>> {
    rows_confirmed_by(words, &[])
}

fn rows_confirmed_by(words: &[Word], other: &[Word]) -> Vec<Range<usize>> {
    let mut rows: Vec<Range<usize>> = Vec::new();
    for (index, word) in words.iter().enumerate() {
        if digits(word).is_empty() {
            continue;
        }
        match rows.last_mut() {
            Some(last)
                if last.end == index && word.time.0 - words[index - 1].time.1 < NEXT_DIGIT =>
            {
                last.end = index + 1;
            }
            _ => rows.push(index..index + 1),
        }
    }
    let is_part = |place: usize, other: Option<usize>| {
        other
            .and_then(|other| words.get(other))
            .is_some_and(|other| {
                digits(&words[place]).len() < CODE && digits(other).is_empty() && is_number(other)
            })
    };
    rows.retain(|row| {
        // A nearby exact rendering keeps the digits of a spoken code
        // together, even next to an ordinal such as "first".
        if !other.is_empty()
            && row.len() >= CODE
            && words[row.clone()]
                .iter()
                .all(|w| spoken(&w.letters).is_some())
        {
            let said = digits_in(&words[row.clone()]);
            let time = span(&words[row.clone()]);
            if other.iter().any(|word| {
                !word.is_amount && apart(word.time, time) < NEXT_DIGIT && digits(word) == said
            }) {
                return true;
            }
        }
        let (low, high) = (row.start, row.end - 1);
        !is_part(low, low.checked_sub(1))
            && !is_part(high, Some(high + 1))
            && (row.len() > 1
                || !is_part(low, low.checked_sub(2)) && !is_part(high, Some(high + 2)))
    });
    rows
}

/// The same, and where the other one has heard one number a pause in it is none.
fn rows_as_said(words: &[Word], numbers: &[(f64, f64)]) -> Vec<Range<usize>> {
    let mut rows_as_said: Vec<Range<usize>> = Vec::new();
    for row in rows(words) {
        match rows_as_said.last_mut() {
            Some(last)
                if last.end == row.start
                    && numbers.iter().any(|&number| {
                        apart(number, span(&words[last.clone()])) < 0.0
                            && apart(number, span(&words[row.clone()])) < 0.0
                    }) =>
            {
                last.end = row.end;
            }
            _ => rows_as_said.push(row),
        }
    }
    rows_as_said
}

fn span(words: &[Word]) -> (f64, f64) {
    let start = words.first().map_or(0.0, |word| word.time.0);
    (
        start,
        words.last().map_or(0.0, |word| word.time.1).max(start),
    )
}

/// How much time is between the two, less than nothing where they overlap.
fn apart(one: (f64, f64), other: (f64, f64)) -> f64 {
    one.0.max(other.0) - one.1.min(other.1)
}

fn shares_a_place(one: (f64, f64), other: (f64, f64)) -> bool {
    -apart(one, other) > TOUCH * (one.1 - one.0)
}

fn is_part(part: &[char], all: &[char]) -> bool {
    part.is_empty() || all.windows(part.len()).any(|window| window == part)
}

/// Whether it is a number as a word: "thousand", "двадцать".
fn is_number(word: &Word) -> bool {
    let text: String = word.letters.iter().collect();
    ru_numbers::is_number_word(&text) || en_numbers::is_number_word(&text)
}

/// Whether all that `long` has more than its part `short` is the digits beside
/// it once more: "313131313" and "3131". The second one often writes the last
/// ones again, or goes round: "567856785". Exactly twice, "56785678", it may have
/// been said.
fn is_repeating(long: &[char], short: &[char]) -> bool {
    (0..=long.len().saturating_sub(short.len())).any(|start| {
        let end = start + short.len();
        if end > long.len() {
            return false;
        }
        let is_echo = |many: usize, holds: &dyn Fn(usize) -> bool| {
            let goes_round = many > short.len() && many % short.len() != 0;
            let steps = 1..short.len() + usize::from(goes_round);
            many == 0 || steps.into_iter().any(|step| step <= many && holds(step))
        };
        long[start..end] == *short
            && is_echo(start, &|step| (0..start).all(|c| long[c] == long[c + step]))
            && is_echo(long.len() - end, &|step| {
                (end..long.len()).all(|c| long[c] == long[c - step])
            })
    })
}

fn digits_in(words: &[Word]) -> Vec<char> {
    words.iter().flat_map(digits).collect()
}

fn digits_at(places: &[usize], words: &[Word]) -> Vec<char> {
    places
        .iter()
        .flat_map(|&place| digits(&words[place]))
        .collect()
}

fn digits(word: &Word) -> Vec<char> {
    digits_of(&word.letters)
}

/// The digits a word is: "seven" 7, "8A" 8, "0099" all four, "covid19" none.
fn digits_of(letters: &[char]) -> Vec<char> {
    if let Some(digit) = spoken(letters) {
        return vec![digit];
    }
    let is_letter = |c: &&char| !c.is_ascii_digit() && **c != '-';
    if letters.iter().filter(is_letter).count() > 2 {
        return Vec::new();
    }
    letters
        .iter()
        .copied()
        .filter(char::is_ascii_digit)
        .collect()
}

/// The digit a word says: "seven" gives '7', a word that is no digit nothing.
pub(crate) fn spoken(letters: &[char]) -> Option<char> {
    let text: String = letters.iter().collect();
    ('0'..='9')
        .zip(SPOKEN)
        .find(|(_, said)| said.contains(&text.as_str()))
        .map(|(digit, _)| digit)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The text of the second one with the digits of the first one that must
    /// stand. Each word of the first one takes 0.4 s. A word of the second one
    /// with a partner behind it ("code/0") is said when that one is, the others
    /// share the time between.
    fn written(second: &str, first: &str) -> String {
        let said: Vec<&str> = first.split(' ').collect();
        let parts: Vec<(&str, Option<usize>)> = second
            .split(' ')
            .map(|part| match part.split_once('/') {
                Some((word, partner)) => (word, partner.parse().ok()),
                None => (part, None),
            })
            .collect();
        let at = |place: usize| 0.4 * f64::from(u32::try_from(place).unwrap());
        let word = |text: &str, time: (f64, f64)| Word {
            letters: letters(text),
            time,
            is_amount: is_amount(text),
        };
        let partners: Vec<Option<usize>> = parts.iter().map(|part| part.1).collect();
        let leading: Vec<Word> = (0..parts.len())
            .map(|place| {
                if let Some(partner) = partners[place] {
                    return word(parts[place].0, (at(partner), at(partner + 1)));
                }
                let from = partners[..place].iter().rposition(Option::is_some);
                let to = partners[place..].iter().position(Option::is_some);
                let before = from.map_or(0, |from| partners[from].unwrap() + 1);
                let after = to.map_or(said.len(), |to| partners[place + to].unwrap());
                let from = from.map_or(0, |from| from + 1);
                let to = to.map_or(parts.len(), |to| place + to);
                let long = (at(after) - at(before)) / (at(to - from) / 0.4);
                let start = at(before) + long * at(place - from) / 0.4;
                word(parts[place].0, (start, start + long))
            })
            .collect();
        let first: Vec<Word> = said
            .iter()
            .enumerate()
            .map(|(place, text)| word(text, (at(place), at(place + 1))))
            .collect();
        let mut words: Vec<String> = parts.iter().map(|part| part.0.to_string()).collect();
        for place in places(&leading, &partners, &first, |_| true) {
            if place.is_same {
                continue;
            }
            let number: Vec<&str> = place.number.iter().map(|&token| said[token]).collect();
            let old: Vec<&str> = parts[place.words.clone()]
                .iter()
                .map(|part| part.0)
                .collect();
            let (number, _) = texts(&number, &old);
            words.splice(place.words, number);
        }
        words.join(" ")
    }

    #[test]
    fn a_long_number_is_the_first_ones() {
        let first = "call five five five oh one three four after lunch";
        let whole = "Call five five five oh one three four after lunch.";
        for second in ["555-34", "5 5 4", "5550-0144"] {
            assert_eq!(
                written(&format!("Call/0 {second} after/8 lunch./9"), first),
                whole
            );
        }
        assert_eq!(written("Call/0 after/8 lunch./9", first), whole);
    }

    #[test]
    fn a_long_number_is_never_shortened_by_a_part_of_it() {
        let first = "call five five five oh one three four after lunch";
        for second in ["555-0134", "1555-0134", "555-01349"] {
            assert_eq!(
                written(&format!("Call/0 {second} after/8 lunch./9"), first),
                format!("Call {second} after lunch.")
            );
        }
        for (second, first, text) in [
            (
                "Call/0 555-0134 after/3",
                "call 5 6 after",
                "Call 555-0134 after",
            ),
            ("in/0 2024 last/2", "in 24 last", "in 2024 last"),
            (
                "Call/0 5550109876 after/2",
                "call 55501 after",
                "Call 5550109876 after",
            ),
            // What it has more is only the last digits once more.
            (
                "code/0 313131313 then/2",
                "code 3131 then",
                "code 3131 then",
            ),
            (
                "code/0 1144966666 then/2",
                "code 1144966 then",
                "code 1144966 then",
            ),
            (
                "code/0 7006012 06012 then/2",
                "code 7006012 then",
                "code 7006012 then",
            ),
            // Said twice.
            (
                "code/0 12341234 then/2",
                "code 1234 then",
                "code 12341234 then",
            ),
        ] {
            assert_eq!(written(second, first), text);
        }
    }

    /// The whole code once more and the beginning of it again is no longer number. A code
    /// that is written exactly twice was said twice.
    #[test]
    fn a_code_that_goes_round_is_written_once() {
        for (second, text) in [
            ("567856785", "5678"),
            ("56785678567", "5678"),
            ("56785678", "56785678"),
            ("56785", "56785"),
            ("567856", "567856"),
        ] {
            assert_eq!(
                written(&format!("only/0 {second} today/2"), "only 5678 today"),
                format!("only {text} today")
            );
        }
    }

    #[test]
    fn of_two_equal_codes_each_has_its_place() {
        for second in ["4831 or 4831", "4831 or 4837"] {
            assert_eq!(
                written(&format!("table/0 {second} by/3"), "table 4831 4831 by"),
                "table 4831 or 4831 by"
            );
        }
    }

    #[test]
    fn a_short_number_and_one_in_words_are_the_second_ones() {
        for (second, first) in [
            ("at/0 6.30 done/4", "at 6 4 5 done"),
            ("in/0 twenty ten/2", "in 20 10"),
            ("take/0 or/2 three/3", "take two or three"),
            ("bring/0 a few/1 boxes/2", "bring 12 boxes"),
            ("in/0 two thousand and ten/2", "in 2010 moved"),
            ("in/0 two thousand and five done/2", "in 2005 done"),
            ("pay/0 twelve thousand five hundred now/2", "pay 12500 now"),
            ("примерно/0 5 тысяч рублей/2", "примерно 5000 рублей"),
            ("в/0 тысяча девятьсот пять году/2", "в 1905 году"),
        ] {
            assert_eq!(written(second, first), written(second, "-"));
        }
    }

    #[test]
    fn a_word_between_two_numbers_stays() {
        for (second, first, text) in [
            (
                "gate/0 1234 or 5678 today/3",
                "gate 1234 5678 today",
                "gate 1234 or 5678 today",
            ),
            (
                "gate/0 1235 or 5678 today/3",
                "gate 1234 5678 today",
                "gate 1234 or 5678 today",
            ),
            (
                "gate/0 12345678 today/4",
                "gate 1234 or 5679 today",
                "gate 12345679 today",
            ),
            (
                "gate/0 1235 or 5678 today/2",
                "gate 12345678 today",
                "gate 1235 or 5678 today",
            ),
            (
                "code/0 8 ate 81 then/2",
                "code 88132 then",
                "code ate 88132 then",
            ),
            (
                "room/0 41 floor/5 22 done/10",
                "room 4 1 2 5 floor 2 2 7 7 done",
                "room 4 1 2 5 floor 2 2 7 7 done",
            ),
        ] {
            assert_eq!(written(second, first), text);
        }
    }

    /// Each long number stands once, in the place where it was said, and short
    /// ones stay.
    #[test]
    fn numbers_stand_where_they_were_said() {
        for (second, first, text) in [
            (
                "take/0 5678 not 5678 now/3",
                "take 1234 5678 now",
                "take 1234 not 5678 now",
            ),
            (
                "from/0 2024 to 2025 now/3",
                "from 2024 2024 now",
                "from 2024 to 2024 now",
            ),
            (
                "call/0 5550199 no 5550198 now/3",
                "call 5550120 5550199 now",
                "call 5550120 no 5550199 now",
            ),
            ("take/0 13 now/4", "take 12 or 34 now", "take 13 now"),
        ] {
            assert_eq!(written(second, first), text);
        }
    }

    /// A small word misheard in the middle of a code doesn't take a part of it
    /// away.
    #[test]
    fn a_code_with_a_word_in_it_is_whole() {
        assert_eq!(
            written("number/0 325 now/4", "number 323 azal 45 now"),
            "number 323 45 now"
        );
        assert_eq!(
            written("dial/0 54123 then 2 now/2", "dial 541234 now"),
            "dial 541234 then 2 now"
        );
    }

    /// The last digit of a price is often there twice, and that is right.
    #[test]
    fn a_price_keeps_its_point() {
        assert_eq!(
            written("pay/0 129,99 now/2", "pay 1299 now"),
            "pay 129,99 now"
        );
    }

    #[test]
    fn two_numbers_that_were_not_written_stay_in_order() {
        assert_eq!(
            written("codes/0 now/8", "codes 1234 a while and then more 5678 now"),
            "codes 1234 5678 now"
        );
    }

    /// With as many digits on both sides only the digits change, and all around
    /// them stays.
    #[test]
    fn the_text_around_the_digits_stays() {
        for (second, first, text) in [
            ("555-0124.", "five five five oh one three four", "555-0134."),
            ("SU1235", "1234", "SU1234"),
            ("12,98", "1299", "12,99"),
            ("$1498", "1499", "$1499"),
            ("SU123", "1234", "SU1234"),
            ("1", "8Б123.", "8Б123"),
        ] {
            let count = first.split(' ').count();
            assert_eq!(
                written(
                    &format!("take/0 {second} now/{}", count + 1),
                    &format!("take {first} now")
                ),
                format!("take {text} now")
            );
        }
    }

    #[test]
    fn the_plus_and_the_mark_behind_it_stay() {
        assert_eq!(
            written("call/0 +441235.", "call four four one two three four"),
            "call +441234."
        );
        assert_eq!(written("call/0 441235", "call +441234,"), "call +441234");
    }

    #[test]
    fn a_repeated_code_stays_on_both_sides_of_a_word() {
        assert_eq!(
            written(
                "use/0 3131 not 3134 here/6",
                "use three one three one 3131 here"
            ),
            "use 3131 not 3131 here"
        );
        assert_eq!(
            written(
                "use/0 5674 or 5678 here/6",
                "use 5678 five six seven eight here"
            ),
            "use 5678 or 5678 here"
        );
    }
}
