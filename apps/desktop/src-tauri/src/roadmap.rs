//! Desktop roadmap capabilities wired directly onto the shared Wave 1 Rust crates.
//!
//! Covers:
//! - Deterministic Tone Profiles (`ramble_text::tone`) + per-app overrides
//! - Adaptive Whisper Mode quiet gain lift with loud-room safety ceiling & soft limiter
//! - Ghost Mode zero-trace RAM-only policy (`ramble_core::ghost`)
//! - Pause/resume & recoverable draft tracking (`ramble_core::pause`)
//! - Local Hybrid Recall ("Ask My Rambles") with `[mm:ss]` citations (`ramble_recall`)
//! - Strictly numeric telemetry & Bauspiel SVG cards (`ramble_history::stats`)
//! - Markdown / Obsidian Vault auto-drop (`ramble_history::markdown_vault`)
//! - Timestamped Moment Flags (`ramble_history::flags`)
//! - Rolling Ramble 45-minute continuation (`ramble_history::rolling`)
//! - Zero-Cloud Continuity `.ramblepack` export/import (`ramble_history::continuity`)
//! - Two-Layer deterministic 0-ms "Shape It" structural recipes
//!
//! Privacy & network invariants:
//! - Zero network APIs anywhere in this module.
//! - Never logs dictated text, words, keystrokes, queries, or file names.

use crate::meetings::format::MeetingChannel;
use crate::meetings::store::MeetingStore;
use crate::preferences::{Preferences, ToneProfileChoice, VaultExportMode};
use ramble_core::ghost::{
    GhostModeConfig, GhostModePolicy, GhostSessionBuffer, PersistenceDecision,
    PersistencePreferences,
};
use ramble_core::pause::{KeyHandlingOutcome, KeyInput, RamblePauseTracker, RecoverableDraft};
use ramble_history::continuity::{
    BundleTakeFlags, ContinuityBundle, ContinuityPayload, VoiceLockBundleMetadata, WordBookItem,
};
use ramble_history::flags::{sorted_flags, MomentFlag};
use ramble_history::markdown_vault::{
    resolve_vault_dir, VaultExporter, VaultMode, VaultTakeMetadata,
};
use ramble_history::rolling::{RollingError, RollingRamble, RollingSegment};
use ramble_history::stats::RambleStats;
use ramble_history::{HistoryEntry, HistoryStore, ReferenceDate};
use ramble_recall::{
    DocumentKind, RecallDocument, RecallIndex, RecallQuery, RecallResponse, WordSpan,
};
use ramble_text::dictionary::DictionaryReplacement;
use ramble_text::tone::ToneProfile;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const STATS_FILE: &str = "stats.json";
const FLAGS_FILE: &str = "moment-flags.json";
const ROLLING_FILE: &str = "rolling-rambles.json";

/// Two-layer "Shape It" recipe identifier.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ShapeRecipe {
    Bullets,
    #[serde(alias = "actionItems", alias = "tasks")]
    ActionItems,
    Spec,
    Email,
    Shorten,
    Post,
}

impl ShapeRecipe {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "bullets" | "bullet" | "list" => Ok(ShapeRecipe::Bullets),
            "action_items" | "actionitems" | "action-items" | "tasks" | "todo" => {
                Ok(ShapeRecipe::ActionItems)
            }
            "spec" | "specification" | "brief" => Ok(ShapeRecipe::Spec),
            "email" | "mail" => Ok(ShapeRecipe::Email),
            "shorten" | "short" | "concise" => Ok(ShapeRecipe::Shorten),
            "post" => Ok(ShapeRecipe::Post),
            other => Err(format!("unknown recipe '{other}'")),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            ShapeRecipe::Bullets => "bullets",
            ShapeRecipe::ActionItems => "action_items",
            ShapeRecipe::Spec => "spec",
            ShapeRecipe::Email => "email",
            ShapeRecipe::Shorten => "shorten",
            ShapeRecipe::Post => "post",
        }
    }
}

/// Strictly two-layer shaped output preserving untouched `original`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShapedTake {
    pub original: String,
    pub shaped: String,
    pub recipe: String,
}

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

/// Summary returned after exporting a `.ramblepack` bundle.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContinuityExportResult {
    pub path: String,
    pub takes_count: usize,
    pub flags_count: usize,
    pub wordbook_count: usize,
    pub payload_sha256: String,
}

/// Summary returned after importing and merging a `.ramblepack` bundle.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContinuityImportResult {
    pub added_takes: usize,
    pub added_wordbook: usize,
    pub added_flags: usize,
    pub total_takes: usize,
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

/// Evaluate Ghost Mode zero-trace persistence permissions from desktop preferences.
pub fn ghost_persistence_decision(prefs: &Preferences) -> PersistenceDecision {
    let policy = GhostModePolicy::new(GhostModeConfig {
        enabled: prefs.ghost_mode,
        ephemeral_clipboard: prefs.ghost_mode,
    });
    let has_vault = prefs
        .vault_dir
        .as_deref()
        .is_some_and(|dir| !dir.trim().is_empty());
    let persistence_prefs = PersistencePreferences {
        save_history: !prefs.keep_dictations.is_never(),
        save_audio: !prefs.keep_dictations.is_never(),
        export_markdown_vault: has_vault,
        index_for_recall: !prefs.keep_dictations.is_never(),
        record_numeric_stats: true,
        save_recovery_draft: !prefs.keep_dictations.is_never(),
    };
    policy.evaluate(persistence_prefs)
}

fn rolling_window_secs(prefs: &Preferences) -> f64 {
    f64::from(prefs.rolling_window_minutes.max(1)) * 60.0
}

/// Deterministic 0-ms local Two-Layer "Shape It" structural shaper.
///
/// Mirrors `DeterministicRecipeShaper` from `ShapeItRecipes.swift`, preserving
/// `original` strictly untouched alongside the `shaped` view.
pub fn shape_ramble(text: &str, recipe: ShapeRecipe) -> ShapedTake {
    let original = text.to_string();
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return ShapedTake {
            original,
            shaped: String::new(),
            recipe: recipe.as_str().to_string(),
        };
    }

    let shaped = match recipe {
        ShapeRecipe::Bullets => format_bullets(trimmed),
        ShapeRecipe::ActionItems => format_action_items(trimmed),
        ShapeRecipe::Spec => format_spec(trimmed),
        ShapeRecipe::Email => format_email(trimmed),
        ShapeRecipe::Shorten => format_shorten(trimmed),
        ShapeRecipe::Post => format_post(trimmed),
    };
    ShapedTake {
        original,
        shaped,
        recipe: recipe.as_str().to_string(),
    }
}

const LEADING_CONNECTORS: &[&str] = &[
    "and then ",
    "also ",
    "then ",
    "first, ",
    "second, ",
    "third, ",
    "finally, ",
    "next, ",
    "plus ",
    "и потом ",
    "также ",
    "ещё ",
    "еще ",
    "во-первых, ",
    "во-вторых, ",
    "в-третьих, ",
    "потом ",
];

const ACTION_CUES: &[&str] = &[
    "need to",
    "should",
    "must",
    "will ",
    "let's",
    "todo",
    "to-do",
    "follow up",
    "send ",
    "fix ",
    "check ",
    "ship ",
    "call ",
    "email ",
    "schedule ",
    "review ",
    "update ",
    "create ",
    "build ",
    "deploy ",
    "merge ",
    "test ",
    "prepare ",
    "please ",
    "verify ",
    "нужно",
    "надо",
    "сделать",
    "отправить",
    "проверить",
    "написать",
    "позвонить",
    "обновить",
    "исправить",
    "добавить",
    "согласовать",
    "купить",
    "забрать",
];

fn split_sentences(text: &str) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    let mut sentences = Vec::new();
    let mut current = String::new();
    for (idx, &ch) in chars.iter().enumerate() {
        if ch == '\n' {
            let piece = current.trim();
            if !piece.is_empty() {
                sentences.push(piece.to_string());
            }
            current.clear();
            continue;
        }
        current.push(ch);
        if matches!(ch, '.' | '!' | '?') {
            let is_boundary = idx + 1 == chars.len() || chars[idx + 1].is_whitespace();
            if is_boundary {
                let piece = current.trim();
                if !piece.is_empty() {
                    sentences.push(piece.to_string());
                }
                current.clear();
            }
        }
    }
    let remainder = current.trim();
    if !remainder.is_empty() {
        sentences.push(remainder.to_string());
    }
    sentences
}

