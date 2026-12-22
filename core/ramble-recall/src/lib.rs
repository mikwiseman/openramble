//! The search over everything that was said, on this device alone.
//!
//! [`find`] is what the apps call. Beneath it, [`RecallIndex`] ranks passages
//! by the words they share with the query and by how alike they look, so that
//! inflected forms and compound words are found in every language with no
//! model to download.

pub mod find;
pub mod semantic;
pub mod tokenize;

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

pub use crate::find::{find, Found, Hit};

use crate::semantic::{cosine_similarity, embed_tokens, SemanticVector};
use crate::tokenize::tokenize;

const BM25_K1: f32 = 1.5;
const BM25_B: f32 = 0.75;
const MAX_WORDS_PER_PASSAGE: usize = 36;
const MIN_SEMANTIC_ONLY_SCORE: f32 = 0.24;
const MIN_HYBRID_SCORE: f32 = 0.08;

/// One word with millisecond timestamps from the recognizer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordSpan {
    pub text: String,
    pub t0_ms: u64,
    pub t1_ms: u64,
}

/// Source document kind in the local recall index.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DocumentKind {
    Ramble,
    Meeting,
}

/// One indexed ramble or meeting transcript with optional word-level timings.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecallDocument {
    pub id: String,
    pub title: String,
    pub kind: DocumentKind,
    pub created_at_ms: i64,
    pub text: String,
    #[serde(default)]
    pub words: Vec<WordSpan>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speaker: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
}

/// One passage that resembles the query.
#[derive(Debug, Clone, PartialEq)]
pub struct Passage {
    pub document_id: String,
    /// Where it begins in the sound, or 0 where that is not known.
    pub t0_ms: u64,
    pub snippet: String,
    pub score: f32,
    pub lexical_score: f32,
    pub semantic_score: f32,
}

#[derive(Debug, Clone)]
struct IndexedPassage {
    document_id: String,
    t0_ms: u64,
    snippet: String,
    tokens: Vec<String>,
    term_freqs: HashMap<String, usize>,
    vector: SemanticVector,
}

fn ends_sentence(word: &str) -> bool {
    let trimmed = word.trim_end_matches(['"', '\'', ')', ']', '»', '”']);
    trimmed.ends_with(['.', '!', '?', '…', '\n'])
}

/// The sentences of a document with where each begins in its sound.
pub(crate) fn passages(doc: &RecallDocument) -> Vec<(String, u64)> {
    let mut raw_chunks: Vec<(String, u64)> = Vec::new();

    if !doc.words.is_empty() {
        let mut start = 0usize;
        for (i, w) in doc.words.iter().enumerate() {
            let chunk_len = i - start + 1;
            let at_end = i + 1 == doc.words.len();
            if ends_sentence(&w.text) || chunk_len >= MAX_WORDS_PER_PASSAGE || at_end {
                let slice = &doc.words[start..=i];
                let snippet = slice
                    .iter()
                    .map(|span| span.text.trim())
                    .filter(|s| !s.is_empty())
                    .collect::<Vec<_>>()
                    .join(" ");
                if !snippet.is_empty() {
                    let t0 = slice.first().map(|s| s.t0_ms).unwrap_or(0);
                    raw_chunks.push((snippet, t0));
                }
                start = i + 1;
            }
        }
    } else {
        for sentence in split_plain_sentences(&doc.text) {
            if !sentence.is_empty() {
                raw_chunks.push((sentence, 0));
            }
        }
    }

    if raw_chunks.is_empty() && !doc.text.trim().is_empty() {
        raw_chunks.push((doc.text.trim().to_string(), 0));
    }
    raw_chunks
}

