//! Incremental recognition of pause-bounded segments while a take is still recording.
//!
//! Mirrors `Packages/DictationCore/Sources/DictationCore/StreamedSegmentRecognizer.swift`:
//! - One dedicated worker thread drains finished segments in order, keeping at
//!   most one engine call in flight at a time.
//! - The first error abandons the stream so `Dictation::finish` falls back to
//!   recognizing the entire take whole rather than shipping a partial transcript.
//! - A tail shorter than three seconds folds back with the last
//!   committed segment instead of decoding an unreliable fragment on its own.

use crate::adapters::capture::Cuts;
use ramble_core::segmenter::{
    tail_start_after_segments, SegmenterParameters, SpeechSegmenter, DEFAULT_SPEECH_PEAK,
};
use ramble_engine::{Recognized, Watch, Word};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex, MutexGuard, OnceLock};
use std::thread::JoinHandle;
use std::time::Duration;

/// What a completed segment stream produced.
#[derive(Debug, PartialEq, Eq)]
pub enum StreamOutcome {
    /// Every submitted segment recognized cleanly, in order.
    Recognized {
        texts: Vec<String>,
        words: Vec<Vec<Word>>,
        sample_counts: Vec<usize>,
        /// Per-segment record of whether native in-encoder speaker conditioning ran.
        conditioned: Vec<bool>,
    },
    /// At least one segment failed or the take was cancelled; fall back to
    /// whole-take recognition instead of trusting partial output.
    Failed(String),
}

/// Non-blocking callback invoked by capture when a pause-bounded segment is ready.
pub type SegmentSink = Box<dyn FnMut(Vec<f32>) + Send>;

/// Handle held by `Dictation` for the lifetime of an active recording.
pub struct StreamedTake {
    cancelled: Arc<AtomicBool>,
    /// The key is up, and the person waits for the words.
    awaited: Arc<AtomicBool>,
    worker: Option<JoinHandle<StreamOutcome>>,
}

