//! JNI bridge for OpenRamble on Android.
//!
//! Exposes OpenRamble's C speech recognition engine (`engine/`) and shared
//! conformance-tested text pipeline (`core/ramble-text`) to Kotlin as a single
//! shared library (`libopenramble_android.so`). Zero network, zero telemetry.

use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use jni::objects::{JClass, JFloatArray, JIntArray, JObjectArray, JString};
use jni::sys::{
    jboolean, jfloat, jfloatArray, jint, jintArray, jlong, jstring, JNI_FALSE, JNI_TRUE,
};
use jni::JNIEnv;
use ramble_audio::pauses::{pieces_of, Envelope};
use ramble_core::segmenter::{tail_start_after_segments, SpeechSegmenter};
use ramble_history::continuity::{ContinuityBundle, ContinuityPayload};
use ramble_history::markdown_vault::{
    render_daily_log_entry, render_take_markdown, VaultTakeMetadata,
};
use ramble_history::stats::RambleStats;
use ramble_text::dictionary::DictionaryReplacement;
use ramble_text::pipeline::{TextPipeline, TrailingCommand, PARAGRAPH_MARK};
use ramble_text::span;
use ramble_text::tone::{self, ToneProfile};
use ramble_text::{starter, AcousticSpanScorer, PromptMode, TimedWordSpan, VoiceSnippet};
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

const ORE_OK: c_int = 0;
const ORE_ERR_MEMORY: c_int = 2;
const ORE_ERR_ABORTED: c_int = 3;
const ORE_SPEAKER_DIM: usize = 256;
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
    fn ore_run(session: *mut RawSession, samples: *const f32, n_samples: c_int) -> c_int;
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

