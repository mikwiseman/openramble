//! Stage 4.6: context-gated built-in pack + English phonetic candidate retrieval.
//!
//! Ported from `Packages/DictationCore/Sources/DictationCore/ContextTermResolver.swift`.

use std::collections::{HashMap, HashSet};
use std::ops::Range;

use crate::dev_pack::{english_phonetic, DevTermPack};
use crate::dictionary::DictionaryReplacement;
use crate::letters::{is_word_character, lowercase};
use crate::phonetic;
use crate::span::ProtectedSpan;
use crate::word_set;

/// Coarse category of the focused application for context-gated term disambiguation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ContextAppCategory {
    #[default]
    General,
    CodeEditor,
    Terminal,
    AiChat,
}

/// Surrounding context that helps disambiguate colliding technical terms and
/// sound-alikes without rewriting ordinary speech.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DictationContext {
    /// Technical terms visible in the active input field or window title.
    pub field_terms: Vec<String>,
    /// Category of the focused application.
    pub app_category: ContextAppCategory,
    /// Recently confirmed terms from the user's dictation history.
    pub recent_terms: Vec<String>,
    /// Whether the built-in AI & developer term pack participates in resolution.
    pub use_built_in_pack: bool,
    /// The person writes "еще" and not "ещё" (`WritingHabits.swift`).
    pub leaves_yo_out: bool,
    /// The person writes "Вы" in the middle of a sentence.
    pub writes_you_large: bool,
    /// The person's own names, found by [`crate::own_names`]. They only bring a
    /// name in Russian letters to its Latin spelling.
    pub own_names: Vec<String>,
}

impl DictationContext {
    pub fn is_active(&self) -> bool {
        self.use_built_in_pack
            || !self.field_terms.is_empty()
            || !self.recent_terms.is_empty()
            || self.app_category != ContextAppCategory::General
    }
}

/// A recognized word with its time boundaries in milliseconds within the clip.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TimedWordSpan {
    pub text: String,
    pub start_ms: i64,
    pub end_ms: i64,
}

/// Scores a text hypothesis against cached acoustic encoder frames covering
/// `[start_ms, end_ms]`, returning length-normalized acoustic log-likelihood per
/// encoder frame (`<= 0`, higher is better), or `None` when acoustic scoring is
/// unavailable.
pub trait AcousticSpanScorer {
    fn score_span(&self, text: &str, start_ms: i64, end_ms: i64) -> Option<f32>;
}

impl<F> AcousticSpanScorer for F
where
    F: Fn(&str, i64, i64) -> Option<f32>,
{
    fn score_span(&self, text: &str, start_ms: i64, end_ms: i64) -> Option<f32> {
        self(text, start_ms, end_ms)
    }
}

/// Maximum number of acoustic span candidate checks per dictation take so added
/// decode latency stays bounded well under 5 ms at p95.
pub const MAX_ACOUSTIC_CHECKS_PER_TAKE: usize = 8;

/// Calibrated acoustic log-likelihood margin per encoder frame for same-script
/// replacements (`cand_score >= heard_score - margin`).
///
/// Calibrated on real audio (144-term spoken probe + 200/1,422 FLEURS clips):
/// spoken technical terms (`Quen/Gwen/Quinn -> Qwen`, `Clawed/clone code ->
/// Claude Code`, `test flight -> TestFlight`, `11 labs -> ElevenLabs`,
/// `anti-gravity -> Antigravity`) sit within `[-2.8, +0.4]` nats/frame while
/// spoken ordinary traps (`Queen`, `cloud`, `opposed`) sit at `[-6.6, -3.1]`.
pub const SAME_SCRIPT_ACOUSTIC_MARGIN: f32 = 2.8;

/// Calibrated acoustic log-likelihood margin per encoder frame for cross-script
/// (Cyrillic -> Latin) replacements, which carry a predictor script-switch cost.
pub const CROSS_SCRIPT_ACOUSTIC_MARGIN: f32 = 5.0;

/// Options controlling acoustic span verification for one take.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AcousticVerificationConfig {
    pub max_checks_per_take: usize,
    pub same_script_margin: f32,
    pub cross_script_margin: f32,
}

impl Default for AcousticVerificationConfig {
    fn default() -> Self {
        Self {
            max_checks_per_take: MAX_ACOUSTIC_CHECKS_PER_TAKE,
            same_script_margin: SAME_SCRIPT_ACOUSTIC_MARGIN,
            cross_script_margin: CROSS_SCRIPT_ACOUSTIC_MARGIN,
        }
    }
}

#[derive(Debug, Clone)]
struct TimedToken {
    lower: String,
    start_ms: i64,
    end_ms: i64,
}

/// Per-take acoustic span verifier shared across name-replacement stages.
pub(crate) struct AcousticVerifier<'a> {
    scorer: Option<&'a dyn AcousticSpanScorer>,
    lost_sound: bool,
    tokens: Vec<TimedToken>,
    config: AcousticVerificationConfig,
    checks_used: usize,
    heard_cache: HashMap<(String, i64, i64), Option<f32>>,
}

impl<'a> AcousticVerifier<'a> {
    pub(crate) fn new(
        timed_words: &[TimedWordSpan],
        scorer: Option<&'a dyn AcousticSpanScorer>,
        config: AcousticVerificationConfig,
    ) -> Self {
        let mut tokens = Vec::new();
        if scorer.is_some() {
            for word in timed_words {
                let chars: Vec<char> = word.text.chars().collect();
                for range in word_ranges(&chars) {
                    let token: String = chars[range.start..range.end].iter().collect();
                    tokens.push(TimedToken {
                        lower: lowercase(&token),
                        start_ms: word.start_ms,
                        end_ms: word.end_ms,
                    });
                }
            }
        }
        Self {
            scorer,
            lost_sound: !timed_words.is_empty() && scorer.is_none(),
            tokens,
            config,
            checks_used: 0,
            heard_cache: HashMap::new(),
        }
    }

    fn locate_span(&self, heard_words: &[String], approx_index: usize) -> Option<(i64, i64)> {
        let size = heard_words.len();
        if size == 0 || size > self.tokens.len() {
            return None;
        }
        let mut best: Option<(usize, i64, i64)> = None;
        for start in 0..=(self.tokens.len() - size) {
            let matched = self.tokens[start..start + size]
                .iter()
                .zip(heard_words.iter())
                .all(|(tok, heard)| tok.lower == *heard);
            if !matched {
                continue;
            }
            let dist = start.abs_diff(approx_index);
            let span = (
                self.tokens[start].start_ms,
                self.tokens[start + size - 1].end_ms,
            );
            match best {
                Some((best_dist, _, _)) if dist >= best_dist => {}
                _ => best = Some((dist, span.0, span.1)),
            }
        }
        best.map(|(_, s, e)| (s, e))
    }

