//! The C boundary of the engine in `engine/`, and the only unsafe code in
//! this crate. `build.rs` compiles the engine; this file calls it.
//!
//! The declarations mirror `engine/include/ore.h`. A session's results are
//! copied into owned values before the call that produced them returns,
//! because the engine clears them at the start of the next run.

use crate::{Cut, Watch};
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

pub(crate) mod cleaner;
pub(crate) mod lid;
pub(crate) mod second;

#[repr(C)]
struct RawModel {
    _opaque: [u8; 0],
}

#[repr(C)]
struct RawSession {
    _opaque: [u8; 0],
}

#[repr(C)]
struct RawSpeaker {
    _opaque: [u8; 0],
}

#[repr(C)]
struct RawBpeLm {
    _opaque: [u8; 0],
}

#[repr(C)]
struct RawWord {
    text: *const c_char,
    t0_ms: i64,
    t1_ms: i64,
}

#[repr(C)]
struct RawToken {
    id: i32,
    confidence: f32,
    t0_ms: i64,
    t1_ms: i64,
    text: *const c_char,
}

#[repr(C)]
struct RawTaughtForm {
    text: *const c_char,
    takes_endings: c_int,
}

#[repr(C)]
struct RawSpeakerVoices {
    voiced: c_int,
    one: c_int,
    mixed: c_int,
    mark: [f32; SPEAKER_DIM],
    whole: [f32; SPEAKER_DIM],
}

#[repr(C)]
struct RawSpeedProbe {
    kernels: *const c_char,
    _logical_cpus: c_int,
    threads: c_int,
    cleaner_gops: f64,
    english_gops: f64,
    russian_gops: f64,
    elapsed_ms: f64,
}

/// How often people type a spelling, so that English words in a Russian text
/// come out in the letters people type them in.
static SPELLING: &[u8] =
    include_bytes!("../../../Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin");

const ORE_OK: c_int = 0;
const ORE_ERR_MEMORY: c_int = 2;
const ORE_ERR_ABORTED: c_int = 3;

extern "C" {
    fn ore_version() -> *const c_char;
    fn ore_model_open(path: *const c_char, error: *mut *const c_char) -> *mut RawModel;
    fn ore_model_close(model: *mut RawModel);
    fn ore_model_read_ahead(model: *const RawModel);
    fn ore_model_base_hash(model: *const RawModel, out32: *mut u8) -> c_int;
    fn ore_model_has_addon(model: *const RawModel) -> c_int;
    fn ore_model_load_addon(
        model: *mut RawModel,
        path: *const c_char,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_model_load_addon_memory(
        model: *mut RawModel,
        bytes: *const c_void,
        size: usize,
        error: *mut *const c_char,
    ) -> c_int;
    fn ore_session_open(model: *const RawModel, threads: c_int) -> *mut RawSession;
    fn ore_session_close(session: *mut RawSession);
    fn ore_session_set_addon(session: *mut RawSession, enabled: c_int);
    fn ore_session_addon_enabled(session: *const RawSession) -> c_int;
    fn ore_session_set_vocabulary(
        session: *mut RawSession,
        terms: *const *const c_char,
        n_terms: c_int,
    ) -> c_int;
    fn ore_session_set_taught(
        session: *mut RawSession,
        forms: *const RawTaughtForm,
        n: c_int,
    ) -> c_int;
    fn ore_session_set_cut(session: *mut RawSession, before: c_int, after: c_int);
    fn ore_session_set_languages(
        session: *mut RawSession,
        codes: *const *const c_char,
        n: c_int,
    ) -> c_int;
    fn ore_model_has_speaker_cond(model: *const RawModel) -> c_int;
    fn ore_speaker_use_post_filter(model: *const RawModel, voice_lock_enabled: c_int) -> c_int;
    fn ore_session_set_speaker_cond(
        session: *mut RawSession,
        emb256: *const f32,
        fddt_4x_t: *const f32,
        t: c_int,
    ) -> c_int;
    fn ore_session_set_beam_width(session: *mut RawSession, width: c_int);
    fn ore_session_set_blank_bias(session: *mut RawSession, bias: f32);
    fn ore_session_set_token_reward(session: *mut RawSession, reward: f32);
    fn ore_session_set_marks(session: *mut RawSession, enabled: c_int);
    fn ore_session_set_spelling(
        session: *mut RawSession,
        table: *const c_void,
        size: usize,
    ) -> c_int;
    fn ore_session_set_crossing_out(session: *mut RawSession, enabled: c_int);
    fn ore_session_set_listening_again(session: *mut RawSession, extra_ms: c_int);
    fn ore_session_set_awaited(session: *mut RawSession, awaited: c_int);
    fn ore_bpe_lm_open(path: *const c_char, error: *mut *const c_char) -> *mut RawBpeLm;
    fn ore_bpe_lm_open_bytes(
        bytes: *const u8,
        n_bytes: usize,
        error: *mut *const c_char,
    ) -> *mut RawBpeLm;
    fn ore_bpe_lm_close(lm: *mut RawBpeLm);
    fn ore_session_set_bpe_lm(
        session: *mut RawSession,
        lm: *const RawBpeLm,
        weight: f32,
        token_bonus: f32,
    );
    fn ore_session_set_abort(
        session: *mut RawSession,
        callback: Option<extern "C" fn(*mut c_void) -> c_int>,
        user: *mut c_void,
    );
    fn ore_session_prepare(session: *mut RawSession);
    fn ore_session_set_active_threads(session: *mut RawSession, threads: c_int);
    fn ore_run(session: *mut RawSession, samples: *const f32, n_samples: c_int) -> c_int;
    fn ore_model_has_vad(model: *const RawModel) -> c_int;
    fn ore_model_vad_threshold(model: *const RawModel) -> f32;
    fn ore_model_vad_frame_samples(model: *const RawModel) -> c_int;
    fn ore_session_vad_probs(
        session: *mut RawSession,
        samples: *const f32,
        n_samples: c_int,
        out_probs: *mut f32,
        max_frames: c_int,
        out_n_frames: *mut c_int,
    ) -> c_int;
    fn ore_text(session: *const RawSession) -> *const c_char;
    fn ore_word_count(session: *const RawSession) -> c_int;
    fn ore_token_count(session: *const RawSession) -> c_int;
    fn ore_token_at(session: *const RawSession, index: c_int, out: *mut RawToken) -> c_int;
    fn ore_word_at(session: *const RawSession, index: c_int, out: *mut RawWord) -> c_int;
    fn ore_score_span(
        session: *mut RawSession,
        text: *const c_char,
        t0_ms: i64,
        t1_ms: i64,
        out_score: *mut f32,
    ) -> c_int;
    fn ore_session_kernels(session: *const RawSession) -> *const c_char;
    fn ore_processor_kernels() -> *const c_char;
    fn ore_session_threads(session: *const RawSession) -> c_int;
    fn ore_probe_speed(threads: c_int, target_ms: c_int, out: *mut RawSpeedProbe) -> c_int;

    fn ore_speaker_expected_sha256() -> *const c_char;
    fn ore_speaker_validate_bytes(bytes: *const u8, n_bytes: usize) -> c_int;
    fn ore_speaker_open(
        path: *const c_char,
        threads: c_int,
        error: *mut *const c_char,
    ) -> *mut RawSpeaker;
    fn ore_speaker_open_bytes(
        bytes: *const u8,
        n_bytes: usize,
        threads: c_int,
        error: *mut *const c_char,
    ) -> *mut RawSpeaker;
    fn ore_speaker_close(spk: *mut RawSpeaker);
    fn ore_speaker_kernels(spk: *const RawSpeaker) -> *const c_char;
    fn ore_speaker_threads(spk: *const RawSpeaker) -> c_int;
    fn ore_speaker_embed(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        cmvn_frames: c_int,
        out_embedding: *mut f32,
    ) -> c_int;
    fn ore_speaker_scan(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        owner_embedding: *const f32,
        cmvn_frames: c_int,
        win_steps: c_int,
        out_whole_sim: *mut f32,
        out_curve: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
    ) -> c_int;
    fn ore_speaker_scan_marks(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        protos: *const f32,
        handicaps: *const f32,
        n_protos: c_int,
        cmvn_frames: c_int,
        win_steps: c_int,
        out_whole_sim: *mut f32,
        out_curve: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
        out_best_proto: *mut c_int,
    ) -> c_int;
    fn ore_speaker_build_fddt_watching(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        owner_embedding: *const f32,
        out_fddt: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
        stop: Option<extern "C" fn(*mut c_void) -> c_int>,
        user: *mut c_void,
    ) -> c_int;
    #[cfg(all(
        target_arch = "x86_64",
        any(target_os = "linux", target_os = "windows")
    ))]
    fn ore_helper_speaker_build_fddt_watching(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        owner_embedding: *const f32,
        out_fddt: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
        stop: Option<extern "C" fn(*mut c_void) -> c_int>,
        user: *mut c_void,
    ) -> c_int;
    fn ore_speaker_build_fddt_marks(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        protos: *const f32,
        handicaps: *const f32,
        n_protos: c_int,
        out_fddt: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
        out_best_proto: *mut c_int,
        stop: Option<extern "C" fn(*mut c_void) -> c_int>,
        user: *mut c_void,
    ) -> c_int;
    fn ore_speaker_build_fddt_marks_detail(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        protos: *const f32,
        handicaps: *const f32,
        n_protos: c_int,
        out_fddt: *mut f32,
        out_raw_long: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
        out_best_proto: *mut c_int,
        stop: Option<extern "C" fn(*mut c_void) -> c_int>,
        user: *mut c_void,
    ) -> c_int;
    fn ore_speaker_work_ahead(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        stop: Option<extern "C" fn(*mut c_void) -> c_int>,
        user: *mut c_void,
    ) -> c_int;
    fn ore_speaker_forget(spk: *mut RawSpeaker);
    fn ore_speaker_last_voices(spk: *const RawSpeaker, out: *mut RawSpeakerVoices);
    fn ore_speaker_count_voices(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        out: *mut RawSpeakerVoices,
    ) -> c_int;

    #[cfg(test)]
    fn ore_speaker_test_synthetic_open(threads: c_int) -> *mut RawSpeaker;
    #[cfg(test)]
    fn ore_speaker_sha256(data: *const u8, len: usize, out: *mut u8);
}

