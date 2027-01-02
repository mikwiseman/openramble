//! What is written on the take block.
//!
//! The block is the only thing a person sees while dictating: the app has no
//! window of its own at that moment. So what it says is decided here, in plain
//! types checked by a table of states, and the window only draws it.
//!
//! This follows `OverlayContent.swift` and `WaitingWords.swift` in the macOS
//! app, which is the source of truth for the states and their timing. The
//! words themselves, in English and Russian, live in `ui/take.html`.
//!
//! A take has one shape from key-down to text: a glyph, a word and a clock.
//! When the words cannot land the block grows to hold them, in full, with the
//! reason and the one thing to do. Nothing here is ever logged: a block that
//! waits is holding what a person said.

use crate::adapters::hotkey::Hotkey;
use crate::adapters::inject::InjectError;
use crate::session::{Outcome, Refusal};
use serde::Serialize;
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// How long writing the words down may take before the block says so.
///
/// Nine takes in ten are text before this passes, and those never show more
/// than the take's shape. `OverlayContent.titleDelay` on the Mac.
pub const WORD_DELAY: Duration = Duration::from_millis(500);

/// How long the key is held over waiting words before it means "dictate
/// again" rather than "do what the block says". `waitingTapLimit` on the Mac.
pub const TAP_LIMIT: Duration = Duration::from_millis(600);

/// How long copied words stay on the block. They are on the clipboard and the
/// block has said so; it should not stay in the way of the paste it asked for.
pub const COPIED_STAY: Duration = Duration::from_secs(6);

/// How long the block shows itself after its size was changed.
pub const SAMPLE_STAY: Duration = Duration::from_secs(2);

/// The take's one mark, in the same place for the whole take.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Mark {
    /// The key is down and the microphone is not live yet. Gray: silence is
    /// never red.
    Starting,
    /// The microphone is capturing. The only red there is.
    Recording,
    /// The same, with no hand on the key: the next press ends it.
    HandsFree,
    /// The microphone has closed. Gray again, because most takes are text
    /// before a color could be read.
    Closed,
    /// The words are being written down, and it is taking a while.
    Working,
}

/// What a tap of the dictation key does while words wait.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum KeyJob {
    /// Try the paste again.
    Paste,
    /// This desktop lets nothing type for us, so the key copies and the
    /// person's own paste does the rest.
    Copy,
}

/// Words that could not land.
///
/// The desktop app can tell three things apart, and no more: the clipboard
/// could not be used, the paste shortcut could not be sent, and a session
/// that forbids typing into other windows. It cannot tell that a paste was
/// sent and ignored, so no state here claims that.
#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Waiting {
    /// The words, as they would have been pasted.
    pub words: String,
    /// The words are on the clipboard and wait for the person's own paste.
    pub copied: bool,
    pub job: KeyJob,
    /// History could not keep this take, so the block is the only place the
    /// words are. Said on the block, and Later does not claim otherwise.
    pub kept_nowhere_else: bool,
}

/// Never the words: a block that waits is holding what a person said, and
/// whatever can be printed is eventually logged.
impl std::fmt::Debug for Waiting {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Waiting")
            .field("copied", &self.copied)
            .field("job", &self.job)
            .field("kept_nowhere_else", &self.kept_nowhere_else)
            .finish_non_exhaustive()
    }
}

impl Waiting {
    /// Whether the block is all there is of the words: neither History nor the
    /// clipboard has them.
    pub fn is_only_here(&self) -> bool {
        self.kept_nowhere_else && !self.copied
    }

    /// What a paste that failed leaves behind.
    ///
    /// The clipboard is written before the shortcut is sent, so a shortcut
    /// that could not be sent leaves the words on the clipboard, where the
    /// person's own paste reaches them. A clipboard that could not be used
    /// leaves them nowhere but here, and trying again is the whole answer.
    pub fn after_paste(error: &InjectError, words: String, kept_nowhere_else: bool) -> Self {
        Waiting {
            words,
            copied: matches!(error, InjectError::Keystroke(_)),
            job: KeyJob::Paste,
            kept_nowhere_else,
        }
    }

    /// These words and those of the next dictation, which could not land
    /// either. They leave the block together, in the order they were said.
    pub fn joined_by(self, next: Waiting) -> Self {
        Waiting {
            words: format!("{} {}", self.words, next.words),
            copied: false,
            job: next.job,
            kept_nowhere_else: true,
        }
    }

