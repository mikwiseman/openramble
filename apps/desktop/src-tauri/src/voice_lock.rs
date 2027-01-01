//! On-device Voice Lock service for Windows and Linux desktop.
//!
//! A voice is taught once and compared on every microphone. A dictation never
//! changes a voice that is known; only teaching does.
//!
//! Connects `ramble_core::voice_lock` to:
//! - Local JSON persistence (`voice-lock-profile.json`, ~1 KB 256-float vector)
//! - Opt-in toggle stored in `settings.json` (`voiceLockEnabled`, default off)
//! - Native C11 `ore_speaker.c` embedder/scanner (`OreSpeakerEmbedder`, via
//!   `ramble_engine::SpeakerEmbedder`) verifying the pinned 7,243,904-byte
//!   `weight.bin` by SHA-256 before loading and failing open cleanly when the
//!   local model file is absent or corrupt.
//!
//! Strictly offline: no network, and nothing leaves this computer.

use crate::roadmap::{set_setting, settings};
use ramble_core::voice_lock::{
    choose_reference, device_key, l2_normalize, TimedWord, VoiceEmbedder, VoiceLockAudioStats,
    VoiceLockDecision, VoiceLockEnrollmentRejection, VoiceLockGate, VoiceLockKeepReason,
    VoiceLockProfile, VoiceLockWordFilterResult, VoiceSimilarity, VoiceSpeakerScan,
    WordFilterConfig, DEFAULT_REQUIRED_ENROLLED_SECONDS, EMBEDDING_DIMENSION,
    MINIMUM_VOICE_EMBEDDING_SAMPLES, SAMPLE_RATE,
};
use ramble_engine::SpeakerEmbedder;
use ramble_history::kept::write_json;
use serde::Serialize;
use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

/// File name of the locally learned voiceprint inside `support_root()`.
pub const PROFILE_FILENAME: &str = "voice-lock-profile.json";
/// File name of the 192-float WeSep cleaner owner vector stored beside the profile.
pub const CLEANER_OWNER_FILENAME: &str = "voice-cleaner-owner.json";
/// Expected byte size of the pinned WeSpeaker ResNet34-LM `weight.bin`.
pub const SPEAKER_WEIGHT_BYTES: u64 = 7_243_904;

