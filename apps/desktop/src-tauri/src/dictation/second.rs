//! One optional worker, never on a microphone callback or in the queue for
//! ordinary speech. It follows at most one take. A later one that finds it
//! busy goes straight through Voice, even if a native call has yet to stop.

pub(super) mod leading;
pub(super) mod models;
pub use models::SecondEarModel;
#[cfg(test)]
mod tests;

use super::{Capture, Dictation, NameCheck};
use models::Found;
use ramble_audio::resample::LiveResampler;
use ramble_engine::{SecondReader, SecondWatch};
use ramble_text::second_ear::{self, desktop_language, Language, Listener, Piece, TimedWord};
use ramble_text::{Output, Run, TextPipeline, TimedWordSpan};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex, Weak};
use std::time::{Duration, Instant};

const RATE: usize = 16_000;
const LONGEST: usize = 30 * RATE;
// At two threads the whole 2 s reading fit in 780 ms. The 5, 10 and 20 s
// readings all missed their limits. With two free threads during capture,
// following the same sound brought all four inside their limits.
const WHOLE: usize = 2 * RATE;
const THREADS: usize = 2;

fn budget(samples: usize) -> Duration {
    Duration::from_millis(700) + Duration::from_micros(samples as u64 * 40_000 / RATE as u64)
}

fn live_on(cores: usize) -> bool {
    cores >= THREADS + 2
}

#[derive(Default)]
pub(super) struct SecondEars {
    recording: Mutex<Option<Reading>>,
    leading: Mutex<Option<leading::Leading>>,
    slot: Arc<Mutex<Slot>>,
}

#[derive(Default)]
struct Slot {
    current: Weak<SecondWatch>,
    retiring: bool,
    cached: Option<Opened>,
    last: Option<Language>,
    /// Incremented whenever history is cleared so an in-flight worker from a
    /// deleted take cannot write its language back after `forget_last`.
    forgotten: u64,
}

struct Opened {
    found: Found,
    // Remember the checksum even if this take ended during a cold read.
    verified: bool,
    reader: Option<SecondReader>,
}

impl Opened {
    fn get<'a>(
        cache: &'a mut Option<Self>,
        found: &Found,
        watch: &SecondWatch,
    ) -> Option<&'a mut SecondReader> {
        if watch.stopped() || !found.current() {
            return None;
        }
        if cache.as_ref().is_none_or(|old| &old.found != found) {
            *cache = None;
            *cache = Some(Self {
                found: found.clone(),
                verified: found.verified(),
                reader: None,
            });
        }
        let opened = cache.as_mut()?;
        if !opened.verified || watch.stopped() {
            return None;
        }
        if opened.reader.is_none() {
            let reader = match found.file.language {
                Language::Russian => SecondReader::ear(&found.path, THREADS),
                Language::English => SecondReader::scribe(&found.path, THREADS),
            }
            .ok()?;
            if !found.current() {
                return None;
            }
            opened.reader = Some(reader);
        }
        opened.reader.as_mut()
    }
}

/// Kept with the capture, then with the queued take, never with the next
/// press. Dropping it on *any* early return also cancels a clause in flight.
pub(super) struct Reading {
    watch: Arc<SecondWatch>,
    key_up: Arc<AtomicBool>,
    only: Option<Language>,
    live: bool,
    send: mpsc::Sender<Question>,
    reply: mpsc::Receiver<Output>,
}

impl Drop for Reading {
    fn drop(&mut self) {
        self.key_up.store(true, Ordering::Relaxed);
        self.watch.cancel();
    }
}

struct Worker {
    watch: Arc<SecondWatch>,
    key_up: Arc<AtomicBool>,
    requests: mpsc::Receiver<Question>,
    reply: mpsc::Sender<Output>,
}

impl Reading {
    fn pair() -> (Self, Worker) {
        let (send, requests) = mpsc::channel();
        let (reply, receive) = mpsc::channel();
        let watch = Arc::new(SecondWatch::default());
        let key_up = Arc::new(AtomicBool::new(false));
        (
            Self {
                watch: Arc::clone(&watch),
                key_up: Arc::clone(&key_up),
                only: None,
                live: true,
                send,
                reply: receive,
            },
            Worker {
                watch,
                key_up,
                requests,
                reply,
            },
        )
    }

