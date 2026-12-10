//! Built-in offline AI & developer term pack (`dev-pack.tsv`) and English phonetic key.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/DevTermPack.swift`.
//! Pure data and functions — no I/O at runtime (embedded via `include_str!`).

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

use crate::phonetic;

const PACK_TSV: &str =
    include_str!("../../../Packages/DictationCore/Sources/DictationCore/Resources/dev-pack.tsv");

/// A single entry from the built-in AI and developer term pack (`dev-pack.tsv`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TermPackEntry {
    pub written: String,
    pub cluster: String,
    pub boost_eligible: bool,
    pub colliding: bool,
    pub inflects_ru: bool,
    pub en_spoken: Vec<String>,
    pub ru_spoken: Vec<String>,
    pub keywords: Vec<String>,
}

fn number_word(digits: &str) -> Option<&'static str> {
    match digits {
        "0" => Some("zero"),
        "1" => Some("one"),
        "2" => Some("two"),
        "3" => Some("three"),
        "4" => Some("four"),
        "5" => Some("five"),
        "6" => Some("six"),
        "7" => Some("seven"),
        "8" => Some("eight"),
        "9" => Some("nine"),
        "10" => Some("ten"),
        "11" => Some("eleven"),
        "12" => Some("twelve"),
        "13" => Some("thirteen"),
        "14" => Some("fourteen"),
        "15" => Some("fifteen"),
        "16" => Some("sixteen"),
        "17" => Some("seventeen"),
        "18" => Some("eighteen"),
        "19" => Some("nineteen"),
        "20" => Some("twenty"),
        _ => None,
    }
}

/// English phonetic near-miss key for offline ASR candidate retrieval.
///
/// Maps English sound-alike spellings (`"Quen"`, `"Kwen"`, `"Quinn"`, `"Gwen"`,
/// `"Queen"` -> `"KWN"`; `"codecs"`, `"Codex"` -> `"KDKS"`; `"cloud"`, `"clawed"`,
/// `"Claude"` -> `"KLD"`) to one consonant skeleton so candidates can be proposed
/// and verified through the context gate without touching ordinary speech.
pub mod english_phonetic {
    use super::number_word;

    fn is_vowel(c: char) -> bool {
        matches!(c, 'a' | 'e' | 'i' | 'o' | 'u' | 'y')
    }

    /// Compact ASCII letters/digits with small numbers (0..=20) expanded to words.
    pub fn compacted(text: &str) -> String {
        let mut result = String::with_capacity(text.len());
        let mut digits = String::new();
        let flush_digits = |result: &mut String, digits: &mut String| {
            if digits.is_empty() {
                return;
            }
            if let Some(word) = number_word(digits) {
                result.push_str(word);
            } else {
                result.push_str(digits);
            }
            digits.clear();
        };
        for ch in text.chars() {
            if ch.is_ascii_digit() {
                digits.push(ch);
                continue;
            }
            flush_digits(&mut result, &mut digits);
            if ch.is_ascii_alphabetic() {
                result.push(ch.to_ascii_lowercase());
            }
        }
        flush_digits(&mut result, &mut digits);
        result
    }

