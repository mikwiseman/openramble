//! Whether this desktop shows tray icons at all.
//!
//! Creating the icon succeeds everywhere, also under GNOME, which has no tray:
//! there nobody sees it, and the window has to offer what the menu would.

use gtk::gio;
use gtk::glib::prelude::ToVariant;
use x11rb::connection::Connection;
use x11rb::protocol::xproto::ConnectionExt;

/// Someone takes the icon: a panel that hosts status items, or the older tray
/// that X11 desktops embed icons in, which the icon falls back to.
pub fn is_there() -> bool {
    has_status_items().unwrap_or(false) || has_x11_tray().unwrap_or(false)
}

fn has_status_items() -> Option<bool> {
    let bus = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).ok()?;
    let answer = bus.call_sync(
        Some("org.freedesktop.DBus"),
        "/org/freedesktop/DBus",
        "org.freedesktop.DBus",
        "NameHasOwner",
        Some(&("org.kde.StatusNotifierWatcher",).to_variant()),
        None,
        gio::DBusCallFlags::NONE,
        500,
        gio::Cancellable::NONE,
    );
    answer.ok()?.get::<(bool,)>().map(|(is_owned,)| is_owned)
}

fn has_x11_tray() -> Option<bool> {
    let (server, screen) = x11rb::connect(None).ok()?;
    debug_assert!(screen < server.setup().roots.len());
    let name = format!("_NET_SYSTEM_TRAY_S{screen}");
    let atom = server.intern_atom(false, name.as_bytes()).ok()?;
    let atom = atom.reply().ok()?.atom;
    let owner = server.get_selection_owner(atom).ok()?.reply().ok()?.owner;
    Some(owner != x11rb::NONE)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Run with its own bus and display, as `dbus-run-session -- xvfb-run`
    /// gives them: there is no tray until something offers one.
    #[test]
    #[ignore = "needs an empty session bus and an empty X display"]
    fn a_desktop_without_a_tray_is_seen_and_one_with_a_tray_too() {
        assert_eq!(has_status_items(), Some(false));
        assert_eq!(has_x11_tray(), Some(false));
        assert!(!is_there());

        let bus = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).unwrap();
        bus.call_sync(
            Some("org.freedesktop.DBus"),
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "RequestName",
            Some(&("org.kde.StatusNotifierWatcher", 4u32).to_variant()),
            None,
            gio::DBusCallFlags::NONE,
            500,
            gio::Cancellable::NONE,
        )
        .unwrap();
        assert!(is_there());
    }
}
