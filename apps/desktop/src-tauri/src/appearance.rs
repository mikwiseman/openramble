//! Light or dark: what the person chose for the app, or the desktop's own.
//!
//! The page keeps the choice and tells it here when it starts, so that the
//! title bar and the window's ground wear what the page wears. The tray stands
//! on the desktop's bar and always follows the desktop.

use crate::dictation::Dictation;
use crate::tray::Tray;
use serde::Deserialize;
use std::sync::{Arc, Mutex};
use tauri::{Manager, Theme};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Appearance {
    #[default]
    System,
    Light,
    Dark,
}

impl Appearance {
    /// The style that was asked for, whatever the desktop's is.
    fn own(self) -> Option<Theme> {
        match self {
            Appearance::System => None,
            Appearance::Light => Some(Theme::Light),
            Appearance::Dark => Some(Theme::Dark),
        }
    }
}

#[derive(Debug, Clone, Copy, Default)]
struct Styles {
    choice: Appearance,
    /// As last heard. On Linux a window that was given a style of its own no
    /// longer knows the desktop's.
    desktop: Option<Theme>,
}

impl Styles {
    fn worn(self) -> Option<Theme> {
        self.choice.own().or(self.desktop)
    }
}

/// What the window wears, kept by the app.
#[derive(Default)]
pub struct Look(Mutex<Styles>);

impl Look {
    fn change(&self, change: impl FnOnce(&mut Styles)) -> Styles {
        let mut styles = self
            .0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        change(&mut styles);
        *styles
    }
}

/// The title bar, the web view and the window's ground follow the page.
#[tauri::command]
pub fn set_appearance(app: tauri::AppHandle, appearance: Appearance) {
    let styles = app.state::<Look>().change(|it| it.choice = appearance);
    wear(&app, styles);
}

/// The window is there. It wears the desktop's style until the page says more.
pub fn start(app: &tauri::AppHandle, desktop: Option<Theme>) {
    let styles = app.state::<Look>().change(|it| it.desktop = desktop);
    paint(app, styles.worn());
    #[cfg(target_os = "linux")]
    linux::follow(app);
}

/// A window changed its style. The main one does so for the desktop, or for
/// the person's choice; the take block only for the desktop.
pub fn changed(app: &tauri::AppHandle, window: &str, theme: Theme) {
    let is_main = window == "main";
    let styles = app.state::<Look>().change(|it| {
        if !is_main || it.choice == Appearance::System {
            it.desktop = Some(theme);
        }
    });
    if is_main {
        paint(app, styles.worn());
    }
    if let (Some(tray), Some(desktop)) = (app.try_state::<Tray>(), styles.desktop) {
        tray.follow_theme(app, desktop);
    }
}

fn wear(app: &tauri::AppHandle, styles: Styles) {
    let Some(main) = app.get_webview_window("main") else {
        return;
    };
    if cfg!(target_os = "linux") {
        // GTK takes "no style" for light, whatever the desktop is. The ground
        // waits until the style is on: see `linux::follow`.
        let _ = main.set_theme(styles.worn());
    } else {
        let own = styles.choice.own();
        let _ = main.set_theme(own);
        paint(app, own.or(main.theme().ok()));
    }
}

fn paint(app: &tauri::AppHandle, style: Option<Theme>) {
    let Some(main) = app.get_webview_window("main") else {
        return;
    };
    let solid = app
        .try_state::<Arc<Dictation>>()
        .is_some_and(|it| it.preferences().get().solid_surfaces);
    crate::apply_surface(&main, style, solid);
}

/// GTK has one style for the whole app, and the window library sets it to the
/// desktop's whenever that changes, without a word to the app. So the desktop
/// is asked here, and a style that was chosen is put back.
#[cfg(target_os = "linux")]
mod linux {
    use super::{paint, wear, Appearance, Look};
    use crate::tray::Tray;
    use gtk::gio;
    use gtk::glib::Variant;
    use gtk::prelude::GtkSettingsExt;
    use tauri::{Manager, Theme};