    /// Phonetic skeleton of an ASCII English word or short phrase.
    pub fn key(text: &str) -> String {
        let letters: Vec<char> = compacted(text).chars().collect();
        if letters.is_empty() {
            return String::new();
        }

        let mut out: Vec<char> = Vec::with_capacity(letters.len());
        let push = |out: &mut Vec<char>, ch: char| {
            if out.last() != Some(&ch) {
                out.push(ch);
            }
        };

        let mut i = 0;
        let n = letters.len();
        if is_vowel(letters[0]) {
            out.push('A');
        }

        // Silent English word-initial consonant pairs.
        if n >= 2 {
            let (p0, p1) = (letters[0], letters[1]);
            if (p0 == 'k' && p1 == 'n')
                || (p0 == 'g' && p1 == 'n')
                || (p0 == 'p' && p1 == 'n')
                || (p0 == 'w' && p1 == 'r')
                || (p0 == 'p' && p1 == 's')
            {
                i = 1;
            }
        }

        while i < n {
            let c = letters[i];
            let next = letters.get(i + 1).copied();
            let next2 = letters.get(i + 2).copied();

            if is_vowel(c) {
                if next == Some('w') && matches!(c, 'a' | 'e' | 'o') {
                    i += 2;
                } else {
                    i += 1;
                }
                continue;
            }

            // Labiovelar cluster: Qwen / Quen / Kwen / Quinn / Queen / Gwen -> KW
            if matches!(c, 'q' | 'k' | 'g') && matches!(next, Some('u') | Some('w')) {
                push(&mut out, 'K');
                push(&mut out, 'W');
                i += 2;
                continue;
            }
            if c == 'q' {
                push(&mut out, 'K');
                i += 1;
                continue;
            }
            if c == 'p' && next == Some('h') {
                push(&mut out, 'F');
                i += 2;
                continue;
            }
            if c == 'g' && next == Some('h') {
                if i == 0 || next2.is_some_and(is_vowel) {
                    push(&mut out, 'G');
                }
                i += 2;
                continue;
            }
            if c == 't' && next == Some('c') && next2 == Some('h') {
                push(&mut out, 'X');
                i += 3;
                continue;
            }
            if matches!(c, 's' | 'c') && next == Some('h') {
                push(&mut out, 'X');
                i += 2;
                continue;
            }
            if c == 't' && next == Some('h') {
                push(&mut out, 'T');
                i += 2;
                continue;
            }
            if c == 'c' && next == Some('k') {
                push(&mut out, 'K');
                i += 2;
                continue;
            }
            if c == 'x' {
                push(&mut out, 'K');
                push(&mut out, 'S');
                i += 1;
                continue;
            }
            if c == 'c' {
                if matches!(next, Some('e') | Some('i') | Some('y')) {
                    push(&mut out, 'S');
                } else {
                    push(&mut out, 'K');
                }
                i += 1;
                continue;
            }
            if c == 'z' {
                push(&mut out, 'S');
                i += 1;
                continue;
            }
            if c == 'h' {
                if i == 0 {
                    push(&mut out, 'H');
                }
                i += 1;
                continue;
            }
            if c.is_ascii_lowercase() {
                push(&mut out, c.to_ascii_uppercase());
            } else if c.is_ascii_digit() {
                push(&mut out, c);
            }
            i += 1;
        }

        out.into_iter().collect()
    }

    /// Levenshtein edit distance between two short strings.
    pub fn edit_distance(lhs: &str, rhs: &str) -> usize {
        let a: Vec<char> = lhs.chars().collect();
        let b: Vec<char> = rhs.chars().collect();
        if a.is_empty() {
            return b.len();
        }
        if b.is_empty() {
            return a.len();
        }
        let mut prev: Vec<usize> = (0..=b.len()).collect();
        let mut curr = vec![0usize; b.len() + 1];
        for i in 1..=a.len() {
            curr[0] = i;
            for j in 1..=b.len() {
                let cost = usize::from(a[i - 1] != b[j - 1]);
                curr[j] = (prev[j] + 1).min(curr[j - 1] + 1).min(prev[j - 1] + cost);
            }
            std::mem::swap(&mut prev, &mut curr);
        }
        prev[b.len()]
    }
}

/// Built-in offline AI & developer term pack loaded from `dev-pack.tsv`.
pub struct DevTermPack {
    pub entries: Vec<TermPackEntry>,
    pub cluster_keywords: HashMap<String, HashSet<String>>,
    pub common_words: HashSet<String>,
    pub acoustic_boost_terms: Vec<String>,

    pub(crate) by_written_lower: HashMap<String, usize>,
    pub(crate) by_exact_en: HashMap<String, usize>,
    pub(crate) by_squeezed: HashMap<String, usize>,
    pub(crate) by_en_phonetic: HashMap<String, Vec<usize>>,
    pub(crate) by_exact_ru: HashMap<String, usize>,
    pub(crate) by_ru_phonetic: HashMap<String, usize>,
    pub(crate) by_ru_phonetic_inflected: HashMap<String, usize>,
    pub(crate) anchor_lower: HashMap<String, String>,
    pub(crate) capitalized_anchor: HashMap<String, String>,
}

