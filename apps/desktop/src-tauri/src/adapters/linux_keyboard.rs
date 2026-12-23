//! The keys of an X11 session, and nothing else of it.
//!
//! The RECORD extension tells a program about every event of the kinds it asks
//! for. Only the press and the release of a key are asked for: whoever asks for
//! the mouse as well is woken by each of its moves, all day.
//!
//! The server reports every release, also while another program has grabbed the
//! keyboard and when a keyboard goes away with a key down. So a held key is not
//! asked about here, as it has to be on Windows.
//!
//! It also reports the keys that programs type, and not who typed them. The
//! paste is typed by Ramble itself, often while the person already holds the
//! key for the next dictation, and heard as the person's it would be a shortcut
//! and end that dictation. So nothing is heard while the paste is typed, and
//! right after it the server is asked which keys are down.

use super::hotkey::Key;
use std::error::Error;
use std::sync::mpsc::{self, Sender};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};
use x11rb::connection::Connection;
use x11rb::protocol::record::{ConnectionExt, Range, Range8, CS};
use x11rb::protocol::xinput::{self, DeviceUse, InputStateData};
use x11rb::protocol::xproto::{ConnectionExt as _, KEY_PRESS_EVENT, KEY_RELEASE_EVENT};
use x11rb::rust_connection::RustConnection;

/// An event of the X11 protocol, which is what a record is made of.
const EVENT: usize = 32;

/// A reply that carries events of the server, not the start or the end.
const FROM_SERVER: u8 = 0;

fn wanted() -> Range {
    Range {
        device_events: Range8 {
            first: KEY_PRESS_EVENT,
            last: KEY_RELEASE_EVENT,
        },
        ..Range::default()
    }
}

/// The physical keys that are held: X11 numbers them the same on every
/// keyboard, whatever layout is chosen.
const MODIFIERS: [(u8, Key); 8] = [
    (37, Key::ControlLeft),
    (105, Key::ControlRight),
    (50, Key::ShiftLeft),
    (62, Key::ShiftRight),
    (64, Key::Alt),
    (108, Key::AltGr),
    (133, Key::MetaLeft),
    (134, Key::MetaRight),
];

fn key(code: u8) -> Key {
    let modifier = MODIFIERS.iter().find(|(number, _)| *number == code);
    modifier.map_or(Key::Other(code.into()), |(_, key)| *key)
}

/// Which keys are down, one bit for each code.
type Down = [u8; 32];

fn is_down(down: &Down, code: u8) -> bool {
    down[usize::from(code / 8)] & (1 << (code % 8)) != 0
}

/// Every modifier as it is now. Those that are up come first: a press is a
/// dictation only when nothing else is held.
fn as_they_are(down: &Down) -> impl Iterator<Item = (Key, bool)> + '_ {
    [false, true].into_iter().flat_map(move |pressed| {
        let these = MODIFIERS.iter();
        let these = these.filter(move |(code, _)| is_down(down, *code) == pressed);
        these.map(move |(_, key)| (*key, pressed))
    })
}

/// Hands on what the server tells, unless Ramble itself is typing.
struct Ear {
    line: Option<Sender<(Key, bool, Instant)>>,
    is_closed: bool,
}

static EAR: Mutex<Ear> = Mutex::new(Ear {
    line: None,
    is_closed: false,
});

fn ear() -> MutexGuard<'static, Ear> {
    EAR.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl Ear {
    fn hear(&self, keys: impl Iterator<Item = (Key, bool)>) {
        let at = Instant::now();
        if let Some(line) = self.line.as_ref().filter(|_| !self.is_closed) {
            for (key, pressed) in keys {
                let _ = line.send((key, pressed, at));
            }
        }
    }
}

/// How long the last key that Ramble typed may take to come back as a record.
const ECHO: Duration = Duration::from_millis(30);

/// While this lives, the keys are Ramble's own and nobody hears them.
pub struct OwnKeys(());

