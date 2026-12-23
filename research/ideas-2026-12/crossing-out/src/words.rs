//! Cuts a text into words and signs, the way the training did: a word may hold
//! apostrophes and hyphens and may end with a hyphen, and every other visible
//! sign stands alone.

use std::ops::Range;

/// Signs that enclose words, the opening one first.
pub const QUOTES: [(&str, &str); 6] = [
    ("\"", "\""),
    ("«", "»"),
    ("“", "”"),
    ("„", "“"),
    ("'", "'"),
    ("(", ")"),
];

pub fn cut(text: &str) -> Vec<Range<usize>> {
    let mut words = Vec::new();
    let mut rest = text.char_indices().peekable();
    while let Some((start, first)) = rest.next() {
        if first.is_whitespace() {
            continue;
        }
        let mut end = start + first.len_utf8();
        if is_inside(first) {
            let mut before = first;
            // A second hyphen in a row is a sign of its own.
            while let Some((at, next)) =
                rest.next_if(|&(_, next)| is_inside(next) || (next == '-' && before != '-'))
            {
                end = at + next.len_utf8();
                before = next;
            }
        }
        words.push(start..end);
    }
    words
}

/// Whether a person says it: "Anna" and "10", not a comma.
pub fn is_spoken(word: &str) -> bool {
    word.chars().any(is_letter)
}

pub fn ends_sentence(sign: &str) -> bool {
    matches!(sign, "." | "!" | "?" | "…")
}

fn is_inside(sign: char) -> bool {
    is_letter(sign) || matches!(sign, '\'' | '’')
}

fn is_letter(sign: char) -> bool {
    sign.is_alphanumeric() || sign == '_'
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(text: &str) -> Vec<&str> {
        cut(text).into_iter().map(|at| &text[at]).collect()
    }

    #[test]
    fn signs_stand_alone() {
        assert_eq!(
            words("At ten, no... eleven!"),
            ["At", "ten", ",", "no", ".", ".", ".", "eleven", "!"]
        );
        assert_eq!(words("  $5 (ой)  "), ["$", "5", "(", "ой", ")"]);
        assert_eq!(words(""), [""; 0]);
    }

    #[test]
    fn apostrophes_and_hyphens_stay_inside() {
        assert_eq!(
            words("I don’t re-read it's"),
            ["I", "don’t", "re-read", "it's"]
        );
        assert_eq!(words("кое-кто из-за"), ["кое-кто", "из-за"]);
        assert_eq!(words("the bl- blue one"), ["the", "bl-", "blue", "one"]);
        assert_eq!(words("wait--no - yes"), ["wait-", "-", "no", "-", "yes"]);
    }

    #[test]
    fn a_lone_apostrophe_is_not_spoken() {
        assert!(is_spoken("don't") && is_spoken("7") && is_spoken("_"));
        assert!(!is_spoken("'") && !is_spoken(",") && !is_spoken("€"));
    }
}
