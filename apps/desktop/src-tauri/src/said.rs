//! What was said, as the window's list has it: how long each dictation is, and
//! what happens when dictations and recordings are deleted.
//!
//! Deleting is one click and asks nothing, so it can be taken back for ten
//! seconds. Until then every file stays where it is, and whatever lists,
//! searches, counts or continues leaves out what [`JustDeleted`] names. Nothing
//! of this is written down: a crash inside the ten seconds brings them back.

use crate::adapters::player::{Player, Sound};
use crate::commands::action_error;
use crate::dictation::Dictation;
use crate::l10n::Line;
use crate::meetings::{MeetingService, MeetingStatus};
use crate::runner::Runner;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use tauri::{Emitter, Manager, State};

/// For so long what was deleted can come back. The Mac's `JustDeleted.lasts`.
const LASTS: Duration = Duration::from_secs(10);

/// What was deleted a moment ago, by its name in the list.
#[derive(Default)]
pub struct JustDeleted {
    left_out: Mutex<LeftOut>,
    /// Held while files are removed, so that whoever leaves waits for it.
    removing: Mutex<()>,
}

#[derive(Default)]
struct LeftOut {
    can_come_back: Vec<String>,
    /// Their time is over, and their files are still there.
    going: Vec<String>,
    /// Counts the deletions, so that the ten seconds of one never end the next.
    turn: u64,
}

impl JustDeleted {
    /// Whether whoever looks for this one finds nothing.
    pub fn has(&self, id: &str) -> bool {
        let left_out = self.left_out();
        let mut both = left_out.can_come_back.iter().chain(&left_out.going);
        both.any(|one| one == id)
    }

    /// The same for a whole list: asked once, and not for every row.
    pub fn all(&self) -> HashSet<String> {
        let left_out = self.left_out();
        let both = left_out.can_come_back.iter().chain(&left_out.going);
        both.cloned().collect()
    }

    /// Leave these out from now on. What was deleted before them can no longer
    /// come back. The number is for `end`.
    pub fn hide(&self, ids: Vec<String>) -> u64 {
        let mut left_out = self.left_out();
        let before = std::mem::replace(&mut left_out.can_come_back, ids);
        left_out.going.extend(before);
        left_out.turn += 1;
        left_out.turn
    }

    /// Undo.
    pub fn put_back(&self) -> Vec<String> {
        std::mem::take(&mut self.left_out().can_come_back)
    }

    /// The time of the deletion `turn` is over, or with `None` of any. `false`
    /// when there is nothing whose time could be.
    pub fn end(&self, turn: Option<u64>) -> bool {
        let mut left_out = self.left_out();
        if turn.is_some_and(|turn| turn != left_out.turn) || left_out.can_come_back.is_empty() {
            return false;
        }
        let over = std::mem::take(&mut left_out.can_come_back);
        left_out.going.extend(over);
        true
    }

    /// Have `remove` take away the files of everything whose time is over. What
    /// it could not remove stands in the lists again after it.
    pub fn remove<E>(&self, remove: impl FnOnce(&[String]) -> Result<(), E>) -> Result<(), E> {
        let _one_at_a_time = self
            .removing
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let going = self.left_out().going.clone();
        if going.is_empty() {
            return Ok(());
        }
        let done = remove(&going);
        self.left_out().going.drain(..going.len());
        done
    }

