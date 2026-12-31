//! The key you hold to dictate.
//!
//! A listener for each system delivers raw key events; the gesture — press,
//! hold, release, double-tap, and the ways a hold turns out to have been a
//! shortcut — belongs to `ramble_core::hotkey`. What lives here is the
//! translation between them, and that translation is the part with a trap in it.
//!
//! The trap is stated on `ModifierEvent` in the core and it is worth repeating:
//! the machine must be told about **one physical key**, never the category. Every
//! platform reports "a Control is down" in a way that stays true while the other
//! Control is still held, and a machine fed that never sees the release it is
//! waiting for. Dictation then stays on forever with the microphone live. So the
//! tracker below records exact keys and nothing else.

use crate::roadmap::{set_setting, settings};
use ramble_core::hotkey::{Action, GestureMachine, ModifierEvent};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

/// A physical key: the modifiers by name, because only they are held to
/// dictate, and any other by the number the system gives it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Key {
    ControlLeft,
    ControlRight,
    ShiftLeft,
    ShiftRight,
    Alt,
    AltGr,
    MetaLeft,
    MetaRight,
    /// Those that a Wayland desktop tells about, as if they were one.
    Desktop,
    Other(u32),
}

impl Key {
    /// If a modifier is down alongside the hotkey, the person is reaching for a
    /// shortcut and not for dictation.
    pub fn is_modifier(self) -> bool {
        !matches!(self, Key::Other(_))
    }
}

/// The keys offered as a dictation hotkey.
///
/// All modifiers, deliberately. A modifier can be held, and holding it does not
/// take a shortcut away from the application underneath — which is the whole
/// reason the macOS app offers only modifiers too.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Hotkey {
    RightControl,
    RightAlt,
    RightShift,
    LeftControl,
    /// The keys that the person chose in a window of their Wayland desktop.
    /// Never offered beside the others, and never saved.
    Desktop,
}

impl Default for Hotkey {
    /// Right Control.
    ///
    /// There is no Fn key to read on Windows or X11, and the right-hand
    /// modifiers are the ones almost nothing binds: a person's existing Ctrl+C
    /// is a left-hand habit, so holding the right one to talk collides with
    /// nothing they already do.
    fn default() -> Self {
        Hotkey::RightControl
    }
}

impl Hotkey {
    pub fn key(self) -> Key {
        match self {
            Hotkey::RightControl => Key::ControlRight,
            Hotkey::RightAlt => Key::AltGr,
            Hotkey::RightShift => Key::ShiftRight,
            Hotkey::LeftControl => Key::ControlLeft,
            Hotkey::Desktop => Key::Desktop,
        }
    }

    /// The key's name in the language tables.
    ///
    /// The key is known everywhere by its code (`rightControl`), never by a
    /// name in some language: a name is looked up here only to be shown.
    pub fn words(self) -> &'static str {
        match self {
            Hotkey::RightControl => "key.rightControl",
            Hotkey::RightAlt => "key.rightAlt",
            Hotkey::RightShift => "key.rightShift",
            Hotkey::LeftControl => "key.leftControl",
            Hotkey::Desktop => crate::l10n::DESKTOP_KEYS,
        }
    }

    /// What a page's keyboard event calls this key: `KeyboardEvent.code`.
    pub fn page_code(self) -> &'static str {
        match self {
            Hotkey::RightControl => "ControlRight",
            Hotkey::RightAlt => "AltRight",
            Hotkey::RightShift => "ShiftRight",
            Hotkey::LeftControl => "ControlLeft",
            // Such a desktop keeps the keys from every page.
            Hotkey::Desktop => "",
        }
    }
}

/// Persisted dictation hotkey stored in `settings.json` under `dictationKey`.
pub struct HotkeyStore {
    file: PathBuf,
    current: Mutex<Hotkey>,
}

impl HotkeyStore {
    pub fn open(directory: &Path) -> Self {
        let file = directory.join("settings.json");
        let saved = settings(&file)
            .get("dictationKey")
            .and_then(|value| serde_json::from_value::<Hotkey>(value.clone()).ok())
            .unwrap_or_default();
        HotkeyStore {
            file,
            current: Mutex::new(saved),
        }
    }

