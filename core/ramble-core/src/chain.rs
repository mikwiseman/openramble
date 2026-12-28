//! Pure orchestration rules for the desktop voice-cleaning and English-writing
//! chain: deadlines, refusals, `EnglishWriting` settle-guard state machine, and
//! who writes the take.
//!
//! Zero I/O, no clock: every timestamp arrives as a `u64` millisecond parameter.
//! Exact same names and numbers as `DictationController.swift`,
//! `DictationController+SecondEar.swift`, `LeadingEnglishSource.swift`,
//! `SecondEarSource.swift`, and `TakeWriting.swift`.

use crate::voice_cleaning::{self, MarksSummary, CLEANER_DEADLINE_MS};

/// Sample rate shared across the engine and chain (16 kHz mono).
pub const SAMPLE_RATE: usize = 16_000;

/// Extra wait allowed for the English helper after the first recognizer
/// (`LeadingEnglishSource.patience`, 350 ms).
pub const ENGLISH_PATIENCE_MS: u64 = 350;
/// Takes up to this length are read whole by `EnglishWriting` once the key
/// goes up (`EnglishWriting.readsWhole`, 20 s).
pub const ENGLISH_READS_WHOLE_SECS: f64 = 20.0;
/// Longest tail re-read for the sake of a whole sentence
/// (`EnglishWriting.longestRest`, 12 s).
pub const ENGLISH_LONGEST_REST_SECS: f64 = 12.0;
/// Longest stretch given to `LeadingEnglish` at once (`LeadingEnglish.longest`, 30 s).
pub const ENGLISH_LONGEST_PIECE_SECS: f64 = 30.0;
/// Fixed base wait for `SecondEarSource.limit(forSamples:)` (700 ms).
pub const SECOND_EAR_BASE_MS: u64 = 700;
/// Additional wait per second of audio for `SecondEarSource.limit` (40 ms/s).
pub const SECOND_EAR_PER_SEC_MS: u64 = 40;
/// Maximum single-stretch length for `SecondEarSource.longestTake` (30 s).
pub const SECOND_EAR_LONGEST_SAMPLES: usize = 30 * SAMPLE_RATE;
/// Longest single read for the Russian leading ear (`LeadingEarSource.longestTake`).
/// A longer recording requires work already begun in parts.
pub const LEADING_EAR_LONGEST_SAMPLES: usize = SECOND_EAR_LONGEST_SAMPLES;
/// Longest take eligible for Whisper Mode (`DictationController.longestWhisper`, 120 s).
pub const LONGEST_WHISPER_SAMPLES: usize = 120 * SAMPLE_RATE;
/// Minimum post-key-up patience for a known whispered take
/// (`DictationController.whisperPatience`, 2500 ms).
pub const WHISPER_PATIENCE_MS: u64 = 2_500;

/// Minimum new audio before `EarlyEnglish` reads in a pause (8 s).
pub const EARLY_ENGLISH_ENOUGH_SAMPLES: usize = 8 * SAMPLE_RATE;
/// Longest piece `EarlyEnglish` reads at once (16 s).
pub const EARLY_ENGLISH_LONGEST_SAMPLES: usize = 16 * SAMPLE_RATE;
/// Maximum lag allowed for the live cleaner behind live audio (4 s).
pub const EARLY_ENGLISH_BEHIND_SAMPLES: usize = 4 * SAMPLE_RATE;

/// Hard cleaner deadline anchored to key-up time (`released_ms + 1_300`).
pub fn cleaner_deadline_ms(released_ms: u64) -> u64 {
    released_ms.saturating_add(CLEANER_DEADLINE_MS)
}

/// Whether `now_ms` is strictly before `deadline_ms` (`ContinuousClock.now < end`).
/// Reaching or passing the deadline is late and refused.
pub fn is_in_time(now_ms: u64, deadline_ms: u64) -> bool {
    now_ms < deadline_ms
}