fn build_passages(doc: &RecallDocument) -> Vec<IndexedPassage> {
    // Include title/tags/speaker tokens in the searchable representation so
    // queries referencing a meeting title or tag match its passages too.
    let mut meta_tokens = tokenize(&doc.title);
    if let Some(speaker) = &doc.speaker {
        meta_tokens.extend(tokenize(speaker));
    }
    for tag in &doc.tags {
        meta_tokens.extend(tokenize(tag));
    }

    passages(doc)
        .into_iter()
        .map(|(snippet, t0_ms)| {
            let mut tokens = tokenize(&snippet);
            let mut search_tokens = tokens.clone();
            search_tokens.extend(meta_tokens.iter().cloned());
            let mut term_freqs = HashMap::new();
            for tok in &search_tokens {
                *term_freqs.entry(tok.clone()).or_insert(0) += 1;
            }
            // Embed snippet tokens (plus title) for strong semantic signal.
            tokens.extend(tokenize(&doc.title));
            let vector = embed_tokens(&tokens);
            IndexedPassage {
                document_id: doc.id.clone(),
                t0_ms,
                snippet,
                tokens: search_tokens,
                term_freqs,
                vector,
            }
        })
        .collect()
}

fn split_plain_sentences(text: &str) -> Vec<String> {
    let mut sentences = Vec::new();
    let mut current = String::new();
    let mut word_count = 0usize;
    for word in text.split_whitespace() {
        if !current.is_empty() {
            current.push(' ');
        }
        current.push_str(word);
        word_count += 1;
        if ends_sentence(word) || word_count >= MAX_WORDS_PER_PASSAGE {
            sentences.push(std::mem::take(&mut current));
            word_count = 0;
        }
    }
    if !current.trim().is_empty() {
        sentences.push(current);
    }
    sentences
}

/// In-memory hybrid BM25 + semantic n-gram index over rambles and meetings.
#[derive(Debug, Clone, Default)]
pub struct RecallIndex {
    documents: Vec<RecallDocument>,
    passages: Vec<IndexedPassage>,
}

impl RecallIndex {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn len(&self) -> usize {
        self.documents.len()
    }

    pub fn is_empty(&self) -> bool {
        self.documents.is_empty()
    }

    pub fn document(&self, id: &str) -> Option<&RecallDocument> {
        self.documents.iter().find(|document| document.id == id)
    }

    /// Insert or replace a document by ID.
    pub fn upsert(&mut self, doc: RecallDocument) {
        self.remove(&doc.id);
        let new_passages = build_passages(&doc);
        self.documents.push(doc);
        self.passages.extend(new_passages);
    }

    /// Remove a document by ID, returning true if it existed.
    pub fn remove(&mut self, document_id: &str) -> bool {
        let before = self.documents.len();
        self.documents.retain(|d| d.id != document_id);
        self.passages.retain(|p| p.document_id != document_id);
        self.documents.len() != before
    }

