//! Desktop voice-cleaning and English-writing chain behind the opt-in
//! `cleansOtherVoices` preference (off by default) and the one-time first-start
//! slow-computer rule (`ramble_core::slow_machine`).
//!
//! The ordinary recognizer owns its session until it has a transcript.
//! After key-up each optional wait spends the remaining release budget.
//! History always receives the original sound. The cleaner stores only the
//! enrolled owner vector and the exact voiceprint and microphone it belongs to.
//! No model download, transcript logging or audio persistence happens here.

use super::second::models::Found;
use crate::adapters::capture::Capture;
use crate::preferences::ToneProfileChoice;
use crate::voice_lock::{VoiceLockService, CLEANER_OWNER_FILENAME};
use ramble_audio::level::levelled;
use ramble_audio::resample::LiveResampler;
use ramble_core::chain::{
    can_start_fresh_english_writing, check_cleaner_accept, check_cleaner_start,
    cleaner_deadline_ms, is_in_time, should_run_cleaner_for_take, CleanerAcceptCheck,
    CleanerStartCheck, CleanerTakeCheck, EnglishWritingState, FirstSnapshot, SettleAction,
};
use ramble_core::half_cleaned;
use ramble_core::slow_machine::{
    startup_probe_plan, CachedChainCapability, ChainTier, MachineSpeed, StartupProbePlan,
    TakeChainPolicy, STARTUP_PROBE_TARGET_MS,
};
use ramble_core::voice_cleaning::{self, cosine_likeness_to_nearest};
use ramble_core::voice_lock::VoiceLockProfile;
use ramble_engine::{
    probe_machine_speed, processor_kernels, Scribe, ScribeReadOptions, SecondWatch,
    SpeakerConditioning, SpeakerFddt, VoiceCleaner, VoiceCleanerTake, CLEANER_MIN_OWNER,
    CLEANER_MIN_SAMPLES, CLEANER_OWNER_DIM,
};
use ramble_history::kept::write_json;
use ramble_text::leading_ear::HeardWord;
use ramble_text::leading_english::{self, Border, EarlyPiece, EnglishLesson, LeadingEnglish};
use ramble_text::pipeline::{Output, Run, TextPipeline, PARAGRAPH_MARK};
use ramble_text::second_ear::{desktop_language, Language};
use ramble_text::TimedWordSpan;
use serde::{Deserialize, Serialize};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant, SystemTime};

/// Manually placed 8-bit WeSep cleaner weights file name.
pub const CLEANER_FILE_NAME: &str = "wesep-cleaner-8bit.bin";

/// Persisted first-start machine speed decision file name.
pub const MACHINE_SPEED_FILENAME: &str = "machine-speed.json";

const LIVE_CHECK_INTERVAL_SAMPLES: usize = 16_000;
const EARLY_ENGLISH_MIN_CORES: usize = 4;
const EARLY_ENGLISH_LIVE_THREADS: usize = 2;

fn available_cores() -> usize {
    std::thread::available_parallelism().map_or(1, usize::from)
}

fn cleaner_live_threads(cores: usize) -> usize {
    (cores / 2).clamp(1, 2)
}

fn cleaner_finish_threads(cores: usize) -> usize {
    cores.clamp(1, 8)
}

fn scribe_finish_threads(cores: usize) -> usize {
    cores.clamp(2, 8)
}

/// On-device JSON persistence for `machine-speed.json` (`CachedChainCapability`).
#[derive(Debug, Clone)]
pub(crate) struct MachineSpeedStore {
    path: PathBuf,
}

impl MachineSpeedStore {
    pub(crate) fn new(support_root: &Path) -> Self {
        Self {
            path: support_root.join(MACHINE_SPEED_FILENAME),
        }
    }

    pub(crate) fn load(&self) -> Option<CachedChainCapability> {
        let raw = std::fs::read(&self.path).ok()?;
        serde_json::from_slice(&raw).ok()
    }

    pub(crate) fn save(&self, entry: &CachedChainCapability) -> std::io::Result<()> {
        write_json(&self.path, entry)
    }
}

/// Holds the one-time first-start [`ChainTier`] decision for this computer.
///
/// - Reads `machine-speed.json` synchronously on open (`< 1 ms`).
/// - On first start (or if CPU / schema changed), [`Self::ensure_measured_once`]
///   spawns a single background thread to run `ore_probe_speed` (~1 s) and
///   persists the resulting [`CachedChainCapability`].
/// - Never blocks app startup, key press, or Voice 5.1's first reading, and is
///   never re-measured in the middle of a take.
pub(crate) struct MachineCapabilitySlot {
    store: MachineSpeedStore,
    tier: Arc<Mutex<Option<ChainTier>>>,
    probe_started: AtomicBool,
    allowed_cpus: usize,
}

impl MachineCapabilitySlot {
    pub(crate) fn open(support_root: &Path) -> Self {
        Self::open_for_cpus(support_root, available_cores())
    }

    fn open_for_cpus(support_root: &Path, allowed_cpus: usize) -> Self {
        let store = MachineSpeedStore::new(support_root);
        let kernels = processor_kernels();
        let cpus = allowed_cpus.max(1);
        let initial = match startup_probe_plan(store.load().as_ref(), &kernels, cpus) {
            StartupProbePlan::UseCached(tier) => Some(tier),
            StartupProbePlan::MeasureOnce => None,
        };
        Self {
            store,
            tier: Arc::new(Mutex::new(initial)),
            probe_started: AtomicBool::new(initial.is_some()),
            allowed_cpus: cpus,
        }
    }

    /// Runs the ~1-second startup probe at most once on a background thread
    /// when no matching persisted decision exists yet. Returns immediately so
    /// app startup and the first dictation never wait for it.
    pub(crate) fn ensure_measured_once(&self) {
        self.ensure_measured_once_with(STARTUP_PROBE_TARGET_MS);
    }

    fn ensure_measured_once_with(&self, target_ms: u32) {
        if self.probe_started.swap(true, Ordering::SeqCst) {
            return;
        }
        let store = self.store.clone();
        let tier_slot = Arc::clone(&self.tier);
        let allowed_cpus = self.allowed_cpus;
        let _ = std::thread::Builder::new()
            .name("openramble-speed-probe".into())
            .spawn(move || {
                let Ok(measured) = probe_machine_speed(allowed_cpus.min(8), target_ms) else {
                    return;
                };
                let speed = MachineSpeed {
                    kernels: measured.kernels,
                    logical_cpus: allowed_cpus,
                    threads: measured.threads,
                    cleaner_gops: measured.cleaner_gops,
                    english_gops: measured.english_gops,
                    russian_gops: measured.russian_gops,
                    elapsed_ms: measured.elapsed_ms,
                };
                let cached = CachedChainCapability::from_probe(&speed);
                let _ = store.save(&cached);
                if let Ok(mut guard) = tier_slot.lock() {
                    *guard = Some(cached.tier);
                }
            });
    }

    /// Non-blocking read of this computer's startup capability tier.
    ///
    /// While the very first launch's 1 s background probe is still running,
    /// returns [`ChainTier::VoiceOnly`] so a take begun immediately never waits.
    pub(crate) fn current_tier(&self) -> ChainTier {
        self.tier
            .lock()
            .ok()
            .and_then(|guard| *guard)
            .unwrap_or(ChainTier::VoiceOnly)
    }
}

/// Metadata-only discovery of `wesep-cleaner-8bit.bin` beside the model.
/// Never reads file contents and never touches the network.
pub(crate) fn find_cleaner_file(
    models_root: &Path,
    active_engine_dir: Option<&Path>,
) -> Option<PathBuf> {
    let mut candidates = vec![
        models_root.join(CLEANER_FILE_NAME),
        models_root.join("VoiceCleaner").join(CLEANER_FILE_NAME),
    ];
    if let Some(dir) = active_engine_dir {
        candidates.push(dir.join(CLEANER_FILE_NAME));
        if let Some(parent) = dir.parent() {
            candidates.push(parent.join(CLEANER_FILE_NAME));
        }
    }
    candidates
        .into_iter()
        .find(|path| std::fs::metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() > 0))
}

/// 192-float WeSep ECAPA owner vector stored beside `voice-lock-profile.json`
/// (`voice-cleaner-owner.json`), bound to one exact Voice Lock voiceprint and
/// microphone UID.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CleanerOwner {
    pub embedding: Vec<f32>,
    pub voice_print: Vec<f32>,
    pub device_uid: Option<String>,
}

impl CleanerOwner {
    pub(crate) fn new(embedding: Vec<f32>, profile: &VoiceLockProfile) -> Option<Self> {
        let owner = Self {
            embedding,
            voice_print: profile.embedding.clone(),
            device_uid: profile.enrolled_device_uid.clone(),
        };
        owner.is_valid().then_some(owner)
    }

    pub(crate) fn is_valid(&self) -> bool {
        self.embedding.len() == CLEANER_OWNER_DIM
            && self.embedding.iter().all(|v| v.is_finite())
            && !self.voice_print.is_empty()
            && self.voice_print.iter().all(|v| v.is_finite())
    }

    pub(crate) fn belongs_to(&self, profile: &VoiceLockProfile) -> bool {
        self.is_valid()
            && self.voice_print == profile.embedding
            && self.device_uid == profile.enrolled_device_uid
    }
}

/// On-device JSON persistence for `voice-cleaner-owner.json`.
#[derive(Debug, Clone)]
pub(crate) struct CleanerOwnerStore {
    path: PathBuf,
}

impl CleanerOwnerStore {
    pub(crate) fn new(support_root: &Path) -> Self {
        Self {
            path: support_root.join(CLEANER_OWNER_FILENAME),
        }
    }

    pub(crate) fn load(&self) -> Option<CleanerOwner> {
        let raw = std::fs::read(&self.path).ok()?;
        let owner: CleanerOwner = serde_json::from_slice(&raw).ok()?;
        owner.is_valid().then_some(owner)
    }

