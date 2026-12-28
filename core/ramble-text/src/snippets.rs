//! Deterministic voice snippet expansion.
//!
//! Ported from `VoiceSnippets.swift`.

use crate::span::{self, ProtectedSpan};
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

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

    let explicit = active.len();
    crate::snippet_spelling::add_aliases(&mut active, text);
    let single_aliases: std::collections::HashSet<_> = active[explicit..]
        .iter()
        .filter(|s| !s.trigger.contains(' '))
        .map(|s| s.trigger.clone())
        .collect();
    // A brand like GitHub looks like code. Only allow the entire Russian
    // shortcut, with that exact product name as a separate word.
    if let [name] = spans {
        if is_product(name) && text.chars().any(|c| ('\u{400}'..='\u{4ff}').contains(&c)) {
            let input = strip_trailing_sentence_dot(text.trim());
            if input.split_whitespace().any(|word| word == name.text) {
                let input = composed(input);
                if let Some(found) = active.iter().find(|s| composed(&s.trigger) == input) {
                    return found.expansion.clone();
                }
            }
        }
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
        let input = composed(stripped_standalone);
        for snippet in &active {
            if input == composed(&snippet.trigger) {
                return snippet.expansion.clone();
            }
        }
    }

    // Reserve character ranges in the original utterance, longest trigger
    // first. Neither a saved phrase nor its edges can create new matches.
    let chars: Vec<char> = text.chars().collect();
    let lower_chars: Vec<Vec<char>> = chars.iter().map(|c| c.to_lowercase().collect()).collect();
    let n = chars.len();
    let mut occupied = vec![false; n];
    for span in spans {
        if span.start < span.end && span.start < n {
            occupied[span.start..span.end.min(n)].fill(true);
        }
    }

    // A standalone alias was handled above. In running text a single
    // borrowed word needs Russian in its own sentence.
    let mut russian = Vec::new();
    if !single_aliases.is_empty() {
        for sentence in chars.split_inclusive(|c| ".!?…。！？\r\n".contains(*c)) {
            let has_russian = sentence
                .iter()
                .copied()
                .any(crate::cyrillic::is_russian_letter);
            russian.resize(russian.len() + sentence.len(), has_russian);
        }
    }
    let mut edits = Vec::new();
    for snippet in &active {
        let words: Vec<Vec<char>> = snippet
            .trigger
            .split_whitespace()
            .map(|w| w.to_lowercase().chars().collect())
            .collect();
        let needs_russian = single_aliases.contains(&snippet.trigger);
        let clean = expansion_ends_cleanly(&snippet.expansion);
        for start in 0..n {
            if occupied[start]
                || (needs_russian && !russian[start])
                || (start > 0 && is_word_char(chars[start - 1]) && !is_sign_mark(chars[start - 1]))
            {
                continue;
            }
            let Some(mut end) = match_phrase_at(&chars, &lower_chars, start, &words) else {
                continue;
            };
            if (end < n && is_word_char(chars[end])) || occupied[start..end].contains(&true) {
                continue;
            }
            if clean
                && end < n
                && !occupied[end]
                && chars[end] == '.'
                && (end + 1 == n || chars[end + 1].is_whitespace())
            {
                end += 1;
            }
            occupied[start..end].fill(true);
            edits.push((start, end, snippet.expansion.as_str()));
        }
    }

    if edits.is_empty() {
        return text.to_string();
    }
    edits.sort_unstable_by_key(|edit| edit.0);
    let mut out = String::with_capacity(text.len());
    let mut cursor = 0;
    for (start, end, expansion) in edits {
        out.extend(&chars[cursor..start]);
        out.push_str(expansion);
        cursor = end;
    }
    out.extend(&chars[cursor..]);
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

/// A letter, a digit, or a mark or joiner that belongs to the letter before
/// it: й as и and a breve, é as e and an accent, the vowels of Hebrew.
fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || is_combining_mark(c) || matches!(c, '\u{200C}' | '\u{200D}')
}

