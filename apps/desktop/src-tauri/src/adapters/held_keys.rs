//! The keys that are held, and the release of one that nobody reported.
//!
//! While a window that runs as administrator is in front, Windows tells an
//! ordinary application about no key, so the release of the dictation key can
//! pass unheard and the microphone would stay open. The state of a key can
//! still be asked for. This is the decision; `windows_keyboard` does the asking.

use super::hotkey::Key;

/// So many answers of "up", one after another, are a release.
const UPS: u8 = 2;

/// After so many the system will not say that a key is down, and it is not
/// asked about any more: nothing may be asked all night because the screen was
/// locked with the Windows key.
const NEVER_DOWN: u8 = 10;

struct Held {
    key: Key,
    /// The system has said itself that this key is down. Until then its "up"
    /// means nothing: the hook runs before the state changes, and a program
    /// that remaps keys may keep this one from ever counting as pressed.
    seen_down: bool,
    ups: u8,
}

#[derive(Default)]
pub struct HeldKeys(Vec<Held>);

impl HeldKeys {
    /// A key event that did arrive.
    pub fn heard(&mut self, key: Key, pressed: bool) {
        if !pressed {
            self.0.retain(|held| held.key != key);
        } else if !self.0.iter().any(|held| held.key == key) {
            self.0.push(Held {
                key,
                seen_down: false,
                ups: 0,
            });
        }
    }

    /// Nothing is asked while no key is held.
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// Asks about every held key and answers with those that were let go.
    pub fn let_go(&mut self, is_down: impl Fn(Key) -> bool) -> Vec<Key> {
        for held in &mut self.0 {
            if is_down(held.key) {
                held.seen_down = true;
                held.ups = 0;
            } else {
                held.ups += 1;
            }
        }
        let gone = self
            .0
            .iter()
            .filter(|held| held.seen_down && held.ups >= UPS);
        let gone = gone.map(|held| held.key).collect();
        let enough = |held: &Held| if held.seen_down { UPS } else { NEVER_DOWN };
        self.0.retain(|held| held.ups < enough(held));
        gone
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: Key = Key::ControlRight;

    #[test]
    fn a_release_that_nobody_reported_is_found() {
        let mut keys = HeldKeys::default();
        keys.heard(KEY, true);
        assert_eq!(keys.let_go(|_| true), []);
        assert_eq!(keys.let_go(|_| false), [], "one answer may be a slip");
        assert_eq!(keys.let_go(|_| false), [KEY]);
        assert!(keys.is_empty());
        assert_eq!(keys.let_go(|_| false), [], "it is told once");
    }

    #[test]
    fn a_held_key_stays_held() {
        let mut keys = HeldKeys::default();
        keys.heard(KEY, true);
        keys.let_go(|_| true);
        // It repeats while it is held, and one wrong answer changes nothing.
        keys.heard(KEY, true);
        assert_eq!(keys.let_go(|_| false), []);
        assert_eq!(keys.let_go(|_| true), []);
        assert_eq!(keys.let_go(|_| false), []);
        assert!(!keys.is_empty());
    }

    #[test]
    fn a_key_the_system_never_saw_down_is_left_to_its_own_release() {
        let mut keys = HeldKeys::default();
        keys.heard(KEY, true);
        assert_eq!(keys.let_go(|_| false), []);
        assert!(!keys.is_empty(), "the state may only be late");
        for _ in 0..50 {
            assert_eq!(keys.let_go(|_| false), []);
        }
        assert!(keys.is_empty(), "nothing is asked for ever");
    }

    #[test]
    fn each_key_is_asked_about_on_its_own() {
        let mut keys = HeldKeys::default();
        keys.heard(KEY, true);
        keys.heard(Key::ShiftLeft, true);
        keys.let_go(|_| true);
        keys.let_go(|key| key == KEY);
        assert_eq!(keys.let_go(|key| key == KEY), [Key::ShiftLeft]);
        assert!(!keys.is_empty());
    }
}