/// A word as the engine gives it: untrimmed, with times that may lie outside
/// the clip.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Word {
    pub text: String,
    pub t0_ms: i64,
    pub t1_ms: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Heard {
    pub text: String,
    pub words: Vec<Word>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Failure {
    Aborted,
    Other(&'static str),
}

/// The engine's version, as its header states it.
pub(crate) fn version() -> String {
    // SAFETY: the engine returns a static NUL-terminated string.
    unsafe { owned(ore_version()) }
}

/// The kernel set a session on this processor will use, known without a
/// model.
pub(crate) fn processor_kernels() -> String {
    // SAFETY: the engine returns a static NUL-terminated string.
    unsafe { owned(ore_processor_kernels()) }
}

/// Result of `ore_probe_speed`.
#[derive(Debug, Clone, PartialEq)]
pub struct SpeedProbe {
    pub kernels: String,
    pub logical_cpus: usize,
    pub threads: usize,
    pub cleaner_gops: f64,
    pub english_gops: f64,
    pub russian_gops: f64,
    pub elapsed_ms: u64,
}

/// Runs the one-time ~1-second startup throughput probe without touching disk
/// or loading any model. Uses the processors this process is allowed to run on
/// (`std::thread::available_parallelism`) for both default thread count and
/// `SpeedProbe::logical_cpus`.
pub(crate) fn probe_speed(threads: usize, target_ms: u32) -> Result<SpeedProbe, &'static str> {
    let allowed = allowed_processors();
    let requested = if threads == 0 {
        allowed.min(8)
    } else {
        threads
    };
    let mut raw = RawSpeedProbe {
        kernels: std::ptr::null(),
        _logical_cpus: 0,
        threads: 0,
        cleaner_gops: 0.0,
        english_gops: 0.0,
        russian_gops: 0.0,
        elapsed_ms: 0.0,
    };
    let th = c_int::try_from(requested).unwrap_or(1);
    let ms = c_int::try_from(target_ms).unwrap_or(1000);
    // SAFETY: `raw` is a valid out pointer and `ore_probe_speed` populates it
    // with a static kernel name pointer when returning `ORE_OK`.
    let status = unsafe { ore_probe_speed(th, ms, &mut raw) };
    if status != ORE_OK {
        return Err("the startup speed measurement failed");
    }
    // SAFETY: `raw.kernels` is a static NUL-terminated kernel name string.
    let kernels = unsafe { owned(raw.kernels) };
    Ok(SpeedProbe {
        kernels,
        logical_cpus: allowed,
        threads: usize::try_from(raw.threads).unwrap_or(1),
        cleaner_gops: raw.cleaner_gops,
        english_gops: raw.english_gops,
        russian_gops: raw.russian_gops,
        elapsed_ms: raw.elapsed_ms.max(0.0).round() as u64,
    })
}

fn allowed_processors() -> usize {
    std::thread::available_parallelism().map_or(1, usize::from)
}

/// An immutable, mmap-backed CompactBPELM (`.orlm` v1) language model safe to
/// share across sessions.
pub(crate) struct BpeLm {
    raw: *mut RawBpeLm,
}

// SAFETY: once opened, `ore_bpe_lm` is strictly read-only and has no mutable state.
unsafe impl Send for BpeLm {}
unsafe impl Sync for BpeLm {}

impl BpeLm {
    pub(crate) fn open(path: &Path) -> Result<Self, String> {
        let c_path = c_path(path).ok_or("the LM path cannot be passed to the engine")?;
        let mut error: *const c_char = std::ptr::null();
        // SAFETY: `c_path` is NUL-terminated and outlives the call; `error` receives a static string.
        let raw = unsafe { ore_bpe_lm_open(c_path.as_ptr(), &mut error) };
        if raw.is_null() {
            // SAFETY: engine leaves a static string or NULL on failure.
            let detail = unsafe { owned(error) };
            return Err(if detail.is_empty() {
                "the BPE language model could not be opened".into()
            } else {
                detail
            });
        }
        Ok(Self { raw })
    }

    pub(crate) fn open_bytes(bytes: &[u8]) -> Result<Self, String> {
        let mut error: *const c_char = std::ptr::null();
        // SAFETY: `bytes` is readable for `bytes.len()` during the call and copied internally.
        let raw = unsafe { ore_bpe_lm_open_bytes(bytes.as_ptr(), bytes.len(), &mut error) };
        if raw.is_null() {
            let detail = unsafe { owned(error) };
            return Err(if detail.is_empty() {
                "the BPE language model bytes could not be validated".into()
            } else {
                detail
            });
        }
        Ok(Self { raw })
    }

    fn as_ptr(&self) -> *const RawBpeLm {
        self.raw as *const RawBpeLm
    }
}

impl Drop for BpeLm {
    fn drop(&mut self) {
        // SAFETY: opened once and closed once; sessions hold an Arc clone while attached.
        unsafe { ore_bpe_lm_close(self.raw) };
    }
}

/// What a recognition looks at between its steps.
struct Watched<'a> {
    watch: Watch<'a>,
    session: *mut RawSession,
    /// The engine asks again on its way out, and by then the flag may be down.
    is_over: AtomicBool,
}

