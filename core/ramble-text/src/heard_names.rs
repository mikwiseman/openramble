//! A taught Latin name that the recognizer wrote in Russian letters.
//!
//! Ported from `HeardNames.swift`, which is the specification.
//!
//! A person teaches "Raycast" and says it inside a Russian sentence. The model
//! has never seen the word, so it writes what it heard: "рейкост". The two are
//! compared as sound: how a Russian speaker reads the Latin letters, against
//! the letters the model wrote, with a price for every difference. A name is
//! written only when the whole word fits closely.
//!
//! Two things keep ordinary Russian safe: only a word Russian does not have is
//! ever touched ([`RussianWords`]), and an entry with a Russian spelling of its
//! own is left out, because what somebody wrote down is better than a guess.
//! A brand is no such word, however often it is said: "яндекс" is Yandex for a
//! person who taught Yandex ([`RussianBrands`]).

use crate::context_gate::AcousticVerifier;
use crate::dictionary::DictionaryReplacement;
use crate::letters::lowercase;
use crate::name_spelling::{ranges_overlap, word_ranges, Range};
use crate::own_names::Count;
use crate::span::ProtectedSpan;
use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

/// Below five letters too many short words sound alike.
const MINIMUM_LETTERS: usize = 5;

/// A brand is known by its spelling, so a shorter name can be told: "озон".
const MINIMUM_BRAND_LETTERS: usize = 4;

/// The most a match may cost, in hundredths, for each letter of the name.
const LIMIT_PER_LETTER: usize = 8;

/// A name may come out as two words ("код мэджик"); three are speech.
const MAXIMUM_WINDOW: usize = 2;

pub fn apply(
    replacements: &[DictionaryReplacement],
    own_names: &[String],
    text: &str,
    spans: &[ProtectedSpan],
) -> String {
    let mut verifier = AcousticVerifier::new(&[], None, Default::default());
    apply_with_verifier(replacements, own_names, text, spans, &mut verifier)
}

/// `own_names`: what [`crate::own_names`] found. A taught name comes first.
pub(crate) fn apply_with_verifier(
    replacements: &[DictionaryReplacement],
    own_names: &[String],
    text: &str,
    spans: &[ProtectedSpan],
    verifier: &mut AcousticVerifier<'_>,
) -> String {
    if text.is_empty() {
        return text.to_string();
    }
    let names = names(replacements);
    // The list of ordinary words is Russian, so another language that uses
    // these letters would look like nothing but unknown words.
    if names.is_empty() && own_names.is_empty() || crate::cyrillic::is_not_russian(text) {
        return text.to_string();
    }

    let characters: Vec<char> = text.chars().collect();
    let protected: Vec<Range> = spans
        .iter()
        .filter(|span| span.end <= characters.len())
        .map(|span| (span.start, span.end))
        .collect();
    let words = word_ranges(&characters);
    // The few words worth a look: Russian letters, not protected, unknown.
    let odd: Vec<Option<Vec<char>>> = words
        .iter()
        .map(|&word| {
            if protected.iter().any(|&range| ranges_overlap(range, word)) {
                return None;
            }
            russian_letters(&characters[word.0..word.1]).filter(|letters| {
                letters.len() >= 3
                    && (!RussianWords::common().contains(letters)
                        || RussianBrands::known().contains(letters))
            })
        })
        .collect();
    if odd.iter().all(Option::is_none) {
        return text.to_string();
    }
    let own = found_names(own_names, replacements);

    let mut result = String::with_capacity(text.len());
    let mut cursor = 0;
    let mut start = 0;
    while start < words.len() {
        let mut matched = false;
        for size in (1..=MAXIMUM_WINDOW.min(words.len() - start)).rev() {
            let Some(written) = lookup(start, size, &words, &odd, &characters, &names)
                .or_else(|| lookup(start, size, &words, &odd, &characters, &own))
            else {
                continue;
            };
            let whole = (words[start].0, words[start + size - 1].1);
            let raw: String = characters[whole.0..whole.1].iter().collect();
            let heard: Vec<String> = words[start..start + size]
                .iter()
                .map(|&(lo, hi)| lowercase(&characters[lo..hi].iter().collect::<String>()))
                .collect();
            if verifier.accepts(&raw, written, &heard, start) {
                result.extend(&characters[cursor..whole.0]);
                result.push_str(written);
                cursor = whole.1;
                start += size;
                matched = true;
                break;
            }
        }
        if !matched {
            start += 1;
        }
    }
    result.extend(&characters[cursor..]);
    result
}