/// Plain-audio Voice Lock rows plus the whole-take voice embedding captured in
/// one ResNet34 pass (for `VoiceCleaning` likeness and `ore_scribe` Lock).
#[derive(Debug, Clone)]
pub(crate) struct PreparedPlainVoice {
    pub owner_embedding: Vec<f32>,
    pub fddt: Vec<f32>,
    pub steps: usize,
    pub whole_voice: Option<Vec<f32>>,
}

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

    pub(crate) fn build_fddt_with_whole(
        &self,
        samples: &[f32],
        voiceprint: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Option<(Vec<f32>, usize, Option<Vec<f32>>)> {
        if samples.is_empty() || voiceprint.len() != EMBEDDING_DIMENSION {
            return None;
        }
        let target = l2_normalize(voiceprint)?;
        let embedder = self.load_embedder()?;
        let (built, voices) = embedder.try_helper_voices(samples, &target, stop).ok()?;
        Some((built.features, built.steps, voices.whole_voice()))
    }

    pub(crate) fn work_ahead(&self, samples: &[f32], stop: Option<&AtomicBool>) {
        if samples.is_empty() {
            return;
        }
        if let Some(embedder) = self.load_embedder() {
            let _ = embedder.try_work_ahead(samples, stop);
        }
    }

    pub(crate) fn forget_ahead(&self) {
        let loaded = if let Ok(slot) = self.loaded.try_lock() {
            match slot.as_ref() {
                Some(CachedEmbedder::Loaded(_, cached)) => Some(Arc::clone(cached)),
                _ => None,
            }
        } else {
            None
        };
        if let Some(embedder) = loaded {
            embedder.try_forget();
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
        self.build_fddt_watching(samples, voiceprint, None)
    }

    fn build_fddt_watching(
        &self,
        samples: &[f32],
        voiceprint: &[f32],
        stop: Option<&AtomicBool>,
    ) -> Option<(Vec<f32>, usize)> {
        if samples.is_empty() || voiceprint.len() != EMBEDDING_DIMENSION {
            return None;
        }
        let target = l2_normalize(voiceprint)?;
        let embedder = self.load_embedder()?;
        let built = embedder
            .build_fddt_watching(samples, Some(&target), stop)
            .ok()?;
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

fn is_valid_profile(profile: &VoiceLockProfile) -> bool {
    profile.embedding.len() == EMBEDDING_DIMENSION
        && profile.embedding.iter().all(|v| v.is_finite())
        && profile.enrolled_seconds.is_finite()
}

/// The file, in the shape the Mac writes it.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct VoiceLockProfileArchive {
    version: u32,
    profiles: Voices,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    last_updated_key: Option<String>,
}

/// What is known of the person's voice, under the microphone it was heard on.
/// One voice taught to the end, or the beginnings of one. Versions up to 0.65
/// kept one for each microphone.
type Voices = BTreeMap<String, VoiceLockProfile>;

/// Strictly on-device JSON store for `voice-lock-profile.json`.
#[derive(Debug, Clone)]
pub struct VoiceLockProfileStore {
    path: PathBuf,
}

impl VoiceLockProfileStore {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    /// Everything that is kept, or why a file that is there cannot be used.
    pub fn load(&self) -> io::Result<Voices> {
        let bytes = match std::fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Voices::new()),
            Err(error) => return Err(error),
        };
        let kept = match serde_json::from_slice::<VoiceLockProfileArchive>(&bytes) {
            Ok(archive) => archive.profiles,
            // The first versions kept a single voice and no list.
            Err(_) => {
                let only: VoiceLockProfile = serde_json::from_slice(&bytes)?;
                let key = device_key(only.enrolled_device_uid.as_deref()).to_owned();
                Voices::from([(key, only)])
            }
        };
        let had_some = !kept.is_empty();
        let usable: Voices = kept
            .into_iter()
            .filter(|(_, voice)| is_valid_profile(voice))
            .collect();
        if had_some && usable.is_empty() {
            return Err(io::ErrorKind::InvalidData.into());
        }
        Ok(usable)
    }

    /// Put these voices in the place of all that is kept, in one write.
    fn save(&self, voices: &Voices) -> io::Result<()> {
        let last_updated_key = voices
            .iter()
            .max_by(|a, b| a.1.updated_at.cmp(&b.1.updated_at))
            .map(|(key, _)| key.clone());
        write_json(
            &self.path,
            &VoiceLockProfileArchive {
                version: 2,
                profiles: voices.clone(),
                last_updated_key,
            },
        )
    }

    /// Delete the voice, with whatever a write that was cut off left of it.
    pub fn clear(&self) -> io::Result<()> {
        let unfinished = format!("{PROFILE_FILENAME}.tmp.");
        if let Some(Ok(entries)) = self.path.parent().map(std::fs::read_dir) {
            for entry in entries.flatten() {
                if entry.file_name().to_string_lossy().starts_with(&unfinished) {
                    std::fs::remove_file(entry.path())?;
                }
            }
        }
        match std::fs::remove_file(&self.path) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
            _ => Ok(()),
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
    /// The voice is known. Taught once, it counts on every microphone.
    pub profile_ready: bool,
    /// Something of the voice is kept, so it can be deleted.
    pub has_profile: bool,
    /// The kept voice cannot be read. It stays until the person teaches again
    /// or deletes it.
    pub unreadable: bool,
    /// How much of a voice that is not known yet was heard on this microphone.
    pub enrolled_seconds: f64,
    pub required_seconds: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub microphone_name: Option<String>,
}

/// One teaching of the voice, from Start until all of it is known or the page
/// is closed.
#[derive(Debug)]
pub struct Lesson {
    /// A voice is known already. It stays as it is until this one is whole.
    replaces: bool,
    device_uid: Option<String>,
    taught: Option<VoiceLockProfile>,
}

impl Lesson {
    pub fn seconds(&self) -> f64 {
        self.taught
            .as_ref()
            .map_or(0.0, |voice| voice.enrolled_seconds)
    }
}

/// A piece of a lesson that can be added to it.
pub struct Heard {
    embedding: Vec<f32>,
    stats: VoiceLockAudioStats,
}

/// Why a piece of a lesson was not added.
#[derive(Debug)]
pub enum NotTaught {
    Rejected(VoiceLockEnrollmentRejection),
    Failed(io::Error),
}

#[derive(Debug, Default)]
struct VoiceLockState {
    enabled: bool,
    voices: Voices,
    unreadable: bool,
    reset_generation: u64,
}

impl VoiceLockState {
    fn knows_voice(&self, gate: &VoiceLockGate) -> bool {
        self.voices
            .values()
            .any(|voice| voice.is_ready_with(gate.required_enrolled_seconds))
    }

    /// A voice that is taught to the end is the only one. Until then its
    /// beginning is kept beside whatever else there is.
    fn keep(
        &mut self,
        voice: VoiceLockProfile,
        gate: &VoiceLockGate,
        store: &VoiceLockProfileStore,
    ) -> io::Result<()> {
        let key = device_key(voice.enrolled_device_uid.as_deref()).to_owned();
        let mut voices = if voice.is_ready_with(gate.required_enrolled_seconds) {
            Voices::new()
        } else {
            self.voices.clone()
        };
        voices.insert(key, voice);
        store.save(&voices)?;
        self.voices = voices;
        self.unreadable = false;
        Ok(())
    }
}

/// Manages opt-in Voice Lock state, teaching, per-word Viterbi speaker
/// filtering, and 1-click reset.
pub struct VoiceLockService {
    gate: VoiceLockGate,
    word_config: WordFilterConfig,
    store: VoiceLockProfileStore,
    cleaner_owner_path: PathBuf,
    settings_path: PathBuf,
    embedder: Arc<dyn VoiceEmbedder>,
    /// Native `ore_speaker` handle when opened from disk (for `last_voices`,
    /// `work_ahead`, and `forget`). `None` for mock embedders in unit tests.
    ore_embedder: Option<Arc<OreSpeakerEmbedder>>,
    /// A late pause must not hold the speaker lock needed to verify words.
    pause_embedder: Arc<dyn VoiceEmbedder>,
    state: Arc<Mutex<VoiceLockState>>,
}

impl VoiceLockService {
    pub fn open(support_root: &Path, models_root: &Path) -> Self {
        let primary = Arc::new(OreSpeakerEmbedder::from_models_root(
            models_root.to_path_buf(),
        ));
        let pause = Arc::new(OreSpeakerEmbedder::from_models_root(
            models_root.to_path_buf(),
        ));
        Self::with_embedders_inner(
            support_root,
            Arc::clone(&primary) as Arc<dyn VoiceEmbedder>,
            Some(primary),
            pause,
        )
    }

    pub fn with_embedder(support_root: &Path, embedder: Arc<dyn VoiceEmbedder>) -> Self {
        Self::with_embedders(support_root, Arc::clone(&embedder), embedder)
    }

    fn with_embedders(
        support_root: &Path,
        embedder: Arc<dyn VoiceEmbedder>,
        pause_embedder: Arc<dyn VoiceEmbedder>,
    ) -> Self {
        Self::with_embedders_inner(support_root, embedder, None, pause_embedder)
    }

    fn with_embedders_inner(
        support_root: &Path,
        embedder: Arc<dyn VoiceEmbedder>,
        ore_embedder: Option<Arc<OreSpeakerEmbedder>>,
        pause_embedder: Arc<dyn VoiceEmbedder>,
    ) -> Self {
        let store = VoiceLockProfileStore::new(support_root.join(PROFILE_FILENAME));
        let cleaner_owner_path = support_root.join(CLEANER_OWNER_FILENAME);
        let settings_path = support_root.join("settings.json");
        let kept = store.load();
        Self {
            gate: VoiceLockGate::new(),
            word_config: WordFilterConfig::default(),
            state: Arc::new(Mutex::new(VoiceLockState {
                enabled: read_enabled_setting(&settings_path),
                unreadable: kept.is_err(),
                voices: kept.unwrap_or_default(),
                reset_generation: 0,
            })),
            store,
            cleaner_owner_path,
            settings_path,
            embedder,
            ore_embedder,
            pause_embedder,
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

    /// Whether it listens for the owner: turned on, and with all it needs. The
    /// same with every microphone, so nothing is asked of the sound system.
    pub fn is_on(&self) -> bool {
        let is_wanted = {
            let state = self.state();
            state.enabled && state.knows_voice(&self.gate)
        };
        is_wanted && self.model_ready()
    }

    pub fn model_ready(&self) -> bool {
        self.embedder.is_available()
    }

    pub fn requires_match(&self) -> bool {
        let state = self.state();
        state.enabled && state.knows_voice(&self.gate)
    }

    /// Whether a voiceprint is known (regardless of the opt-in toggle).
    pub fn knows_voice(&self) -> bool {
        self.state().knows_voice(&self.gate)
    }

    pub fn set_enabled(&self, enabled: bool) -> io::Result<()> {
        write_enabled_setting(&self.settings_path, enabled)?;
        self.state().enabled = enabled;
        Ok(())
    }

    /// The voice a take on this microphone is compared with, if one is known.
    pub(crate) fn known_voice(&self, active_device_uid: Option<&str>) -> Option<VoiceLockProfile> {
        choose_reference(
            &self.state().voices,
            active_device_uid,
            self.gate.required_enrolled_seconds,
        )
        .cloned()
    }

    /// Monotonic counter incremented on every [`Self::reset`].
    pub(crate) fn reset_generation(&self) -> u64 {
        self.state().reset_generation
    }

    /// Builds 80 ms FDDT rows AND the whole-take voice embedding in one
    /// ResNet34 pass (falling back to `build_fddt_watching` + `embed` for mock
    /// embedders in unit tests).
    pub(crate) fn build_fddt_with_whole(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        stop: Option<&AtomicBool>,
    ) -> Option<PreparedPlainVoice> {
        if samples_16k.is_empty() || !self.is_enabled() {
            return None;
        }
        let profile = self.known_voice(active_device_uid)?;
        if profile.enrolled_device_uid.as_deref() != active_device_uid
            || !self.embedder.is_available()
        {
            return None;
        }
        let owner_embedding = l2_normalize(&profile.embedding)?;
        if let Some(ore) = &self.ore_embedder {
            let (fddt, steps, whole_voice) =
                ore.build_fddt_with_whole(samples_16k, &owner_embedding, stop)?;
            return Some(PreparedPlainVoice {
                owner_embedding,
                fddt,
                steps,
                whole_voice,
            });
        }
        let (fddt, steps) =
            self.embedder
                .build_fddt_watching(samples_16k, &owner_embedding, stop)?;
        let whole_voice = self.embedder.embed(samples_16k);
        Some(PreparedPlainVoice {
            owner_embedding,
            fddt,
            steps,
            whole_voice,
        })
    }

    /// Precomputes speaker frames while the key is held (`ore_speaker_work_ahead`).
    pub(crate) fn work_ahead(&self, samples_16k: &[f32], stop: Option<&AtomicBool>) {
        if let Some(ore) = &self.ore_embedder {
            ore.work_ahead(samples_16k, stop);
        }
    }

    /// Releases cached work-ahead speaker state (`ore_speaker_forget`).
    pub(crate) fn forget_ahead(&self) {
        if let Some(ore) = &self.ore_embedder {
            ore.forget_ahead();
        }
    }

    /// Deletes everything that is known of the voice and invalidates any
    /// in-flight background enrollment.
    pub fn reset(&self) -> io::Result<()> {
        {
            let mut state = self.state();
            state.reset_generation = state.reset_generation.wrapping_add(1);
            self.store.clear()?;
            if self.cleaner_owner_path.exists() {
                let _ = std::fs::remove_file(&self.cleaner_owner_path);
            }
            state.voices.clear();
            state.unreadable = false;
        }
        self.set_enabled(false)
    }

    /// Start teaching. It goes on where the last one stopped on this
    /// microphone, or begins anew when a voice is known already.
    pub fn begin_lesson(&self, active_device_uid: Option<&str>) -> Lesson {
        let state = self.state();
        let replaces = state.unreadable || state.knows_voice(&self.gate);
        let begun = state.voices.get(device_key(active_device_uid));
        Lesson {
            replaces,
            device_uid: active_device_uid.map(str::to_owned),
            taught: begun.filter(|_| !replaces).cloned(),
        }
    }

    /// Listen to 16 kHz mono sound of a lesson, without the speech model.
    pub fn hear(&self, samples_16k: &[f32]) -> Result<Heard, NotTaught> {
        let stats = VoiceLockGate::analyze_audio(samples_16k, SAMPLE_RATE);
        if let Some(reason) =
            self.gate
                .diagnose_enrollment_samples(&stats, samples_16k, SAMPLE_RATE)
        {
            return Err(NotTaught::Rejected(reason));
        }
        let seconds = samples_16k.len() as f64 / f64::from(SAMPLE_RATE);
        match self.embedder.embed(samples_16k) {
            Some(embedding) => Ok(Heard {
                embedding,
                stats: stats.read_aloud(seconds),
            }),
            None => Err(NotTaught::Failed(io::Error::other(
                "the speaker model did not answer",
            ))),
        }
    }

    /// Add what was heard to a lesson. `true` once the voice is known: it is
    /// then the only one, and Voice Lock is on.
    pub fn teach(&self, lesson: &mut Lesson, heard: Heard) -> Result<bool, NotTaught> {
        let voice = self
            .gate
            .enroll_checked(
                lesson.taught.as_ref(),
                &heard.embedding,
                &heard.stats,
                lesson.device_uid.as_deref(),
                iso8601_now(),
            )
            .map_err(NotTaught::Rejected)?;
        let done = voice.is_ready_with(self.gate.required_enrolled_seconds);
        if done || !lesson.replaces {
            self.state()
                .keep(voice.clone(), &self.gate, &self.store)
                .map_err(NotTaught::Failed)?;
        }
        lesson.taught = Some(voice);
        if done {
            self.set_enabled(true).map_err(NotTaught::Failed)?;
        }
        Ok(done)
    }

    /// Status for the window and the tray, with what an unfinished teaching on
    /// this microphone has reached.
    pub fn status_for_device(
        &self,
        active_device_uid: Option<&str>,
        microphone_name: Option<String>,
    ) -> VoiceLockStatus {
        let model_ready = self.model_ready();
        let state = self.state();
        let profile_ready = state.knows_voice(&self.gate);
        let begun = state.voices.get(device_key(active_device_uid));
        VoiceLockStatus {
            enabled: state.enabled,
            model_ready,
            profile_ready,
            has_profile: state.unreadable || !state.voices.is_empty(),
            unreadable: state.unreadable,
            enrolled_seconds: begun
                .filter(|_| !profile_ready)
                .map_or(0.0, |voice| voice.enrolled_seconds.max(0.0)),
            required_seconds: DEFAULT_REQUIRED_ENROLLED_SECONDS,
            microphone_name,
        }
    }

    /// Evaluates one recognized take at 16 kHz mono PCM without modifying audio.
    /// While no voice is known, clean solo speech enrolls on a background thread
    /// with zero added paste latency.
    pub fn evaluate_take(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
    ) -> VoiceLockDecision {
        self.evaluate_internal(samples_16k, active_device_uid, true)
    }

    /// Evaluates timed words from one recognized take using single-pass dense
    /// speaker scanning + 2-state Viterbi filtering, falling back cleanly to
    /// whole-take gating when word timestamps or dense scan curves are absent.
    /// Guarantees byte-identical `PassThrough` when disabled or unenrolled.
    pub fn filter_words(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
    ) -> VoiceLockWordFilterResult {
        self.filter_words_internal(samples_16k, words, active_device_uid, true, true)
    }

    /// Per-word Voice Lock filter for Reed aloud: uses the known voiceprint
    /// even when the Settings toggle is off, and never enrolls audio.
    pub fn filter_words_for_game(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
    ) -> VoiceLockWordFilterResult {
        self.filter_words_internal(samples_16k, words, active_device_uid, false, false)
    }

    /// Computes in-encoder Target-Speaker conditioning inputs (`emb256` +
    /// 80 ms `[T][4]` FDDT features) when Voice Lock is on, speaker weights are
    /// available, and the voice was taught on this very microphone. On any
    /// other `None` comes back with zero work, as on the Mac: the words are
    /// compared with the voice after they are written.
    pub fn prepare_speaker_conditioning(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
    ) -> Option<PreparedSpeakerConditioning> {
        self.prepare_speaker_conditioning_watching(samples_16k, active_device_uid, false, None)
    }

    pub(crate) fn prepare_speaker_conditioning_watching(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        pause: bool,
        stop: Option<&AtomicBool>,
    ) -> Option<PreparedSpeakerConditioning> {
        self.prepare_speaker_conditioning_inner(samples_16k, active_device_uid, true, pause, stop)
    }

    /// Same as [`Self::prepare_speaker_conditioning_watching`] for Reed aloud:
    /// uses the known voiceprint even if the Settings toggle is off.
    pub(crate) fn prepare_speaker_conditioning_for_game(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        pause: bool,
        stop: Option<&AtomicBool>,
    ) -> Option<PreparedSpeakerConditioning> {
        self.prepare_speaker_conditioning_inner(samples_16k, active_device_uid, false, pause, stop)
    }

    fn prepare_speaker_conditioning_inner(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        require_enabled: bool,
        pause: bool,
        stop: Option<&AtomicBool>,
    ) -> Option<PreparedSpeakerConditioning> {
        if samples_16k.is_empty() {
            return None;
        }
        if require_enabled && !self.is_enabled() {
            return None;
        }
        let profile = self.known_voice(active_device_uid)?;
        let embedder = if pause {
            &self.pause_embedder
        } else {
            &self.embedder
        };
        if profile.enrolled_device_uid.as_deref() != active_device_uid || !embedder.is_available() {
            return None;
        }
        let owner_embedding = l2_normalize(&profile.embedding)?;
        let (fddt, steps) = embedder.build_fddt_watching(samples_16k, &owner_embedding, stop)?;
        Some(PreparedSpeakerConditioning {
            owner_embedding,
            fddt,
            steps,
        })
    }

    /// Judge only an ordinary whole reading made with the selected voice.
    pub fn should_hold_stranger(&self, fddt: &[f32], samples: &[f32], uid: Option<&str>) -> bool {
        self.is_enabled()
            && self
                .known_voice(uid)
                .is_some_and(|voice| self.gate.should_hold_stranger(fddt, samples, &voice))
    }

    /// Recheck the known voice and quiet/whisper safeguards at delivery.
    /// This check never enrolls audio that may belong to a stranger.
    pub fn can_hold_take(&self, samples: &[f32], uid: Option<&str>) -> bool {
        self.can_hold_take_inner(samples, uid, true)
    }

    /// Same as [`Self::can_hold_take`] for Reed aloud.
    pub fn can_hold_take_for_game(&self, samples: &[f32], uid: Option<&str>) -> bool {
        self.can_hold_take_inner(samples, uid, false)
    }

    fn can_hold_take_inner(
        &self,
        samples: &[f32],
        uid: Option<&str>,
        require_enabled: bool,
    ) -> bool {
        let stats = VoiceLockGate::analyze_audio(samples, SAMPLE_RATE);
        (!require_enabled || self.is_enabled())
            && self
                .known_voice(uid)
                .is_some_and(|voice| self.fail_open(&stats, &voice).is_none())
    }

    /// The voice is compared on the terms of the microphone that taught it.
    fn fail_open(
        &self,
        stats: &VoiceLockAudioStats,
        voice: &VoiceLockProfile,
    ) -> Option<VoiceLockKeepReason> {
        self.gate
            .precheck_fail_open(stats, voice.enrolled_device_uid.as_deref(), Some(voice))
    }

    /// Deterministic synchronous variant for unit/integration tests.
    #[cfg(test)]
    pub(crate) fn evaluate_take_sync(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
    ) -> VoiceLockDecision {
        self.evaluate_internal(samples_16k, active_device_uid, false)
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

    fn precheck_and_maybe_enroll(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
        require_enabled: bool,
    ) -> Result<(VoiceLockProfile, VoiceLockAudioStats), VoiceLockKeepReason> {
        let (enabled, generation, may_learn) = {
            let state = self.state();
            // A file that cannot be read may hold the voice, so nobody else's
            // may take its place unasked.
            let may_learn = require_enabled && !state.unreadable && !state.knows_voice(&self.gate);
            (state.enabled, state.reset_generation, may_learn)
        };
        // Opt-in only: zero overhead when disabled.
        if require_enabled && !enabled {
            return Err(VoiceLockKeepReason::ProfileNotReady);
        }
        if !self.embedder.is_available() || samples_16k.is_empty() {
            return Err(VoiceLockKeepReason::SimilarityUnavailable);
        }

        let stats = VoiceLockGate::analyze_audio(samples_16k, SAMPLE_RATE);
        let Some(voice) = self.known_voice(active_device_uid) else {
            // No voice is known yet: the first clean takes teach it.
            if may_learn
                && self
                    .gate
                    .is_clean_enrollment_candidate_samples(&stats, samples_16k, SAMPLE_RATE)
            {
                self.schedule_enrollment(
                    samples_16k.to_vec(),
                    stats,
                    active_device_uid.map(str::to_string),
                    generation,
                    enroll_in_background,
                );
            }
            return Err(VoiceLockKeepReason::ProfileNotReady);
        };
        match self.fail_open(&stats, &voice) {
            Some(reason) => Err(reason),
            None => Ok((voice, stats)),
        }
    }

    fn evaluate_internal(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
    ) -> VoiceLockDecision {
        let (profile, stats) = match self.precheck_and_maybe_enroll(
            samples_16k,
            active_device_uid,
            enroll_in_background,
            true,
        ) {
            Ok(ready) => ready,
            Err(reason) => return VoiceLockDecision::Keep(reason),
        };
        let similarity = self.embedder.similarity(samples_16k, &profile.embedding);
        self.gate.evaluate(
            &stats,
            similarity.map(|s| s.whole),
            similarity.map(|s| s.max_sub_window),
            profile.enrolled_device_uid.as_deref(),
            Some(&profile),
        )
    }

    fn filter_words_internal(
        &self,
        samples_16k: &[f32],
        words: &[TimedWord],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
        require_enabled: bool,
    ) -> VoiceLockWordFilterResult {
        let (profile, stats) = match self.precheck_and_maybe_enroll(
            samples_16k,
            active_device_uid,
            enroll_in_background,
            require_enabled,
        ) {
            Ok(ready) => ready,
            Err(reason) => return VoiceLockWordFilterResult::PassThrough(reason),
        };

        if !words.is_empty() {
            if let Some(scanned) = self.embedder.scan(samples_16k, &profile.embedding) {
                return self.gate.viterbi_filter_words(
                    true,
                    &stats,
                    profile.enrolled_device_uid.as_deref(),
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
            profile.enrolled_device_uid.as_deref(),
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
            if !state.enabled || state.reset_generation != generation || state.knows_voice(&gate) {
                return;
            }
            let begun = state.voices.get(device_key(device_uid.as_deref()));
            if let Some(voice) = gate.enroll(begun, &embedding, &stats, device_uid.as_deref(), now)
            {
                let _ = state.keep(voice, &gate, &store);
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

fn read_enabled_setting(path: &Path) -> bool {
    settings(path)
        .get("voiceLockEnabled")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
}

fn write_enabled_setting(path: &Path, enabled: bool) -> io::Result<()> {
    set_setting(path, "voiceLockEnabled", enabled)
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
        let status = service.status_for_device(None, None);
        assert!(!status.model_ready && !status.has_profile && !status.unreadable);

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
        assert!(service.known_voice(Some("mic-1")).is_none());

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
        assert!(service.requires_match());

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
    fn a_voice_learned_while_dictating_counts_on_every_microphone_until_it_is_deleted() {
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
        assert!(service.requires_match());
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

        // 4. The voice is known on any other microphone, and so is a stranger.
        assert_eq!(
            service.evaluate_take_sync(&user_clip, Some("mic-B")),
            VoiceLockDecision::Keep(VoiceLockKeepReason::SpeakerMatched)
        );
        assert!(matches!(
            service.evaluate_take_sync(&stranger_clip, Some("mic-B")),
            VoiceLockDecision::SuppressStranger { score } if score < 0.20
        ));
        assert_eq!(kept(&root).into_keys().collect::<Vec<_>>(), ["mic-A"]);

        // 5. 1-click reset wipes persisted voiceprint completely.
        service.reset().unwrap();
        let status = service.status_for_device(Some("mic-A"), None);
        assert!(!status.enabled && !status.has_profile && !status.profile_ready);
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
        assert!(service.requires_match());

        // Ready + matching mic -> Some(emb256 + FDDT).
        let prepared = service
            .prepare_speaker_conditioning(&clip, Some("mic-A"))
            .expect("ready profile on enrolled mic yields speaker conditioning");
        assert_eq!(prepared.owner_embedding.len(), EMBEDDING_DIMENSION);
        assert!(prepared.steps > 0);
        assert_eq!(prepared.fddt.len(), prepared.steps * 4);
        assert!(service.can_hold_take(&clip, Some("mic-A")));
        assert!(service.can_hold_take(&clip, Some("mic-B")));
        assert!(!service.can_hold_take(&vec![0.0; clip.len()], Some("mic-A")));

        // Different mic -> None: there the written words are compared.
        assert!(service
            .prepare_speaker_conditioning(&clip, Some("mic-B"))
            .is_none());

        // Turning off immediately clears conditioning for dictation.
        service.set_enabled(false).unwrap();
        assert!(!service.can_hold_take(&clip, Some("mic-A")));
        assert!(service
            .prepare_speaker_conditioning(&clip, Some("mic-A"))
            .is_none());

        // Reed aloud still uses the known voiceprint even when the Settings toggle is off.
        assert!(service.knows_voice());
        assert!(service.can_hold_take_for_game(&clip, Some("mic-A")));
        assert!(service
            .prepare_speaker_conditioning_for_game(&clip, Some("mic-A"), false, None)
            .is_some());

        // Even when dictation would learn a new voice, the game never does.
        service.reset().unwrap();
        service.set_enabled(true).unwrap();
        let word = TimedWord {
            start_seconds: 0.0,
            end_seconds: 3.0,
        };
        assert!(matches!(
            service.filter_words_for_game(&clip, &[word], Some("mic-A")),
            VoiceLockWordFilterResult::PassThrough(VoiceLockKeepReason::ProfileNotReady)
        ));
        assert!(!service.knows_voice());
        assert!(kept(&root).is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_pause_uses_its_own_speaker_session_and_stop_but_the_same_profile() {
        struct Second(Arc<AtomicBool>);
        impl VoiceEmbedder for Second {
            fn is_available(&self) -> bool {
                true
            }
            fn embed(&self, _: &[f32]) -> Option<Vec<f32>> {
                panic!("a pause must never teach a voice")
            }
            fn build_fddt_watching(
                &self,
                _: &[f32],
                owner: &[f32],
                stop: Option<&AtomicBool>,
            ) -> Option<(Vec<f32>, usize)> {
                assert_eq!(owner, unit_vector(0));
                assert!(std::ptr::eq(stop.unwrap(), self.0.as_ref()));
                Some((vec![0.8, 0.8, 0.0, 1.0], 1))
            }
        }
        let root = temp_root("pause-voice");
        let stop = Arc::new(AtomicBool::new(false));
        let service = VoiceLockService::with_embedders(
            &root,
            Arc::new(PitchEmbedder::new()),
            Arc::new(Second(Arc::clone(&stop))),
        );
        let mic = Some("mic-A");
        let mut lesson = service.begin_lesson(mic);
        for _ in 0..3 {
            read_aloud(&service, &mut lesson, OWNER_HZ);
        }
        let samples = voiced_signal(0.5, 0.20, OWNER_HZ);
        let pause =
            || service.prepare_speaker_conditioning_watching(&samples, mic, true, Some(&stop));
        assert_eq!(pause().unwrap().steps, 1);
        assert!(service
            .prepare_speaker_conditioning(&samples, mic)
            .is_none());
        service.reset().unwrap();
        assert!(pause().is_none());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// What the service leaves on the disk.
    fn kept(root: &Path) -> Voices {
        VoiceLockProfileStore::new(root.join(PROFILE_FILENAME))
            .load()
            .unwrap()
    }

    fn service_at(root: &Path) -> VoiceLockService {
        VoiceLockService::with_embedder(root, Arc::new(PitchEmbedder::new()))
    }

    const OWNER_HZ: f64 = 150.0;
    const OTHER_HZ: f64 = 290.0;

    /// 4.2 s of a voice, added to a lesson. Three of them are a whole voice.
    fn read_aloud(service: &VoiceLockService, lesson: &mut Lesson, hz: f64) -> bool {
        let heard = service.hear(&voiced_signal(4.2, 0.20, hz)).unwrap();
        service.teach(lesson, heard).unwrap()
    }

    fn hears(service: &VoiceLockService, hz: f64, microphone: &str) -> VoiceLockDecision {
        service.evaluate_take_sync(&voiced_signal(2.5, 0.20, hz), Some(microphone))
    }

    #[test]
    fn teaching_says_what_is_wrong_and_turns_voice_lock_on_when_the_voice_is_whole() {
        let root = temp_root("teaching");
        let service = service_at(&root);
        let mut lesson = service.begin_lesson(Some("mic-A"));
        assert!(matches!(
            service.hear(&voiced_signal(3.0, 0.0005, OWNER_HZ)),
            Err(NotTaught::Rejected(VoiceLockEnrollmentRejection::TooQuiet))
        ));
        assert!(!read_aloud(&service, &mut lesson, OWNER_HZ));
        let stranger = service.hear(&voiced_signal(4.2, 0.20, OTHER_HZ)).unwrap();
        assert!(matches!(
            service.teach(&mut lesson, stranger),
            Err(NotTaught::Rejected(
                VoiceLockEnrollmentRejection::AnotherVoice
            ))
        ));
        assert!(!read_aloud(&service, &mut lesson, OWNER_HZ));
        assert!(!service.is_enabled());
        assert!(read_aloud(&service, &mut lesson, OWNER_HZ));

        let status = service.status_for_device(Some("mic-B"), Some("Headset".into()));
        assert!(status.enabled && status.profile_ready && status.has_profile);
        assert_eq!(status.microphone_name.as_deref(), Some("Headset"));
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The computer may have a new owner, and an old voice must not stay
    /// behind on a microphone that is unplugged.
    #[test]
    fn a_voice_taught_again_is_the_only_one_left() {
        let root = temp_root("again");
        let service = service_at(&root);
        let mut lesson = service.begin_lesson(Some("mic-A"));
        while !read_aloud(&service, &mut lesson, OWNER_HZ) {}

        let mut again = service.begin_lesson(Some("mic-B"));
        assert_eq!(again.seconds(), 0.0);
        while !read_aloud(&service, &mut again, OTHER_HZ) {
            assert_eq!(
                kept(&root).into_keys().collect::<Vec<_>>(),
                ["mic-A"],
                "the old voice stays until the new one is whole"
            );
        }
        assert_eq!(kept(&root).into_keys().collect::<Vec<_>>(), ["mic-B"]);
        for microphone in ["mic-A", "mic-B", "mic-C"] {
            assert!(hears(&service, OTHER_HZ, microphone).should_keep());
            assert!(!hears(&service, OWNER_HZ, microphone).should_keep());
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Closing the page, or the app going away, in the middle of a lesson.
    #[test]
    fn a_lesson_that_breaks_off_loses_nothing() {
        let root = temp_root("broken-off");
        {
            let service = service_at(&root);
            let mut first = service.begin_lesson(Some("mic-A"));
            assert!(!read_aloud(&service, &mut first, OWNER_HZ));
        }
        // The first lesson goes on where it stopped.
        let service = service_at(&root);
        let status = service.status_for_device(Some("mic-A"), None);
        assert!(!status.profile_ready && (4.0..5.0).contains(&status.enrolled_seconds));
        let mut first = service.begin_lesson(Some("mic-A"));
        assert!(!read_aloud(&service, &mut first, OWNER_HZ));
        assert!(read_aloud(&service, &mut first, OWNER_HZ));

        // Teaching again breaks off twice, on the same and on another microphone.
        let before = std::fs::read(root.join(PROFILE_FILENAME)).unwrap();
        for microphone in ["mic-A", "mic-B"] {
            let mut again = service.begin_lesson(Some(microphone));
            assert!(!read_aloud(&service, &mut again, OTHER_HZ));
            assert!(!read_aloud(&service, &mut again, OTHER_HZ));
        }
        assert_eq!(std::fs::read(root.join(PROFILE_FILENAME)).unwrap(), before);
        let after = service_at(&root);
        assert!(after.requires_match());
        assert!(hears(&after, OWNER_HZ, "mic-B").should_keep());
        assert!(!hears(&after, OTHER_HZ, "mic-A").should_keep());

        // So does an app that ends while it writes the file.
        std::fs::write(root.join("voice-lock-profile.json.tmp.1.w-1-1"), b"{").unwrap();
        let after = service_at(&root);
        assert!(after.requires_match());
        after.reset().unwrap();
        let left: Vec<_> = std::fs::read_dir(&root)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(left, ["settings.json"], "deleting leaves nothing of it");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// `voice-lock-profile.json` as 0.65.0 writes it: a voice for each
    /// microphone, with `prototypes` once it is ready.
    #[test]
    fn the_voices_of_0_65_are_known_on_every_microphone() {
        let voice = |dominant: usize, seconds: f64, uid: &str, updated: &str| {
            let mut kept = serde_json::json!({
                "embedding": unit_vector(dominant), "enrolledSeconds": seconds, "sampleCount": 3,
                "enrolledDeviceUID": uid, "updatedAt": updated,
            });
            if seconds >= 12.0 {
                kept["prototypes"] = serde_json::json!([{
                    "slot": "anchorClean", "embedding": unit_vector(dominant), "voicedSeconds": seconds,
                    "rmsDBFS": -21.5, "immutable": true, "updatedAt": updated,
                }]);
            }
            kept
        };
        let root = temp_root("from-0-65");
        let old = serde_json::json!({
            "version": 2,
            "profiles": {
                "{0.0.1.00000000}.{a}": voice(0, 12.6, "{0.0.1.00000000}.{a}", "2026-12-01T09:00:00Z"),
                "{0.0.1.00000000}.{b}": voice(1, 12.6, "{0.0.1.00000000}.{b}", "2026-12-20T09:00:00Z"),
                "{0.0.1.00000000}.{c}": voice(0, 4.2, "{0.0.1.00000000}.{c}", "2026-12-21T09:00:00Z"),
            },
            "lastUpdatedKey": "{0.0.1.00000000}.{c}",
        });
        std::fs::write(
            root.join(PROFILE_FILENAME),
            serde_json::to_vec_pretty(&old).unwrap(),
        )
        .unwrap();
        let service = service_at(&root);
        service.set_enabled(true).unwrap();
        // Its own voice on the first, the newest whole one everywhere else.
        assert!(hears(&service, OWNER_HZ, "{0.0.1.00000000}.{a}").should_keep());
        for microphone in ["{0.0.1.00000000}.{b}", "{0.0.1.00000000}.{c}", "new"] {
            assert!(hears(&service, OTHER_HZ, microphone).should_keep());
            assert!(!hears(&service, OWNER_HZ, microphone).should_keep());
        }
        assert_eq!(kept(&root).len(), 3, "a dictation changes nothing");

        // Teaching again leaves one.
        let mut again = service.begin_lesson(Some("new"));
        while !read_aloud(&service, &mut again, OWNER_HZ) {}
        assert_eq!(kept(&root).into_keys().collect::<Vec<_>>(), ["new"]);

        // The first versions kept one voice and no list.
        let first = voice(0, 13.0, "mic-A", "2026-12-01T09:00:00Z");
        std::fs::write(root.join(PROFILE_FILENAME), first.to_string()).unwrap();
        assert!(hears(&service_at(&root), OWNER_HZ, "mic-B").should_keep());
        assert_eq!(kept(&root).into_keys().collect::<Vec<_>>(), ["mic-A"]);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_voice_that_cannot_be_read_is_said_and_stays_until_the_person_decides() {
        let root = temp_root("unreadable");
        let file = root.join(PROFILE_FILENAME);
        for broken in [
            "",
            "{\"version\": 2, \"profiles\": {\"mic-A\": {\"embed",
            r#"{"version":2,"profiles":{"mic-A":{"embedding":[1.0],"enrolledSeconds":13.0,"sampleCount":3,"enrolledDeviceUID":"mic-A","updatedAt":"2026-12-01T09:00:00Z"}}}"#,
        ] {
            std::fs::write(&file, broken).unwrap();
            let service = service_at(&root);
            service.set_enabled(true).unwrap();
            let status = service.status_for_device(Some("mic-A"), None);
            assert!(status.unreadable && status.has_profile && !status.profile_ready);

            // Words pass, and no voice is learned over the file.
            for _ in 0..4 {
                assert!(hears(&service, OTHER_HZ, "mic-A").should_keep());
            }
            let mut lesson = service.begin_lesson(Some("mic-A"));
            assert!(!read_aloud(&service, &mut lesson, OWNER_HZ));
            assert!(!read_aloud(&service, &mut lesson, OWNER_HZ));
            assert_eq!(std::fs::read_to_string(&file).unwrap(), broken);

            assert!(read_aloud(&service, &mut lesson, OWNER_HZ));
            let status = service.status_for_device(Some("mic-A"), None);
            assert!(status.profile_ready && !status.unreadable);
            assert_eq!(kept(&root).len(), 1);
        }
        std::fs::write(&file, "{").unwrap();
        let service = service_at(&root);
        service.reset().unwrap();
        assert!(!service.status_for_device(None, None).unreadable && !file.exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_voice_that_cannot_be_saved_is_not_said_to_be_known() {
        let root = temp_root("unsaved");
        let service = service_at(&root);
        let mut lesson = service.begin_lesson(Some("mic-A"));
        assert!(!read_aloud(&service, &mut lesson, OWNER_HZ));
        assert!(!read_aloud(&service, &mut lesson, OWNER_HZ));
        // A folder in the place of the file: nothing can be written there.
        std::fs::remove_file(root.join(PROFILE_FILENAME)).unwrap();
        std::fs::create_dir_all(root.join(PROFILE_FILENAME).join("x")).unwrap();
        let heard = service.hear(&voiced_signal(4.2, 0.20, OWNER_HZ)).unwrap();
        assert!(matches!(
            service.teach(&mut lesson, heard),
            Err(NotTaught::Failed(_))
        ));
        assert!(!service.requires_match() && !service.is_enabled());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn forget_ahead_does_not_open_unloaded_speaker_weights() {
        let root = temp_root("forget-ahead-lazy");
        let dir = root.join("speaker");
        std::fs::create_dir_all(&dir).unwrap();
        let weight = dir.join("weight.bin");
        let file = std::fs::File::create(&weight).unwrap();
        file.set_len(SPEAKER_WEIGHT_BYTES).unwrap();
        drop(file);

        let embedder = OreSpeakerEmbedder::from_models_root(root.clone());
        embedder.forget_ahead();
        assert!(
            embedder.loaded.lock().unwrap().is_none(),
            "forget_ahead must not cold-open or hash speaker weights"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    fn macbook_room_whisper(seconds: f64) -> Vec<f32> {
        let count = (seconds * f64::from(SAMPLE_RATE)) as usize;
        let mut state: u64 = 0x1234_5678_9ABC_DEF0;
        let (mut prev_w, mut b1, mut b2, mut b_hp, mut lp1) = (0.0, 0.0, 0.0, 0.0, 0.0);
        let (mut y1, mut y2, mut f1_1, mut f1_2) = (0.0, 0.0, 0.0, 0.0);
        let a1_2 = -2.0 * 0.90 * (2.0 * std::f64::consts::PI * 1800.0 / 16_000.0).cos();
        let a2_2 = 0.90 * 0.90;
        let a1_1 = -2.0 * 0.88 * (2.0 * std::f64::consts::PI * 650.0 / 16_000.0).cos();
        let a2_1 = 0.88 * 0.88;
        let mut out = Vec::with_capacity(count);
        for i in 0..count {
            state = state
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let w = ((state >> 33) & 0x7FFF_FFFF) as f64 / f64::from(0x7FFF_FFFF_u32) * 2.0 - 1.0;
            let hp = w - 0.85 * prev_w;
            prev_w = w;
            lp1 = 0.55 * lp1 + 0.45 * hp;
            let y = 0.25 * lp1 - a1_2 * y1 - a2_2 * y2;
            y2 = y1;
            y1 = y;
            let z = 0.16 * lp1 - a1_1 * f1_1 - a2_1 * f1_2;
            f1_2 = f1_1;
            f1_1 = z;
            b1 = 0.96 * b1 + 0.04 * w;
            b2 = 0.96 * b2 + 0.04 * b1;
            b_hp = 0.992 * b_hp + 0.008 * b2;
            let bn = (b2 - b_hp) * 14.0;
            let turn = 2.0 * std::f64::consts::PI * i as f64 / 16_000.0;
            let burst = (turn * 1.5).sin().max(0.0).powi(2);
            let hm = 0.55 * (turn * 60.0).sin() + 0.83 * (turn * 120.0 + 0.7).sin();
            out.push((0.009 * hm + 0.009 * bn + (0.0002 + 0.025 * burst) * (y + z)) as f32);
        }
        out
    }

    #[test]
    fn macbook_room_hum_whisper_rejected_from_spoken_lesson_without_suppressing_precheck() {
        let root = temp_root("macbook-hum-whisper");
        let service = service_at(&root);
        let whisper_in_hum = macbook_room_whisper(3.5);

        // Today's stats-only check misses this whisper completely (ratio > 100, flatness < 0.12).
        let legacy = VoiceLockGate::analyze_audio(&whisper_in_hum, SAMPLE_RATE);
        assert!(legacy.voicing_ratio > 100.0);
        assert!(legacy.spectral_flatness < 0.12);
        assert!(!VoiceLockGate::new().is_whisper_audio(&legacy));

        // 1. Active spoken lesson must reject a whisper in a MacBook room hum as TooNoisy.
        assert!(matches!(
            service.hear(&whisper_in_hum),
            Err(NotTaught::Rejected(VoiceLockEnrollmentRejection::TooNoisy))
        ));

        // 2. Once a spoken voice is taught, `precheck_fail_open` must NOT short-circuit
        //    this whisper to `WhisperProfile` (which desktop's filter_speaker treats as fail-closed).
        let mut lesson = service.begin_lesson(Some("mic-A"));
        while !read_aloud(&service, &mut lesson, OWNER_HZ) {}
        assert!(service.requires_match());
        assert!(service.can_hold_take(&whisper_in_hum, Some("mic-A")));
        let _ = std::fs::remove_dir_all(&root);
    }
}
