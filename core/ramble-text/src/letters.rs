//! What a letter is, and its small form, answered quickly.
//!
//! The standard library looks every character past ASCII up in packed tables,
//! and the text steps ask about each letter of a dictation many times over: an
//! hour of Russian spent more than a third of its time in those tables. The
//! answers here are the same ones. ASCII and the Cyrillic block the languages
//! of Ramble use are decided by comparing numbers, and everything else still
//! goes to the standard library.

/// A letter of any script.
pub(crate) fn is_letter(character: char) -> bool {
    match character {
        '\0'..='\u{7F}' => character.is_ascii_alphabetic(),
        // Russian, Ukrainian, Bulgarian, Serbian: letters without a gap.
        '\u{0400}'..='\u{0481}' => true,
        other => other.is_alphabetic(),
    }
}

/// What a word boundary must not sit inside: `\p{L}` and `\p{N}` in Swift.
pub(crate) fn is_word_character(character: char) -> bool {
    match character {
        '\0'..='\u{7F}' => character.is_ascii_alphanumeric(),
        '\u{0400}'..='\u{0481}' => true,
        other => other.is_alphanumeric(),
    }
}

pub(crate) fn is_capital(character: char) -> bool {
    match character {
        '\0'..='\u{7F}' => character.is_ascii_uppercase(),
        '\u{0400}'..='\u{042F}' => true,
        '\u{0430}'..='\u{045F}' => false,
        other => other.is_uppercase(),
    }
}

/// The small form of a character whose small form is known without a table.
fn small(character: char) -> Option<char> {
    let ahead = match character {
        '\0'..='\u{7F}' => return Some(character.to_ascii_lowercase()),
        '\u{0400}'..='\u{040F}' => 0x50,
        '\u{0410}'..='\u{042F}' => 0x20,
        '\u{0430}'..='\u{045F}' => 0,
        _ => return None,
    };
    char::from_u32(character as u32 + ahead)
}

/// The same as `text.to_lowercase()`.
pub(crate) fn lowercase(text: &str) -> String {
    // The one letter whose small form depends on its place in the word.
    if text.contains('Σ') {
        return text.to_lowercase();
    }
    lowercase_each(text.chars())
}

/// The small form of every character for itself, wherever it stands.
pub(crate) fn lowercase_each(characters: impl Iterator<Item = char>) -> String {
    // Cyrillic letters take two bytes each.
    let mut lower = String::with_capacity(characters.size_hint().1.unwrap_or(0));
    for character in characters {
        match small(character) {
            Some(character) => lower.push(character),
            None => lower.extend(character.to_lowercase()),
        }
    }
    lower
}

/// Whether two characters differ in nothing but their size.
pub(crate) fn same_letter(a: char, b: char) -> bool {
    if a == b {
        return true;
    }
    match (small(a), small(b)) {
        (Some(a), Some(b)) => a == b,
        _ => a.to_lowercase().eq(b.to_lowercase()),
    }
}

/// The first character of the small form.
pub(crate) fn first_small(character: char) -> char {
    small(character)
        .or_else(|| character.to_lowercase().next())
        .unwrap_or(character)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_character_gets_the_answer_of_the_standard_library() {
        for character in '\0'..=char::MAX {
            assert_eq!(is_letter(character), character.is_alphabetic());
            assert_eq!(
                is_word_character(character),
                character.is_alphabetic() || character.is_numeric()
            );
            assert_eq!(is_capital(character), character.is_uppercase());
            assert_eq!(
                Some(first_small(character)),
                character.to_lowercase().next()
            );
            let text = character.to_string();
            assert_eq!(lowercase(&text), text.to_lowercase());
            assert_eq!(
                lowercase_each(text.chars()),
                character.to_lowercase().to_string()
            );
        }
    }

    #[test]
    fn two_characters_are_the_same_letter_when_their_small_forms_are() {
        // Every pair of the scripts people dictate in, and the odd ones: the
        // Kelvin sign, the dotted capital I, the long s, the sharp s, sigmas.
        let mut characters: Vec<char> = ('\0'..='\u{52F}').collect();
        characters.extend("\u{212A}\u{0130}\u{017F}\u{1E9E}\u{FB01}\u{2160}\u{2170}".chars());
        for &a in &characters {
            for &b in &characters {
                assert_eq!(
                    same_letter(a, b),
                    a == b || a.to_lowercase().eq(b.to_lowercase()),
                    "{a:?} {b:?}"
                );
            }
        }
    }

    #[test]
    fn a_closing_sigma_keeps_its_own_form() {
        for text in [
            "ΟΔΟΣ",
            "ΟΔΟΣ и Да",
            "Да ΣΑΣ",
            "Ёлка ЇЖАК",
            "GROẞ",
            "İstanbul",
            "",
        ] {
            assert_eq!(lowercase(text), text.to_lowercase());
        }
    }
}
