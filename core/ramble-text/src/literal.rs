//! Keep quoted words intact when checking a restart, correction or Return.
use crate::clean::TRAILING_PUNCTUATION;

fn request<'a>(words: &'a [&'a str]) -> &'a [&'a str] {
    match words {
        ["please" | "пожалуйста" | "можешь", tail @ ..] => tail,
        ["could" | "can", "you", tail @ ..] => tail,
        _ => words,
    }
}

fn direct(lead: &[&str]) -> Option<usize> {
    match lead {
        ["write" | "transcribe" | "repeat" | "copy", "verbatim", ..]
        | ["скажи" | "повтори" | "запиши", "дословно", ..] => Some(2),
        ["write" | "transcribe" | "repeat", "word", "for", "word", ..]
        | ["скажи" | "повтори" | "запиши", "слово", "в", "слово", ..] => {
            Some(4)
        }
        _ => None,
    }
}

fn introduction(lead: &[&str]) -> Option<usize> {
    Some(match lead {
        ["quote", "this", ..]
        | ["transcribe", "exactly", ..]
        | ["скопируй" | "сохрани", "фразу", ..]
        | ["оставь", "слова", ..]
        | ["приведи" | "привести" | "впиши", "цитату", ..]
        | ["буквальный", "текст", ..] => 2,
        ["copy", "this", "phrase", "exactly", ..] => 4,
        ["copy", "this" | "the", "phrase", ..]
        | ["preserve", "the", "words", ..]
        | ["use", "this", "quotation", ..]
        | ["сохрани", "точную", "формулировку", ..]
        | ["вот", "точная", "формулировка", ..] => 3,
        ["keep", "the", "exact", "words" | "wording", ..]
        | ["the", "exact", "wording", "was", ..]
        | ["the", "transcript", "must", "stay", ..] => 4,
        ["here", "is", "the", "literal", "text", ..] => 5,
        _ => return None,
    })
}

// A stand-alone instruction at the start applies to the whole take.
// "Quote this price" and a quote inside a sentence are ordinary dictation.
pub(crate) fn whole_draft(text: &str) -> bool {
    let Some((first, rest)) = text.split_once(['.', '!', '?', '…', '\u{2029}']) else {
        return false;
    };
    if rest.trim().is_empty() {
        return false;
    }
    let words: Vec<_> = first
        .split(|c: char| c.is_whitespace() || c == ',')
        .filter(|s| !s.is_empty())
        .take(10)
        .map(str::to_lowercase)
        .collect();
    let words: Vec<_> = words.iter().map(String::as_str).collect();
    let lead = request(&words);
    lead == ["quote", "this"]
        || direct(lead).is_some_and(|len| {
            matches!(
                &lead[len..],
                [] | ["the", "following", "words"] | ["следующие", "слова"]
            )
        })
}

// A stop inside an unfinished quotation does not authorize Return.
// Check before cleanup, which can fold smart quotes into straight ones.
pub(crate) fn includes_ending(prefix: &str) -> bool {
    let mut closes = Vec::new();
    let mut chars = prefix.chars().peekable();
    let mut word = false;
    while let Some(c) = chars.next() {
        let after_word = word;
        word = c.is_alphanumeric();
        if matches!(c, '\'' | '’')
            && after_word
            && chars.peek().is_some_and(|ch| ch.is_alphabetic())
        {
            continue; // don't, it’s
        }
        if closes.last() == Some(&c) {
            closes.pop();
            continue;
        }
        match c {
            '«' => closes.push('»'),
            '„' => closes.push('“'),
            '“' => closes.push('”'),
            '‘' => closes.push('’'),
            '\'' | '"' if !after_word => closes.push(c), // James' report, 27" monitor
            _ => {}
        }
    }
    if !closes.is_empty() {
        return true;
    }

    // A recognizer may put a stop after “Quote this”. Require the
    // whole previous sentence so “Quote this price” still works.
    let last = prefix
        .rsplit(['.', '?', '!', '…'])
        .find(|s| !s.trim().is_empty())
        .unwrap_or_default()
        .to_lowercase();
    let words: Vec<_> = last
        .split(|c: char| c.is_whitespace() || c == ',')
        .filter(|s| !s.is_empty())
        .collect();
    let lead = request(&words);
    direct(lead).or_else(|| introduction(lead)) == Some(lead.len())
}

pub(crate) fn quoted<'a, T, W: AsRef<str>>(
    before: &'a [T],
    first: &'a T,
    after: &'a [T],
    correcting_number: bool,
    text: impl Fn(&'a T) -> &'a str,
    word: impl Fn(&'a T) -> W,
) -> bool {
    let mark = |s: &str| s.contains(['"', '«', '»', '“', '”']);
    // A finished quotation must not protect the correction that follows it.
    if let Some(left) = before.iter().rev().find(|t| mark(text(t))) {
        let mut chars = text(left).chars();
        let close = match chars.next() {
            Some('"') => '"',
            Some('«') => '»',
            Some('“') => '”',
            _ => return false,
        };
        return !mark(chars.as_str())
            && after.iter().find(|t| mark(text(t))).is_some_and(|t| {
                text(t)
                    .trim_end_matches(TRAILING_PUNCTUATION)
                    .ends_with(close)
            });
    }

    // The cleaner computes a word on demand. Corrections already have it.
    let head: Vec<_> = before.iter().take(8).map(&word).collect();
    let words: Vec<_> = head.iter().map(AsRef::as_ref).collect();
    let lead = request(&words);
    let explicit = direct(lead);
    if explicit.is_none() && matches!(lead, ["скажи" | "запиши", ..]) {
        return after.len() >= 3
            && after
                .iter()
                .rev()
                .zip(["написано", "как", "именно"])
                .all(|(t, expected)| word(t).as_ref() == expected);
    }
    // "Quote this price" asks for a price. Require a colon or a fresh clause.
    let Some(n) = explicit.or_else(|| introduction(lead)) else {
        return false;
    };
    let i = words.len() - lead.len() + n;
    let opening = before.get(i).unwrap_or(first);
    // Count "we'll" and "we’re" as clause openers, just like "we".
    let opening_word = word(opening);
    let stem = opening_word
        .as_ref()
        .split(['\'', '’'])
        .next()
        .unwrap_or_default();
    if text(&before[i - 1]).ends_with(':') {
        return true;
    }
    // "Copy the phrase Lunch costs five..." introduces a sentence.
    // "Copy the phrase to the report..." names a destination. A bare
    // number can also select a phrase or say how many copies to make.
    let attachment = [
        "in",
        "to",
        "from",
        "of",
        "at",
        "for",
        "on",
        "onto",
        "into",
        "by",
        "number",
        "page",
        "line",
        "в",
        "во",
        "из",
        "к",
        "для",
        "на",
        "с",
        "со",
        "до",
        "по",
        "номер",
        "строка",
    ];
    if attachment.contains(&opening_word.as_ref()) {
        // “В комнате пять, нет, семь книг” is a sentence. “В файл
        // пять, нет, семь раз” specifies a copy count. Expect a noun
        // after the number and a capitalized location before it.
        let Some(next) = after.first() else {
            return false;
        };
        let unit = word(next);
        let unit = unit.as_ref();
        if !correcting_number
            || (explicit.is_none() && !matches!(lead[0], "copy" | "скопируй"))
            || !text(opening).starts_with(char::is_uppercase)
            || before.len() - i < 2
            || unit.chars().count() < 3
            || !unit.chars().all(char::is_alphabetic)
            || matches!(
                unit,
                "times" | "copies" | "раз" | "раза" | "копий" | "копии"
            )
        {
            return false;
        }
        return match opening_word.as_ref() {
            "в" | "во" | "на" => true,
            "in" | "at" | "on" => before[i..].iter().any(|t| {
                matches!(
                    word(t).as_ref(),
                    "is" | "are" | "were" | "was" | "have" | "has" | "had" | "saw"
                )
            }),
            _ => false,
        };
    }
    if explicit.is_some() {
        // “Transcribe verbatim from page five” describes the source.
        // “Repeat verbatim three times” describes the task.
        let selector = [
            "page",
            "line",
            "chapter",
            "section",
            "paragraph",
            "slide",
            "number",
            "страницу",
            "страницы",
            "строку",
            "строки",
            "главу",
            "главы",
            "раздел",
            "абзац",
            "слайд",
            "номер",
        ];
        if selector.contains(&word(first).as_ref())
            || before[i..]
                .last()
                .is_some_and(|t| selector.contains(&word(t).as_ref()))
        {
            return false;
        }
        if before.len() - i <= 1
            && after
                .first()
                .is_some_and(|t| matches!(word(t).as_ref(), "times" | "раз" | "раза"))
        {
            return false;
        }
        return true;
    }
    if i < before.len() && text(opening).starts_with(char::is_uppercase) {
        let next = before.get(i + 1).unwrap_or(first);
        if matches!(lead[0], "copy" | "скопируй") {
            // A named phrase can still have a copy count or a destination.
            if after
                .first()
                .is_some_and(|t| matches!(word(t).as_ref(), "times" | "раз" | "раза"))
            {
                return false;
            }
            // “Good morning to five, no, seven people” corrects the recipient count.
            if correcting_number
                && before
                    .last()
                    .is_some_and(|t| matches!(word(t).as_ref(), "to" | "into"))
            {
                return false;
            }
            if before[(i + 1)..].split_last().is_some_and(|(_, tail)| {
                tail.iter().any(|t| attachment.contains(&word(t).as_ref()))
            }) {
                return false;
            }
            if !attachment.contains(&word(next).as_ref()) {
                return true;
            }
        } else if matches!(
            word(next).as_ref(),
            "the" | "a" | "an" | "my" | "our" | "your"
        ) {
            return true;
        }
    }
    [
        "i",
        "we",
        "you",
        "he",
        "she",
        "they",
        "it",
        "let",
        "please",
        "can",
        "could",
        "the",
        "why",
        "when",
        "how",
        "who",
        "where",
        "what",
        "would",
        "will",
        "do",
        "did",
        "я",
        "мы",
        "вы",
        "ты",
        "он",
        "она",
        "они",
        "мне",
        "нам",
        "тебе",
        "вам",
        "им",
        "можно",
        "можешь",
        "можете",
        "давай",
        "давайте",
        "когда",
        "как",
        "что",
        "где",
        "кто",
    ]
    .contains(&stem)
}

// Protect only the pair requested. An earlier price cannot block a date correction.
pub(crate) fn keep_both<'a>(
    words: impl Iterator<Item = &'a str>,
    previous: bool,
    number: bool,
) -> bool {
    let head: Vec<_> = words.take(11).collect();
    let rest = match request(&head) {
        ["record" | "запиши", tail @ ..] if number => tail,
        ["keep" | "retain" | "оставь" | "сохрани", tail @ ..]
        | ["i", "need", tail @ ..]
        | ["мне", "нужны", tail @ ..] => tail,
        _ => return false,
    };
    if number {
        return matches!(
            rest,
            ["both", "prices" | "amounts" | "numbers" | "values"]
                | ["обе", "цены" | "суммы"]
                | ["оба", "числа" | "значения"]
        );
    }
    let rest = match rest {
        ["both", "dates" | "days", tail @ ..]
        | ["обе", "даты", tail @ ..]
        | ["оба", "дня", tail @ ..] => tail,
        _ => return false,
    };
    if previous {
        matches!(
            rest,
            [] | [
                "on" | "in",
                "this" | "the",
                "line" | "record" | "sentence" | "example"
            ] | ["в", "записи" | "тексте" | "примере"]
                | ["в", "этой", "строке" | "строчке" | "записи"]
        )
    } else {
        matches!(
            rest,
            ["in", "we" | "i" | "you" | "they", ..] | ["в", "примере", ..]
        )
    }
}