struct SessionInner {
    model: *mut RawModel,
    session: *mut RawSession,
    bpe_lm: *mut RawBpeLm,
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
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct PipelineResponse {
    text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    trailing_command: Option<String>,
}

// ---- ParagraphBreaks port (matches DictationCore/ParagraphBreaks.swift) -----

const MINIMUM_PARAGRAPH_PAUSE_MS: f64 = 1000.0;

fn spoken_length_ms(word: &str) -> f64 {
    let letters = word.chars().filter(|c| c.is_alphabetic()).count() as f64;
    250.0 + 70.0 * letters
}

fn ends_sentence(token: &str) -> bool {
    matches!(token.chars().last(), Some('.' | '!' | '?' | '…'))
}

pub fn mark_paragraph_breaks(text: &str, words: &[TimedWordDto]) -> String {
    let tokens: Vec<&str> = text.split_whitespace().collect();
    if tokens.len() <= 1 || tokens.len() != words.len() {
        return text.to_string();
    }
    if !tokens
        .iter()
        .zip(words.iter())
        .all(|(t, w)| *t == w.text.trim())
    {
        return text.to_string();
    }

    let mut result = String::with_capacity(text.len() + 16);
    result.push_str(tokens[0]);
    let mut changed = false;
    for i in 1..tokens.len() {
        let prev = &words[i - 1];
        let pause_ms = (words[i].t0_ms - prev.t0_ms) as f64 - spoken_length_ms(&prev.text);
        if ends_sentence(tokens[i - 1]) && pause_ms >= MINIMUM_PARAGRAPH_PAUSE_MS {
            result.push(PARAGRAPH_MARK);
            changed = true;
        } else {
            result.push(' ');
        }
        result.push_str(tokens[i]);
    }
    if changed {
        result
    } else {
        text.to_string()
    }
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
    for (idx, r) in cfg.replacements.into_iter().enumerate() {
        let spoken = r.spoken.trim().to_string();
        let written = r.written.trim().to_string();
        if spoken.is_empty() || written.is_empty() {
            continue;
        }
        let id = if r.id.is_empty() {
            format!("user-{idx}")
        } else {
            r.id
        };
        replacements.push(DictionaryReplacement {
            id,
            spoken,
            written,
            inflects: r.inflects,
            no_acoustic_boost: r.no_acoustic_boost,
            allows_phonetic_matching: r.allows_phonetic_matching,
        });
    }

    let snippets: Vec<VoiceSnippet> = cfg
        .snippets
        .into_iter()
        .enumerate()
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
        .collect();

    let tone_profile = parse_tone_profile(cfg.tone_profile.as_deref());
    if tone_profile == Some(ToneProfile::Literal) {
        let response = PipelineResponse {
            text: raw_text.to_string(),
            trailing_command: None,
        };
        return serde_json::to_string(&response).map_err(|e| e.to_string());
    }

    let marked = mark_paragraph_breaks(raw_text, &cfg.words);
    let timed_words: Vec<TimedWordSpan> = cfg
        .words
        .iter()
        .map(|w| TimedWordSpan {
            text: w.text.clone(),
            start_ms: w.t0_ms,
            end_ms: w.t1_ms,
        })
        .collect();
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

// ---- Roadmap pure Rust helpers (Tone, Recall, Stats, Vault, Continuity) -----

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

pub fn apply_tone_profile(text: &str, profile: &str, protected_terms: &[String]) -> String {
    let Some(tone) = parse_tone_profile(Some(profile)) else {
        return text.to_string();
    };
    let spans = span::detect(text);
    let term_refs: Vec<&str> = protected_terms.iter().map(String::as_str).collect();
    tone::apply(text, tone, &term_refs, &spans)
}

pub fn recall_query_json(
    documents_json: &str,
    query: &str,
    limit: usize,
) -> Result<String, String> {
    ramble_recall::query_json(documents_json, query, limit)
        .map_err(|e| format!("invalid recall documents: {e}"))
}

pub fn render_bauspiel_stats_svg(
    stats_json: &str,
    width: u32,
    height: u32,
) -> Result<String, String> {
    let stats: RambleStats =
        serde_json::from_str(stats_json).map_err(|e| format!("invalid stats json: {e}"))?;
    Ok(stats.render_bauspiel_svg(width, height))
}

pub fn render_markdown_vault_take(
    meta_json: &str,
    transcript: &str,
    daily_log: bool,
) -> Result<String, String> {
    let meta: VaultTakeMetadata =
        serde_json::from_str(meta_json).map_err(|e| format!("invalid vault metadata: {e}"))?;
    if daily_log {
        Ok(render_daily_log_entry(&meta, transcript))
    } else {
        Ok(render_take_markdown(&meta, transcript))
    }
}

pub fn seal_continuity_pack_json(payload_json: &str) -> Result<String, String> {
    let payload: ContinuityPayload = serde_json::from_str(payload_json)
        .map_err(|e| format!("invalid continuity payload: {e}"))?;
    let bundle = ContinuityBundle::seal(payload).map_err(|e| e.to_string())?;
    let bytes = bundle.to_bytes().map_err(|e| e.to_string())?;
    String::from_utf8(bytes).map_err(|e| e.to_string())
}

pub fn verify_continuity_pack_json(bundle_json: &str) -> Result<String, String> {
    let bundle = ContinuityBundle::from_bytes(bundle_json.as_bytes()).map_err(|e| e.to_string())?;
    serde_json::to_string(&bundle).map_err(|e| e.to_string())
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

    let mut error: *const c_char = std::ptr::null();
    let model = unsafe { ore_model_open(c_path.as_ptr(), &mut error) };
    if model.is_null() {
        let detail = unsafe { owned_cstr(error) };
        let msg = if detail.is_empty() {
            "the model file could not be opened".to_string()
        } else {
            detail
        };
        throw_runtime(&mut env, &msg);
        return 0;
    }

    let session = unsafe { ore_session_open(model, threads as c_int) };
    if session.is_null() {
        unsafe { ore_model_close(model) };
        throw_runtime(&mut env, "not enough memory to start the recognizer");
        return 0;
    }

    let abort_flag = Arc::new(AtomicBool::new(false));
    unsafe {
        ore_session_set_abort(
            session,
            Some(abort_trampoline),
            Arc::as_ptr(&abort_flag) as *mut c_void,
        );
    }

    let handle = Box::new(EngineHandle {
        inner: Mutex::new(SessionInner {
            model,
            session,
            bpe_lm: std::ptr::null_mut(),
        }),
        abort_flag,
    });
    Box::into_raw(handle) as jlong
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
    let len = match env.get_array_length(&terms) {
        Ok(n) if n > 0 => n,
        _ => 0,
    };
    let mut cstrings: Vec<CString> = Vec::with_capacity(len as usize);
    for i in 0..len {
        if let Ok(obj) = env.get_object_array_element(&terms, i) {
            let jstr = JString::from(obj);
            if let Ok(s) = env.get_string(&jstr) {
                let text: String = s.into();
                if let Ok(cs) = CString::new(text) {
                    cstrings.push(cs);
                }
            };
        }
    }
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

    let guard = engine.inner.lock().map_err(|_| "engine mutex poisoned")?;
    let _reset = SpeakerCondReset(guard.session);
    unsafe {
        let _ = ore_session_set_speaker_cond(guard.session, std::ptr::null(), std::ptr::null(), 0);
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
    let resp = match recognize_with_optional_cond(engine, &samples, None, None) {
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

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSegmenterObserve(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
    peak: jfloat,
    count: jint,
) -> jint {
    if handle == 0 || count < 0 {
        return -1;
    }
    let seg = unsafe { &*(handle as *const Mutex<SpeechSegmenter>) };
    let mut guard = seg.lock().unwrap_or_else(|e| e.into_inner());
    match guard.observe(peak, count as usize) {
        Some(cut) => cut as jint,
        None => -1,
    }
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

/// Where each piece of `samples` from `from` on ends, cut at the recording's
/// own pauses so that none is longer than the engine takes at once: 30 s.
///
/// The audio is read a second at a time. A long import is already in memory
/// once, and there is no room for a second copy on a small phone.
#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativePieceEnds(
    mut env: JNIEnv,
    _class: JClass,
    samples: JFloatArray,
    from: jint,
) -> jintArray {
    let total = env.get_array_length(&samples).unwrap_or(0).max(0);
    let from = from.clamp(0, total);
    let mut envelope = Envelope::default();
    let mut second = vec![0.0f32; 16_000];
    let mut at = from;
    while at < total {
        let count = ((total - at) as usize).min(second.len());
        if let Err(e) = env.get_float_array_region(&samples, at, &mut second[..count]) {
            throw_runtime(&mut env, &format!("failed to read audio samples: {e}"));
            return std::ptr::null_mut();
        }
        second[..count].iter().for_each(|x| envelope.push(*x));
        at += count as jint;
    }
    let ends: Vec<jint> = pieces_of(&envelope.finish(), (total - from) as usize, 30)
        .into_iter()
        .map(|piece| from + piece.end as jint)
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

// ---- Additive Roadmap JNI Exports (Tone, Recall, Stats, Vault, Continuity) --

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeApplyToneProfile(
    mut env: JNIEnv,
    _class: JClass,
    text: JString,
    profile: JString,
    protected_terms: JObjectArray,
) -> jstring {
    let raw: String = match env.get_string(&text) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid tone text: {e}"));
            return std::ptr::null_mut();
        }
    };
    let prof: String = match env.get_string(&profile) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid tone profile: {e}"));
            return std::ptr::null_mut();
        }
    };
    let len = if protected_terms.is_null() {
        0
    } else {
        env.get_array_length(&protected_terms).unwrap_or(0).max(0)
    };
    let mut terms = Vec::with_capacity(len as usize);
    for i in 0..len {
        if let Ok(obj) = env.get_object_array_element(&protected_terms, i) {
            let jstr = JString::from(obj);
            if let Ok(s) = env.get_string(&jstr) {
                terms.push(String::from(s));
            };
        }
    }
    let out = apply_tone_profile(&raw, &prof, &terms);
    to_jstring(&mut env, &out)
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeRecallQueryJson(
    mut env: JNIEnv,
    _class: JClass,
    documents_json: JString,
    query: JString,
    limit: jint,
) -> jstring {
    let docs: String = match env.get_string(&documents_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid recall documents: {e}"));
            return std::ptr::null_mut();
        }
    };
    let q: String = match env.get_string(&query) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid recall query: {e}"));
            return std::ptr::null_mut();
        }
    };
    let lim = limit.max(0) as usize;
    match recall_query_json(&docs, &q, lim) {
        Ok(out) => to_jstring(&mut env, &out),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeRenderBauspielStatsSvg(
    mut env: JNIEnv,
    _class: JClass,
    stats_json: JString,
    width: jint,
    height: jint,
) -> jstring {
    let raw: String = match env.get_string(&stats_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid stats json: {e}"));
            return std::ptr::null_mut();
        }
    };
    match render_bauspiel_stats_svg(&raw, width.max(0) as u32, height.max(0) as u32) {
        Ok(svg) => to_jstring(&mut env, &svg),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeRenderMarkdownVaultTake(
    mut env: JNIEnv,
    _class: JClass,
    meta_json: JString,
    transcript: JString,
    daily_log: jboolean,
) -> jstring {
    let meta: String = match env.get_string(&meta_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid vault metadata: {e}"));
            return std::ptr::null_mut();
        }
    };
    let body: String = match env.get_string(&transcript) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid transcript: {e}"));
            return std::ptr::null_mut();
        }
    };
    match render_markdown_vault_take(&meta, &body, daily_log != JNI_FALSE) {
        Ok(md) => to_jstring(&mut env, &md),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeSealContinuityPackJson(
    mut env: JNIEnv,
    _class: JClass,
    payload_json: JString,
) -> jstring {
    let raw: String = match env.get_string(&payload_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid continuity payload: {e}"));
            return std::ptr::null_mut();
        }
    };
    match seal_continuity_pack_json(&raw) {
        Ok(sealed) => to_jstring(&mut env, &sealed),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeVerifyContinuityPackJson(
    mut env: JNIEnv,
    _class: JClass,
    bundle_json: JString,
) -> jstring {
    let raw: String = match env.get_string(&bundle_json) {
        Ok(s) => s.into(),
        Err(e) => {
            throw_runtime(&mut env, &format!("invalid continuity bundle: {e}"));
            return std::ptr::null_mut();
        }
    };
    match verify_continuity_pack_json(&raw) {
        Ok(verified) => to_jstring(&mut env, &verified),
        Err(e) => {
            throw_runtime(&mut env, &e);
            std::ptr::null_mut()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
        let marked = mark_paragraph_breaks("First. Second.", &words);
        assert!(marked.contains(PARAGRAPH_MARK));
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
    fn tone_profile_bridge_applies_casual_prose_code_and_literal() {
        let protected = vec!["OpenRamble".to_string()];
        assert_eq!(
            apply_tone_profile("Hello there. OpenRamble works.", "casual", &protected),
            "hello there. OpenRamble works"
        );
        assert_eq!(
            apply_tone_profile("hello there. second sentence.", "prose", &protected),
            "Hello there. Second sentence."
        );
        assert_eq!(
            apply_tone_profile("First line.\nSecond line.", "code_terminal", &protected),
            "First line. Second line"
        );
        assert_eq!(
            apply_tone_profile("raw AS spoken.", "literal", &protected),
            "raw AS spoken."
        );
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

    #[test]
    fn recall_query_json_returns_mm_ss_citations() {
        let docs = serde_json::json!([
            {
                "id": "take-1",
                "title": "Release sync",
                "kind": "ramble",
                "created_at_ms": 1700000000000i64,
                "text": "Good morning team. We ship offline Android recall on Friday.",
                "words": [
                    {"text": "Good", "t0_ms": 0, "t1_ms": 300},
                    {"text": "morning", "t0_ms": 350, "t1_ms": 700},
                    {"text": "team.", "t0_ms": 750, "t1_ms": 1100},
                    {"text": "We", "t0_ms": 65000, "t1_ms": 65200},
                    {"text": "ship", "t0_ms": 65250, "t1_ms": 65600},
                    {"text": "offline", "t0_ms": 65650, "t1_ms": 66000},
                    {"text": "Android", "t0_ms": 66050, "t1_ms": 66400},
                    {"text": "recall", "t0_ms": 66450, "t1_ms": 66800},
                    {"text": "on", "t0_ms": 66850, "t1_ms": 67000},
                    {"text": "Friday.", "t0_ms": 67050, "t1_ms": 67500}
                ]
            }
        ])
        .to_string();
        let out = recall_query_json(&docs, "When do we ship Android recall?", 3).unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(parsed["matched_documents"], 1);
        assert_eq!(parsed["citations"][0]["document_id"], "take-1");
        assert_eq!(parsed["citations"][0]["timestamp_label"], "[01:05]");
        assert!(parsed["answer"].as_str().unwrap().contains("[01:05]"));
    }

    #[test]
    fn bauspiel_stats_svg_bridge_renders_valid_svg() {
        let stats_json = serde_json::json!({
            "total_words": 530,
            "total_speaking_seconds": 180.0,
            "total_takes": 4,
            "longest_unbroken_seconds": 90.0,
            "longest_unbroken_words": 210,
            "noisy_rescues": 1,
            "voice_lock_rescues": 2,
            "current_streak_days": 3,
            "longest_streak_days": 5,
            "daily_activity": [
                {"day": 20261220, "words": 200, "takes": 2},
                {"day": 20261221, "words": 330, "takes": 2}
            ]
        })
        .to_string();
        let svg = render_bauspiel_stats_svg(&stats_json, 640, 400).unwrap();
        assert!(svg.starts_with("<svg "));
        assert!(svg.ends_with("</svg>"));
        assert!(svg.contains("530"));
        assert!(svg.contains("viewBox=\"0 0 640 400\""));
    }

    #[test]
    fn markdown_vault_bridge_renders_take_and_daily_log() {
        let meta_json = serde_json::json!({
            "id": "take-42",
            "timestamp_unix_secs": 1797863405i64,
            "duration_secs": 35.5,
            "language": "en",
            "mode": "prose",
            "tags": ["walk"],
            "flags": [
                {"id": "f1", "offset_ms": 12000, "label": "Key point", "created_at_ms": 100}
            ],
            "speaker_labels": [],
            "audio_file_name": "take-42.wav"
        })
        .to_string();
        let standalone =
            render_markdown_vault_take(&meta_json, "Local vault export works.", false).unwrap();
        assert!(standalone.starts_with("---\n"));
        assert!(standalone.contains("date: \"2026-12-21\""));
        assert!(standalone.contains("Local vault export works."));
        assert!(standalone.contains("- [00:12] Key point"));

        let daily =
            render_markdown_vault_take(&meta_json, "Local vault export works.", true).unwrap();
        assert!(daily.starts_with("## 14:30:05"));
        assert!(daily.contains("Local vault export works."));
    }

    #[test]
    fn continuity_pack_bridge_seals_verifies_and_rejects_tampering() {
        let payload_json = serde_json::json!({
            "exported_at_unix_secs": 1797863405i64,
            "source_device_label": "Pixel",
            "takes": [
                {
                    "id": "t-1",
                    "date": 800000000.0,
                    "text": "Zero cloud continuity pack.",
                    "audioFileName": "t-1.wav"
                }
            ],
            "moment_flags": [],
            "wordbook": [
                {
                    "id": "w-1",
                    "spoken": "open ramble",
                    "written": "OpenRamble",
                    "inflects": true,
                    "no_acoustic_boost": false,
                    "allows_phonetic_matching": true
                }
            ],
            "voice_lock": null
        })
        .to_string();
        let sealed = seal_continuity_pack_json(&payload_json).unwrap();
        let verified = verify_continuity_pack_json(&sealed).unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&verified).unwrap();
        assert_eq!(parsed["format"], "openramble.ramblepack.v1");
        assert_eq!(parsed["payload"]["takes"][0]["id"], "t-1");

        let tampered = sealed.replace("Zero cloud", "One cloud");
        assert!(verify_continuity_pack_json(&tampered).is_err());
    }
}