    pub(crate) fn save(&self, owner: &CleanerOwner) -> std::io::Result<()> {
        if !owner.is_valid() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "invalid cleaner owner vector",
            ));
        }
        write_json(&self.path, owner)
    }

    pub(crate) fn clear(&self) {
        if self.path.exists() {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
struct FileStamp {
    path: PathBuf,
    len: u64,
    modified: Option<SystemTime>,
}

impl FileStamp {
    fn of(path: &Path) -> Option<Self> {
        let meta = std::fs::metadata(path).ok()?;
        if !meta.is_file() || meta.len() == 0 {
            return None;
        }
        Some(Self {
            path: path.to_path_buf(),
            len: meta.len(),
            modified: meta.modified().ok(),
        })
    }
}

enum CachedCleaner {
    Loaded(FileStamp, VoiceCleaner),
    Rejected(FileStamp),
}

enum CachedScribe {
    Loaded(Found, Scribe),
    Rejected(Found),
}

#[derive(Default)]
struct ScribePool {
    cached: Option<CachedScribe>,
    busy: bool,
    retiring: bool,
}

impl ScribePool {
    fn open_into<'a>(
        cache: &'a mut Option<CachedScribe>,
        path: &Found,
        threads: usize,
    ) -> Option<&'a mut Scribe> {
        if !path.current() {
            return None;
        }
        let need_open = match cache.as_ref() {
            Some(CachedScribe::Loaded(old, _)) if old == path => false,
            Some(CachedScribe::Rejected(old)) if old == path => return None,
            _ => true,
        };
        if need_open {
            if !path.verified() {
                *cache = Some(CachedScribe::Rejected(path.clone()));
                return None;
            }
            match Scribe::open(&path.path, threads) {
                Ok(opened) if opened.knows("en") && opened.writes_clean() && path.current() => {
                    *cache = Some(CachedScribe::Loaded(path.clone(), opened));
                }
                _ => {
                    *cache = Some(CachedScribe::Rejected(path.clone()));
                    return None;
                }
            }
        }
        match cache.as_mut() {
            Some(CachedScribe::Loaded(_, scribe)) => Some(scribe),
            _ => None,
        }
    }
}

/// One committed live English clause recorded by `ore_second_stream`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct StreamClause {
    pub start_sample: usize,
    pub end_sample: usize,
    pub text: String,
}

/// Finished output of a live `ore_second_stream` English take.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct StreamedEnglish {
    pub full_text: String,
    pub clauses: Vec<StreamClause>,
}

enum StreamReply {
    Committed(Vec<StreamClause>),
    Finished(Option<StreamedEnglish>),
}

struct EarlyEnglishFinish {
    samples: Vec<f32>,
    tail_guess: String,
    watch: Arc<SecondWatch>,
}

/// One in-flight live `ore_second_stream` English helper owned by a recording
/// take. Yields cleanly at `signal_key_up()` so Voice 5.1's first reading runs
/// without CPU competition, then flushes only the unread tail after Voice 5.1.
pub(crate) struct LiveEarlyEnglish {
    stop: Arc<AtomicBool>,
    key_up: Arc<AtomicBool>,
    send: mpsc::Sender<EarlyEnglishFinish>,
    reply: mpsc::Receiver<StreamReply>,
}

impl LiveEarlyEnglish {
    pub(crate) fn signal_key_up(&self) {
        self.key_up.store(true, Ordering::Relaxed);
    }

    pub(crate) fn cancel(&self) {
        self.stop.store(true, Ordering::Relaxed);
        self.key_up.store(true, Ordering::Relaxed);
    }

    /// Requests the tail flush bounded strictly by `end_instant`. Never joins
    /// past the deadline.
    pub(crate) fn finish(
        self,
        samples: &[f32],
        tail_guess: &str,
        end_instant: Instant,
        mut settle: impl FnMut(Vec<StreamClause>),
    ) -> Option<StreamedEnglish> {
        self.signal_key_up();
        let remaining = end_instant.saturating_duration_since(Instant::now());
        if remaining.is_zero() || self.stop.load(Ordering::Relaxed) {
            return None;
        }
        let watch = Arc::new(SecondWatch::default());
        watch.finish_by(end_instant);
        self.send
            .send(EarlyEnglishFinish {
                samples: samples.to_vec(),
                tail_guess: tail_guess.to_string(),
                watch: Arc::clone(&watch),
            })
            .ok()?;
        loop {
            let wait = end_instant.saturating_duration_since(Instant::now());
            match self.reply.recv_timeout(wait) {
                Ok(StreamReply::Committed(clauses)) if !watch.stopped() => settle(clauses),
                Ok(StreamReply::Finished(streamed)) if !watch.stopped() => return streamed,
                _ => {
                    watch.cancel();
                    self.cancel();
                    return None;
                }
            }
        }
    }
}

impl Drop for LiveEarlyEnglish {
    fn drop(&mut self) {
        self.cancel();
    }
}

/// Holds lazily opened `VoiceCleaner` and clean-capable English `Scribe`
/// handles plus any in-flight live cleaner and live Early English takes.
pub(crate) struct CleanerSlot {
    owner_store: CleanerOwnerStore,
    cleaner: Arc<Mutex<Option<CachedCleaner>>>,
    scribe: Arc<Mutex<ScribePool>>,
    recording: Mutex<Option<LiveCleaner>>,
    early_english: Mutex<Option<LiveEarlyEnglish>>,
}

impl CleanerSlot {
    pub(crate) fn open(support_root: &Path) -> Self {
        Self {
            owner_store: CleanerOwnerStore::new(support_root),
            cleaner: Arc::new(Mutex::new(None)),
            scribe: Arc::new(Mutex::new(ScribePool::default())),
            recording: Mutex::new(None),
            early_english: Mutex::new(None),
        }
    }

    /// Metadata-only check for whether `wesep-cleaner-8bit.bin` lies beside the model.
    pub(crate) fn is_file_present(
        &self,
        models_root: &Path,
        active_engine_dir: Option<&Path>,
    ) -> bool {
        find_cleaner_file(models_root, active_engine_dir).is_some()
    }

    /// Releases loaded cleaner/scribe weights and cancels any live takes.
    pub(crate) fn rest(&self) {
        if let Some(live) = self.take_live() {
            live.cancel();
        }
        if let Some(early) = self.take_early_english() {
            early.cancel();
        }
        if let Ok(mut slot) = self.cleaner.lock() {
            *slot = None;
        }
        if let Ok(mut pool) = self.scribe.lock() {
            pool.retiring = true;
            pool.cached = None;
        }
    }

    /// Removes the persisted 192-float owner vector and unloads weights.
    pub(crate) fn clear_owner(&self) {
        self.owner_store.clear();
        self.rest();
    }

    /// Loads `VoiceCleaner` if the file exists and has not been refused.
    fn load_cleaner(cache: &Mutex<Option<CachedCleaner>>, path: &Path) -> Option<VoiceCleaner> {
        let stamp = FileStamp::of(path)?;
        let mut slot = cache
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        match slot.as_ref() {
            Some(CachedCleaner::Loaded(old, handle)) if *old == stamp => {
                return Some(handle.clone());
            }
            Some(CachedCleaner::Rejected(old)) if *old == stamp => {
                return None;
            }
            _ => {}
        }
        match VoiceCleaner::open(path) {
            Ok(opened) => {
                *slot = Some(CachedCleaner::Loaded(stamp, opened.clone()));
                Some(opened)
            }
            Err(_) => {
                *slot = Some(CachedCleaner::Rejected(stamp));
                None
            }
        }
    }

    /// Learns and persists the 192-float WeSep owner vector from a finished
    /// Voice Lock teaching lesson (`<= 10 s`). No-op when `switch_on` is false
    /// or the cleaner file is absent.
    pub(crate) fn learn_owner_from_lesson(
        &self,
        switch_on: bool,
        models_root: &Path,
        active_engine_dir: Option<&Path>,
        samples_16k: &[f32],
        profile: &VoiceLockProfile,
    ) {
        if !switch_on || samples_16k.len() < CLEANER_MIN_OWNER {
            return;
        }
        let Some(path) = find_cleaner_file(models_root, active_engine_dir) else {
            return;
        };
        let Some(cleaner) = Self::load_cleaner(&self.cleaner, &path) else {
            return;
        };
        let Ok(embedding) = cleaner.owner(samples_16k) else {
            return;
        };
        if let Some(owner) = CleanerOwner::new(embedding, profile) {
            let _ = self.owner_store.save(&owner);
        }
    }

