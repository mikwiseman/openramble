//! On-device Voice Lock service for Windows and Linux desktop.
//!
//! Connects `ramble_core::voice_lock` to:
//! - Local JSON persistence (`voice-lock-profile.json`, ~1 KB 256-float vector)
//! - Opt-in toggle stored in `settings.json` (`voiceLockEnabled`, default off)
//! - Native C11 `ore_speaker.c` embedder/scanner (`OreSpeakerEmbedder`, via
//!   `ramble_engine::SpeakerEmbedder`) verifying the pinned 7,243,904-byte
//!   `weight.bin` by SHA-256 before loading and failing open cleanly when the
//!   local model file is absent or corrupt.
//!
//! Strictly offline: zero network calls, zero telemetry, zero cloud sync.

use ramble_core::voice_lock::{
    l2_normalize, TimedWord, VoiceEmbedder, VoiceLockAudioStats, VoiceLockDecision,
    VoiceLockEnrollmentRejection, VoiceLockGate, VoiceLockKeepReason, VoiceLockProfile,
    VoiceLockWordFilterResult, VoiceSimilarity, VoiceSpeakerScan, WordFilterConfig,
    DEFAULT_REQUIRED_ENROLLED_SECONDS, EMBEDDING_DIMENSION, MINIMUM_VOICE_EMBEDDING_SAMPLES,
    SAMPLE_RATE,
};
use ramble_engine::SpeakerEmbedder;
use serde::Serialize;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

/// File name of the locally learned voiceprint inside `support_root()`.
pub const PROFILE_FILENAME: &str = "voice-lock-profile.json";
/// Expected byte size of the pinned WeSpeaker ResNet34-LM `weight.bin`.
pub const SPEAKER_WEIGHT_BYTES: u64 = 7_243_904;

enum CachedEmbedder {
    Loaded(PathBuf, Arc<SpeakerEmbedder>),
    Rejected(PathBuf, Option<SystemTime>),
}

/// Native on-device speaker embedder and dense scanner backed by `ore_speaker.c`.
///
/// Discovers `weight.bin` locally without touching the network, verifies its
/// exact length and SHA-256 inside `SpeakerEmbedder::open`, caches the loaded
/// instance across takes, and fails open (`None`) when absent or corrupt.
pub struct OreSpeakerEmbedder {
    models_root: PathBuf,
    explicit_model_path: Option<PathBuf>,
    loaded: Mutex<Option<CachedEmbedder>>,
}

impl OreSpeakerEmbedder {
    pub fn from_models_root(models_root: PathBuf) -> Self {
        let explicit_model_path = std::env::var_os("OPENRAMBLE_SPEAKER_MODEL")
            .or_else(|| std::env::var_os("OPENRAMBLE_WESPEAKER_MODEL"))
            .filter(|v| !v.is_empty())
            .map(PathBuf::from);
        Self {
            models_root,
            explicit_model_path,
            loaded: Mutex::new(None),
        }
    }

    pub fn with_explicit_path(models_root: PathBuf, explicit_model_path: Option<PathBuf>) -> Self {
        Self {
            models_root,
            explicit_model_path,
            loaded: Mutex::new(None),
        }
    }

    /// Returns the discovered local `weight.bin` path matching the exact
    /// pinned byte size (`7,243,904` bytes), or `None` when absent.
    pub fn model_file_path(&self) -> Option<PathBuf> {
        if let Some(explicit) = &self.explicit_model_path {
            if let Some(found) = resolve_weight_file(explicit) {
                return Some(found);
            }
        }
        let direct_candidates = [
            self.models_root.join("speaker").join("weight.bin"),
            self.models_root
                .join("speaker-diarization-coreml")
                .join("wespeaker_v2.mlmodelc")
                .join("weights")
                .join("weight.bin"),
            self.models_root
                .join("wespeaker_v2.mlmodelc")
                .join("weights")
                .join("weight.bin"),
        ];
        for candidate in direct_candidates {
            if is_valid_weight_size(&candidate) {
                return Some(candidate);
            }
        }
        // Also check revisioned subdirectories under `speaker-diarization-coreml/`
        // (mirrors macOS `ModelInstallLayout` and `ramble_model::InstallLayout`).
        let diar_root = self.models_root.join("speaker-diarization-coreml");
        if let Ok(entries) = std::fs::read_dir(&diar_root) {
            let mut subdirs: Vec<PathBuf> = entries
                .flatten()
                .map(|e| e.path())
                .filter(|p| p.is_dir())
                .collect();
            subdirs.sort();
            for dir in subdirs {
                let direct_in_rev = dir
                    .join("wespeaker_v2.mlmodelc")
                    .join("weights")
                    .join("weight.bin");
                if is_valid_weight_size(&direct_in_rev) {
                    return Some(direct_in_rev);
                }
                let in_engine_folder = dir
                    .join("speaker-diarization")
                    .join("wespeaker_v2.mlmodelc")
                    .join("weights")
                    .join("weight.bin");
                if is_valid_weight_size(&in_engine_folder) {
                    return Some(in_engine_folder);
                }
            }
        }
        None
    }

    fn load_embedder(&self) -> Option<Arc<SpeakerEmbedder>> {
        let path = self.model_file_path()?;
        let modified = std::fs::metadata(&path)
            .ok()
            .and_then(|m| m.modified().ok());
        let mut slot = self
            .loaded
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        match slot.as_ref() {
            Some(CachedEmbedder::Loaded(cached_path, cached)) if cached_path == &path => {
                return Some(Arc::clone(cached));
            }
            Some(CachedEmbedder::Rejected(bad_path, bad_mtime))
                if bad_path == &path && bad_mtime == &modified =>
            {
                return None;
            }
            _ => {}
        }
        match SpeakerEmbedder::open(&path) {
            Ok(opened) => {
                let shared = Arc::new(opened);
                *slot = Some(CachedEmbedder::Loaded(path, Arc::clone(&shared)));
                Some(shared)
            }
            Err(_) => {
                *slot = Some(CachedEmbedder::Rejected(path, modified));
                None
            }
        }
    }
}