    /// The passages that resemble `query` most, best first.
    pub fn search(&self, query: &str, limit: usize) -> Vec<Passage> {
        let query_tokens = tokenize(query);
        let candidates = &self.passages;
        if query_tokens.is_empty() || candidates.is_empty() {
            return Vec::new();
        }

        let n_docs = candidates.len() as f32;
        let avg_dl = (candidates.iter().map(|p| p.tokens.len()).sum::<usize>() as f32
            / n_docs.max(1.0))
        .max(1.0);

        // Compute document frequencies across candidate passages (exact + prefix).
        let unique_q: Vec<String> = {
            let mut seen = HashSet::new();
            query_tokens
                .iter()
                .filter(|t| seen.insert((*t).clone()))
                .cloned()
                .collect()
        };

        let mut df_map: HashMap<&str, usize> = HashMap::new();
        for qtok in &unique_q {
            let q_chars = qtok.chars().count();
            let df = candidates
                .iter()
                .filter(|p| {
                    if p.term_freqs.contains_key(qtok) {
                        return true;
                    }
                    if q_chars >= 3 {
                        p.term_freqs.keys().any(|dtok| {
                            dtok.starts_with(qtok.as_str())
                                || (q_chars >= 4
                                    && dtok.chars().count() >= 4
                                    && qtok.starts_with(dtok.as_str()))
                        })
                    } else {
                        false
                    }
                })
                .count();
            df_map.insert(qtok.as_str(), df);
        }

        let query_vec = embed_tokens(&query_tokens);
        let mut scored: Vec<Passage> = Vec::new();

        for passage in candidates {
            let dl = passage.tokens.len().max(1) as f32;
            let mut bm25 = 0.0f32;

            for qtok in &unique_q {
                let df = *df_map.get(qtok.as_str()).unwrap_or(&0) as f32;
                let idf = ((n_docs - df + 0.5) / (df + 0.5) + 1.0).ln().max(0.1);
                let q_chars = qtok.chars().count();

                let mut effective_tf = passage.term_freqs.get(qtok).copied().unwrap_or(0) as f32;

                if effective_tf == 0.0 && q_chars >= 3 {
                    // Prefix / stem overlap for inflected multilingual forms
                    let prefix_hits: usize = passage
                        .term_freqs
                        .iter()
                        .filter(|(dtok, _)| {
                            dtok.starts_with(qtok.as_str())
                                || (q_chars >= 4
                                    && dtok.chars().count() >= 4
                                    && qtok.starts_with(dtok.as_str()))
                                || common_prefix_chars(qtok, dtok) >= 5
                        })
                        .map(|(_, count)| *count)
                        .sum();
                    if prefix_hits > 0 {
                        effective_tf = (prefix_hits as f32) * 0.75;
                    }
                }

                if effective_tf > 0.0 {
                    let denom = effective_tf + BM25_K1 * (1.0 - BM25_B + BM25_B * (dl / avg_dl));
                    bm25 += idf * (effective_tf * (BM25_K1 + 1.0)) / denom;
                }
            }

            let semantic = cosine_similarity(&query_vec, &passage.vector);
            let bm25_norm = if bm25 > 0.0 { bm25 / (bm25 + 1.8) } else { 0.0 };
            let hybrid = 0.62 * bm25_norm + 0.38 * semantic;

            if (bm25 > 0.0 || semantic >= MIN_SEMANTIC_ONLY_SCORE) && hybrid >= MIN_HYBRID_SCORE {
                scored.push(Passage {
                    document_id: passage.document_id.clone(),
                    t0_ms: passage.t0_ms,
                    snippet: passage.snippet.clone(),
                    score: hybrid,
                    lexical_score: bm25,
                    semantic_score: semantic,
                });
            }
        }

        scored.sort_by(|a, b| {
            b.score
                .total_cmp(&a.score)
                .then_with(|| a.document_id.cmp(&b.document_id))
                .then_with(|| a.t0_ms.cmp(&b.t0_ms))
        });

        scored.truncate(limit);
        scored
    }
}

fn common_prefix_chars(a: &str, b: &str) -> usize {
    a.chars().zip(b.chars()).take_while(|(x, y)| x == y).count()
}

