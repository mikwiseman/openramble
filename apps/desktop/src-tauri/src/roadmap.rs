//! What the desktop app keeps beside each dictation, and the policies it
//! shares with the other apps: writing style per app, quiet speech, moment
//! flags, continued dictations, the search over everything, and the numbers.
//!
//! No network here, and no dictated text, query or file name in any log.

use crate::meetings::store::MeetingStore;
use crate::preferences::{Preferences, ToneProfileChoice};
use ramble_history::flags::{sorted_flags, MomentFlag};
use ramble_history::rolling::{can_continue, joined_words, CONTINUATION_WINDOW_SECS};
use ramble_history::stats::{CardWords, RambleStats};
use ramble_history::{HistoryEntry, HistoryStore, ReferenceDate};
use ramble_recall::{DocumentKind, RecallDocument, WordSpan};
use ramble_text::tone::ToneProfile;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

const STATS_FILE: &str = "stats.json";
const FLAGS_FILE: &str = "moment-flags.json";
/// When the last part of each continued dictation was said, and no words.
const CONTINUED_FILE: &str = "continued.json";
/// What 0.64 kept instead: every part again, with its words.
const OLD_PARTS_FILE: &str = "rolling-rambles.json";

/// Numeric-only stats summary returned to the UI.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StatsSummary {
    pub total_words: u64,
    pub total_speaking_seconds: f64,
    pub total_takes: u64,
    pub average_wpm: f64,
    pub speed_multiplier: f64,
    pub minutes_reclaimed: f64,
    pub hours_reclaimed: f64,
    pub longest_unbroken_seconds: f64,
    pub longest_unbroken_words: u64,
    pub noisy_rescues: u64,
    pub voice_lock_rescues: u64,
    pub current_streak_days: u32,
    pub longest_streak_days: u32,
}

impl From<&RambleStats> for StatsSummary {
    fn from(stats: &RambleStats) -> Self {
        Self {
            total_words: stats.total_words,
            total_speaking_seconds: stats.total_speaking_seconds,
            total_takes: stats.total_takes,
            average_wpm: stats.average_wpm(),
            speed_multiplier: stats.speed_multiplier_vs_typing(),
            minutes_reclaimed: stats.minutes_reclaimed(),
            hours_reclaimed: stats.hours_reclaimed(),
            longest_unbroken_seconds: stats.longest_unbroken_seconds,
            longest_unbroken_words: stats.longest_unbroken_words,
            noisy_rescues: stats.noisy_rescues,
            voice_lock_rescues: stats.voice_lock_rescues,
            current_streak_days: stats.current_streak_days,
            longest_streak_days: stats.longest_streak_days,
        }
    }
}

fn choice_to_tone(choice: ToneProfileChoice) -> Option<ToneProfile> {
    match choice {
        ToneProfileChoice::Auto => None,
        ToneProfileChoice::Casual => Some(ToneProfile::Casual),
        ToneProfileChoice::Prose => Some(ToneProfile::Prose),
        ToneProfileChoice::Code => Some(ToneProfile::CodeTerminal),
        ToneProfileChoice::Literal => Some(ToneProfile::Literal),
    }
}

fn auto_tone_for_app(app_id: &str) -> Option<ToneProfile> {
    let lower = app_id.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return None;
    }
    const MESSAGING: &[&str] = &[
        "slack",
        "discord",
        "telegram",
        "whatsapp",
        "signal",
        "teams",
        "element",
        "mattermost",
        "zulip",
        "messages",
        "wechat",
        "viber",
    ];
    const CODE_TERMINAL: &[&str] = &[
        "alacritty",
        "kitty",
        "wezterm",
        "ghostty",
        "gnome-terminal",
        "konsole",
        "xterm",
        "foot",
        "terminator",
        "tilix",
        "windowsterminal",
        "wt.exe",
        "powershell",
        "pwsh",
        "cmd.exe",
        "code",
        "vscode",
        "vscodium",
        "zed",
        "neovim",
        "nvim",
        "vim",
        "emacs",
        "idea",
        "pycharm",
        "rustrover",
        "webstorm",
        "sublime_text",
        "xcode",
    ];
    const PROSE: &[&str] = &[
        "obsidian",
        "notion",
        "thunderbird",
        "outlook",
        "mail",
        "firefox",
        "chrome",
        "chromium",
        "brave",
        "edge",
        "msedge",
        "safari",
        "libreoffice",
        "soffice",
        "winword",
        "notepad",
        "gedit",
        "kate",
        "figma",
        "linear",
    ];
    if MESSAGING.iter().any(|key| lower.contains(key)) {
        return Some(ToneProfile::Casual);
    }
    if CODE_TERMINAL.iter().any(|key| lower.contains(key))
        || matches!(lower.as_str(), "wt" | "cmd" | "conhost")
    {
        return Some(ToneProfile::CodeTerminal);
    }
    if PROSE.iter().any(|key| lower.contains(key)) {
        return Some(ToneProfile::Prose);
    }
    None
}

