//! Optional readers (`ore_ear` and `ore_scribe`) and their streaming adapter.
//!
//! A stream borrows a single reader exclusively and a reader owns its mapped
//! file. No callback or per-take speaker conditioning outlives the native call.

use super::{
    c_path, owned, ORE_ERR_ABORTED, ORE_ERR_MEMORY, ORE_OK, SPEAKER_DIM, SPEAKER_FDDT_DIM,
};
use crate::{EngineError, SpeakerConditioning};
use std::ffi::{c_char, c_int, c_void, CString};
use std::path::Path;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;
use std::time::Instant;

type Abort = Option<extern "C" fn(*mut c_void) -> c_int>;

/// Priority used when the entry has no explicit weight.
#[derive(Clone, Copy, Debug, Default)]
#[repr(i32)]
pub enum EarVocabularyTier {
    Context = 0,
    #[default]
    User = 1,
    Priority = 2,
}

/// One spelling for the Russian reader. A nonpositive weight uses the
/// tier default. The native reader copies the term during installation.
#[derive(Clone, Copy, Debug)]
pub struct EarVocabularyEntry<'a> {
    pub term: &'a str,
    pub tier: EarVocabularyTier,
    pub weight: f32,
}

#[repr(C)]
struct RawVocabularyEntry {
    term: *const c_char,
    tier: c_int,
    weight: f32,
}

#[repr(C)]
struct RawEarWord {
    text: *const c_char,
    begin: f32,
    end: f32,
    certainty: f32,
}

/// A word copied out before the second reader can be reused.
#[derive(Clone, Debug, PartialEq)]
pub struct EarWord {
    pub text: String,
    pub start: f32,
    pub end: f32,
    pub certainty: f32,
}

#[repr(C)]
struct Config {
    live_threads: c_int,
    finish_threads: c_int,
    silence_ms: c_int,
    min_segment_ms: c_int,
    max_segment_ms: c_int,
    overlap_ms: c_int,
    silence_rms: f32,
}

#[repr(C)]
#[derive(Default)]
struct RawScribeTimings {
    sound_ms: f64,
    encoder_ms: f64,
    words_ms: f64,
    pieces: c_int,
    rounds: c_int,
    graphics: c_int,
}

// Opaque handles in ore_ear.h, ore_scribe.h and ore_second_stream.h.
enum EarModel {}
enum EarSession {}
enum ScribeModel {}
enum ScribeSession {}
enum Stream {}

