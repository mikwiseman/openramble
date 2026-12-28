//! Writes an English number said in words the way it is written: in digits.
//!
//! The Swift twin is `EnglishNumbers.swift`. The recognizer writes some
//! numbers in digits itself and leaves most of them in words, so the same
//! person gets "2026" in one sentence and "twenty twenty six" in the next.
//!
//! - Ten and above in digits: "twenty five chairs" is "25 chairs", "fifteen
//!   thousand" is "15,000", "two point five million" is "2.5 million". Below
//!   ten a number stays a word, unless it is money, a percent, a decimal, a
//!   time with "a.m." or after a word like "version" or "page".
//! - "$25", "15%", "3:30" (only where a time can stand), "5 p.m.", "1999",
//!   "the 1980s", "December 23", "the 21st of January", "the 23rd floor",
//!   "10 to 15 minutes", "24/7", "50/50", "404", "555-0142".
//!
//! **When in doubt, keep.** Two numbers side by side that are neither a year
//! nor a time stay words, and so do "a hundred", "one of them", "nine to
//! five", "ten to nine", "half past ten", "one two three", "the eleventh
//! hour", a name ("Ocean's Eleven") and anything in backticks or a path.

use crate::written::{Piece, Pieces};

const SENTENCE_ENDING: &[char] = &['.', '!', '?', '…'];

const MONTHS: &[&str] = &[
    "january",
    "february",
    "march",
    "april",
    "may",
    "june",
    "july",
    "august",
    "september",
    "october",
    "november",
    "december",
];

/// Words before a time of day.
#[rustfmt::skip]
const TIME_BEFORE: &[&str] = &[
    "at", "by", "until", "till", "til", "around", "about", "before", "after", "from", "to", "for", "is", "was", "it's",
    "between", "and", "or", "today", "tomorrow", "tonight", "monday", "tuesday", "wednesday", "thursday", "friday",
    "saturday", "sunday", "past", "since", "starts", "ends", "say", "maybe",
];

/// Words after a time of day. Any other word may be what is counted: "at ten
/// twenty people".
#[rustfmt::skip]
const TIME_AFTER: &[&str] = &[
    "a", "am", "pm", "a.m", "p.m", "p", "today", "tomorrow", "tonight", "on", "in", "and", "or", "to", "but", "so", "for",
    "with", "when", "because", "sharp", "until", "till", "if", "then", "at", "every", "the", "we", "i", "i'll", "i'm",
    "he", "she", "they", "you", "it", "is", "was", "works", "instead", "please", "since", "after", "before", "this",
    "next", "my", "our", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "from", "as",
    "just", "not", "would", "will", "should", "can", "could", "that", "though", "right", "it's", "that's", "we'll",
    "train", "flight", "meeting", "call", "slot", "appointment", "bus", "class", "session", "show", "standup", "works",
];

/// Words whose number is written in digits even below ten, and without a
/// comma: "version 5", "port 3000", "room 312".
#[rustfmt::skip]
const LABELS: &[&str] = &[
    "version", "page", "pages", "chapter", "figure", "slide", "episode", "port", "ios", "android", "iphone", "python",
    "node", "windows", "gpt", "macos",
];

/// Words before a number read in pairs: "room twelve forty five".
#[rustfmt::skip]
const CODES: &[&str] = &[
    "room", "flight", "route", "highway", "bus", "order", "number", "gate", "suite", "apartment", "building", "port",
    "error", "code", "status", "boeing", "ticket", "extension", "pin", "zip", "invoice", "case", "id",
];

/// A number said digit by digit is near one of these, or is no countdown.
#[rustfmt::skip]
const DIGITS_NEAR: &[&str] = &[
    "code", "pin", "number", "port", "extension", "call", "text", "dial", "id", "zip", "flight", "order", "ticket",
    "password", "error", "status", "phone", "room", "invoice", "is",
];

const STREETS: &[&str] = &["street", "avenue", "road", "drive", "lane", "boulevard"];

/// What lasts so many seconds, so "a thirty second clip" is no ordinal.
#[rustfmt::skip]
const LASTING: &[&str] = &[
    "clip", "clips", "video", "videos", "timer", "delay", "timeout", "ad", "ads", "pause", "window", "break", "limit",
    "take", "recording", "sound", "spot", "countdown", "wait", "demo", "pitch", "commercial", "rest", "intro", "read",
    "response", "silence", "interval", "rule", "hold", "warning", "sprint", "plank", "loop", "gap", "cooldown",
];

/// Words that end in "s" and are not what is counted.
#[rustfmt::skip]
const NOT_COUNTED: &[&str] = &[
    "is", "was", "has", "its", "this", "us", "as", "does", "always", "works", "vs", "plus", "it's", "that's", "his",
    "he's", "she's", "perhaps", "starts", "ends", "looks", "seems", "gives", "makes", "needs", "less",
];

/// Words only English has among those that make its text, so "ten" and "six"
/// in Polish or French stay what they are.
#[rustfmt::skip]
const ENGLISH: &[&str] = &[
    "the", "and", "my", "this", "that", "have", "are", "you", "it's", "for", "at", "from", "with", "i", "to", "about",
    "of", "people", "minutes", "it", "we", "our", "they", "there", "percent", "dollars", "than", "by", "or", "a",
];

/// Write every English number said in words in `text` in digits.
pub fn write(text: &str) -> String {
    let mut pieces = Pieces::new(text);
    join_day_halves(&mut pieces.items);
    let tokens = tokens(&pieces.items);
    if !tokens.iter().any(|token| token.is_number_part()) {
        return pieces.rendered();
    }
    let english = tokens
        .iter()
        .any(|token| ENGLISH.contains(&token.word.as_str()));
    let mut edits = Reader {
        tokens: &tokens,
        english,
    }
    .edits();
    edits.sort_by_key(|edit| std::cmp::Reverse(edit.start));
    for edit in edits {
        let first = &tokens[edit.start];
        let last = &tokens[edit.end - 1];
        let text = format!("{}{}{}{}", first.prefix, edit.text, last.suffix, last.tail);
        pieces.items[first.piece].text = text;
        if last.piece > first.piece {
            pieces.items.drain(first.piece + 1..=last.piece);
        }
    }
    pieces.rendered()
}

/// "6:45 p. m." is "6:45 p.m.", also as "p. m", "p m" and after a comma: the
/// recognizer hears two letters. "7.45 p.m." is "7:45 p.m.".
fn join_day_halves(items: &mut Vec<Piece>) {
    let mut index = 1;
    while index < items.len() {
        join_two_letters(items, index);
        if !items[index - 1].locked
            && matches!(items[index].word().as_str(), "a.m" | "p.m" | "am" | "pm")
        {
            if let Some((hour, minutes)) = items[index - 1].text.split_once('.') {
                let is_part = |part: &str, longest: usize| {
                    (1..=longest).contains(&part.len()) && part.chars().all(|c| c.is_ascii_digit())
                };
                if is_part(hour, 2) && minutes.len() == 2 && is_part(minutes, 2) {
                    items[index - 1].text = format!("{hour}:{minutes}");
                }
            }
        }
        index += 1;
    }
}

fn join_two_letters(items: &mut Vec<Piece>, index: usize) {
    if index + 1 < items.len() {
        let after_a_number = {
            let before = items[index - 1].core().to_lowercase();
            before.chars().next().is_some_and(|c| c.is_ascii_digit())
                || before.split('-').all(|part| {
                    small(part).is_some() || matches!(part, "oh" | "o'clock" | "thirty")
                })
        };
        if after_a_number
            && !items[index].locked
            && !items[index + 1].locked
            && matches!(
                items[index].text.as_str(),
                "a." | "p." | "A." | "P." | "a" | "p"
            )
            && matches!(items[index - 1].tail(), "" | ",")
            && items[index + 1].word() == "m"
        {
            let marks = items[index + 1].tail().trim_start_matches('.').to_string();
            items[index].text = format!("{}.m.{marks}", items[index].core());
            items.remove(index + 1);
            let before = items[index - 1].core().to_string();
            items[index - 1].text = before;
        }
    }
}

// Words