/// Milliseconds remaining until `deadline_ms`, or `0` once late.
pub fn remaining_ms(now_ms: u64, deadline_ms: u64) -> u64 {
    deadline_ms.saturating_sub(now_ms)
}

/// Post-key-up budget for the second ear (`SecondEarSource.limit(forSamples:)`):
/// `700 ms + 40 ms * (samples / 16_000)`.
pub fn second_ear_limit_ms(samples: usize) -> u64 {
    let extra = (SECOND_EAR_PER_SEC_MS as f64) * (samples as f64 / SAMPLE_RATE as f64);
    SECOND_EAR_BASE_MS.saturating_add(extra.round() as u64)
}

/// How long `EnglishWriting.mixed()` waits for the half-cleaned audio before
/// falling back to the recorded sound (`patience * 0.7`, 245 ms at default 350 ms).
pub fn english_mix_wait_ms(patience_ms: u64) -> u64 {
    ((patience_ms as f64) * 0.7).round() as u64
}

/// Deadline for `DictationController.leadEnglish`, sharing the cleaner's single
/// post-key-up limit when the cleaner looked at the take
/// (`DictationController+SecondEar.swift:91-93`).
pub fn english_deadline_ms(
    asked_ms: u64,
    patience_ms: u64,
    cleaner_deadline_ms: Option<u64>,
) -> u64 {
    let patient = asked_ms.saturating_add(patience_ms);
    match cleaner_deadline_ms {
        Some(end) => patient.min(end),
        None => patient,
    }
}

/// Deadline for `DictationController.leadEnglish` accounting for long takes
/// (`> 30 s`), where a person waits ONCE starting from `waiting_since_ms`
/// (before `writing.hasBegun()`), not once for the voice look and again for
/// the helper (`DictationController.swift:2905-2916`,
/// `DictationController+SecondEar.swift:91`).
pub fn english_deadline_for_take_ms(
    asked_ms: u64,
    waiting_since_ms: Option<u64>,
    sample_count: usize,
    patience_ms: u64,
    cleaner_deadline_ms: Option<u64>,
) -> u64 {
    let since = if sample_count > SECOND_EAR_LONGEST_SAMPLES {
        waiting_since_ms.unwrap_or(asked_ms)
    } else {
        asked_ms
    };
    english_deadline_ms(since, patience_ms, cleaner_deadline_ms)
}

/// Whether the Russian second recognizer (taught the owner's voice) leads a
/// take (`DictationController.mayLead` in `DictationController+SecondEar.swift:59-66`).
///
/// This is the whole-take rule when no early part has begun. The desktop
/// worker can also keep completed parts across a late tail in 142.
pub fn may_lead_russian(
    is_locked: bool,
    has_leading_russian: bool,
    is_russian_language: bool,
    sample_count: usize,
    is_for_or_mixed: bool,
) -> bool {
    is_locked
        && has_leading_russian
        && is_russian_language
        && sample_count <= LEADING_EAR_LONGEST_SAMPLES
        && is_for_or_mixed
}

/// Historical rule for the v140 conformance cases. In 142 the desktop
/// cleaner can offer a mix when the owner is drowned out, or for recovery
/// after a wordless first pass with positive owner evidence.
pub const fn russian_leading_uses_half_cleaned() -> bool {
    false
}

/// Whether a take is short enough for Whisper Mode (`<= 120 s`,
/// `DictationController.longestWhisper`).
pub fn is_whisper_eligible(sample_count: usize) -> bool {
    sample_count <= LONGEST_WHISPER_SAMPLES
}

/// Deadline for reading the second model on a known whispered take
/// (`max(asked + limit(min(samples, 30s)), asked + 2500 ms)`).
pub fn whisper_deadline_ms(asked_ms: u64, sample_count: usize) -> u64 {
    let limit = second_ear_limit_ms(sample_count.min(SECOND_EAR_LONGEST_SAMPLES));
    asked_ms.saturating_add(limit.max(WHISPER_PATIENCE_MS))
}

