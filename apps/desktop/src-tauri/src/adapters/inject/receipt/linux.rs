//! Read only the proposed span in an already accessible, focused text field.
//! No clipboard probe, simulated copy, activation of accessibility, or guess
//! at cursor movement. Without a local accessibility bus, offer words beside.
use super::{Position, Target};
use crate::adapters::inject::on_screen;
use gtk::gio;
use gtk::glib::{prelude::ToVariant, variant::ObjectPath, Variant};
use std::time::{Duration, Instant};

const ACCESSIBLE: &str = "org.a11y.atspi.Accessible";
const TEXT: &str = "org.a11y.atspi.Text";
const ROOT: &str = "/org/a11y/atspi/accessible/root";

#[derive(Clone)]
pub(super) struct Field {
    bus: gio::DBusConnection,
    name: String,
    path: String,
    pid: u32,
}

impl Field {
    fn call(&self, interface: &str, method: &str, args: Option<Variant>) -> Option<Variant> {
        self.bus
            .call_sync(
                Some(&self.name),
                &self.path,
                interface,
                method,
                args.as_ref(),
                None,
                gio::DBusCallFlags::NO_AUTO_START,
                60,
                gio::Cancellable::NONE,
            )
            .ok()
    }

    fn children(&self) -> Option<Vec<(String, ObjectPath)>> {
        let (children,) = self
            .call(ACCESSIBLE, "GetChildren", None)?
            .get::<(Vec<(String, ObjectPath)>,)>()?;
        Some(children)
    }

    fn pid_for(&self, name: &str) -> Option<u32> {
        let (pid,) = self
            .bus
            .call_sync(
                Some("org.freedesktop.DBus"),
                "/org/freedesktop/DBus",
                "org.freedesktop.DBus",
                "GetConnectionUnixProcessID",
                Some(&(name,).to_variant()),
                None,
                gio::DBusCallFlags::NO_AUTO_START,
                60,
                gio::Cancellable::NONE,
            )
            .ok()?
            .get::<(u32,)>()?;
        Some(pid)
    }

    fn is_active_window(&self) -> bool {
        self.call(ACCESSIBLE, "GetState", None)
            .and_then(|v| v.get::<(Vec<u32>,)>())
            .is_some_and(|(state,)| state.first().is_some_and(|bits| bits & (1 << 1) != 0))
    }

    fn is_focused(&self) -> bool {
        // AT-SPI editable and focused, restricted to plain text and entry.
        // Password fields have their own role and are never read.
        let mask = (1 << 7) | (1 << 12);
        self.call(ACCESSIBLE, "GetState", None)
            .and_then(|v| v.get::<(Vec<u32>,)>())
            .is_some_and(|(state,)| state.first().is_some_and(|bits| bits & mask == mask))
            && self
                .call(ACCESSIBLE, "GetRole", None)
                .and_then(|v| v.get::<(u32,)>())
                .is_some_and(|(role,)| matches!(role, 61 | 79))
    }

    /// Where every app that speaks of itself is listed.
    fn registry(pid: u32) -> Option<Self> {
        let session = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).ok()?;
        let (address,) = session
            .call_sync(
                Some("org.a11y.Bus"),
                "/org/a11y/bus",
                "org.a11y.Bus",
                "GetAddress",
                None,
                None,
                gio::DBusCallFlags::NO_AUTO_START,
                60,
                gio::Cancellable::NONE,
            )
            .ok()?
            .get::<(String,)>()?;
        if !address.starts_with("unix:") || address.contains(';') {
            return None;
        }
        let bus = gio::DBusConnection::for_address_sync(
            &address,
            gio::DBusConnectionFlags::AUTHENTICATION_CLIENT
                | gio::DBusConnectionFlags::MESSAGE_BUS_CONNECTION,
            None,
            gio::Cancellable::NONE,
        )
        .ok()?;
        Some(Self {
            bus,
            name: "org.a11y.atspi.Registry".into(),
            path: ROOT.into(),
            pid,
        })
    }

    pub fn focused(target: &Target) -> Option<Self> {
        let pid = on_screen(|x| x.number(target.active, x.atom(b"_NET_WM_PID")?))?;
        let mut field = Self::registry(pid)?;
        let until = Instant::now() + Duration::from_millis(100);
        for (name, root) in field.children()? {
            if Instant::now() >= until {
                break;
            }
            if !name.starts_with(':') || field.pid_for(&name) != Some(pid) {
                continue;
            }
            field.name = name;
            let mut queue = vec![root];
            for _ in 0..96 {
                if Instant::now() >= until {
                    return None;
                }
                let Some(path) = queue.pop() else { break };
                field.path = path.into();
                if field.is_focused() {
                    return Some(field);
                }
                for (owner, child) in field.children()?.into_iter().take(96) {
                    if owner == field.name {
                        queue.push(child);
                    }
                }
            }
        }
        None
    }

    fn at(&self, (name, path): (String, ObjectPath)) -> Self {
        Self {
            bus: self.bus.clone(),
            name,
            path: path.into(),
            pid: self.pid,
        }
    }

    fn property(&self, key: &str) -> Option<i32> {
        let (v,) = self
            .call(
                "org.freedesktop.DBus.Properties",
                "Get",
                Some((TEXT, key).to_variant()),
            )?
            .get::<(Variant,)>()?;
        v.get()
    }

    pub fn units(words: &str) -> Option<i32> {
        i32::try_from(words.chars().count()).ok()
    }

    pub fn position(&self) -> Option<Position> {
        if self.pid_for(&self.name)? != self.pid || !self.is_focused() {
            return None;
        }
        let (count,) = self.call(TEXT, "GetNSelections", None)?.get::<(i32,)>()?;
        let selection = match count {
            0 => None,
            1 => Some(
                self.call(TEXT, "GetSelection", Some((0i32,).to_variant()))?
                    .get()?,
            ),
            _ => return None,
        };
        Some(Position {
            length: self.property("CharacterCount")?,
            caret: self.property("CaretOffset")?,
            selection,
        })
    }

    pub fn matches(&self, start: i32, end: i32, words: &str) -> bool {
        self.call(TEXT, "GetText", Some((start, end).to_variant()))
            .and_then(|s| s.get::<(String,)>())
            .is_some_and(|(text,)| text == words)
    }

    pub fn select(&self, start: i32, end: i32) -> bool {
        self.call(TEXT, "AddSelection", Some((start, end).to_variant()))
            .and_then(|v| v.get::<(bool,)>())
            == Some((true,))
    }

    pub fn unselect(&self, _: i32) {
        let _ = self.call(TEXT, "RemoveSelection", Some((0i32,).to_variant()));
    }
}

/// The app whose window is in front, as it calls itself: a Wayland desktop tells
/// nobody else. Apps of GTK say it, and those are most terminals.
pub(in super::super) fn active_app() -> Option<String> {
    let registry = Field::registry(0)?;
    let until = Instant::now() + Duration::from_millis(100);
    let apps = registry.children()?.into_iter();
    let app = apps
        .take_while(|_| Instant::now() < until)
        .map(|app| registry.at(app))
        .find(|app| {
            let windows = app.children().unwrap_or_default().into_iter().take(32);
            windows
                .map(|window| app.at(window))
                .any(|window| window.is_active_window())
        })?;
    let (name,) = app
        .call(
            "org.freedesktop.DBus.Properties",
            "Get",
            Some((ACCESSIBLE, "Name").to_variant()),
        )?
        .get::<(Variant,)>()?;
    name.get()
}
