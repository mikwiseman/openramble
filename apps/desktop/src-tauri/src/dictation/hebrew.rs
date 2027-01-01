//! Automatic Hebrew is confined to key dictation. The microphone keeps its
//! original buffer. Only the detector can hear a prefix before key-up.
mod models;
mod route;
#[cfg(test)]
mod tests;

use super::{
    quiet, timed, Answer, Capture, Clip, Dictation, EngineError, ModelState, NameCheck,
    VoiceLockUse, Watch,
};
use crate::preferences::HebrewMode;
use models::{Files, Ready};
use ramble_core::hebrew::Availability;
use route::{Choice, Scored, Session, Take};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};

const PREFIX: usize = 48_000;

#[derive(Default)]
pub(super) struct Switch {
    cache: Arc<Mutex<Option<Ready>>>,
    session: Arc<Mutex<Session>>,
    recording: Mutex<Option<Probe>>,
    paused: AtomicBool,
    recovery: Mutex<Option<Recovery>>,
}

pub(super) struct Plan {
    files: Files,
    take: Option<Take>,
}

pub(super) struct Probe {
    stop: mpsc::Sender<Vec<f32>>,
    reply: mpsc::Receiver<Option<(Ready, Option<Take>)>>,
}

pub(super) struct Backup {
    take: Take,
    voice: Option<Answer>,
}

pub(super) struct Scores {
    pub tokens: Vec<f64>,
    pub duration: Duration,
}

impl Switch {
    pub fn take(&self) -> Option<Probe> {
        self.recording.lock().ok()?.take()
    }
}

// Capture::follow copies at most one second at a time without draining or
// blocking the microphone. Release supplies the actual buffered prefix even
// if capture closed between two polls.
fn prefix(
    rate: u32,
    mut follow: impl FnMut() -> Vec<f32>,
    release: mpsc::Receiver<Vec<f32>>,
) -> Option<Vec<f32>> {
    let end = 3 * rate as usize;
    let mut raw = Vec::new();
    loop {
        match release.try_recv() {
            Ok(final_pcm) => return Some(final_pcm),
            Err(mpsc::TryRecvError::Disconnected) => return None,
            Err(mpsc::TryRecvError::Empty) => {}
        }
        let next = follow();
        if next.is_empty() {
            match release.recv_timeout(Duration::from_millis(12)) {
                Ok(final_pcm) => return Some(final_pcm),
                Err(mpsc::RecvTimeoutError::Disconnected) => return None,
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
            }
        }
        raw.extend(next);
        if raw.len() >= end {
            return ramble_audio::resample(&raw[..end], rate).ok();
        }
    }
}

impl Dictation {
    /// Digest checks and model preparation can run while the person is
    /// setting up. They must never hold up the window or the microphone.
    pub fn warm_hebrew(&self) {
        let mode = self.preferences.get().hebrew;
        let cache = self.hebrew.cache.clone();
        let root = self.store.layout.root.clone();
        if mode == HebrewMode::Off {
            if let Ok(mut loaded) = cache.try_lock() {
                *loaded = None;
            }
            return;
        }
        let _ = std::thread::Builder::new().spawn(move || {
            if let Some(files) = Files::find(&root, mode == HebrewMode::Automatic) {
                files.load(&cache);
            }
        });
    }

    pub(super) fn plan_hebrew(&self) -> Option<Plan> {
        let mode = self.preferences.get().hebrew;
        if mode == HebrewMode::Off
            || self.store.state() != ModelState::Ready
            || self.is_leaving.load(Ordering::Acquire)
        {
            return None;
        }
        let automatic = mode == HebrewMode::Automatic;
        if automatic
            && (self.hebrew.paused.load(Ordering::Acquire)
                || self.waiting().is_some()
                || !self.voice_available())
        {
            return None;
        }
        let files = Files::find(&self.store.layout.root, automatic)?;
        let take = if automatic {
            Some(Take::claim(&self.hebrew.session)?)
        } else {
            None
        };
        Some(Plan { files, take })
    }

    fn voice_available(&self) -> bool {
        let directory = self.store.engine_directory();
        let [file] = self.store.manifest.files.as_slice() else {
            return false;
        };
        ramble_engine::model_file(&directory) == Some(directory.join(&file.path))
    }

