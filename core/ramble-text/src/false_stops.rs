//! Takes back a full stop the recognizer wrote for a pause.
//!
//! After two or three seconds of quiet in the middle of a sentence the
//! recognizer often ends it: "similar setups were made. which were viewed".
//! In about six of ten such places it writes the next word small, because it
//! still hears one sentence, and there the stop goes. A real sentence end has
//! a capital after it, so a stop before a capital is never touched.
//!
//! It stays after a shortened word ("etc.", "тыс."), a single letter and a
//! short number, before a name that is written small ("npm"), in code, and in
//! a take without a capital at its start, which says nothing about its small
//! letters. A paragraph mark goes with the stop it followed.
//!
//! Where Russian always writes a comma ("но", "который", "чтобы"), the stop
//! becomes one. The recognizer often repeats the last word after such a pause
//! ("views on all matters. matters of science"); it is written once.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/FalseStops.swift`.

use crate::pipeline::PARAGRAPH_MARK;
use crate::span;

/// Shortened words that keep their dot, in the languages the model writes.
#[rustfmt::skip]
const SHORTENED: &[&str] = &[
    "mr", "mrs", "ms", "dr", "st", "sr", "jr", "prof", "etc", "inc", "ltd", "co", "corp", "vs", "al", "no", "vol",
    "approx", "min", "max", "fig", "dept", "viz", "bros", "aka", "sq", "est", "ext", "tel", "resp", "incl", "misc", "ave", "rd", "ft", "oz", "lb",
    "ул", "стр", "рис", "руб", "коп", "тыс", "млн", "млрд", "им", "см", "др", "пр", "напр", "тел", "мин", "макс",
    "jan", "feb", "apr", "aug", "sept", "oct", "nov", "dec", "эл", "рт", "ст", "шк", "род", "англ", "соц",
    "сек", "час", "гг", "вв", "проф", "доп", "экз", "шт", "кв", "корп", "просп", "пер", "пос", "обл", "мес", "ред",
    "ca", "bzw", "usw", "evtl", "ggf", "inkl", "zzgl", "vgl", "nr", "np", "tj", "itd", "itp", "tzn", "tzw", "ok",
    "atd", "apod", "napr", "např", "aprox", "ej", "env", "enz", "bijv", "osv", "bl", "ecc", "ex", "pl", "kb", "stb",
];

/// Names written small wherever they stand, so one can open a sentence.
#[rustfmt::skip]
const SMALL_NAMES: &[&str] = &[
    "npm", "npx", "pnpm", "yarn", "pip", "uv", "git", "curl", "ssh", "sudo", "cargo", "brew", "kubectl", "nginx",
    "bash", "zsh", "vim", "tmux", "ffmpeg", "pytest", "eslint", "webpack", "localhost",
];

/// Russian words with a comma before them wherever they stand in a sentence.
#[rustfmt::skip]
const AFTER_COMMA: &[&str] = &[
    "но", "а", "что", "чтобы", "потому", "поскольку", "если", "хотя", "где", "когда", "который", "которая", "которое",
    "которые", "которого", "которой", "которую", "которых", "которому", "которым", "которыми", "котором",
];

/// Words that such a word follows without a comma: "потому что", "в котором".
#[rustfmt::skip]
const NO_COMMA_AFTER: &[&str] = &[
    "но", "или", "потому", "так", "то", "даже", "только", "лишь", "не", "ни", "вот", "если", "как", "что", "на", "из",
    "за", "для", "от", "до", "по", "при", "об", "под", "над", "без", "про", "через", "между", "среди", "со", "во", "ко",
];

/// Long words that people do say twice.
const SAID_TWICE: &[&str] = &["really", "очень", "never", "again", "always"];

/// Join what a pause broke in two.
pub fn join(text: &str) -> String {
    let opens_with_capital = text
        .chars()
        .find(|c| c.is_alphabetic())
        .is_some_and(char::is_uppercase);
    if !opens_with_capital || !text.contains('.') {
        return text.to_string();
    }
    let chars: Vec<char> = text.chars().collect();
    let stops: Vec<usize> = (1..chars.len())
        .filter(|&index| chars[index] == '.' && is_false(&chars, index))
        .collect();
    if stops.is_empty() {
        return text.to_string();
    }

    let spans = span::detect(text);
    let mut result = String::with_capacity(text.len());
    let mut copied = 0;
    for stop in stops {
        if spans.iter().any(|span| span.contains(stop)) {
            continue;
        }
        result.extend(&chars[copied..stop]);
        copied = after_gap(&chars, stop + 1);
        let last = word_before(&chars, stop).to_lowercase();
        let next = word_at(&chars, copied);
        if last == next && next.chars().count() >= 5 && !SAID_TWICE.contains(&next.as_str()) {
            copied += next.chars().count();
            continue;
        }
        if AFTER_COMMA.contains(&next.as_str()) && !NO_COMMA_AFTER.contains(&last.as_str()) {
            result.push(',');
        }
        result.push(' ');
    }
    result.extend(&chars[copied..]);
    result
}

/// Whether the full stop at `stop` stands between two halves of one sentence.
fn is_false(chars: &[char], stop: usize) -> bool {
    let next = after_gap(chars, stop + 1);
    next > stop + 1 && continues(chars, next) && can_end(chars, stop)
}