impl OwnKeys {
    pub fn begin() -> Self {
        let mut ear = ear();
        ear.is_closed = ear.line.is_some();
        OwnKeys(())
    }
}

impl Drop for OwnKeys {
    fn drop(&mut self) {
        if !ear().is_closed {
            return;
        }
        std::thread::sleep(ECHO);
        // Held while the server answers: a key that moves meanwhile is told
        // after the answer and not before it.
        let mut ear = ear();
        ear.is_closed = false;
        if let Some(down) = Hands::find().and_then(|hands| hands.down()) {
            ear.hear(as_they_are(&down));
        }
    }
}

/// The keys that are held while Ramble types, and whether by a hand.
pub struct Hands {
    server: RustConnection,
}

impl Hands {
    pub fn find() -> Option<Self> {
        let (server, _) = x11rb::connect(None).ok()?;
        Some(Hands { server })
    }

    fn down(&self) -> Option<Down> {
        Some(self.server.query_keymap().ok()?.reply().ok()?.keys)
    }

    /// The codes of the modifiers that are down, and whether each is a Control.
    /// By the layout and not by the place, for whoever moved them. Caps Lock
    /// and Num Lock are switches and not held.
    pub fn held(&self) -> Vec<(u8, bool)> {
        let held = || {
            let down = self.down()?;
            let map = self.server.get_modifier_mapping().ok()?.reply().ok()?;
            let each = usize::from(map.keycodes_per_modifier()).max(1);
            // The protocol's order: Shift, Lock, Control and Mod1 to Mod5, the
            // second of which has Num Lock.
            let rows = map.keycodes.chunks(each).enumerate();
            let rows = rows.filter(|(row, _)| ![1, 4].contains(row));
            let codes =
                rows.flat_map(|(row, codes)| codes.iter().map(move |code| (*code, row == 2)));
            Some(
                codes
                    .filter(|(code, _)| *code != 0 && is_down(&down, *code))
                    .collect(),
            )
        };
        held().unwrap_or_default()
    }

    /// Whether a hand holds this key and the server has it as up, because
    /// Ramble let it go to type.
    pub fn misses(&self, code: u8) -> bool {
        !self.down().is_none_or(|down| is_down(&down, code)) && self.is_by_hand(code)
    }

    /// Asks each keyboard for itself. The one that programs type with is none.
    fn is_by_hand(&self, code: u8) -> bool {
        let listed = xinput::list_input_devices(&self.server).ok();
        let Some(listed) = listed.and_then(|asked| asked.reply().ok()) else {
            return false;
        };
        let keyboards = listed
            .devices
            .iter()
            .zip(&listed.names)
            .filter(|(one, name)| {
                one.device_use == DeviceUse::IS_X_EXTENSION_KEYBOARD
                    && !String::from_utf8_lossy(&name.name).contains("XTEST")
            });
        let states = keyboards.filter_map(|(one, _)| {
            let asked = xinput::query_device_state(&self.server, one.device_id).ok()?;
            asked.reply().ok()
        });
        states.flat_map(|state| state.classes).any(
            |class| matches!(class.data, InputStateData::Key(state) if is_down(&state.keys, code)),
        )
    }
}

/// The keys in one record, in their order, and whether each went down.
fn transitions(record: &[u8]) -> impl Iterator<Item = (Key, bool)> + '_ {
    record
        .chunks_exact(EVENT)
        .filter_map(|event| match event[0] {
            KEY_PRESS_EVENT => Some((key(event[1]), true)),
            KEY_RELEASE_EVENT => Some((key(event[1]), false)),
            _ => None,
        })
}

