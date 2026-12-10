//! On-device Pause-Only Voice Lock service for Windows and Linux desktop.
//!
//! Connects `ramble_core::voice_lock` to:
//! - Local JSON persistence (`voice-lock-profile.json`, ~1 KB 256-float vector)
//! - Opt-in toggle stored in `settings.json` (`voiceLockEnabled`, default off)
//! - Pluggable 256-dim speaker embedder (`LocalWeSpeakerEmbedder`) that checks
//!   for a local WeSpeaker INT8 ONNX model on disk and fails open cleanly when
//!   no speaker model or embedding runtime is present.
//!
//! Strictly offline: zero network calls, zero telemetry, zero cloud sync.

use ramble_core::voice_lock::{
    l2_normalize, VoiceEmbedder, VoiceLockAudioStats, VoiceLockDecision, VoiceLockGate,
    VoiceLockKeepReason, VoiceLockProfile, DEFAULT_REQUIRED_ENROLLED_SECONDS, EMBEDDING_DIMENSION,
    SAMPLE_RATE,
};
use serde::Serialize;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

/// File name of the locally learned voiceprint inside `support_root()`.
pub const PROFILE_FILENAME: &str = "voice-lock-profile.json";
/// Local model file names checked inside `<models_root>/speaker/`.
pub const WESPEAKER_MODEL_CANDIDATES: [&str; 2] = ["wespeaker_v2_int8.onnx", "wespeaker_v2.onnx"];

/// Pluggable local ONNX inference runtime for a discovered WeSpeaker model file.
pub trait OnnxWeSpeakerRuntime: Send + Sync {
    fn embed(&self, model_path: &Path, samples_16k: &[f32]) -> Option<Vec<f32>>;
}

/// Discovers a local WeSpeaker INT8 ONNX model on disk without touching the
/// network. Fails open cleanly when the model file or ONNX runtime is absent.
pub struct LocalWeSpeakerEmbedder {
    models_root: PathBuf,
    explicit_model_path: Option<PathBuf>,
    runtime: Option<Arc<dyn OnnxWeSpeakerRuntime>>,
}

impl LocalWeSpeakerEmbedder {
    pub fn from_models_root(models_root: PathBuf) -> Self {
        let explicit_model_path = std::env::var_os("OPENRAMBLE_WESPEAKER_MODEL")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from);
        Self {
            models_root,
            explicit_model_path,
            runtime: None,
        }
    }

    pub fn with_runtime(
        models_root: PathBuf,
        explicit_model_path: Option<PathBuf>,
        runtime: Option<Arc<dyn OnnxWeSpeakerRuntime>>,
    ) -> Self {
        Self {
            models_root,
            explicit_model_path,
            runtime,
        }
    }

    /// Returns the discovered local WeSpeaker ONNX file if it exists on disk.
    pub fn model_file_path(&self) -> Option<PathBuf> {
        if let Some(explicit) = &self.explicit_model_path {
            if is_non_empty_file(explicit) {
                return Some(explicit.clone());
            }
        }
        let speaker_dir = self.models_root.join("speaker");
        for name in WESPEAKER_MODEL_CANDIDATES {
            let candidate = speaker_dir.join(name);
            if is_non_empty_file(&candidate) {
                return Some(candidate);
            }
        }
        None
    }
}

impl VoiceEmbedder for LocalWeSpeakerEmbedder {
    fn is_available(&self) -> bool {
        self.runtime.is_some() && self.model_file_path().is_some()
    }

    fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
        let runtime = self.runtime.as_ref()?;
        let model_path = self.model_file_path()?;
        let raw = runtime.embed(&model_path, samples)?;
        if raw.len() != EMBEDDING_DIMENSION {
            return None;
        }
        l2_normalize(&raw)
    }
}

fn is_non_empty_file(path: &Path) -> bool {
    std::fs::metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() > 0)
}

