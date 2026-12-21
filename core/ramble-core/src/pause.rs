//! Pure pause/resume and draft-recovery tracker for long uninterrupted rambles.
//!
//! Supports multiple pause intervals, Spacebar pause/resume without emitting a
//! space character, and recoverable draft metadata on Escape or unexpected exit.
//! Performs no I/O and owns no clock: timestamps arrive as monotonic `Duration`.

use std::time::Duration;

use serde::{Deserialize, Serialize};

/// State of the pause tracker.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PauseState {
    Idle,
    Recording { segment_started_at: Duration },
    Paused { paused_at: Duration },
    Finished,
    Aborted,
}

/// One completed or open pause interval.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PauseInterval {
    pub paused_at_ms: u64,
    pub resumed_at_ms: Option<u64>,
}

/// Why a recoverable draft was captured.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DraftRecoveryReason {
    EscPressed,
    UnexpectedExit,
    ManualCheckpoint,
}

/// Metadata preserved when a long ramble is cancelled via Esc or interrupted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecoverableDraft {
    pub ramble_id: String,
    pub active_elapsed_ms: u64,
    pub paused_elapsed_ms: u64,
    pub pause_count: u32,
    pub partial_transcript: String,
    pub last_checkpoint_at_ms: u64,
    pub reason: DraftRecoveryReason,
}

/// Key inputs relevant to an active ramble.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyInput {
    Space,
    Escape,
    Other,
}

/// Effect of handling a key input during a ramble.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyHandlingOutcome {
    /// Spacebar toggled pause/resume; `emit_key` is always `false` while active
    /// so pausing never injects a stray space character into the target app.
    ToggledPause { now_paused: bool, emit_key: bool },
    /// Escape aborted recording and captured a recoverable draft.
    AbortedWithDraft(RecoverableDraft),
    /// Key was not intercepted by pause tracking.
    PassThrough { emit_key: bool },
}

fn to_ms(d: Duration) -> u64 {
    d.as_millis().min(u64::MAX as u128) as u64
}

/// Pure elapsed-duration and pause-interval state machine.
#[derive(Debug, Clone)]
pub struct RamblePauseTracker {
    ramble_id: String,
    state: PauseState,
    started_at: Option<Duration>,
    ended_at: Option<Duration>,
    active_elapsed: Duration,
    paused_elapsed: Duration,
    pause_intervals: Vec<PauseInterval>,
    partial_transcript: String,
    recoverable_draft: Option<RecoverableDraft>,
}

impl RamblePauseTracker {
    pub fn new(ramble_id: impl Into<String>) -> Self {
        Self {
            ramble_id: ramble_id.into(),
            state: PauseState::Idle,
            started_at: None,
            ended_at: None,
            active_elapsed: Duration::ZERO,
            paused_elapsed: Duration::ZERO,
            pause_intervals: Vec::new(),
            partial_transcript: String::new(),
            recoverable_draft: None,
        }
    }

    pub fn ramble_id(&self) -> &str {
        &self.ramble_id
    }

    pub fn state(&self) -> PauseState {
        self.state
    }

    pub fn is_recording(&self) -> bool {
        matches!(self.state, PauseState::Recording { .. })
    }

    pub fn is_paused(&self) -> bool {
        matches!(self.state, PauseState::Paused { .. })
    }

    pub fn is_active(&self) -> bool {
        self.is_recording() || self.is_paused()
    }

    pub fn pause_intervals(&self) -> &[PauseInterval] {
        &self.pause_intervals
    }

    pub fn pause_count(&self) -> u32 {
        self.pause_intervals.len() as u32
    }

    pub fn recoverable_draft(&self) -> Option<&RecoverableDraft> {
        self.recoverable_draft.as_ref()
    }

    pub fn start(&mut self, at: Duration) {
        self.started_at = Some(at);
        self.ended_at = None;
        self.active_elapsed = Duration::ZERO;
        self.paused_elapsed = Duration::ZERO;
        self.pause_intervals.clear();
        self.recoverable_draft = None;
        self.state = PauseState::Recording {
            segment_started_at: at,
        };
    }

    pub fn pause(&mut self, at: Duration) -> bool {
        let PauseState::Recording { segment_started_at } = self.state else {
            return false;
        };
        let delta = at.saturating_sub(segment_started_at);
        self.active_elapsed = self.active_elapsed.saturating_add(delta);
        self.pause_intervals.push(PauseInterval {
            paused_at_ms: to_ms(at),
            resumed_at_ms: None,
        });
        self.state = PauseState::Paused { paused_at: at };
        true
    }