    pub fn follow(app: &tauri::AppHandle) {
        if let Some(settings) = gtk::Settings::default() {
            let app = app.clone();
            settings.connect_gtk_application_prefer_dark_theme_notify(move |settings| {
                let is_dark = settings.is_gtk_application_prefer_dark_theme();
                // Not before: the web view forgets its ground with its style.
                let on = if is_dark { Theme::Dark } else { Theme::Light };
                paint(&app, Some(on));
                let own = app.state::<Look>().change(|_| ()).choice.own();
                if own.is_some_and(|own| own != on) {
                    // This comes back here.
                    settings.set_gtk_application_prefer_dark_theme(!is_dark);
                }
            });
        }
        let app = app.clone();
        gio::bus_get(
            gio::BusType::Session,
            gio::Cancellable::NONE,
            move |bus| match bus {
                Ok(bus) => listen(&app, bus),
                Err(error) => eprintln!("Light and dark are not followed: {error}"),
            },
        );
    }

    fn listen(app: &tauri::AppHandle, bus: gio::DBusConnection) {
        let for_signal = app.clone();
        bus.signal_subscribe(
            Some("org.freedesktop.portal.Desktop"),
            Some("org.freedesktop.portal.Settings"),
            Some("SettingChanged"),
            Some("/org/freedesktop/portal/desktop"),
            Some("org.freedesktop.appearance"),
            gio::DBusSignalFlags::NONE,
            move |_, _, _, _, _, said| {
                if let Some(theme) = style(said) {
                    desktop_changed(&for_signal, theme);
                }
            },
        );
        // Without it the connection closes, and nothing is heard any more.
        app.manage(bus);
    }

    fn desktop_changed(app: &tauri::AppHandle, theme: Theme) {
        let styles = app.state::<Look>().change(|it| it.desktop = Some(theme));
        if styles.choice == Appearance::System {
            wear(app, styles);
        }
        if let Some(tray) = app.try_state::<Tray>() {
            tray.follow_theme(app, theme);
        }
    }

    /// Which style the portal's news speak of, if they do.
    pub fn style(said: &Variant) -> Option<Theme> {
        let (_, key, value) = said.get::<(String, String, Variant)>()?;
        if key != "color-scheme" {
            return None;
        }
        // 1 prefers dark, 2 prefers light, and 0 has no wish.
        Some(match value.get::<u32>()? {
            1 => Theme::Dark,
            _ => Theme::Light,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_choice_is_worn_and_the_desktop_only_without_one() {
        for desktop in [None, Some(Theme::Light), Some(Theme::Dark)] {
            let worn = |choice| Styles { choice, desktop }.worn();
            assert_eq!(worn(Appearance::Light), Some(Theme::Light));
            assert_eq!(worn(Appearance::Dark), Some(Theme::Dark));
            assert_eq!(worn(Appearance::System), desktop);
        }
    }

    #[test]
    fn the_page_says_it_in_three_words() {
        for (said, meant) in [
            ("system", Appearance::System),
            ("light", Appearance::Light),
            ("dark", Appearance::Dark),
        ] {
            let read: Appearance = serde_json::from_value(said.into()).unwrap();
            assert_eq!(read, meant);
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn the_desktop_says_light_or_dark_through_the_portal() {
        use gtk::glib::prelude::ToVariant;
        let said = |key: &str, value: gtk::glib::Variant| {
            linux::style(&("org.freedesktop.appearance", key, value).to_variant())
        };
        assert_eq!(said("color-scheme", 1u32.to_variant()), Some(Theme::Dark));
        assert_eq!(said("color-scheme", 2u32.to_variant()), Some(Theme::Light));
        assert_eq!(said("color-scheme", 0u32.to_variant()), Some(Theme::Light));
        assert_eq!(said("contrast", 1u32.to_variant()), None);
        assert_eq!(said("color-scheme", "dark".to_variant()), None);
    }
}