    fn left_out(&self) -> MutexGuard<'_, LeftOut> {
        self.left_out
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Remove for good what can no longer come back.
fn remove_deleted(dictation: &Dictation, meetings: &MeetingService) -> Result<(), String> {
    dictation.roadmap().just_deleted().remove(|ids| {
        let (recordings, dictations): (Vec<_>, Vec<_>) = ids
            .iter()
            .map(String::as_str)
            .partition(|id| meetings.store().is_published(id));
        let mut done = dictation
            .delete(&dictations)
            .map_err(|error| error.to_string());
        for id in recordings {
            done = done.and(meetings.delete(id));
        }
        done
    })
}

/// The app leaves: nobody can press Undo any more.
pub fn end_before_leaving(dictation: &Dictation, meetings: &MeetingService) {
    dictation.roadmap().just_deleted().end(None);
    if let Err(error) = remove_deleted(dictation, meetings) {
        // They are in the list again at the next start.
        eprintln!("What was deleted could not be removed: {error}");
    }
}

/// The page hears how many can come back, and that its lists are others now.
fn tell(app: &tauri::AppHandle, can_come_back: usize) {
    let _ = app.emit_to("main", "just-deleted", can_come_back);
    tell_lists(app);
}

fn tell_lists(app: &tauri::AppHandle) {
    let _ = app.emit("history-changed", ());
    let _ = app.emit("meetings-changed", ());
}

/// Remove what can no longer come back, and say it when that fails: the list
/// has it again then.
fn remove_and_say(app: &tauri::AppHandle) {
    let dictation = app.state::<Arc<Dictation>>();
    let meetings = app.state::<Arc<MeetingService>>();
    if let Err(error) = remove_deleted(&dictation, &meetings) {
        let _ = app.emit_to("main", "tray-problem", action_error("error.delete", &error));
        tell_lists(app);
    }
}

/// Something else that deletes begins: there is no Undo across it.
pub fn end_undo(app: &tauri::AppHandle) {
    let dictation = app.state::<Arc<Dictation>>();
    if dictation.roadmap().just_deleted().end(None) {
        let _ = app.emit_to("main", "just-deleted", 0);
    }
    remove_and_say(app);
}

/// Hide deleted rows for Undo and cancel any waiting delivery immediately.
/// Undo brings the rows back, not their delivery.
fn hide_deleted(dictation: &Dictation, runner: &Runner, ids: Vec<String>) -> u64 {
    let cancelled = {
        let refs: Vec<&str> = ids.iter().map(String::as_str).collect();
        dictation.cancel_delivery(&refs)
    };
    let turn = dictation.roadmap().just_deleted().hide(ids);
    if cancelled {
        runner.after_delete_all();
    }
    turn
}

/// Delete dictations and recordings. They can come back for a moment.
#[tauri::command]
pub fn delete_said(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    meetings: State<'_, Arc<MeetingService>>,
    runner: State<'_, Arc<Runner>>,
    player: State<'_, Player>,
    mut ids: Vec<String>,
) {
    let dictations = dictation.ids();
    ids.retain(|id| dictations.contains(id) || meetings.is_here(id));
    if ids.is_empty() {
        return;
    }
    let until = Instant::now() + LASTS;
    let turn = hide_deleted(&dictation, &runner, ids.clone());
    tell(&app, ids.len());
    for id in &ids {
        player.let_go(id);
    }
    // Nobody waits for the files of the deletion before this one.
    std::thread::spawn(move || {
        remove_and_say(&app);
        std::thread::sleep(until.saturating_duration_since(Instant::now()));
        let dictation = app.state::<Arc<Dictation>>();
        if dictation.roadmap().just_deleted().end(Some(turn)) {
            let _ = app.emit_to("main", "just-deleted", 0);
            remove_and_say(&app);
        }
    });
}

/// What was deleted a moment ago stands in the lists again. Its ids.
#[tauri::command]
pub fn undo_delete(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    meetings: State<'_, Arc<MeetingService>>,
) -> Vec<String> {
    let mut back = dictation.roadmap().just_deleted().put_back();
    // The time setting may have let go of one meanwhile.
    let dictations = dictation.ids();
    back.retain(|id| dictations.contains(id) || meetings.is_here(id));
    tell(&app, 0);
    back
}

/// Give a recording a name, or with nothing take it away.
#[tauri::command]
pub fn rename_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    id: String,
    title: Option<String>,
) -> Result<(), Line> {
    meetings
        .rename(&id, title)
        .map_err(|error| action_error("error.meeting", &error))?;
    let _ = app.emit("meetings-changed", ());
    Ok(())
}

/// The recording that runs stands still: no sound, no time, and no microphone.
#[tauri::command]
pub fn pause_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
) -> MeetingStatus {
    let status = meetings.pause();
    let _ = app.emit("meetings-changed", ());
    status
}

/// It goes on. When the microphone does not open it stays paused.
#[tauri::command]
pub fn resume_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
) -> Result<MeetingStatus, Line> {
    if let Some(game) = app.try_state::<Arc<crate::voice_game::VoiceGame>>() {
        game.halt(None);
    }
    let status = meetings
        .resume(crate::commands::microphone_lost(&app))
        .map_err(|error| action_error("error.meeting", &error))?;
    let _ = app.emit("meetings-changed", ());
    Ok(status)
}

/// A moment that was marked in the recording that runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FlaggedMoment {
    pub offset_ms: u64,
}