struct Name<'a> {
    written: &'a str,
    sound: SpokenLatin,
}

impl<'a> Name<'a> {
    fn new(written: &'a str) -> Self {
        let letters = written
            .bytes()
            .filter(u8::is_ascii_alphabetic)
            .map(|letter| letter.to_ascii_lowercase())
            .collect();
        Self {
            written,
            sound: SpokenLatin::new(letters),
        }
    }

    fn limit(&self) -> usize {
        LIMIT_PER_LETTER * self.sound.count()
    }

    fn is_heard_in(&self, word: &[char]) -> bool {
        self.sound.cost(word, self.limit()).is_some()
    }
}

/// The Russian words that may be a name in Russian letters, and in how many
/// takes each stood. A brand is none of them: it is Latin however it is heard.
#[derive(Default)]
pub(crate) struct Hearing {
    odd: HashMap<Vec<char>, Count>,
}

impl Hearing {
    pub(crate) fn note(&mut self, word: &str, take: usize) {
        let characters: Vec<char> = word.chars().collect();
        let Some(letters) = russian_letters(&characters) else {
            return;
        };
        if let Some(count) = self.odd.get_mut(&letters) {
            count.note(take);
        } else if letters.len() >= MINIMUM_LETTERS
            && !RussianWords::common().contains(&letters)
            && !RussianBrands::known().contains(&letters)
        {
            self.odd.entry(letters).or_default().note(take);
        }
    }

    /// In how many takes `name` stood in Russian letters.
    pub(crate) fn takes_with(&self, name: &str) -> usize {
        let name = Name::new(name);
        self.odd
            .iter()
            .filter(|(heard, _)| name.is_heard_in(heard))
            .map(|(_, count)| count.takes)
            .sum()
    }
}

/// Latin names without a Russian spelling anywhere in the dictionary.
fn names(replacements: &[DictionaryReplacement]) -> Vec<Name<'_>> {
    let is_cyrillic = |c: char| ('\u{0400}'..='\u{04FF}').contains(&c);
    let spelled: HashSet<String> = replacements
        .iter()
        .filter(|entry| entry.spoken.chars().any(is_cyrillic))
        .map(|entry| entry.written.to_lowercase())
        .collect();
    let mut seen: HashSet<&str> = HashSet::new();
    let mut found = Vec::new();
    for entry in replacements {
        let written = entry.written.as_str();
        let is_name = written.chars().any(|c| c.is_ascii_uppercase())
            && written
                .chars()
                .all(|c| c.is_ascii_alphabetic() || c == ' ' || c == '-');
        if !entry.allows_phonetic_matching
            || !is_name
            || spelled.contains(&written.to_lowercase())
            || !seen.insert(written)
        {
            continue;
        }
        let name = Name::new(written);
        if name.sound.count() >= MINIMUM_BRAND_LETTERS {
            found.push(name);
        }
    }
    found
}

/// The person's own names that the dictionary says nothing about.
fn found_names<'a>(
    own_names: &'a [String],
    replacements: &[DictionaryReplacement],
) -> Vec<Name<'a>> {
    if own_names.is_empty() {
        return Vec::new();
    }
    let taught: HashSet<String> = replacements
        .iter()
        .flat_map(|entry| [entry.spoken.to_lowercase(), entry.written.to_lowercase()])
        .collect();
    // Whoever taught "Битрайз" wants it in Russian letters.
    let russian: Vec<Vec<char>> = replacements
        .iter()
        .filter_map(|entry| russian_letters(&entry.written.chars().collect::<Vec<char>>()))
        .collect();
    own_names
        .iter()
        .filter(|name| !taught.contains(&name.to_lowercase()))
        .map(|name| Name::new(name))
        .filter(|name| russian.iter().all(|word| !name.is_heard_in(word)))
        .collect()
}

/// A word in small Russian letters with "ё" as "е", or nothing for any other.
fn russian_letters(word: &[char]) -> Option<Vec<char>> {
    let mut letters = Vec::with_capacity(word.len());
    for &character in word {
        if character == '-' {
            continue;
        }
        let mut small = character.to_lowercase();
        let letter = match (small.next(), small.next()) {
            (Some('ё'), None) => 'е',
            (Some(letter), None) if ('а'..='я').contains(&letter) => letter,
            _ => return None,
        };
        letters.push(letter);
    }
    Some(letters)
}

