//! The tray's menu, in the order of the Mac's.
//!
//! What it shows is decided in plain types and put on by the thread of the
//! windows. A Linux panel gets its menu once, so the items are kept and only
//! ever changed.

use crate::adapters::microphone::{self, Microphones};
use crate::commands::action_error;
use crate::dictation::Dictation;
use crate::l10n::Words;
use crate::meetings::format::MeetingEndReason;
use crate::meetings::MeetingService;
use crate::runner::Runner;
use crate::take::{Block, Mark};
use crate::turns::{Line, Turns};
use crate::{keep_and_quit, microphones, present_settings, say_in_window};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::{AppHandle, Emitter, Manager, Wry};

/// Before the id of a microphone in the id of its row. Alone it is the row of
/// the system's own.
const MICROPHONE: &str = "microphone:";

/// The menu's items, kept so that their words can change with the language or
/// the app's state.
pub struct TrayMenu {
    status: MenuItem<Wry>,
    copy_last: MenuItem<Wry>,
    record: MenuItem<Wry>,
    record_both: MenuItem<Wry>,
    microphone: Submenu<Wry>,
    /// Only touched on the thread of the windows.
    microphones: Mutex<Vec<(Row, CheckMenuItem<Wry>)>>,
    only_my_voice: CheckMenuItem<Wry>,
    open: MenuItem<Wry>,
    settings: MenuItem<Wry>,
    quit: MenuItem<Wry>,
}

/// One microphone in the menu.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Row {
    /// Nothing is the system's own.
    id: Option<String>,
    name: String,
    is_ticked: bool,
    /// One that is not here keeps its tick, and cannot be picked.
    is_here: bool,
}

impl Row {
    fn is_the_same_item(&self, other: &Row) -> bool {
        (&self.id, &self.name, self.is_here) == (&other.id, &other.name, other.is_here)
    }
}

/// The system's own first, then what is here, then a chosen one that is not.
fn rows(now: &Microphones, system: &str) -> Vec<Row> {
    let row = |id: Option<&str>, name: &str, is_here| Row {
        is_ticked: id == now.chosen.as_deref(),
        id: id.map(str::to_string),
        name: name.to_string(),
        is_here,
    };
    let mut rows = vec![row(None, system, true)];
    let here = now.list.iter();
    rows.extend(here.map(|it| row(Some(&it.id), &it.name, true)));
    if !rows.iter().any(|it| it.is_ticked) {
        let gone = now.missing.as_deref().unwrap_or_default();
        rows.push(row(now.chosen.as_deref(), gone, false));
    }
    rows
}

/// A menu takes one ampersand for the mark of a key. A name can have one.
fn plain(name: &str) -> String {
    name.replace('&', "&&")
}

/// The ids of the words that depend on what the app does now.
fn status_words(only_my_voice: bool) -> &'static str {
    if only_my_voice {
        "tray.statusVoiceLock"
    } else {
        "tray.statusReady"
    }
}

fn record_both_words(is_recording: bool) -> &'static str {
    if is_recording {
        "tray.stopRecording"
    } else {
        "tray.recordBoth"
    }
}

/// Build the menu. [`speak`] gives it its words.
pub fn build(app: &AppHandle) -> tauri::Result<Menu<Wry>> {
    let item = |id: &str, enabled| MenuItem::with_id(app, id, "", enabled, None::<&str>);
    let line = || PredefinedMenuItem::separator(app);
    let menu = TrayMenu {
        status: item("status", false)?,
        copy_last: item("copy_last", true)?,
        record: item("record", true)?,
        record_both: item("record_meeting", true)?,
        microphone: Submenu::with_id(app, "microphone", "", true)?,
        microphones: Mutex::default(),
        only_my_voice: CheckMenuItem::with_id(app, "only_my_voice", "", true, false, None::<&str>)?,
        open: item("open", true)?,
        settings: item("settings", true)?,
        quit: item("quit", true)?,
    };
    let whole = Menu::with_items(
        app,
        &[
            &menu.status,
            &menu.copy_last,
            &line()?,
            &menu.record,
            &menu.record_both,
            &menu.microphone,
            &menu.only_my_voice,
            &line()?,
            &menu.open,
            &menu.settings,
            &line()?,
            &menu.quit,
        ],
    )?;
    app.manage(menu);
    speak(app);
    look_for_microphones(app);
    Ok(whole)
}

