//! The keys of an X11 session, and nothing else of it.
//!
//! The RECORD extension tells a program about every event of the kinds it asks
//! for. Only the press and the release of a key are asked for: whoever asks for
//! the mouse as well is woken by each of its moves, all day.
//!
//! The server reports every release, also while another program has grabbed the
//! keyboard and when a keyboard goes away with a key down. So a held key is not
//! asked about here, as it has to be on Windows.

use super::hotkey::Key;
use std::error::Error;
use std::sync::mpsc;
use std::time::Instant;
use x11rb::connection::Connection;
use x11rb::protocol::record::{ConnectionExt, Range, Range8, CS};
use x11rb::protocol::xproto::{KEY_PRESS_EVENT, KEY_RELEASE_EVENT};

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

/// The physical key: X11 numbers them the same on every keyboard, whatever
/// layout is chosen.
fn key(code: u8) -> Key {
    match code {
        37 => Key::ControlLeft,
        105 => Key::ControlRight,
        50 => Key::ShiftLeft,
        62 => Key::ShiftRight,
        64 => Key::Alt,
        108 => Key::AltGr,
        133 => Key::MetaLeft,
        134 => Key::MetaRight,
        _ => Key::Other(code.into()),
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
    std::thread::spawn(move || {
        for (key, pressed, at) in keys {
            on_key(key, pressed, at);
        }
    });
    for record in records {
        let record = record?;
        if record.category == FROM_SERVER {
            let at = Instant::now();
            for (key, pressed) in transitions(&record.data) {
                let _ = send.send((key, pressed, at));
            }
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
