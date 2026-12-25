//! Dictionary training from edits to the last dictation.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/CorrectionLearning.swift`,
//! which is the specification.
//!
//! Word-by-word LCS alignment turns a person's edit into candidate dictionary
//! replacements. The filter is intentionally conservative: only a change of
//! script into Latin (`"поуст герз" → "Postgres"`) or a brand register in any
//! alphabet (`"github" → "GitHub"`, `"ржд" → "РЖД"`, `"вконтакте" → "ВКонтакте"`,
//! `"т-банк" → "Т-Банк"`) qualifies. Ordinary speech edits (`"быстро" → "быстрее"`,
//! `"the" → "a"`) and sentence-start capitalization (`"москве" → "Москве"`) are
//! ignored so they can never silently rewrite future dictations.

use std::collections::HashSet;

use crate::dictionary::DictionaryReplacement;
use crate::span::ProtectedSpan;

/// Maximum replacements proposed from a single edit. More than this signals a
/// rewritten or pasted passage rather than term corrections.
pub const MAXIMUM_PROPOSALS_PER_CORRECTION: usize = 5;

/// Above this word count on either side an edit is refused before allocating
/// the quadratic LCS table.
pub const MAXIMUM_WORDS_PER_CORRECTION: usize = 400;

/// Suggest dictionary replacements from an edit between `original` and `edited`.
///
/// Never persists anything. Words that appear inside `protecting` (code paths,
/// flags, backticks, identifiers) are excluded so code edits never become silent
/// dictation rules.
pub fn propose(
    original: &str,
    edited: &str,
    existing: &[DictionaryReplacement],
    protecting: &[ProtectedSpan],
) -> Vec<DictionaryReplacement> {
    let original_words = words(original);
    let chars: Vec<char> = original.chars().collect();
    let edited_words = words(edited);
    if original_words.is_empty() || edited_words.is_empty() {
        return Vec::new();
    }
    if original_words.len() > MAXIMUM_WORDS_PER_CORRECTION
        || edited_words.len() > MAXIMUM_WORDS_PER_CORRECTION
    {
        return Vec::new();
    }

    let known: HashSet<String> = existing.iter().map(|e| e.spoken.to_lowercase()).collect();
    let protected_words: HashSet<String> = protecting
        .iter()
        .flat_map(|span| words(&span.text))
        .map(|w| w.to_lowercase())
        .collect();

    let mut seen: HashSet<String> = HashSet::new();
    let mut proposals: Vec<DictionaryReplacement> = Vec::new();

    let mut starts = Vec::new();
    let mut in_word = false;
    for (i, &c) in chars.iter().enumerate() {
        let word = c.is_alphanumeric() || c == '-';
        if word && !in_word {
            starts.push(i);
        }
        in_word = word;
    }
    for pair in substitutions(&original_words, &edited_words) {
        let mut spoken = pair.original.join(" ");
        let mut written = pair.edited.join(" ");
        let spoken_lower = spoken.to_lowercase();
        let written_lower = written.to_lowercase();
        if spoken_lower == written_lower && spoken == written {
            continue;
        }
        if !looks_like_term(&spoken, &written) {
            continue;
        }
        if crate::little_words::little(&spoken) {
            // Keep the neighbour that made the term unambiguous.
            if pair.start == 0 {
                continue;
            }
            let i = starts[pair.start];
            let mut left = original_words[pair.start - 1].clone();
            let previous_end = starts[pair.start - 1] + left.chars().count();
            if protected_words.contains(&left.to_lowercase())
                || !chars[previous_end..i].iter().all(|c| c.is_whitespace())
                || !crate::little_words::allows_match(
                    &chars,
                    i,
                    i + spoken.chars().count(),
                    &written,
                )
            {
                continue;
            }
            if pair.start == 1
                && crate::little_words::little(&left)
                && left.chars().skip(1).all(char::is_lowercase)
            {
                left = left.to_lowercase();
            }
            spoken = format!("{left} {spoken}");
            written = format!("{left} {written}");
        }
        let spoken_lower = spoken.to_lowercase();
        if known.contains(&spoken_lower) {
            continue;
        }
        if pair
            .original
            .iter()
            .any(|w| protected_words.contains(&w.to_lowercase()))
        {
            continue;
        }
        let dedup_key = format!("{spoken_lower}\0{written}");
        if !seen.insert(dedup_key) {
            continue;
        }
        let mut entry = DictionaryReplacement::new("", spoken, written);
        entry.inflects = false;
        proposals.push(entry);
    }

    if proposals.len() > MAXIMUM_PROPOSALS_PER_CORRECTION {
        return Vec::new();
    }
    proposals
}

struct Substitution {
    start: usize,
    original: Vec<String>,
    edited: Vec<String>,
}