/// Resolve the active deterministic [`ToneProfile`] from user choice, optional
/// target application identifier, and per-app overrides.
pub fn resolve_tone_profile(
    choice: ToneProfileChoice,
    app_id: Option<&str>,
    overrides: &BTreeMap<String, ToneProfileChoice>,
) -> Option<ToneProfile> {
    if let Some(app) = app_id.map(str::trim).filter(|s| !s.is_empty()) {
        let lower = app.to_ascii_lowercase();
        if let Some((_, &override_choice)) = overrides
            .iter()
            .find(|(k, _)| k.trim().eq_ignore_ascii_case(&lower))
        {
            if let Some(explicit) = choice_to_tone(override_choice) {
                return Some(explicit);
            }
        }
    }
    if let Some(explicit) = choice_to_tone(choice) {
        return Some(explicit);
    }
    app_id.and_then(auto_tone_for_app)
}

/// Format `text` deterministically using `ramble_text::tone::apply`.
pub fn apply_tone_profile(text: &str, profile: ToneProfile, protected_terms: &[&str]) -> String {
    let spans = ramble_text::span::detect(text);
    ramble_text::tone::apply(text, profile, protected_terms, &spans)
}

/// Adaptive Whisper Mode gain lift at 16 kHz mono.
///
/// Mirrors `WhisperCalibration.swift`:
/// - Lowers the voiced VAD floor to -76 dBFS (+3.5 dB above ambient noise floor)
/// - Lifts quiet speech below -38 dBFS toward -30 dBFS (max +30 dB)
/// - Never boosts loud rooms (ambient floor >= -46 dBFS, post-gain floor <= -42 dBFS)
/// - Soft-limits high peaks smoothly above 0.85 (ceiling 0.98) so plosives never clip.
pub fn apply_whisper_gain(samples_16k: &[f32], enabled: bool) -> Vec<f32> {
    if !enabled || samples_16k.is_empty() {
        return samples_16k.to_vec();
    }

    const FRAME_LEN: usize = 320; // 20 ms at 16 kHz
    const TARGET_SPEECH_DBFS: f32 = -30.0;
    const ACTIVATION_THRESHOLD_DBFS: f32 = -38.0;
    const MAX_GAIN_DB: f32 = 30.0;
    const VAD_FLOOR_DBFS: f32 = -76.0;
    const VAD_MARGIN_DB: f32 = 3.5;
    const MAX_AMBIENT_NOISE_FLOOR_DBFS: f32 = -46.0;
    const MAX_BOOSTED_NOISE_FLOOR_DBFS: f32 = -42.0;
    const SOFT_LIMIT_THRESHOLD: f32 = 0.85;
    const SOFT_LIMIT_CEILING: f32 = 0.98;

    let mut frame_dbfs: Vec<f32> = Vec::with_capacity(samples_16k.len() / FRAME_LEN + 1);
    for chunk in samples_16k.chunks(FRAME_LEN) {
        if chunk.is_empty() {
            continue;
        }
        let mean_sq = chunk
            .iter()
            .filter(|s| s.is_finite())
            .map(|&s| s * s)
            .sum::<f32>()
            / (chunk.len() as f32);
        let rms = mean_sq.sqrt().max(1e-5);
        frame_dbfs.push(20.0 * rms.log10());
    }
    if frame_dbfs.is_empty() {
        return samples_16k.to_vec();
    }

    let mut sorted = frame_dbfs.clone();
    sorted.sort_by(f32::total_cmp);
    let p10_idx = ((sorted.len() - 1) as f32 * 0.10).round() as usize;
    let noise_floor_dbfs = sorted[p10_idx.min(sorted.len() - 1)];

    // Loud-room safety ceiling: never amplify noisy rooms.
    if !noise_floor_dbfs.is_finite() || noise_floor_dbfs >= MAX_AMBIENT_NOISE_FLOOR_DBFS {
        return samples_16k.to_vec();
    }

    let vad_threshold = VAD_FLOOR_DBFS.max(noise_floor_dbfs + VAD_MARGIN_DB);
    let mut voiced: Vec<f32> = frame_dbfs
        .into_iter()
        .filter(|&db| db.is_finite() && db >= vad_threshold)
        .collect();
    let min_voiced = sorted.len().clamp(1, 4);
    if voiced.len() < min_voiced {
        return samples_16k.to_vec();
    }

    voiced.sort_by(f32::total_cmp);
    let speech_idx = ((voiced.len() - 1) as f32 * 0.75).round() as usize;
    let speech_rms_dbfs = voiced[speech_idx.min(voiced.len() - 1)];

    if !speech_rms_dbfs.is_finite() || speech_rms_dbfs >= ACTIVATION_THRESHOLD_DBFS {
        return samples_16k.to_vec();
    }

    let desired_db = (TARGET_SPEECH_DBFS - speech_rms_dbfs).clamp(0.0, MAX_GAIN_DB);
    let noise_headroom_db = (MAX_BOOSTED_NOISE_FLOOR_DBFS - noise_floor_dbfs).max(0.0);
    let final_gain_db = desired_db.min(noise_headroom_db);
    if final_gain_db <= 0.05 {
        return samples_16k.to_vec();
    }

    let linear_gain = 10.0_f32.powf(final_gain_db / 20.0);
    let headroom = (SOFT_LIMIT_CEILING - SOFT_LIMIT_THRESHOLD).max(0.001);
    samples_16k
        .iter()
        .map(|&sample| {
            if !sample.is_finite() {
                return 0.0;
            }
            let amplified = sample * linear_gain;
            let mag = amplified.abs();
            if mag <= SOFT_LIMIT_THRESHOLD {
                amplified
            } else {
                let excess = (mag - SOFT_LIMIT_THRESHOLD) / headroom;
                let shaped = SOFT_LIMIT_THRESHOLD + headroom * excess.tanh();
                if amplified >= 0.0 {
                    shaped
                } else {
                    -shaped
                }
            }
        })
        .collect()
}

