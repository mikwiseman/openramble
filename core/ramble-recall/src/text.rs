//! Words the way search compares them: without capitals and accents.

use std::ops::Range;

use unicode_normalization::char::{canonical_combining_class, decompose_canonical};

/// Hands every folded character of `character` to `emit`. An accent alone
/// folds to nothing.
fn fold_character(character: char, mut emit: impl FnMut(char)) {
    // The letters most texts are written in need no table.
    match character {
        _ if character.is_ascii() => return emit(character.to_ascii_lowercase()),
        'й' | 'Й' => return emit('и'),
        'а'..='я' => return emit(character),
        'А'..='Я' => return emit(char::from_u32(character as u32 + 32).unwrap_or(character)),
        _ => {}
    }
    for lower in character.to_lowercase() {
        match lower {
            'ß' => {
                emit('s');
                emit('s');
            }
            'ς' => emit('σ'),
            _ => decompose_canonical(lower, |part| {
                if canonical_combining_class(part) == 0 {
                    emit(part);
                }
            }),
        }
    }
}

pub(crate) fn fold(text: &str) -> String {
    if text.is_ascii() {
        return text.to_ascii_lowercase();
    }
    let mut folded = String::with_capacity(text.len());
    for character in text.chars() {
        fold_character(character, |part| folded.push(part));
    }
    folded
}

fn is_in_a_word(character: char) -> bool {
    matches!(character, 'a'..='z' | 'а'..='я') || character.is_alphanumeric()
}

/// The words of folded text.
pub(crate) fn words(folded: &str) -> impl Iterator<Item = &str> {
    folded
        .split(|character: char| !is_in_a_word(character))
        .filter(|word| !word.is_empty())
}

/// A text with its folded form, so that what is found in one can be shown in
/// the other. Positions count characters.
pub(crate) struct Folded {
    pub(crate) characters: Vec<char>,
    folded: Vec<char>,
    /// Which character each folded one comes from.
    origins: Vec<usize>,
}

impl Folded {
    pub(crate) fn new(text: &str) -> Self {
        let characters: Vec<char> = text.chars().collect();
        let mut folded = Vec::with_capacity(characters.len());
        let mut origins = Vec::with_capacity(characters.len());
        for (at, character) in characters.iter().enumerate() {
            fold_character(*character, |part| {
                folded.push(part);
                origins.push(at);
            });
        }
        Self {
            characters,
            folded,
            origins,
        }
    }

    /// Every place `term`, itself folded, stands in the text, looked for as
    /// far as somebody asks.
    pub(crate) fn ranges<'a>(&'a self, term: &str) -> impl Iterator<Item = Range<usize>> + 'a {
        let term: Vec<char> = term.chars().collect();
        let mut at = 0;
        std::iter::from_fn(move || {
            while !term.is_empty() && at + term.len() <= self.folded.len() {
                if self.folded[at..at + term.len()] == term[..] {
                    let found = self.origin(at..at + term.len());
                    at += term.len();
                    return Some(found);
                }
                at += 1;
            }
            None
        })
    }

    /// Every word of the text, folded, and where it stands.
    pub(crate) fn words(&self) -> Vec<(String, Range<usize>)> {
        let mut words = Vec::new();
        let mut start = 0;
        for at in 0..=self.folded.len() {
            if self.folded.get(at).is_some_and(|c| is_in_a_word(*c)) {
                continue;
            }
            if start < at {
                words.push((
                    self.folded[start..at].iter().collect(),
                    self.origin(start..at),
                ));
            }
            start = at + 1;
        }
        words
    }

    /// The characters behind a folded range, the accents after the last one
    /// included.
    fn origin(&self, range: Range<usize>) -> Range<usize> {
        let next = self.origins.get(range.end);
        let end = next.copied().unwrap_or(self.characters.len());
        self.origins[range.start]..end.max(self.origins[range.end - 1] + 1)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capitals_and_accents_do_not_matter() {
        assert_eq!(fold("Ещё ПРИЁМ, мой"), "еще прием, мои");
        let every: String = ('А'..='я').collect();
        let (small, large) = every.split_at(every.len() / 2);
        assert_eq!(fold(small), fold(large));
        assert_eq!(fold(large), large.replace('й', "и"));
        assert_eq!(fold("Straße Überprüfung"), "strasse uberprufung");
        assert_eq!(fold("שָׁלוֹם"), "שלום");
        assert_eq!(fold("Αναγνώριση ΦΩΝΉΣ φωνής"), "αναγνωριση φωνησ φωνησ");
    }

    #[test]
    fn what_is_found_is_shown_as_it_was_written() {
        let text = Folded::new("Die U\u{308}berweisung, straße.");
        let shown =
            |range: &Range<usize>| -> String { text.characters[range.clone()].iter().collect() };
        assert_eq!(shown(&text.ranges("u").next().unwrap()), "U\u{308}");
        assert_eq!(shown(&text.ranges("strasse").next().unwrap()), "straße");
        let words: Vec<String> = text.words().iter().map(|(_, at)| shown(at)).collect();
        assert_eq!(words, ["Die", "U\u{308}berweisung", "straße"]);
    }
}