/// One word, or one part of a word with hyphens: "twenty-five" is two.
struct Token {
    piece: usize,
    word: String,
    prefix: String,
    /// What follows the number in the same word: "-year-old".
    suffix: String,
    tail: String,
    is_capital: bool,
    opens_word: bool,
    ends_word: bool,
    locked: bool,
}

impl Token {
    fn is_number_part(&self) -> bool {
        !self.locked
            && (small(&self.word).is_some()
                || ordinal(&self.word).is_some()
                || scale(&self.word).is_some()
                || self.word == "hundred")
    }
}

fn tokens(items: &[Piece]) -> Vec<Token> {
    let mut result = Vec::new();
    for (piece, item) in items.iter().enumerate() {
        let core = item.core();
        let inner = core.trim_start_matches(['(', '"', '«', '“', '\'']);
        let prefix = core[..core.len() - inner.len()].to_string();
        // A closing bracket or quote belongs to what follows the word.
        let word = inner.trim_end_matches([')', '"', '»', '”', '.', ',', '?', '!']);
        let tail = format!("{}{}", &inner[word.len()..], item.tail());
        let parts: Vec<&str> = word.split('-').collect();
        let numbers = parts
            .iter()
            .enumerate()
            .take_while(|(index, part)| {
                let part = part.to_lowercase();
                small(&part).is_some()
                    || (*index > 0 && part == "oh")
                    || ordinal(&part).is_some()
                    || scale(&part).is_some()
                    || part == "hundred"
            })
            .count();
        let cut = if parts.len() > 1 && numbers > 0 {
            numbers
        } else {
            1
        };
        let whole = parts.len() > 1 && numbers == 0;
        for (index, part) in parts.iter().take(cut).enumerate() {
            let is_last = index + 1 == cut;
            let part = if whole { word } else { part };
            result.push(Token {
                piece,
                word: part.to_lowercase(),
                prefix: if index == 0 {
                    prefix.clone()
                } else {
                    String::new()
                },
                suffix: if is_last && !whole && parts.len() > cut {
                    format!("-{}", parts[cut..].join("-"))
                } else {
                    String::new()
                },
                tail: if is_last { tail.clone() } else { String::new() },
                is_capital: part.chars().next().is_some_and(char::is_uppercase),
                opens_word: index == 0,
                ends_word: is_last,
                locked: item.locked,
            });
        }
    }
    result
}

/// Whether a lowercased plain word is an English number word.
pub(crate) fn is_number_word(word: &str) -> bool {
    small(word).is_some()
        || ordinal(word).is_some()
        || decade(word).is_some()
        || scale(word).is_some()
        || matches!(word, "hundred" | "zero" | "oh")
}

/// One to nineteen and the tens. "Zero" and "oh" are only digits.
pub(crate) fn small(word: &str) -> Option<u64> {
    Some(match word {
        "one" => 1,
        "two" => 2,
        "three" => 3,
        "four" => 4,
        "five" => 5,
        "six" => 6,
        "seven" => 7,
        "eight" => 8,
        "nine" => 9,
        "ten" => 10,
        "eleven" => 11,
        "twelve" => 12,
        "thirteen" => 13,
        "fourteen" => 14,
        "fifteen" => 15,
        "sixteen" => 16,
        "seventeen" => 17,
        "eighteen" => 18,
        "nineteen" => 19,
        "twenty" => 20,
        "thirty" => 30,
        "forty" | "fourty" => 40,
        "fifty" => 50,
        "sixty" => 60,
        "seventy" => 70,
        "eighty" => 80,
        "ninety" => 90,
        _ => return None,
    })
}

fn ordinal(word: &str) -> Option<u64> {
    Some(match word {
        "first" => 1,
        "second" => 2,
        "third" => 3,
        "fourth" => 4,
        "fifth" => 5,
        "sixth" => 6,
        "seventh" => 7,
        "eighth" => 8,
        "ninth" => 9,
        "tenth" => 10,
        "eleventh" => 11,
        "twelfth" => 12,
        "thirteenth" => 13,
        "fourteenth" => 14,
        "fifteenth" => 15,
        "sixteenth" => 16,
        "seventeenth" => 17,
        "eighteenth" => 18,
        "nineteenth" => 19,
        "twentieth" => 20,
        "thirtieth" => 30,
        "fortieth" => 40,
        "fiftieth" => 50,
        "sixtieth" => 60,
        "seventieth" => 70,
        "eightieth" => 80,
        "ninetieth" => 90,
        _ => return None,
    })
}

/// "Eighties" in "the nineteen eighties".
fn decade(word: &str) -> Option<u64> {
    Some(match word {
        "twenties" => 20,
        "thirties" => 30,
        "forties" => 40,
        "fifties" => 50,
        "sixties" => 60,
        "seventies" => 70,
        "eighties" => 80,
        "nineties" => 90,
        _ => return None,
    })
}

fn scale(word: &str) -> Option<u64> {
    Some(match word {
        "thousand" => 1_000,
        "million" => 1_000_000,
        "billion" => 1_000_000_000,
        "trillion" => 1_000_000_000_000,
        _ => return None,
    })
}

fn with_commas(value: u64) -> String {
    let digits = value.to_string();
    let mut result = String::new();
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index) % 3 == 0 {
            result.push(',');
        }
        result.push(digit);
    }
    result
}

fn with_ending(value: u64) -> String {
    let ending = match (value % 100, value % 10) {
        (11..=13, _) => "th",
        (_, 1) => "st",
        (_, 2) => "nd",
        (_, 3) => "rd",
        _ => "th",
    };
    format!("{}{ending}", with_commas(value))
}

fn capitalized(word: &str) -> String {
    let mut letters = word.chars();
    letters
        .next()
        .map(|first| first.to_uppercase().chain(letters).collect())
        .unwrap_or_default()
}

struct Edit {
    start: usize,
    end: usize,
    text: String,
}

/// A number as it was said: its value, where it ends, and how to write it.
#[derive(Clone)]
struct Number {
    end: usize,
    value: u64,
    /// ".5" in "two point five", with every further part: ".12.3".
    fraction: String,
    /// The word a round number ends in: "million" in "three million".
    scale: Option<u64>,
}

impl Number {
    /// "25", "15,000", "2.5 million", "3 billion".
    fn written(&self, commas: bool) -> String {
        if let Some(scale) = self.scale.filter(|&scale| scale >= 1_000_000) {
            let name = match scale {
                1_000_000 => "million",
                1_000_000_000 => "billion",
                _ => "trillion",
            };
            return format!(
                "{}{} {name}",
                with_commas(self.value / scale),
                self.fraction
            );
        }
        if self.scale == Some(1_000) && !self.fraction.is_empty() {
            return format!("{}{} thousand", self.value / 1_000, self.fraction);
        }
        let whole = if commas && self.fraction.is_empty() {
            with_commas(self.value)
        } else {
            self.value.to_string()
        };
        format!("{whole}{}", self.fraction)
    }

    fn is_plain(&self) -> bool {
        self.fraction.is_empty()
    }
}

struct Reader<'a> {
    tokens: &'a [Token],
    english: bool,
}