/// Whether `EnglishWriting.hearAhead()` should pre-encode the whole clip
/// (`LeadingEnglishSource.swift:283-286`, Mac v140).
///
/// Short takes (`<= 20 s`, `readsWhole`) always hear ahead because they are
/// read whole after key-up even if `EarlyEnglish` began; takes `20..=30 s`
/// hear ahead only when `EarlyEnglish` has not begun.
pub fn should_hear_ahead(
    sample_count: usize,
    early_has_begun: bool,
    has_leading_english: bool,
) -> bool {
    if !has_leading_english {
        return false;
    }
    let seconds = sample_count as f64 / SAMPLE_RATE as f64;
    seconds <= ENGLISH_READS_WHOLE_SECS
        || (seconds <= ENGLISH_LONGEST_PIECE_SECS && !early_has_begun)
}

/// Whether an already-accepted English helper reading cancels an in-flight
/// cleaner / Voice 5.1 second reading (`DictationController.swift:2789`).
///
/// Without a camera (`has_camera_hints = false`), cancelling saves a wasted
/// re-read; with a camera (`has_camera_hints = true`), the helper's text must
/// still be held against what the lips read.
pub const fn should_cancel_cleaner_when_english_written(has_camera_hints: bool) -> bool {
    !has_camera_hints
}

/// Whether `TaughtEnglish`'s "only a stranger spoke" verdict may suppress the
/// take (`LeadingEnglishSource.swift:514`). Nobody overrules what the mouth
/// was seen saying (`has_lips = true`).
pub const fn may_suppress_as_somebody_else(is_somebody_elses: bool, has_lips: bool) -> bool {
    is_somebody_elses && !has_lips
}

/// Whether a finished take is short enough to be read whole by `EnglishWriting`
/// instead of reusing live `EarlyEnglish` pieces (`EnglishWriting.readsWhole`).
pub fn should_read_whole(sample_count: usize) -> bool {
    (sample_count as f64 / SAMPLE_RATE as f64) <= ENGLISH_READS_WHOLE_SECS
}

/// Why the voice cleaner was skipped or its reading refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CleanerRefusal {
    SwitchOff,
    VoiceLockOff,
    CleanerFileMissing,
    OwnerInvalid,
    NotSpeakerConditioned,
    ClipTooShort,
    NotNeeded,
    TimedOut,
    CleaningFailed,
    MixFailed,
    NotNearer,
    EmptyPlainText,
    EmptyCleanedText,
    LostTooManyWords,
    NoContentAfterPipeline,
    WhisperRecovered,
    RussianHelperLeads,
    WhisperMode,
    LongEnglishTake,
    AlreadyWrittenByEnglish,
}

/// Per-take gating inputs deciding whether Voice 5.1 should run the cleaner
/// second reading at key-up (`DictationController.swift:2737-2757`, Mac v140).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CleanerTakeCheck {
    pub has_plain_text: bool,
    pub has_camera_hints: bool,
    pub whisper_recovered: bool,
    pub owner_valid: bool,
    pub russian_helper_may_lead: bool,
    pub is_whispered: bool,
    pub has_english_writing: bool,
    pub is_english: bool,
    pub sample_count: usize,
    pub english_written_soon: bool,
}

