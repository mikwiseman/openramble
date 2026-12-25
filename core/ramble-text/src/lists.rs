//! Explicit spoken bullet formatting in prose mode.
//!
//! Ported from `SpokenLists.swift`.

use crate::clean::PromptMode;
use crate::cyrillic::is_russian_letter;
use crate::span::ProtectedSpan;

const BULLET_CUES: &[&[&str]] = &[
    &["bullet", "point"],
    &["new", "bullet"],
    &["новый", "пункт"],
    &["буллет"],
    &["булет"],
    LATIN_BULLET,
];

/// "буллет" as the recognizer also writes it: a cue only before a Russian word.
const LATIN_BULLET: &[&str] = &["bullet"];

pub(crate) fn opens_latin_bullet(rest: &[char]) -> bool {
    let rest = match rest {
        [',' | ':' | ';' | '.', tail @ ..] => tail,
        _ => rest,
    };
    if !rest.first().is_some_and(|c| c.is_whitespace()) {
        return false;
    }
    let mut words = rest.split(|c| c.is_whitespace()).filter(|w| !w.is_empty());
    let Some(first) = words.next() else {
        return false;
    };
    // A quantity or a product like GitHub can precede the Russian word.
    // Require a capital after the first letter so "Bullet Journal" stays prose.
    is_russian_letter(first[0])
        || (first.iter().all(char::is_ascii_digit)
            || first.iter().all(char::is_ascii_alphabetic)
                && first[1..].iter().any(char::is_ascii_uppercase))
            && words.next().is_some_and(|next| is_russian_letter(next[0]))
}

pub fn format(text: &str, mode: PromptMode, spans: &[ProtectedSpan]) -> String {
    if mode != PromptMode::Prose || text.is_empty() {
        return text.to_string();
    }

    let chars: Vec<char> = text.chars().collect();
    let n = chars.len();

    let mut matches: Vec<(usize, usize)> = Vec::new();
    let mut idx = 0;
    while idx < n {
        // Must start at beginning of text or immediately after `.`, `!`, `?`, `:`, or `\n`.
        let valid_boundary = idx == 0 || matches!(chars[idx - 1], '.' | '!' | '?' | ':' | '\n');
        if !valid_boundary {
            idx += 1;
            continue;
        }

        let mut pos = idx;
        while pos < n && chars[pos].is_whitespace() {
            pos += 1;
        }
        if pos >= n {
            break;
        }

        let mut matched_end: Option<usize> = None;
        for cue in BULLET_CUES {
            if let Some(cue_end) = match_cue_at(&chars, pos, cue) {
                let mut after = cue_end;
                if after < n && matches!(chars[after], ',' | ':' | ';' | '.') {
                    after += 1;
                }
                let ws_start = after;
                while after < n && chars[after].is_whitespace() {
                    after += 1;
                }
                // Require whitespace after cue (or punctuation+whitespace) followed by non-whitespace.
                if after > ws_start
                    && after < n
                    && (*cue != LATIN_BULLET || opens_latin_bullet(&chars[cue_end..]))
                {
                    matched_end = Some(after);
                    break;
                }
            }
        }

        if let Some(end) = matched_end {
            let overlaps = spans.iter().any(|s| s.start < end && idx < s.end);
            if !overlaps {
                matches.push((idx, end));
                idx = end;
                continue;
            }
        }
        idx += 1;
    }

    if matches.is_empty() {
        return text.to_string();
    }

    let mut out = String::with_capacity(text.len() + matches.len() * 4);
    let mut cursor = 0;
    for (start, end) in matches {
        for &c in &chars[cursor..start] {
            out.push(c);
        }
        if start == 0 {
            out.push_str("- ");
        } else {
            out.push_str("\n- ");
        }
        // Capitalize the first character of the bullet item if lowercase.
        if end < n && !spans.iter().any(|s| s.start <= end && end < s.end) {
            let first = chars[end];
            let upper: String = first.to_uppercase().collect();
            out.push_str(&upper);
            cursor = end + 1;
        } else {
            cursor = end;
        }
    }
    for &c in &chars[cursor..] {
        out.push(c);
    }
    out
}

fn match_cue_at(chars: &[char], start: usize, words: &[&str]) -> Option<usize> {
    let n = chars.len();
    let mut pos = start;
    for (word_idx, word) in words.iter().enumerate() {
        let word_chars: Vec<char> = word.chars().collect();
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
        while pos < n && matched.len() < word_chars.len() {
            matched.extend(chars[pos].to_lowercase());
            pos += 1;
        }
        if matched != word_chars {
            return None;
        }
    }
    Some(pos)
}
