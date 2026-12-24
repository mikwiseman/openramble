//! The search over everything that was said, on this device alone.
//!
//! A port of `LocalRambleRecall.swift`, which is where its rules are decided.
//!
//! 1. The words typed are split on spaces. Words that carry no meaning of
//!    their own ("what did we say about…") are ignored, unless nothing else
//!    was typed.
//! 2. *Exact*: every word left is somewhere in the text or the title, in any
//!    order, whatever its capitals and accents. Newest first.
//! 3. *Related*: some of the words are there, or words spelled close to them:
//!    another ending, a slip of the finger. The rarer a found word is in this
//!    library, the more it counts.
//! 4. *Misheard*: words that sound like the ones typed, in Latin or Cyrillic
//!    letters, also over the seam of two or three words: "open bowel" for
//!    OpenBao, "кубернетис" for Kubernetes. They stand among the related ones.

mod find;
mod passage;
mod sound;
mod stop_words;
mod text;

use serde::{Deserialize, Serialize};

pub use crate::find::find;

/// A stretch of speech whose start is known: a word, or a whole line of a
/// transcript when single words have no time of their own.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Span {
    pub text: String,
    pub start_ms: u64,
}

/// One dictation or recording, as search reads it.
#[derive(Debug, Clone, PartialEq, Eq, Default, Deserialize)]
pub struct Document {
    pub id: String,
    /// A name the person can see and search by. Dictations have none.
    #[serde(default)]
    pub title: String,
    pub created_at_ms: i64,
    pub text: String,
    /// When its parts were said, in order. Empty when nobody knows.
    #[serde(default)]
    pub spans: Vec<Span>,
}

/// One dictation or recording that was found, with the few lines around the
/// place, on one line.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Hit {
    pub id: String,
    pub snippet: String,
    /// Where the found words are in `snippet`, in order and never
    /// overlapping. Counted the way JavaScript, Kotlin and Swift's `NSRange`
    /// count: in UTF-16 units.
    pub matches: Vec<(usize, usize)>,
    /// When the first found word was said, where that is known. It is never
    /// estimated.
    pub start_ms: Option<u64>,
}

/// Whether `word` only holds sentences together, as "in", "но" and "und" do,
/// in the language of the words `around` it. A name never is such a word.
pub fn is_little_word(word: &str, around: &str) -> bool {
    let (word, around) = (text::fold(word), text::fold(around));
    let said = text::words(&around).chain([word.as_str()]);
    stop_words::ignored(said).contains(word.as_str())
}

/// What one search field finds.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Found {
    /// Everything that holds every word typed, newest first.
    pub exact: Vec<Hit>,
    /// What says something close to it, the closest first. Nothing is in both.
    pub related: Vec<Hit>,
}

/// [`find`] over documents given as JSON, with what it found as JSON.
pub fn find_json(documents_json: &str, query: &str) -> Result<String, serde_json::Error> {
    let documents: Vec<Document> = serde_json::from_str(documents_json)?;
    serde_json::to_string(&find(&documents, query))
}

#[cfg(test)]
mod tests {
    use super::is_little_word;

    #[test]
    fn little_words_are_known_by_the_language_around_them() {
        for (word, around) in [
            ("In", "were replaced by iron wheels"),
            ("Но", "более тридцати человек были ранены"),
            ("Das", "Es ist der höchste Gipfel und"),
        ] {
            assert!(is_little_word(word, around), "{word}");
        }
        for (word, around) in [
            ("Timbuktu", "its relative inaccessibility"),
            ("Арман", "и толкали, рассказал"),
            // A little word in English, and a name in German.
            ("Will", "Das ist der Sohn von"),
            ("", "and"),
        ] {
            assert!(!is_little_word(word, around), "{word}");
        }
    }
}