    /// A displaced take cannot support a new spelling. Text-only processing
    /// and a missing score for an individual span retain their usual fallback.
    pub(crate) fn accepts(
        &mut self,
        raw: &str,
        candidate: &str,
        heard_words: &[String],
        approx_index: usize,
    ) -> bool {
        // Pure capitalization changes on identical letters ("cursor" -> "Cursor",
        // "codex" -> "Codex") carry no acoustic distinction; the context gate and
        // short-name safety rule decide capitalization directly.
        if raw.to_lowercase() == candidate.to_lowercase() {
            return true;
        }
        let Some(scorer) = self.scorer else {
            return !self.lost_sound;
        };
        if self.tokens.is_empty() {
            return true;
        }
        let Some((start_ms, end_ms)) = self.locate_span(heard_words, approx_index) else {
            return true;
        };
        if self.checks_used >= self.config.max_checks_per_take {
            return false;
        }
        self.checks_used += 1;

        let cache_key = (raw.to_string(), start_ms, end_ms);
        let heard_score = *self
            .heard_cache
            .entry(cache_key)
            .or_insert_with(|| scorer.score_span(raw, start_ms, end_ms));
        let Some(heard_score) = heard_score else {
            return true;
        };
        let Some(cand_score) = scorer.score_span(candidate, start_ms, end_ms) else {
            return true;
        };
        let margin = if raw.is_ascii() {
            self.config.same_script_margin
        } else {
            self.config.cross_script_margin
        };
        cand_score >= heard_score - margin
    }
}

/// Short-name safety rule: single-word names of 3 or 4 letters without mixed
/// case (`iOS`, `macOS`, `gRPC`, `OpenAI`) or digits (`GPT4`, `Q4`) require a
/// second sign (screen/field context, app category, or nearby lexical context)
/// before replacing.
pub fn requires_second_sign_for_short_name(written: &str) -> bool {
    if written.contains(' ') {
        return false;
    }
    if written.chars().any(|c| c.is_ascii_digit()) {
        return false;
    }
    if has_internal_upper(written) && written.chars().any(|c| c.is_ascii_lowercase()) {
        return false;
    }
    let letters = written.chars().filter(|c| c.is_alphabetic()).count();
    (3..=4).contains(&letters)
}

const MAXIMUM_WINDOW: usize = 3;
const MINIMUM_PART: usize = 3;
const REACH: usize = 12;

const RU_INFLECTION_ENDINGS: &[&str] = &[
    "\u{0430}\u{043C}\u{0438}",
    "\u{044F}\u{043C}\u{0438}",
    "\u{043E}\u{0439}",
    "\u{0435}\u{0439}",
    "\u{043E}\u{043C}",
    "\u{0435}\u{043C}",
    "\u{043E}\u{0432}",
    "\u{0435}\u{0432}",
    "\u{0430}\u{043C}",
    "\u{044F}\u{043C}",
    "\u{0430}\u{0445}",
    "\u{044F}\u{0445}",
    "\u{0430}",
    "\u{0435}",
    "\u{0438}",
    "\u{044B}",
    "\u{0443}",
    "\u{044E}",
    "\u{044F}",
];

#[derive(Clone)]
struct Candidate {
    written: String,
    cluster: String,
    colliding: bool,
    curated: bool,
    keywords: HashSet<String>,
    from_user_dictionary: bool,
}

#[derive(Default)]
struct Overlay {
    by_exact_en: HashMap<String, Candidate>,
    by_squeezed: HashMap<String, Candidate>,
    by_en_phonetic: HashMap<String, Vec<Candidate>>,
    anchor_lower: HashMap<String, String>,
    capitalized_anchor: HashMap<String, String>,
    field_lower: HashSet<String>,
    field_squeezed: HashSet<String>,
    recent_lower: HashSet<String>,
    recent_squeezed: HashSet<String>,
}

/// Apply context-gated built-in pack and English phonetic resolution outside protected spans.
pub fn apply(
    replacements: &[DictionaryReplacement],
    text: &str,
    spans: &[ProtectedSpan],
    context: &DictationContext,
) -> String {
    let mut verifier = AcousticVerifier::new(&[], None, AcousticVerificationConfig::default());
    apply_with_pack_and_verifier(
        replacements,
        text,
        spans,
        context,
        DevTermPack::shared(),
        &mut verifier,
    )
}

pub fn apply_with_pack(
    replacements: &[DictionaryReplacement],
    text: &str,
    spans: &[ProtectedSpan],
    context: &DictationContext,
    pack: &DevTermPack,
) -> String {
    let mut verifier = AcousticVerifier::new(&[], None, AcousticVerificationConfig::default());
    apply_with_pack_and_verifier(replacements, text, spans, context, pack, &mut verifier)
}

pub(crate) fn apply_with_verifier(
    replacements: &[DictionaryReplacement],
    text: &str,
    spans: &[ProtectedSpan],
    context: &DictationContext,
    verifier: &mut AcousticVerifier<'_>,
) -> String {
    apply_with_pack_and_verifier(
        replacements,
        text,
        spans,
        context,
        DevTermPack::shared(),
        verifier,
    )
}

fn apply_with_pack_and_verifier(
    replacements: &[DictionaryReplacement],
    text: &str,
    spans: &[ProtectedSpan],
    context: &DictationContext,
    pack: &DevTermPack,
    verifier: &mut AcousticVerifier<'_>,
) -> String {
    if text.is_empty() || !context.is_active() {
        return text.to_string();
    }

    let overlay = build_overlay(replacements, context, pack);
    let characters: Vec<char> = text.chars().collect();
    let protected: Vec<Range<usize>> = spans
        .iter()
        .filter(|s| s.start <= s.end && s.end <= characters.len())
        .map(|s| s.start..s.end)
        .collect();
    let words = word_ranges(&characters);
    if words.is_empty() {
        return text.to_string();
    }
    let open: Vec<bool> = words
        .iter()
        .map(|w| !protected.iter().any(|p| p.start < w.end && w.start < p.end))
        .collect();

    let mut result = String::with_capacity(text.len());
    let mut cursor = 0usize;
    let mut start = 0usize;

    while start < words.len() {
        let mut matched = false;
        let mut size = MAXIMUM_WINDOW.min(words.len() - start);

        while size >= 1 {
            if let Some(written) = resolve_window(
                start,
                size,
                &words,
                &open,
                &characters,
                context,
                &overlay,
                pack,
                verifier,
            ) {
                for &c in &characters[cursor..words[start].start] {
                    result.push(c);
                }
                result.push_str(&written);
                cursor = words[start + size - 1].end;
                start += size;
                matched = true;
                break;
            }
            size -= 1;
        }

        if !matched {
            start += 1;
        }
    }

    for &c in &characters[cursor..] {
        result.push(c);
    }
    result
}