/// Convert Unix epoch seconds to UTC `YYYYMMDD` integer (Howard Hinnant algorithm).
pub fn unix_secs_to_yyyymmdd(unix_secs: i64) -> u32 {
    let days = unix_secs.div_euclid(86_400);
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = (if m <= 2 { y + 1 } else { y }).max(1970) as u32;
    year * 10_000 + (m as u32) * 100 + (d as u32)
}

fn now_unix_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn now_unix_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn next_id(prefix: &str) -> String {
    static SEQ: AtomicU64 = AtomicU64::new(1);
    let seq = SEQ.fetch_add(1, Ordering::Relaxed);
    format!("{prefix}-{:x}-{seq}", now_unix_ms().max(0))
}

fn atomic_write_json<T: Serialize>(path: &Path, value: &T) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let bytes = serde_json::to_vec_pretty(value).map_err(std::io::Error::other)?;
    let tmp = path.with_extension(format!("json.tmp.{}.{}", std::process::id(), next_id("w")));
    std::fs::write(&tmp, bytes)?;
    if let Err(err) = std::fs::rename(&tmp, path) {
        let _ = std::fs::remove_file(path);
        if std::fs::rename(&tmp, path).is_err() {
            let _ = std::fs::remove_file(&tmp);
            return Err(err);
        }
    }
    Ok(())
}

fn read_json_or_default<T: serde::de::DeserializeOwned + Default>(path: &Path) -> T {
    std::fs::read(path)
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

/// Why a dictation was not continued.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContinueError {
    /// The continuation window has passed.
    TooLate,
    Failed(String),
}

impl From<String> for ContinueError {
    fn from(error: String) -> Self {
        ContinueError::Failed(error)
    }
}

/// A Moment Flag set now, so many milliseconds into its recording.
pub fn new_moment_flag(offset_ms: u64, label: Option<String>) -> MomentFlag {
    MomentFlag::new(next_id("flag"), offset_ms, label, now_unix_ms())
}