/// Decides whether Voice 5.1 should read the cleaned take a second time at
/// key-up (`DictationController.swift:2737-2757`, Mac v140):
/// - Russian takes led by the second recognizer stay on recorded sound (NO half-cleaned sound).
/// - Whispered takes stay on recorded sound (NO half-cleaned sound).
/// - English takes over 30 s (`> SECOND_EAR_LONGEST_SAMPLES`): Voice 5.1 does not
///   read the cleaned take a second time.
/// - Without a camera, an English take already written in time skips the re-read;
///   with a camera (`has_camera_hints = true`), the lips still read it to guard the helper.
pub fn should_run_cleaner_for_take(input: CleanerTakeCheck) -> Result<(), CleanerRefusal> {
    if !input.has_plain_text && !input.has_camera_hints {
        return Err(CleanerRefusal::EmptyPlainText);
    }
    if input.whisper_recovered {
        return Err(CleanerRefusal::WhisperRecovered);
    }
    if !input.owner_valid {
        return Err(CleanerRefusal::OwnerInvalid);
    }
    if input.russian_helper_may_lead {
        return Err(CleanerRefusal::RussianHelperLeads);
    }
    if input.is_whispered {
        return Err(CleanerRefusal::WhisperMode);
    }
    if input.has_english_writing {
        if input.sample_count > SECOND_EAR_LONGEST_SAMPLES && input.is_english {
            return Err(CleanerRefusal::LongEnglishTake);
        }
        if !input.has_camera_hints && input.english_written_soon {
            return Err(CleanerRefusal::AlreadyWrittenByEnglish);
        }
    }
    Ok(())
}

/// Static configuration and per-take state checked before starting the cleaner.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CleanerStartCheck {
    pub switch_on: bool,
    pub voice_lock_on: bool,
    pub cleaner_file_present: bool,
    pub owner_valid: bool,
}

/// Decides whether the cleaner may track a take (`VoiceCleaners.startTake`).
pub fn check_cleaner_start(input: CleanerStartCheck) -> Result<(), CleanerRefusal> {
    if !input.switch_on {
        return Err(CleanerRefusal::SwitchOff);
    }
    if !input.voice_lock_on {
        return Err(CleanerRefusal::VoiceLockOff);
    }
    if !input.cleaner_file_present {
        return Err(CleanerRefusal::CleanerFileMissing);
    }
    if !input.owner_valid {
        return Err(CleanerRefusal::OwnerInvalid);
    }
    Ok(())
}

/// Inputs checked before accepting a cleaned reading at key-up
/// (`DictationController.finishCleaner` + `VoiceCleaning.shouldUseCleaned`).
#[derive(Debug, Clone, Copy)]
pub struct CleanerAcceptCheck<'a> {
    pub now_ms: u64,
    pub deadline_ms: u64,
    pub owner_valid: bool,
    pub used_speaker_conditioning: bool,
    pub summary: MarksSummary,
    pub plain_text: &'a str,
    pub cleaned_text: &'a str,
    pub plain_likeness: Option<f32>,
    pub cleaned_likeness: Option<f32>,
    pub cleaned_has_content: bool,
}

/// Evaluates every cleaner acceptance guard with time passed explicitly.
pub fn check_cleaner_accept(input: CleanerAcceptCheck<'_>) -> Result<(), CleanerRefusal> {
    if !is_in_time(input.now_ms, input.deadline_ms) {
        return Err(CleanerRefusal::TimedOut);
    }
    if !input.owner_valid {
        return Err(CleanerRefusal::OwnerInvalid);
    }
    if !input.used_speaker_conditioning {
        return Err(CleanerRefusal::NotSpeakerConditioned);
    }
    if !input.summary.should_clean() {
        return Err(CleanerRefusal::NotNeeded);
    }
    if input.plain_text.trim().is_empty() {
        return Err(CleanerRefusal::EmptyPlainText);
    }
    if input.cleaned_text.trim().is_empty() {
        return Err(CleanerRefusal::EmptyCleanedText);
    }
    if !voice_cleaning::is_nearer(input.cleaned_likeness, input.plain_likeness) {
        return Err(CleanerRefusal::NotNearer);
    }
    let plain_words = voice_cleaning::word_count(input.plain_text);
    let cleaned_words = voice_cleaning::word_count(input.cleaned_text);
    if (cleaned_words as f64) < voice_cleaning::MINIMUM_WORD_SHARE * (plain_words as f64) {
        return Err(CleanerRefusal::LostTooManyWords);
    }
    if !input.cleaned_has_content {
        return Err(CleanerRefusal::NoContentAfterPipeline);
    }
    Ok(())
}

