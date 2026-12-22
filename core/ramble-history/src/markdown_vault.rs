//! Local Markdown & Obsidian vault auto-drop exporter.
//!
//! Renders clean YAML frontmatter and transcript Markdown, supporting both
//! One-File-Per-Take (`YYYY-MM-DD_HHMMSS_<id>.md`) and Daily Voice Log
//! (`YYYY-MM-DD.md` append) modes — strictly local filesystem, zero network.

use std::fmt::Write as _;
use std::fs::OpenOptions;
use std::io::Write as _;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::flags::{format_flags_markdown, MomentFlag};

/// How exported takes are organized inside a Markdown/Obsidian vault directory.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum VaultMode {
    /// One note per take: `YYYY-MM-DD_HHMMSS_<id>.md`.
    OneFilePerTake,
    /// Append every take for a calendar day into `YYYY-MM-DD.md`.
    DailyVoiceLog,
}

/// Metadata written into YAML frontmatter and headings.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct VaultTakeMetadata {
    pub id: String,
    /// UTC Unix timestamp in seconds.
    pub timestamp_unix_secs: i64,
    pub duration_secs: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub language: Option<String>,
    pub mode: String,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub flags: Vec<MomentFlag>,
    #[serde(default)]
    pub speaker_labels: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_file_name: Option<String>,
}

/// Decompose UTC Unix seconds into `(year, month, day, hour, minute, second)`.
fn utc_parts(unix_secs: i64) -> (i64, u32, u32, u32, u32, u32) {
    let days = unix_secs.div_euclid(86_400);
    let secs_of_day = unix_secs.rem_euclid(86_400) as u32;
    let hour = secs_of_day / 3_600;
    let minute = (secs_of_day % 3_600) / 60;
    let second = secs_of_day % 60;

    // Howard Hinnant's civil_from_days algorithm.
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if m <= 2 { y + 1 } else { y };
    (year, m as u32, d as u32, hour, minute, second)
}

fn format_date_iso(unix_secs: i64) -> String {
    let (y, m, d, _, _, _) = utc_parts(unix_secs);
    format!("{y:04}-{m:02}-{d:02}")
}

fn format_time_hms(unix_secs: i64) -> String {
    let (_, _, _, hh, mm, ss) = utc_parts(unix_secs);
    format!("{hh:02}:{mm:02}:{ss:02}")
}

fn format_time_compact(unix_secs: i64) -> String {
    let (_, _, _, hh, mm, ss) = utc_parts(unix_secs);
    format!("{hh:02}{mm:02}{ss:02}")
}

/// The folder a person typed, as a path that means the same wherever the app
/// was started from: `~` is their home, and anything short of a whole path is
/// `None`.
pub fn resolve_vault_dir(typed: &str, home: Option<&Path>) -> Option<PathBuf> {
    let typed = typed.trim();
    let from_home = typed
        .strip_prefix('~')
        .filter(|rest| rest.is_empty() || rest.starts_with(std::path::is_separator));
    let path = match from_home {
        Some(rest) => home?.join(rest.trim_start_matches(std::path::is_separator)),
        None => PathBuf::from(typed),
    };
    path.is_absolute().then_some(path)
}

/// Sanitize a take ID so it can never escape the target vault directory.
fn sanitize_id(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut last_sep = true;
    for ch in raw.chars() {
        if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_' {
            out.push(ch);
            last_sep = false;
        } else if !last_sep {
            out.push('_');
            last_sep = true;
        }
    }
    let trimmed = out.trim_matches('_');
    if trimmed.is_empty() {
        "take".to_string()
    } else {
        trimmed.to_string()
    }
}