/// Mark this moment of the recording that runs.
#[tauri::command]
pub fn flag_meeting(meetings: State<'_, Arc<MeetingService>>) -> Result<FlaggedMoment, Line> {
    let offset_ms = meetings
        .flag()
        .map_err(|error| action_error("error.meeting", &error))?;
    Ok(FlaggedMoment { offset_ms })
}

/// How loud the recording is right now, the louder of its two sides.
#[tauri::command]
pub fn meeting_level(meetings: State<'_, Arc<MeetingService>>) -> f32 {
    meetings.level()
}

#[derive(Clone, Serialize)]
struct LiveWordsNow {
    words: String,
}

/// Clear any live words shown in the main window (for example after Voice Lock changes).
pub fn clear_live_words(app: &tauri::AppHandle) {
    let _ = app.emit_to(
        "main",
        "live-words",
        LiveWordsNow {
            words: String::new(),
        },
    );
}

/// Send the page what was understood so far of the take that runs, each time a
/// part of it was recognized, and only while somebody can see it.
pub fn send_live_words(app: &tauri::AppHandle, dictation: &Arc<Dictation>) {
    let (app, dictation) = (app.clone(), Arc::clone(dictation));
    let heard = dictation.live().listen();
    let sending = std::thread::Builder::new().name("openramble-live-words".into());
    let sending = sending.spawn(move || {
        while let Ok(first) = heard.recv() {
            // Each has all the words before it, so the newest is enough.
            let newest = heard.try_iter().last().unwrap_or(first);
            let window = app.get_webview_window("main");
            if !window.is_some_and(|window| window.is_visible().unwrap_or(false)) {
                continue;
            }
            if let Some(words) = dictation.live_words(&newest) {
                let _ = app.emit_to("main", "live-words", LiveWordsNow { words });
            }
        }
    });
    if let Err(error) = sending {
        eprintln!("Words are not shown while they are spoken: {error}");
    }
}

/// How long the sounds in History are, by the names of their files. Each file
/// is looked into once: years of dictations are thousands of them, and the list
/// is asked for after every one that is added.
#[derive(Default)]
pub struct Lengths(Mutex<HashMap<String, Option<f64>>>);

impl Lengths {
    /// For so long one look at the list may open files it does not know.
    pub const PATIENCE: Duration = Duration::from_millis(200);

    /// Look at a list whose sounds are `there`.
    pub fn look(&self, there: &HashSet<String>, patience: Duration) -> Look<'_> {
        let mut known = self
            .0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        known.retain(|name, _| there.contains(name));
        Look {
            known,
            until: Instant::now() + patience,
        }
    }
}

/// One look at the list. See [`Lengths`].
pub struct Look<'a> {
    known: MutexGuard<'a, HashMap<String, Option<f64>>>,
    until: Instant,
}

