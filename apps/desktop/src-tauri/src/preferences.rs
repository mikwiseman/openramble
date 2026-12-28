//! User preferences for the desktop app, stored in `preferences.json`.
//!
//! Defaults follow the privacy-first rules:
//! - History text is visible by default (`cover_history = false`).
//! - Dictations are kept forever unless a shorter window or `Never` is chosen.
//! - Every setting has a default, and a setting that is no longer read is ignored,
//!   so a file from an older version always loads.

use crate::adapters::microphone::Choice;
use crate::roadmap::{open_kept, say_closed};
use ramble_history::kept::Kept;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;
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

/// Applies to dictation, independently of the language of the window.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HebrewMode {
    #[default]
    Off,
    Automatic,
    Always,
}

/// How large the take block is while somebody speaks. `DictationOverlaySize` on
/// the Mac. A block that has something to say is as large as that needs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WindowSize {
    /// The reeds, what happens, and the time.
    #[default]
    Normal,
    /// The reeds, and with the hands free the key that finishes.
    Small,
    /// The reeds alone.
    Tiny,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Preferences {
    #[serde(default)]
    pub cover_history: bool,
    #[serde(default)]
    pub keep_dictations: Retention,
    #[serde(default)]
    pub solid_surfaces: bool,
    #[serde(default)]
    pub tone_profile: ToneProfileChoice,
    #[serde(default)]
    pub tone_app_overrides: BTreeMap<String, ToneProfileChoice>,
    #[serde(default)]
    pub moment_flag_hotkey: Option<String>,
    /// Pause active media players while dictating and resume them afterward
    /// (wired via Linux MPRIS `playerctl`; safe no-op on platforms without a
    /// non-toggling playback query).
    #[serde(default)]
    pub media_auto_pause: bool,
    /// Turn the computer's own sound down while dictating: what the
    /// loudspeakers play reaches the microphone (`adapters/volume.rs`).
    #[serde(default = "yes")]
    pub quieter_sound: bool,
    /// Like the Mac, only takes effect when a verified reader is present.
    #[serde(default = "yes")]
    pub checks_words_twice: bool,
    /// Opt-in desktop voice-cleaning and English-writing chain (off by default).
    /// Only used when the cleaner weights lie beside the model.
    #[serde(default)]
    pub cleans_other_voices: bool,
    #[serde(default)]
    pub hebrew: HebrewMode,
    /// The microphone that hears, and nothing for the system's own. Its name
    /// is kept too: one that is unplugged cannot be asked for it.
    #[serde(default)]
    pub microphone: Option<Choice>,
    #[serde(default)]
    pub window_size: WindowSize,
    /// The story of Reed aloud that comes next, from 0.
    #[serde(default)]
    pub next_game_story: usize,
}

fn yes() -> bool {
    true
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            cover_history: false,
            keep_dictations: Retention::Forever,
            solid_surfaces: false,
            tone_profile: ToneProfileChoice::Auto,
            tone_app_overrides: BTreeMap::new(),
            moment_flag_hotkey: None,
            media_auto_pause: false,
            quieter_sound: true,
            checks_words_twice: true,
            cleans_other_voices: false,
            hebrew: HebrewMode::Off,
            microphone: None,
            window_size: WindowSize::Normal,
            next_game_story: 0,
        }
    }
}

pub struct PreferencesStore {
    current: Mutex<Kept<Preferences>>,
}

impl PreferencesStore {
    pub fn open(support_root: &Path) -> Self {
        let path = support_root.join("preferences.json");
        Self {
            current: Mutex::new(open_kept(path, "notice.settingsDamaged")),
        }
    }

    pub fn get(&self) -> Preferences {
        self.current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get()
    }

    /// How long dictations are kept. Nothing while the file is there and cannot
    /// be read: it may say Never, so nothing is stored then, and it may say
    /// Forever, so nothing is deleted.
    pub fn retention(&self) -> Option<Retention> {
        let mut current = self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let known = current.value().ok().map(|it| it.keep_dictations);
        say_closed("preferences", known.is_none());
        known
    }

    /// Whether a dictation is not stored at all now.
    pub fn keeps_nothing(&self) -> bool {
        self.retention().is_none_or(Retention::is_never)
    }

    /// The file was damaged. Where History is empty the setting may have been
    /// Never, so it is that until the person says otherwise.
    pub fn mend(&self, history_is_empty: impl FnOnce() -> bool) -> std::io::Result<()> {
        let was_damaged = self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .was_damaged();
        if was_damaged && history_is_empty() {
            self.update(|it| it.keep_dictations = Retention::Never)?;
        }
        Ok(())
    }

