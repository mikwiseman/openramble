//! Safe wrapper for `engine/include/ore_cleaner.h` (WeSep BSRNN target-speaker
//! voice cleaner + ECAPA-TDNN owner voice encoder).
//!
//! A loaded [`VoiceCleaner`] is immutable and safe to share across concurrent
//! takes via [`Clone`]. Each [`VoiceCleanerTake`] is single-threaded (`Send`,
//! not `Sync`), cleans streaming speech in pieces, and always releases its C
//! take handle through `ore_cleaner_forget` on finish or drop.

use super::{c_path, ORE_ERR_ABORTED, ORE_ERR_MEMORY, ORE_OK};
use crate::EngineError;
use std::ffi::{c_char, c_int, c_void};
use std::path::Path;
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// Dimension of the ECAPA-TDNN owner voice vector produced by [`VoiceCleaner::owner`].
pub const CLEANER_OWNER_DIM: usize = 192;
/// Sample rate expected by the cleaner (16 kHz mono float PCM in `[-1, 1]`).
pub const CLEANER_SAMPLE_RATE: usize = 16_000;
/// Shortest clip the cleaner will clean (`512` samples = 32 ms).
pub const CLEANER_MIN_SAMPLES: usize = 512;
/// Shortest owner speech sample accepted by [`VoiceCleaner::owner`] (`0.5 s`).
pub const CLEANER_MIN_OWNER: usize = 8_000;
/// Maximum owner speech sample used by [`VoiceCleaner::owner`] (`10.0 s`).
pub const CLEANER_MAX_OWNER: usize = 160_000;

type Abort = Option<extern "C" fn(*mut c_void) -> c_int>;

enum OreCleaner {}
enum OreCleanerTake {}

#[cfg(test)]
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub(crate) struct CleanerTestShape {
    pub bands: c_int,
    pub width_dim: c_int,
    pub hidden: c_int,
    pub layers: c_int,
    pub mask: c_int,
    pub owner_dim: c_int,
    pub wide: c_int,
    pub squeeze: c_int,
}

extern "C" {
    fn ore_cleaner_open(path: *const c_char) -> *mut OreCleaner;
    fn ore_cleaner_close(cleaner: *mut OreCleaner);
    fn ore_cleaner_owner(
        cleaner: *const OreCleaner,
        sample: *const f32,
        n_samples: c_int,
        out_owner: *mut f32,
    ) -> c_int;
    fn ore_cleaner_run(
        cleaner: *const OreCleaner,
        sound: *const f32,
        n_samples: c_int,
        owner: *const f32,
        out: *mut f32,
        threads: c_int,
    ) -> c_int;
    fn ore_cleaner_begin(
        cleaner: *const OreCleaner,
        owner: *const f32,
        piece_seconds: f32,
        after_seconds: f32,
        threads: c_int,
    ) -> *mut OreCleanerTake;
    fn ore_cleaner_hear(take: *mut OreCleanerTake, sound: *const f32, n_samples: c_int) -> c_int;
    fn ore_cleaner_finish(take: *mut OreCleanerTake, out: *mut f32) -> c_int;
    fn ore_cleaner_forget(take: *mut OreCleanerTake);
    fn ore_cleaner_heard(take: *const OreCleanerTake) -> c_int;
    fn ore_cleaner_so_far(
        take: *const OreCleanerTake,
        from: c_int,
        out: *mut f32,
        n_samples: c_int,
    ) -> c_int;
    fn ore_cleaner_set_abort(take: *mut OreCleanerTake, callback: Abort, user: *mut c_void);

    #[cfg(test)]
    fn ore_cleaner_test_open(
        path: *const c_char,
        shape: *const CleanerTestShape,
    ) -> *mut OreCleaner;
}

extern "C" fn stop_flag(user: *mut c_void) -> c_int {
    // SAFETY: `AbortGuard` borrows the `AtomicBool` only for the duration of
    // the synchronous C call and clears the callback before dropping.
    let flag = unsafe { &*user.cast::<AtomicBool>() };
    c_int::from(flag.load(Ordering::Relaxed))
}

struct AbortGuard {
    take: *mut OreCleanerTake,
}