    /// Where a session that cannot type into other windows leaves the words:
    /// on the clipboard when the copy worked, on the block when it did not.
    pub fn after_copy(copied: bool, words: String, kept_nowhere_else: bool) -> Self {
        Waiting {
            words,
            copied,
            job: KeyJob::Copy,
            kept_nowhere_else,
        }
    }
}

/// How a take ended, said once before the block leaves.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Ending {
    /// The words landed after waiting. The only green there is.
    Pasted,
    /// The words left the block for the clipboard, because History could not
    /// keep them.
    Copied,
    /// The words are in History. Kept is not waiting, so it is not yellow.
    Kept,
    /// Voice Lock judged the dictation to be another voice. Nothing was typed.
    VoiceLocked,
    /// The same, where History keeps nothing: the list has it until Ramble
    /// closes.
    VoiceLockedHeld,
    /// No words were recognized. The sound is in History.
    NothingRecognized,
    /// The same, where History keeps nothing.
    NothingRecognizedHeld,
    /// No words were recognized, because there was nothing to hear.
    OnlySilence,
    /// A hold with sound ended just before the recognition minimum.
    TooShort,
    /// The dictation failed. Its sound is in History, and is recognized again
    /// when the person asks or when Ramble next opens.
    Failed,
    /// The dictation failed where History keeps nothing. It is in the list
    /// all the same, but only until Ramble closes.
    FailedHeld,
    /// Cleanup took every word back, and History keeps nothing.
    NothingToInsert,
    /// The recording reached the ten-minute limit and typed what was heard.
    Truncated,
    /// Some words were written, but a piece with speech stayed blank.
    MissingWords,
    /// The microphone gave nothing: it could not be opened, or it is muted,
    /// dead or held by another application.
    NoMicrophone,
    /// The OS refused permission to use the microphone.
    MicrophonePermission,
}

impl Ending {
    /// Long enough to read, short enough not to be in the way.
    pub fn stay(self) -> Duration {
        match self {
            Ending::Pasted => Duration::from_millis(700),
            Ending::Copied => Duration::from_secs(4),
            Ending::Kept | Ending::NothingToInsert => Duration::from_millis(1_500),
            Ending::VoiceLocked
            | Ending::NothingRecognized
            | Ending::OnlySilence
            | Ending::TooShort
            | Ending::MissingWords
            | Ending::Truncated => Duration::from_secs(4),
            Ending::Failed
            | Ending::FailedHeld
            | Ending::VoiceLockedHeld
            | Ending::NothingRecognizedHeld => Duration::from_secs(6),
            Ending::NoMicrophone | Ending::MicrophonePermission => Duration::from_secs(3),
        }
    }

    /// Whether this ending reports a failed, lost, cut, or withheld dictation
    /// that must not be overwritten by a routine notice or dropped behind
    /// waiting words.
    pub fn is_loss(self) -> bool {
        matches!(
            self,
            Ending::VoiceLocked
                | Ending::VoiceLockedHeld
                | Ending::NothingRecognized
                | Ending::NothingRecognizedHeld
                | Ending::Failed
                | Ending::FailedHeld
                | Ending::MissingWords
                | Ending::Truncated
                | Ending::NoMicrophone
                | Ending::MicrophonePermission
        )
    }
}

/// A correction belongs to these waiting words only. Sending it with the
/// block keeps an old window from correcting a newer take.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Correction {
    pub hebrew_take: u64,
    pub hebrew_retry: bool,
}

/// Everything the block can show.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Block {
    /// Off the screen. A paste that landed leaves nothing behind: the words
    /// in the field are the confirmation.
    Hidden,
    #[serde(rename_all = "camelCase")]
    Take {
        mark: Mark,
        elapsed_ms: u64,
        /// The key that ends it, while no hand is on it.
        #[serde(skip_serializing_if = "Option::is_none")]
        key: Option<Hotkey>,
    },
    /// The block with nobody speaking, for a moment: who changes its size sees
    /// what was chosen, where it will stand.
    Sample,
    /// The one automatic insertion that can still be taken back.
    Hebrew {
        take: u64,
        retry: bool,
    },
    #[serde(rename_all = "camelCase")]
    Waiting {
        #[serde(flatten)]
        waiting: Waiting,
        #[serde(flatten)]
        correction: Option<Correction>,
        /// The dictation key, drawn on the block as the thing to press.
        key: Hotkey,
        /// Whether the real key is down: the drawn one goes down with it.
        key_down: bool,
    },
    Ending {
        ending: Ending,
    },
}