/// Why the English helper was not allowed to write the take.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EnglishRefusal {
    NoLeadingEnglish,
    WordForWord,
    CleanerUsedWithoutWriting,
    NotEnglish,
    EmptyFirst,
    NotSettled,
    NotRead,
    Cancelled,
    TimedOut,
    KeepingMismatch,
    RejectedByGuard,
    NotEnglishOutcome,
    RejectedByMayLead,
}

/// Decides whether `DictationController.writing(of:)` may start a fresh
/// `EnglishWriting` when none was started during recognition.
pub fn can_start_fresh_english_writing(
    has_leading_english: bool,
    is_word_for_word: bool,
    cleaner_was_used: bool,
    is_english: bool,
) -> Result<(), EnglishRefusal> {
    if !has_leading_english {
        return Err(EnglishRefusal::NoLeadingEnglish);
    }
    if is_word_for_word {
        return Err(EnglishRefusal::WordForWord);
    }
    if cleaner_was_used {
        return Err(EnglishRefusal::CleanerUsedWithoutWriting);
    }
    if !is_english {
        return Err(EnglishRefusal::NotEnglish);
    }
    Ok(())
}

/// Snapshot of the first recognizer's words and Lock status tracked by
/// [`EnglishWritingState`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FirstSnapshot {
    pub words: Vec<String>,
    pub used_speaker_conditioning: bool,
    pub is_english: bool,
}

/// Action returned by [`EnglishWritingState::begin`] and [`EnglishWritingState::settle`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SettleAction {
    /// Start reading against the newly installed snapshot.
    StartReading,
    /// `settle` matched `first` word-for-word and lock-for-lock; reuse existing reading.
    KeepExisting,
    /// `settle` differed in words or Lock status from `first`; re-validate against `last`.
    RevalidateAgainstLast,
    /// Remembered `last` before `begin` was called; wait for `begin`.
    RememberedLast,
    /// No-op (already over, already begun, or already settled).
    Ignore,
    /// Refused to start reading (empty words or non-English).
    Refuse(EnglishRefusal),
}

/// Pure, clock-free state machine mirroring `EnglishWriting`'s `begin` /
/// `settle` / `mark_read` / `finish` / `cancel` guard in
/// `LeadingEnglishSource.swift`.
///
/// Guarantees:
/// - A take begun with `is_final = false` (because another voice was heard)
///   can NEVER be accepted until `settle(last)` runs.
/// - If `settle(last)` changes the first recognizer's words OR its
///   `used_speaker_conditioning` flag, the previous reading is invalidated and
///   must be re-validated against `last`.
/// - Reaching or passing `deadline_ms` in `finish` always refuses (`TimedOut`).
#[derive(Debug, Clone, Default)]
pub struct EnglishWritingState {
    first: Option<FirstSnapshot>,
    last: Option<FirstSnapshot>,
    is_settled: bool,
    is_from_lips: bool,
    has_work: bool,
    has_read: bool,
    is_somebody_elses: bool,
    accepted: bool,
    is_over: bool,
    generation: u64,
}

impl EnglishWritingState {
    pub fn new() -> Self {
        Self::default()
    }

    /// Current generation number; increments whenever `write(against:)` resets
    /// the active reading target.
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// Active snapshot the English writer is currently reading/holding against.
    pub fn active_snapshot(&self) -> Option<&FirstSnapshot> {
        self.first.as_ref()
    }

    /// Whether the reading is both settled and accepted (`EnglishWriting.isAccepted`).
    pub fn is_accepted(&self) -> bool {
        self.accepted
    }

    /// Whether `TaughtEnglish` judged that only somebody else spoke in this take.
    pub fn is_somebody_elses(&self) -> bool {
        self.is_somebody_elses
    }