impl AbortGuard {
    fn install(take: *mut OreCleanerTake, stop: Option<&AtomicBool>) -> Self {
        if let Some(flag) = stop {
            let user = std::ptr::from_ref(flag).cast_mut().cast();
            // SAFETY: `take` is exclusively borrowed and `AbortGuard::drop`
            // removes this callback before `flag` can go out of scope.
            unsafe { ore_cleaner_set_abort(take, Some(stop_flag), user) };
        }
        Self { take }
    }
}

impl Drop for AbortGuard {
    fn drop(&mut self) {
        // SAFETY: `self.take` is live for the entire guard lifetime.
        unsafe { ore_cleaner_set_abort(self.take, None, null_mut()) };
    }
}

struct RawCleaner {
    raw: *mut OreCleaner,
}

// SAFETY: `ore_cleaner.h` guarantees that an opened `ore_cleaner` is immutable
// and may be shared across concurrent takes.
unsafe impl Send for RawCleaner {}
unsafe impl Sync for RawCleaner {}

impl Drop for RawCleaner {
    fn drop(&mut self) {
        // SAFETY: opened once and closed once after all `Arc` clones drop.
        unsafe { ore_cleaner_close(self.raw) };
    }
}

/// A loaded WeSep voice cleaner (`CLEANER1` 32-bit or `CLEANER8` 8-bit file).
///
/// Immutable after opening; cheap to [`Clone`] and safe to share across
/// concurrent streaming takes.
#[derive(Clone)]
pub struct VoiceCleaner {
    inner: Arc<RawCleaner>,
}

impl VoiceCleaner {
    /// Opens a `CLEANER1` or `CLEANER8` weights file from disk.
    pub fn open(path: &Path) -> Result<Self, EngineError> {
        let c_path = c_path(path)
            .ok_or_else(|| EngineError::Load("the voice cleaner path cannot be passed".into()))?;
        // SAFETY: `c_path` is NUL-terminated and outlives the call.
        let raw = unsafe { ore_cleaner_open(c_path.as_ptr()) };
        if raw.is_null() {
            return Err(EngineError::Load(
                "the voice cleaner file could not be opened".into(),
            ));
        }
        Ok(Self {
            inner: Arc::new(RawCleaner { raw }),
        })
    }

    #[cfg(test)]
    pub(crate) fn open_with_shape(
        path: &Path,
        shape: &CleanerTestShape,
    ) -> Result<Self, EngineError> {
        let c_path = c_path(path)
            .ok_or_else(|| EngineError::Load("the voice cleaner path cannot be passed".into()))?;
        // SAFETY: `c_path` and `shape` are valid for the synchronous open call.
        let raw = unsafe { ore_cleaner_test_open(c_path.as_ptr(), shape) };
        if raw.is_null() {
            return Err(EngineError::Load(
                "the synthetic voice cleaner file could not be opened".into(),
            ));
        }
        Ok(Self {
            inner: Arc::new(RawCleaner { raw }),
        })
    }

    /// Extracts the 192-float owner voice vector from up to 10 seconds
    /// (`CLEANER_MAX_OWNER`) of 16 kHz mono speech (`samples.len() >= CLEANER_MIN_OWNER`).
    pub fn owner(&self, samples: &[f32]) -> Result<Vec<f32>, EngineError> {
        if samples.len() < CLEANER_MIN_OWNER {
            return Err(EngineError::Run(
                "owner sample shorter than 0.5 s minimum".into(),
            ));
        }
        let used = &samples[..samples.len().min(CLEANER_MAX_OWNER)];
        if !used.iter().all(|v| v.is_finite()) {
            return Err(EngineError::Run(
                "owner sample contains non-finite audio".into(),
            ));
        }
        let n = c_int::try_from(used.len())
            .map_err(|_| EngineError::Run("owner sample too long".into()))?;
        let mut out = vec![0.0_f32; CLEANER_OWNER_DIM];
        // SAFETY: `self.inner.raw` is immutable and open; `used` and `out` are
        // valid for their lengths during the call.
        let status =
            unsafe { ore_cleaner_owner(self.inner.raw, used.as_ptr(), n, out.as_mut_ptr()) };
        match status {
            ORE_OK if out.iter().all(|v| v.is_finite()) => Ok(out),
            ORE_ERR_MEMORY => Err(EngineError::Run("not enough memory for owner voice".into())),
            _ => Err(EngineError::Run(
                "could not extract cleaner owner voice".into(),
            )),
        }
    }

