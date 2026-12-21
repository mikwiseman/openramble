//! The boundary the Swift app will call across.
//!
//! Nothing consumes this yet. It exists now because the cost of discovering that
//! a core API cannot cross an FFI boundary is proportional to how much has been
//! built on top of it — finding out during the macOS migration would mean
//! reshaping types that three platforms already depend on. Compiling this from
//! day one turns that into a build error on the commit that causes it.
//!
//! The types here deliberately mirror the core's rather than re-exporting them.
//! That is not duplication for its own sake: it keeps the published surface an
//! explicit, reviewable decision, so an internal refactor cannot silently change
//! what Swift sees.

// UniFFI's generated scaffolding is `unsafe` by nature — it hands raw pointers
// across a language boundary. The workspace denies unsafe code, and this crate
// is the single, deliberate exception. No hand-written `unsafe` belongs here:
// everything below is safe Rust delegating to the core.
#![allow(unsafe_code)]

use std::sync::Mutex;
use std::time::Duration;

use ramble_core::session;
use ramble_text::dictionary::DictionaryReplacement;
use ramble_text::pipeline::{TextPipeline, TrailingCommand};
use ramble_text::snippets::VoiceSnippet;
use ramble_text::span::SpanKind;
use ramble_text::{ContextAppCategory, DictationContext, PromptMode, TimedWordSpan, ToneProfile};

uniffi::setup_scaffolding!();

// MARK: - Session state

/// State of the dictation session. Mirrors [`session::DictationState`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDictationState {
    Idle,
    Preparing,
    Listening,
    Transcribing,
    Inserting,
}

impl From<FfiDictationState> for session::DictationState {
    fn from(value: FfiDictationState) -> Self {
        match value {
            FfiDictationState::Idle => session::DictationState::Idle,
            FfiDictationState::Preparing => session::DictationState::Preparing,
            FfiDictationState::Listening => session::DictationState::Listening,
            FfiDictationState::Transcribing => session::DictationState::Transcribing,
            FfiDictationState::Inserting => session::DictationState::Inserting,
        }
    }
}

/// What a hotkey release means. Mirrors [`session::DeferredStopDecision`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiStopDecision {
    StopNow,
    DeferUntilListening,
    Ignore,
    NoSession,
}

/// Where dictated text is going. Mirrors [`ramble_text::PromptMode`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPromptMode {
    Verbatim,
    Prose,
}

impl From<FfiPromptMode> for PromptMode {
    fn from(value: FfiPromptMode) -> Self {
        match value {
            FfiPromptMode::Verbatim => PromptMode::Verbatim,
            FfiPromptMode::Prose => PromptMode::Prose,
        }
    }
}

/// Deterministic zero-LLM formatting profile. Mirrors [`ramble_text::ToneProfile`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiToneProfile {
    Casual,
    Prose,
    CodeTerminal,
    Literal,
}

impl From<FfiToneProfile> for ToneProfile {
    fn from(value: FfiToneProfile) -> Self {
        match value {
            FfiToneProfile::Casual => ToneProfile::Casual,
            FfiToneProfile::Prose => ToneProfile::Prose,
            FfiToneProfile::CodeTerminal => ToneProfile::CodeTerminal,
            FfiToneProfile::Literal => ToneProfile::Literal,
        }
    }
}

/// What to do with a recording too short to recognize.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiShortRecordingOutcome {
    DropSilently,
    ReportSilentInput,
}

#[uniffi::export]
pub fn state_is_busy(state: FfiDictationState) -> bool {
    session::DictationState::from(state).is_busy()
}

#[uniffi::export]
pub fn state_is_capturing(state: FfiDictationState) -> bool {
    session::DictationState::from(state).is_capturing()
}

#[uniffi::export]
pub fn decide_stop(state: FfiDictationState, is_hands_free: bool) -> FfiStopDecision {
    match session::decide_stop(state.into(), is_hands_free) {
        session::DeferredStopDecision::StopNow => FfiStopDecision::StopNow,
        session::DeferredStopDecision::DeferUntilListening => FfiStopDecision::DeferUntilListening,
        session::DeferredStopDecision::Ignore => FfiStopDecision::Ignore,
        session::DeferredStopDecision::NoSession => FfiStopDecision::NoSession,
    }
}

#[uniffi::export]
pub fn can_start(state: FfiDictationState, is_enabled: bool, is_model_ready: bool) -> bool {
    session::can_start(state.into(), is_enabled, is_model_ready)
}

#[uniffi::export]
pub fn can_cancel(state: FfiDictationState) -> bool {
    session::can_cancel(state.into())
}

#[uniffi::export]
pub fn should_continue(
    state: FfiDictationState,
    cancellation_requested: bool,
    task_cancelled: bool,
) -> bool {
    session::should_continue(state.into(), cancellation_requested, task_cancelled)
}