impl Block {
    /// Whether the microphone is open and heard.
    pub fn is_listening(&self) -> bool {
        matches!(
            self,
            Block::Take {
                mark: Mark::Recording | Mark::HandsFree,
                ..
            }
        )
    }

    pub fn take(mark: Mark, elapsed: Duration) -> Self {
        Block::Take {
            mark,
            elapsed_ms: u64::try_from(elapsed.as_millis()).unwrap_or(u64::MAX),
            key: None,
        }
    }

    /// The take goes on with no hand on the key. The next press ends it.
    pub fn hands_free(elapsed: Duration, finishes: Hotkey) -> Self {
        let mut block = Block::take(Mark::HandsFree, elapsed);
        if let Block::Take { key, .. } = &mut block {
            *key = Some(finishes);
        }
        block
    }

    /// What the block shows when a take could not start.
    ///
    /// Only a microphone that will not open is the person's to fix. A take
    /// already running carries on, and a missing model is said in Settings
    /// and the tray, not over the app the person is typing in.
    pub fn refused(refusal: &Refusal) -> Self {
        match refusal {
            Refusal::Microphone(_) => Block::Ending {
                ending: Ending::NoMicrophone,
            },
            Refusal::MicrophonePermission(_) => Block::Ending {
                ending: Ending::MicrophonePermission,
            },
            Refusal::Busy | Refusal::NoModel => Block::Hidden,
        }
    }

    /// What the block shows once a take is over.
    ///
    /// Words that wait come first, whatever else happened: they are what the
    /// person is afraid of losing. A take that inserted nothing and is in
    /// History says so; a failure with no words is still reported where it
    /// was before, and the block leaves.
    pub fn after(outcome: &Outcome, waiting: Option<Waiting>, key: Hotkey) -> Self {
        if let Some(waiting) = waiting {
            return Block::Waiting {
                correction: None,
                waiting,
                key,
                key_down: false,
            };
        }
        match outcome {
            Outcome::SilentInput => Block::Ending {
                ending: Ending::NoMicrophone,
            },
            Outcome::TakenBack => Block::Ending {
                ending: Ending::Kept,
            },
            Outcome::NothingToInsert => Block::Ending {
                ending: Ending::NothingToInsert,
            },
            Outcome::VoiceLocked => Block::Ending {
                ending: Ending::VoiceLocked,
            },
            Outcome::VoiceLockedHeld => Block::Ending {
                ending: Ending::VoiceLockedHeld,
            },
            Outcome::NothingRecognized => Block::Ending {
                ending: Ending::NothingRecognized,
            },
            Outcome::NothingRecognizedHeld => Block::Ending {
                ending: Ending::NothingRecognizedHeld,
            },
            Outcome::OnlySilence => Block::Ending {
                ending: Ending::OnlySilence,
            },
            Outcome::MissingWords => Block::Ending {
                ending: Ending::MissingWords,
            },
            Outcome::Truncated => Block::Ending {
                ending: Ending::Truncated,
            },
            Outcome::Failed(_) => Block::Ending {
                ending: Ending::Failed,
            },
            Outcome::FailedHeld(_) => Block::Ending {
                ending: Ending::FailedHeld,
            },
            Outcome::Inserted | Outcome::DroppedSilently | Outcome::WordsWait => Block::Hidden,
        }
    }

    /// The same after a take whose microphone was unplugged in the middle: what
    /// was said after that is missing, and a block that only leaves would hide it.
    pub fn without_its_microphone(self) -> Self {
        match self {
            Block::Hidden => Block::Ending {
                ending: Ending::NoMicrophone,
            },
            says_something => says_something,
        }
    }

    /// Somebody spoke and no word came of it. It can be the take, and it can be
    /// a damaged model, which hears nothing and reports no error.
    pub fn leaves_the_model_in_doubt(&self) -> bool {
        matches!(
            self,
            Block::Ending {
                ending: Ending::NothingRecognized
                    | Ending::NothingRecognizedHeld
                    | Ending::Failed
                    | Ending::FailedHeld
            }
        )
    }

    /// Whether this block reports a failed, lost, cut, or withheld dictation.
    pub fn is_loss(&self) -> bool {
        matches!(self, Block::Ending { ending } if ending.is_loss())
    }