fn build_overlay(
    replacements: &[DictionaryReplacement],
    context: &DictationContext,
    pack: &DevTermPack,
) -> Overlay {
    let mut overlay = Overlay::default();

    for term in &context.field_terms {
        let trimmed = term.trim();
        if trimmed.is_empty() {
            continue;
        }
        overlay.field_lower.insert(trimmed.to_lowercase());
        let sq = english_phonetic::compacted(trimmed);
        if !sq.is_empty() {
            overlay.field_squeezed.insert(sq);
        }
    }
    for term in &context.recent_terms {
        let trimmed = term.trim();
        if trimmed.is_empty() {
            continue;
        }
        overlay.recent_lower.insert(trimmed.to_lowercase());
        let sq = english_phonetic::compacted(trimmed);
        if !sq.is_empty() {
            overlay.recent_squeezed.insert(sq);
        }
    }

    let mut seen_written: HashSet<String> = HashSet::new();
    let mut ambiguous_squeezed: HashSet<String> = HashSet::new();

    let mut add_named_term = |written: &str, from_user: bool| {
        let trimmed = written.trim();
        if trimmed.is_empty() {
            return;
        }
        let low = trimmed.to_lowercase();
        let pack_entry = pack
            .by_written_lower
            .get(&low)
            .map(|&idx| &pack.entries[idx]);
        let is_colliding =
            pack_entry.map_or_else(|| pack.common_words.contains(&low), |entry| entry.colliding);
        let cluster = pack_entry.map_or_else(|| "user".to_string(), |e| e.cluster.clone());
        let keywords: HashSet<String> = pack_entry
            .map(|e| e.keywords.iter().cloned().collect())
            .unwrap_or_default();

        if !is_colliding && !pack.common_words.contains(&low) {
            overlay.anchor_lower.insert(low.clone(), cluster.clone());
        }
        if trimmed.chars().any(|c| c.is_ascii_uppercase()) {
            overlay
                .capitalized_anchor
                .insert(trimmed.to_string(), cluster.clone());
        }

        if !seen_written.insert(trimmed.to_string()) {
            return;
        }

        let cand = Candidate {
            written: trimmed.to_string(),
            cluster,
            colliding: is_colliding,
            curated: true,
            keywords,
            from_user_dictionary: from_user,
        };

        overlay
            .by_exact_en
            .entry(low)
            .or_insert_with(|| cand.clone());
        if let Some(entry) = pack_entry {
            for alias in &entry.en_spoken {
                overlay
                    .by_exact_en
                    .entry(alias.clone())
                    .or_insert_with(|| cand.clone());
            }
        }

        if DevTermPack::is_squeezable_name(trimmed) {
            let sq = english_phonetic::compacted(trimmed);
            if !sq.is_empty() {
                if let Some(existing) = overlay.by_squeezed.get(&sq) {
                    if existing.written != trimmed {
                        ambiguous_squeezed.insert(sq.clone());
                    }
                } else {
                    overlay.by_squeezed.insert(sq.clone(), cand.clone());
                }
            }
            let pk = english_phonetic::key(trimmed);
            if pk.chars().count() >= 3 && sq.chars().count() >= 4 {
                overlay.by_en_phonetic.entry(pk).or_default().push(cand);
            }
        }
    };

    // "the it" → "the IT" was weighed by the words around it in the exact pass.
    // As a name here it would be written where that said no.
    for replacement in replacements {
        if replacement.allows_phonetic_matching && !replacement.needs_word_context() {
            add_named_term(&replacement.written, true);
        }
    }
    for term in &context.field_terms {
        add_named_term(term, false);
    }
    for term in &context.recent_terms {
        add_named_term(term, false);
    }

    for sq in ambiguous_squeezed {
        overlay.by_squeezed.remove(&sq);
    }
    overlay
}

#[allow(clippy::too_many_arguments)]
fn resolve_window(
    start: usize,
    size: usize,
    words: &[Range<usize>],
    open: &[bool],
    characters: &[char],
    context: &DictationContext,
    overlay: &Overlay,
    pack: &DevTermPack,
    verifier: &mut AcousticVerifier<'_>,
) -> Option<String> {
    if !open[start..start + size].iter().all(|&o| o) {
        return None;
    }
    let window = &words[start..start + size];
    if !stand_together(window, characters) {
        return None;
    }

    let slice = &characters[words[start].start..words[start + size - 1].end];
    if slice.is_empty() {
        return None;
    }

    let raw: String = slice.iter().collect();
    if slice.iter().all(|c| c.is_ascii()) {
        return resolve_ascii(
            &raw, slice, start, size, words, characters, context, overlay, pack, verifier,
        );
    }
    if context.use_built_in_pack && is_cyrillic_window(slice) {
        return resolve_cyrillic(
            &raw, start, size, words, characters, context, overlay, pack, verifier,
        );
    }
    None
}

fn heard_window_tokens(
    start: usize,
    size: usize,
    words: &[Range<usize>],
    characters: &[char],
) -> Vec<String> {
    words[start..start + size]
        .iter()
        .map(|r| {
            characters[r.start..r.end]
                .iter()
                .collect::<String>()
                .to_lowercase()
        })
        .collect()
}

fn candidate_from_pack(idx: usize, pack: &DevTermPack) -> Candidate {
    let e = &pack.entries[idx];
    Candidate {
        written: e.written.clone(),
        cluster: e.cluster.clone(),
        colliding: e.colliding,
        curated: e.boost_eligible || !e.keywords.is_empty(),
        keywords: e.keywords.iter().cloned().collect(),
        from_user_dictionary: false,
    }
}

