//! The names a person says, found in what Ramble already wrote for them.
//!
//! Ported from `OwnNames.swift`, which is the specification.
//!
//! In Russian speech the recognizer hears a name right and spells it two ways:
//! "iPhone" in one dictation, "айфон" in the next. Once a name has stood in
//! Latin letters in two dictations, that is how this person's Ramble writes it,
//! and [`crate::heard_names`] brings the other spelling to it. Nobody types a
//! list and nobody is asked anything.
//!
//! The names are worked out from the texts in the history and are kept nowhere:
//! a deleted history is a forgotten name.

use crate::cyrillic::{is_not_russian, is_russian_letter};
use crate::heard_names::Hearing;
use std::collections::HashMap;

/// A name heard once may be a slip of the recognizer; twice it is a name.
pub const MINIMUM_TAKES: usize = 2;

/// The names of now: the newest dictations say them.
pub const MAXIMUM_TAKES: usize = 1000;

/// Nobody uses more names than this all the time.
pub const MAXIMUM_NAMES: usize = 100;

/// Below four letters too many words look like a name.
const MINIMUM_LETTERS: usize = 4;

/// How a Russian surname ends in Latin letters. In Russian text it stands in
/// Russian ones: two slips of the recognizer must not turn every "Кузнецов" into
/// "Kuznetsov", and once they did, nothing would ever count against them.
const SURNAMES: [&str; 9] = [
    "ov", "ova", "ev", "eva", "sky", "skiy", "skaya", "enko", "chuk",
];

/// The names in `takes`, the most used first. Newest take first: of two
/// spellings used equally often the newer one is written.
pub fn found<T: AsRef<str>>(takes: &[T]) -> Vec<String> {
    let mut spellings: Vec<Spelling> = Vec::new();
    let mut places: HashMap<String, usize> = HashMap::new();
    let mut small: HashMap<String, Count> = HashMap::new();
    let mut hearing = Hearing::default();

    for (take, text) in takes.iter().take(MAXIMUM_TAKES).enumerate() {
        let text = text.as_ref();
        if !text.chars().any(is_russian_letter) || is_not_russian(text) {
            continue;
        }
        for sentence in sentences(text) {
            let words = words(sentence);
            let russian = words.iter().filter(|word| word.is_russian);
            let ordinary = words
                .iter()
                .filter(|word| word.is_latin && !word.text.contains(is_capital));
            for word in russian.clone() {
                hearing.note(word.text, take);
            }
            // An English sentence spells people's names its own way.
            let count = russian.count();
            if count == 0 || count < ordinary.clone().count() {
                continue;
            }
            for word in ordinary {
                small.entry(word.text.to_string()).or_default().note(take);
            }
            for name in names(sentence, &words) {
                let place = *places.entry(name.to_string()).or_insert_with(|| {
                    spellings.push(Spelling {
                        written: name.to_string(),
                        takes: Count::default(),
                    });
                    spellings.len() - 1
                });
                spellings[place].takes.note(take);
            }
        }
    }

    // "Wi-Fi", "WiFi" and "Wifi" are one name in its most used spelling.
    let mut names: Vec<(String, usize)> = Vec::new();
    let mut known: HashMap<String, usize> = HashMap::new();
    spellings.sort_by_key(|spelling| std::cmp::Reverse(spelling.takes.takes));
    for spelling in spellings {
        let bare = bare(&spelling.written);
        match known.get(&bare) {
            Some(&place) => names[place].1 += spelling.takes.takes,
            None => {
                known.insert(bare, names.len());
                names.push((spelling.written, spelling.takes.takes));
            }
        }
    }
    names.retain(|(name, takes)| {
        *takes >= MINIMUM_TAKES
            && !is_russian_surname(name)
            && small
                .get(&name.to_ascii_lowercase())
                .is_none_or(|small| small.takes < *takes)
    });
    names.sort_by_key(|&(_, takes)| std::cmp::Reverse(takes));
    names.truncate(MAXIMUM_NAMES);
    // Mostly in Russian letters, it belongs there: "Рафаэль" for a person whose
    // recognizer slipped twice. A brand is Latin however it is heard.
    names.retain(|(name, takes)| hearing.takes_with(name) <= *takes);
    names.into_iter().map(|(name, _)| name).collect()
}

fn is_russian_surname(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    SURNAMES.iter().any(|ending| name.ends_with(ending))
}

struct Spelling {
    written: String,
    takes: Count,
}

/// In how many takes something stood. Takes come in order.
#[derive(Default)]
pub(crate) struct Count {
    pub(crate) takes: usize,
    last: Option<usize>,
}