    /// What this state turns into on its own, and after how long.
    pub fn follows(&self) -> Option<(Duration, Block)> {
        match self {
            Block::Take {
                mark: Mark::Closed,
                elapsed_ms,
                key,
            } => Some((
                WORD_DELAY,
                Block::Take {
                    mark: Mark::Working,
                    elapsed_ms: *elapsed_ms,
                    key: *key,
                },
            )),
            Block::Sample => Some((SAMPLE_STAY, Block::Hidden)),
            Block::Waiting {
                waiting,
                correction: None,
                ..
            } if waiting.copied => Some((COPIED_STAY, Block::Hidden)),
            Block::Ending { ending } => Some((ending.stay(), Block::Hidden)),
            Block::Hidden | Block::Take { .. } | Block::Waiting { .. } | Block::Hebrew { .. } => {
                None
            }
        }
    }

    /// Whether the block shows what the person said. While it does, it is
    /// kept out of screen captures.
    pub fn shows_words(&self) -> bool {
        matches!(self, Block::Waiting { .. })
    }

    /// Whether the block has something to click. Otherwise the pointer passes
    /// through it, so it never takes a click meant for the app underneath.
    pub fn takes_clicks(&self) -> bool {
        matches!(
            self,
            Block::Waiting { .. }
                | Block::Hebrew { .. }
                | Block::Ending {
                    ending: Ending::VoiceLocked
                }
        )
    }
}

/// Where a take is, as the window shows it on Home and in the first run's
/// try-out.
///
/// Only the state: what was said is never in it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Phase {
    Idle,
    Listening,
    /// It listens and nobody holds the key: a press ends it.
    HandsFree,
    Writing,
    NoMicrophone,
    MicrophonePermission,
    /// The words could not land and wait on the block.
    Waiting,
}

impl Phase {
    pub fn of(block: &Block) -> Self {
        match block {
            // The key is down and the microphone is not live yet: nothing
            // to show, because silence is never red.
            Block::Hidden
            | Block::Sample
            | Block::Hebrew { .. }
            | Block::Take {
                mark: Mark::Starting,
                ..
            } => Phase::Idle,
            Block::Take {
                mark: Mark::Recording,
                ..
            } => Phase::Listening,
            Block::Take {
                mark: Mark::HandsFree,
                ..
            } => Phase::HandsFree,
            Block::Take { .. } => Phase::Writing,
            Block::Waiting { .. } => Phase::Waiting,
            Block::Ending { ending } => match ending {
                Ending::NoMicrophone => Phase::NoMicrophone,
                Ending::MicrophonePermission => Phase::MicrophonePermission,
                Ending::Pasted
                | Ending::Copied
                | Ending::Kept
                | Ending::VoiceLocked
                | Ending::VoiceLockedHeld
                | Ending::NothingRecognized
                | Ending::NothingRecognizedHeld
                | Ending::OnlySilence
                | Ending::TooShort
                | Ending::Failed
                | Ending::FailedHeld
                | Ending::NothingToInsert
                | Ending::MissingWords
                | Ending::Truncated => Phase::Idle,
            },
        }
    }
}

/// The block on the screen: what it shows now, and what it turns into.
///
/// Whoever draws it is handed in, so the rules about what replaces what can
/// be checked without a window.
pub struct TakeBlock {
    state: Mutex<(Block, u64)>,
    draw: Box<dyn Fn(&Block) + Send + Sync>,
}

impl TakeBlock {
    pub fn new(draw: impl Fn(&Block) + Send + Sync + 'static) -> Arc<Self> {
        Arc::new(TakeBlock {
            state: Mutex::new((Block::Hidden, 0)),
            draw: Box::new(draw),
        })
    }

    pub fn current(&self) -> Block {
        self.state().0.clone()
    }

    /// Show this, and whatever it turns into once its time is up.
    pub fn show(self: &Arc<Self>, block: Block) {
        let revision = self.replace(block.clone());
        self.follow(revision, &block);
    }

    /// The block shows itself for a moment, as large as it will be. Only when
    /// it has nothing else to say.
    pub fn show_sample(self: &Arc<Self>) {
        let revision = {
            let mut state = self.state();
            if !matches!(state.0, Block::Hidden | Block::Sample) {
                return;
            }
            state.0 = Block::Sample;
            state.1 += 1;
            state.1
        };
        (self.draw)(&Block::Sample);
        self.follow(revision, &Block::Sample);
    }

