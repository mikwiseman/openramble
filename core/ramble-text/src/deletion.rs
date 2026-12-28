//! What a dictionary entry that writes nothing takes out with its word.
//!
//! Left alone, the marks around the word meet: ", напиши завтра" and "решили,,
//! что". The weaker of the two belonged only to the word and goes with it. The
//! end of the sentence before stays, and a mark beside a word that stays is
//! that word's own.
//!
//! Mirrors `DictionaryDeletion.swift`.

const SENTENCE_END: u8 = 4;
const EDGE: u8 = 5;

/// Takes the word before `end` out. `output` is what stands before it by now;
/// the text goes on at the returned index.
pub(crate) fn take(text: &[char], end: usize, output: &mut String) -> usize {
    let Some(before) = weight_before(output) else {
        return end;
    };
    let mut right = end;
    while text.get(right).is_some_and(|&c| is_blank(c)) {
        right += 1;
    }
    let Some(after) = text
        .get(right)
        .map_or(Some(EDGE), |&c| weight(c, right == end))
    else {
        return end;
    };

    if before < after {
        if before < SENTENCE_END {
            output.truncate(output.trim_end_matches(is_blank).len());
            output.pop();
            output.truncate(output.trim_end_matches(is_blank).len());
        }
        return end;
    }
    if after == EDGE {
        return end;
    }
    right += 1;
    // "Короче...", "Короче?!"
    while after == SENTENCE_END
        && text
            .get(right)
            .is_some_and(|&c| weight(c, true) == Some(SENTENCE_END))
    {
        right += 1;
    }
    right
}

/// Whether a word right after `output` opens a sentence or a line.
pub(crate) fn opens_sentence(output: &str) -> bool {
    weight_before(output).is_some_and(|weight| weight >= SENTENCE_END)
}

/// `text` with a capital on its first word. "iPhone" and "wai.computer" keep
/// theirs.
pub(crate) fn capitalized(text: &str) -> String {
    let rest = text.trim_start();
    let word = rest
        .split(char::is_whitespace)
        .next()
        .unwrap_or_default()
        .trim_end_matches(|c: char| !c.is_alphabetic());
    // The dots of "ё" and the bow of "й" can stand on their own.
    let is_small = |c: char| {
        c.is_lowercase() || matches!(c, '-' | '\'' | '\u{2019}' | '\u{0300}'..='\u{036F}')
    };
    match word.chars().next() {
        Some(first) if word.chars().all(is_small) => {
            let blanks = &text[..text.len() - rest.len()];
            let tail = &rest[first.len_utf8()..];
            format!("{blanks}{}{tail}", first.to_uppercase())
        }
        _ => text.to_string(),
    }
}

fn weight_before(output: &str) -> Option<u8> {
    let trimmed = output.trim_end_matches(is_blank);
    trimmed
        .chars()
        .next_back()
        .map_or(Some(EDGE), |c| weight(c, trimmed.len() == output.len()))
}

/// How much a mark holds, from a comma to the edge of the text, of a line or of
/// a quote. `None` is a word, or what belongs to one.
fn weight(mark: char, is_attached: bool) -> Option<u8> {
    match mark {
        '\n' | '\r' | '\u{000B}' | '\u{000C}' | '\u{0085}' | '\u{2028}' | '\u{2029}' => Some(EDGE),
        ',' => Some(1),
        '—' | '–' => Some(2),
        '-' if !is_attached => Some(2),
        ';' | ':' => Some(3),
        '.' | '!' | '?' | '…' => Some(SENTENCE_END),
        '(' | ')' | '«' | '»' | '„' | '“' | '”' | '"' if is_attached => Some(EDGE),
        _ => None,
    }
}

fn is_blank(character: char) -> bool {
    matches!(character, ' ' | '\t')
}

#[cfg(test)]
mod tests {
    use crate::dictionary::{apply_exact, DictionaryReplacement};

    fn deleted(text: &str) -> String {
        let rules: Vec<DictionaryReplacement> = ["короче", "ох", "actually", "как бы"]
            .iter()
            .map(|spoken| DictionaryReplacement::new("id", *spoken, ""))
            .collect();
        let exact = apply_exact(&rules, text);
        exact.split_whitespace().collect::<Vec<_>>().join(" ")
    }

    #[test]
    fn pauses_before_hesitations_leave_one_pause_and_protect_identifiers() {
        for (heard, written) in [
            ("Ну вот ...короче ...я жду.", "Ну вот ...я жду."),
            ("We could ...actually ...keep it.", "We could ...keep it."),
            ("We could ...actually keep it.", "We could ... keep it."),
            ("wai.actually", "wai.actually"),
            ("cd ../actually", "cd ../actually"),
            ("See a..actually/file", "See a..actually/file"),
            ("See file..actually now.", "See file..actually now."),
            ("Set /...actually to zero.", "Set /...actually to zero."),
            ("We could ..actually keep it.", "We could .. keep it."),
            ("www.actually.com", "www.actually.com"),
            ("v1.2.actually", "v1.2.actually"),
            ("a...actually.7", "a...actually.7"),
        ] {
            assert_eq!(deleted(heard), written, "{heard}");
        }
    }

    #[test]
    fn the_mark_of_a_deleted_word_goes_with_it() {
        for (heard, written) in [
            ("Короче, напиши завтра.", "Напиши завтра."),
            (
                "Напиши завтра. Короче, я жду ответа.",
                "Напиши завтра. Я жду ответа.",
            ),
            ("Это важно, короче.", "Это важно."),
            ("Это важно, короче", "Это важно"),
            (
                "Мы решили, короче, что встреча завтра.",
                "Мы решили, что встреча завтра.",
            ),
            ("Как бы, короче, напиши завтра.", "Напиши завтра."),
            ("Короче, короче, напиши завтра.", "Напиши завтра."),
            (
                "Ответ простой, короче — напиши завтра.",
                "Ответ простой — напиши завтра.",
            ),
        ] {
            assert_eq!(deleted(heard), written);
        }
    }

    #[test]
    fn a_sentence_keeps_its_end_and_other_words_their_marks() {
        for (heard, written) in [
            (
                "Это важно. Короче... Напиши завтра.",
                "Это важно. Напиши завтра.",
            ),
            ("Это важно. Короче", "Это важно."),
            ("Это важно — короче.", "Это важно."),
            (
                "Он сказал, короче напиши завтра.",
                "Он сказал, напиши завтра.",
            ),
            (
                "Это важно. Короче, wai.computer работает.",
                "Это важно. wai.computer работает.",
            ),
            ("Короче-то некуда.", "Короче-то некуда."),
        ] {
            assert_eq!(deleted(heard), written);
        }
    }
}
