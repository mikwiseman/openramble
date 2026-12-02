//! Deterministic voice snippet expansion.
//!
//! Ported from `VoiceSnippets.swift`.

use crate::span::{self, ProtectedSpan};

/// A spoken phrase that expands into exact text, such as a link or template.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct VoiceSnippet {
    pub id: String,
    pub trigger: String,
    pub expansion: String,
}

/// Expands matching snippet triggers outside protected spans.
pub fn apply(snippets: &[VoiceSnippet], text: &str, spans: &[ProtectedSpan]) -> String {
    let mut active: Vec<VoiceSnippet> = snippets
        .iter()
        .map(|snippet| VoiceSnippet {
            id: snippet.id.clone(),
            trigger: snippet.trigger.trim().to_string(),
            expansion: snippet.expansion.clone(),
        })
        .filter(|snippet| !snippet.trigger.is_empty() && !snippet.expansion.is_empty())
        .collect();

    if active.is_empty() || text.is_empty() {
        return text.to_string();
    }

    active.sort_by(|lhs, rhs| {
        rhs.trigger
            .chars()
            .count()
            .cmp(&lhs.trigger.chars().count())
            .then_with(|| lhs.trigger.to_lowercase().cmp(&rhs.trigger.to_lowercase()))
    });

    // Fast path for a standalone trigger utterance such as "My calendar."
    let trimmed = text.trim();
    let stripped_standalone = strip_trailing_sentence_dot(trimmed);
    if spans.is_empty() {
        let normalized_input = normalized_words(stripped_standalone);
        for snippet in &active {
            if normalized_input == normalized_words(&snippet.trigger) {
                return snippet.expansion.clone();
            }
        }
    }

    let mut result = text.to_string();
    let mut current_spans = spans.to_vec();
    for snippet in &active {
        let replaced = replace_outside_spans(
            &snippet.trigger,
            &snippet.expansion,
            &result,
            &current_spans,
        );
        if replaced != result {
            result = replaced;
            current_spans = span::detect(&result);
        }
    }
    result
}

fn replace_outside_spans(
    trigger: &str,
    expansion: &str,
    text: &str,
    spans: &[ProtectedSpan],
) -> String {
    let trigger_words: Vec<Vec<char>> = trigger
        .split_whitespace()
        .map(|w| w.to_lowercase().chars().collect())
        .collect();
    if trigger_words.is_empty() {
        return text.to_string();
    }

    let chars: Vec<char> = text.chars().collect();
    let lower_chars: Vec<Vec<char>> = chars.iter().map(|c| c.to_lowercase().collect()).collect();
    let n = chars.len();

    let mut matches: Vec<(usize, usize)> = Vec::new();
    let mut idx = 0;
    while idx < n {
        // Word boundary before trigger: previous char must not be alphanumeric.
        if idx > 0 && is_word_char(chars[idx - 1]) {
            idx += 1;
            continue;
        }
        if let Some(end) = match_phrase_at(&chars, &lower_chars, idx, &trigger_words) {
            // Word boundary after trigger: next char must not be alphanumeric.
            if end == n || !is_word_char(chars[end]) {
                let overlaps_span = spans.iter().any(|span| span.start < end && idx < span.end);
                if !overlaps_span {
                    matches.push((idx, end));
                    idx = end;
                    continue;
                }
            }
        }
        idx += 1;
    }

    if matches.is_empty() {
        return text.to_string();
    }

    let mut out = String::with_capacity(text.len());
    let mut cursor = 0;
    for (start, mut end) in matches {
        for &c in &chars[cursor..start] {
            out.push(c);
        }
        if expansion_ends_cleanly(expansion) && end < n && chars[end] == '.' {
            let after_dot = end + 1;
            if after_dot == n || chars[after_dot].is_whitespace() {
                end = after_dot;
            }
        }
        out.push_str(expansion);
        cursor = end;
    }
    for &c in &chars[cursor..] {
        out.push(c);
    }
    out
}

fn match_phrase_at(
    chars: &[char],
    lower_chars: &[Vec<char>],
    start: usize,
    words: &[Vec<char>],
) -> Option<usize> {
    let n = chars.len();
    let mut pos = start;
    for (word_idx, word) in words.iter().enumerate() {
        if word_idx > 0 {
            let ws_start = pos;
            while pos < n && chars[pos].is_whitespace() {
                pos += 1;
            }
            if pos == ws_start {
                return None;
            }
        }
        let mut matched: Vec<char> = Vec::new();
        while pos < n && matched.len() < word.len() {
            matched.extend_from_slice(&lower_chars[pos]);
            pos += 1;
        }
        if matched != *word {
            return None;
        }
    }
    Some(pos)
}

fn is_word_char(c: char) -> bool {
    c.is_alphanumeric()
}

fn strip_trailing_sentence_dot(text: &str) -> &str {
    if let Some(rest) = text
        .strip_suffix('.')
        .or_else(|| text.strip_suffix('!'))
        .or_else(|| text.strip_suffix('?'))
    {
        rest.trim()
    } else {
        text
    }
}

fn normalized_words(text: &str) -> String {
    text.to_lowercase()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn expansion_ends_cleanly(expansion: &str) -> bool {
    let Some(last) = expansion.chars().last() else {
        return false;
    };
    matches!(last, '.' | '!' | '?' | '\n') || expansion.contains("://") || expansion.contains('@')
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clean::PromptMode;
    use crate::pipeline::TextPipeline;

    fn snippet(trigger: &str, expansion: &str) -> VoiceSnippet {
        VoiceSnippet {
            id: "1".to_string(),
            trigger: trigger.to_string(),
            expansion: expansion.to_string(),
        }
    }

    #[test]
    fn standalone_and_mid_sentence_snippets_match_swift() {
        let pipeline = TextPipeline {
            snippets: vec![
                snippet("my calendar", "https://cal.com/mik"),
                snippet("my calendar link", "https://cal.com/mik/30min"),
            ],
            mode: PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            pipeline.process("Um, my calendar.").text,
            "https://cal.com/mik"
        );
        assert_eq!(
            pipeline
                .process("Book time on my calendar link tomorrow.")
                .text,
            "Book time on https://cal.com/mik/30min tomorrow."
        );
        assert_eq!(
            pipeline
                .process("Rename `my calendar` to calendarURL.")
                .text,
            "Rename `my calendar` to calendarURL."
        );
    }

    #[test]
    fn russian_corrections_and_prose_bullets_match_swift() {
        let prose = TextPipeline {
            mode: PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            prose
                .process("Релиз сегодня. Ой, отмени последнее. Релиз завтра.")
                .text,
            "Релиз завтра."
        );
        assert_eq!(
            prose
                .process("Agenda: bullet point ship mac app. Bullet point test iOS keyboard.")
                .text,
            "Agenda:\n- Ship mac app.\n- Test iOS keyboard."
        );
        let verbatim = TextPipeline {
            mode: PromptMode::Verbatim,
            ..Default::default()
        };
        assert_eq!(
            verbatim.process("Bullet point ship mac app.").text,
            "Bullet point ship mac app."
        );
    }
}