/// Tells every key until the connection is lost, which is always an error.
pub fn listen(
    mut on_key: impl FnMut(Key, bool, Instant) + Send + 'static,
) -> Result<(), Box<dyn Error>> {
    let (server, _) = x11rb::connect(None)?;
    let context = server.generate_id()?;
    server
        .record_create_context(context, 0, &[CS::ALL_CLIENTS.into()], &[wanted()])?
        .check()?;
    let records = server.record_enable_context(context)?;

    // The time is taken on arrival, as in the Windows hook: what a key starts
    // can take as long as a recognition, and the next key waits for it.
    let (send, keys) = mpsc::channel();
    ear().line = Some(send);
    std::thread::spawn(move || {
        for (key, pressed, at) in keys {
            on_key(key, pressed, at);
        }
    });
    for record in records {
        let record = record?;
        if record.category == FROM_SERVER {
            ear().hear(transitions(&record.data));
        }
    }
    Err("the X server tells no more keys".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn event(kind: u8, code: u8) -> [u8; EVENT] {
        let mut event = [0; EVENT];
        event[..2].copy_from_slice(&[kind, code]);
        event
    }

    #[test]
    fn only_keys_are_asked_for() {
        let kinds = wanted().device_events;
        assert_eq!((kinds.first, kinds.last), (2, 3), "4 to 6 are the mouse");
    }

    #[test]
    fn a_record_is_read_key_by_key() {
        let record = [event(2, 105), event(2, 38), event(6, 0), event(3, 105)].concat();
        let keys: Vec<_> = transitions(&record).collect();
        let expected = [
            (Key::ControlRight, true),
            (Key::Other(38), true),
            (Key::ControlRight, false),
        ];
        assert_eq!(keys, expected);
        assert_eq!(transitions(&record[..EVENT - 1]).count(), 0);
        assert_eq!(transitions(&[]).count(), 0);
    }

    /// The keys that Ramble types are not the person's, and a key that moved
    /// meanwhile is known afterwards.
    #[test]
    fn nothing_is_heard_while_ramble_types_and_nothing_is_missed() {
        use crate::adapters::hotkey::{Hotkey, HotkeyTracker};
        use ramble_core::hotkey::Action;

        let (line, keys) = mpsc::channel();
        let mut ear = Ear {
            line: Some(line),
            is_closed: false,
        };
        let origin = Instant::now();
        let mut tracker = HotkeyTracker::new(Hotkey::RightControl);
        let mut actions = || -> Vec<Action> {
            let heard = keys
                .try_iter()
                .map(|(key, pressed, at): (Key, bool, Instant)| {
                    let at = at.saturating_duration_since(origin);
                    if pressed {
                        tracker.key_down(key, at)
                    } else {
                        tracker.key_up(key, at)
                    }
                });
            heard.filter(|action| *action != Action::None).collect()
        };
        let chord = [event(2, 37), event(2, 55), event(3, 55), event(3, 37)].concat();
        let mut down: Down = [0; 32];

        ear.hear(transitions(&event(2, 105)));
        assert_eq!(actions(), [Action::Press]);
        ear.is_closed = true;
        ear.hear(transitions(&chord));
        ear.is_closed = false;
        down[105 / 8] |= 1 << (105 % 8);
        ear.hear(as_they_are(&down));
        assert_eq!(actions(), [], "the hold goes on");

        // Let go while Ramble typed: the microphone may not stay open.
        ear.is_closed = true;
        ear.hear(transitions(&event(3, 105)));
        ear.is_closed = false;
        ear.hear(as_they_are(&[0; 32]));
        assert!(matches!(actions()[..], [Action::Release { .. }]));
    }

    #[test]
    fn each_side_of_a_modifier_is_a_key_of_its_own() {
        let keys = [37, 105, 50, 62, 64, 108, 133, 134].map(key);
        let expected = [
            Key::ControlLeft,
            Key::ControlRight,
            Key::ShiftLeft,
            Key::ShiftRight,
            Key::Alt,
            Key::AltGr,
            Key::MetaLeft,
            Key::MetaRight,
        ];
        assert_eq!(keys, expected);
        assert!(keys.iter().all(|key| key.is_modifier()));
    }
}