    /// What `block` turns into once its time is up.
    fn follow(self: &Arc<Self>, revision: u64, block: &Block) {
        let Some((after, next)) = block.follows() else {
            return;
        };
        let this = Arc::clone(self);
        std::thread::spawn(move || {
            std::thread::sleep(after);
            this.show_if_unchanged(revision, next);
        });
    }

    /// The follow-up belongs to the state that scheduled it. Anything shown
    /// since then is newer, and a timer from the past must not replace it.
    fn show_if_unchanged(self: &Arc<Self>, revision: u64, next: Block) -> bool {
        {
            let mut state = self.state();
            if state.1 != revision {
                return false;
            }
            state.0 = next.clone();
            state.1 += 1;
        }
        (self.draw)(&next);
        true
    }

    fn replace(&self, block: Block) -> u64 {
        let revision = {
            let mut state = self.state();
            state.0 = block.clone();
            state.1 += 1;
            state.1
        };
        (self.draw)(&block);
        revision
    }

    fn state(&self) -> std::sync::MutexGuard<'_, (Block, u64)> {
        self.state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn waiting(copied: bool) -> Waiting {
        Waiting {
            words: "Ship it Friday.".into(),
            copied,
            job: KeyJob::Paste,
            kept_nowhere_else: false,
        }
    }

    /// A damaged model writes nothing and reports nothing. Silence and a
    /// stranger's words say nothing about it.
    #[test]
    fn only_a_dictation_without_words_leaves_the_model_in_doubt() {
        let doubt = |ending| Block::Ending { ending }.leaves_the_model_in_doubt();
        assert!(doubt(Ending::NothingRecognized));
        assert!(doubt(Ending::NothingRecognizedHeld));
        assert!(doubt(Ending::Failed));
        assert!(doubt(Ending::FailedHeld));
        assert!(!doubt(Ending::OnlySilence));
        assert!(!doubt(Ending::VoiceLocked));
        assert!(!doubt(Ending::NoMicrophone));
        assert!(!Block::Hidden.leaves_the_model_in_doubt());
        assert!(!Block::take(Mark::Closed, Duration::from_secs(1)).leaves_the_model_in_doubt());
    }

    /// The first run's try-out shows the take live, and learns nothing of
    /// what was said: words that wait reach it as a state, never as words.
    #[test]
    fn the_try_out_sees_where_a_take_is_and_never_its_words() {
        let at = |mark| Phase::of(&Block::take(mark, Duration::from_secs(1)));
        // Silence is never red: the microphone is not open yet.
        assert_eq!(at(Mark::Starting), Phase::Idle);
        assert_eq!(at(Mark::Recording), Phase::Listening);
        assert_eq!(at(Mark::HandsFree), Phase::HandsFree);
        assert_eq!(at(Mark::Closed), Phase::Writing);
        assert_eq!(at(Mark::Working), Phase::Writing);
        assert_eq!(Phase::of(&Block::Hidden), Phase::Idle);
        let ending = |ending| Phase::of(&Block::Ending { ending });
        assert_eq!(ending(Ending::NoMicrophone), Phase::NoMicrophone);
        assert_eq!(
            ending(Ending::MicrophonePermission),
            Phase::MicrophonePermission
        );
        for landed in [Ending::Pasted, Ending::Copied, Ending::Kept] {
            assert_eq!(ending(landed), Phase::Idle);
        }
        let waiting = Phase::of(&waiting_block(false));
        assert_eq!(waiting, Phase::Waiting);
        assert_eq!(
            serde_json::to_value(waiting).unwrap(),
            serde_json::json!("waiting")
        );
        assert_eq!(
            serde_json::to_value(Phase::MicrophonePermission).unwrap(),
            serde_json::json!("microphonePermission")
        );
    }

    fn waiting_block(copied: bool) -> Block {
        Block::Waiting {
            correction: None,
            waiting: waiting(copied),
            key: Hotkey::RightControl,
            key_down: false,
        }
    }