#[uniffi::export]
pub fn is_worth_transcribing(duration: Duration) -> bool {
    session::DurationPolicy::is_worth_transcribing(duration.as_secs_f64())
}

#[uniffi::export]
pub fn outcome_for_short_recording(held: Duration) -> FfiShortRecordingOutcome {
    match session::DurationPolicy::outcome_for_short_recording(held.as_secs_f64()) {
        session::ShortRecordingOutcome::DropSilently => FfiShortRecordingOutcome::DropSilently,
        session::ShortRecordingOutcome::ReportSilentInput => {
            FfiShortRecordingOutcome::ReportSilentInput
        }
    }
}

/// How long recognition may run before the engine is presumed wedged.
#[uniffi::export]
pub fn deadline_for_audio(audio: Duration) -> Duration {
    session::deadline_for_audio(audio)
}

// MARK: - The hold-to-talk gesture

/// What the gesture means. Mirrors [`ramble_core::hotkey::Action`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiGestureAction {
    None,
    Press,
    Release { after: Duration },
    DoubleTap,
    StopHandsFree,
    AbortShortcut,
}

impl From<ramble_core::hotkey::Action> for FfiGestureAction {
    fn from(value: ramble_core::hotkey::Action) -> Self {
        use ramble_core::hotkey::Action;
        match value {
            Action::None => FfiGestureAction::None,
            Action::Press => FfiGestureAction::Press,
            Action::Release { after } => FfiGestureAction::Release { after },
            Action::DoubleTap => FfiGestureAction::DoubleTap,
            Action::StopHandsFree => FfiGestureAction::StopHandsFree,
            Action::AbortShortcut => FfiGestureAction::AbortShortcut,
        }
    }
}

/// The gesture machine.
///
/// Behind a mutex because a UniFFI object is shared and must be `Sync`, while the
/// machine itself is a plain state machine that mutates on every event. The lock
/// is uncontended in practice: keyboard events arrive on one thread.
#[derive(uniffi::Object)]
pub struct FfiGestureMachine {
    inner: Mutex<ramble_core::hotkey::GestureMachine>,
}

#[uniffi::export]
impl FfiGestureMachine {
    #[uniffi::constructor]
    pub fn new(double_tap_window: Duration) -> Self {
        Self {
            inner: Mutex::new(ramble_core::hotkey::GestureMachine::new(double_tap_window)),
        }
    }

    /// Feed a modifier change.
    ///
    /// The adapter must have resolved which physical key this is — see
    /// `ModifierEvent` in ramble-core for why the category flag is never enough.
    pub fn handle(
        &self,
        is_hotkey_key: bool,
        is_hotkey_down: bool,
        is_exclusive: bool,
        at: Duration,
    ) -> FfiGestureAction {
        let event = if is_hotkey_key {
            ramble_core::hotkey::ModifierEvent::hotkey(is_hotkey_down, is_exclusive, at)
        } else {
            ramble_core::hotkey::ModifierEvent::foreign(is_hotkey_down, is_exclusive, at)
        };
        self.locked().handle(event).into()
    }

    pub fn handle_foreign_key_down(&self, at: Duration) -> FfiGestureAction {
        self.locked().handle_foreign_key_down(at).into()
    }

    pub fn rebind(&self) -> FfiGestureAction {
        self.locked().rebind().into()
    }

    pub fn reset(&self) {
        self.locked().reset();
    }

    pub fn is_held(&self) -> bool {
        self.locked().is_held()
    }

    pub fn set_hands_free_active(&self, active: bool) {
        self.locked().is_hands_free_active = active;
    }
}

impl FfiGestureMachine {
    /// A poisoned lock would mean a panic inside the machine, which holds no
    /// invariant worth protecting — recovering keeps a keyboard working rather
    /// than taking the app down with it.
    fn locked(&self) -> std::sync::MutexGuard<'_, ramble_core::hotkey::GestureMachine> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

// MARK: - Installed model

/// What the store knows about the install.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiModelState {
    NotInstalled,
    Ready,
    /// Present but unusable, with the reason a person can act on.
    NeedsRepair {
        reason: String,
    },
}

/// Where an install lives and whether it is usable.
///
/// The layout is a contract with the shipping Mac: it must adopt a tree Swift
/// already wrote rather than downloading 739 MB again.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiModelReport {
    pub state: FfiModelState,
    /// The directory to hand the recognizer. Meaningful only when ready.
    pub engine_directory: String,
    pub total_byte_count: i64,
}