/// Strictly on-device JSON store for `voice-lock-profile.json`.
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

    pub fn load(&self) -> Option<VoiceLockProfile> {
        let bytes = std::fs::read(&self.path).ok()?;
        let profile: VoiceLockProfile = serde_json::from_slice(&bytes).ok()?;
        if profile.embedding.len() != EMBEDDING_DIMENSION
            || !profile.embedding.iter().all(|v| v.is_finite())
            || !profile.enrolled_seconds.is_finite()
        {
            return None;
        }
        Some(profile)
    }

    pub fn save(&self, profile: &VoiceLockProfile) -> io::Result<()> {
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let bytes = serde_json::to_vec_pretty(profile).map_err(io::Error::other)?;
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

    pub fn clear(&self) -> io::Result<()> {
        match std::fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(err) => Err(err),
        }
    }
}

/// Serializable status snapshot sent to the desktop Settings window.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceLockStatus {
    pub enabled: bool,
    pub model_ready: bool,
    pub profile_ready: bool,
    pub has_profile: bool,
    pub enrolled_seconds: f64,
    pub required_seconds: f64,
}

#[derive(Debug)]
struct VoiceLockState {
    enabled: bool,
    profile: Option<VoiceLockProfile>,
    reset_generation: u64,
}

/// Manages opt-in Voice Lock state, background silent enrollment, and 1-click reset.
pub struct VoiceLockService {
    gate: VoiceLockGate,
    store: VoiceLockProfileStore,
    settings_path: PathBuf,
    embedder: Arc<dyn VoiceEmbedder>,
    state: Arc<Mutex<VoiceLockState>>,
}

impl VoiceLockService {
    pub fn open(support_root: &Path, models_root: &Path) -> Self {
        let embedder = Arc::new(LocalWeSpeakerEmbedder::from_models_root(
            models_root.to_path_buf(),
        ));
        Self::with_embedder(support_root, embedder)
    }