    /// The page reads these names. Changing one here without the page is a
    /// block that shows nothing.
    #[test]
    fn the_page_is_sent_what_it_reads() {
        assert_eq!(
            serde_json::to_value(Block::Hidden).unwrap(),
            serde_json::json!({ "kind": "hidden" })
        );
        assert_eq!(
            serde_json::to_value(Block::take(Mark::Recording, Duration::from_millis(7_250)))
                .unwrap(),
            serde_json::json!({ "kind": "take", "mark": "recording", "elapsedMs": 7_250 })
        );
        assert_eq!(
            serde_json::to_value(Block::hands_free(
                Duration::from_millis(300),
                Hotkey::RightControl
            ))
            .unwrap(),
            serde_json::json!({
                "kind": "take", "mark": "handsFree", "elapsedMs": 300, "key": "rightControl",
            })
        );
        assert_eq!(
            serde_json::to_value(Block::Sample).unwrap(),
            serde_json::json!({ "kind": "sample" })
        );
        assert_eq!(
            serde_json::to_value(waiting_block(false)).unwrap(),
            serde_json::json!({
                "kind": "waiting",
                "words": "Ship it Friday.",
                "copied": false,
                "job": "paste",
                "keptNowhereElse": false,
                "key": "rightControl",
                "keyDown": false,
            })
        );
        assert_eq!(
            serde_json::to_value(Block::Ending {
                ending: Ending::NoMicrophone
            })
            .unwrap(),
            serde_json::json!({ "kind": "ending", "ending": "noMicrophone" })
        );
    }

    /// An ending with no string would show its id.
    #[test]
    fn every_ending_has_its_words() {
        for ending in [
            Ending::Pasted,
            Ending::Copied,
            Ending::Kept,
            Ending::VoiceLocked,
            Ending::VoiceLockedHeld,
            Ending::NothingRecognized,
            Ending::NothingRecognizedHeld,
            Ending::OnlySilence,
            Ending::TooShort,
            Ending::Failed,
            Ending::FailedHeld,
            Ending::NothingToInsert,
            Ending::MissingWords,
            Ending::Truncated,
            Ending::NoMicrophone,
            Ending::MicrophonePermission,
        ] {
            // Listed by hand above, so a new ending has to be added here too.
            match ending {
                Ending::Pasted
                | Ending::Copied
                | Ending::Kept
                | Ending::VoiceLocked
                | Ending::VoiceLockedHeld
                | Ending::NothingRecognized
                | Ending::NothingRecognizedHeld
                | Ending::OnlySilence
                | Ending::TooShort
                | Ending::Failed
                | Ending::FailedHeld
                | Ending::NothingToInsert
                | Ending::MissingWords
                | Ending::Truncated
                | Ending::NoMicrophone
                | Ending::MicrophonePermission => {}
            }
            let name = serde_json::to_value(ending).unwrap();
            let id = if ending == Ending::MissingWords {
                "recording.unfinished".to_string()
            } else {
                format!("take.{}", name.as_str().unwrap())
            };
            for code in ["en", "ru"] {
                let language = crate::l10n::named(code).unwrap();
                assert_ne!(crate::l10n::say(language, &id, &[]), id, "{code}");
            }
        }
    }

    /// The design's done sign holds a second and a half, then the block
    /// leaves. A paste the person watched land needs less.
    #[test]
    fn kept_holds_for_a_second_and_a_half() {
        assert_eq!(Ending::Kept.stay(), Duration::from_millis(1_500));
        assert_eq!(Ending::Pasted.stay(), Duration::from_millis(700));
    }

    /// A microphone that cannot be opened is said on the block, as one that
    /// gave nothing is. A take refused for any other reason shows nothing, as
    /// before.
    #[test]
    fn a_microphone_that_cannot_open_says_so() {
        assert_eq!(
            Block::refused(&Refusal::Microphone("no device".into())),
            Block::Ending {
                ending: Ending::NoMicrophone
            }
        );
        assert_eq!(Block::refused(&Refusal::Busy), Block::Hidden);
        assert_eq!(Block::refused(&Refusal::NoModel), Block::Hidden);
    }

    /// The words that were heard have landed, and the others are missing. What
    /// waits or failed is said first.
    #[test]
    fn a_take_that_lost_its_microphone_does_not_leave_in_silence() {
        assert_eq!(
            Block::Hidden.without_its_microphone(),
            Block::Ending {
                ending: Ending::NoMicrophone
            }
        );
        let failed = Block::Ending {
            ending: Ending::Failed,
        };
        for block in [waiting_block(false), failed] {
            assert_eq!(block.clone().without_its_microphone(), block);
        }
    }

