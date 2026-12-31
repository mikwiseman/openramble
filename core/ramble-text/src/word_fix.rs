//! Putting one word of a written text right.
//!
//! Port of `WordFix` in `Packages/DictationCore/Sources/DictationCore/WordFix.swift`.
//! Words are what stands between white space, counted from the beginning, and
//! the marks around a word stay when it is written anew.

/// The marks before a word, the word, and the marks after it.
fn split(token: &str) -> (&str, &str, &str) {
    let rest = token.trim_start_matches(|c: char| !c.is_alphanumeric());
    let core = rest.trim_end_matches(|c: char| !c.is_alphanumeric());
    let before = token.len() - rest.len();
    (&token[..before], core, &rest[core.len()..])
}

/// `text` with its `index`-th word written as `written`, and the word that
/// stood there. `None` where there is no such word, or nothing to write.
pub fn rewrite(text: &str, index: usize, written: &str) -> Option<(String, String)> {
    let written = written.trim();
    let token = text.split_whitespace().nth(index)?;
    let (before, heard, after) = split(token);
    if written.is_empty() {
        return None;
    }
    // A standalone mark is itself the selection, with no punctuation around it.
    let (before, heard, after) = if heard.is_empty() {
        ("", token, "")
    } else {
        (before, heard, after)
    };
    let at = token.as_ptr() as usize - text.as_ptr() as usize;
    let (start, end) = (&text[..at], &text[at + token.len()..]);
    Some((
        format!("{start}{before}{written}{after}{end}"),
        heard.to_string(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_word_loses_the_marks_around_it() {
        assert_eq!(split("“Rambel,”"), ("“", "Rambel", ",”"));
        assert_eq!(split("WaiWai"), ("", "WaiWai", ""));
        assert_eq!(split("don’t."), ("", "don’t", "."));
        assert_eq!(split("—"), ("—", "", ""));
    }

    /// The Swift test's own case, and its Russian and Hebrew neighbours.
    #[test]
    fn one_word_is_rewritten_and_everything_around_it_stays() {
        let fixed = |text, index, written| rewrite(text, index, written).map(|(text, _)| text);
        assert_eq!(
            rewrite("Hello rambel,\n\nI love Rambel!", 1, "OpenRamble"),
            Some((
                "Hello OpenRamble,\n\nI love Rambel!".into(),
                "rambel".into()
            ))
        );
        assert_eq!(
            fixed("Пишу «постгерз».", 1, " Postgres "),
            Some("Пишу «Postgres».".into())
        );
        assert_eq!(fixed("ליד סנטרי.", 1, "Sentry"), Some("ליד Sentry.".into()));
    }

    #[test]
    fn a_standalone_mark_is_the_whole_selection() {
        assert_eq!(
            rewrite("one — two", 1, "or"),
            Some(("one or two".into(), "—".into()))
        );
        assert_eq!(
            rewrite("one — two", 1, "—"),
            Some(("one — two".into(), "—".into()))
        );
    }

    #[test]
    fn a_word_that_is_not_there_changes_nothing() {
        assert_eq!(rewrite("one two", 2, "three"), None);
        assert_eq!(rewrite("one two", 1, "  "), None);
        assert_eq!(rewrite("", 0, "word"), None);
    }
}
