//! Writes ё back where a Russian word is never spelled without it.
//!
//! Ported from `YoRestoration.swift`, which is the specification. The
//! recognizer's vocabulary has no ё, so it writes "еще", "ее", "идет",
//! "пришел". This stage puts ё back only in words where е would be a
//! misspelling, from the "safe" dictionary of eyo-kernel (Denis Seleznev, MIT;
//! the same `yo-safe.txt` the Mac reads, see `YO-ATTRIBUTION.md`). A word that
//! is another word with е ("все" and "всё") is not in that list and stays. A
//! capitalised entry is a name and changes only a capitalised word; the case of
//! each letter is kept. A word that already has a ё, a word the person taught
//! (in any of its case forms), text in backticks, a path or a link, and
//! Ukrainian or Bulgarian text (`cyrillic`) stay as they are.

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

use crate::letters::lowercase;
use crate::written::Pieces;

const SAFE: &str =
    include_str!("../../../Packages/DictationCore/Sources/DictationCore/Resources/yo-safe.txt");

/// Write ё back in every word of `text` that is never spelled without it.
pub fn restore(text: &str, taught: &HashSet<String>) -> String {
    if !text.contains(['е', 'Е']) || crate::cyrillic::is_not_russian(text) {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    let mut changed = false;
    for piece in pieces.items.iter_mut().filter(|piece| !piece.locked) {
        let restored = restore_words(&piece.text, taught);
        if restored != piece.text {
            piece.text = restored;
            changed = true;
        }
    }
    if changed {
        pieces.rendered()
    } else {
        text.to_string()
    }
}

/// "вы" to one person, in all its forms.
const YOU: [&str; 16] = [
    "вы",
    "вас",
    "вам",
    "вами",
    "ваш",
    "ваша",
    "ваше",
    "ваши",
    "вашего",
    "вашей",
    "вашем",
    "вашему",
    "вашим",
    "вашими",
    "ваших",
    "вашу",
];

/// `text` with a capital on every "вы", for a person who writes it so
/// themselves (`WritingHabits.swift`, which is the specification). A word
/// joined to another by a hyphen ("по-вашему") stays, and so does text in
/// backticks, a path or a link, and text that is not Russian.
pub fn with_large_you(text: &str) -> String {
    if crate::cyrillic::is_not_russian(text) {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    for piece in pieces.items.iter_mut().filter(|piece| !piece.locked) {
        let mut characters: Vec<char> = piece.text.chars().collect();
        // A letter with a combining mark after it is no plain letter.
        let is_letter: Vec<bool> = (0..characters.len())
            .map(|at| {
                is_cyrillic_letter(characters[at])
                    && !characters
                        .get(at + 1)
                        .copied()
                        .is_some_and(is_combining_mark)
            })
            .collect();
        let mut start = 0;
        while start < characters.len() {
            if !is_letter[start] {
                start += 1;
                continue;
            }
            let length = is_letter[start..].iter().take_while(|&&is| is).count();
            let end = start + length;
            let is_joined =
                (start > 0 && characters[start - 1] == '-') || characters.get(end) == Some(&'-');
            let word: String = characters[start..end].iter().collect();
            if !is_joined && characters[start] == 'в' && YOU.contains(&word.to_lowercase().as_str())
            {
                characters[start] = 'В';
            }
            start = end;
        }
        piece.text = characters.into_iter().collect();
    }
    pieces.rendered()
}

/// The words of the person's dictionary entries, in lower case with е for ё:
/// what they taught is written the way they taught it.
pub fn taught_words<'a>(written: impl IntoIterator<Item = &'a str>) -> HashSet<String> {
    let mut words = HashSet::new();
    for text in written {
        for word in text.split(|c: char| !is_cyrillic_letter(c)) {
            if !word.is_empty() {
                words.insert(fold(&word.to_lowercase()));
            }
        }
    }
    words
}

fn is_cyrillic_letter(c: char) -> bool {
    ('\u{0410}'..='\u{044F}').contains(&c) || c == '\u{0401}' || c == '\u{0451}'
}

fn is_combining_mark(c: char) -> bool {
    ('\u{0300}'..='\u{036F}').contains(&c)
}

pub(crate) fn fold(text: &str) -> String {
    text.chars()
        .map(|c| match c {
            'ё' => 'е',
            'Ё' => 'Е',
            other => other,
        })
        .collect()
}

/// Every run of Cyrillic letters in `piece`, each looked up on its own, so
/// "клено-желтые" and "(поделенное" are read as words. A letter with a
/// combining mark after it is one character on the Mac and not a plain
/// letter, so it ends a word here too.
fn restore_words(piece: &str, taught: &HashSet<String>) -> String {
    let mut result = String::new();
    let mut word = String::new();
    let mut characters = piece.chars().peekable();
    while let Some(c) = characters.next() {
        let marked = characters.peek().copied().is_some_and(is_combining_mark);
        if is_cyrillic_letter(c) && !marked {
            word.push(c);
        } else {
            result.push_str(&restore_word(&word, taught));
            word.clear();
            result.push(c);
        }
    }
    result.push_str(&restore_word(&word, taught));
    result
}

/// A taught word, or one with up to three more letters after a taught word of
/// four letters or more: "Семенову" after "Семенов".
fn is_taught(lower: &str, taught: &HashSet<String>) -> bool {
    if taught.is_empty() {
        return false;
    }
    if taught.contains(lower) {
        return true;
    }
    let characters: Vec<char> = lower.chars().collect();
    (1..=3).any(|extra| {
        characters.len() >= extra + 4
            && taught.contains(
                &characters[..characters.len() - extra]
                    .iter()
                    .collect::<String>(),
            )
    })
}

fn restore_word(word: &str, taught: &HashSet<String>) -> String {
    let lower = lowercase(word);
    if !lower.contains('е') || lower.contains('ё') || is_taught(&lower, taught) {
        return word.to_string();
    }
    let Some((form, capitalised)) = table().form_of(&lower) else {
        return word.to_string();
    };
    if capitalised && !word.chars().next().is_some_and(char::is_uppercase) {
        return word.to_string();
    }
    if form.chars().count() != word.chars().count() {
        return word.to_string();
    }
    word.chars()
        .zip(form.chars())
        .map(|(c, target)| match target {
            'ё' | 'Ё' if c == 'Е' => 'Ё',
            'ё' | 'Ё' => 'ё',
            _ => c,
        })
        .collect()
}

/// The dictionary as it is written, one line a word family: "пришёл(|ся)",
/// "Семён(|е|ов|ом|у|ы)", "ещё". Lines are found by their stem in lower case
/// with е for ё, and read only when a word starts with that stem.
struct Table {
    lines: HashMap<String, Vec<&'static str>>,
}

fn table() -> &'static Table {
    static TABLE: OnceLock<Table> = OnceLock::new();
    TABLE.get_or_init(|| Table::new(SAFE))
}