    pub(super) fn listen_for_hebrew(&self, plan: Plan, capture: &Capture) {
        let rate = capture.sample_rate();
        let follow = capture.follow();
        let directory = self.store.engine_directory();
        let engine = self.engine.clone();
        let cache = self.hebrew.cache.clone();
        let preferences = self.preferences.clone();
        let (stop, release) = mpsc::channel();
        let (answer, reply) = mpsc::channel();
        let job = move || {
            let Plan { files, mut take } = plan;
            let ready = files.load(&cache)?;
            if let Some(take) = &mut take {
                {
                    let mut slot = engine.lock().ok()?;
                    Self::loaded(&mut slot, &directory).ok()?;
                }
                let samples = prefix(rate, follow, release)?;
                let availability = Availability {
                    enabled: preferences.get().hebrew == HebrewMode::Automatic,
                    voice_ready: directory.is_dir(),
                    hebrew_ready: ready.files.current(),
                    can_restore: true, // the microphone and the queued take both own their sound
                };
                take.detect(&samples, availability, |sound| {
                    ready.detector.as_ref()?.lock().ok()?.hebrew(sound)
                });
            }
            Some((ready, take))
        };
        if std::thread::Builder::new()
            .spawn(move || {
                let _ = answer.send(job());
            })
            .is_ok()
        {
            *self
                .hebrew
                .recording
                .lock()
                .unwrap_or_else(|e| e.into_inner()) = Some(Probe { stop, reply });
        }
    }

    fn checked_voice(
        &self,
        samples: &[f32],
        device_uid: Option<&str>,
    ) -> Result<Scored, EngineError> {
        let mut scores = Scores {
            tokens: Vec::new(),
            duration: Duration::ZERO,
        };
        let answer = Self::recognize_slot_inner(
            &self.engine,
            &self.vocabulary,
            &self.store.engine_directory(),
            Clip::from(samples),
            Some(VoiceLockUse {
                service: &self.voice_lock,
                device_uid,
                force_known: false,
            }),
            false,
            Watch::default(),
            Some(&mut scores),
        )?;
        Ok(Scored {
            answer,
            tokens: scores.tokens,
            duration: scores.duration,
        })
    }

    pub(super) fn choose_language(
        &self,
        probe: Probe,
        released: Instant,
        samples: &[f32],
        device_uid: Option<&str>,
    ) -> Result<Option<(Answer, NameCheck)>, EngineError> {
        let _ = probe
            .stop
            .send(samples[..samples.len().min(PREFIX)].to_vec());
        let Some((ready, mut take)) = probe.reply.recv().ok().flatten() else {
            return Ok(None);
        };
        let mode = self.preferences.get().hebrew;
        if mode == HebrewMode::Off || !ready.files.current() {
            return Ok(None);
        }
        if mode == HebrewMode::Always {
            let read = read_hebrew(&ready, samples, &AtomicBool::new(false))?;
            return Ok(Some((read.answer, NameCheck::TextOnly)));
        }
        let Some(mut take) = take.take() else {
            return Ok(None);
        };
        let can_restore = || {
            !samples.is_empty()
                && ready.files.current()
                && self.store.state() == ModelState::Ready
                && self.voice_available()
                && self.waiting().is_none()
                && self.preferences.get().hebrew == HebrewMode::Automatic
                && !self.is_leaving.load(Ordering::Acquire)
        };
        if !can_restore() {
            return Ok(None);
        }
        let worker = ready.clone();
        if !take.proposed() {
            return Ok(None);
        }
        let retained: Arc<[f32]> = samples.into();
        let selected = take.decide(
            released,
            samples,
            |prefix| self.checked_voice(prefix, device_uid),
            move |stop, count| {
                let window = read_hebrew(&worker, &retained[..count], &stop).ok()?;
                let full = if count < retained.len() {
                    let all = read_hebrew(&worker, &retained, &stop).ok()?.answer;
                    if all.recognized.text.trim().is_empty() {
                        return None;
                    }
                    Some(all)
                } else {
                    None
                };
                Some((window, full))
            },
            can_restore,
        );
        match selected {
            Choice::Ordinary => Ok(None),
            Choice::Retry => Err(EngineError::Run("No usable reading.".into())),
            Choice::Voice(answer) => Ok(Some((answer, NameCheck::OnTake))),
            Choice::Hebrew(answer, voice) => {
                if !can_restore() {
                    return Ok(voice.map(|v| (v, NameCheck::OnTake)));
                }
                let backup = Backup { take, voice };
                Ok(Some((answer, NameCheck::Automatic(Box::new(backup)))))
            }
        }
    }
}

