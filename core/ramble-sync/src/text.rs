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
    /// The paste was sent to where the cursor is. Whether the program there
    /// took it, nobody can tell.
    Written,
    /// They could not land, and wait on the other screen.
    Waits,
    /// The person does not let this device write there.
    Refused,
    /// Somebody dictates there, other words wait, or the screen is locked.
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

fn is_break(letter: char) -> bool {
    matches!(letter, '\t'..='\r' | '\u{85}' | '\u{2028}' | '\u{2029}')
}

/// Signs that nobody sees: what Unicode lets a program ignore, and the empty
/// letter of Braille.
#[rustfmt::skip]
fn is_hidden(letter: char) -> bool {
    letter.is_control()
        || matches!(letter,
            '\u{ad}' | '\u{34f}' | '\u{61c}' | '\u{115f}' | '\u{1160}' | '\u{17b4}' | '\u{17b5}'
            | '\u{180b}'..='\u{180f}' | '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}'
            | '\u{2060}'..='\u{206f}' | '\u{2800}' | '\u{3164}' | '\u{fe00}'..='\u{fe0f}'
            | '\u{feff}' | '\u{ffa0}' | '\u{fff0}'..='\u{fffb}' | '\u{1bca0}'..='\u{1bca3}'
            | '\u{1d173}'..='\u{1d17a}' | '\u{e0000}'..='\u{e0fff}')
}

/// A picture that a sign after it can turn into a letter, and back.
#[rustfmt::skip]
fn is_picture(letter: char) -> bool {
    matches!(letter,
        '©' | '®' | '‼' | '⁉' | '™' | 'ℹ' | '\u{2190}'..='\u{2bff}' | '〰' | '〽' | '㊗' | '㊙'
        | '\u{1f000}'..='\u{1faff}')
}

/// What joiners are for: Arabic and Indian scripts, and pictures.
fn is_joined(letter: char) -> bool {
    matches!(letter, '\u{600}'..='\u{dff}' | '\u{1000}'..='\u{109f}' | '\u{1780}'..='\u{18af}' | '\u{fe0f}')
        || is_picture(letter)
}

/// `text` without the signs that nobody sees: a person could not know that they
/// are there. A joiner or the colour of an emoji stays where it does something,
/// and only one of them. Line breaks stay for the caller.
pub(crate) fn seen(text: &str) -> String {
    let mut seen = String::new();
    let mut letters = text.chars().peekable();
    while let Some(letter) = letters.next() {
        let is_joiner = |one| matches!(one, '\u{200c}' | '\u{200d}');
        let before = seen.chars().next_back();
        let before = before.filter(|&one| !one.is_whitespace() && !is_joiner(one));
        let after = letters.peek().copied();
        let stays = match (letter, before) {
            _ if is_break(letter) => true,
            (_, Some(before)) if is_joiner(letter) => {
                is_joined(before) || after.is_some_and(is_joined)
            }
            ('\u{fe0e}' | '\u{fe0f}', Some(before)) => {
                is_picture(before) || after == Some('\u{20e3}')
            }
            _ => !is_hidden(letter),
        };
        if stays {
            seen.push(letter);
        }
    }
    seen
}

/// `text` as one paragraph that does nothing but stand there. A line break is
/// Enter in a terminal and in many chats, so it becomes a space, and so does a
/// tab.
///
/// Nothing when no word is left, or an error when there are too many.
pub(crate) fn one_paragraph(text: &str) -> Result<Option<String>, Fate> {
    let mut paragraph = String::new();
    let mut count = 0;
    let mut breaks = false;
    for letter in seen(text).chars() {
        if is_break(letter) {
            breaks = true;
            continue;
        }
        if breaks && letter == ' ' {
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
            "e\u{301} 5\u{a0}km",
            // The joiners that a script or an emoji is written with.
            "می\u{200c}خواهم PDF\u{200c}ها",
            "क्\u{200d}ष ശ്രീ അവന്\u{200d}",
            "👩\u{200d}💻 ❤\u{fe0f}\u{200d}🔥 1\u{fe0f}\u{20e3} ☎\u{fe0e}",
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
        let hidden = "\u{ad}\u{34f}\u{61c}\u{115f}\u{1160}\u{17b4}\u{180e}\u{200b}\u{200e}\u{200f}\
                      \u{2060}\u{2800}\u{3164}\u{fe00}\u{ffa0}\u{fff9}\u{1d173}\u{e0001}\u{e0100}\u{e01ef}";
        for sign in hidden.chars() {
            assert_eq!(plain(&format!("a{sign}b")), "ab", "{sign:?}");
        }
        // A joiner where nothing is joined says something that nobody sees.
        assert_eq!(plain("r\u{200d}m\u{200c} -\u{fe0f}f 1\u{fe0f}"), "rm -f 1");
        assert_eq!(
            plain("\u{200c}می\u{200c}\u{200d}\u{200c}خواهم"),
            "می\u{200c}خواهم"
        );
        assert_eq!(one_paragraph("\u{200d}\n\u{200c}\u{fe0f}"), Ok(None));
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