fn extract_clauses(text: &str) -> Vec<String> {
    let sentences = split_sentences(text);
    if sentences.len() >= 2 {
        return sentences;
    }
    let parts: Vec<String> = text
        .split([',', ';'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect();
    if parts.len() >= 2 {
        parts
    } else {
        sentences
    }
}

fn strip_leading_connector(text: &str) -> String {
    let lower = text.to_lowercase();
    for connector in LEADING_CONNECTORS {
        if lower.starts_with(connector) {
            let skip = connector.chars().count();
            let rest: String = text.chars().skip(skip).collect();
            let trimmed = rest.trim();
            if !trimmed.is_empty() {
                return trimmed.to_string();
            }
        }
    }
    text.to_string()
}

fn capitalize_first(text: &str) -> String {
    let mut chars = text.chars();
    let Some(first) = chars.next() else {
        return String::new();
    };
    let mut out = first.to_uppercase().to_string();
    out.push_str(chars.as_str());
    out
}

fn is_predominantly_cyrillic(text: &str) -> bool {
    let mut cyrillic = 0usize;
    let mut latin = 0usize;
    for ch in text.chars() {
        let code = ch as u32;
        if (0x0400..=0x04FF).contains(&code) {
            cyrillic += 1;
        } else if ch.is_ascii_alphabetic() {
            latin += 1;
        }
    }
    cyrillic > latin
}

fn is_action_sentence(sentence: &str) -> bool {
    let lower = sentence.to_lowercase();
    ACTION_CUES.iter().any(|cue| lower.contains(cue))
}

fn format_bullets(text: &str) -> String {
    extract_clauses(text)
        .into_iter()
        .map(|item| format!("- {}", capitalize_first(&strip_leading_connector(&item))))
        .collect::<Vec<_>>()
        .join("\n")
}

fn format_action_items(text: &str) -> String {
    let sentences = split_sentences(text);
    let matched: Vec<String> = sentences
        .into_iter()
        .filter(|s| is_action_sentence(s))
        .collect();
    let source = if matched.is_empty() {
        extract_clauses(text)
    } else {
        matched
    };
    source
        .into_iter()
        .map(|item| {
            format!(
                "- [ ] {}",
                capitalize_first(&strip_leading_connector(&item))
            )
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn format_spec(text: &str) -> String {
    let sentences = split_sentences(text);
    let Some(summary) = sentences.first() else {
        return text.to_string();
    };
    let remaining = &sentences[1..];
    let mut actions = Vec::new();
    let mut key_points = Vec::new();
    for s in remaining {
        if is_action_sentence(s) {
            actions.push(s.clone());
        } else {
            key_points.push(s.clone());
        }
    }
    let mut sections = vec!["# Summary".to_string(), String::new(), summary.clone()];
    if !key_points.is_empty() {
        sections.push(String::new());
        sections.push("## Key Points".to_string());
        sections.push(String::new());
        for point in &key_points {
            sections.push(format!(
                "- {}",
                capitalize_first(&strip_leading_connector(point))
            ));
        }
    }
    if !actions.is_empty() {
        sections.push(String::new());
        sections.push("## Next Steps".to_string());
        sections.push(String::new());
        for action in &actions {
            sections.push(format!(
                "- [ ] {}",
                capitalize_first(&strip_leading_connector(action))
            ));
        }
    } else if key_points.is_empty() {
        sections.push(String::new());
        sections.push("## Key Points".to_string());
        sections.push(String::new());
        sections.push(format!("- {summary}"));
    }
    sections.join("\n")
}

fn format_email(text: &str) -> String {
    let russian = is_predominantly_cyrillic(text);
    let lower = text.to_lowercase();
    let has_greeting = ["hi", "hello", "dear ", "привет", "здравствуй", "добрый "]
        .iter()
        .any(|g| lower.starts_with(g));
    let has_signoff = ["best,", "thanks,", "regards,", "спасибо,", "с уважением"]
        .iter()
        .any(|s| lower.contains(s));

    let sentences = split_sentences(text);
    let body = if sentences.len() >= 4 {
        let split_at = sentences.len() / 2;
        format!(
            "{}\n\n{}",
            sentences[..split_at].join(" "),
            sentences[split_at..].join(" ")
        )
    } else {
        text.to_string()
    };

    let mut parts = Vec::new();
    if !has_greeting {
        parts.push(if russian { "Привет," } else { "Hi," }.to_string());
    }
    parts.push(body);
    if !has_signoff {
        parts.push(if russian { "Спасибо," } else { "Best," }.to_string());
    }
    parts.join("\n\n")
}

fn format_shorten(text: &str) -> String {
    let sentences = split_sentences(text);
    if sentences.len() <= 1 {
        return text.to_string();
    }
    if sentences.len() == 2 {
        return sentences[0].clone();
    }
    let target_count = sentences.len().div_ceil(2).max(1);
    let mut picked = BTreeSet::new();
    picked.insert(0usize);
    let mut scored: Vec<(usize, usize)> = sentences
        .iter()
        .enumerate()
        .skip(1)
        .map(|(idx, s)| {
            let mut score = 0usize;
            if is_action_sentence(s) {
                score += 3;
            }
            if s.chars().any(|c| c.is_ascii_digit()) {
                score += 2;
            }
            if idx + 1 == sentences.len() {
                score += 1;
            }
            (idx, score)
        })
        .collect();
    scored.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    for (idx, _) in scored {
        if picked.len() >= target_count {
            break;
        }
        picked.insert(idx);
    }
    picked
        .into_iter()
        .map(|idx| sentences[idx].as_str())
        .collect::<Vec<_>>()
        .join(" ")
}

fn format_post(text: &str) -> String {
    let sentences = split_sentences(text);
    if sentences.len() <= 1 {
        return text.to_string();
    }
    let mut paragraphs = vec![sentences[0].clone()];
    let mut current = Vec::new();
    for sentence in sentences.into_iter().skip(1) {
        current.push(sentence);
        if current.len() >= 2 {
            paragraphs.push(current.join(" "));
            current.clear();
        }
    }
    if !current.is_empty() {
        paragraphs.push(current.join(" "));
    }
    paragraphs.join("\n\n")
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

/// Why a note did not reach the Markdown vault.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VaultError {
    /// The folder is not a whole path, so there is no telling where it is.
    NotWholePath,
    /// The system refused, in its own words.
    Io(String),
}

impl std::fmt::Display for VaultError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            VaultError::NotWholePath => f.write_str("the vault folder is not a full path"),
            VaultError::Io(error) => f.write_str(error),
        }
    }
}

fn vault_directory(typed: &str) -> Result<PathBuf, VaultError> {
    let home = crate::dictation::home_directory();
    resolve_vault_dir(typed, home.as_deref()).ok_or(VaultError::NotWholePath)
}

/// The folder a person typed, made if it is not there yet and proven to take
/// a file, so Save never says yes to a folder no note can reach.
pub fn usable_vault_directory(typed: &str) -> Result<PathBuf, VaultError> {
    let directory = vault_directory(typed)?;
    let probe = directory.join(format!(".{}", next_id("openramble-check")));
    std::fs::create_dir_all(&directory)
        .and_then(|()| std::fs::write(&probe, b""))
        .and_then(|()| std::fs::remove_file(&probe))
        .map_err(|error| VaultError::Io(error.to_string()))?;
    Ok(directory)
}

/// How far the person's clock was from UTC at that moment, summer time
/// included. Zero where the system cannot say.
fn utc_offset_secs(unix_secs: i64) -> i32 {
    time::OffsetDateTime::from_unix_timestamp(unix_secs)
        .ok()
        .and_then(|at| time::UtcOffset::local_offset_at(at).ok())
        .map_or(0, time::UtcOffset::whole_seconds)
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

/// Stateful desktop roadmap service coordinating Wave 1 stores cleanly.
pub struct RoadmapService {
    root: PathBuf,
    stats: Mutex<RambleStats>,
    flags: Mutex<BTreeMap<String, Vec<MomentFlag>>>,
    pending_flags: Mutex<Vec<MomentFlag>>,
    rolling: Mutex<BTreeMap<String, RollingRamble>>,
    ghost_buffer: Mutex<GhostSessionBuffer>,
    pause_tracker: Mutex<Option<RamblePauseTracker>>,
    vault_problem: Mutex<Option<VaultError>>,
}

impl RoadmapService {
    pub fn open(support_root: &Path) -> Self {
        let stats = read_json_or_default(&support_root.join(STATS_FILE));
        let flags = read_json_or_default(&support_root.join(FLAGS_FILE));
        let rolling = read_json_or_default(&support_root.join(ROLLING_FILE));
        Self {
            root: support_root.to_path_buf(),
            stats: Mutex::new(stats),
            flags: Mutex::new(flags),
            pending_flags: Mutex::new(Vec::new()),
            rolling: Mutex::new(rolling),
            ghost_buffer: Mutex::new(GhostSessionBuffer::new()),
            pause_tracker: Mutex::new(None),
            vault_problem: Mutex::new(None),
        }
    }

    /// Record strictly numeric take counters (zero words, zero filenames).
    /// Completely bypassed when Ghost Mode is active (returns `Ok(false)`).
    pub fn record_take_stats(
        &self,
        prefs: &Preferences,
        word_count: u64,
        speaking_seconds: f64,
        noisy_rescue: bool,
        voice_lock_rescue: bool,
    ) -> std::io::Result<bool> {
        let decision = ghost_persistence_decision(prefs);
        if !decision.update_word_stats {
            return Ok(false);
        }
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
        atomic_write_json(&self.root.join(STATS_FILE), &*guard)?;
        Ok(true)
    }

    pub fn stats_summary(&self) -> StatsSummary {
        let guard = self
            .stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        StatsSummary::from(&*guard)
    }

    pub fn export_bauspiel_svg(&self, width: u32, height: u32) -> String {
        let guard = self
            .stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard.render_bauspiel_svg(width, height)
    }

    /// Add a timestamped Moment Flag.
    ///
    /// When `entry_id` is `Some`, attaches and persists it to that entry (unless
    /// Ghost Mode is active, in which case zero bytes are written to disk).
    /// When `entry_id` is `None`, buffers in memory for the current live take.
    pub fn add_moment_flag(
        &self,
        prefs: &Preferences,
        entry_id: Option<&str>,
        offset_ms: u64,
        label: Option<String>,
    ) -> std::io::Result<MomentFlag> {
        let flag = MomentFlag::new(next_id("flag"), offset_ms, label, now_unix_ms());
        let decision = ghost_persistence_decision(prefs);
        if !decision.write_history {
            return Ok(flag);
        }
        if let Some(id) = entry_id.map(str::trim).filter(|s| !s.is_empty()) {
            let mut guard = self
                .flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let list = guard.entry(id.to_string()).or_default();
            list.push(flag.clone());
            *list = sorted_flags(list);
            atomic_write_json(&self.root.join(FLAGS_FILE), &*guard)?;
        } else {
            let mut pending = self
                .pending_flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            pending.push(flag.clone());
        }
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

    pub fn clear_pending_flags(&self) {
        self.pending_flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clear();
    }

    /// Drain pending live-session Moment Flags and attach them to `entry_id`.
    pub fn attach_pending_flags(
        &self,
        prefs: &Preferences,
        entry_id: &str,
    ) -> std::io::Result<Vec<MomentFlag>> {
        let drained: Vec<MomentFlag> = {
            let mut pending = self
                .pending_flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            std::mem::take(&mut *pending)
        };
        if drained.is_empty() || !ghost_persistence_decision(prefs).write_history {
            return Ok(Vec::new());
        }
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let list = guard.entry(entry_id.to_string()).or_default();
        list.extend(drained);
        let ordered = sorted_flags(list);
        *list = ordered.clone();
        atomic_write_json(&self.root.join(FLAGS_FILE), &*guard)?;
        Ok(ordered)
    }

    /// Forget what is kept beside deleted takes: the flags of the takes `gone`,
    /// and the parts of every continued take no longer in `history`. The parts
    /// hold its words, so they must not outlive it.
    pub fn forget_deleted(&self, history: &HistoryStore, gone: &[String]) -> std::io::Result<()> {
        let kept: std::collections::BTreeSet<String> =
            history.load().into_iter().map(|row| row.id).collect();
        {
            let mut guard = self
                .rolling
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let before = guard.len();
            guard.retain(|id, _| kept.contains(id));
            if guard.len() != before {
                atomic_write_json(&self.root.join(ROLLING_FILE), &*guard)?;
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

    /// Until when a dictation can be continued. The window counts from its
    /// last part, while its row keeps the date of the first.
    pub fn continue_until(&self, prefs: &Preferences, entry: &HistoryEntry) -> ReferenceDate {
        let last = self
            .rolling
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(&entry.id)
            .map_or(entry.date, |ramble| ramble.last_updated_at);
        ReferenceDate(last.0 + rolling_window_secs(prefs))
    }

    /// Append a new immutable clip segment to an existing history entry within
    /// the configured Rolling Ramble continuation window (default 45 minutes).
    pub fn continue_rolling_ramble(
        &self,
        prefs: &Preferences,
        history: &HistoryStore,
        entry_id: &str,
        segment_text: &str,
        duration_secs: f64,
        now: ReferenceDate,
    ) -> Result<RollingRamble, ContinueError> {
        let decision = ghost_persistence_decision(prefs);
        if !decision.write_history {
            return Err(ContinueError::Failed(
                "Ghost Mode is active; rolling continuation does not write to disk.".into(),
            ));
        }
        let trimmed = segment_text.trim();
        if trimmed.is_empty() {
            return Err(ContinueError::Failed("Continuation text is empty.".into()));
        }
        let entries = history.load();
        let entry = entries
            .into_iter()
            .find(|row| row.id == entry_id)
            .ok_or_else(|| "History entry not found.".to_string())?;

        let window_secs = rolling_window_secs(prefs);
        let existing_flags = self.get_moment_flags(&entry.id);
        let pending_flags_preview: Vec<MomentFlag> = {
            let pending = self
                .pending_flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            pending.clone()
        };

        // Validate window & build the updated ramble in memory BEFORE touching
        // disk, history, pending flags, or existing audio.
        let mut candidate = {
            let guard = self
                .rolling
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard.get(&entry.id).cloned().unwrap_or_else(|| {
                let first = RollingSegment {
                    segment_id: format!("{}-seg-0", entry.id),
                    recorded_at: entry.date,
                    duration_secs: 0.0,
                    text: entry.text.clone(),
                    audio_file_name: entry.audio_file_name.clone(),
                    flags: existing_flags.clone(),
                };
                RollingRamble::start(entry.id.clone(), first)
            })
        };
        let next_seg = RollingSegment {
            segment_id: next_id("seg"),
            recorded_at: now,
            duration_secs: if duration_secs.is_finite() && duration_secs >= 0.0 {
                duration_secs
            } else {
                0.0
            },
            text: trimmed.to_string(),
            audio_file_name: None,
            flags: pending_flags_preview,
        };
        candidate
            .append_segment(next_seg, window_secs)
            .map_err(|err| match err {
                RollingError::WindowExpired => ContinueError::TooLate,
                other => ContinueError::Failed(other.to_string()),
            })?;

        // Copy preserved audio first; fail cleanly without touching the
        // original entry or audio if the copy fails.
        let preserved_audio: Option<PathBuf> = if let Some(src) = history.audio_path(&entry) {
            let tmp = std::env::temp_dir().join(format!("openramble-roll-{}.wav", next_id("a")));
            if let Err(err) = std::fs::copy(&src, &tmp) {
                let _ = std::fs::remove_file(&tmp);
                return Err(format!("Failed to preserve take audio: {err}").into());
            }
            Some(tmp)
        } else {
            None
        };

        // Write the updated entry under a fresh ID FIRST so any I/O error
        // leaves the original HistoryStore row and its audio untouched, and
        // ONLY THEN delete the superseded entry.
        let merged = candidate.merged_transcript();
        let updated_id = next_id("roll");
        let record_result = history.record_marked(
            &merged,
            preserved_audio.as_deref(),
            ramble_history::KEEP_ALL,
            entry.date,
            updated_id.clone(),
            entry.voice_lock_suppressed,
        );
        if let Some(tmp) = preserved_audio {
            let _ = std::fs::remove_file(tmp);
        }
        record_result.map_err(|err| err.to_string())?;

        // New entry + audio are durably stored; safely remove superseded row.
        let _ = history.delete(&entry.id);

        // Migrate flags (and drain pending flags) onto the committed entry ID.
        let drained_pending = {
            let mut pending = self
                .pending_flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            std::mem::take(&mut *pending)
        };
        {
            let mut flags_guard = self
                .flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let mut combined = flags_guard.remove(&entry.id).unwrap_or_default();
            combined.extend(drained_pending);
            if !combined.is_empty() {
                flags_guard.insert(updated_id.clone(), sorted_flags(&combined));
            }
            let _ = atomic_write_json(&self.root.join(FLAGS_FILE), &*flags_guard);
        }

        // Persist updated rolling metadata keyed by the committed entry ID.
        candidate.ramble_id = updated_id.clone();
        {
            let mut guard = self
                .rolling
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard.remove(&entry.id);
            guard.insert(updated_id, candidate.clone());
            atomic_write_json(&self.root.join(ROLLING_FILE), &*guard)
                .map_err(|err| err.to_string())?;
        }

        Ok(candidate)
    }

    /// Export a finished take or meeting into the configured local Markdown /
    /// Obsidian vault. Automatically bypassed when Ghost Mode is enabled.
    ///
    /// A failure is also remembered, because most notes are exported with no
    /// window open to say it in, until a note lands or the folder is set again.
    pub fn export_markdown_vault_entry(
        &self,
        prefs: &Preferences,
        meta: &VaultTakeMetadata,
        transcript: &str,
        vault_dir_override: Option<&Path>,
        vault_mode_override: Option<VaultExportMode>,
    ) -> Result<Option<PathBuf>, VaultError> {
        let decision = ghost_persistence_decision(prefs);
        if !decision.allows_disk_write(1) {
            return Ok(None);
        }
        let folder = vault_dir_override
            .map(|dir| dir.to_string_lossy().into_owned())
            .or_else(|| prefs.vault_dir.clone())
            .filter(|dir| !dir.trim().is_empty());
        let Some(folder) = folder else {
            return Ok(None);
        };
        let mode: VaultMode = vault_mode_override.unwrap_or(prefs.vault_mode).into();
        let exported = vault_directory(&folder).and_then(|directory| {
            VaultExporter::new(directory, mode)
                .with_utc_offset_secs(utc_offset_secs(meta.timestamp_unix_secs))
                .export(meta, transcript)
                .map_err(|error| VaultError::Io(error.to_string()))
        });
        self.set_vault_problem(exported.as_ref().err().cloned());
        exported.map(Some)
    }

    /// Why the last note did not reach the vault, if it did not.
    pub fn vault_problem(&self) -> Option<VaultError> {
        self.vault_problem
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    pub fn set_vault_problem(&self, problem: Option<VaultError>) {
        *self
            .vault_problem
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = problem;
    }

    /// Query local history takes and meeting transcripts via `ramble_recall`
    /// returning a synthesized answer and clickable `[mm:ss]` citations.
    pub fn ask_rambles(
        &self,
        history: &HistoryStore,
        meetings: Option<&MeetingStore>,
        query: &str,
        limit: usize,
    ) -> RecallResponse {
        let mut index = RecallIndex::new();

        for entry in history.load() {
            if entry.voice_lock_suppressed || entry.text.trim().is_empty() {
                continue;
            }
            let created_at_ms = entry
                .date
                .to_system_time()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            let title = entry
                .text
                .split_whitespace()
                .take(8)
                .collect::<Vec<_>>()
                .join(" ");
            let flags = self.get_moment_flags(&entry.id);
            let tags: Vec<String> = flags.into_iter().filter_map(|f| f.label).collect();
            let words = approximate_word_spans(&entry.text, 0);
            index.upsert(RecallDocument {
                id: entry.id,
                title,
                kind: DocumentKind::Ramble,
                created_at_ms,
                text: entry.text,
                words,
                speaker: None,
                tags,
            });
        }

        if let Some(meeting_store) = meetings {
            for meta in meeting_store.list() {
                let Some(tx) = meeting_store.transcript(&meta.id) else {
                    continue;
                };
                if tx.utterances.is_empty() {
                    continue;
                }
                let mut words = Vec::new();
                let mut full_text = Vec::new();
                for utt in &tx.utterances {
                    let trimmed = utt.text.trim();
                    if trimmed.is_empty() {
                        continue;
                    }
                    full_text.push(trimmed.to_string());
                    let start_ms = (utt.start.max(0.0) * 1_000.0).round() as u64;
                    let end_ms = (utt.end.max(utt.start).max(0.0) * 1_000.0).round() as u64;
                    let tokens: Vec<&str> = trimmed.split_whitespace().collect();
                    let span_ms = end_ms.saturating_sub(start_ms);
                    let count = tokens.len().max(1) as u64;
                    for (idx, tok) in tokens.into_iter().enumerate() {
                        let w0 = start_ms + (span_ms * idx as u64) / count;
                        let w1 = start_ms + (span_ms * (idx as u64 + 1)) / count;
                        words.push(WordSpan {
                            text: tok.to_string(),
                            t0_ms: w0,
                            t1_ms: w1.max(w0),
                        });
                    }
                }
                if full_text.is_empty() {
                    continue;
                }
                let speaker = tx.utterances.first().map(|u| match u.channel {
                    MeetingChannel::Microphone => "You".to_string(),
                    MeetingChannel::System => "Them".to_string(),
                });
                let title = meta
                    .title
                    .clone()
                    .unwrap_or_else(|| meta.started_at.clone());
                let created_at_ms = (meta.started_at_unix() * 1_000.0).round() as i64;
                index.upsert(RecallDocument {
                    id: meta.id,
                    title,
                    kind: DocumentKind::Meeting,
                    created_at_ms,
                    text: full_text.join(" "),
                    words,
                    speaker,
                    tags: vec!["meeting".to_string()],
                });
            }
        }

        index.search(&RecallQuery::new(query).with_limit(limit.clamp(1, 20)))
    }

    /// Seal and write a `.ramblepack` zero-cloud continuity bundle.
    pub fn export_continuity_pack(
        &self,
        path: &Path,
        history: &HistoryStore,
        personal_terms: &[DictionaryReplacement],
        voice_lock_meta: Option<VoiceLockBundleMetadata>,
    ) -> Result<ContinuityExportResult, String> {
        let takes: Vec<HistoryEntry> = history
            .load()
            .into_iter()
            .filter(|entry| !entry.voice_lock_suppressed)
            .collect();
        let moment_flags: Vec<BundleTakeFlags> = {
            let guard = self
                .flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard
                .iter()
                .filter(|(_, list)| !list.is_empty())
                .map(|(take_id, list)| BundleTakeFlags {
                    take_id: take_id.clone(),
                    flags: sorted_flags(list),
                })
                .collect()
        };
        let flags_count: usize = moment_flags.iter().map(|entry| entry.flags.len()).sum();
        let wordbook: Vec<WordBookItem> = personal_terms
            .iter()
            .map(|term| WordBookItem {
                id: term.id.clone(),
                spoken: term.spoken.clone(),
                written: term.written.clone(),
                inflects: term.inflects,
                no_acoustic_boost: term.no_acoustic_boost,
                allows_phonetic_matching: term.allows_phonetic_matching,
            })
            .collect();

        let payload = ContinuityPayload {
            exported_at_unix_secs: now_unix_secs(),
            source_device_label: Some(format!("OpenRamble Desktop ({})", std::env::consts::OS)),
            takes: takes.clone(),
            moment_flags,
            wordbook: wordbook.clone(),
            voice_lock: voice_lock_meta,
        };
        let bundle = ContinuityBundle::seal(payload).map_err(|err| err.to_string())?;
        bundle.write_to_path(path).map_err(|err| err.to_string())?;

        Ok(ContinuityExportResult {
            path: path.display().to_string(),
            takes_count: takes.len(),
            flags_count,
            wordbook_count: wordbook.len(),
            payload_sha256: bundle.payload_sha256,
        })
    }

    /// Read, verify (CRC-32 + SHA-256), and idempotently merge a `.ramblepack`
    /// bundle into desktop History, Moment Flags, and WordBook terms.
    pub fn import_continuity_pack(
        &self,
        path: &Path,
        history: &HistoryStore,
        existing_terms: &[DictionaryReplacement],
    ) -> Result<(ContinuityImportResult, Vec<(String, String)>), String> {
        let bundle = ContinuityBundle::read_from_path(path).map_err(|err| err.to_string())?;

        let mut existing_takes = history.load();
        let existing_take_ids: HashSet<String> =
            existing_takes.iter().map(|t| t.id.clone()).collect();

        let mut existing_wordbook: Vec<WordBookItem> = existing_terms
            .iter()
            .map(|term| WordBookItem {
                id: term.id.clone(),
                spoken: term.spoken.clone(),
                written: term.written.clone(),
                inflects: term.inflects,
                no_acoustic_boost: term.no_acoustic_boost,
                allows_phonetic_matching: term.allows_phonetic_matching,
            })
            .collect();

        let (added_takes, _) = bundle.merge_into(&mut existing_takes, &mut existing_wordbook);

        // Persist newly added takes via HistoryStore oldest-first so newest lands at index 0.
        let mut newly_added: Vec<HistoryEntry> = existing_takes
            .iter()
            .filter(|entry| !existing_take_ids.contains(&entry.id))
            .cloned()
            .collect();
        newly_added.sort_by(|a, b| a.date.0.total_cmp(&b.date.0));
        for entry in newly_added {
            history
                .record_marked(
                    &entry.text,
                    None,
                    ramble_history::KEEP_ALL,
                    entry.date,
                    entry.id,
                    entry.voice_lock_suppressed,
                )
                .map_err(|err| err.to_string())?;
        }

        // Merge moment flags deduplicated by flag id.
        let mut added_flags = 0usize;
        if !bundle.payload.moment_flags.is_empty() {
            let mut guard = self
                .flags
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            for item in &bundle.payload.moment_flags {
                let entry_flags = guard.entry(item.take_id.clone()).or_default();
                let mut seen: HashSet<String> = entry_flags.iter().map(|f| f.id.clone()).collect();
                for flag in &item.flags {
                    if seen.insert(flag.id.clone()) {
                        entry_flags.push(flag.clone());
                        added_flags += 1;
                    }
                }
                *entry_flags = sorted_flags(entry_flags);
            }
            if added_flags > 0 {
                atomic_write_json(&self.root.join(FLAGS_FILE), &*guard)
                    .map_err(|err| err.to_string())?;
            }
        }

        // Deduplicate merged WordBook pairs cleanly by (spoken, written).
        let mut seen_pairs = HashSet::new();
        let merged_pairs: Vec<(String, String)> = existing_wordbook
            .into_iter()
            .filter(|w| !w.spoken.trim().is_empty() && !w.written.trim().is_empty())
            .filter(|w| seen_pairs.insert((w.spoken.to_lowercase(), w.written.clone())))
            .map(|w| (w.spoken, w.written))
            .collect();
        // Counted by what a person would see: a word both computers already
        // have is not a new one, though its id differs on each.
        let known: HashSet<(String, String)> = existing_terms
            .iter()
            .map(|term| (term.spoken.to_lowercase(), term.written.clone()))
            .collect();
        let added_wordbook = merged_pairs
            .iter()
            .filter(|(spoken, written)| !known.contains(&(spoken.to_lowercase(), written.clone())))
            .count();

        Ok((
            ContinuityImportResult {
                added_takes,
                added_wordbook,
                added_flags,
                total_takes: existing_takes.len(),
            },
            merged_pairs,
        ))
    }

    /// Hold ephemeral audio & transcript strictly in RAM for Ghost Mode and
    /// immediately overwrite and zero the buffer. Returns `true` when wiped.
    pub fn ghost_buffer_capture_and_wipe(&self, samples: &[f32], text: &str) -> bool {
        let mut buf = self
            .ghost_buffer
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        buf.push_audio(samples);
        buf.set_transcript(text);
        buf.wipe();
        buf.is_wiped() && buf.audio_len() == 0 && buf.transcript().is_empty()
    }

    pub fn start_pause_session(&self, ramble_id: &str, at: Duration) {
        let mut tracker = RamblePauseTracker::new(ramble_id);
        tracker.start(at);
        *self
            .pause_tracker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(tracker);
    }

    pub fn handle_pause_key(
        &self,
        prefs: &Preferences,
        key: KeyInput,
        at: Duration,
    ) -> Option<KeyHandlingOutcome> {
        let mut slot = self
            .pause_tracker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let tracker = slot.as_mut()?;
        let outcome = tracker.handle_key(key, at);
        if matches!(outcome, KeyHandlingOutcome::AbortedWithDraft(_))
            && !ghost_persistence_decision(prefs).retain_draft_on_disk
        {
            *slot = None;
        }
        Some(outcome)
    }

    pub fn recoverable_draft(&self) -> Option<RecoverableDraft> {
        self.pause_tracker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .as_ref()
            .and_then(|tracker| tracker.recoverable_draft().cloned())
    }
}

fn approximate_word_spans(text: &str, start_ms: u64) -> Vec<WordSpan> {
    const STEP_MS: u64 = 320;
    text.split_whitespace()
        .enumerate()
        .map(|(i, token)| {
            let t0 = start_ms + (i as u64) * STEP_MS;
            WordSpan {
                text: token.to_string(),
                t0_ms: t0,
                t1_ms: t0 + STEP_MS - 20,
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::meetings::format::{
        new_uuid_v4, system_time_from_unix_secs, MeetingChannel, MeetingRecordingMetadata,
        MeetingTranscript, MeetingUtterance, SystemAudioSummary,
    };
    use crate::preferences::Retention;
    use ramble_text::dictionary::DictionaryReplacement;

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
    fn ask_rambles_returns_exact_mm_ss_citations_across_history_and_meetings() {
        let root = temp_root("recall");
        let service = RoadmapService::open(&root);
        let history = HistoryStore::new(root.join("History"));
        let meetings = MeetingStore::new(root.join("Recordings"));

        history
            .record(
                "We should finalize the offline desktop release checklist by Thursday.",
                None,
                ramble_history::KEEP_ALL,
                ReferenceDate(800_000_000.0),
                "take-checklist".into(),
            )
            .unwrap();

        let meeting_id = new_uuid_v4();
        let mut meta = MeetingRecordingMetadata::new(
            meeting_id.clone(),
            system_time_from_unix_secs(1_797_863_405),
            SystemAudioSummary {
                was_requested: true,
                ..Default::default()
            },
        );
        meta.title = Some("Architecture Review".into());
        meetings.write_metadata(&meta, false).unwrap();

        let mut tx = MeetingTranscript::default();
        tx.utterances.push(MeetingUtterance::new(
            MeetingChannel::Microphone,
            12.0,
            18.0,
            "Welcome everyone to the architecture sync.",
            false,
        ));
        tx.utterances.push(MeetingUtterance::new(
            MeetingChannel::System,
            85.0,
            92.0,
            "We agreed to ship zero-cloud continuity bundles using SHA-256 verification.",
            false,
        ));
        meetings.write_transcript(&meeting_id, &tx, false).unwrap();

        let response = service.ask_rambles(
            &history,
            Some(&meetings),
            "How do continuity bundles verify integrity?",
            5,
        );
        assert!(response.matched_documents >= 1);
        assert!(!response.citations.is_empty());
        let top = &response.citations[0];
        assert_eq!(top.document_id, meeting_id);
        assert_eq!(top.timestamp_label, "[01:25]");
        assert!(top.snippet.contains("SHA-256"));
        assert!(response.answer.contains("[01:25]"));

        let hist_response = service.ask_rambles(
            &history,
            Some(&meetings),
            "desktop release checklist Thursday",
            5,
        );
        assert!(!hist_response.citations.is_empty());
        assert_eq!(hist_response.citations[0].document_id, "take-checklist");

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn ghost_mode_guarantees_zero_bytes_written_to_history_vault_stats_flags_and_drafts() {
        let root = temp_root("ghost-zero");
        let service = RoadmapService::open(&root);
        let vault_dir = root.join("Vault");
        let prefs = Preferences {
            ghost_mode: true,
            vault_dir: Some(vault_dir.to_string_lossy().into_owned()),
            vault_mode: VaultExportMode::OneFilePerTake,
            ..Default::default()
        };

        let decision = ghost_persistence_decision(&prefs);
        assert!(decision.is_zero_trace());
        assert_eq!(decision.max_disk_bytes, Some(0));
        assert!(!decision.write_history);
        assert!(!decision.write_markdown_vault);
        assert!(!decision.update_word_stats);

        // Stats must not write to disk or increment counters when Ghost Mode is on.
        assert!(!service
            .record_take_stats(&prefs, 250, 60.0, true, false)
            .unwrap());
        assert_eq!(service.stats_summary().total_words, 0);
        assert!(!root.join("stats.json").exists());

        // Markdown Vault export must be completely bypassed in Ghost Mode.
        let meta = VaultTakeMetadata {
            id: "ghost-take".into(),
            timestamp_unix_secs: 1_797_863_405,
            duration_secs: 12.0,
            language: Some("en".into()),
            mode: "prose".into(),
            tags: vec![],
            flags: vec![],
            speaker_labels: vec![],
            audio_file_name: None,
        };
        let exported = service
            .export_markdown_vault_entry(&prefs, &meta, "Top secret ghost take.", None, None)
            .unwrap();
        assert!(exported.is_none());
        assert!(!vault_dir.exists());

        // Moment flags must not touch disk in Ghost Mode.
        let _ = service.add_moment_flag(&prefs, Some("ghost-take"), 5_000, Some("Secret".into()));
        assert!(!root.join("moment-flags.json").exists());

        // RAM buffer must wipe completely.
        assert!(service.ghost_buffer_capture_and_wipe(&[0.2, -0.3, 0.4], "ephemeral words"));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn markdown_vault_exports_one_file_per_take_and_appends_daily_voice_log() {
        let root = temp_root("vault");
        let service = RoadmapService::open(&root);
        let one_dir = root.join("OneFile");
        let daily_dir = root.join("DailyLog");

        let mut prefs = Preferences {
            ghost_mode: false,
            vault_dir: Some(one_dir.to_string_lossy().into_owned()),
            vault_mode: VaultExportMode::OneFilePerTake,
            ..Default::default()
        };

        let meta1 = VaultTakeMetadata {
            id: "take-1".into(),
            timestamp_unix_secs: 1_797_863_405,
            duration_secs: 24.5,
            language: Some("en".into()),
            mode: "prose".into(),
            tags: vec!["roadmap".into()],
            flags: vec![MomentFlag::new("f1", 9_000, Some("Launch date".into()), 1)],
            speaker_labels: vec![],
            audio_file_name: None,
        };
        let p1 = service
            .export_markdown_vault_entry(&prefs, &meta1, "Ship desktop parity cleanly.", None, None)
            .unwrap()
            .expect("exported file path");
        assert!(p1.exists());
        let md1 = std::fs::read_to_string(&p1).unwrap();
        assert!(md1.starts_with("---\n"));
        assert!(md1.contains("Ship desktop parity cleanly."));
        assert!(md1.contains("- [00:09] Launch date"));

        prefs.vault_dir = Some(daily_dir.to_string_lossy().into_owned());
        prefs.vault_mode = VaultExportMode::DailyVoiceLog;
        let meta2 = VaultTakeMetadata {
            id: "take-2".into(),
            timestamp_unix_secs: 1_797_863_525,
            duration_secs: 15.0,
            language: Some("en".into()),
            mode: "casual".into(),
            tags: vec![],
            flags: vec![],
            speaker_labels: vec![],
            audio_file_name: None,
        };
        let d1 = service
            .export_markdown_vault_entry(&prefs, &meta1, "First daily note.", None, None)
            .unwrap()
            .unwrap();
        let d2 = service
            .export_markdown_vault_entry(&prefs, &meta2, "Second daily note.", None, None)
            .unwrap()
            .unwrap();
        assert_eq!(d1, d2);
        let daily_md = std::fs::read_to_string(&d1).unwrap();
        assert!(daily_md.contains("First daily note."));
        assert!(daily_md.contains("Second daily note."));

        let _ = std::fs::remove_dir_all(&root);
    }

    /// An evening note belongs to that evening's day, not to Greenwich's.
    ///
    /// The clock is the process's own, so the check runs in a copy of this
    /// test with its own time zone: setting it here would change it under
    /// every other test.
    #[cfg(unix)]
    #[test]
    fn a_note_is_filed_under_the_persons_own_day() {
        const NAME: &str = "roadmap::tests::a_note_is_filed_under_the_persons_own_day";
        if std::env::var_os("OPENRAMBLE_TEST_CLOCK").is_none() {
            let copy = std::process::Command::new(std::env::current_exe().unwrap())
                .args(["--exact", NAME])
                .env("OPENRAMBLE_TEST_CLOCK", "1")
                .env("TZ", "America/New_York")
                .output()
                .unwrap();
            let said = String::from_utf8_lossy(&copy.stdout);
            assert!(copy.status.success() && said.contains("1 passed"), "{said}");
            return;
        }
        // A quarter past midnight UTC, in winter and in summer.
        assert_eq!(utc_offset_secs(1_797_898_500), -5 * 3_600);
        assert_eq!(utc_offset_secs(1_782_087_300), -4 * 3_600);

        let root = temp_root("vault-day");
        let service = RoadmapService::open(&root);
        let prefs = Preferences {
            vault_dir: Some(root.join("Vault").to_string_lossy().into_owned()),
            vault_mode: VaultExportMode::DailyVoiceLog,
            ..Default::default()
        };
        let note = service
            .export_markdown_vault_entry(&prefs, &plain_meta(1_797_898_500), "Hi.", None, None)
            .unwrap()
            .unwrap();
        assert_eq!(note.file_name().unwrap(), "2026-12-21.md");
        let _ = std::fs::remove_dir_all(&root);
    }

    fn plain_meta(timestamp_unix_secs: i64) -> VaultTakeMetadata {
        VaultTakeMetadata {
            id: "plain".into(),
            timestamp_unix_secs,
            duration_secs: 1.0,
            language: None,
            mode: "auto".into(),
            tags: vec![],
            flags: vec![],
            speaker_labels: vec![],
            audio_file_name: None,
        }
    }

    #[test]
    fn save_takes_only_a_vault_folder_a_note_can_reach() {
        let root = temp_root("vault-save");
        std::fs::create_dir_all(&root).unwrap();
        assert_eq!(
            usable_vault_directory("Notes"),
            Err(VaultError::NotWholePath)
        );

        // A folder that is not there yet is made, and nothing is left in it.
        let folder = root.join("New").join("Vault");
        let saved = usable_vault_directory(&format!(" {} ", folder.display())).unwrap();
        assert_eq!(saved, folder);
        assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 0);

        let file = root.join("a-file");
        std::fs::write(&file, b"not a folder").unwrap();
        assert!(matches!(
            usable_vault_directory(&file.to_string_lossy()),
            Err(VaultError::Io(_))
        ));
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Most notes are written with no window open, so a failure waits to be
    /// read until a note lands again.
    #[test]
    fn a_note_that_missed_the_vault_is_remembered_until_one_lands() {
        let root = temp_root("vault-problem");
        std::fs::create_dir_all(&root).unwrap();
        let service = RoadmapService::open(&root);
        let export = |folder: String| {
            let prefs = Preferences {
                vault_dir: Some(folder),
                ..Default::default()
            };
            service.export_markdown_vault_entry(&prefs, &plain_meta(0), "Hi.", None, None)
        };
        assert_eq!(service.vault_problem(), None);

        // A folder saved by a version that took anything.
        assert_eq!(export("Notes".into()), Err(VaultError::NotWholePath));
        assert_eq!(service.vault_problem(), Some(VaultError::NotWholePath));

        let file = root.join("a-file");
        std::fs::write(&file, b"not a folder").unwrap();
        assert!(export(file.to_string_lossy().into_owned()).is_err());
        assert!(matches!(service.vault_problem(), Some(VaultError::Io(_))));

        export(root.join("Vault").to_string_lossy().into_owned())
            .unwrap()
            .unwrap();
        assert_eq!(service.vault_problem(), None);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The pack is one the Swift apps wrote. See `ramble_history::orpk`.
    #[test]
    fn a_pack_from_a_mac_or_iphone_lands_in_history_and_words_once() {
        let root = temp_root("pack-swift");
        std::fs::create_dir_all(&root).unwrap();
        let service = RoadmapService::open(&root);
        let history = HistoryStore::new(root.join("History"));
        let pack = root.join("from-swift.ramblepack");
        std::fs::write(
            &pack,
            include_bytes!("../../../../core/ramble-history/tests/fixtures/from-swift.ramblepack"),
        )
        .unwrap();

        let (first, words) = service
            .import_continuity_pack(&pack, &history, &[])
            .unwrap();
        assert_eq!(
            (first.added_takes, first.added_flags, first.added_wordbook),
            (2, 2, 1)
        );
        assert_eq!(words, vec![("сентри".into(), "Sentry".into())]);
        let rows = history.load();
        assert_eq!(rows[0].text, "Bring the printed contract on Wednesday.");
        assert_eq!(service.get_moment_flags(&rows[0].id).len(), 2);

        // The dictionary gives its entries ids of its own when it saves them.
        let saved = [DictionaryReplacement::new("mine-1", "сентри", "Sentry")];
        let (again, _) = service
            .import_continuity_pack(&pack, &history, &saved)
            .unwrap();
        assert_eq!(
            (again.added_takes, again.added_flags, again.added_wordbook),
            (0, 0, 0)
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn stats_are_strictly_numeric_persist_and_render_deterministic_bauspiel_svg() {
        let root = temp_root("stats");
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();

        assert!(service
            .record_take_stats(&prefs, 159, 60.0, true, false)
            .unwrap());
        assert!(service
            .record_take_stats(&prefs, 106, 60.0, false, true)
            .unwrap());

        let summary = service.stats_summary();
        assert_eq!(summary.total_words, 265);
        assert_eq!(summary.total_takes, 2);
        assert!((summary.average_wpm - 132.5).abs() < 0.01);
        assert!((summary.speed_multiplier - 2.5).abs() < 0.01);
        assert!((summary.minutes_reclaimed - 3.0).abs() < 0.01);
        assert_eq!(summary.noisy_rescues, 1);
        assert_eq!(summary.voice_lock_rescues, 1);

        let svg1 = service.export_bauspiel_svg(640, 400);
        let svg2 = service.export_bauspiel_svg(640, 400);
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
    fn continuity_ramblepack_seals_exports_imports_deduplicates_and_rejects_tampering() {
        let src_root = temp_root("pack-src");
        let dst_root = temp_root("pack-dst");
        let src = RoadmapService::open(&src_root);
        let dst = RoadmapService::open(&dst_root);
        let src_hist = HistoryStore::new(src_root.join("History"));
        let dst_hist = HistoryStore::new(dst_root.join("History"));
        let prefs = Preferences::default();

        src_hist
            .record(
                "Zero cloud continuity transfer.",
                None,
                ramble_history::KEEP_ALL,
                ReferenceDate(800_000_000.0),
                "sync-1".into(),
            )
            .unwrap();
        src.add_moment_flag(&prefs, Some("sync-1"), 7_500, Some("Sync point".into()))
            .unwrap();
        let terms = vec![DictionaryReplacement::new("t1", "опенрамбл", "OpenRamble")];

        let pack_path = src_root.join("desktop-export.ramblepack");
        let exported = src
            .export_continuity_pack(&pack_path, &src_hist, &terms, None)
            .unwrap();
        assert_eq!(exported.takes_count, 1);
        assert_eq!(exported.flags_count, 1);
        assert_eq!(exported.wordbook_count, 1);
        assert_eq!(exported.payload_sha256.len(), 64);

        let (imported, merged_terms) = dst
            .import_continuity_pack(&pack_path, &dst_hist, &[])
            .unwrap();
        assert_eq!(imported.added_takes, 1);
        assert_eq!(imported.added_wordbook, 1);
        assert_eq!(imported.added_flags, 1);
        assert_eq!(dst_hist.load().len(), 1);
        assert_eq!(dst.get_moment_flags("sync-1").len(), 1);
        assert_eq!(
            merged_terms,
            vec![("опенрамбл".into(), "OpenRamble".into())]
        );

        // Re-importing the exact same bundle is idempotent.
        let (reimported, _) = dst
            .import_continuity_pack(&pack_path, &dst_hist, &terms)
            .unwrap();
        assert_eq!(reimported.added_takes, 0);
        assert_eq!(reimported.added_wordbook, 0);

        // Tampering with the file causes SHA-256 / CRC-32 rejection.
        let raw = std::fs::read_to_string(&pack_path).unwrap();
        let tampered = raw.replace("Zero cloud continuity transfer.", "Tampered text!");
        let bad_path = src_root.join("tampered.ramblepack");
        std::fs::write(&bad_path, tampered).unwrap();
        assert!(dst
            .import_continuity_pack(&bad_path, &dst_hist, &[])
            .is_err());

        let _ = std::fs::remove_dir_all(&src_root);
        let _ = std::fs::remove_dir_all(&dst_root);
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
    fn shape_it_recipes_transform_deterministically_while_preserving_untouched_original() {
        let original = "We finished the desktop recall bridge. Next, we need to verify Ghost Mode writes zero bytes. Also update the release notes before Friday.";

        let bullets = shape_ramble(original, ShapeRecipe::Bullets);
        assert_eq!(bullets.original, original);
        assert!(bullets.shaped.contains("- We finished"));
        assert!(bullets.shaped.lines().count() >= 3);

        let tasks = shape_ramble(original, ShapeRecipe::ActionItems);
        assert_eq!(tasks.original, original);
        assert!(tasks.shaped.contains("- [ ] "));

        let spec = shape_ramble(original, ShapeRecipe::Spec);
        assert_eq!(spec.original, original);
        assert!(spec.shaped.contains("# Summary"));
        assert!(spec.shaped.contains("## Next Steps"));

        let email = shape_ramble(original, ShapeRecipe::Email);
        assert_eq!(email.original, original);
        assert!(email.shaped.starts_with("Hi,"));
        assert!(email.shaped.ends_with("Best,"));

        let ru_email = shape_ramble(
            "Мы закончили сборку. Нужно проверить тесты завтра.",
            ShapeRecipe::Email,
        );
        assert!(ru_email.shaped.starts_with("Привет,"));
        assert!(ru_email.shaped.ends_with("Спасибо,"));

        let short = shape_ramble(original, ShapeRecipe::Shorten);
        assert_eq!(short.original, original);
        assert!(short.shaped.len() < original.len());

        let post = shape_ramble(original, ShapeRecipe::Post);
        assert_eq!(post.original, original);
        assert!(post.shaped.contains("\n\n"));

        assert_eq!(
            ShapeRecipe::parse("action_items").unwrap(),
            ShapeRecipe::ActionItems
        );
        assert_eq!(
            ShapeRecipe::parse("tasks").unwrap(),
            ShapeRecipe::ActionItems
        );
    }

    #[test]
    fn rolling_ramble_appends_within_window_and_rejects_expired_continuation() {
        let root = temp_root("rolling");
        let service = RoadmapService::open(&root);
        let history = HistoryStore::new(root.join("History"));
        let prefs = Preferences {
            rolling_window_minutes: 45,
            ..Default::default()
        };

        history
            .record(
                "First segment about desktop roadmap.",
                None,
                ramble_history::KEEP_ALL,
                ReferenceDate(10_000.0),
                "roll-1".into(),
            )
            .unwrap();

        let continued = service
            .continue_rolling_ramble(
                &prefs,
                &history,
                "roll-1",
                "Second segment twenty minutes later.",
                18.0,
                ReferenceDate(10_000.0 + 20.0 * 60.0),
            )
            .unwrap();
        assert_eq!(continued.segments().len(), 2);
        assert_eq!(
            continued.merged_transcript(),
            "First segment about desktop roadmap.\n\nSecond segment twenty minutes later."
        );
        // History entry updated with merged transcript.
        let rows = history.load();
        assert_eq!(rows.len(), 1);
        assert!(rows[0]
            .text
            .contains("Second segment twenty minutes later."));
        // The row keeps its first date; the window counts from the last part.
        assert_eq!(rows[0].date, ReferenceDate(10_000.0));
        assert_eq!(
            service.continue_until(&prefs, &rows[0]),
            ReferenceDate(10_000.0 + 65.0 * 60.0)
        );

        // Beyond the 45-minute window is cleanly rejected.
        let expired = service.continue_rolling_ramble(
            &prefs,
            &history,
            &continued.ramble_id,
            "Too late segment.",
            5.0,
            ReferenceDate(10_000.0 + 20.0 * 60.0 + 46.0 * 60.0),
        );
        assert_eq!(expired, Err(ContinueError::TooLate));

        // Deleting the take leaves none of its words or flags behind.
        service
            .add_moment_flag(
                &prefs,
                Some(&continued.ramble_id),
                1_000,
                Some("Idea".into()),
            )
            .unwrap();
        history.delete_all().unwrap();
        service
            .forget_deleted(&history, std::slice::from_ref(&continued.ramble_id))
            .unwrap();
        for file in [ROLLING_FILE, FLAGS_FILE] {
            let left = std::fs::read_to_string(root.join(file)).unwrap();
            assert_eq!(left.trim(), "{}", "{file}");
        }

        let _ = std::fs::remove_dir_all(&root);
    }

    #[cfg(unix)]
    #[test]
    fn rolling_ramble_preserves_original_take_and_audio_when_copy_or_write_fails() {
        use std::os::unix::fs::PermissionsExt;

        let root = temp_root("rolling-atomic");
        let service = RoadmapService::open(&root);
        let history_dir = root.join("History");
        let history = HistoryStore::new(&history_dir);
        let prefs = Preferences {
            rolling_window_minutes: 45,
            ..Default::default()
        };

        let src_wav = root.join("source.wav");
        let audio_bytes = b"RIFF-original-rolling-audio-payload";
        std::fs::write(&src_wav, audio_bytes).unwrap();
        history
            .record(
                "First segment.",
                Some(&src_wav),
                ramble_history::KEEP_ALL,
                ReferenceDate(10_000.0),
                "roll-atomic".into(),
            )
            .unwrap();
        service
            .add_moment_flag(&prefs, Some("roll-atomic"), 3_000, Some("Pin".into()))
            .unwrap();

        let original_entry = history.load().into_iter().next().unwrap();
        let original_audio = history.audio_path(&original_entry).unwrap();

        // 1. If copying preserved audio fails, return Err and leave original take + audio intact.
        std::fs::set_permissions(&original_audio, std::fs::Permissions::from_mode(0o000)).unwrap();
        let copy_fail = service.continue_rolling_ramble(
            &prefs,
            &history,
            "roll-atomic",
            "Second segment when copy fails.",
            8.0,
            ReferenceDate(10_600.0),
        );
        std::fs::set_permissions(&original_audio, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(
            copy_fail.is_err(),
            "audio copy failure must abort continuation cleanly"
        );
        let after_copy_fail = history.load();
        assert_eq!(after_copy_fail.len(), 1);
        assert_eq!(after_copy_fail[0].id, "roll-atomic");
        assert_eq!(after_copy_fail[0].text, "First segment.");
        assert_eq!(
            std::fs::read(history.audio_path(&after_copy_fail[0]).unwrap()).unwrap(),
            audio_bytes
        );

        // 2. If writing the updated history entry fails, original take + audio stay untouched.
        std::fs::set_permissions(&history_dir, std::fs::Permissions::from_mode(0o555)).unwrap();
        let write_fail = service.continue_rolling_ramble(
            &prefs,
            &history,
            "roll-atomic",
            "Second segment when history is read-only.",
            8.0,
            ReferenceDate(10_600.0),
        );
        std::fs::set_permissions(&history_dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(
            write_fail.is_err(),
            "history write failure must abort continuation cleanly"
        );
        let after_write_fail = history.load();
        assert_eq!(after_write_fail.len(), 1);
        assert_eq!(after_write_fail[0].id, "roll-atomic");
        assert_eq!(after_write_fail[0].text, "First segment.");
        assert_eq!(
            std::fs::read(history.audio_path(&after_write_fail[0]).unwrap()).unwrap(),
            audio_bytes
        );

        // 3. Once writable, continuation writes updated take + audio atomically and drops superseded row.
        let continued = service
            .continue_rolling_ramble(
                &prefs,
                &history,
                "roll-atomic",
                "Second segment succeeds.",
                12.0,
                ReferenceDate(10_600.0),
            )
            .unwrap();
        let final_rows = history.load();
        assert_eq!(final_rows.len(), 1);
        assert_eq!(final_rows[0].id, continued.ramble_id);
        assert_eq!(
            final_rows[0].text,
            "First segment.\n\nSecond segment succeeds."
        );
        let final_audio = history
            .audio_path(&final_rows[0])
            .expect("preserved audio must remain attached");
        assert_eq!(std::fs::read(final_audio).unwrap(), audio_bytes);
        assert_eq!(service.get_moment_flags(&continued.ramble_id).len(), 1);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn moment_flags_persist_sort_chronologically_and_attach_pending_flags() {
        let root = temp_root("flags");
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();

        // Drop pending flags during live session (no entry ID yet), then attach.
        service
            .add_moment_flag(&prefs, None, 45_000, Some("Decision".into()))
            .unwrap();
        service
            .add_moment_flag(&prefs, None, 10_000, Some("Intro".into()))
            .unwrap();

        let attached = service.attach_pending_flags(&prefs, "take-77").unwrap();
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

    #[test]
    fn pause_tracker_handles_space_toggle_and_esc_draft_and_respects_ghost_mode() {
        let root = temp_root("pause");
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();

        service.start_pause_session("ramble-p1", std::time::Duration::from_secs(0));
        let toggled = service
            .handle_pause_key(&prefs, KeyInput::Space, std::time::Duration::from_secs(10))
            .unwrap();
        assert_eq!(
            toggled,
            KeyHandlingOutcome::ToggledPause {
                now_paused: true,
                emit_key: false,
            }
        );

        let aborted = service
            .handle_pause_key(&prefs, KeyInput::Escape, std::time::Duration::from_secs(15))
            .unwrap();
        assert!(matches!(aborted, KeyHandlingOutcome::AbortedWithDraft(_)));
        assert!(service.recoverable_draft().is_some());

        // Under Ghost Mode, aborting must NOT retain a draft.
        let ghost_prefs = Preferences {
            ghost_mode: true,
            keep_dictations: Retention::Forever,
            ..Default::default()
        };
        service.start_pause_session("ramble-ghost", std::time::Duration::from_secs(0));
        let _ = service.handle_pause_key(
            &ghost_prefs,
            KeyInput::Escape,
            std::time::Duration::from_secs(5),
        );
        assert!(service.recoverable_draft().is_none());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn yyyymmdd_conversion_handles_leap_days_and_year_boundaries() {
        assert_eq!(unix_secs_to_yyyymmdd(0), 19700101);
        assert_eq!(unix_secs_to_yyyymmdd(1_709_164_800), 20240229);
        assert_eq!(unix_secs_to_yyyymmdd(1_797_863_405), 20261221);
    }
}