impl Count {
    pub(crate) fn note(&mut self, take: usize) {
        if self.last != Some(take) {
            self.last = Some(take);
            self.takes += 1;
        }
    }
}

struct Word<'a> {
    text: &'a str,
    start: usize,
    is_russian: bool,
    is_latin: bool,
}

/// A sentence ends at a mark with a space behind it, so "Node.js" is inside one.
fn sentences(text: &str) -> impl Iterator<Item = &str> {
    let mut rest = text;
    std::iter::from_fn(move || {
        if rest.is_empty() {
            return None;
        }
        let mut after_mark = false;
        for (at, c) in rest.char_indices() {
            if matches!(c, '\n' | '\u{2029}') || after_mark && c.is_whitespace() {
                let sentence = &rest[..at];
                rest = &rest[at + c.len_utf8()..];
                return Some(sentence);
            }
            after_mark = matches!(c, '.' | '!' | '?' | '…');
        }
        Some(std::mem::take(&mut rest))
    })
}

/// Letters and digits with hyphens inside, as everywhere in the text steps.
fn words(sentence: &str) -> Vec<Word<'_>> {
    let mut found = Vec::new();
    let mut start = None;
    let mut characters = sentence.char_indices().peekable();
    while let Some((at, c)) = characters.next() {
        let next = characters.peek().map(|&(_, next)| next);
        let belongs = c.is_alphanumeric()
            || c == '-' && start.is_some() && next.is_some_and(char::is_alphanumeric);
        if belongs && start.is_none() {
            start = Some(at);
        }
        let end = at + c.len_utf8();
        if let Some(first) = start.filter(|_| !belongs || next.is_none()) {
            start = None;
            let text = &sentence[first..if belongs { end } else { at }];
            found.push(Word {
                text,
                start: first,
                is_russian: text.chars().all(|c| c == '-' || is_russian_letter(c)),
                is_latin: text.chars().all(|c| c == '-' || c.is_ascii_alphabetic()),
            });
        }
    }
    found
}

/// Latin words that stand together, each with a capital: "Maxi Market".
fn names<'a>(sentence: &'a str, words: &[Word<'a>]) -> Vec<&'a str> {
    let mut found = Vec::new();
    let mut at = 0;
    while at < words.len() {
        let first = at;
        at += 1;
        if !words[first].is_latin || !words[first].text.contains(is_capital) {
            continue;
        }
        let mut end = words[first].start + words[first].text.len();
        while at < words.len()
            && words[at].is_latin
            && words[at].text.starts_with(is_capital)
            && &sentence[end..words[at].start] == " "
        {
            end = words[at].start + words[at].text.len();
            at += 1;
        }
        let name = &sentence[words[first].start..end];
        // Every sentence begins with a capital, so there one says nothing.
        let is_told = first > 0 || name[1..].contains(is_capital);
        if is_told && name.bytes().filter(u8::is_ascii_alphabetic).count() >= MINIMUM_LETTERS {
            found.push(name);
        }
    }
    found
}

fn is_capital(c: char) -> bool {
    c.is_ascii_uppercase()
}

fn bare(name: &str) -> String {
    name.chars()
        .filter(char::is_ascii_alphabetic)
        .map(|c| c.to_ascii_lowercase())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::found;
    use crate::{DictationContext, TextPipeline};

    #[test]
    fn a_name_written_in_latin_twice_is_found() {
        let takes = [
            "Мой новый iPhone не видит сеть.",
            "Позвони мне в Telegram, когда iPhone зарядится.",
            "Напиши в Telegram вечером.",
        ];
        assert_eq!(found(&takes), ["iPhone", "Telegram"]);
        assert!(found(&takes[2..]).is_empty());
    }

    #[test]
    fn an_english_sentence_teaches_no_names() {
        let takes = [
            "Привет, Raphael sent the file.",
            "Спасибо, Raphael sent the file.",
        ];
        assert!(found(&takes).is_empty());
    }

    #[test]
    fn a_name_mostly_in_russian_letters_stays_russian() {
        let mut takes = vec!["Рафаэлло придёт."; 3];
        takes.extend(["Письмо от Rafaello пришло.", "Ответь Rafaello сегодня."]);
        assert!(found(&takes).is_empty());
        assert_eq!(found(&takes[1..]), ["Rafaello"]);
    }

    #[test]
    fn own_names_turn_no_other_stage_on() {
        let context = DictationContext {
            own_names: vec!["Bitrise".into()],
            ..Default::default()
        };
        assert!(!context.is_active());
        let pipeline = TextPipeline {
            context,
            ..Default::default()
        };
        assert_eq!(
            pipeline.process("сборка упала в битрайз").text,
            "Сборка упала в Bitrise"
        );
    }
}
