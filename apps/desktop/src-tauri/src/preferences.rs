//! User preferences for the desktop app, stored in `preferences.json`.
//!
//! Defaults follow the privacy-first rules:
//! - History text is visible by default (`cover_history = false`).
//! - Dictations are kept forever unless a shorter window or `Never` is chosen.
//! - Live words while talking stay off by default on desktop (`show_words_while_talking = false`).
//! - All roadmap settings use `#[serde(default)]` for backwards compatibility with older installs.

use ramble_history::markdown_vault::VaultMode;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Retention {
    #[default]
    Forever,
    #[serde(rename = "30d")]
    Days30,
    #[serde(rename = "7d")]
    Days7,
    #[serde(rename = "24h")]
    Hours24,
    Never,
}

impl Retention {
    pub fn max_age_secs(self) -> Option<f64> {
        match self {
            Retention::Forever => None,
            Retention::Days30 => Some(30.0 * 86_400.0),
            Retention::Days7 => Some(7.0 * 86_400.0),
            Retention::Hours24 => Some(86_400.0),
            Retention::Never => Some(0.0),
        }
    }

    pub fn is_never(self) -> bool {
        matches!(self, Retention::Never)
    }
}

/// Deterministic tone and casing profile choice for desktop dictation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ToneProfileChoice {
    #[default]
    Auto,
    Casual,
    Prose,
    #[serde(alias = "codeTerminal")]
    Code,
    Literal,
}

impl ToneProfileChoice {
    pub fn as_str(self) -> &'static str {
        match self {
            ToneProfileChoice::Auto => "auto",
            ToneProfileChoice::Casual => "casual",
            ToneProfileChoice::Prose => "prose",
            ToneProfileChoice::Code => "code",
            ToneProfileChoice::Literal => "literal",
        }
    }
}

/// Organization mode for local Markdown / Obsidian vault auto-drop.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VaultExportMode {
    #[default]
    OneFilePerTake,
    DailyVoiceLog,
}

impl From<VaultExportMode> for VaultMode {
    fn from(value: VaultExportMode) -> Self {
        match value {
            VaultExportMode::OneFilePerTake => VaultMode::OneFilePerTake,
            VaultExportMode::DailyVoiceLog => VaultMode::DailyVoiceLog,
        }
    }
}

fn default_true() -> bool {
    true
}

fn default_rolling_window_minutes() -> u32 {
    45
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Preferences {
    #[serde(default)]
    pub cover_history: bool,
    #[serde(default)]
    pub keep_dictations: Retention,
    #[serde(default)]
    pub show_words_while_talking: bool,
    #[serde(default = "default_true")]
    pub notify_when_voice_left_out: bool,
    #[serde(default)]
    pub solid_surfaces: bool,
    #[serde(default)]
    pub tone_profile: ToneProfileChoice,
    #[serde(default)]
    pub tone_app_overrides: BTreeMap<String, ToneProfileChoice>,
    #[serde(default)]
    pub whisper_mode: bool,
    #[serde(default)]
    pub ghost_mode: bool,
    #[serde(default)]
    pub vault_dir: Option<String>,
    #[serde(default)]
    pub vault_mode: VaultExportMode,
    #[serde(default)]
    pub moment_flag_hotkey: Option<String>,
    #[serde(default = "default_rolling_window_minutes")]
    pub rolling_window_minutes: u32,
    #[serde(default)]
    pub media_auto_pause: bool,
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            cover_history: false,
            keep_dictations: Retention::Forever,
            show_words_while_talking: false,
            notify_when_voice_left_out: true,
            solid_surfaces: false,
            tone_profile: ToneProfileChoice::Auto,
            tone_app_overrides: BTreeMap::new(),
            whisper_mode: false,
            ghost_mode: false,
            vault_dir: None,
            vault_mode: VaultExportMode::OneFilePerTake,
            moment_flag_hotkey: None,
            rolling_window_minutes: default_rolling_window_minutes(),
            media_auto_pause: false,
        }
    }
}

pub struct PreferencesStore {
    path: PathBuf,
    current: Mutex<Preferences>,
}