impl DevTermPack {
    /// Singleton parsed once from the embedded `dev-pack.tsv`.
    pub fn shared() -> &'static DevTermPack {
        static SHARED: OnceLock<DevTermPack> = OnceLock::new();
        SHARED.get_or_init(|| DevTermPack::from_tsv(PACK_TSV))
    }

    pub fn from_tsv(tsv: &str) -> Self {
        let mut entries: Vec<TermPackEntry> = Vec::new();
        let mut cluster_keywords: HashMap<String, HashSet<String>> = HashMap::new();
        let mut common_words: HashSet<String> = HashSet::new();

        for line in tsv.lines() {
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let cols: Vec<&str> = line.split('\t').collect();
            if cols[0] == "@cluster" && cols.len() >= 3 {
                let set = cluster_keywords.entry(cols[1].to_string()).or_default();
                for kw in cols[2].split(',') {
                    let kw = kw.trim();
                    if !kw.is_empty() {
                        set.insert(kw.to_string());
                    }
                }
                continue;
            }
            if cols[0] == "@common" && cols.len() >= 2 {
                for word in cols[1].split(',') {
                    let word = word.trim();
                    if !word.is_empty() {
                        common_words.insert(word.to_string());
                    }
                }
                continue;
            }
            if cols.len() < 2 {
                continue;
            }
            let written = cols[0].to_string();
            let cluster = cols[1].to_string();
            let flags = cols.get(2).copied().unwrap_or("");
            let en_col = cols.get(3).copied().unwrap_or("");
            let ru_col = cols.get(4).copied().unwrap_or("");
            let kw_col = cols.get(5).copied().unwrap_or("");

            let split_pipe = |s: &str| -> Vec<String> {
                if s.is_empty() {
                    Vec::new()
                } else {
                    s.split('|').map(ToString::to_string).collect()
                }
            };

            entries.push(TermPackEntry {
                written,
                cluster,
                boost_eligible: flags.contains('B'),
                colliding: flags.contains('C'),
                inflects_ru: flags.contains('I'),
                en_spoken: split_pipe(en_col),
                ru_spoken: split_pipe(ru_col),
                keywords: split_pipe(kw_col),
            });
        }

        let acoustic_boost_terms: Vec<String> = entries
            .iter()
            .filter(|e| e.boost_eligible && !e.colliding)
            .map(|e| e.written.clone())
            .collect();

        let mut by_written_lower: HashMap<String, usize> = HashMap::new();
        let mut by_exact_en: HashMap<String, usize> = HashMap::new();
        let mut ambiguous_en: HashSet<String> = HashSet::new();
        let mut by_squeezed: HashMap<String, usize> = HashMap::new();
        let mut ambiguous_squeezed: HashSet<String> = HashSet::new();
        let mut by_en_phonetic: HashMap<String, Vec<usize>> = HashMap::new();
        let mut by_exact_ru: HashMap<String, usize> = HashMap::new();
        let mut ambiguous_ru: HashSet<String> = HashSet::new();
        let mut by_ru_phonetic: HashMap<String, usize> = HashMap::new();
        let mut ambiguous_ru_phon: HashSet<String> = HashSet::new();
        let mut by_ru_phonetic_inflected: HashMap<String, usize> = HashMap::new();
        let mut ambiguous_ru_phon_infl: HashSet<String> = HashSet::new();
        let mut anchor_lower: HashMap<String, String> = HashMap::new();
        let mut capitalized_anchor: HashMap<String, String> = HashMap::new();

        for (idx, entry) in entries.iter().enumerate() {
            let low = entry.written.to_lowercase();
            by_written_lower.entry(low.clone()).or_insert(idx);

            if !entry.colliding && !common_words.contains(&low) {
                anchor_lower.insert(low.clone(), entry.cluster.clone());
            }
            if entry.written.chars().any(|c| c.is_ascii_uppercase()) {
                capitalized_anchor.insert(entry.written.clone(), entry.cluster.clone());
            }

            // Index written form + explicit English spoken forms.
            let mut en_forms: Vec<String> = Vec::with_capacity(1 + entry.en_spoken.len());
            en_forms.push(low);
            en_forms.extend(entry.en_spoken.iter().cloned());
            for form in en_forms {
                if let Some(&existing) = by_exact_en.get(&form) {
                    if existing != idx && entries[existing].written.to_lowercase() != form {
                        ambiguous_en.insert(form);
                    }
                } else {
                    by_exact_en.insert(form, idx);
                }
            }

            if Self::is_squeezable_name(&entry.written) {
                let sq = english_phonetic::compacted(&entry.written);
                if !sq.is_empty() {
                    if let Some(&existing) = by_squeezed.get(&sq) {
                        if existing != idx {
                            ambiguous_squeezed.insert(sq.clone());
                        }
                    } else {
                        by_squeezed.insert(sq.clone(), idx);
                    }
                }
                if entry.boost_eligible || !entry.keywords.is_empty() {
                    let pk = english_phonetic::key(&entry.written);
                    if pk.chars().count() >= 3 && sq.chars().count() >= 4 {
                        by_en_phonetic.entry(pk).or_default().push(idx);
                    }
                }
            }

            let curated = entry.boost_eligible || !entry.keywords.is_empty();
            for ru in &entry.ru_spoken {
                let ru_low = ru.to_lowercase();
                if let Some(&existing) = by_exact_ru.get(&ru_low) {
                    if existing != idx {
                        ambiguous_ru.insert(ru_low.clone());
                    }
                } else {
                    by_exact_ru.insert(ru_low.clone(), idx);
                }
                if curated && !entry.colliding && !common_words.contains(&ru_low) {
                    anchor_lower
                        .entry(ru_low.clone())
                        .or_insert_with(|| entry.cluster.clone());
                }
                if curated {
                    let compacted_ru: String =
                        ru_low.chars().filter(|&c| c != ' ' && c != '-').collect();
                    if compacted_ru.chars().count() >= phonetic::MINIMUM_LETTERS
                        && compacted_ru
                            .chars()
                            .all(|c| (0x0400..=0x04FF).contains(&(c as u32)))
                    {
                        let pk = phonetic::key::of(&compacted_ru);
                        if let Some(&existing) = by_ru_phonetic.get(&pk) {
                            if existing != idx {
                                ambiguous_ru_phon.insert(pk.clone());
                            }
                        } else {
                            by_ru_phonetic.insert(pk.clone(), idx);
                        }
                        if entry.inflects_ru {
                            if let Some(&existing) = by_ru_phonetic_inflected.get(&pk) {
                                if existing != idx {
                                    ambiguous_ru_phon_infl.insert(pk);
                                }
                            } else {
                                by_ru_phonetic_inflected.insert(pk, idx);
                            }
                        }
                    }
                }
            }
        }

        for k in ambiguous_en {
            by_exact_en.remove(&k);
        }
        for k in ambiguous_squeezed {
            by_squeezed.remove(&k);
        }
        for k in ambiguous_ru {
            by_exact_ru.remove(&k);
        }
        for k in ambiguous_ru_phon {
            by_ru_phonetic.remove(&k);
        }
        for k in ambiguous_ru_phon_infl {
            by_ru_phonetic_inflected.remove(&k);
        }

        DevTermPack {
            entries,
            cluster_keywords,
            common_words,
            acoustic_boost_terms,
            by_written_lower,
            by_exact_en,
            by_squeezed,
            by_en_phonetic,
            by_exact_ru,
            by_ru_phonetic,
            by_ru_phonetic_inflected,
            anchor_lower,
            capitalized_anchor,
        }
    }

    pub(crate) fn is_squeezable_name(written: &str) -> bool {
        let mut chars = written.chars();
        let Some(first) = chars.next() else {
            return false;
        };
        let last = written.chars().last().unwrap_or(first);
        if !(first.is_ascii_alphanumeric() && last.is_ascii_alphanumeric()) {
            return false;
        }
        if !written
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == ' ' || c == '-')
        {
            return false;
        }
        written.chars().any(|c| c.is_ascii_uppercase())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn built_in_pack_loads_over_3000_terms_with_ru_and_guards() {
        let pack = DevTermPack::shared();
        assert!(
            pack.entries.len() >= 3000,
            "expected >= 3000 entries, got {}",
            pack.entries.len()
        );
        assert!(pack.common_words.contains("queen"));
        assert!(pack.common_words.contains("codecs"));
        assert!(pack.common_words.contains("куда"));
        assert!(pack.by_exact_en.contains_key("qwen"));
        assert!(pack.by_exact_ru.contains_key("квен"));
        assert!(pack.acoustic_boost_terms.len() >= 100);
    }

    #[test]
    fn english_phonetic_collapses_known_sound_alikes() {
        assert_eq!(english_phonetic::key("Qwen"), "KWN");
        assert_eq!(english_phonetic::key("Quen"), "KWN");
        assert_eq!(english_phonetic::key("Kwen"), "KWN");
        assert_eq!(english_phonetic::key("Quinn"), "KWN");
        assert_eq!(english_phonetic::key("Gwen"), "KWN");
        assert_eq!(english_phonetic::key("Queen"), "KWN");
        assert_eq!(english_phonetic::key("Codex"), "KDKS");
        assert_eq!(english_phonetic::key("codecs"), "KDKS");
        assert_eq!(english_phonetic::key("Claude"), "KLD");
        assert_eq!(english_phonetic::key("clawed"), "KLD");
        assert_eq!(
            english_phonetic::key("Open Rambale"),
            english_phonetic::key("OpenRamble")
        );
        assert_ne!(
            english_phonetic::key("opposed"),
            english_phonetic::key("Opus")
        );
    }
}