impl Reader<'_> {
    fn word(&self, index: usize) -> &str {
        self.tokens
            .get(index)
            .filter(|token| !token.locked)
            .map_or("", |token| token.word.as_str())
    }

    /// The word right before, with nothing between.
    fn before(&self, index: usize) -> &str {
        if index > 0 && self.joins(index) {
            self.word(index - 1)
        } else {
            ""
        }
    }

    /// The word right after `end`, with nothing between.
    fn after(&self, end: usize) -> &str {
        if self.joins(end) {
            self.word(end)
        } else {
            ""
        }
    }

    /// Whether the word at `index` follows the one before it with no mark.
    fn joins(&self, index: usize) -> bool {
        index > 0
            && index < self.tokens.len()
            && self.tokens[index - 1].tail.is_empty()
            && self.tokens[index - 1].suffix.is_empty()
            && self.tokens[index].prefix.is_empty()
            && !self.tokens[index].locked
    }

    fn opens_sentence(&self, index: usize) -> bool {
        index == 0
            || self.tokens[index - 1]
                .tail
                .contains(|c: char| SENTENCE_ENDING.contains(&c) || c == ':')
    }

    /// "Ocean's Eleven": a capital in the middle of a sentence is a name.
    fn is_name(&self, index: usize) -> bool {
        self.tokens[index].is_capital && !self.opens_sentence(index)
    }

    fn edits(&self) -> Vec<Edit> {
        let mut edits = Vec::new();
        let mut index = 0;
        while index < self.tokens.len() {
            let token = &self.tokens[index];
            if token.locked || !token.opens_word {
                index += 1;
                continue;
            }
            let (found, end) = self.read(index);
            for edit in found {
                // A number that ends inside a word ("thirty-somethings" is
                // whole, "two-three" is not) stays.
                if self.tokens[edit.start].opens_word && self.tokens[edit.end - 1].ends_word {
                    edits.push(edit);
                }
            }
            index = end.max(index + 1);
        }
        edits
    }

    /// What to write for the number or the date at `index`, and where to go on.
    fn read(&self, index: usize) -> (Vec<Edit>, usize) {
        if let Some(found) = self.date(index) {
            return found;
        }
        if let Some(found) = self.said_by_digits(index) {
            return found;
        }
        if let Some(found) = self.bare_hundred(index) {
            return found;
        }
        if let Some((end, text)) = self.ordinal(index) {
            let edits = text
                .map(|text| Edit {
                    start: index,
                    end,
                    text,
                })
                .into_iter()
                .collect();
            return (edits, end);
        }
        let Some(first) = self.number(index).or_else(|| self.with_article(index)) else {
            return (Vec::new(), index + 1);
        };
        if self.is_name(index) || (!self.english && !self.is_surely_english(index, first.end)) {
            return (Vec::new(), first.end);
        }
        if let Some(found) = self.parted_by_slash(index, &first) {
            return found;
        }
        if let Some(found) = self.range(index, &first) {
            return found;
        }
        if let Some(found) = self.pair(index, &first) {
            return found;
        }
        match self.single(index, &first) {
            Some((end, text)) => (
                vec![Edit {
                    start: index,
                    end,
                    text,
                }],
                end,
            ),
            None => (Vec::new(), first.end),
        }
    }

    /// "Twenty" is only English, "ten" and "six" are words elsewhere too.
    fn is_surely_english(&self, start: usize, end: usize) -> bool {
        (start..end).any(|at| {
            let word = self.word(at);
            !matches!(word, "ten" | "six" | "one" | "million" | "and" | "point")
        })
    }

    // Numbers

    fn small_at(&self, index: usize) -> Option<(u64, usize)> {
        let value = small(self.word(index))?;
        if value >= 20 && self.joins(index + 1) {
            if let Some(unit) = small(self.word(index + 1)).filter(|unit| *unit < 10) {
                return Some((value + unit, index + 2));
            }
        }
        Some((value, index + 1))
    }

    fn below_thousand(&self, index: usize) -> Option<(u64, usize)> {
        let (value, end) = self.small_at(index)?;
        let counts_hundreds = value < 10 || (value > 10 && value % 10 != 0);
        if !counts_hundreds || !self.joins(end) || self.word(end) != "hundred" {
            return Some((value, end));
        }
        let hundreds = value * 100;
        let end = end + 1;
        // "between one hundred and fifty" has two numbers, not 150.
        let rest = if self.after(end) == "and" && self.joins(end + 1) {
            if self.before(index) == "between" {
                end
            } else {
                end + 1
            }
        } else {
            end
        };
        if self.joins(rest) {
            if let Some((more, after)) = self.small_at(rest) {
                let next = self.after(after);
                if next != "hundred" && !(rest > end && more < 10 && scale(next).is_some()) {
                    return Some((hundreds + more, after));
                }
            }
        }
        Some((hundreds, end))
    }

    /// A whole number with its scales, a decimal, or "two and a half million".
    fn number(&self, index: usize) -> Option<Number> {
        if self.word(index) == "zero" {
            let (fraction, end) = self.fraction(index + 1)?;
            return Some(self.scaled(Number {
                end,
                value: 0,
                fraction,
                scale: None,
            }));
        }
        let (mut value, mut end) = self.below_thousand(index)?;
        if let Some((fraction, after)) = self.fraction(end) {
            // "At one point five people left."
            let number = self.scaled(Number {
                end: after,
                value,
                fraction,
                scale: None,
            });
            let is_moment = value == 1 && matches!(self.before(index), "at" | "that" | "this");
            if !is_moment || number.scale.is_some() || self.percent(number.end).is_some() {
                return Some(number);
            }
            return Some(Number {
                end,
                value,
                fraction: String::new(),
                scale: None,
            });
        }
        let mut lowest = None;
        let mut total = 0;
        let mut last_said = None;
        while let Some(size) = scale(self.after(end)) {
            if lowest.is_some_and(|low| size >= low) {
                break;
            }
            total += value.checked_mul(size)?;
            value = 0;
            lowest = Some(size);
            last_said = Some(size);
            end += 1;
            if let Some((more, after)) = self.after_comma(end, size) {
                value = more;
                end = after;
                last_said = None;
                continue;
            }
            let said_and = self.after(end) == "and";
            let next = if said_and { end + 1 } else { end };
            if !self.joins(next) || (said_and && self.before(index) == "between") {
                break;
            }
            let Some((more, after)) = self.below_thousand(next) else {
                break;
            };
            // "Two thousand and four", not "two thousand and three hundred".
            if said_and && more >= 100 {
                break;
            }
            // "Two thousand twenty twenty": the rest is another number.
            value = more;
            end = after;
            last_said = None;
        }
        let whole = Number {
            end,
            value: total + value,
            fraction: String::new(),
            scale: last_said
                .filter(|size| (total + value) % *size == 0 && (total + value) / size < 1_000),
        };
        Some(self.with_half(whole))
    }

    /// "Eight thousand, eight hundred and forty-eight": the hundreds of the
    /// same number after a comma. "One thousand, two hundred, three hundred"
    /// is a list.
    fn after_comma(&self, end: usize, size: u64) -> Option<(u64, usize)> {
        if !self.parts_with_comma(end) {
            return None;
        }
        let (more, after) = self.below_thousand(end)?;
        let is_list = scale(self.after(after)).is_none()
            && (self.after(after) == "and"
                || (self.parts_with_comma(after) && self.below_thousand(after).is_some()));
        (more >= 100 && !is_list && scale(self.after(after)).is_none_or(|next| next < size))
            .then_some((more, after))
    }

    /// Whether only a comma stands between the word at `index` and the one
    /// before it.
    fn parts_with_comma(&self, index: usize) -> bool {
        index > 0
            && index < self.tokens.len()
            && self.tokens[index - 1].tail == ","
            && self.tokens[index - 1].suffix.is_empty()
            && self.tokens[index].prefix.is_empty()
            && !self.tokens[index].locked
    }

    /// "A hundred and ten" is 110. "A hundred" alone stays.
    fn with_article(&self, index: usize) -> Option<Number> {
        if self.word(index) != "a" || self.after(index + 1) != "hundred" {
            return None;
        }
        let mut end = index + 2;
        if self.after(end) == "and" {
            end += 1;
        }
        if !self.joins(end) {
            return None;
        }
        let (more, end) = self.small_at(end)?;
        let value = 100 + more;
        if self.after(end) == "hundred" {
            return None;
        }
        Some(match scale(self.after(end)) {
            Some(size) => Number {
                end: end + 1,
                value: value * size,
                fraction: String::new(),
                scale: Some(size),
            },
            None => Number {
                end,
                value,
                fraction: String::new(),
                scale: None,
            },
        })
    }

    /// "Its hundred and fiftieth year", "about hundred and twenty people".
    fn bare_hundred(&self, index: usize) -> Option<(Vec<Edit>, usize)> {
        if self.word(index) != "hundred" || self.is_name(index) {
            return None;
        }
        let rest = if self.after(index + 1) == "and" {
            index + 2
        } else {
            index + 1
        };
        if !self.joins(rest) {
            return None;
        }
        let (end, text) = match self.ordinal_at(rest).filter(|(value, _)| *value < 100) {
            Some((value, end)) => (end, with_ending(100 + value)),
            None => {
                let (value, end) = self.small_at(rest)?;
                (end, (100 + value).to_string())
            }
        };
        let is_more = matches!(
            self.before(index),
            "several" | "few" | "couple" | "many" | "some" | "per" | "point" | "of"
        ) || matches!(self.after(end), "hundred" | "point")
            || scale(self.after(end)).is_some();
        let edit = Edit {
            start: index,
            end,
            text,
        };
        Some((if is_more { Vec::new() } else { vec![edit] }, end))
    }

    /// "Nine slash fifteen", "nine slash fifteen slash twenty six".
    fn parted_by_slash(&self, index: usize, first: &Number) -> Option<(Vec<Edit>, usize)> {
        let mut text = String::new();
        let mut last = first.clone();
        loop {
            if !last.is_plain() || last.scale.is_some() || last.value >= 2_100 {
                return None;
            }
            text.push_str(&last.value.to_string());
            if self.after(last.end) != "slash" || !self.joins(last.end + 1) {
                break;
            }
            let Some(next) = self.number(last.end + 1) else {
                break;
            };
            text.push('/');
            last = next;
        }
        let edit = Edit {
            start: index,
            end: last.end,
            text,
        };
        (last.end > first.end).then(|| (vec![edit], last.end))
    }

    /// "Point five" after a number: ".5"; "point three point one": ".3.1". A
    /// version is said with "dot" as often: "two dot four dot one".
    fn fraction(&self, index: usize) -> Option<(String, usize)> {
        let mut written = String::new();
        let mut end = index;
        while matches!(self.after(end), "point" | "dot") && self.joins(end + 1) {
            let mut at = end + 1;
            let mut digits = String::new();
            while let Some(digit) = (at == end + 1 || self.joins(at))
                .then(|| self.digit(at))
                .flatten()
            {
                digits.push_str(&digit.to_string());
                at += 1;
            }
            if digits.is_empty() {
                let Some((value, after)) = self.small_at(at) else {
                    break;
                };
                digits = value.to_string();
                at = after;
            }
            written.push('.');
            written.push_str(&digits);
            end = at;
        }
        (!written.is_empty()).then_some((written, end))
    }

    /// A decimal with its scale: "two point five million".
    fn scaled(&self, number: Number) -> Number {
        match scale(self.after(number.end)) {
            Some(size) => Number {
                end: number.end + 1,
                value: number.value * size,
                scale: Some(size),
                ..number
            },
            None => number,
        }
    }

    /// "Two and a half million" is "2.5 million", "twelve and a half" "12.5",
    /// "two and a half hours" stays.
    fn with_half(&self, number: Number) -> Number {
        let end = number.end;
        // "Six and a quarter percent", "two and three quarters percent".
        let quarters = match (self.after(end + 1), self.after(end + 2)) {
            ("a", "quarter") => ".25",
            ("three", "quarters" | "quarter") => ".75",
            _ => "",
        };
        if !quarters.is_empty()
            && self.after(end) == "and"
            && number.scale.is_none()
            && self.percent(end + 3).is_some()
        {
            return Number {
                end: end + 3,
                fraction: quarters.to_string(),
                ..number
            };
        }
        if number.scale.is_some()
            || number.value >= 1_000
            || self.after(end) != "and"
            || self.after(end + 1) != "a"
            || self.after(end + 2) != "half"
        {
            return number;
        }
        let half = Number {
            end: end + 3,
            fraction: ".5".to_string(),
            ..number.clone()
        };
        if scale(self.after(end + 3)).is_some_and(|size| size >= 1_000_000) {
            return self.scaled(half);
        }
        if number.value >= 10 || self.percent(end + 3).is_some() || self.after(end + 3) == "dollars"
        {
            return half;
        }
        number
    }

    fn digit(&self, index: usize) -> Option<u64> {
        match self.word(index) {
            "zero" | "oh" | "o" | "o'" => Some(0),
            word => small(word).filter(|value| *value < 10),
        }
    }

    // What follows a number

    /// Where a percent after `end` ends.
    fn percent(&self, end: usize) -> Option<usize> {
        match self.after(end) {
            "percent" => Some(end + 1),
            "per" if self.after(end + 1) == "cent" => Some(end + 2),
            _ => None,
        }
    }

    /// "a.m." after `end`, as it is written, and where it ends.
    fn day_half(&self, end: usize) -> Option<(&'static str, usize)> {
        if !self.joins(end) || self.after(end + 1) == "i" {
            return None;
        }
        // The last full stop of "p.m." is in the tail.
        match self.word(end) {
            "a.m" => Some(("a.m", end + 1)),
            "p.m" => Some(("p.m", end + 1)),
            "am" if self.tokens[end].is_capital => Some(("AM", end + 1)),
            "pm" if self.tokens[end].is_capital => Some(("PM", end + 1)),
            "am" => Some(("am", end + 1)),
            "pm" => Some(("pm", end + 1)),
            _ => None,
        }
    }

    // One number

    fn single(&self, index: usize, number: &Number) -> Option<(usize, String)> {
        let end = number.end;
        let before = self.before(index);
        if let Some(after) = self.percent(end) {
            return Some((after, format!("{}%", number.written(true))));
        }
        if let Some((sign, cents, after)) = self.with_cents(number) {
            return Some((
                after,
                format!("{sign}{}.{cents:02}", with_commas(number.value)),
            ));
        }
        if matches!(self.after(end), "dollars" | "dollar")
            && (number.value != 1 || !number.is_plain())
        {
            return Some((end + 1, format!("${}", number.written(true))));
        }
        if number.is_plain() && (1..=12).contains(&number.value) {
            if let Some((half, after)) = self.day_half(end) {
                return Some((after, format!("{} {half}", number.value)));
            }
        }
        if !number.is_plain() {
            return Some((end, number.written(true)));
        }
        if LABELS.contains(&before) {
            return Some((end, number.written(false)));
        }
        // "Minus five degrees", "four minutes and thirty eight seconds".
        if number.value < 10
            && ((matches!(before, "minus" | "plus") && self.after(end) == "degrees")
                || self.is_part_of_a_length(end))
        {
            return Some((end, number.value.to_string()));
        }
        if number.value < 10 || matches!(before, "past" | "half") || self.is_clock_phrase(number) {
            return None;
        }
        // "Quarter to ten".
        if before == "to" && index >= 2 && matches!(self.word(index - 2), "quarter" | "half") {
            return None;
        }
        // "In two thousand and four", "room two thousand and four".
        let near_a_year =
            matches!(
                before,
                "in" | "since" | "by" | "until" | "from" | "of" | "before" | "after"
            ) || (matches!(before, "is" | "was") && index > 1 && self.word(index - 2) == "year")
                || (self.opens_sentence(index) && matches!(self.after(end), "was" | "is" | "will"));
        let is_year = !self.is_counted(end)
            && (((2_001..2_100).contains(&number.value) && near_a_year)
                || ((1_000..2_100).contains(&number.value)
                    && (before == "year" || self.after_month(index))));
        let commas = !is_year && !CODES.contains(&before) && before != "colon";
        Some((end, number.written(commas)))
    }

    /// Whether "minutes and thirty eight seconds" or "hours and ten minutes"
    /// stands after a small number: both are written the same way.
    fn is_part_of_a_length(&self, end: usize) -> bool {
        let smaller: &[&str] = match self.after(end) {
            "hour" | "hours" => &["minutes"],
            "minute" | "minutes" => &["seconds"],
            _ => return false,
        };
        self.after(end + 1) == "and"
            && self.joins(end + 2)
            && self
                .small_at(end + 2)
                .is_some_and(|(value, last)| value >= 10 && smaller.contains(&self.after(last)))
    }

    /// "Four dollars and fifty cents", "four pounds fifty".
    fn with_cents(&self, number: &Number) -> Option<(char, u64, usize)> {
        let name = self.after(number.end);
        let sign = match name {
            "dollars" | "dollar" => '$',
            "pounds" | "pound" => '£',
            "euros" | "euro" => '€',
            _ => return None,
        };
        if !number.is_plain() || number.scale.is_some() {
            return None;
        }
        let said_and = self.after(number.end + 1) == "and";
        let start = number.end + if said_and { 2 } else { 1 };
        let (cents, end) = self.joins(start).then(|| self.small_at(start)).flatten()?;
        if matches!(self.after(end), "cents" | "cent" | "pence") {
            return Some((sign, cents, end + 1));
        }
        let is_whole = self.tokens[end - 1].suffix.is_empty()
            && !self.is_counted(end)
            && self.after(end) != "hundred"
            && scale(self.after(end)).is_none()
            && !(self.joins(end) && self.number(end).is_some());
        (!said_and && cents >= 10 && is_whole).then_some((sign, cents, end))
    }

    /// "Ten to nine", "twenty past eleven": a time in words.
    fn is_clock_phrase(&self, number: &Number) -> bool {
        if !matches!(number.value, 5 | 10 | 20 | 25)
            || !matches!(
                self.after(number.end),
                "to" | "past" | "after" | "till" | "til" | "before"
            )
        {
            return false;
        }
        self.joins(number.end + 1)
            && self.number(number.end + 1).is_some_and(|hour| {
                hour.value <= 12 && hour.is_plain() && self.ends_clock(hour.end)
            })
    }

    fn ends_clock(&self, end: usize) -> bool {
        matches!(
            self.after(end),
            "" | "o'clock"
                | "in"
                | "a.m"
                | "p.m"
                | "am"
                | "pm"
                | "now"
                | "already"
                | "and"
                | "when"
                | "so"
                | "on"
        )
    }

    fn after_month(&self, index: usize) -> bool {
        MONTHS.contains(&self.before(index))
    }

    /// Whether a word after `end` is what the number counts.
    fn is_counted(&self, end: usize) -> bool {
        let next = self.after(end);
        matches!(
            next,
            "people" | "men" | "women" | "children" | "percent" | "per" | "more" | "other"
        ) || (next.len() > 2 && next.ends_with('s') && !NOT_COUNTED.contains(&next))
    }

    // Two numbers side by side

    /// "Nineteen ninety nine", "three thirty", "twenty four seven". Any other
    /// two numbers side by side stay words.
    fn pair(&self, index: usize, first: &Number) -> Option<(Vec<Edit>, usize)> {
        let middle = first.end;
        if !first.is_plain() || first.scale.is_some() || !self.joins(middle) {
            return None;
        }
        let one = |end: usize, text: String| {
            Some((
                vec![Edit {
                    start: index,
                    end,
                    text,
                }],
                end,
            ))
        };
        if let Some(tens) = decade(self.word(middle)) {
            if matches!(first.value, 17..=20) {
                return one(middle + 1, format!("{}{tens}s", first.value));
            }
        }
        // "Nineteen oh five", "three oh five", "Ubuntu twenty four zero four".
        let (value, end, padded) = if matches!(self.word(middle), "oh" | "o'" | "o")
            || (self.word(middle) == "zero" && first.value >= 10)
        {
            let digit = self
                .joins(middle + 1)
                .then(|| self.digit(middle + 1))
                .flatten()?;
            (digit, middle + 2, true)
        } else {
            let second = self.number(middle)?;
            if !second.is_plain() || second.value >= 100 {
                // "Twenty five hundred thousand" and the like.
                return Some((Vec::new(), second.end));
            }
            (second.value, second.end, false)
        };
        let has_more = self.joins(end) && self.number(end).is_some();
        if has_more {
            return Some((Vec::new(), self.number(end).map_or(end, |more| more.end)));
        }
        if padded && self.before(index) == "ubuntu" {
            return one(end, format!("{}.0{value}", first.value));
        }
        if first.value == 24 && value == 7 && !padded {
            return one(end, "24/7".to_string());
        }
        if first.value + value == 100 && first.value % 10 == 0 && !padded {
            return one(end, format!("{}/{value}", first.value));
        }
        let before = self.before(index);
        let next = self.after(end);
        let half = self.day_half(end);
        let two = if padded { value < 10 } else { value >= 10 };
        if two {
            let is_time = (1..=12).contains(&first.value) && value < 60;
            let is_long_time = (13..=23).contains(&first.value) && value < 60;
            let can_end = next.is_empty() || TIME_AFTER.contains(&next);
            if let Some((half, after)) = half.filter(|_| is_time) {
                return one(after, format!("{}:{value:02} {half}", first.value));
            }
            let article_time = matches!(before, "the" | "my" | "our" | "a")
                && matches!(
                    next,
                    "train"
                        | "flight"
                        | "meeting"
                        | "call"
                        | "slot"
                        | "appointment"
                        | "bus"
                        | "class"
                        | "session"
                        | "show"
                        | "standup"
                        | "one"
                );
            if (is_time && can_end && TIME_BEFORE.contains(&before))
                || (is_time && article_time)
                || (is_long_time && can_end && before == "at")
            {
                return one(end, format!("{}:{value:02}", first.value));
            }
            let is_year = matches!(first.value, 17..=20) && !self.is_counted(end);
            if is_year || CODES.contains(&before) || STREETS.contains(&next) {
                return one(end, format!("{}{value:02}", first.value));
            }
            // "Twelve forty five Main Street".
            if first.value >= 10 && STREETS.contains(&self.after(end + 1)) && self.joins(end + 1) {
                return one(end, format!("{}{value:02}", first.value));
            }
        }
        Some((Vec::new(), end))
    }

    // Two numbers with a word between

    /// "Ten to fifteen minutes", "between eight and twelve", "sixteen by
    /// nine". Both are written the same way, and up to ten both stay words.
    fn range(&self, index: usize, first: &Number) -> Option<(Vec<Edit>, usize)> {
        let link = self.after(first.end);
        let between = self.before(index) == "between";
        if !(matches!(link, "to" | "or" | "by" | "through") || (link == "and" && between)) {
            return None;
        }
        let start = first.end + 1;
        if !self.joins(start) || self.is_name(start) {
            return None;
        }
        let second = self.number(start).or_else(|| self.with_article(start))?;
        // Three numbers in a row or a time: each is read on its own.
        if self.joins(second.end) && self.number(second.end).is_some() {
            return None;
        }
        if matches!(self.after(second.end), "oh" | "o'") {
            return None;
        }
        let both = |end: usize, one: String, two: String| {
            Some((
                vec![
                    Edit {
                        start: index,
                        end: first.end,
                        text: one,
                    },
                    Edit {
                        start,
                        end,
                        text: two,
                    },
                ],
                end,
            ))
        };
        let nothing = Some((Vec::new(), second.end));
        if link == "to" && self.is_clock_phrase(first) {
            return nothing;
        }
        let end = second.end;
        let in_dollars = matches!(self.after(end), "dollars" | "dollar");
        // "Two to three hundred", "ten to fifteen thousand": the scale is of both.
        let mut low = first.clone();
        let mut said_once = None;
        if first.is_plain() && first.scale.is_none() && first.value < 1_000 {
            let hundreds = second.value / 100;
            if second.value < 1_000 && second.value % 100 == 0 && first.value < 10 {
                if first.value >= hundreds || (first.value == 1 && hundreds > 2) {
                    return nothing;
                }
                low.value = first.value * 100;
            } else if let Some(size) = second.scale {
                if first.value >= second.value / size
                    || (first.value == 1 && second.value / size > 3)
                {
                    return nothing;
                }
                if in_dollars && size == 1_000 {
                    low.value = first.value * size;
                } else {
                    said_once = Some(size);
                }
            }
        }
        if let Some(after) = self.percent(end) {
            return both(
                after,
                low.written(true),
                format!("{}%", second.written(true)),
            );
        }
        if in_dollars {
            return both(
                end + 1,
                format!("${}", low.written(true)),
                format!("${}", second.written(true)),
            );
        }
        if let Some((half, after)) = self.day_half(end) {
            if first.is_plain() && first.value <= 12 && second.value <= 12 && second.is_plain() {
                return both(
                    after,
                    first.value.to_string(),
                    format!("{} {half}", second.value),
                );
            }
        }
        if let Some(size) = said_once {
            let text = if size == 1_000 {
                format!("{} thousand", second.value / size)
            } else {
                second.written(true)
            };
            return both(end, first.value.to_string(), text);
        }
        if low.value.max(second.value) <= 10 && low.is_plain() && second.is_plain() {
            return nothing;
        }
        both(end, low.written(true), second.written(true))
    }

    // Digit by digit

    /// "Four one five, five five five, two six seven one" and "four oh four".
    fn said_by_digits(&self, index: usize) -> Option<(Vec<Edit>, usize)> {
        self.digit(index)?;
        let mut digits: Vec<u64> = Vec::new();
        let mut at = index;
        let mut has_marks = false;
        while at < self.tokens.len() {
            let is_joined = at == index
                || self.joins(at)
                || (self.tokens[at - 1].tail == "," && self.tokens[at].prefix.is_empty());
            let Some(digit) = is_joined.then(|| self.digit(at)).flatten() else {
                break;
            };
            has_marks |= at > index && !self.joins(at);
            digits.push(digit);
            at += 1;
            if !self.tokens[at - 1].suffix.is_empty() {
                break;
            }
        }
        // "Five five five one hundred" goes on as another number.
        let goes_on = matches!(
            self.after(at),
            "hundred" | "thousand" | "million" | "point" | "percent"
        );
        if let Some(found) = self.toll_free(index) {
            return Some(found);
        }
        // "Oh two oh, seven nine four six, oh nine five eight".
        let is_counting = digits.windows(2).all(|pair| pair[1] == pair[0] + 1);
        if digits[0] == 0 && digits.len() >= 10 && !goes_on && !is_counting {
            let text = self.with_a_zero(index, &digits);
            let edit = Edit {
                start: index,
                end: at,
                text,
            };
            return Some((vec![edit], at));
        }
        if digits.len() < 3 || goes_on || matches!(self.word(index), "oh" | "o" | "o'") {
            return None;
        }
        // "At six oh five in the morning", "nine oh five p.m.".
        if digits.len() == 3
            && digits[0] > 0
            && matches!(self.word(index + 1), "oh" | "o" | "o'")
            && !has_marks
        {
            let half = self.day_half(at);
            let next = self.after(at);
            let is_time = matches!(
                self.before(index),
                "at" | "by"
                    | "until"
                    | "till"
                    | "til"
                    | "around"
                    | "about"
                    | "before"
                    | "after"
                    | "from"
                    | "since"
            ) || (self.before(index) == "for"
                && index >= 2
                && matches!(
                    self.word(index - 2),
                    "set" | "scheduled" | "booked" | "planned" | "alarm" | "table" | "reservation"
                ));
            let is_time = is_time && (next.is_empty() || TIME_AFTER.contains(&next));
            if half.is_some() || is_time {
                let end = half.map_or(at, |(_, end)| end);
                let half = half.map_or(String::new(), |(half, _)| format!(" {half}"));
                return Some((
                    vec![Edit {
                        start: index,
                        end,
                        text: format!("{}:0{}{half}", digits[0], digits[2]),
                    }],
                    end,
                ));
            }
        }
        let nothing = Some((Vec::new(), at));
        // "Seven, eight, nine, ten": somebody counts.
        let mut after = at;
        while self.joins(after) && small(self.word(after)).is_some() {
            after += 1;
        }
        if after > at {
            return Some((Vec::new(), after));
        }
        if digits.len() >= 8 && self.before(index) == "plus" {
            return Some(self.international(index, at, &digits));
        }
        let step = digits[1] as i64 - digits[0] as i64;
        let is_count = digits
            .windows(2)
            .all(|pair| pair[1] as i64 - pair[0] as i64 == step);
        let from = index.saturating_sub(4);
        let is_code = (from..index).any(|near| DIGITS_NEAR.contains(&self.word(near)))
            && !(index > 0 && self.word(index - 1) == "is" && is_count);
        if (is_count && !is_code)
            || (has_marks && digits.len() < 5)
            || (self.is_counted(at) && !is_code)
        {
            return nothing;
        }
        let text: String = digits.iter().map(u64::to_string).collect();
        let text = match text.len() {
            7 => format!("{}-{}", &text[..3], &text[3..]),
            10 => format!("{}-{}-{}", &text[..3], &text[3..6], &text[6..]),
            11 if text.starts_with('1') => {
                format!("1-{}-{}-{}", &text[1..4], &text[4..7], &text[7..])
            }
            _ => text,
        };
        Some((
            vec![Edit {
                start: index,
                end: at,
                text,
            }],
            at,
        ))
    }

    /// The digits from `index` on, with a space where a pause parted them.
    fn with_pauses(&self, index: usize, digits: &[u64]) -> String {
        let mut text = String::new();
        for (offset, digit) in digits.iter().enumerate() {
            if offset > 0 && !self.joins(index + offset) {
                text.push(' ');
            }
            text.push_str(&digit.to_string());
        }
        text
    }

    /// "020 7946 0958", "07911 123456": as a pause parted it, or as Britain
    /// writes it.
    fn with_a_zero(&self, index: usize, digits: &[u64]) -> String {
        let mut text = self.with_pauses(index, digits);
        if digits.len() == 11 && !text.contains(' ') {
            if text.starts_with("020") {
                text.insert(7, ' ');
                text.insert(3, ' ');
            } else if text.starts_with("07") {
                text.insert(5, ' ');
            }
        }
        text
    }

    /// "Plus four four, two zero, seven nine four six": the pauses part the
    /// number, "+44 20 7946".
    fn international(&self, index: usize, at: usize, digits: &[u64]) -> (Vec<Edit>, usize) {
        let mut text = format!("+{}", self.with_pauses(index, digits));
        if digits.len() == 11 && digits[0] == 1 {
            let plain = text.replace(' ', "");
            text = format!("+1 {}-{}-{}", &plain[2..5], &plain[5..8], &plain[8..]);
        }
        let edit = Edit {
            start: index - 1,
            end: at,
            text,
        };
        (vec![edit], at)
    }

    /// "One eight hundred, five five five, zero one nine nine".
    fn toll_free(&self, index: usize) -> Option<(Vec<Edit>, usize)> {
        let goes_on = |at: usize| self.joins(at) || self.parts_with_comma(at);
        if self.word(index) != "one"
            || !goes_on(index + 1)
            || self.word(index + 1) != "eight"
            || self.after(index + 2) != "hundred"
        {
            return None;
        }
        let start = index + 3;
        let digits: String = (start..start + 7)
            .map_while(|at| goes_on(at).then(|| self.digit(at)).flatten())
            .map(|digit| digit.to_string())
            .collect();
        let end = start + 7;
        if digits.len() != 7 || (goes_on(end) && self.digit(end).is_some()) {
            return None;
        }
        let text = format!("1-800-{}-{}", &digits[..3], &digits[3..]);
        Some((
            vec![Edit {
                start: index,
                end,
                text,
            }],
            end,
        ))
    }

    // Ordinals and dates

    /// The ordinal at `index`: its value and where it ends.
    fn ordinal_at(&self, index: usize) -> Option<(u64, usize)> {
        let word = self.word(index);
        if let Some(value) = ordinal(word) {
            return Some((value, index + 1));
        }
        // "Twenty first", "one hundred and first".
        let (mut value, mut end) = (0, index);
        if let Some(size) = small(word).filter(|size| *size < 10) {
            if self.after(index + 1) != "hundred" {
                return None;
            }
            value = size * 100;
            end = index + 2;
            if self.after(end) == "and" {
                end += 1;
            }
            if !self.joins(end) {
                return None;
            }
            if let Some(last) = ordinal(self.word(end)) {
                return Some((value + last, end + 1));
            }
        }
        let tens = small(self.word(end)).filter(|tens| *tens >= 20)?;
        let unit = ordinal(self.after(end + 1)).filter(|unit| *unit < 10)?;
        value += tens + unit;
        Some((value, end + 2))
    }

    /// How the ordinal at `index` is written, or that it stays (`None`).
    fn ordinal(&self, index: usize) -> Option<(usize, Option<String>)> {
        let (value, end) = self.ordinal_at(index)?;
        let before = self.before(index);
        if value % 10 == 2 && self.word(end - 1) == "second" && value > 10 {
            let next = self.after(end);
            if LASTING.contains(&next) {
                return Some((end, Some(format!("{}-second", value - 2))));
            }
            let is_place = matches!(
                before,
                "the"
                    | "his"
                    | "her"
                    | "my"
                    | "our"
                    | "their"
                    | "your"
                    | "on"
                    | "tuesday"
                    | "monday"
                    | "wednesday"
                    | "thursday"
                    | "friday"
                    | "saturday"
                    | "sunday"
                    | "every"
            ) || matches!(
                next,
                "of" | "century"
                    | "floor"
                    | "place"
                    | "birthday"
                    | "street"
                    | "avenue"
                    | "anniversary"
                    | "amendment"
            );
            if !is_place {
                return Some((end, None));
            }
        }
        if self.is_name(index) || value < 10 {
            return Some((end, None));
        }
        // "One tenth", "a twentieth of it", "the eleventh hour".
        let is_fraction = matches!(before, "a" | "an" | "one") && end == index + 1;
        if is_fraction || (value == 11 && self.after(end) == "hour") {
            return Some((end, None));
        }
        Some((end, Some(with_ending(value))))
    }

    /// "December twenty third", "the fifth of march", each with its year.
    fn date(&self, index: usize) -> Option<(Vec<Edit>, usize)> {
        let word = self.word(index);
        if MONTHS.contains(&word) {
            return self.month_and_day(index);
        }
        let (value, end) = self.ordinal_at(index)?;
        // "From the second to the ninth of february".
        if (1..=31).contains(&value)
            && matches!(
                self.after(end),
                "to" | "through" | "until" | "till" | "and" | "or"
            )
            && self.after(end + 1) == "the"
            && self.joins(end + 2)
            && self.ordinal_at(end + 2).is_some()
            && !self.is_name(index)
        {
            let (mut edits, last) = self.date(end + 2)?;
            edits.insert(
                0,
                Edit {
                    start: index,
                    end,
                    text: with_ending(value),
                },
            );
            return Some((edits, last));
        }
        if !(1..=31).contains(&value) || self.after(end) != "of" || !self.joins(end + 1) {
            return None;
        }
        let month = end + 1;
        if !MONTHS.contains(&self.word(month)) || self.is_name(index) {
            return None;
        }
        let mut edits = vec![
            Edit {
                start: index,
                end,
                text: with_ending(value),
            },
            Edit {
                start: month,
                end: month + 1,
                text: capitalized(self.word(month)),
            },
        ];
        let end = self.add_year(month + 1, " ", &mut edits);
        Some((edits, end))
    }

    fn month_and_day(&self, index: usize) -> Option<(Vec<Edit>, usize)> {
        let word = self.word(index);
        let before = self.before(index);
        // "We march first", "you may second that".
        if matches!(word, "may" | "march")
            && !self.is_name(index)
            && !(index == 0 || self.opens_sentence(index) || before.is_empty())
            && !matches!(
                before,
                "on" | "by"
                    | "of"
                    | "until"
                    | "till"
                    | "since"
                    | "before"
                    | "after"
                    | "from"
                    | "to"
                    | "for"
                    | "is"
                    | "was"
                    | "and"
                    | "or"
                    | "through"
                    | "around"
                    | "due"
                    | "born"
            )
        {
            return None;
        }
        // "January twenty twenty five".
        if self.joins(index + 1) {
            if let Some((year, end)) = self
                .year(index + 1)
                .filter(|_| self.ordinal_at(index + 1).is_none())
            {
                if !self.is_counted(end) {
                    let text = format!("{} {year}", capitalized(word));
                    return Some((
                        vec![Edit {
                            start: index,
                            end,
                            text,
                        }],
                        end,
                    ));
                }
            }
        }
        let day = if self.after(index + 1) == "the" {
            index + 2
        } else {
            index + 1
        };
        if !self.joins(day) {
            return None;
        }
        let (value, end) = match self.ordinal_at(day) {
            Some(found) => found,
            None => {
                // "In December twenty people came".
                let (value, end) = self.small_at(day)?;
                let ends = matches!(
                    self.after(end),
                    "" | "at"
                        | "and"
                        | "or"
                        | "to"
                        | "through"
                        | "until"
                        | "is"
                        | "was"
                        | "for"
                        | "in"
                        | "from"
                );
                let is_year = self.joins(end) && self.small_at(end).is_some();
                if !ends || is_year || day > index + 1 {
                    return None;
                }
                (value, end)
            }
        };
        if !(1..=31).contains(&value) {
            return None;
        }
        // "April fifth or sixth", "June first to twelfth".
        if matches!(self.after(end), "or" | "and" | "to" | "through") && self.joins(end + 1) {
            if let Some((next, after)) = self.ordinal_at(end + 1).filter(|(next, _)| *next <= 31) {
                let first = Edit {
                    start: index,
                    end,
                    text: format!("{} {value}", capitalized(word)),
                };
                let second = Edit {
                    start: end + 1,
                    end: after,
                    text: next.to_string(),
                };
                return Some((vec![first, second], after));
            }
        }
        let mut edits = vec![Edit {
            start: index,
            end,
            text: format!("{} {value}", capitalized(word)),
        }];
        let end = self.add_year(end, ", ", &mut edits);
        Some((edits, end))
    }

    /// A year right after a date joins it, with a comma where English has one.
    fn add_year(&self, end: usize, joint: &str, edits: &mut Vec<Edit>) -> usize {
        if end >= self.tokens.len() {
            return end;
        }
        let is_joined = self.joins(end);
        if !is_joined && self.tokens[end - 1].tail != "," {
            return end;
        }
        let Some((year, after)) = self.year(end) else {
            return end;
        };
        if self.is_counted(after) {
            return end;
        }
        match edits.last_mut().filter(|_| is_joined) {
            Some(last) => {
                last.end = after;
                last.text = format!("{}{joint}{year}", last.text);
            }
            None => edits.push(Edit {
                start: end,
                end: after,
                text: year.to_string(),
            }),
        }
        after
    }

    fn year(&self, index: usize) -> Option<(u64, usize)> {
        let first = self.number(index)?;
        if !first.is_plain() {
            return None;
        }
        if (1_700..2_100).contains(&first.value) {
            return Some((first.value, first.end));
        }
        if !matches!(first.value, 17..=20) || !self.joins(first.end) {
            return None;
        }
        if self.word(first.end) == "oh" {
            let digit = self.digit(first.end + 1)?;
            return Some((first.value * 100 + digit, first.end + 2));
        }
        let (rest, end) = self.small_at(first.end)?;
        (rest >= 10).then_some((first.value * 100 + rest, end))
    }
}