impl PreferencesStore {
    pub fn open(support_root: &Path) -> Self {
        let path = support_root.join("preferences.json");
        let loaded = std::fs::read(&path)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Preferences>(&bytes).ok())
            .unwrap_or_default();
        Self {
            path,
            current: Mutex::new(loaded),
        }
    }

    pub fn get(&self) -> Preferences {
        self.current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    pub fn update(&self, mutate: impl FnOnce(&mut Preferences)) -> std::io::Result<Preferences> {
        let mut guard = self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut next = guard.clone();
        mutate(&mut next);
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let bytes = serde_json::to_vec_pretty(&next).map_err(std::io::Error::other)?;
        std::fs::write(&self.path, bytes)?;
        *guard = next.clone();
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_show_history_and_keep_live_words_off() {
        let prefs = Preferences::default();
        assert!(!prefs.cover_history);
        assert_eq!(prefs.keep_dictations, Retention::Forever);
        assert!(!prefs.show_words_while_talking);
        assert!(prefs.notify_when_voice_left_out);
        assert_eq!(prefs.tone_profile, ToneProfileChoice::Auto);
        assert!(prefs.tone_app_overrides.is_empty());
        assert!(!prefs.whisper_mode);
        assert!(!prefs.ghost_mode);
        assert!(prefs.vault_dir.is_none());
        assert_eq!(prefs.vault_mode, VaultExportMode::OneFilePerTake);
        assert!(prefs.moment_flag_hotkey.is_none());
        assert_eq!(prefs.rolling_window_minutes, 45);
        assert!(!prefs.media_auto_pause);
    }

    #[test]
    fn legacy_preferences_json_loads_with_safe_roadmap_defaults() {
        let legacy = r#"{
            "coverHistory": true,
            "keepDictations": "7d",
            "showWordsWhileTalking": true,
            "notifyWhenVoiceLeftOut": false,
            "solidSurfaces": true
        }"#;
        let parsed: Preferences = serde_json::from_str(legacy).unwrap();
        assert!(parsed.cover_history);
        assert_eq!(parsed.keep_dictations, Retention::Days7);
        assert!(parsed.show_words_while_talking);
        assert!(!parsed.notify_when_voice_left_out);
        assert!(parsed.solid_surfaces);
        assert_eq!(parsed.tone_profile, ToneProfileChoice::Auto);
        assert!(!parsed.whisper_mode);
        assert!(!parsed.ghost_mode);
        assert_eq!(parsed.vault_mode, VaultExportMode::OneFilePerTake);
        assert_eq!(parsed.rolling_window_minutes, 45);
        assert!(!parsed.media_auto_pause);
    }

    #[test]
    fn preferences_round_trip_on_disk() {
        let dir = std::env::temp_dir().join(format!(
            "openramble-prefs-test-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let store = PreferencesStore::open(&dir);
        assert_eq!(store.get(), Preferences::default());
        store
            .update(|p| {
                p.cover_history = true;
                p.keep_dictations = Retention::Days7;
                p.show_words_while_talking = true;
                p.tone_profile = ToneProfileChoice::Casual;
                p.tone_app_overrides
                    .insert("alacritty".into(), ToneProfileChoice::Code);
                p.whisper_mode = true;
                p.ghost_mode = true;
                p.vault_dir = Some("/tmp/obsidian-vault".into());
                p.vault_mode = VaultExportMode::DailyVoiceLog;
                p.moment_flag_hotkey = Some("Ctrl+Shift+M".into());
                p.rolling_window_minutes = 30;
                p.media_auto_pause = true;
            })
            .unwrap();
        let reloaded = PreferencesStore::open(&dir);
        let got = reloaded.get();
        assert!(got.cover_history);
        assert_eq!(got.keep_dictations, Retention::Days7);
        assert!(got.show_words_while_talking);
        assert_eq!(got.tone_profile, ToneProfileChoice::Casual);
        assert_eq!(
            got.tone_app_overrides.get("alacritty"),
            Some(&ToneProfileChoice::Code)
        );
        assert!(got.whisper_mode);
        assert!(got.ghost_mode);
        assert_eq!(got.vault_dir.as_deref(), Some("/tmp/obsidian-vault"));
        assert_eq!(got.vault_mode, VaultExportMode::DailyVoiceLog);
        assert_eq!(got.moment_flag_hotkey.as_deref(), Some("Ctrl+Shift+M"));
        assert_eq!(got.rolling_window_minutes, 30);
        assert!(got.media_auto_pause);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