fn lookup<'a>(
    start: usize,
    size: usize,
    words: &[Range],
    odd: &[Option<Vec<char>>],
    characters: &[char],
    names: &[Name<'a>],
) -> Option<&'a str> {
    let mut heard: Vec<char> = Vec::new();
    for position in start..start + size {
        let letters = odd[position].as_ref()?;
        if position > start {
            let gap = &characters[words[position - 1].1..words[position].0];
            if gap.is_empty() || gap.iter().any(|&c| c != ' ') {
                return None;
            }
        }
        heard.extend(letters);
    }
    let is_brand = size == 1 && RussianBrands::known().contains(&heard);
    if heard.len() < MINIMUM_LETTERS && !is_brand {
        return None;
    }

    let mut best: Option<(usize, &Name<'a>)> = None;
    let mut tied = false;
    for name in names {
        if name.sound.count() < MINIMUM_LETTERS && !is_brand {
            continue;
        }
        let Some(cost) = name.sound.cost(&heard, name.limit()) else {
            continue;
        };
        // The nearer name wins, judged for each letter; two equally near are a
        // guess, and a guess is not written.
        match best {
            None => best = Some((cost, name)),
            Some((other, current)) => {
                let left = cost * current.sound.count();
                let right = other * name.sound.count();
                if left < right {
                    best = Some((cost, name));
                    tied = false;
                } else if left == right {
                    tied = true;
                }
            }
        }
    }
    best.filter(|_| !tied).map(|(_, name)| name.written)
}

/// Every Russian case ending, longest first, as in [`crate::phonetic`].
const ENDINGS: [&str; 19] = [
    "ами", "ями", "ой", "ей", "ом", "ем", "ов", "ев", "ам", "ям", "ах", "ях", "а", "е", "и", "ы",
    "у", "ю", "я",
];

/// The price of a case ending: "в призме" is Prisma, but the bare form is better.
const ENDING_COST: usize = 15;

/// Spelling → how Russian speakers read it. Digraphs come before letters.
const READINGS: [(&str, &[&str]); 70] = [
    ("tion", &["шн", "шен"]),
    ("sion", &["жн", "шн"]),
    ("ture", &["чер"]),
    ("ough", &["о"]),
    ("augh", &["о"]),
    ("eigh", &["ей"]),
    ("igh", &["ай"]),
    ("sch", &["ш", "ск"]),
    ("tch", &["ч"]),
    ("dge", &["дж"]),
    ("chr", &["хр", "кр"]),
    ("ck", &["к"]),
    ("ch", &["ч", "к"]),
    ("sh", &["ш"]),
    ("ph", &["ф"]),
    ("th", &["т", "с", "з"]),
    ("wh", &["в", "у"]),
    ("gh", &["г"]),
    ("qu", &["кв", "к"]),
    ("kn", &["н", "кн"]),
    ("wr", &["р"]),
    ("ee", &["и"]),
    ("ea", &["и", "е"]),
    ("oo", &["у"]),
    ("ou", &["ау", "у"]),
    ("ow", &["оу", "ау"]),
    ("oa", &["о", "оу"]),
    ("ai", &["ай", "ей"]),
    ("ay", &["ей", "ай"]),
    ("ei", &["ей", "ай"]),
    ("ey", &["и", "ей"]),
    ("oi", &["ой"]),
    ("oy", &["ой"]),
    ("au", &["ау", "о"]),
    ("aw", &["о"]),
    ("ew", &["ью", "ю"]),
    ("eu", &["еу", "ю"]),
    ("ie", &["и", "ие"]),
    ("ue", &["ю", "у"]),
    ("ia", &["ия", "иа"]),
    ("io", &["ио"]),
    ("ya", &["я"]),
    ("yu", &["ю"]),
    ("zz", &["ц", "з"]),
    ("a", &["а", "е", "ей"]),
    ("b", &["б"]),
    ("c", &["к"]),
    ("d", &["д"]),
    ("e", &["е", "и"]),
    ("f", &["ф"]),
    ("g", &["г"]),
    ("h", &["х"]),
    ("i", &["и", "ай"]),
    ("j", &["дж"]),
    ("k", &["к"]),
    ("l", &["л"]),
    ("m", &["м"]),
    ("n", &["н"]),
    ("o", &["о"]),
    ("p", &["п"]),
    ("q", &["к"]),
    ("r", &["р"]),
    ("s", &["с", "з"]),
    ("t", &["т"]),
    ("u", &["у", "ю", "а"]),
    ("v", &["в"]),
    ("w", &["в", "у"]),
    ("x", &["кс"]),
    ("y", &["и", "ай"]),
    ("z", &["з"]),
];

