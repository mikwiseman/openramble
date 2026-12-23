//! Tells Russian from the other Cyrillic languages the recognizer writes.
//!
//! Ported from `CyrillicLanguage.swift`, which is the specification. The
//! stages that read Russian (numbers in digits, ё, spoken punctuation) leave a
//! text alone when it has a letter Russian does not use (Ukrainian і, ї, є, ґ,
//! Belarusian ў, Serbian and Macedonian letters), a ъ before a consonant as
//! Bulgarian writes it ("със", "път"), or a common Bulgarian word that Russian
//! does not have ("това", "ще", "още").

use crate::letters::lowercase;

/// Whether `text` is written in a Cyrillic language other than Russian.
pub fn is_not_russian(text: &str) -> bool {
    let mut previous: Option<char> = None;
    for c in text.chars() {
        if is_other_letter(c) {
            return true;
        }
        if matches!(previous, Some('ъ' | 'Ъ'))
            && is_russian_letter(c)
            && !AFTER_HARD_SIGN.contains(&c)
        {
            return true;
        }
        previous = Some(c);
    }
    let lower = lowercase(text);
    if !lower.chars().any(is_russian_letter) {
        return false;
    }
    lower
        .split(|c: char| !is_russian_letter(c))
        .any(|word| BULGARIAN_WORDS.contains(&word))
}

pub(crate) fn is_russian_letter(c: char) -> bool {
    ('\u{0410}'..='\u{044F}').contains(&c) || c == '\u{0401}' || c == '\u{0451}'
}

/// A Cyrillic letter that Russian does not use. U+0482 to U+0489 are a sign
/// and combining marks, not letters.
fn is_other_letter(c: char) -> bool {
    ('\u{0400}'..='\u{052F}').contains(&c)
        && !is_russian_letter(c)
        && !('\u{0482}'..='\u{0489}').contains(&c)
}

const AFTER_HARD_SIGN: &[char] = &['е', 'ё', 'ю', 'я', 'и', 'Е', 'Ё', 'Ю', 'Я', 'И'];

/// Common Bulgarian words that are not Russian words. The ones with a ъ
/// ("със", "във", "съм", "който") are found by the rule above.
#[rustfmt::skip]
const BULGARIAN_WORDS: &[&str] = &[
    "това", "тази", "този", "тези", "ще", "още", "сме", "сте", "защото", "какво", "нещо", "нищо",
    "които", "обаче", "днес", "утре", "ние", "вие", "нея",
];

#[cfg(test)]
mod tests {
    use super::is_not_russian;

    #[test]
    fn tells_russian_from_ukrainian_and_bulgarian() {
        for russian in [
            "Встретимся в среду в три?",
            "Объявление в подъезде, съёмка в сверхъизысканном стиле.",
            "«Коммерсантъ» пишет об этом.",
            "Can we meet on Wednesday at three?",
            "",
        ] {
            assert!(!is_not_russian(russian), "{russian}");
        }
        for other in [
            "Можемо зустрітися в середу о третій?",
            "Ще се видим в сряда.",
            "Това е черен котел.",
            "Отиваме към България със кола.",
            "Ў Мінску",
        ] {
            assert!(is_not_russian(other), "{other}");
        }
    }
}