/// Say everything again, in the language chosen now and as things are now.
pub fn speak(app: &AppHandle) {
    let only_my_voice = app
        .try_state::<Arc<Dictation>>()
        .is_some_and(|dictation| dictation.voice_lock().is_on());
    let is_recording = app
        .try_state::<Arc<MeetingService>>()
        .is_some_and(|meetings| meetings.is_recording());
    on_the_menu(app, move |_, menu, words| {
        let say = |id| words.line(id, &[]);
        let _ = menu.status.set_text(say(status_words(only_my_voice)));
        let _ = menu.copy_last.set_text(say("tray.copyLast"));
        let _ = menu.record.set_text(say("tray.record"));
        // One recording at a time.
        let _ = menu.record.set_enabled(!is_recording);
        let _ = menu
            .record_both
            .set_text(say(record_both_words(is_recording)));
        let _ = menu.microphone.set_text(say("tray.microphone"));
        let _ = menu.only_my_voice.set_text(say("tray.onlyMyVoice"));
        let _ = menu.only_my_voice.set_checked(only_my_voice);
        let _ = menu.open.set_text(say("tray.open"));
        let _ = menu.settings.set_text(say("settings"));
        let _ = menu.quit.set_text(say("tray.quit"));
        if let Some((system, item)) = menu.lock().first_mut() {
            system.name = say("tray.systemDefault");
            let _ = item.set_text(&system.name);
        }
    });
}

impl TrayMenu {
    fn lock(&self) -> std::sync::MutexGuard<'_, Vec<(Row, CheckMenuItem<Wry>)>> {
        self.microphones
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn put(&self, app: &AppHandle, rows: Vec<Row>) {
        let mut shown = self.lock();
        let is_the_same = shown.len() == rows.len()
            && shown
                .iter()
                .zip(&rows)
                .all(|((old, _), new)| old.is_the_same_item(new));
        if !is_the_same {
            for (_, item) in shown.drain(..) {
                let _ = self.microphone.remove(&item);
            }
            for row in &rows {
                let id = format!("{MICROPHONE}{}", row.id.as_deref().unwrap_or_default());
                let name = plain(&row.name);
                let item = CheckMenuItem::with_id(app, id, name, row.is_here, false, None::<&str>);
                if let Ok(item) = item {
                    let _ = self.microphone.append(&item);
                    shown.push((row.clone(), item));
                }
            }
        }
        // Always: a click turns its tick by itself, whatever came of it.
        for (row, item) in shown.iter() {
            let is_ticked = rows.iter().any(|it| it.id == row.id && it.is_ticked);
            let _ = item.set_checked(is_ticked);
        }
    }
}

fn on_the_menu(
    app: &AppHandle,
    change: impl FnOnce(&AppHandle, &TrayMenu, &Words) + Send + 'static,
) {
    let main_app = app.clone();
    let _ = app.run_on_main_thread(move || {
        if let (Some(menu), Some(words)) = (
            main_app.try_state::<TrayMenu>(),
            main_app.try_state::<Words>(),
        ) {
            change(&main_app, &menu, &words);
        }
    });
}

/// Show these microphones, with the tick at the chosen one.
pub fn show_microphones(app: &AppHandle, now: Microphones) {
    on_the_menu(app, move |app, menu, words| {
        menu.put(app, rows(&now, &words.line("tray.systemDefault", &[])));
    });
}

/// The microphone is being opened, or it hears. The sound system has nothing
/// better to do then.
fn is_hearing(block: &Block) -> bool {
    matches!(
        block,
        Block::Take {
            mark: Mark::Starting | Mark::Recording | Mark::HandsFree,
            ..
        }
    )
}

/// Look which microphones there are, beside whoever asks, once the dictation
/// key is not held.
pub fn look_for_microphones(app: &AppHandle) {
    static WAITING: AtomicBool = AtomicBool::new(false);
    static LOOKING: Mutex<()> = Mutex::new(());
    if WAITING.swap(true, Ordering::SeqCst) {
        return;
    }
    let app = app.clone();
    std::thread::spawn(move || {
        while app
            .try_state::<Arc<Runner>>()
            .is_some_and(|runner| is_hearing(&runner.block()))
        {
            std::thread::sleep(Duration::from_millis(200));
        }
        // One after another, so that the last look is the one that is shown.
        let _turn = LOOKING
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        WAITING.store(false, Ordering::SeqCst);
        show_microphones(&app, microphone::now());
    });
}

