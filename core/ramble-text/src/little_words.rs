//! The same exact-match and learning checks as LittleWords.swift.
//! Use character offsets throughout, including for mixed-script phrases.
use std::collections::HashSet;
use std::sync::LazyLock;

static LISTED: LazyLock<HashSet<&str>> = LazyLock::new(|| {
    include_str!("../../../Packages/DictationCore/Sources/DictationCore/Resources/little-words.txt")
        .lines()
        .collect()
});

fn fold(word: &str) -> String {
    word.to_lowercase().replace('ё', "е").replace('’', "'")
}

pub(crate) fn little(word: &str) -> bool {
    let word = word.trim();
    !word.is_empty()
        && ((word.chars().count() <= 2 && word.chars().all(char::is_alphabetic))
            || LISTED.contains(fold(word).as_str()))
}

/// A phrase may be a learned correction padded with unchanged neighbours.
/// Only changed slots require grammatical evidence in the new sentence.
pub(crate) fn guarded_positions(spoken: &str, written: &str) -> Vec<usize> {
    if little(spoken) {
        return vec![0];
    }
    if !spoken.contains(char::is_whitespace) {
        return vec![];
    }
    let before: Vec<_> = spoken.split_whitespace().collect();
    let after: Vec<_> = written.split_whitespace().collect();
    if before.len() == after.len() {
        let context = before.iter().zip(&after).any(|(a, b)| a == b);
        return (0..before.len())
            .filter(|&i| {
                before[i] != after[i]
                    && (context || after[i].chars().skip(1).any(char::is_uppercase))
                    && little(before[i])
            })
            .collect();
    }
    if after.len() > before.len() {
        let i = before
            .iter()
            .zip(&after)
            .take_while(|(a, b)| a == b)
            .count();
        if i < before.len() && little(before[i]) && after.ends_with(&before[i + 1..]) {
            return vec![i];
        }
    }
    vec![]
}

pub(crate) fn allows_phrase(
    positions: &[usize],
    written: &str,
    text: &[char],
    start: usize,
    end: usize,
) -> bool {
    if positions.is_empty() {
        return true;
    }
    let mut cursor = start;
    let mut index = 0;
    for &position in positions {
        loop {
            while cursor < end && text[cursor].is_whitespace() {
                cursor += 1;
            }
            if cursor == end {
                return false;
            }
            let word = cursor;
            while cursor < end && !text[cursor].is_whitespace() {
                cursor += 1;
            }
            index += 1;
            if index == position + 1 {
                if !allows_match(text, word, cursor, written) {
                    return false;
                }
                break;
            }
        }
    }
    true
}

fn neighbor(text: &[char], edge: usize, before: bool) -> String {
    let mut i = edge;
    if before {
        while i > 0 && matches!(text[i - 1], ' ' | '\t') {
            i -= 1;
        }
        if i == edge {
            return String::new();
        }
        let end = i;
        while i > 0 && text[i - 1].is_alphanumeric() {
            i -= 1;
        }
        fold(&text[i..end].iter().collect::<String>())
    } else {
        while i < text.len() && matches!(text[i], ' ' | '\t') {
            i += 1;
        }
        if i == edge {
            return String::new();
        }
        let start = i;
        while i < text.len() && text[i].is_alphanumeric() {
            i += 1;
        }
        fold(&text[start..i].iter().collect::<String>())
    }
}

pub(crate) fn allows_match(text: &[char], start: usize, end: usize, written: &str) -> bool {
    if (start > 0 && "'’-/.".contains(text[start - 1]))
        || (end < text.len() && "'’-/".contains(text[end]))
        || (text.get(end) == Some(&'.') && text.get(end + 1).is_some_and(|c| c.is_alphanumeric()))
    {
        return false;
    }
    let key = fold(&text[start..end].iter().collect::<String>());
    let prev = neighbor(text, start, true);
    let next = neighbor(text, end, false);
    if prev == key {
        return false;
    }
    let pair = !LISTED.contains(key.as_str()) && key.chars().count() == 2;
    let cyrillic = |s: &str| !s.is_empty() && s.chars().all(|c| ('а'..='я').contains(&c));
    if pair
        && (written.is_empty()
            || (!key.contains(|c: char| "aeiouyаеиоуыэюя".contains(c))
                && text[..start]
                    .iter()
                    .chain(&text[end..])
                    .all(|c| c.is_whitespace()))
            || (key.chars().all(|c| c.is_ascii_lowercase())
                && cyrillic(&prev)
                && (next.is_empty() || cyrillic(&next))))
    {
        return true;
    }
    if ENGLISH_DETERMINERS.contains(&prev.as_str())
        && (pair || ENGLISH_TARGETS.contains(&key.as_str()))
    {
        if key == "i" && (next == "in" || ENGLISH_FIRST_PERSON_VERBS.contains(&next.as_str())) {
            return false;
        }
        if key == "it" && ENGLISH_THIRD_PERSON_VERBS.contains(&next.as_str()) {
            return false;
        }
        return true;
    }
    if ENGLISH_CROSS_SCRIPT.contains(&key.as_str()) && cyrillic(&prev) && cyrillic(&next) {
        return true;
    }
    RUSSIAN_PREPOSITIONS.contains(&key.as_str())
        && (RUSSIAN_OBLIQUE.contains(&prev.as_str())
            || (next.is_empty() && RUSSIAN_NEUTER.contains(&prev.as_str())))
}

const ENGLISH_DETERMINERS: &[&str] = &[
    "a", "an", "every", "its", "my", "our", "the", "their", "your",
];

const ENGLISH_TARGETS: &[&str] = &[
    "he", "him", "i", "it", "me", "or", "she", "them", "they", "us", "we", "you",
];

const ENGLISH_CROSS_SCRIPT: &[&str] = &["i", "it", "us"];

const ENGLISH_FIRST_PERSON_VERBS: &[&str] = &[
    "am", "believe", "can", "could", "did", "do", "feel", "got", "had", "have", "hope", "know",
    "like", "love", "made", "may", "mean", "might", "must", "need", "said", "see", "shall",
    "should", "think", "want", "was", "went", "will", "wish", "would",
];

const ENGLISH_THIRD_PERSON_VERBS: &[&str] = &[
    "can", "could", "did", "does", "got", "had", "has", "is", "looks", "makes", "may", "might",
    "must", "needs", "runs", "seems", "should", "was", "will", "works", "would",
];

const RUSSIAN_PREPOSITIONS: &[&str] = &[
    "без",
    "в",
    "для",
    "за",
    "из",
    "к",
    "на",
    "над",
    "от",
    "по",
    "под",
    "при",
    "про",
    "с",
    "у",
    "через",
];

const RUSSIAN_OBLIQUE: &[&str] = &[
    "вашего",
    "вашем",
    "вашему",
    "вашим",
    "локального",
    "моего",
    "моем",
    "моему",
    "моим",
    "нашего",
    "нашем",
    "нашему",
    "нашим",
    "нового",
    "новом",
    "новому",
    "новым",
    "облачного",
    "отечественного",
    "планового",
    "российского",
    "свободного",
    "своего",
    "своем",
    "своему",
];

const RUSSIAN_NEUTER: &[&str] = &[
    "ваше",
    "локальное",
    "мое",
    "наше",
    "новое",
    "облачное",
    "отечественное",
    "плановое",
    "российское",
    "свое",
];
