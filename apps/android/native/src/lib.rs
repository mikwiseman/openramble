//! JNI bridge for OpenRamble on Android.
//!
//! Exposes OpenRamble's C speech recognition engine (`engine/`) and shared
//! conformance-tested text pipeline (`core/ramble-text`) to Kotlin as a single
//! shared library (`libopenramble_android.so`). No network.

mod devices;
mod pauses;

use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use jni::objects::{JClass, JFloatArray, JIntArray, JObjectArray, JString};
use jni::sys::{
    jboolean, jfloat, jfloatArray, jint, jintArray, jlong, jstring, JNI_FALSE, JNI_TRUE,
};
use jni::JNIEnv;
use ramble_audio::pauses::{pieces_of, stands_out_after, Envelope};
use ramble_audio::quiet;
use ramble_core::segmenter::{
    post_cut_peak, tail_start_after_segments, SegmenterEvent, SpeechSegmenter,
    DEFAULT_NEURAL_VAD_FLOOR, DEFAULT_SPEECH_PEAK,
};
use ramble_text::dictionary::DictionaryReplacement;
use ramble_text::pipeline::{TextPipeline, TrailingCommand};
use ramble_text::tone::ToneProfile;
use ramble_text::{
    paragraphs, starter, taught::taught_forms_with_names, AcousticSpanScorer, PromptMode,
    TimedWordSpan, VoiceSnippet,
};
use serde::{Deserialize, Serialize};

// ---- ore.h C FFI ------------------------------------------------------------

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
struct RawTimings {
    mel_ms: f64,
    encode_ms: f64,
    decode_ms: f64,
}

#[repr(C)]
struct RawTaughtForm {
    text: *const c_char,
    takes_endings: c_int,
}

/// How often people type a spelling, so that English words in a Russian text
/// come out in the letters people type them in.
static SPELLING: &[u8] =
    include_bytes!("../../../../Packages/LocalASR/Sources/LocalASR/Resources/spelling.bin");

const ORE_OK: c_int = 0;
const ORE_ERR_MEMORY: c_int = 2;
const ORE_ERR_ABORTED: c_int = 3;
const ORE_SPEAKER_DIM: usize = 256;
/// How much longer a dictation may take when the model was not sure of it and
/// hears it again. The same as in ramble-engine.
const LISTENING_AGAIN_MS: c_int = 300;
const ORE_SPEAKER_DEFAULT_CMVN: c_int = 200;
const ORE_SPEAKER_DEFAULT_WIN: c_int = 16;
const ORE_SPEAKER_STEP_SAMPLES: usize = 1280;
const ORE_SPEAKER_FDDT_DIM: usize = 4;

extern "C" {
    fn ore_version() -> *const c_char;
    fn ore_model_open(path: *const c_char, error: *mut *const c_char) -> *mut RawModel;
    fn ore_model_close(model: *mut RawModel);
    fn ore_session_open(model: *const RawModel, threads: c_int) -> *mut RawSession;
    fn ore_session_close(session: *mut RawSession);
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
    fn ore_session_set_speaker_cond(
        session: *mut RawSession,
        emb256: *const f32,
        fddt_4x_t: *const f32,
        t: c_int,
    ) -> c_int;
    fn ore_session_set_beam_width(session: *mut RawSession, width: c_int);
    fn ore_session_set_blank_bias(session: *mut RawSession, bias: f32);
    fn ore_session_set_token_reward(session: *mut RawSession, reward: f32);
    fn ore_bpe_lm_open(path: *const c_char, error: *mut *const c_char) -> *mut RawBpeLm;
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
    fn ore_session_set_active_threads(session: *mut RawSession, threads: c_int);
    fn ore_session_trim(session: *mut RawSession);
    fn ore_session_set_marks(session: *mut RawSession, enabled: c_int);
    fn ore_session_set_spelling(
        session: *mut RawSession,
        table: *const c_void,
        size: usize,
    ) -> c_int;
    fn ore_session_set_crossing_out(session: *mut RawSession, enabled: c_int);
    fn ore_session_set_listening_again(session: *mut RawSession, extra_ms: c_int);
    fn ore_run(session: *mut RawSession, samples: *const f32, n_samples: c_int) -> c_int;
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
    fn ore_word_at(session: *const RawSession, index: c_int, out: *mut RawWord) -> c_int;
    fn ore_score_span(
        session: *mut RawSession,
        text: *const c_char,
        t0_ms: i64,
        t1_ms: i64,
        out_score: *mut f32,
    ) -> c_int;
    fn ore_last_timings(session: *const RawSession, out: *mut RawTimings);
    fn ore_session_kernels(session: *const RawSession) -> *const c_char;
    fn ore_processor_kernels() -> *const c_char;
    fn ore_session_threads(session: *const RawSession) -> c_int;
    #[cfg(test)]
    fn ore_speaker_validate_bytes(bytes: *const u8, n_bytes: usize) -> c_int;
    fn ore_speaker_open(
        path: *const c_char,
        threads: c_int,
        error: *mut *const c_char,
    ) -> *mut RawSpeaker;
    fn ore_speaker_close(spk: *mut RawSpeaker);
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
    fn ore_speaker_build_fddt(
        spk: *mut RawSpeaker,
        samples: *const f32,
        n_samples: c_int,
        owner_embedding: *const f32,
        out_fddt: *mut f32,
        max_steps: c_int,
        out_n_steps: *mut c_int,
    ) -> c_int;
}

extern "C" fn abort_trampoline(user: *mut c_void) -> c_int {
    if user.is_null() {
        return 0;
    }
    let flag = unsafe { &*(user as *const AtomicBool) };
    if flag.load(Ordering::Relaxed) {
        1
    } else {
        0
    }
}

unsafe fn owned_cstr(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    CStr::from_ptr(ptr).to_string_lossy().into_owned()
}

// One session reads both dictation and other people's recordings. Rebuilding
// the engine's alphabet visits every token, so do it only on a change.
#[derive(Default)]
struct DeviceLanguages {
    codes: Vec<CString>,
    applied: Option<bool>,
}

impl DeviceLanguages {
    fn sync(&mut self, codes: Vec<CString>) {
        self.codes = codes;
        self.applied = None;
    }

    fn change_for(&mut self, from_microphone: bool) -> Option<&[CString]> {
        if self.applied == Some(from_microphone) {
            return None;
        }
        self.applied = Some(from_microphone);
        Some(if from_microphone { &self.codes } else { &[] })
    }
}

struct SessionInner {
    model: *mut RawModel,
    session: *mut RawSession,
    bpe_lm: *mut RawBpeLm,
    languages: DeviceLanguages,
}

unsafe impl Send for SessionInner {}

struct EngineHandle {
    inner: Mutex<SessionInner>,
    abort_flag: Arc<AtomicBool>,
}

struct SpeakerInner {
    speaker: *mut RawSpeaker,
}

unsafe impl Send for SpeakerInner {}

struct SpeakerHandle {
    inner: Mutex<SpeakerInner>,
}

impl Drop for SpeakerHandle {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.inner.lock() {
            unsafe {
                if !guard.speaker.is_null() {
                    ore_speaker_close(guard.speaker);
                    guard.speaker = std::ptr::null_mut();
                }
            }
        }
    }
}

impl Drop for EngineHandle {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.inner.lock() {
            unsafe {
                if !guard.session.is_null() {
                    ore_session_set_bpe_lm(guard.session, std::ptr::null(), 0.0, 0.0);
                    ore_session_set_abort(guard.session, None, std::ptr::null_mut());
                    ore_session_close(guard.session);
                    guard.session = std::ptr::null_mut();
                }
                if !guard.bpe_lm.is_null() {
                    ore_bpe_lm_close(guard.bpe_lm);
                    guard.bpe_lm = std::ptr::null_mut();
                }
                if !guard.model.is_null() {
                    ore_model_close(guard.model);
                    guard.model = std::ptr::null_mut();
                }
            }
        }
    }
}