    /// Whether `settle` (or `begin(..., is_final: true)`) has locked the final
    /// first-recognizer words.
    pub fn is_settled(&self) -> bool {
        self.is_settled
    }

    /// Mirrors `EnglishWriting.begin(_:isFinal:)`. Only the first call counts.
    pub fn begin(&mut self, first: FirstSnapshot, is_final: bool) -> SettleAction {
        if self.is_over || self.first.is_some() {
            return SettleAction::Ignore;
        }
        self.is_settled = is_final || self.last.is_some();
        let target = if is_final && !self.is_from_lips {
            first
        } else {
            self.last.clone().unwrap_or(first)
        };
        self.start_write(target)
    }

    /// Mirrors `EnglishWriting.settle(_:isFromLips:)` without a camera (`is_from_lips = false`).
    pub fn settle(&mut self, last: FirstSnapshot) -> SettleAction {
        self.settle_with_source(last, false)
    }

    /// Mirrors `EnglishWriting.settle(_:isFromLips:)` (Mac v140).
    ///
    /// May be called before `begin` (remembered for when `begin` runs) or after
    /// `begin(is_final: false)`. With a camera (`is_from_lips = true`), what the
    /// mouth was seen saying counts instead of anything heard before, even if
    /// `begin` was final. Without a camera (`is_from_lips = false`), behavior is
    /// unchanged.
    pub fn settle_with_source(&mut self, last: FirstSnapshot, is_from_lips: bool) -> SettleAction {
        if self.is_over || (!is_from_lips && self.is_settled) {
            return SettleAction::Ignore;
        }
        self.last = Some(last.clone());
        self.is_from_lips = is_from_lips;
        let Some(first) = self.first.as_ref() else {
            return SettleAction::RememberedLast;
        };
        self.is_settled = true;
        self.accepted = false;
        if first.words == last.words
            && first.used_speaker_conditioning == last.used_speaker_conditioning
        {
            if self.has_read && self.has_work {
                self.accepted = true;
            }
            return SettleAction::KeepExisting;
        }
        match self.start_write(last) {
            SettleAction::StartReading => SettleAction::RevalidateAgainstLast,
            other => other,
        }
    }

    /// Records that the background reading for `generation` completed and passed
    /// `LeadingEnglish` + English language validation. Stale generations are
    /// ignored.
    pub fn mark_read(&mut self, generation: u64, reading_valid: bool) {
        if self.is_over || generation != self.generation || !self.has_work {
            return;
        }
        self.has_read = reading_valid;
        if self.is_settled && reading_valid {
            self.accepted = true;
        }
    }

    /// Records that `TaughtEnglish` judged only somebody else spoke for
    /// `generation` (`EnglishWriting.leaveOut`).
    pub fn mark_somebody_elses(&mut self, generation: u64) {
        if self.is_over || generation != self.generation || !self.has_work {
            return;
        }
        self.is_somebody_elses = true;
        self.has_read = true;
        if self.is_settled {
            self.accepted = true;
        }
    }

    /// Mirrors `EnglishWriting.finish(by:)` with explicit `now_ms` and
    /// `deadline_ms`. Transitions the state to over regardless of outcome.
    pub fn finish(
        &mut self,
        now_ms: u64,
        deadline_ms: u64,
    ) -> Result<&FirstSnapshot, EnglishRefusal> {
        if self.is_over {
            return Err(EnglishRefusal::Cancelled);
        }
        self.is_over = true;
        if !is_in_time(now_ms, deadline_ms) {
            self.accepted = false;
            return Err(EnglishRefusal::TimedOut);
        }
        if !self.is_settled {
            self.accepted = false;
            return Err(EnglishRefusal::NotSettled);
        }
        let Some(first) = self.first.as_ref() else {
            return Err(EnglishRefusal::EmptyFirst);
        };
        if first.words.is_empty() {
            return Err(EnglishRefusal::EmptyFirst);
        }
        if !first.is_english {
            return Err(EnglishRefusal::NotEnglish);
        }
        if !self.has_work || !self.has_read {
            return Err(EnglishRefusal::NotRead);
        }
        self.accepted = true;
        Ok(first)
    }

