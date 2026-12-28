//! Joins an abbreviation the recognizer wrote letter by letter.
//!
//! Letters said one after another often come out apart, small and with a full
//! stop each: "export it as a p. d. f.", "the c. e. o. spoke", "Update the
//! S. d.K". One word in capitals is meant: "PDF", "CEO", "SDK".
//!
//! Three letters or more are joined when at least one has a full stop and one
//! is small. Initials ("J. R. R. Tolkien"), "e. g.", "a. m.", an article
//! before the letters and the letters of the alphabet in a row stay. An "s"
//! without a full stop at the end is a plural: "the SMBs". Two
//! letters, and letters without a full stop, are joined only when they make
//! one of the known abbreviations. English and Cyrillic texts only: "u. s. w."
//! and "s. r. o." are right as they are.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/SpelledLetters.swift`.

use crate::false_stops;
use crate::written::{Piece, Pieces};

/// Joined from any letters in a row, with full stops or without.
#[rustfmt::skip]
const KNOWN: &[&str] = &[
    "API", "AWS", "CDN", "CEO", "CFO", "CLI", "COO", "CPU", "CRM", "CSS", "CSV", "CTO", "DNS", "FAQ", "GPU", "HTML",
    "HTTP", "IDE", "JWT", "KPI", "LLM", "MCP", "MVP", "NDA", "NPM", "PDF", "RAM", "RSS", "SDK", "SEO", "SMS", "SQL",
    "SSD", "SSH", "SSL", "TLS", "URL", "USB", "VPN", "XML",
];

/// Two letters that are joined when both have a full stop.
const KNOWN_PAIRS: &[&str] = &[
    "AI", "CI", "CV", "EU", "HR", "ID", "IP", "PC", "QA", "TV", "UI", "UK", "US", "UX", "VP",
];

/// Written small.
const SMALL: &[&str] = &["MPH", "KPH", "FPS", "SRC"];

/// A name follows these, so the full stop of the last letter is not the end of
/// a sentence.
const TITLES: &[&str] = &["CEO", "CFO", "COO", "CTO", "VP"];

/// Words that only English has.
#[rustfmt::skip]
pub(crate) const ENGLISH: &[&str] = &[
    "the", "and", "this", "that", "with", "have", "are", "you", "our", "your", "what", "which", "from", "it's", "their",
    "was", "were", "they", "has",
];

/// Join every abbreviation in `text`.
pub fn join(text: &str) -> String {
    if !has_letters_in_a_row(text) {
        return text.to_string();
    }
    let mut pieces = Pieces::new(text);
    let fits = pieces.items.iter().any(|piece| {
        piece.text.chars().any(|c| ('а'..='я').contains(&c))
            || ENGLISH.contains(&piece.word().as_str())
    });
    if !fits {
        return text.to_string();
    }
    let mut changed = false;
    let mut index = 0;
    while index < pieces.items.len() {
        match abbreviation(&pieces.items, index) {
            Some((start, end, written)) => {
                pieces.items[start].text = written;
                pieces.items.drain(start + 1..end);
                changed = true;
                index = start + 1;
            }
            None => index += 1,
        }
    }
    if changed {
        pieces.rendered()
    } else {
        text.to_string()
    }
}

/// Whether two single letters stand side by side anywhere.
fn has_letters_in_a_row(text: &str) -> bool {
    let mut before = false;
    text.split_whitespace().any(|word| {
        let single = letters(word).is_some();
        let found = single && (before || word.len() > 2);
        before = single;
        found
    })
}

/// One or more letters with a full stop between them: "p.", "d.K", "x", and
/// the marks after the last: "f.,".
struct Letters<'a> {
    text: String,
    stops: usize,
    /// Whether the last letter has a full stop.
    ends: bool,
    marks: &'a str,
}

fn letters(word: &str) -> Option<Letters<'_>> {
    let body = word.trim_end_matches([',', '?', '!', ';', ':']);
    let mut text = String::new();
    let mut stops = 0;
    for (index, c) in body.chars().enumerate() {
        match (index % 2, c) {
            (0, c) if c.is_ascii_alphabetic() => text.push(c),
            (1, '.') => stops += 1,
            _ => return None,
        }
    }
    (!text.is_empty()).then(|| Letters {
        ends: body.ends_with('.'),
        text,
        stops,
        marks: &word[body.len()..],
    })
}

