//! Bounded concurrent chunk decoder pipeline.
//!
//! Overlaps multi-chunk audio decoding (downmixing, resampling to 16 kHz mono,
//! and levelling) with downstream inference frames while enforcing a strict
//! in-flight bound and preserving original chunk ordering.

use std::collections::{BTreeMap, VecDeque};
use std::fmt;
use std::ops::Range;
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread::JoinHandle;

use crate::prepare::{prepare_for_engine, to_mono, ENGINE_SAMPLE_RATE};
use crate::resample::resample;

/// One raw multi-channel audio chunk to prepare for recognition.
#[derive(Debug, Clone)]
pub struct RawAudioChunk {
    pub index: usize,
    pub range_samples: Range<usize>,
    pub interleaved: Vec<f32>,
    pub sample_rate: u32,
    pub channels: u16,
}

/// One decoded 16 kHz mono engine-ready chunk.
#[derive(Debug, Clone, PartialEq)]
pub struct DecodedChunk {
    pub index: usize,
    pub range_samples: Range<usize>,
    pub samples: Vec<f32>,
    pub sample_rate: u32,
}

/// Configuration for [`ChunkPipeline`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PipelineConfig {
    /// Maximum decoded/in-flight chunks bounded ahead of the consumer.
    pub buffer_capacity: usize,
    /// Number of background decoder workers.
    pub workers: usize,
}

impl Default for PipelineConfig {
    fn default() -> Self {
        Self {
            buffer_capacity: 2,
            workers: 2,
        }
    }
}

/// Errors produced while decoding a chunk in the pipeline.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PipelineError {
    Decode { index: usize, message: String },
    WorkerPanicked,
}

impl fmt::Display for PipelineError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            PipelineError::Decode { index, message } => {
                write!(f, "chunk {index} failed to decode: {message}")
            }
            PipelineError::WorkerPanicked => write!(f, "audio pipeline worker panicked"),
        }
    }
}

impl std::error::Error for PipelineError {}

struct Inner<I, T> {
    pending: VecDeque<(usize, I)>,
    ready: BTreeMap<usize, Result<T, PipelineError>>,
    next_deliver: usize,
    total: usize,
    max_lookahead: usize,
    cancelled: bool,
}

struct Shared<I, T> {
    inner: Mutex<Inner<I, T>>,
    can_dispatch: Condvar,
    item_ready: Condvar,
}

