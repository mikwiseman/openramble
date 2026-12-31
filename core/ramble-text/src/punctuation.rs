//! Turns Russian punctuation said aloud into the marks themselves.
//!
//! Ported from `SpokenPunctuation.swift`, which is the specification and
//! explains each rule: "запятая" `,`, "точка с запятой" `;`, "двоеточие" `:`,
//! "многоточие" `…`, "вопросительный знак" `?`, "восклицательный знак" `!`,
//! "точка" `.` only where a sentence plainly ends, brackets and «quotes» only
//! as pairs, "тире" ` — `, and "новая строка", "с новой строки" and "новый
//! абзац" as line breaks in prose only. A said mark replaces the recognizer's
//! own mark next to it. A mark that is talked about ("нужна запятая", "точка
//! зрения", "конечная точка"), a comma between two numbers (a decimal, for the
//! number reader), anything in a terminal or a code editor, and Ukrainian or
//! Bulgarian text (`cyrillic`) stay words.

use crate::clean::PromptMode;
use crate::context_gate::ContextAppCategory;
use crate::written::{is_address, is_domain, Piece, Pieces};
use crate::{letters, ru_numbers};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Placement {
    /// Joins the word before: "привет,".
    Closing,
    /// Joins the word after: "(смотри".
    Opening,
    /// Stands between spaces: "Москва — столица".
    Standalone,
    /// A line break before the word after, in prose only.
    LineBreak,
}

struct Command {
    words: &'static [&'static str],
    mark: &'static str,
    placement: Placement,
    ends_sentence: bool,
    /// One noun that can be talked about: "эта запятая".
    is_noun: bool,
}

const fn command(
    words: &'static [&'static str],
    mark: &'static str,
    placement: Placement,
) -> Command {
    Command {
        words,
        mark,
        placement,
        ends_sentence: false,
        is_noun: false,
    }
}

/// Longest first, so "точка с запятой" is read before "точка".
const COMMANDS: &[Command] = &[
    command(&["точка", "с", "запятой"], ";", Placement::Closing),
    Command {
        ends_sentence: true,
        ..command(&["вопросительный", "знак"], "?", Placement::Closing)
    },
    Command {
        ends_sentence: true,
        ..command(&["восклицательный", "знак"], "!", Placement::Closing)
    },
    command(&["открыть", "скобку"], "(", Placement::Opening),
    command(&["открой", "скобку"], "(", Placement::Opening),
    command(&["открываем", "скобку"], "(", Placement::Opening),
    command(&["скобка", "открывается"], "(", Placement::Opening),
    command(&["открывающая", "скобка"], "(", Placement::Opening),
    command(&["закрыть", "скобку"], ")", Placement::Closing),
    command(&["закрой", "скобку"], ")", Placement::Closing),
    command(&["закрываем", "скобку"], ")", Placement::Closing),
    command(&["скобка", "закрывается"], ")", Placement::Closing),
    command(&["закрывающая", "скобка"], ")", Placement::Closing),
    command(&["открыть", "кавычки"], "«", Placement::Opening),
    command(&["открой", "кавычки"], "«", Placement::Opening),
    command(&["открываем", "кавычки"], "«", Placement::Opening),
    command(&["кавычки", "открываются"], "«", Placement::Opening),
    command(&["закрыть", "кавычки"], "»", Placement::Closing),
    command(&["закрой", "кавычки"], "»", Placement::Closing),
    command(&["закрываем", "кавычки"], "»", Placement::Closing),
    command(&["кавычки", "закрываются"], "»", Placement::Closing),
    command(&["с", "новой", "строки"], "\n", Placement::LineBreak),
    command(&["новая", "строка"], "\n", Placement::LineBreak),
    command(&["новый", "абзац"], "\n\n", Placement::LineBreak),
    Command {
        is_noun: true,
        ..command(&["запятая"], ",", Placement::Closing)
    },
    Command {
        is_noun: true,
        ..command(&["двоеточие"], ":", Placement::Closing)
    },
    Command {
        is_noun: true,
        ..command(&["многоточие"], "…", Placement::Closing)
    },
    Command {
        is_noun: true,
        ..command(&["тире"], "—", Placement::Standalone)
    },
    Command {
        ends_sentence: true,
        is_noun: true,
        ..command(&["точка"], ".", Placement::Closing)
    },
];