    pub fn resume(&mut self, at: Duration) -> bool {
        let PauseState::Paused { paused_at } = self.state else {
            return false;
        };
        let delta = at.saturating_sub(paused_at);
        self.paused_elapsed = self.paused_elapsed.saturating_add(delta);
        if let Some(last) = self.pause_intervals.last_mut() {
            if last.resumed_at_ms.is_none() {
                last.resumed_at_ms = Some(to_ms(at));
            }
        }
        self.state = PauseState::Recording {
            segment_started_at: at,
        };
        true
    }

    /// Toggle between Recording and Paused; returns `Some(now_paused)` if active.
    pub fn toggle_pause(&mut self, at: Duration) -> Option<bool> {
        match self.state {
            PauseState::Recording { .. } => {
                self.pause(at);
                Some(true)
            }
            PauseState::Paused { .. } => {
                self.resume(at);
                Some(false)
            }
            _ => None,
        }
    }

    fn settle_at(&mut self, at: Duration) {
        match self.state {
            PauseState::Recording { segment_started_at } => {
                let delta = at.saturating_sub(segment_started_at);
                self.active_elapsed = self.active_elapsed.saturating_add(delta);
            }
            PauseState::Paused { paused_at } => {
                let delta = at.saturating_sub(paused_at);
                self.paused_elapsed = self.paused_elapsed.saturating_add(delta);
                if let Some(last) = self.pause_intervals.last_mut() {
                    if last.resumed_at_ms.is_none() {
                        last.resumed_at_ms = Some(to_ms(at));
                    }
                }
            }
            _ => {}
        }
        self.ended_at = Some(at);
    }

    pub fn finish(&mut self, at: Duration) -> Duration {
        self.settle_at(at);
        self.state = PauseState::Finished;
        self.active_elapsed
    }

    /// Snapshot current transcript and timings for crash recovery without stopping.
    pub fn checkpoint(
        &mut self,
        partial_transcript: impl Into<String>,
        at: Duration,
    ) -> RecoverableDraft {
        self.partial_transcript = partial_transcript.into();
        let draft = RecoverableDraft {
            ramble_id: self.ramble_id.clone(),
            active_elapsed_ms: to_ms(self.active_duration(at)),
            paused_elapsed_ms: to_ms(self.paused_duration(at)),
            pause_count: self.pause_count(),
            partial_transcript: self.partial_transcript.clone(),
            last_checkpoint_at_ms: to_ms(at),
            reason: DraftRecoveryReason::ManualCheckpoint,
        };
        self.recoverable_draft = Some(draft.clone());
        draft
    }

    /// Abort the ramble (e.g. Esc or crash) and preserve a recoverable draft.
    pub fn abort(&mut self, reason: DraftRecoveryReason, at: Duration) -> RecoverableDraft {
        self.settle_at(at);
        self.state = PauseState::Aborted;
        let draft = RecoverableDraft {
            ramble_id: self.ramble_id.clone(),
            active_elapsed_ms: to_ms(self.active_elapsed),
            paused_elapsed_ms: to_ms(self.paused_elapsed),
            pause_count: self.pause_count(),
            partial_transcript: self.partial_transcript.clone(),
            last_checkpoint_at_ms: to_ms(at),
            reason,
        };
        self.recoverable_draft = Some(draft.clone());
        draft
    }

    pub fn handle_key(&mut self, key: KeyInput, at: Duration) -> KeyHandlingOutcome {
        match key {
            KeyInput::Space => match self.toggle_pause(at) {
                Some(now_paused) => KeyHandlingOutcome::ToggledPause {
                    now_paused,
                    emit_key: false,
                },
                None => KeyHandlingOutcome::PassThrough { emit_key: true },
            },
            KeyInput::Escape if self.is_active() => {
                let draft = self.abort(DraftRecoveryReason::EscPressed, at);
                KeyHandlingOutcome::AbortedWithDraft(draft)
            }
            _ => KeyHandlingOutcome::PassThrough { emit_key: true },
        }
    }

    pub fn active_duration(&self, at: Duration) -> Duration {
        match self.state {
            PauseState::Recording { segment_started_at } => self
                .active_elapsed
                .saturating_add(at.saturating_sub(segment_started_at)),
            _ => self.active_elapsed,
        }
    }

    pub fn paused_duration(&self, at: Duration) -> Duration {
        match self.state {
            PauseState::Paused { paused_at } => self
                .paused_elapsed
                .saturating_add(at.saturating_sub(paused_at)),
            _ => self.paused_elapsed,
        }
    }