#[cfg(test)]
mod tests {
    use super::write;

    #[test]
    fn writes_a_number_in_digits() {
        for (said, written) in [
            ("I need twenty five chairs.", "I need 25 chairs."),
            ("I need twenty-five chairs.", "I need 25 chairs."),
            (
                "We had one hundred and forty people and three hundred the year before.",
                "We had 140 people and 300 the year before.",
            ),
            ("The answer is forty two.", "The answer is 42."),
            (
                "The museum has its hundred and fiftieth birthday.",
                "The museum has its 150th birthday.",
            ),
            (
                "About hundred and twenty people came.",
                "About 120 people came.",
            ),
            (
                "It takes ninety to a hundred and ten minutes.",
                "It takes 90 to 110 minutes.",
            ),
            (
                "The video is four minutes and thirty eight seconds long.",
                "The video is 4 minutes and 38 seconds long.",
            ),
            (
                "From minus ten to plus five degrees.",
                "From minus 10 to plus 5 degrees.",
            ),
            (
                "Install it on Ubuntu twenty four zero four first.",
                "Install it on Ubuntu 24.04 first.",
            ),
            (
                "It is eight thousand, eight hundred and forty-eight meters high.",
                "It is 8,848 meters high.",
            ),
            (
                "Fourteen million, seven hundred three thousand, six hundred ninety-two.",
                "14,703,692.",
            ),
            ("Fifteen thousand users.", "15,000 users."),
            ("About fifteen hundred of them.", "About 1,500 of them."),
            (
                "We have three billion parameters and twelve layers.",
                "We have 3 billion parameters and 12 layers.",
            ),
            (
                "Seven hundred and eighty six thousand people.",
                "786,000 people.",
            ),
            ("It has two point five million.", "It has 2.5 million."),
            ("About two and a half million.", "About 2.5 million."),
            ("A twenty-five-year-old car.", "A 25-year-old car."),
            ("A ten-minute call.", "A 10-minute call."),
            (
                "It weighs a hundred and ten pounds.",
                "It weighs 110 pounds.",
            ),
            (
                "\"I'm twenty seven, and he's thirty.\"",
                "\"I'm 27, and he's 30.\"",
            ),
        ] {
            assert_eq!(write(said), written, "said: {said:?}");
            assert_eq!(write(written), written, "twice: {said:?}");
        }
    }