/// "c" and "g" before e, i, y.
const SOFT_C: [&str; 2] = ["с", "ц"];
const SOFT_G: [&str; 2] = ["дж", "г"];

struct Reading {
    length: usize,
    russian: Vec<Vec<char>>,
}

/// How far a Russian spelling is from the way a Latin name is read aloud.
struct SpokenLatin {
    latin: Vec<u8>,
    /// What may be read at each letter, worked out once for the whole text.
    options: Vec<Vec<Reading>>,
}

impl SpokenLatin {
    /// `latin`: a name in small Latin letters.
    fn new(latin: Vec<u8>) -> Self {
        let options = (0..latin.len()).map(|at| readings(&latin, at)).collect();
        Self { latin, options }
    }

    fn count(&self) -> usize {
        self.latin.len()
    }

    /// The cheapest reading of the name as `heard`, with or without a case
    /// ending, or nothing when it costs more than `limit`.
    fn cost(&self, heard: &[char], limit: usize) -> Option<usize> {
        let mut best = self.distance(heard, limit);
        for ending in ENDINGS {
            let Some(stem) = without_ending(heard, ending) else {
                continue;
            };
            let Some(left) = limit.checked_sub(ENDING_COST) else {
                continue;
            };
            if let Some(bare) = self.distance(stem, left) {
                let cost = bare + ENDING_COST;
                best = Some(best.map_or(cost, |known| known.min(cost)));
            }
        }
        best
    }

    fn distance(&self, heard: &[char], limit: usize) -> Option<usize> {
        // The soft and hard signs have no sound of their own.
        let word: Vec<char> = heard
            .iter()
            .copied()
            .filter(|c| !matches!(c, 'ь' | 'ъ'))
            .collect();
        let count = self.latin.len();
        if count.abs_diff(word.len()) > (count / 2).max(3) {
            return None;
        }
        let width = word.len() + 1;
        let mut table = vec![usize::MAX; (count + 1) * width];
        table[0] = 0;
        let relax = |table: &mut Vec<usize>, index: usize, price: usize| {
            if price < table[index] {
                table[index] = price;
            }
        };

        for row in 0..=count {
            for column in 0..=word.len() {
                let here = table[row * width + column];
                if here > limit {
                    continue;
                }
                if column < word.len() {
                    let price = here + added(&word, column);
                    relax(&mut table, row * width + column + 1, price);
                }
                if row == count {
                    continue;
                }
                let price = here + self.silent(row);
                relax(&mut table, (row + 1) * width + column, price);
                for option in &self.options[row] {
                    for reading in &option.russian {
                        if column + reading.len() > word.len() {
                            continue;
                        }
                        let price = reading
                            .iter()
                            .zip(&word[column..])
                            .fold(here, |sum, (&one, &other)| sum + difference(one, other));
                        relax(
                            &mut table,
                            (row + option.length) * width + column + reading.len(),
                            price,
                        );
                    }
                }
            }
        }
        table.last().copied().filter(|&total| total <= limit)
    }

    /// The price of a Latin letter that was not heard.
    fn silent(&self, index: usize) -> usize {
        let letter = self.latin[index];
        if index > 0 && self.latin[index - 1] == letter {
            return 0;
        }
        if letter == b'e' && index == self.latin.len() - 1 {
            return 0;
        }
        if b"aeiouyh".contains(&letter) {
            50
        } else {
            100
        }
    }
}

fn readings(latin: &[u8], at: usize) -> Vec<Reading> {
    READINGS
        .iter()
        .filter(|(spelling, _)| latin[at..].starts_with(spelling.as_bytes()))
        .map(|(spelling, spoken)| {
            let mut russian: Vec<&str> = spoken.to_vec();
            if spelling.len() == 1 {
                let letter = latin[at];
                let soft = latin.get(at + 1).is_some_and(|next| b"eiy".contains(next));
                if letter == b'c' && soft {
                    russian = SOFT_C.to_vec();
                }
                if letter == b'g' && soft {
                    russian = SOFT_G.to_vec();
                }
                // A vowel before consonants and an e: "Bitrise", "Codex".
                let long: &[&str] = match letter {
                    b'i' => &["ай"],
                    b'o' => &["оу"],
                    b'u' => &["ю", "а"],
                    _ => &[],
                };
                let consonants = latin[at + 1..]
                    .iter()
                    .take_while(|c| !b"aeiouhqwxy".contains(c))
                    .count();
                if consonants > 0 && latin.get(at + 1 + consonants) == Some(&b'e') {
                    russian.extend(long);
                }
            }
            Reading {
                length: spelling.len(),
                russian: russian.iter().map(|text| text.chars().collect()).collect(),
            }
        })
        .collect()
}