#[allow(clippy::too_many_arguments)]
fn resolve_cyrillic(
    raw: &str,
    start: usize,
    size: usize,
    words: &[Range<usize>],
    characters: &[char],
    context: &DictationContext,
    overlay: &Overlay,
    pack: &DevTermPack,
    verifier: &mut AcousticVerifier<'_>,
) -> Option<String> {
    let raw_lower = lowercase(raw);
    let is_common = pack.common_words.contains(&raw_lower);

    let mut matched_idx: Option<usize> = None;
    let mut exact_hit = false;

    if let Some(&idx) = pack.by_exact_ru.get(&raw_lower) {
        matched_idx = Some(idx);
        exact_hit = true;
    } else {
        let parts: Vec<String> = words[start..start + size]
            .iter()
            .map(|r| {
                characters[r.start..r.end]
                    .iter()
                    .filter(|&&c| c != ' ' && c != '-')
                    .collect::<String>()
                    .to_lowercase()
            })
            .collect();
        if parts.iter().all(|p| !p.is_empty() && is_cyrillic_word(p)) {
            if let Some(tail) = parts.last() {
                let head: String = parts[..parts.len() - 1].concat();
                let whole = format!("{head}{tail}");
                if whole.chars().count() >= phonetic::MINIMUM_LETTERS {
                    if let Some(&idx) = pack.by_ru_phonetic.get(&phonetic::key::of(&whole)) {
                        matched_idx = Some(idx);
                    }
                }
                if matched_idx.is_none() {
                    for stem in ru_stems(tail) {
                        let cand = format!("{head}{stem}");
                        if cand.chars().count() < phonetic::MINIMUM_LETTERS {
                            continue;
                        }
                        if let Some(&idx) =
                            pack.by_ru_phonetic_inflected.get(&phonetic::key::of(&cand))
                        {
                            matched_idx = Some(idx);
                            break;
                        }
                    }
                }
            }
        }
    }

    let idx = matched_idx?;
    let cand = candidate_from_pack(idx, pack);
    if cand.written == raw {
        return None;
    }

    let compacted: String = raw_lower
        .chars()
        .filter(|&c| c != ' ' && c != '-')
        .collect();
    let colliding_word =
        cand.colliding || is_common || (size == 1 && pack.common_words.contains(&compacted));
    let mut threshold = if !colliding_word {
        0
    } else if is_common || (size == 1 && pack.common_words.contains(&compacted)) {
        3
    } else if exact_hit {
        2
    } else {
        3
    };
    if !cand.curated {
        threshold = threshold.max(2);
    }
    if requires_second_sign_for_short_name(&cand.written) {
        threshold = threshold.max(1);
    }

    if threshold > 0 {
        let score = evidence_score(
            &cand, start, size, words, characters, context, overlay, pack, false,
        );
        if score < threshold {
            return None;
        }
    }
    let heard_tokens = heard_window_tokens(start, size, words, characters);
    verifier
        .accepts(raw, &cand.written, &heard_tokens, start)
        .then_some(cand.written)
}

