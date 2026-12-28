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
use crate::heard_names::is_ordinary_russian_exact;
use crate::little_words;
use crate::span::ProtectedSpan;
use crate::word_set::is_ordinary_english;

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
    let original_tokens = word_tokens(original);
    let original_words: Vec<String> = original_tokens.iter().map(|t| t.word.clone()).collect();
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

    for pair in substitutions(&original_words, &edited_words) {
        let orig_slice = &original_words[pair.orig_start..pair.orig_end];
        let edit_slice = &edited_words[pair.edit_start..pair.edit_end];
        if orig_slice == edit_slice
            || is_glued_or_contained(orig_slice, edit_slice)
            || !looks_like_term(orig_slice, edit_slice)
        {
            continue;
        }
        let Some((spoken, written)) = resolve_pair(
            &pair,
            original,
            &original_tokens,
            edit_slice,
            &protected_words,
        ) else {
            continue;
        };
        let spoken_lower = spoken.to_lowercase();
        if known.contains(&spoken_lower)
            || words(&spoken)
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

struct WordToken {
    word: String,
    start: usize,
    end: usize,
}

struct Substitution {
    orig_start: usize,
    orig_end: usize,
    edit_start: usize,
    edit_end: usize,
}

fn substitutions(original: &[String], edited: &[String]) -> Vec<Substitution> {
    let orig_lower: Vec<String> = original.iter().map(|w| w.to_lowercase()).collect();
    let edit_lower: Vec<String> = edited.iter().map(|w| w.to_lowercase()).collect();
    let table = lcs_table(&orig_lower, &edit_lower);

    let mut result: Vec<Substitution> = Vec::new();
    let mut i = original.len();
    let mut j = edited.len();
    let mut pending_orig: Vec<usize> = Vec::new();
    let mut pending_edit: Vec<usize> = Vec::new();

    let flush = |pending_orig: &mut Vec<usize>,
                 pending_edit: &mut Vec<usize>,
                 out: &mut Vec<Substitution>| {
        if !pending_orig.is_empty()
            && !pending_edit.is_empty()
            && pending_orig.len() <= 3
            && pending_edit.len() <= 3
        {
            out.push(Substitution {
                orig_start: *pending_orig.last().unwrap(),
                orig_end: pending_orig[0] + 1,
                edit_start: *pending_edit.last().unwrap(),
                edit_end: pending_edit[0] + 1,
            });
        }
        pending_orig.clear();
        pending_edit.clear();
    };

    while i > 0 || j > 0 {
        if i > 0
            && j > 0
            && orig_lower[i - 1] == edit_lower[j - 1]
            && original[i - 1] == edited[j - 1]
        {
            flush(&mut pending_orig, &mut pending_edit, &mut result);
            i -= 1;
            j -= 1;
        } else if i > 0 && j > 0 && orig_lower[i - 1] == edit_lower[j - 1] {
            pending_orig.push(i - 1);
            pending_edit.push(j - 1);
            i -= 1;
            j -= 1;
        } else if j > 0 && (i == 0 || table[i][j - 1] >= table[i - 1][j]) {
            pending_edit.push(j - 1);
            j -= 1;
        } else {
            pending_orig.push(i - 1);
            i -= 1;
        }
    }
    flush(&mut pending_orig, &mut pending_edit, &mut result);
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
    word_tokens(text).into_iter().map(|t| t.word).collect()
}

fn word_tokens(text: &str) -> Vec<WordToken> {
    let mut result = Vec::new();
    let mut start: Option<usize> = None;
    for (idx, ch) in text.char_indices() {
        let is_word = ch.is_alphanumeric() || ch == '-';
        match (start, is_word) {
            (None, true) => start = Some(idx),
            (Some(s), false) => {
                result.push(WordToken {
                    word: text[s..idx].to_string(),
                    start: s,
                    end: idx,
                });
                start = None;
            }
            _ => {}
        }
    }
    if let Some(s) = start {
        result.push(WordToken {
            word: text[s..].to_string(),
            start: s,
            end: text.len(),
        });
    }
    result
}

fn is_glued_or_contained(original: &[String], edited: &[String]) -> bool {
    let orig_low: Vec<String> = original.iter().map(|w| w.to_lowercase()).collect();
    let edit_low: Vec<String> = edited.iter().map(|w| w.to_lowercase()).collect();
    if edited.len() > original.len()
        && edit_low
            .windows(orig_low.len())
            .any(|w| w == orig_low.as_slice())
    {
        return true;
    }
    if edited.len() != 1 {
        return false;
    }
    let glued = &edited[0];
    if original.len() >= 2 && original.concat() == *glued {
        return true;
    }
    if let Some(head) = original.first() {
        if let Some(tail) = glued.strip_prefix(head.as_str()) {
            let mut chars = tail.chars();
            if chars.next().is_some_and(char::is_uppercase) && chars.any(char::is_lowercase) {
                return true;
            }
        }
    }
    false
}

fn resolve_pair(
    pair: &Substitution,
    original: &str,
    tokens: &[WordToken],
    edited: &[String],
    protected_words: &HashSet<String>,
) -> Option<(String, String)> {
    let orig_slice: Vec<&str> = tokens[pair.orig_start..pair.orig_end]
        .iter()
        .map(|t| t.word.as_str())
        .collect();
    let spoken = orig_slice.join(" ");
    let written = edited.join(" ");
    if orig_slice.len() > 1 {
        return (!orig_slice.iter().all(|w| little_words::is_little(w)))
            .then_some((spoken, written));
    }

    let word = orig_slice[0];
    let idx = pair.orig_start;
    let same_clause = |l: usize, r: usize| {
        original[tokens[l].end..tokens[r].start]
            .chars()
            .all(char::is_whitespace)
    };
    let norm_left = |left_idx: usize| {
        let w = &tokens[left_idx].word;
        let mut chars = w.chars();
        if left_idx == 0
            && chars.next().is_some_and(char::is_uppercase)
            && chars.all(char::is_lowercase)
            && (little_words::is_little(w) || is_ordinary_word(w))
        {
            w.to_lowercase()
        } else {
            w.clone()
        }
    };

    if little_words::is_little(word) {
        if idx == 0
            || !same_clause(idx - 1, idx)
            || !little_words::allows_match_str(
                word,
                &written,
                original,
                tokens[idx].start..tokens[idx].end,
            )
        {
            return None;
        }
        let left = norm_left(idx - 1);
        return Some((format!("{left} {word}"), format!("{left} {written}")));
    }

    if !is_ordinary_word(word) {
        return Some((spoken, written));
    }
    if word.to_lowercase() == written.to_lowercase()
        && written.chars().any(char::is_lowercase)
        && written.chars().skip(1).any(char::is_uppercase)
    {
        return Some((spoken, written));
    }

    let ok = |i: usize| {
        !little_words::is_little(&tokens[i].word)
            && !protected_words.contains(&tokens[i].word.to_lowercase())
    };
    if idx + 1 < tokens.len() && same_clause(idx, idx + 1) && ok(idx + 1) {
        let right = &tokens[idx + 1].word;
        return Some((format!("{word} {right}"), format!("{written} {right}")));
    }
    if idx > 0 && same_clause(idx - 1, idx) && ok(idx - 1) {
        let left = norm_left(idx - 1);
        return Some((format!("{left} {word}"), format!("{left} {written}")));
    }
    None
}

fn is_ordinary_word(word: &str) -> bool {
    if word.chars().count() < 3 || !word.chars().all(char::is_alphabetic) {
        return false;
    }
    let low = word.to_lowercase();
    if low.bytes().all(|b| b.is_ascii_lowercase()) {
        return is_ordinary_english(&low);
    }
    is_ordinary_russian_exact(&low)
}

fn looks_like_term(spoken: &[String], written: &[String]) -> bool {
    let joined = written.join(" ");
    let has_brand_register = written
        .iter()
        .any(|word| word.chars().skip(1).any(char::is_uppercase));
    if has_brand_register && joined.chars().filter(|c| c.is_alphabetic()).count() >= 2 {
        return true;
    }
    if written.len() >= 2
        && written
            .iter()
            .all(|w| w.chars().next().is_some_and(char::is_uppercase))
        && spoken
            .iter()
            .any(|w| w.chars().next().is_some_and(char::is_lowercase))
        && written
            .iter()
            .any(|w| !is_ordinary_word(w) && !little_words::is_little(w))
    {
        return true;
    }
    if joined.chars().filter(|c| c.is_ascii_alphabetic()).count() < 2 {
        return false;
    }
    let spoken_has_latin = spoken
        .iter()
        .any(|w| w.chars().any(|c| c.is_ascii_alphabetic()));
    let written_has_latin = joined.chars().any(|c| c.is_ascii_alphabetic());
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

    #[test]
    fn two_tier_learning_guards_little_ordinary_glued_and_contained_rules() {
        assert!(propose("I think so.", "AI think so.", &[], &[]).is_empty());
        assert!(propose("And I agree.", "And AI agree.", &[], &[]).is_empty());
        let pair = propose("We built an I model.", "We built an AI model.", &[], &[]);
        assert_eq!(pair.len(), 1);
        assert_eq!(
            (pair[0].spoken.as_str(), pair[0].written.as_str()),
            ("an I", "an AI")
        );

        let cc = propose("Open cloud code now.", "Open Claude Code now.", &[], &[]);
        assert_eq!(cc.len(), 1);
        assert_eq!(
            (cc[0].spoken.as_str(), cc[0].written.as_str()),
            ("cloud code", "Claude Code")
        );

        let docs = propose("Open cloud docs now.", "Open CloudKit docs now.", &[], &[]);
        assert_eq!(docs.len(), 1);
        assert_eq!(
            (docs[0].spoken.as_str(), docs[0].written.as_str()),
            ("cloud docs", "CloudKit docs")
        );

        assert!(propose("The cloud is fast.", "The CloudKit is fast.", &[], &[]).is_empty());
        assert!(propose(
            "Я хочу попрограммировать. Это круто.",
            "Я хочу попрограммироватьЭто круто.",
            &[],
            &[]
        )
        .is_empty());
        assert!(propose("Open code now.", "Open OpenAI Code now.", &[], &[]).is_empty());
    }
}
