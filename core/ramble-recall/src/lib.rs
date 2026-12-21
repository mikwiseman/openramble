//! Offline hybrid recall engine for OpenRamble rambles and meetings.
//!
//! Pure, zero-I/O, zero-network Rust crate combining:
//! - BM25 lexical scoring with Unicode tokenization & prefix matching, and
//! - Deterministic hashed character + word n-gram semantic vector cosine
//!   similarity working identically in English, Russian, German, Hebrew, and
//!   Greek with zero external model downloads.

pub mod semantic;
pub mod tokenize;

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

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

/// One ranked passage citation with exact `[mm:ss]` audio coordinates.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Citation {
    pub document_id: String,
    pub document_title: String,
    pub t0_ms: u64,
    pub t1_ms: u64,
    pub timestamp_label: String,
    pub snippet: String,
    pub score: f32,
    pub lexical_score: f32,
    pub semantic_score: f32,
}

/// Query parameters for [`RecallIndex::search`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecallQuery {
    pub text: String,
    pub limit: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind_filter: Option<DocumentKind>,
}

impl RecallQuery {
    pub fn new(text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            limit: 5,
            kind_filter: None,
        }
    }

    pub fn with_limit(mut self, limit: usize) -> Self {
        self.limit = limit;
        self
    }

    pub fn with_kind(mut self, kind: DocumentKind) -> Self {
        self.kind_filter = Some(kind);
        self
    }
}

/// Synthesized answer and ranked audio-cited passages.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RecallResponse {
    pub query: String,
    pub answer: String,
    pub citations: Vec<Citation>,
    pub matched_documents: usize,
}

/// Format a millisecond offset as an exact `[mm:ss]` audio citation chip.
pub fn format_timestamp_ms(ms: u64) -> String {
    let total_secs = ms / 1_000;
    let mins = total_secs / 60;
    let secs = total_secs % 60;
    format!("[{mins:02}:{secs:02}]")
}

#[derive(Debug, Clone)]
struct IndexedPassage {
    document_id: String,
    document_title: String,
    kind: DocumentKind,
    t0_ms: u64,
    t1_ms: u64,
    snippet: String,
    tokens: Vec<String>,
    term_freqs: HashMap<String, usize>,
    vector: SemanticVector,
}

fn ends_sentence(word: &str) -> bool {
    let trimmed = word.trim_end_matches(['"', '\'', ')', ']', '»', '”']);
    trimmed.ends_with(['.', '!', '?', '…', '\n'])
}

