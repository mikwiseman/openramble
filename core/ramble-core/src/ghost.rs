//! Ghost Mode: zero-trace RAM-only dictation policy.
//!
//! When Ghost Mode is active, OpenRamble persists zero bytes to disk: no
//! history entry, no audio file, no markdown vault note, no recall index
//! update, no draft checkpoint, and no numeric telemetry increment.

use serde::{Deserialize, Serialize};

/// Configuration for Ghost Mode in a dictation session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct GhostModeConfig {
    /// Whether Ghost Mode is active for this session.
    pub enabled: bool,
    /// Whether clipboard writes should use transient/concealed host-only flags.
    pub ephemeral_clipboard: bool,
}

/// Normal user persistence preferences when Ghost Mode is NOT active.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersistencePreferences {
    pub save_history: bool,
    pub save_audio: bool,
    pub export_markdown_vault: bool,
    pub index_for_recall: bool,
    pub record_numeric_stats: bool,
    pub save_recovery_draft: bool,
}

impl Default for PersistencePreferences {
    fn default() -> Self {
        Self {
            save_history: true,
            save_audio: true,
            export_markdown_vault: false,
            index_for_recall: true,
            record_numeric_stats: true,
            save_recovery_draft: true,
        }
    }
}

/// Concrete persistence permissions computed for a single session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersistenceDecision {
    pub write_history: bool,
    pub write_audio_file: bool,
    pub write_markdown_vault: bool,
    pub index_for_recall: bool,
    pub update_word_stats: bool,
    pub retain_draft_on_disk: bool,
    pub ephemeral_clipboard_only: bool,
    /// Upper bound on bytes that may be written to persistent storage.
    /// Always `Some(0)` when Ghost Mode is active.
    pub max_disk_bytes: Option<u64>,
}

impl PersistenceDecision {
    /// True when the decision guarantees zero bytes written to any disk store.
    pub fn is_zero_trace(&self) -> bool {
        !self.write_history
            && !self.write_audio_file
            && !self.write_markdown_vault
            && !self.index_for_recall
            && !self.update_word_stats
            && !self.retain_draft_on_disk
            && self.max_disk_bytes == Some(0)
    }

    /// True if writing `byte_count` bytes to disk is permitted.
    pub fn allows_disk_write(&self, byte_count: u64) -> bool {
        match self.max_disk_bytes {
            Some(limit) => byte_count <= limit,
            None => true,
        }
    }
}

/// Pure policy deciding what a session is allowed to persist.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct GhostModePolicy {
    config: GhostModeConfig,
}

impl GhostModePolicy {
    pub const fn new(config: GhostModeConfig) -> Self {
        Self { config }
    }

    /// Active Ghost Mode: zero-trace RAM-only session with ephemeral clipboard.
    pub const fn active() -> Self {
        Self {
            config: GhostModeConfig {
                enabled: true,
                ephemeral_clipboard: true,
            },
        }
    }

    /// Inactive Ghost Mode: normal persistence preferences apply.
    pub const fn inactive() -> Self {
        Self {
            config: GhostModeConfig {
                enabled: false,
                ephemeral_clipboard: false,
            },
        }
    }

    pub const fn is_active(&self) -> bool {
        self.config.enabled
    }

    pub const fn config(&self) -> GhostModeConfig {
        self.config
    }

    /// Compute the persistence decision for a session given user preferences.
    pub fn evaluate(&self, prefs: PersistencePreferences) -> PersistenceDecision {
        if self.config.enabled {
            PersistenceDecision {
                write_history: false,
                write_audio_file: false,
                write_markdown_vault: false,
                index_for_recall: false,
                update_word_stats: false,
                retain_draft_on_disk: false,
                ephemeral_clipboard_only: true,
                max_disk_bytes: Some(0),
            }
        } else {
            PersistenceDecision {
                write_history: prefs.save_history,
                write_audio_file: prefs.save_history && prefs.save_audio,
                write_markdown_vault: prefs.export_markdown_vault,
                index_for_recall: prefs.index_for_recall,
                update_word_stats: prefs.record_numeric_stats,
                retain_draft_on_disk: prefs.save_recovery_draft,
                ephemeral_clipboard_only: self.config.ephemeral_clipboard,
                max_disk_bytes: None,
            }
        }
    }

    pub fn allows_history_write(&self, prefs: PersistencePreferences) -> bool {
        self.evaluate(prefs).write_history
    }

    pub fn allows_markdown_export(&self, prefs: PersistencePreferences) -> bool {
        self.evaluate(prefs).write_markdown_vault
    }
}