/// [`find`] over documents given as JSON, with what it found as JSON.
pub fn find_json(documents_json: &str, query: &str) -> Result<String, serde_json::Error> {
    let documents: Vec<RecallDocument> = serde_json::from_str(documents_json)?;
    serde_json::to_string(&find(documents, query))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn timed_words(start_ms: u64, step_ms: u64, text: &str) -> Vec<WordSpan> {
        text.split_whitespace()
            .enumerate()
            .map(|(i, w)| {
                let t0 = start_ms + (i as u64) * step_ms;
                WordSpan {
                    text: w.to_string(),
                    t0_ms: t0,
                    t1_ms: t0 + step_ms.saturating_sub(20),
                }
            })
            .collect()
    }

    #[test]
    fn hybrid_search_works_across_russian_german_hebrew_and_greek() {
        let mut index = RecallIndex::new();

        // Russian (tests ё/е normalization + morphological prefix/n-gram matching)
        index.upsert(RecallDocument {
            id: "ru-1".into(),
            title: "Архитектура".into(),
            kind: DocumentKind::Ramble,
            created_at_ms: 1,
            text: "Мы утвердили бюджет на разработку локального распознавания речи без облака."
                .into(),
            words: timed_words(
                30_000,
                350,
                "Мы утвердили бюджет на разработку локального распознавания речи без облака.",
            ),
            speaker: None,
            tags: vec![],
        });

        // German (tests umlaut + compound word n-gram similarity)
        index.upsert(RecallDocument {
            id: "de-1".into(),
            title: "Datenschutz".into(),
            kind: DocumentKind::Meeting,
            created_at_ms: 2,
            text: "Die Datenschutzprüfung für lokale Sprachverarbeitung wurde erfolgreich abgeschlossen.".into(),
            words: timed_words(
                90_000,
                350,
                "Die Datenschutzprüfung für lokale Sprachverarbeitung wurde erfolgreich abgeschlossen.",
            ),
            speaker: None,
            tags: vec![],
        });

        // Hebrew
        index.upsert(RecallDocument {
            id: "he-1".into(),
            title: "פגישת צוות".into(),
            kind: DocumentKind::Meeting,
            created_at_ms: 3,
            text: "החלטנו לשמור את כל ההקלטות באופן מקומי על המכשיר ללא ענן.".into(),
            words: timed_words(
                45_000,
                350,
                "החלטנו לשמור את כל ההקלטות באופן מקומי על המכשיר ללא ענן.",
            ),
            speaker: None,
            tags: vec![],
        });

        // Greek (tests tonos & final sigma normalization)
        index.upsert(RecallDocument {
            id: "el-1".into(),
            title: "Σύσκεψη".into(),
            kind: DocumentKind::Ramble,
            created_at_ms: 4,
            text: "Η τοπική αναγνώριση φωνής λειτουργεί γρήγορα χωρίς σύνδεση στο διαδίκτυο."
                .into(),
            words: timed_words(
                120_000,
                350,
                "Η τοπική αναγνώριση φωνής λειτουργεί γρήγορα χωρίς σύνδεση στο διαδίκτυο.",
            ),
            speaker: None,
            tags: vec![],
        });

        // Inflected Russian query ("локальное распознавание")
        let ru = index.search("локальное распознавание бюджет", 2);
        assert_eq!(ru[0].document_id, "ru-1");
        assert_eq!(ru[0].t0_ms, 30_000);

        // German query without umlaut ("Datenschutzprufung Sprachverarbeitung")
        let de = index.search("Datenschutzprufung Sprachverarbeitung", 2);
        assert_eq!(de[0].document_id, "de-1");
        assert_eq!(de[0].t0_ms, 90_000);

        // Hebrew query
        let he = index.search("הקלטות מקומי מכשיר", 2);
        assert_eq!(he[0].document_id, "he-1");
        assert_eq!(he[0].t0_ms, 45_000);

        // Greek query without tonos accents
        let el = index.search("τοπικη αναγνωριση φωνης διαδικτυο", 2);
        assert_eq!(el[0].document_id, "el-1");
        assert_eq!(el[0].t0_ms, 120_000);
    }

    #[test]
    fn a_query_about_nothing_that_was_said_finds_nothing() {
        let mut index = RecallIndex::new();
        index.upsert(RecallDocument {
            id: "r1".into(),
            title: "Coffee note".into(),
            kind: DocumentKind::Ramble,
            created_at_ms: 1,
            text: "Order dark roast coffee beans for the office grinder.".into(),
            words: vec![],
            speaker: None,
            tags: vec![],
        });
        assert_eq!(index.search("quantum superconductivity tokamak", 5), []);
    }

    #[test]
    fn documents_and_results_travel_as_json() {
        let document = serde_json::json!([{
            "id": "doc-1",
            "title": "",
            "kind": "ramble",
            "created_at_ms": 10,
            "text": "The budget is ten thousand.",
        }]);
        let found = find_json(&document.to_string(), "budget").unwrap();
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&found).unwrap(),
            serde_json::json!({
                "exact": [{
                    "id": "doc-1",
                    "kind": "ramble",
                    "snippet": "The budget is ten thousand.",
                    "startMs": null,
                }],
                "related": [],
            })
        );
    }
}