    pub fn with_embedder(support_root: &Path, embedder: Arc<dyn VoiceEmbedder>) -> Self {
        let store = VoiceLockProfileStore::new(support_root.join(PROFILE_FILENAME));
        let settings_path = support_root.join("settings.json");
        let enabled = read_enabled_setting(&settings_path);
        let profile = store.load();
        Self {
            gate: VoiceLockGate::new(),
            store,
            settings_path,
            embedder,
            state: Arc::new(Mutex::new(VoiceLockState {
                enabled,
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

    pub fn set_enabled(&self, enabled: bool) -> io::Result<VoiceLockStatus> {
        write_enabled_setting(&self.settings_path, enabled)?;
        self.state().enabled = enabled;
        Ok(self.status())
    }

    pub fn profile(&self) -> Option<VoiceLockProfile> {
        self.state().profile.clone()
    }

    /// Clears the locally learned voiceprint in one click and invalidates any
    /// in-flight background enrollment.
    pub fn reset(&self) -> io::Result<VoiceLockStatus> {
        {
            let mut state = self.state();
            state.reset_generation = state.reset_generation.wrapping_add(1);
            state.profile = None;
        }
        self.store.clear()?;
        Ok(self.status())
    }

    pub fn status(&self) -> VoiceLockStatus {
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
        VoiceLockStatus {
            enabled: state.enabled,
            model_ready: self.embedder.is_available(),
            profile_ready,
            has_profile: state.profile.is_some(),
            enrolled_seconds,
            required_seconds: DEFAULT_REQUIRED_ENROLLED_SECONDS,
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
        self.evaluate_internal(samples_16k, active_device_uid, true)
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

    fn evaluate_internal(
        &self,
        samples_16k: &[f32],
        active_device_uid: Option<&str>,
        enroll_in_background: bool,
    ) -> VoiceLockDecision {
        let (enabled, current_profile, generation) = {
            let state = self.state();
            (state.enabled, state.profile.clone(), state.reset_generation)
        };
        // Opt-in only: zero overhead when disabled.
        if !enabled {
            return VoiceLockDecision::Keep(VoiceLockKeepReason::ProfileNotReady);
        }
        if !self.embedder.is_available() || samples_16k.is_empty() {
            return VoiceLockDecision::Keep(VoiceLockKeepReason::SimilarityUnavailable);
        }

        let stats = VoiceLockGate::analyze_audio(samples_16k, SAMPLE_RATE);

        if let Some(reason) =
            self.gate
                .precheck_fail_open(&stats, active_device_uid, current_profile.as_ref())
        {
            if matches!(
                reason,
                VoiceLockKeepReason::ProfileNotReady | VoiceLockKeepReason::MicrophoneChanged
            ) && self.gate.is_clean_enrollment_candidate(&stats)
            {
                self.schedule_enrollment(
                    samples_16k.to_vec(),
                    stats,
                    active_device_uid.map(str::to_string),
                    generation,
                    enroll_in_background,
                );
            }
            return VoiceLockDecision::Keep(reason);
        }

        let Some(profile) = current_profile else {
            return VoiceLockDecision::Keep(VoiceLockKeepReason::ProfileNotReady);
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
            let Some(updated) = gate.enroll(
                state.profile.as_ref(),
                &embedding,
                &stats,
                device_uid.as_deref(),
                now,
            ) else {
                return;
            };
            if store.save(&updated).is_ok() {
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
    /// speaker B (~280 Hz) independently of amplitude (CMVN-like invariance).
    struct PitchEmbedder {
        calls: AtomicUsize,
    }

    impl PitchEmbedder {
        fn new() -> Self {
            Self {
                calls: AtomicUsize::new(0),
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
            // Count zero-crossings to distinguish 150 Hz vs 280 Hz regardless of gain.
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
    fn missing_local_wespeaker_model_fails_open_cleanly() {
        let root = temp_root("missing-model");
        let service = VoiceLockService::open(&root, &root.join("Models"));
        service.set_enabled(true).unwrap();

        let speech = voiced_signal(3.0, 0.2, 150.0);
        let decision = service.evaluate_take_sync(&speech, Some("mic-1"));
        assert_eq!(
            decision,
            VoiceLockDecision::Keep(VoiceLockKeepReason::SimilarityUnavailable)
        );
        assert!(service.profile().is_none());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn local_wespeaker_discovers_onnx_file_and_delegates_to_runtime() {
        struct MockRuntime;
        impl OnnxWeSpeakerRuntime for MockRuntime {
            fn embed(&self, model_path: &Path, _samples: &[f32]) -> Option<Vec<f32>> {
                assert!(model_path.ends_with("wespeaker_v2_int8.onnx"));
                Some(unit_vector(4))
            }
        }

        let root = temp_root("onnx-discovery");
        let models = root.join("Models");
        let embedder =
            LocalWeSpeakerEmbedder::with_runtime(models.clone(), None, Some(Arc::new(MockRuntime)));
        assert!(!embedder.is_available());

        let speaker_dir = models.join("speaker");
        std::fs::create_dir_all(&speaker_dir).unwrap();
        std::fs::write(speaker_dir.join("wespeaker_v2_int8.onnx"), b"fake-onnx").unwrap();

        assert!(embedder.is_available());
        let emb = embedder
            .embed(&voiced_signal(2.0, 0.2, 150.0))
            .expect("embedding");
        assert_eq!(emb.len(), EMBEDDING_DIMENSION);
        assert!((emb[4] - 1.0).abs() < 1e-5);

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

        // 4. Switching microphones fails open and starts clean re-adaptation.
        assert_eq!(
            service.evaluate_take_sync(&stranger_clip, Some("mic-B")),
            VoiceLockDecision::Keep(VoiceLockKeepReason::MicrophoneChanged)
        );
        let reloaded_profile = service.profile().expect("readapting profile");
        assert_eq!(
            reloaded_profile.enrolled_device_uid.as_deref(),
            Some("mic-B")
        );
        assert!(!reloaded_profile.is_ready());

        // 5. 1-click reset wipes persisted voiceprint completely.
        let status = service.reset().unwrap();
        assert!(!status.has_profile);
        assert!(!status.profile_ready);
        assert!(!root.join(PROFILE_FILENAME).exists());

        let _ = std::fs::remove_dir_all(&root);
    }
}