#[allow(clippy::too_many_arguments)]
fn resolve_ascii(
    raw: &str,
    slice: &[char],
    start: usize,
    size: usize,
    words: &[Range<usize>],
    characters: &[char],
    context: &DictationContext,
    overlay: &Overlay,
    pack: &DevTermPack,
    verifier: &mut AcousticVerifier<'_>,
) -> Option<String> {
    if slice.iter().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let raw_lower = lowercase(raw);
    let raw_compacted = english_phonetic::compacted(raw);
    let is_common = pack.common_words.contains(&raw_lower);

    // 1. Exact English written form or explicit spoken alias.
    let exact_candidate: Option<Candidate> =
        overlay.by_exact_en.get(&raw_lower).cloned().or_else(|| {
            context
                .use_built_in_pack
                .then(|| {
                    pack.by_exact_en
                        .get(&raw_lower)
                        .map(|&idx| candidate_from_pack(idx, pack))
                })
                .flatten()
        });

    if let Some(cand) = exact_candidate {
        if raw == cand.written {
            return None;
        }
        let is_case_only = raw_lower == lowercase(&cand.written);
        // Package names are small in code. In prose the capitals the recognizer
        // wrote stay: "HTTPS", "Prisma".
        if raw_lower == cand.written
            && context.app_category == ContextAppCategory::General
            && !overlay.by_exact_en.contains_key(&raw_lower)
        {
            return None;
        }
        let is_squeezed_same = raw_compacted == english_phonetic::compacted(&cand.written);

        let mut threshold = if is_case_only {
            if raw_lower.chars().count() <= 2 {
                2
            } else if !cand.colliding && !is_common {
                0
            } else {
                2
            }
        } else if !is_common {
            0
        } else if is_squeezed_same {
            2
        } else {
            3
        };
        if requires_second_sign_for_short_name(&cand.written) {
            threshold = threshold.max(1);
        }

        let passed = if threshold == 0 {
            true
        } else {
            let score = evidence_score(
                &cand,
                start,
                size,
                words,
                characters,
                context,
                overlay,
                pack,
                is_squeezed_same && size > 1,
            );
            score >= threshold
        };
        if passed {
            let heard_tokens = heard_window_tokens(start, size, words, characters);
            if verifier.accepts(raw, &cand.written, &heard_tokens, start) {
                return Some(cand.written);
            }
            return None;
        }
        if is_common {
            return None;
        }
    }

    // 2. Squeezed spelling match ("swift ui" -> "SwiftUI", "type script" -> "TypeScript").
    if !raw_compacted.is_empty() {
        let squeezed_candidate: Option<Candidate> = overlay
            .by_squeezed
            .get(&raw_compacted)
            .cloned()
            .or_else(|| {
                context
                    .use_built_in_pack
                    .then(|| {
                        pack.by_squeezed
                            .get(&raw_compacted)
                            .map(|&idx| candidate_from_pack(idx, pack))
                    })
                    .flatten()
            });

        if let Some(cand) = squeezed_candidate {
            if raw_lower != lowercase(&cand.written) {
                let mut shape_ok = true;
                if size == 1 {
                    if cand.written.contains(' ') && !raw.contains('-') {
                        shape_ok = false;
                    }
                } else {
                    for word in &words[start..start + size] {
                        let part = &characters[word.start..word.end];
                        if part.len() < MINIMUM_PART && !part.iter().all(|c| c.is_ascii_digit()) {
                            shape_ok = false;
                            break;
                        }
                    }
                }
                if shape_ok {
                    let mut threshold = if size == 1 && !is_common && !cand.colliding {
                        0
                    } else {
                        2
                    };
                    if requires_second_sign_for_short_name(&cand.written) {
                        threshold = threshold.max(1);
                    }
                    let passed = if threshold == 0 {
                        true
                    } else {
                        let score = evidence_score(
                            &cand,
                            start,
                            size,
                            words,
                            characters,
                            context,
                            overlay,
                            pack,
                            size > 1,
                        );
                        score >= threshold
                    };
                    if passed {
                        let heard_tokens = heard_window_tokens(start, size, words, characters);
                        if verifier.accepts(raw, &cand.written, &heard_tokens, start) {
                            return Some(cand.written);
                        }
                        return None;
                    }
                }
            }
        }
    }

    // 3. English phonetic candidate retrieval (context-gated).
    if size > 2 || raw_compacted.chars().count() < 4 {
        return None;
    }
    for (offset, word) in words[start..start + size].iter().enumerate() {
        let part = &characters[word.start..word.end];
        let digit_tail = size == 2 && offset == 1 && part.iter().all(|c| c.is_ascii_digit());
        if part.len() < MINIMUM_PART && !digit_tail {
            return None;
        }
    }

    // A word that English knows is what was said: "open" is no OpenAI, "course"
    // no CORS. Who means the name teaches Ramble how it is heard.
    if size == 1 && word_set::is_ordinary_english(&raw_lower) {
        return None;
    }

    let pk = english_phonetic::key(raw);
    if pk.chars().count() < 3 {
        return None;
    }

    let mut pool: Vec<Candidate> = Vec::new();
    let mut seen_written: HashSet<String> = HashSet::new();
    if let Some(user_cands) = overlay.by_en_phonetic.get(&pk) {
        for c in user_cands {
            if seen_written.insert(c.written.clone()) {
                pool.push(c.clone());
            }
        }
    }
    if context.use_built_in_pack {
        if let Some(pack_indices) = pack.by_en_phonetic.get(&pk) {
            for &idx in pack_indices {
                let c = candidate_from_pack(idx, pack);
                if seen_written.insert(c.written.clone()) {
                    pool.push(c);
                }
            }
        }
    }
    if pool.is_empty() {
        return None;
    }

    let mut best_written: Option<String> = None;
    let mut best_score = -1i32;
    let mut best_neg_dist = i32::MIN;
    let mut tied = false;

    for cand in &pool {
        if lowercase(&cand.written) == raw_lower {
            continue;
        }
        if size == 1 && cand.written.contains(' ') && !raw.contains('-') {
            continue;
        }
        if size == 2 && !cand.written.contains(' ') && !has_internal_upper(&cand.written) {
            continue;
        }

        let cand_compacted = english_phonetic::compacted(&cand.written);
        let dist = english_phonetic::edit_distance(&raw_compacted, &cand_compacted);
        let max_dist = 3usize.min(2usize.max(cand_compacted.chars().count() / 3));
        if dist < 1 || dist > max_dist {
            continue;
        }

        let grounded = cand.from_user_dictionary
            || is_in_set(&cand.written, &overlay.field_lower, &overlay.field_squeezed)
            || is_in_set(
                &cand.written,
                &overlay.recent_lower,
                &overlay.recent_squeezed,
            );

        let mut threshold = if is_common {
            if !grounded {
                continue;
            }
            4
        } else if dist == 1 {
            2
        } else {
            3
        };
        if requires_second_sign_for_short_name(&cand.written) {
            threshold = threshold.max(1);
        }

        let score = evidence_score(
            cand, start, size, words, characters, context, overlay, pack, false,
        );
        if score < threshold {
            continue;
        }

        let neg_dist = -(dist as i32);
        if score > best_score || (score == best_score && neg_dist > best_neg_dist) {
            best_written = Some(cand.written.clone());
            best_score = score;
            best_neg_dist = neg_dist;
            tied = false;
        } else if score == best_score && neg_dist == best_neg_dist {
            tied = true;
        }
    }

    if tied {
        return None;
    }
    let written = best_written?;
    let heard_tokens = heard_window_tokens(start, size, words, characters);
    verifier
        .accepts(raw, &written, &heard_tokens, start)
        .then_some(written)
}

#[allow(clippy::too_many_arguments)]
fn evidence_score(
    cand: &Candidate,
    start: usize,
    size: usize,
    words: &[Range<usize>],
    characters: &[char],
    context: &DictationContext,
    overlay: &Overlay,
    pack: &DevTermPack,
    allow_capital_bonus: bool,
) -> i32 {
    let mut score = 0i32;

    if is_in_set(&cand.written, &overlay.field_lower, &overlay.field_squeezed) {
        score += 5;
    }
    if is_in_set(
        &cand.written,
        &overlay.recent_lower,
        &overlay.recent_squeezed,
    ) {
        score += 3;
    }
    if app_matches_cluster(context.app_category, &cand.cluster) {
        score += 1;
    }
    if allow_capital_bonus && size > 1 {
        let has_cap = words[start + 1..start + size]
            .iter()
            .any(|r| characters[r.start].is_ascii_uppercase());
        if has_cap {
            score += 2;
        }
    }

    let before = start.saturating_sub(REACH)..start;
    let after = (start + size)..words.len().min(start + size + REACH);
    let self_lower = cand.written.to_lowercase();
    let cluster_kws = pack.cluster_keywords.get(&cand.cluster);

    let mut anchor_score = 0i32;
    let mut keyword_score = 0i32;
    let mut cluster_score = 0i32;
    let mut seen_anchors: HashSet<String> = HashSet::new();
    let mut seen_keywords: HashSet<String> = HashSet::new();
    let mut seen_cluster_kws: HashSet<String> = HashSet::new();

    for side in [before, after] {
        let side_end = side.end;
        for pos in side {
            let raw_word: String = characters[words[pos].start..words[pos].end]
                .iter()
                .collect();
            let low_word = lowercase(&raw_word);

            if low_word != self_lower {
                if cand.keywords.contains(&low_word) && seen_keywords.insert(low_word.clone()) {
                    keyword_score = (keyword_score + 2).min(6);
                }
                if let Some(ckws) = cluster_kws {
                    if ckws.contains(&low_word) && seen_cluster_kws.insert(low_word.clone()) {
                        cluster_score = (cluster_score + 1).min(2);
                    }
                }
            }

            let mut phrase_raw = raw_word;
            let mut phrase_low = low_word;
            let max_end = side_end.min(pos + 2);
            for last in pos..max_end {
                if last > pos {
                    if !stand_together(&words[last - 1..=last], characters) {
                        break;
                    }
                    let next_raw: String = characters[words[last].start..words[last].end]
                        .iter()
                        .collect();
                    phrase_raw.push(' ');
                    phrase_raw.push_str(&next_raw);
                    phrase_low.push(' ');
                    phrase_low.push_str(&lowercase(&next_raw));
                }
                if phrase_low == self_lower {
                    continue;
                }
                if let Some(anchor_cluster) = lookup_anchor(
                    &phrase_raw,
                    &phrase_low,
                    overlay,
                    pack,
                    context.use_built_in_pack,
                ) {
                    if seen_anchors.insert(phrase_low.clone()) {
                        let pts = if anchor_cluster == cand.cluster || anchor_cluster == "user" {
                            3
                        } else {
                            2
                        };
                        anchor_score = (anchor_score + pts).min(6);
                    }
                }
            }
        }
    }

    score + anchor_score + keyword_score + cluster_score
}