/// The word without this ending, when four letters or more are left.
fn without_ending<'a>(word: &'a [char], ending: &str) -> Option<&'a [char]> {
    let length = ending.chars().count();
    let left = word.len().checked_sub(length).filter(|&left| left >= 4)?;
    word[left..]
        .iter()
        .copied()
        .eq(ending.chars())
        .then(|| &word[..left])
}

fn is_vowel(letter: char) -> bool {
    "аоуэыиеюя".contains(letter)
}

/// The price of a Russian letter nothing in the name accounts for.
fn added(word: &[char], index: usize) -> usize {
    if index > 0 && word[index] == word[index - 1] {
        return 0;
    }
    if is_vowel(word[index]) || word[index] == 'й' {
        50
    } else {
        100
    }
}

/// Letters that sound alike, with the price of writing one for the other.
fn difference(one: char, other: char) -> usize {
    if one == other {
        return 0;
    }
    match (one.min(other), one.max(other)) {
        ('г', 'х')
        | ('к', 'х')
        | ('с', 'ц')
        | ('з', 'ц')
        | ('ж', 'ш')
        | ('и', 'й')
        | ('в', 'у')
        | ('ч', 'ш')
        | ('м', 'н') => 30,
        ('б', 'п')
        | ('в', 'ф')
        | ('г', 'к')
        | ('д', 'т')
        | ('з', 'с')
        | ('а', 'э')
        | ('а', 'е') => 20,
        ('е', 'и')
        | ('е', 'э')
        | ('е', 'ы')
        | ('и', 'э')
        | ('и', 'ы')
        | ('ы', 'э')
        | ('а', 'о')
        | ('у', 'ю')
        | ('а', 'я') => 10,
        _ if is_vowel(one) && is_vowel(other) => 40,
        _ => 120,
    }
}

/// Which Russian words are ordinary, as a set too small to hold them.
///
/// A Bloom filter over the stems of every word that open Russian speech corpora
/// use at least twice. It can call a rare word ordinary (about one in a
/// hundred), which leaves a name as it was heard; it never calls an ordinary
/// word rare. The Mac reads the same file; `scripts/build_ru_words.py` makes it.
struct RussianWords {
    bits: &'static [u8],
    size: u64,
    probes: u64,
}

impl RussianWords {
    fn common() -> &'static Self {
        static WORDS: OnceLock<RussianWords> = OnceLock::new();
        WORDS.get_or_init(|| {
            const FILE: &[u8] = include_bytes!(
                "../../../Packages/DictationCore/Sources/DictationCore/Resources/ru-words.bloom"
            );
            assert!(FILE.starts_with(b"RUW1"), "ru-words.bloom is damaged");
            let size = u32::from_le_bytes([FILE[5], FILE[6], FILE[7], FILE[8]]);
            Self {
                bits: &FILE[9..],
                size: u64::from(size),
                probes: u64::from(FILE[4]),
            }
        })
    }

    /// `letters`: a word in small Russian letters, "ё" already "е".
    fn contains(&self, letters: &[char]) -> bool {
        self.has(letters)
            || ["й", "ь"]
                .iter()
                .chain(&ENDINGS)
                .filter_map(|ending| without_ending(letters, ending))
                .any(|stem| self.has(stem))
    }

    fn has(&self, stem: &[char]) -> bool {
        let mut hash: u64 = 0xCBF2_9CE4_8422_2325;
        for letter in stem {
            for byte in letter.encode_utf8(&mut [0; 4]).bytes() {
                hash = (hash ^ u64::from(byte)).wrapping_mul(0x100_0000_01B3);
            }
        }
        let first = hash & 0xFFFF_FFFF;
        let step = (hash >> 32) | 1;
        (0..self.probes).all(|probe| {
            let place = (first + probe * step) % self.size;
            self.bits[(place >> 3) as usize] & (1 << (place & 7)) != 0
        })
    }
}

