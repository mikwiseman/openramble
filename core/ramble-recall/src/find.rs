//! One search over everything that was said.
//!
//! What holds every word of the query comes first, newest first. What only
//! resembles it comes after, apart, so a guess never hides a match.

use std::collections::HashSet;

use serde::Serialize;

use crate::tokenize::tokenize;
use crate::{DocumentKind, RecallDocument, RecallIndex};

/// How many resembling results are worth reading.
const RELATED: usize = 6;
/// A result that shares no word with the query must resemble it this much.
const RESEMBLANCE: f32 = 0.34;

/// Words that say how a question is asked, not what it is about.
const SMALL_WORDS: &[&str] = &[
    "a",
    "about",
    "an",
    "and",
    "are",
    "as",
    "at",
    "be",
    "but",
    "by",
    "can",
    "did",
    "do",
    "does",
    "for",
    "from",
    "had",
    "has",
    "have",
    "how",
    "i",
    "in",
    "is",
    "it",
    "me",
    "my",
    "of",
    "on",
    "or",
    "our",
    "say",
    "said",
    "she",
    "he",
    "that",
    "the",
    "their",
    "they",
    "this",
    "to",
    "was",
    "we",
    "were",
    "what",
    "when",
    "where",
    "which",
    "who",
    "why",
    "will",
    "with",
    "you",
    "your",
    "а",
    "без",
    "был",
    "была",
    "были",
    "было",
    "в",
    "во",
    "где",
    "для",
    "до",
    "его",
    "ее",
    "если",
    "же",
    "за",
    "и",
    "из",
    "или",
    "их",
    "к",
    "как",
    "какой",
    "когда",
    "кто",
    "ли",
    "меня",
    "мне",
    "мы",
    "на",
    "не",
    "о",
    "об",
    "он",
    "она",
    "они",
    "от",
    "по",
    "почему",
    "про",
    "с",
    "сказал",
    "со",
    "так",
    "там",
    "то",
    "ты",
    "у",
    "что",
    "чтобы",
    "это",
    "я",
];

/// One dictation or recording that was found.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Hit {
    pub id: String,
    pub kind: DocumentKind,
    /// The words around the match.
    pub snippet: String,
    /// Where in the sound they are said, where that is known.
    pub start_ms: Option<u64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Found {
    pub exact: Vec<Hit>,
    pub related: Vec<Hit>,
}

/// Searches `documents` for `query`.
pub fn find(documents: Vec<RecallDocument>, query: &str) -> Found {
    let asked = tokenize(query);
    if asked.is_empty() {
        return Found::default();
    }
    let mut exact: Vec<&RecallDocument> = documents
        .iter()
        .filter(|document| holds_all(document, &asked))
        .collect();
    exact.sort_by(|one, two| {
        two.created_at_ms
            .cmp(&one.created_at_ms)
            .then_with(|| one.id.cmp(&two.id))
    });
    let exact: Vec<Hit> = exact
        .into_iter()
        .map(|document| best_place(document, &asked))
        .collect();

    let about: Vec<String> = asked
        .into_iter()
        .filter(|word| !SMALL_WORDS.contains(&word.as_str()))
        .collect();
    let mut related = Vec::new();
    if !about.is_empty() {
        let known: HashSet<String> = exact.iter().map(|hit| hit.id.clone()).collect();
        let mut index = RecallIndex::new();
        for document in documents {
            if !known.contains(&document.id) {
                index.upsert(document);
            }
        }
        let mut seen = HashSet::new();
        for passage in index.search(&about.join(" "), RELATED * 4) {
            let shares_a_word = passage.lexical_score > 0.0;
            if related.len() < RELATED
                && (shares_a_word || passage.semantic_score >= RESEMBLANCE)
                && seen.insert(passage.document_id.clone())
            {
                let document = index.document(&passage.document_id);
                let Some(document) = document else { continue };
                related.push(Hit {
                    start_ms: (!document.words.is_empty()).then_some(passage.t0_ms),
                    kind: document.kind,
                    id: passage.document_id,
                    snippet: passage.snippet,
                });
            }
        }
    }
    Found { exact, related }
}