extern "C" {
    fn ore_ear_model_open(path: *const c_char, error: *mut *const c_char) -> *mut EarModel;
    fn ore_ear_model_close(model: *mut EarModel);
    fn ore_ear_model_read_ahead(model: *const EarModel);
    fn ore_ear_open(model: *const EarModel, threads: c_int) -> *mut EarSession;
    fn ore_ear_close(ear: *mut EarSession);
    fn ore_ear_set_vocabulary_weighted(
        ear: *mut EarSession,
        entries: *const RawVocabularyEntry,
        n: c_int,
    ) -> c_int;
    fn ore_ear_set_abort(ear: *mut EarSession, callback: Abort, user: *mut c_void);
    fn ore_ear_set_active_threads(ear: *mut EarSession, threads: c_int);
    fn ore_ear_run(ear: *mut EarSession, samples: *const f32, count: c_int) -> c_int;
    fn ore_ear_text(ear: *const EarSession) -> *const c_char;
    fn ore_ear_model_has_lock(model: *const EarModel) -> c_int;
    fn ore_ear_model_base_hash(model: *const EarModel, out32: *mut u8) -> c_int;
    fn ore_ear_model_has_addon(model: *const EarModel) -> c_int;
    fn ore_ear_model_load_addon(
        model: *mut EarModel,
        path: *const c_char,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_ear_model_load_addon_memory(
        model: *mut EarModel,
        bytes: *const c_void,
        size: usize,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_ear_set_addon(ear: *mut EarSession, enabled: c_int);
    fn ore_ear_addon_enabled(ear: *const EarSession) -> c_int;
    fn ore_ear_set_speaker_cond(
        ear: *mut EarSession,
        owner: *const f32,
        lock: *const f32,
        steps: c_int,
    ) -> c_int;
    fn ore_ear_word_count(ear: *const EarSession) -> c_int;
    fn ore_ear_word_at(ear: *const EarSession, index: c_int, out: *mut RawEarWord) -> c_int;

    fn ore_scribe_model_open(path: *const c_char, error: *mut *const c_char) -> *mut ScribeModel;
    fn ore_scribe_model_close(model: *mut ScribeModel);
    fn ore_scribe_model_has_lock(model: *const ScribeModel) -> c_int;
    fn ore_scribe_model_lock_dtype(model: *const ScribeModel) -> c_int;
    fn ore_scribe_model_load_lock(
        model: *mut ScribeModel,
        path: *const c_char,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_scribe_model_load_lock_memory(
        model: *mut ScribeModel,
        bytes: *const c_void,
        size: usize,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_scribe_model_base_hash(model: *const ScribeModel, out32: *mut u8) -> c_int;
    fn ore_scribe_model_has_addon(model: *const ScribeModel) -> c_int;
    fn ore_scribe_model_load_addon(
        model: *mut ScribeModel,
        path: *const c_char,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_scribe_model_load_addon_memory(
        model: *mut ScribeModel,
        bytes: *const c_void,
        size: usize,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_scribe_set_addon(s: *mut ScribeSession, enabled: c_int);
    fn ore_scribe_addon_enabled(s: *const ScribeSession) -> c_int;
    fn ore_scribe_model_read_ahead(model: *const ScribeModel);
    fn ore_scribe_model_knows(model: *const ScribeModel, language: *const c_char) -> c_int;
    fn ore_scribe_model_writes_clean(model: *const ScribeModel) -> c_int;
    fn ore_scribe_open(model: *const ScribeModel, threads: c_int) -> *mut ScribeSession;
    fn ore_scribe_close(s: *mut ScribeSession);
    fn ore_scribe_set_speaker_cond(
        s: *mut ScribeSession,
        emb256: *const f32,
        fddt_4x_t: *const f32,
        t: c_int,
    ) -> c_int;
    fn ore_scribe_set_abort(s: *mut ScribeSession, callback: Abort, user: *mut c_void);
    fn ore_scribe_set_active_threads(s: *mut ScribeSession, threads: c_int);
    fn ore_scribe_expect(s: *mut ScribeSession, text: *const c_char);
    fn ore_scribe_set_clean(s: *mut ScribeSession, enabled: c_int);
    fn ore_scribe_must_speak(s: *mut ScribeSession, enabled: c_int);
    fn ore_scribe_run(
        s: *mut ScribeSession,
        samples: *const f32,
        count: c_int,
        lang: *const c_char,
    ) -> c_int;
    fn ore_scribe_run_mel(
        s: *mut ScribeSession,
        mel: *const f32,
        n_mels: c_int,
        n_frames: c_int,
        n_samples: c_int,
        lang: *const c_char,
    ) -> c_int;
    fn ore_scribe_encode_mel(
        s: *mut ScribeSession,
        mel: *const f32,
        n_mels: c_int,
        n_frames: c_int,
        n_samples: c_int,
    ) -> c_int;
    fn ore_scribe_encode(s: *mut ScribeSession, samples: *const f32, n_samples: c_int) -> c_int;
    fn ore_scribe_decode(s: *mut ScribeSession, lang: *const c_char) -> c_int;
    fn ore_scribe_text(s: *const ScribeSession) -> *const c_char;
    fn ore_scribe_hit_limit(s: *const ScribeSession) -> c_int;
    fn ore_scribe_trim(s: *mut ScribeSession);
    fn ore_scribe_last_timings(s: *const ScribeSession, out: *mut RawScribeTimings);

    fn ore_second_stream_default_config(cfg: *mut Config, scribe: c_int);
    fn ore_second_stream_open_ear(ear: *mut EarSession, cfg: *const Config) -> *mut Stream;
    fn ore_second_stream_open_scribe(
        s: *mut ScribeSession,
        lang: *const c_char,
        cfg: *const Config,
    ) -> *mut Stream;
    fn ore_second_stream_close(stream: *mut Stream);
    fn ore_second_stream_push(
        stream: *mut Stream,
        samples: *const f32,
        n: c_int,
        guess: *const c_char,
    ) -> c_int;
    fn ore_second_stream_finish(stream: *mut Stream, guess: *const c_char) -> c_int;
    fn ore_second_stream_text(stream: *const Stream) -> *const c_char;
    fn ore_second_stream_text_end(stream: *const Stream) -> usize;
}

/// Weight format carried by an `"OREARLK1"` Voice Lock sidecar attached to a Scribe model.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScribeLockDtype {
    F32,
    F16,
    Q8_0,
    Q4Q8,
}

impl ScribeLockDtype {
    fn from_raw(raw: c_int) -> Option<Self> {
        match raw {
            0 => Some(Self::F32),
            1 => Some(Self::F16),
            2 => Some(Self::Q8_0),
            3 => Some(Self::Q4Q8),
            _ => None,
        }
    }
}

/// Timings and token counts reported by `ore_scribe_last_timings`.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct ScribeTimings {
    pub sound_ms: f64,
    pub encoder_ms: f64,
    pub words_ms: f64,
    pub pieces: usize,
    pub rounds: usize,
    pub graphics: bool,
}

impl From<RawScribeTimings> for ScribeTimings {
    fn from(raw: RawScribeTimings) -> Self {
        Self {
            sound_ms: raw.sound_ms,
            encoder_ms: raw.encoder_ms,
            words_ms: raw.words_ms,
            pieces: usize::try_from(raw.pieces).unwrap_or(0),
            rounds: usize::try_from(raw.rounds).unwrap_or(0),
            graphics: raw.graphics != 0,
        }
    }
}

/// Per-reading options for [`Scribe::read_with_options`] and [`SecondReader::read_scribe`].
#[derive(Debug, Clone, Copy, Default)]
pub struct ScribeReadOptions<'a> {
    /// When `true` and the model supports clean writing (`writes_clean()`),
    /// omit hesitations/repeats and write punctuated text for a reader.
    pub clean: bool,
    /// When `true` and the first decoding finishes empty, decode once more
    /// forbidding EOS, special tokens, and a lone word-boundary mark as the
    /// first token. Set only when the primary recognizer wrote words.
    pub must_speak: bool,
    /// Optional Voice Lock conditioning for an `.orearlk`-equipped Scribe.
    ///
    /// Pass rows for the exact sound being read. Use the recorded rows to
    /// choose the lesson, then recompute them for a different mix.
    pub speaker_cond: Option<SpeakerConditioning<'a>>,
}

/// A precomputed normalized `[n_mels][n_frames]` mel spectrogram paired with
/// the source clip's sample count (`ore_scribe_encode_mel` / `ore_scribe_run_mel`).
#[derive(Debug, Clone, Copy)]
pub struct ScribeMel<'a> {
    pub data: &'a [f32],
    pub n_mels: usize,
    pub n_frames: usize,
    pub n_samples: usize,
}

/// Output of one Scribe reading, including runaway-repetition detection.
#[derive(Debug, Clone, PartialEq)]
pub struct ScribeReading {
    /// Written text (empty on silence or when runaway repetition was dropped).
    pub text: String,
    /// Timings and piece counts from the reading.
    pub timings: ScribeTimings,
    /// The last decoder pass hit the limit before it could finish.
    /// Word boundaries can finish normally with no visible characters.
    pub runaway: bool,
}

impl ScribeReading {
    /// Returns the reading's text unless it was discarded for runaway repetition.
    pub fn usable_text(&self) -> Option<&str> {
        (!self.runaway).then_some(self.text.as_str())
    }
}

/// One per take. Starting the wait also bounds any live clause still running.
#[derive(Default)]
pub struct SecondWatch {
    stop: AtomicBool,
    end: OnceLock<Instant>,
}

impl SecondWatch {
    /// Arm once. Further calls cannot extend the wait.
    pub fn finish_by(&self, end: Instant) {
        let _ = self.end.set(end);
    }

    pub fn cancel(&self) {
        self.stop.store(true, Ordering::Relaxed);
    }

    pub fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
            || self.end.get().is_some_and(|end| Instant::now() >= *end)
    }
}

extern "C" fn stopped(user: *mut c_void) -> c_int {
    // SAFETY: watched installs a shared reference for this call only.
    let watch = unsafe { &*user.cast::<SecondWatch>() };
    watch.stopped().into()
}

pub struct Ear {
    model: *mut EarModel,
    session: *mut EarSession,
}

/// A mapped `cohere_v2` Scribe model and its single-threaded session.
///
/// Automatically loads a valid `.orearlk` Voice Lock sidecar lying beside the
/// model file when opened, or accepts one later via [`Self::load_lock`] or
/// [`Self::load_lock_bytes`].
pub struct Scribe {
    model: *mut ScribeModel,
    session: *mut ScribeSession,
}

// SAFETY: `ore_scribe` has no thread affinity and every mutating operation
// requires `&mut self`.
unsafe impl Send for Scribe {}

/// A Russian or English reader with its own session and worker pool.
pub enum SecondReader {
    Ear(Ear),
    Scribe(Scribe),
}

// SAFETY: neither native session is thread-affine. All access needs &mut self.
unsafe impl Send for SecondReader {}

impl Drop for Ear {
    fn drop(&mut self) {
        // SAFETY: the session is closed before its model, including on an
        // allocation failure (both close functions accept NULL).
        unsafe {
            ore_ear_close(self.session);
            ore_ear_model_close(self.model);
        }
    }
}

impl Drop for Scribe {
    fn drop(&mut self) {
        // SAFETY: same ownership and NULL contract as Ear.
        unsafe {
            ore_scribe_close(self.session);
            ore_scribe_model_close(self.model);
        }
    }
}

fn load_error(detail: String) -> EngineError {
    EngineError::Load(if detail.is_empty() {
        "cannot open the second recognizer".into()
    } else {
        detail
    })
}

/// Clears transient per-call state on a Scribe session when dropped so speaker
/// conditioning, abort callbacks, expected text, and `must_speak` never leak
/// across takes (while preserving the folded owner cache inside `ore_lock`).
struct ScribeCallGuard {
    session: *mut ScribeSession,
    clear_cond: bool,
    clear_decode_hints: bool,
}

impl Drop for ScribeCallGuard {
    fn drop(&mut self) {
        // SAFETY: `self.session` is exclusively borrowed for the entire guard lifetime.
        unsafe {
            ore_scribe_set_abort(self.session, None, null_mut());
            if self.clear_cond {
                let _ = ore_scribe_set_speaker_cond(self.session, null(), null(), 0);
            }
            if self.clear_decode_hints {
                ore_scribe_expect(self.session, null());
                ore_scribe_must_speak(self.session, 0);
            }
        }
    }
}

impl Scribe {
    /// Opens a `cohere_v2` Scribe model file and creates one reader session.
    /// Probes for a matching `.orearlk` Voice Lock sidecar beside the file;
    /// fails if a sidecar is present yet damaged or belongs to another model.
    pub fn open(path: &Path, threads: usize) -> Result<Self, EngineError> {
        let path = c_path(path).ok_or_else(|| load_error(String::new()))?;
        let threads = c_int::try_from(threads).map_err(|_| load_error(String::new()))?;
        let mut error: *const c_char = null();
        // SAFETY: `path` is NUL-terminated and outlives the call; `error`
        // receives a static message on failure.
        unsafe {
            let model = ore_scribe_model_open(path.as_ptr(), &mut error);
            if model.is_null() {
                return Err(load_error(owned(error)));
            }
            let session = ore_scribe_open(model, threads);
            if session.is_null() {
                ore_scribe_model_close(model);
                return Err(load_error("not enough memory for scribe session".into()));
            }
            Ok(Self { model, session })
        }
    }

    /// Whether an `"OREARLK1"` Voice Lock sidecar is currently attached.
    pub fn has_lock(&self) -> bool {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_scribe_model_has_lock(self.model) != 0 }
    }

    /// The attached Voice Lock sidecar's weight format, or `None` when untaught.
    pub fn lock_dtype(&self) -> Option<ScribeLockDtype> {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        ScribeLockDtype::from_raw(unsafe { ore_scribe_model_lock_dtype(self.model) })
    }

    /// Explicitly attaches an `"OREARLK1"` Voice Lock sidecar from disk, or
    /// detaches any attached sidecar when `path` is `None`.
    pub fn load_lock(&mut self, path: Option<&Path>) -> Result<(), EngineError> {
        let c_lock = match path {
            Some(p) => Some(c_path(p).ok_or_else(|| {
                EngineError::Load("the lock sidecar path cannot be passed".into())
            })?),
            None => None,
        };
        let mut error: *const c_char = null();
        // SAFETY: `&mut self` guarantees no concurrent reader uses `self.model`;
        // `c_lock` outlives the call.
        let status = unsafe {
            ore_scribe_model_load_lock(
                self.model,
                c_lock.as_ref().map_or(null(), |p| p.as_ptr()),
                &mut error,
            )
        };
        if status == ORE_OK {
            Ok(())
        } else {
            // SAFETY: engine writes a static error string or leaves NULL.
            let detail = unsafe { owned(error) };
            Err(EngineError::Load(if detail.is_empty() {
                "cannot load scribe voice lock sidecar".into()
            } else {
                detail
            }))
        }
    }

    /// Explicitly attaches an `"OREARLK1"` Voice Lock sidecar from in-memory
    /// bytes, or detaches any attached sidecar when `bytes` is `None`.
    pub fn load_lock_bytes(&mut self, bytes: Option<&[u8]>) -> Result<(), EngineError> {
        let (ptr, len) = match bytes {
            Some(buf) => (buf.as_ptr().cast(), buf.len()),
            None => (null(), 0),
        };
        let mut error: *const c_char = null();
        // SAFETY: `&mut self` guarantees exclusive model access; the engine
        // copies `bytes` internally during this call.
        let status = unsafe { ore_scribe_model_load_lock_memory(self.model, ptr, len, &mut error) };
        if status == ORE_OK {
            Ok(())
        } else {
            // SAFETY: engine writes a static error string or leaves NULL.
            let detail = unsafe { owned(error) };
            Err(EngineError::Load(if detail.is_empty() {
                "cannot validate scribe voice lock bytes".into()
            } else {
                detail
            }))
        }
    }

    /// Base model `"ORBASEH1"` SHA-256 fingerprint for matching `.orlora` add-ons.
    pub fn base_hash(&self) -> Option<[u8; 32]> {
        let mut out = [0u8; 32];
        // SAFETY: `self.model` is open and `out` is 32 writable bytes.
        let ok = unsafe { ore_scribe_model_base_hash(self.model, out.as_mut_ptr()) != 0 };
        ok.then_some(out)
    }

    /// Whether an `"ORLORA01"` add-on is currently attached to this model.
    pub fn has_addon(&self) -> bool {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_scribe_model_has_addon(self.model) != 0 }
    }

    /// Loads an `"ORLORA01"` add-on from disk, or unloads any attached add-on when `path` is `None`.
    pub fn load_addon(&mut self, path: Option<&Path>) -> Result<(), EngineError> {
        let c_addon = match path {
            Some(p) => Some(
                c_path(p)
                    .ok_or_else(|| EngineError::Load("the add-on path cannot be passed".into()))?,
            ),
            None => None,
        };
        let mut error: *const c_char = null();
        // SAFETY: `&mut self` guarantees exclusive access to `self.model`.
        let status = unsafe {
            ore_scribe_model_load_addon(
                self.model,
                c_addon.as_ref().map_or(null(), |p| p.as_ptr()),
                &mut error,
            )
        };
        if status == ORE_OK {
            Ok(())
        } else {
            // SAFETY: engine writes a static error string or leaves NULL.
            let detail = unsafe { owned(error) };
            Err(EngineError::Load(if detail.is_empty() {
                "cannot load scribe add-on".into()
            } else {
                detail
            }))
        }
    }

    /// Loads an `"ORLORA01"` add-on from memory, or unloads when `bytes` is `None`.
    pub fn load_addon_bytes(&mut self, bytes: Option<&[u8]>) -> Result<(), EngineError> {
        let (ptr, len) = match bytes {
            Some(buf) => (buf.as_ptr().cast(), buf.len()),
            None => (null(), 0),
        };
        let mut error: *const c_char = null();
        // SAFETY: `&mut self` guarantees exclusive access; C copies the bytes.
        let status =
            unsafe { ore_scribe_model_load_addon_memory(self.model, ptr, len, &mut error) };
        if status == ORE_OK {
            Ok(())
        } else {
            // SAFETY: engine writes a static error string or leaves NULL.
            let detail = unsafe { owned(error) };
            Err(EngineError::Load(if detail.is_empty() {
                "cannot validate scribe add-on bytes".into()
            } else {
                detail
            }))
        }
    }

    /// Detaches any loaded `"ORLORA01"` add-on without reloading the base model.
    pub fn unload_addon(&mut self) {
        let _ = self.load_addon(None);
    }

    /// Switches the loaded `"ORLORA01"` add-on on or off for subsequent takes.
    pub fn set_addon_enabled(&mut self, enabled: bool) {
        // SAFETY: `self.session` is exclusively borrowed.
        unsafe { ore_scribe_set_addon(self.session, c_int::from(enabled)) };
    }

    /// Whether the `"ORLORA01"` add-on switch is currently enabled on this session.
    pub fn addon_enabled(&self) -> bool {
        // SAFETY: `self.session` is open for the lifetime of `self`.
        unsafe { ore_scribe_addon_enabled(self.session) != 0 }
    }

    /// Whether the model supports an ISO 639-1 language code such as `"en"`.
    pub fn knows(&self, language: &str) -> bool {
        let Ok(c_lang) = CString::new(language) else {
            return false;
        };
        // SAFETY: `self.model` is open and `c_lang` is NUL-terminated.
        unsafe { ore_scribe_model_knows(self.model, c_lang.as_ptr()) != 0 }
    }

    /// Whether the model carries a clean-for-reader writing style token.
    pub fn writes_clean(&self) -> bool {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_scribe_model_writes_clean(self.model) != 0 }
    }

    /// Switches subsequent readings between verbatim (`false`) and clean
    /// (`true`, omitting hesitations/repeats and adding punctuation).
    pub fn set_clean(&mut self, clean: bool) {
        // SAFETY: `self.session` is exclusively borrowed.
        unsafe { ore_scribe_set_clean(self.session, c_int::from(clean)) };
    }

    /// Touches mapped model (and lock sidecar) pages to page them into RAM.
    pub fn prepare(&mut self) {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_scribe_model_read_ahead(self.model) };
    }

    /// Releases session scratch buffers and the folded owner cache while
    /// keeping the model mapped.
    pub fn trim(&mut self) {
        // SAFETY: `self.session` is exclusively borrowed.
        unsafe { ore_scribe_trim(self.session) };
    }

    /// Returns timings and piece counts from the most recent encode/decode/run.
    pub fn last_timings(&self) -> ScribeTimings {
        let mut raw = RawScribeTimings::default();
        // SAFETY: `self.session` is open and `raw` is a valid out pointer.
        unsafe { ore_scribe_last_timings(self.session, &mut raw) };
        ScribeTimings::from(raw)
    }

    fn apply_conditioning(
        &mut self,
        cond: Option<SpeakerConditioning<'_>>,
    ) -> Result<(), EngineError> {
        let Some(cond) = cond else {
            // SAFETY: clearing conditioning on an exclusively borrowed session.
            let status = unsafe { ore_scribe_set_speaker_cond(self.session, null(), null(), 0) };
            return if status == ORE_OK {
                Ok(())
            } else {
                Err(EngineError::Run(
                    "failed to clear scribe conditioning".into(),
                ))
            };
        };
        if !self.has_lock() {
            // Model has no `.orearlk` sidecar; keep conditioning off just like OreScribeReader.
            let _ = unsafe { ore_scribe_set_speaker_cond(self.session, null(), null(), 0) };
            return Ok(());
        }
        if cond.owner_embedding.len() != SPEAKER_DIM
            || !cond.owner_embedding.iter().all(|v| v.is_finite())
        {
            return Err(EngineError::Run(
                "scribe owner embedding must be 256 finite floats".into(),
            ));
        }
        if cond.fddt_steps == 0 {
            // Passing T == 0 disables Lock conditioning cleanly.
            let status = unsafe { ore_scribe_set_speaker_cond(self.session, null(), null(), 0) };
            return if status == ORE_OK {
                Ok(())
            } else {
                Err(EngineError::Run(
                    "failed to clear scribe conditioning".into(),
                ))
            };
        }
        let Some(fddt) = cond.fddt else {
            return Err(EngineError::Run(
                "scribe FDDT rows missing for nonzero step count".into(),
            ));
        };
        let needed = cond
            .fddt_steps
            .checked_mul(SPEAKER_FDDT_DIM)
            .ok_or_else(|| EngineError::Run("scribe FDDT step overflow".into()))?;
        if fddt.len() < needed || !fddt[..needed].iter().all(|v| v.is_finite()) {
            return Err(EngineError::Run(
                "scribe FDDT rows shorter than steps * 4 or non-finite".into(),
            ));
        }
        let t_c = c_int::try_from(cond.fddt_steps)
            .map_err(|_| EngineError::Run("too many scribe FDDT steps".into()))?;
        // SAFETY: `self.session` is exclusively borrowed; `owner_embedding` has
        // 256 finite floats and `fddt` has at least `t_c * 4` finite floats.
        let status = unsafe {
            ore_scribe_set_speaker_cond(
                self.session,
                cond.owner_embedding.as_ptr(),
                fddt.as_ptr(),
                t_c,
            )
        };
        match status {
            ORE_OK => Ok(()),
            ORE_ERR_MEMORY => Err(EngineError::Run(
                "not enough memory for scribe speaker conditioning".into(),
            )),
            _ => Err(EngineError::Run(
                "failed to configure scribe speaker conditioning".into(),
            )),
        }
    }

    fn map_status(&self, status: c_int, watch: &SecondWatch) -> Result<(), EngineError> {
        match status {
            ORE_ERR_ABORTED => Err(EngineError::Cancelled),
            ORE_OK if watch.stopped() => Err(EngineError::Cancelled),
            ORE_OK => Ok(()),
            ORE_ERR_MEMORY => Err(EngineError::Run("not enough memory".into())),
            _ => Err(EngineError::Run("scribe reading failed".into())),
        }
    }

    fn collect_reading(&self) -> ScribeReading {
        let timings = self.last_timings();
        // SAFETY: `self.session` owns the text buffer until the next call.
        let text = unsafe { owned(ore_scribe_text(self.session)) };
        // SAFETY: the same live session owns the final-pass flag.
        let runaway = unsafe { ore_scribe_hit_limit(self.session) } != 0;
        ScribeReading {
            text,
            timings,
            runaway,
        }
    }

    /// Runs the encoder half (`ore_scribe_encode`) on 16 kHz mono PCM, leaving
    /// encoded frames in the session for a subsequent [`Self::decode`].
    ///
    /// Speaker conditioning is cleared automatically before returning (keeping
    /// the folded owner cache warm).
    pub fn encode(
        &mut self,
        samples: &[f32],
        speaker_cond: Option<SpeakerConditioning<'_>>,
        watch: &SecondWatch,
    ) -> Result<ScribeTimings, EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let n =
            c_int::try_from(samples.len()).map_err(|_| EngineError::Run("clip too long".into()))?;
        self.apply_conditioning(speaker_cond)?;
        let _guard = ScribeCallGuard {
            session: self.session,
            clear_cond: true,
            clear_decode_hints: false,
        };
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        // SAFETY: `self.session` is exclusively borrowed; `samples` and `watch`
        // outlive this call and `_guard` removes the callback and conditioning.
        let status = unsafe {
            ore_scribe_set_active_threads(self.session, 0);
            ore_scribe_set_abort(self.session, Some(stopped), user);
            ore_scribe_encode(self.session, samples.as_ptr(), n)
        };
        drop(_guard);
        self.map_status(status, watch)?;
        Ok(self.last_timings())
    }

    /// Runs the encoder half (`ore_scribe_encode_mel`) on a precomputed
    /// normalized `[n_mels][n_frames]` mel spectrogram.
    pub fn encode_mel(
        &mut self,
        mel: ScribeMel<'_>,
        speaker_cond: Option<SpeakerConditioning<'_>>,
        watch: &SecondWatch,
    ) -> Result<ScribeTimings, EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let needed = mel
            .n_mels
            .checked_mul(mel.n_frames)
            .ok_or_else(|| EngineError::Run("mel dimensions overflow".into()))?;
        if mel.data.len() < needed {
            return Err(EngineError::Run(
                "mel buffer shorter than n_mels * n_frames".into(),
            ));
        }
        let c_mels =
            c_int::try_from(mel.n_mels).map_err(|_| EngineError::Run("too many mels".into()))?;
        let c_frames = c_int::try_from(mel.n_frames)
            .map_err(|_| EngineError::Run("too many mel frames".into()))?;
        let c_samples =
            c_int::try_from(mel.n_samples).map_err(|_| EngineError::Run("clip too long".into()))?;
        self.apply_conditioning(speaker_cond)?;
        let _guard = ScribeCallGuard {
            session: self.session,
            clear_cond: true,
            clear_decode_hints: false,
        };
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        // SAFETY: `mel.data` has at least `n_mels * n_frames` floats; `_guard` clears state.
        let status = unsafe {
            ore_scribe_set_active_threads(self.session, 0);
            ore_scribe_set_abort(self.session, Some(stopped), user);
            ore_scribe_encode_mel(self.session, mel.data.as_ptr(), c_mels, c_frames, c_samples)
        };
        drop(_guard);
        self.map_status(status, watch)?;
        Ok(self.last_timings())
    }

    /// Runs the decoder half (`ore_scribe_decode`) over the frames left by the
    /// most recent [`Self::encode`], [`Self::encode_mel`], or reading.
    pub fn decode(
        &mut self,
        language: Option<&str>,
        first: &str,
        clean: bool,
        must_speak: bool,
        watch: &SecondWatch,
    ) -> Result<ScribeReading, EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let c_lang = language.and_then(|l| CString::new(l).ok());
        let guess = (!first.is_empty())
            .then(|| CString::new(first).ok())
            .flatten();
        let _guard = ScribeCallGuard {
            session: self.session,
            clear_cond: false,
            clear_decode_hints: true,
        };
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        // SAFETY: `c_lang`, `guess`, and `watch` outlive the synchronous call.
        let status = unsafe {
            ore_scribe_set_active_threads(self.session, 0);
            ore_scribe_set_clean(self.session, c_int::from(clean));
            ore_scribe_expect(self.session, guess.as_ref().map_or(null(), |g| g.as_ptr()));
            ore_scribe_must_speak(self.session, c_int::from(must_speak));
            ore_scribe_set_abort(self.session, Some(stopped), user);
            ore_scribe_decode(self.session, c_lang.as_ref().map_or(null(), |l| l.as_ptr()))
        };
        drop(_guard);
        self.map_status(status, watch)?;
        Ok(self.collect_reading())
    }

    /// Opens a pause-segmented live `ore_second_stream` on this Scribe session
    /// so clauses are encoded and decoded at `live_threads` while the person
    /// speaks, leaving only the short tail to burst on `finish_threads` at
    /// key-up.
    pub fn stream(
        &mut self,
        live_threads: usize,
        finish_threads: usize,
        clean: bool,
    ) -> Result<ScribeStream<'_>, EngineError> {
        let mut cfg = std::mem::MaybeUninit::uninit();
        // SAFETY: `self.session` is exclusively borrowed for the lifetime of
        // the returned `ScribeStream`.
        let raw = unsafe {
            ore_second_stream_default_config(cfg.as_mut_ptr(), 1);
            let mut cfg = cfg.assume_init();
            cfg.live_threads = c_int::try_from(live_threads).unwrap_or(1).max(1);
            cfg.finish_threads = c_int::try_from(finish_threads).unwrap_or(0).max(0);
            ore_scribe_set_clean(self.session, c_int::from(clean));
            ore_scribe_expect(self.session, null());
            ore_scribe_must_speak(self.session, 0);
            let _ = ore_scribe_set_speaker_cond(self.session, null(), null(), 0);
            ore_second_stream_open_scribe(self.session, c"en".as_ptr(), &cfg)
        };
        if raw.is_null() {
            return Err(EngineError::Run(
                "could not open live English stream".into(),
            ));
        }
        Ok(ScribeStream {
            scribe: self,
            raw,
            failed: false,
        })
    }

    /// Reads 16 kHz mono PCM with explicit clean style, `must_speak`, and
    /// optional Voice Lock conditioning (plain FDDT rows).
    pub fn read_with_options(
        &mut self,
        samples: &[f32],
        language: Option<&str>,
        first: &str,
        options: ScribeReadOptions<'_>,
        watch: &SecondWatch,
    ) -> Result<ScribeReading, EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let n =
            c_int::try_from(samples.len()).map_err(|_| EngineError::Run("clip too long".into()))?;
        let c_lang = language.and_then(|l| CString::new(l).ok());
        let guess = (!first.is_empty())
            .then(|| CString::new(first).ok())
            .flatten();
        self.apply_conditioning(options.speaker_cond)?;
        let _guard = ScribeCallGuard {
            session: self.session,
            clear_cond: true,
            clear_decode_hints: true,
        };
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        // SAFETY: `samples`, `c_lang`, `guess`, and `watch` outlive the call;
        // `_guard` always clears abort, conditioning, `expect`, and `must_speak`.
        let status = unsafe {
            ore_scribe_set_active_threads(self.session, 0);
            ore_scribe_set_clean(self.session, c_int::from(options.clean));
            ore_scribe_expect(self.session, guess.as_ref().map_or(null(), |g| g.as_ptr()));
            ore_scribe_must_speak(self.session, c_int::from(options.must_speak));
            ore_scribe_set_abort(self.session, Some(stopped), user);
            ore_scribe_run(
                self.session,
                samples.as_ptr(),
                n,
                c_lang.as_ref().map_or(null(), |l| l.as_ptr()),
            )
        };
        drop(_guard);
        self.map_status(status, watch)?;
        Ok(self.collect_reading())
    }

    /// Reads a precomputed `[n_mels][n_frames]` mel spectrogram with full options.
    pub fn read_mel_with_options(
        &mut self,
        mel: ScribeMel<'_>,
        language: Option<&str>,
        first: &str,
        options: ScribeReadOptions<'_>,
        watch: &SecondWatch,
    ) -> Result<ScribeReading, EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let needed = mel
            .n_mels
            .checked_mul(mel.n_frames)
            .ok_or_else(|| EngineError::Run("mel dimensions overflow".into()))?;
        if mel.data.len() < needed {
            return Err(EngineError::Run(
                "mel buffer shorter than n_mels * n_frames".into(),
            ));
        }
        let c_mels =
            c_int::try_from(mel.n_mels).map_err(|_| EngineError::Run("too many mels".into()))?;
        let c_frames = c_int::try_from(mel.n_frames)
            .map_err(|_| EngineError::Run("too many mel frames".into()))?;
        let c_samples =
            c_int::try_from(mel.n_samples).map_err(|_| EngineError::Run("clip too long".into()))?;
        let c_lang = language.and_then(|l| CString::new(l).ok());
        let guess = (!first.is_empty())
            .then(|| CString::new(first).ok())
            .flatten();
        self.apply_conditioning(options.speaker_cond)?;
        let _guard = ScribeCallGuard {
            session: self.session,
            clear_cond: true,
            clear_decode_hints: true,
        };
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        // SAFETY: `mel.data`, `c_lang`, `guess`, and `watch` outlive the call.
        let status = unsafe {
            ore_scribe_set_active_threads(self.session, 0);
            ore_scribe_set_clean(self.session, c_int::from(options.clean));
            ore_scribe_expect(self.session, guess.as_ref().map_or(null(), |g| g.as_ptr()));
            ore_scribe_must_speak(self.session, c_int::from(options.must_speak));
            ore_scribe_set_abort(self.session, Some(stopped), user);
            ore_scribe_run_mel(
                self.session,
                mel.data.as_ptr(),
                c_mels,
                c_frames,
                c_samples,
                c_lang.as_ref().map_or(null(), |l| l.as_ptr()),
            )
        };
        drop(_guard);
        self.map_status(status, watch)?;
        Ok(self.collect_reading())
    }
}