    /// Mirrors `EnglishWriting.cancel()`.
    pub fn cancel(&mut self) {
        self.accepted = false;
        self.is_over = true;
    }

    fn start_write(&mut self, target: FirstSnapshot) -> SettleAction {
        self.generation += 1;
        self.has_read = false;
        self.is_somebody_elses = false;
        self.accepted = false;
        self.has_work = false;
        let empty = target.words.is_empty();
        let is_english = target.is_english;
        self.first = Some(target);
        if empty {
            return SettleAction::Refuse(EnglishRefusal::EmptyFirst);
        }
        if !is_english {
            return SettleAction::Refuse(EnglishRefusal::NotEnglish);
        }
        self.has_work = true;
        SettleAction::StartReading
    }
}

/// Which stage ultimately supplies the text written for a take.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WhoWrites {
    /// English helper (`LeadingEnglish`) wrote the take and passed all guards.
    LeadingEnglish,
    /// Second ear respelled unsure words in the first recognizer's text.
    SecondEarRespell,
    /// Voice 5.1's reading of the half-cleaned sound replaced the plain one.
    CleanedFirst,
    /// Voice 5.1's reading of the plain recorded sound stands.
    PlainFirst,
}

/// Pure routing rule deciding who writes the take from the completed stage
/// flags without a camera (identical to `choose_writer_with_camera(..., false)`).
pub fn choose_writer(
    leading_english_accepted: bool,
    second_ear_respelled: bool,
    used_cleaned_first: bool,
) -> WhoWrites {
    choose_writer_with_camera(
        leading_english_accepted,
        second_ear_respelled,
        used_cleaned_first,
        false,
    )
}