// ---- JSON DTOs --------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TimedWordDto {
    pub text: String,
    pub t0_ms: i64,
    pub t1_ms: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct RecognizeResponse {
    status: String,
    text: String,
    words: Vec<TimedWordDto>,
    kernels: String,
    threads: i32,
    mel_ms: f64,
    encode_ms: f64,
    decode_ms: f64,
    used_speaker_conditioning: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ReplacementInput {
    #[serde(default)]
    id: String,
    spoken: String,
    written: String,
    #[serde(default = "default_true")]
    inflects: bool,
    #[serde(default)]
    no_acoustic_boost: bool,
    #[serde(default = "default_true")]
    allows_phonetic_matching: bool,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SnippetInput {
    #[serde(default)]
    id: String,
    trigger: String,
    expansion: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PipelineConfigInput {
    #[serde(default)]
    replacements: Vec<ReplacementInput>,
    #[serde(default)]
    snippets: Vec<SnippetInput>,
    #[serde(default)]
    words: Vec<TimedWordDto>,
    #[serde(default = "default_true")]
    include_starter: bool,
    #[serde(default = "default_true")]
    prose_mode: bool,
    #[serde(default = "default_true")]
    spoken_corrections: bool,
    #[serde(default)]
    allow_press_return: bool,
    #[serde(default)]
    tone_profile: Option<String>,
    /// What `nativeOwnNames` found.
    #[serde(default)]
    own_names: Vec<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct PipelineResponse {
    text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    trailing_command: Option<String>,
}

/// The person's own entries, without those that would do nothing.
fn replacements_in(inputs: Vec<ReplacementInput>) -> Vec<DictionaryReplacement> {
    let entries = inputs.into_iter().enumerate();
    entries
        .filter_map(|(idx, r)| {
            let spoken = r.spoken.trim().to_string();
            let written = r.written.trim().to_string();
            if spoken.is_empty() || written.is_empty() {
                return None;
            }
            let id = if r.id.is_empty() {
                format!("user-{idx}")
            } else {
                r.id
            };
            Some(DictionaryReplacement {
                id,
                spoken,
                written,
                inflects: r.inflects,
                no_acoustic_boost: r.no_acoustic_boost,
                allows_phonetic_matching: r.allows_phonetic_matching,
            })
        })
        .collect()
}

/// The person's snippets, without those that would do nothing.
fn snippets_in(inputs: Vec<SnippetInput>) -> Vec<VoiceSnippet> {
    let snippets = inputs.into_iter().enumerate();
    snippets
        .filter_map(|(idx, s)| {
            let trigger = s.trigger.trim().to_string();
            if trigger.is_empty() || s.expansion.is_empty() {
                return None;
            }
            Some(VoiceSnippet {
                id: if s.id.is_empty() {
                    format!("snip-{idx}")
                } else {
                    s.id
                },
                trigger,
                expansion: s.expansion,
            })
        })
        .collect()
}

/// What the entries and snippets of a pipeline's configuration look for, which the
/// engine has to leave as it hears it.
fn taught_in(config_json: &str) -> Result<Vec<(String, bool)>, String> {
    let cfg: PipelineConfigInput =
        serde_json::from_str(config_json).map_err(|e| format!("invalid config: {e}"))?;
    Ok(taught_forms_with_names(
        &replacements_in(cfg.replacements),
        &snippets_in(cfg.snippets),
        &cfg.own_names,
    ))
}

pub fn run_pipeline(raw_text: &str, config_json: &str) -> Result<String, String> {
    run_pipeline_with_acoustic(raw_text, config_json, None)
}

pub fn run_pipeline_with_acoustic(
    raw_text: &str,
    config_json: &str,
    scorer: Option<&dyn AcousticSpanScorer>,
) -> Result<String, String> {
    let cfg: PipelineConfigInput =
        serde_json::from_str(config_json).map_err(|e| format!("invalid config: {e}"))?;

    let mut replacements: Vec<DictionaryReplacement> = if cfg.include_starter {
        starter::developer()
    } else {
        Vec::new()
    };
    replacements.extend(replacements_in(cfg.replacements));
    let snippets = snippets_in(cfg.snippets);

    let tone_profile = parse_tone_profile(cfg.tone_profile.as_deref());
    if tone_profile == Some(ToneProfile::Literal) {
        let response = PipelineResponse {
            text: raw_text.to_string(),
            trailing_command: None,
        };
        return serde_json::to_string(&response).map_err(|e| e.to_string());
    }

    let timed_words: Vec<TimedWordSpan> = cfg
        .words
        .iter()
        .map(|w| TimedWordSpan {
            text: w.text.clone(),
            start_ms: w.t0_ms,
            end_ms: w.t1_ms,
        })
        .collect();
    let marked = paragraphs::mark(raw_text, &timed_words);
    let pipeline = TextPipeline {
        replacements,
        snippets,
        allow_press_return_command: cfg.allow_press_return,
        phonetic_matching: true,
        spoken_corrections: cfg.spoken_corrections,
        mode: if cfg.prose_mode && tone_profile != Some(ToneProfile::CodeTerminal) {
            PromptMode::Prose
        } else {
            PromptMode::Verbatim
        },
        context: ramble_text::DictationContext {
            use_built_in_pack: cfg.include_starter,
            own_names: cfg.own_names,
            ..Default::default()
        },
        tone_profile,
    };
    let output = if scorer.is_some() && !timed_words.is_empty() {
        pipeline.process_with_acoustic(&marked, &timed_words, scorer)
    } else {
        pipeline.process(&marked)
    };
    let trailing_command = output.command.map(|c| match c {
        TrailingCommand::PressReturn => "pressReturn".to_string(),
        TrailingCommand::NewLine => "newLine".to_string(),
    });
    let response = PipelineResponse {
        text: output.text.trim().to_string(),
        trailing_command,
    };
    serde_json::to_string(&response).map_err(|e| e.to_string())
}

// ---- Writing style and statistics -------------------------------------------

fn parse_tone_profile(raw: Option<&str>) -> Option<ToneProfile> {
    let normalized = raw?.trim().to_ascii_lowercase();
    match normalized.as_str() {
        "" | "none" => None,
        "casual" => Some(ToneProfile::Casual),
        "prose" | "auto" => Some(ToneProfile::Prose),
        "code" | "terminal" | "code_terminal" | "codeterminal" => Some(ToneProfile::CodeTerminal),
        "literal" => Some(ToneProfile::Literal),
        _ => None,
    }
}

// ---- JNI Helpers ------------------------------------------------------------

fn to_jstring(env: &mut JNIEnv, value: &str) -> jstring {
    env.new_string(value)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

fn throw_runtime(env: &mut JNIEnv, message: &str) {
    let _ = env.throw_new("java/lang/RuntimeException", message);
}

// ---- JNI Exports ------------------------------------------------------------

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeEngineVersion(
    mut env: JNIEnv,
    _class: JClass,
) -> jstring {
    let ver = unsafe { owned_cstr(ore_version()) };
    to_jstring(&mut env, &ver)
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeProcessorKernels(
    mut env: JNIEnv,
    _class: JClass,
) -> jstring {
    let kernels = unsafe { owned_cstr(ore_processor_kernels()) };
    to_jstring(&mut env, &kernels)
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeOpen(
    mut env: JNIEnv,
    _class: JClass,
    model_path: JString,
    threads: jint,
) -> jlong {
    let path: String = match env.get_string(&model_path) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid model path: {e}"));
            return 0;
        }
    };
    let c_path = match CString::new(path) {
        Ok(s) => s,
        Err(_) => {
            throw_runtime(&mut env, "model path contains NUL byte");
            return 0;
        }
    };

    match open_engine(&c_path, threads as c_int) {
        Ok(handle) => Box::into_raw(Box::new(handle)) as jlong,
        Err(message) => {
            throw_runtime(&mut env, &message);
            0
        }
    }
}

fn open_engine(path: &CStr, threads: c_int) -> Result<EngineHandle, String> {
    let mut error: *const c_char = std::ptr::null();
    let model = unsafe { ore_model_open(path.as_ptr(), &mut error) };
    if model.is_null() {
        let detail = unsafe { owned_cstr(error) };
        return Err(if detail.is_empty() {
            "the model file could not be opened".to_string()
        } else {
            detail
        });
    }

    let session = unsafe { ore_session_open(model, threads) };
    if session.is_null() {
        unsafe { ore_model_close(model) };
        return Err("not enough memory to start the recognizer".to_string());
    }
    unsafe { ore_session_set_spelling(session, SPELLING.as_ptr().cast(), SPELLING.len()) };

    let abort_flag = Arc::new(AtomicBool::new(false));
    unsafe {
        ore_session_set_abort(
            session,
            Some(abort_trampoline),
            Arc::as_ptr(&abort_flag) as *mut c_void,
        );
    }

    Ok(EngineHandle {
        inner: Mutex::new(SessionInner {
            model,
            session,
            bpe_lm: std::ptr::null_mut(),
            languages: DeviceLanguages::default(),
        }),
        abort_flag,
    })
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeClose(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle == 0 {
        return;
    }
    let boxed = unsafe { Box::from_raw(handle as *mut EngineHandle) };
    boxed.abort_flag.store(true, Ordering::Relaxed);
    drop(boxed);
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeAbort(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle == 0 {
        return;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    engine.abort_flag.store(true, Ordering::Relaxed);
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeClearAbort(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle == 0 {
        return;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    engine.abort_flag.store(false, Ordering::Relaxed);
}

/// The strings of a Java array, without those C cannot hold.
fn c_strings(env: &mut JNIEnv, array: &JObjectArray) -> Vec<CString> {
    let len = env.get_array_length(array).unwrap_or(0).max(0);
    let mut strings = Vec::with_capacity(len as usize);
    for i in 0..len {
        if let Ok(obj) = env.get_object_array_element(array, i) {
            let jstr = JString::from(obj);
            if let Ok(s) = env.get_string(&jstr) {
                let text: String = s.into();
                if let Ok(cs) = CString::new(text) {
                    strings.push(cs);
                }
            };
        }
    }
    strings
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetVocabulary(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    terms: JObjectArray,
) {
    if handle == 0 {
        return;
    }
    let cstrings = c_strings(&mut env, &terms);
    let ptrs: Vec<*const c_char> = cstrings.iter().map(|s| s.as_ptr()).collect();
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if let Ok(guard) = engine.inner.lock() {
        unsafe {
            if ptrs.is_empty() {
                ore_session_set_vocabulary(guard.session, std::ptr::null(), 0);
            } else {
                ore_session_set_vocabulary(guard.session, ptrs.as_ptr(), ptrs.len() as c_int);
            }
        }
    }
}

/// Tells the engine what the person's entries and snippets look for in its words. Without
/// memory for that it still knows what it knew before, and answers `false`.
fn set_taught(engine: &EngineHandle, forms: &[(String, bool)]) -> bool {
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
    let Ok(guard) = engine.inner.lock() else {
        return false;
    };
    // The engine copies every string it keeps.
    unsafe { ore_session_set_taught(guard.session, raw.as_ptr(), raw.len() as c_int) == ORE_OK }
}

/// `words_json` holds the replacements and snippets that `nativeProcessText` gets.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetTaught(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    words_json: JString,
) {
    if handle == 0 {
        return;
    }
    let json: String = env
        .get_string(&words_json)
        .map(Into::into)
        .unwrap_or_default();
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if !taught_in(&json).is_ok_and(|forms| set_taught(engine, &forms)) {
        throw_runtime(&mut env, "could not update the taught forms");
    }
}

/// Where the next clip was cut out of a longer recording.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetCut(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
    before: jboolean,
    after: jboolean,
) {
    if handle == 0 {
        return;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if let Ok(guard) = engine.inner.lock() {
        unsafe {
            ore_session_set_cut(guard.session, c_int::from(before), c_int::from(after));
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetLanguages(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    codes: JObjectArray,
) {
    if handle == 0 {
        return;
    }
    let codes = c_strings(&mut env, &codes);
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if let Ok(mut guard) = engine.inner.lock() {
        guard.languages.sync(codes);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetActiveThreads(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
    threads: jint,
) {
    if handle == 0 {
        return;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if let Ok(guard) = engine.inner.lock() {
        unsafe {
            ore_session_set_active_threads(guard.session, threads as c_int);
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetDecoderTuning(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
    beam_width: jint,
    blank_bias: jfloat,
    token_reward: jfloat,
) {
    if handle == 0 {
        return;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if let Ok(guard) = engine.inner.lock() {
        unsafe {
            ore_session_set_beam_width(guard.session, beam_width as c_int);
            ore_session_set_blank_bias(guard.session, blank_bias);
            ore_session_set_token_reward(guard.session, token_reward);
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSetBpeLm(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    lm_path: JString,
    weight: jfloat,
    token_bonus: jfloat,
) -> jboolean {
    if handle == 0 {
        return JNI_FALSE;
    }
    let path_opt: Option<String> = if lm_path.is_null() {
        None
    } else {
        match env.get_string(&lm_path) {
            Ok(s) => {
                let text: String = s.into();
                if text.is_empty() {
                    None
                } else {
                    Some(text)
                }
            }
            Err(_) => return JNI_FALSE,
        }
    };
    let engine = unsafe { &*(handle as *const EngineHandle) };
    let Ok(mut guard) = engine.inner.lock() else {
        return JNI_FALSE;
    };
    unsafe {
        ore_session_set_bpe_lm(guard.session, std::ptr::null(), 0.0, 0.0);
        if !guard.bpe_lm.is_null() {
            ore_bpe_lm_close(guard.bpe_lm);
            guard.bpe_lm = std::ptr::null_mut();
        }
    }
    let Some(path) = path_opt else {
        return JNI_TRUE;
    };
    if weight <= 0.0 {
        return JNI_TRUE;
    }
    let Ok(c_path) = CString::new(path) else {
        return JNI_FALSE;
    };
    let mut err: *const c_char = std::ptr::null();
    let lm = unsafe { ore_bpe_lm_open(c_path.as_ptr(), &mut err) };
    if lm.is_null() {
        return JNI_FALSE;
    }
    guard.bpe_lm = lm;
    unsafe {
        ore_session_set_bpe_lm(guard.session, lm, weight, token_bonus);
    }
    JNI_TRUE
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeTrim(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle == 0 {
        return;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    if let Ok(guard) = engine.inner.lock() {
        unsafe {
            ore_session_trim(guard.session);
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeHasSpeakerCond(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) -> jboolean {
    if handle == 0 {
        return JNI_FALSE;
    }
    let engine = unsafe { &*(handle as *const EngineHandle) };
    let supported = engine
        .inner
        .lock()
        .map(|g| !g.model.is_null() && unsafe { ore_model_has_speaker_cond(g.model) != 0 })
        .unwrap_or(false);
    if supported {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

fn recognize_with_optional_cond(
    engine: &EngineHandle,
    samples: &[f32],
    owner: Option<&[f32]>,
    fddt: Option<&[f32]>,
    marks: bool,
    from_microphone: bool,
) -> Result<RecognizeResponse, &'static str> {
    struct SpeakerCondReset(*mut RawSession);
    impl Drop for SpeakerCondReset {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    let _ =
                        ore_session_set_speaker_cond(self.0, std::ptr::null(), std::ptr::null(), 0);
                }
            }
        }
    }

    let mut guard = engine.inner.lock().map_err(|_| "engine mutex poisoned")?;
    if let Some(codes) = guard.languages.change_for(from_microphone) {
        let ptrs: Vec<_> = codes.iter().map(|s| s.as_ptr()).collect();
        if unsafe { ore_session_set_languages(guard.session, ptrs.as_ptr(), ptrs.len() as c_int) }
            != ORE_OK
        {
            guard.languages.applied = None;
        }
    }
    let _reset = SpeakerCondReset(guard.session);
    unsafe {
        let _ = ore_session_set_speaker_cond(guard.session, std::ptr::null(), std::ptr::null(), 0);
        // One session does both, so every run says it: words that are still being said go without.
        ore_session_set_marks(guard.session, c_int::from(marks));
        ore_session_set_crossing_out(guard.session, c_int::from(marks));
        ore_session_set_listening_again(guard.session, if marks { LISTENING_AGAIN_MS } else { 0 });
    }

    let mut applied_cond = false;
    if let Some(emb) = owner {
        let has_ts =
            !guard.model.is_null() && unsafe { ore_model_has_speaker_cond(guard.model) != 0 };
        if has_ts && emb.len() == ORE_SPEAKER_DIM {
            let (fddt_ptr, steps) = match fddt {
                Some(buf) if !buf.is_empty() && buf.len() % ORE_SPEAKER_FDDT_DIM == 0 => {
                    (buf.as_ptr(), (buf.len() / ORE_SPEAKER_FDDT_DIM) as c_int)
                }
                _ => (std::ptr::null(), 0),
            };
            let rc = unsafe {
                ore_session_set_speaker_cond(guard.session, emb.as_ptr(), fddt_ptr, steps)
            };
            if rc == ORE_OK {
                applied_cond = true;
            }
        }
    }

    let status = unsafe { ore_run(guard.session, samples.as_ptr(), samples.len() as c_int) };
    let kernels = unsafe { owned_cstr(ore_session_kernels(guard.session)) };
    let threads = unsafe { ore_session_threads(guard.session) };
    let mut timings = RawTimings {
        mel_ms: 0.0,
        encode_ms: 0.0,
        decode_ms: 0.0,
    };
    unsafe { ore_last_timings(guard.session, &mut timings) };

    let resp = match status {
        ORE_OK => {
            let text = unsafe { owned_cstr(ore_text(guard.session)) };
            let count = unsafe { ore_word_count(guard.session) };
            let mut words = Vec::with_capacity(usize::try_from(count).unwrap_or(0));
            for i in 0..count {
                let mut raw = RawWord {
                    text: std::ptr::null(),
                    t0_ms: 0,
                    t1_ms: 0,
                };
                if unsafe { ore_word_at(guard.session, i, &mut raw) } != 0 {
                    words.push(TimedWordDto {
                        text: unsafe { owned_cstr(raw.text) }.trim().to_string(),
                        t0_ms: raw.t0_ms,
                        t1_ms: raw.t1_ms,
                    });
                }
            }
            RecognizeResponse {
                status: "ok".into(),
                text,
                words,
                kernels,
                threads,
                mel_ms: timings.mel_ms,
                encode_ms: timings.encode_ms,
                decode_ms: timings.decode_ms,
                used_speaker_conditioning: applied_cond,
                error: None,
            }
        }
        ORE_ERR_ABORTED => RecognizeResponse {
            status: "aborted".into(),
            text: String::new(),
            words: Vec::new(),
            kernels,
            threads,
            mel_ms: timings.mel_ms,
            encode_ms: timings.encode_ms,
            decode_ms: timings.decode_ms,
            used_speaker_conditioning: false,
            error: Some("aborted".into()),
        },
        ORE_ERR_MEMORY => RecognizeResponse {
            status: "error".into(),
            text: String::new(),
            words: Vec::new(),
            kernels,
            threads,
            mel_ms: timings.mel_ms,
            encode_ms: timings.encode_ms,
            decode_ms: timings.decode_ms,
            used_speaker_conditioning: false,
            error: Some("not enough memory".into()),
        },
        _ => RecognizeResponse {
            status: "error".into(),
            text: String::new(),
            words: Vec::new(),
            kernels,
            threads,
            mel_ms: timings.mel_ms,
            encode_ms: timings.encode_ms,
            decode_ms: timings.decode_ms,
            used_speaker_conditioning: false,
            error: Some("the model cannot take this clip".into()),
        },
    };
    Ok(resp)
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeRecognize(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples_array: JFloatArray,
    marks: jboolean,
    from_microphone: jboolean,
) -> jstring {
    if handle == 0 {
        let resp = RecognizeResponse {
            status: "error".into(),
            text: String::new(),
            words: Vec::new(),
            kernels: String::new(),
            threads: 0,
            mel_ms: 0.0,
            encode_ms: 0.0,
            decode_ms: 0.0,
            used_speaker_conditioning: false,
            error: Some("engine handle is closed".into()),
        };
        return to_jstring(&mut env, &serde_json::to_string(&resp).unwrap_or_default());
    }

    let len = match env.get_array_length(&samples_array) {
        Ok(n) if n >= 0 => n as usize,
        _ => {
            throw_runtime(&mut env, "failed to read samples length");
            return std::ptr::null_mut();
        }
    };
    let mut samples = vec![0.0f32; len];
    if len > 0 {
        if let Err(e) = env.get_float_array_region(&samples_array, 0, &mut samples) {
            throw_runtime(&mut env, &format!("failed to copy audio samples: {e}"));
            return std::ptr::null_mut();
        }
    }

    let engine = unsafe { &*(handle as *const EngineHandle) };
    let resp = match recognize_with_optional_cond(
        engine,
        &samples,
        None,
        None,
        marks != JNI_FALSE,
        from_microphone != JNI_FALSE,
    ) {
        Ok(r) => r,
        Err(msg) => {
            throw_runtime(&mut env, msg);
            return std::ptr::null_mut();
        }
    };

    let json = serde_json::to_string(&resp).unwrap_or_default();
    to_jstring(&mut env, &json)
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeRecognizeWithSpeakerCond(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples_array: JFloatArray,
    owner_embedding: JFloatArray,
    fddt_array: JFloatArray,
) -> jstring {
    if handle == 0 {
        let resp = RecognizeResponse {
            status: "error".into(),
            text: String::new(),
            words: Vec::new(),
            kernels: String::new(),
            threads: 0,
            mel_ms: 0.0,
            encode_ms: 0.0,
            decode_ms: 0.0,
            used_speaker_conditioning: false,
            error: Some("engine handle is closed".into()),
        };
        return to_jstring(&mut env, &serde_json::to_string(&resp).unwrap_or_default());
    }

    let len = match env.get_array_length(&samples_array) {
        Ok(n) if n >= 0 => n as usize,
        _ => {
            throw_runtime(&mut env, "failed to read samples length");
            return std::ptr::null_mut();
        }
    };
    let mut samples = vec![0.0f32; len];
    if len > 0 {
        if let Err(e) = env.get_float_array_region(&samples_array, 0, &mut samples) {
            throw_runtime(&mut env, &format!("failed to copy audio samples: {e}"));
            return std::ptr::null_mut();
        }
    }

    let emb_len = env.get_array_length(&owner_embedding).unwrap_or(0).max(0) as usize;
    let mut owner = vec![0.0f32; emb_len];
    if emb_len > 0
        && env
            .get_float_array_region(&owner_embedding, 0, &mut owner)
            .is_err()
    {
        owner.clear();
    }

    let fddt_len = env.get_array_length(&fddt_array).unwrap_or(0).max(0) as usize;
    let mut fddt = vec![0.0f32; fddt_len];
    if fddt_len > 0
        && env
            .get_float_array_region(&fddt_array, 0, &mut fddt)
            .is_err()
    {
        fddt.clear();
    }

    let engine = unsafe { &*(handle as *const EngineHandle) };
    let resp = match recognize_with_optional_cond(
        engine,
        &samples,
        (owner.len() == ORE_SPEAKER_DIM).then_some(owner.as_slice()),
        (!fddt.is_empty()).then_some(fddt.as_slice()),
        true,
        true, // Voice Lock follows the microphone only.
    ) {
        Ok(r) => r,
        Err(msg) => {
            throw_runtime(&mut env, msg);
            return std::ptr::null_mut();
        }
    };

    let json = serde_json::to_string(&resp).unwrap_or_default();
    to_jstring(&mut env, &json)
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeProcessText(
    mut env: JNIEnv,
    _class: JClass,
    raw_text: JString,
    config_json: JString,
) -> jstring {
    let raw: String = match env.get_string(&raw_text) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid text: {e}"));
            return std::ptr::null_mut();
        }
    };
    let cfg: String = match env.get_string(&config_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid config json: {e}"));
            return std::ptr::null_mut();
        }
    };
    match run_pipeline(&raw, &cfg) {
        Ok(json) => to_jstring(&mut env, &json),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

/// The names in earlier dictations, newest first. Both are JSON lists.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeOwnNames(
    mut env: JNIEnv,
    _class: JClass,
    takes_json: JString,
) -> jstring {
    let takes: String = match env.get_string(&takes_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid takes: {e}"));
            return std::ptr::null_mut();
        }
    };
    match own_names(&takes) {
        Ok(json) => to_jstring(&mut env, &json),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

fn own_names(takes_json: &str) -> Result<String, String> {
    let takes: Vec<String> =
        serde_json::from_str(takes_json).map_err(|e| format!("invalid takes json: {e}"))?;
    serde_json::to_string(&ramble_text::own_names::found(&takes)).map_err(|e| e.to_string())
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeProcessTextWithEngine(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    raw_text: JString,
    config_json: JString,
) -> jstring {
    let raw: String = match env.get_string(&raw_text) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid text: {e}"));
            return std::ptr::null_mut();
        }
    };
    let cfg: String = match env.get_string(&config_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid config json: {e}"));
            return std::ptr::null_mut();
        }
    };
    let result = if handle == 0 {
        run_pipeline(&raw, &cfg)
    } else {
        let engine = unsafe { &*(handle as *const EngineHandle) };
        let scorer = |text: &str, start_ms: i64, end_ms: i64| -> Option<f32> {
            let c_text = CString::new(text).ok()?;
            let guard = engine.inner.lock().ok()?;
            if guard.session.is_null() {
                return None;
            }
            let mut score: f32 = 0.0;
            let status = unsafe {
                ore_score_span(guard.session, c_text.as_ptr(), start_ms, end_ms, &mut score)
            };
            if status == ORE_OK && score.is_finite() {
                Some(score)
            } else {
                None
            }
        };
        run_pipeline_with_acoustic(&raw, &cfg, Some(&scorer))
    };
    match result {
        Ok(json) => to_jstring(&mut env, &json),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

/// Whether the model's speech head hears anybody from `cut` on. `None` when it
/// cannot say: the model has no such head, or the look went wrong.
fn hears_speech_after(engine: &EngineHandle, samples: &[f32], cut: usize) -> Option<bool> {
    let guard = engine.inner.lock().ok()?;
    let step = usize::try_from(unsafe { ore_model_vad_frame_samples(guard.model) }).ok()?;
    if step == 0 {
        return None;
    }
    let mut speech = vec![0.0f32; samples.len() / step + 4];
    let mut count: c_int = 0;
    let status = unsafe {
        ore_session_vad_probs(
            guard.session,
            samples.as_ptr(),
            c_int::try_from(samples.len()).ok()?,
            speech.as_mut_ptr(),
            speech.len() as c_int,
            &mut count,
        )
    };
    let count = usize::try_from(count).ok()?;
    if status != ORE_OK || count > speech.len() {
        return None;
    }
    let threshold = unsafe { ore_model_vad_threshold(guard.model) };
    let after = speech[..count].get(cut / step..).unwrap_or_default();
    Some(after.iter().any(|p| *p >= threshold))
}

/// Whether nobody speaks in `samples` from `cut` on, by the rule of the Mac and
/// the desktop app: what is as loud as speech is speech, what is quieter than a
/// whisper is a room, and in between nothing may stand out from the room and
/// the speech head has to say that it hears nobody.
fn is_quiet_after(
    samples: &[f32],
    cut: usize,
    hears_speech: impl FnOnce() -> Option<bool>,
) -> bool {
    let peak = post_cut_peak(samples, cut);
    if peak < DEFAULT_NEURAL_VAD_FLOOR {
        return true;
    }
    peak < DEFAULT_SPEECH_PEAK && !stands_out_after(samples, cut) && hears_speech() == Some(false)
}

/// A retry needs positive evidence. The quiet-tail rule treats a missing
/// detector as possible speech, so its inverse is not enough.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeHasSpeechAfter(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples: JFloatArray,
    cut: jint,
) -> jboolean {
    let Some(engine) = (unsafe { (handle as *const EngineHandle).as_ref() }) else {
        return JNI_FALSE;
    };
    let total = env.get_array_length(&samples).unwrap_or(0).max(0) as usize;
    let mut heard = vec![0.0f32; total];
    if cut < 0 || env.get_float_array_region(&samples, 0, &mut heard).is_err() {
        return JNI_FALSE;
    }
    jboolean::from(hears_speech_after(engine, &heard, cut as usize) == Some(true))
}

/// What comes before `cut` in `samples` is what the speech head knows a voice
/// by. A `handle` of 0 leaves only the loudness to go by.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeIsQuietAfter(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples: JFloatArray,
    cut: jint,
) -> jboolean {
    let total = env.get_array_length(&samples).unwrap_or(0).max(0) as usize;
    let mut heard = vec![0.0f32; total];
    if cut < 0 || env.get_float_array_region(&samples, 0, &mut heard).is_err() {
        return JNI_FALSE;
    }
    let engine = unsafe { (handle as *const EngineHandle).as_ref() };
    let cut = cut as usize;
    jboolean::from(is_quiet_after(&heard, cut, || {
        hears_speech_after(engine?, &heard, cut)
    }))
}

// ---- Pause-only SpeechSegmenter JNI bridge (shared with ramble-core) --------

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSegmenterCreate(
    _env: JNIEnv,
    _class: JClass,
    sample_rate: jint,
) -> jlong {
    let rate = if sample_rate > 0 {
        sample_rate as u32
    } else {
        16_000
    };
    let seg = Box::new(Mutex::new(SpeechSegmenter::new(rate)));
    Box::into_raw(seg) as jlong
}

/// A decision in one number: which one in the upper half, and in the lower half
/// how many of the waiting samples it is about.
fn packed(event: SegmenterEvent) -> jlong {
    let (kind, samples) = match event {
        SegmenterEvent::None => (0, 0),
        SegmenterEvent::Commit { cut_offset } => (1, cut_offset),
        SegmenterEvent::StartSpeculative { end_offset } => (2, end_offset),
        SegmenterEvent::CancelSpeculative => (3, 0),
    };
    kind << 32 | samples as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSegmenterObserve(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
    peak: jfloat,
    count: jint,
) -> jlong {
    if handle == 0 || count < 0 {
        return packed(SegmenterEvent::None);
    }
    let seg = unsafe { &*(handle as *const Mutex<SpeechSegmenter>) };
    let mut guard = seg.lock().unwrap_or_else(|e| e.into_inner());
    packed(guard.observe_event(peak, count as usize))
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSegmenterReset(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle == 0 {
        return;
    }
    let seg = unsafe { &*(handle as *const Mutex<SpeechSegmenter>) };
    let mut guard = seg.lock().unwrap_or_else(|e| e.into_inner());
    guard.reset();
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSegmenterClose(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle != 0 {
        let _ = unsafe { Box::from_raw(handle as *mut Mutex<SpeechSegmenter>) };
    }
}

/// What a dictation is multiplied by for the engine: 1 unless its voice is
/// quiet and the room quieter still (`ramble_audio::quiet`).
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeQuietGain(
    mut env: JNIEnv,
    _class: JClass,
    samples: JFloatArray,
) -> jfloat {
    let total = env.get_array_length(&samples).unwrap_or(0).max(0) as usize;
    let mut heard = vec![0.0f32; total];
    if let Err(e) = env.get_float_array_region(&samples, 0, &mut heard) {
        throw_runtime(&mut env, &format!("failed to read audio samples: {e}"));
        return 1.0;
    }
    let mut envelope = Envelope::default();
    heard.iter().for_each(|x| envelope.push(*x));
    quiet::quiet_dictation_gain(envelope)
}

/// Raise a piece of a dictation, in place, by the dictation's own gain.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeRaise(
    mut env: JNIEnv,
    _class: JClass,
    samples: JFloatArray,
    gain: jfloat,
) {
    let total = env.get_array_length(&samples).unwrap_or(0).max(0) as usize;
    let mut piece = vec![0.0f32; total];
    let raised = env
        .get_float_array_region(&samples, 0, &mut piece)
        .and_then(|()| {
            quiet::raise(&mut piece, gain);
            env.set_float_array_region(&samples, 0, &piece)
        });
    if let Err(e) = raised {
        throw_runtime(&mut env, &format!("failed to raise audio samples: {e}"));
    }
}

/// How loud a recording is, heard a stretch at a time: no stretch of it stays here.
#[derive(Default)]
struct Loudness {
    envelope: Envelope,
    samples: usize,
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeLoudnessCreate(
    _env: JNIEnv,
    _class: JClass,
) -> jlong {
    Box::into_raw(Box::<Loudness>::default()) as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeLoudnessAdd(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples: JFloatArray,
) {
    if handle == 0 {
        return;
    }
    let total = env.get_array_length(&samples).unwrap_or(0).max(0) as usize;
    let mut stretch = vec![0.0f32; total];
    if let Err(e) = env.get_float_array_region(&samples, 0, &mut stretch) {
        throw_runtime(&mut env, &format!("failed to read audio samples: {e}"));
        return;
    }
    let heard = unsafe { &mut *(handle as *mut Loudness) };
    stretch.iter().for_each(|x| heard.envelope.push(*x));
    heard.samples += total;
}

/// [`quiet::quiet_dictation_gain`] of everything heard. Ends the listening.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeLoudnessGain(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) -> jfloat {
    if handle == 0 {
        return 1.0;
    }
    let heard = unsafe { Box::from_raw(handle as *mut Loudness) };
    quiet::quiet_dictation_gain(heard.envelope)
}

/// Where each piece of what was heard ends, cut at the recording's own pauses
/// so that none is longer than the engine takes at once: 30 s. Ends the listening.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeLoudnessPieceEnds(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
) -> jintArray {
    if handle == 0 {
        return std::ptr::null_mut();
    }
    let heard = unsafe { Box::from_raw(handle as *mut Loudness) };
    let ends: Vec<jint> = pieces_of(&heard.envelope.finish(), heard.samples, 30)
        .into_iter()
        .map(|piece| piece.end as jint)
        .collect();
    match env.new_int_array(ends.len() as jint) {
        Ok(out) => {
            let _ = env.set_int_array_region(&out, 0, &ends);
            out.into_raw()
        }
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeLoudnessClose(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle != 0 {
        drop(unsafe { Box::from_raw(handle as *mut Loudness) });
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeTailStart(
    env: JNIEnv,
    _class: JClass,
    total_samples: jint,
    segment_counts: JIntArray,
    min_tail_samples: jint,
) -> jintArray {
    let len = match env.get_array_length(&segment_counts) {
        Ok(l) if l >= 0 => l as usize,
        _ => 0,
    };
    let mut raw_counts = vec![0i32; len];
    if len > 0 {
        let _ = env.get_int_array_region(&segment_counts, 0, &mut raw_counts);
    }
    let counts: Vec<usize> = raw_counts.into_iter().map(|c| c.max(0) as usize).collect();
    let (kept, tail_start) = tail_start_after_segments(
        total_samples.max(0) as usize,
        &counts,
        min_tail_samples.max(0) as usize,
    );
    match env.new_int_array(2) {
        Ok(out) => {
            let _ = env.set_int_array_region(&out, 0, &[kept as jint, tail_start as jint]);
            out.into_raw()
        }
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSpeakerOpen(
    mut env: JNIEnv,
    _class: JClass,
    model_path: JString,
    threads: jint,
) -> jlong {
    let path: String = match env.get_string(&model_path) {
        Ok(s) => s.into(),
        Err(_) => return 0,
    };
    let c_path = match CString::new(path) {
        Ok(s) => s,
        Err(_) => return 0,
    };
    let mut error: *const c_char = std::ptr::null();
    let speaker = unsafe { ore_speaker_open(c_path.as_ptr(), threads as c_int, &mut error) };
    if speaker.is_null() {
        return 0;
    }
    let handle = Box::new(SpeakerHandle {
        inner: Mutex::new(SpeakerInner { speaker }),
    });
    Box::into_raw(handle) as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSpeakerClose(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle != 0 {
        let _ = unsafe { Box::from_raw(handle as *mut SpeakerHandle) };
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSpeakerEmbed(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples: JFloatArray,
) -> jfloatArray {
    if handle == 0 {
        return std::ptr::null_mut();
    }
    let len = match env.get_array_length(&samples) {
        Ok(l) if l > 0 => l as usize,
        _ => return std::ptr::null_mut(),
    };
    let mut pcm = vec![0.0f32; len];
    if env.get_float_array_region(&samples, 0, &mut pcm).is_err() {
        return std::ptr::null_mut();
    }
    let spk = unsafe { &*(handle as *const SpeakerHandle) };
    let guard = spk.inner.lock().unwrap_or_else(|e| e.into_inner());
    if guard.speaker.is_null() {
        return std::ptr::null_mut();
    }
    let mut emb = vec![0.0f32; ORE_SPEAKER_DIM];
    let rc = unsafe {
        ore_speaker_embed(
            guard.speaker,
            pcm.as_ptr(),
            len as c_int,
            0,
            emb.as_mut_ptr(),
        )
    };
    drop(guard);
    if rc != ORE_OK {
        return std::ptr::null_mut();
    }
    match env.new_float_array(ORE_SPEAKER_DIM as i32) {
        Ok(out) => {
            if env.set_float_array_region(&out, 0, &emb).is_ok() {
                out.into_raw()
            } else {
                std::ptr::null_mut()
            }
        }
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSpeakerScan(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples: JFloatArray,
    owner_embedding: JFloatArray,
) -> jfloatArray {
    if handle == 0 {
        return std::ptr::null_mut();
    }
    let n_samples = match env.get_array_length(&samples) {
        Ok(l) if l > 0 => l as usize,
        _ => return std::ptr::null_mut(),
    };
    let emb_len = match env.get_array_length(&owner_embedding) {
        Ok(l) if l as usize == ORE_SPEAKER_DIM => l as usize,
        _ => return std::ptr::null_mut(),
    };
    let mut pcm = vec![0.0f32; n_samples];
    let mut owner = vec![0.0f32; emb_len];
    if env.get_float_array_region(&samples, 0, &mut pcm).is_err()
        || env
            .get_float_array_region(&owner_embedding, 0, &mut owner)
            .is_err()
    {
        return std::ptr::null_mut();
    }

    let max_steps = (n_samples / ORE_SPEAKER_STEP_SAMPLES)
        .saturating_add(8)
        .max(16);
    let mut whole_sim: f32 = 0.0;
    let mut curve = vec![0.0f32; max_steps];
    let mut n_steps: c_int = 0;

    let spk = unsafe { &*(handle as *const SpeakerHandle) };
    let guard = spk.inner.lock().unwrap_or_else(|e| e.into_inner());
    if guard.speaker.is_null() {
        return std::ptr::null_mut();
    }
    let rc = unsafe {
        ore_speaker_scan(
            guard.speaker,
            pcm.as_ptr(),
            n_samples as c_int,
            owner.as_ptr(),
            ORE_SPEAKER_DEFAULT_CMVN,
            ORE_SPEAKER_DEFAULT_WIN,
            &mut whole_sim,
            curve.as_mut_ptr(),
            max_steps as c_int,
            &mut n_steps,
        )
    };
    drop(guard);
    if rc != ORE_OK || n_steps <= 0 {
        return std::ptr::null_mut();
    }
    let actual_steps = (n_steps as usize).min(max_steps);
    let mut packed = Vec::with_capacity(1 + actual_steps);
    packed.push(whole_sim);
    packed.extend_from_slice(&curve[..actual_steps]);

    match env.new_float_array(packed.len() as i32) {
        Ok(out) => {
            if env.set_float_array_region(&out, 0, &packed).is_ok() {
                out.into_raw()
            } else {
                std::ptr::null_mut()
            }
        }
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSpeakerBuildFddt(
    env: JNIEnv,
    _class: JClass,
    handle: jlong,
    samples: JFloatArray,
    owner_embedding: JFloatArray,
) -> jfloatArray {
    if handle == 0 {
        return std::ptr::null_mut();
    }
    let n_samples = match env.get_array_length(&samples) {
        Ok(l) if l > 0 => l as usize,
        _ => return std::ptr::null_mut(),
    };
    let emb_len = match env.get_array_length(&owner_embedding) {
        Ok(l) if l as usize == ORE_SPEAKER_DIM => l as usize,
        _ => return std::ptr::null_mut(),
    };
    let mut pcm = vec![0.0f32; n_samples];
    let mut owner = vec![0.0f32; emb_len];
    if env.get_float_array_region(&samples, 0, &mut pcm).is_err()
        || env
            .get_float_array_region(&owner_embedding, 0, &mut owner)
            .is_err()
    {
        return std::ptr::null_mut();
    }

    let mut max_steps = (n_samples / ORE_SPEAKER_STEP_SAMPLES)
        .saturating_add(8)
        .max(16);
    let mut out_fddt = vec![0.0f32; max_steps * ORE_SPEAKER_FDDT_DIM];
    let mut n_steps: c_int = 0;

    let spk = unsafe { &*(handle as *const SpeakerHandle) };
    let guard = spk.inner.lock().unwrap_or_else(|e| e.into_inner());
    if guard.speaker.is_null() {
        return std::ptr::null_mut();
    }
    let mut rc = unsafe {
        ore_speaker_build_fddt(
            guard.speaker,
            pcm.as_ptr(),
            n_samples as c_int,
            owner.as_ptr(),
            out_fddt.as_mut_ptr(),
            max_steps as c_int,
            &mut n_steps,
        )
    };
    if rc == ORE_OK && n_steps > 0 && (n_steps as usize) > max_steps {
        max_steps = n_steps as usize;
        out_fddt.resize(max_steps * ORE_SPEAKER_FDDT_DIM, 0.0);
        rc = unsafe {
            ore_speaker_build_fddt(
                guard.speaker,
                pcm.as_ptr(),
                n_samples as c_int,
                owner.as_ptr(),
                out_fddt.as_mut_ptr(),
                max_steps as c_int,
                &mut n_steps,
            )
        };
    }
    drop(guard);
    if rc != ORE_OK || n_steps < 0 {
        return std::ptr::null_mut();
    }
    let actual_len = (n_steps as usize).min(max_steps) * ORE_SPEAKER_FDDT_DIM;
    out_fddt.truncate(actual_len);
    match env.new_float_array(out_fddt.len() as i32) {
        Ok(out) => {
            if out_fddt.is_empty() || env.set_float_array_region(&out, 0, &out_fddt).is_ok() {
                out.into_raw()
            } else {
                std::ptr::null_mut()
            }
        }
        Err(_) => std::ptr::null_mut(),
    }
}

// ---- Writing style, shapes, search and statistics ----------------------------

/// The words of `text` in the shape `recipe`, by the rules every app shares.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeShape(
    mut env: JNIEnv,
    _class: JClass,
    text: JString,
    recipe: JString,
) -> jstring {
    let (Ok(text), Ok(recipe)) = (
        env.get_string(&text).map(String::from),
        env.get_string(&recipe).map(String::from),
    ) else {
        throw_runtime(&mut env, "invalid text to shape");
        return std::ptr::null_mut();
    };
    match ramble_text::shape::Recipe::named(&recipe) {
        Some(recipe) => to_jstring(&mut env, &ramble_text::shape::shape(&text, recipe)),
        None => {
            throw_runtime(&mut env, "unknown shape");
            std::ptr::null_mut()
        }
    }
}

/// Everything that was said, searched. What was found comes back as JSON.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeFindJson(
    mut env: JNIEnv,
    _class: JClass,
    documents_json: JString,
    query: JString,
) -> jstring {
    let (Ok(documents), Ok(query)) = (
        env.get_string(&documents_json).map(String::from),
        env.get_string(&query).map(String::from),
    ) else {
        throw_runtime(&mut env, "invalid search");
        return std::ptr::null_mut();
    };
    match ramble_recall::find_json(&documents, &query) {
        Ok(found) => to_jstring(&mut env, &found),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid search documents: {e}"));
            std::ptr::null_mut()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn files_clear_device_languages_until_the_next_dictation() {
        let tags = vec![CString::new("en-US").unwrap(), CString::new("ru").unwrap()];
        let mut languages = DeviceLanguages::default();
        languages.sync(tags.clone());
        assert_eq!(languages.change_for(true), Some(tags.as_slice()));
        assert_eq!(languages.change_for(false), Some([].as_slice()));
        assert_eq!(languages.change_for(false), None);
        // A vocabulary sync may arrive between two pieces of the same file.
        let updated = vec![CString::new("cs").unwrap()];
        languages.sync(updated.clone());
        assert_eq!(languages.change_for(false), Some([].as_slice()));
        assert_eq!(languages.change_for(true), Some(updated.as_slice()));
        assert_eq!(languages.change_for(true), None);
    }

    #[test]
    fn pipeline_cleans_fillers_and_applies_dictionary_and_snippets() {
        let cfg = r#"{
            "replacements": [{"spoken": "open ramble", "written": "OpenRamble"}],
            "snippets": [{"trigger": "my site", "expansion": "https://waiwai.is/ramble"}],
            "words": [],
            "includeStarter": true,
            "proseMode": true,
            "spokenCorrections": true
        }"#;
        let out = run_pipeline("Um, open ramble is at my site.", cfg).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["text"], "OpenRamble is at https://waiwai.is/ramble");
    }

    /// From sound to the finished text, with a tiny model that hears the same sentence in
    /// any sound (`engine/tests/saying_model.py`). `words` is what Kotlin hands over.
    fn dictate(engine: &EngineHandle, words: &str, from_microphone: bool) -> String {
        assert!(set_taught(engine, &taught_in(words).unwrap()));
        let mut noise = 1u32;
        let sound: Vec<f32> = (0..48_000)
            .map(|_| {
                noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                (noise >> 16) as f32 / 65_536.0 * 0.4 - 0.2
            })
            .collect();
        let heard = recognize_with_optional_cond(engine, &sound, None, None, true, from_microphone)
            .unwrap();
        assert_eq!(heard.status, "ok");
        if words.contains("trigger") {
            assert!(heard.text.contains("на скрам в"));
        }
        let finished = run_pipeline(&heard.text, words).unwrap();
        let finished: serde_json::Value = serde_json::from_str(&finished).unwrap();
        finished["text"].as_str().unwrap().to_string()
    }

    #[test]
    fn imports_keep_taught_words_when_keyboard_languages_are_cleared() {
        let model = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../engine/tests/saying.gguf"
        );
        let engine = open_engine(&CString::new(model).unwrap(), 1).unwrap();
        engine.inner.lock().unwrap().languages.sync(vec![
            CString::new("ru").unwrap(),
            CString::new("en").unwrap(),
        ]);
        let words = r#"{"replacements": [{"spoken": "клод", "written": "Claude"}]}"#;
        for microphone in [true, false, true] {
            assert_eq!(
                dictate(&engine, words, microphone),
                "Time покажи Claude и digital у Claude на scrum в real"
            );
            assert_eq!(
                engine.inner.lock().unwrap().languages.applied,
                Some(microphone)
            );
        }
    }

    #[test]
    fn what_a_person_taught_arrives_from_sound_to_text() {
        let model = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../engine/tests/saying.gguf"
        );
        let engine = open_engine(&CString::new(model).unwrap(), 1).unwrap();
        // The engine hears "клод" and "скрам", and people type "cloud" and "scrum".
        assert_eq!(
            dictate(&engine, "{}", true),
            "Time покажи cloud и digital у Cloud на scrum в real"
        );
        for config in [
            r#"{"replacements":[{"spoken":"Claude","written":"Claude"}]}"#,
            r#"{"ownNames":["Claude"]}"#,
        ] {
            assert_eq!(
                dictate(&engine, config, true),
                "Time покажи Claude и digital у Claude на scrum в real"
            );
        }
        let word = r#"{"replacements": [
            {"id": "", "spoken": "клод", "written": "Claude", "noAcousticBoost": true},
            {"id": "", "spoken": "реал", "written": " "}
        ]}"#;
        assert_eq!(
            dictate(&engine, word, true),
            "Time покажи Claude и digital у Claude на scrum в real"
        );
        let snippet = r#"{"snippets": [
            {"id": "", "trigger": "Скрам", "expansion": "https://meet.example/scrum"},
            {"id": "", "trigger": "диджитал", "expansion": ""}
        ]}"#;
        assert_eq!(
            dictate(&engine, snippet, true),
            "Time покажи cloud и digital у Cloud на https://meet.example/scrum в real"
        );
        assert_eq!(
            dictate(&engine, "{}", true),
            "Time покажи cloud и digital у Cloud на scrum в real",
            "a deleted word is forgotten"
        );
    }

    #[test]
    fn every_decision_of_the_segmenter_arrives() {
        let mut segmenter = SpeechSegmenter::new(16_000);
        let mut hear = |peak: f32, times: usize| -> Vec<(i64, i64)> {
            (0..times)
                .map(|_| packed(segmenter.observe_event(peak, 1_600)))
                .filter(|event| *event != 0)
                .map(|event| (event >> 32, event & 0xffff_ffff))
                .collect()
        };
        assert_eq!(hear(0.3, 30), []);
        assert_eq!(hear(0.0, 6), [(2, 54_400)], "3 s and 0.4 s of the pause");
        assert_eq!(hear(0.3, 120), [(3, 0)]);
        assert_eq!(
            hear(0.0, 7),
            [(2, 256_000), (1, 255_200)],
            "15.6 s are enough for a phrase"
        );
    }

    /// Two seconds of speech and one second of a room with a fan, 0.4 s of it
    /// before the cut, and in the rest a tone of `ms` at `level`.
    fn ending(level: f32, ms: usize) -> (Vec<f32>, usize) {
        let mut noise = 1u32;
        let samples = (0..48_000usize).map(|at| {
            noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let fan = (noise >> 16) as f32 / 65_536.0 * 0.006 - 0.003;
            let tone = (at as f32 * 0.2).sin();
            match at {
                0..32_000 => fan + 0.3 * tone,
                _ if (40_000..40_000 + ms * 16).contains(&at) => fan + level * tone,
                _ => fan,
            }
        });
        (samples.collect(), 38_400)
    }

    #[test]
    fn what_stands_out_from_the_room_is_no_quiet_room() {
        let is_quiet = |level: f32, ms: usize, head: Option<bool>| {
            let (samples, cut) = ending(level, ms);
            is_quiet_after(&samples, cut, || head)
        };
        assert!(is_quiet(0.0, 0, Some(false)), "a room with a fan");
        assert!(is_quiet(0.012, 40, Some(false)), "a tap on the phone");
        assert!(
            !is_quiet(0.012, 250, Some(false)),
            "a soft word that the speech head misses"
        );
        assert!(!is_quiet(0.0, 0, Some(true)), "the speech head hears one");
        assert!(!is_quiet(0.0, 0, None), "nobody can say that it is a room");
    }

    #[test]
    fn a_soft_last_word_is_no_quiet_room() {
        let is_quiet = |level: f32, cut: usize| {
            let samples = [vec![0.3; 32_000], vec![level; 16_000]].concat();
            is_quiet_after(&samples, cut, || None)
        };
        assert!(is_quiet(0.001, 32_000));
        assert!(!is_quiet(0.001, 31_000));
        assert!(!is_quiet(0.05, 32_000));
        assert!(
            !is_quiet(0.01, 32_000),
            "nobody can say that it is not a whisper"
        );
        assert!(is_quiet(0.3, 48_000), "nothing is left");
    }

    #[test]
    fn paragraph_breaks_split_after_long_pause() {
        let words = vec![
            TimedWordDto {
                text: "First.".into(),
                t0_ms: 0,
                t1_ms: 400,
            },
            TimedWordDto {
                text: "Second.".into(),
                t0_ms: 2500,
                t1_ms: 2900,
            },
        ];
        let out = run_pipeline(
            "First. Second.",
            &serde_json::json!({
                "words": words,
                "includeStarter": false,
                "proseMode": true
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["text"], "First.\n\nSecond.");
    }

    #[test]
    fn scratch_that_removes_previous_sentence() {
        let out = run_pipeline(
            "Buy milk. Scratch that. Buy oats.",
            r#"{"includeStarter":false}"#,
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["text"], "Buy oats.");
    }

    fn written(raw: &str) -> String {
        let cfg = r#"{"includeStarter":false,"proseMode":true,"spokenCorrections":true}"#;
        let out = run_pipeline(raw, cfg).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        v["text"].as_str().unwrap().to_string()
    }

    /// The app's own text names these phrases to the person (Settings, How it
    /// works, the walkthrough). Each one has to do what the text says.
    #[test]
    fn every_phrase_the_app_names_works() {
        for phrase in [
            "Scratch that",
            "Отмени последнее",
            "Удали последнее",
            "Сотри последнее",
            "Забудь это",
        ] {
            assert_eq!(
                written(&format!("Buy milk. {phrase}. Buy oats.")),
                "Buy oats.",
                "{phrase}"
            );
        }
        for phrase in ["New paragraph", "Новый абзац"] {
            assert_eq!(
                written(&format!("First. {phrase}. Second.")),
                "First.\n\nSecond.",
                "{phrase}"
            );
        }
        for phrase in ["Bullet point", "New bullet", "Новый пункт", "Буллет"] {
            assert_eq!(
                written(&format!("To buy. {phrase} milk. {phrase} oats.")),
                "To buy.\n- Milk.\n- Oats.",
                "{phrase}"
            );
        }
    }

    #[test]
    fn speaker_c_symbols_link_and_reject_corrupt_or_missing_weights() {
        let junk = [0u8; 64];
        assert_eq!(
            unsafe { ore_speaker_validate_bytes(junk.as_ptr(), junk.len()) },
            0
        );
        let missing = CString::new("/nonexistent/openramble/weight.bin").unwrap();
        let mut err: *const c_char = std::ptr::null();
        let ptr = unsafe { ore_speaker_open(missing.as_ptr(), 1, &mut err) };
        assert!(ptr.is_null());
    }

    #[test]
    fn every_style_but_literal_starts_with_a_capital() {
        for (style, said, written) in [
            (
                "casual",
                "Hello there. OpenRamble works.",
                "Hello there. OpenRamble works",
            ),
            ("casual", "well done, i think so", "Well done, I think so"),
            (
                "prose",
                "hello there. second one.",
                "Hello there. Second one.",
            ),
            ("code_terminal", "look at the tests.", "Look at the tests"),
            ("literal", "raw AS spoken.", "raw AS spoken."),
        ] {
            let out = run_pipeline(
                said,
                &serde_json::json!({ "proseMode": true, "toneProfile": style }).to_string(),
            )
            .unwrap();
            let v: serde_json::Value = serde_json::from_str(&out).unwrap();
            assert_eq!(v["text"], written, "{style}");
        }
    }

    #[test]
    fn literal_tone_profile_bypasses_cleanup_and_paragraph_marking() {
        let words = vec![
            TimedWordDto {
                text: "Um,".into(),
                t0_ms: 0,
                t1_ms: 200,
            },
            TimedWordDto {
                text: "buy.".into(),
                t0_ms: 250,
                t1_ms: 500,
            },
            TimedWordDto {
                text: "Scratch".into(),
                t0_ms: 3000,
                t1_ms: 3400,
            },
            TimedWordDto {
                text: "that.".into(),
                t0_ms: 3450,
                t1_ms: 3700,
            },
        ];
        let raw = "Um,  buy. Scratch that.";
        let out = run_pipeline(
            raw,
            &serde_json::json!({
                "words": words,
                "includeStarter": true,
                "proseMode": true,
                "spokenCorrections": true,
                "toneProfile": "literal"
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["text"], raw);
    }

    #[test]
    fn code_terminal_tone_profile_forces_verbatim_no_paragraph_breaks() {
        let words = vec![
            TimedWordDto {
                text: "First.".into(),
                t0_ms: 0,
                t1_ms: 400,
            },
            TimedWordDto {
                text: "Second.".into(),
                t0_ms: 2500,
                t1_ms: 2900,
            },
        ];
        let out = run_pipeline(
            "First. Second.",
            &serde_json::json!({
                "words": words,
                "includeStarter": false,
                "proseMode": true,
                "toneProfile": "code_terminal"
            })
            .to_string(),
        )
        .unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["text"], "First. Second");
    }
}