    pub fn update(&self, mutate: impl FnOnce(&mut Preferences)) -> std::io::Result<Preferences> {
        let mut guard = self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut next = guard.value()?.clone();
        mutate(&mut next);
        guard.put(next.clone())?;
        Ok(next)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_show_history_and_keep_it() {
        let prefs = Preferences::default();
        assert!(!prefs.cover_history);
        assert_eq!(prefs.keep_dictations, Retention::Forever);
        assert_eq!(prefs.tone_profile, ToneProfileChoice::Auto);
        assert!(prefs.tone_app_overrides.is_empty());
        assert!(prefs.moment_flag_hotkey.is_none());
        assert!(!prefs.media_auto_pause);
        assert!(prefs.quieter_sound);
        assert!(!prefs.cleans_other_voices);
        assert!(prefs.microphone.is_none());
        assert_eq!(prefs.window_size, WindowSize::Normal);
        assert_eq!(prefs.next_game_story, 0);
    }

    #[test]
    fn legacy_preferences_json_loads_with_safe_roadmap_defaults() {
        let legacy = r#"{
            "coverHistory": true,
            "keepDictations": "7d",
            "showWordsWhileTalking": true,
            "notifyWhenVoiceLeftOut": false,
            "whisperMode": true,
            "solidSurfaces": true
        }"#;
        let parsed: Preferences = serde_json::from_str(legacy).unwrap();
        assert!(parsed.cover_history);
        assert_eq!(parsed.keep_dictations, Retention::Days7);
        assert!(parsed.solid_surfaces);
        assert_eq!(parsed.tone_profile, ToneProfileChoice::Auto);
        assert!(!parsed.media_auto_pause);
        assert!(parsed.quieter_sound);
        assert!(parsed.microphone.is_none());
        assert_eq!(parsed.window_size, WindowSize::Normal);
        assert_eq!(parsed.next_game_story, 0);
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
        let yeti = Choice {
            id: "pulseaudio:alsa_input.usb-Yeti".into(),
            name: "Blue Yeti".into(),
        };
        let store = PreferencesStore::open(&dir);
        assert_eq!(store.get(), Preferences::default());
        store
            .update(|p| {
                p.cover_history = true;
                p.keep_dictations = Retention::Days7;
                p.tone_profile = ToneProfileChoice::Casual;
                p.tone_app_overrides
                    .insert("alacritty".into(), ToneProfileChoice::Code);
                p.moment_flag_hotkey = Some("Ctrl+Shift+M".into());
                p.media_auto_pause = true;
                p.quieter_sound = false;
                p.microphone = Some(yeti.clone());
                p.window_size = WindowSize::Tiny;
                p.next_game_story = 3;
            })
            .unwrap();
        let reloaded = PreferencesStore::open(&dir);
        let got = reloaded.get();
        assert!(got.cover_history);
        assert_eq!(got.keep_dictations, Retention::Days7);
        assert_eq!(got.tone_profile, ToneProfileChoice::Casual);
        assert_eq!(
            got.tone_app_overrides.get("alacritty"),
            Some(&ToneProfileChoice::Code)
        );
        assert_eq!(got.moment_flag_hotkey.as_deref(), Some("Ctrl+Shift+M"));
        assert!(got.media_auto_pause);
        assert!(!got.quieter_sound);
        assert_eq!(got.microphone, Some(yeti));
        assert_eq!(got.window_size, WindowSize::Tiny);
        assert_eq!(got.next_game_story, 3);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Another program holds the file for a moment. A folder in its place fails
    /// in the same way.
    #[test]
    fn a_file_that_cannot_be_read_now_is_no_answer_and_is_not_written_over() {
        let dir =
            std::env::temp_dir().join(format!("openramble-prefs-held-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let file = dir.join("preferences.json");
        std::fs::create_dir_all(&file).unwrap();
        let store = PreferencesStore::open(&dir);
        assert_eq!(store.retention(), None);
        assert!(store.keeps_nothing());
        assert!(store.update(|it| it.cover_history = true).is_err());
        store.mend(|| true).unwrap();

        std::fs::remove_dir(&file).unwrap();
        std::fs::write(&file, r#"{"keepDictations": "never"}"#).unwrap();
        assert_eq!(store.retention(), Some(Retention::Never));
        assert!(!store.get().cover_history);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Under Never there is no dictation in History. So one that has some was
    /// not set to it, and one that has none may have been.
    #[test]
    fn a_damaged_file_does_not_turn_never_into_forever() {
        let dir =
            std::env::temp_dir().join(format!("openramble-prefs-broken-{}", std::process::id()));
        for (history_is_empty, kept) in [(true, Retention::Never), (false, Retention::Forever)] {
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("preferences.json"), r#"{"keepDictations": "nev"#).unwrap();
            PreferencesStore::open(&dir)
                .mend(|| history_is_empty)
                .unwrap();
            assert_eq!(PreferencesStore::open(&dir).retention(), Some(kept));
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// 0.64 wrote settings that are gone now. The rest of its file still counts.
    #[test]
    fn a_file_with_settings_that_are_gone_keeps_the_ones_that_stayed() {
        let from_0_64: Preferences = serde_json::from_str(
            r#"{
                "keepDictations": "30d",
                "notifyWhenVoiceLeftOut": false,
            "whisperMode": true,
                "ghostMode": true,
                "vaultDir": "/home/anna/Notes",
                "vaultMode": "dailyVoiceLog",
                "rollingWindowMinutes": 30,
                "mediaAutoPause": true
            }"#,
        )
        .unwrap();
        assert_eq!(from_0_64.keep_dictations, Retention::Days30);
        assert!(from_0_64.media_auto_pause);
    }
}