fn substitutions(original: &[String], edited: &[String]) -> Vec<Substitution> {
    let orig_lower: Vec<String> = original.iter().map(|w| w.to_lowercase()).collect();
    let edit_lower: Vec<String> = edited.iter().map(|w| w.to_lowercase()).collect();
    let table = lcs_table(&orig_lower, &edit_lower);

    let mut result: Vec<Substitution> = Vec::new();
    let mut i = original.len();
    let mut j = edited.len();
    let mut pending_original: Vec<String> = Vec::new();
    let mut pending_edited: Vec<String> = Vec::new();

    let flush = |start: usize,
                 pending_orig: &mut Vec<String>,
                 pending_edit: &mut Vec<String>,
                 out: &mut Vec<Substitution>| {
        if !pending_orig.is_empty()
            && !pending_edit.is_empty()
            && pending_orig.len() <= 3
            && pending_edit.len() <= 3
        {
            pending_orig.reverse();
            pending_edit.reverse();
            out.push(Substitution {
                start,
                original: std::mem::take(pending_orig),
                edited: std::mem::take(pending_edit),
            });
        } else {
            pending_orig.clear();
            pending_edit.clear();
        }
    };

    while i > 0 || j > 0 {
        if i > 0
            && j > 0
            && orig_lower[i - 1] == edit_lower[j - 1]
            && original[i - 1] == edited[j - 1]
        {
            flush(i, &mut pending_original, &mut pending_edited, &mut result);
            i -= 1;
            j -= 1;
        } else if i > 0 && j > 0 && orig_lower[i - 1] == edit_lower[j - 1] {
            pending_original.push(original[i - 1].clone());
            pending_edited.push(edited[j - 1].clone());
            i -= 1;
            j -= 1;
        } else if j > 0 && (i == 0 || table[i][j - 1] >= table[i - 1][j]) {
            pending_edited.push(edited[j - 1].clone());
            j -= 1;
        } else {
            pending_original.push(original[i - 1].clone());
            i -= 1;
        }
    }
    flush(i, &mut pending_original, &mut pending_edited, &mut result);
    result.reverse();
    result
}

fn lcs_table(a: &[String], b: &[String]) -> Vec<Vec<usize>> {
    let mut table = vec![vec![0usize; b.len() + 1]; a.len() + 1];
    for i in 1..=a.len() {
        for j in 1..=b.len() {
            table[i][j] = if a[i - 1] == b[j - 1] {
                table[i - 1][j - 1] + 1
            } else {
                table[i - 1][j].max(table[i][j - 1])
            };
        }
    }
    table
}

fn words(text: &str) -> Vec<String> {
    text.split(|c: char| !c.is_alphanumeric() && c != '-')
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

/// A correction looks like a term when either:
/// 1. `written` carries a brand register (an uppercase letter after the first
///    character of any word, in any alphabet) and has at least 2 letters; or
/// 2. `spoken` has no ASCII Latin letters while `written` introduces at least
///    2 ASCII Latin letters (Cyrillic heard form → Latin term).
fn looks_like_term(spoken: &str, written: &str) -> bool {
    let has_brand_register = words(written)
        .iter()
        .any(|word| word.chars().skip(1).any(char::is_uppercase));
    if has_brand_register && written.chars().filter(|c| c.is_alphabetic()).count() >= 2 {
        return true;
    }

    if written.chars().filter(|c| c.is_ascii_alphabetic()).count() < 2 {
        return false;
    }

    let spoken_has_latin = spoken.chars().any(|c| c.is_ascii_alphabetic());
    let written_has_latin = written.chars().any(|c| c.is_ascii_alphabetic());
    !spoken_has_latin && written_has_latin
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::span::detect;

    #[test]
    fn protects_spans_from_becoming_rules() {
        let original = "Открой `сентри` и проверь.";
        let edited = "Открой `Sentry` и проверь.";
        let spans = detect(original);
        assert!(propose(original, edited, &[], &spans).is_empty());
    }

    #[test]
    fn learns_cyrillic_brand_casing_and_ignores_sentence_case() {
        for (spoken, written) in [
            ("ржд", "РЖД"),
            ("вконтакте", "ВКонтакте"),
            ("т-банк", "Т-Банк"),
        ] {
            let proposals = propose(
                &format!("напиши в {spoken} завтра"),
                &format!("напиши в {written} завтра"),
                &[],
                &[],
            );
            assert_eq!(proposals.len(), 1, "{spoken} -> {written}");
            assert_eq!(proposals[0].spoken, spoken);
            assert_eq!(proposals[0].written, written);
            assert!(!proposals[0].inflects);
        }

        assert!(propose("мы были в москве вчера", "мы были в Москве вчера", &[], &[]).is_empty());
    }
}