    /// Starts following a live take with `VoiceCleaner` (when `policy` allows
    /// cleaning) and/or `EarlyEnglish` (`ore_second_stream`, when `policy`
    /// allows English helper on 4+ cores). Returns `true` when `EarlyEnglish`
    /// started following an English Scribe.
    ///
    /// Returns immediately without doing any I/O when `policy` leaves both off.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn start_live_take(
        &self,
        policy: TakeChainPolicy,
        tone_choice: ToneProfileChoice,
        models_root: &Path,
        active_engine_dir: Option<&Path>,
        capture: &Capture,
        voice_lock: &Arc<VoiceLockService>,
    ) -> bool {
        let early_started = self.start_early_english(
            policy,
            tone_choice,
            models_root,
            active_engine_dir,
            capture,
            voice_lock.requires_match(),
        );
        if policy.may_use_voice_cleaner() {
            self.start_live_cleaner(models_root, active_engine_dir, capture, voice_lock);
        }
        early_started
    }

    fn start_live_cleaner(
        &self,
        models_root: &Path,
        active_engine_dir: Option<&Path>,
        capture: &Capture,
        voice_lock: &Arc<VoiceLockService>,
    ) {
        let device_uid = capture.device_uid().map(str::to_string);
        let profile = voice_lock.known_voice(device_uid.as_deref());
        let file = find_cleaner_file(models_root, active_engine_dir);
        let owner = profile
            .as_ref()
            .and_then(|p| self.owner_store.load().filter(|o| o.belongs_to(p)));

        let gate = check_cleaner_start(CleanerStartCheck {
            switch_on: true,
            voice_lock_on: voice_lock.is_on(),
            cleaner_file_present: file.is_some(),
            owner_valid: owner.is_some(),
        });
        if gate.is_err() {
            return;
        }
        let (Some(cleaner_path), Some(owner)) = (file, owner) else {
            return;
        };
        let reset_gen = voice_lock.reset_generation();
        let stop = Arc::new(AtomicBool::new(false));
        let key_up = Arc::new(AtomicBool::new(false));
        // Aborts in-flight speaker `work_ahead` / `build_fddt` AND WeSep `hear`
        // immediately at key-up so Voice 5.1's first reading never waits for
        // optional background work.
        let pause_or_stop = Arc::new(AtomicBool::new(false));
        let shared_state = Arc::new(Mutex::new(LiveCleanerState {
            prefix_samples: Vec::new(),
            take: None,
            triggered: false,
        }));

        let rate = capture.sample_rate();
        let mut follow = capture.follow();
        let stop_bg = Arc::clone(&stop);
        let key_up_bg = Arc::clone(&key_up);
        let pause_bg = Arc::clone(&pause_or_stop);
        let state_bg = Arc::clone(&shared_state);
        let cache_bg = Arc::clone(&self.cleaner);
        let vl_bg = Arc::clone(voice_lock);
        let owner_vec = owner.embedding.clone();
        let path_bg = cleaner_path.clone();
        let device_bg = device_uid.clone();
        let live_threads = cleaner_live_threads(available_cores());

        let worker = std::thread::Builder::new()
            .name("openramble-cleaner".into())
            .spawn(move || {
                let Ok(mut resampler) = LiveResampler::new(rate) else {
                    return;
                };
                let mut buffered = Vec::new();
                let mut next_check_at = LIVE_CHECK_INTERVAL_SAMPLES;
                let mut take: Option<VoiceCleanerTake> = None;
                let mut fed = 0usize;

                while !pause_bg.load(Ordering::Relaxed)
                    && !stop_bg.load(Ordering::Relaxed)
                    && !key_up_bg.load(Ordering::Relaxed)
                {
                    let raw = follow();
                    if raw.is_empty() {
                        std::thread::sleep(Duration::from_millis(60));
                        continue;
                    }
                    let Ok(chunk_16k) = resampler.push(&raw) else {
                        break;
                    };
                    if chunk_16k.is_empty() {
                        continue;
                    }
                    buffered.extend_from_slice(&chunk_16k);

                    if take.is_none() && buffered.len() >= next_check_at {
                        next_check_at = buffered.len() + LIVE_CHECK_INTERVAL_SAMPLES;
                        vl_bg.work_ahead(&buffered, Some(&pause_bg));
                        if pause_bg.load(Ordering::Relaxed) {
                            break;
                        }
                        if let Some(plain) = vl_bg.build_fddt_with_whole(
                            &buffered,
                            device_bg.as_deref(),
                            Some(&pause_bg),
                        ) {
                            if pause_bg.load(Ordering::Relaxed) {
                                break;
                            }
                            if voice_cleaning::should_start(&plain.fddt) {
                                if let Some(cleaner) = Self::load_cleaner(&cache_bg, &path_bg) {
                                    if let Ok(mut started) =
                                        cleaner.begin_take(&owner_vec, 2.0, 1.0, live_threads)
                                    {
                                        if started.hear(&buffered, Some(&pause_bg)).is_ok() {
                                            fed = buffered.len();
                                            take = Some(started);
                                        }
                                    }
                                }
                            }
                        }
                    } else if let Some(active) = take.as_mut() {
                        if buffered.len() > fed {
                            let slice = &buffered[fed..];
                            if active.hear(slice, Some(&pause_bg)).is_ok() {
                                fed = buffered.len();
                            } else {
                                // Aborted on key-up/cancel: discard partially
                                // heard state so finish_cleaner_audio falls
                                // back cleanly if needed.
                                take = None;
                                break;
                            }
                        }
                    }
                }

                if let Ok(mut st) = state_bg.lock() {
                    st.triggered = take.is_some();
                    st.prefix_samples = buffered;
                    st.take = take;
                }
            })
            .ok();

        if let Some(handle) = worker {
            let live = LiveCleaner {
                cleaner_path,
                owner,
                reset_generation: reset_gen,
                stop,
                key_up,
                pause_or_stop,
                state: shared_state,
                worker: Mutex::new(Some(handle)),
            };
            if let Ok(mut slot) = self.recording.lock() {
                *slot = Some(live);
            }
        }
    }

    fn start_early_english(
        &self,
        policy: TakeChainPolicy,
        tone_choice: ToneProfileChoice,
        models_root: &Path,
        active_engine_dir: Option<&Path>,
        capture: &Capture,
        locked: bool,
    ) -> bool {
        if !policy.may_use_english_helper()
            || tone_choice == ToneProfileChoice::Literal
            || !crate::adapters::memory::fits_second_reader()
        {
            return false;
        }
        let cores = available_cores();
        if cores < EARLY_ENGLISH_MIN_CORES {
            return false;
        }
        let Some(scribe_path) =
            super::second::models::find_english_scribe_beside(models_root, active_engine_dir)
        else {
            return false;
        };
        // A lesson depends on marks for the frozen take. Warm the verified
        // model in advance but leave the session free for that decision.
        let prepare_only = locked && scribe_path.has_lesson();
        let Ok(mut pool) = self.scribe.try_lock() else {
            return false;
        };
        if pool.busy {
            return false;
        }
        pool.busy = true;
        pool.retiring = false;
        let mut cache = pool.cached.take();
        drop(pool);

        let (send, requests) = mpsc::channel::<EarlyEnglishFinish>();
        let (reply_tx, reply_rx) = mpsc::channel::<StreamReply>();
        let stop = Arc::new(AtomicBool::new(false));
        let key_up = Arc::new(AtomicBool::new(false));
        let stop_bg = Arc::clone(&stop);
        let key_up_bg = Arc::clone(&key_up);
        let pool_bg = Arc::clone(&self.scribe);
        let rate = capture.sample_rate();
        let mut follow = capture.follow();
        let finish_threads = scribe_finish_threads(cores);

        let spawned = std::thread::Builder::new()
            .name("openramble-early-en".into())
            .spawn(move || {
                let mut outcome: Option<StreamedEnglish> = None;
                let mut finish_requested = false;
                let still_recording =
                    || !stop_bg.load(Ordering::Relaxed) && !key_up_bg.load(Ordering::Relaxed);
                if still_recording() {
                    if let (Ok(mut resampler), Some(scribe)) = (
                        LiveResampler::new(rate),
                        ScribePool::open_into(&mut cache, &scribe_path, finish_threads),
                    ) {
                        if still_recording() {
                            scribe.prepare();
                        }
                        if still_recording() && !prepare_only {
                            if let Ok(mut stream) =
                                scribe.stream(EARLY_ENGLISH_LIVE_THREADS, finish_threads, true)
                            {
                                let mut prefix = Vec::<f32>::new();
                                let mut clauses = Vec::<StreamClause>::new();
                                let mut last_text_len = 0usize;
                                let mut last_clause_end = 0usize;
                                let mut stream_ok = true;

                                // Phase 1: push live audio while the key is down.
                                while still_recording() {
                                    let raw = follow();
                                    if raw.is_empty() {
                                        std::thread::sleep(Duration::from_millis(60));
                                        continue;
                                    }
                                    let Ok(chunk_16k) = resampler.push(&raw) else {
                                        stream_ok = false;
                                        break;
                                    };
                                    if chunk_16k.is_empty() {
                                        continue;
                                    }
                                    match stream.push_until(&chunk_16k, &stop_bg, &key_up_bg) {
                                        Ok(accepted) => {
                                            prefix.extend_from_slice(&chunk_16k[..accepted]);
                                            let current = stream.text();
                                            if current.len() > last_text_len {
                                                let delta = current[last_text_len..].trim();
                                                if !delta.is_empty() {
                                                    clauses.push(StreamClause {
                                                        start_sample: last_clause_end,
                                                        end_sample: stream.text_end(),
                                                        text: delta.to_string(),
                                                    });
                                                }
                                                last_text_len = current.len();
                                                last_clause_end = stream.text_end();
                                            }
                                            if accepted < chunk_16k.len() {
                                                // Yielded cleanly on key-up; pause until Voice 5.1 finishes.
                                                break;
                                            }
                                        }
                                        Err(_) => {
                                            stream_ok = false;
                                            break;
                                        }
                                    }
                                }

                                // Phase 2: idle at 0% CPU while Voice 5.1 performs its
                                // first reading, waiting for the tail-flush request or
                                // cancellation.
                                if stream_ok && !stop_bg.load(Ordering::Relaxed) {
                                    loop {
                                        if stop_bg.load(Ordering::Relaxed) {
                                            break;
                                        }
                                        match requests.recv_timeout(Duration::from_millis(40)) {
                                            Ok(req) => {
                                                finish_requested = true;
                                                if req.samples.starts_with(&prefix)
                                                    && scribe_path.current()
                                                {
                                                    // Publish only work done on this exact recording.
                                                    // The receiver can settle it while the burst runs.
                                                    if !clauses.is_empty() && !req.watch.stopped() {
                                                        let _ = reply_tx.send(
                                                            StreamReply::Committed(clauses.clone()),
                                                        );
                                                    }
                                                    let tail = &req.samples[prefix.len()..];
                                                    if let Ok((full_text, through)) = stream
                                                        .finish_with_endpoint(
                                                            tail,
                                                            &req.tail_guess,
                                                            &req.watch,
                                                        )
                                                    {
                                                        if full_text.len() > last_text_len {
                                                            let delta =
                                                                full_text[last_text_len..].trim();
                                                            if !delta.is_empty() {
                                                                clauses.push(StreamClause {
                                                                    start_sample: last_clause_end,
                                                                    end_sample: through,
                                                                    text: delta.to_string(),
                                                                });
                                                            }
                                                        }
                                                        outcome = Some(StreamedEnglish {
                                                            full_text,
                                                            clauses,
                                                        });
                                                    }
                                                }
                                                break;
                                            }
                                            Err(mpsc::RecvTimeoutError::Timeout) => continue,
                                            Err(mpsc::RecvTimeoutError::Disconnected) => break,
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if finish_requested {
                    let _ = reply_tx.send(StreamReply::Finished(outcome));
                }
                if let Ok(mut pool) = pool_bg.lock() {
                    pool.busy = false;
                    if !pool.retiring {
                        pool.cached = cache;
                    }
                }
            });

        match spawned {
            Ok(_) if prepare_only => true,
            Ok(_) => {
                let handle = LiveEarlyEnglish {
                    stop,
                    key_up,
                    send,
                    reply: reply_rx,
                };
                if let Ok(mut slot) = self.early_english.lock() {
                    *slot = Some(handle);
                }
                true
            }
            Err(_) => {
                if let Ok(mut pool) = self.scribe.lock() {
                    pool.busy = false;
                }
                false
            }
        }
    }

    pub(crate) fn take_live(&self) -> Option<LiveCleaner> {
        self.recording.lock().ok()?.take()
    }

    pub(crate) fn take_early_english(&self) -> Option<LiveEarlyEnglish> {
        self.early_english.lock().ok()?.take()
    }

    /// Runs the key-up voice-cleaning chain (bounded strictly to `1300 ms` from
    /// `released`), obeying Mac v140 `should_run_cleaner_for_take` and the
    /// startup `TakeChainPolicy`.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn finish_take<F>(
        &self,
        live: Option<LiveCleaner>,
        policy: TakeChainPolicy,
        take_check: CleanerTakeCheck,
        recover_empty: bool,
        released: Instant,
        plain_samples: &[f32],
        plain_text: &str,
        plain_used_speaker_cond: bool,
        device_uid: Option<&str>,
        voice_lock: &VoiceLockService,
        pipeline: &TextPipeline,
        recognize_half_cleaned: F,
    ) -> CleanedOutcome
    where
        F: FnOnce(
            &[f32],
            SpeakerConditioning<'_>,
            &AtomicBool,
        ) -> Option<ramble_engine::Recognized>,
    {
        let elapsed_ms = || released.elapsed().as_millis() as u64;
        let for_ear = take_check.russian_helper_may_lead || recover_empty;
        let mut deadline_ms = cleaner_deadline_ms(0);
        if for_ear {
            let now = elapsed_ms();
            let remaining = ramble_core::chain::TakeDeadline::new(0, true)
                .second(plain_samples.len())
                .saturating_sub(now);
            deadline_ms = deadline_ms.min(now + remaining / 2);
        }
        let deadline_instant = released + Duration::from_millis(deadline_ms);
        if let Some(ref live) = live {
            live.signal_key_up();
        }
        // A leading Ear may request a mix. Voice does not reread that mix.
        if !policy.may_use_voice_cleaner()
            || (!for_ear && should_run_cleaner_for_take(take_check).is_err())
            || (for_ear
                && (take_check.is_whispered
                    || plain_samples.len() > ramble_core::chain::SECOND_EAR_LONGEST_SAMPLES))
            || !voice_lock.is_on()
            || !plain_used_speaker_cond
            || (!recover_empty && plain_text.trim().is_empty())
            || plain_samples.len() < CLEANER_MIN_SAMPLES
            || !is_in_time(elapsed_ms(), deadline_ms)
        {
            if let Some(live) = live {
                live.cancel();
                voice_lock.forget_ahead();
            }
            return CleanedOutcome::none();
        }

        let Some(live) = live else {
            return CleanedOutcome::none();
        };

        let abort = deadline_abort(deadline_instant);
        let plain_voice =
            voice_lock.build_fddt_with_whole(plain_samples, device_uid, Some(&abort.flag));
        voice_lock.forget_ahead();

        let Some(plain_voice) = plain_voice else {
            live.cancel();
            return CleanedOutcome::none();
        };

        let summary = voice_cleaning::summarize(&plain_voice.fddt);
        if take_check.russian_helper_may_lead
            && !ramble_text::leading_ear::is_drowned_out(&plain_voice.fddt)
        {
            return CleanedOutcome::none();
        }
        let mut result = CleanedOutcome {
            hears_others: summary.should_clean(),
            plain_owner_embedding: Some(plain_voice.owner_embedding.clone()),
            plain_fddt: Some(SpeakerFddt {
                features: plain_voice.fddt,
                steps: plain_voice.steps,
            }),
            ..CleanedOutcome::none()
        };
        let owner = live.owner.clone();
        let generation = live.reset_generation;
        let current = || {
            voice_lock.is_on()
                && voice_lock.reset_generation() == generation
                && voice_lock
                    .known_voice(device_uid)
                    .is_some_and(|p| owner.belongs_to(&p))
                && self.owner_store.load().as_ref() == Some(&owner)
                && is_in_time(elapsed_ms(), deadline_ms)
        };
        if !summary.should_clean() || !current() {
            return result;
        }

        let Some(cleaned) =
            self.finish_cleaner_audio(live, plain_samples, &abort, deadline_instant)
        else {
            return result;
        };
        let Some(mixed) = half_cleaned::mix(plain_samples, &cleaned) else {
            return result;
        };
        if !current() {
            return result;
        }
        // VoiceCleaners.nearness measures the isolated output. A half
        // mix has some of the original speaker built in by construction.
        let Some(isolated) =
            voice_lock.build_fddt_with_whole(&cleaned, device_uid, Some(&abort.flag))
        else {
            return result;
        };
        let likeness =
            |v: &[f32]| cosine_likeness_to_nearest(v, &[plain_voice.owner_embedding.as_slice()]);
        let plain_likeness = plain_voice.whole_voice.as_deref().and_then(likeness);
        let cleaned_likeness = isolated.whole_voice.as_deref().and_then(likeness);
        if isolated.owner_embedding != plain_voice.owner_embedding
            || !voice_cleaning::is_nearer(cleaned_likeness, plain_likeness)
            || !current()
        {
            return result;
        }
        if recover_empty && !cleaned_likeness.is_some_and(ramble_text::leading_ear::is_person) {
            return result;
        }
        let mixed = levelled(&mixed).into_owned();
        let Some(half) = voice_lock.build_fddt_with_whole(&mixed, device_uid, Some(&abort.flag))
        else {
            return result;
        };
        if half.owner_embedding != plain_voice.owner_embedding || !current() {
            return result;
        }
        let half_cond = SpeakerConditioning {
            owner_embedding: &half.owner_embedding,
            fddt: (!half.fddt.is_empty()).then_some(half.fddt.as_slice()),
            fddt_steps: half.steps,
        };
        let recognized = if for_ear {
            None
        } else {
            recognize_half_cleaned(&mixed, half_cond, &abort.flag)
        };
        if !current() {
            return result;
        }

        // The recording decides whether a lesson is needed. Only marks of
        // the actual mix can condition a reading of that mix.
        result.half_fddt = Some(SpeakerFddt {
            features: half.fddt,
            steps: half.steps,
        });
        result.half_cleaned_samples = Some(mixed);
        result.recovery = recover_empty;
        result.owner = Some((owner.clone(), generation));
        let Some(cleaned_rec) = recognized else {
            return result;
        };
        let cleaned_run = pipeline.run(&cleaned_rec.text);
        let has_content = leading_english::has_spoken_content(&cleaned_rec.text)
            && leading_english::cleaned_has_content(&cleaned_run, &cleaned_rec.text);
        if check_cleaner_accept(CleanerAcceptCheck {
            now_ms: elapsed_ms(),
            deadline_ms,
            owner_valid: current(),
            used_speaker_conditioning: cleaned_rec.used_speaker_conditioning,
            summary,
            plain_text,
            cleaned_text: &cleaned_rec.text,
            plain_likeness,
            cleaned_likeness,
            cleaned_has_content: has_content,
        })
        .is_ok()
        {
            result.used_cleaned = true;
            result.cleaned_recognized = Some(cleaned_rec);
        }
        result
    }

    /// Never join the capture worker on the insertion path. Model loading,
    /// joining and any native work that misses its stop check stay off it.
    fn finish_cleaner_audio(
        &self,
        live: LiveCleaner,
        samples: &[f32],
        abort: &DeadlineAbort,
        end: Instant,
    ) -> Option<Vec<f32>> {
        let (tx, rx) = mpsc::channel();
        let cache = Arc::clone(&self.cleaner);
        let stop = Arc::clone(&abort.flag);
        let samples = samples.to_vec();
        std::thread::Builder::new()
            .name("openramble-cleaner-finish".into())
            .spawn(move || {
                if let Ok(mut worker) = live.worker.lock() {
                    if let Some(handle) = worker.take() {
                        let _ = handle.join();
                    }
                }
                if stop.load(Ordering::Relaxed) || Instant::now() >= end {
                    return;
                }
                let current = live.state.lock().ok().and_then(|mut st| {
                    if !samples.starts_with(&st.prefix_samples) {
                        return None;
                    }
                    let fed = st.prefix_samples.len();
                    st.take.take().map(|take| (take, fed))
                });
                let (mut take, fed) = match current {
                    Some(value) => value,
                    None => {
                        let Some(cleaner) = Self::load_cleaner(&cache, &live.cleaner_path) else {
                            return;
                        };
                        if stop.load(Ordering::Relaxed) || Instant::now() >= end {
                            return;
                        }
                        let Ok(take) = cleaner.begin_take(
                            &live.owner.embedding,
                            2.0,
                            1.0,
                            cleaner_finish_threads(available_cores()),
                        ) else {
                            return;
                        };
                        (take, 0)
                    }
                };
                if samples.len() > fed && take.hear(&samples[fed..], Some(&stop)).is_err() {
                    return;
                }
                if let Ok(sound) = take.finish(Some(&stop)) {
                    let _ = tx.send(sound);
                }
            })
            .ok()?;
        let result = rx
            .recv_timeout(end.saturating_duration_since(Instant::now()))
            .ok();
        if Instant::now() >= end {
            abort.flag.store(true, Ordering::Relaxed);
            return None;
        }
        result
    }

    pub(super) fn still_matches(
        &self,
        result: &CleanedOutcome,
        lock: &VoiceLockService,
        uid: Option<&str>,
    ) -> bool {
        result.owner.as_ref().is_none_or(|(owner, generation)| {
            lock.is_on()
                && lock.reset_generation() == *generation
                && lock.known_voice(uid).is_some_and(|p| owner.belongs_to(&p))
                && self.owner_store.load().as_ref() == Some(owner)
        })
    }

    /// Runs the English helper that writes (`ore_scribe` in clean style):
    /// - Uses live `ore_second_stream` (`live_early`) whenever the take stayed
    ///   on recorded sound (quiet English takes, `NoCleaner` tier, or `> 30 s`
    ///   English takes), flushing only the short unread tail after key-up.
    /// - Falls back to `Scribe::read_with_options` (with optional `.orearlk`
    ///   Voice Lock + plain FDDT rows) when talkover produced half-cleaned
    ///   audio or live streaming did not run.
    /// - Anchors patience once from `waiting_since_ms` on takes `> 30 s`
    ///   (Mac v140 rule 2(c)).
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn lead_english(
        &self,
        policy: TakeChainPolicy,
        live_early: Option<LiveEarlyEnglish>,
        tone_choice: ToneProfileChoice,
        models_root: &Path,
        active_engine_dir: Option<&Path>,
        marked: &str,
        plain_words: &[TimedWordSpan],
        final_words: &[TimedWordSpan],
        plain_is_locked: bool,
        final_is_locked: bool,
        recorded_samples: &[f32],
        cleaner_outcome: &CleanedOutcome,
        pipeline: &TextPipeline,
        first_run: &Run,
        released: Instant,
        end_ms: u64,
        stranger: &mut bool,
    ) -> Option<Output> {
        if !policy.may_use_english_helper() || !crate::adapters::memory::fits_second_reader() {
            if let Some(early) = live_early {
                early.cancel();
            }
            return None;
        }
        let scribe_path =
            super::second::models::find_english_scribe_beside(models_root, active_engine_dir)?;
        let is_english = desktop_language(marked) == Some(Language::English);
        let is_word_for_word = tone_choice == ToneProfileChoice::Literal;

        if can_start_fresh_english_writing(true, is_word_for_word, false, is_english).is_err() {
            if let Some(early) = live_early {
                early.cancel();
            }
            return None;
        }

        let asked_ms = released.elapsed().as_millis() as u64;
        if !is_in_time(asked_ms, end_ms) {
            if let Some(early) = live_early {
                early.cancel();
            }
            return None;
        }
        let end_instant = released + Duration::from_millis(end_ms);

        // Fast path: reuse `ore_second_stream` live clauses whenever audio is
        // the recorded sound (quiet take, NoCleaner tier, or > 30 s English).
        if let Some(early) = live_early {
            let can_use_stream = cleaner_outcome.half_cleaned_samples.is_none();
            if can_use_stream {
                let tail_guess: String = final_words
                    .iter()
                    .rev()
                    .take(12)
                    .collect::<Vec<_>>()
                    .into_iter()
                    .rev()
                    .map(|w| w.text.as_str())
                    .collect::<Vec<_>>()
                    .join(" ");
                let mut settled = None;
                let complete =
                    early.finish(recorded_samples, &tail_guess, end_instant, |clauses| {
                        let early = committed_pieces(&clauses);
                        settled = evaluate_pieces(
                            marked,
                            plain_words,
                            final_words,
                            plain_is_locked,
                            final_is_locked,
                            cleaner_outcome.hears_others,
                            recorded_samples.len(),
                            pipeline,
                            first_run,
                            end_ms,
                            || released.elapsed().as_millis() as u64,
                            &early,
                            |_, _| None,
                        );
                    });
                if !scribe_path.current() {
                    return None;
                }
                if let Some(streamed) = complete {
                    return evaluate_english_writing_from_stream(
                        marked,
                        plain_words,
                        final_words,
                        plain_is_locked,
                        final_is_locked,
                        cleaner_outcome.hears_others,
                        recorded_samples.len(),
                        &streamed,
                        pipeline,
                        first_run,
                        end_ms,
                        || released.elapsed().as_millis() as u64,
                    )
                    .or(settled);
                }
                if settled.is_some() {
                    return settled;
                }
                if !is_in_time(released.elapsed().as_millis() as u64, end_ms) {
                    return None;
                }
            } else {
                early.cancel();
            }
        }

        let audio = cleaner_outcome
            .half_cleaned_samples
            .as_deref()
            .unwrap_or(recorded_samples);
        if audio.len() != recorded_samples.len() {
            return None;
        }
        let lesson = if plain_is_locked && final_is_locked {
            cleaner_outcome
                .plain_fddt
                .as_ref()
                .map_or(EnglishLesson::Free, |marks| {
                    leading_english::english_lesson(&marks.features, true)
                })
        } else {
            EnglishLesson::Free
        };
        let marks = if cleaner_outcome.half_cleaned_samples.is_some() {
            cleaner_outcome.half_fddt.as_ref()
        } else {
            cleaner_outcome.plain_fddt.as_ref()
        };

        let result = evaluate_pieces(
            marked,
            plain_words,
            final_words,
            plain_is_locked,
            final_is_locked,
            cleaner_outcome.hears_others,
            audio.len(),
            pipeline,
            first_run,
            end_ms,
            || released.elapsed().as_millis() as u64,
            &[],
            |piece_range, guess| {
                let whole = piece_range == (0..audio.len());
                let voice = if whole && lesson != EnglishLesson::Free {
                    cleaner_outcome
                        .plain_owner_embedding
                        .as_ref()
                        .zip(marks)
                        .map(|(owner, marks)| (owner.clone(), marks.clone()))
                } else {
                    None
                };
                let read = self.read_english(
                    scribe_path.clone(),
                    audio.get(piece_range)?.to_vec(),
                    guess.to_string(),
                    lesson,
                    voice,
                    end_instant,
                )?;
                if read.taught
                    && whole
                    && marks.is_some_and(|f| {
                        leading_english::taught_is_somebody_elses(&read.text, &f.features)
                    })
                    && Instant::now() < end_instant
                {
                    *stranger = true;
                }
                Some(read)
            },
        );
        if *stranger {
            None
        } else {
            result
        }
    }

    /// File verification, model mapping and decoding all share the same end.
    /// A busy worker owns the cache until it exits, even after the receiver
    /// has returned to the primary transcript.
    fn read_english(
        &self,
        model: Found,
        samples: Vec<f32>,
        guess: String,
        lesson: EnglishLesson,
        voice: Option<(Vec<f32>, SpeakerFddt)>,
        end: Instant,
    ) -> Option<EnglishRead> {
        if Instant::now() >= end || samples.is_empty() {
            return None;
        }
        let mut pool = self.scribe.try_lock().ok()?;
        if pool.busy {
            return None;
        }
        pool.busy = true;
        pool.retiring = false;
        let mut cache = pool.cached.take();
        drop(pool);
        let shared = Arc::clone(&self.scribe);
        let (send, reply) = mpsc::channel();
        let watch = Arc::new(SecondWatch::default());
        watch.finish_by(end);
        let stop = Arc::clone(&watch);
        let worker = std::thread::Builder::new()
            .name("openramble-write-en".into())
            .spawn(move || {
                let result = (|| {
                    if stop.stopped() {
                        return None;
                    }
                    let scribe = ScribePool::open_into(
                        &mut cache,
                        &model,
                        scribe_finish_threads(available_cores()),
                    )?;
                    let can_teach = voice.is_some() && scribe.has_lock();
                    choose_reading(lesson, can_teach, samples.len(), &guess, |taught| {
                        if stop.stopped() {
                            return None;
                        }
                        let speaker_cond = if taught {
                            let (owner, marks) = voice.as_ref()?;
                            Some(SpeakerConditioning {
                                owner_embedding: owner,
                                fddt: Some(&marks.features),
                                fddt_steps: marks.steps,
                            })
                        } else {
                            None
                        };
                        let reading = scribe
                            .read_with_options(
                                &samples,
                                Some("en"),
                                &guess,
                                ScribeReadOptions {
                                    clean: true,
                                    must_speak: !taught && !guess.trim().is_empty(),
                                    speaker_cond,
                                },
                                &stop,
                            )
                            .ok()?;
                        let text = reading.usable_text()?;
                        (!stop.stopped()
                            && !leading_english::runaway(text, samples.len())
                            && !leading_english::loops(text))
                        .then(|| text.to_string())
                    })
                    .filter(|_| model.current())
                })();
                if let Ok(mut pool) = shared.lock() {
                    pool.busy = false;
                    if !pool.retiring {
                        pool.cached = cache;
                    }
                }
                let _ = send.send(result);
            });
        if worker.is_err() {
            if let Ok(mut pool) = self.scribe.lock() {
                pool.busy = false;
            }
            return None;
        }
        let result = reply.recv_timeout(end.saturating_duration_since(Instant::now()));
        if watch.stopped() || result.is_err() {
            watch.cancel();
            return None;
        }
        result.ok().flatten()
    }
}

#[derive(Debug, PartialEq)]
struct EnglishRead {
    text: String,
    taught: bool,
}

fn choose_reading(
    lesson: EnglishLesson,
    can_teach: bool,
    frozen: usize,
    first: &str,
    mut read: impl FnMut(bool) -> Option<String>,
) -> Option<EnglishRead> {
    let taught = can_teach && lesson == EnglishLesson::Locked;
    let text = read(taught)?;
    if can_teach && leading_english::reconsider(lesson, frozen, first, &text) {
        if let Some(locked) =
            read(true).filter(|v| leading_english::nearer_to_first(v, &text, first))
        {
            return Some(EnglishRead {
                text: locked,
                taught: true,
            });
        }
    }
    Some(EnglishRead { text, taught })
}

/// Result of the key-up cleaner step, kept strictly in memory.
pub(crate) struct CleanedOutcome {
    pub used_cleaned: bool,
    pub hears_others: bool,
    pub half_cleaned_samples: Option<Vec<f32>>,
    recovery: bool,
    half_fddt: Option<SpeakerFddt>,
    owner: Option<(CleanerOwner, u64)>,
    pub plain_owner_embedding: Option<Vec<f32>>,
    pub plain_fddt: Option<SpeakerFddt>,
    pub cleaned_recognized: Option<ramble_engine::Recognized>,
}

impl CleanedOutcome {
    pub(super) fn take_mix(&mut self) -> Option<super::second::leading::Mix> {
        Some(super::second::leading::Mix {
            samples: self.half_cleaned_samples.take()?,
            owner: self.plain_owner_embedding.take()?,
            marks: self.half_fddt.take()?,
            recovery: self.recovery,
        })
    }

    pub(crate) fn none() -> Self {
        Self {
            used_cleaned: false,
            hears_others: false,
            half_cleaned_samples: None,
            recovery: false,
            half_fddt: None,
            owner: None,
            plain_owner_embedding: None,
            plain_fddt: None,
            cleaned_recognized: None,
        }
    }
}

struct LiveCleanerState {
    prefix_samples: Vec<f32>,
    take: Option<VoiceCleanerTake>,
    triggered: bool,
}

/// One in-flight live cleaner handle owned by a recording take.
pub(crate) struct LiveCleaner {
    cleaner_path: PathBuf,
    owner: CleanerOwner,
    reset_generation: u64,
    stop: Arc<AtomicBool>,
    key_up: Arc<AtomicBool>,
    pause_or_stop: Arc<AtomicBool>,
    state: Arc<Mutex<LiveCleanerState>>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl LiveCleaner {
    /// Stops live speaker/cleaner background work immediately on key-up so
    /// Voice 5.1's first reading never contends on `SpeakerEmbedder` or CPU.
    pub(crate) fn signal_key_up(&self) {
        self.key_up.store(true, Ordering::Relaxed);
        self.pause_or_stop.store(true, Ordering::Relaxed);
    }

    pub(crate) fn cancel(&self) {
        self.stop.store(true, Ordering::Relaxed);
        self.key_up.store(true, Ordering::Relaxed);
        self.pause_or_stop.store(true, Ordering::Relaxed);
    }
}

impl Drop for LiveCleaner {
    fn drop(&mut self) {
        self.cancel();
    }
}

/// Fires an `AtomicBool` abort flag once `deadline` elapses; disarms on drop.
pub(super) struct DeadlineAbort {
    pub(super) flag: Arc<AtomicBool>,
    done: Arc<AtomicBool>,
}

impl Drop for DeadlineAbort {
    fn drop(&mut self) {
        self.done.store(true, Ordering::Relaxed);
    }
}

pub(super) fn deadline_abort(deadline: Instant) -> DeadlineAbort {
    let flag = Arc::new(AtomicBool::new(false));
    let done = Arc::new(AtomicBool::new(false));
    let f = Arc::clone(&flag);
    let d = Arc::clone(&done);
    let timer = std::thread::Builder::new()
        .name("openramble-cleaner-deadline".into())
        .spawn(move || {
            while !d.load(Ordering::Relaxed) {
                let now = Instant::now();
                if now >= deadline {
                    f.store(true, Ordering::Relaxed);
                    break;
                }
                let step = (deadline - now).min(Duration::from_millis(25));
                std::thread::sleep(step);
            }
        });
    if timer.is_err() || Instant::now() >= deadline {
        flag.store(true, Ordering::Relaxed);
    }
    DeadlineAbort { flag, done }
}

fn committed_pieces(clauses: &[StreamClause]) -> Vec<EarlyPiece> {
    clauses
        .iter()
        .map(|c| EarlyPiece {
            end_samples: c.end_sample,
            text: (!leading_english::runaway(&c.text, c.end_sample.saturating_sub(c.start_sample))
                && !leading_english::loops(&c.text))
            .then(|| c.text.clone()),
            is_taught: false,
            ending: Border::Cut,
        })
        .collect()
}

/// Validates a live `ore_second_stream` English result through the exact same
/// `EnglishWritingState` + `LeadingEnglish` + `may_lead` + deadline guards.
#[allow(clippy::too_many_arguments)]
pub(crate) fn evaluate_english_writing_from_stream<C>(
    marked: &str,
    plain_words: &[TimedWordSpan],
    final_words: &[TimedWordSpan],
    plain_is_locked: bool,
    final_is_locked: bool,
    hears_others: bool,
    sample_count: usize,
    streamed: &StreamedEnglish,
    pipeline: &TextPipeline,
    first_run: &Run,
    deadline_ms: u64,
    now_ms: C,
) -> Option<Output>
where
    C: FnMut() -> u64,
{
    let end = streamed.clauses.last()?.end_sample;
    if end > sample_count
        || final_words.last()?.end_ms.max(0) as usize * 16 > end
        || leading_english::runaway(&streamed.full_text, end)
        || leading_english::loops(&streamed.full_text)
    {
        return None;
    }
    // No guessed midpoints. Live cuts use the same word alignment and debt
    // as the Swift writer. Short utterances are validated as a whole.
    let early: Vec<_> = if sample_count > 20 * 16_000 {
        committed_pieces(&streamed.clauses)
    } else {
        Vec::new()
    };
    evaluate_pieces(
        marked,
        plain_words,
        final_words,
        plain_is_locked,
        final_is_locked,
        hears_others,
        sample_count,
        pipeline,
        first_run,
        deadline_ms,
        now_ms,
        &early,
        |_, _| {
            early.is_empty().then(|| EnglishRead {
                text: streamed.full_text.clone(),
                taught: false,
            })
        },
    )
}

/// Pure testable driver connecting `EnglishWritingState`, `LeadingEnglish`,
/// `keeping_word_indices`, and `may_lead` with an injectable piece reader and
/// clock. Without a camera (`is_from_lips = false`), behavior stays identical.
#[allow(clippy::too_many_arguments)]
#[cfg(test)]
pub(crate) fn evaluate_english_writing_with_reader<R, C>(
    marked: &str,
    plain_words: &[TimedWordSpan],
    final_words: &[TimedWordSpan],
    plain_is_locked: bool,
    final_is_locked: bool,
    hears_others: bool,
    sample_count: usize,
    pipeline: &TextPipeline,
    first_run: &Run,
    deadline_ms: u64,
    now_ms: C,
    mut read_piece: R,
) -> Option<Output>
where
    R: FnMut(Range<usize>, &str) -> Option<String>,
    C: FnMut() -> u64,
{
    evaluate_pieces(
        marked,
        plain_words,
        final_words,
        plain_is_locked,
        final_is_locked,
        hears_others,
        sample_count,
        pipeline,
        first_run,
        deadline_ms,
        now_ms,
        &[],
        |range, guess| {
            read_piece(range, guess).map(|text| EnglishRead {
                text,
                taught: false,
            })
        },
    )
}

#[allow(clippy::too_many_arguments)]
fn evaluate_pieces<R, C>(
    marked: &str,
    plain_words: &[TimedWordSpan],
    final_words: &[TimedWordSpan],
    plain_is_locked: bool,
    final_is_locked: bool,
    hears_others: bool,
    sample_count: usize,
    pipeline: &TextPipeline,
    first_run: &Run,
    deadline_ms: u64,
    mut now_ms: C,
    early: &[EarlyPiece],
    mut read_piece: R,
) -> Option<Output>
where
    R: FnMut(Range<usize>, &str) -> Option<EnglishRead>,
    C: FnMut() -> u64,
{
    let to_heard = |spans: &[TimedWordSpan]| -> Vec<HeardWord> {
        spans
            .iter()
            .map(|w| HeardWord {
                text: w.text.clone(),
                start: w.start_ms.max(0) as f64 / 1000.0,
                end: w.end_ms.max(w.start_ms).max(0) as f64 / 1000.0,
                certainty: None,
            })
            .collect()
    };

    let plain_text_joined = plain_words
        .iter()
        .map(|w| w.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let final_text_joined = final_words
        .iter()
        .map(|w| w.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");

    let plain_snap = FirstSnapshot {
        words: plain_words.iter().map(|w| w.text.clone()).collect(),
        used_speaker_conditioning: plain_is_locked,
        is_english: desktop_language(&plain_text_joined) == Some(Language::English),
    };
    let final_snap = FirstSnapshot {
        words: final_words.iter().map(|w| w.text.clone()).collect(),
        used_speaker_conditioning: final_is_locked,
        is_english: desktop_language(&final_text_joined) == Some(Language::English),
    };

    let mut state = EnglishWritingState::new();
    let began = state.begin(plain_snap, !hears_others);
    if matches!(began, SettleAction::Refuse(_) | SettleAction::Ignore) {
        return None;
    }

    if hears_others {
        let settled = state.settle_with_source(final_snap, false);
        if matches!(settled, SettleAction::Refuse(_)) {
            return None;
        }
    }

    let active_locked = state.active_snapshot()?.used_speaker_conditioning;
    let active_heard = to_heard(final_words);
    let length_secs = sample_count as f64 / 16_000.0;
    let mut writer = LeadingEnglish::from_early_pieces(
        active_heard.clone(),
        length_secs,
        early,
        active_locked,
        true,
    );

    while let Some(piece) = writer.piece() {
        if !is_in_time(now_ms(), deadline_ms) {
            state.cancel();
            return None;
        }
        let guess = final_words[piece.words.clone()]
            .iter()
            .map(|w| w.text.as_str())
            .collect::<Vec<_>>()
            .join(" ");
        let range = leading_english::place(piece.time, sample_count);
        let answer = read_piece(range, &guess).filter(|a| !leading_english::loops(&a.text));
        let ending = if piece.words.end < final_words.len() {
            Border::Cut
        } else {
            Border::Open
        };
        if !is_in_time(now_ms(), deadline_ms) {
            return None;
        }
        writer.take_with_taught(
            answer.as_ref().map(|a| a.text.as_str()),
            active_locked,
            active_locked && answer.as_ref().is_some_and(|a| a.taught),
            ending,
        );
    }

    let keeping = leading_english::keeping_word_indices(
        marked,
        &active_heard,
        &first_run.provenance.after_dictionary,
        &pipeline.replacements,
    )?;
    let outcome = writer.outcome(&keeping)?;
    let valid_outcome = desktop_language(&outcome.text) == Some(Language::English);
    state.mark_read(state.generation(), valid_outcome);

    // Late or unsettled answers are always refused here.
    state.finish(now_ms(), deadline_ms).ok()?;

    let outcome_spans: Vec<TimedWordSpan> = outcome
        .words
        .iter()
        .map(|w| TimedWordSpan {
            text: w.text.clone(),
            start_ms: (w.start * 1000.0).round() as i64,
            end_ms: (w.end * 1000.0).round() as i64,
        })
        .collect();
    let second_run = pipeline.run_with_acoustic(&outcome.text, &outcome_spans, None);
    let unbroken_first = if marked.contains(PARAGRAPH_MARK) {
        pipeline.run(&marked.replace(PARAGRAPH_MARK, " "))
    } else {
        first_run.clone()
    };
    let unbroken_second = if outcome.text.contains(PARAGRAPH_MARK) {
        pipeline.run(&outcome.text.replace(PARAGRAPH_MARK, " "))
    } else {
        second_run.clone()
    };

    if !leading_english::may_lead(
        marked,
        first_run,
        &second_run,
        &unbroken_first,
        &unbroken_second,
    ) {
        return None;
    }

    is_in_time(now_ms(), deadline_ms).then_some(second_run.output)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ramble_core::chain::{
        english_deadline_for_take_ms, CleanerRefusal, ENGLISH_PATIENCE_MS, SAMPLE_RATE,
        SECOND_EAR_LONGEST_SAMPLES,
    };
    use ramble_text::dictionary::DictionaryReplacement;
    use ramble_text::PromptMode;

    fn test_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "openramble-cleaner-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn sample_profile(device: Option<&str>) -> VoiceLockProfile {
        let mut emb = vec![0.0_f32; 256];
        emb[0] = 1.0;
        VoiceLockProfile {
            embedding: emb,
            prototypes: Vec::new(),
            enrolled_seconds: 15.0,
            sample_count: 3,
            enrolled_device_uid: device.map(str::to_string),
            updated_at: "2026-01-01T00:00:00Z".into(),
            spoken_voicing_ratio: None,
        }
    }

    fn timed_words(text: &str) -> Vec<TimedWordSpan> {
        text.split_whitespace()
            .enumerate()
            .map(|(i, w)| TimedWordSpan {
                text: w.to_string(),
                start_ms: (i as i64) * 400,
                end_ms: (i as i64) * 400 + 300,
            })
            .collect()
    }

    #[test]
    fn finds_cleaner_file_beside_model_and_ignores_empty() {
        let dir = test_dir("finds");
        let models = dir.join("Models");
        std::fs::create_dir_all(&models).unwrap();
        assert!(find_cleaner_file(&models, None).is_none());

        // Empty file is ignored.
        let root_file = models.join(CLEANER_FILE_NAME);
        std::fs::write(&root_file, b"").unwrap();
        assert!(find_cleaner_file(&models, None).is_none());

        // Non-empty file in VoiceCleaner/ is found.
        let sub = models.join("VoiceCleaner");
        std::fs::create_dir_all(&sub).unwrap();
        let sub_file = sub.join(CLEANER_FILE_NAME);
        std::fs::write(&sub_file, b"CLEANER8").unwrap();
        assert_eq!(find_cleaner_file(&models, None), Some(sub_file));

        // Non-empty file in models root takes precedence.
        std::fs::write(&root_file, b"CLEANER8").unwrap();
        assert_eq!(find_cleaner_file(&models, None), Some(root_file));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn owner_store_round_trips_validates_profile_and_clears() {
        let dir = test_dir("owner-store");
        let store = CleanerOwnerStore::new(&dir);
        assert!(store.load().is_none());

        let profile = sample_profile(Some("mic-1"));
        let other_mic = sample_profile(Some("mic-2"));
        let owner = CleanerOwner::new(vec![0.25; CLEANER_OWNER_DIM], &profile).unwrap();
        store.save(&owner).unwrap();

        let loaded = store.load().unwrap();
        assert_eq!(loaded, owner);
        assert!(loaded.belongs_to(&profile));
        assert!(!loaded.belongs_to(&other_mic));

        // Bad dimension or NaN refused.
        assert!(CleanerOwner::new(vec![0.1; 10], &profile).is_none());
        let mut bad = vec![0.1; CLEANER_OWNER_DIM];
        bad[5] = f32::NAN;
        assert!(CleanerOwner::new(bad, &profile).is_none());

        store.clear();
        assert!(store.load().is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn english_writing_cuts_foreign_run_when_locked_and_refuses_late_or_command_loss() {
        let raw = "um we should call the printer tomorrow and ask about the paper";
        let words = timed_words(raw);
        let pipe = TextPipeline {
            mode: PromptMode::Prose,
            allow_press_return_command: true,
            replacements: vec![DictionaryReplacement {
                id: String::new(),
                spoken: "printer".into(),
                written: "PrinterCo".into(),
                inflects: false,
                no_acoustic_boost: false,
                allows_phonetic_matching: false,
            }],
            ..Default::default()
        };
        let first_run = pipe.run(raw);

        // 1. Locked with 5-word stranger run -> cut cleanly, taught name preserved.
        let out = evaluate_english_writing_with_reader(
            raw,
            &words,
            &words,
            true,
            true,
            true,
            8 * 16_000,
            &pipe,
            &first_run,
            350,
            || 120,
            |_, _| {
                Some(
                    "We should call the printer tomorrow, has anybody seen my keys, and ask about the paper."
                        .into(),
                )
            },
        )
        .expect("locked English writing accepted");
        assert_eq!(
            out.text,
            "We should call the PrinterCo tomorrow, and ask about the paper."
        );

        // 2. Late answer (now_ms == deadline_ms) -> refused!
        let late = evaluate_english_writing_with_reader(
            raw,
            &words,
            &words,
            true,
            true,
            false,
            8 * 16_000,
            &pipe,
            &first_run,
            350,
            || 350,
            |_, _| Some("We should call the printer tomorrow, and ask about the paper.".into()),
        );
        assert!(late.is_none(), "late answer must be refused");

        // 3. Unlocked with 6 extra words -> refused by LeadingEnglish guard!
        let invented = evaluate_english_writing_with_reader(
            raw,
            &words,
            &words,
            false,
            false,
            false,
            8 * 16_000,
            &pipe,
            &first_run,
            350,
            || 100,
            |_, _| {
                Some(
                    "We should call the printer tomorrow one two three four five six and ask about the paper."
                        .into(),
                )
            },
        );
        assert!(
            invented.is_none(),
            "invented run without lock must be refused"
        );

        // 4. Lost trailing command -> refused by may_lead!
        let cmd_pipe = TextPipeline {
            allow_press_return_command: true,
            ..Default::default()
        };
        let cmd_raw = "We should call the printer. Press enter.";
        let cmd_words = timed_words(cmd_raw);
        let cmd_first = cmd_pipe.run(cmd_raw);
        assert!(
            cmd_first.output.command.is_some(),
            "test fixture must produce a trailing command"
        );
        let lost_cmd = evaluate_english_writing_with_reader(
            cmd_raw,
            &cmd_words,
            &cmd_words,
            true,
            true,
            false,
            5 * 16_000,
            &cmd_pipe,
            &cmd_first,
            350,
            || 100,
            |_, _| Some("We should call the printer.".into()),
        );
        assert!(
            lost_cmd.is_none(),
            "dropping a spoken command must be refused"
        );
    }

    #[test]
    fn cleaner_slot_switch_off_does_no_work() {
        let dir = test_dir("switch-off");
        let models = dir.join("Models");
        std::fs::create_dir_all(&models).unwrap();
        // Deliberately write corrupt bytes — if switch_on == false, it is NEVER opened.
        std::fs::write(models.join(CLEANER_FILE_NAME), b"CORRUPT").unwrap();
        let slot = CleanerSlot::open(&dir);
        assert!(slot.is_file_present(&models, None));
        let profile = sample_profile(Some("mic-1"));
        slot.learn_owner_from_lesson(false, &models, None, &vec![0.1; 16_000], &profile);
        assert!(slot.owner_store.load().is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn machine_capability_measures_once_persists_and_reuses_without_blocking() {
        let dir = test_dir("machine-speed");
        let slot = MachineCapabilitySlot::open(&dir);
        // Before the first-start probe finishes, reads conservatively and never blocks.
        assert_eq!(slot.current_tier(), ChainTier::VoiceOnly);
        // Trigger a fast 120 ms probe once on the background thread.
        let t0 = Instant::now();
        slot.ensure_measured_once_with(120);
        assert!(
            t0.elapsed() < Duration::from_millis(50),
            "startup probe must never block the caller"
        );
        let wait_until = Instant::now() + Duration::from_secs(5);
        while MachineSpeedStore::new(&dir).load().is_none() {
            assert!(Instant::now() < wait_until, "probe did not persist");
            std::thread::sleep(Duration::from_millis(20));
        }
        let persisted = MachineSpeedStore::new(&dir).load().unwrap();
        assert_eq!(persisted.kernels, processor_kernels());
        assert_eq!(persisted.logical_cpus, available_cores());

        // Next start reuses the persisted decision immediately without re-probing.
        let reloaded = MachineCapabilitySlot::open(&dir);
        assert_eq!(reloaded.current_tier(), persisted.tier);
        assert!(reloaded.probe_started.load(Ordering::SeqCst));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn machine_capability_reuses_decision_under_processor_limit() {
        let dir = test_dir("machine-speed-limit");
        let slot = MachineCapabilitySlot::open_for_cpus(&dir, 2);
        slot.ensure_measured_once_with(120);
        let wait_until = Instant::now() + Duration::from_secs(5);
        while MachineSpeedStore::new(&dir).load().is_none() {
            assert!(Instant::now() < wait_until, "probe did not persist");
            std::thread::sleep(Duration::from_millis(20));
        }
        let persisted = MachineSpeedStore::new(&dir).load().unwrap();
        assert_eq!(persisted.logical_cpus, 2);
        assert_ne!(persisted.tier, ChainTier::Full);

        let reloaded = MachineCapabilitySlot::open_for_cpus(&dir, 2);
        assert_eq!(reloaded.current_tier(), persisted.tier);
        assert!(reloaded.probe_started.load(Ordering::SeqCst));
        let _ = std::fs::remove_dir_all(&dir);

        #[cfg(target_os = "linux")]
        if available_cores() > 1 && std::env::var_os("OPENRAMBLE_SPEED_AFFINITY_CHILD").is_none() {
            let exe = std::env::current_exe().expect("test binary path");
            let output = std::process::Command::new("taskset")
                .args(["-c", "0"])
                .arg(exe)
                .args([
                    "machine_capability_measures_once_persists_and_reuses_without_blocking",
                    "--nocapture",
                ])
                .env("OPENRAMBLE_SPEED_AFFINITY_CHILD", "1")
                .output();
            if let Ok(out) = output {
                let stdout = String::from_utf8_lossy(&out.stdout);
                let stderr = String::from_utf8_lossy(&out.stderr);
                assert!(
                    out.status.success() && stdout.contains("1 passed"),
                    "taskset-limited machine speed test failed:\nstdout:\n{stdout}\nstderr:\n{stderr}"
                );
            }
        }
    }

    #[test]
    fn v140_gating_blocks_cleaner_for_russian_helper_and_long_english_takes() {
        let ru_check = CleanerTakeCheck {
            has_plain_text: true,
            has_camera_hints: false,
            whisper_recovered: false,
            owner_valid: true,
            russian_helper_may_lead: true,
            is_whispered: false,
            has_english_writing: false,
            is_english: false,
            sample_count: 10 * SAMPLE_RATE,
            english_written_soon: false,
        };
        assert_eq!(
            should_run_cleaner_for_take(ru_check),
            Err(CleanerRefusal::RussianHelperLeads)
        );

        let long_en_check = CleanerTakeCheck {
            has_plain_text: true,
            has_camera_hints: false,
            whisper_recovered: false,
            owner_valid: true,
            russian_helper_may_lead: false,
            is_whispered: false,
            has_english_writing: true,
            is_english: true,
            sample_count: SECOND_EAR_LONGEST_SAMPLES + 1,
            english_written_soon: false,
        };
        assert_eq!(
            should_run_cleaner_for_take(long_en_check),
            Err(CleanerRefusal::LongEnglishTake)
        );

        // Over 30 s English waits ONCE anchored to waiting_since_ms.
        assert_eq!(
            english_deadline_for_take_ms(
                1_200,
                Some(900),
                60 * SAMPLE_RATE,
                ENGLISH_PATIENCE_MS,
                None
            ),
            1_250
        );
    }

    #[test]
    fn a_short_unsure_take_can_be_read_twice_but_a_piece_is_always_free() {
        let first = "we should call the printer";
        for (length, can_teach, expected) in [
            (192_000, true, true),
            (192_001, true, false),
            (192_000, false, false),
        ] {
            let mut calls = Vec::new();
            let result =
                choose_reading(EnglishLesson::Unsure, can_teach, length, first, |taught| {
                    calls.push(taught);
                    Some(
                        if taught {
                            first
                        } else {
                            "we should go home now"
                        }
                        .into(),
                    )
                })
                .unwrap();
            assert_eq!(result.taught, expected);
            assert_eq!(calls.len(), if expected { 2 } else { 1 });
        }
        let nobody = choose_reading(EnglishLesson::Locked, true, 192_000, first, |taught| {
            assert!(taught);
            Some(String::new())
        })
        .unwrap();
        assert!(nobody.taught && nobody.text.is_empty());
        assert!(choose_reading(EnglishLesson::Locked, true, 192_000, first, |_| None).is_none());
    }

    #[test]
    fn a_paused_scribe_must_have_heard_through_the_end_of_the_last_word() {
        let raw = "um we should call the printer tomorrow and ask about the paper";
        let words = timed_words(raw);
        let pipe = TextPipeline {
            mode: PromptMode::Prose,
            ..Default::default()
        };
        let first = pipe.run(raw);
        let text = "We should call the printer tomorrow, and ask about the paper.";
        let end = words.last().unwrap().end_ms as usize * 16;
        for through in [end - 1, end] {
            let streamed = StreamedEnglish {
                full_text: text.into(),
                clauses: vec![StreamClause {
                    start_sample: 0,
                    end_sample: through,
                    text: text.into(),
                }],
            };
            assert_eq!(
                evaluate_english_writing_from_stream(
                    raw,
                    &words,
                    &words,
                    true,
                    true,
                    false,
                    8 * 16_000,
                    &streamed,
                    &pipe,
                    &first,
                    350,
                    || 100
                )
                .is_some(),
                through == end
            );
        }
    }

    #[test]
    fn a_name_alone_does_not_make_a_local_scribe() {
        let dir = test_dir("unverified");
        std::fs::write(dir.join("cohere2-q3s.gguf"), b"bad").unwrap();
        assert!(super::super::second::models::find_english_scribe_beside(&dir, None).is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn early_english_stream_output_passes_leading_english_guards_for_short_and_long_takes() {
        let raw = "um we should call the printer tomorrow and ask about the paper";
        let words = timed_words(raw);
        let pipe = TextPipeline {
            mode: PromptMode::Prose,
            ..Default::default()
        };
        let first_run = pipe.run(raw);
        let streamed = StreamedEnglish {
            full_text: "We should call the printer tomorrow, and ask about the paper.".into(),
            clauses: vec![
                StreamClause {
                    start_sample: 0,
                    end_sample: 4 * 16_000,
                    text: "We should call the printer tomorrow,".into(),
                },
                StreamClause {
                    start_sample: 4 * 16_000,
                    end_sample: 8 * 16_000,
                    text: "and ask about the paper.".into(),
                },
            ],
        };
        let out = evaluate_english_writing_from_stream(
            raw,
            &words,
            &words,
            true,
            true,
            false,
            8 * 16_000,
            &streamed,
            &pipe,
            &first_run,
            350,
            || 180,
        )
        .expect("streamed EarlyEnglish accepted");
        assert_eq!(
            out.text,
            "We should call the printer tomorrow, and ask about the paper."
        );

        // Late streamed answer is still refused.
        let late = evaluate_english_writing_from_stream(
            raw,
            &words,
            &words,
            true,
            true,
            false,
            8 * 16_000,
            &streamed,
            &pipe,
            &first_run,
            350,
            || 350,
        );
        assert!(late.is_none());
    }

    #[test]
    fn a_late_tail_keeps_only_the_already_settled_english_clause() {
        let raw = "um we should call the printer tomorrow and ask about the paper";
        let words = timed_words(raw);
        let pipeline = TextPipeline {
            mode: PromptMode::Prose,
            ..Default::default()
        };
        let first = pipeline.run(raw);
        let (send, requests) = mpsc::channel();
        let (worker, reply) = mpsc::channel();
        let live = LiveEarlyEnglish {
            stop: Arc::default(),
            key_up: Arc::default(),
            send,
            reply,
        };
        let (release, wait) = mpsc::channel();
        let job = std::thread::spawn(move || {
            let request: EarlyEnglishFinish = requests.recv().unwrap();
            worker
                .send(StreamReply::Committed(vec![StreamClause {
                    start_sample: 0,
                    end_sample: 44800,
                    text: "We should call the printer tomorrow,".into(),
                }]))
                .unwrap();
            let _ = wait.recv_timeout(Duration::from_secs(2));
            assert!(request.watch.stopped());
        });
        let mut settled = None;
        let full = live.finish(
            &vec![0.; 8 * 16000],
            "paper",
            Instant::now() + Duration::from_millis(120),
            |clauses| {
                settled = evaluate_pieces(
                    raw,
                    &words,
                    &words,
                    false,
                    false,
                    false,
                    8 * 16000,
                    &pipeline,
                    &first,
                    350,
                    || 120,
                    &committed_pieces(&clauses),
                    |_, _| None,
                );
            },
        );
        let _ = release.send(());
        job.join().unwrap();
        assert!(full.is_none());
        let text = settled.unwrap().text;
        assert!(text.contains("printer tomorrow"));
        assert!(text.contains("ask about the paper"));
    }

    #[test]
    fn keyup_signals_stop_optional_live_work_immediately_without_blocking_first_reading() {
        let (send, requests) = mpsc::channel::<EarlyEnglishFinish>();
        let (_reply_tx, reply) = mpsc::channel::<StreamReply>();
        let stop = Arc::new(AtomicBool::new(false));
        let key_up = Arc::new(AtomicBool::new(false));
        let early = LiveEarlyEnglish {
            stop: Arc::clone(&stop),
            key_up: Arc::clone(&key_up),
            send,
            reply,
        };
        // Worker stalls forever after receiving request: finish must time out
        // strictly by deadline without hanging delivery.
        let _keep_open = std::thread::spawn(move || {
            let _ = requests.recv_timeout(Duration::from_secs(2));
            std::thread::sleep(Duration::from_secs(2));
        });
        early.signal_key_up();
        assert!(key_up.load(Ordering::Relaxed));
        let t0 = Instant::now();
        let res = early.finish(
            &[0.0; 1600],
            "hello",
            t0 + Duration::from_millis(40),
            |_| unreachable!(),
        );
        assert!(res.is_none());
        assert!(t0.elapsed() < Duration::from_millis(300));
        assert!(stop.load(Ordering::Relaxed));
    }

    #[test]
    fn looping_english_stream_output_is_rejected_below_runaway_rate() {
        // 20 words in 10 seconds = 2 words/sec (far below the 8 words/sec runaway cap),
        // but a 4-word circle repeated 5 times must still be rejected as a loop.
        let raw = "we should check the draft on monday then check the draft on tuesday \
                   then check the draft on wednesday and finish";
        let words = timed_words(raw);
        let pipe = TextPipeline {
            mode: PromptMode::Prose,
            ..Default::default()
        };
        let first_run = pipe.run(raw);
        let loop_text = "Check the draft now. ".repeat(5).trim().to_string();
        let streamed = StreamedEnglish {
            full_text: loop_text.clone(),
            clauses: vec![StreamClause {
                start_sample: 0,
                end_sample: 10 * 16_000,
                text: loop_text.clone(),
            }],
        };
        let pieces = committed_pieces(&streamed.clauses);
        assert_eq!(
            pieces[0].text, None,
            "committed_pieces must drop a looping clause"
        );
        // Even with a taught reading (which trusts edit-distance <= 60%), a looping
        // Scribe output must never replace the first recognizer's words.
        let mut taught_loop = evaluate_pieces(
            raw,
            &words,
            &words,
            true,
            true,
            false,
            10 * 16_000,
            &pipe,
            &first_run,
            350,
            || 100,
            &[],
            |_, _| {
                Some(EnglishRead {
                    text: "Check the draft on check the draft on check the draft on \
                           check the draft on check the draft on."
                        .into(),
                    taught: true,
                })
            },
        );
        // Directly check streamed path too when anchor words align with a circle.
        let anchor_raw = "we check the draft now and send the file soon then check the draft now \
                          and review the plan today";
        let anchor_words = timed_words(anchor_raw);
        let anchor_first = pipe.run(anchor_raw);
        let anchor_loop = "Check the draft now. ".repeat(5).trim().to_string();
        let anchor_streamed = StreamedEnglish {
            full_text: anchor_loop.clone(),
            clauses: vec![StreamClause {
                start_sample: 0,
                end_sample: 10 * 16_000,
                text: anchor_loop,
            }],
        };
        let from_stream = evaluate_english_writing_from_stream(
            anchor_raw,
            &anchor_words,
            &anchor_words,
            false,
            false,
            false,
            10 * 16_000,
            &anchor_streamed,
            &pipe,
            &anchor_first,
            350,
            || 100,
        );
        assert!(
            from_stream.is_none(),
            "looping streamed English must be rejected"
        );
        assert!(
            taught_loop.take().is_none(),
            "looping taught English piece must be rejected"
        );
    }
}