impl Table {
    fn new(text: &'static str) -> Self {
        let mut lines: HashMap<String, Vec<&'static str>> = HashMap::new();
        for raw in text.lines() {
            let line = raw.split('#').next().unwrap_or_default().trim();
            if line.is_empty() || line.starts_with('_') {
                continue;
            }
            let stem = line.split('(').next().unwrap_or_default();
            lines
                .entry(fold(&stem.to_lowercase()))
                .or_default()
                .push(line);
        }
        Self { lines }
    }

    /// The word spelled with ё, and whether the entry is a name.
    fn form_of(&self, lower: &str) -> Option<(String, bool)> {
        let characters: Vec<char> = lower.chars().collect();
        for split in (1..=characters.len()).rev() {
            let stem_key: String = characters[..split].iter().collect();
            let Some(candidates) = self.lines.get(&stem_key) else {
                continue;
            };
            let ending: String = characters[split..].iter().collect();
            for line in candidates {
                let (stem, endings) = match line.split_once('(') {
                    Some((stem, rest)) => (stem, rest.strip_suffix(')').unwrap_or(rest)),
                    None => (*line, ""),
                };
                for candidate in endings.split('|') {
                    if fold(&candidate.to_lowercase()) == ending {
                        let capitalised = stem.chars().next().is_some_and(char::is_uppercase);
                        return Some((format!("{stem}{candidate}"), capitalised));
                    }
                }
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::{restore, taught_words, with_large_you};
    use std::collections::HashSet;

    /// The same cases as `YoRestorationTests.swift`.
    #[test]
    fn writes_yo_where_e_is_always_a_misspelling() {
        let none = HashSet::new();
        for (input, expected) in [
            (
                "Он пришел с зеленым чемоданом.",
                "Он пришёл с зелёным чемоданом.",
            ),
            ("Ее отчет готов.", "Её отчёт готов."),
            ("Нас ждет теплый прием.", "Нас ждёт тёплый приём."),
            ("Березы и клены желтые.", "Берёзы и клёны жёлтые."),
            ("Мы живем в Орле.", "Мы живём в Орле."),
            ("Ежик шел по лесу", "Ёжик шёл по лесу"),
            ("ЕЩЕ РАЗ", "ЕЩЁ РАЗ"),
            ("Артем придет завтра.", "Артём придёт завтра."),
            ("темно-зеленый (поделенное", "темно-зелёный (поделённое"),
        ] {
            assert_eq!(restore(input, &none), expected, "{input}");
            assert_eq!(restore(expected, &none), expected, "idempotent: {input}");
        }
    }

    #[test]
    fn keeps_what_is_not_safe() {
        let none = HashSet::new();
        for text in [
            "Все ещё идёт дождь.",
            "небо, все, берет",
            "артем придёт",
            "Напиши `еще` в коде.",
            "Hello world",
            "Можемо зустрітися в середу о третій?",
            "Това е черен котел.",
        ] {
            assert_eq!(restore(text, &none), text);
        }
        assert_eq!(restore("Все еще идет дождь.", &none), "Все ещё идёт дождь.");
    }

    #[test]
    fn keeps_a_taught_word() {
        let taught = taught_words(["Семенов"]);
        assert_eq!(
            restore("Позвони Семенову еще раз", &taught),
            "Позвони Семенову ещё раз"
        );
        assert_eq!(
            restore("Позвони Семенову еще раз", &HashSet::new()),
            "Позвони Семёнову ещё раз"
        );
    }

    #[test]
    fn writes_a_large_you_only_where_it_is_a_word() {
        for (input, expected) in [
            (
                "Если вы не против, я напишу вам.",
                "Если Вы не против, я напишу Вам.",
            ),
            ("(ваш отчёт) ВЫ, вы", "(Ваш отчёт) ВЫ, Вы"),
            (
                "Сделаем по-вашему, вы-то знаете.",
                "Сделаем по-вашему, вы-то знаете.",
            ),
            ("Напиши `вам` в выставке.", "Напиши `вам` в выставке."),
            ("Hello you", "Hello you"),
        ] {
            assert_eq!(with_large_you(input), expected);
            assert_eq!(with_large_you(expected), expected, "idempotent: {input}");
        }
    }
}