    #[test]
    fn writes_money_percent_and_decimals() {
        for (said, written) in [
            (
                "The rate is six and a quarter percent, then two and three quarters percent.",
                "The rate is 6.25%, then 2.75%.",
            ),
            (
                "It costs four hundred and ninety nine dollars.",
                "It costs $499.",
            ),
            (
                "They raised two point five million dollars.",
                "They raised $2.5 million.",
            ),
            ("That's five dollars.", "That's $5."),
            ("It was four dollars and fifty cents.", "It was $4.50."),
            ("Forty two euros and nine more.", "42 euros and nine more."),
            ("Up by fifteen percent.", "Up by 15%."),
            ("Up by nine per cent.", "Up by 9%."),
            (
                "From twelve point four percent to three point one percent.",
                "From 12.4% to 3.1%.",
            ),
            ("Between ten and fifteen percent.", "Between 10 and 15%."),
            ("Pay ten to fifteen dollars.", "Pay $10 to $15."),
            (
                "It is one point eight metres tall.",
                "It is 1.8 metres tall.",
            ),
            ("Use version two point five.", "Use version 2.5."),
            ("Use version two dot four dot one.", "Use version 2.4.1."),
            ("It is six dot.", "It is six dot."),
            ("Use version five.", "Use version 5."),
            (
                "We're on python three point twelve.",
                "We're on python 3.12.",
            ),
        ] {
            assert_eq!(write(said), written, "said: {said:?}");
        }
    }

