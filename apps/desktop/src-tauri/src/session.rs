//! One dictation, from the key going down to the text landing.
//!
//! The order of the steps and the decisions between them belong to `ramble-core`
//! and `ramble-text`; this is the part that calls a microphone and a keyboard.
//! Keeping the sequence here readable matters more than keeping it short — this
//! is where a person's words can be dropped.

/// What a finished dictation produced.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// The text was inserted.
    ///
    /// Carries nothing. No consumer needs the transcript, and a payload that
    /// exists is a payload something will eventually log — which is the one
    /// thing this product must never do with what a person said.
    Inserted,
    /// The key was brushed and nothing was said. Nothing is shown: the person
    /// changed their mind, and an error would only alarm them.
    DroppedSilently,
    /// Words were heard and cleanup took every one back ("Scratch that." on
    /// its own). Nothing was inserted, and the take is in History with what was
    /// heard. Worth saying, but not as a failure.
    TakenBack,
    /// The same, where History is off. All there is to say is that nothing was
    /// inserted.
    NothingToInsert,
    /// Pause-only Voice Lock suppressed another speaker's voice. Nothing was
    /// inserted; the take is archived in History so nothing is silently lost.
    VoiceLocked,
    /// The same, where History keeps nothing or could not be written: the list
    /// has it until Ramble closes.
    VoiceLockedHeld,
    /// There was sound and no words were recognized in it. History has the
    /// sound, to be tried again.
    NothingRecognized,
    /// The same, where History keeps nothing or could not be written.
    NothingRecognizedHeld,
    /// Nothing was recognized, and nothing in the take was louder than an empty
    /// room.
    OnlySilence,
    /// The key was held but the microphone gave nothing. Worth saying — the
    /// input is muted, dead, or held by another application.
    SilentInput,
    /// The text was inserted, but the recording had hit the ceiling and was cut
    /// short. Worth saying, because the person's last words are missing.
    Truncated,
    /// Some words were written, but a piece with speech stayed blank.
    MissingWords,
    /// The words were recognized and could not be put into the other
    /// application. They wait on the take block, in full, with the reason.
    ///
    /// Carries nothing, for the same reason `Inserted` does: the words stay
    /// with the dictation service, and the block asks for them there.
    WordsWait,
    /// The words could not be recognized. The sound is in History, to be
    /// tried again. The reason is a technical one.
    Failed(String),
    /// The same, where History keeps nothing or could not be written: the
    /// take is held in memory until the person tries it again or Ramble closes.
    FailedHeld(String),
}

/// Whether a take that came back without words heard anything at all. Asked only
/// after recognition: speech this quiet comes back with words. The Mac's
/// `SilentTakePolicy`, at the same level.
pub fn heard_only_silence(samples: &[f32]) -> bool {
    let floor = ramble_core::segmenter::DEFAULT_SPEECH_PEAK;
    !samples.iter().any(|sample| sample.abs() >= floor)
}

/// Whether a sound that nobody has recognized yet can hold no word at all: a
/// dead microphone. The quietest voice that is raised for the recognizer is
/// well above this, at 70 dB under full scale.
pub fn heard_nothing(samples: &[f32]) -> bool {
    samples.iter().all(|sample| sample.abs() < 0.0003)
}

/// Why a take did not start.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refusal {
    /// A take is already running.
    Busy,
    /// There is no voice model to hear it with.
    NoModel,
    /// The microphone could not be opened, in the audio stack's words.
    Microphone(String),
    /// The OS refused microphone access.
    MicrophonePermission(String),
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Refusal::Busy => write!(f, "A dictation is already in progress."),
            Refusal::NoModel => write!(f, "The voice model is not installed yet."),
            Refusal::Microphone(error) | Refusal::MicrophonePermission(error) => f.write_str(error),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The Mac's own cases, `DictationStatePolicyTests`.
    #[test]
    fn only_what_never_reaches_the_level_of_speech_is_silence() {
        assert!(heard_only_silence(&[0.0, 0.0019, -0.0199]));
        assert!(!heard_only_silence(&[0.0, -0.03]));
        assert!(!heard_only_silence(&[0.02]));
    }

    /// Before recognition a whisper far from the microphone is no silence.
    #[test]
    fn only_a_dead_microphone_has_nothing_to_recognize() {
        assert!(heard_nothing(&[0.0, 0.0001, -0.0002]));
        assert!(!heard_nothing(&[0.0, -0.002]));
    }

    /// The outcomes are what the runner reports; the decisions behind them live
    /// in `ramble_core::session::SessionMachine`, tested there. This file used
    /// to duplicate those rules, which meant two places to change and one to
    /// forget.
    #[test]
    fn every_outcome_is_distinguishable() {
        assert_ne!(Outcome::Inserted, Outcome::Truncated);
        assert_ne!(Outcome::DroppedSilently, Outcome::SilentInput);
        assert_ne!(Outcome::DroppedSilently, Outcome::TakenBack);
        assert_ne!(Outcome::TakenBack, Outcome::VoiceLocked);
        assert_ne!(Outcome::TakenBack, Outcome::NothingToInsert);
        assert_ne!(Outcome::Inserted, Outcome::WordsWait);
        assert_ne!(Outcome::Failed("a".into()), Outcome::Failed("b".into()));
    }
}