impl Look<'_> {
    /// The seconds of the sound `name`, which is the file `path`.
    ///
    /// When the time is up the size of the file has to do until the next look.
    /// It is wrong only where the sound is not kept at the engine's rate, as
    /// that of a dictation whose recognition failed.
    pub fn seconds(&mut self, name: &str, path: impl FnOnce() -> Option<PathBuf>) -> Option<f64> {
        if let Some(known) = self.known.get(name) {
            return *known;
        }
        let path = path()?;
        if Instant::now() < self.until {
            let seconds = Sound::open(&path).ok().map(|sound| sound.seconds());
            self.known.insert(name.to_string(), seconds);
            return seconds;
        }
        const HEADER: u64 = 44;
        let samples = std::fs::metadata(path).ok()?.len().checked_sub(HEADER)? / 2;
        Some(samples as f64 / f64::from(ramble_audio::ENGINE_SAMPLE_RATE))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(names: &[&str]) -> Vec<String> {
        names.iter().map(|name| name.to_string()).collect()
    }

    #[test]
    fn what_was_deleted_is_left_out_until_it_comes_back_or_is_gone() {
        let deleted = JustDeleted::default();
        assert!(!deleted.end(None), "there is nothing to end");
        let turn = deleted.hide(ids(&["a", "b"]));
        assert!(deleted.has("a") && !deleted.has("c"));
        assert_eq!(deleted.put_back(), ["a", "b"]);
        assert!(!deleted.has("a"));
        assert!(!deleted.end(Some(turn)), "its time ends nothing after Undo");
        deleted
            .remove(|_| -> Result<(), ()> { panic!("nothing goes") })
            .unwrap();
    }

    /// Ten seconds after the first deletion the second one has ten less a few.
    #[test]
    fn the_next_deletion_ends_the_one_before_and_has_its_own_time() {
        let deleted = JustDeleted::default();
        let first = deleted.hide(ids(&["a"]));
        let second = deleted.hide(ids(&["b"]));
        assert!(!deleted.end(Some(first)));
        assert!(deleted.has("a"), "out of the lists while its files go");
        let mut gone = Vec::new();
        let removed: Result<(), ()> = deleted.remove(|ids| {
            gone.extend_from_slice(ids);
            assert!(deleted.has("a"));
            Ok(())
        });
        removed.unwrap();
        assert_eq!(gone, ["a"]);
        assert!(!deleted.has("a") && deleted.has("b"));
        assert!(deleted.end(Some(second)));
        assert!(deleted.put_back().is_empty(), "too late for Undo");
        assert_eq!(deleted.all().len(), 1);
    }

    /// What could not be removed is still there, so the lists show it.
    #[test]
    fn a_deletion_that_fails_brings_the_row_back() {
        let deleted = JustDeleted::default();
        deleted.hide(ids(&["a"]));
        assert!(deleted.end(None));
        assert_eq!(deleted.remove(|_| Err("held")), Err("held"));
        assert!(!deleted.has("a"));
    }

    #[test]
    fn a_sound_is_looked_into_once_and_its_size_does_when_time_is_short() {
        let folder =
            std::env::temp_dir().join(format!("openramble-lengths-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        std::fs::create_dir_all(&folder).unwrap();
        let (kept, raw) = (folder.join("kept.wav"), folder.join("raw.wav"));
        ramble_audio::write_wav(&kept, &vec![0.1; 40_000], 16_000).unwrap();
        // Recognition failed, so its sound is as the microphone gave it.
        ramble_audio::write_wav(&raw, &vec![0.1; 96_000], 48_000).unwrap();
        let there = HashSet::from(["kept".to_string(), "raw".to_string()]);
        let lengths = Lengths::default();
        let look = |patience| {
            let mut look = lengths.look(&there, patience);
            let mut one = |name: &str, path: &PathBuf| look.seconds(name, || Some(path.clone()));
            (one("kept", &kept), one("raw", &raw))
        };
        assert_eq!(look(Duration::ZERO), (Some(2.5), Some(6.0)));
        let whole = (Some(2.5), Some(2.0));
        assert_eq!(look(Duration::from_secs(60)), whole);
        std::fs::remove_dir_all(&folder).unwrap();
        assert_eq!(look(Duration::from_secs(60)), whole, "it is remembered");

        let mut look = lengths.look(&HashSet::new(), Duration::from_secs(60));
        assert_eq!(look.seconds("raw", || None), None, "it was deleted");
    }

    #[test]
    fn hiding_a_waiting_dictation_cancels_its_delivery_and_refreshes_the_block_even_after_undo() {
        use crate::adapters::hotkey::Hotkey;
        use crate::adapters::inject::InjectError;
        use crate::dictation::Delivery;
        use crate::take::{Block, TakeBlock, Waiting};

        let root = std::env::temp_dir().join(format!(
            "openramble-said-waiting-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let dictation = Arc::new(Dictation::for_tests_in(
            root.clone(),
            Delivery {
                paste: |_, _| Err(InjectError::Clipboard("busy".into())),
                copy: |_| Ok(()),
                types_for_you: true,
            },
        ));
        dictation.set_waiting_for(
            "take-a",
            Waiting::after_paste(
                &InjectError::Clipboard("busy".into()),
                "Waiting words.".into(),
                false,
            ),
        );
        let block = TakeBlock::new(|_| {});
        let runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);
        runner.set_hotkey(Hotkey::RightControl);
        assert!(runner.block().shows_words());

        hide_deleted(&dictation, &runner, ids(&["take-a"]));
        assert_eq!(dictation.waiting(), None);
        assert_eq!(runner.block(), Block::Hidden);
        assert!(dictation.roadmap().just_deleted().has("take-a"));

        // Undo brings the row back, not the delivery.
        assert_eq!(dictation.roadmap().just_deleted().put_back(), ["take-a"]);
        assert_eq!(dictation.waiting(), None);
        assert_eq!(runner.block(), Block::Hidden);
        let _ = std::fs::remove_dir_all(&root);
    }
}