/// Words before a mark that make it a thing talked about.
#[rustfmt::skip]
const ABOUT_BEFORE: &[&str] = &[
    "эта", "эту", "этой", "та", "ту", "той", "одна", "одну", "какая", "какую", "каждая", "каждую", "лишняя",
    "лишний", "лишнюю", "нужна", "нужен", "нужно", "нужны", "ставится", "ставим", "ставить", "ставь",
    "поставь", "поставить", "поставьте", "поставил", "поставила", "убери", "убрать", "уберите", "удали",
    "удалить", "стоит", "стоять", "есть", "нет", "без", "с", "со", "после", "перед", "между", "это",
    "вот", "где", "ли", "и", "моя", "твоя", "такая", "такой", "этот", "тот", "один", "какой", "каждый",
    "знак", "слово", "буква", "символ", "запятой", "точкой", "через", "в", "во", "на", "до", "от", "по",
    "под", "над", "из", "у", "о", "об", "про", "для", "к", "ко", "не", "или", "ни",
];

/// Words after a mark that make it a thing talked about, or not a mark.
#[rustfmt::skip]
const ABOUT_AFTER: &[&str] = &[
    "перед", "после", "не", "нужна", "нужен", "здесь", "тут", "стоит", "ставится", "лишняя", "лишний",
    "была", "был", "будет", "есть", "это", "означает", "зрения", "опоры", "отсчёта", "отсчета",
    "доступа", "кипения", "росы", "невозврата", "сборки", "продаж", "входа", "роста", "ру", "рф", "ком",
    "орг", "нет", "су", "бай", "кз", "юа", "ио", "ай", "ап", "дев",
];

/// Words that are never names, so a capital on them after a comma is only the
/// recognizer's guess at a new sentence.
#[rustfmt::skip]
const FUNCTION_WORDS: &[&str] = &[
    "как", "что", "где", "когда", "куда", "откуда", "почему", "зачем", "кто", "какой", "какая", "какое",
    "какие", "я", "ты", "он", "она", "оно", "мы", "вы", "они", "это", "этот", "эта", "эти", "и", "а", "но",
    "или", "не", "ни", "да", "нет", "в", "на", "с", "по", "к", "у", "о", "от", "до", "за", "из", "так",
    "там", "тут", "здесь", "все", "всё", "ещё", "еще", "уже", "только", "потом", "если", "чтобы", "то",
    "мне", "тебе", "нам", "вам", "их", "его", "её", "ее", "пожалуйста", "спасибо", "привет",
];

const QUOTE_MARKS: &[char] = &['"', '“', '”', '„', '«', '»'];

/// A word every command contains, to skip text with none quickly.
const TRIGGERS: &[&str] = &[
    "запят",
    "точк",
    "знак",
    "скобк",
    "кавычк",
    "строк",
    "абзац",
    "двоеточ",
    "многоточ",
    "тире",
];

const SENTENCE_ENDING: &[char] = &['.', '!', '?', '…'];