    /// Stops live background pushing immediately on key-up so Voice 5.1's
    /// first reading never competes with optional second-ear clauses.
    pub(super) fn signal_key_up(&self) {
        self.key_up.store(true, Ordering::Relaxed);
    }

    fn ask(self, question: Question, end: Instant) -> Option<Output> {
        self.watch.finish_by(end);
        if self.watch.stopped()
            || self
                .only
                .is_some_and(|language| question.language != language)
            || (!self.live && question.samples.len() > WHOLE)
        {
            return None;
        }
        self.send.send(question).ok()?;
        // Do not join the worker. A page fault, checksum or single native
        // operation can outlast the remaining wait even with an abort hook.
        let output = self
            .reply
            .recv_timeout(end.saturating_duration_since(Instant::now()))
            .ok()?;
        (!self.watch.stopped()).then_some(output)
    }
}

impl SecondEars {
    #[cfg(test)]
    fn start(&self, root: &Path, capture: &Capture, cores: usize) -> Option<Reading> {
        self.start_for_tier(root, capture, cores, true, true, false)
    }

    pub(super) fn take_leading(&self) -> Option<leading::Leading> {
        self.leading.lock().ok()?.take()
    }

    /// Forget the remembered dictation language without disturbing an open
    /// take's reader or cached model.
    pub(super) fn forget_last(&self) {
        if let Ok(mut slot) = self.slot.lock() {
            slot.last = None;
            slot.forgotten = slot.forgotten.wrapping_add(1);
        }
    }

    /// The optional chain remembers only a final answer. A timed-out worker
    /// cannot overwrite a newer prediction when it eventually exits.
    pub(super) fn confirm(&self, text: &str) {
        if let Some(language) = desktop_language(text) {
            if let Ok(mut slot) = self.slot.lock() {
                if !slot.retiring {
                    slot.last = Some(language);
                }
            }
        }
    }

    fn start_for_tier(
        &self,
        root: &Path,
        capture: &Capture,
        cores: usize,
        allow_russian: bool,
        allow_english: bool,
        confirmed_only: bool,
    ) -> Option<Reading> {
        if cores < THREADS || (!allow_russian && !allow_english) {
            return None;
        }
        let mut state = self.slot.lock().ok()?;
        if state.current.upgrade().is_some() {
            return None;
        }
        let preferred_lang = match (allow_russian, allow_english) {
            (true, false) => Language::Russian,
            (false, true) => Language::English,
            (true, true) => state.last.unwrap_or(Language::Russian),
            (false, false) => return None,
        };
        let other_lang = if preferred_lang == Language::Russian {
            Language::English
        } else {
            Language::Russian
        };
        let allowed = |lang: Language| match lang {
            Language::Russian => allow_russian,
            Language::English => allow_english,
        };
        let preferred = allowed(preferred_lang)
            .then(|| models::find(root, preferred_lang))
            .flatten();
        let other = allowed(other_lang)
            .then(|| models::find(root, other_lang))
            .flatten();
        let both = preferred.is_some() && other.is_some();
        let found = preferred.or(other)?;
        let (mut reading, worker) = Reading::pair();
        reading.only = (!both).then_some(found.file.language);
        reading.live = live_on(cores);
        let mut cache = state.cached.take();
        let forgotten = state.forgotten;
        state.current = Arc::downgrade(&reading.watch);
        state.retiring = false;
        drop(state);
        let slot = Arc::clone(&self.slot);
        let root = root.to_path_buf();
        let rate = capture.sample_rate();
        let follow = capture.follow();
        std::thread::Builder::new()
            .name("openramble-second".into())
            .spawn(move || {
                let mut next = found.file.language;
                let result = worker
                    .read(
                        &mut cache,
                        &found,
                        &root,
                        live_on(cores).then_some((rate, follow)),
                        &mut next,
                    )
                    .and_then(|(question, heard, live)| {
                        question.decide(&heard, &worker.watch, live)
                    });
                if let Ok(mut state) = slot.lock() {
                    if state.retiring {
                        return;
                    }
                    if !confirmed_only && state.forgotten == forgotten {
                        state.last = Some(next);
                    }
                    state.cached = cache;
                }
                if let Some(output) = result {
                    let _ = worker.reply.send(output);
                }
            })
            .ok()?;
        Some(reading)
    }

    pub(super) fn take(&self) -> Option<Reading> {
        self.recording.lock().ok()?.take()
    }