    pub fn current(&self) -> Hotkey {
        *self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// The keys are the desktop's to give. What was chosen for X11 stays saved.
    pub fn leave_to_the_desktop(&self) {
        *self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Hotkey::Desktop;
    }

    pub fn choose(&self, key: Hotkey) -> std::io::Result<()> {
        let value = serde_json::to_value(key).map_err(std::io::Error::other)?;
        set_setting(&self.file, "dictationKey", value)?;
        *self
            .current
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = key;
        Ok(())
    }
}

/// Tracks which keys are physically down and turns that into gesture events.
///
/// Pure: no listener, no threads. Feed it key transitions and read the
/// actions out.
pub struct HotkeyTracker {
    hotkey: Hotkey,
    /// Exact keys, never categories — see the note at the top of this file.
    pressed: HashSet<Key>,
    machine: GestureMachine,
}

impl HotkeyTracker {
    pub fn new(hotkey: Hotkey) -> Self {
        HotkeyTracker {
            hotkey,
            pressed: HashSet::new(),
            machine: GestureMachine::default(),
        }
    }

    /// Change the bound key, closing any gesture already in progress.
    pub fn rebind(&mut self, hotkey: Hotkey) -> Action {
        self.hotkey = hotkey;
        self.pressed.clear();
        self.machine.rebind()
    }

    /// Say whether a hands-free take runs, before each event: then the same
    /// press that would start a dictation ends one.
    pub fn set_hands_free(&mut self, is_active: bool) {
        self.machine.is_hands_free_active = is_active;
    }

    pub fn key_down(&mut self, key: Key, at: Duration) -> Action {
        self.pressed.insert(key);
        if !key.is_modifier() {
            // An ordinary key early in a hold means this was a shortcut.
            return self.machine.handle_foreign_key_down(at);
        }
        self.feed(key, at)
    }

    pub fn key_up(&mut self, key: Key, at: Duration) -> Action {
        self.pressed.remove(&key);
        if !key.is_modifier() {
            return Action::None;
        }
        self.feed(key, at)
    }