    #[test]
    fn writes_a_time_a_date_and_a_year() {
        for (said, written) in [
            (
                "Put it in the calendar for nine slash fifteen.",
                "Put it in the calendar for 9/15.",
            ),
            (
                "It is from the second to the ninth of february.",
                "It is from the 2nd to the 9th of February.",
            ),
            (
                "My alarm is set for six oh five, but I sleep.",
                "My alarm is set for 6:05, but I sleep.",
            ),
            (
                "My flight lands at six oh five in the morning.",
                "My flight lands at 6:05 in the morning.",
            ),
            (
                "Come at eight fifteen, a m to call.",
                "Come at 8:15 a.m. to call.",
            ),
            (
                "It closes at nine p. m on weekdays.",
                "It closes at 9 p.m. on weekdays.",
            ),
            (
                "It begins at 7.45 p.m. so test it.",
                "It begins at 7:45 p.m. so test it.",
            ),
            (
                "Compare the numbers for january twenty twenty five with these.",
                "Compare the numbers for January 2025 with these.",
            ),
            ("Let's meet at three thirty.", "Let's meet at 3:30."),
            (
                "It starts at nine fifteen a. m. and ends at ten.",
                "It starts at 9:15 a.m. and ends at 10.",
            ),
            ("Come at five p. m.", "Come at 5 p.m."),
            (
                "The flight is at 6:45 p. m. on Friday.",
                "The flight is at 6:45 p.m. on Friday.",
            ),
            ("From two to four p.m.", "From 2 to 4 p.m."),
            (
                "The deadline is december twenty third.",
                "The deadline is December 23.",
            ),
            (
                "She was born on march fifth, nineteen ninety two.",
                "She was born on March 5, 1992.",
            ),
            (
                "On december twenty third twenty twenty six we ship.",
                "On December 23, 2026 we ship.",
            ),
            (
                "On the twenty first of january, twenty twenty seven.",
                "On the 21st of January, 2027.",
            ),
            (
                "Back in nineteen ninety nine, nobody had it.",
                "Back in 1999, nobody had it.",
            ),
            ("In two thousand and four we met.", "In 2004 we met."),
            ("On april fifth or sixth.", "On April 5 or 6."),
            (
                "The music of the nineteen eighties.",
                "The music of the 1980s.",
            ),
            ("On Tuesday the fourteenth.", "On Tuesday the 14th."),
            ("He came in forty second place.", "He came in 42nd place."),
            ("It's on the twenty third floor.", "It's on the 23rd floor."),
            ("A thirty second timeout.", "A 30-second timeout."),
        ] {
            assert_eq!(write(said), written, "said: {said:?}");
        }
    }