/// The sound in `first` and then `samples_16k`, in a temporary file, and how
/// many milliseconds the first part lasts.
fn joined_sound(first: &Path, samples_16k: &[f32]) -> Result<(PathBuf, u64), String> {
    let (sound, rate) = ramble_audio::read_wav(first).map_err(|error| error.to_string())?;
    let mut joined = ramble_audio::resample(&sound, rate).map_err(|error| error.to_string())?;
    let first_ms = joined.len() as u64 * 1_000 / u64::from(ramble_audio::ENGINE_SAMPLE_RATE);
    joined.extend_from_slice(samples_16k);
    let file = std::env::temp_dir().join(format!("openramble-roll-{}.wav", next_id("a")));
    if let Err(error) = ramble_audio::write_wav(&file, &joined, ramble_audio::ENGINE_SAMPLE_RATE) {
        let _ = std::fs::remove_file(&file);
        return Err(error.to_string());
    }
    Ok((file, first_ms))
}

/// The continuation times on disk. 0.64 kept the words of every part beside
/// them; its times are taken over and its file is removed.
fn read_continued(root: &Path) -> BTreeMap<String, f64> {
    #[derive(Deserialize)]
    struct OldParts {
        last_updated_at: ReferenceDate,
    }
    let old = root.join(OLD_PARTS_FILE);
    let mut times: BTreeMap<String, f64> = read_json_or_default(&root.join(CONTINUED_FILE));
    if old.exists() {
        let parts: BTreeMap<String, OldParts> = read_json_or_default(&old);
        times.extend(parts.into_iter().map(|(id, it)| (id, it.last_updated_at.0)));
        if atomic_write_json(&root.join(CONTINUED_FILE), &times).is_ok() {
            let _ = std::fs::remove_file(&old);
        }
    }
    times
}

/// Stateful desktop roadmap service coordinating Wave 1 stores cleanly.
pub struct RoadmapService {
    root: PathBuf,
    stats: Mutex<RambleStats>,
    flags: Mutex<BTreeMap<String, Vec<MomentFlag>>>,
    continued: Mutex<BTreeMap<String, f64>>,
}

impl RoadmapService {
    pub fn open(support_root: &Path) -> Self {
        let stats = read_json_or_default(&support_root.join(STATS_FILE));
        let flags = read_json_or_default(&support_root.join(FLAGS_FILE));
        let continued = read_continued(support_root);
        Self {
            root: support_root.to_path_buf(),
            stats: Mutex::new(stats),
            flags: Mutex::new(flags),
            continued: Mutex::new(continued),
        }
    }

    /// Record strictly numeric take counters (zero words, zero filenames).
    pub fn record_take_stats(
        &self,
        word_count: u64,
        speaking_seconds: f64,
        noisy_rescue: bool,
        voice_lock_rescue: bool,
    ) -> std::io::Result<()> {
        let day = unix_secs_to_yyyymmdd(now_unix_secs());
        let mut guard = self
            .stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard.record_take(
            word_count,
            speaking_seconds,
            day,
            noisy_rescue,
            voice_lock_rescue,
        );
        atomic_write_json(&self.root.join(STATS_FILE), &*guard)
    }

    pub fn stats_summary(&self) -> StatsSummary {
        let guard = self
            .stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        StatsSummary::from(&*guard)
    }

    pub fn export_bauspiel_svg(&self, width: u32, height: u32, words: &CardWords) -> String {
        let guard = self
            .stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard.render_bauspiel_card(width, height, words)
    }

    /// Add a timestamped Moment Flag to an entry and persist it, unless
    /// History keeps nothing.
    ///
    /// A recording that is still running keeps its flags itself, so they end
    /// with it: see `attach_flags`.
    pub fn add_moment_flag(
        &self,
        prefs: &Preferences,
        entry_id: &str,
        offset_ms: u64,
        label: Option<String>,
    ) -> std::io::Result<MomentFlag> {
        let flag = new_moment_flag(offset_ms, label);
        self.attach_flags(prefs, entry_id, vec![flag.clone()])?;
        Ok(flag)
    }

    pub fn get_moment_flags(&self, entry_id: &str) -> Vec<MomentFlag> {
        let guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard
            .get(entry_id)
            .map(|list| sorted_flags(list))
            .unwrap_or_default()
    }

    /// Keep `flags` with the entry `entry_id`, and return all it has now.
    pub fn attach_flags(
        &self,
        prefs: &Preferences,
        entry_id: &str,
        flags: Vec<MomentFlag>,
    ) -> std::io::Result<Vec<MomentFlag>> {
        if flags.is_empty() || prefs.keep_dictations.is_never() {
            return Ok(Vec::new());
        }
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let list = guard.entry(entry_id.to_string()).or_default();
        list.extend(flags);
        let ordered = sorted_flags(list);
        *list = ordered.clone();
        atomic_write_json(&self.root.join(FLAGS_FILE), &*guard)?;
        Ok(ordered)
    }