/// Whether the recognition is to end now.
extern "C" fn look(watched: *mut c_void) -> c_int {
    // SAFETY: `run` passes a value that outlives the recognition that asks.
    let watched = unsafe { &*watched.cast_const().cast::<Watched<'_>>() };
    let is_set = |flag: Option<&AtomicBool>| flag.is_some_and(|flag| flag.load(Ordering::Relaxed));
    if is_set(watched.watch.awaited) {
        // SAFETY: the session is open, and the engine reads both before each
        // of its steps.
        unsafe {
            ore_session_set_active_threads(watched.session, ALL_THREADS);
            ore_session_set_awaited(watched.session, 1);
        }
    }
    if is_set(watched.watch.stop) {
        watched.is_over.store(true, Ordering::Relaxed);
    }
    c_int::from(watched.is_over.load(Ordering::Relaxed))
}

const ALL_THREADS: c_int = 0;

/// Half of the processors. A processor that computes four numbers at a time
/// needs all it has to keep up with a person who speaks.
fn threads_while_nobody_waits(kernels: &str) -> c_int {
    if !kernels.starts_with("avx") {
        return ALL_THREADS;
    }
    let processors = allowed_processors();
    c_int::try_from(processors.div_ceil(2)).unwrap_or(ALL_THREADS)
}

/// An opened model file. The engine only reads it.
pub(crate) struct Model {
    raw: *mut RawModel,
}

// SAFETY: a model never changes once it is open, and the engine lets any number
// of threads read it.
unsafe impl Send for Model {}
unsafe impl Sync for Model {}

impl Model {
    pub(crate) fn read_ahead(&self) {
        // SAFETY: `self.raw` is open for the lifetime of `self`.
        unsafe { ore_model_read_ahead(self.raw) };
    }

    pub(crate) fn base_hash(&self) -> Option<[u8; 32]> {
        let mut out = [0u8; 32];
        // SAFETY: `self.raw` is open and `out` is 32 writable bytes.
        let ok = unsafe { ore_model_base_hash(self.raw, out.as_mut_ptr()) != 0 };
        ok.then_some(out)
    }

    pub(crate) fn has_addon(&self) -> bool {
        // SAFETY: `self.raw` is open for the lifetime of `self`.
        unsafe { ore_model_has_addon(self.raw) != 0 }
    }
}

impl Drop for Model {
    fn drop(&mut self) {
        // SAFETY: opened once and closed once; a recognizer holds the `Arc`
        // until its session is closed.
        unsafe { ore_model_close(self.raw) };
    }
}

/// One session and a reference to its model.
pub(crate) struct Recognizer {
    model: std::sync::Arc<Model>,
    session: *mut RawSession,
    applied_vocabulary: Vec<String>,
    applied_taught: Vec<(String, bool)>,
    applied_languages: Vec<String>,
    attached_lm: Option<std::sync::Arc<BpeLm>>,
}

// SAFETY: a session is not tied to the thread that opened it. It keeps its
// own worker threads and touches no thread-local state. `&mut self` on `run`
// keeps two threads out of one session at once.
unsafe impl Send for Recognizer {}

impl Recognizer {
    /// Open a model file. `threads` of 0 lets the engine choose: the number
    /// of processors, at most four.
    pub(crate) fn open(path: &Path, threads: usize) -> Result<Self, String> {
        let c_path = c_path(path).ok_or("the model path cannot be passed to the engine")?;
        let mut error: *const c_char = std::ptr::null();
        // SAFETY: `c_path` is NUL-terminated and outlives the call; `error`
        // is a valid place for the engine's static message.
        let model = unsafe { ore_model_open(c_path.as_ptr(), &mut error) };
        if model.is_null() {
            // SAFETY: on failure the engine leaves a static string or NULL.
            let detail = unsafe { owned(error) };
            return Err(if detail.is_empty() {
                "the model file could not be opened".into()
            } else {
                detail
            });
        }
        Self::on_model(std::sync::Arc::new(Model { raw: model }), threads)
    }

    pub(crate) fn on_model(model: std::sync::Arc<Model>, threads: usize) -> Result<Self, String> {
        let threads = c_int::try_from(threads).unwrap_or(0);
        // SAFETY: each session owns a reference to the immutable open model.
        let session = unsafe { ore_session_open(model.raw, threads) };
        if session.is_null() {
            return Err("not enough memory to start the recognizer".into());
        }
        // SAFETY: the session is open, and the table is there as long as the
        // program.
        let known =
            unsafe { ore_session_set_spelling(session, SPELLING.as_ptr().cast(), SPELLING.len()) };
        debug_assert_eq!(known, 1, "spelling.bin is damaged");
        Ok(Recognizer {
            model,
            session,
            applied_vocabulary: Vec::new(),
            applied_taught: Vec::new(),
            applied_languages: Vec::new(),
            attached_lm: None,
        })
    }

    /// The model, for whoever must not wait for a recognition to end.
    pub(crate) fn model(&self) -> std::sync::Arc<Model> {
        std::sync::Arc::clone(&self.model)
    }

    /// Build what the engine keeps from run to run, before anybody waits for it.
    pub(crate) fn prepare(&mut self) {
        // SAFETY: the session is open and `&mut self` keeps every run away.
        unsafe { ore_session_prepare(self.session) };
    }

    /// Loads or unloads an `"ORLORA01"` add-on on the underlying model when no
    /// sibling session shares the `Arc<Model>`.
    pub(crate) fn load_addon(
        &mut self,
        path: Option<&Path>,
        max_model_refs: usize,
    ) -> Result<(), String> {
        if std::sync::Arc::strong_count(&self.model) > max_model_refs {
            return Err("cannot change add-on while model is shared across sessions".into());
        }
        let c_addon = match path {
            Some(p) => Some(c_path(p).ok_or("the add-on path cannot be passed to the engine")?),
            None => None,
        };
        let mut error: *const c_char = std::ptr::null();
        // SAFETY: `strong_count <= max_model_refs` and `&mut self` guarantee no
        // other session can access `self.model.raw` concurrently.
        let status = unsafe {
            ore_model_load_addon(
                self.model.raw,
                c_addon.as_ref().map_or(std::ptr::null(), |p| p.as_ptr()),
                &mut error,
            )
        };
        if status == ORE_OK {
            Ok(())
        } else {
            // SAFETY: engine writes a static error string or leaves NULL.
            let detail = unsafe { owned(error) };
            Err(if detail.is_empty() {
                "cannot load model add-on".into()
            } else {
                detail
            })
        }
    }

    /// Loads or unloads an `"ORLORA01"` add-on from memory when unshared.
    pub(crate) fn load_addon_bytes(
        &mut self,
        bytes: Option<&[u8]>,
        max_model_refs: usize,
    ) -> Result<(), String> {
        if std::sync::Arc::strong_count(&self.model) > max_model_refs {
            return Err("cannot change add-on while model is shared across sessions".into());
        }
        let (ptr, len) = match bytes {
            Some(buf) => (buf.as_ptr().cast(), buf.len()),
            None => (std::ptr::null(), 0),
        };
        let mut error: *const c_char = std::ptr::null();
        // SAFETY: exclusive model access guaranteed above; C copies `bytes`.
        let status = unsafe { ore_model_load_addon_memory(self.model.raw, ptr, len, &mut error) };
        if status == ORE_OK {
            Ok(())
        } else {
            // SAFETY: engine writes a static error string or leaves NULL.
            let detail = unsafe { owned(error) };
            Err(if detail.is_empty() {
                "cannot validate model add-on bytes".into()
            } else {
                detail
            })
        }
    }

    pub(crate) fn set_addon_enabled(&mut self, enabled: bool) {
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe { ore_session_set_addon(self.session, c_int::from(enabled)) };
    }

    pub(crate) fn addon_enabled(&self) -> bool {
        // SAFETY: `self.session` is open for the lifetime of `self`.
        unsafe { ore_session_addon_enabled(self.session) != 0 }
    }

    /// Set the words and names the decoder favours, as written. An empty slice
    /// clears the list. Re-applying an identical list is a no-op.
    pub(crate) fn set_vocabulary(&mut self, terms: &[String]) -> Result<(), Failure> {
        if self.applied_vocabulary == terms {
            return Ok(());
        }
        if terms.is_empty() {
            // SAFETY: passing NULL and 0 clears the session's vocabulary list.
            let status = unsafe { ore_session_set_vocabulary(self.session, std::ptr::null(), 0) };
            return match status {
                ORE_OK => {
                    self.applied_vocabulary.clear();
                    Ok(())
                }
                ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for vocabulary")),
                _ => Err(Failure::Other("failed to clear vocabulary")),
            };
        }
        let c_terms: Vec<CString> = terms
            .iter()
            .filter_map(|term| CString::new(term.as_str()).ok())
            .collect();
        let ptrs: Vec<*const c_char> = c_terms.iter().map(|s| s.as_ptr()).collect();
        let count =
            c_int::try_from(ptrs.len()).map_err(|_| Failure::Other("too many vocabulary terms"))?;
        // SAFETY: `ptrs` points into `c_terms` which stays alive for the call,
        // and the engine copies every string it keeps.
        let status = unsafe { ore_session_set_vocabulary(self.session, ptrs.as_ptr(), count) };
        match status {
            ORE_OK => {
                self.applied_vocabulary = terms.to_vec();
                Ok(())
            }
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for vocabulary")),
            _ => Err(Failure::Other("failed to set vocabulary")),
        }
    }

    /// Set what the person's dictionary looks for in the finished text. An empty
    /// slice clears the list. Re-applying an identical list is a no-op.
    pub(crate) fn set_taught(&mut self, forms: &[(String, bool)]) -> Result<(), Failure> {
        if self.applied_taught == forms {
            return Ok(());
        }
        let texts: Vec<(CString, bool)> = forms
            .iter()
            .filter_map(|(text, endings)| Some((CString::new(text.as_str()).ok()?, *endings)))
            .collect();
        let raw: Vec<RawTaughtForm> = texts
            .iter()
            .map(|(text, endings)| RawTaughtForm {
                text: text.as_ptr(),
                takes_endings: c_int::from(*endings),
            })
            .collect();
        let count = c_int::try_from(raw.len()).map_err(|_| Failure::Other("too many words"))?;
        // SAFETY: `raw` points into `texts`, which stays alive for the call, and
        // the engine copies every string it keeps.
        match unsafe { ore_session_set_taught(self.session, raw.as_ptr(), count) } {
            ORE_OK => {
                self.applied_taught = forms.to_vec();
                Ok(())
            }
            _ => Err(Failure::Other("not enough memory for the taught words")),
        }
    }

    /// Say whether the next run is a piece of a longer recording.
    pub(crate) fn set_cut(&mut self, cut: Cut) {
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe {
            ore_session_set_cut(
                self.session,
                c_int::from(cut.before),
                c_int::from(cut.after),
            );
        }
    }

    /// Set the languages the person writes in. An empty slice clears the list.
    /// Re-applying an identical list is a no-op.
    pub(crate) fn set_languages(&mut self, codes: &[String]) -> Result<(), Failure> {
        if self.applied_languages == codes {
            return Ok(());
        }
        let c_codes: Vec<CString> = codes
            .iter()
            .filter_map(|code| CString::new(code.as_str()).ok())
            .collect();
        let ptrs: Vec<*const c_char> = c_codes.iter().map(|s| s.as_ptr()).collect();
        let count =
            c_int::try_from(ptrs.len()).map_err(|_| Failure::Other("too many languages"))?;
        // SAFETY: `ptrs` points into `c_codes` which stays alive for the call,
        // and the engine keeps none of the strings.
        match unsafe { ore_session_set_languages(self.session, ptrs.as_ptr(), count) } {
            ORE_OK => {
                self.applied_languages = codes.to_vec();
                Ok(())
            }
            _ => Err(Failure::Other("not enough memory for the languages")),
        }
    }

    /// All emitted pieces, including punctuation and continuations. Called
    /// only after a successful run, while its session is still locked.
    pub(crate) fn tokens(&self, out: &mut Vec<f64>) -> Option<()> {
        // SAFETY: the session owns this result. The getter writes one token
        // on success. No borrowed text survives the call.
        unsafe {
            let count = ore_token_count(self.session);
            if count < 0 {
                return None;
            }
            for i in 0..count {
                let mut token = std::mem::MaybeUninit::uninit();
                if ore_token_at(self.session, i, token.as_mut_ptr()) == 0 {
                    return None;
                }
                let confidence = token.assume_init().confidence;
                if !(0.0..=1.0).contains(&confidence) {
                    return None;
                }
                out.push(f64::from(confidence));
            }
        }
        Some(())
    }

    /// As in OreAdapter.certainties, a space starts a word. Round each
    /// token to six decimals before taking the least certain one.
    pub(crate) fn word_certainties(&self) -> Option<Vec<f64>> {
        let mut words: Vec<f64> = Vec::new();
        // SAFETY: the session is locked for the whole read. Both getters
        // initialize their output on success and the session owns the text.
        unsafe {
            for index in 0..ore_token_count(self.session) {
                let mut out = std::mem::MaybeUninit::uninit();
                if ore_token_at(self.session, index, out.as_mut_ptr()) == 0 {
                    return None;
                }
                let token = out.assume_init();
                if token.text.is_null() || !(0.0..=1.0).contains(&token.confidence) {
                    return None;
                }
                let certainty = (f64::from(token.confidence) * 1e6).round() / 1e6;
                match words.last_mut() {
                    Some(last) if *token.text != b' ' as c_char => *last = last.min(certainty),
                    _ => words.push(certainty),
                }
            }
            if words.len() != usize::try_from(ore_word_count(self.session)).ok()? {
                return None;
            }
            // recognized() leaves out empty marks. Keep the two arrays aligned.
            let mut kept = Vec::with_capacity(words.len());
            for (index, certainty) in words.into_iter().enumerate() {
                let mut out = std::mem::MaybeUninit::uninit();
                if ore_word_at(self.session, index as c_int, out.as_mut_ptr()) == 0 {
                    return None;
                }
                if !owned(out.assume_init().text).trim().is_empty() {
                    kept.push(certainty);
                }
            }
            Some(kept)
        }
    }

    /// Score a candidate phrase against the last single-segment run's encoder
    /// frames covering `[t0_ms, t1_ms]`.
    pub(crate) fn score_span(&mut self, text: &str, t0_ms: i64, t1_ms: i64) -> Option<f32> {
        let c_text = CString::new(text).ok()?;
        let mut score = 0.0f32;
        // SAFETY: `self.session` is open, `c_text` is NUL-terminated, and
        // `score` is a valid out pointer.
        let status =
            unsafe { ore_score_span(self.session, c_text.as_ptr(), t0_ms, t1_ms, &mut score) };
        (status == ORE_OK).then_some(score)
    }

    /// Recognize 16 kHz mono audio.
    pub(crate) fn run(&mut self, samples: &[f32], watch: Watch<'_>) -> Result<Heard, Failure> {
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for one run"))?;
        let watched = Watched {
            watch,
            session: self.session,
            is_over: AtomicBool::new(false),
        };
        let threads = match watch.awaited {
            Some(_) => threads_while_nobody_waits(&self.kernels()),
            None => ALL_THREADS,
        };
        // SAFETY: the session is open, and the pointer and length describe
        // `samples`, which the engine only reads during the call. `look` reads
        // `watched` during the call only: it is taken back before that goes.
        let status = unsafe {
            ore_session_set_active_threads(self.session, threads);
            // `look` says so once somebody waits.
            ore_session_set_awaited(self.session, c_int::from(watch.awaited.is_none()));
            ore_session_set_abort(
                self.session,
                Some(look),
                std::ptr::from_ref(&watched).cast_mut().cast(),
            );
            let status = ore_run(self.session, samples.as_ptr(), n_samples);
            ore_session_set_abort(self.session, None, std::ptr::null_mut());
            ore_session_set_active_threads(self.session, ALL_THREADS);
            ore_session_set_awaited(self.session, 1);
            status
        };
        match status {
            ORE_OK => {}
            ORE_ERR_ABORTED => return Err(Failure::Aborted),
            ORE_ERR_MEMORY => return Err(Failure::Other("not enough memory")),
            _ => return Err(Failure::Other("the model cannot take this clip")),
        }
        // SAFETY: the run succeeded, so the session holds a result until the
        // next run; everything is copied out before `self` can be used again.
        unsafe {
            let count = ore_word_count(self.session);
            let mut words = Vec::with_capacity(usize::try_from(count).unwrap_or(0));
            for index in 0..count {
                let mut word = RawWord {
                    text: std::ptr::null(),
                    t0_ms: 0,
                    t1_ms: 0,
                };
                if ore_word_at(self.session, index, &mut word) != 0 {
                    words.push(Word {
                        text: owned(word.text),
                        t0_ms: word.t0_ms,
                        t1_ms: word.t1_ms,
                    });
                }
            }
            Ok(Heard {
                text: owned(ore_text(self.session)),
                words,
            })
        }
    }

    /// The kernel set the engine chose for this processor: "avx2", "neon",
    /// "sse" and so on.
    pub(crate) fn kernels(&self) -> String {
        // SAFETY: the session is open; the name is a static string.
        unsafe { owned(ore_session_kernels(self.session)) }
    }

    pub(crate) fn threads(&self) -> usize {
        // SAFETY: the session is open.
        usize::try_from(unsafe { ore_session_threads(self.session) }).unwrap_or(1)
    }

    pub(crate) fn has_vad(&self) -> bool {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_model_has_vad(self.model.raw) != 0 }
    }

    pub(crate) fn has_speaker_cond(&self) -> bool {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_model_has_speaker_cond(self.model.raw) != 0 }
    }

    pub(crate) fn use_post_filter(&self, voice_lock_enabled: bool) -> bool {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_speaker_use_post_filter(self.model.raw, c_int::from(voice_lock_enabled)) != 0 }
    }

    pub(crate) fn set_speaker_cond(
        &mut self,
        emb256: &[f32],
        fddt_4x_t: &[f32],
        steps: usize,
    ) -> Result<(), Failure> {
        if emb256.len() != SPEAKER_DIM {
            return Err(Failure::Other("owner embedding must be 256 floats"));
        }
        let needed = steps
            .checked_mul(SPEAKER_FDDT_DIM)
            .ok_or(Failure::Other("FDDT step count overflow"))?;
        if fddt_4x_t.len() < needed {
            return Err(Failure::Other("FDDT buffer shorter than steps * 4"));
        }
        let t_c = c_int::try_from(steps).map_err(|_| Failure::Other("too many FDDT frames"))?;
        let fddt_ptr = if steps > 0 {
            fddt_4x_t.as_ptr()
        } else {
            std::ptr::null()
        };
        // SAFETY: `self.session` is exclusively borrowed; `emb256` holds 256
        // floats and `fddt_ptr` holds `steps * 4` floats when `steps > 0`.
        let status =
            unsafe { ore_session_set_speaker_cond(self.session, emb256.as_ptr(), fddt_ptr, t_c) };
        match status {
            ORE_OK => Ok(()),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for speaker conditioning")),
            _ => Err(Failure::Other("failed to configure speaker conditioning")),
        }
    }

    pub(crate) fn clear_speaker_cond(&mut self) {
        // SAFETY: `self.session` is open and exclusively borrowed; NULL clears conditioning.
        let _ = unsafe {
            ore_session_set_speaker_cond(self.session, std::ptr::null(), std::ptr::null(), 0)
        };
    }

    pub(crate) fn set_beam_width(&mut self, width: usize) {
        let w = c_int::try_from(width).unwrap_or(8);
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe { ore_session_set_beam_width(self.session, w) };
    }

    pub(crate) fn set_blank_bias(&mut self, bias: f32) {
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe { ore_session_set_blank_bias(self.session, bias) };
    }

    pub(crate) fn set_token_reward(&mut self, reward: f32) {
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe { ore_session_set_token_reward(self.session, reward) };
    }

    pub(crate) fn set_marks(&mut self, enabled: bool) {
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe { ore_session_set_marks(self.session, c_int::from(enabled)) };
    }

    pub(crate) fn set_for_dictation(&mut self, crossing_out: bool, listening_again_ms: i32) {
        // SAFETY: `self.session` is open and exclusively borrowed.
        unsafe {
            ore_session_set_crossing_out(self.session, c_int::from(crossing_out));
            ore_session_set_listening_again(self.session, listening_again_ms);
        }
    }

    pub(crate) fn set_bpe_lm(
        &mut self,
        lm: Option<std::sync::Arc<BpeLm>>,
        weight: f32,
        token_bonus: f32,
    ) {
        let ptr = lm
            .as_ref()
            .map_or(std::ptr::null(), |handle| handle.as_ptr());
        // SAFETY: `self.session` is open and exclusively borrowed; `self.attached_lm`
        // retains the Arc until detached or `Recognizer::drop` closes the session.
        unsafe { ore_session_set_bpe_lm(self.session, ptr, weight, token_bonus) };
        self.attached_lm = if weight > 0.0 { lm } else { None };
    }

    pub(crate) fn vad_threshold(&self) -> f32 {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        unsafe { ore_model_vad_threshold(self.model.raw) }
    }

    pub(crate) fn vad_frame_samples(&self) -> usize {
        // SAFETY: `self.model` is open for the lifetime of `self`.
        usize::try_from(unsafe { ore_model_vad_frame_samples(self.model.raw) }).unwrap_or(0)
    }

    pub(crate) fn vad_probs(&mut self, samples: &[f32]) -> Result<Option<Vec<f32>>, Failure> {
        if !self.has_vad() {
            return Ok(None);
        }
        if samples.is_empty() {
            return Ok(Some(Vec::new()));
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for VAD"))?;
        let step = self.vad_frame_samples().max(1);
        let mut cap = (samples.len() / step).saturating_add(4).max(1);
        let mut buf = vec![0.0_f32; cap];
        let mut n_frames: c_int = 0;
        // SAFETY: `self.session` is open and exclusively borrowed; `samples` and
        // `buf` are valid for their lengths during the call.
        let mut status = unsafe {
            ore_session_vad_probs(
                self.session,
                samples.as_ptr(),
                n_samples,
                buf.as_mut_ptr(),
                c_int::try_from(cap).unwrap_or(c_int::MAX),
                &mut n_frames,
            )
        };
        if status == ORE_OK && usize::try_from(n_frames).unwrap_or(0) > cap {
            cap = usize::try_from(n_frames).unwrap_or(cap);
            buf.resize(cap, 0.0);
            status = unsafe {
                ore_session_vad_probs(
                    self.session,
                    samples.as_ptr(),
                    n_samples,
                    buf.as_mut_ptr(),
                    c_int::try_from(cap).unwrap_or(c_int::MAX),
                    &mut n_frames,
                )
            };
        }
        match status {
            ORE_OK => {
                buf.truncate(usize::try_from(n_frames).unwrap_or(0));
                Ok(Some(buf))
            }
            ORE_ERR_ABORTED => Err(Failure::Aborted),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory")),
            _ => Err(Failure::Other("VAD check failed")),
        }
    }
}