impl StreamedTake {
    /// Start a background segment consumer fed by the returned non-blocking
    /// callback. Dropping the callback closes the channel and lets `finish`
    /// drain any already-queued segment.
    pub fn start<F>(recognize_segment: F) -> (Self, SegmentSink)
    where
        F: Fn(&[f32], Watch<'_>) -> Result<Recognized, String> + Send + 'static,
    {
        let (tx, rx) = mpsc::channel::<Vec<f32>>();
        let cancelled = Arc::new(AtomicBool::new(false));
        let worker_cancelled = Arc::clone(&cancelled);
        let awaited = Arc::new(AtomicBool::new(false));
        let worker_awaited = Arc::clone(&awaited);

        let worker = std::thread::Builder::new()
            .name("openramble-stream-asr".into())
            .spawn(move || {
                let mut texts = Vec::new();
                let mut words = Vec::new();
                let mut sample_counts = Vec::new();
                let mut conditioned = Vec::new();
                while let Ok(segment) = rx.recv() {
                    if worker_cancelled.load(Ordering::Relaxed) {
                        return StreamOutcome::Failed("cancelled".into());
                    }
                    if segment.is_empty() {
                        continue;
                    }
                    let count = segment.len();
                    let watch = Watch {
                        stop: Some(&worker_cancelled),
                        awaited: Some(&worker_awaited),
                    };
                    match recognize_segment(&segment, watch) {
                        Ok(recognized) => {
                            texts.push(recognized.text.trim().to_string());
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
                }
            })
            .expect("spawn stream worker thread");

        let submit: SegmentSink = Box::new(move |segment: Vec<f32>| {
            let _ = tx.send(segment);
        });

        (
            Self {
                cancelled,
                awaited,
                worker: Some(worker),
            },
            submit,
        )
    }

    /// Abandon the segment that is being recognized and any queued ones (e.g.,
    /// user pressed Escape).
    pub fn cancel(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }

    /// Wait for the worker to finish draining segments already submitted before
    /// the capture stopped. Call only after the capture (and its sender) has
    /// been stopped/dropped.
    pub fn finish(mut self) -> StreamOutcome {
        self.awaited.store(true, Ordering::Relaxed);
        match self.worker.take() {
            Some(handle) => handle
                .join()
                .unwrap_or_else(|_| StreamOutcome::Failed("stream worker panicked".into())),
            None => StreamOutcome::Recognized {
                texts: Vec::new(),
                words: Vec::new(),
                sample_counts: Vec::new(),
                conditioned: Vec::new(),
            },
        }
    }
}

impl Drop for StreamedTake {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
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
/// need not be heard twice.
///
/// Returns `Ok(Some(recognized))` if at least one streamed segment was used
/// cleanly, `Ok(None)` when no segments were streamed (caller should run whole
/// take), or `Err` when a segment failed (caller should fall back to whole take).
pub fn finish_streamed<S, F>(
    outcome: StreamOutcome,
    full_samples: &[f32],
    sample_rate: u32,
    is_silent_after: S,
    recognize_tail: F,
) -> Result<Option<Recognized>, String>
where
    S: FnOnce(usize) -> bool,
    F: FnOnce(&[f32]) -> Result<Recognized, String>,
{
    let (texts, segment_words, sample_counts, segment_conditioned) = match outcome {
        StreamOutcome::Recognized {
            texts,
            words,
            sample_counts,
            conditioned,
        } => (texts, words, sample_counts, conditioned),
        StreamOutcome::Failed(err) => return Err(err),
    };

    if texts.is_empty()
        || texts.len() != sample_counts.len()
        || segment_words.len() != sample_counts.len()
    {
        return Ok(None);
    }

    // A 2.76 s ending can decode blank without the previous phrase.
    let min_tail_samples = 3 * sample_rate as usize;
    let (mut kept, mut tail_start) =
        tail_start_after_segments(full_samples.len(), &sample_counts, min_tail_samples);
    if is_silent_after(sample_counts.iter().sum()) {
        (kept, tail_start) = (texts.len(), full_samples.len());
    }
    let mut tail = if tail_start < full_samples.len() {
        Some(recognize_tail(&full_samples[tail_start..])?)
    } else {
        None
    };
    // A blank second pass over the last piece plus a short ending must
    // not erase committed speech. A voice filter can mean silence on purpose.
    if kept + 1 == texts.len()
        && !texts[kept].trim().is_empty()
        && segment_conditioned.get(kept) == Some(&false)
        && tail
            .as_ref()
            .is_some_and(|t| !t.used_speaker_conditioning && t.text.trim().is_empty())
    {
        kept += 1;
        tail = None;
    }

    let mut pieces: Vec<String> = Vec::with_capacity(kept + 1);
    let mut all_words: Vec<Word> = Vec::new();
    let mut all_conditioned = segment_conditioned.len() == sample_counts.len()
        && segment_conditioned.iter().take(kept).all(|&c| c);
    let mut has_any_part = kept > 0;
    let mut offset_samples = 0usize;
    for ((seg_text, seg_words), count) in texts
        .into_iter()
        .zip(segment_words)
        .zip(sample_counts)
        .take(kept)
    {
        let offset_ms = samples_to_ms(offset_samples, sample_rate);
        pieces.push(seg_text);
        all_words.extend(seg_words.into_iter().map(|w| Word {
            text: w.text,
            start_ms: w.start_ms.saturating_add(offset_ms),
            end_ms: w.end_ms.saturating_add(offset_ms),
        }));
        offset_samples = offset_samples.saturating_add(count);
    }

    if let Some(tail_recognized) = tail {
        all_conditioned = if has_any_part {
            all_conditioned && tail_recognized.used_speaker_conditioning
        } else {
            tail_recognized.used_speaker_conditioning
        };
        has_any_part = true;
        let tail_offset_ms = samples_to_ms(tail_start, sample_rate);
        pieces.push(tail_recognized.text);
        all_words.extend(tail_recognized.words.into_iter().map(|w| Word {
            text: w.text,
            start_ms: w.start_ms.saturating_add(tail_offset_ms),
            end_ms: w.end_ms.saturating_add(tail_offset_ms),
        }));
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
        truncated: false,
        used_speaker_conditioning: has_any_part && all_conditioned,
    }))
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
        if !so_far.is_empty() {
            so_far.push(' ');
        }
        so_far.push_str(piece);
        let _ = listener.send(Heard {
            take: self.number,
            text: so_far.clone(),
        });
    }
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
    pub fn sink(&self, rate: u32) -> SegmentSink {
        self.handed_over.store(0, Ordering::SeqCst);
        let (pieces, handed_over) = (self.pieces.clone(), Arc::clone(&self.handed_over));
        Box::new(move |piece| {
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
            ..SegmenterParameters::default()
        };
        ShownPauses {
            segmenter: SpeechSegmenter::with_parameters(parameters, sample_rate),
            loudest: 0.,
        }
    }
}

impl Cuts for ShownPauses {
    fn observe(&mut self, peak: f32, count: usize) -> Option<usize> {
        let seconds = count as f32 / self.segmenter.sample_rate().max(1) as f32;
        self.loudest = peak.max(self.loudest * (-seconds / Self::MEMORY).exp());
        let is_speech = peak >= DEFAULT_SPEECH_PEAK.max(self.loudest * Self::SPEECH);
        self.segmenter
            .observe(if is_speech { peak } else { 0. }, count)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::capture::TakeBuffer;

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

        let (stream, on_segment) = StreamedTake::start(move |seg, _| {
            worker_lengths.lock().unwrap().push(seg.len());
            Ok(fake_recognized("First sentence.", 100, 900))
        });

        let mut buffer = TakeBuffer::with_segmenter(rate, SpeechSegmenter::new(rate), on_segment);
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

        let outcome = stream.finish();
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
        assert_eq!(seen_lengths.lock().unwrap().len(), 1);
        // Tail should be ~4.5 s (well under the full 23 s take).
        assert!(tail_len > 3 * rate as usize && tail_len < 6 * rate as usize);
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
                    cuts.extend(pauses.observe(peak, 160));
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
        let (stream, mut on_segment) =
            StreamedTake::start(|_, _| Err::<Recognized, String>("decode error".into()));
        on_segment(vec![0.5_f32; 32_000]);
        drop(on_segment);

        let outcome = stream.finish();
        let err = finish_streamed(
            outcome,
            &[0.5_f32; 64_000],
            16_000,
            |_| false,
            |_| panic!("tail must not run after earlier segment failure"),
        );
        assert!(err.is_err());
    }
}