/// Write every Russian mark said aloud in `text` as the mark.
pub fn apply(text: &str, mode: PromptMode, app_category: ContextAppCategory) -> String {
    if matches!(
        app_category,
        ContextAppCategory::Terminal | ContextAppCategory::CodeEditor
    ) {
        return text.to_string();
    }
    let lower = letters::lowercase(text);
    if !TRIGGERS.iter().any(|trigger| lower.contains(trigger))
        || crate::cyrillic::is_not_russian(text)
    {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    let items = &mut pieces.items;
    let mut changed = false;
    let mut index = 0;
    while index < items.len() {
        let Some(command) = matching(index, items, mode) else {
            index += 1;
            continue;
        };
        let last = index + command.words.len() - 1;
        match command.placement {
            Placement::Closing => {
                let mut core = items[index - 1].core().to_string();
                // The recognizer's own quote marks give way to the said ones.
                if command.mark == "»" {
                    while core.ends_with(QUOTE_MARKS) {
                        core.pop();
                    }
                }
                items[index - 1].text = format!("{core}{}", command.mark);
                let recognizer_ended = items[last].tail().contains(SENTENCE_ENDING);
                items.drain(index..=last);
                if index < items.len() {
                    if command.ends_sentence {
                        capitalize(&mut items[index]);
                    } else if recognizer_ended
                        && FUNCTION_WORDS.contains(&items[index].word().as_str())
                    {
                        // "Привет, запятая. Как дела": the capital was the
                        // recognizer's full stop, not a name.
                        lowercase(&mut items[index]);
                    }
                }
            }
            Placement::Opening => {
                let separator = std::mem::take(&mut items[index].separator);
                items.drain(index..=last);
                items[index].separator = separator;
                let mut text = items[index].text.as_str();
                if command.mark == "«" {
                    text = text.trim_start_matches(QUOTE_MARKS);
                }
                items[index].text = format!("{}{text}", command.mark);
                index += 1;
            }
            Placement::Standalone => {
                items[index].text = command.mark.to_string();
                if last > index {
                    items.drain(index + 1..=last);
                }
                index += 1;
            }
            Placement::LineBreak => {
                let sentence_ended = items[index - 1]
                    .text
                    .chars()
                    .last()
                    .is_some_and(|c| SENTENCE_ENDING.contains(&c));
                items.drain(index..=last);
                items[index].separator = command.mark.to_string();
                if sentence_ended {
                    capitalize(&mut items[index]);
                }
            }
        }
        changed = true;
    }
    if changed {
        pieces.rendered()
    } else {
        text.to_string()
    }
}

fn matching(index: usize, items: &[Piece], mode: PromptMode) -> Option<&'static Command> {
    for command in COMMANDS {
        let last = index + command.words.len() - 1;
        if last >= items.len() {
            continue;
        }
        let span = &items[index..=last];
        if span.iter().any(|piece| piece.locked)
            || !span
                .iter()
                .map(Piece::word)
                .eq(command.words.iter().map(|word| word.to_string()))
            || span[..span.len() - 1]
                .iter()
                .any(|piece| !piece.tail().is_empty())
        {
            continue;
        }
        let has_before =
            index > 0 && !items[index - 1].locked && !items[index - 1].core().is_empty();
        let has_after = last + 1 < items.len() && !items[last + 1].locked;
        let before = (index > 0).then(|| items[index - 1].word());
        let after = has_after.then(|| items[last + 1].word());
        let placed = match command.placement {
            Placement::Closing => has_before,
            Placement::Opening => has_after,
            Placement::Standalone => has_before && has_after,
            Placement::LineBreak => mode == PromptMode::Prose && has_before && has_after,
        };
        if !placed {
            continue;
        }
        let between_numbers = command.is_noun
            && (command.mark == "," || command.mark == ".")
            && before.as_deref().is_some_and(is_number)
            && after.as_deref().is_some_and(is_number)
            && items[index - 1].tail().is_empty()
            && items[last].tail().is_empty();
        if between_numbers {
            // "три запятая пять" is a decimal, for the number reader, and so is
            // any "точка" between numbers; "один запятая два запятая три" is a
            // list.
            let chain = command.mark == ","
                && ((index >= 2
                    && (items[index - 2].word() == "запятая"
                        || items[index - 2].tail().ends_with(',')))
                    || (last + 2 < items.len() && items[last + 2].word() == "запятая"));
            if !chain {
                continue;
            }
        } else {
            if let Some(before) = before.as_deref() {
                if (command.is_noun || command.ends_sentence)
                    && items[index - 1].tail().is_empty()
                    && (ABOUT_BEFORE.contains(&before) || is_agreeing_adjective(before, command))
                {
                    continue;
                }
            }
            if let Some(after) = after.as_deref() {
                if command.is_noun && ABOUT_AFTER.contains(&after) && items[last].tail().is_empty()
                {
                    continue;
                }
            }
        }
        if command.mark == "." && !ends_here(last, items) {
            continue;
        }
        if command.mark == ":"
            && items[index - 1].tail().is_empty()
            && items[last].tail().is_empty()
            && before
                .as_deref()
                .is_some_and(|host| is_domain(host) || is_address(host) || host == "localhost")
            && after.as_deref().is_some_and(|port| {
                (1..=5).contains(&port.len()) && port.bytes().all(|b| b.is_ascii_digit())
            })
        {
            continue;
        }
        // A bracket or a quote is written only as a pair, so a misheard
        // "закрыть кавышки" leaves both halves as words.
        if let Some(partner) = partner(command.mark) {
            let paired = if command.placement == Placement::Opening {
                has_command(partner, items, last + 1)
            } else {
                items[..index]
                    .iter()
                    .any(|piece| piece.text.contains(partner))
            };
            if !paired {
                continue;
            }
        }
        return Some(command);
    }
    None
}

