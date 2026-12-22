//! Writes the text without the words that go, as if they had never been said.

use crate::words::ends_sentence;
use crate::Word;
use std::ops::Range;

const QUOTES: [(&str, &str); 6] = [
    ("\"", "\""),
    ("«", "»"),
    ("“", "”"),
    ("„", "“"),
    ("'", "'"),
    ("(", ")"),
];

/// The text that stays. The signs next to a gap are put right: one comma where
/// two would meet, none where the correction had brought it, and a capital at
/// the start of a sentence that had one. Everything else stays as it was.
pub fn remaining(text: &str, words: &[Word]) -> String {
    let said: Vec<&str> = words.iter().map(|word| &text[word.at.clone()]).collect();
    let mut stays: Vec<bool> = words.iter().map(|word| !word.goes).collect();
    let mut capital = vec![false; words.len()];
    let mut next = 0;
    while let Some(first) = (next..words.len()).find(|&index| words[index].goes) {
        next = (first..words.len())
            .find(|&index| !words[index].goes)
            .unwrap_or(words.len());
        let opens = mend(&said, first..next, &mut stays);
        if let Some(after) = (next..words.len()).find(|&index| stays[index]) {
            capital[after] = opens && said[first].starts_with(char::is_uppercase);
        }
    }

    let mut left = String::with_capacity(text.len());
    let mut last = None;
    for index in (0..words.len()).filter(|&index| stays[index]) {
        // A gap leaves the space that stood before it, and a sign needs none.
        let (from, to) = last.map_or((0, 0), |last: usize| (words[last].at.end, last + 1));
        if to == index || !is_pause(said[index]) {
            left.push_str(&text[from..words[to].at.start]);
        }
        let mut letters = said[index].chars();
        if capital[index] {
            left.extend(letters.next().into_iter().flat_map(char::to_uppercase));
        }
        left.push_str(letters.as_str());
        last = Some(index);
    }
    let end = words.last().map_or(0, |word| word.at.end);
    left + &text[end..]
}

/// Takes away the signs around a gap that only the correction needed. Says
/// whether the gap is at the start of a sentence.
fn mend(said: &[&str], gap: Range<usize>, stays: &mut [bool]) -> bool {
    // "Call it «[Reeds», no,] «Line»": the quote was opened for words that go.
    let quote = |sign: &&&str| {
        QUOTES
            .iter()
            .any(|(open, close)| open == *sign || close == *sign)
    };
    if let (Some(opened), Some(closed)) = (
        gap.start.checked_sub(1),
        said[gap.clone()].iter().find(quote),
    ) {
        if QUOTES.contains(&(said[opened], closed)) {
            stays[opened] = false;
        }
    }

    let before = (0..gap.start)
        .rev()
        .find(|&index| stays[index] && !QUOTES.iter().any(|(open, _)| *open == said[index]));
    let opens = before.is_none_or(|index| ends_sentence(said[index]));
    let after = (gap.end..said.len())
        .find(|&index| !is_pause(said[index]))
        .unwrap_or(said.len());
    // "At ten. No. Eleven": the second stop came with the correction too.
    let stopped = said[gap.clone()].iter().any(|sign| ends_sentence(sign));
    let end = (gap.end..after)
        .find(|&index| ends_sentence(said[index]))
        .filter(|_| !opens && (after == said.len() || !stopped));
    stays[gap.end..end.unwrap_or(after)].fill(false);
    if end.is_some() {
        // No comma before the end of a sentence.
        for index in (0..gap.start).rev() {
            if stays[index] && !is_soft(said[index]) {
                break;
            }
            stays[index] = false;
        }
    }
    opens
}

/// A sign that a pause in the speech leaves behind.
fn is_pause(sign: &str) -> bool {
    ends_sentence(sign) || is_soft(sign)
}

fn is_soft(sign: &str) -> bool {
    matches!(sign, "," | ";" | ":" | "-" | "–" | "—")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::words::cut;

    /// The words between brackets go.
    fn left(marked: &str) -> String {
        let text = marked.replace(['[', ']'], "");
        let mut gone = Vec::new();
        for (before, part) in marked.split('[').enumerate().skip(1) {
            let start = marked.split('[').take(before).collect::<String>();
            let start = start.replace(']', "").len();
            gone.push(start..start + part.find(']').unwrap());
        }
        let words: Vec<Word> = cut(&text)
            .into_iter()
            .map(|at| Word {
                goes: gone.iter().any(|gone| gone.contains(&at.start)),
                at,
            })
            .collect();
        remaining(&text, &words)
    }

    #[test]
    fn a_text_without_a_gap_is_not_touched() {
        for text in ["", "  ", " a ,b  c.. \n d ", "Да — нет, «да»!  "] {
            assert_eq!(left(text), text);
        }
    }

    #[test]
    fn the_comma_of_the_correction_goes_with_it() {
        assert_eq!(left("At [ten, no], eleven, please."), "At eleven, please.");
        assert_eq!(left("at [ten no] eleven"), "at eleven");
        assert_eq!(left("в [семь — ой] — в восемь"), "в в восемь");
        assert_eq!(left("at [ten... no]... eleven"), "at eleven");
    }

    #[test]
    fn two_commas_never_meet() {
        assert_eq!(left("Milk, [no wait], bread"), "Milk, bread");
        assert_eq!(left("Milk, [uh], [no], bread"), "Milk, bread");
    }

    #[test]
    fn the_end_of_a_sentence_stays() {
        assert_eq!(left("Send it to Peter, [sorry]."), "Send it to Peter.");
        assert_eq!(left("Is it [ten, no]? Yes."), "Is it? Yes.");
        assert_eq!(left("On Monday. [No.] Tuesday."), "On Monday. Tuesday.");
        assert_eq!(left("At [ten. No]. Eleven."), "At Eleven.");
        assert_eq!(left("Now! [Oh]!"), "Now!");
    }

    #[test]
    fn a_sentence_keeps_its_capital() {
        assert_eq!(left("[No wait], send it."), "Send it.");
        assert_eq!(left("Yes. [Ой, нет,] это он."), "Yes. Это он.");
        assert_eq!(left("[no wait] send it"), "send it");
        assert_eq!(left("To [Anna, no, to] peter"), "To peter");
        assert_eq!(left("\"[No], send it\""), "\"Send it\"");
    }

    #[test]
    fn a_quote_goes_with_its_words() {
        assert_eq!(left("Дом «[Сад», нет], «Двор»."), "Дом «Двор».");
        assert_eq!(left("(at [ten, no], eleven)"), "(at eleven)");
        assert_eq!(left("([ten, no], eleven)"), "(eleven)");
    }

    #[test]
    fn nothing_may_be_left() {
        assert_eq!(left("[No wait]."), "");
        assert_eq!(left("[No wait]"), "");
    }
}
