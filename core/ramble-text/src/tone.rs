//! Deterministic, zero-LLM tone and casing profile stage.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/ToneProfile.swift`.

use crate::span::{self, ProtectedSpan};

const TRAILING_ABBREVIATIONS: &[&str] = &[
    "mr", "mrs", "ms", "dr", "st", "etc", "inc", "ltd", "vs", "e.g", "i.e",
];

/// Shortened words whose dot does not end a sentence, besides any single letter
/// ("и т. д.", "e. g.", an initial).
const MID_SENTENCE_ABBREVIATIONS: &[&str] = &[
    "mr", "mrs", "ms", "dr", "st", "etc", "inc", "ltd", "vs", "approx", "min", "max", "fig", "ул",
    "стр", "рис", "руб", "коп", "тыс", "млн", "млрд", "им", "см", "др", "пр", "напр", "тел", "мин",
    "сек", "гг", "вв", "проф",
];

/// Deterministic formatting profile applied after text cleanup.
///
/// `None` in [`crate::TextPipeline`] preserves legacy `PromptMode`-only output.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ToneProfile {
    /// The way people write in a chat: capitals as everywhere, and no full stop
    /// at the very end.
    Casual,
    /// Standard capitalization, clean paragraphs and bullets.
    Prose,
    /// Single-line verbatim-friendly formatting without unwanted trailing
    /// punctuation or paragraph breaks.
    CodeTerminal,
    /// Zero cleanup or formatting changes — raw transcript as spoken.
    Literal,
}

/// Apply `profile` deterministically after Stage 8.2 (ё restoration).
pub fn apply(text: &str, profile: ToneProfile, spans: &[ProtectedSpan]) -> String {
    if text.is_empty() {
        return String::new();
    }
    match profile {
        ToneProfile::Literal => text.to_string(),
        ToneProfile::Prose => format_prose(text, spans),
        ToneProfile::CodeTerminal => format_code_terminal(text, spans),
        ToneProfile::Casual => format_casual(text, spans),
    }
}

/// Whether the mark at `index` ends a sentence: it stands before a space or the
/// end, and a dot does not merely close a shortened word.
fn ends_sentence(chars: &[char], index: usize) -> bool {
    let mark = chars[index];
    if !matches!(mark, '.' | '!' | '?') {
        return false;
    }
    if chars.get(index + 1).is_some_and(|c| !c.is_whitespace()) {
        return false;
    }
    if mark != '.' {
        return true;
    }
    let mut start = index;
    while start > 0 && chars[start - 1].is_alphabetic() {
        start -= 1;
    }
    // A dot inside the word ("e.g.") makes its last letter a single one. The two
    // letters that are whole words do end sentences: "So do I.", "Это я."
    if index - start == 1 {
        return matches!(chars[start], 'I' | 'я' | 'Я');
    }
    let word: String = chars[start..index].iter().collect();
    !MID_SENTENCE_ABBREVIATIONS.contains(&word.to_lowercase().as_str())
}

fn format_prose(text: &str, spans: &[ProtectedSpan]) -> String {
    let mut chars: Vec<char> = text.chars().collect();
    let mut index = 0usize;
    let mut at_sentence_start = true;

    while index < chars.len() {
        let ch = chars[index];
        if ch == '\n' || ch == '\r' {
            at_sentence_start = true;
            index += 1;
            continue;
        }
        if ch.is_whitespace() {
            index += 1;
            continue;
        }
        if !at_sentence_start {
            if ends_sentence(&chars, index) {
                at_sentence_start = true;
            }
            index += 1;
            continue;
        }

        at_sentence_start = false;
        if spans.iter().any(|s| s.contains(index)) {
            index += 1;
            continue;
        }
        if ch.is_lowercase() {
            let mut upper = ch.to_uppercase();
            if let (Some(first_upper), None) = (upper.next(), upper.next()) {
                chars[index] = first_upper;
            }
        }
        index += 1;
    }
    chars.into_iter().collect()
}

fn format_code_terminal(text: &str, spans: &[ProtectedSpan]) -> String {
    let single_line = collapse_to_single_line(text, spans);
    if single_line.is_empty() {
        return String::new();
    }
    let updated_spans = span::detect(&single_line);
    drop_trailing_punctuation(&single_line, &['.', ',', ';'], &updated_spans)
}

/// Prose without a single full stop at the very end (`?`, `!` and `...` stay).
fn format_casual(text: &str, spans: &[ProtectedSpan]) -> String {
    let prose = format_prose(text, spans);
    let updated_spans = span::detect(&prose);
    drop_trailing_punctuation(&prose, &['.'], &updated_spans)
}

fn collapse_to_single_line(text: &str, spans: &[ProtectedSpan]) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut result = String::with_capacity(text.len());
    let mut span_index = 0usize;
    let mut index = 0usize;

    while index < chars.len() {
        while span_index < spans.len() && spans[span_index].end <= index {
            span_index += 1;
        }
        if span_index < spans.len() && spans[span_index].contains(index) {
            let s = &spans[span_index];
            result.extend(&chars[s.start..s.end]);
            index = s.end;
            continue;
        }
        let ch = chars[index];
        if matches!(ch, '\r' | '\n' | ' ' | '\t') {
            if !result.is_empty() && !result.ends_with(' ') {
                result.push(' ');
            }
            index += 1;
            continue;
        }
        result.push(ch);
        index += 1;
    }
    result.trim().to_string()
}

fn drop_trailing_punctuation(text: &str, marks: &[char], spans: &[ProtectedSpan]) -> String {
    let mut chars: Vec<char> = text.chars().collect();
    let Some(&last) = chars.last() else {
        return String::new();
    };
    if !marks.contains(&last) {
        return text.to_string();
    }
    let last_index = chars.len() - 1;
    if spans.iter().any(|s| s.contains(last_index)) {
        return text.to_string();
    }
    if last == '.' {
        if last_index > 0 && chars[last_index - 1] == '.' {
            return text.to_string();
        }
        let mut start = last_index;
        while start > 0 {
            let prev = chars[start - 1];
            if prev.is_alphabetic() || prev == '.' {
                start -= 1;
            } else {
                break;
            }
        }
        let token: String = chars[start..last_index].iter().collect();
        if TRAILING_ABBREVIATIONS.contains(&token.to_lowercase().as_str()) {
            return text.to_string();
        }
    }
    chars.pop();
    chars.into_iter().collect()
}