impl Drop for Recognizer {
    fn drop(&mut self) {
        // SAFETY: detach LM and close session before dropping the model or the LM Arc.
        unsafe {
            ore_session_set_bpe_lm(self.session, std::ptr::null(), 0.0, 0.0);
            ore_session_close(self.session);
        }
        self.attached_lm = None;
    }
}

pub(crate) const SPEAKER_DIM: usize = 256;
pub(crate) const SPEAKER_STEP_SAMPLES: usize = 1_280;
pub(crate) const SPEAKER_DEFAULT_CMVN_FRAMES: c_int = 200;
pub(crate) const SPEAKER_DEFAULT_WIN_STEPS: c_int = 16;
pub(crate) const SPEAKER_FDDT_DIM: usize = 4;
pub(crate) const SPEAKER_MAX_PROTOS: usize = 8;

pub(crate) fn speaker_expected_sha256() -> String {
    // SAFETY: returns a static NUL-terminated hex digest string.
    unsafe { owned(ore_speaker_expected_sha256()) }
}

pub(crate) fn speaker_validate_bytes(bytes: &[u8]) -> bool {
    // SAFETY: `bytes` is readable for `bytes.len()` bytes.
    unsafe { ore_speaker_validate_bytes(bytes.as_ptr(), bytes.len()) != 0 }
}