    #[test]
    fn writes_ranges_and_codes() {
        for (said, written) in [
            (
                "Call me on oh two oh, seven nine four six, oh nine five eight.",
                "Call me on 020 7946 0958.",
            ),
            (
                "Call me on oh seven nine one one one two three four five six.",
                "Call me on 07911 123456.",
            ),
            (
                "It pays ninety to a hundred and ten thousand dollars a year.",
                "It pays $90,000 to $110,000 a year.",
            ),
            (
                "Call plus four four, two zero, seven nine four six, zero nine five eight.",
                "Call +44 20 7946 0958.",
            ),
            (
                "Try plus one, two one two, five five five, zero one seven eight, please.",
                "Try +1 212-555-0178, please.",
            ),
            (
                "It is one eight hundred five five five zero one nine nine.",
                "It is 1-800-555-0199.",
            ),
            (
                "Give me ten to fifteen minutes.",
                "Give me 10 to 15 minutes.",
            ),
            (
                "Give me five to fifteen minutes.",
                "Give me 5 to 15 minutes.",
            ),
            (
                "Between twenty and thirty seconds.",
                "Between 20 and 30 seconds.",
            ),
            ("Two to three hundred people.", "200 to 300 people."),
            (
                "Ten to fifteen thousand people.",
                "10 to 15 thousand people.",
            ),
            ("Two to three million people.", "2 to 3 million people."),
            ("The ratio is sixteen by nine.", "The ratio is 16 by 9."),
            ("We are open twenty four seven.", "We are open 24/7."),
            ("It's a fifty fifty chance.", "It's a 50/50 chance."),
            ("Call five five five zero one four two.", "Call 555-0142."),
            (
                "My number is four one five, five five five, two six seven one.",
                "My number is 415-555-2671.",
            ),
            (
                "The end point returns four o' four.",
                "The end point returns 404.",
            ),
            (
                "Order number one two zero four five.",
                "Order number 12045.",
            ),
            ("Room two thousand and four.", "Room 2004."),
        ] {
            assert_eq!(write(said), written, "said: {said:?}");
        }
    }