impl SecondReader {
    /// Map a verified Russian model. Zero threads selects the engine default.
    pub fn ear(path: &Path, threads: usize) -> Result<Self, EngineError> {
        let path = c_path(path).ok_or_else(|| load_error(String::new()))?;
        let threads = c_int::try_from(threads).map_err(|_| load_error(String::new()))?;
        let mut error: *const c_char = null();
        // SAFETY: the path lives through open. The handle owns the model
        // until after its session is closed.
        unsafe {
            let model = ore_ear_model_open(path.as_ptr(), &mut error);
            if model.is_null() {
                return Err(load_error(owned(error)));
            }
            let ear = Ear {
                model,
                session: ore_ear_open(model, threads),
            };
            if ear.session.is_null() {
                return Err(load_error("not enough memory for ear session".into()));
            }
            Ok(Self::Ear(ear))
        }
    }

    /// Map a verified Scribe model capable of writing English.
    pub fn scribe(path: &Path, threads: usize) -> Result<Self, EngineError> {
        let scribe = Scribe::open(path, threads)?;
        if !scribe.knows("en") {
            return Err(load_error("scribe model does not know English".into()));
        }
        Ok(Self::Scribe(scribe))
    }

    /// Borrows the underlying [`Scribe`] when this reader is a Scribe.
    pub fn as_scribe(&self) -> Option<&Scribe> {
        match self {
            Self::Scribe(s) => Some(s),
            Self::Ear(_) => None,
        }
    }