#[uniffi::export]
pub fn inspect_model(manifest_json: String, root: String) -> Result<FfiModelReport, FfiError> {
    let manifest = ramble_model::Manifest::parse(&manifest_json)
        .map_err(|error| FfiError::Manifest(error.to_string()))?;
    let store = ramble_model::ModelStore::new(manifest, &root);
    // Anything an interrupted install left behind is settled before a state is
    // reported, so nobody is shown "not installed" for a tree that is merely
    // mid-promotion.
    let _ = store.recover_interrupted_promotion();

    Ok(FfiModelReport {
        state: match store.state() {
            ramble_model::ModelState::NotInstalled => FfiModelState::NotInstalled,
            ramble_model::ModelState::Ready => FfiModelState::Ready,
            ramble_model::ModelState::NeedsRepair(reason) => FfiModelState::NeedsRepair { reason },
        },
        engine_directory: store.engine_directory().to_string_lossy().into_owned(),
        total_byte_count: store.manifest.total_byte_count(),
    })
}

// MARK: - History

/// One remembered dictation.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiHistoryEntry {
    pub id: String,
    /// Foundation's own reference date, so a file written by either side reads
    /// identically on the other.
    pub date: f64,
    pub text: String,
    pub audio_file_name: Option<String>,
}

#[uniffi::export]
pub fn load_history(directory: String) -> Vec<FfiHistoryEntry> {
    ramble_history::HistoryStore::new(&directory)
        .load()
        .into_iter()
        .map(|entry| FfiHistoryEntry {
            id: entry.id,
            date: entry.date.0,
            text: entry.text,
            audio_file_name: entry.audio_file_name,
        })
        .collect()
}

/// What went wrong, in a form Swift can catch.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("{0}")]
    Manifest(String),
    #[error("{0}")]
    InvalidInput(String),
}

// MARK: - Text

/// One dictionary entry. Mirrors [`DictionaryReplacement`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiReplacement {
    pub id: String,
    pub spoken: String,
    pub written: String,
    pub inflects: bool,
    pub no_acoustic_boost: bool,
    pub allows_phonetic_matching: bool,
}

impl From<FfiReplacement> for DictionaryReplacement {
    fn from(value: FfiReplacement) -> Self {
        DictionaryReplacement {
            id: value.id,
            spoken: value.spoken,
            written: value.written,
            inflects: value.inflects,
            no_acoustic_boost: value.no_acoustic_boost,
            allows_phonetic_matching: value.allows_phonetic_matching,
        }
    }
}

/// A command spoken at the end of a dictation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiTrailingCommand {
    PressReturn,
    NewLine,
}

/// A protected piece of the final text.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSpan {
    pub kind: FfiSpanKind,
    pub start: u32,
    pub end: u32,
    pub text: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpanKind {
    Backticks,
    Path,
    Flag,
    Identifier,
}

/// What the pipeline produced.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTextResult {
    pub text: String,
    pub command: Option<FfiTrailingCommand>,
    /// The state after the dictionary and before any cosmetics — the honest
    /// answer to "did the dictionary fire, or did the polisher move something?"
    pub after_dictionary: String,
    pub spans: Vec<FfiSpan>,
}

/// One voice snippet. Mirrors [`VoiceSnippet`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSnippet {
    pub id: String,
    pub trigger: String,
    pub expansion: String,
}

impl From<FfiSnippet> for VoiceSnippet {
    fn from(value: FfiSnippet) -> Self {
        VoiceSnippet {
            id: value.id,
            trigger: value.trigger,
            expansion: value.expansion,
        }
    }
}

/// Coarse application category for context-gated term disambiguation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiContextAppCategory {
    General,
    CodeEditor,
    Terminal,
    AiChat,
}

impl From<FfiContextAppCategory> for ContextAppCategory {
    fn from(value: FfiContextAppCategory) -> Self {
        match value {
            FfiContextAppCategory::General => ContextAppCategory::General,
            FfiContextAppCategory::CodeEditor => ContextAppCategory::CodeEditor,
            FfiContextAppCategory::Terminal => ContextAppCategory::Terminal,
            FfiContextAppCategory::AiChat => ContextAppCategory::AiChat,
        }
    }
}

/// Surrounding context passed across FFI for Stage 4.6 term disambiguation.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiDictationContext {
    pub field_terms: Vec<String>,
    pub app_category: FfiContextAppCategory,
    pub recent_terms: Vec<String>,
    pub use_built_in_pack: bool,
}

impl From<FfiDictationContext> for DictationContext {
    fn from(value: FfiDictationContext) -> Self {
        DictationContext {
            field_terms: value.field_terms,
            app_category: value.app_category.into(),
            recent_terms: value.recent_terms,
            use_built_in_pack: value.use_built_in_pack,
        }
    }
}

/// Run the text pipeline.
#[uniffi::export]
pub fn process_text(
    recognized: String,
    replacements: Vec<FfiReplacement>,
    allow_press_return_command: bool,
    phonetic_matching: bool,
    spoken_corrections: bool,
    mode: FfiPromptMode,
) -> FfiTextResult {
    process_text_with_snippets(
        recognized,
        replacements,
        Vec::new(),
        allow_press_return_command,
        phonetic_matching,
        spoken_corrections,
        mode,
    )
}

