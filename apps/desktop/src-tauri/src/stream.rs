//! Incremental recognition of pause-bounded segments while a take is still recording.
//!
//! Mirrors `Packages/DictationCore/Sources/DictationCore/StreamedSegmentRecognizer.swift`:
//! - One dedicated worker thread drains finished segments in order, keeping at
//!   most one recognition of the words in flight. A late pause runs separately.
//! - The first error abandons the stream so `Dictation::finish` falls back to
//!   recognizing the entire take whole rather than shipping a partial transcript.
//! - A tail shorter than three seconds folds back with the last
//!   committed segment instead of decoding an unreliable fragment on its own.
//! - At a pause in which the key may come up, what is not finished yet is
//!   recognized already. It is a head start and no more: when the person speaks
//!   on, or when it fails, the take ends as it does without it.

use crate::adapters::capture::Cuts;
use ramble_core::segmenter::{
    post_cut_peak, tail_start_after_segments, SegmenterEvent, SegmenterParameters, SpeechSegmenter,
    DEFAULT_SPEECH_PEAK,
};
use ramble_engine::{Cut, Recognized, Watch, Word};
use ramble_text::thinking_pauses::{Listen, Pauses, Sound};
use ramble_text::TimedWordSpan;
use std::borrow::Cow;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex, MutexGuard, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// What the capture says about a take while it runs.
#[derive(Debug, PartialEq)]
pub enum Piece {
    /// Cut off at a pause. Nothing that comes later changes it.
    Finished(Vec<f32>),
    /// All that is not finished yet, up to a pause in which the key may come up.
    MaybeLast(Vec<f32>),
    /// The person speaks on: that pause was not the end.
    SpokenOn,
}

/// Non-blocking callback invoked by capture for every [`Piece`].
pub type PieceSink = Box<dyn FnMut(Piece) + Send>;

/// Only a complete reading can be held. A crowd leaves a reviewable
/// draft, a clear stranger leaves only the recording.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Review {
    Crowd,
    StrangerAlone,
}

/// What the engine heard in a piece.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answer {
    pub recognized: Recognized,
    pub review: Option<Review>,
    /// Which run of the engine this was. Only the last one can still be asked
    /// how a word of it sounded.
    pub run: u64,
}

/// The answer to a piece that was [`Piece::MaybeLast`].
#[derive(Debug, PartialEq)]
pub struct Early {
    pub answer: Answer,
    pub sample_count: usize,
    // Move the speculative buffer here only for opted-in takes.
    prefix: Option<Vec<f32>>,
}

/// What a completed segment stream produced.
#[derive(Debug, PartialEq)]
pub enum StreamOutcome {
    /// The prefix recognized cleanly, in order. The capture still has the rest.
    Recognized {
        texts: Vec<String>,
        words: Vec<Vec<Word>>,
        sample_counts: Vec<usize>,
        /// Per-segment record of whether native in-encoder speaker conditioning ran.
        conditioned: Vec<bool>,
        /// What came after them up to the last pause. Of use only when nobody
        /// speaks after it.
        early: Option<Early>,
    },
    /// At least one segment failed or the take was cancelled; fall back to
    /// whole-take recognition instead of trusting partial output.
    Failed(String),
}

impl StreamOutcome {
    /// The whole take, where it had no cut and `is_silent_after` the pause in
    /// which it was recognized.
    pub fn whole_take(&mut self, is_silent_after: impl FnOnce(usize) -> bool) -> Option<Answer> {
        match self {
            StreamOutcome::Recognized { texts, early, .. } if texts.is_empty() => early
                .take()
                .filter(|early| is_silent_after(early.sample_count))
                .map(|early| early.answer),
            _ => None,
        }
    }
}

/// A shorter ending is recognized with the piece before it. A 2.76 s ending can
/// decode blank without the previous phrase.
fn shortest_tail(sample_rate: u32) -> usize {
    3 * sample_rate as usize
}

/// A recognition that was begun in a pause. It stops when this is dropped.
struct Begun {
    /// Where its sound ends in the take.
    end: usize,
    stop: Arc<AtomicBool>,
}

impl Drop for Begun {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

/// What was begun before it was known whether the person speaks on.
#[derive(Default)]
struct Head {
    /// In the last pause. It is in vain once somebody speaks after it.
    last: Option<Begun>,
    /// In pauses that became cuts. What is said later no longer matters to
    /// them, and only the end of the take stops them.
    cut: Vec<Begun>,
}

fn begun(head: &Mutex<Head>) -> MutexGuard<'_, Head> {
    head.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// The words of the engine for the text rules.
pub fn timed(words: &[Word]) -> Vec<TimedWordSpan> {
    words
        .iter()
        .map(|word| TimedWordSpan {
            text: word.text.clone(),
            start_ms: i64::from(word.start_ms),
            end_ms: i64::from(word.end_ms),
        })
        .collect()
}

/// `samples` for whoever looks for the pauses in it.
fn sound(samples: &[f32], rate: u32) -> Sound<'_> {
    Sound {
        samples,
        rate,
        peak: DEFAULT_SPEECH_PEAK,
    }
}

/// What the worker is given to do.
enum Work {
    Finished(Vec<f32>),
    MaybeLast(Vec<f32>, Arc<AtomicBool>),
}

/// A second listen can outlive its deadline. It must not own the session
/// needed to read the words, even when both are cuts of the same take.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum ListenFor {
    Whole,
    Piece,
    Pause,
}

/// Only one pause is in flight. Key-up wakes the worker even if the engine
/// is still preparing the sound and cannot see its stop flag yet.
enum PauseEvent {
    Heard(Option<(Listen, Recognized)>),
    KeyUp(Instant),
}

/// Handle held by `Dictation` for the lifetime of an active recording.
pub struct StreamedTake {
    cancelled: Arc<AtomicBool>,
    /// The key is up, and the person waits for the words.
    awaited: Arc<AtomicBool>,
    head: Arc<Mutex<Head>>,
    /// The thinking pauses, heard again while the person still speaks. The key
    /// is up or the take is off once `enough` is set, and nothing new begins.
    pauses: Arc<Mutex<Pauses>>,
    enough: Arc<AtomicBool>,
    pause_events: mpsc::Sender<PauseEvent>,
    worker: Option<JoinHandle<StreamOutcome>>,
}