fn yaml_quote(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('"');
    for ch in value.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// Compute `YYYY-MM-DD_HHMMSS_<sanitized_id>.md`.
pub fn take_file_name(meta: &VaultTakeMetadata) -> String {
    format!(
        "{}_{}_{}.md",
        format_date_iso(meta.timestamp_unix_secs),
        format_time_compact(meta.timestamp_unix_secs),
        sanitize_id(&meta.id)
    )
}

/// Compute `YYYY-MM-DD.md`.
pub fn daily_log_file_name(meta: &VaultTakeMetadata) -> String {
    format!("{}.md", format_date_iso(meta.timestamp_unix_secs))
}

/// Render a standalone Markdown note with YAML frontmatter.
pub fn render_take_markdown(meta: &VaultTakeMetadata, transcript: &str) -> String {
    let date = format_date_iso(meta.timestamp_unix_secs);
    let time = format_time_hms(meta.timestamp_unix_secs);
    let duration = if meta.duration_secs.is_finite() && meta.duration_secs >= 0.0 {
        (meta.duration_secs * 10.0).round() / 10.0
    } else {
        0.0
    };

    let mut out = String::with_capacity(transcript.len() + 384);
    out.push_str("---\n");
    let _ = writeln!(out, "id: {}", yaml_quote(&meta.id));
    let _ = writeln!(out, "date: {}", yaml_quote(&date));
    let _ = writeln!(out, "time: {}", yaml_quote(&time));
    let _ = writeln!(out, "duration_seconds: {duration}");
    if let Some(lang) = &meta.language {
        if !lang.trim().is_empty() {
            let _ = writeln!(out, "language: {}", yaml_quote(lang.trim()));
        }
    }
    let _ = writeln!(out, "mode: {}", yaml_quote(&meta.mode));
    if !meta.tags.is_empty() {
        out.push_str("tags:\n");
        for tag in &meta.tags {
            let _ = writeln!(out, "  - {}", yaml_quote(tag));
        }
    }
    if !meta.speaker_labels.is_empty() {
        out.push_str("speakers:\n");
        for speaker in &meta.speaker_labels {
            let _ = writeln!(out, "  - {}", yaml_quote(speaker));
        }
    }
    if let Some(audio) = &meta.audio_file_name {
        if !audio.trim().is_empty() {
            let _ = writeln!(out, "audio: {}", yaml_quote(audio.trim()));
        }
    }
    if !meta.flags.is_empty() {
        let _ = writeln!(out, "moment_flags: {}", meta.flags.len());
    }
    out.push_str("---\n\n");

    let body = transcript.trim();
    if !body.is_empty() {
        out.push_str(body);
        out.push('\n');
    }

    if !meta.flags.is_empty() {
        out.push_str("\n## Moment Flags\n\n");
        out.push_str(&format_flags_markdown(&meta.flags));
        out.push('\n');
    }

    if let Some(audio) = &meta.audio_file_name {
        if !audio.trim().is_empty() {
            let _ = writeln!(out, "\n![[{}]]", audio.trim());
        }
    }

    out
}

/// Render an appendable section for a Daily Voice Log note.
pub fn render_daily_log_entry(meta: &VaultTakeMetadata, transcript: &str) -> String {
    let time = format_time_hms(meta.timestamp_unix_secs);
    let duration = if meta.duration_secs.is_finite() && meta.duration_secs >= 0.0 {
        (meta.duration_secs * 10.0).round() / 10.0
    } else {
        0.0
    };
    let mut out = String::with_capacity(transcript.len() + 192);
    let _ = writeln!(out, "## {time} — {} ({duration}s)", meta.mode);
    let mut pills = Vec::new();
    if let Some(lang) = &meta.language {
        if !lang.trim().is_empty() {
            pills.push(format!("lang: {}", lang.trim()));
        }
    }
    if !meta.speaker_labels.is_empty() {
        pills.push(format!("speakers: {}", meta.speaker_labels.join(", ")));
    }
    if !meta.tags.is_empty() {
        let hash_tags: Vec<String> = meta
            .tags
            .iter()
            .map(|t| format!("#{}", t.trim().trim_start_matches('#')))
            .collect();
        pills.push(hash_tags.join(" "));
    }
    if !pills.is_empty() {
        let _ = writeln!(out, "_{}_\n", pills.join(" · "));
    } else {
        out.push('\n');
    }

    let body = transcript.trim();
    if !body.is_empty() {
        out.push_str(body);
        out.push('\n');
    }

    if !meta.flags.is_empty() {
        out.push_str("\n### Moment Flags\n");
        out.push_str(&format_flags_markdown(&meta.flags));
        out.push('\n');
    }
    if let Some(audio) = &meta.audio_file_name {
        if !audio.trim().is_empty() {
            let _ = writeln!(out, "\n![[{}]]", audio.trim());
        }
    }
    out
}

/// Local vault exporter writing Markdown files to a chosen directory.
#[derive(Debug, Clone)]
pub struct VaultExporter {
    directory: PathBuf,
    mode: VaultMode,
    utc_offset_secs: i32,
}

impl VaultExporter {
    pub fn new(directory: impl Into<PathBuf>, mode: VaultMode) -> Self {
        Self {
            directory: directory.into(),
            mode,
            utc_offset_secs: 0,
        }
    }

    /// Name and date the files by a clock this many seconds ahead of UTC: the
    /// person's own clock at the time of the take, which this crate cannot
    /// read for itself.
    pub fn with_utc_offset_secs(mut self, seconds: i32) -> Self {
        self.utc_offset_secs = seconds;
        self
    }

    pub fn directory(&self) -> &Path {
        &self.directory
    }

    pub fn mode(&self) -> VaultMode {
        self.mode
    }

    /// Export a take to the vault according to the configured [`VaultMode`].
    pub fn export(&self, meta: &VaultTakeMetadata, transcript: &str) -> std::io::Result<PathBuf> {
        std::fs::create_dir_all(&self.directory)?;
        let mut local = meta.clone();
        local.timestamp_unix_secs += i64::from(self.utc_offset_secs);
        let meta = &local;
        match self.mode {
            VaultMode::OneFilePerTake => {
                let path = self.directory.join(take_file_name(meta));
                let content = render_take_markdown(meta, transcript);
                std::fs::write(&path, content)?;
                Ok(path)
            }
            VaultMode::DailyVoiceLog => {
                let path = self.directory.join(daily_log_file_name(meta));
                let entry = render_daily_log_entry(meta, transcript);
                if !path.exists() {
                    let date = format_date_iso(meta.timestamp_unix_secs);
                    let header = format!(
                        "---\ndate: {}\ntype: \"daily-voice-log\"\n---\n\n# Voice Log — {date}\n\n",
                        yaml_quote(&date)
                    );
                    std::fs::write(&path, format!("{header}{entry}"))?;
                } else {
                    let mut file = OpenOptions::new().append(true).open(&path)?;
                    write!(file, "\n{entry}")?;
                }
                Ok(path)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_meta(id: &str, unix_secs: i64) -> VaultTakeMetadata {
        VaultTakeMetadata {
            id: id.into(),
            timestamp_unix_secs: unix_secs,
            duration_secs: 42.5,
            language: Some("en".into()),
            mode: "prose".into(),
            tags: vec!["product".into(), "roadmap".into()],
            flags: vec![MomentFlag::new("f1", 15_000, Some("Key quote".into()), 1)],
            speaker_labels: vec!["Mik".into(), "Alex".into()],
            audio_file_name: Some("take-01.wav".into()),
        }
    }

    #[test]
    fn renders_yaml_frontmatter_and_sanitizes_take_filenames() {
        // 2026-12-21 14:30:05 UTC = 1797863405
        let meta = sample_meta("../unsafe/take_01", 1_797_863_405);
        assert_eq!(take_file_name(&meta), "2026-12-21_143005_unsafe_take_01.md");
        assert_eq!(daily_log_file_name(&meta), "2026-12-21.md");

        let md = render_take_markdown(&meta, "Ship local recall this week.");
        assert!(md.starts_with("---\n"));
        assert!(md.contains("date: \"2026-12-21\""));
        assert!(md.contains("duration_seconds: 42.5"));
        assert!(md.contains("language: \"en\""));
        assert!(md.contains("mode: \"prose\""));
        assert!(md.contains("- \"product\""));
        assert!(md.contains("- \"Mik\""));
        assert!(md.contains("audio: \"take-01.wav\""));
        assert!(md.contains("Ship local recall this week."));
        assert!(md.contains("- [00:15] Key quote"));
    }

    #[test]
    fn exports_one_file_per_take_and_appends_daily_voice_log() {
        let dir = tempfile::tempdir().unwrap();
        let meta1 = sample_meta("first", 1_797_863_405);
        let meta2 = sample_meta("second", 1_797_863_525); // +2 minutes

        let per_take = VaultExporter::new(dir.path().join("takes"), VaultMode::OneFilePerTake);
        let path1 = per_take.export(&meta1, "First note.").unwrap();
        assert!(path1.ends_with("2026-12-21_143005_first.md"));
        let content1 = std::fs::read_to_string(&path1).unwrap();
        assert!(content1.contains("First note."));

        let daily = VaultExporter::new(dir.path().join("daily"), VaultMode::DailyVoiceLog);
        let dpath1 = daily.export(&meta1, "Morning thought.").unwrap();
        let dpath2 = daily.export(&meta2, "Follow-up thought.").unwrap();
        assert_eq!(dpath1, dpath2);
        assert!(dpath1.ends_with("2026-12-21.md"));

        let daily_content = std::fs::read_to_string(&dpath1).unwrap();
        assert!(daily_content.starts_with("---\n"));
        assert!(daily_content.contains("Morning thought."));
        assert!(daily_content.contains("Follow-up thought."));
        assert!(daily_content.contains("14:30:05"));
        assert!(daily_content.contains("14:32:05"));
    }

    /// A note is filed under the day the person lived it, not the day it was
    /// in Greenwich: the evening of the 21st in New York is still the 21st.
    #[test]
    fn files_and_dates_follow_the_offset_the_exporter_is_given() {
        let dir = tempfile::tempdir().unwrap();
        // 2026-12-22 01:30:05 UTC = 2026-12-21 20:30:05 in New York
        let meta = sample_meta("evening", 1_797_903_005);
        let export = |mode, folder: &str| {
            let path = VaultExporter::new(dir.path().join(folder), mode)
                .with_utc_offset_secs(-5 * 3_600)
                .export(&meta, "Good night.")
                .unwrap();
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            (name, std::fs::read_to_string(&path).unwrap())
        };

        let (name, note) = export(VaultMode::OneFilePerTake, "takes");
        assert_eq!(name, "2026-12-21_203005_evening.md");
        assert!(
            note.contains("date: \"2026-12-21\"\ntime: \"20:30:05\""),
            "{note}"
        );

        let (name, log) = export(VaultMode::DailyVoiceLog, "daily");
        assert_eq!(name, "2026-12-21.md");
        assert!(log.contains("# Voice Log — 2026-12-21"), "{log}");
        assert!(log.contains("## 20:30:05"), "{log}");
    }

    #[test]
    fn a_vault_folder_is_a_whole_path_or_starts_at_home() {
        let home = std::env::temp_dir();
        let resolve = |typed: &str| resolve_vault_dir(typed, Some(&home));

        assert_eq!(resolve("~"), Some(home.clone()));
        assert_eq!(resolve(" ~/Notes "), Some(home.join("Notes")));
        let whole = home.join("Obsidian");
        assert_eq!(resolve(&whole.to_string_lossy()), Some(whole));

        // These would land wherever the app happened to be started from.
        for typed in ["", "  ", "Notes", "./Notes", "../Notes", "~anna/Notes"] {
            assert_eq!(resolve(typed), None, "{typed:?}");
        }
        assert_eq!(resolve_vault_dir("~/Notes", None), None);
        #[cfg(windows)]
        assert_eq!(resolve(r"~\Notes"), Some(home.join("Notes")));
    }
}