    /// Mutably borrows the underlying [`Scribe`] when this reader is a Scribe.
    pub fn as_scribe_mut(&mut self) -> Option<&mut Scribe> {
        match self {
            Self::Scribe(s) => Some(s),
            Self::Ear(_) => None,
        }
    }

    /// Whether this reader is a Scribe with an attached `.orearlk` Voice Lock sidecar.
    pub fn has_lock(&self) -> bool {
        self.as_scribe().is_some_and(Scribe::has_lock)
    }

    /// Whether this reader is a Scribe taught to write clean text for a reader.
    pub fn writes_clean(&self) -> bool {
        self.as_scribe().is_some_and(Scribe::writes_clean)
    }

    /// Attaches or detaches a Voice Lock sidecar when this reader is a Scribe.
    pub fn load_lock(&mut self, path: Option<&Path>) -> Result<(), EngineError> {
        match self {
            Self::Scribe(s) => s.load_lock(path),
            Self::Ear(_) => Err(EngineError::Load(
                "load_lock is only supported on Scribe readers".into(),
            )),
        }
    }

    /// Replace the Russian reader's list between readings. An empty slice
    /// clears it. An error leaves the previous vocabulary intact.
    pub fn set_ear_vocabulary_weighted(
        &mut self,
        entries: &[EarVocabularyEntry<'_>],
    ) -> Result<(), EngineError> {
        let Self::Ear(ear) = self else {
            return Err(EngineError::Run("expected a Russian reader".into()));
        };
        let n = c_int::try_from(entries.len())
            .map_err(|_| EngineError::Run("too many vocabulary entries".into()))?;
        let terms = entries
            .iter()
            .map(|entry| CString::new(entry.term.trim()))
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| EngineError::Run("invalid vocabulary entry".into()))?;
        let raw: Vec<_> = entries
            .iter()
            .zip(&terms)
            .map(|(entry, term)| RawVocabularyEntry {
                term: term.as_ptr(),
                tier: entry.tier as c_int,
                weight: entry.weight,
            })
            .collect();
        let ptr = if raw.is_empty() { null() } else { raw.as_ptr() };
        // SAFETY: the session is exclusively borrowed, and raw and terms
        // outlive this synchronous call. The reader retains no pointers.
        match unsafe { ore_ear_set_vocabulary_weighted(ear.session, ptr, n) } {
            ORE_OK => Ok(()),
            ORE_ERR_MEMORY => Err(EngineError::Run("not enough memory for vocabulary".into())),
            _ => Err(EngineError::Run("cannot set Russian vocabulary".into())),
        }
    }