/// Run the text pipeline with voice snippets.
#[uniffi::export]
pub fn process_text_with_snippets(
    recognized: String,
    replacements: Vec<FfiReplacement>,
    snippets: Vec<FfiSnippet>,
    allow_press_return_command: bool,
    phonetic_matching: bool,
    spoken_corrections: bool,
    mode: FfiPromptMode,
) -> FfiTextResult {
    process_text_with_context(
        recognized,
        replacements,
        snippets,
        allow_press_return_command,
        phonetic_matching,
        spoken_corrections,
        mode,
        FfiDictationContext {
            field_terms: Vec::new(),
            app_category: FfiContextAppCategory::General,
            recent_terms: Vec::new(),
            use_built_in_pack: false,
        },
    )
}

/// One word with millisecond bounds from the recognizer. Mirrors [`TimedWordSpan`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTimedWordSpan {
    pub text: String,
    pub start_ms: i64,
    pub end_ms: i64,
}

impl From<FfiTimedWordSpan> for TimedWordSpan {
    fn from(value: FfiTimedWordSpan) -> Self {
        TimedWordSpan {
            text: value.text,
            start_ms: value.start_ms,
            end_ms: value.end_ms,
        }
    }
}

/// Callback implemented by the host engine to score a candidate phrase against
/// the cached encoder frames of `[start_ms, end_ms]`.
#[uniffi::export(callback_interface)]
pub trait FfiAcousticSpanScorer: Send + Sync {
    fn score_span(&self, text: String, start_ms: i64, end_ms: i64) -> Option<f32>;
}

/// Run the text pipeline with voice snippets and disambiguation context.
#[allow(clippy::too_many_arguments)]
#[uniffi::export]
pub fn process_text_with_context(
    recognized: String,
    replacements: Vec<FfiReplacement>,
    snippets: Vec<FfiSnippet>,
    allow_press_return_command: bool,
    phonetic_matching: bool,
    spoken_corrections: bool,
    mode: FfiPromptMode,
    context: FfiDictationContext,
) -> FfiTextResult {
    process_text_with_acoustic(
        recognized,
        replacements,
        snippets,
        allow_press_return_command,
        phonetic_matching,
        spoken_corrections,
        mode,
        context,
        Vec::new(),
        None,
    )
}

/// Run the text pipeline with disambiguation context and optional acoustic span
/// verification over word-timed spans.
#[allow(clippy::too_many_arguments)]
#[uniffi::export]
pub fn process_text_with_acoustic(
    recognized: String,
    replacements: Vec<FfiReplacement>,
    snippets: Vec<FfiSnippet>,
    allow_press_return_command: bool,
    phonetic_matching: bool,
    spoken_corrections: bool,
    mode: FfiPromptMode,
    context: FfiDictationContext,
    timed_words: Vec<FfiTimedWordSpan>,
    scorer: Option<Box<dyn FfiAcousticSpanScorer>>,
) -> FfiTextResult {
    process_text_with_acoustic_and_tone(
        recognized,
        replacements,
        snippets,
        allow_press_return_command,
        phonetic_matching,
        spoken_corrections,
        mode,
        context,
        timed_words,
        scorer,
        None,
    )
}

/// Run the text pipeline with context and an explicit deterministic tone profile.
#[allow(clippy::too_many_arguments)]
#[uniffi::export]
pub fn process_text_with_tone(
    recognized: String,
    replacements: Vec<FfiReplacement>,
    snippets: Vec<FfiSnippet>,
    allow_press_return_command: bool,
    phonetic_matching: bool,
    spoken_corrections: bool,
    mode: FfiPromptMode,
    context: FfiDictationContext,
    tone_profile: Option<FfiToneProfile>,
) -> FfiTextResult {
    process_text_with_acoustic_and_tone(
        recognized,
        replacements,
        snippets,
        allow_press_return_command,
        phonetic_matching,
        spoken_corrections,
        mode,
        context,
        Vec::new(),
        None,
        tone_profile,
    )
}