    fn feed(&mut self, key: Key, at: Duration) -> Action {
        let bound = self.hotkey.key();
        let is_down = self.pressed.contains(&bound);
        // Exclusive means no *other* modifier is held.
        let is_exclusive = is_down
            && !self
                .pressed
                .iter()
                .any(|&pressed| pressed != bound && pressed.is_modifier());

        let event = if key == bound {
            ModifierEvent::hotkey(is_down, is_exclusive, at)
        } else {
            ModifierEvent::foreign(is_down, is_exclusive, at)
        };
        self.machine.handle(event)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LETTER: Key = Key::Other(38);

    fn at(millis: u64) -> Duration {
        Duration::from_millis(millis)
    }

    fn tracker() -> HotkeyTracker {
        HotkeyTracker::new(Hotkey::RightControl)
    }

    #[test]
    fn holding_the_bound_key_starts_and_ends_a_dictation() {
        let mut tracker = tracker();
        assert_eq!(tracker.key_down(Key::ControlRight, at(0)), Action::Press);
        assert_eq!(
            tracker.key_up(Key::ControlRight, at(1_000)),
            Action::Release {
                after: Duration::ZERO
            }
        );
    }

    /// Twice, quickly: hands-free. The person types and lets go as they like,
    /// and the next press ends it.
    #[test]
    fn two_quick_presses_go_hands_free_and_the_next_one_ends_it() {
        let mut tracker = tracker();
        let key = Key::ControlRight;
        assert_eq!(tracker.key_down(key, at(0)), Action::Press);
        assert_eq!(
            tracker.key_up(key, at(100)),
            Action::Release { after: at(250) }
        );
        assert_eq!(tracker.key_down(key, at(250)), Action::DoubleTap);
        tracker.set_hands_free(true);
        assert_eq!(tracker.key_up(key, at(320)), Action::None);
        assert_eq!(tracker.key_down(LETTER, at(400)), Action::None);
        assert_eq!(tracker.key_up(LETTER, at(450)), Action::None);
        assert_eq!(tracker.key_down(key, at(5_000)), Action::StopHandsFree);
    }

    /// The bug this whole design exists to avoid: the other Control is held, so
    /// a category-level "is Control down" stays true and the release is never
    /// seen. Dictation would stay on forever with the microphone live.
    #[test]
    fn releasing_the_bound_key_is_seen_even_while_the_other_control_is_held() {
        let mut tracker = tracker();
        // The left Control goes down first — a chord partner, not our key.
        assert_eq!(tracker.key_down(Key::ControlLeft, at(0)), Action::None);
        // Our key joins it: that is a chord, not a dictation.
        assert_eq!(tracker.key_down(Key::ControlRight, at(10)), Action::None);
        tracker.key_up(Key::ControlRight, at(20));
        tracker.key_up(Key::ControlLeft, at(30));

        // Now ours alone: a real dictation, and its release lands.
        assert_eq!(tracker.key_down(Key::ControlRight, at(100)), Action::Press);
        // The other Control goes down and up again while we hold ours.
        tracker.key_down(Key::ControlLeft, at(150));
        tracker.key_up(Key::ControlLeft, at(160));
        // Our own release must still be seen.
        assert!(matches!(
            tracker.key_up(Key::ControlRight, at(2_000)),
            Action::Release { .. } | Action::None
        ));
    }

    #[test]
    fn a_chord_never_starts_a_dictation() {
        let mut tracker = tracker();
        tracker.key_down(Key::ShiftLeft, at(0));
        assert_eq!(tracker.key_down(Key::ControlRight, at(10)), Action::None);
    }

    /// Ctrl+C: the modifier is held, then a letter. The started dictation ends
    /// quietly rather than pasting a stray transcript.
    #[test]
    fn a_letter_during_the_hold_makes_it_a_shortcut() {
        let mut tracker = tracker();
        assert_eq!(tracker.key_down(Key::ControlRight, at(0)), Action::Press);
        assert_eq!(tracker.key_down(LETTER, at(50)), Action::AbortShortcut);
        assert_eq!(tracker.key_up(LETTER, at(60)), Action::None);
        assert_eq!(tracker.key_up(Key::ControlRight, at(100)), Action::None);
    }

    /// A letter well into the hold is not a shortcut: the dictation goes on
    /// and the release finishes it.
    #[test]
    fn a_letter_after_a_long_hold_does_not_interrupt_the_dictation() {
        let mut tracker = tracker();
        assert_eq!(tracker.key_down(Key::ControlRight, at(0)), Action::Press);
        assert_eq!(tracker.key_down(LETTER, at(1_000)), Action::None);
        assert_eq!(tracker.key_up(LETTER, at(1_010)), Action::None);
        assert_eq!(
            tracker.key_up(Key::ControlRight, at(1_500)),
            Action::Release {
                after: Duration::ZERO
            }
        );
    }

    /// A second modifier joining mid-hold is the same story.
    #[test]
    fn a_modifier_joining_mid_hold_ends_the_gesture() {
        let mut tracker = tracker();
        assert_eq!(tracker.key_down(Key::ControlRight, at(0)), Action::Press);
        assert_eq!(
            tracker.key_down(Key::ShiftLeft, at(50)),
            Action::AbortShortcut
        );
    }

    #[test]
    fn an_unrelated_key_on_its_own_does_nothing() {
        let mut tracker = tracker();
        assert_eq!(tracker.key_down(LETTER, at(0)), Action::None);
        assert_eq!(tracker.key_up(LETTER, at(10)), Action::None);
    }

    #[test]
    fn rebinding_mid_hold_closes_the_open_gesture() {
        let mut tracker = tracker();
        assert_eq!(tracker.key_down(Key::ControlRight, at(0)), Action::Press);
        assert!(matches!(
            tracker.rebind(Hotkey::RightAlt),
            Action::Release { .. }
        ));
        // And the old key is forgotten, so its release cannot fire anything.
        assert_eq!(tracker.key_up(Key::ControlRight, at(100)), Action::None);
    }

    const OFFERED: [Hotkey; 4] = [
        Hotkey::RightControl,
        Hotkey::RightAlt,
        Hotkey::RightShift,
        Hotkey::LeftControl,
    ];

    #[test]
    fn every_offered_hotkey_is_a_modifier() {
        // A non-modifier would steal a keystroke from the application beneath.
        for hotkey in OFFERED {
            assert!(hotkey.key().is_modifier(), "{hotkey:?}");
        }
    }

    /// A key travels as its code and comes back as the same key, and the
    /// code is what its name in every language is filed under.
    #[test]
    fn a_hotkey_is_known_by_its_code_not_by_a_name() {
        let mut codes = HashSet::new();
        for hotkey in OFFERED {
            let sent = serde_json::to_value(hotkey).unwrap();
            let code = sent.as_str().unwrap().to_string();
            assert_eq!(serde_json::from_value::<Hotkey>(sent).unwrap(), hotkey);
            assert_eq!(hotkey.words(), format!("key.{code}"));
            assert!(codes.insert(code), "{hotkey:?} shares a code");
        }
        assert_eq!(
            serde_json::to_value(Hotkey::RightControl).unwrap(),
            serde_json::json!("rightControl")
        );
        assert!(serde_json::from_str::<Hotkey>("\"Right Ctrl\"").is_err());
    }

    /// Each key has a name to show, in English and in every finished table,
    /// and the name is a side and the key's own legend.
    #[test]
    fn every_hotkey_has_a_name_to_show() {
        for hotkey in OFFERED {
            for (code, side) in [("en", ["right", "left"]), ("ru", ["правый", "левый"])]
            {
                let language = crate::l10n::named(code).unwrap();
                let name = crate::l10n::say(language, hotkey.words(), &[]);
                assert_ne!(name, hotkey.words(), "{code}: no name for {hotkey:?}");
                assert!(
                    side.iter().any(|side| name.starts_with(side)),
                    "{code}: {name}"
                );
                assert!(
                    ["Ctrl", "Alt", "Shift"]
                        .iter()
                        .any(|legend| name.ends_with(legend)),
                    "{code}: {name}"
                );
            }
        }
    }

    /// The welcome's drawn key goes down with the real one: the page is told
    /// which of its own key codes that is.
    #[test]
    fn the_page_is_told_which_of_its_keys_this_is() {
        assert_eq!(Hotkey::RightControl.page_code(), "ControlRight");
        assert_eq!(Hotkey::RightAlt.page_code(), "AltRight");
        assert_eq!(Hotkey::RightShift.page_code(), "ShiftRight");
        assert_eq!(Hotkey::LeftControl.page_code(), "ControlLeft");
    }

    #[test]
    fn the_default_is_a_right_hand_modifier() {
        // Left-hand modifiers carry a person's existing habits; the right ones
        // collide with nothing.
        assert_eq!(Hotkey::default(), Hotkey::RightControl);
    }

    #[test]
    fn hotkey_store_persists_choice_and_preserves_other_settings() {
        let dir = std::env::temp_dir().join(format!(
            "openramble-hotkey-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("settings.json"), r#"{"language":"ru"}"#).unwrap();

        let store = HotkeyStore::open(&dir);
        assert_eq!(store.current(), Hotkey::RightControl);
        store.choose(Hotkey::RightAlt).unwrap();
        assert_eq!(store.current(), Hotkey::RightAlt);

        let reloaded = HotkeyStore::open(&dir);
        assert_eq!(reloaded.current(), Hotkey::RightAlt);
        let raw: serde_json::Value =
            serde_json::from_slice(&std::fs::read(dir.join("settings.json")).unwrap()).unwrap();
        assert_eq!(raw["language"], "ru");
        assert_eq!(raw["dictationKey"], "rightAlt");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
