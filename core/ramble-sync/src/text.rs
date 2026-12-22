//! Words that one device writes on another one.
//!
//! Whoever holds the sending device types on the other one, so what may arrive
//! there is decided here, and both sides ask: the one that sends, so that the
//! person hears why nothing was sent, and the one that writes, because it
//! believes nobody.

use serde::{Deserialize, Serialize};

/// More than ten minutes of speech have.
const MOST_LETTERS: usize = 10_000;

/// What became of the words that the person sent to another device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Fate {
    /// They are on their way.
    Sending,
    /// The other device asks its person whether this one may write there.
    Asks,
    /// They were pasted where the cursor is.
    Written,
    /// They could not land, and wait on the other screen.
    Waits,
    /// The person does not let this device write there.
    Refused,
    /// Somebody dictates there, or another question is open.
    Busy,
    /// The other device is not near. It has nothing of them.
    NotReached,
    /// They were sent, and no answer came. They may be there.
    NoAnswer,
    /// The other device has a Ramble that cannot do this yet.
    Old,
    /// More than a dictation has. Nothing was sent.
    TooLong,
}

impl Fate {
    /// Whether the device that writes may say this. The rest is for the one that
    /// sends to find out.
    pub(crate) fn is_answer(self) -> bool {
        self == Self::Asks || self.is_last_answer()
    }

    pub(crate) fn is_last_answer(self) -> bool {
        matches!(
            self,
            Self::Written | Self::Waits | Self::Refused | Self::Busy
        )
    }

    /// Whether something can still become of them.
    pub(crate) fn is_open(self) -> bool {
        matches!(self, Self::Sending | Self::Asks)
    }
}

/// `text` as one paragraph that does nothing but stand there. A line break is
/// Enter in a terminal and in many chats, so it becomes a space, and so does a
/// tab. Signs that nobody sees are taken out: a person could not know that they
/// were there. The joiners that Persian, Hindi and emoji are written with stay.
///
/// Nothing when no word is left, or an error when there are too many.
pub(crate) fn one_paragraph(text: &str) -> Result<Option<String>, Fate> {
    let is_break = |letter| matches!(letter, '\t'..='\r' | '\u{85}' | '\u{2028}' | '\u{2029}');
    let is_hidden = |letter: char| {
        letter.is_control()
            || matches!(letter,
                '\u{ad}' | '\u{200b}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}'
                | '\u{feff}' | '\u{fff9}'..='\u{fffb}' | '\u{e0000}'..='\u{e007f}')
    };
    let mut paragraph = String::new();
    let mut count = 0;
    let mut breaks = false;
    for letter in text.chars() {
        if is_break(letter) {
            breaks = true;
            continue;
        }
        if is_hidden(letter) || (breaks && letter == ' ') {
            continue;
        }
        if std::mem::take(&mut breaks) && !paragraph.ends_with(' ') {
            paragraph.push(' ');
            count += 1;
        }
        paragraph.push(letter);
        count += 1;
        if count > MOST_LETTERS {
            return Err(Fate::TooLong);
        }
    }
    let paragraph = paragraph.trim();
    Ok((!paragraph.is_empty()).then(|| paragraph.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plain(text: &str) -> String {
        one_paragraph(text).unwrap().unwrap_or_default()
    }

    #[test]
    fn words_stay_as_they_were_said() {
        for said in [
            "I'll be ten minutes late. Start without me!",
            "Ещё раз: 14:30, «Вокзал».",
            "می\u{200c}خواهم",
            "👩\u{200d}💻 e\u{301} 5\u{a0}km",
        ] {
            assert_eq!(plain(said), said);
        }
    }

    #[test]
    fn nothing_in_it_presses_a_key() {
        assert_eq!(plain("rm -rf x\n"), "rm -rf x");
        assert_eq!(
            plain("\r\none\r\n\r\n two \t\n three\u{2029}four\u{85}"),
            "one two three four"
        );
        assert_eq!(plain("a\u{1b}[201~\u{3}b\u{8}\u{7f}"), "a[201~b");
        assert!(!plain("a\u{9b}31mb\nc\u{0}").contains(char::is_control));
    }

    #[test]
    fn nothing_in_it_is_out_of_sight() {
        assert_eq!(
            plain("pay \u{202e}100\u{2066} \u{200b}now\u{e0041}\u{feff}"),
            "pay 100 now"
        );
        assert_eq!(one_paragraph(" \n\u{200b}\u{7}"), Ok(None));
    }

    #[test]
    fn there_is_a_longest_text() {
        assert_eq!(
            plain(&"я".repeat(MOST_LETTERS)).chars().count(),
            MOST_LETTERS
        );
        assert_eq!(
            one_paragraph(&"я".repeat(MOST_LETTERS + 1)),
            Err(Fate::TooLong)
        );
    }
}