/// Run the text pipeline with context, optional acoustic verification, and optional tone profile.
#[allow(clippy::too_many_arguments)]
#[uniffi::export]
pub fn process_text_with_acoustic_and_tone(
    recognized: String,
    replacements: Vec<FfiReplacement>,
    snippets: Vec<FfiSnippet>,
    allow_press_return_command: bool,
    phonetic_matching: bool,
    spoken_corrections: bool,
    mode: FfiPromptMode,
    context: FfiDictationContext,
    timed_words: Vec<FfiTimedWordSpan>,
    scorer: Option<Box<dyn FfiAcousticSpanScorer>>,
    tone_profile: Option<FfiToneProfile>,
) -> FfiTextResult {
    let pipeline = TextPipeline {
        replacements: replacements.into_iter().map(Into::into).collect(),
        snippets: snippets.into_iter().map(Into::into).collect(),
        allow_press_return_command,
        phonetic_matching,
        spoken_corrections,
        mode: mode.into(),
        context: context.into(),
        tone_profile: tone_profile.map(Into::into),
    };
    let words: Vec<TimedWordSpan> = timed_words.into_iter().map(Into::into).collect();
    let run = match scorer {
        Some(callback) if !words.is_empty() => {
            let adapter = |text: &str, start_ms: i64, end_ms: i64| -> Option<f32> {
                callback.score_span(text.to_string(), start_ms, end_ms)
            };
            pipeline.run_with_acoustic(&recognized, &words, Some(&adapter))
        }
        _ => pipeline.run(&recognized),
    };
    FfiTextResult {
        text: run.output.text,
        command: run.output.command.map(|command| match command {
            TrailingCommand::PressReturn => FfiTrailingCommand::PressReturn,
            TrailingCommand::NewLine => FfiTrailingCommand::NewLine,
        }),
        after_dictionary: run.provenance.after_dictionary,
        spans: run
            .provenance
            .spans
            .into_iter()
            .map(|span| FfiSpan {
                kind: match span.kind {
                    SpanKind::Backticks => FfiSpanKind::Backticks,
                    SpanKind::Path => FfiSpanKind::Path,
                    SpanKind::Flag => FfiSpanKind::Flag,
                    SpanKind::Identifier => FfiSpanKind::Identifier,
                },
                // Character offsets, not bytes — the whole pipeline counts in
                // characters, and Swift reading these must too.
                start: span.start as u32,
                end: span.end as u32,
                text: span.text,
            })
            .collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_boundary_carries_the_same_answers_as_the_core() {
        assert!(state_is_capturing(FfiDictationState::Listening));
        assert!(!state_is_capturing(FfiDictationState::Preparing));
        assert_eq!(
            decide_stop(FfiDictationState::Preparing, false),
            FfiStopDecision::DeferUntilListening
        );
        assert!(!can_cancel(FfiDictationState::Inserting));
        assert_eq!(
            deadline_for_audio(Duration::from_secs(30)),
            Duration::from_secs(120)
        );
    }

    #[test]
    fn a_gesture_survives_the_round_trip() {
        let machine = FfiGestureMachine::new(Duration::from_millis(350));
        assert_eq!(
            machine.handle(true, true, true, Duration::ZERO),
            FfiGestureAction::Press
        );
        assert_eq!(
            machine.handle(true, false, false, Duration::from_millis(50)),
            FfiGestureAction::Release {
                after: Duration::from_millis(300)
            }
        );
        assert!(!machine.is_held());
    }

    #[test]
    fn text_crosses_with_its_spans_intact() {
        let result = process_text(
            "  \u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} TextPipeline.Output  ".to_string(),
            Vec::new(),
            false,
            true,
            true,
            FfiPromptMode::Verbatim,
        );
        assert_eq!(
            result.text,
            "\u{0421}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} TextPipeline.Output"
        );
        assert_eq!(result.spans.len(), 1);
        assert_eq!(result.spans[0].kind, FfiSpanKind::Identifier);
        // Character offsets: the Cyrillic prefix is 6 characters, not 12 bytes.
        assert_eq!(result.spans[0].start, 7);
    }

    #[test]
    fn acoustic_span_scorer_callback_controls_replacement() {
        struct MockScorer {
            qwen_score: f32,
        }
        impl FfiAcousticSpanScorer for MockScorer {
            fn score_span(&self, text: String, _start_ms: i64, _end_ms: i64) -> Option<f32> {
                Some(if text == "Qwen" {
                    self.qwen_score
                } else {
                    -1.0
                })
            }
        }

        let context = FfiDictationContext {
            field_terms: vec!["Qwen".to_string()],
            app_category: FfiContextAppCategory::CodeEditor,
            recent_terms: Vec::new(),
            use_built_in_pack: true,
        };
        let words = vec![
            FfiTimedWordSpan {
                text: "Try".to_string(),
                start_ms: 0,
                end_ms: 200,
            },
            FfiTimedWordSpan {
                text: "Queen".to_string(),
                start_ms: 220,
                end_ms: 600,
            },
            FfiTimedWordSpan {
                text: "next.".to_string(),
                start_ms: 620,
                end_ms: 900,
            },
        ];

        let accepted = process_text_with_acoustic(
            "Try Queen next.".to_string(),
            Vec::new(),
            Vec::new(),
            false,
            true,
            true,
            FfiPromptMode::Verbatim,
            context.clone(),
            words.clone(),
            Some(Box::new(MockScorer { qwen_score: -2.0 })),
        );
        assert_eq!(accepted.text, "Try Qwen next.");

        let rejected = process_text_with_acoustic(
            "Try Queen next.".to_string(),
            Vec::new(),
            Vec::new(),
            false,
            true,
            true,
            FfiPromptMode::Verbatim,
            context,
            words,
            Some(Box::new(MockScorer { qwen_score: -5.5 })),
        );
        assert_eq!(rejected.text, "Try Queen next.");
    }
}

// MARK: - Local Recall (Ask My Rambles)

/// One word span with millisecond timestamps. Mirrors [`ramble_recall::WordSpan`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRecallWordSpan {
    pub text: String,
    pub t0_ms: u64,
    pub t1_ms: u64,
}