    /// Touch mapped pages off the capture and delivery threads.
    pub fn prepare(&mut self) {
        // SAFETY: both models are live for the duration of this borrow.
        unsafe {
            match self {
                Self::Ear(e) => ore_ear_model_read_ahead(e.model),
                Self::Scribe(s) => s.prepare(),
            }
        }
    }

    /// Releases session scratch buffers when this reader is a Scribe.
    pub fn trim(&mut self) {
        if let Self::Scribe(s) = self {
            s.trim();
        }
    }

    fn watched(
        &mut self,
        watch: &SecondWatch,
        run: impl FnOnce(&Self) -> c_int,
    ) -> Result<(), EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        // SAFETY: run performs only synchronous C calls. The callback is
        // cleared on every native return before watch can be released.
        let set = |callback, user| unsafe {
            match &*self {
                Self::Ear(e) => ore_ear_set_abort(e.session, callback, user),
                Self::Scribe(s) => ore_scribe_set_abort(s.session, callback, user),
            }
        };
        set(Some(stopped), user);
        let status = run(self);
        set(None, null_mut());
        match status {
            ORE_ERR_ABORTED => Err(EngineError::Cancelled),
            ORE_OK if watch.stopped() => Err(EngineError::Cancelled),
            ORE_OK => Ok(()),
            ORE_ERR_MEMORY => Err(EngineError::Run("not enough memory".into())),
            _ => Err(EngineError::Run("second reading failed".into())),
        }
    }

    /// A locked reading must never silently degrade to a free reading.
    pub fn ear_has_lock(&self) -> bool {
        match self {
            // SAFETY: the model stays open throughout this shared borrow.
            Self::Ear(ear) => unsafe { ore_ear_model_has_lock(ear.model) != 0 },
            Self::Scribe(_) => false,
        }
    }

    /// Base model `"ORBASEH1"` SHA-256 fingerprint for matching `.orlora` add-ons.
    pub fn base_hash(&self) -> Option<[u8; 32]> {
        match self {
            Self::Ear(ear) => {
                let mut out = [0u8; 32];
                // SAFETY: `ear.model` is open and `out` is 32 writable bytes.
                let ok = unsafe { ore_ear_model_base_hash(ear.model, out.as_mut_ptr()) != 0 };
                ok.then_some(out)
            }
            Self::Scribe(s) => s.base_hash(),
        }
    }

    /// Whether an `"ORLORA01"` add-on is currently attached to this reader's model.
    pub fn has_addon(&self) -> bool {
        match self {
            // SAFETY: `ear.model` stays open throughout this shared borrow.
            Self::Ear(ear) => unsafe { ore_ear_model_has_addon(ear.model) != 0 },
            Self::Scribe(s) => s.has_addon(),
        }
    }

    /// Loads an `"ORLORA01"` add-on from disk, or unloads when `path` is `None`.
    pub fn load_addon(&mut self, path: Option<&Path>) -> Result<(), EngineError> {
        match self {
            Self::Scribe(s) => s.load_addon(path),
            Self::Ear(ear) => {
                let c_addon = match path {
                    Some(p) => Some(c_path(p).ok_or_else(|| {
                        EngineError::Load("the add-on path cannot be passed".into())
                    })?),
                    None => None,
                };
                let mut error: *const c_char = null();
                // SAFETY: `&mut self` guarantees exclusive access to `ear.model`.
                let status = unsafe {
                    ore_ear_model_load_addon(
                        ear.model,
                        c_addon.as_ref().map_or(null(), |p| p.as_ptr()),
                        &mut error,
                    )
                };
                if status == ORE_OK {
                    Ok(())
                } else {
                    // SAFETY: engine writes a static error string or leaves NULL.
                    let detail = unsafe { owned(error) };
                    Err(EngineError::Load(if detail.is_empty() {
                        "cannot load ear add-on".into()
                    } else {
                        detail
                    }))
                }
            }
        }
    }

    /// Loads an `"ORLORA01"` add-on from memory, or unloads when `bytes` is `None`.
    pub fn load_addon_bytes(&mut self, bytes: Option<&[u8]>) -> Result<(), EngineError> {
        match self {
            Self::Scribe(s) => s.load_addon_bytes(bytes),
            Self::Ear(ear) => {
                let (ptr, len) = match bytes {
                    Some(buf) => (buf.as_ptr().cast(), buf.len()),
                    None => (null(), 0),
                };
                let mut error: *const c_char = null();
                // SAFETY: `&mut self` guarantees exclusive access; C copies the bytes.
                let status =
                    unsafe { ore_ear_model_load_addon_memory(ear.model, ptr, len, &mut error) };
                if status == ORE_OK {
                    Ok(())
                } else {
                    // SAFETY: engine writes a static error string or leaves NULL.
                    let detail = unsafe { owned(error) };
                    Err(EngineError::Load(if detail.is_empty() {
                        "cannot validate ear add-on bytes".into()
                    } else {
                        detail
                    }))
                }
            }
        }
    }

    /// Detaches any loaded `"ORLORA01"` add-on without reloading the base model.
    pub fn unload_addon(&mut self) {
        let _ = self.load_addon(None);
    }

    /// Switches the loaded `"ORLORA01"` add-on on or off for subsequent takes.
    pub fn set_addon_enabled(&mut self, enabled: bool) {
        match self {
            // SAFETY: `ear.session` is exclusively borrowed.
            Self::Ear(ear) => unsafe { ore_ear_set_addon(ear.session, c_int::from(enabled)) },
            Self::Scribe(s) => s.set_addon_enabled(enabled),
        }
    }

    /// Whether the `"ORLORA01"` add-on switch is currently enabled on this session.
    pub fn addon_enabled(&self) -> bool {
        match self {
            // SAFETY: `ear.session` is open throughout this shared borrow.
            Self::Ear(ear) => unsafe { ore_ear_addon_enabled(ear.session) != 0 },
            Self::Scribe(s) => s.addon_enabled(),
        }
    }

    /// Read one Russian stretch, with marks of this exact sound. The
    /// conditioning is private to this call, including errors and timeouts.
    pub fn read_locked_ear(
        &mut self,
        samples: &[f32],
        owner: &[f32],
        marks: &[f32],
        watch: &SecondWatch,
    ) -> Result<Vec<EarWord>, EngineError> {
        if watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        if !self.ear_has_lock()
            || samples.is_empty()
            || owner.len() != SPEAKER_DIM
            || marks.is_empty()
            || marks.len() % SPEAKER_FDDT_DIM != 0
            || !owner.iter().chain(marks).all(|v| v.is_finite())
        {
            return Err(EngineError::Run(
                "missing or invalid Ear conditioning".into(),
            ));
        }
        let count =
            c_int::try_from(samples.len()).map_err(|_| EngineError::Run("clip too long".into()))?;
        let steps = c_int::try_from(marks.len() / SPEAKER_FDDT_DIM)
            .map_err(|_| EngineError::Run("too many voice marks".into()))?;
        let Self::Ear(ear) = self else { unreachable!() };
        let session = ear.session;
        // SAFETY: the session is exclusively borrowed, both arrays have
        // their checked native lengths and the decoder is synchronous.
        self.watched(watch, |_| unsafe {
            ore_ear_set_active_threads(session, 0);
            let set = ore_ear_set_speaker_cond(session, owner.as_ptr(), marks.as_ptr(), steps);
            let status = if set == ORE_OK {
                ore_ear_run(session, samples.as_ptr(), count)
            } else {
                set
            };
            let reset = ore_ear_set_speaker_cond(session, null(), null(), 0);
            if status == ORE_OK {
                reset
            } else {
                status
            }
        })?;
        // SAFETY: the session owns its word array until the next run. Every
        // index is checked by C before we copy from the resulting pointer.
        let mut words = Vec::new();
        for i in 0..unsafe { ore_ear_word_count(session) } {
            let mut raw = RawEarWord {
                text: null(),
                begin: 0.,
                end: 0.,
                certainty: 0.,
            };
            // SAFETY: raw is live and writable throughout the call.
            if unsafe { ore_ear_word_at(session, i, &mut raw) } == 0
                || raw.text.is_null()
                || !raw.begin.is_finite()
                || !raw.end.is_finite()
                || raw.begin > raw.end
                || !raw.certainty.is_finite()
            {
                return Err(EngineError::Run("invalid Ear word".into()));
            }
            // SAFETY: this NUL-terminated string belongs to the live session.
            let text = unsafe { owned(raw.text) };
            words.push(EarWord {
                text,
                start: raw.begin,
                end: raw.end,
                certainty: raw.certainty,
            });
        }
        Ok(words)
    }

    /// Read a whole 16 kHz mono take verbatim. Scribe uses the first text only as a guess.
    pub fn read(
        &mut self,
        samples: &[f32],
        first: &str,
        watch: &SecondWatch,
    ) -> Result<String, EngineError> {
        if let Self::Scribe(s) = self {
            let reading = s.read_with_options(
                samples,
                Some("en"),
                first,
                ScribeReadOptions {
                    clean: false,
                    must_speak: false,
                    speaker_cond: None,
                },
                watch,
            )?;
            return Ok(reading.text);
        }
        let n =
            c_int::try_from(samples.len()).map_err(|_| EngineError::Run("clip too long".into()))?;
        // SAFETY: samples outlives the call. Restore the whole pool even if
        // the previous take abandoned a throttled stream.
        self.watched(watch, |this| unsafe {
            match this {
                Self::Ear(e) => {
                    ore_ear_set_active_threads(e.session, 0);
                    ore_ear_run(e.session, samples.as_ptr(), n)
                }
                Self::Scribe(_) => unreachable!(),
            }
        })?;
        // SAFETY: the session owns its result until the next call.
        Ok(unsafe {
            owned(match self {
                Self::Ear(e) => ore_ear_text(e.session),
                Self::Scribe(_) => unreachable!(),
            })
        })
    }

    /// Reads English audio through Scribe with clean style, `must_speak`, and
    /// optional Voice Lock conditioning (plain FDDT rows).
    pub fn read_scribe(
        &mut self,
        samples: &[f32],
        first: &str,
        options: ScribeReadOptions<'_>,
        watch: &SecondWatch,
    ) -> Result<ScribeReading, EngineError> {
        match self {
            Self::Scribe(s) => s.read_with_options(samples, Some("en"), first, options, watch),
            Self::Ear(_) => Err(EngineError::Run(
                "read_scribe requires a Scribe reader".into(),
            )),
        }
    }

    /// Follow one take at reduced concurrency, finishing with the full pool.
    pub fn stream(&mut self, live_threads: usize) -> Result<SecondStream<'_>, EngineError> {
        let mut cfg = std::mem::MaybeUninit::uninit();
        // SAFETY: the engine initializes every field, then copies the config.
        // The stream's mutable borrow keeps the session alive and exclusive.
        let raw = unsafe {
            ore_second_stream_default_config(
                cfg.as_mut_ptr(),
                matches!(self, Self::Scribe(_)).into(),
            );
            let mut cfg = cfg.assume_init();
            cfg.live_threads = c_int::try_from(live_threads).unwrap_or(1).max(1);
            cfg.finish_threads = 0;
            match self {
                Self::Ear(e) => ore_second_stream_open_ear(e.session, &cfg),
                Self::Scribe(s) => {
                    ore_scribe_set_clean(s.session, 0);
                    let _ = ore_scribe_set_speaker_cond(s.session, null(), null(), 0);
                    ore_second_stream_open_scribe(s.session, c"en".as_ptr(), &cfg)
                }
            }
        };
        if raw.is_null() {
            return Err(load_error(String::new()));
        }
        Ok(SecondStream {
            reader: self,
            raw,
            failed: false,
        })
    }
}