fn read_hebrew(ready: &Ready, samples: &[f32], stop: &AtomicBool) -> Result<Scored, EngineError> {
    let engine = ready
        .engine
        .try_lock()
        .map_err(|_| EngineError::Cancelled)?;
    if stop.load(Ordering::Relaxed) || !ready.files.current() {
        return Err(EngineError::Cancelled);
    }
    let watch = Watch {
        stop: Some(stop),
        awaited: None,
    };
    let start = Instant::now();
    let (recognized, tokens) = engine.recognize_scored(watch, &quiet::raised(samples), None)?;
    Ok(Scored {
        answer: Answer {
            recognized,
            run: engine.runs(),
            review: None,
        },
        tokens,
        duration: start.elapsed(),
    })
}

use super::{inject, paragraphs, Target, VoiceRoute, Waiting};
use ramble_core::hebrew::Step;

pub(super) struct Recovery {
    saved: Backup,
    id: String,
    samples: Vec<f32>,
    device: Option<String>,
    target: Option<Target>,
    receipt: Option<inject::Receipt>,
    original: String,
    landed: bool,
    requested: bool,
    /// Set once the destination field was already corrected, so a retry only
    /// updates History without repeating recognition or insertion.
    pending_history: Option<String>,
}

impl Recovery {
    pub(super) fn take_id(&self) -> u64 {
        self.saved.take.id
    }

    pub(super) fn id(&self) -> &str {
        &self.id
    }

    pub(super) fn original(&self) -> &str {
        &self.original
    }
}

impl Switch {
    #[allow(clippy::too_many_arguments)]
    pub fn remember(
        &self,
        saved: Backup,
        id: &str,
        samples: &[f32],
        device: Option<&str>,
        target: Option<Target>,
        original: &str,
        landed: bool,
        receipt: Option<inject::Receipt>,
    ) {
        let mut slot = self.recovery.lock().unwrap_or_else(|e| e.into_inner());
        *slot = Some(Recovery {
            saved,
            id: id.into(),
            samples: samples.to_vec(),
            device: device.map(str::to_owned),
            target,
            original: original.into(),
            landed,
            receipt,
            requested: false,
            pending_history: None,
        });
    }

    /// Put a failed History-only retry back unless another recovery took its place.
    pub(super) fn restore_if_empty(&self, retry: Recovery) -> bool {
        let mut slot = self.recovery.lock().unwrap_or_else(|e| e.into_inner());
        if slot.is_some() {
            return false;
        }
        *slot = Some(retry);
        true
    }

    pub fn next_press(&self) {
        // A new take accepts the previous insertion. An undo in progress or
        // a failed reread still owns both the recording and the policy.
        if let Ok(mut slot) = self.recovery.try_lock() {
            if slot.as_ref().is_some_and(|r| !r.requested) {
                *slot = None;
            }
        }
    }

    pub fn forget(&self, matches: impl FnOnce(&str) -> bool) {
        let mut slot = self.recovery.lock().unwrap_or_else(|e| e.into_inner());
        if slot.as_ref().is_some_and(|r| matches(&r.id)) {
            *slot = None;
        }
    }
}

impl Dictation {
    pub fn hebrew_offer(&self) -> Option<(u64, bool)> {
        self.hebrew
            .recovery
            .try_lock()
            .ok()?
            .as_ref()
            .map(|r| (r.saved.take.id, r.requested))
    }

    /// Whether `take` already corrected the field and only awaits a History retry.
    pub fn hebrew_history_pending(&self, take: u64) -> bool {
        self.hebrew.recovery.try_lock().ok().is_some_and(|slot| {
            slot.as_ref()
                .is_some_and(|r| r.saved.take.id == take && r.pending_history.is_some())
        })
    }

    pub fn waiting_correction(&self, waiting: &Waiting) -> Option<crate::take::Correction> {
        let slot = self.hebrew.recovery.try_lock().ok()?;
        let r = slot.as_ref()?;
        (!r.landed && r.original == waiting.words).then_some(crate::take::Correction {
            hebrew_take: r.saved.take.id,
            hebrew_retry: r.requested,
        })
    }