/// RAM-only session buffer that zeroes its contents when wiped or dropped.
#[derive(Debug, Default)]
pub struct GhostSessionBuffer {
    audio_samples: Vec<f32>,
    transcript: String,
    wiped: bool,
}

impl GhostSessionBuffer {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn push_audio(&mut self, samples: &[f32]) {
        self.wiped = false;
        self.audio_samples.extend_from_slice(samples);
    }

    pub fn set_transcript(&mut self, text: impl Into<String>) {
        self.wiped = false;
        self.transcript = text.into();
    }

    pub fn audio_samples(&self) -> &[f32] {
        &self.audio_samples
    }

    pub fn audio_len(&self) -> usize {
        self.audio_samples.len()
    }

    pub fn transcript(&self) -> &str {
        &self.transcript
    }

    pub fn is_wiped(&self) -> bool {
        self.wiped
    }

    /// Explicitly overwrite and release all RAM-held audio and text.
    pub fn wipe(&mut self) {
        self.audio_samples.fill(0.0);
        self.audio_samples.clear();
        self.audio_samples.shrink_to_fit();
        // Overwrite UTF-8 backing storage with ASCII NULs via safe API before clearing.
        let byte_len = self.transcript.len();
        if byte_len > 0 {
            self.transcript.replace_range(.., &"\0".repeat(byte_len));
        }
        self.transcript.clear();
        self.transcript.shrink_to_fit();
        self.wiped = true;
    }
}

impl Drop for GhostSessionBuffer {
    fn drop(&mut self) {
        if !self.wiped {
            self.wipe();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn active_ghost_mode_guarantees_zero_bytes_written_even_when_all_prefs_enabled() {
        let prefs = PersistencePreferences {
            save_history: true,
            save_audio: true,
            export_markdown_vault: true,
            index_for_recall: true,
            record_numeric_stats: true,
            save_recovery_draft: true,
        };
        let policy = GhostModePolicy::active();
        let decision = policy.evaluate(prefs);

        assert!(policy.is_active());
        assert!(decision.is_zero_trace());
        assert!(!decision.write_history);
        assert!(!decision.write_audio_file);
        assert!(!decision.write_markdown_vault);
        assert!(!decision.index_for_recall);
        assert!(!decision.update_word_stats);
        assert!(!decision.retain_draft_on_disk);
        assert!(decision.ephemeral_clipboard_only);
        assert_eq!(decision.max_disk_bytes, Some(0));
        assert!(decision.allows_disk_write(0));
        assert!(!decision.allows_disk_write(1));
        assert!(!policy.allows_history_write(prefs));
        assert!(!policy.allows_markdown_export(prefs));
    }

    #[test]
    fn inactive_ghost_mode_respects_user_preferences() {
        let prefs = PersistencePreferences {
            save_history: true,
            save_audio: false,
            export_markdown_vault: true,
            index_for_recall: true,
            record_numeric_stats: true,
            save_recovery_draft: true,
        };
        let policy = GhostModePolicy::inactive();
        let decision = policy.evaluate(prefs);

        assert!(!policy.is_active());
        assert!(!decision.is_zero_trace());
        assert!(decision.write_history);
        assert!(!decision.write_audio_file);
        assert!(decision.write_markdown_vault);
        assert!(decision.index_for_recall);
        assert!(decision.update_word_stats);
        assert!(decision.retain_draft_on_disk);
        assert_eq!(decision.max_disk_bytes, None);
        assert!(decision.allows_disk_write(1_048_576));
    }

    #[test]
    fn disabling_history_also_suppresses_audio_file_writes() {
        let prefs = PersistencePreferences {
            save_history: false,
            save_audio: true,
            export_markdown_vault: false,
            index_for_recall: false,
            record_numeric_stats: false,
            save_recovery_draft: false,
        };
        let decision = GhostModePolicy::inactive().evaluate(prefs);
        assert!(!decision.write_history);
        assert!(!decision.write_audio_file);
    }

    #[test]
    fn ghost_buffer_holds_ram_data_and_clears_completely_on_wipe() {
        let mut buf = GhostSessionBuffer::new();
        buf.push_audio(&[0.25, -0.5, 0.75]);
        buf.set_transcript("private ramble");

        assert_eq!(buf.audio_len(), 3);
        assert_eq!(buf.audio_samples(), &[0.25, -0.5, 0.75]);
        assert_eq!(buf.transcript(), "private ramble");
        assert!(!buf.is_wiped());

        buf.wipe();
        assert_eq!(buf.audio_len(), 0);
        assert_eq!(buf.transcript(), "");
        assert!(buf.is_wiped());
    }
}