/// Open the window for something only a page can do.
fn ask_the_page(app: &AppHandle, what: &str) {
    present_settings(app);
    let _ = app.emit_to("main", "tray-asks", what);
}

/// Something in the menu was clicked.
pub fn clicked(app: &AppHandle, id: &str) {
    match id {
        "copy_last" => beside(app, Line::Words, copy_last),
        "record" => ask_the_page(app, "record"),
        "record_meeting" => beside(app, Line::Sound, record_both),
        "only_my_voice" => beside(app, Line::Sound, turn_only_my_voice),
        "open" => present_settings(app),
        "settings" => ask_the_page(app, "settings"),
        "quit" => keep_and_quit(app),
        _ => {
            if let Some(id) = id.strip_prefix(MICROPHONE) {
                let id = Some(id.to_string()).filter(|id| !id.is_empty());
                beside(app, Line::Sound, move |app| {
                    pick_microphone(app, id.as_deref())
                });
            }
        }
    }
}

/// Do `work` in its line. A click must not hold up the windows.
fn beside(app: &AppHandle, line: Line, work: impl FnOnce(&AppHandle) + Send + 'static) {
    let for_work = app.clone();
    app.state::<Turns>().take(line, move || work(&for_work));
}

fn copy_last(app: &AppHandle) {
    let Some(text) = app.state::<Arc<Dictation>>().last_dictation_text() else {
        // Nothing to copy: the window shows that there is nothing.
        return present_settings(app);
    };
    if let Err(error) = crate::adapters::inject::copy(&text) {
        say_in_window(app, action_error("error.copy", &error));
    }
}

fn record_both(app: &AppHandle) {
    let meetings = app.state::<Arc<MeetingService>>();
    let result = if meetings.is_recording() {
        let changed = crate::commands::meetings_changed(app);
        meetings
            .stop(MeetingEndReason::StoppedByUser, changed)
            .map(|_| ())
    } else {
        if let Some(game) = app.try_state::<Arc<crate::voice_game::VoiceGame>>() {
            game.halt(None);
        }
        let lost = crate::commands::microphone_lost(app);
        meetings.start(true, lost).map(|_| ())
    };
    let _ = app.emit("meetings-changed", ());
    crate::tray::speak(app);
    if let Err(error) = result {
        say_in_window(app, action_error("error.meeting", &error));
    }
}

/// What a click on "Only me" does.
#[derive(Debug, PartialEq, Eq)]
enum OnlyMyVoice {
    /// Nobody can be told apart yet, and the page teaches it.
    Teach,
    Turn(bool),
}

fn only_my_voice(is_known: bool, is_on: bool) -> OnlyMyVoice {
    if is_known {
        OnlyMyVoice::Turn(!is_on)
    } else {
        OnlyMyVoice::Teach
    }
}

fn turn_only_my_voice(app: &AppHandle) {
    let dictation = app.state::<Arc<Dictation>>();
    let voice = dictation.voice_lock();
    let status = voice.status_for_device(None, None);
    let click = only_my_voice(status.profile_ready && status.model_ready, voice.is_on());
    let turned = match click {
        OnlyMyVoice::Teach => Ok(()),
        OnlyMyVoice::Turn(on) => voice.set_enabled(on).inspect(|()| {
            dictation.audience_changed();
            crate::said::clear_live_words(app);
        }),
    };
    // Also where nothing changed: the click has turned the tick by itself.
    crate::tray::speak(app);
    if let Err(error) = turned {
        return say_in_window(app, action_error("error.voiceLock", &error));
    }
    if click == OnlyMyVoice::Teach {
        return ask_the_page(app, "voice");
    }
    let status = crate::commands::current_voice_lock_status(&dictation);
    let _ = app.emit_to("main", "voice-lock-changed", status);
}