    pub fn dismiss_hebrew(&self, take: u64) -> bool {
        let Ok(mut slot) = self.hebrew.recovery.try_lock() else {
            return false;
        };
        if slot.as_ref().is_some_and(|r| r.saved.take.id == take) {
            *slot = None;
            return true;
        }
        false
    }

    /// Metadata only. The sums are checked when the files are read.
    pub fn hebrew_is_ready(&self, automatic: bool) -> bool {
        Files::find(&self.store.layout.root, automatic).is_some()
    }

    pub fn hebrew_paused(&self) -> bool {
        self.hebrew.paused.load(Ordering::Acquire)
    }

    /// The caller is the serialized words command queue, never the web view.
    /// A failed reread stays here for retry. A stale click has no effect.
    pub fn not_hebrew(&self, take: u64) -> bool {
        self.recover(take, |sound, device| {
            if self.store.state() != ModelState::Ready || !self.voice_available() {
                return None;
            }
            self.recognize_for_dictation(sound.into(), device, true, Watch::default())
                .ok()
        })
    }

    fn recover(
        &self,
        take: u64,
        read: impl FnOnce(&[f32], Option<&str>) -> Option<Answer>,
    ) -> bool {
        self.recover_with(take, read, |receipt, original, words| {
            receipt.is_some_and(|receipt| receipt.replace(original, words))
        })
    }

    fn recover_with(
        &self,
        take: u64,
        read: impl FnOnce(&[f32], Option<&str>) -> Option<Answer>,
        replace: impl FnOnce(Option<&inject::Receipt>, &str, &str) -> bool,
    ) -> bool {
        let Ok(mut slot) = self.hebrew.recovery.try_lock() else {
            return false;
        };
        if slot.as_ref().is_none_or(|r| r.saved.take.id != take) {
            return false;
        }
        if let Some(words) = slot.as_ref().and_then(|r| r.pending_history.clone()) {
            if let Some(retry) = slot.take() {
                drop(slot);
                self.replace_corrected(retry, words);
            }
            return true;
        }
        let Some(r) = slot.as_mut() else {
            return false;
        };
        let step = r.saved.take.undo();
        r.requested = true;
        self.hebrew.paused.store(true, Ordering::Release);
        let _priority = self.engine_use.dictation();
        let device = r.device.as_deref();
        let saved = if step == Step::UseVoice {
            r.saved.voice.clone()
        } else {
            None
        };
        let answer = match saved {
            Some(voice) => voice,
            None => {
                let Some(answer) = read(&r.samples, device) else {
                    return true;
                };
                answer
            }
        };
        let heard = answer.recognized;
        if heard.truncated {
            return true;
        }
        let route = if answer.review.is_some() {
            VoiceRoute::Review
        } else if heard.used_speaker_conditioning {
            VoiceRoute::Conditioned
        } else {
            VoiceRoute::WordFilter
        };
        let (raw, spans, suppressed) =
            self.filter_speaker(heard.text, timed(&heard.words), route, &r.samples, device);
        if suppressed || raw.trim().is_empty() {
            return true;
        }
        let app = r.target.as_ref().and_then(Target::app_id);
        let pipeline = self.pipeline_for_current_prefs(app);
        let words = pipeline.process(&paragraphs::mark(&raw, &spans)).text;
        if words.trim().is_empty() {
            return true;
        }

        let mut waiting = self.waiting_slot();
        if waiting
            .as_ref()
            .is_some_and(|old| r.landed || old.waiting.words != r.original)
        {
            return true;
        }
        let replaced = r.landed && replace(r.receipt.as_ref(), &r.original, &words);
        let replacement = if replaced {
            if let Some(last) = self
                .last()
                .as_mut()
                .filter(|entry| entry.0 == r.id && entry.1 == r.original)
            {
                last.1.clone_from(&words);
            }
            r.samples.clear();
            r.samples.shrink_to_fit();
            r.receipt = None;
            r.pending_history = Some(words.clone());
            slot.take().map(|retry| (retry, words))
        } else {
            // No target, movement, editing, copy-only desktop or unreadable
            // control. Show the usual covered words with a private Copy action.
            *waiting = Some(super::WaitingTake::new(
                Some(r.id.clone()),
                Waiting::after_copy(false, words, true),
            ));
            *slot = None;
            None
        };
        drop(waiting);
        drop(slot);
        if let Some((retry, words)) = replacement {
            self.replace_corrected(retry, words);
        }
        true
    }
}