fn holds_all(document: &RecallDocument, asked: &[String]) -> bool {
    let said = tokenize(&format!("{} {}", document.title, document.text)).join(" ");
    asked.iter().all(|word| said.contains(word.as_str()))
}

/// The passage of `document` that holds the most of what was asked.
fn best_place(document: &RecallDocument, asked: &[String]) -> Hit {
    let mut best: Option<(usize, String, u64)> = None;
    for (snippet, start_ms) in crate::passages(document) {
        let said = tokenize(&snippet).join(" ");
        let count = asked
            .iter()
            .filter(|word| said.contains(word.as_str()))
            .count();
        if best.as_ref().is_none_or(|(most, ..)| count > *most) {
            best = Some((count, snippet, start_ms));
        }
    }
    let (snippet, start_ms) = best.map_or_else(
        || (document.text.clone(), 0),
        |(_, snippet, start)| (snippet, start),
    );
    Hit {
        id: document.id.clone(),
        kind: document.kind,
        snippet,
        start_ms: (!document.words.is_empty()).then_some(start_ms),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::WordSpan;

    fn dictation(id: &str, at: i64, text: &str) -> RecallDocument {
        RecallDocument {
            id: id.into(),
            title: String::new(),
            kind: DocumentKind::Ramble,
            created_at_ms: at,
            text: text.into(),
            words: Vec::new(),
            speaker: None,
            tags: Vec::new(),
        }
    }

    fn ids(hits: &[Hit]) -> Vec<&str> {
        hits.iter().map(|hit| hit.id.as_str()).collect()
    }

    #[test]
    fn every_word_comes_first_and_newest_first() {
        let found = find(
            vec![
                dictation("old", 1, "The invoice for Anna is ready."),
                dictation("new", 3, "Anna asked about the invoice again."),
                dictation("half", 2, "Send the invoice to the printer."),
                dictation("other", 4, "Buy oranges and bread."),
            ],
            "invoice anna",
        );
        assert_eq!(ids(&found.exact), ["new", "old"]);
        assert_eq!(ids(&found.related), ["half"]);
        // A dictation has no word timings, so no time is made up for it.
        assert!(found.exact.iter().all(|hit| hit.start_ms.is_none()));
    }

    #[test]
    fn small_words_of_a_question_match_nothing_by_themselves() {
        let found = find(
            vec![
                dictation("doors", 1, "The doors open at nine."),
                dictation("noise", 2, "What did you say about it, and when?"),
            ],
            "When did we say the doors open?",
        );
        assert_eq!(ids(&found.related), ["doors"]);
        assert_eq!(find(vec![dictation("a", 1, "Hello.")], "и что").related, []);
    }

    #[test]
    fn russian_forms_and_accents_are_found() {
        let found = find(
            vec![
                dictation("yo", 1, "Пётр принёс договор."),
                dictation("form", 2, "По договору всё готово."),
            ],
            "договор петр",
        );
        assert_eq!(ids(&found.exact), ["yo"]);
        assert_eq!(ids(&found.related), ["form"]);
    }

    #[test]
    fn a_recording_opens_where_the_words_are_said() {
        let mut meeting = dictation("m", 1, "We begin. The budget is final.");
        meeting.kind = DocumentKind::Meeting;
        meeting.words = ["We", "begin.", "The", "budget", "is", "final."]
            .iter()
            .enumerate()
            .map(|(at, word)| WordSpan {
                text: (*word).into(),
                t0_ms: at as u64 * 10_000,
                t1_ms: at as u64 * 10_000 + 500,
            })
            .collect();
        let found = find(vec![meeting], "budget");
        assert_eq!(found.exact[0].start_ms, Some(20_000));
        assert_eq!(found.exact[0].snippet, "The budget is final.");
    }
}
