//! Where a long pause after a sentence becomes a paragraph.
//!
//! Ported from `ParagraphBreaks.swift`, which is the specification and has the
//! measurements. The model reports word times with the silence folded in: a
//! pause after a sentence either stretches the last word or leaves a gap
//! before the next one. So the pause after a word is the time from its start
//! to the next word's start, less how long the word itself takes to say.
//!
//! Only a word that ends a sentence can end a paragraph. The text is marked
//! with [`PARAGRAPH_MARK`], which the pipeline turns into a blank line in prose
//! apps and a plain space everywhere else, so nobody here needs to know where
//! the words are going. When the words cannot be matched to the text one for
//! one, nothing is guessed and the text goes on unbroken.

use crate::context_gate::TimedWordSpan;
use crate::pipeline::PARAGRAPH_MARK;

/// Estimated silence beyond the word itself that starts a new paragraph.
const MINIMUM_PAUSE_MS: i64 = 1000;
/// Same threshold in seconds (`ParagraphBreaks.minimumPause`).
pub const MINIMUM_PAUSE_SECS: f64 = 1.0;

/// Put a [`PARAGRAPH_MARK`] into `text` at every long pause after a sentence.
pub fn mark(text: &str, words: &[TimedWordSpan]) -> String {
    let tokens: Vec<&str> = text.split_whitespace().collect();
    let matches = tokens.len() == words.len()
        && tokens
            .iter()
            .zip(words)
            .all(|(token, word)| *token == word.text.trim());
    if tokens.len() < 2 || !matches {
        return text.to_string();
    }

    let mut result = String::with_capacity(text.len() + 16);
    result.push_str(tokens[0]);
    let mut changed = false;
    for (pair, tokens) in words.windows(2).zip(tokens.windows(2)) {
        let pause = pair[1].start_ms - pair[0].start_ms - spoken_length_ms(tokens[0]);
        if ends_sentence(tokens[0]) && pause >= MINIMUM_PAUSE_MS {
            result.push(PARAGRAPH_MARK);
            changed = true;
        } else {
            result.push(' ');
        }
        result.push_str(tokens[1]);
    }
    if changed {
        result
    } else {
        text.to_string()
    }
}

/// How long a word takes to say, generously: a quarter second plus 70 ms a
/// letter. A digit counts as four letters, because a figure is short to write
/// and long to say.
fn spoken_length_ms(word: &str) -> i64 {
    let letters = word.chars().filter(|c| c.is_alphabetic()).count();
    let digits = word.chars().filter(char::is_ascii_digit).count();
    250 + 70 * (letters + 4 * digits) as i64
}

/// Same estimate in seconds (`ParagraphBreaks.spokenLength(of:)`).
pub fn spoken_length_secs(word: &str) -> f64 {
    let letters = word.chars().filter(|c| c.is_alphabetic()).count();
    let digits = word.chars().filter(char::is_ascii_digit).count();
    0.25 + 0.07 * (letters + 4 * digits) as f64
}

fn ends_sentence(token: &str) -> bool {
    token.ends_with(['.', '!', '?', '…'])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clean::PromptMode;
    use crate::pipeline::TextPipeline;

    fn words(spans: &[(&str, i64, i64)]) -> Vec<TimedWordSpan> {
        spans
            .iter()
            .map(|&(text, start_ms, end_ms)| TimedWordSpan {
                text: text.into(),
                start_ms,
                end_ms,
            })
            .collect()
    }

    // The cases and times of `ParagraphBreaksTests.swift`.

    #[test]
    fn a_pause_folded_into_the_last_word_of_a_sentence_breaks_the_paragraph() {
        let said = words(&[
            ("The", 0, 200),
            ("tests", 200, 500),
            ("are", 500, 800),
            ("green.", 800, 2960),
            ("Next,", 2960, 3400),
            ("we", 3400, 3600),
            ("ship.", 3600, 4000),
        ]);
        assert_eq!(
            mark("The tests are green. Next, we ship.", &said),
            "The tests are green.\u{2029}Next, we ship."
        );
    }

    #[test]
    fn a_pause_reported_as_a_gap_breaks_the_paragraph() {
        let said = words(&[
            ("Then", 0, 200),
            ("we", 200, 400),
            ("test", 400, 700),
            ("it.", 700, 1340),
            ("Finally", 2700, 3200),
            ("we", 3200, 3400),
            ("ship.", 3400, 3900),
        ]);
        assert_eq!(
            mark("Then we test it. Finally we ship.", &said),
            "Then we test it.\u{2029}Finally we ship."
        );
    }

    #[test]
    fn an_ordinary_pause_or_a_comma_does_not() {
        let text = "We finished yesterday. Tomorrow we start.";
        let said = words(&[
            ("We", 0, 200),
            ("finished", 200, 700),
            ("yesterday.", 700, 2380),
            ("Tomorrow", 2380, 2900),
            ("we", 2900, 3100),
            ("start.", 3100, 3600),
        ]);
        assert_eq!(mark(text, &said), text);

        let text = "We ship, and then we rest.";
        let said = words(&[
            ("We", 0, 200),
            ("ship,", 200, 3000),
            ("and", 3000, 3200),
            ("then", 3200, 3400),
            ("we", 3400, 3500),
            ("rest.", 3500, 3900),
        ]);
        assert_eq!(mark(text, &said), text);
    }

    #[test]
    fn a_figure_takes_longer_to_say_than_to_write() {
        // 1.4 s to say it, then 0.9 s and 2 s of silence.
        for (next, between) in [(2300, " "), (3400, "\u{2029}")] {
            let said = words(&[
                ("2026.", 0, next),
                ("After", next, next + 300),
                ("that.", next + 300, next + 600),
            ]);
            assert_eq!(
                mark("2026. After that.", &said),
                format!("2026.{between}After that.")
            );
        }
    }

    #[test]
    fn words_that_do_not_match_the_text_leave_it_alone() {
        let text = "The tests are green. Next, we ship.";
        assert_eq!(mark(text, &[]), text);
        let said = words(&[("The", 0, 200), ("tests", 200, 5000)]);
        assert_eq!(mark(text, &said), text);
        assert_eq!(
            mark("We ship.", &words(&[("We", 0, 200), ("ship.", 200, 4000)])),
            "We ship."
        );
    }

    /// A blank line where prose goes, a space where a line break could run a
    /// command.
    #[test]
    fn the_app_decides_what_the_mark_becomes() {
        let said = words(&[
            ("Готово.", 0, 400),
            ("Дальше", 3000, 3400),
            ("тесты.", 3400, 3800),
        ]);
        let marked = mark("Готово. Дальше тесты.", &said);
        let written = |mode| {
            let pipeline = TextPipeline {
                mode,
                ..TextPipeline::default()
            };
            pipeline.process(&marked).text
        };
        assert_eq!(written(PromptMode::Prose), "Готово.\n\nДальше тесты.");
        assert_eq!(written(PromptMode::Verbatim), "Готово. Дальше тесты.");
    }
}