/// A mark that ends a sign and no word: ❤️, 1️⃣.
fn is_sign_mark(c: char) -> bool {
    matches!(c, '\u{FE00}'..='\u{FE0F}' | '\u{20D0}'..='\u{20FF}')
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

/// The same with every letter and its marks in one sign, as Swift compares.
pub(crate) fn composed(text: &str) -> String {
    normalized_words(text).nfc().collect()
}

fn expansion_ends_cleanly(expansion: &str) -> bool {
    let Some(last) = expansion.chars().last() else {
        return false;
    };
    matches!(last, '.' | '!' | '?' | '\n') || expansion.contains("://") || expansion.contains('@')
}

/// A literal shortcut the dictionary has just rewritten is still a shortcut.
/// Only replay deterministic spelling steps for a name actually spoken. A
/// Russian "пул реквест" must not register "pull request" in English prose.
pub(crate) fn apply_after_spelling(
    snippets: &[VoiceSnippet],
    source: &str,
    text: &str,
    replacements: &[crate::dictionary::DictionaryReplacement],
) -> String {
    if snippets.is_empty() || text.is_empty() {
        return text.to_owned();
    }
    let mut spans = span::detect(text);
    let spoken = composed(source).replace('’', "'").replace('ё', "е");
    let written = composed(text);
    let names: std::collections::HashSet<_> = snippets
        .iter()
        .filter(|s| !s.expansion.is_empty())
        .map(|s| composed(&s.trigger))
        .collect();
    let mut rules = std::borrow::Cow::Borrowed(snippets);
    for snippet in snippets {
        let name = normalized_words(&snippet.trigger);
        let key = composed(&name).replace('’', "'").replace('ё', "е");
        if key.is_empty() || snippet.expansion.is_empty() || !spoken.contains(&key) {
            continue;
        }
        let places = word_positions(&spoken, &key);
        if places.is_empty() {
            continue;
        }
        let exact = crate::dictionary::apply_exact(replacements, &name);
        let form = crate::written::write(&exact);
        let folded = crate::typography::fold(&form, &span::detect(&form));
        let trigger = normalized_words(&crate::yo::restore(&folded, &Default::default()));
        let alias = composed(&trigger);
        if alias.is_empty() || names.contains(&alias) || !written.contains(&alias) {
            continue;
        }
        // A take-back could remove the trigger and leave the same number
        // of English phrases elsewhere. Require the same whole-word positions.
        if places.len() != written.matches(&alias).count()
            || places != word_positions(&written, &alias)
            || (alias != key && spoken.contains(&alias))
        {
            continue;
        }
        // The dictionary can introduce a protected product name. Release
        // only that one occurrence, never a path, backticks or literal code.
        spans.retain(|span| {
            let product = span.text.to_lowercase();
            !(is_product(span)
                && exact.split_whitespace().any(|w| w == span.text)
                && !spoken.contains(&product)
                && written.matches(&product).count() == 1)
        });
        rules.to_mut().push(VoiceSnippet {
            trigger,
            ..snippet.clone()
        });
    }
    apply(&rules, text, &spans)
}

fn is_product(span: &ProtectedSpan) -> bool {
    span.kind == span::SpanKind::Identifier
        && matches!(
            span.text.as_str(),
            "LinkedIn" | "GitHub" | "GitLab" | "WhatsApp" | "YouTube"
        )
}

fn word_positions(text: &str, phrase: &str) -> Vec<usize> {
    let words: Vec<_> = text
        .split_whitespace()
        .map(|w| w.trim_matches(|c| ".,!?;:…()«»“”\"".contains(c)))
        .collect();
    let name: Vec<_> = phrase.split(' ').collect();
    words
        .windows(name.len())
        .enumerate()
        .filter_map(|(at, part)| (part == name).then_some(at))
        .collect()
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
    fn shortcuts_survive_the_starter_dictionary_and_yo() {
        for (trigger, heard, expected) in [
            ("мой отчет", "Мой отчет.", "DONE"),
            ("еще раз", "Повтори еще раз завтра.", "Повтори DONE завтра."),
            (
                "зеленый шаблон",
                "Возьми зеленый шаблон сейчас.",
                "Возьми DONE сейчас.",
            ),
            (
                "мой деплой",
                "Проверь мой деплой.com сегодня.",
                "Проверь мой deploy.com сегодня.",
            ),
            (
                "пул реквест",
                "Отмени пул реквест. Забудь это. Send a pull request now.",
                "Send a pull request now.",
            ),
            (
                "мой гитхаб",
                "Вот мой гитхаб и `code`.",
                "Вот DONE и `code`.",
            ),
            (
                "кабинет сорок пять",
                "Нужен кабинет сорок пять.",
                "Нужен DONE.",
            ),
            (
                "mom’s address",
                "Send mom's address today.",
                "Send DONE today.",
            ),
            ("мой деплой", "Мой деплой.", "DONE"),
            (
                "дизайн ревью",
                "Вставь дизайн ревью сюда.",
                "Вставь DONE сюда.",
            ),
            ("чеклист релиза", "Вот чеклист релиза.", "Вот DONE."),
            (
                "мой гитхаб",
                "Вот мой гитхаб для тебя.",
                "Вот DONE для тебя.",
            ),
            ("ссылка на фигму", "Ссылка на фигму.", "DONE"),
            (
                "пул реквест",
                "Вставь пул реквест сюда.",
                "Вставь DONE сюда.",
            ),
            (
                "мой деплой",
                "Проверь мой деплоймент.",
                "Проверь мой deployment.",
            ),
            (
                "мой гитхаб",
                "Вот мой GitHub для тебя.",
                "Вот мой GitHub для тебя.",
            ),
            (
                "пул реквест",
                "Review my pull request today.",
                "Review my pull request today.",
            ),
        ] {
            let pipeline = TextPipeline {
                replacements: crate::starter::developer(),
                snippets: vec![snippet(trigger, "DONE")],
                ..Default::default()
            };
            assert_eq!(pipeline.process(heard).text, expected, "{heard}");
        }
    }

    #[test]
    fn only_spoken_triggers_expand() {
        let pipeline = TextPipeline {
            snippets: vec![
                snippet("my signoff", "working from home today"),
                snippet("home", "ADDRESS"),
            ],
            mode: PromptMode::Prose,
            ..Default::default()
        };
        assert_eq!(
            pipeline.process("Please add my signoff.").text,
            "Please add working from home today."
        );
    }

    /// й as и and a breve, é as e and an accent: the mark is part of the word.
    #[test]
    fn a_mark_written_apart_belongs_to_its_letter() {
        for (text, trigger, expected) in [
            (
                "Эти дома\u{301}шние дела и дома.",
                "дома",
                "Эти дома\u{301}шние дела и DONE.",
            ),
            (
                "Ask Jose\u{301} to call Jose.",
                "Jose",
                "Ask Jose\u{301} to call DONE.",
            ),
            (
                "Позови Анну\u{301} на встречу.",
                "Анну",
                "Позови Анну\u{301} на встречу.",
            ),
            (
                "Пишем и\u{306}од на банке.",
                "од",
                "Пишем и\u{306}од на банке.",
            ),
            ("Скажи мои\u{306} адрес.", "мои", "Скажи мои\u{306} адрес."),
            (
                "Возьми мои\u{306} адрес сейчас.",
                "мои\u{306} адрес",
                "Возьми DONE сейчас.",
            ),
            ("Люблю ❤\u{FE0F}дома.", "дома", "Люблю ❤\u{FE0F}DONE."),
            ("1\u{FE0F}\u{20E3}дома.", "дома", "1\u{FE0F}\u{20E3}DONE."),
            // Hebrew vowels, a mark outside the usual block, a Persian joiner.
            ("אני או\u{5B9}כל כל יום.", "כל", "אני או\u{5B9}כל DONE יום."),
            (
                "Это дома\u{1AB0}шние дела и дома.",
                "дома",
                "Это дома\u{1AB0}шние дела и DONE.",
            ),
            ("این می\u{200C}شود.", "شود", "این می\u{200C}شود."),
        ] {
            assert_eq!(apply(&[snippet(trigger, "DONE")], text, &[]), expected);
        }
    }

    /// й in one sign or in two: said alone, it is the same shortcut.
    #[test]
    fn a_shortcut_said_alone_may_be_saved_in_the_other_spelling() {
        for (saved, said) in [
            ("мои\u{306} адрес", "Мой адрес."),
            ("мой адрес", "Мои\u{306} адрес."),
            ("Jose\u{301}", "José."),
            ("José", "Jose\u{301}."),
            ("мои\u{306} имеи\u{306}л", "Мой email."),
        ] {
            assert_eq!(apply(&[snippet(saved, "DONE")], said, &[]), "DONE");
        }
    }

    #[test]
    fn a_windows_line_break_takes_the_full_stop_too() {
        for ending in ["\n", "\r\n", "\r\n\r\n", ".\r\n"] {
            let rules = [snippet("urgent note", &format!("home{ending}"))];
            for (text, rest) in [
                ("Add the urgent note.", ""),
                ("Add the urgent note. Then go.", " Then go."),
            ] {
                let expected = format!("Add the home{ending}{rest}");
                assert_eq!(apply(&rules, text, &[]), expected);
            }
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