impl From<FfiRecallWordSpan> for ramble_recall::WordSpan {
    fn from(value: FfiRecallWordSpan) -> Self {
        Self {
            text: value.text,
            t0_ms: value.t0_ms,
            t1_ms: value.t1_ms,
        }
    }
}

/// Source kind for local recall documents. Mirrors [`ramble_recall::DocumentKind`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRecallDocumentKind {
    Ramble,
    Meeting,
}

impl From<FfiRecallDocumentKind> for ramble_recall::DocumentKind {
    fn from(value: FfiRecallDocumentKind) -> Self {
        match value {
            FfiRecallDocumentKind::Ramble => ramble_recall::DocumentKind::Ramble,
            FfiRecallDocumentKind::Meeting => ramble_recall::DocumentKind::Meeting,
        }
    }
}

/// One ramble or meeting submitted to the offline recall engine.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRecallDocument {
    pub id: String,
    pub title: String,
    pub kind: FfiRecallDocumentKind,
    pub created_at_ms: i64,
    pub text: String,
    pub words: Vec<FfiRecallWordSpan>,
    pub speaker: Option<String>,
    pub tags: Vec<String>,
}

impl From<FfiRecallDocument> for ramble_recall::RecallDocument {
    fn from(value: FfiRecallDocument) -> Self {
        Self {
            id: value.id,
            title: value.title,
            kind: value.kind.into(),
            created_at_ms: value.created_at_ms,
            text: value.text,
            words: value.words.into_iter().map(Into::into).collect(),
            speaker: value.speaker,
            tags: value.tags,
        }
    }
}

/// One ranked passage citation with exact `[mm:ss]` audio coordinates.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRecallCitation {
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

/// Answer and ranked citations returned by [`recall_query`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRecallResponse {
    pub query: String,
    pub answer: String,
    pub citations: Vec<FfiRecallCitation>,
    pub matched_documents: u32,
}

/// Run offline hybrid BM25 + semantic n-gram recall across rambles and meetings.
#[uniffi::export]
pub fn recall_query(
    documents: Vec<FfiRecallDocument>,
    query: String,
    limit: u32,
) -> FfiRecallResponse {
    let mut index = ramble_recall::RecallIndex::new();
    for doc in documents {
        index.upsert(doc.into());
    }
    let response = index.ask(&query, limit as usize);
    FfiRecallResponse {
        query: response.query,
        answer: response.answer,
        citations: response
            .citations
            .into_iter()
            .map(|c| FfiRecallCitation {
                document_id: c.document_id,
                document_title: c.document_title,
                t0_ms: c.t0_ms,
                t1_ms: c.t1_ms,
                timestamp_label: c.timestamp_label,
                snippet: c.snippet,
                score: c.score,
                lexical_score: c.lexical_score,
                semantic_score: c.semantic_score,
            })
            .collect(),
        matched_documents: response.matched_documents as u32,
    }
}

/// Run offline hybrid recall with JSON-encoded [`ramble_recall::RecallDocument`] input
/// and JSON-encoded [`ramble_recall::RecallResponse`] output.
#[uniffi::export]
pub fn recall_query_json(
    documents_json: String,
    query: String,
    limit: u32,
) -> Result<String, FfiError> {
    ramble_recall::query_json(&documents_json, &query, limit as usize)
        .map_err(|err| FfiError::InvalidInput(err.to_string()))
}

// MARK: - History Modules (Flags, Vault, Telemetry, Rolling, Continuity)

/// One timestamped moment flag. Mirrors [`ramble_history::flags::MomentFlag`].
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiMomentFlag {
    pub id: String,
    pub offset_ms: u64,
    pub label: Option<String>,
    pub created_at_ms: i64,
}

impl From<FfiMomentFlag> for ramble_history::flags::MomentFlag {
    fn from(value: FfiMomentFlag) -> Self {
        ramble_history::flags::MomentFlag::new(
            value.id,
            value.offset_ms,
            value.label,
            value.created_at_ms,
        )
    }
}

/// Metadata for local Markdown/Obsidian vault rendering.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiVaultTakeMetadata {
    pub id: String,
    pub timestamp_unix_secs: i64,
    pub duration_secs: f64,
    pub language: Option<String>,
    pub mode: String,
    pub tags: Vec<String>,
    pub flags: Vec<FfiMomentFlag>,
    pub speaker_labels: Vec<String>,
    pub audio_file_name: Option<String>,
}