impl StreamedTake {
    /// Start a background segment consumer fed by the returned non-blocking
    /// callback. Dropping the callback closes the channel and lets `finish`
    /// drain any already-queued segment.
    ///
    /// `recognize` is told what the sound is for, and `live`
    /// gets the words for the window, also those of a pause.
    #[cfg(test)]
    pub fn start<F>(sample_rate: u32, live: LiveTake, recognize: F) -> (Self, PieceSink)
    where
        F: Fn(&[f32], ListenFor, Watch<'_>) -> Result<Answer, String> + Send + 'static,
    {
        Self::start_for_take(sample_rate, live, true, recognize)
    }

    pub fn start_for_take<F>(
        sample_rate: u32,
        live: LiveTake,
        check_prefix: bool,
        recognize: F,
    ) -> (Self, PieceSink)
    where
        F: Fn(&[f32], ListenFor, Watch<'_>) -> Result<Answer, String> + Send + 'static,
    {
        let (tx, rx) = mpsc::channel::<Work>();
        let cancelled = Arc::new(AtomicBool::new(false));
        let worker_cancelled = Arc::clone(&cancelled);
        let awaited = Arc::new(AtomicBool::new(false));
        let worker_awaited = Arc::clone(&awaited);
        let head = Arc::<Mutex<Head>>::default();
        let sink_head = Arc::clone(&head);
        let pauses = Arc::<Mutex<Pauses>>::default();
        let worker_pauses = Arc::clone(&pauses);
        let enough = Arc::new(AtomicBool::new(false));
        let worker_enough = Arc::clone(&enough);
        let (pause_events, events) = mpsc::channel();
        let replies = pause_events.clone();
        // The callback need only be Send. Never wait to get it back from
        // a pause that missed its deadline.
        let engine = Arc::new(Mutex::new(recognize));

        let worker = std::thread::Builder::new()
            .name("openramble-stream-asr".into())
            .spawn(move || {
                let mut texts = Vec::new();
                let mut words = Vec::new();
                let mut sample_counts = Vec::new();
                let mut conditioned = Vec::new();
                let mut early: Option<Early> = None;
                // Reuse a completed answer even when its pause is stuck.
                // Where the callback is still busy, finish_streamed reads
                // the rest from capture on the ordinary session.
                let recognize = |samples: &[f32], what, watch: Watch<'_>| {
                    let hear = engine.try_lock().ok()?;
                    Some(hear(samples, what, watch))
                };
                let hear_pauses = |heard: &[Word], samples: &[f32], base: usize, is_kept: bool| {
                    if worker_enough.load(Ordering::Relaxed) {
                        return;
                    }
                    let mut pauses = worker_pauses
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    let sound = sound(samples, sample_rate);
                    for listen in pauses.in_piece(&timed(heard), sound, base, is_kept) {
                        if worker_enough.load(Ordering::Relaxed) {
                            return;
                        }
                        pauses.begin();
                        // Key-up stops new listens. The one already running
                        // can still answer until the shared deadline.
                        let cancel_listen = Arc::new(AtomicBool::new(false));
                        let stop = Arc::clone(&cancel_listen);
                        let awaited = Arc::clone(&worker_awaited);
                        let engine = Arc::clone(&engine);
                        let reply = replies.clone();
                        let started = std::thread::Builder::new().spawn(move || {
                            let watch = Watch {
                                stop: Some(&stop),
                                awaited: Some(&awaited),
                            };
                            let found = engine.lock().unwrap_or_else(|e| e.into_inner())(
                                &listen.samples,
                                ListenFor::Pause,
                                watch,
                            );
                            let _ = reply.send(PauseEvent::Heard(
                                found.ok().map(|a| (listen, a.recognized)),
                            ));
                        });
                        if started.is_err() {
                            return;
                        }
                        let event = match events.recv() {
                            Ok(PauseEvent::KeyUp(end)) => {
                                let left = || end.saturating_duration_since(Instant::now());
                                let event = events.recv_timeout(left());
                                // Only this is waiting for a pause, and not what
                                // the worker or the queue still has to do.
                                pauses.waited = PATIENCE.saturating_sub(left());
                                event.ok().filter(|_| pauses.waited < PATIENCE)
                            }
                            other => other.ok(),
                        };
                        let Some(PauseEvent::Heard(Some((listen, answer)))) = event else {
                            cancel_listen.store(true, Ordering::Relaxed);
                            return;
                        };
                        pauses.keep(&listen, &timed(&answer.words));
                    }
                };
                while let Ok(work) = rx.recv() {
                    if worker_cancelled.load(Ordering::Relaxed) {
                        return StreamOutcome::Failed("cancelled".into());
                    }
                    let awaited = Some(&*worker_awaited);
                    let segment = match work {
                        Work::MaybeLast(samples, stop) => {
                            early = None;
                            if stop.load(Ordering::Relaxed) {
                                continue;
                            }
                            let watch = Watch {
                                stop: Some(&stop),
                                awaited,
                            };
                            let sample_count = samples.len();
                            let what = if texts.is_empty() {
                                ListenFor::Whole
                            } else {
                                ListenFor::Piece
                            };
                            let answer = recognize(&samples, what, watch).and_then(Result::ok);
                            early = answer.map(|answer| {
                                live.hear_early(&answer.recognized.text);
                                let base = sample_counts.iter().sum();
                                hear_pauses(&answer.recognized.words, &samples, base, false);
                                Early {
                                    answer,
                                    sample_count,
                                    prefix: check_prefix.then_some(samples),
                                }
                            });
                            continue;
                        }
                        Work::Finished(segment) => segment,
                    };
                    let count = segment.len();
                    let watch = Watch {
                        stop: Some(&worker_cancelled),
                        awaited,
                    };
                    let heard = match early.take().filter(|early| {
                        early.sample_count == count
                            && early.prefix.as_ref().is_none_or(|p| *p == segment)
                    }) {
                        Some(early) => Some(Ok(early.answer)),
                        None => recognize(&segment, ListenFor::Piece, watch),
                    };
                    let Some(heard) = heard else { break };
                    match heard {
                        Ok(Answer { recognized, .. }) => {
                            live.hear(&recognized.text);
                            texts.push(recognized.text.trim().to_string());
                            let base = sample_counts.iter().sum();
                            hear_pauses(&recognized.words, &segment, base, true);
                            words.push(recognized.words);
                            sample_counts.push(count);
                            conditioned.push(recognized.used_speaker_conditioning);
                        }
                        Err(err) => {
                            return StreamOutcome::Failed(err);
                        }
                    }
                }
                if worker_cancelled.load(Ordering::Relaxed) {
                    return StreamOutcome::Failed("cancelled".into());
                }
                StreamOutcome::Recognized {
                    texts,
                    words,
                    sample_counts,
                    conditioned,
                    early,
                }
            })
            .expect("spawn stream worker thread");

        let mut cut = 0;
        let submit: PieceSink = Box::new(move |piece| {
            let mut head = begun(&sink_head);
            let work = match piece {
                Piece::SpokenOn => {
                    head.last = None;
                    return;
                }
                Piece::MaybeLast(samples) => {
                    head.last = None;
                    if cut > 0 && samples.len() < shortest_tail(sample_rate) {
                        return;
                    }
                    let stop = Arc::new(AtomicBool::new(false));
                    head.last = Some(Begun {
                        end: cut + samples.len(),
                        stop: Arc::clone(&stop),
                    });
                    Work::MaybeLast(samples, stop)
                }
                Piece::Finished(segment) => {
                    cut += segment.len();
                    // One that has this very sound goes on.
                    let same = head.last.take().filter(|last| last.end == cut);
                    head.cut.extend(same);
                    Work::Finished(segment)
                }
            };
            let _ = tx.send(work);
        });

        (
            Self {
                cancelled,
                awaited,
                head,
                pauses,
                enough,
                pause_events,
                worker: Some(worker),
            },
            submit,
        )
    }

    /// Abandon the segment that is being recognized and any queued ones (e.g.,
    /// user pressed Escape).
    pub fn cancel(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
        self.enough.store(true, Ordering::Relaxed);
        let _ = self.pause_events.send(PauseEvent::KeyUp(Instant::now()));
        *begun(&self.head) = Head::default();
    }

    /// What was heard at the thinking pauses, complete once `finish` is back.
    pub fn pauses(&self) -> Arc<Mutex<Pauses>> {
        Arc::clone(&self.pauses)
    }

    /// No other pause is begun, and the wait for the one that is being heard
    /// starts now, even if capture is still closing or another take is being
    /// written first.
    pub fn key_up(&self) {
        if !self.enough.swap(true, Ordering::Relaxed) {
            let end = Instant::now() + PATIENCE;
            let _ = self.pause_events.send(PauseEvent::KeyUp(end));
        }
    }

    /// Wait for the worker to finish draining segments already submitted before
    /// the capture stopped, and for the recognition begun at the last pause.
    /// Call only after the capture (and its sender) has been stopped/dropped.
    ///
    /// `full_samples` is the take. Where somebody speaks in it after that
    /// pause, its recognition ends now: the real one must not wait behind it.
    pub fn finish(mut self, full_samples: &[f32]) -> StreamOutcome {
        self.key_up();
        begun(&self.head)
            .last
            .take_if(|last| post_cut_peak(full_samples, last.end) >= DEFAULT_SPEECH_PEAK);
        self.awaited.store(true, Ordering::Relaxed);
        let mut result = match self.worker.take() {
            Some(handle) => handle
                .join()
                .unwrap_or_else(|_| StreamOutcome::Failed("stream worker panicked".into())),
            None => StreamOutcome::Failed("nothing was recognized".into()),
        };
        if let StreamOutcome::Recognized {
            sample_counts,
            early,
            ..
        } = &mut result
        {
            if let Some(prefix) = early.as_mut().and_then(|e| e.prefix.take()) {
                let start = sample_counts.iter().sum::<usize>();
                if !full_samples
                    .get(start..)
                    .is_some_and(|end| end.starts_with(&prefix))
                {
                    *early = None;
                }
            }
        }
        result
    }
}

impl Drop for StreamedTake {
    fn drop(&mut self) {
        self.cancel();
    }
}

fn samples_to_ms(samples: usize, sample_rate: u32) -> u32 {
    if sample_rate == 0 {
        return 0;
    }
    let ms = (samples as u64).saturating_mul(1000) / u64::from(sample_rate);
    u32::try_from(ms).unwrap_or(u32::MAX)
}

/// Stitch already-recognized segments with the remaining tail at `sample_rate`,
/// merging a short (< 3 s) tail back with the last committed segment while
/// preserving clip-global word timestamps.
///
/// Where `is_silent_after` the last segment, there is no tail: the engine can
/// write words that nobody said into a long silence, and the segment before it
/// need not be heard twice. Where it is silent after the tail that was
/// recognized early, that is the tail.
///
/// Returns `Ok(Some(recognized))` if at least one streamed segment was used
/// cleanly, `Ok(None)` when no segments were streamed (caller should run whole
/// take), or `Err` when a segment failed (caller should fall back to whole take).
#[cfg(test)]
pub fn finish_streamed<S, F>(
    outcome: StreamOutcome,
    full_samples: &[f32],
    sample_rate: u32,
    is_silent_after: S,
    mut recognize_tail: F,
) -> Result<Option<Recognized>, String>
where
    S: Fn(usize) -> bool,
    F: FnMut(&[f32]) -> Result<Recognized, String>,
{
    finish_for_take(
        outcome,
        full_samples,
        sample_rate,
        is_silent_after,
        |samples, _| recognize_tail(samples),
        |_, _| false,
        None,
    )
}

type VerifyPiece<'a> =
    dyn FnMut(&[Word], &[f32]) -> Option<ramble_core::voice_lock::VoiceLockWordFilterResult> + 'a;

/// A second pass can erase a short piece. Verify only the original piece,
/// with its own clock. A stranger, a failed check or a mixed lock route
/// cannot restore the full transcript.
pub fn finish_for_take<S, F>(
    outcome: StreamOutcome,
    full_samples: &[f32],
    sample_rate: u32,
    is_silent_after: S,
    mut recognize_tail: F,
    has_speech: impl Fn(usize, &[f32]) -> bool,
    verify: Option<&mut VerifyPiece<'_>>,
) -> Result<Option<Recognized>, String>
where
    S: Fn(usize) -> bool,
    F: FnMut(&[f32], Cut) -> Result<Recognized, String>,
{
    let (mut texts, mut segment_words, sample_counts, segment_conditioned, early) = match outcome {
        StreamOutcome::Recognized {
            texts,
            words,
            sample_counts,
            conditioned,
            early,
        } => (texts, words, sample_counts, conditioned, early),
        StreamOutcome::Failed(err) => return Err(err),
    };

    if texts.is_empty()
        || texts.len() != sample_counts.len()
        || segment_words.len() != sample_counts.len()
    {
        return Ok(None);
    }

    let Some(cut) = sample_counts
        .iter()
        .try_fold(0usize, |a, b| a.checked_add(*b))
    else {
        return Ok(None);
    };
    if cut > full_samples.len() || sample_rate == 0 {
        return Ok(None);
    }
    let min_tail_samples = shortest_tail(sample_rate);
    let (mut kept, mut tail_start) =
        tail_start_after_segments(full_samples.len(), &sample_counts, min_tail_samples);
    let mut tail = match early {
        Some(early) if is_silent_after(cut + early.sample_count) => {
            (kept, tail_start) = (texts.len(), cut);
            Some(early.answer.recognized)
        }
        _ if is_silent_after(cut) => {
            kept = texts.len();
            None
        }
        _ => Some(recognize_tail(
            &full_samples[tail_start..],
            Cut {
                before: tail_start > 0,
                after: false,
            },
        )?),
    };
    if kept + 1 == texts.len() {
        if let (Some(&conditioned), Some(last)) = (segment_conditioned.get(kept), tail.as_ref()) {
            let locked = conditioned || last.used_speaker_conditioning;
            let restore = if let Some(verify) = verify {
                use ramble_core::empty_take::{
                    decide, Candidate, Cause, Decision, Evidence, Reading,
                };
                use ramble_text::leading_english::has_spoken_content;
                let final_content = has_spoken_content(&last.text);
                let has_content = has_spoken_content(&texts[kept]);
                let evidence = if !final_content
                    && has_content
                    && conditioned
                    && last.used_speaker_conditioning
                {
                    verify(&segment_words[kept], &full_samples[tail_start..cut])
                } else {
                    None
                };
                let piece = Candidate {
                    reading: Reading::Committed,
                    has_content,
                    conditioned,
                    evidence: evidence
                        .as_ref()
                        .map_or(Evidence::Unavailable, Evidence::Filter),
                };
                match decide(final_content, Cause::StreamedTail, locked, &[piece]) {
                    Decision::Restore { subset: None, .. } => true,
                    Decision::Restore {
                        subset: Some(indices),
                        ..
                    } => {
                        let selected: Vec<_> = indices
                            .iter()
                            .filter_map(|&i| segment_words[kept].get(i).cloned())
                            .collect();
                        let text = selected
                            .iter()
                            .map(|w| w.text.trim())
                            .collect::<Vec<_>>()
                            .join(" ");
                        if selected.len() != indices.len() || !has_spoken_content(&text) {
                            false
                        } else {
                            segment_words[kept] = selected;
                            texts[kept] = text;
                            true
                        }
                    }
                    _ => false,
                }
            } else {
                !locked && !texts[kept].trim().is_empty() && last.text.trim().is_empty()
            };
            if restore {
                kept += 1;
                tail = None;
            }
        }
    }

    let mut pieces: Vec<String> = Vec::with_capacity(kept + 1);
    let mut all_words = Vec::new();
    let mut all_conditioned = if kept > 0 {
        segment_conditioned.len() == sample_counts.len()
    } else {
        tail.is_some()
    };
    let mut offset = 0;
    let mut before = 0;
    let mut previous_locked = false;
    let mut truncated = false;
    let finished = texts
        .into_iter()
        .zip(segment_words)
        .take(kept)
        .enumerate()
        .map(|(i, (text, words))| {
            (
                sample_counts[i],
                Recognized {
                    text,
                    words,
                    used_speaker_conditioning: segment_conditioned.get(i).copied().unwrap_or(false),
                    truncated: false,
                },
            )
        });
    let ending = tail.map(|result| (full_samples.len() - tail_start, result));
    for (count, mut part) in finished.chain(ending) {
        let end = offset + count;
        if offset > 0
            && part.text.trim().is_empty()
            && !part.used_speaker_conditioning
            && !previous_locked
        {
            let pair = ramble_engine::PieceRetry::new(
                &full_samples[before..end],
                offset - before,
                sample_rate,
            );
            let (cut, probe) = pair.probe();
            if has_speech(cut, probe) {
                part = pair.read(pieces.last().unwrap(), |audio| {
                    recognize_tail(
                        audio,
                        Cut {
                            before: audio.len() < end,
                            after: end < full_samples.len(),
                        },
                    )
                })?;
            }
        }
        truncated |= part.truncated;
        previous_locked = part.used_speaker_conditioning;
        all_conditioned &= previous_locked;
        let offset_ms = samples_to_ms(offset, sample_rate);
        pieces.push(part.text);
        all_words.extend(part.words.into_iter().map(|w| Word {
            text: w.text,
            start_ms: w.start_ms.saturating_add(offset_ms),
            end_ms: w.end_ms.saturating_add(offset_ms),
        }));
        before = offset;
        offset = end;
    }

    let joined = pieces
        .into_iter()
        .map(|p| p.trim().to_string())
        .filter(|p| !p.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    Ok(Some(Recognized {
        text: joined,
        words: all_words,
        truncated,
        used_speaker_conditioning: all_conditioned,
    }))
}

/// How long a finished take may wait for its pauses, all together.
const PATIENCE: Duration = Duration::from_millis(400);

/// The words of a finished take without the full stops that thinking pauses put
/// into its sentences. What nobody has heard again yet is heard now, for what is
/// left of the wait: a wrong stop is a smaller harm than a longer one.
///
/// `take` is the whole take at the rate of the engine.
pub fn settle_pauses(
    pauses: &mut Pauses,
    recognized: Recognized,
    take: &[f32],
    recognize: impl Fn(&[f32], Watch<'_>) -> Option<Recognized> + Send + 'static,
) -> (String, Vec<TimedWordSpan>) {
    let words = timed(&recognized.words);
    let take = sound(take, ramble_audio::ENGINE_SAMPLE_RATE);
    let end = Instant::now() + PATIENCE.saturating_sub(pauses.waited);
    let remaining = move || end.saturating_duration_since(Instant::now());
    if !remaining().is_zero() {
        let listens = pauses.left(&words, take);
        if !listens.is_empty() && !remaining().is_zero() {
            let enough = Arc::new(AtomicBool::new(false));
            let stop = Arc::clone(&enough);
            let (send, results) = mpsc::channel();
            pauses.begin();
            // Only completed answers cross back. A scoped thread would still
            // join an uninterruptible engine call after the deadline.
            let _ = std::thread::Builder::new().spawn(move || {
                for listen in listens {
                    if stop.load(Ordering::Relaxed) || remaining().is_zero() {
                        break;
                    }
                    let watch = Watch {
                        stop: Some(&stop),
                        awaited: None,
                    };
                    let Some(heard) = recognize(&listen.samples, watch) else {
                        break;
                    };
                    if remaining().is_zero() || send.send((listen, heard)).is_err() {
                        break;
                    }
                }
            });
            while let Ok((listen, heard)) = results.recv_timeout(remaining()) {
                pauses.keep(&listen, &timed(&heard.words));
            }
            enough.store(true, Ordering::Relaxed);
        }
    }
    pauses
        .settled(&recognized.text, &words)
        .unwrap_or((recognized.text, words))
}

/// The words of the takes that run, on their way to the window.
///
/// Whoever recognizes a piece only hands it over: cleaning and showing it is
/// the work of whoever listens, and no take waits for that.
#[derive(Default)]
pub struct LiveWords {
    running: Mutex<Running>,
    listener: OnceLock<mpsc::Sender<Heard>>,
}

#[derive(Default)]
struct Running {
    last_number: u64,
    /// The takes that run now. One made with the key can run beside one in the
    /// window, and then the one that began last is shown.
    takes: Vec<u64>,
}

/// Everything one take has heard so far, as it was recognized. No `Debug`: it is
/// what somebody said.
pub struct Heard {
    take: u64,
    pub text: String,
}

impl LiveWords {
    /// Hear about every piece from now on. There is one listener.
    pub fn listen(&self) -> mpsc::Receiver<Heard> {
        let (tell, heard) = mpsc::channel();
        let _ = self.listener.set(tell);
        heard
    }

    /// A take begins. It ends when what this returns is dropped.
    pub fn begin(self: &Arc<Self>) -> LiveTake {
        let mut running = self.running();
        running.last_number += 1;
        let number = running.last_number;
        running.takes.push(number);
        LiveTake {
            words: Arc::clone(self),
            number,
            so_far: Mutex::default(),
        }
    }

    /// Whether these words are still news: their take runs, and is the last one.
    pub fn is_shown(&self, heard: &Heard) -> bool {
        self.running().takes.last() == Some(&heard.take)
    }

    /// Stop showing live words from any take started before an audience change.
    pub fn clear(&self) {
        self.running().takes.clear();
    }

    fn running(&self) -> MutexGuard<'_, Running> {
        self.running
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// One take, telling its words piece by piece.
pub struct LiveTake {
    words: Arc<LiveWords>,
    number: u64,
    so_far: Mutex<String>,
}

impl LiveTake {
    /// The next piece was recognized. Joined as the pieces of a take are.
    pub fn hear(&self, piece: &str) {
        self.tell(piece, true);
    }

    /// The same for a piece up to a pause in which it may not end: what is
    /// heard next takes the place of its words.
    pub fn hear_early(&self, piece: &str) {
        self.tell(piece, false);
    }

    fn tell(&self, piece: &str, is_finished: bool) {
        let (piece, Some(listener)) = (piece.trim(), self.words.listener.get()) else {
            return;
        };
        if piece.is_empty() {
            return;
        }
        let mut so_far = self
            .so_far
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut text = so_far.clone();
        if !text.is_empty() {
            text.push(' ');
        }
        text.push_str(&going_on(&so_far, piece));
        if is_finished {
            so_far.clone_from(&text);
        }
        let _ = listener.send(Heard {
            take: self.number,
            text,
        });
    }
}

/// The engine often begins a piece with a capital, also in the middle of a
/// sentence. After a piece without an end a little word ("in", "но", "und") is
/// written small. Any other word stays as it is: it may be a name, and names
/// begin a piece as often as wrong capitals do.
fn going_on<'a>(so_far: &str, piece: &'a str) -> Cow<'a, str> {
    let before = so_far.trim_end_matches(['"', '\'', '”', '’', '»', ')']);
    if before.is_empty() || before.ends_with(['.', '?', '!', '…', ':']) {
        return Cow::Borrowed(piece);
    }
    let (word, rest) = piece.split_at(
        piece
            .find(|letter: char| !letter.is_alphabetic())
            .unwrap_or(piece.len()),
    );
    let mut letters = word.chars();
    let begins_large = letters.next().is_some_and(char::is_uppercase);
    // "I", also in "I'm", "NASA", and "Ihnen" said politely.
    if !begins_large
        || !letters.all(char::is_lowercase)
        || word == "I"
        || ["Ihr", "Ihre", "Ihnen", "Sie"].contains(&word)
    {
        return Cow::Borrowed(piece);
    }
    // The words right before tell the language.
    let sentence = before.rfind(['.', '?', '!', '…']).map_or(0, |end| end + 1);
    let around = format!("{} {rest}", before.get(sentence..).unwrap_or(before));
    if !ramble_recall::is_little_word(word, &around) {
        return Cow::Borrowed(piece);
    }
    Cow::Owned(word.to_lowercase() + rest)
}

impl Drop for LiveTake {
    fn drop(&mut self) {
        self.words
            .running()
            .takes
            .retain(|take| *take != self.number);
    }
}

/// Recognizes the pieces of a recording only to show them. It can be paused and
/// go on with another microphone, and its pieces stay in order. Dropping it ends
/// it, and what is still to be recognized is left.
pub struct Shown {
    is_over: Arc<AtomicBool>,
    pieces: mpsc::Sender<(Vec<f32>, u32)>,
    /// How much of what the open microphone heard was handed over.
    handed_over: Arc<AtomicUsize>,
}

impl Shown {
    pub fn start(
        take: LiveTake,
        recognize: impl Fn(&[f32], &AtomicBool) -> Option<String> + Send + 'static,
    ) -> Self {
        let (pieces, heard) = mpsc::channel::<(Vec<f32>, u32)>();
        let is_over = Arc::new(AtomicBool::new(false));
        let ends = Arc::clone(&is_over);
        // Without the thread nothing is shown, and the recording goes on.
        let _ = std::thread::Builder::new()
            .name("openramble-shown-words".into())
            .spawn(move || {
                for (piece, rate) in heard {
                    if ends.load(Ordering::Relaxed) {
                        return;
                    }
                    let piece = ramble_audio::resample(&piece, rate).ok();
                    if let Some(words) = piece.and_then(|piece| recognize(&piece, &ends)) {
                        take.hear(&words);
                    }
                }
            });
        Shown {
            is_over,
            pieces,
            handed_over: Arc::default(),
        }
    }

    /// The microphone opens: where the capture puts the pieces it cuts.
    pub fn sink(&self, rate: u32) -> PieceSink {
        self.handed_over.store(0, Ordering::SeqCst);
        let (pieces, handed_over) = (self.pieces.clone(), Arc::clone(&self.handed_over));
        Box::new(move |piece| {
            let Piece::Finished(piece) = piece else {
                return;
            };
            handed_over.fetch_add(piece.len(), Ordering::SeqCst);
            let _ = pieces.send((piece, rate));
        })
    }

    /// The recording is paused after `whole`: what follows the last cut is the
    /// next piece, or its words would be missing when it goes on.
    pub fn paused_after(&self, whole: &[f32], rate: u32) {
        let rest = whole.get(self.handed_over.load(Ordering::SeqCst)..);
        if let Some(rest) = rest.filter(|rest| !crate::session::heard_nothing(rest)) {
            let _ = self.pieces.send((rest.to_vec(), rate));
        }
    }
}

impl Drop for Shown {
    fn drop(&mut self) {
        self.is_over.store(true, Ordering::Relaxed);
    }
}

/// Where to cut a recording that is only to be shown: at almost every pause, so
/// that the words of the first sentence are there right after it. Each sound is
/// still recognized once. The pieces a dictation is made of wait for 15 seconds,
/// because the engine writes better with more around a word.
///
/// A room is seldom silent, and in a loud one no pause would be found. So what
/// is far softer than the person's own voice of late counts as a pause here.
pub struct ShownPauses {
    segmenter: SpeechSegmenter,
    /// The loudest sound of late. It is forgotten slowly, because a person can
    /// move away from the microphone.
    loudest: f32,
}

impl ShownPauses {
    /// How much of the loudest sound is still speech: 16 dB below it is none.
    const SPEECH: f32 = 0.15;
    /// After so many seconds the loudest sound counts for a third.
    const MEMORY: f32 = 6.;

    pub fn new(sample_rate: u32) -> Self {
        let parameters = SegmenterParameters {
            minimum_pause: Duration::from_millis(400),
            minimum_segment: Duration::from_millis(2500),
            relax_after: Duration::from_secs(8),
            relaxed_pause: Duration::from_millis(250),
            // The cuts come early enough here.
            speculative_pause: Duration::ZERO,
            ..SegmenterParameters::default()
        };
        ShownPauses {
            segmenter: SpeechSegmenter::with_parameters(parameters, sample_rate),
            loudest: 0.,
        }
    }
}

impl Cuts for ShownPauses {
    fn observe(&mut self, peak: f32, count: usize) -> SegmenterEvent {
        let seconds = count as f32 / self.segmenter.sample_rate().max(1) as f32;
        self.loudest = peak.max(self.loudest * (-seconds / Self::MEMORY).exp());
        let is_speech = peak >= DEFAULT_SPEECH_PEAK.max(self.loudest * Self::SPEECH);
        self.segmenter
            .observe_event(if is_speech { peak } else { 0. }, count)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::capture::TakeBuffer;
    use std::time::Instant;

    fn heard(recognized: Recognized) -> Result<Answer, String> {
        Ok(Answer {
            recognized,
            review: None,
            run: 0,
        })
    }

    /// A take whose words nobody sees.
    fn unseen() -> LiveTake {
        Arc::<LiveWords>::default().begin()
    }

    fn fake_recognized(text: &str, start_ms: u32, end_ms: u32) -> Recognized {
        Recognized {
            text: text.into(),
            words: vec![Word {
                text: text.into(),
                start_ms,
                end_ms,
            }],
            truncated: false,
            used_speaker_conditioning: false,
        }
    }

    #[test]
    fn streams_pause_bounded_segments_and_decodes_only_tail_at_finish() {
        let rate = 16_000_u32;
        let seen_lengths: Arc<Mutex<Vec<usize>>> = Arc::new(Mutex::new(Vec::new()));
        let worker_lengths = Arc::clone(&seen_lengths);

        let (stream, on_piece) = StreamedTake::start(rate, unseen(), move |seg, _, _| {
            worker_lengths.lock().unwrap().push(seg.len());
            heard(fake_recognized("First sentence.", 100, 900))
        });

        let mut buffer = TakeBuffer::with_segmenter(rate, SpeechSegmenter::new(rate), on_piece);
        // 18 s speech + 1 s silence (earns a cut) + 4 s speech tail
        let speech_chunk = vec![0.5_f32; 1_600];
        let quiet_chunk = vec![0.0_f32; 1_600];
        for _ in 0..180 {
            buffer.push(&speech_chunk);
        }
        for _ in 0..10 {
            buffer.push(&quiet_chunk);
        }
        for _ in 0..40 {
            buffer.push(&speech_chunk);
        }
        let (full, _) = buffer.take();
        drop(buffer);

        let outcome = stream.finish(&full);
        let mut tail_len = 0usize;
        let recognized = finish_streamed(
            outcome,
            &full,
            rate,
            |_| false,
            |tail| {
                tail_len = tail.len();
                Ok(fake_recognized("Second sentence.", 200, 800))
            },
        )
        .expect("streamed take succeeds")
        .expect("streamed segment was used");

        assert_eq!(recognized.text, "First sentence. Second sentence.");
        assert_eq!(recognized.words.len(), 2);
        assert_eq!(recognized.words[0].start_ms, 100);
        assert!(recognized.words[1].start_ms > 18_000);
        assert_eq!(seen_lengths.lock().unwrap().len(), 1, "heard once");
        // Tail should be ~4.5 s (well under the full 23 s take).
        assert!(tail_len > 3 * rate as usize && tail_len < 6 * rate as usize);
    }

    #[test]
    fn missing_middle_piece_keeps_both_neighbours() {
        let rate = 16_000;
        let outcome = StreamOutcome::Recognized {
            texts: vec!["First".into(), String::new()],
            words: vec![fake_recognized("First", 0, 100).words, vec![]],
            sample_counts: vec![12 * rate, 5 * rate],
            conditioned: vec![false, false],
            early: None,
        };
        let heard = finish_for_take(
            outcome,
            &vec![0.1; 21 * rate],
            rate as u32,
            |_| false,
            |samples, cut| match samples.len() / rate {
                4 => Ok(fake_recognized("last", 100, 300)),
                7 => Ok(Recognized::default()),
                17 => {
                    assert!(!cut.before && cut.after);
                    Ok(fake_recognized("middle", 12_200, 12_800))
                }
                _ => panic!("unexpected window"),
            },
            |cut, samples| cut == 2 * rate && samples.len() == 7 * rate,
            None,
        )
        .unwrap()
        .unwrap();
        assert_eq!(heard.text, "First middle last");
        assert_eq!(heard.words[1].start_ms, 12_200);
    }

    #[test]
    fn blank_retry_preserves_committed_words_but_respects_voice_lock() {
        let rate = 16_000;
        for locked in [false, true] {
            let outcome = StreamOutcome::Recognized {
                texts: vec!["first".into(), "last".into()],
                words: vec![
                    fake_recognized("first", 0, 100).words,
                    fake_recognized("last", 100, 400).words,
                ],
                sample_counts: vec![8 * rate, 9 * rate],
                conditioned: vec![false, false],
                early: None,
            };
            let result = finish_streamed(
                outcome,
                &vec![0.5; 18 * rate],
                rate as u32,
                |_| false,
                |tail| {
                    assert_eq!(tail.len(), 10 * rate);
                    Ok(Recognized {
                        text: " ".into(),
                        words: vec![],
                        truncated: false,
                        used_speaker_conditioning: locked,
                    })
                },
            )
            .unwrap()
            .unwrap();
            assert_eq!(result.text, if locked { "first" } else { "first last" });
            assert_eq!(
                result.words.last().unwrap().start_ms,
                if locked { 0 } else { 8100 }
            );
            assert!(!result.used_speaker_conditioning);
        }
    }

    #[test]
    fn a_blank_locked_tail_uses_only_verified_committed_words() {
        use ramble_core::voice_lock::{
            VoiceLockKeepReason::SpeakerMatched, VoiceLockWordFilterResult::*,
        };
        for (evidence, expected) in [
            (None, "first"),
            (Some(PassThrough(SpeakerMatched)), "first mine yours"),
            (
                Some(KeepSubset {
                    kept_indices: vec![0],
                }),
                "first mine",
            ),
            (
                Some(KeepSubset {
                    kept_indices: vec![9],
                }),
                "first",
            ),
        ] {
            let mut words = fake_recognized("mine", 100, 300).words;
            words.extend(fake_recognized("yours", 400, 900).words);
            let outcome = StreamOutcome::Recognized {
                texts: vec!["first".into(), "mine yours".into()],
                words: vec![fake_recognized("first", 0, 100).words, words],
                sample_counts: vec![RATE * 4, RATE * 5],
                conditioned: vec![true, true],
                early: None,
            };
            let result = finish_for_take(
                outcome,
                &vec![0.5; RATE * 10],
                RATE as u32,
                |_| false,
                |_, _| {
                    Ok(Recognized {
                        text: String::new(),
                        words: vec![],
                        truncated: false,
                        used_speaker_conditioning: true,
                    })
                },
                |_, _| false,
                Some(&mut |words, samples| {
                    assert_eq!(samples.len(), RATE * 5);
                    assert_eq!(words[0].start_ms, 100);
                    evidence.clone()
                }),
            )
            .unwrap()
            .unwrap();
            assert_eq!(result.text, expected);
            assert_eq!(result.words.len(), expected.split_whitespace().count());
            if expected == "first mine" {
                assert_eq!(result.words[1].start_ms, 4100);
            }
        }
    }

    #[test]
    fn short_tail_merges_back_with_last_segment() {
        let rate = 16_000_u32;
        let seg1 = 18 * rate as usize;
        let short_tail = 44_160; // 2.76 s including the pause before the final words
        let full = vec![0.5_f32; seg1 + short_tail];

        let outcome = StreamOutcome::Recognized {
            texts: vec!["Dropped early copy.".into()],
            words: vec![vec![Word {
                text: "Dropped".into(),
                start_ms: 0,
                end_ms: 400,
            }]],
            sample_counts: vec![seg1],
            conditioned: vec![false],
            early: None,
        };
        let mut tail_len = 0usize;
        let recognized = finish_streamed(
            outcome,
            &full,
            rate,
            |_| false,
            |tail| {
                tail_len = tail.len();
                Ok(fake_recognized("Merged cleanly.", 0, 1_000))
            },
        )
        .expect("ok")
        .expect("used");

        assert_eq!(tail_len, full.len());
        assert_eq!(recognized.text, "Merged cleanly.");
        assert_eq!(recognized.words.len(), 1);
    }

    #[test]
    fn short_tail_merges_back_with_last_segment_when_verified() {
        let rate = 16_000_u32;
        let seg1 = 18 * rate as usize;
        let short_tail = 44_160; // 2.76 s including the pause before the final words
        let full = vec![0.5_f32; seg1 + short_tail];

        let outcome = StreamOutcome::Recognized {
            texts: vec!["Dropped early copy.".into()],
            words: vec![vec![Word {
                text: "Dropped".into(),
                start_ms: 0,
                end_ms: 400,
            }]],
            sample_counts: vec![seg1],
            conditioned: vec![false],
            early: None,
        };
        let mut tail_len = 0usize;
        let recognized = finish_for_take(
            outcome,
            &full,
            rate,
            |_| false,
            |tail, _| {
                tail_len = tail.len();
                Ok(fake_recognized("Merged cleanly.", 0, 1_000))
            },
            |_, _| false,
            Some(&mut |_, _| None),
        )
        .expect("ok")
        .expect("used");

        assert_eq!(tail_len, full.len());
        assert_eq!(recognized.text, "Merged cleanly.");
        assert_eq!(recognized.words.len(), 1);
    }

    /// Nobody speaks after the last segment, however short or long that is:
    /// its words stay as they are, and the engine does not hear the silence.
    #[test]
    fn a_silent_end_goes_to_nobody() {
        let rate = 16_000_usize;
        for seconds in [1, 8] {
            let outcome = StreamOutcome::Recognized {
                texts: vec!["Ship it Friday.".into()],
                words: vec![fake_recognized("Ship it Friday.", 0, 900).words],
                sample_counts: vec![15 * rate],
                conditioned: vec![true],
                early: None,
            };
            let full = vec![0.0; (15 + seconds) * rate];
            let is_silent = |after| after == 15 * rate;
            let recognized = finish_streamed(outcome, &full, rate as u32, is_silent, |_| {
                panic!("the engine heard {seconds} s of silence")
            })
            .unwrap()
            .unwrap();
            assert_eq!(recognized.text, "Ship it Friday.");
            assert_eq!(recognized.words.len(), 1);
            assert!(recognized.used_speaker_conditioning);
        }
    }

    /// The window shows what was said so far, and never a word of a take that
    /// is over or lies under a newer one.
    #[test]
    fn live_words_grow_and_end_with_their_take() {
        let live = Arc::new(LiveWords::default());
        live.begin().hear("Nobody listens yet.");
        let heard = live.listen();
        let in_the_window = live.begin();
        in_the_window.hear(" Ship it Friday. ");
        in_the_window.hear("  ");
        in_the_window.hear("And tell Anna.");
        assert_eq!(heard.recv().unwrap().text, "Ship it Friday.");
        let so_far = heard.recv().unwrap();
        assert_eq!(so_far.text, "Ship it Friday. And tell Anna.");
        assert!(live.is_shown(&so_far));

        let with_the_key = live.begin();
        with_the_key.hear("Call me.");
        assert!(!live.is_shown(&so_far));
        let newer = heard.recv().unwrap();
        assert!(live.is_shown(&newer));
        drop(with_the_key);
        assert!(!live.is_shown(&newer) && live.is_shown(&so_far));
        drop(in_the_window);
        assert!(!live.is_shown(&so_far));
        assert!(heard.try_recv().is_err());
    }

    /// In a pause the words so far are there already. When the person speaks on,
    /// what is heard next takes their place, and no word stands there twice.
    #[test]
    fn the_words_of_a_pause_give_way_to_the_next() {
        let live = Arc::new(LiveWords::default());
        let heard = live.listen();
        let take = live.begin();
        let shown = || heard.try_recv().ok().map(|heard| heard.text);
        take.hear_early("Ship it");
        assert_eq!(shown().as_deref(), Some("Ship it"));
        take.hear_early(" ");
        assert_eq!(shown(), None, "a pause without a word takes none away");
        take.hear_early("Ship it Friday.");
        assert_eq!(shown().as_deref(), Some("Ship it Friday."));
        take.hear("Ship it on Friday.");
        assert_eq!(shown().as_deref(), Some("Ship it on Friday."));
        take.hear_early("And tell Anna.");
        assert_eq!(
            shown().as_deref(),
            Some("Ship it on Friday. And tell Anna.")
        );
    }

    /// "wheels, In seventeen sixty seven" stood in the window.
    #[test]
    fn a_sentence_goes_on_small_after_a_pause() {
        for (so_far, piece, shown) in [
            ("replaced by iron wheels,", "In 1767", "in 1767"),
            ("человек были ранены", "Но цифры", "но цифры"),
            ("Dinosauriers handelt und", "Das Gefieder", "das Gefieder"),
            ("we talked about", "A plan", "a plan"),
            // It may be a name.
            ("a skier from the", "Park finished", "Park finished"),
            ("Das ist für", "Anna und", "Anna und"),
            ("Das ist für", "Sie und", "Sie und"),
            ("and what", "I think", "I think"),
            ("and what", "I'm told", "I'm told"),
            ("from the", "US and", "US and"),
            ("in", "2026 we", "2026 we"),
            ("She came.", "The door", "The door"),
            ("«Ты придёшь?»", "Но он", "Но он"),
            ("", "The door", "The door"),
        ] {
            assert_eq!(going_on(so_far, piece), shown, "after {so_far:?}");
        }
        let live = Arc::new(LiveWords::default());
        let heard = live.listen();
        let take = live.begin();
        take.hear("Wooden rails were replaced,");
        take.hear_early("In seventeen");
        take.hear("In 1767 it was iron.");
        assert_eq!(
            heard.iter().take(3).last().unwrap().text,
            "Wooden rails were replaced, in 1767 it was iron."
        );
    }

    /// Nobody looks at an empty page for 15 seconds: the words of the first
    /// sentence are on their way half a second after it, in a silent room and in
    /// a loud one. And no cut goes through a sentence.
    #[test]
    fn the_first_sentence_is_shown_at_the_first_pause() {
        for room in [0.001, 0.05] {
            let mut pauses = ShownPauses::new(16_000);
            let mut cuts = Vec::new();
            for (seconds, peak) in [(3.2, 0.5), (0.5, room), (4.0, 0.4), (0.5, room)] {
                for _ in 0..(seconds * 100.0) as usize {
                    match pauses.observe(peak, 160) {
                        SegmenterEvent::Commit { cut_offset } => cuts.push(cut_offset),
                        event => assert_eq!(event, SegmenterEvent::None),
                    }
                }
            }
            assert_eq!(cuts, [54_400, 72_000], "in a room as loud as {room}");
        }
    }

    /// A recording in the window is cut at its pauses only to be shown: what is
    /// recognized for good is the same sound to the last sample, and no word is
    /// missing from what is shown after it was paused.
    #[test]
    fn showing_a_recording_changes_nothing_of_its_sound() {
        let rate = 16_000_u32;
        let loud = |at: usize| ((at as f32) * 0.21).sin() * 0.4;
        let mut sound: Vec<f32> = (0..18 * 16_000).map(loud).collect();
        sound.extend(vec![0.001; 16_000]);
        sound.extend((0..4 * 16_000).map(loud));

        let live = Arc::new(LiveWords::default());
        let heard = live.listen();
        let lengths = Arc::new(Mutex::new(Vec::new()));
        let noted = Arc::clone(&lengths);
        let shown = Shown::start(live.begin(), move |piece, _| {
            let mut noted = noted.lock().unwrap();
            noted.push(piece.len());
            Some(format!("Piece {}.", noted.len()))
        });
        let mut plain = TakeBuffer::new(rate);
        let mut cut = TakeBuffer::with_segmenter(rate, ShownPauses::new(rate), shown.sink(rate));
        for chunk in sound.chunks(480) {
            plain.push(chunk);
            cut.push(chunk);
        }
        let (whole, was_truncated) = cut.take();
        assert_eq!((whole.clone(), was_truncated), plain.take());
        assert_eq!(whole, sound);

        shown.paused_after(&whole, rate);
        assert_eq!(heard.recv().unwrap().text, "Piece 1.");
        assert_eq!(heard.recv().unwrap().text, "Piece 1. Piece 2.");
        assert_eq!(lengths.lock().unwrap().iter().sum::<usize>(), sound.len());

        // It goes on with another microphone, which nobody spoke into.
        drop(shown.sink(rate));
        shown.paused_after(&[0.0; 16_000], rate);
        drop(shown);
        assert!(heard
            .recv_timeout(std::time::Duration::from_millis(50))
            .is_err());
    }

    #[test]
    fn failed_segment_signals_fallback_to_whole_take() {
        let (stream, mut on_piece) =
            StreamedTake::start(16_000, unseen(), |_, _, _| Err("decode error".into()));
        on_piece(Piece::Finished(vec![0.5_f32; 32_000]));
        drop(on_piece);

        let full = [0.5_f32; 64_000];
        let outcome = stream.finish(&full);
        let err = finish_streamed(
            outcome,
            &full,
            16_000,
            |_| false,
            |_| panic!("tail must not run after earlier segment failure"),
        );
        assert!(err.is_err());
    }

    const RATE: usize = 16_000;
    /// What takes longer than this never comes.
    const SOON: Duration = Duration::from_secs(20);
    /// The words wait once for the pauses, however many of them are left. A
    /// second wait would take this long, and so would the engine.
    const TWO_WAITS: Duration = Duration::from_millis(2 * PATIENCE.as_millis() as u64);

    fn answer(text: &str) -> Answer {
        heard(fake_recognized(text, 0, 900)).unwrap()
    }

    /// `parts` of a take, each with its loudness and its seconds, as the
    /// microphone gives them: ten milliseconds at a time.
    fn say(buffer: &mut TakeBuffer, parts: &[(f32, f64)]) {
        for (level, seconds) in parts {
            for _ in 0..(seconds * 100.0).round() as usize {
                buffer.push(&vec![*level; RATE / 100]);
            }
        }
    }

    /// A take that goes through the real pauses, and the engine that hears it.
    /// `engine` is given how long each sound is, in hundredths of a second.
    fn take(
        engine: impl Fn(usize, bool, Watch<'_>) -> Result<Answer, String> + Send + 'static,
    ) -> (StreamedTake, TakeBuffer) {
        let (stream, on_piece) =
            StreamedTake::start(RATE as u32, unseen(), move |sound, what, watch| {
                engine(sound.len() / (RATE / 100), what == ListenFor::Whole, watch)
            });
        let segmenter = SpeechSegmenter::new(RATE as u32);
        let buffer = TakeBuffer::with_segmenter(RATE as u32, segmenter, on_piece);
        (stream, buffer)
    }

    /// As long as the engine works on a sound, or until it is told to stop.
    fn until_stopped(watch: Watch<'_>) -> Result<Answer, String> {
        let begun = Instant::now();
        while begun.elapsed() < SOON {
            if watch.stop.unwrap().load(Ordering::Relaxed) {
                return Err("cancelled".into());
            }
            std::thread::sleep(Duration::from_millis(1));
        }
        panic!("nobody stopped the engine");
    }

    fn nothing_left(_: &[f32]) -> Result<Recognized, String> {
        panic!("the engine heard a second time what it had heard already")
    }

    /// The person pauses, and then lets go of the key: the engine has heard
    /// everything by then, once, and has nothing left to do.
    #[test]
    fn a_take_that_ends_in_a_pause_was_recognized_in_it() {
        let engine = Arc::new(Mutex::new(Vec::new()));
        let asked = Arc::clone(&engine);
        let (stream, mut buffer) = take(move |length, whole, _| {
            asked.lock().unwrap().push((length, whole));
            Ok(Answer {
                review: Some(Review::Crowd),
                run: 7,
                ..answer("Ship it Friday.")
            })
        });
        say(&mut buffer, &[(0.5, 4.5), (0.0, 0.6)]);
        let (full, _) = buffer.take();
        let mut outcome = stream.finish(&full);
        let whole = outcome.whole_take(|end| full[end..].iter().all(|sample| *sample == 0.0));
        let whole = whole.expect("nothing but silence came after the pause");
        assert_eq!(whole.recognized.text, "Ship it Friday.");
        assert!(whole.review == Some(Review::Crowd) && whole.run == 7);
        assert_eq!(*engine.lock().unwrap(), [(485, true)]);
    }

    /// The key comes up while the engine still works on the last pause: it is
    /// ahead of anybody who would begin now, and gets every processor.
    #[test]
    fn the_key_waits_for_what_is_already_running() {
        let (stream, mut buffer) = take(|_, _, watch| {
            while !watch.awaited.unwrap().load(Ordering::Relaxed) {
                assert!(!watch.stop.unwrap().load(Ordering::Relaxed));
                std::thread::yield_now();
            }
            Ok(answer("Ship it Friday."))
        });
        say(&mut buffer, &[(0.5, 4.5), (0.0, 0.4)]);
        let (full, _) = buffer.take();
        assert!(stream.finish(&full).whole_take(|_| true).is_some());
    }

    /// Speech goes on after the pause: the engine lets go at once, and what it
    /// has not heard to the end spoils nothing. The next pause is the end.
    #[test]
    fn whoever_speaks_on_is_heard_to_the_end() {
        let (says, said) = mpsc::channel();
        let (stream, mut buffer) = take(move |length, _, watch| {
            says.send(length).unwrap();
            if length == 335 {
                let end = until_stopped(watch);
                says.send(0).unwrap();
                return end;
            }
            Ok(answer("Ship it Friday, or Monday."))
        });
        say(&mut buffer, &[(0.5, 3.0), (0.0, 0.4)]);
        assert_eq!(said.recv_timeout(SOON), Ok(335));
        say(&mut buffer, &[(0.5, 2.0)]);
        assert_eq!(said.recv_timeout(SOON), Ok(0));
        say(&mut buffer, &[(0.0, 0.4)]);
        assert_eq!(said.recv_timeout(SOON), Ok(575));
        let (full, _) = buffer.take();
        let whole = stream.finish(&full).whole_take(|_| true).unwrap();
        assert_eq!(whole.recognized.text, "Ship it Friday, or Monday.");
    }

    /// The last thing the microphone gave was speech, and the key was up before
    /// the next pause: nobody waits for what was heard without it.
    #[test]
    fn a_word_right_before_the_key_comes_up_ends_the_early_one() {
        let (stream, mut on_piece) =
            StreamedTake::start(RATE as u32, unseen(), |_, _, watch| until_stopped(watch));
        let mut full = vec![0.5; 4 * RATE];
        full.extend(vec![0.0; RATE / 2]);
        on_piece(Piece::MaybeLast(full.clone()));
        drop(on_piece);
        full.extend(vec![0.063; RATE / 4]);
        let mut outcome = stream.finish(&full);
        assert_eq!(outcome.whole_take(|_| true), None);
        let joined = finish_streamed(outcome, &full, RATE as u32, |_| false, nothing_left);
        assert_eq!(joined, Ok(None), "the whole take is recognized as ever");
    }

    #[test]
    fn equal_length_does_not_make_two_recordings_the_same() {
        for committed in [false, true] {
            let (stream, mut send) = StreamedTake::start(RATE as u32, unseen(), |sound, _, _| {
                Ok(answer(if sound[RATE] == 0. { "Before" } else { "After" }))
            });
            let mut samples = vec![0.; RATE * 4];
            send(Piece::MaybeLast(samples.clone()));
            samples[RATE] = 0.001;
            if committed {
                send(Piece::Finished(samples.clone()));
            }
            drop(send);
            let mut outcome = stream.finish(&samples);
            if committed {
                let answer =
                    finish_streamed(outcome, &samples, RATE as u32, |_| true, nothing_left)
                        .unwrap()
                        .unwrap();
                assert_eq!(answer.text, "After");
            } else {
                assert_eq!(outcome.whole_take(|_| true), None);
            }
        }
    }

    /// Too soft for the capture to call it speech, and heard by the engine's
    /// own ear: the early answer does not have it, so it is not the take.
    #[test]
    fn a_soft_last_word_is_not_lost() {
        let (stream, mut buffer) = take(|_, _, _| Ok(answer("Ship it.")));
        say(&mut buffer, &[(0.5, 4.5), (0.0, 0.5), (0.015, 0.4)]);
        let (full, _) = buffer.take();
        let mut outcome = stream.finish(&full);
        let is_silent = |end: usize| full[end..].iter().all(|sample| *sample < 0.002);
        assert_eq!(outcome.whole_take(is_silent), None);
        assert_eq!(
            finish_streamed(outcome, &full, RATE as u32, is_silent, nothing_left),
            Ok(None)
        );
    }

    /// A pause that lasts becomes a cut. Where it is the same sound, the engine
    /// is not asked again, and the last phrase after it is heard in its pause.
    #[test]
    fn a_long_take_is_heard_once_from_its_beginning_to_its_end() {
        let engine = Arc::new(Mutex::new(Vec::new()));
        let asked = Arc::clone(&engine);
        let (begins, begun) = mpsc::channel();
        let (stream, mut buffer) = take(move |length, whole, _| {
            asked.lock().unwrap().push((length, whole));
            begins.send(()).unwrap();
            Ok(answer(if whole { "First." } else { "Second." }))
        });
        say(&mut buffer, &[(0.5, 16.0), (0.0, 0.7)]);
        // Nobody speaks on before the engine has begun, unlike this test.
        begun.recv_timeout(SOON).unwrap();
        say(&mut buffer, &[(0.5, 3.0), (0.0, 0.5)]);
        let (full, _) = buffer.take();
        let mut outcome = stream.finish(&full);
        assert_eq!(outcome.whole_take(|_| true), None, "it is half of the take");
        let is_silent = |end: usize| full[end..].iter().all(|sample| *sample == 0.0);
        let joined = finish_streamed(outcome, &full, RATE as u32, is_silent, nothing_left);
        let joined = joined.unwrap().unwrap();
        assert_eq!(joined.text, "First. Second.");
        assert_eq!(joined.words[1].start_ms, 16_350);
        assert_eq!(*engine.lock().unwrap(), [(1635, true), (370, false)]);
    }

    /// A slow engine is still at the first phrase when the next pause comes. It
    /// is a piece by then, and is not begun again.
    #[test]
    fn a_piece_is_heard_to_its_end() {
        let engine = Arc::new(Mutex::new(Vec::new()));
        let asked = Arc::clone(&engine);
        let (begins, begun) = mpsc::channel();
        let (goes_on, go) = mpsc::channel();
        let (stream, mut buffer) = take(move |length, _, watch| {
            asked.lock().unwrap().push(length);
            begins.send(()).unwrap();
            go.recv_timeout(SOON).unwrap();
            match watch.stop.unwrap().load(Ordering::Relaxed) {
                true => Err("stopped".into()),
                false => Ok(answer("Words.")),
            }
        });
        say(&mut buffer, &[(0.5, 16.0), (0.0, 0.7)]);
        begun.recv_timeout(SOON).unwrap();
        for pause in [2.0, 4.0] {
            say(&mut buffer, &[(0.5, pause), (0.0, 0.4)]);
        }
        goes_on.send(()).unwrap();
        goes_on.send(()).unwrap();
        let (full, _) = buffer.take();
        match stream.finish(&full) {
            StreamOutcome::Recognized { sample_counts, .. } => assert_eq!(sample_counts.len(), 1),
            StreamOutcome::Failed(error) => panic!("{error}"),
        }
        assert_eq!(*engine.lock().unwrap(), [1635, 710]);
    }

    /// Under three seconds the last phrase needs the one before it.
    #[test]
    fn a_short_last_phrase_is_not_heard_alone() {
        let engine = Arc::new(Mutex::new(Vec::new()));
        let asked = Arc::clone(&engine);
        let (stream, mut buffer) = take(move |length, _, _| {
            asked.lock().unwrap().push(length);
            Ok(answer("First."))
        });
        say(
            &mut buffer,
            &[(0.5, 16.0), (0.0, 0.7), (0.5, 2.0), (0.0, 0.4)],
        );
        let (full, _) = buffer.take();
        let outcome = stream.finish(&full);
        assert_eq!(*engine.lock().unwrap(), [1635]);
        let speaks = |_| false;
        let joined = finish_streamed(outcome, &full, RATE as u32, speaks, |tail| {
            assert_eq!(tail.len(), full.len());
            Ok(fake_recognized("First and second.", 0, 900))
        });
        assert_eq!(joined.unwrap().unwrap().text, "First and second.");
    }

    /// Where the cut is somewhere else, the piece is recognized as it was cut,
    /// and not after the early one.
    #[test]
    fn a_cut_at_another_place_does_not_wait() {
        let (stream, mut on_piece) =
            StreamedTake::start(RATE as u32, unseen(), |sound, _, watch| match sound.len() {
                64_000 => until_stopped(watch),
                _ => Ok(answer("First.")),
            });
        on_piece(Piece::MaybeLast(vec![0.5; 64_000]));
        on_piece(Piece::Finished(vec![0.5; 64_100]));
        drop(on_piece);
        match stream.finish(&[0.5; 70_000]) {
            StreamOutcome::Recognized { sample_counts, .. } => assert_eq!(sample_counts, [64_100]),
            StreamOutcome::Failed(error) => panic!("{error}"),
        }
    }

    #[test]
    fn an_early_failure_is_nobodys_failure() {
        let failed = AtomicBool::new(false);
        let (begins, begun) = mpsc::channel();
        let (stream, mut buffer) = take(move |length, _, _| {
            begins.send(()).unwrap();
            match length {
                1635 if failed.swap(true, Ordering::Relaxed) => Ok(answer("First.")),
                _ => Err("decode error".into()),
            }
        });
        say(&mut buffer, &[(0.5, 16.0), (0.0, 0.7)]);
        begun.recv_timeout(SOON).unwrap();
        say(&mut buffer, &[(0.5, 4.0), (0.0, 0.4)]);
        let (full, _) = buffer.take();
        let outcome = stream.finish(&full);
        let speaks = |_| false;
        let joined = finish_streamed(outcome, &full, RATE as u32, speaks, |tail| {
            assert_eq!(tail.len(), full.len() - 1635 * RATE / 100);
            Ok(fake_recognized("Second.", 0, 900))
        });
        assert_eq!(joined.unwrap().unwrap().text, "First. Second.");
    }

    /// Escape: the engine is free for the next dictation.
    #[test]
    fn a_dropped_take_ends_the_early_one() {
        let (says, said) = mpsc::channel();
        let (mut stream, mut on_piece) =
            StreamedTake::start(RATE as u32, unseen(), move |_, _, watch| {
                says.send("begun").unwrap();
                let end = until_stopped(watch);
                says.send("ended").unwrap();
                end
            });
        on_piece(Piece::MaybeLast(vec![0.5; 64_000]));
        assert_eq!(said.recv_timeout(SOON), Ok("begun"));
        // It has become a finished piece meanwhile, and ends all the same.
        on_piece(Piece::Finished(vec![0.5; 64_000]));
        stream.cancel();
        assert_eq!(said.recv_timeout(SOON), Ok("ended"));
    }

    /// Words that begin at these milliseconds.
    fn said(list: &[(&str, u32)]) -> Recognized {
        let texts: Vec<&str> = list.iter().map(|(text, _)| *text).collect();
        Recognized {
            text: texts.join(" "),
            words: list
                .iter()
                .map(|&(text, start)| Word {
                    text: text.into(),
                    start_ms: start,
                    end_ms: start + 300,
                })
                .collect(),
            truncated: false,
            used_speaker_conditioning: false,
        }
    }

    /// A second of speech, three of quiet and one of speech, which the engine
    /// wrote with a full stop.
    fn broken_in_two() -> (Vec<f32>, Recognized) {
        let samples = [vec![0.3; 16_000], vec![0.0; 3 * 16_000], vec![0.3; 16_000]].concat();
        let words = [
            ("Мы", 100),
            ("хотели.", 500),
            ("Поехать", 4_100),
            ("туда.", 4_500),
        ];
        (samples, said(&words))
    }

    fn heard_again() -> Recognized {
        said(&[
            ("Мы", 100),
            ("хотели", 500),
            ("поехать", 1_600),
            ("туда.", 2_000),
        ])
    }

    #[test]
    fn a_stop_that_a_pause_made_goes_when_the_take_is_over() {
        let (samples, recognized) = broken_in_two();
        let mut pauses = Pauses::default();
        let length = samples.len();
        let (text, words) = settle_pauses(&mut pauses, recognized, &samples, move |stretch, _| {
            assert!(stretch.len() < length - 2 * 16_000);
            Some(heard_again())
        });
        assert_eq!(text, "Мы хотели поехать туда.");
        assert_eq!(words[2].start_ms, 4_100);
        assert!(pauses.has_listened());
    }

    #[test]
    fn nobody_waits_long_for_a_pause() {
        let (samples, recognized) = broken_in_two();
        let (stopped, done) = mpsc::channel();
        let started = std::time::Instant::now();
        let mut pauses = Pauses::default();
        let before = recognized.text.clone();
        let (text, _) = settle_pauses(&mut pauses, recognized, &samples, move |_, watch| {
            while !watch.stop.unwrap().load(Ordering::Relaxed) {
                assert!(started.elapsed() < Duration::from_secs(20));
                std::thread::sleep(Duration::from_millis(2));
            }
            stopped.send(()).unwrap();
            None
        });
        assert_eq!(text, before);
        assert!(started.elapsed() >= PATIENCE);
        done.recv_timeout(SOON.saturating_sub(started.elapsed()))
            .unwrap();
        // The engine heard something else since, whatever became of it.
        assert!(pauses.has_listened());
    }

    #[test]
    fn an_uninterruptible_final_pause_cannot_hold_up_the_words() {
        let (samples, recognized) = broken_in_two();
        let before = recognized.text.clone();
        let mut pauses = Pauses::default();
        let (begins, begun) = mpsc::channel();
        let started = Instant::now();
        let (text, _) = settle_pauses(&mut pauses, recognized, &samples, move |_, _| {
            begins.send(()).unwrap();
            std::thread::sleep(Duration::from_secs(2));
            Some(heard_again())
        });
        begun.try_recv().unwrap();
        assert!(started.elapsed() < TWO_WAITS, "{:?}", started.elapsed());
        assert_eq!(text, before);
        assert!(pauses.has_listened());
    }

    #[test]
    fn key_up_allows_a_pause_in_progress_to_answer_once() {
        let (samples, recognized) = broken_in_two();
        let (begins, begun) = mpsc::channel();
        let (release, released) = mpsc::channel();
        let (stream, mut sink) = StreamedTake::start(16_000, unseen(), move |_, what, watch| {
            if what == ListenFor::Whole {
                return heard(broken_in_two().1);
            }
            begins.send(()).unwrap();
            released.recv_timeout(SOON).unwrap();
            if watch.stop.unwrap().load(Ordering::Relaxed) {
                return Err("cancelled".into());
            }
            heard(heard_again())
        });
        sink(Piece::MaybeLast(samples.clone()));
        drop(sink);
        begun.recv_timeout(SOON).unwrap();
        let pauses = stream.pauses();
        stream.key_up();
        release.send(()).unwrap();
        let _ = stream.finish(&samples);
        let pauses = pauses.lock().unwrap();
        let words = timed(&recognized.words);
        assert!(pauses.left(&words, sound(&samples, 16_000)).is_empty());
        assert_eq!(
            pauses.settled(&recognized.text, &words).unwrap().0,
            "Мы хотели поехать туда."
        );
    }

    /// A take of two pieces with a thinking pause in each. The key comes up while
    /// the first pause is heard, or right after that. The second is left for the
    /// end, and gets all the time that the first has not used, whatever else
    /// the words wait for. In milliseconds: when the first pause answers, how
    /// long the queue, the worker and the last words take, and the second pause.
    #[test]
    fn only_the_pauses_use_up_the_wait_for_them() {
        let head = [vec![0.3; 16_000], vec![0.0; 32_000], vec![0.3; 14 * 16_000]].concat();
        let tail = [vec![0.3; 16_000], vec![0.0; 32_000], vec![0.3; 4 * 16_000]].concat();
        let take = [head.clone(), tail.clone()].concat();
        let words = |end| {
            said(&[
                ("Мы", 100),
                ("хотели.", 500),
                ("Поехать", 3_100),
                (end, 4_000),
            ])
        };
        let (one, both) = (
            "Мы хотели поехать туда. Мы хотели. Поехать домой.",
            "Мы хотели поехать туда. Мы хотели поехать домой.",
        );
        for (first, queue, worker, last_words, second, text) in [
            (None, 0, 480, 0, 100, both),
            (Some(70), 0, 0, 0, 100, both),
            (Some(70), 0, 0, 480, 100, both),
            (Some(70), 0, 480, 0, 100, both),
            (Some(70), 480, 0, 0, 100, both),
            // Together they take longer than the one wait.
            (Some(200), 0, 480, 0, 300, one),
            (Some(200), 480, 0, 0, 300, one),
        ] {
            let case = format!("{first:?} {queue} {worker} {last_words} {second}");
            let ms = Duration::from_millis;
            // A busy machine may lose more than the wait by itself, and that can
            // only spoil a case, never save one: time charged wrongly is longer
            // than the wait in every try.
            let mut tries = 1;
            loop {
                let (begins, begun) = mpsc::channel();
                let (release, released) = mpsc::channel();
                let (stream, mut sink) = StreamedTake::start(16_000, unseen(), move |s, _, _| {
                    heard(match s.len() {
                        272_000 => words("туда."),
                        112_000 => {
                            std::thread::sleep(ms(worker));
                            words("домой.")
                        }
                        _ => {
                            begins.send(()).unwrap();
                            if let Some(first) = first {
                                released.recv_timeout(SOON).unwrap();
                                std::thread::sleep(ms(first));
                            }
                            said(&[("хотели", 500), ("поехать", 1_600)])
                        }
                    })
                });
                sink(Piece::Finished(head.clone()));
                begun.recv_timeout(SOON).unwrap();
                let pauses = stream.pauses();
                if first.is_none() {
                    // The worker holds the lock until the pause has answered.
                    drop(pauses.lock().unwrap());
                }
                let up = Instant::now();
                stream.key_up();
                let is_streamed = last_words == 0;
                if is_streamed {
                    sink(Piece::Finished(tail.clone()));
                }
                drop(sink);
                let _ = release.send(());
                std::thread::sleep(ms(queue));
                let outcome = stream.finish(&take);
                let is_silent = |_| is_streamed;
                let joined = finish_streamed(outcome, &take, 16_000, is_silent, |sound| {
                    assert_eq!(sound.len(), tail.len());
                    std::thread::sleep(ms(last_words));
                    Ok(words("домой."))
                });
                let mut pauses = std::mem::take(&mut *pauses.lock().unwrap());
                let (settled, _) =
                    settle_pauses(&mut pauses, joined.unwrap().unwrap(), &take, move |_, _| {
                        std::thread::sleep(ms(second));
                        Some(said(&[("хотели", 5_500), ("поехать", 6_600)]))
                    });
                // One wait and no more, on top of what is no pause.
                let work = ms(queue + worker + last_words);
                let elapsed = up.elapsed();
                if settled == text && elapsed < work + TWO_WAITS {
                    break;
                }
                assert!(tries < 5, "{case}: {settled:?} after {elapsed:?}");
                tries += 1;
            }
        }
    }

    #[test]
    fn a_timed_out_pause_leaves_the_unread_words_for_the_tail() {
        let (begins, begun) = mpsc::channel();
        let (release, released) = mpsc::channel();
        let (report, stopped) = mpsc::channel();
        let (stream, mut send) = StreamedTake::start(16_000, unseen(), move |s, _, watch| {
            if s.len() == 17 * RATE {
                return heard(said(&[
                    ("Мы", 100),
                    ("хотели.", 500),
                    ("Поехать", 3_100),
                    ("туда.", 4_000),
                ]));
            }
            if s.len() == 7 * RATE {
                return heard(said(&[("Завтра.", 500)]));
            }
            begins.send(()).unwrap();
            let _ = released.recv_timeout(Duration::from_secs(2));
            report
                .send(watch.stop.unwrap().load(Ordering::Relaxed))
                .unwrap();
            heard(heard_again())
        });
        let mut full = vec![0.3; 24 * RATE];
        full[RATE..3 * RATE].fill(0.0);
        send(Piece::Finished(full[..17 * RATE].to_vec()));
        begun.recv_timeout(SOON).unwrap();
        send(Piece::MaybeLast(full[17 * RATE..].to_vec()));
        drop(send);
        let pauses = stream.pauses();
        let start = Instant::now();
        let outcome = stream.finish(&full);
        let result = finish_streamed(
            outcome,
            &full,
            16_000,
            |cut| cut == full.len(),
            |tail| {
                assert_eq!(tail, &full[17 * RATE..]);
                Ok(said(&[("Завтра.", 500)]))
            },
        )
        .unwrap()
        .unwrap();
        let elapsed = start.elapsed();
        let _ = release.send(());
        assert!(elapsed < TWO_WAITS, "{elapsed:?}");
        assert!(stopped.recv_timeout(SOON).unwrap());
        assert_eq!(result.text, "Мы хотели. Поехать туда. Завтра.");
        assert_eq!(result.words[4].start_ms, 17_500);
        assert_eq!(pauses.lock().unwrap().waited, PATIENCE);
    }

    #[test]
    fn finish_keeps_both_pieces_during_an_uninterruptible_pause() {
        let (begins, begun) = mpsc::channel();
        let calls = AtomicUsize::new(0);
        let (stream, mut sink) = StreamedTake::start(16_000, unseen(), move |_, _, _| {
            heard(match calls.fetch_add(1, Ordering::SeqCst) {
                0 => said(&[("Мы", 100), ("долго", 1_000), ("хотели.", 6_500)]),
                1 => said(&[("Поехать", 1_100), ("туда", 2_000), ("летом.", 6_500)]),
                _ => {
                    begins.send(()).unwrap();
                    std::thread::sleep(Duration::from_secs(2));
                    heard_again()
                }
            })
        });
        let first = [vec![0.3; 7 * 16_000], vec![0.0; 16_000]].concat();
        let second = [vec![0.0; 16_000], vec![0.3; 6 * 16_000]].concat();
        let take = [first.clone(), second.clone()].concat();
        sink(Piece::Finished(first));
        sink(Piece::Finished(second));
        drop(sink);
        begun.recv_timeout(SOON).unwrap();
        let pauses = stream.pauses();
        let up = Instant::now();
        let outcome = stream.finish(&take);
        assert!(up.elapsed() < TWO_WAITS, "{:?}", up.elapsed());
        let joined = finish_streamed(outcome, &take, 16_000, |_| true, |_| unreachable!())
            .unwrap()
            .unwrap();
        assert_eq!(joined.text, "Мы долго хотели. Поехать туда летом.");
        let mut pauses = std::mem::take(&mut *pauses.lock().unwrap());
        let (text, _) = settle_pauses(&mut pauses, joined, &take, |_, _| {
            std::thread::sleep(Duration::from_secs(2));
            None
        });
        assert_eq!(text, "Мы долго хотели. Поехать туда летом.");
        assert!(up.elapsed() < TWO_WAITS, "{:?}", up.elapsed());
    }

    #[test]
    fn a_take_without_such_a_pause_is_heard_once() {
        let (samples, _) = broken_in_two();
        let fluent = said(&[("Мы", 100), ("хотели", 500), ("поехать", 4_100)]);
        let mut pauses = Pauses::default();
        let (text, _) = settle_pauses(&mut pauses, fluent, &samples, |_, _| unreachable!());
        assert_eq!(text, "Мы хотели поехать");
        assert!(!pauses.has_listened());
    }

    /// The pause between two pieces is heard while the person still speaks, so
    /// nobody waits for it when the key comes up.
    #[test]
    fn a_pause_at_a_cut_is_heard_before_the_key_comes_up() {
        let calls = Arc::new(AtomicUsize::new(0));
        let counted = Arc::clone(&calls);
        let (stream, mut sink) = StreamedTake::start(16_000, unseen(), move |_, _, _| {
            heard(match counted.fetch_add(1, Ordering::SeqCst) {
                0 => said(&[("Мы", 100), ("долго", 1_000), ("хотели.", 6_500)]),
                1 => said(&[("Поехать", 1_100), ("туда", 2_000), ("летом.", 6_500)]),
                _ => said(&[("хотели", 5_500), ("поехать", 6_600), ("туда", 7_500)]),
            })
        });
        let first = [vec![0.3; 7 * 16_000], vec![0.0; 16_000]].concat();
        let second = [vec![0.0; 16_000], vec![0.3; 6 * 16_000]].concat();
        let take = [first.clone(), second.clone()].concat();
        sink(Piece::Finished(first));
        sink(Piece::Finished(second));
        let waited = std::time::Instant::now();
        while calls.load(Ordering::SeqCst) < 3 {
            assert!(waited.elapsed() < Duration::from_secs(20));
            std::thread::sleep(Duration::from_millis(2));
        }
        drop(sink);
        let pauses = stream.pauses();
        let outcome = stream.finish(&take);
        let joined = finish_streamed(outcome, &take, 16_000, |_| true, |_| unreachable!());
        let mut pauses = std::mem::take(&mut *pauses.lock().unwrap());
        let counted = Arc::clone(&calls);
        let (text, _) = settle_pauses(&mut pauses, joined.unwrap().unwrap(), &take, move |_, _| {
            counted.fetch_add(1, Ordering::SeqCst);
            unreachable!("nothing is left to hear")
        });
        assert_eq!(text, "Мы долго хотели поехать туда летом.");
        assert_eq!(calls.load(Ordering::SeqCst), 3);
    }
}