    /// Forget what is kept beside deleted takes: the flags of the takes `gone`,
    /// and the continuation times of those no longer in `history`.
    pub fn forget_deleted(&self, history: &HistoryStore, gone: &[String]) -> std::io::Result<()> {
        let kept: BTreeSet<String> = history.load().into_iter().map(|row| row.id).collect();
        {
            let mut guard = self
                .continued
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let before = guard.len();
            guard.retain(|id, _| kept.contains(id));
            if guard.len() != before {
                atomic_write_json(&self.root.join(CONTINUED_FILE), &*guard)?;
            }
        }
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let before = guard.len();
        guard.retain(|id, _| kept.contains(id) || !gone.contains(id));
        if guard.len() != before {
            atomic_write_json(&self.root.join(FLAGS_FILE), &*guard)?;
        }
        Ok(())
    }

    /// When the last part of this dictation was said. Its row keeps the date
    /// of the first.
    fn last_part(&self, entry: &HistoryEntry) -> f64 {
        self.continued
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&entry.id)
            .copied()
            .unwrap_or(entry.date.0)
    }

    /// Until when a dictation can be continued.
    pub fn continue_until(&self, entry: &HistoryEntry) -> ReferenceDate {
        ReferenceDate(self.last_part(entry) + CONTINUATION_WINDOW_SECS)
    }

    /// Add what was said now to the end of the dictation `entry_id`: its words
    /// after the words, its sound after the sound, its flags after the flags.
    /// `began` is when the person went on, so a long part never outlives the
    /// window it started in. Returns the id of the longer dictation.
    pub fn continue_dictation(
        &self,
        history: &HistoryStore,
        entry_id: &str,
        words: &str,
        samples_16k: &[f32],
        flags: &[MomentFlag],
        began: ReferenceDate,
    ) -> Result<String, ContinueError> {
        let entry = history
            .load()
            .into_iter()
            .find(|row| row.id == entry_id)
            .ok_or_else(|| "History entry not found.".to_string())?;
        if !can_continue(self.last_part(&entry), began.0) {
            return Err(ContinueError::TooLate);
        }

        // A dictation kept without its sound stays without it: half a
        // recording would play under the wrong words.
        let sound = history
            .audio_path(&entry)
            .map(|first| joined_sound(&first, samples_16k))
            .transpose()?;

        // The longer dictation is stored under a new id first, so a failure
        // leaves the first one and its sound untouched.
        let longer = next_id("roll");
        let recorded = history.record_marked(
            &joined_words(&entry.text, words),
            sound.as_ref().map(|(file, _)| file.as_path()),
            ramble_history::KEEP_ALL,
            entry.date,
            longer.clone(),
            entry.voice_lock_suppressed,
        );
        let first_ms = sound.map_or(0, |(file, first_ms)| {
            let _ = std::fs::remove_file(file);
            first_ms
        });
        recorded.map_err(|error| error.to_string())?;
        let _ = history.delete(&entry.id);

        {
            let mut kept = self
                .flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let mut all = kept.remove(&entry.id).unwrap_or_default();
            all.extend(flags.iter().cloned().map(|mut flag| {
                flag.offset_ms += first_ms;
                flag
            }));
            if !all.is_empty() {
                kept.insert(longer.clone(), sorted_flags(&all));
                let _ = atomic_write_json(&self.root.join(FLAGS_FILE), &*kept);
            }
        }

        let mut times = self
            .continued
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        times.remove(&entry.id);
        times.insert(longer.clone(), began.0);
        let _ = atomic_write_json(&self.root.join(CONTINUED_FILE), &*times);
        Ok(longer)
    }

    /// Everything that was said, searched for `query`: dictations, and the
    /// whole transcripts of recordings.
    pub fn search(
        &self,
        history: &HistoryStore,
        meetings: Option<&MeetingStore>,
        query: &str,
    ) -> ramble_recall::Found {
        let mut documents: Vec<RecallDocument> = history
            .load()
            .into_iter()
            .filter(|entry| !entry.voice_lock_suppressed && !entry.text.trim().is_empty())
            .map(|entry| RecallDocument {
                created_at_ms: entry
                    .date
                    .to_system_time()
                    .duration_since(UNIX_EPOCH)
                    .map_or(0, |since| since.as_millis() as i64),
                id: entry.id,
                title: String::new(),
                kind: DocumentKind::Ramble,
                text: entry.text,
                words: Vec::new(),
                speaker: None,
                tags: Vec::new(),
            })
            .collect();
        if let Some(store) = meetings {
            documents.extend(
                store
                    .list()
                    .into_iter()
                    .filter_map(|meta| recording_document(store, meta)),
            );
        }
        ramble_recall::find(documents, query)
    }
}

