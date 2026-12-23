//! The microphone the person chose, for the page and for the tray.
//!
//! [`crate::adapters::microphone`] finds and opens them. Here is the choice:
//! where it is kept, and who is told.

use crate::adapters::microphone::{self, Choice, Microphones};
use crate::commands::action_error;
use crate::dictation::Dictation;
use crate::l10n::Line;
use crate::tray_menu;
use std::sync::Arc;
use tauri::Manager;

/// The microphones of this computer, and which one hears.
#[tauri::command]
pub fn microphones(app: tauri::AppHandle) -> Microphones {
    let now = microphone::now();
    tray_menu::show_microphones(&app, now.clone());
    now
}

/// Hear through this one from the next take on, or through the system's own.
#[tauri::command]
pub fn set_microphone(app: tauri::AppHandle, id: Option<String>) -> Result<Microphones, Line> {
    let now = keep(&app, id.as_deref())?;
    tray_menu::show_microphones(&app, now.clone());
    Ok(now)
}

/// Keep the choice, and answer with how it is afterwards.
pub fn keep(app: &tauri::AppHandle, id: Option<&str>) -> Result<Microphones, Line> {
    if let Some(choice) = picked(id, || microphone::now().list) {
        app.state::<Arc<Dictation>>()
            .preferences()
            .update(|it| it.microphone.clone_from(&choice))
            .map_err(|error| action_error("error.settings", &error))?;
        microphone::choose(choice);
    }
    Ok(microphone::now())
}

/// What to keep for `id`. Nothing when that one is not here: it was unplugged
/// since the list was shown, and the next list says so.
fn picked(id: Option<&str>, list: impl FnOnce() -> Vec<Choice>) -> Option<Option<Choice>> {
    match id {
        None => Some(None),
        Some(id) => list().into_iter().find(|it| it.id == id).map(Some),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_microphone_that_is_here_can_be_picked() {
        let yeti = Choice {
            id: "pulseaudio:yeti".into(),
            name: "Blue Yeti".into(),
        };
        let list = || vec![yeti.clone()];
        assert_eq!(picked(Some(&yeti.id), list), Some(Some(yeti.clone())));
        assert_eq!(picked(Some("pulseaudio:gone"), list), None);
        // The system's own is always there, and nobody has to be asked for it.
        assert_eq!(picked(None, || unreachable!()), Some(None));
    }

    /// The page reads these names, and the file keeps the same ones.
    #[test]
    fn the_page_gets_what_it_was_promised() {
        let yeti = Choice {
            id: "yeti".into(),
            name: "Blue Yeti".into(),
        };
        let now = Microphones {
            chosen: Some("snowball".into()),
            missing: Some("Snowball".into()),
            in_use: Some("Blue Yeti".into()),
            list: vec![yeti],
        };
        assert_eq!(
            serde_json::to_value(now).unwrap(),
            serde_json::json!({
                "chosen": "snowball",
                "missing": "Snowball",
                "inUse": "Blue Yeti",
                "list": [{ "id": "yeti", "name": "Blue Yeti" }],
            })
        );
    }
}
