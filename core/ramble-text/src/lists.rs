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

/// Loanwords the recognizer writes in English at the start of a Russian item.
const LOANWORDS: &[&str] = &["meeting", "email", "deploy", "review", "call"];

/// The words that make a sentence the heading of a list: "Вот задачи."
const HEADINGS: &[&str] = &["список", "задачи", "план", "рецепт"];

/// What a heading can be for: "План на день." "Рецепт на столе." is a sentence.
#[rustfmt::skip]
const DAYS: &[&str] = &[
    "сегодня", "завтра", "день", "утро", "вечер", "неделю", "месяц", "год",
    "понедельник", "вторник", "среду", "четверг", "пятницу", "субботу", "воскресенье",
];

/// "пункт первый", "пункт второй": cues only in a list.
#[rustfmt::skip]
const ORDINALS: [&str; 10] = [
    "первый", "второй", "третий", "четвертый", "пятый", "шестой", "седьмой", "восьмой", "девятый", "десятый",
];

/// Errands that nobody runs with the clause of a contract. "Пункт первый
/// исключить, пункт второй изложить так" is no list.
#[rustfmt::skip]
const ERRANDS: &[&str] = &[
    "купить", "заказать", "приготовить", "позвонить", "встретиться", "заехать", "съездить", "сходить",
];

/// Whether Russian follows a Latin "bullet". `unclear` also takes what may as
/// well follow a name, "Bullet 5-6 мм", "Bullet meeting у нас", and an errand
/// in English, "bullet call Anna".
pub(crate) fn opens_latin_bullet(rest: &[char], unclear: bool) -> bool {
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
    let next = words.next();
    // A quantity or a product like GitHub can precede the Russian word.
    // Require a capital after the first letter so "Bullet Journal" stays prose.
    is_russian_letter(first[0])
        || (first.iter().all(char::is_ascii_digit)
            || first.iter().all(char::is_ascii_alphabetic)
                && first[1..].iter().any(char::is_ascii_uppercase)
            || unclear && (is_quantity(first) || is_loanword(first)))
            && next.is_some_and(|next| is_russian_letter(next[0]))
        || unclear
            && LOANWORDS.contains(&String::from_iter(first).as_str())
            && next.is_some_and(|next| next[0].is_ascii_uppercase())
}

/// "0,5", "5-6" or "15:30". Not "2.0", which is a version, and not "1:0" or
/// "78:65", which are scores and chess clocks.
fn is_quantity(word: &[char]) -> bool {
    let Some(mark) = word.iter().position(|c| !c.is_ascii_digit()) else {
        return false;
    };
    let (before, after) = (&word[..mark], &word[mark + 1..]);
    !before.is_empty()
        && !after.is_empty()
        && after.iter().all(char::is_ascii_digit)
        && match word[mark] {
            ',' | '-' | '–' => true,
            ':' => {
                matches!(before, [_] | ['0' | '1', _] | ['2', '0'..='3'])
                    && matches!(after, ['0'..='5', _])
            }
            _ => false,
        }
}

fn is_loanword(word: &[char]) -> bool {
    let word: String = word.iter().collect();
    LOANWORDS.contains(&word.to_ascii_lowercase().as_str())
}

/// Where the cues start and the items after them. An unclear "Bullet" is
/// somebody's name unless it stands in a run of two or more that is a list.
pub(crate) fn cues(chars: &[char], spans: &[ProtectedSpan]) -> Vec<(usize, usize)> {
    let mut cues = scan(chars, spans, false);
    for run in scan(chars, spans, true).chunk_by(|a, b| is_one_item(&chars[a.1..b.0])) {
        if run.len() > 1 && is_a_list(chars, run) {
            cues.retain(|cue| run.iter().all(|item| cue.1 <= item.0 || item.1 <= cue.0));
            cues.extend(run);
        }
    }
    cues.sort_unstable();
    cues
}

/// Whether a run is a list: numbers counting up from an errand, or bullets
/// under a heading or with "call Anna" among them, which nobody says of a name.
fn is_a_list(chars: &[char], run: &[(usize, usize)]) -> bool {
    let number = |cue: &(usize, usize)| {
        let said = String::from_iter(&chars[cue.0..cue.1]).to_lowercase();
        ORDINALS.iter().position(|ordinal| said.contains(ordinal))
    };
    if run.iter().all(|cue| number(cue).is_none()) {
        return ends_with_a_heading(&chars[..run[0].0])
            || run.iter().any(|cue| is_a_call(&chars[cue.1..]));
    }
    let item = chars[run[0].1..].split(|c| c.is_whitespace()).next();
    let errand = String::from_iter(item.unwrap_or_default()).to_lowercase();
    ERRANDS.contains(&errand.as_str()) && (0..).zip(run).all(|(at, cue)| number(cue) == Some(at))
}