pub(crate) struct RawSpeakerScan {
    pub whole_similarity: f32,
    pub step_similarities: Vec<f32>,
    pub best_prototype: usize,
}

pub(crate) struct RawSpeakerFddt {
    pub features: Vec<f32>,
    pub steps: usize,
    pub best_prototype: usize,
}

pub(crate) struct RawSpeakerVoicesOut {
    pub voiced: usize,
    pub one: usize,
    pub mixed: usize,
    pub mark: [f32; SPEAKER_DIM],
    pub whole: [f32; SPEAKER_DIM],
}

impl From<RawSpeakerVoices> for RawSpeakerVoicesOut {
    fn from(raw: RawSpeakerVoices) -> Self {
        Self {
            voiced: usize::try_from(raw.voiced).unwrap_or(0),
            one: usize::try_from(raw.one).unwrap_or(0),
            mixed: usize::try_from(raw.mixed).unwrap_or(0),
            mark: raw.mark,
            whole: raw.whole,
        }
    }
}

#[cfg(test)]
pub(crate) fn sha256(bytes: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    // SAFETY: `bytes` is readable for `bytes.len()` and `out` holds 32 bytes.
    unsafe { ore_speaker_sha256(bytes.as_ptr(), bytes.len(), out.as_mut_ptr()) };
    out
}

