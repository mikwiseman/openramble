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
//! own is compared with that, because what somebody wrote down is better than a
//! guess. It has to be closer than a guess would.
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
/// The same with a number after it: "теле два". Shorter still, "ВК" could be VC
/// as well, so the list of brands has to know the name: "вк vk".
const MINIMUM_BRAND_LETTERS: usize = 4;

/// The most a match may cost, in hundredths, for each letter of the name.
const LIMIT_PER_LETTER: usize = 8;

/// The same for a name whose Russian spelling is known.
const LIMIT_PER_SPELLED_LETTER: usize = 5;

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
    let names = names(replacements, false);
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
            russian_letters(&characters[word.0..word.1]).filter(|letters| is_odd(letters))
        })
        .collect();
    let open = |word: Range| !protected.iter().any(|&range| ranges_overlap(range, word));
    let has_numbers = names.iter().any(|name| name.number.is_some());
    let has_hyphens = characters.contains(&'-');
    if odd.iter().all(Option::is_none) && !has_numbers && !has_hyphens {
        return text.to_string();
    }
    let own = found_names(own_names, replacements);

    let mut result = String::with_capacity(text.len());
    let mut cursor = 0;
    let mut start = 0;
    while start < words.len() {
        let mut matched = false;
        for size in (1..=MAXIMUM_WINDOW.min(words.len() - start)).rev() {
            let last = start + size - 1;
            let mut whole = (words[start].0, words[last].1);
            let numbered = || {
                (has_numbers && open(words[start]) && open(words[last]))
                    .then(|| lookup_numbered(&characters, words[start], words[last], &names))?
            };
            let part = || {
                (has_hyphens && size == 1 && open(words[start]))
                    .then(|| lookup_part(&characters, words[start], &names, &own))?
            };
            let glued = || {
                let letters = odd[start].as_ref().filter(|_| size == 1)?;
                lookup_after_preposition(words[start], letters, &names, &own)
            };
            let mut space = "";
            let found = lookup(start, size, &words, &odd, &characters, &names)
                .or_else(|| lookup(start, size, &words, &odd, &characters, &own))
                .or_else(numbered);
            let written = match found {
                Some(written) => written,
                None => match (part(), glued()) {
                    (Some((range, written)), _) => {
                        whole = range;
                        written
                    }
                    (None, Some((range, written))) => {
                        whole = range;
                        space = " ";
                        written
                    }
                    (None, None) => continue,
                },
            };
            let raw: String = characters[whole.0..whole.1].iter().collect();
            let heard: Vec<String> = words[start..start + size]
                .iter()
                .map(|&(lo, hi)| lowercase(&characters[lo..hi].iter().collect::<String>()))
                .collect();
            if verifier.accepts(&raw, written, &heard, start) {
                result.extend(&characters[cursor..whole.0]);
                result.push_str(space);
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
    /// The number the name ends in: "2" of "Tele2".
    number: Option<&'a str>,
    /// Without a capital it is a word, so only a brand can be meant: "ivi".
    has_capital: bool,
    /// The most a match may cost.
    limit: usize,
}

impl<'a> Name<'a> {
    fn new(written: &'a str) -> Self {
        let letters = written
            .bytes()
            .filter(u8::is_ascii_alphabetic)
            .map(|letter| letter.to_ascii_lowercase())
            .collect();
        let sound = SpokenLatin::new(letters);
        let limit = LIMIT_PER_LETTER * sound.count();
        Self::sounding(written, sound, limit)
    }

    /// `spelling`: how the name is written in small Russian letters.
    fn spelled(written: &'a str, spelling: &[char]) -> Self {
        let sound = SpokenLatin::spelled(spelling);
        let limit = LIMIT_PER_SPELLED_LETTER * sound.count();
        Self::sounding(written, sound, limit)
    }

    fn sounding(written: &'a str, sound: SpokenLatin, limit: usize) -> Self {
        let digits = written.trim_end_matches(|c: char| c.is_ascii_digit()).len();
        Self {
            written,
            sound,
            limit,
            number: Some(&written[digits..]).filter(|number| !number.is_empty()),
            has_capital: written.chars().any(|c| c.is_ascii_uppercase()),
        }
    }

    /// Whether one word without a number may be this name.
    fn is_plain(&self, is_brand: bool) -> bool {
        self.number.is_none()
            && (is_brand || self.has_capital && self.sound.count() >= MINIMUM_LETTERS)
    }

    fn is_heard_in(&self, word: &[char]) -> bool {
        self.sound.cost(word, self.limit).is_some()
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

/// Words the engine may respell before we hear them ("клод" becomes "cloud").
pub(crate) const NAME_SPELLINGS: &str = include_str!(
    "../../../Packages/DictationCore/Sources/DictationCore/Resources/name-spellings.tsv"
);

/// Keep a possible reading for the full sentence to decide (e.g. Клод Моне).
/// Reuse the same eligibility rules for explicit spellings and history as apply.
pub(crate) fn readings_for_spelling(
    replacements: &[DictionaryReplacement],
    own_names: &[String],
) -> Vec<&'static str> {
    static BY_NAME: OnceLock<HashMap<String, &str>> = OnceLock::new();
    let by_name = BY_NAME.get_or_init(|| {
        NAME_SPELLINGS
            .lines()
            .filter_map(|line| line.split_once('\t'))
            .map(|(name, word)| (name.to_lowercase(), word))
            .collect()
    });
    let entries: Vec<_> = replacements
        .iter()
        .filter(|entry| by_name.contains_key(&entry.written.to_lowercase()))
        .cloned()
        .collect();
    let remembered: Vec<_> = own_names
        .iter()
        .filter(|name| by_name.contains_key(&name.to_lowercase()))
        .cloned()
        .collect();
    names(&entries, true)
        .into_iter()
        .chain(found_names(&remembered, replacements))
        .filter_map(|name| {
            let &word = by_name.get(&name.written.to_lowercase())?;
            let letters: Vec<_> = word.chars().collect();
            (is_odd(&letters)
                && name.is_plain(RussianBrands::known().contains(&letters))
                && name.is_heard_in(&letters))
            .then_some(word)
        })
        .collect()
}

/// The Latin names of the dictionary, by the Russian spellings it has for them,
/// or by the way Latin letters are read where it has none.
fn names(replacements: &[DictionaryReplacement], unspelled_only: bool) -> Vec<Name<'_>> {
    let is_cyrillic = |c: char| ('\u{0400}'..='\u{04FF}').contains(&c);
    let mut spellings: HashMap<String, Vec<Vec<char>>> = HashMap::new();
    for entry in replacements
        .iter()
        .filter(|entry| entry.spoken.chars().any(is_cyrillic))
    {
        let known = spellings.entry(entry.written.to_lowercase()).or_default();
        // A supplied spelling already reaches the engine with its own ending policy.
        // One that may only be matched as it stands says nothing about sounds.
        if !unspelled_only && entry.allows_phonetic_matching {
            let spoken: Vec<char> = entry.spoken.chars().filter(|&c| c != ' ').collect();
            known.extend(russian_letters(&spoken));
        }
    }
    let mut seen: HashSet<&str> = HashSet::new();
    let mut found = Vec::new();
    for entry in replacements {
        let written = entry.written.as_str();
        // Letters, and a number only at the end.
        let is_name = written
            .trim_end_matches(|c: char| c.is_ascii_digit())
            .chars()
            .all(|c| c.is_ascii_alphabetic() || c == ' ' || c == '-');
        if !entry.allows_phonetic_matching || !is_name || !seen.insert(written) {
            continue;
        }
        if let Some(spelled) = spellings.get(&written.to_lowercase()) {
            // The number in such a name is spelled in its own ways.
            if !written.ends_with(|c: char| c.is_ascii_digit()) {
                let long = spelled.iter().filter(|word| word.len() >= MINIMUM_LETTERS);
                found.extend(long.map(|word| Name::spelled(written, word)));
            }
            continue;
        }
        let name = Name::new(written);
        if name.sound.count() >= MINIMUM_BRAND_LETTERS
            || RussianBrands::known().contains(&name.sound.letters)
        {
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
    if let Some(&(lo, hi)) = words.get(start + 1).filter(|_| is_brand) {
        if is_a_person(&heard, &characters[lo..hi]) {
            return None;
        }
    }
    if heard.len() < MINIMUM_LETTERS && !is_brand {
        return None;
    }
    nearest(&heard, names, false, |name| name.is_plain(is_brand))
}

/// "Клод Моне" is a painter, and "Жан-Клод" is no machine either, whoever
/// taught Claude.
fn is_a_person(heard: &[char], next: &[char]) -> bool {
    is_claude(heard)
        && [
            "моне",
            "дебюсси",
            "шеннон",
            "шеннона",
            "шеннону",
            "шенноном",
            "шенноне",
            "шаброль",
            "лелуш",
            "лоррен",
            "леви-стросс",
            "леви",
        ]
        .contains(&lowercase(&next.iter().collect::<String>()).as_str())
}

fn is_claude(heard: &[char]) -> bool {
    heard.starts_with(&['к', 'л', 'о', 'д'])
}

/// "Клаудия" is a woman, and "клеют" is what people do with wallpaper. Both
/// sound like Claude in one of its cases.
fn is_never_claude(heard: &[char], name: &Name) -> bool {
    name.sound.letters.iter().copied().eq("claude".chars())
        && (heard.starts_with(&['к', 'л', 'а', 'у', 'д', 'и'])
            || heard.iter().copied().eq("клеют".chars()))
}

/// A name with a number: "теле2", "теле 2", "теле два". `first` and `last` are
/// one word or two beside each other.
fn lookup_numbered<'a>(
    characters: &[char],
    first: Range,
    last: Range,
    names: &[Name<'a>],
) -> Option<&'a str> {
    let word = &characters[first.0..first.1];
    let (letters, number): (&[char], String) = if first == last {
        let digits = word.iter().rev().take_while(|c| c.is_ascii_digit()).count();
        let (letters, digits) = word.split_at(word.len() - digits);
        (letters, digits.iter().collect())
    } else {
        let gap = &characters[first.1..last.0];
        if gap.is_empty() || gap.iter().any(|&c| c != ' ') {
            return None;
        }
        (word, characters[last.0..last.1].iter().collect())
    };
    let number = lowercase(&number);
    let number = NUMBERS
        .iter()
        .position(|&spoken| spoken == number)
        .map_or(number, |value| value.to_string());
    if number.is_empty() || !names.iter().any(|name| name.number == Some(&number)) {
        return None;
    }
    let heard = russian_letters(letters).filter(|letters| is_odd(letters))?;
    nearest(&heard, names, false, |name| {
        name.number == Some(&number)
            && name.has_capital
            && name.sound.count() >= MINIMUM_BRAND_LETTERS
    })
}

/// "ноль", "один"... at the place of their value.
const NUMBERS: [&str; 21] = [
    "ноль",
    "один",
    "два",
    "три",
    "четыре",
    "пять",
    "шесть",
    "семь",
    "восемь",
    "девять",
    "десять",
    "одиннадцать",
    "двенадцать",
    "тринадцать",
    "четырнадцать",
    "пятнадцать",
    "шестнадцать",
    "семнадцать",
    "восемнадцать",
    "девятнадцать",
    "двадцать",
];

/// The part of a word with a hyphen that is a name: "Телеграм-звонок".
fn lookup_part<'a>(
    characters: &[char],
    word: Range,
    names: &[Name<'a>],
    own: &[Name<'a>],
) -> Option<(Range, &'a str)> {
    let mut start = word.0;
    for part in characters[word.0..word.1].split(|&c| c == '-') {
        let range = (start, start + part.len());
        start = range.1 + 1;
        if range == word {
            return None;
        }
        let Some(heard) = russian_letters(part).filter(|letters| is_odd(letters)) else {
            continue;
        };
        let is_brand = RussianBrands::known().contains(&heard);
        if heard.len() < MINIMUM_LETTERS && !is_brand {
            continue;
        }
        let person: String = characters[word.0..word.1].iter().take(4).collect();
        if is_claude(&heard) && lowercase(&person) == "жан-" {
            continue;
        }
        let fits = |name: &Name| name.is_plain(is_brand);
        if let Some(written) =
            nearest(&heard, names, false, fits).or_else(|| nearest(&heard, own, false, fits))
        {
            return Some((range, written));
        }
    }
    None
}

/// The recognizer sometimes joins a name it doesn't know to the word before it:
/// "прорейкаст" for "про Raycast". The other prepositions are how many Russian
/// words begin ("приношенье").
const PREPOSITIONS: [[char; 3]; 2] = [['п', 'р', 'о'], ['д', 'л', 'я']];

/// The name behind a preposition. It has to fit twice as closely as a word that
/// stands alone.
fn lookup_after_preposition<'a>(
    word: Range,
    letters: &[char],
    names: &[Name<'a>],
    own: &[Name<'a>],
) -> Option<(Range, &'a str)> {
    if letters.len() != word.1 - word.0 {
        return None;
    }
    let heard = PREPOSITIONS
        .iter()
        .find_map(|preposition| letters.strip_prefix(preposition))?;
    if heard.len() < MINIMUM_LETTERS || RussianWords::common().contains(heard) {
        return None;
    }
    let fits = |name: &Name| name.is_plain(false);
    let written = nearest(heard, names, true, fits).or_else(|| nearest(heard, own, true, fits))?;
    Some(((word.1 - heard.len(), word.1), written))
}

/// Whether Russian doesn't have this word, or it is a brand.
fn is_odd(letters: &[char]) -> bool {
    RussianBrands::known().contains(letters)
        || letters.len() >= 3 && !RussianWords::common().contains(letters)
}

/// The name that sounds most like `heard`.
fn nearest<'a>(
    heard: &[char],
    names: &[Name<'a>],
    closely: bool,
    fits: impl Fn(&Name) -> bool,
) -> Option<&'a str> {
    let mut best: Option<(usize, &Name<'a>)> = None;
    let mut tied = false;
    for name in names
        .iter()
        .filter(|name| fits(name) && !is_never_claude(heard, name))
    {
        let limit = if closely { name.limit / 2 } else { name.limit };
        let Some(cost) = name.sound.cost(heard, limit) else {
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
                } else if left == right && name.written != current.written {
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

/// The cases of a word in "-а".
const ENDINGS_OF_A: [&str; 7] = ["ой", "ей", "ы", "и", "е", "у", "ю"];

/// The price of a case ending: "в призме" is Prisma, but the bare form is better.
const ENDING_COST: usize = 15;

/// Spelling → how Russian speakers read it. Digraphs come before letters.
const READINGS: [(&str, &[&str]); 71] = [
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
    ("yo", &["йо", "е"]),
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
    /// The letters of the name. As `RussianBrands` lists a short one: "vk".
    letters: Vec<char>,
    /// What may be read at each letter, worked out once for the whole text.
    options: Vec<Vec<Reading>>,
    /// The price of each letter when it was not heard.
    silent: Vec<usize>,
    ends_in_a: bool,
}

impl SpokenLatin {
    /// `latin`: a name in small Latin letters.
    fn new(latin: Vec<u8>) -> Self {
        Self {
            letters: latin.iter().map(|&letter| letter.into()).collect(),
            options: (0..latin.len()).map(|at| readings(&latin, at)).collect(),
            silent: (0..latin.len()).map(|at| silent(&latin, at)).collect(),
            ends_in_a: latin.last() == Some(&b'a'),
        }
    }

    /// `spelling`: a name in small Russian letters, which are read as they stand.
    fn spelled(spelling: &[char]) -> Self {
        let letters = sounding(spelling);
        let read = |&letter: &char| {
            vec![Reading {
                length: 1,
                russian: vec![vec![letter]],
            }]
        };
        Self {
            options: letters.iter().map(read).collect(),
            silent: (0..letters.len()).map(|at| added(&letters, at)).collect(),
            ends_in_a: letters.last() == Some(&'а'),
            letters,
        }
    }

    fn count(&self) -> usize {
        self.letters.len()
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
        // A name in "-a" changes its last letter: "йота", "йоту", "йотой".
        if self.ends_in_a && limit >= ENDING_COST {
            let whole = in_first_case(heard, 3)
                .filter_map(|bare| self.distance(&bare, limit - ENDING_COST))
                .min()
                .map(|bare| bare + ENDING_COST);
            best = [best, whole].into_iter().flatten().min();
        }
        best
    }

    fn distance(&self, heard: &[char], limit: usize) -> Option<usize> {
        let word = sounding(heard);
        let count = self.count();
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
                let price = here + self.silent[row];
                relax(&mut table, (row + 1) * width + column, price);
                for option in &self.options[row] {
                    for reading in &option.russian {
                        if column + reading.len() > word.len() {
                            continue;
                        }
                        let start = if row == 0 && column == 0 {
                            wrong_start(reading[0], word[0])
                        } else {
                            0
                        };
                        let price = reading
                            .iter()
                            .zip(&word[column..])
                            .fold(here + start, |sum, (&one, &other)| {
                                sum + difference(one, other)
                            });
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
}

/// The soft and hard signs have no sound of their own.
fn sounding(word: &[char]) -> Vec<char> {
    let is_heard = |letter: &char| !matches!(letter, 'ь' | 'ъ');
    word.iter().copied().filter(is_heard).collect()
}

/// The price of a Latin letter that was not heard.
fn silent(latin: &[u8], index: usize) -> usize {
    let letter = latin[index];
    if index > 0 && latin[index - 1] == letter {
        return 0;
    }
    if letter == b'e' && index == latin.len() - 1 {
        return 0;
    }
    if b"aeiouyh".contains(&letter) {
        50
    } else {
        100
    }
}

/// A name that begins with another voice is another word: "кредл" is not
/// Gradle. Inside a word the voice is often misheard.
fn wrong_start(one: char, other: char) -> usize {
    let voices = [
        ('б', 'п'),
        ('в', 'ф'),
        ('г', 'к'),
        ('д', 'т'),
        ('ж', 'ш'),
        ('з', 'с'),
    ];
    if voices.contains(&(one.min(other), one.max(other))) {
        40
    } else {
        0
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
    stem(word, ending, 4)
}

/// "йоту" and "йотой" as "йота", when so many letters are left before the "а".
fn in_first_case(word: &[char], shortest: usize) -> impl Iterator<Item = Vec<char>> + '_ {
    ENDINGS_OF_A
        .iter()
        .filter_map(move |ending| stem(word, ending, shortest))
        .map(|stem| [stem, &['а']].concat())
}

fn stem<'a>(word: &'a [char], ending: &str, shortest: usize) -> Option<&'a [char]> {
    let length = ending.chars().count();
    let left = word
        .len()
        .checked_sub(length)
        .filter(|&left| left >= shortest)?;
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

/// Whether a word is an ordinary one of English or Russian, so that it most
/// likely is what was said and not a name written the way it was heard.
/// `word`: in small letters, without accents.
pub fn is_ordinary(word: &str) -> bool {
    let letters: Vec<char> = word.chars().collect();
    match letters[..] {
        _ if letters.len() < 3 => true,
        _ if word.is_ascii() => RussianWords::english().has(&letters),
        _ if letters.iter().all(|letter| ('а'..='я').contains(letter)) => {
            RussianWords::common().contains(&letters)
        }
        _ => false,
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
            Self::read(include_bytes!(
                "../../../Packages/DictationCore/Sources/DictationCore/Resources/ru-words.bloom"
            ))
        })
    }

    /// The same for the most common English words, without their stems.
    fn english() -> &'static Self {
        static WORDS: OnceLock<RussianWords> = OnceLock::new();
        WORDS.get_or_init(|| {
            Self::read(include_bytes!(
                "../../../Packages/DictationCore/Sources/DictationCore/Resources/en-search-words.bloom"
            ))
        })
    }

    fn read(file: &'static [u8]) -> Self {
        assert!(file.starts_with(b"RUW1"), "a list of words is damaged");
        let size = u32::from_le_bytes([file[5], file[6], file[7], file[8]]);
        Self {
            bits: &file[9..],
            size: u64::from(size),
            probes: u64::from(file[4]),
        }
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

/// Whether `word` is an exact ordinary Russian word (excluding known brands).
pub(crate) fn is_ordinary_russian_exact(word: &str) -> bool {
    let letters: Vec<char> = word
        .to_lowercase()
        .chars()
        .map(|c| if c == '\u{0451}' { '\u{0435}' } else { c })
        .collect();
    if letters.len() < 3
        || !letters
            .iter()
            .all(|c| ('\u{0430}'..='\u{044F}').contains(c))
    {
        return false;
    }
    !RussianBrands::known().contains(&letters) && RussianWords::common().has(&letters)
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
            // "теслу" is "тесла". "убери" is not "убера", which is a case itself.
            || in_first_case(letters, Self::SHORTEST_STEM - 1)
                .any(|word| has(&word) && !has(&word[..word.len() - 1]))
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
    fn a_number_at_the_end_is_heard_as_a_digit_or_a_word() {
        let names = ["Tele2", "Windows 11", "iPhone"];
        for (text, expected) in [
            ("У меня теле два, не ловит.", "У меня Tele2, не ловит."),
            ("Теле 2 и Теле2.", "Tele2 и Tele2."),
            ("Стоит виндоус одиннадцать.", "Стоит Windows 11."),
            ("Теле, два раза.", "Теле, два раза."),
            ("Теле три не бывает.", "Теле три не бывает."),
        ] {
            assert_eq!(spell(&names, text), expected);
        }
    }

    #[test]
    fn a_short_brand_is_written_the_way_it_was_taught() {
        let text = "Напиши в ВК или включи иви, а не ивы.";
        assert_eq!(
            spell(&["VK", "ivi"], text),
            "Напиши в VK или включи ivi, а не ивы."
        );
        assert_eq!(spell(&["Raycast"], text), text);
        // Read letter by letter these sound the same, and nobody means them.
        assert_eq!(spell(&["VC", "WC", "Ivy"], text), text);
    }

    #[test]
    fn a_name_in_a_is_heard_in_every_case() {
        assert_eq!(
            spell(
                &["Yota", "Toyota", "Tesla"],
                "Отключи йоту, в тойоте и под теслой."
            ),
            "Отключи Yota, в Toyota и под Tesla."
        );
    }

    #[test]
    fn a_name_is_heard_beside_a_hyphen() {
        assert_eq!(
            spell(
                &["Telegram", "Yandex"],
                "Телеграм-звонок, Яндекс-поиск, по-русски."
            ),
            "Telegram-звонок, Yandex-поиск, по-русски."
        );
    }

    #[test]
    fn a_taught_russian_spelling_catches_the_others() {
        let entry = |spoken: &str, written: &str| DictionaryReplacement::new("", spoken, written);
        let dictionary = [
            entry("Raycast", "Raycast"),
            entry("райкаст", "Raycast"),
            entry("молти", "Molti"),
            entry("свифт лай", "SwiftLie"),
        ];
        for (text, expected) in [
            ("Открой рейкост.", "Открой Raycast."),
            ("Почини сборку моллти.", "Почини сборку Molti."),
            ("Сатира Свифта смешная.", "Сатира Свифта смешная."),
        ] {
            assert_eq!(apply(&dictionary, &[], text, &[]), expected);
        }
        // Taught to count only as it stands.
        let mut strict = entry("молти", "Molti");
        strict.allows_phonetic_matching = false;
        assert_eq!(apply(&[strict], &[], "моллти", &[]), "моллти");
    }

    #[test]
    fn a_name_glued_to_its_preposition_is_heard() {
        assert_eq!(
            spell(&["Raycast"], "Прорейкаст пока ни слова."),
            "Про Raycast пока ни слова."
        );
        let text = "Приношенье, пронизан и продрейф.";
        assert_eq!(spell(&["Notion", "Raycast", "Drive"], text), text);
    }

    #[test]
    fn another_word_or_person_is_not_the_name() {
        for (name, text) in [
            ("Gradle", "Он взял кредл."),
            ("Zendesk", "Купи флешку Сандиск."),
            ("Claude", "Клод Моне писал пруды."),
            ("Claude", "Включи фильм с Жан-Клодом."),
            ("Claude", "Клаудия и Клаудию, обои клеют."),
        ] {
            assert_eq!(spell(&[name], text), text);
        }
        assert_eq!(spell(&["Claudia"], "Клаудия дома."), "Claudia дома.");
        assert_eq!(spell(&["Gradle"], "Сборка в градле."), "Сборка в Gradle.");
        assert_eq!(spell(&["Claude"], "Спроси у клода."), "Спроси у Claude.");
    }

    #[test]
    fn a_word_and_a_short_name_are_not_names() {
        assert_eq!(spell(&["rollback"], "Сделай роллбэк."), "Сделай роллбэк.");
        assert_eq!(spell(&["Miro"], "Доска в мыро."), "Доска в мыро.");
    }
}