/// Brands that Russians write in their own letters, "яндекс" and "самсунг".
///
/// Speech holds them as often as ordinary words, so [`RussianWords`] knows them
/// and would keep a taught name out. The Mac reads the same `ru-brands.txt`.
struct RussianBrands {
    forms: HashSet<&'static str>,
}

impl RussianBrands {
    /// A shorter stem would make "убери" a case of "убер".
    const SHORTEST_STEM: usize = 5;

    fn known() -> &'static Self {
        static BRANDS: OnceLock<RussianBrands> = OnceLock::new();
        BRANDS.get_or_init(|| Self {
            forms: include_str!(
                "../../../Packages/DictationCore/Sources/DictationCore/Resources/ru-brands.txt"
            )
            .lines()
            .filter(|line| !line.starts_with('#'))
            .flat_map(str::split_whitespace)
            .collect(),
        })
    }

    /// `letters`: a word in small Russian letters, "ё" already "е".
    fn contains(&self, letters: &[char]) -> bool {
        let has = |letters: &[char]| {
            self.forms
                .contains(letters.iter().collect::<String>().as_str())
        };
        has(letters)
            || ENDINGS
                .iter()
                .filter_map(|ending| without_ending(letters, ending))
                .any(|stem| stem.len() >= Self::SHORTEST_STEM && has(stem))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spell(names: &[&str], text: &str) -> String {
        let dictionary: Vec<_> = names
            .iter()
            .map(|name| DictionaryReplacement::new("", *name, *name))
            .collect();
        apply(&dictionary, &[], text, &crate::span::detect(text))
    }

    #[test]
    fn a_taught_name_is_written_the_way_it_was_taught() {
        for (name, heard) in [
            ("Raycast", "рейкост"),
            ("Mixpanel", "микспоннел"),
            ("Granola", "Грэнола"),
            ("Framer", "фреймер"),
            ("Intercom", "Интеркэм"),
            ("Zendesk", "Зендыск"),
            ("Bitrise", "Битрайз"),
            ("Bernstein", "Борнстайн"),
            ("Kowalski", "Кауолски"),
        ] {
            let text = format!("Проверь это: {heard} сегодня утром.");
            let expected = format!("Проверь это: {name} сегодня утром.");
            assert_eq!(spell(&[name], &text), expected);
        }
    }

    #[test]
    fn an_ordinary_russian_word_is_never_touched() {
        for (name, text) in [
            ("Segment", "Все события идут в сегмент."),
            ("Alisa", "Алиса придёт завтра."),
            ("Prisma", "Через призму опыта."),
            ("Granola", "Гранада, петергоф и ковалевской."),
            ("Python", "Це питання для нього і для неї."),
        ] {
            assert_eq!(spell(&[name], text), text);
        }
    }

    #[test]
    fn a_brand_becomes_the_name_that_was_taught() {
        let names = [
            "Yandex",
            "Samsung",
            "Avito",
            "Ozon",
            "Uber",
            "iPhone",
            "Wildberries",
        ];
        for (text, expected) in [
            ("Яндекс не открывается.", "Yandex не открывается."),
            (
                "Оплати в яндексе и на авито.",
                "Оплати в Yandex и на Avito.",
            ),
            ("Озон привёз самсунг.", "Ozon привёз Samsung."),
            ("Закажи на озоне или в убере.", "Закажи на Ozon или в Uber."),
            (
                "Мой айфон видит вайлдберриз.",
                "Мой iPhone видит Wildberries.",
            ),
        ] {
            assert_eq!(spell(&names, text), expected);
        }
    }

    #[test]
    fn a_brand_nobody_taught_stays() {
        let text = "Яндекс и озон привезли айфон.";
        assert_eq!(spell(&["Bitrise", "Framer"], text), text);
    }

    #[test]
    fn a_word_beside_a_brand_stays() {
        let names = [
            "Uber", "Chrome", "Codex", "Familia", "Ozon", "UKassa", "Rust",
        ];
        let text = "Убери это, кроме кодекса. Фамилия в указе, рост в зоне.";
        assert_eq!(spell(&names, text), text);
    }

    #[test]
    fn a_case_ending_is_heard_through() {
        assert_eq!(
            spell(&["Raycast"], "Открой в рейкасте."),
            "Открой в Raycast."
        );
    }

    #[test]
    fn a_word_and_a_short_name_are_not_names() {
        assert_eq!(spell(&["rollback"], "Сделай роллбэк."), "Сделай роллбэк.");
        assert_eq!(spell(&["Miro"], "Доска в мыро."), "Доска в мыро.");
    }
}
