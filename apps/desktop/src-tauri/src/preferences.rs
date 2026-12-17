//! User preferences for the desktop app, stored in `preferences.json`.
//!
//! Defaults follow the privacy-first rules:
//! - History text is covered by default (`cover_history = true`).
//! - Dictations are kept forever unless a shorter window or `Never` is chosen.
//! - Live words while talking stay off by default on desktop (`show_words_while_talking = false`).

use serde::{Deserialize, Serialize};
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

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Preferences {
    #[serde(default = "default_true")]
    pub cover_history: bool,
    #[serde(default)]
    pub keep_dictations: Retention,
    #[serde(default)]
    pub show_words_while_talking: bool,
    #[serde(default = "default_true")]
    pub notify_when_voice_left_out: bool,
    #[serde(default)]
    pub solid_surfaces: bool,
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            cover_history: true,
            keep_dictations: Retention::Forever,
            show_words_while_talking: false,
            notify_when_voice_left_out: true,
            solid_surfaces: false,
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
        *self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub fn update(&self, mutate: impl FnOnce(&mut Preferences)) -> std::io::Result<Preferences> {
        let mut guard = self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut next = *guard;
        mutate(&mut next);
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let bytes = serde_json::to_vec_pretty(&next).map_err(std::io::Error::other)?;
        std::fs::write(&self.path, bytes)?;
        *guard = next;
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_cover_history_and_keep_live_words_off() {
        let prefs = Preferences::default();
        assert!(prefs.cover_history);
        assert_eq!(prefs.keep_dictations, Retention::Forever);
        assert!(!prefs.show_words_while_talking);
        assert!(prefs.notify_when_voice_left_out);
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
                p.cover_history = false;
                p.keep_dictations = Retention::Days7;
                p.show_words_while_talking = true;
            })
            .unwrap();
        let reloaded = PreferencesStore::open(&dir);
        assert!(!reloaded.get().cover_history);
        assert_eq!(reloaded.get().keep_dictations, Retention::Days7);
        assert!(reloaded.get().show_words_while_talking);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