pub(crate) struct Speaker {
    raw: *mut RawSpeaker,
}

// SAFETY: `ore_speaker` holds no thread-local state; `&mut self` serializes access.
unsafe impl Send for Speaker {}

impl Speaker {
    pub(crate) fn open(path: &Path, threads: usize) -> Result<Self, String> {
        let c_path = c_path(path).ok_or("the speaker model path cannot be passed to the engine")?;
        let mut error: *const c_char = std::ptr::null();
        let threads = c_int::try_from(threads).unwrap_or(0);
        // SAFETY: `c_path` is NUL-terminated and outlives the call; `error` receives a static string.
        let raw = unsafe { ore_speaker_open(c_path.as_ptr(), threads, &mut error) };
        if raw.is_null() {
            // SAFETY: engine leaves a static string or NULL on error.
            let detail = unsafe { owned(error) };
            return Err(if detail.is_empty() {
                "the speaker model file could not be opened".into()
            } else {
                detail
            });
        }
        Ok(Self { raw })
    }

    pub(crate) fn open_bytes(bytes: &[u8], threads: usize) -> Result<Self, String> {
        let mut error: *const c_char = std::ptr::null();
        let threads = c_int::try_from(threads).unwrap_or(0);
        // SAFETY: `bytes` is readable for `bytes.len()` during the call.
        let raw =
            unsafe { ore_speaker_open_bytes(bytes.as_ptr(), bytes.len(), threads, &mut error) };
        if raw.is_null() {
            // SAFETY: engine leaves a static string or NULL on error.
            let detail = unsafe { owned(error) };
            return Err(if detail.is_empty() {
                "the speaker weights could not be validated".into()
            } else {
                detail
            });
        }
        Ok(Self { raw })
    }

    #[cfg(test)]
    pub(crate) fn open_synthetic(threads: usize) -> Result<Self, String> {
        let threads = c_int::try_from(threads).unwrap_or(0);
        // SAFETY: test-only synthetic ResNet34-LM handle closed via `ore_speaker_close`.
        let raw = unsafe { ore_speaker_test_synthetic_open(threads) };
        if raw.is_null() {
            return Err("could not create synthetic speaker".into());
        }
        Ok(Self { raw })
    }

    pub(crate) fn kernels(&self) -> String {
        // SAFETY: `self.raw` is open; returns a static string.
        unsafe { owned(ore_speaker_kernels(self.raw)) }
    }

    pub(crate) fn threads(&self) -> usize {
        // SAFETY: `self.raw` is open.
        usize::try_from(unsafe { ore_speaker_threads(self.raw) }).unwrap_or(1)
    }

    pub(crate) fn embed(
        &mut self,
        samples: &[f32],
        cmvn_frames: c_int,
    ) -> Result<Vec<f32>, Failure> {
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for speaker embedding"))?;
        let mut out = vec![0.0_f32; SPEAKER_DIM];
        // SAFETY: `self.raw` is exclusively borrowed; `samples` and `out` are valid for their lengths.
        let status = unsafe {
            ore_speaker_embed(
                self.raw,
                samples.as_ptr(),
                n_samples,
                cmvn_frames,
                out.as_mut_ptr(),
            )
        };
        match status {
            ORE_OK => Ok(out),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for speaker embedding")),
            _ => Err(Failure::Other("speaker embedding failed")),
        }
    }