    /// "Writing it down" appears only when it takes a while, and only after
    /// the microphone has closed.
    #[test]
    fn only_a_closed_take_earns_its_word_and_only_after_a_while() {
        let closed = Block::take(Mark::Closed, Duration::from_secs(4));
        assert_eq!(
            closed.follows(),
            Some((
                WORD_DELAY,
                Block::take(Mark::Working, Duration::from_secs(4))
            ))
        );
        for mark in [Mark::Starting, Mark::Recording, Mark::Working] {
            assert_eq!(
                Block::take(mark, Duration::ZERO).follows(),
                None,
                "{mark:?}"
            );
        }
    }

    /// Words that wait for the dictation key never time out. Copied words
    /// have nothing left to press, so they leave on their own.
    #[test]
    fn waiting_words_stay_until_they_are_on_the_clipboard() {
        assert_eq!(waiting_block(false).follows(), None);
        assert_eq!(
            waiting_block(true).follows(),
            Some((COPIED_STAY, Block::Hidden))
        );
    }

    #[test]
    fn every_ending_is_one_line_that_leaves() {
        for ending in [
            Ending::Pasted,
            Ending::Copied,
            Ending::Kept,
            Ending::VoiceLocked,
            Ending::VoiceLockedHeld,
            Ending::NothingRecognized,
            Ending::NothingRecognizedHeld,
            Ending::OnlySilence,
            Ending::TooShort,
            Ending::Failed,
            Ending::FailedHeld,
            Ending::NothingToInsert,
            Ending::MissingWords,
            Ending::Truncated,
            Ending::NoMicrophone,
        ] {
            let (after, next) = Block::Ending { ending }.follows().expect("it leaves");
            assert_eq!(next, Block::Hidden);
            assert!(
                after >= Duration::from_millis(500),
                "{ending:?} can be read"
            );
            assert!(
                after <= Duration::from_secs(6),
                "{ending:?} is not in the way"
            );
        }
    }

    /// A shortcut that could not be sent leaves the words on the clipboard;
    /// a clipboard that could not be used leaves them only on the block.
    #[test]
    fn a_failed_paste_says_where_the_words_are() {
        let unsent = Waiting::after_paste(
            &InjectError::Keystroke("blocked".into()),
            "Hello.".into(),
            false,
        );
        assert!(unsent.copied);

        let unwritten = Waiting::after_paste(
            &InjectError::Clipboard("busy".into()),
            "Hello.".into(),
            true,
        );
        assert!(!unwritten.copied);
        assert_eq!(unwritten.job, KeyJob::Paste);
        assert!(unwritten.kept_nowhere_else);
    }

    #[test]
    fn a_session_that_cannot_type_copies_instead() {
        let copied = Waiting::after_copy(true, "Hello.".into(), false);
        assert!(copied.copied);
        assert_eq!(copied.job, KeyJob::Copy);
        // The copy failed too: the key tries it again, and says "copies".
        let stuck = Waiting::after_copy(false, "Hello.".into(), false);
        assert!(!stuck.copied);
        assert_eq!(stuck.job, KeyJob::Copy);
    }

    /// Words that wait are shown whatever else the take reported.
    #[test]
    fn after_a_take_the_block_shows_what_is_left_to_say() {
        let key = Hotkey::RightControl;
        assert_eq!(
            Block::after(&Outcome::WordsWait, Some(waiting(false)), key),
            waiting_block(false)
        );
        assert_eq!(
            Block::after(&Outcome::DroppedSilently, Some(waiting(true)), key),
            waiting_block(true)
        );
        assert_eq!(
            Block::after(&Outcome::SilentInput, None, key),
            Block::Ending {
                ending: Ending::NoMicrophone
            }
        );
        assert_eq!(
            Block::after(&Outcome::TakenBack, None, key),
            Block::Ending {
                ending: Ending::Kept
            }
        );
        assert_eq!(
            Block::after(&Outcome::NothingToInsert, None, key),
            Block::Ending {
                ending: Ending::NothingToInsert
            }
        );
        assert_eq!(
            Block::after(&Outcome::VoiceLocked, None, key),
            Block::Ending {
                ending: Ending::VoiceLocked
            }
        );
        assert_eq!(
            Block::after(&Outcome::Truncated, None, key),
            Block::Ending {
                ending: Ending::Truncated
            }
        );
        assert_eq!(
            Block::after(&Outcome::Failed("model crashed".into()), None, key),
            Block::Ending {
                ending: Ending::Failed
            }
        );
        assert_eq!(
            Block::after(&Outcome::FailedHeld("model crashed".into()), None, key),
            Block::Ending {
                ending: Ending::FailedHeld
            }
        );
        // A paste that landed leaves no banner.
        for quiet in [Outcome::Inserted, Outcome::DroppedSilently] {
            assert_eq!(Block::after(&quiet, None, key), Block::Hidden, "{quiet:?}");
        }
    }