/// The first character after the spaces and paragraph marks from `index` on.
fn after_gap(chars: &[char], mut index: usize) -> usize {
    while index < chars.len() && matches!(chars[index], ' ' | PARAGRAPH_MARK) {
        index += 1;
    }
    index
}

/// The word that starts at `start`, without the marks after it.
fn word_at(chars: &[char], start: usize) -> String {
    let word: String = chars[start..]
        .iter()
        .take_while(|c| !c.is_whitespace())
        .collect();
    word.trim_end_matches(|c: char| !c.is_alphanumeric())
        .to_string()
}

/// The word that ends at `stop`, without the marks before it.
fn word_before(chars: &[char], stop: usize) -> String {
    let start = chars[..stop]
        .iter()
        .rposition(|c| c.is_whitespace())
        .map_or(0, |at| at + 1);
    let word: String = chars[start..stop].iter().collect();
    word.trim_start_matches(|c: char| !c.is_alphanumeric())
        .to_string()
}

/// An ordinary word in small letters, and not a name that is always small.
fn continues(chars: &[char], start: usize) -> bool {
    let word = word_at(chars, start);
    word.chars().next().is_some_and(char::is_lowercase)
        && word
            .chars()
            .all(|c| c.is_lowercase() || matches!(c, '-' | '\'' | '’'))
        && !SMALL_NAMES.contains(&word.as_str())
}

/// Whether the word before the stop is a whole word, or a number of three
/// digits or more: "1. buy milk" is a list.
fn can_end(chars: &[char], stop: usize) -> bool {
    let word = word_before(chars, stop);
    let length = word.chars().count();
    if word.chars().all(|c| c.is_ascii_digit()) {
        return length >= 3;
    }
    length >= 2
        && word
            .chars()
            .all(|c| c.is_alphabetic() || matches!(c, '-' | '\'' | '’'))
        && !SHORTENED.contains(&word.to_lowercase().as_str())
}

#[cfg(test)]
mod tests {
    use super::join;
    use crate::clean::PromptMode;
    use crate::pipeline::TextPipeline;
    use crate::tone::ToneProfile;

    // The cases of `FalseStopsTests.swift`. The broken ones are what Voice 5.1
    // wrote for real voices with three seconds of quiet put in.

    #[test]
    fn a_stop_before_a_small_word_goes() {
        for (heard, whole) in [
            (
                "Similar setups were made. which were viewed by all.",
                "Similar setups were made which were viewed by all.",
            ),
            (
                "The enemies' ability. to move grew.",
                "The enemies' ability to move grew.",
            ),
            (
                "Мы обучали на обучающей выборке. но на тесте хуже.",
                "Мы обучали на обучающей выборке, но на тесте хуже.",
            ),
            (
                "Они вышли в 2009. движение до них.",
                "Они вышли в 2009 движение до них.",
            ),
            (
                "Мы похожи на львов.\u{2029}но и нет.",
                "Мы похожи на львов, но и нет.",
            ),
            (
                "We should go. and then rest. or not.",
                "We should go and then rest or not.",
            ),
            (
                "Это дом, в. котором жил дед. и который продали.",
                "Это дом, в. котором жил дед и который продали.",
            ),
            (
                "Мы не пошли, потому. что шёл дождь. который не кончался.",
                "Мы не пошли, потому что шёл дождь, который не кончался.",
            ),
            (
                "Accepted were views on all matters. matters of science.",
                "Accepted were views on all matters of science.",
            ),
            ("It was really. really good.", "It was really really good."),
        ] {
            assert_eq!(join(heard), whole);
            assert_eq!(join(whole), whole, "twice is the same as once");
        }
    }

    #[test]
    fn a_real_end_and_everything_unclear_stay() {
        for text in [
            "We ship. Then we rest.",
            "We ship.\u{2029}Then we rest.",
            "Готово. Дальше тесты.",
            "Bring apples etc. and call me.",
            "Купи хлеб, сыр и т. д. потом иди домой. Это 5 тыс. руб. за всё.",
            "At 5 p.m. we start. In the U.S. gymnastics grew.",
            "The c. f. o. and the c. e. o. spoke.",
            "Do this: 1. buy milk 2. call Anna.",
            "It failed. npm install fixed it. iPhone users wait.",
            "Open main. py2 is old.",
            "Look at `a. b` first.",
            "Is it done? yes. Really! no.",
            "Wait... what is this… no.",
            "Das kostet ca. drei Euro bzw. vier.",
            "first sentence. second sentence.",
            "",
            ".",
        ] {
            assert_eq!(join(text), text);
        }
    }

    /// No paragraph and no capital in the middle of a sentence, whatever the
    /// app; a take kept as it was said is left alone.
    #[test]
    fn the_whole_pipeline_writes_one_sentence() {
        let written = |mode, tone_profile| {
            let pipeline = TextPipeline {
                mode,
                tone_profile,
                ..TextPipeline::default()
            };
            pipeline
                .process("Similar setups were made.\u{2029}which were viewed by all.")
                .text
        };
        let whole = "Similar setups were made which were viewed by all.";
        assert_eq!(written(PromptMode::Prose, Some(ToneProfile::Prose)), whole);
        assert_eq!(written(PromptMode::Verbatim, None), whole);
        assert_eq!(
            written(PromptMode::Verbatim, Some(ToneProfile::Literal)),
            "Similar setups were made. which were viewed by all."
        );
    }
}