impl<I, T> Shared<I, T> {
    fn lock(&self) -> std::sync::MutexGuard<'_, Inner<I, T>> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Bounded concurrent decoder pipeline yielding chunks in index order.
pub struct ChunkPipeline<T> {
    cancel_fn: Box<dyn FnOnce() + Send>,
    next_fn: Box<dyn FnMut() -> Option<Result<T, PipelineError>> + Send>,
    workers: Vec<JoinHandle<()>>,
    cancelled: bool,
}

impl ChunkPipeline<DecodedChunk> {
    /// Spawn a bounded concurrent pipeline converting raw audio chunks to 16 kHz
    /// mono engine-ready frames.
    pub fn decode_audio_chunks(chunks: Vec<RawAudioChunk>, config: PipelineConfig) -> Self {
        Self::spawn(chunks, config, |_seq, raw| {
            let mono = to_mono(&raw.interleaved, raw.channels);
            let resampled = resample(&mono, raw.sample_rate).map_err(|err| err.to_string())?;
            let prepared = prepare_for_engine(&resampled).into_owned();
            Ok(DecodedChunk {
                index: raw.index,
                range_samples: raw.range_samples,
                samples: prepared,
                sample_rate: ENGINE_SAMPLE_RATE,
            })
        })
    }
}

impl<T: Send + 'static> ChunkPipeline<T> {
    /// Spawn a bounded concurrent pipeline applying `decode` to `items`,
    /// preserving original item order (`0..items.len()`).
    pub fn spawn<I, F>(items: Vec<I>, config: PipelineConfig, decode: F) -> Self
    where
        I: Send + 'static,
        F: Fn(usize, I) -> Result<T, String> + Send + Sync + 'static,
    {
        let total = items.len();
        let worker_count = config.workers.max(1).min(total.max(1));
        // Lookahead bound is at least 1; allows workers to overlap while
        // preventing unbounded memory growth and head-of-line deadlock.
        let max_lookahead = config.buffer_capacity.max(1);
        let pending: VecDeque<(usize, I)> = items.into_iter().enumerate().collect();

        let shared = Arc::new(Shared {
            inner: Mutex::new(Inner {
                pending,
                ready: BTreeMap::new(),
                next_deliver: 0,
                total,
                max_lookahead,
                cancelled: false,
            }),
            can_dispatch: Condvar::new(),
            item_ready: Condvar::new(),
        });

        let decode = Arc::new(decode);
        let mut workers = Vec::with_capacity(if total == 0 { 0 } else { worker_count });

        if total > 0 {
            for worker_id in 0..worker_count {
                let shared = shared.clone();
                let decode = decode.clone();
                let handle = std::thread::Builder::new()
                    .name(format!("audio-decode-{worker_id}"))
                    .spawn(move || loop {
                        let work = {
                            let mut inner = shared.lock();
                            loop {
                                if inner.cancelled {
                                    break None;
                                }
                                let Some(&(next_idx, _)) = inner.pending.front() else {
                                    break None;
                                };
                                if next_idx < inner.next_deliver + inner.max_lookahead {
                                    break inner.pending.pop_front();
                                }
                                inner = shared
                                    .can_dispatch
                                    .wait(inner)
                                    .unwrap_or_else(PoisonError::into_inner);
                            }
                        };
                        let Some((index, item)) = work else {
                            break;
                        };
                        let outcome =
                            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                                decode(index, item)
                            }));
                        let result = match outcome {
                            Ok(Ok(value)) => Ok(value),
                            Ok(Err(message)) => Err(PipelineError::Decode { index, message }),
                            Err(_) => Err(PipelineError::WorkerPanicked),
                        };
                        {
                            let mut inner = shared.lock();
                            if inner.cancelled {
                                break;
                            }
                            inner.ready.insert(index, result);
                        }
                        shared.item_ready.notify_all();
                    })
                    .expect("spawn audio pipeline worker");
                workers.push(handle);
            }
        }

        let shared_for_next = shared.clone();
        let next_fn = Box::new(move || -> Option<Result<T, PipelineError>> {
            let mut inner = shared_for_next.lock();
            if inner.next_deliver >= inner.total {
                return None;
            }
            loop {
                let want = inner.next_deliver;
                if let Some(item) = inner.ready.remove(&want) {
                    inner.next_deliver += 1;
                    drop(inner);
                    shared_for_next.can_dispatch.notify_all();
                    return Some(item);
                }
                if inner.cancelled {
                    return None;
                }
                inner = shared_for_next
                    .item_ready
                    .wait(inner)
                    .unwrap_or_else(PoisonError::into_inner);
            }
        });

        let shared_for_cancel = shared;
        let cancel_fn = Box::new(move || {
            let mut inner = shared_for_cancel.lock();
            inner.cancelled = true;
            inner.pending.clear();
            inner.ready.clear();
            drop(inner);
            shared_for_cancel.can_dispatch.notify_all();
            shared_for_cancel.item_ready.notify_all();
        });

        Self {
            cancel_fn,
            next_fn,
            workers,
            cancelled: false,
        }
    }
}

impl<T> Iterator for ChunkPipeline<T> {
    type Item = Result<T, PipelineError>;

    fn next(&mut self) -> Option<Self::Item> {
        (self.next_fn)()
    }
}

