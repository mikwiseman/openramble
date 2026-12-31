//! The text pipeline: everything between what the recognizer heard and what the
//! person sees appear in their application.
//!
//! Ported from `Packages/DictationCore`. Pure functions throughout — no I/O, no
//! clock, no platform. The Swift sources and their tests are the specification;
//! where this port departs from them, the reason is written at the departure.

pub mod change_of_mind;
pub mod clean;
pub mod context_gate;
pub mod correction_learning;
pub mod cyrillic;
mod deletion;
pub mod dev_pack;
pub mod dictionary;
pub mod en_numbers;
pub mod everyday_names;
pub mod false_stops;
pub mod heard_names;
pub mod leading_ear;
pub mod leading_english;
pub mod leading_parts;
mod letters;
pub mod lists;
mod literal;
pub mod little_words;
pub mod name_spelling;
pub mod own_names;
pub mod paragraphs;
pub mod phonetic;
pub mod pipeline;
pub mod polish;
pub mod pronoun;
pub mod punctuation;
pub mod ru_address;
mod ru_marks;
pub mod ru_numbers;
pub mod second_ear;
pub mod shape;
mod shared_runs;
mod snippet_spelling;
pub mod snippets;
pub mod span;
pub mod spelled;
pub mod split_time;
pub mod spoken_marks;
pub mod starter;
pub mod taught;
pub mod thinking_pauses;
pub mod tone;
pub mod typography;
mod whole_numbers;
pub mod word_fix;
mod word_set;
pub mod written;
pub mod yo;

pub use clean::PromptMode;
pub use context_gate::{
    requires_second_sign_for_short_name, AcousticSpanScorer, AcousticVerificationConfig,
    ContextAppCategory, DictationContext, TimedWordSpan, CROSS_SCRIPT_ACOUSTIC_MARGIN,
    MAX_ACOUSTIC_CHECKS_PER_TAKE, SAME_SCRIPT_ACOUSTIC_MARGIN,
};
pub use correction_learning::{
    propose as propose_corrections, MAXIMUM_PROPOSALS_PER_CORRECTION, MAXIMUM_WORDS_PER_CORRECTION,
};
pub use dev_pack::{english_phonetic, DevTermPack, TermPackEntry};
pub use pipeline::{Output, Provenance, Run, TextPipeline, TrailingCommand};
pub use snippets::VoiceSnippet;
pub use span::{detect, ProtectedSpan, SpanKind};
pub use taught::taught_forms;
pub use tone::ToneProfile;