    pub(crate) fn scan(
        &mut self,
        samples: &[f32],
        owner_embedding: &[f32],
        cmvn_frames: c_int,
        win_steps: c_int,
    ) -> Result<RawSpeakerScan, Failure> {
        if owner_embedding.len() != SPEAKER_DIM {
            return Err(Failure::Other("owner embedding must be 256 floats"));
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for speaker scan"))?;
        let cap = (samples.len() / SPEAKER_STEP_SAMPLES)
            .saturating_add(8)
            .max(16);
        let mut curve = vec![0.0_f32; cap];
        let mut whole = 0.0_f32;
        let mut n_steps: c_int = 0;
        // SAFETY: `self.raw` is exclusively borrowed; buffers are valid for their lengths.
        let status = unsafe {
            ore_speaker_scan(
                self.raw,
                samples.as_ptr(),
                n_samples,
                owner_embedding.as_ptr(),
                cmvn_frames,
                win_steps,
                &mut whole,
                curve.as_mut_ptr(),
                c_int::try_from(cap).unwrap_or(c_int::MAX),
                &mut n_steps,
            )
        };
        match status {
            ORE_OK => {
                let len = usize::try_from(n_steps).unwrap_or(0).min(cap);
                curve.truncate(len);
                Ok(RawSpeakerScan {
                    whole_similarity: whole,
                    step_similarities: curve,
                    best_prototype: 0,
                })
            }
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for speaker scan")),
            _ => Err(Failure::Other("speaker scan failed")),
        }
    }

    pub(crate) fn scan_marks(
        &mut self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
        cmvn_frames: c_int,
        win_steps: c_int,
    ) -> Result<RawSpeakerScan, Failure> {
        if prototypes.is_empty() || prototypes.len() > SPEAKER_MAX_PROTOS {
            return Err(Failure::Other("expected 1..=8 speaker prototypes"));
        }
        if handicaps.len() != prototypes.len()
            || handicaps.iter().any(|&h| !h.is_finite() || h < 0.0)
        {
            return Err(Failure::Other("invalid speaker mark handicaps"));
        }
        if prototypes.len() == 1 && handicaps[0] == 0.0 {
            return self.scan(samples, prototypes[0], cmvn_frames, win_steps);
        }
        let mut flat = Vec::with_capacity(prototypes.len() * SPEAKER_DIM);
        for proto in prototypes {
            if proto.len() != SPEAKER_DIM {
                return Err(Failure::Other("owner embedding must be 256 floats"));
            }
            flat.extend_from_slice(proto);
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for speaker scan"))?;
        let n_protos = c_int::try_from(prototypes.len())
            .map_err(|_| Failure::Other("too many speaker prototypes"))?;
        let cap = (samples.len() / SPEAKER_STEP_SAMPLES)
            .saturating_add(8)
            .max(16);
        let mut curve = vec![0.0_f32; cap];
        let mut whole = 0.0_f32;
        let mut n_steps: c_int = 0;
        let mut best_proto: c_int = 0;
        // SAFETY: `self.raw` is exclusively borrowed; `flat` holds `n_protos * 256`
        // floats, `handicaps` holds `n_protos` floats, and output buffers are valid.
        let status = unsafe {
            ore_speaker_scan_marks(
                self.raw,
                samples.as_ptr(),
                n_samples,
                flat.as_ptr(),
                handicaps.as_ptr(),
                n_protos,
                cmvn_frames,
                win_steps,
                &mut whole,
                curve.as_mut_ptr(),
                c_int::try_from(cap).unwrap_or(c_int::MAX),
                &mut n_steps,
                &mut best_proto,
            )
        };
        match status {
            ORE_OK => {
                let len = usize::try_from(n_steps).unwrap_or(0).min(cap);
                curve.truncate(len);
                let best = usize::try_from(best_proto)
                    .ok()
                    .filter(|&i| i < prototypes.len())
                    .unwrap_or(0);
                Ok(RawSpeakerScan {
                    whole_similarity: whole,
                    step_similarities: curve,
                    best_prototype: best,
                })
            }
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for speaker scan")),
            _ => Err(Failure::Other("speaker scan failed")),
        }
    }

    pub(crate) fn build_fddt(
        &mut self,
        samples: &[f32],
        owner_embedding: Option<&[f32]>,
        stop: Option<&AtomicBool>,
        helper: bool,
    ) -> Result<RawSpeakerFddt, Failure> {
        extern "C" fn stopped(user: *mut c_void) -> c_int {
            // SAFETY: the flag is borrowed for the synchronous call below.
            let flag = unsafe { &*user.cast::<AtomicBool>() };
            c_int::from(flag.load(Ordering::Relaxed))
        }
        if let Some(emb) = owner_embedding {
            if emb.len() != SPEAKER_DIM {
                return Err(Failure::Other("owner embedding must be 256 floats"));
            }
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for FDDT extraction"))?;
        let owner_ptr = owner_embedding.map_or(std::ptr::null(), |emb| emb.as_ptr());
        let cap = (samples.len() / SPEAKER_STEP_SAMPLES)
            .saturating_add(8)
            .max(16);
        let mut buf = vec![0.0_f32; cap * SPEAKER_FDDT_DIM];
        let mut n_steps: c_int = 0;
        let implementation = ore_speaker_build_fddt_watching;
        #[cfg(all(
            target_arch = "x86_64",
            any(target_os = "linux", target_os = "windows")
        ))]
        let implementation = if helper {
            ore_helper_speaker_build_fddt_watching
        } else {
            implementation
        };
        #[cfg(not(all(
            target_arch = "x86_64",
            any(target_os = "linux", target_os = "windows")
        )))]
        let _ = helper;
        let build = |buf: &mut [f32], steps: &mut c_int| {
            let cap = buf.len() / SPEAKER_FDDT_DIM;
            // SAFETY: the speaker is exclusively borrowed. No buffer, callback
            // or flag escapes this call. The flag is only ever read.
            unsafe {
                implementation(
                    self.raw,
                    samples.as_ptr(),
                    n_samples,
                    owner_ptr,
                    buf.as_mut_ptr(),
                    c_int::try_from(cap).unwrap_or(c_int::MAX),
                    steps,
                    stop.map(|_| stopped as extern "C" fn(_) -> _),
                    stop.map_or(std::ptr::null_mut(), |s| {
                        std::ptr::from_ref(s).cast_mut().cast()
                    }),
                )
            }
        };
        let mut status = build(&mut buf, &mut n_steps);
        let actual = usize::try_from(n_steps).unwrap_or(0);
        if status == ORE_OK && actual > cap {
            buf.resize(actual * SPEAKER_FDDT_DIM, 0.0);
            status = build(&mut buf, &mut n_steps);
        }
        match status {
            ORE_OK => {
                let steps = usize::try_from(n_steps)
                    .unwrap_or(0)
                    .min(buf.len() / SPEAKER_FDDT_DIM);
                buf.truncate(steps * SPEAKER_FDDT_DIM);
                Ok(RawSpeakerFddt {
                    features: buf,
                    steps,
                    best_prototype: 0,
                })
            }
            ORE_ERR_ABORTED => Err(Failure::Aborted),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for FDDT extraction")),
            _ => Err(Failure::Other("speaker FDDT extraction failed")),
        }
    }

    pub(crate) fn build_fddt_marks(
        &mut self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<RawSpeakerFddt, Failure> {
        extern "C" fn stopped(user: *mut c_void) -> c_int {
            // SAFETY: the flag is borrowed for the synchronous call below.
            let flag = unsafe { &*user.cast::<AtomicBool>() };
            c_int::from(flag.load(Ordering::Relaxed))
        }
        if prototypes.is_empty() {
            return self.build_fddt(samples, None, stop, false);
        }
        if prototypes.len() > SPEAKER_MAX_PROTOS {
            return Err(Failure::Other("expected at most 8 speaker prototypes"));
        }
        if handicaps.len() != prototypes.len()
            || handicaps.iter().any(|&h| !h.is_finite() || h < 0.0)
        {
            return Err(Failure::Other("invalid speaker mark handicaps"));
        }
        if prototypes.len() == 1 && handicaps[0] == 0.0 {
            return self.build_fddt(samples, Some(prototypes[0]), stop, false);
        }
        let mut flat = Vec::with_capacity(prototypes.len() * SPEAKER_DIM);
        for proto in prototypes {
            if proto.len() != SPEAKER_DIM {
                return Err(Failure::Other("owner embedding must be 256 floats"));
            }
            flat.extend_from_slice(proto);
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for FDDT extraction"))?;
        let n_protos = c_int::try_from(prototypes.len())
            .map_err(|_| Failure::Other("too many speaker prototypes"))?;
        let cap = (samples.len() / SPEAKER_STEP_SAMPLES)
            .saturating_add(8)
            .max(16);
        let mut buf = vec![0.0_f32; cap * SPEAKER_FDDT_DIM];
        let mut n_steps: c_int = 0;
        let mut best_proto: c_int = 0;
        let build = |buf: &mut [f32], steps: &mut c_int, best: &mut c_int| {
            let cap = buf.len() / SPEAKER_FDDT_DIM;
            // SAFETY: the speaker is exclusively borrowed. No buffer, callback,
            // or flag escapes this call. The flag is only ever read.
            unsafe {
                ore_speaker_build_fddt_marks(
                    self.raw,
                    samples.as_ptr(),
                    n_samples,
                    flat.as_ptr(),
                    handicaps.as_ptr(),
                    n_protos,
                    buf.as_mut_ptr(),
                    c_int::try_from(cap).unwrap_or(c_int::MAX),
                    steps,
                    best,
                    stop.map(|_| stopped as extern "C" fn(_) -> _),
                    stop.map_or(std::ptr::null_mut(), |s| {
                        std::ptr::from_ref(s).cast_mut().cast()
                    }),
                )
            }
        };
        let mut status = build(&mut buf, &mut n_steps, &mut best_proto);
        let actual = usize::try_from(n_steps).unwrap_or(0);
        if status == ORE_OK && actual > cap {
            buf.resize(actual * SPEAKER_FDDT_DIM, 0.0);
            status = build(&mut buf, &mut n_steps, &mut best_proto);
        }
        match status {
            ORE_OK => {
                let steps = usize::try_from(n_steps)
                    .unwrap_or(0)
                    .min(buf.len() / SPEAKER_FDDT_DIM);
                buf.truncate(steps * SPEAKER_FDDT_DIM);
                let best = usize::try_from(best_proto)
                    .ok()
                    .filter(|&i| i < prototypes.len())
                    .unwrap_or(0);
                Ok(RawSpeakerFddt {
                    features: buf,
                    steps,
                    best_prototype: best,
                })
            }
            ORE_ERR_ABORTED => Err(Failure::Aborted),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for FDDT extraction")),
            _ => Err(Failure::Other("speaker FDDT extraction failed")),
        }
    }

    pub(crate) fn build_fddt_marks_detail(
        &mut self,
        samples: &[f32],
        prototypes: &[&[f32]],
        handicaps: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(RawSpeakerFddt, Vec<f32>), Failure> {
        extern "C" fn stopped(user: *mut c_void) -> c_int {
            // SAFETY: the flag is borrowed for the synchronous call below.
            let flag = unsafe { &*user.cast::<AtomicBool>() };
            c_int::from(flag.load(Ordering::Relaxed))
        }
        if prototypes.is_empty() {
            let fddt = self.build_fddt(samples, None, stop, false)?;
            return Ok((fddt, Vec::new()));
        }
        if prototypes.len() > SPEAKER_MAX_PROTOS {
            return Err(Failure::Other("expected at most 8 speaker prototypes"));
        }
        if handicaps.len() != prototypes.len()
            || handicaps.iter().any(|&h| !h.is_finite() || h < 0.0)
        {
            return Err(Failure::Other("invalid speaker mark handicaps"));
        }
        let mut flat = Vec::with_capacity(prototypes.len() * SPEAKER_DIM);
        for proto in prototypes {
            if proto.len() != SPEAKER_DIM {
                return Err(Failure::Other("owner embedding must be 256 floats"));
            }
            flat.extend_from_slice(proto);
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for FDDT extraction"))?;
        let n_protos = c_int::try_from(prototypes.len())
            .map_err(|_| Failure::Other("too many speaker prototypes"))?;
        let cap = (samples.len() / SPEAKER_STEP_SAMPLES)
            .saturating_add(8)
            .max(16);
        let mut buf = vec![0.0_f32; cap * SPEAKER_FDDT_DIM];
        let mut raw_long = vec![0.0_f32; cap * prototypes.len()];
        let mut n_steps: c_int = 0;
        let mut best_proto: c_int = 0;
        let build = |buf: &mut [f32], raw_long: &mut [f32], steps: &mut c_int, best: &mut c_int| {
            let cap = buf.len() / SPEAKER_FDDT_DIM;
            // SAFETY: the speaker is exclusively borrowed; buffers outlive the call.
            unsafe {
                ore_speaker_build_fddt_marks_detail(
                    self.raw,
                    samples.as_ptr(),
                    n_samples,
                    flat.as_ptr(),
                    handicaps.as_ptr(),
                    n_protos,
                    buf.as_mut_ptr(),
                    raw_long.as_mut_ptr(),
                    c_int::try_from(cap).unwrap_or(c_int::MAX),
                    steps,
                    best,
                    stop.map(|_| stopped as extern "C" fn(_) -> _),
                    stop.map_or(std::ptr::null_mut(), |s| {
                        std::ptr::from_ref(s).cast_mut().cast()
                    }),
                )
            }
        };
        let mut status = build(&mut buf, &mut raw_long, &mut n_steps, &mut best_proto);
        let actual = usize::try_from(n_steps).unwrap_or(0);
        if status == ORE_OK && actual > cap {
            buf.resize(actual * SPEAKER_FDDT_DIM, 0.0);
            raw_long.resize(actual * prototypes.len(), 0.0);
            status = build(&mut buf, &mut raw_long, &mut n_steps, &mut best_proto);
        }
        match status {
            ORE_OK => {
                let steps = usize::try_from(n_steps)
                    .unwrap_or(0)
                    .min(buf.len() / SPEAKER_FDDT_DIM);
                buf.truncate(steps * SPEAKER_FDDT_DIM);
                raw_long.truncate(steps * prototypes.len());
                let best = usize::try_from(best_proto)
                    .ok()
                    .filter(|&i| i < prototypes.len())
                    .unwrap_or(0);
                Ok((
                    RawSpeakerFddt {
                        features: buf,
                        steps,
                        best_prototype: best,
                    },
                    raw_long,
                ))
            }
            ORE_ERR_ABORTED => Err(Failure::Aborted),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for FDDT extraction")),
            _ => Err(Failure::Other("speaker FDDT extraction failed")),
        }
    }

    pub(crate) fn last_voices(&self) -> RawSpeakerVoicesOut {
        let mut raw = RawSpeakerVoices {
            voiced: 0,
            one: 0,
            mixed: 0,
            mark: [0.0; SPEAKER_DIM],
            whole: [0.0; SPEAKER_DIM],
        };
        // SAFETY: `self.raw` is open and `raw` is a valid out pointer.
        unsafe { ore_speaker_last_voices(self.raw, &mut raw) };
        RawSpeakerVoicesOut::from(raw)
    }

    pub(crate) fn count_voices(&mut self, samples: &[f32]) -> Result<RawSpeakerVoicesOut, Failure> {
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long for voice counting"))?;
        let mut raw = RawSpeakerVoices {
            voiced: 0,
            one: 0,
            mixed: 0,
            mark: [0.0; SPEAKER_DIM],
            whole: [0.0; SPEAKER_DIM],
        };
        // SAFETY: `self.raw` is exclusively borrowed; `samples` and `raw` are valid.
        let status =
            unsafe { ore_speaker_count_voices(self.raw, samples.as_ptr(), n_samples, &mut raw) };
        match status {
            ORE_OK => Ok(RawSpeakerVoicesOut::from(raw)),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory for voice counting")),
            _ => Err(Failure::Other("voice counting failed")),
        }
    }

    pub(crate) fn work_ahead(
        &mut self,
        samples: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Result<(), Failure> {
        extern "C" fn stopped(user: *mut c_void) -> c_int {
            // SAFETY: the flag is borrowed only for the synchronous call below.
            let flag = unsafe { &*user.cast::<AtomicBool>() };
            c_int::from(flag.load(Ordering::Relaxed))
        }
        if stop.is_some_and(|flag| flag.load(Ordering::Relaxed)) {
            return Err(Failure::Aborted);
        }
        let n_samples = c_int::try_from(samples.len())
            .map_err(|_| Failure::Other("the clip is too long to work ahead on"))?;
        // SAFETY: `self.raw` is exclusively borrowed; `samples` and `stop` outlive the call.
        let status = unsafe {
            ore_speaker_work_ahead(
                self.raw,
                samples.as_ptr(),
                n_samples,
                stop.map(|_| stopped as extern "C" fn(_) -> _),
                stop.map_or(std::ptr::null_mut(), |s| {
                    std::ptr::from_ref(s).cast_mut().cast()
                }),
            )
        };
        match status {
            ORE_OK if stop.is_some_and(|flag| flag.load(Ordering::Relaxed)) => {
                Err(Failure::Aborted)
            }
            ORE_OK => Ok(()),
            ORE_ERR_ABORTED => Err(Failure::Aborted),
            ORE_ERR_MEMORY => Err(Failure::Other("not enough memory to work ahead")),
            _ => Err(Failure::Other("speaker work-ahead failed")),
        }
    }

    pub(crate) fn forget(&mut self) {
        // SAFETY: `self.raw` is exclusively borrowed.
        unsafe { ore_speaker_forget(self.raw) };
    }
}

impl Drop for Speaker {
    fn drop(&mut self) {
        // SAFETY: opened once and closed once.
        unsafe { ore_speaker_close(self.raw) };
    }
}

/// A copy of a C string, or the empty string for NULL.
///
/// # Safety
/// `text` is NULL or points at a NUL-terminated string that stays valid for
/// the call.
unsafe fn owned(text: *const c_char) -> String {
    if text.is_null() {
        return String::new();
    }
    CStr::from_ptr(text).to_string_lossy().into_owned()
}

/// The path as the engine wants it: the raw bytes on Unix, UTF-8 on Windows,
/// where the engine converts it to a wide path itself.
fn c_path(path: &Path) -> Option<CString> {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        CString::new(path.as_os_str().as_bytes()).ok()
    }
    #[cfg(not(unix))]
    {
        CString::new(path.to_str()?).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A dictation asks for the recognizer and is over before the engine is out
    /// of the piece it stops: the piece was cut short all the same.
    #[test]
    fn a_stop_that_is_taken_back_still_stops() {
        let stop = AtomicBool::new(true);
        let watched = Watched {
            watch: Watch {
                stop: Some(&stop),
                awaited: None,
            },
            session: std::ptr::null_mut(),
            is_over: AtomicBool::new(false),
        };
        let asked = || look(std::ptr::from_ref(&watched).cast_mut().cast());
        assert_eq!(asked(), 1);
        stop.store(false, Ordering::Relaxed);
        assert_eq!(asked(), 1);
    }
}