impl VoiceEmbedder for OreSpeakerEmbedder {
    fn is_available(&self) -> bool {
        let Some(path) = self.model_file_path() else {
            return false;
        };
        let modified = std::fs::metadata(&path)
            .ok()
            .and_then(|m| m.modified().ok());
        if let Ok(slot) = self.loaded.lock() {
            match slot.as_ref() {
                Some(CachedEmbedder::Loaded(cached_path, _)) if cached_path == &path => {
                    return true
                }
                Some(CachedEmbedder::Rejected(bad_path, bad_mtime))
                    if bad_path == &path && bad_mtime == &modified =>
                {
                    return false;
                }
                _ => {}
            }
        }
        true
    }

    fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
        if samples.len() < MINIMUM_VOICE_EMBEDDING_SAMPLES {
            return None;
        }
        let embedder = self.load_embedder()?;
        let raw = embedder.embed(samples).ok()?;
        if raw.len() != EMBEDDING_DIMENSION {
            return None;
        }
        l2_normalize(&raw)
    }

    fn scan(&self, samples: &[f32], voiceprint: &[f32]) -> Option<VoiceSpeakerScan> {
        if samples.len() < MINIMUM_VOICE_EMBEDDING_SAMPLES
            || voiceprint.len() != EMBEDDING_DIMENSION
        {
            return None;
        }
        let target = l2_normalize(voiceprint)?;
        let embedder = self.load_embedder()?;
        let scanned = embedder.scan(samples, &target).ok()?;
        Some(VoiceSpeakerScan {
            whole_similarity: scanned.whole_similarity,
            step_similarities: scanned.step_similarities,
        })
    }

    fn build_fddt(&self, samples: &[f32], voiceprint: &[f32]) -> Option<(Vec<f32>, usize)> {
        if samples.is_empty() || voiceprint.len() != EMBEDDING_DIMENSION {
            return None;
        }
        let target = l2_normalize(voiceprint)?;
        let embedder = self.load_embedder()?;
        let built = embedder.build_fddt(samples, Some(&target)).ok()?;
        Some((built.features, built.steps))
    }

    fn similarity(&self, samples: &[f32], voiceprint: &[f32]) -> Option<VoiceSimilarity> {
        let scanned = self.scan(samples, voiceprint)?;
        let max_sub = scanned
            .step_similarities
            .iter()
            .copied()
            .filter(|v| v.is_finite())
            .fold(scanned.whole_similarity, f32::max);
        Some(VoiceSimilarity {
            whole: scanned.whole_similarity,
            max_sub_window: max_sub,
        })
    }
}

fn is_valid_weight_size(path: &Path) -> bool {
    std::fs::metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() == SPEAKER_WEIGHT_BYTES)
}

fn resolve_weight_file(path: &Path) -> Option<PathBuf> {
    if is_valid_weight_size(path) {
        return Some(path.to_path_buf());
    }
    if path.is_dir() {
        let direct = path.join("weight.bin");
        if is_valid_weight_size(&direct) {
            return Some(direct);
        }
        let nested = path
            .join("wespeaker_v2.mlmodelc")
            .join("weights")
            .join("weight.bin");
        if is_valid_weight_size(&nested) {
            return Some(nested);
        }
    }
    None
}

const DEFAULT_DEVICE_KEY: &str = "__default__";

fn device_key(device_uid: Option<&str>) -> String {
    match device_uid {
        Some(uid) if !uid.trim().is_empty() => uid.to_string(),
        _ => DEFAULT_DEVICE_KEY.to_string(),
    }
}