fn lookup_anchor<'a>(
    raw: &str,
    lower: &str,
    overlay: &'a Overlay,
    pack: &'a DevTermPack,
    use_built_in_pack: bool,
) -> Option<&'a str> {
    if let Some(c) = overlay.anchor_lower.get(lower) {
        return Some(c.as_str());
    }
    if let Some(c) = overlay.capitalized_anchor.get(raw) {
        return Some(c.as_str());
    }
    if use_built_in_pack {
        if let Some(c) = pack.anchor_lower.get(lower) {
            return Some(c.as_str());
        }
        if let Some(c) = pack.capitalized_anchor.get(raw) {
            return Some(c.as_str());
        }
    }
    None
}

fn app_matches_cluster(app: ContextAppCategory, cluster: &str) -> bool {
    match app {
        ContextAppCategory::General => false,
        ContextAppCategory::CodeEditor | ContextAppCategory::Terminal => {
            matches!(
                cluster,
                "dev" | "lang" | "web" | "cloud" | "data" | "ai" | "user"
            )
        }
        ContextAppCategory::AiChat => {
            matches!(cluster, "ai" | "dev" | "audio" | "lang" | "data" | "user")
        }
    }
}

fn is_in_set(written: &str, lower_set: &HashSet<String>, squeezed_set: &HashSet<String>) -> bool {
    if lower_set.contains(&written.to_lowercase()) {
        return true;
    }
    let sq = english_phonetic::compacted(written);
    !sq.is_empty() && squeezed_set.contains(&sq)
}

fn has_internal_upper(text: &str) -> bool {
    text.chars().skip(1).any(|c| c.is_ascii_uppercase())
}

fn word_ranges(characters: &[char]) -> Vec<Range<usize>> {
    let mut ranges = Vec::new();
    let mut index = 0usize;
    while index < characters.len() {
        if !is_word_character(characters[index]) {
            index += 1;
            continue;
        }
        let mut end = index;
        loop {
            while end < characters.len() && is_word_character(characters[end]) {
                end += 1;
            }
            if end + 1 < characters.len()
                && matches!(characters[end], '-' | '.')
                && is_word_character(characters[end + 1])
            {
                end += 1;
            } else {
                break;
            }
        }
        ranges.push(index..end);
        index = end;
    }
    ranges
}

fn stand_together(window: &[Range<usize>], characters: &[char]) -> bool {
    window.windows(2).all(|pair| {
        let gap = &characters[pair[0].end..pair[1].start];
        !gap.is_empty() && gap.iter().all(|&c| c == ' ')
    })
}

fn is_cyrillic_char(c: char) -> bool {
    (0x0400..=0x04FF).contains(&(c as u32))
}

fn is_cyrillic_word(word: &str) -> bool {
    !word.is_empty() && word.chars().all(is_cyrillic_char)
}

fn is_cyrillic_window(slice: &[char]) -> bool {
    let mut has_cyrillic = false;
    for &c in slice {
        if c == ' ' || c == '-' {
            continue;
        }
        if is_cyrillic_char(c) {
            has_cyrillic = true;
        } else {
            return false;
        }
    }
    has_cyrillic
}