    pub(super) fn rest(&self) {
        self.take();
        self.take_leading();
        if let Ok(mut state) = self.slot.lock() {
            if let Some(watch) = state.current.upgrade() {
                watch.cancel();
            }
            // Until the last native call returns, a rapid off/on must
            // neither cache that reader again nor start a second pool.
            state.retiring = true;
            state.cached = None;
            state.last = None;
            state.forgotten = state.forgotten.wrapping_add(1);
        }
    }
}

impl Worker {
    /// The switch can be turned off while the sender is still held by a
    /// queued take. Observe cancellation even when no samples are wanted, and
    /// stop pushing live audio as soon as the key goes up so Voice 5.1's first
    /// reading never competes with optional live clauses.
    fn until_release(&self, mut advance: impl FnMut() -> Option<()>) -> Option<Question> {
        while !self.watch.stopped() {
            match self.requests.recv_timeout(Duration::from_millis(100)) {
                Ok(question) => return Some(question),
                Err(mpsc::RecvTimeoutError::Disconnected) => return None,
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    if !self.watch.stopped() && !self.key_up.load(Ordering::Relaxed) {
                        advance()?;
                    }
                }
            }
        }
        None
    }

    fn read(
        &self,
        cache: &mut Option<Opened>,
        found: &Found,
        root: &Path,
        live: Option<(u32, impl FnMut() -> Vec<f32>)>,
        next: &mut Language,
    ) -> Option<(Question, String, bool)> {
        let watch = &self.watch;
        let reader = Opened::get(cache, found, watch);
        let question = match (reader, live) {
            (Some(reader), Some((rate, mut follow))) => {
                reader.prepare();
                let mut prefix = Vec::new();
                let mut converter = LiveResampler::new(rate).ok()?;
                let mut running = reader.stream(THREADS).ok()?;
                let question = self.until_release(|| {
                    let next = converter.push(&follow()).ok()?;
                    if prefix.len() + next.len() > LONGEST {
                        return None;
                    }
                    running.push(&next, watch).ok()?;
                    prefix.extend(next);
                    Some(())
                })?;
                if question.language == found.file.language {
                    // Never splice two differently resampled recordings, or use
                    // an answer from a file that has since been replaced.
                    if !question.samples.starts_with(&prefix) || !found.current() {
                        return None;
                    }
                    let tail = &question.samples[prefix.len()..];
                    if tail.len() > WHOLE {
                        return None;
                    }
                    running.push(tail, watch).ok()?;
                    let heard = running.finish(&question.text, watch).ok()?;
                    return Some((question, heard, true));
                }
                question
            }
            (reader, _) => {
                if let Some(reader) = reader {
                    reader.prepare();
                }
                self.until_release(|| Some(()))?
            }
        };
        // A wrong prediction changes whom to follow next time. Its text
        // never goes to the rule.
        *next = question.language;
        if question.samples.len() > WHOLE {
            return None;
        }
        let actual = models::find(root, question.language)?;
        let reader = Opened::get(cache, &actual, watch)?;
        let heard = reader.read(&question.samples, &question.text, watch).ok()?;
        Some((question, heard, false))
    }
}

type Score = dyn Fn(&str, i64, i64) -> Option<f32> + Send;

struct Voice {
    certainty: Vec<f64>,
    score: Box<Score>,
}

pub(super) struct Check {
    reading: Reading,
    voice: Voice,
}

struct Question {
    language: Language,
    text: String,
    samples: Vec<f32>,
    words: Vec<TimedWordSpan>,
    first: Run,
    pipeline: TextPipeline,
    voice: Voice,
}

impl Check {
    pub(super) fn corrected(
        self,
        text: &str,
        samples: &[f32],
        words: &[TimedWordSpan],
        pipeline: &TextPipeline,
        first: &Run,
        deadline: Option<Instant>,
    ) -> Option<Output> {
        if samples.is_empty()
            || samples.len() > LONGEST
            || words.is_empty()
            || words.len() != self.voice.certainty.len()
            || self
                .voice
                .certainty
                .iter()
                .all(|&c| c >= second_ear::CERTAIN)
        {
            return None;
        }
        let language = desktop_language(text)?;
        let end = deadline.unwrap_or_else(|| Instant::now() + budget(samples.len()));
        if Instant::now() >= end {
            return None;
        }
        self.reading.ask(
            Question {
                language,
                text: text.to_string(),
                samples: samples.to_vec(),
                words: words.to_vec(),
                pipeline: pipeline.clone(),
                first: first.clone(),
                voice: self.voice,
            },
            end,
        )
    }
}