/// The abbreviation that begins at `index`: its first piece, the one after its
/// last, and how it is written.
fn abbreviation(items: &[Piece], index: usize) -> Option<(usize, usize, String)> {
    // In the middle of a run nothing begins.
    let continues = index > 0
        && !items[index - 1].locked
        && letters(&items[index - 1].text).is_some_and(|before| before.marks.is_empty());
    if continues {
        return None;
    }
    let mut run = Vec::new();
    for item in &items[index..] {
        let Some(found) = (!item.locked).then(|| letters(&item.text)).flatten() else {
            break;
        };
        let is_last = !found.marks.is_empty();
        run.push(found);
        if is_last {
            break;
        }
    }
    let spelled =
        |run: &[Letters]| -> String { run.iter().map(|part| part.text.as_str()).collect() };
    let mut start = 0;
    let mut end = run.len();
    let is_known = |run: &[Letters]| KNOWN.contains(&spelled(run).to_uppercase().as_str());
    // "based on a i. and": the first full stop is often missing, and no word
    // "i." can follow an article.
    let is_ai = run.len() == 2
        && run[0].stops == 0
        && run[0].text == "a"
        && run[1].text == "i"
        && run[1].stops == 1
        && run[0].marks.is_empty();
    if !is_ai && !is_known(&run) {
        let is_bare =
            |part: &Letters| part.stops == 0 && matches!(part.text.as_str(), "a" | "A" | "i" | "I");
        if end > 0 && is_bare(&run[0]) {
            start = 1;
        }
        if end > start && is_bare(&run[end - 1]) && run[end - 1].marks.is_empty() {
            end -= 1;
        }
        let opening = spelled(&run[start..end]).to_lowercase();
        let after_a_number = index + start > 0
            && items[index + start - 1]
                .text
                .chars()
                .next()
                .is_some_and(|c| c.is_ascii_digit());
        if opening.starts_with("eg")
            || opening.starts_with("ie")
            || ((opening.starts_with("am") || opening.starts_with("pm")) && after_a_number)
        {
            return None;
        }
    }
    let run = &run[start..end];
    let said = spelled(run);
    let mut written = said.to_uppercase();
    let stops: usize = run.iter().map(|part| part.stops).sum();
    let is_small = said.chars().any(|c| c.is_ascii_lowercase());
    let next = items.get(index + end).map_or("", |item| item.text.as_str());
    let before_a_name = next.chars().next().is_some_and(char::is_uppercase);
    let joins = match said.len() {
        0 | 1 => false,
        2 => {
            is_ai
                || KNOWN_PAIRS.contains(&written.as_str())
                    && stops == 2
                    && (is_small || (run.len() == 2 && !before_a_name))
        }
        _ => KNOWN.contains(&written.as_str()) || (stops > 0 && is_small && !is_alphabet(&written)),
    };
    if !joins {
        return None;
    }
    let last = run.last()?;
    // "L. p. s": more than one LP.
    if last.stops == 0 && last.text == "s" && !KNOWN.contains(&written.as_str()) {
        written.pop();
        written.push('s');
    }
    if SMALL.contains(&written.as_str()) {
        written.make_ascii_lowercase();
    }
    let ends = last.ends
        && last.marks.is_empty()
        && (next.is_empty()
            || (before_a_name && !TITLES.contains(&written.as_str()))
            || false_stops::opens_a_command(
                items[index + end..].iter().map(|item| item.text.as_str()),
            ));
    let dot = if ends { "." } else { "" };
    Some((
        index + start,
        index + end,
        format!("{written}{dot}{}", last.marks),
    ))
}

/// "A. b. c.": the letters themselves are meant.
fn is_alphabet(letters: &str) -> bool {
    letters
        .as_bytes()
        .windows(2)
        .all(|pair| pair[0] + 1 == pair[1])
}

#[cfg(test)]
mod tests {
    use super::join;

    #[test]
    fn joins_an_abbreviation_said_letter_by_letter() {
        for (heard, written) in [
            (
                "Export the invoice as a p. d. f.",
                "Export the invoice as a PDF.",
            ),
            (
                "Update the S. d.K to the new version.",
                "Update the SDK to the new version.",
            ),
            (
                "Update the S. d.K. to the new version.",
                "Update the SDK to the new version.",
            ),
            (
                "The D. N. s. change takes an hour.",
                "The DNS change takes an hour.",
            ),
            (
                "The old service still returns x m. l.",
                "The old service still returns XML.",
            ),
            (
                "Which l l. m. do you use for this?",
                "Which LLM do you use for this?",
            ),
            (
                "The c. f. o. and the c. e. o. spoke.",
                "The CFO and the CEO spoke.",
            ),
            (
                "Our c. e. o. Anna Lee spoke, and the c. t. o., too.",
                "Our CEO Anna Lee spoke, and the CTO, too.",
            ),
            (
                "It was the p. d. f. Then we left.",
                "It was the PDF. Then we left.",
            ),
            (
                "Our a P I returns the wrong date.",
                "Our API returns the wrong date.",
            ),
            ("Fix the u. i. of the app.", "Fix the UI of the app."),
            ("The window has a new u.i.", "The window has a new UI."),
            (
                "The fund has l. p. s, which grow.",
                "The fund has LPs, which grow.",
            ),
            ("We host the d. n. s here.", "We host the DNS here."),
            (
                "They drove at ten m. p. h. all day.",
                "They drove at ten mph all day.",
            ),
            ("Send me the f. a. q.!", "Send me the FAQ!"),
            (
                "Open the u. r. l. scratch that.",
                "Open the URL. scratch that.",
            ),
            ("The c. e. o. no longer calls.", "The CEO no longer calls."),
            ("Look in the s. r. c. folder.", "Look in the src folder."),
            ("Отправь p. d. f. клиенту.", "Отправь PDF клиенту."),
            (
                "We build a i. based tools with them.",
                "We build AI based tools with them.",
            ),
            (
                "This is about chips and a i. Then we eat.",
                "This is about chips and AI. Then we eat.",
            ),
        ] {
            assert_eq!(join(heard), written);
            assert_eq!(join(written), written, "twice is the same as once");
        }
    }

    #[test]
    fn keeps_letters_that_are_meant() {
        for text in [
            "J. R. R. Tolkien wrote the book in the U.S.A. in the end.",
            "The call is at 5 p. m. a day later.",
            "The meeting is at 9 a. m. I think.",
            "Bring fruit, e. g. a pear, i. e. a. b. and that.",
            "The answers are a. b. c. and d.",
            "The x y z of it.",
            "The author is J. K. Rowling and A. I. Smith.",
            "Das Buch, der Stift u. s. w. liegen dort.",
            "Firma Novák s. r. o. je z Prahy.",
            "Vitamin d. I think that is it.",
            "It was plan b. a good one.",
            "и т. д. и т. п.",
            "",
        ] {
            assert_eq!(join(text), text);
        }
    }
}
