//! Takes back a full stop the recognizer wrote for a pause.
//!
//! After two or three seconds of quiet in the middle of a sentence the
//! recognizer often ends it: "similar setups were made. which were viewed".
//! In about six of ten such places it writes the next word small, because it
//! still hears one sentence, and there the stop goes. A real sentence end has
//! a capital after it, so a stop before a capital is never touched.
//!
//! It stays after a shortened word ("etc.", "тыс."), a single letter and a
//! short number, before a name that is written small ("npm"), before a spoken
//! command, a correction or a hesitation ("scratch that", "no, Wednesday"),
//! whose rules need the stop, before the items of a list ("first, milk"), in
//! code, and in a take without a capital at its start, which says nothing about
//! its small letters. A paragraph mark goes with the stop it followed.
//!
//! Where Russian always writes a comma ("но", "который", "чтобы"), the stop
//! becomes one. The recognizer often repeats the last word after such a pause
//! ("views on all matters. matters of science"); it is written once.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/FalseStops.swift`.

use crate::clean::PromptMode;
use crate::lists;
use crate::pipeline::PARAGRAPH_MARK;
use crate::span;

/// Shortened words that keep their dot, in the languages the model writes.
#[rustfmt::skip]
pub(crate) const SHORTENED: &[&str] = &[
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

/// Spoken commands: the steps after this one obey them by the stop before them.
#[rustfmt::skip]
const COMMANDS: &[&str] = &[
    "scratch that", "new line", "new paragraph", "new bullet", "bullet point", "send it", "press enter",
    "отмени последнее", "удали последнее", "сотри последнее", "забудь это", "новая строка", "с новой строки",
    "новый абзац", "новый пункт",
];

/// Corrections, hesitations, one-word commands and the names of a list's
/// items, which are read by the stop before them too.
#[rustfmt::skip]
const OPENERS: &[&str] = &[
    "no", "nope", "sorry", "wait", "actually", "oops", "hold on", "i mean", "rather", "or rather", "make that",
    "you know", "um", "uh", "uhh", "uhm", "umm", "er", "erm", "hm", "hmm", "mm", "mmm", "ah", "oh", "ok", "okay",
    "number", "step", "item", "нет", "ой", "ох", "ах", "то есть", "точнее", "вернее", "стоп", "подожди", "погоди",
    "прости", "простите", "извини", "извините", "сорри", "ладно", "ну", "э", "ээ", "эээ", "эм", "эмм", "мм", "ммм",
    "отправь", "отправить", "энтер", "буллет", "булет", "пункт", "номер", "шаг",
];

/// Words that open a sentence when a comma follows them: "first, milk".
#[rustfmt::skip]
const OPENERS_WITH_A_COMMA: &[&str] = &[
    "first", "second", "third", "fourth", "fifth", "next", "then", "finally", "last", "so", "well", "yes", "yeah",
    "right", "anyway", "however", "also", "во-первых", "во-вторых", "в-третьих", "первое", "второе", "третье", "четвертое",
    "потом", "затем", "наконец", "да", "итак", "короче", "значит", "кстати", "так", "слушай",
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

/// Join what a pause broke in two. A list is made in prose only, so only there
/// its items keep the stops before them.
pub fn join(text: &str, mode: PromptMode) -> String {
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
    let items = match mode {
        PromptMode::Prose => lists::cues(&chars, &spans),
        _ => Vec::new(),
    };
    let mut result = String::with_capacity(text.len());
    let mut copied = 0;
    for stop in stops {
        if spans.iter().any(|span| span.contains(stop))
            || items.iter().any(|item| item.0 == stop + 1)
        {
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
        if wants_a_comma(&last, &next) {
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

/// The first one, two and three of `words` in small letters, and whether a
/// mark or the end of the text comes after them.
fn openings<'a>(words: impl Iterator<Item = &'a str>) -> Vec<(String, bool)> {
    let mut said = String::new();
    let mut found = Vec::new();
    let mut words = words.take(4).peekable();
    while let Some(word) = words.next() {
        let bare = word.trim_end_matches(|c: char| !c.is_alphanumeric());
        said.push_str(&bare.to_lowercase());
        found.push((said.clone(), bare != word || words.peek().is_none()));
        said.push(' ');
    }
    found.truncate(3);
    found
}

/// Whether `words` begin with a spoken command and nothing else is said with
/// it: "scratch that.", not "send it a request".
pub(crate) fn opens_a_command<'a>(words: impl Iterator<Item = &'a str>) -> bool {
    openings(words)
        .iter()
        .any(|(said, ends)| *ends && COMMANDS.contains(&said.as_str()))
}

/// Whether what `words` begin is no second half of a sentence: a command or one
/// of the openers.
pub(crate) fn opens_its_own_sentence<'a>(words: impl Iterator<Item = &'a str> + Clone) -> bool {
    let with_a_comma = words
        .clone()
        .next()
        .and_then(|word| word.strip_suffix(','))
        .is_some_and(|word| OPENERS_WITH_A_COMMA.contains(&word.to_lowercase().as_str()));
    with_a_comma
        || openings(words)
            .iter()
            .any(|(said, _)| COMMANDS.contains(&said.as_str()) || OPENERS.contains(&said.as_str()))
}

/// An ordinary word in small letters, and not a name that is always small.
fn continues(chars: &[char], start: usize) -> bool {
    let word = word_at(chars, start);
    // The Latin spellings are commands only in Russian context.
    if word == "enter"
        && chars[start + word.len()..]
            .iter()
            .all(|c| ".!?,;: ".contains(*c))
        && chars[..start]
            .iter()
            .copied()
            .any(crate::cyrillic::is_russian_letter)
    {
        return false;
    }
    if word == "bullet" && lists::opens_latin_bullet(&chars[start + word.len()..], false) {
        return false;
    }
    let rest: String = chars[start..].iter().take(60).collect();
    word.chars().next().is_some_and(char::is_lowercase)
        && word
            .chars()
            .all(|c| c.is_lowercase() || matches!(c, '-' | '\'' | '’'))
        && !SMALL_NAMES.contains(&word.as_str())
        && !opens_its_own_sentence(rest.split_whitespace())
}

/// Whether "new paragraph" or "scratch that" stands right before the stop.
fn ends_a_command(chars: &[char], stop: usize) -> bool {
    let from = stop.saturating_sub(40);
    let before: String = chars[from..stop].iter().collect();
    ends_with_a_command(before.split_whitespace())
}

/// Whether the last two or three of `words` are a spoken command.
pub(crate) fn ends_with_a_command<'a>(words: impl Iterator<Item = &'a str>) -> bool {
    let words: Vec<String> = words.map(str::to_lowercase).collect();
    (2..=3).any(|count| {
        words.len() >= count && COMMANDS.contains(&words[words.len() - count..].join(" ").as_str())
    })
}

/// Whether Russian writes a comma between two words of one sentence.
pub(crate) fn wants_a_comma(last: &str, next: &str) -> bool {
    AFTER_COMMA.contains(&next.to_lowercase().as_str())
        && !NO_COMMA_AFTER.contains(&last.to_lowercase().as_str())
}

pub(crate) fn is_shortened(word: &str) -> bool {
    SHORTENED.contains(&word.to_lowercase().as_str())
}

/// Whether the word before the stop is a whole word, or a number of three
/// digits or more: "1. buy milk" is a list.
fn can_end(chars: &[char], stop: usize) -> bool {
    let word = word_before(chars, stop);
    let length = word.chars().count();
    if word.chars().all(|c| c.is_ascii_digit()) {
        return length >= 3;
    }
    if ends_a_command(chars, stop) {
        return false;
    }
    length >= 2
        && word
            .chars()
            .all(|c| c.is_alphabetic() || matches!(c, '-' | '\'' | '’'))
        && !is_shortened(&word)
}

#[cfg(test)]
mod tests {
    use crate::clean::PromptMode;
    use crate::pipeline::TextPipeline;
    use crate::tone::ToneProfile;

    fn join(text: &str) -> String {
        super::join(text, PromptMode::Prose)
    }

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
            "We meet on Tuesday. scratch that. We meet on Wednesday.",
            "We meet on Tuesday. uh, scratch that. We meet on Wednesday.",
            "We meet on Tuesday. no, Wednesday.",
            "Встретимся во вторник. отмени последнее. Встретимся в среду.",
            "Купи молоко. с новой строки. купи хлеб.",
            "Fix the test. send it.",
            "Buy the following. first, milk. second, bread.",
            "Встретимся в три. ой, в четыре.",
            "Купить надо вот что. во-первых, хлеб. во-вторых, сыр.",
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