impl Question {
    fn decide(&self, heard: &str, watch: &SecondWatch, in_pieces: bool) -> Option<Output> {
        if watch.stopped()
            || heard.trim().is_empty()
            || desktop_language(heard).is_some_and(|language| language != self.language)
        {
            return None;
        }
        let score = |text: &str, from, to| {
            if watch.stopped() {
                None
            } else {
                (self.voice.score)(text, from, to)
            }
        };
        let listener = Listener {
            length: (self.samples.len() / 16) as i64,
            score: &score,
        };
        let words: Vec<_> = self
            .words
            .iter()
            .map(|word| TimedWord {
                text: word.text.clone(),
                start: word.start_ms as f64 / 1000.,
                end: word.end_ms as f64 / 1000.,
            })
            .collect();
        let pieces: Vec<_> = words
            .iter()
            .zip(&self.voice.certainty)
            .map(|(word, &certainty)| Piece {
                text: format!("▁{}", word.text),
                certainty,
            })
            .collect();
        let kept = second_ear::keeping(
            &self.text,
            &self.first.provenance.after_dictionary,
            &self.pipeline.replacements,
        );
        let changed = second_ear::respell(
            &self.text,
            &words,
            &pieces,
            heard,
            self.language,
            &kept,
            in_pieces,
            Some(&listener),
        );
        if changed.changes.is_empty() || watch.stopped() {
            return None;
        }
        let revised: Vec<_> = changed
            .words
            .into_iter()
            .map(|word| TimedWordSpan {
                text: word.text,
                start_ms: (word.start * 1000.).round() as i64,
                end_ms: (word.end * 1000.).round() as i64,
            })
            .collect();
        let revised = self
            .pipeline
            .run_with_acoustic(&changed.text, &revised, Some(&score));
        let other = self.pipeline.run(heard);
        (!watch.stopped() && second_ear::may_replace(&self.text, &self.first, &revised, &other))
            .then_some(revised.output)
    }
}

impl Dictation {
    pub(super) fn follow_second(
        &self,
        capture: &Capture,
        policy: ramble_core::slow_machine::TakeChainPolicy,
        early_english_active: bool,
    ) {
        if !self.preferences.get().checks_words_twice || !models::possible() {
            return;
        }
        let tier = policy.second_reader_tier();
        let allow_russian = tier.allows_russian_helper();
        // Avoid spawning a second concurrent Scribe when EarlyEnglish already
        // follows English live on this take.
        let allow_english = tier.allows_english_helper() && !early_english_active;
        let cores = std::thread::available_parallelism().map_or(1, usize::from);
        if policy.may_use_russian_helper() && cores >= THREADS {
            if let Some(leading) = self.second.follow_leading(
                &self.store.layout.root,
                capture,
                &self.voice_lock,
                live_on(cores),
            ) {
                if let Ok(mut slot) = self.second.leading.lock() {
                    *slot = Some(leading);
                }
                return;
            }
        }
        if let Some(reading) = self.second.start_for_tier(
            &self.store.layout.root,
            capture,
            cores,
            allow_russian,
            allow_english,
            policy.enabled(),
        ) {
            if let Ok(mut recording) = self.second.recording.lock() {
                *recording = Some(reading);
            }
        }
    }

    pub(super) fn on_take(&self, reading: Option<Reading>, run: u64) -> NameCheck {
        let Some(reading) = reading else {
            return NameCheck::OnTake;
        };
        let voice = self.engine.try_lock().ok().and_then(|slot| {
            let sessions = Arc::clone(&slot.as_ref()?.1);
            let certainty = sessions.words.word_certainties(run)?;
            Some(Voice {
                certainty,
                score: Box::new(move |text, from, to| {
                    let start = u32::try_from(from).ok()?;
                    let end = u32::try_from(to).ok()?;
                    if start > end || sessions.words.runs() != run {
                        return None;
                    }
                    let score = sessions.words.score_span(text, start, end)?;
                    (sessions.words.runs() == run).then_some(score)
                }),
            })
        });
        match voice {
            Some(voice) => NameCheck::Second(Box::new(Check { reading, voice })),
            None => NameCheck::OnTake,
        }
    }

    pub fn rest_second(&self) {
        self.second.rest();
    }
}