pub struct SecondStream<'a> {
    reader: &'a mut SecondReader,
    raw: *mut Stream,
    failed: bool,
}

impl SecondStream<'_> {
    /// A failed clause invalidates the entire reading, including its prefix.
    pub fn push(&mut self, samples: &[f32], watch: &SecondWatch) -> Result<(), EngineError> {
        if self.failed {
            return Err(EngineError::Cancelled);
        }
        self.failed = true;
        // Bound native buffer growth and look for pauses in short increments.
        for chunk in samples.chunks(1600) {
            // SAFETY: raw is live and the engine copies the slice during push.
            self.reader.watched(watch, |_| unsafe {
                ore_second_stream_push(self.raw, chunk.as_ptr(), chunk.len() as c_int, null())
            })?;
        }
        self.failed = false;
        Ok(())
    }

    pub fn finish(self, first: &str, watch: &SecondWatch) -> Result<String, EngineError> {
        if self.failed {
            return Err(EngineError::Cancelled);
        }
        let guess = CString::new(first).ok();
        // SAFETY: raw and guess live until the owned text has been copied.
        self.reader.watched(watch, |_| unsafe {
            ore_second_stream_finish(self.raw, guess.as_ref().map_or(null(), |g| g.as_ptr()))
        })?;
        Ok(unsafe { owned(ore_second_stream_text(self.raw)) })
    }
}