/// A recording's transcript for the search. Its sentences are timed, and the
/// words inside one share its time evenly.
fn recording_document(
    store: &MeetingStore,
    meta: crate::meetings::format::MeetingRecordingMetadata,
) -> Option<RecallDocument> {
    let transcript = store.transcript(&meta.id)?;
    let mut words = Vec::new();
    let milliseconds = |seconds: f64| (seconds.max(0.0) * 1_000.0).round() as u64;
    for utterance in &transcript.utterances {
        let said: Vec<&str> = utterance.text.split_whitespace().collect();
        let start = milliseconds(utterance.start);
        let length = milliseconds(utterance.end).saturating_sub(start);
        let count = said.len().max(1) as u64;
        words.extend(said.iter().enumerate().map(|(at, word)| WordSpan {
            text: (*word).to_string(),
            t0_ms: start + length * at as u64 / count,
            t1_ms: start + length * (at as u64 + 1) / count,
        }));
    }
    let text = words
        .iter()
        .map(|word| word.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    (!text.is_empty()).then(|| RecallDocument {
        created_at_ms: (meta.started_at_unix() * 1_000.0).round() as i64,
        title: meta.title.unwrap_or_default(),
        id: meta.id,
        kind: DocumentKind::Meeting,
        text,
        words,
        speaker: None,
        tags: Vec::new(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_root(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "openramble-roadmap-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn stats_are_strictly_numeric_persist_and_render_deterministic_bauspiel_svg() {
        let root = temp_root("stats");
        let service = RoadmapService::open(&root);

        service.record_take_stats(159, 60.0, true, false).unwrap();
        service.record_take_stats(106, 60.0, false, true).unwrap();

        let summary = service.stats_summary();
        assert_eq!(summary.total_words, 265);
        assert_eq!(summary.total_takes, 2);
        assert!((summary.average_wpm - 132.5).abs() < 0.01);
        assert!((summary.speed_multiplier - 2.5).abs() < 0.01);
        assert!((summary.minutes_reclaimed - 3.0).abs() < 0.01);
        assert_eq!(summary.noisy_rescues, 1);
        assert_eq!(summary.voice_lock_rescues, 1);

        let words = CardWords {
            title: "Your numbers".into(),
            rows: vec![("Words".into(), summary.total_words.to_string())],
            ..CardWords::default()
        };
        let svg1 = service.export_bauspiel_svg(640, 400, &words);
        let svg2 = service.export_bauspiel_svg(640, 400, &words);
        assert_eq!(svg1, svg2);
        assert!(svg1.starts_with("<svg "));
        assert!(svg1.ends_with("</svg>"));
        assert!(svg1.contains("265"));

        // Reloading from disk preserves numeric counters.
        let reloaded = RoadmapService::open(&root);
        assert_eq!(reloaded.stats_summary().total_words, 265);
        assert_eq!(reloaded.stats_summary().total_takes, 2);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn tone_profile_resolves_per_app_and_formats_deterministically() {
        let mut overrides = BTreeMap::new();
        overrides.insert("slack".into(), ToneProfileChoice::Prose);

        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Auto, Some("discord"), &overrides),
            Some(ToneProfile::Casual)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Auto, Some("slack"), &overrides),
            Some(ToneProfile::Prose)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Auto, Some("alacritty"), &overrides),
            Some(ToneProfile::CodeTerminal)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Casual, None, &overrides),
            Some(ToneProfile::Casual)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Literal, None, &overrides),
            Some(ToneProfile::Literal)
        );

        assert_eq!(
            apply_tone_profile("Sounds good to me.", ToneProfile::Casual, &[]),
            "sounds good to me"
        );
        assert_eq!(
            apply_tone_profile("cargo test\n--all-targets.", ToneProfile::CodeTerminal, &[]),
            "cargo test --all-targets"
        );
        assert_eq!(
            apply_tone_profile("hello world. second sentence.", ToneProfile::Prose, &[]),
            "Hello world. Second sentence."
        );
    }

    #[test]
    fn whisper_mode_boosts_quiet_speech_and_protects_loud_rooms_and_peaks() {
        // Quiet 440 Hz tone at -46 dBFS (~0.005 peak) with near-silent ambient floor.
        let mut quiet = vec![0.0001_f32; 3_200]; // 200ms quiet ambient
        for i in 0..8_000 {
            let phase = (i as f32 / 16_000.0) * 440.0 * std::f32::consts::TAU;
            quiet.push(phase.sin() * 0.005);
        }
        let passthrough = apply_whisper_gain(&quiet, false);
        assert_eq!(passthrough, quiet);

        let boosted = apply_whisper_gain(&quiet, true);
        let peak_in = quiet.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        let peak_out = boosted.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        assert!(
            peak_out > peak_in * 2.0,
            "expected whisper lift: in={peak_in} out={peak_out}"
        );
        assert!(
            peak_out <= 0.99,
            "soft limiter must prevent clipping: {peak_out}"
        );

        // Loud ambient noise floor (-35 dBFS ~ 0.018 RMS everywhere) must NOT be boosted.
        let loud_room: Vec<f32> = (0..11_200)
            .map(|i| if i % 2 == 0 { 0.02 } else { -0.02 })
            .collect();
        let guarded = apply_whisper_gain(&loud_room, true);
        let loud_peak_in = loud_room.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        let loud_peak_out = guarded.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        assert!(
            (loud_peak_out - loud_peak_in).abs() < 1e-4,
            "loud room must stay unboosted: in={loud_peak_in} out={loud_peak_out}"
        );
    }

    #[test]
    fn moment_flags_persist_and_sort_chronologically() {
        let root = temp_root("flags");
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();

        // Set while it was recorded, and handed over once it has an entry.
        let live = vec![
            new_moment_flag(45_000, Some("Decision".into())),
            new_moment_flag(10_000, Some("Intro".into())),
        ];
        let attached = service.attach_flags(&prefs, "take-77", live).unwrap();
        assert_eq!(attached.len(), 2);
        assert_eq!(attached[0].offset_ms, 10_000);
        assert_eq!(attached[1].offset_ms, 45_000);

        // Reload from disk and verify chronological order.
        let reloaded = RoadmapService::open(&root);
        let loaded = reloaded.get_moment_flags("take-77");
        assert_eq!(loaded.len(), 2);
        assert_eq!(loaded[0].timestamp_label(), "00:10");
        assert_eq!(loaded[1].timestamp_label(), "00:45");

        let _ = std::fs::remove_dir_all(&root);
    }

    /// A dictation kept with `seconds` of sound, said `ago` seconds ago.
    fn keep(history: &HistoryStore, id: &str, text: &str, seconds: f32, ago: f64) {
        let file = std::env::temp_dir().join(format!("{}.wav", next_id("test")));
        let samples = vec![0.1_f32; (seconds * ramble_audio::ENGINE_SAMPLE_RATE as f32) as usize];
        ramble_audio::write_wav(&file, &samples, ramble_audio::ENGINE_SAMPLE_RATE).unwrap();
        let said = ReferenceDate(ReferenceDate::now().0 - ago);
        history
            .record(text, Some(&file), ramble_history::KEEP_ALL, said, id.into())
            .unwrap();
        std::fs::remove_file(file).unwrap();
    }

    #[test]
    fn a_continued_dictation_holds_both_parts_in_words_sound_and_flags() {
        let root = temp_root("continue");
        let history = HistoryStore::new(root.join("History"));
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();
        keep(&history, "first", "Ship it Friday.", 2.0, 600.0);
        service.add_moment_flag(&prefs, "first", 500, None).unwrap();

        let second = vec![0.1_f32; 16_000];
        let flags = [new_moment_flag(250, None)];
        let now = ReferenceDate::now();
        let longer = service
            .continue_dictation(&history, "first", " And tell Anna. ", &second, &flags, now)
            .unwrap();

        let rows = history.load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, longer);
        assert_eq!(rows[0].text, "Ship it Friday.\n\nAnd tell Anna.");
        let (sound, rate) = ramble_audio::read_wav(&history.audio_path(&rows[0]).unwrap()).unwrap();
        assert_eq!(sound.len(), rate as usize * 3);
        let times: Vec<u64> = service
            .get_moment_flags(&longer)
            .iter()
            .map(|flag| flag.offset_ms)
            .collect();
        assert_eq!(times, [500, 2_250], "the new flag counts from the start");
        assert!(service.get_moment_flags("first").is_empty());

        // Its window counts from the last part, also after a restart, and no
        // words are kept outside History.
        let reopened = RoadmapService::open(&root);
        let until = reopened.continue_until(&rows[0]);
        assert!((until.0 - now.0 - CONTINUATION_WINDOW_SECS).abs() < 0.01);
        let beside = std::fs::read_to_string(root.join(CONTINUED_FILE)).unwrap();
        assert!(!beside.contains("Anna"));

        history.delete(&longer).unwrap();
        service.forget_deleted(&history, &[longer]).unwrap();
        assert_eq!(read_continued(&root), BTreeMap::new());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_dictation_that_cannot_be_continued_stays_as_it_was() {
        let root = temp_root("continue-not");
        let history = HistoryStore::new(root.join("History"));
        let service = RoadmapService::open(&root);
        keep(&history, "old", "Ship it Friday.", 1.0, 46.0 * 60.0);
        let before = history.load();
        let go_on = |id: &str| {
            service.continue_dictation(
                &history,
                id,
                "More.",
                &[0.1; 800],
                &[],
                ReferenceDate::now(),
            )
        };
        assert_eq!(go_on("old"), Err(ContinueError::TooLate));
        assert!(matches!(go_on("gone"), Err(ContinueError::Failed(_))));

        // Its sound cannot be read, so the two could not play as one.
        keep(&history, "broken", "Bring the contract.", 1.0, 60.0);
        let broken = history.load().remove(0);
        std::fs::write(history.audio_path(&broken).unwrap(), b"not a sound").unwrap();
        assert!(matches!(go_on("broken"), Err(ContinueError::Failed(_))));
        assert_eq!(history.load(), [vec![broken], before].concat());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// 0.64 kept every part of a continued dictation again, with its words.
    #[test]
    fn the_second_copy_of_the_words_that_0_64_kept_is_removed() {
        let root = temp_root("old-parts");
        std::fs::write(
            root.join(OLD_PARTS_FILE),
            r#"{"roll-1": {"ramble_id": "roll-1", "created_at": 100.0, "last_updated_at": 900.0,
                "segments": [{"segment_id": "a", "recorded_at": 100.0, "duration_secs": 1.0,
                "text": "Ship it Friday."}]}}"#,
        )
        .unwrap();
        let service = RoadmapService::open(&root);
        assert!(!root.join(OLD_PARTS_FILE).exists());
        assert_eq!(
            *service.continued.lock().unwrap(),
            BTreeMap::from([("roll-1".to_string(), 900.0)])
        );
        assert_eq!(read_continued(&root).len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn the_search_finds_dictations_and_the_place_in_a_recording() {
        use crate::meetings::format::{
            new_uuid_v4, system_time_from_unix_secs, MeetingChannel, MeetingRecordingMetadata,
            MeetingTranscript, MeetingUtterance, SystemAudioSummary,
        };
        let root = temp_root("search");
        let history = HistoryStore::new(root.join("History"));
        let service = RoadmapService::open(&root);
        keep(&history, "note", "The budget is final.", 0.1, 60.0);
        history
            .record_marked(
                "Somebody else's budget.",
                None,
                ramble_history::KEEP_ALL,
                ReferenceDate::now(),
                "stranger".into(),
                true,
            )
            .unwrap();

        let meetings = MeetingStore::new(root.join("Recordings"));
        let id = new_uuid_v4();
        std::fs::create_dir_all(meetings.directory(&id)).unwrap();
        let meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_700_000_000),
            SystemAudioSummary::default(),
        );
        meetings.write_metadata(&meta, false).unwrap();
        let mut transcript = MeetingTranscript::default();
        for (start, text) in [(0.0, "Good morning."), (85.0, "We doubled the budget.")] {
            transcript.utterances.push(MeetingUtterance::new(
                MeetingChannel::System,
                start,
                start + 4.0,
                text,
                false,
            ));
        }
        meetings.write_transcript(&id, &transcript, false).unwrap();

        let found = service.search(&history, Some(&meetings), "budget");
        let places: Vec<(&str, Option<u64>)> = found
            .exact
            .iter()
            .map(|hit| (hit.id.as_str(), hit.start_ms))
            .collect();
        assert_eq!(places, [("note", None), (id.as_str(), Some(85_000))]);
        assert!(found.related.is_empty(), "another voice is not an answer");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn yyyymmdd_conversion_handles_leap_days_and_year_boundaries() {
        assert_eq!(unix_secs_to_yyyymmdd(0), 19700101);
        assert_eq!(unix_secs_to_yyyymmdd(1_709_164_800), 20240229);
        assert_eq!(unix_secs_to_yyyymmdd(1_797_863_405), 20261221);
    }
}