fn pick_microphone(app: &AppHandle, id: Option<&str>) {
    let (now, problem) = match microphones::keep(app, id) {
        Ok(now) => (now, None),
        Err(problem) => (microphone::now(), Some(problem)),
    };
    show_microphones(app, now.clone());
    let _ = app.emit_to("main", "microphones-changed", now);
    if let Some(problem) = problem {
        say_in_window(app, problem);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::microphone::Choice;
    use crate::take::Ending;

    fn now(chosen: Option<&str>, missing: Option<&str>) -> Microphones {
        let list = [("built-in", "Built-in Audio"), ("yeti", "Blue Yeti")];
        Microphones {
            chosen: chosen.map(str::to_string),
            missing: missing.map(str::to_string),
            in_use: None,
            list: list
                .map(|(id, name)| Choice {
                    id: id.into(),
                    name: name.into(),
                })
                .into(),
        }
    }

    /// Each row as a person sees it.
    fn seen(now: &Microphones) -> Vec<String> {
        rows(now, "System default")
            .into_iter()
            .map(|row| {
                let tick = if row.is_ticked { "✓ " } else { "" };
                let gone = if row.is_here { "" } else { " (grey)" };
                format!("{tick}{}{gone}", row.name)
            })
            .collect()
    }

    #[test]
    fn the_tick_is_at_the_chosen_microphone() {
        assert_eq!(
            seen(&now(None, None)),
            ["✓ System default", "Built-in Audio", "Blue Yeti"]
        );
        assert_eq!(
            seen(&now(Some("yeti"), None)),
            ["System default", "Built-in Audio", "✓ Blue Yeti"]
        );
    }

    /// Without its row nothing would be ticked, as if nothing were chosen.
    #[test]
    fn a_chosen_one_that_is_gone_keeps_its_row() {
        assert_eq!(
            seen(&now(Some("snowball"), Some("Snowball"))),
            [
                "System default",
                "Built-in Audio",
                "Blue Yeti",
                "✓ Snowball (grey)"
            ]
        );
        // This one is here and would not open.
        assert_eq!(
            seen(&now(Some("yeti"), Some("Blue Yeti"))),
            ["System default", "Built-in Audio", "✓ Blue Yeti"]
        );
    }

    /// Moving the tick leaves the items alone; anything else needs new ones.
    #[test]
    fn a_choice_makes_no_new_items() {
        let same = |one: &Microphones, other: &Microphones| {
            let (one, other) = (rows(one, "System default"), rows(other, "System default"));
            one.len() == other.len()
                && one
                    .iter()
                    .zip(&other)
                    .all(|(one, other)| one.is_the_same_item(other))
        };
        assert!(same(&now(None, None), &now(Some("yeti"), None)));
        assert!(!same(&now(None, None), &now(Some("gone"), Some("Gone"))));
    }

    #[test]
    fn an_ampersand_in_a_name_stays_one() {
        assert_eq!(plain("Bang & Olufsen"), "Bang && Olufsen");
    }

    #[test]
    fn the_sound_system_is_left_alone_while_the_key_is_held() {
        let take = |mark| is_hearing(&Block::take(mark, Duration::from_secs(1)));
        assert!(take(Mark::Starting) && take(Mark::Recording) && take(Mark::HandsFree));
        assert!(!take(Mark::Closed) && !take(Mark::Working));
        assert!(!is_hearing(&Block::Hidden));
        assert!(!is_hearing(&Block::Ending {
            ending: Ending::Pasted
        }));
    }

    #[test]
    fn only_my_voice_turns_on_what_is_known_and_teaches_what_is_not() {
        assert_eq!(only_my_voice(true, false), OnlyMyVoice::Turn(true));
        assert_eq!(only_my_voice(true, true), OnlyMyVoice::Turn(false));
        assert_eq!(only_my_voice(false, false), OnlyMyVoice::Teach);
    }

    #[test]
    fn what_starts_a_recording_ends_it() {
        assert_eq!(record_both_words(false), "tray.recordBoth");
        assert_eq!(record_both_words(true), "tray.stopRecording");
    }

    /// Every word of the menu is in the English table: one that is not would
    /// show its id.
    #[test]
    fn the_menu_has_its_words() {
        let source = include_str!("tray_menu.rs");
        let menu = source.split("#[cfg(test)]").next().unwrap();
        let english = include_str!("../l10n/en.json");
        let ids = menu.split('"').filter(|it| it.starts_with("tray."));
        let mut count = 0;
        for id in ids {
            count += 1;
            assert!(english.contains(&format!("\"{id}\"")), "{id}");
        }
        assert!(count >= 10, "{count}");
    }
}