/// Whether an item is "call Anna" and no more.
fn is_a_call(item: &[char]) -> bool {
    let mut words = item.split(|c| c.is_whitespace()).filter(|w| !w.is_empty());
    words.next() == Some(&['c', 'a', 'l', 'l'])
        && words.next().is_some_and(|name| {
            name[0].is_ascii_uppercase()
                && (matches!(name, [.., ',' | '.' | '!' | '?']) || words.next().is_none())
        })
}

/// Whether nothing but an item stands between two cues: a sentence after it
/// ends the list.
fn is_one_item(between: &[char]) -> bool {
    !between.windows(2).any(|pair| {
        pair[0] == '\n' || matches!(pair[0], '.' | '!' | '?') && pair[1].is_whitespace()
    })
}

/// Whether the last sentence is a heading and nothing else: "Вот задачи.",
/// "План на день." In "План сорвался." something is said about the plan.
fn ends_with_a_heading(chars: &[char]) -> bool {
    let text: String = chars.iter().collect();
    let text = text.trim_end();
    let Some(text) = text.strip_suffix(['.', ':']) else {
        return false;
    };
    let last = text
        .rsplit(['.', '!', '?', ':', '\n'])
        .next()
        .unwrap_or_default()
        .to_lowercase();
    let words: Vec<&str> = last.split_whitespace().collect();
    let words = words.strip_prefix(&["вот"]).unwrap_or(&words);
    match words {
        [heading] => HEADINGS.contains(heading),
        [heading, "на", day] => HEADINGS.contains(heading) && DAYS.contains(day),
        _ => false,
    }
}

/// Every place that reads like a cue, `unclear` ones too. Those can also come
/// after a comma, which goes with them.
fn scan(chars: &[char], spans: &[ProtectedSpan], unclear: bool) -> Vec<(usize, usize)> {
    let n = chars.len();
    let numbered = ORDINALS.map(|ordinal| ["пункт", ordinal]);
    let numbered = numbered.iter().map(|cue| &cue[..]).filter(|_| unclear);
    let mut matches: Vec<(usize, usize)> = Vec::new();
    let mut idx = 0;
    while idx < n {
        // Must start at beginning of text or immediately after `.`, `!`, `?`, `:`, or `\n`.
        let after_comma = unclear && idx > 0 && chars[idx - 1] == ',';
        let valid_boundary =
            after_comma || idx == 0 || matches!(chars[idx - 1], '.' | '!' | '?' | ':' | '\n');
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
        for cue in BULLET_CUES.iter().copied().chain(numbered.clone()) {
            if after_comma && cue != LATIN_BULLET && cue[0] != "пункт" {
                continue;
            }
            if let Some(cue_end) = match_cue_at(chars, pos, cue) {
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
                    && (cue != LATIN_BULLET || opens_latin_bullet(&chars[cue_end..], unclear))
                {
                    matched_end = Some(after);
                    break;
                }
            }
        }

        if let Some(end) = matched_end {
            let overlaps = spans.iter().any(|s| s.start < end && idx < s.end);
            if !overlaps {
                matches.push((idx - after_comma as usize, end));
                idx = end;
                continue;
            }
        }
        idx += 1;
    }

    matches
}

pub fn format(text: &str, mode: PromptMode, spans: &[ProtectedSpan]) -> String {
    if mode != PromptMode::Prose || text.is_empty() {
        return text.to_string();
    }

    let chars: Vec<char> = text.chars().collect();
    let n = chars.len();
    let matches = cues(&chars, spans);
    if matches.is_empty() {
        return text.to_string();
    }

    let mut out = String::with_capacity(text.len() + matches.len() * 4);
    let mut cursor = 0;
    let mut matches = matches.into_iter().peekable();
    while let Some((start, end)) = matches.next() {
        for &c in &chars[cursor..start] {
            out.push(c);
        }
        if start == 0 || out.ends_with('\n') {
            out.push_str("- ");
        } else {
            out.push_str("\n- ");
        }
        // Capitalize the first character of the bullet item if lowercase. After
        // a line break the next cue can stand where the item would.
        let empty = matches.peek().is_some_and(|next| next.0 == end);
        if end < n && !empty && !spans.iter().any(|s| s.start <= end && end < s.end) {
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