impl From<FfiVaultTakeMetadata> for ramble_history::markdown_vault::VaultTakeMetadata {
    fn from(value: FfiVaultTakeMetadata) -> Self {
        Self {
            id: value.id,
            timestamp_unix_secs: value.timestamp_unix_secs,
            duration_secs: value.duration_secs,
            language: value.language,
            mode: value.mode,
            tags: value.tags,
            flags: value.flags.into_iter().map(Into::into).collect(),
            speaker_labels: value.speaker_labels,
            audio_file_name: value.audio_file_name,
        }
    }
}

/// Format moment flags as a chronologically ordered Markdown bullet list.
#[uniffi::export]
pub fn format_moment_flags_markdown(flags: Vec<FfiMomentFlag>) -> String {
    let converted: Vec<ramble_history::flags::MomentFlag> =
        flags.into_iter().map(Into::into).collect();
    ramble_history::flags::format_flags_markdown(&converted)
}

/// Render a standalone Markdown note with YAML frontmatter for Obsidian/local vaults.
#[uniffi::export]
pub fn render_take_markdown(meta: FfiVaultTakeMetadata, transcript: String) -> String {
    ramble_history::markdown_vault::render_take_markdown(&meta.into(), &transcript)
}

/// Render a deterministic Bauspiel geometric SVG card from a JSON-encoded `RambleStats`.
#[uniffi::export]
pub fn render_bauspiel_stats_svg(
    stats_json: String,
    width: u32,
    height: u32,
) -> Result<String, FfiError> {
    let stats: ramble_history::stats::RambleStats =
        serde_json::from_str(&stats_json).map_err(|err| FfiError::InvalidInput(err.to_string()))?;
    Ok(stats.render_bauspiel_svg(width, height))
}

/// Check whether a Rolling Ramble can continue within `window_secs` (default 2700s).
#[uniffi::export]
pub fn rolling_ramble_can_continue(
    last_updated_secs: f64,
    now_secs: f64,
    window_secs: f64,
) -> bool {
    ramble_history::rolling::can_continue_window(last_updated_secs, now_secs, window_secs)
}

/// Seal a JSON-encoded `ContinuityPayload` into an integrity-checked `.ramblepack` JSON string.
#[uniffi::export]
pub fn continuity_bundle_seal_json(payload_json: String) -> Result<String, FfiError> {
    let payload: ramble_history::continuity::ContinuityPayload =
        serde_json::from_str(&payload_json)
            .map_err(|err| FfiError::InvalidInput(err.to_string()))?;
    let bundle = ramble_history::continuity::ContinuityBundle::seal(payload)
        .map_err(|err| FfiError::InvalidInput(err.to_string()))?;
    let bytes = bundle
        .to_bytes()
        .map_err(|err| FfiError::InvalidInput(err.to_string()))?;
    String::from_utf8(bytes).map_err(|err| FfiError::InvalidInput(err.to_string()))
}

/// Verify an integrity-checked `.ramblepack` JSON string and return its canonical JSON payload.
#[uniffi::export]
pub fn continuity_bundle_verify_json(bundle_json: String) -> Result<String, FfiError> {
    let bundle = ramble_history::continuity::ContinuityBundle::from_bytes(bundle_json.as_bytes())
        .map_err(|err| FfiError::InvalidInput(err.to_string()))?;
    serde_json::to_string(&bundle.payload).map_err(|err| FfiError::InvalidInput(err.to_string()))
}

// MARK: - Core Session Policies (Ghost Mode & Pause Tracker)

/// Return whether writing `byte_count` bytes to disk is allowed under Ghost Mode.
#[uniffi::export]
pub fn ghost_mode_allows_disk_write(ghost_active: bool, byte_count: u64) -> bool {
    let policy = if ghost_active {
        ramble_core::ghost::GhostModePolicy::active()
    } else {
        ramble_core::ghost::GhostModePolicy::inactive()
    };
    policy
        .evaluate(ramble_core::ghost::PersistencePreferences::default())
        .allows_disk_write(byte_count)
}

/// Thread-safe UniFFI wrapper around [`ramble_core::pause::RamblePauseTracker`].
#[derive(uniffi::Object)]
pub struct FfiPauseTracker {
    inner: Mutex<ramble_core::pause::RamblePauseTracker>,
}

#[uniffi::export]
impl FfiPauseTracker {
    #[uniffi::constructor]
    pub fn new(ramble_id: String) -> Self {
        Self {
            inner: Mutex::new(ramble_core::pause::RamblePauseTracker::new(ramble_id)),
        }
    }

    pub fn start(&self, at: Duration) {
        self.locked().start(at);
    }