    /// Cleans one whole 16 kHz mono clip (`sound.len() >= CLEANER_MIN_SAMPLES`).
    /// `threads` is clamped by the engine to `1..=16`.
    pub fn run(
        &self,
        sound: &[f32],
        owner: &[f32],
        threads: usize,
    ) -> Result<Vec<f32>, EngineError> {
        validate_owner(owner)?;
        if sound.len() < CLEANER_MIN_SAMPLES {
            return Err(EngineError::Run("clip shorter than 512 samples".into()));
        }
        if !sound.iter().all(|v| v.is_finite()) {
            return Err(EngineError::Run("clip contains non-finite samples".into()));
        }
        let n = c_int::try_from(sound.len())
            .map_err(|_| EngineError::Run("clip too long for voice cleaner".into()))?;
        let threads = c_int::try_from(threads.max(1)).unwrap_or(4);
        let mut out = vec![0.0_f32; sound.len()];
        // SAFETY: `self.inner.raw` is immutable and open; `sound`, `owner`, and
        // `out` are valid for their full lengths during the call.
        let status = unsafe {
            ore_cleaner_run(
                self.inner.raw,
                sound.as_ptr(),
                n,
                owner.as_ptr(),
                out.as_mut_ptr(),
                threads,
            )
        };
        match status {
            ORE_OK if out.iter().all(|v| v.is_finite()) => Ok(out),
            ORE_ERR_MEMORY => Err(EngineError::Run("not enough memory to clean clip".into())),
            _ => Err(EngineError::Run("voice cleaning failed".into())),
        }
    }

    /// Begins a streaming take that cleans every `piece_seconds` of speech
    /// while looking `after_seconds` ahead. Pass `piece_seconds == 0.0` to
    /// defer all work until [`VoiceCleanerTake::finish`].
    pub fn begin_take(
        &self,
        owner: &[f32],
        piece_seconds: f32,
        after_seconds: f32,
        threads: usize,
    ) -> Result<VoiceCleanerTake, EngineError> {
        validate_owner(owner)?;
        if !piece_seconds.is_finite()
            || piece_seconds < 0.0
            || !after_seconds.is_finite()
            || after_seconds < 0.0
        {
            return Err(EngineError::Run("invalid cleaner streaming window".into()));
        }
        let threads = c_int::try_from(threads.max(1)).unwrap_or(4);
        // SAFETY: `self.inner.raw` stays alive via `Arc::clone` inside the
        // returned `VoiceCleanerTake`; `owner` has `CLEANER_OWNER_DIM` floats
        // and is copied by `ore_cleaner_begin`.
        let raw = unsafe {
            ore_cleaner_begin(
                self.inner.raw,
                owner.as_ptr(),
                piece_seconds,
                after_seconds,
                threads,
            )
        };
        if raw.is_null() {
            return Err(EngineError::Run(
                "could not start voice cleaner take".into(),
            ));
        }
        Ok(VoiceCleanerTake {
            _cleaner: Arc::clone(&self.inner),
            raw,
        })
    }
}

fn validate_owner(owner: &[f32]) -> Result<(), EngineError> {
    if owner.len() != CLEANER_OWNER_DIM || !owner.iter().all(|v| v.is_finite()) {
        return Err(EngineError::Run(
            "cleaner owner vector must be 192 finite floats".into(),
        ));
    }
    Ok(())
}

/// One in-flight streaming take on a [`VoiceCleaner`].
///
/// Drops cleanly via `ore_cleaner_forget` whether finished or abandoned.
pub struct VoiceCleanerTake {
    _cleaner: Arc<RawCleaner>,
    raw: *mut OreCleanerTake,
}

// SAFETY: `ore_cleaner_take` has no thread affinity and `&mut self` serializes
// every operation on the take.
unsafe impl Send for VoiceCleanerTake {}