impl<T> Drop for ChunkPipeline<T> {
    fn drop(&mut self) {
        if !self.cancelled {
            self.cancelled = true;
            // Take cancel_fn via replacement no-op so we can invoke FnOnce safely.
            let cancel = std::mem::replace(&mut self.cancel_fn, Box::new(|| {}));
            cancel();
        }
        for handle in self.workers.drain(..) {
            let _ = handle.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use std::time::Duration;

    fn sine_wave(rate: u32, seconds: f32, hz: f32, channels: u16) -> Vec<f32> {
        let frames = (rate as f32 * seconds) as usize;
        let mut out = Vec::with_capacity(frames * usize::from(channels));
        for i in 0..frames {
            let s = (i as f32 / rate as f32 * hz * std::f32::consts::TAU).sin() * 0.25;
            for _ in 0..channels {
                out.push(s);
            }
        }
        out
    }

    #[test]
    fn decodes_multi_chunk_synthetic_audio_in_order_to_16khz_mono() {
        let chunks: Vec<RawAudioChunk> = (0..5)
            .map(|index| {
                let rate = if index % 2 == 0 { 48_000 } else { 16_000 };
                let channels = if index % 2 == 0 { 2 } else { 1 };
                let data = sine_wave(rate, 0.25, 440.0 + index as f32 * 50.0, channels);
                RawAudioChunk {
                    index,
                    range_samples: (index * 4_000)..((index + 1) * 4_000),
                    interleaved: data,
                    sample_rate: rate,
                    channels,
                }
            })
            .collect();

        let pipeline = ChunkPipeline::decode_audio_chunks(
            chunks,
            PipelineConfig {
                buffer_capacity: 2,
                workers: 2,
            },
        );
        let results: Vec<DecodedChunk> = pipeline.map(|r| r.unwrap()).collect();

        assert_eq!(results.len(), 5);
        for (expected_idx, chunk) in results.iter().enumerate() {
            assert_eq!(chunk.index, expected_idx);
            assert_eq!(chunk.sample_rate, crate::ENGINE_SAMPLE_RATE);
            assert!(
                (chunk.samples.len() as isize - 4_000).abs() <= 4,
                "chunk {expected_idx} expected ~4000 samples, got {}",
                chunk.samples.len()
            );
        }
    }

    #[test]
    fn overlaps_decoding_with_consumer_and_preserves_order_under_variable_latency() {
        let decoded_so_far = Arc::new(AtomicUsize::new(0));
        let decoded_clone = decoded_so_far.clone();
        let items: Vec<usize> = (0..6).collect();

        let pipeline = ChunkPipeline::spawn(
            items,
            PipelineConfig {
                buffer_capacity: 2,
                workers: 2,
            },
            move |idx, val| {
                // Reverse latency so later chunks finish before earlier ones.
                let delay_ms = if idx % 2 == 0 { 35 } else { 5 };
                std::thread::sleep(Duration::from_millis(delay_ms));
                decoded_clone.fetch_add(1, Ordering::SeqCst);
                Ok(val * 10)
            },
        );

        let mut received = Vec::new();
        let mut saw_prefetch = false;
        for item in pipeline {
            let val = item.unwrap();
            received.push(val);
            // Simulate inference time while workers decode ahead.
            std::thread::sleep(Duration::from_millis(20));
            if decoded_so_far.load(Ordering::SeqCst) > received.len() {
                saw_prefetch = true;
            }
        }

        assert_eq!(received, vec![0, 10, 20, 30, 40, 50]);
        assert!(
            saw_prefetch,
            "expected background decoder to overlap with consumer inference"
        );
    }

    #[test]
    fn enforces_bounded_in_flight_backpressure() {
        let active = Arc::new(AtomicUsize::new(0));
        let peak = Arc::new(AtomicUsize::new(0));
        let active_c = active.clone();
        let peak_c = peak.clone();

        let pipeline = ChunkPipeline::spawn(
            (0..8usize).collect(),
            PipelineConfig {
                buffer_capacity: 2,
                workers: 4,
            },
            move |_idx, val| {
                let now = active_c.fetch_add(1, Ordering::SeqCst) + 1;
                peak_c.fetch_max(now, Ordering::SeqCst);
                std::thread::sleep(Duration::from_millis(10));
                active_c.fetch_sub(1, Ordering::SeqCst);
                Ok(val)
            },
        );

        let out: Vec<usize> = pipeline.map(|r| r.unwrap()).collect();
        assert_eq!(out, (0..8).collect::<Vec<_>>());
        assert!(
            peak.load(Ordering::SeqCst) <= 2,
            "peak concurrency {} exceeded buffer_capacity 2",
            peak.load(Ordering::SeqCst)
        );
    }

    #[test]
    fn propagates_chunk_error_and_drops_cleanly_without_deadlock() {
        let mut pipeline = ChunkPipeline::spawn(
            vec![0usize, 1, 2, 3, 4],
            PipelineConfig {
                buffer_capacity: 1,
                workers: 2,
            },
            |idx, _| {
                if idx == 2 {
                    Err("bad frame".to_string())
                } else {
                    Ok(idx)
                }
            },
        );

        assert_eq!(pipeline.next().unwrap().unwrap(), 0);
        assert_eq!(pipeline.next().unwrap().unwrap(), 1);
        let err = pipeline.next().unwrap().unwrap_err();
        assert_eq!(
            err,
            PipelineError::Decode {
                index: 2,
                message: "bad frame".to_string(),
            }
        );
        // Dropping early while workers may be blocked on full channel must not deadlock.
        drop(pipeline);
    }

    #[test]
    fn empty_input_returns_none_immediately() {
        let mut pipeline =
            ChunkPipeline::decode_audio_chunks(Vec::new(), PipelineConfig::default());
        assert!(pipeline.next().is_none());
    }
}