impl Drop for SecondStream<'_> {
    fn drop(&mut self) {
        // SAFETY: the stream cannot outlive or alias the borrowed session.
        unsafe { ore_second_stream_close(self.raw) }
    }
}

/// Live pause-segmented `ore_second_stream` backed directly by a [`Scribe`].
///
/// Unlike [`SecondStream`], [`Self::push_until`] aborts any in-flight live
/// clause decode immediately when `yield_now` (key-up) fires—leaving already
/// committed clauses and the uncommitted audio buffer intact—so Voice 5.1's
/// first reading never competes with live background Scribe pushes and
/// [`Self::finish_with_tail`] still bursts only the short unread tail after
/// Voice 5.1 settles.
pub struct ScribeStream<'a> {
    scribe: &'a mut Scribe,
    raw: *mut Stream,
    failed: bool,
}

struct PushAbort<'a> {
    stop: &'a std::sync::atomic::AtomicBool,
    yield_now: &'a std::sync::atomic::AtomicBool,
}

extern "C" fn push_abort_cb(user: *mut c_void) -> c_int {
    // SAFETY: `user` points to a live `PushAbort` for the duration of the
    // synchronous C call; the callback is cleared before returning.
    let flags = unsafe { &*user.cast::<PushAbort<'_>>() };
    c_int::from(
        flags.stop.load(std::sync::atomic::Ordering::Relaxed)
            || flags.yield_now.load(std::sync::atomic::Ordering::Relaxed),
    )
}

impl ScribeStream<'_> {
    /// Strictly monotonic transcript accumulated from clauses committed so far.
    pub fn text(&self) -> String {
        // SAFETY: `self.raw` is live until `Drop`.
        unsafe { owned(ore_second_stream_text(self.raw)) }
    }

    /// Exclusive 16 kHz endpoint of the audio that contributed the last text.
    pub fn text_end(&self) -> usize {
        // SAFETY: this stream is live and borrowed for the entire query.
        unsafe { ore_second_stream_text_end(self.raw) }
    }

    /// Pushes 16 kHz mono PCM in 100 ms (`1600`-sample) increments, returning
    /// the number of samples accepted before either finishing `samples` or
    /// yielding cleanly on `yield_now` (key-up). An in-flight live segment
    /// aborts promptly on `yield_now` without discarding committed clauses or
    /// buffered tail samples. Only `stop` (cancellation) or an engine error
    /// invalidates the stream.
    pub fn push_until(
        &mut self,
        samples: &[f32],
        stop: &std::sync::atomic::AtomicBool,
        yield_now: &std::sync::atomic::AtomicBool,
    ) -> Result<usize, EngineError> {
        use std::sync::atomic::Ordering;
        if self.failed || stop.load(Ordering::Relaxed) {
            return Err(EngineError::Cancelled);
        }
        let mut accepted = 0usize;
        let abort = PushAbort { stop, yield_now };
        let user = std::ptr::from_ref(&abort).cast_mut().cast();
        for chunk in samples.chunks(1600) {
            if stop.load(Ordering::Relaxed) {
                self.failed = true;
                return Err(EngineError::Cancelled);
            }
            if yield_now.load(Ordering::Relaxed) {
                return Ok(accepted);
            }
            self.failed = true;
            // SAFETY: `self.raw` and `self.scribe.session` are exclusively
            // borrowed; abort callback is cleared before returning.
            let status = unsafe {
                ore_scribe_set_abort(self.scribe.session, Some(push_abort_cb), user);
                let st =
                    ore_second_stream_push(self.raw, chunk.as_ptr(), chunk.len() as c_int, null());
                ore_scribe_set_abort(self.scribe.session, None, null_mut());
                st
            };
            match status {
                ORE_OK if !stop.load(Ordering::Relaxed) => {
                    self.failed = false;
                    accepted += chunk.len();
                }
                ORE_ERR_ABORTED
                    if !stop.load(Ordering::Relaxed) && yield_now.load(Ordering::Relaxed) =>
                {
                    // `ore_second_stream_push` copied `chunk` into its audio
                    // buffer before calling `run_segment`, and aborted before
                    // shifting or committing. Keep the stream live so
                    // `finish_with_tail` bursts the buffered tail after Voice 5.1.
                    self.failed = false;
                    accepted += chunk.len();
                    return Ok(accepted);
                }
                ORE_OK | ORE_ERR_ABORTED => return Err(EngineError::Cancelled),
                ORE_ERR_MEMORY => return Err(EngineError::Run("not enough memory".into())),
                _ => return Err(EngineError::Run("live English stream failed".into())),
            }
        }
        Ok(accepted)
    }

    /// Pushes any remaining unread tail after key-up and flushes the stream at
    /// `finish_threads` using `tail_guess` for speculative decoding.
    pub fn finish_with_tail(
        self,
        tail: &[f32],
        tail_guess: &str,
        watch: &SecondWatch,
    ) -> Result<String, EngineError> {
        self.finish_with_endpoint(tail, tail_guess, watch)
            .map(|(text, _)| text)
    }

    /// As above, keeping the real endpoint even if the final burst is blank.
    pub fn finish_with_endpoint(
        mut self,
        tail: &[f32],
        tail_guess: &str,
        watch: &SecondWatch,
    ) -> Result<(String, usize), EngineError> {
        if self.failed || watch.stopped() {
            return Err(EngineError::Cancelled);
        }
        let user = std::ptr::from_ref(watch).cast_mut().cast();
        for chunk in tail.chunks(1600) {
            if watch.stopped() {
                self.failed = true;
                return Err(EngineError::Cancelled);
            }
            self.failed = true;
            // SAFETY: `self.raw` is exclusively owned; abort cleared before returning.
            let status = unsafe {
                ore_scribe_set_abort(self.scribe.session, Some(stopped), user);
                let st =
                    ore_second_stream_push(self.raw, chunk.as_ptr(), chunk.len() as c_int, null());
                ore_scribe_set_abort(self.scribe.session, None, null_mut());
                st
            };
            self.scribe.map_status(status, watch)?;
            self.failed = false;
        }
        let guess = (!tail_guess.is_empty())
            .then(|| CString::new(tail_guess).ok())
            .flatten();
        // SAFETY: `self.raw` and `guess` live through the synchronous call;
        // abort and `expect` are cleared before returning.
        let status = unsafe {
            ore_scribe_set_abort(self.scribe.session, Some(stopped), user);
            let st =
                ore_second_stream_finish(self.raw, guess.as_ref().map_or(null(), |g| g.as_ptr()));
            ore_scribe_set_abort(self.scribe.session, None, null_mut());
            ore_scribe_expect(self.scribe.session, null());
            ore_scribe_set_active_threads(self.scribe.session, 0);
            st
        };
        self.scribe.map_status(status, watch)?;
        // SAFETY: `self.raw` owns the NUL-terminated text until `Drop`.
        Ok((self.text(), self.text_end()))
    }
}

impl Drop for ScribeStream<'_> {
    fn drop(&mut self) {
        // SAFETY: `self.raw` cannot outlive `self.scribe`; restore session state.
        unsafe {
            ore_scribe_set_abort(self.scribe.session, None, null_mut());
            ore_scribe_expect(self.scribe.session, null());
            ore_scribe_set_active_threads(self.scribe.session, 0);
            ore_second_stream_close(self.raw);
        }
    }
}
