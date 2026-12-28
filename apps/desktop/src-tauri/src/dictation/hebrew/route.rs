//! The shared policy is lent to one take at a time, including its undo.
//! Neither a cancelled detector nor a late recognizer can act on a later take.
use super::{Answer, EngineError};
use ramble_core::hebrew::{Availability, HebrewSwitchPolicy, Reading, Step};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};

pub(super) struct Session {
    next: u64,
    policy: Option<HebrewSwitchPolicy>,
}

impl Default for Session {
    fn default() -> Self {
        Self {
            next: 0,
            policy: Some(HebrewSwitchPolicy::default()),
        }
    }
}

pub(super) struct Take {
    slot: Arc<Mutex<Session>>,
    pub id: u64,
    policy: HebrewSwitchPolicy,
}

impl Drop for Take {
    fn drop(&mut self) {
        self.policy.discard(self.id);
        let mut slot = self.slot.lock().unwrap_or_else(|e| e.into_inner());
        slot.policy = Some(std::mem::take(&mut self.policy));
    }
}

pub(super) struct Scored {
    pub answer: Answer,
    pub tokens: Vec<f64>,
    pub duration: Duration,
}

impl Scored {
    fn reading(&self) -> Reading {
        Reading::new(&self.answer.recognized.text, &self.tokens)
    }
}

pub(super) enum Choice {
    Ordinary,
    Voice(Answer),
    Hebrew(Answer, Option<Answer>),
    Retry,
}

fn ms(t: Duration) -> f64 {
    t.as_secs_f64() * 1000.0
}

impl Take {
    pub fn claim(slot: &Arc<Mutex<Session>>) -> Option<Self> {
        let mut s = slot.lock().ok()?;
        s.next = s.next.checked_add(1)?;
        Some(Self {
            slot: slot.clone(),
            id: s.next,
            policy: s.policy.take()?,
        })
    }

    pub fn detect(
        &mut self,
        pcm: &[f32],
        ready: Availability,
        read: impl FnOnce(&[f32]) -> Option<(f64, f64)>,
    ) {
        self.policy.begin(self.id, pcm.len(), ready);
        if let Step::Detect(count) = self.policy.step() {
            self.policy.detected(self.id, read(&pcm[..count]));
        }
    }

    pub fn proposed(&self) -> bool {
        matches!(
            self.policy.step(),
            Step::CheckVoice(_) | Step::ReadHebrew(_)
        )
    }

    pub fn undo(&mut self) -> Step {
        self.policy.undo(self.id);
        self.policy.step()
    }

    // Only the writer advances the policy after detection. Workers can send
    // one answer into their own channel and have no access to the publisher.
    pub fn decide(
        &mut self,
        released: Instant,
        samples: &[f32],
        voice: impl FnOnce(&[f32]) -> Result<Scored, EngineError>,
        hebrew: impl FnOnce(Arc<AtomicBool>, usize) -> Option<(Scored, Option<Answer>)> + Send + 'static,
        can_restore: impl Fn() -> bool,
    ) -> Choice {
        let mut voice = Some(voice);
        let mut cached = None;
        let mut checked = None;
        let mut count = samples.len();
        if let Step::CheckVoice(limit) = self.policy.step() {
            count = count.min(limit);
            let started = Instant::now();
            let result = voice.take().unwrap()(&samples[..count])
                .ok()
                .filter(|v| !v.answer.recognized.truncated);
            let duration = result
                .as_ref()
                .map_or_else(|| ms(started.elapsed()), |v| ms(v.duration));
            let reading = result.as_ref().map(Scored::reading);
            self.policy
                .heard_voice(self.id, reading, duration, ms(released.elapsed()));
            checked = Some((duration, self.policy.step()));
            // The first window can decide the language, never stand for
            // words beyond it. A longer take still needs its complete read.
            if count == samples.len() {
                cached = result
                    .map(|v| v.answer)
                    .filter(|a| !a.recognized.text.trim().is_empty());
            }
        }
        let mut candidate = None;
        if let Step::ReadHebrew(limit) = self.policy.step() {
            let end = limit.map(|t| released + Duration::from_secs_f64(t / 1000.0));
            let heard = if can_restore() {
                timed(end, move |stop| hebrew(stop, count))
            } else {
                None
            };
            let reading = heard.as_ref().map(|(window, _)| window.reading());
            let complete = heard.as_ref().is_some_and(|(window, full)| {
                if count < samples.len() {
                    full.as_ref().is_some_and(|a| {
                        !a.recognized.truncated && !a.recognized.text.trim().is_empty()
                    })
                } else {
                    !window.answer.recognized.truncated
                }
            });
            let ready = complete && can_restore();
            self.policy
                .heard_hebrew(self.id, reading, ms(released.elapsed()), ready);
            candidate = heard.and_then(|(window, full)| {
                if count < samples.len() {
                    full
                } else {
                    Some(window.answer)
                }
            });
        }
        if let Some((duration, proposed)) = checked {
            let elapsed = ms(released.elapsed());
            if duration > 0. && elapsed > 1.5 * duration {
                let late = match proposed {
                    Step::ReadHebrew(Some(t)) => elapsed - t,
                    _ => 0.,
                };
                eprintln!("Hebrew check exceeded the wait by {:.2} ms. Dispatch after the deadline took {:.2} ms.",
                    elapsed - 1.5*duration, late.max(0.));
            }
        }
        if self.policy.step() == Step::ReadVoice {
            // A rejected direct proposal has no Voice result to reuse.
            let result = voice
                .and_then(|read| read(samples).ok())
                .filter(|v| !v.answer.recognized.truncated);
            let duration = result.as_ref().map_or(0.0, |v| ms(v.duration));
            self.policy.heard_voice(
                self.id,
                result.as_ref().map(Scored::reading),
                duration,
                ms(released.elapsed()),
            );
            cached = result.map(|r| r.answer);
        }
        match self.policy.step() {
            Step::UseHebrew => match candidate {
                Some(hebrew) => Choice::Hebrew(hebrew, cached),
                None => Choice::Retry,
            },
            Step::Retry if count == samples.len() => Choice::Retry,
            Step::UseVoice => cached.map_or(Choice::Ordinary, Choice::Voice),
            _ => Choice::Ordinary,
        }
    }
}

// The receiving side owns the timer. Dropping the handle must not join the
// worker. Cancellation only saves work, it never grants more time.
fn timed<T: Send + 'static>(
    end: Option<Instant>,
    read: impl FnOnce(Arc<AtomicBool>) -> Option<T> + Send + 'static,
) -> Option<T> {
    let stop = Arc::new(AtomicBool::new(false));
    let Some(end) = end else { return read(stop) };
    if Instant::now() >= end {
        return None;
    }
    let (tx, rx) = mpsc::sync_channel(1);
    let watch = stop.clone();
    std::thread::Builder::new()
        .spawn(move || {
            if Instant::now() < end {
                let _ = tx.send(read(watch));
            }
        })
        .ok()?;
    let result = rx.recv_timeout(end.saturating_duration_since(Instant::now()));
    stop.store(true, Ordering::Relaxed);
    result.ok().flatten().filter(|_| Instant::now() <= end)
}