impl VoiceCleanerTake {
    /// Feeds 16 kHz mono PCM into the take and cleans any ready pieces.
    pub fn hear(&mut self, sound: &[f32], stop: Option<&AtomicBool>) -> Result<(), EngineError> {
        if stop.is_some_and(|flag| flag.load(Ordering::Relaxed)) {
            return Err(EngineError::Cancelled);
        }
        if sound.is_empty() {
            return Ok(());
        }
        if !sound.iter().all(|v| v.is_finite()) {
            return Err(EngineError::Run(
                "audio chunk contains non-finite samples".into(),
            ));
        }
        let n = c_int::try_from(sound.len())
            .map_err(|_| EngineError::Run("audio chunk too large".into()))?;
        let _guard = AbortGuard::install(self.raw, stop);
        // SAFETY: `self.raw` is exclusively borrowed and `sound` lives for the call.
        let status = unsafe { ore_cleaner_hear(self.raw, sound.as_ptr(), n) };
        drop(_guard);
        match status {
            ORE_OK if stop.is_some_and(|flag| flag.load(Ordering::Relaxed)) => {
                Err(EngineError::Cancelled)
            }
            ORE_OK => Ok(()),
            ORE_ERR_ABORTED => Err(EngineError::Cancelled),
            ORE_ERR_MEMORY => Err(EngineError::Run("not enough memory while cleaning".into())),
            _ => Err(EngineError::Run(
                "voice cleaner could not hear chunk".into(),
            )),
        }
    }

    /// Number of samples fed into this take so far.
    pub fn heard(&self) -> usize {
        // SAFETY: `self.raw` is live until `Drop`.
        usize::try_from(unsafe { ore_cleaner_heard(self.raw) }).unwrap_or(0)
    }

    /// Number of already-cleaned samples available from `from` onward.
    pub fn cleaned_count(&self, from: usize) -> usize {
        let Ok(from_c) = c_int::try_from(from) else {
            return 0;
        };
        // SAFETY: passing NULL output with `c_int::MAX` queries the exact count
        // of cleaned samples available from `from_c` onward.
        usize::try_from(unsafe { ore_cleaner_so_far(self.raw, from_c, null_mut(), c_int::MAX) })
            .unwrap_or(0)
    }

    /// Copies up to `max_samples` already-cleaned samples starting at `from`.
    /// These samples are immutable and identical to what [`Self::finish`] returns.
    pub fn cleaned_so_far(&self, from: usize, max_samples: usize) -> Vec<f32> {
        if max_samples == 0 {
            return Vec::new();
        }
        let available = self.cleaned_count(from).min(max_samples);
        if available == 0 {
            return Vec::new();
        }
        let Ok(from_c) = c_int::try_from(from) else {
            return Vec::new();
        };
        let Ok(n_c) = c_int::try_from(available) else {
            return Vec::new();
        };
        let mut out = vec![0.0_f32; available];
        // SAFETY: `out` has capacity `available` floats and `self.raw` is live.
        let copied = unsafe { ore_cleaner_so_far(self.raw, from_c, out.as_mut_ptr(), n_c) };
        let len = usize::try_from(copied).unwrap_or(0).min(available);
        out.truncate(len);
        out
    }

    /// Finishes the take, returning all cleaned samples (`heard()` floats).
    /// Consumes the take and releases its C buffers on return.
    pub fn finish(self, stop: Option<&AtomicBool>) -> Result<Vec<f32>, EngineError> {
        if stop.is_some_and(|flag| flag.load(Ordering::Relaxed)) {
            return Err(EngineError::Cancelled);
        }
        let total = self.heard();
        if total < CLEANER_MIN_SAMPLES {
            return Err(EngineError::Run("clip shorter than 512 samples".into()));
        }
        let mut out = vec![0.0_f32; total];
        let _guard = AbortGuard::install(self.raw, stop);
        // SAFETY: `out` holds `self.heard()` floats and `self.raw` is exclusively owned.
        let status = unsafe { ore_cleaner_finish(self.raw, out.as_mut_ptr()) };
        drop(_guard);
        match status {
            ORE_OK if stop.is_some_and(|flag| flag.load(Ordering::Relaxed)) => {
                Err(EngineError::Cancelled)
            }
            ORE_OK if out.iter().all(|v| v.is_finite()) => Ok(out),
            ORE_ERR_ABORTED => Err(EngineError::Cancelled),
            ORE_ERR_MEMORY => Err(EngineError::Run(
                "not enough memory to finish cleaning".into(),
            )),
            _ => Err(EngineError::Run("voice cleaning could not finish".into())),
        }
    }
}

impl Drop for VoiceCleanerTake {
    fn drop(&mut self) {
        // SAFETY: opened once by `ore_cleaner_begin`, freed once here while
        // `_cleaner` keeps the parent `ore_cleaner` alive.
        unsafe {
            ore_cleaner_set_abort(self.raw, None, null_mut());
            ore_cleaner_forget(self.raw);
        }
    }
}