fn partner(mark: &str) -> Option<char> {
    match mark {
        "(" => Some(')'),
        ")" => Some('('),
        "«" => Some('»'),
        "»" => Some('«'),
        _ => None,
    }
}

fn has_command(mark: char, items: &[Piece], start: usize) -> bool {
    let words: Vec<String> = items[start.min(items.len())..]
        .iter()
        .map(|piece| {
            if piece.locked {
                String::new()
            } else {
                piece.word()
            }
        })
        .collect();
    COMMANDS.iter().any(|command| {
        command.mark.chars().eq(std::iter::once(mark))
            && (0..words.len()).any(|offset| {
                words.len() - offset >= command.words.len()
                    && words[offset..offset + command.words.len()]
                        .iter()
                        .zip(command.words)
                        .all(|(word, expected)| word == expected)
            })
    })
}

/// An adjective that agrees with the mark as a noun: "последняя точка",
/// "лишнее двоеточие", "важный вопросительный знак".
fn is_agreeing_adjective(word: &str, command: &Command) -> bool {
    if word.chars().count() <= 3 {
        return false;
    }
    if command.is_noun {
        return ["ая", "яя", "ое", "ее"]
            .iter()
            .any(|ending| word.ends_with(ending));
    }
    if command.words.last() == Some(&"знак") {
        return ["ый", "ий", "ой"]
            .iter()
            .any(|ending| word.ends_with(ending));
    }
    false
}

/// A sentence plainly ends after `last`: the text ends, the recognizer closed
/// it, the next word has a capital (unless "собака" or "точка" follows it, as
/// in an address), or a line break follows.
fn ends_here(last: usize, items: &[Piece]) -> bool {
    if last + 1 >= items.len() {
        return true;
    }
    if items[last].tail().contains(SENTENCE_ENDING) {
        return true;
    }
    // "иван точка Петров собака яндекс точка ру" is an address.
    if items[last].tail().is_empty()
        && items[last + 1].tail().is_empty()
        && last + 2 < items.len()
        && ["собака", "точка"].contains(&items[last + 2].word().as_str())
    {
        return false;
    }
    if items[last + 1]
        .core()
        .chars()
        .next()
        .is_some_and(char::is_uppercase)
    {
        return true;
    }
    let words: Vec<String> = items[last + 1..].iter().take(3).map(Piece::word).collect();
    let starts = |expected: &[&str]| {
        words.len() >= expected.len() && words.iter().zip(expected).all(|(word, want)| word == want)
    };
    starts(&["новая", "строка"]) || starts(&["с", "новой", "строки"]) || starts(&["новый", "абзац"])
}