fn build_passages(doc: &RecallDocument) -> Vec<IndexedPassage> {
    let mut raw_chunks: Vec<(String, u64, u64)> = Vec::new();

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
                    let t1 = slice.last().map(|s| s.t1_ms).unwrap_or(t0);
                    raw_chunks.push((snippet, t0, t1));
                }
                start = i + 1;
            }
        }
    } else {
        for sentence in split_plain_sentences(&doc.text) {
            if !sentence.is_empty() {
                raw_chunks.push((sentence, 0, 0));
            }
        }
    }

    if raw_chunks.is_empty() && !doc.text.trim().is_empty() {
        raw_chunks.push((doc.text.trim().to_string(), 0, 0));
    }

    // Include title/tags/speaker tokens in the searchable representation so
    // queries referencing a meeting title or tag match its passages too.
    let mut meta_tokens = tokenize(&doc.title);
    if let Some(speaker) = &doc.speaker {
        meta_tokens.extend(tokenize(speaker));
    }
    for tag in &doc.tags {
        meta_tokens.extend(tokenize(tag));
    }

    raw_chunks
        .into_iter()
        .map(|(snippet, t0_ms, t1_ms)| {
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
                document_title: doc.title.clone(),
                kind: doc.kind,
                t0_ms,
                t1_ms,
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

    /// Search indexed passages with hybrid BM25 + semantic scoring and answer synthesis.
    pub fn search(&self, query: &RecallQuery) -> RecallResponse {
        let query_tokens = tokenize(&query.text);
        if query_tokens.is_empty() || query.limit == 0 {
            return RecallResponse {
                query: query.text.clone(),
                answer: String::new(),
                citations: Vec::new(),
                matched_documents: 0,
            };
        }

        let candidates: Vec<&IndexedPassage> = self
            .passages
            .iter()
            .filter(|p| query.kind_filter.is_none_or(|k| p.kind == k))
            .collect();
        if candidates.is_empty() {
            return RecallResponse {
                query: query.text.clone(),
                answer: String::new(),
                citations: Vec::new(),
                matched_documents: 0,
            };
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
        let mut scored: Vec<Citation> = Vec::new();

        for passage in &candidates {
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
                scored.push(Citation {
                    document_id: passage.document_id.clone(),
                    document_title: passage.document_title.clone(),
                    t0_ms: passage.t0_ms,
                    t1_ms: passage.t1_ms,
                    timestamp_label: format_timestamp_ms(passage.t0_ms),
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

        let matched_docs: HashSet<&str> = scored.iter().map(|c| c.document_id.as_str()).collect();
        let matched_documents = matched_docs.len();
        scored.truncate(query.limit);

        let answer = synthesize_answer(&scored);
        RecallResponse {
            query: query.text.clone(),
            answer,
            citations: scored,
            matched_documents,
        }
    }

    /// Convenience helper for asking a natural-language question with a result limit.
    pub fn ask(&self, query: &str, limit: usize) -> RecallResponse {
        self.search(&RecallQuery::new(query).with_limit(limit))
    }
}

fn common_prefix_chars(a: &str, b: &str) -> usize {
    a.chars().zip(b.chars()).take_while(|(x, y)| x == y).count()
}

/// Synthesize a concise natural-language extractive answer with inline `[mm:ss]` chips.
fn synthesize_answer(citations: &[Citation]) -> String {
    if citations.is_empty() {
        return String::new();
    }
    let mut parts = Vec::new();
    let mut seen_snippets = HashSet::new();
    for citation in citations.iter().take(3) {
        let trimmed = citation.snippet.trim();
        if trimmed.is_empty() {
            continue;
        }
        let norm = trimmed.to_lowercase();
        if !seen_snippets.insert(norm) {
            continue;
        }
        let body = trimmed.trim_end_matches(['.', '!', '?']);
        let punct = if trimmed.ends_with('?') {
            '?'
        } else if trimmed.ends_with('!') {
            '!'
        } else {
            '.'
        };
        parts.push(format!("{body} {}{punct}", citation.timestamp_label));
    }
    parts.join(" ")
}

/// JSON helper for FFI and CLI integrations: index `documents_json` and answer `query`.
pub fn query_json(
    documents_json: &str,
    query: &str,
    limit: usize,
) -> Result<String, serde_json::Error> {
    let docs: Vec<RecallDocument> = serde_json::from_str(documents_json)?;
    let mut index = RecallIndex::new();
    for doc in docs {
        index.upsert(doc);
    }
    let response = index.ask(query, limit);
    serde_json::to_string(&response)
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
    fn formats_exact_mm_ss_citation_chips() {
        assert_eq!(format_timestamp_ms(0), "[00:00]");
        assert_eq!(format_timestamp_ms(65_000), "[01:05]");
        assert_eq!(format_timestamp_ms(754_999), "[12:34]");
    }

    #[test]
    fn retrieves_exact_timestamped_passages_and_synthesizes_answer() {
        let mut index = RecallIndex::new();
        let intro = timed_words(
            0,
            400,
            "Good morning everyone, thanks for joining the sprint sync.",
        );
        let decision = timed_words(
            72_000,
            400,
            "We decided to launch the offline WebGPU build on Friday morning.",
        );
        let mut all_words = intro;
        all_words.extend(decision);

        index.upsert(RecallDocument {
            id: "meet-1".into(),
            title: "Sprint Sync".into(),
            kind: DocumentKind::Meeting,
            created_at_ms: 1_700_000_000_000,
            text: "Good morning everyone, thanks for joining the sprint sync. We decided to launch the offline WebGPU build on Friday morning.".into(),
            words: all_words,
            speaker: Some("Mik".into()),
            tags: vec!["release".into()],
        });

        index.upsert(RecallDocument {
            id: "ramble-2".into(),
            title: "Grocery List".into(),
            kind: DocumentKind::Ramble,
            created_at_ms: 1_700_000_100_000,
            text: "Buy oat milk, fresh berries, and espresso beans on the way home.".into(),
            words: timed_words(
                5_000,
                300,
                "Buy oat milk, fresh berries, and espresso beans on the way home.",
            ),
            speaker: None,
            tags: vec!["personal".into()],
        });

        let response = index.ask("When do we launch the WebGPU build?", 3);
        assert_eq!(response.matched_documents, 1);
        assert!(!response.citations.is_empty());
        let top = &response.citations[0];
        assert_eq!(top.document_id, "meet-1");
        assert_eq!(top.t0_ms, 72_000);
        assert_eq!(top.timestamp_label, "[01:12]");
        assert!(top.snippet.contains("Friday morning"));
        assert!(response.answer.contains("[01:12]"));
        assert!(response.answer.contains("WebGPU"));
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
        let ru = index.ask("локальное распознавание бюджет", 2);
        assert_eq!(ru.citations[0].document_id, "ru-1");
        assert_eq!(ru.citations[0].timestamp_label, "[00:30]");

        // German query without umlaut ("Datenschutzprufung Sprachverarbeitung")
        let de = index.ask("Datenschutzprufung Sprachverarbeitung", 2);
        assert_eq!(de.citations[0].document_id, "de-1");
        assert_eq!(de.citations[0].timestamp_label, "[01:30]");

        // Hebrew query
        let he = index.ask("הקלטות מקומי מכשיר", 2);
        assert_eq!(he.citations[0].document_id, "he-1");
        assert_eq!(he.citations[0].timestamp_label, "[00:45]");

        // Greek query without tonos accents
        let el = index.ask("τοπικη αναγνωριση φωνης διαδικτυο", 2);
        assert_eq!(el.citations[0].document_id, "el-1");
        assert_eq!(el.citations[0].timestamp_label, "[02:00]");
    }

    #[test]
    fn unrelated_query_returns_empty_citations_and_kind_filter_isolates_meetings() {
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

        let miss = index.ask("quantum superconductivity tokamak", 5);
        assert!(miss.citations.is_empty());
        assert_eq!(miss.matched_documents, 0);

        let filtered =
            index.search(&RecallQuery::new("coffee beans").with_kind(DocumentKind::Meeting));
        assert!(filtered.citations.is_empty());
    }

    #[test]
    fn upsert_replaces_existing_document_and_query_json_round_trips() {
        let mut index = RecallIndex::new();
        let doc = RecallDocument {
            id: "doc-1".into(),
            title: "Plan".into(),
            kind: DocumentKind::Ramble,
            created_at_ms: 10,
            text: "Initial budget is ten thousand.".into(),
            words: timed_words(10_000, 300, "Initial budget is ten thousand."),
            speaker: None,
            tags: vec![],
        };
        index.upsert(doc.clone());
        assert_eq!(index.len(), 1);

        let mut updated = doc;
        updated.text = "Revised budget is twenty thousand.".into();
        updated.words = timed_words(20_000, 300, "Revised budget is twenty thousand.");
        index.upsert(updated.clone());
        assert_eq!(index.len(), 1);

        let res = index.ask("budget", 3);
        assert_eq!(res.citations[0].timestamp_label, "[00:20]");
        assert!(res.citations[0].snippet.contains("twenty thousand"));

        let json_in = serde_json::to_string(&vec![updated]).unwrap();
        let json_out = query_json(&json_in, "budget", 2).unwrap();
        let parsed: RecallResponse = serde_json::from_str(&json_out).unwrap();
        assert_eq!(parsed.citations.len(), 1);
        assert_eq!(parsed.citations[0].document_id, "doc-1");

        assert!(index.remove("doc-1"));
        assert!(index.is_empty());
    }
}
