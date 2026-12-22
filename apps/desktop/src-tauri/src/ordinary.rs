//! Whether a heard word is one people say all the time.
//!
//! A word that is put right can also become a rule for every later dictation.
//! That is right for a mishearing and wrong for "their", which would never be
//! written again. Neither Windows nor Linux has a spelling list to ask on every
//! computer, so the answer is Android's, from the same list: every word of up
//! to four letters, and the common longer ones.

use std::collections::HashSet;
use std::sync::OnceLock;

/// The one place where the list is kept.
const ANDROID: &str =
    include_str!("../../../android/app/src/main/java/com/waiwai/openramble/model/OrdinaryWords.kt");
const SHORT: usize = 4;

pub fn is_ordinary(word: &str) -> bool {
    static LONGER: OnceLock<HashSet<&str>> = OnceLock::new();
    let longer = LONGER.get_or_init(|| {
        let list = ANDROID.split_once("LONGER = \"\"\"").map(|(_, rest)| rest);
        let list = list.and_then(|rest| rest.split("\"\"\"").next());
        list.unwrap_or_default().split_whitespace().collect()
    });
    let plain = word.trim().to_lowercase().replace('’', "'");
    plain.chars().count() <= SHORT || longer.contains(plain.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_words_are_androids() {
        assert!(ANDROID.contains(&format!("SHORT = {SHORT}\n")));
        for word in ["их", "Their", "couldn’t", "сегодня", "zwischen", "שלושה"] {
            assert!(is_ordinary(word), "{word}");
        }
        // "lowercase" stands in the file, beside the list and not in it.
        for word in ["постгерз", "githab", "Rambel", "lowercase"] {
            assert!(!is_ordinary(word), "{word}");
        }
    }
}