    pub fn total_wall_duration(&self, at: Duration) -> Duration {
        let Some(started) = self.started_at else {
            return Duration::ZERO;
        };
        let end = self.ended_at.unwrap_or(at);
        end.saturating_sub(started)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(secs: u64) -> Duration {
        Duration::from_secs(secs)
    }

    #[test]
    fn multiple_pause_resume_cycles_exclude_paused_time() {
        let mut tracker = RamblePauseTracker::new("ramble-1");
        tracker.start(s(10));
        assert!(tracker.is_recording());
        assert_eq!(tracker.active_duration(s(25)), s(15));

        assert!(tracker.pause(s(30))); // active: 20s
        assert!(tracker.is_paused());
        assert_eq!(tracker.active_duration(s(50)), s(20));
        assert_eq!(tracker.paused_duration(s(50)), s(20));

        assert!(tracker.resume(s(55))); // paused: 25s
        assert!(tracker.is_recording());
        assert_eq!(tracker.active_duration(s(65)), s(30));

        assert!(tracker.pause(s(70))); // active: 35s
        assert!(tracker.resume(s(80))); // paused: 35s
        let final_active = tracker.finish(s(95)); // active: 50s

        assert_eq!(final_active, s(50));
        assert_eq!(tracker.active_duration(s(200)), s(50));
        assert_eq!(tracker.paused_duration(s(200)), s(35));
        assert_eq!(tracker.total_wall_duration(s(200)), s(85));
        assert_eq!(tracker.pause_count(), 2);
        assert_eq!(
            tracker.pause_intervals(),
            &[
                PauseInterval {
                    paused_at_ms: 30_000,
                    resumed_at_ms: Some(55_000),
                },
                PauseInterval {
                    paused_at_ms: 70_000,
                    resumed_at_ms: Some(80_000),
                },
            ]
        );
    }

    #[test]
    fn spacebar_toggles_pause_without_emitting_a_space_character() {
        let mut tracker = RamblePauseTracker::new("ramble-space");
        assert_eq!(
            tracker.handle_key(KeyInput::Space, s(0)),
            KeyHandlingOutcome::PassThrough { emit_key: true }
        );

        tracker.start(s(1));
        assert_eq!(
            tracker.handle_key(KeyInput::Space, s(5)),
            KeyHandlingOutcome::ToggledPause {
                now_paused: true,
                emit_key: false,
            }
        );
        assert!(tracker.is_paused());

        assert_eq!(
            tracker.handle_key(KeyInput::Space, s(12)),
            KeyHandlingOutcome::ToggledPause {
                now_paused: false,
                emit_key: false,
            }
        );
        assert!(tracker.is_recording());
        assert_eq!(tracker.active_duration(s(22)), s(14));
    }

    #[test]
    fn escape_produces_recoverable_draft_preserving_partial_transcript_and_timing() {
        let mut tracker = RamblePauseTracker::new("ramble-esc");
        tracker.start(s(0));
        tracker.checkpoint("We should keep the audio local", s(12));
        tracker.pause(s(15));

        let outcome = tracker.handle_key(KeyInput::Escape, s(20));
        match outcome {
            KeyHandlingOutcome::AbortedWithDraft(draft) => {
                assert_eq!(draft.ramble_id, "ramble-esc");
                assert_eq!(draft.active_elapsed_ms, 15_000);
                assert_eq!(draft.paused_elapsed_ms, 5_000);
                assert_eq!(draft.pause_count, 1);
                assert_eq!(draft.partial_transcript, "We should keep the audio local");
                assert_eq!(draft.reason, DraftRecoveryReason::EscPressed);
            }
            other => panic!("expected AbortedWithDraft, got {other:?}"),
        }
        assert_eq!(tracker.state(), PauseState::Aborted);
        assert!(tracker.recoverable_draft().is_some());
    }

    #[test]
    fn unexpected_exit_abort_preserves_crash_recovery_metadata() {
        let mut tracker = RamblePauseTracker::new("ramble-crash");
        tracker.start(s(5));
        let cp = tracker.checkpoint("Halfway through the long ramble", s(35));
        assert_eq!(cp.active_elapsed_ms, 30_000);
        assert_eq!(cp.reason, DraftRecoveryReason::ManualCheckpoint);

        let draft = tracker.abort(DraftRecoveryReason::UnexpectedExit, s(40));
        assert_eq!(draft.active_elapsed_ms, 35_000);
        assert_eq!(draft.partial_transcript, "Halfway through the long ramble");
        assert_eq!(draft.reason, DraftRecoveryReason::UnexpectedExit);
    }
}