    pub fn toggle_pause(&self, at: Duration) -> Option<bool> {
        self.locked().toggle_pause(at)
    }

    pub fn finish(&self, at: Duration) -> Duration {
        self.locked().finish(at)
    }

    pub fn active_duration(&self, at: Duration) -> Duration {
        self.locked().active_duration(at)
    }

    pub fn paused_duration(&self, at: Duration) -> Duration {
        self.locked().paused_duration(at)
    }

    pub fn is_paused(&self) -> bool {
        self.locked().is_paused()
    }

    pub fn pause_count(&self) -> u32 {
        self.locked().pause_count()
    }
}

impl FfiPauseTracker {
    fn locked(&self) -> std::sync::MutexGuard<'_, ramble_core::pause::RamblePauseTracker> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

#[cfg(test)]
mod track2_tests {
    use super::*;

    #[test]
    fn recall_and_history_and_policy_ffi_round_trip() {
        let docs = vec![FfiRecallDocument {
            id: "m1".into(),
            title: "Design Review".into(),
            kind: FfiRecallDocumentKind::Meeting,
            created_at_ms: 100,
            text: "Ship Bauspiel stats cards locally.".into(),
            words: vec![
                FfiRecallWordSpan {
                    text: "Ship".into(),
                    t0_ms: 61_000,
                    t1_ms: 61_300,
                },
                FfiRecallWordSpan {
                    text: "Bauspiel".into(),
                    t0_ms: 61_350,
                    t1_ms: 61_800,
                },
                FfiRecallWordSpan {
                    text: "stats".into(),
                    t0_ms: 61_850,
                    t1_ms: 62_100,
                },
                FfiRecallWordSpan {
                    text: "cards".into(),
                    t0_ms: 62_150,
                    t1_ms: 62_400,
                },
                FfiRecallWordSpan {
                    text: "locally.".into(),
                    t0_ms: 62_450,
                    t1_ms: 62_900,
                },
            ],
            speaker: Some("Mik".into()),
            tags: vec!["design".into()],
        }];
        let res = recall_query(docs, "Bauspiel stats".into(), 3);
        assert_eq!(res.matched_documents, 1);
        assert_eq!(res.citations[0].timestamp_label, "[01:01]");
        assert!(res.answer.contains("[01:01]"));

        // Markdown vault rendering
        let md = render_take_markdown(
            FfiVaultTakeMetadata {
                id: "t1".into(),
                timestamp_unix_secs: 1_797_863_405,
                duration_secs: 12.0,
                language: Some("en".into()),
                mode: "verbatim".into(),
                tags: vec!["notes".into()],
                flags: vec![FfiMomentFlag {
                    id: "f1".into(),
                    offset_ms: 5_000,
                    label: Some("Highlight".into()),
                    created_at_ms: 1,
                }],
                speaker_labels: vec![],
                audio_file_name: None,
            },
            "Hello Obsidian.".into(),
        );
        assert!(md.contains("Hello Obsidian."));
        assert!(md.contains("- [00:05] Highlight"));

        // Bauspiel SVG via JSON
        let mut stats = ramble_history::stats::RambleStats::new();
        stats.record_take(159, 60.0, 20261221, false, true);
        let stats_json = serde_json::to_string(&stats).unwrap();
        let svg = render_bauspiel_stats_svg(stats_json, 600, 360).unwrap();
        assert!(svg.starts_with("<svg "));

        // Continuity seal + verify
        let payload = ramble_history::continuity::ContinuityPayload {
            exported_at_unix_secs: 1_797_863_405,
            source_device_label: Some("iPhone".into()),
            takes: vec![],
            moment_flags: vec![],
            wordbook: vec![],
            voice_lock: None,
        };
        let sealed = continuity_bundle_seal_json(serde_json::to_string(&payload).unwrap()).unwrap();
        let verified = continuity_bundle_verify_json(sealed).unwrap();
        assert!(verified.contains("iPhone"));

        // Ghost & pause & rolling
        assert!(!ghost_mode_allows_disk_write(true, 1));
        assert!(ghost_mode_allows_disk_write(true, 0));
        assert!(ghost_mode_allows_disk_write(false, 4096));
        assert!(rolling_ramble_can_continue(100.0, 2_800.0, 2_700.0));
        assert!(!rolling_ramble_can_continue(100.0, 2_801.0, 2_700.0));

        let tracker = FfiPauseTracker::new("r-ffi".into());
        tracker.start(Duration::from_secs(0));
        assert_eq!(tracker.toggle_pause(Duration::from_secs(10)), Some(true));
        assert!(tracker.is_paused());
        assert_eq!(tracker.toggle_pause(Duration::from_secs(25)), Some(false));
        assert_eq!(
            tracker.finish(Duration::from_secs(35)),
            Duration::from_secs(20)
        );
        assert_eq!(tracker.pause_count(), 1);
    }
}
