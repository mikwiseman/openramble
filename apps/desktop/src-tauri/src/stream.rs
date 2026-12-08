//! Incremental recognition of pause-bounded segments while a take is still recording.
//!
//! Mirrors `Packages/DictationCore/Sources/DictationCore/StreamedSegmentRecognizer.swift`:
//! - One dedicated worker thread drains finished segments in order, keeping at
//!   most one engine call in flight at a time.
//! - The first error abandons the stream so `Dictation::finish` falls back to
//!   recognizing the entire take whole rather than shipping a partial transcript.
//! - A tail shorter than `minimum_submission` (2 s) folds back with the last
//!   committed segment instead of decoding an unreliable fragment on its own.

use ramble_core::segmenter::{tail_start_after_segments, SegmenterParameters};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::thread::JoinHandle;

/// What a completed segment stream produced.
#[derive(Debug, PartialEq, Eq)]
pub enum StreamOutcome {
    /// Every submitted segment recognized cleanly, in order.
    Recognized {
        texts: Vec<String>,
        sample_counts: Vec<usize>,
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
    worker: Option<JoinHandle<StreamOutcome>>,
}

impl StreamedTake {
    /// Start a background segment consumer fed by the returned non-blocking
    /// callback. Dropping the callback closes the channel and lets `finish`
    /// drain any already-queued segment.
    pub fn start<F>(recognize_segment: F) -> (Self, SegmentSink)
    where
        F: Fn(&[f32]) -> Result<String, String> + Send + 'static,
    {
        let (tx, rx) = mpsc::channel::<Vec<f32>>();
        let cancelled = Arc::new(AtomicBool::new(false));
        let worker_cancelled = Arc::clone(&cancelled);

        let worker = std::thread::Builder::new()
            .name("openramble-stream-asr".into())
            .spawn(move || {
                let mut texts = Vec::new();
                let mut sample_counts = Vec::new();
                while let Ok(segment) = rx.recv() {
                    if worker_cancelled.load(Ordering::Relaxed) {
                        return StreamOutcome::Failed("cancelled".into());
                    }
                    if segment.is_empty() {
                        continue;
                    }
                    let count = segment.len();
                    match recognize_segment(&segment) {
                        Ok(text) => {
                            texts.push(text.trim().to_string());
                            sample_counts.push(count);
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
                    sample_counts,
                }
            })
            .expect("spawn stream worker thread");

        let submit: SegmentSink = Box::new(move |segment: Vec<f32>| {
            let _ = tx.send(segment);
        });

        (
            Self {
                cancelled,
                worker: Some(worker),
            },
            submit,
        )
    }

    /// Abandon any queued segments immediately (e.g., user pressed Escape).
    pub fn cancel(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }

    /// Wait for the worker to finish draining segments already submitted before
    /// the capture stopped. Call only after the capture (and its sender) has
    /// been stopped/dropped.
    pub fn finish(mut self) -> StreamOutcome {
        match self.worker.take() {
            Some(handle) => handle
                .join()
                .unwrap_or_else(|_| StreamOutcome::Failed("stream worker panicked".into())),
            None => StreamOutcome::Recognized {
                texts: Vec::new(),
                sample_counts: Vec::new(),
            },
        }
    }
}

impl Drop for StreamedTake {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }
}

/// Stitch already-recognized segments with the remaining tail at `sample_rate`,
/// merging a short (< 2 s) tail back with the last committed segment.
///
/// Returns `Ok(Some(text))` if at least one streamed segment was used cleanly,
/// `Ok(None)` when no segments were streamed (caller should run whole take),
/// or `Err` when a segment failed (caller should fall back to whole take).
pub fn finish_streamed<F>(
    outcome: StreamOutcome,
    full_samples: &[f32],
    sample_rate: u32,
    recognize_tail: F,
) -> Result<Option<String>, String>
where
    F: FnOnce(&[f32]) -> Result<String, String>,
{
    let (texts, sample_counts) = match outcome {
        StreamOutcome::Recognized {
            texts,
            sample_counts,
        } => (texts, sample_counts),
        StreamOutcome::Failed(err) => return Err(err),
    };

    if texts.is_empty() || texts.len() != sample_counts.len() {
        return Ok(None);
    }

    let min_tail_samples = (SegmenterParameters::default()
        .minimum_submission
        .as_secs_f64()
        * f64::from(sample_rate)) as usize;
    let (kept, tail_start) =
        tail_start_after_segments(full_samples.len(), &sample_counts, min_tail_samples);

    let mut pieces: Vec<String> = texts.into_iter().take(kept).collect();
    let tail = &full_samples[tail_start..];
    if !tail.is_empty() {
        let tail_text = recognize_tail(tail)?;
        pieces.push(tail_text);
    }

    let joined = pieces
        .into_iter()
        .map(|p| p.trim().to_string())
        .filter(|p| !p.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    Ok(Some(joined))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::capture::TakeBuffer;
    use ramble_core::segmenter::SpeechSegmenter;
    use std::sync::Mutex;

    #[test]
    fn streams_pause_bounded_segments_and_decodes_only_tail_at_finish() {
        let rate = 16_000_u32;
        let seen_lengths: Arc<Mutex<Vec<usize>>> = Arc::new(Mutex::new(Vec::new()));
        let worker_lengths = Arc::clone(&seen_lengths);

        let (stream, on_segment) = StreamedTake::start(move |seg| {
            worker_lengths.lock().unwrap().push(seg.len());
            Ok("First sentence.".into())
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
        let text = finish_streamed(outcome, &full, rate, |tail| {
            tail_len = tail.len();
            Ok("Second sentence.".into())
        })
        .expect("streamed take succeeds")
        .expect("streamed segment was used");

        assert_eq!(text, "First sentence. Second sentence.");
        assert_eq!(seen_lengths.lock().unwrap().len(), 1);
        // Tail should be ~4.5 s (well under the full 23 s take).
        assert!(tail_len > 3 * rate as usize && tail_len < 6 * rate as usize);
    }

    #[test]
    fn short_tail_merges_back_with_last_segment() {
        let rate = 16_000_u32;
        let seg1 = 18 * rate as usize;
        let short_tail = rate as usize; // 1.0 s < 2.0 s floor
        let full = vec![0.5_f32; seg1 + short_tail];

        let outcome = StreamOutcome::Recognized {
            texts: vec!["Dropped early copy.".into()],
            sample_counts: vec![seg1],
        };
        let mut tail_len = 0usize;
        let text = finish_streamed(outcome, &full, rate, |tail| {
            tail_len = tail.len();
            Ok("Merged cleanly.".into())
        })
        .expect("ok")
        .expect("used");

        assert_eq!(tail_len, full.len());
        assert_eq!(text, "Merged cleanly.");
    }

    #[test]
    fn failed_segment_signals_fallback_to_whole_take() {
        let (stream, mut on_segment) =
            StreamedTake::start(|_| Err::<String, String>("decode error".into()));
        on_segment(vec![0.5_f32; 32_000]);
        drop(on_segment);

        let outcome = stream.finish();
        let err = finish_streamed(outcome, &[0.5_f32; 64_000], 16_000, |_| {
            panic!("tail must not run after earlier segment failure")
        });
        assert!(err.is_err());
    }
}