fn is_number(word: &str) -> bool {
    ru_numbers::is_number_word(word)
        || (!word.is_empty() && word.chars().all(|c| c.is_ascii_digit()))
}

fn capitalize(piece: &mut Piece) {
    if piece.locked {
        return;
    }
    let mut characters = piece.text.chars();
    if let Some(first) = characters.next().filter(|c| c.is_lowercase()) {
        piece.text = first.to_uppercase().chain(characters).collect();
    }
}

fn lowercase(piece: &mut Piece) {
    if piece.locked {
        return;
    }
    let mut characters = piece.text.chars();
    if let Some(first) = characters.next().filter(|c| c.is_uppercase()) {
        piece.text = first.to_lowercase().chain(characters).collect();
    }
}

#[cfg(test)]
mod tests {
    use super::apply;
    use crate::clean::PromptMode;
    use crate::context_gate::ContextAppCategory;

    fn verbatim(text: &str) -> String {
        apply(text, PromptMode::Verbatim, ContextAppCategory::General)
    }

    fn prose(text: &str) -> String {
        apply(text, PromptMode::Prose, ContextAppCategory::General)
    }

    /// The same cases as `SpokenPunctuationTests.swift`.
    #[test]
    fn writes_said_marks() {
        for (input, expected) in [
            (
                "Привет запятая как дела вопросительный знак",
                "Привет, как дела?",
            ),
            (
                "Привет, запятая, как дела? Вопросительный знак.",
                "Привет, как дела?",
            ),
            (
                "Привет, запятая. Как дело вопросительный знак?",
                "Привет, как дело?",
            ),
            (
                "Купить двоеточие молоко запятая хлеб запятая сыр",
                "Купить: молоко, хлеб, сыр",
            ),
            (
                "Это важно восклицательный знак. Спасибо",
                "Это важно! Спасибо",
            ),
            (
                "Смотри открыть скобку приложение закрыть скобку",
                "Смотри (приложение)",
            ),
            (
                "Он сказал: открыть кавычки \"привет\", закрыть кавычки.",
                "Он сказал: «привет»",
            ),
            ("Москва тире столица России", "Москва — столица России"),
            ("Привет точка как дела", "Привет точка как дела"),
            ("Привет точка Как дела", "Привет. Как дела"),
            ("Один запятая два запятая три", "Один, два, три"),
            ("Подожди многоточие ладно", "Подожди… ладно"),
            ("Первое точка с запятой второе", "Первое; второе"),
        ] {
            assert_eq!(verbatim(input), expected, "{input}");
        }
    }

    #[test]
    fn breaks_lines_in_prose_only() {
        let text = "Первый пункт точка новая строка второй пункт";
        assert_eq!(prose(text), "Первый пункт.\nВторой пункт");
        assert_eq!(verbatim(text), "Первый пункт. Новая строка второй пункт");
        assert_eq!(prose("Итоги точка новый абзац дальше"), "Итоги.\n\nДальше");
    }

    #[test]
    fn keeps_what_is_not_said_punctuation() {
        for text in [
            "Здесь нужна запятая",
            "Запятая перед что не нужна.",
            "С моей точки зрения это верно.",
            "Это конечная точка",
            "Ну и точка.",
            "Мой адрес яндекс точка ру",
            "Поставь вопросительный знак в конце",
            "Это важный восклицательный знак.",
            "два запятая три",
            "он сказал открыть кавычки привет закрыть кавышки",
            "закрыть скобку",
            "Запятая",
            "Здесь нужна точка, а не запятая.",
            "Напиши `запятая` в коде",
        ] {
            assert_eq!(prose(text), text);
        }
        for category in [ContextAppCategory::Terminal, ContextAppCategory::CodeEditor] {
            assert_eq!(
                apply("Привет запятая мир", PromptMode::Prose, category),
                "Привет запятая мир"
            );
        }
    }
}