/// Pure routing rule deciding who writes the take (`DictationController+SecondEar.swift:87-98`).
///
/// - When `leading_english_accepted` is true, the English helper comes FIRST
///   (with or without a camera; with a camera it has already been guarded
///   against the lips' words via `settle_with_source(..., true)`).
/// - When `has_lips` is true and the helper was refused, the lips' cleaned
///   reading stands without falling through to `SecondEarRespell`.
/// - Without a camera (`has_lips = false`), the form is identical to [`choose_writer`].
pub fn choose_writer_with_camera(
    leading_english_accepted: bool,
    second_ear_respelled: bool,
    used_cleaned_first: bool,
    has_lips: bool,
) -> WhoWrites {
    if leading_english_accepted {
        WhoWrites::LeadingEnglish
    } else if has_lips {
        WhoWrites::CleanedFirst
    } else if second_ear_respelled {
        WhoWrites::SecondEarRespell
    } else if used_cleaned_first {
        WhoWrites::CleanedFirst
    } else {
        WhoWrites::PlainFirst
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snap(words: &[&str], locked: bool, english: bool) -> FirstSnapshot {
        FirstSnapshot {
            words: words.iter().map(|s| (*s).to_string()).collect(),
            used_speaker_conditioning: locked,
            is_english: english,
        }
    }

    #[test]
    fn deadlines_match_swift_constants() {
        assert_eq!(cleaner_deadline_ms(1_000), 2_300);
        assert!(is_in_time(2_299, 2_300));
        assert!(!is_in_time(2_300, 2_300));
        assert_eq!(second_ear_limit_ms(0), 700);
        assert_eq!(second_ear_limit_ms(16_000 * 10), 1_100);
        assert_eq!(english_mix_wait_ms(ENGLISH_PATIENCE_MS), 245);
        assert_eq!(english_deadline_ms(2_000, 350, None), 2_350);
        assert_eq!(english_deadline_ms(2_000, 350, Some(2_300)), 2_300);
        assert_eq!(english_deadline_ms(1_500, 350, Some(2_300)), 1_850);
    }

    #[test]
    fn unsettled_begin_is_refused_until_settle() {
        let mut st = EnglishWritingState::new();
        assert_eq!(
            st.begin(snap(&["hello", "world", "from", "here"], true, true), false),
            SettleAction::StartReading
        );
        st.mark_read(st.generation(), true);
        assert!(!st.is_accepted(), "must not accept before settle");

        let mut unsettled = st.clone();
        assert_eq!(unsettled.finish(100, 350), Err(EnglishRefusal::NotSettled));

        // Same words and lock flag -> accepts immediately without re-reading.
        assert_eq!(
            st.settle(snap(&["hello", "world", "from", "here"], true, true)),
            SettleAction::KeepExisting
        );
        assert!(st.is_accepted());
        assert!(st.finish(349, 350).is_ok());
    }

    #[test]
    fn settle_with_changed_words_or_lock_invalidates_and_revalidates() {
        let mut st = EnglishWritingState::new();
        st.begin(snap(&["one", "two", "three", "four"], true, true), false);
        let gen1 = st.generation();
        st.mark_read(gen1, true);

        // Changed Lock status forces re-validation.
        assert_eq!(
            st.settle(snap(&["one", "two", "three", "four"], false, true)),
            SettleAction::RevalidateAgainstLast
        );
        assert!(!st.is_accepted());
        // Stale gen1 completion is ignored.
        st.mark_read(gen1, true);
        assert!(!st.is_accepted());
        // New generation completion accepts.
        st.mark_read(st.generation(), true);
        assert!(st.is_accepted());
        // Late finish is still refused.
        assert_eq!(st.finish(350, 350), Err(EnglishRefusal::TimedOut));
    }

    #[test]
    fn settle_before_begin_uses_last_when_begin_arrives_non_final() {
        let mut st = EnglishWritingState::new();
        let last = snap(&["cleaned", "words", "stand", "here"], true, true);
        assert_eq!(st.settle(last.clone()), SettleAction::RememberedLast);
        assert_eq!(
            st.begin(snap(&["plain", "words", "were", "here"], true, true), false),
            SettleAction::StartReading
        );
        assert!(st.is_settled());
        assert_eq!(st.active_snapshot(), Some(&last));
    }

    #[test]
    fn choose_writer_priority() {
        assert_eq!(choose_writer(true, true, true), WhoWrites::LeadingEnglish);
        assert_eq!(
            choose_writer(false, true, true),
            WhoWrites::SecondEarRespell
        );
        assert_eq!(choose_writer(false, false, true), WhoWrites::CleanedFirst);
        assert_eq!(choose_writer(false, false, false), WhoWrites::PlainFirst);
    }
}

/// One deadline for the optional work on a live take. The duration starts
/// at key-up, even when the primary reader has not finished yet. The cleaner
/// reserves the final 200 ms for insertion (DictationController.limitOptionalWork).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TakeDeadline {
    released: u64,
    pub end: u64,
}

impl TakeDeadline {
    pub fn new(released: u64, cleaner_started: bool) -> Self {
        let end = if cleaner_started {
            cleaner_deadline_ms(released)
        } else {
            released.saturating_add(
                WHISPER_PATIENCE_MS.max(second_ear_limit_ms(SECOND_EAR_LONGEST_SAMPLES)),
            )
        };
        Self { released, end }
    }

    /// The ordinary second reader's allowance is also measured from release.
    pub fn second(self, samples: usize) -> u64 {
        self.end.min(
            self.released
                .saturating_add(second_ear_limit_ms(samples.min(SECOND_EAR_LONGEST_SAMPLES))),
        )
    }

    /// All English work, including checking a name and any respelling after
    /// refusal, spends this same interval. A long take includes the voice look.
    pub fn english(self, asked: u64, since: Option<u64>, samples: usize) -> u64 {
        english_deadline_for_take_ms(asked, since, samples, ENGLISH_PATIENCE_MS, Some(self.end))
    }
}