fn is_valid_profile(profile: &VoiceLockProfile) -> bool {
    profile.embedding.len() == EMBEDDING_DIMENSION
        && profile.embedding.iter().all(|v| v.is_finite())
        && profile.enrolled_seconds.is_finite()
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct VoiceLockProfileArchive {
    version: u32,
    profiles: std::collections::BTreeMap<String, VoiceLockProfile>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_updated_key: Option<String>,
}

/// Strictly on-device JSON store for `voice-lock-profile.json` (one profile per microphone).
#[derive(Debug, Clone)]
pub struct VoiceLockProfileStore {
    path: PathBuf,
}

impl VoiceLockProfileStore {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn load_all(&self) -> std::collections::BTreeMap<String, VoiceLockProfile> {
        let Ok(bytes) = std::fs::read(&self.path) else {
            return std::collections::BTreeMap::new();
        };
        if let Ok(archive) = serde_json::from_slice::<VoiceLockProfileArchive>(&bytes) {
            if !archive.profiles.is_empty() {
                return archive
                    .profiles
                    .into_iter()
                    .filter(|(_, p)| is_valid_profile(p))
                    .collect();
            }
        }
        if let Ok(legacy) = serde_json::from_slice::<VoiceLockProfile>(&bytes) {
            if is_valid_profile(&legacy) {
                let mut map = std::collections::BTreeMap::new();
                map.insert(device_key(legacy.enrolled_device_uid.as_deref()), legacy);
                return map;
            }
        }
        std::collections::BTreeMap::new()
    }

    pub fn load(&self) -> Option<VoiceLockProfile> {
        let bytes = std::fs::read(&self.path).ok()?;
        if let Ok(archive) = serde_json::from_slice::<VoiceLockProfileArchive>(&bytes) {
            if !archive.profiles.is_empty() {
                let valid: std::collections::BTreeMap<String, VoiceLockProfile> = archive
                    .profiles
                    .into_iter()
                    .filter(|(_, p)| is_valid_profile(p))
                    .collect();
                if let Some(key) = archive.last_updated_key {
                    if let Some(found) = valid.get(&key) {
                        return Some(found.clone());
                    }
                }
                return valid
                    .into_values()
                    .max_by(|a, b| a.updated_at.cmp(&b.updated_at));
            }
        }
        let profile: VoiceLockProfile = serde_json::from_slice(&bytes).ok()?;
        if !is_valid_profile(&profile) {
            return None;
        }
        Some(profile)
    }

    pub fn save(&self, profile: &VoiceLockProfile) -> io::Result<()> {
        let mut profiles = self.load_all();
        let key = device_key(profile.enrolled_device_uid.as_deref());
        profiles.insert(key.clone(), profile.clone());
        let archive = VoiceLockProfileArchive {
            version: 2,
            profiles,
            last_updated_key: Some(key),
        };
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let bytes = serde_json::to_vec_pretty(&archive).map_err(io::Error::other)?;
        let temp = self.path.with_extension(format!(
            "json.tmp.{}.{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        std::fs::write(&temp, bytes)?;
        if let Err(err) = std::fs::rename(&temp, &self.path) {
            // Windows rejects rename over an existing file; remove then rename.
            let _ = std::fs::remove_file(&self.path);
            let retry = std::fs::rename(&temp, &self.path);
            if retry.is_err() {
                let _ = std::fs::remove_file(&temp);
                return Err(err);
            }
        }
        Ok(())
    }

    pub fn clear_device(&self, active_device_uid: Option<&str>) -> io::Result<()> {
        let mut profiles = self.load_all();
        if profiles.remove(&device_key(active_device_uid)).is_none() {
            return Ok(());
        }
        if profiles.is_empty() {
            return self.clear();
        }
        let last_updated_key = profiles
            .iter()
            .max_by(|a, b| a.1.updated_at.cmp(&b.1.updated_at))
            .map(|(k, _)| k.clone());
        let archive = VoiceLockProfileArchive {
            version: 2,
            profiles,
            last_updated_key,
        };
        let bytes = serde_json::to_vec_pretty(&archive).map_err(io::Error::other)?;
        let temp = self.path.with_extension(format!(
            "json.tmp.{}.{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        std::fs::write(&temp, bytes)?;
        if let Err(err) = std::fs::rename(&temp, &self.path) {
            let _ = std::fs::remove_file(&self.path);
            let retry = std::fs::rename(&temp, &self.path);
            if retry.is_err() {
                let _ = std::fs::remove_file(&temp);
                return Err(err);
            }
        }
        Ok(())
    }

    pub fn clear(&self) -> io::Result<()> {
        match std::fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(err) => Err(err),
        }
    }
}

/// Precomputed owner embedding + 80 ms FDDT features ready to hand directly
/// to a native `TS-FastConformer` GGUF model before `ore_run`.
#[derive(Debug, Clone, PartialEq)]
pub struct PreparedSpeakerConditioning {
    pub owner_embedding: Vec<f32>,
    pub fddt: Vec<f32>,
    pub steps: usize,
}

/// Serializable status snapshot sent to the desktop Settings window.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceLockStatus {
    pub enabled: bool,
    pub model_ready: bool,
    pub profile_ready: bool,
    pub has_profile: bool,
    pub has_other_mic_profile: bool,
    pub enrolled_seconds: f64,
    pub required_seconds: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub microphone_name: Option<String>,
}

/// Result of one active Voice Lock teaching audio chunk.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceLockTeachingOutcome {
    pub enrolled_seconds: f64,
    pub required_seconds: f64,
    pub done: bool,
    pub status: VoiceLockStatus,
}

#[derive(Debug)]
struct VoiceLockState {
    enabled: bool,
    profiles: std::collections::BTreeMap<String, VoiceLockProfile>,
    profile: Option<VoiceLockProfile>,
    reset_generation: u64,
}

/// Manages opt-in Voice Lock state, background silent enrollment, per-word
/// Viterbi speaker filtering, and 1-click reset.
pub struct VoiceLockService {
    gate: VoiceLockGate,
    word_config: WordFilterConfig,
    store: VoiceLockProfileStore,
    settings_path: PathBuf,
    embedder: Arc<dyn VoiceEmbedder>,
    state: Arc<Mutex<VoiceLockState>>,
}

impl VoiceLockService {
    pub fn open(support_root: &Path, models_root: &Path) -> Self {
        let embedder = Arc::new(OreSpeakerEmbedder::from_models_root(
            models_root.to_path_buf(),
        ));
        Self::with_embedder(support_root, embedder)
    }

    pub fn with_embedder(support_root: &Path, embedder: Arc<dyn VoiceEmbedder>) -> Self {
        let store = VoiceLockProfileStore::new(support_root.join(PROFILE_FILENAME));
        let settings_path = support_root.join("settings.json");
        let enabled = read_enabled_setting(&settings_path);
        let profiles = store.load_all();
        let profile = store.load();
        Self {
            gate: VoiceLockGate::new(),
            word_config: WordFilterConfig::default(),
            store,
            settings_path,
            embedder,
            state: Arc::new(Mutex::new(VoiceLockState {
                enabled,
                profiles,
                profile,
                reset_generation: 0,
            })),
        }
    }

    fn state(&self) -> MutexGuard<'_, VoiceLockState> {
        self.state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub fn is_enabled(&self) -> bool {
        self.state().enabled
    }

    pub fn requires_match(&self) -> bool {
        let state = self.state();
        state.enabled
            && state
                .profiles
                .values()
                .any(|profile| profile.is_ready_with(self.gate.required_enrolled_seconds))
    }

    pub fn set_enabled(&self, enabled: bool) -> io::Result<VoiceLockStatus> {
        write_enabled_setting(&self.settings_path, enabled)?;
        self.state().enabled = enabled;
        Ok(self.status())
    }

    pub fn profile(&self) -> Option<VoiceLockProfile> {
        self.state().profile.clone()
    }

    pub fn profile_for_device(&self, active_device_uid: Option<&str>) -> Option<VoiceLockProfile> {
        self.state()
            .profiles
            .get(&device_key(active_device_uid))
            .cloned()
    }

    /// Clears all locally learned voice profiles and invalidates any
    /// in-flight background enrollment.
    pub fn reset(&self) -> io::Result<VoiceLockStatus> {
        {
            let mut state = self.state();
            state.reset_generation = state.reset_generation.wrapping_add(1);
            state.profiles.clear();
            state.profile = None;
        }
        self.store.clear()?;
        self.set_enabled(false)
    }

    /// Clears only the active microphone's profile (used before "Teach again").
    pub fn reset_device(&self, active_device_uid: Option<&str>) -> io::Result<()> {
        let key = device_key(active_device_uid);
        {
            let mut state = self.state();
            state.reset_generation = state.reset_generation.wrapping_add(1);
            state.profiles.remove(&key);
            state.profile = state
                .profiles
                .values()
                .max_by(|a, b| a.updated_at.cmp(&b.updated_at))
                .cloned();
        }
        self.store.clear_device(active_device_uid)
    }

    /// Actively enrolls one 16 kHz mono teaching chunk for `active_device_uid`
    /// outside of a dictation, without requiring the speech model. Turns Voice
    /// Lock on automatically as soon as 12 seconds of clean speech are learned.
    pub fn enroll_teaching_chunk(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        microphone_name: Option<String>,
    ) -> Result<VoiceLockTeachingOutcome, VoiceLockEnrollmentRejection> {
        if samples_16k.is_empty() || !self.embedder.is_available() {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        }
        let stats = VoiceLockGate::analyze_audio(samples_16k, SAMPLE_RATE);
        if let Some(reason) = self.gate.diagnose_enrollment(&stats) {
            return Err(reason);
        }
        let Some(embedding) = self.embedder.embed(samples_16k) else {
            return Err(VoiceLockEnrollmentRejection::TooShort);
        };
        let key = device_key(active_device_uid);
        let now = iso8601_now();
        let updated = {
            let state = self.state();
            let existing = state.profiles.get(&key);
            self.gate
                .enroll_checked(existing, &embedding, &stats, active_device_uid, now)?
        };
        let _ = self.store.save(&updated);
        let done = updated.is_ready_with(self.gate.required_enrolled_seconds);
        let enrolled_seconds = updated
            .enrolled_seconds
            .clamp(0.0, self.gate.required_enrolled_seconds);
        {
            let mut state = self.state();
            state.profiles.insert(key, updated.clone());
            state.profile = Some(updated);
            if done {
                let _ = write_enabled_setting(&self.settings_path, true);
                state.enabled = true;
            }
        }
        let status = self.status_for_device(active_device_uid, microphone_name);
        Ok(VoiceLockTeachingOutcome {
            enrolled_seconds,
            required_seconds: self.gate.required_enrolled_seconds,
            done,
            status,
        })
    }

    /// Status for a specific active microphone so the UI and tray never claim
    /// Voice Lock is active after switching to an untaught microphone.
    pub fn status_for_device(
        &self,
        active_device_uid: Option<&str>,
        microphone_name: Option<String>,
    ) -> VoiceLockStatus {
        let key = device_key(active_device_uid);
        let (enabled, enrolled_seconds, profile_ready, has_profile, has_other_mic_profile) = {
            let state = self.state();
            let current = state.profiles.get(&key);
            let enrolled_seconds = current.map(|p| p.enrolled_seconds.max(0.0)).unwrap_or(0.0);
            let profile_ready =
                current.is_some_and(|p| p.is_ready_with(self.gate.required_enrolled_seconds));
            let has_profile = !state.profiles.is_empty();
            let has_other_mic_profile = current.is_none() && has_profile;
            (
                state.enabled,
                enrolled_seconds,
                profile_ready,
                has_profile,
                has_other_mic_profile,
            )
        };
        VoiceLockStatus {
            enabled,
            model_ready: self.embedder.is_available(),
            profile_ready,
            has_profile,
            has_other_mic_profile,
            enrolled_seconds,
            required_seconds: DEFAULT_REQUIRED_ENROLLED_SECONDS,
            microphone_name,
        }
    }

    pub fn status(&self) -> VoiceLockStatus {
        let (enabled, enrolled_seconds, profile_ready, has_profile) = {
            let state = self.state();
            let enrolled_seconds = state
                .profile
                .as_ref()
                .map(|p| p.enrolled_seconds.max(0.0))
                .unwrap_or(0.0);
            let profile_ready = state
                .profile
                .as_ref()
                .is_some_and(|p| p.is_ready_with(self.gate.required_enrolled_seconds));
            (
                state.enabled,
                enrolled_seconds,
                profile_ready,
                !state.profiles.is_empty(),
            )
        };
        VoiceLockStatus {
            enabled,
            model_ready: self.embedder.is_available(),
            profile_ready,
            has_profile,
            has_other_mic_profile: false,
            enrolled_seconds,
            required_seconds: DEFAULT_REQUIRED_ENROLLED_SECONDS,
            microphone_name: None,
        }
    }

    /// Evaluates one recognized take at 16 kHz mono PCM without modifying audio.
    /// When enrollment is still below 12 s (or after a microphone switch), clean
    /// solo speech enrolls on a background thread with zero added paste latency.
    pub fn evaluate_take(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
    ) -> VoiceLockDecision {
        self.evaluate_internal(samples_16k, active_device_uid, true, true)
    }

    /// Evaluates timed words from one recognized take using single-pass dense
    /// speaker scanning + 2-state Viterbi filtering, falling back cleanly to
    /// whole-take gating when word timestamps or dense scan curves are absent.
    /// Guarantees byte-identical `PassThrough` when disabled or unenrolled.
    #[allow(dead_code)]
    pub fn filter_words(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
    ) -> VoiceLockWordFilterResult {
        self.filter_words_with_enrollment(samples_16k, words, active_device_uid, true)
    }

    /// Same as [`filter_words`], with an explicit `allow_enrollment` switch so
    /// zero-trace modes (such as Ghost Mode) can still evaluate an existing
    /// voiceprint in read-only mode without ever persisting enrollment updates
    /// to `voice-lock-profile.json`.
    pub fn filter_words_with_enrollment(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
        allow_enrollment: bool,
    ) -> VoiceLockWordFilterResult {
        self.filter_words_internal(
            samples_16k,
            words,
            active_device_uid,
            true,
            allow_enrollment,
        )
    }

    /// Computes in-encoder Target-Speaker conditioning inputs (`emb256` +
    /// 80 ms `[T][4]` FDDT features) when Voice Profile is enabled, the
    /// voiceprint is ready for `active_device_uid`, and speaker weights are
    /// available. Returns `None` with zero work when disabled, unenrolled, or
    /// after a microphone switch so normal enrollment / fail-open applies.
    pub fn prepare_speaker_conditioning(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
    ) -> Option<PreparedSpeakerConditioning> {
        if samples_16k.is_empty() {
            return None;
        }
        let (enabled, profile) = {
            let state = self.state();
            (
                state.enabled,
                state.profiles.get(&device_key(active_device_uid)).cloned(),
            )
        };
        if !enabled {
            return None;
        }
        let profile = profile?;
        if !profile.is_ready_with(self.gate.required_enrolled_seconds)
            || profile.enrolled_device_uid.as_deref() != active_device_uid
            || !self.embedder.is_available()
        {
            return None;
        }
        let owner_embedding = l2_normalize(&profile.embedding)?;
        let (fddt, steps) = self.embedder.build_fddt(samples_16k, &owner_embedding)?;
        Some(PreparedSpeakerConditioning {
            owner_embedding,
            fddt,
            steps,
        })
    }

    /// Recheck the active profile and quiet/whisper safeguards at delivery.
    /// This check never enrolls audio that may belong to a stranger.
    pub fn can_hold_take(&self, samples: &[f32], uid: Option<&str>) -> bool {
        let stats = VoiceLockGate::analyze_audio(samples, SAMPLE_RATE);
        let state = self.state();
        state.enabled
            && self
                .gate
                .precheck_fail_open(&stats, uid, state.profiles.get(&device_key(uid)))
                .is_none()
    }

    /// Deterministic synchronous variant for unit/integration tests.
    #[cfg(test)]
    pub(crate) fn evaluate_take_sync(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
    ) -> VoiceLockDecision {
        self.evaluate_internal(samples_16k, active_device_uid, false, true)
    }

    /// Deterministic synchronous per-word filter variant for unit tests.
    #[cfg(test)]
    pub(crate) fn filter_words_sync(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
    ) -> VoiceLockWordFilterResult {
        self.filter_words_internal(samples_16k, words, active_device_uid, false, true)
    }

    #[cfg(test)]
    pub(crate) fn filter_words_sync_no_enroll(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
    ) -> VoiceLockWordFilterResult {
        self.filter_words_internal(samples_16k, words, active_device_uid, false, false)
    }

    fn precheck_and_maybe_enroll(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
        allow_enrollment: bool,
    ) -> Result<(VoiceLockProfile, VoiceLockAudioStats), VoiceLockKeepReason> {
        let key = device_key(active_device_uid);
        let (enabled, current_profile, had_other_device_profile, generation) = {
            let state = self.state();
            let current = state.profiles.get(&key).cloned();
            let had_other = !state.profiles.is_empty() && current.is_none();
            (state.enabled, current, had_other, state.reset_generation)
        };
        // Opt-in only: zero overhead when disabled.
        if !enabled {
            return Err(VoiceLockKeepReason::ProfileNotReady);
        }
        if !self.embedder.is_available() || samples_16k.is_empty() {
            return Err(VoiceLockKeepReason::SimilarityUnavailable);
        }

        let stats = VoiceLockGate::analyze_audio(samples_16k, SAMPLE_RATE);

        let fail_open = if current_profile.is_none() && had_other_device_profile {
            Some(VoiceLockKeepReason::MicrophoneChanged)
        } else {
            self.gate
                .precheck_fail_open(&stats, active_device_uid, current_profile.as_ref())
        };
        if let Some(reason) = fail_open {
            if allow_enrollment
                && !self.requires_match()
                && matches!(
                    reason,
                    VoiceLockKeepReason::ProfileNotReady | VoiceLockKeepReason::MicrophoneChanged
                )
                && self.gate.is_clean_enrollment_candidate(&stats)
            {
                self.schedule_enrollment(
                    samples_16k.to_vec(),
                    stats,
                    active_device_uid.map(str::to_string),
                    generation,
                    enroll_in_background,
                );
            }
            return Err(reason);
        }

        let Some(profile) = current_profile else {
            return Err(VoiceLockKeepReason::ProfileNotReady);
        };
        Ok((profile, stats))
    }

    fn evaluate_internal(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
        allow_enrollment: bool,
    ) -> VoiceLockDecision {
        let (profile, stats) = match self.precheck_and_maybe_enroll(
            samples_16k,
            active_device_uid,
            enroll_in_background,
            allow_enrollment,
        ) {
            Ok(ready) => ready,
            Err(reason) => return VoiceLockDecision::Keep(reason),
        };
        let similarity = self.embedder.similarity(samples_16k, &profile.embedding);
        self.gate.evaluate(
            &stats,
            similarity.map(|s| s.whole),
            similarity.map(|s| s.max_sub_window),
            active_device_uid,
            Some(&profile),
        )
    }

    fn filter_words_internal(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
        allow_enrollment: bool,
    ) -> VoiceLockWordFilterResult {
        let (profile, stats) = match self.precheck_and_maybe_enroll(
            samples_16k,
            active_device_uid,
            enroll_in_background,
            allow_enrollment,
        ) {
            Ok(ready) => ready,
            Err(reason) => return VoiceLockWordFilterResult::PassThrough(reason),
        };

        if !words.is_empty() {
            if let Some(scanned) = self.embedder.scan(samples_16k, &profile.embedding) {
                return self.gate.viterbi_filter_words(
                    true,
                    &stats,
                    active_device_uid,
                    Some(&profile),
                    words,
                    Some(scanned.whole_similarity),
                    Some(&scanned.step_similarities),
                    &self.word_config,
                );
            }
        }

        // Whole-take fallback when word timings or dense scan curves are unavailable.
        let similarity = self.embedder.similarity(samples_16k, &profile.embedding);
        match self.gate.evaluate(
            &stats,
            similarity.map(|s| s.whole),
            similarity.map(|s| s.max_sub_window),
            active_device_uid,
            Some(&profile),
        ) {
            VoiceLockDecision::Keep(reason) => VoiceLockWordFilterResult::PassThrough(reason),
            VoiceLockDecision::SuppressStranger { score } => {
                VoiceLockWordFilterResult::SuppressAll { score }
            }
        }
    }

    fn schedule_enrollment(
        &self,
        audio: Vec<f32>,
        stats: VoiceLockAudioStats,
        device_uid: Option<String>,
        generation: u64,
        background: bool,
    ) {
        let embedder = Arc::clone(&self.embedder);
        let state_ref = Arc::clone(&self.state);
        let store = self.store.clone();
        let gate = self.gate.clone();

        let job = move || {
            let Some(embedding) = embedder.embed(&audio) else {
                return;
            };
            let now = iso8601_now();
            let mut state = state_ref
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if !state.enabled || state.reset_generation != generation {
                return;
            }
            let key = device_key(device_uid.as_deref());
            let existing = state.profiles.get(&key);
            let Some(updated) =
                gate.enroll(existing, &embedding, &stats, device_uid.as_deref(), now)
            else {
                return;
            };
            if store.save(&updated).is_ok() {
                state.profiles.insert(key, updated.clone());
                state.profile = Some(updated);
            }
        };

        if background {
            let _ = std::thread::Builder::new()
                .name("openramble-voicelock-enroll".into())
                .spawn(job);
        } else {
            job();
        }
    }
}

fn read_settings_map(path: &Path) -> serde_json::Map<String, serde_json::Value> {
    std::fs::read(path)
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

fn read_enabled_setting(path: &Path) -> bool {
    read_settings_map(path)
        .get("voiceLockEnabled")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
}

fn write_enabled_setting(path: &Path, enabled: bool) -> io::Result<()> {
    let mut settings = read_settings_map(path);
    settings.insert("voiceLockEnabled".into(), enabled.into());
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::write(
        path,
        serde_json::to_vec(&settings).map_err(io::Error::other)?,
    )
}

/// Formats the current UTC wall clock as RFC 3339 (`YYYY-MM-DDTHH:MM:SSZ`)
/// without external date crates.
fn iso8601_now() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    let hour = rem / 3_600;
    let minute = (rem % 3_600) / 60;
    let second = rem % 60;

    // Howard Hinnant's civil-from-days algorithm.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if m <= 2 { y + 1 } else { y };
    format!("{year:04}-{m:02}-{d:02}T{hour:02}:{minute:02}:{second:02}Z")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn temp_root(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!(
            "openramble-voicelock-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        root
    }

    fn voiced_signal(duration_seconds: f64, amplitude: f32, fundamental_hz: f64) -> Vec<f32> {
        let count = (duration_seconds * f64::from(SAMPLE_RATE)) as usize;
        let two_pi = 2.0 * std::f64::consts::PI;
        (0..count)
            .map(|i| {
                let t = i as f64 / f64::from(SAMPLE_RATE);
                let s = 0.75 * (two_pi * fundamental_hz * t).sin()
                    + 0.25 * (two_pi * (fundamental_hz * 2.0) * t).sin();
                amplitude * s as f32
            })
            .collect()
    }

    fn unit_vector(dominant: usize) -> Vec<f32> {
        let mut v = vec![0.0_f32; EMBEDDING_DIMENSION];
        v[dominant] = 1.0;
        v
    }

    /// Frequency-based fake embedder: distinguishes speaker A (~150 Hz) from
    /// speaker B (~280 Hz) independently of amplitude, and provides a per-80ms
    /// dense speaker scan curve for Viterbi word-filter tests.
    struct PitchEmbedder {
        calls: AtomicUsize,
    }

    impl PitchEmbedder {
        fn new() -> Self {
            Self {
                calls: AtomicUsize::new(0),
            }
        }

        fn classify_slice(samples: &[f32]) -> Option<Vec<f32>> {
            if samples.len() < 800 {
                return None;
            }
            let mut crossings = 0usize;
            for w in samples.windows(2) {
                if (w[0] >= 0.0) != (w[1] >= 0.0) {
                    crossings += 1;
                }
            }
            let est_hz = (crossings as f64 / 2.0) / (samples.len() as f64 / f64::from(SAMPLE_RATE));
            if est_hz < 220.0 {
                Some(unit_vector(0))
            } else {
                Some(unit_vector(1))
            }
        }
    }

    impl VoiceEmbedder for PitchEmbedder {
        fn is_available(&self) -> bool {
            true
        }

        fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
            self.calls.fetch_add(1, Ordering::Relaxed);
            if samples.len() < 1600 {
                return None;
            }
            Self::classify_slice(samples)
        }

        fn scan(&self, samples: &[f32], voiceprint: &[f32]) -> Option<VoiceSpeakerScan> {
            let step = 1280usize; // 80 ms
            if samples.len() < step || voiceprint.len() != EMBEDDING_DIMENSION {
                return None;
            }
            let n_steps = samples.len() / step;
            let mut curve = Vec::with_capacity(n_steps);
            for t in 0..n_steps {
                let slice = &samples[t * step..(t + 1) * step];
                let sim = Self::classify_slice(slice)
                    .map(|emb| {
                        emb.iter()
                            .zip(voiceprint.iter())
                            .map(|(a, b)| a * b)
                            .sum::<f32>()
                    })
                    .unwrap_or(0.0);
                curve.push(sim);
            }
            let whole = curve.iter().copied().sum::<f32>() / (curve.len() as f32);
            Some(VoiceSpeakerScan {
                whole_similarity: whole,
                step_similarities: curve,
            })
        }
    }

    #[test]
    fn defaults_off_preserves_other_settings_and_persists_toggle() {
        let root = temp_root("settings");
        std::fs::write(root.join("settings.json"), r#"{"language":"ru"}"#).unwrap();

        let service = VoiceLockService::open(&root, &root.join("Models"));
        assert!(!service.is_enabled());
        assert!(!service.status().model_ready);
        assert!(!service.status().has_profile);

        service.set_enabled(true).unwrap();
        assert!(service.is_enabled());

        let reloaded = VoiceLockService::open(&root, &root.join("Models"));
        assert!(reloaded.is_enabled());

        let raw: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("settings.json")).unwrap()).unwrap();
        assert_eq!(raw["language"], "ru");
        assert_eq!(raw["voiceLockEnabled"], true);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn missing_or_corrupt_weight_bin_fails_open_cleanly() {
        let root = temp_root("missing-or-corrupt");
        let models = root.join("Models");
        let service = VoiceLockService::open(&root, &models);
        service.set_enabled(true).unwrap();

        let speech = voiced_signal(3.0, 0.2, 150.0);
        let decision = service.evaluate_take_sync(&speech, Some("mic-1"));
        assert_eq!(
            decision,
            VoiceLockDecision::Keep(VoiceLockKeepReason::SimilarityUnavailable)
        );
        assert!(service.profile().is_none());

        // A corrupt file of the exact pinned byte length must still fail SHA-256
        // verification inside ore_speaker_open and fail open cleanly.
        let speaker_dir = models.join("speaker");
        std::fs::create_dir_all(&speaker_dir).unwrap();
        std::fs::write(
            speaker_dir.join("weight.bin"),
            vec![0u8; SPEAKER_WEIGHT_BYTES as usize],
        )
        .unwrap();

        let embedder = OreSpeakerEmbedder::with_explicit_path(models, None);
        assert!(embedder.model_file_path().is_some());
        assert!(embedder.embed(&speech).is_none());
        assert!(!embedder.is_available());
        assert!(embedder.scan(&speech, &unit_vector(0)).is_none());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn viterbi_word_filter_keeps_owner_words_and_drops_bystander_interruption() {
        let root = temp_root("viterbi-words");
        let embedder = Arc::new(PitchEmbedder::new());
        let service = VoiceLockService::with_embedder(&root, embedder);

        let user_clip = voiced_signal(4.2, 0.20, 150.0);
        let words = vec![
            TimedWord {
                start_seconds: 0.16,
                end_seconds: 0.72,
            },
            TimedWord {
                start_seconds: 0.72,
                end_seconds: 1.28,
            },
            TimedWord {
                start_seconds: 1.76,
                end_seconds: 2.32,
            },
            TimedWord {
                start_seconds: 2.32,
                end_seconds: 2.88,
            },
            TimedWord {
                start_seconds: 3.36,
                end_seconds: 3.92,
            },
            TimedWord {
                start_seconds: 3.92,
                end_seconds: 4.48,
            },
        ];

        // Build owner (1.5s) + stranger (1.5s) + owner (1.6s) mixed clip.
        let mut mixed = voiced_signal(1.5, 0.20, 150.0);
        mixed.extend_from_slice(&voiced_signal(1.5, 0.20, 290.0));
        mixed.extend_from_slice(&voiced_signal(1.6, 0.20, 150.0));

        // Disabled -> byte-identical pass-through.
        assert_eq!(
            service.filter_words_sync(&mixed, &words, Some("mic-A")),
            VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::ProfileNotReady)
        );

        // Enabled + enrolled -> keeps owner words [0, 1, 4, 5], drops stranger [2, 3].
        service.set_enabled(true).unwrap();
        for _ in 0..3 {
            let res = service.filter_words_sync(&user_clip, &words[..2], Some("mic-A"));
            assert_eq!(
                res,
                VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::ProfileNotReady)
            );
        }
        assert!(service.status().profile_ready);

        let filtered = service.filter_words_sync(&mixed, &words, Some("mic-A"));
        assert_eq!(
            filtered,
            VoiceLockWordFilterResult::KeepSubset {
                kept_indices: vec![0, 1, 4, 5],
            }
        );

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn end_to_end_enroll_gate_quiet_mic_change_and_one_click_reset() {
        let root = temp_root("e2e");
        let embedder = Arc::new(PitchEmbedder::new());
        let service = VoiceLockService::with_embedder(&root, embedder);
        service.set_enabled(true).unwrap();

        let user_clip = voiced_signal(4.2, 0.20, 150.0);
        let user_quiet = voiced_signal(2.5, 0.008, 150.0); // ~-42 dBFS, amplitude-invariant
        let stranger_clip = voiced_signal(2.5, 0.20, 290.0);

        // 1. Silent auto-enrollment over first ~12 s stays fail-open.
        for _ in 0..3 {
            let decision = service.evaluate_take_sync(&user_clip, Some("mic-A"));
            assert_eq!(
                decision,
                VoiceLockDecision::Keep(VoiceLockKeepReason::ProfileNotReady)
            );
        }
        assert!(service.status().profile_ready);
        assert!(root.join(PROFILE_FILENAME).exists());

        // 2. Same speaker passes (normal & quiet amplitude-invariant).
        assert_eq!(
            service.evaluate_take_sync(&user_clip, Some("mic-A")),
            VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
        );
        assert_eq!(
            service.evaluate_take_sync(&user_quiet, Some("mic-A")),
            VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
        );

        // 3. Stranger during pause is suppressed (< 0.20).
        let stranger = service.evaluate_take_sync(&stranger_clip, Some("mic-A"));
        assert!(matches!(
            stranger,
            VoiceLockDecision::SuppressStranger { score } if score < 0.20
        ));

        // 4. A stranger on a new microphone must never become the owner.
        assert_eq!(
            service.evaluate_take_sync(&stranger_clip, Some("mic-B")),
            VoiceLockDecision::Keep(VoiceLockKeepReason::MicrophoneChanged)
        );
        assert!(service.profile_for_device(Some("mic-B")).is_none());
        assert!(
            service
                .profile_for_device(Some("mic-A"))
                .is_some_and(|p| p.is_ready()),
            "mic-A profile stays ready after switching to mic-B"
        );
        assert!(matches!(
            service.evaluate_take_sync(&stranger_clip, Some("mic-A")),
            VoiceLockDecision::SuppressStranger { score } if score < 0.20
        ));

        // 5. 1-click reset wipes persisted voiceprint completely.
        let status = service.reset().unwrap();
        assert!(!status.enabled);
        assert!(!status.has_profile);
        assert!(!status.profile_ready);
        assert!(!root.join(PROFILE_FILENAME).exists());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn prepare_speaker_conditioning_requires_enabled_ready_profile_and_matching_mic() {
        struct FddtEmbedder;
        impl VoiceEmbedder for FddtEmbedder {
            fn is_available(&self) -> bool {
                true
            }
            fn embed(&self, _samples: &[f32]) -> Option<Vec<f32>> {
                let mut v = vec![0.0_f32; EMBEDDING_DIMENSION];
                v[0] = 1.0;
                Some(v)
            }
            fn build_fddt(
                &self,
                samples: &[f32],
                _voiceprint: &[f32],
            ) -> Option<(Vec<f32>, usize)> {
                let steps = (samples.len() / 1_280).max(1);
                Some(([0.8_f32, 0.8, 0.0, 1.0].repeat(steps), steps))
            }
        }

        let root = temp_root("ts-cond");
        let service = VoiceLockService::with_embedder(&root, Arc::new(FddtEmbedder));
        let clip = voiced_signal(4.2, 0.20, 150.0);

        // Disabled -> None.
        assert!(service
            .prepare_speaker_conditioning(&clip, Some("mic-A"))
            .is_none());

        // Enabled but unenrolled -> None.
        service.set_enabled(true).unwrap();
        assert!(service
            .prepare_speaker_conditioning(&clip, Some("mic-A"))
            .is_none());

        // Enroll to ready (>= 12 s).
        for _ in 0..3 {
            service.evaluate_take_sync(&clip, Some("mic-A"));
        }
        assert!(service.status().profile_ready);

        // Ready + matching mic -> Some(emb256 + FDDT).
        let prepared = service
            .prepare_speaker_conditioning(&clip, Some("mic-A"))
            .expect("ready profile on enrolled mic yields speaker conditioning");
        assert_eq!(prepared.owner_embedding.len(), EMBEDDING_DIMENSION);
        assert!(prepared.steps > 0);
        assert_eq!(prepared.fddt.len(), prepared.steps * 4);
        assert!(service.can_hold_take(&clip, Some("mic-A")));
        assert!(!service.can_hold_take(&clip, Some("mic-B")));
        assert!(!service.can_hold_take(&vec![0.0; clip.len()], Some("mic-A")));

        // Different mic -> None (fails open so re-adaptation triggers).
        assert!(service
            .prepare_speaker_conditioning(&clip, Some("mic-B"))
            .is_none());

        // Turning off immediately clears conditioning.
        service.set_enabled(false).unwrap();
        assert!(!service.can_hold_take(&clip, Some("mic-A")));
        assert!(service
            .prepare_speaker_conditioning(&clip, Some("mic-A"))
            .is_none());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn active_teaching_enrolls_auto_enables_and_reports_per_mic_status() {
        let root = temp_root("active-teaching");
        let service = VoiceLockService::with_embedder(&root, Arc::new(PitchEmbedder::new()));
        assert!(!service.is_enabled());

        let owner_clip = voiced_signal(4.2, 0.20, 150.0);
        let quiet_clip = voiced_signal(3.0, 0.0005, 150.0);
        let stranger_clip = voiced_signal(4.2, 0.20, 290.0);

        // Too quiet is diagnosed clearly.
        assert_eq!(
            service.enroll_teaching_chunk(&quiet_clip, Some("mic-A"), Some("USB Mic".into())),
            Err(VoiceLockEnrollmentRejection::TooQuiet)
        );

        // First owner chunk accepted without needing Voice Lock turned on first.
        let first = service
            .enroll_teaching_chunk(&owner_clip, Some("mic-A"), Some("USB Mic".into()))
            .expect("first owner chunk accepted");
        assert!(!first.done);
        assert!(first.enrolled_seconds >= 4.0);

        // Another voice mid-teaching is rejected with AnotherVoice.
        assert_eq!(
            service.enroll_teaching_chunk(&stranger_clip, Some("mic-A"), Some("USB Mic".into())),
            Err(VoiceLockEnrollmentRejection::AnotherVoice)
        );

        // Two more owner chunks finish 12 s and automatically turn Voice Lock on.
        let second = service
            .enroll_teaching_chunk(&owner_clip, Some("mic-A"), Some("USB Mic".into()))
            .expect("second chunk accepted");
        assert!(!second.done);
        let third = service
            .enroll_teaching_chunk(&owner_clip, Some("mic-A"), Some("USB Mic".into()))
            .expect("third chunk finishes teaching");
        assert!(third.done);
        assert!(third.status.enabled);
        assert!(third.status.profile_ready);
        assert_eq!(third.status.microphone_name.as_deref(), Some("USB Mic"));

        // Different microphone reports not ready and has_other_mic_profile = true.
        let other = service.status_for_device(Some("mic-B"), Some("Headset".into()));
        assert!(!other.profile_ready);
        assert!(other.has_other_mic_profile);
        assert!(other.has_profile);

        // Resetting only mic-B leaves mic-A untouched.
        service.reset_device(Some("mic-B")).unwrap();
        assert!(
            service
                .status_for_device(Some("mic-A"), Some("USB Mic".into()))
                .profile_ready
        );

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn no_enroll_mode_skips_profile_persistence_while_still_filtering_enrolled_voice() {
        let root = temp_root("no-enroll-ghost");
        let embedder = Arc::new(PitchEmbedder::new());
        let service = VoiceLockService::with_embedder(&root, Arc::clone(&embedder) as _);
        service.set_enabled(true).unwrap();

        let owner_clip = voiced_signal(4.2, 0.20, 150.0);
        let stranger_clip = voiced_signal(2.5, 0.20, 290.0);
        let word = vec![TimedWord {
            start_seconds: 0.2,
            end_seconds: 1.0,
        }];

        // Unenrolled with allow_enrollment = false: never embeds or writes voice-lock-profile.json.
        assert_eq!(
            service.filter_words_sync_no_enroll(&owner_clip, &word, Some("mic-A")),
            VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::ProfileNotReady)
        );
        assert_eq!(embedder.calls.load(Ordering::Relaxed), 0);
        assert!(!root.join(PROFILE_FILENAME).exists());

        // Once enrolled normally, allow_enrollment = false still filters strangers read-only.
        for _ in 0..3 {
            service.evaluate_take_sync(&owner_clip, Some("mic-A"));
        }
        assert!(service.status().profile_ready);
        let res = service.filter_words_sync_no_enroll(&stranger_clip, &word, Some("mic-A"));
        assert!(matches!(res, VoiceLockWordFilterResult::SuppressAll { .. }));

        let _ = std::fs::remove_dir_all(&root);
    }
}