    #[test]
    fn keeps_what_is_not_a_number_to_write() {
        for text in [
            "The bus has twenty four zero four on it.",
            "Several hundred and fifty more came.",
            "Oh one two three, here we go.",
            "Zero, one, two, three, four, five, six, seven, eight, nine, ten.",
            "The second and the third of them came.",
            "We waited two minutes and left.",
            "I have five a day, one eight hundred meter run.",
            "One of them came at the last second.",
            "It is a one in a million chance.",
            "Give it a second, one two three, done.",
            "I told you a hundred times.",
            "He works nine to five and hates it.",
            "It's ten to nine, hurry up.",
            "It's twenty past eleven.",
            "Call me at half past ten.",
            "Flight one two three four five six seven eight nine ten eleven.",
            "We're having lunch at half twelve.",
            "I have two or three ideas.",
            "Give me five to ten minutes.",
            "We made it at the eleventh hour.",
            "One tenth of it is gone.",
            "We watched Ocean's Eleven.",
            "Thousands of people, hundreds of cars.",
            "We may second that.",
            "On second thoughts, the first one was fine.",
            "At one point five people left.",
            "Add three quarters of a cup.",
            "Two and a half hours later.",
            "Open `room twenty five` and src/twenty/five.",
            "Ten dom jest nowy.",
            "Six cents personnes.",
        ] {
            assert_eq!(write(text), text);
        }
    }
}
