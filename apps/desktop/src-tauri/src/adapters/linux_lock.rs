//! Whether the screen is locked, as far as Linux tells.

use gtk::gio;
use gtk::glib::{variant::ToVariant, Variant};
use x11rb::connection::Connection;
use x11rb::protocol::xproto::{ConnectionExt, CreateWindowAux, GrabMode, GrabStatus, WindowClass};

/// The system knows it, as with GNOME and KDE, or another program holds the
/// keyboard, as a locker on X11 does. A locker on Wayland that tells the system
/// nothing (swaylock) is not seen.
pub fn is_locked() -> bool {
    system_says_so().unwrap_or(false) || keyboard_is_held().unwrap_or(false)
}

fn system_says_so() -> Option<bool> {
    let bus = gio::bus_get_sync(gio::BusType::System, gio::Cancellable::NONE).ok()?;
    let answer = bus.call_sync(
        Some("org.freedesktop.login1"),
        "/org/freedesktop/login1/session/auto",
        "org.freedesktop.DBus.Properties",
        "Get",
        Some(&("org.freedesktop.login1.Session", "LockedHint").to_variant()),
        None,
        gio::DBusCallFlags::NO_AUTO_START,
        500,
        gio::Cancellable::NONE,
    );
    let (is_locked,) = answer.ok()?.get::<(Variant,)>()?;
    is_locked.get()
}

fn keyboard_is_held() -> Option<bool> {
    let (server, screen) = x11rb::connect(None).ok()?;
    let root = server.setup().roots.get(screen)?.root;
    // A window that is not on the screen cannot get the keyboard. So asking for
    // it takes the keyboard from nobody, and the answer says who has it.
    let window = server.generate_id().ok()?;
    let (kind, looks) = (WindowClass::INPUT_ONLY, CreateWindowAux::new());
    server
        .create_window(0, window, root, 0, 0, 1, 1, 0, kind, 0, &looks)
        .ok()?;
    let mode = GrabMode::ASYNC;
    let asked = server.grab_keyboard(false, window, x11rb::CURRENT_TIME, mode, mode);
    let answer = asked.ok()?.reply().ok()?;
    Some(answer.status == GrabStatus::ALREADY_GRABBED)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Run with a display of its own, as `xvfb-run` gives it.
    #[test]
    #[ignore = "needs an empty X display"]
    fn a_locker_that_holds_the_keyboard_is_seen() {
        assert_eq!(keyboard_is_held(), Some(false));
        assert_eq!(keyboard_is_held(), Some(false), "asking takes nothing");
        let (locker, screen) = x11rb::connect(None).unwrap();
        let root = locker.setup().roots[screen].root;
        let mode = GrabMode::ASYNC;
        let held = locker.grab_keyboard(false, root, x11rb::CURRENT_TIME, mode, mode);
        assert_eq!(held.unwrap().reply().unwrap().status, GrabStatus::SUCCESS);
        assert!(is_locked());
        drop(locker);
    }
}
