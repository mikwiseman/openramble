//! Going on with a dictation: for how long it can be done, and what it makes.
//!
//! Speaking again within the window adds to the end of the same dictation
//! rather than starting a new one.

/// A dictation can be continued for 45 minutes after its last part.
pub const CONTINUATION_WINDOW_SECS: f64 = 45.0 * 60.0;

/// Whether what is said at `now_secs` can go on with a dictation whose last
/// part was said at `last_part_secs`. A clock set back allows nothing.
pub fn can_continue(last_part_secs: f64, now_secs: f64) -> bool {
    let since = now_secs - last_part_secs;
    since.is_finite() && (0.0..=CONTINUATION_WINDOW_SECS).contains(&since)
}

/// The words of the dictation with the new part after them, as a paragraph of
/// its own.
pub fn joined_words(first: &str, part: &str) -> String {
    [first.trim(), part.trim()]
        .into_iter()
        .filter(|words| !words.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_dictation_can_be_continued_for_45_minutes_after_its_last_part() {
        assert!(can_continue(1_000.0, 1_000.0));
        assert!(can_continue(1_000.0, 1_000.0 + 45.0 * 60.0));
        assert!(!can_continue(1_000.0, 1_000.0 + 45.0 * 60.0 + 1.0));
        assert!(!can_continue(1_000.0, 999.0), "the clock was set back");
        assert!(!can_continue(f64::NAN, 1_000.0));
    }

    #[test]
    fn the_new_part_is_a_paragraph_after_the_words() {
        assert_eq!(
            joined_words("First thought. ", " And one more."),
            "First thought.\n\nAnd one more."
        );
        assert_eq!(joined_words("", "Only this."), "Only this.");
    }
}