fn ru_stems(word: &str) -> Vec<String> {
    let mut found = Vec::new();
    for &ending in RU_INFLECTION_ENDINGS {
        if let Some(stem) = word.strip_suffix(ending) {
            if stem.chars().count() >= 3 {
                found.push(stem.to_string());
                found.push(format!("{stem}\u{0439}"));
            }
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pipeline::TextPipeline;

    fn pack_pipeline() -> TextPipeline {
        TextPipeline {
            context: DictationContext {
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        }
    }

    #[test]
    fn rewrites_sound_alikes_when_technical_context_supports_them() {
        let p = pack_pipeline();
        let cases = [
            (
                "I tested Quen 3 on this task and it was fast.",
                "I tested Qwen 3 on this task and it was fast.",
            ),
            (
                "I tested Quint3 on this task and it was fast.",
                "I tested Qwen 3 on this task and it was fast.",
            ),
            (
                "I tested Gwen 3 on this task and it was fast.",
                "I tested Qwen 3 on this task and it was fast.",
            ),
            (
                "Compare Gemini with Quinn and Claude.",
                "Compare Gemini with Qwen and Claude.",
            ),
            (
                "Compare Gemini with Queen and Claude.",
                "Compare Gemini with Qwen and Claude.",
            ),
            (
                "Ask cloud code to fix the failing test.",
                "Ask Claude Code to fix the failing test.",
            ),
            (
                "Ask clone code to fix the failing test.",
                "Ask Claude Code to fix the failing test.",
            ),
            (
                "The codecs agent wrote this function.",
                "The Codex agent wrote this function.",
            ),
            (
                "We launch on product hand next Tuesday.",
                "We launch on Product Hunt next Tuesday.",
            ),
            (
                "Upload the new build to test flight.",
                "Upload the new build to TestFlight.",
            ),
            (
                "Upload the new build to test fly it.",
                "Upload the new build to TestFlight.",
            ),
            (
                "The voice was made with 11 labs.",
                "The voice was made with ElevenLabs.",
            ),
            (
                "Put the weights on hugging face under an open license.",
                "Put the weights on Hugging Face under an open license.",
            ),
            (
                "OpenRamble types what I say into cursor.",
                "OpenRamble types what I say into Cursor.",
            ),
            (
                "Open Rambale types what I say into Cursor.",
                "OpenRamble types what I say into Cursor.",
            ),
            (
                "We rewrote the parser in rust using cargo.",
                "We rewrote the parser in Rust using cargo.",
            ),
            (
                "Build the iOS app in swift with Xcode.",
                "Build the iOS app in Swift with Xcode.",
            ),
            (
                "Запусти квен и дипсик локально.",
                "Запусти Qwen и DeepSeek локально.",
            ),
            (
                "Напиши скрипт на питоне для FastAPI.",
                "Напиши скрипт на Python для FastAPI.",
            ),
            (
                "Запусти PyTorch на куда с GPU.",
                "Запусти PyTorch на CUDA с GPU.",
            ),
        ];
        for (input, expected) in cases {
            assert_eq!(p.process(input).text, expected, "input: {input}");
        }
    }

    #[test]
    fn ordinary_traps_and_everyday_sentences_stay_untouched() {
        let on = pack_pipeline();
        let off = TextPipeline {
            phonetic_matching: false,
            ..Default::default()
        };
        let traps = [
            "The Queen visited the city on Tuesday.",
            "The cloud covered the whole sky by noon.",
            "Old video codecs waste a lot of space.",
            "She opposed agents of change all her life.",
            "The first test flight lasted nine minutes.",
            "He gave me a hand with the product.",
            "Move the cursor to the left.",
            "The iron gate had rust on it.",
            "She made a swift recovery.",
            "We counted 11 labs on that floor of the hospital.",
            "Deploy the agent to the cloud server tonight.",
            "Write a short test first, then make it pass, then clean up.",
            "The backend is fine, the problem is in the frontend cache.",
            "Куда ты идёшь сегодня вечером?",
            "У меня дома живёт питон.",
            "К нам завтра придут гости.",
        ];
        for sentence in traps {
            assert_eq!(
                on.process(sentence).text,
                off.process(sentence).text,
                "false flip on: {sentence}"
            );
        }
    }

    #[test]
    fn field_terms_recent_terms_and_protected_spans_work() {
        let with_field = TextPipeline {
            context: DictationContext {
                field_terms: vec!["Qwen".to_string()],
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(with_field.process("Try Queen next.").text, "Try Qwen next.");
        assert_eq!(
            with_field
                .process("Check `queen` in /tmp/codecs/file.txt.")
                .text,
            "Check `queen` in /tmp/codecs/file.txt."
        );

        let with_recent = TextPipeline {
            context: DictationContext {
                recent_terms: vec!["Codex".to_string()],
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(with_recent.process("Ask codecs.").text, "Ask Codex.");

        let custom_field = TextPipeline {
            context: DictationContext {
                field_terms: vec!["ZedGraph".to_string()],
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(
            custom_field.process("Open Zed Graf now.").text,
            "Open ZedGraph now."
        );
    }

    #[test]
    fn an_ordinary_english_word_is_not_the_name_it_sounds_like() {
        let names = ["OpenAI", "Klaus", "CORS", "Mondi"];
        let pipeline = TextPipeline {
            replacements: names
                .map(|name| DictionaryReplacement::new(name, name, name))
                .to_vec(),
            context: DictationContext {
                field_terms: names.map(String::from).to_vec(),
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        };
        for ordinary in [
            "Please open the door.",
            "Take the course with the class.",
            "I don't mind.",
        ] {
            assert_eq!(pipeline.process(ordinary).text, ordinary);
        }
        assert_eq!(
            pipeline.process("Ask mondee about it.").text,
            "Ask Mondi about it."
        );
    }

    #[test]
    fn short_name_safety_rule_requires_second_sign_for_plain_3_or_4_letter_names() {
        for name in ["Qwen", "Rust", "Vite", "Deno", "CUDA", "LLVM"] {
            assert!(
                requires_second_sign_for_short_name(name),
                "{name} must require a second sign"
            );
        }
        for exempt in [
            "iOS", "macOS", "gRPC", "OpenAI", "GPT4", "Q4", "Claude", "Codex", "Swift",
        ] {
            assert!(
                !requires_second_sign_for_short_name(exempt),
                "{exempt} must not trigger 3-4 letter rule"
            );
        }

        let general = pack_pipeline();
        assert_eq!(
            general.process("Use cuda for the project.").text,
            "Use cuda for the project."
        );
        assert_eq!(
            general.process("Run groq for the task.").text,
            "Run groq for the task."
        );
        assert_eq!(general.process("Try tmux later.").text, "Try tmux later.");

        let with_screen = TextPipeline {
            context: DictationContext {
                field_terms: vec!["CUDA".to_string()],
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(
            with_screen.process("Use cuda for the project.").text,
            "Use CUDA for the project."
        );

        let in_editor = TextPipeline {
            context: DictationContext {
                app_category: ContextAppCategory::CodeEditor,
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(
            in_editor.process("Use cuda for the project.").text,
            "Use CUDA for the project."
        );

        assert_eq!(
            general.process("Use cuda on the GPU.").text,
            "Use CUDA on the GPU."
        );
    }

    #[test]
    fn acoustic_verification_respects_margins_fallbacks_case_skip_and_budget() {
        use std::cell::Cell;

        let with_field = TextPipeline {
            context: DictationContext {
                field_terms: vec!["Qwen".to_string()],
                use_built_in_pack: true,
                ..Default::default()
            },
            ..Default::default()
        };
        let timed = vec![
            TimedWordSpan {
                text: "Try".into(),
                start_ms: 0,
                end_ms: 180,
            },
            TimedWordSpan {
                text: "Queen".into(),
                start_ms: 200,
                end_ms: 620,
            },
            TimedWordSpan {
                text: "next.".into(),
                start_ms: 640,
                end_ms: 920,
            },
        ];

        // Within margin (-2.4 >= -1.2 - 2.8): accepted.
        let accept_scorer = |text: &str, start_ms: i64, end_ms: i64| -> Option<f32> {
            assert_eq!(start_ms, 200);
            assert_eq!(end_ms, 620);
            Some(if text == "Qwen" { -2.4 } else { -1.2 })
        };
        assert_eq!(
            with_field
                .process_with_acoustic("Try Queen next.", &timed, Some(&accept_scorer))
                .text,
            "Try Qwen next."
        );

        // Outside margin (-5.2 < -0.8 - 2.8): rejected even with brand name on screen.
        let reject_scorer = |text: &str, _: i64, _: i64| -> Option<f32> {
            Some(if text == "Qwen" { -5.2 } else { -0.8 })
        };
        assert_eq!(
            with_field
                .process_with_acoustic("Try Queen next.", &timed, Some(&reject_scorer))
                .text,
            "Try Queen next."
        );

        // A second listen displaced the take. Its words still need verification.
        assert_eq!(
            with_field
                .process_with_acoustic("Try Queen next.", &timed, None)
                .text,
            "Try Queen next."
        );

        // Unavailable scorer (None): deterministic text-only fallback.
        let none_scorer = |_: &str, _: i64, _: i64| -> Option<f32> { None };
        assert_eq!(
            with_field
                .process_with_acoustic("Try Queen next.", &timed, Some(&none_scorer))
                .text,
            "Try Qwen next."
        );

        // Pure case-only rewrite does not invoke the acoustic scorer.
        let case_calls = Cell::new(0usize);
        let case_scorer = |_: &str, _: i64, _: i64| -> Option<f32> {
            case_calls.set(case_calls.get() + 1);
            Some(-10.0)
        };
        let rust_words = vec![
            TimedWordSpan {
                text: "We".into(),
                start_ms: 0,
                end_ms: 100,
            },
            TimedWordSpan {
                text: "rewrote".into(),
                start_ms: 110,
                end_ms: 300,
            },
            TimedWordSpan {
                text: "the".into(),
                start_ms: 310,
                end_ms: 380,
            },
            TimedWordSpan {
                text: "parser".into(),
                start_ms: 390,
                end_ms: 600,
            },
            TimedWordSpan {
                text: "in".into(),
                start_ms: 610,
                end_ms: 690,
            },
            TimedWordSpan {
                text: "rust".into(),
                start_ms: 700,
                end_ms: 950,
            },
            TimedWordSpan {
                text: "using".into(),
                start_ms: 960,
                end_ms: 1150,
            },
            TimedWordSpan {
                text: "cargo.".into(),
                start_ms: 1160,
                end_ms: 1450,
            },
        ];
        assert_eq!(
            pack_pipeline()
                .process_with_acoustic(
                    "We rewrote the parser in rust using cargo.",
                    &rust_words,
                    Some(&case_scorer),
                )
                .text,
            "We rewrote the parser in Rust using cargo."
        );
        assert_eq!(case_calls.get(), 0);

        // Cross-script Cyrillic -> Latin uses the wider 5.0 margin.
        let ru_words = vec![
            TimedWordSpan {
                text: "Запусти".into(),
                start_ms: 0,
                end_ms: 400,
            },
            TimedWordSpan {
                text: "квен".into(),
                start_ms: 420,
                end_ms: 780,
            },
            TimedWordSpan {
                text: "и".into(),
                start_ms: 800,
                end_ms: 860,
            },
            TimedWordSpan {
                text: "дипсик".into(),
                start_ms: 880,
                end_ms: 1300,
            },
            TimedWordSpan {
                text: "локально.".into(),
                start_ms: 1320,
                end_ms: 1800,
            },
        ];
        let ru_accept = |text: &str, _: i64, _: i64| -> Option<f32> {
            Some(if text == "Qwen" || text == "DeepSeek" {
                -4.6
            } else {
                -1.0
            })
        };
        assert_eq!(
            pack_pipeline()
                .process_with_acoustic(
                    "Запусти квен и дипсик локально.",
                    &ru_words,
                    Some(&ru_accept)
                )
                .text,
            "Запусти Qwen и DeepSeek локально."
        );
        let ru_reject = |text: &str, _: i64, _: i64| -> Option<f32> {
            Some(if text == "Qwen" || text == "DeepSeek" {
                -7.5
            } else {
                -1.0
            })
        };
        assert_eq!(
            pack_pipeline()
                .process_with_acoustic(
                    "Запусти квен и дипсик локально.",
                    &ru_words,
                    Some(&ru_reject)
                )
                .text,
            "Запусти квен и дипсик локально."
        );

        // Stage 4.5 NameSpelling shares the acoustic verifier.
        let taught = TextPipeline::with_replacements(vec![
            DictionaryReplacement::new("xc", "Xcode", "Xcode"),
            DictionaryReplacement::new("tf", "TestFlight", "TestFlight"),
        ]);
        let tf_words = vec![
            TimedWordSpan {
                text: "Upload".into(),
                start_ms: 0,
                end_ms: 250,
            },
            TimedWordSpan {
                text: "Xcode".into(),
                start_ms: 260,
                end_ms: 500,
            },
            TimedWordSpan {
                text: "to".into(),
                start_ms: 510,
                end_ms: 600,
            },
            TimedWordSpan {
                text: "test".into(),
                start_ms: 620,
                end_ms: 850,
            },
            TimedWordSpan {
                text: "flight.".into(),
                start_ms: 860,
                end_ms: 1150,
            },
        ];
        let tf_reject = |text: &str, _: i64, _: i64| -> Option<f32> {
            Some(if text == "TestFlight" { -4.5 } else { -0.7 })
        };
        assert_eq!(
            taught
                .process_with_acoustic("Upload Xcode to test flight.", &tf_words, Some(&tf_reject))
                .text,
            "Upload Xcode to test flight."
        );
        let tf_accept = |text: &str, _: i64, _: i64| -> Option<f32> {
            Some(if text == "TestFlight" { -1.4 } else { -0.7 })
        };
        assert_eq!(
            taught
                .process_with_acoustic("Upload Xcode to test flight.", &tf_words, Some(&tf_accept))
                .text,
            "Upload Xcode to TestFlight."
        );

        // Bounded per-take budget caps acoustic checks at MAX_ACOUSTIC_CHECKS_PER_TAKE (8).
        let calls = Cell::new(0usize);
        let counting = |text: &str, _: i64, _: i64| -> Option<f32> {
            calls.set(calls.get() + 1);
            Some(if text == "Qwen" { -1.5 } else { -1.0 })
        };
        let many_words: Vec<TimedWordSpan> = (0..12)
            .map(|i| TimedWordSpan {
                text: "Quen".into(),
                start_ms: i * 400,
                end_ms: i * 400 + 300,
            })
            .collect();
        let input = format!("{}.", ["Quen"; 12].join(" "));
        let _ = with_field.process_with_acoustic(&input, &many_words, Some(&counting));
        assert_eq!(calls.get(), MAX_ACOUSTIC_CHECKS_PER_TAKE * 2);
    }
}