    #[test]
    fn only_waiting_words_are_private_and_clickable() {
        assert!(waiting_block(false).shows_words());
        assert!(waiting_block(false).takes_clicks());
        for block in [
            Block::Hidden,
            Block::Sample,
            Block::take(Mark::Recording, Duration::ZERO),
            Block::Ending {
                ending: Ending::Pasted,
            },
        ] {
            assert!(!block.shows_words(), "{block:?}");
            assert!(!block.takes_clicks(), "{block:?}");
        }
    }

    /// Whatever can be printed is eventually logged.
    #[test]
    fn the_words_never_reach_a_debug_line() {
        let printed = format!("{:?}", waiting_block(false));
        assert!(!printed.contains("Ship"), "{printed}");
        assert!(!printed.contains("Friday"), "{printed}");
    }

    fn recorded() -> (Arc<TakeBlock>, Arc<Mutex<Vec<Block>>>) {
        let drawn = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&drawn);
        let block = TakeBlock::new(move |block| sink.lock().unwrap().push(block.clone()));
        (block, drawn)
    }

    #[test]
    fn showing_a_block_draws_it_and_remembers_it() {
        let (block, drawn) = recorded();
        assert_eq!(block.current(), Block::Hidden);
        block.show(Block::take(Mark::Starting, Duration::ZERO));
        block.show(Block::take(Mark::Recording, Duration::ZERO));
        assert_eq!(
            block.current(),
            Block::take(Mark::Recording, Duration::ZERO)
        );
        assert_eq!(drawn.lock().unwrap().len(), 2);
    }

    /// Who changes the size of the block sees it for a moment. Nobody speaks,
    /// so the window and the tray see no dictation.
    #[test]
    fn a_sample_is_no_take_and_leaves_by_itself() {
        let (block, drawn) = recorded();
        block.show_sample();
        block.show_sample();
        assert_eq!(*drawn.lock().unwrap(), [Block::Sample, Block::Sample]);
        assert!(!Block::Sample.is_listening());
        assert_eq!(Phase::of(&Block::Sample), Phase::Idle);
        assert_eq!(Block::Sample.follows(), Some((SAMPLE_STAY, Block::Hidden)));
    }

    /// What the block says is never covered by a picture of the block.
    #[test]
    fn a_sample_waits_for_nobody_and_takes_no_place() {
        for says in [
            Block::take(Mark::Recording, Duration::ZERO),
            waiting_block(false),
            Block::Ending {
                ending: Ending::Failed,
            },
        ] {
            let (block, drawn) = recorded();
            block.show(says.clone());
            block.show_sample();
            assert_eq!(block.current(), says);
            assert_eq!(drawn.lock().unwrap().len(), 1);
        }
        // And a dictation that begins takes its place at once.
        let (block, _) = recorded();
        block.show_sample();
        block.show(Block::take(Mark::Starting, Duration::ZERO));
        assert_eq!(block.current(), Block::take(Mark::Starting, Duration::ZERO));
    }

    /// A take that ends and a new one that starts inside the first one's
    /// timer: the old timer must not write "Writing it down…" over a live
    /// microphone, or hide words that started waiting since.
    #[test]
    fn a_timer_from_an_earlier_state_changes_nothing() {
        let (block, drawn) = recorded();
        let earlier = block.replace(Block::take(Mark::Closed, Duration::from_secs(2)));
        block.replace(Block::take(Mark::Recording, Duration::ZERO));

        assert!(
            !block.show_if_unchanged(earlier, Block::take(Mark::Working, Duration::from_secs(2)))
        );
        assert_eq!(
            block.current(),
            Block::take(Mark::Recording, Duration::ZERO)
        );
        assert_eq!(drawn.lock().unwrap().len(), 2);
    }

    #[test]
    fn a_timer_for_the_state_still_showing_takes_effect() {
        let (block, drawn) = recorded();
        let revision = block.replace(Block::Ending {
            ending: Ending::Kept,
        });
        assert!(block.show_if_unchanged(revision, Block::Hidden));
        assert_eq!(block.current(), Block::Hidden);
        assert_eq!(drawn.lock().unwrap().last(), Some(&Block::Hidden));
    }
}
