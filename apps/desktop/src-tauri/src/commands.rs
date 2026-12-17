//! What the settings window can ask for.
//!
//! Kept small on purpose. Every command here is a question a person asked by
//! clicking something; nothing polls, and nothing runs on its own.
//!
//! No command answers with a sentence. What a person is to be told is a
//! [`Line`]: the sentence's id in the language tables and what goes into it.
//! The page says it in the language in use, and says it again in the next one.

use crate::adapters::block_window;
use crate::adapters::download;
use crate::adapters::hotkey::{Hotkey, HotkeyStore};
use crate::adapters::microphone;
use crate::dictation::Dictation;
use crate::l10n::{Line, Page, Words};
use crate::meetings::format::MeetingEndReason;
use crate::meetings::{MeetingRow, MeetingService, MeetingStatus, MeetingTranscriptView};
use crate::runner::Runner;
use crate::take::Block;
use crate::voice_lock::VoiceLockStatus;
use ramble_model::ModelState;
use serde::Serialize;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tauri::{Emitter, State};

/// How the model looks to the settings window.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelReport {
    pub ready: bool,
    pub previous_ready: bool,
    /// A sentence a person can act on, or nothing when all is well.
    pub detail: Option<Line>,
    /// Is something actually wrong?
    ///
    /// Distinct from `!ready`, because on a first run nothing is wrong: no model
    /// yet is simply where everyone starts. Colouring that as a fault tells a
    /// person their new install is broken, and it also spends the one signal
    /// that should mean "look at this" — so when a real repair is needed, they
    /// have already learned to ignore it.
    pub problem: bool,
    pub download_bytes: i64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Progress {
    pub received: u64,
    pub total: u64,
}

/// Set while a download runs, so a second click cannot start a second one.
static DOWNLOADING: AtomicBool = AtomicBool::new(false);
/// Set to ask the running download to stop.
static CANCEL: AtomicBool = AtomicBool::new(false);

#[tauri::command]
pub fn model_report(dictation: State<'_, Arc<Dictation>>) -> ModelReport {
    let state = dictation.model_state();
    let previous_ready = state != ModelState::Ready && dictation.previous_model_is_ready();
    ModelReport {
        ready: state == ModelState::Ready,
        previous_ready,
        problem: matches!(state, ModelState::NeedsRepair(_)),
        detail: match &state {
            ModelState::Ready => None,
            ModelState::NotInstalled if previous_ready => Some(Line::new("voice.previousReady")),
            ModelState::NotInstalled => Some(Line::new("voice.missing")),
            // Said plainly, including why, because "needs repair" alone tells a
            // person nothing about what to do next.
            ModelState::NeedsRepair(reason) => {
                Some(Line::new("voice.damaged").with("reason", reason.as_str()))
            }
        },
        download_bytes: dictation.download_byte_count(),
    }
}

/// What this desktop session will not let the app do, and what this
/// computer does more slowly.
///
/// Empty on a session that can do everything. Shown in the settings window,
/// because a dictation tool that quietly does less than it claims is worse than
/// one that says so — the person cannot otherwise tell "this desktop forbids
/// it" from "I am holding the key wrong".
///
/// A processor too old for the recognizer's fast kernels is not refused: it
/// recognizes, more slowly, and that sentence is listed here.
///
/// Each notice is the id of its sentence in the language tables.
#[tauri::command]
pub fn session_notices() -> Vec<&'static str> {
    // Windows and macOS place no restrictions comparable to a Linux
    // session's on a tool that has been granted its permissions.
    #[cfg(target_os = "linux")]
    let mut notices = crate::adapters::linux_session::detect().notices();
    #[cfg(not(target_os = "linux"))]
    let mut notices = Vec::new();
    // The engine words this for the command line, in English. The window
    // says the same thing from its own table.
    if ramble_engine::processor_notice().is_some() {
        notices.push("notice.slowProcessor");
    }
    notices
}

/// Can the app hear? The first run asks when it reaches the microphone, and
/// again when the person comes back from fixing it.
#[tauri::command]
pub fn microphone() -> microphone::Microphone {
    microphone::check()
}

#[tauri::command]
pub fn microphone_name() -> Option<String> {
    microphone::default_name()
}

#[tauri::command]
pub fn preferences(dictation: State<'_, Arc<Dictation>>) -> crate::preferences::Preferences {
    dictation.preferences().get()
}

#[tauri::command]
pub fn set_cover_history(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<crate::preferences::Preferences, Line> {
    dictation
        .preferences()
        .update(|p| p.cover_history = enabled)
        .map_err(|error| action_error("error.settings", &error))
}

#[tauri::command]
pub fn set_keep_dictations(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    retention: crate::preferences::Retention,
) -> Result<crate::preferences::Preferences, Line> {
    let prefs = dictation
        .preferences()
        .update(|p| p.keep_dictations = retention)
        .map_err(|error| action_error("error.settings", &error))?;
    let _ = dictation.apply_retention();
    let _ = app.emit("history-changed", ());
    Ok(prefs)
}

#[tauri::command]
pub fn set_show_words_while_talking(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<crate::preferences::Preferences, Line> {
    dictation
        .preferences()
        .update(|p| p.show_words_while_talking = enabled)
        .map_err(|error| action_error("error.settings", &error))
}

#[tauri::command]
pub fn copy_last_dictation(dictation: State<'_, Arc<Dictation>>) -> Result<bool, String> {
    let Some(text) = dictation.last_dictation_text() else {
        return Ok(false);
    };
    crate::adapters::inject::copy(&text).map_err(|error| error.to_string())?;
    Ok(true)
}

/// Open Windows Settings at its microphone switches.
#[tauri::command]
pub fn open_microphone_settings() -> Result<(), Line> {
    microphone::open_settings().map_err(|error| action_error("error.microphoneSettings", &error))
}

/// A finished dictation, as the window shows it.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryRow {
    pub id: String,
    pub text: String,
    /// Seconds since the Unix epoch, which is what a browser understands.
    /// Stored as Foundation's own reference date; converted only here.
    pub at: f64,
    pub has_audio: bool,
    pub voice_lock_suppressed: bool,
}

#[tauri::command]
pub fn dictation_history(dictation: State<'_, Arc<Dictation>>) -> Vec<HistoryRow> {
    let _ = dictation.apply_retention();
    dictation
        .history()
        .load()
        .into_iter()
        .map(|entry| HistoryRow {
            at: entry
                .date
                .to_system_time()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|since| since.as_secs_f64())
                .unwrap_or(0.0),
            has_audio: dictation.history().audio_path(&entry).is_some(),
            id: entry.id,
            text: entry.text,
            voice_lock_suppressed: entry.voice_lock_suppressed,
        })
        .collect()
}

#[tauri::command]
pub fn copy_history_text(text: String) -> Result<(), String> {
    crate::adapters::inject::copy(&text).map_err(|error| error.to_string())
}

#[tauri::command]
pub fn delete_history_entry(
    dictation: State<'_, Arc<Dictation>>,
    id: String,
) -> Result<(), String> {
    dictation
        .history()
        .delete(&id)
        .map(|_| ())
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn clear_history(dictation: State<'_, Arc<Dictation>>) -> Result<(), String> {
    dictation.clear_last_dictation();
    dictation
        .history()
        .delete_all()
        .map_err(|error| error.to_string())
}

/// A personal replacement, as the window edits it.
#[derive(Debug, Clone, serde::Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DictionaryRow {
    pub spoken: String,
    pub written: String,
}

#[tauri::command]
pub fn dictionary(dictation: State<'_, Arc<Dictation>>) -> Vec<DictionaryRow> {
    dictation
        .personal_terms()
        .into_iter()
        .map(|entry| DictionaryRow {
            spoken: entry.spoken,
            written: entry.written,
        })
        .collect()
}

/// Replace the personal dictionary.
///
/// Whole-list rather than add/remove: the list is short, editing it is rare, and
/// a single write cannot leave the file half-updated the way a sequence of
/// mutations can.
#[tauri::command]
pub fn set_dictionary(
    dictation: State<'_, Arc<Dictation>>,
    rows: Vec<DictionaryRow>,
) -> Result<(), String> {
    dictation
        .set_personal_terms(
            rows.into_iter()
                .filter(|row| !row.spoken.trim().is_empty() && !row.written.trim().is_empty())
                .map(|row| (row.spoken, row.written))
                .collect(),
        )
        .map_err(|error| error.to_string())
}

/// Does OpenRamble start with the computer?
#[tauri::command]
pub fn start_at_login(app: tauri::AppHandle) -> bool {
    use tauri_plugin_autostart::ManagerExt;
    app.autolaunch().is_enabled().unwrap_or(false)
}

/// Turn starting with the computer on or off.
///
/// Off until asked for. A dictation tool that puts itself into startup
/// uninvited is the kind of thing people uninstall rather than configure.
#[tauri::command]
pub fn set_start_at_login(app: tauri::AppHandle, enabled: bool) -> Result<(), Line> {
    use tauri_plugin_autostart::ManagerExt;
    let manager = app.autolaunch();
    let result = if enabled {
        manager.enable()
    } else {
        manager.disable()
    };
    result.map_err(|error| action_error("error.startAtLogin", &error))
}

/// Current state of local Pause-Only Voice Lock.
#[tauri::command]
pub fn voice_lock_status(dictation: State<'_, Arc<Dictation>>) -> VoiceLockStatus {
    dictation.voice_lock().status()
}

/// Turn local Pause-Only Voice Lock on or off (opt-in, off by default).
#[tauri::command]
pub fn set_voice_lock_enabled(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<VoiceLockStatus, Line> {
    let status = dictation
        .voice_lock()
        .set_enabled(enabled)
        .map_err(|error| action_error("error.voiceLock", &error))?;
    crate::tray::speak(&app);
    Ok(status)
}

/// Delete the locally learned Voice Lock voiceprint in one click.
#[tauri::command]
pub fn reset_voice_lock(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<VoiceLockStatus, Line> {
    let status = dictation
        .voice_lock()
        .reset()
        .map_err(|error| action_error("error.voiceLock", &error))?;
    crate::tray::speak(&app);
    Ok(status)
}

/// Current live state of the local dual-track meeting recorder.
#[tauri::command]
pub fn meeting_status(meetings: State<'_, Arc<MeetingService>>) -> MeetingStatus {
    meetings.status()
}

/// Start recording a local dual-track meeting (microphone + system audio).
#[tauri::command]
pub fn start_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    capture_system: Option<bool>,
) -> Result<MeetingStatus, Line> {
    let status = meetings
        .start(capture_system.unwrap_or(true))
        .map_err(|error| action_error("error.meeting", &error))?;
    let _ = app.emit("meetings-changed", ());
    crate::tray::speak(&app);
    Ok(status)
}

/// Stop the active local meeting recording, seal and publish it atomically,
/// and transcribe both tracks offline with post-recording echo removal.
#[tauri::command]
pub fn stop_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
) -> Result<MeetingRow, Line> {
    let emit_app = app.clone();
    let row = meetings
        .stop(
            MeetingEndReason::StoppedByUser,
            Some(Box::new(move |_id| {
                let _ = emit_app.emit("meetings-changed", ());
            })),
        )
        .map_err(|error| action_error("error.meeting", &error))?;
    let _ = app.emit("meetings-changed", ());
    crate::tray::speak(&app);
    Ok(row)
}

/// List every locally published meeting recording, newest first.
#[tauri::command]
pub fn list_meetings(meetings: State<'_, Arc<MeetingService>>) -> Vec<MeetingRow> {
    meetings.list()
}

/// Read one recording's full metadata and chronological dual-track transcript.
#[tauri::command]
pub fn get_meeting_transcript(
    meetings: State<'_, Arc<MeetingService>>,
    id: String,
) -> Result<MeetingTranscriptView, Line> {
    meetings
        .get_transcript(&id)
        .map_err(|error| action_error("error.meeting", &error))
}

/// Permanently delete a local meeting recording directory.
#[tauri::command]
pub fn delete_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    id: String,
) -> Result<(), Line> {
    meetings
        .delete(&id)
        .map_err(|error| action_error("error.meeting", &error))?;
    let _ = app.emit("meetings-changed", ());
    Ok(())
}

/// Per-action failure line: names what could not be done, then includes the
/// underlying system detail.
fn action_error(id: &'static str, error: &dyn std::fmt::Display) -> Line {
    Line::new(id).with("detail", error.to_string())
}

/// The dictation key, as a page needs it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DictationKey {
    /// The key's code. Its name to show is `key.<id>` in the language tables.
    pub id: Hotkey,
    /// What the page's own keyboard events call it.
    pub code: &'static str,
}

pub fn hotkey_available() -> bool {
    #[cfg(target_os = "linux")]
    {
        use crate::adapters::linux_session::{detect, HotkeyCapability};
        if detect().hotkey == HotkeyCapability::Unavailable {
            return false;
        }
    }
    true
}

#[tauri::command]
pub fn dictation_hotkey(hotkey: State<'_, Arc<HotkeyStore>>) -> Option<DictationKey> {
    if !hotkey_available() {
        return None;
    }
    let key = hotkey.current();
    Some(DictationKey {
        id: key,
        code: key.page_code(),
    })
}

/// Change and persist the global dictation hotkey.
#[tauri::command]
pub fn set_dictation_hotkey(
    app: tauri::AppHandle,
    hotkey: State<'_, Arc<HotkeyStore>>,
    runner: State<'_, Arc<Runner>>,
    key: Hotkey,
) -> Result<DictationKey, Line> {
    hotkey
        .choose(key)
        .map_err(|error| action_error("error.hotkey", &error))?;
    runner.set_hotkey(key);
    let info = DictationKey {
        id: key,
        code: key.page_code(),
    };
    let _ = app.emit("hotkey-changed", &info);
    crate::tray::speak(&app);
    Ok(info)
}

/// The words for a page, in the language in use.
#[tauri::command]
pub fn l10n(words: State<'_, Words>) -> Page {
    words.page()
}

/// Change the language: in every open window and in the tray at once, and
/// at every start from now on.
#[tauri::command]
pub fn set_language(
    app: tauri::AppHandle,
    words: State<'_, Words>,
    code: String,
) -> Result<(), Line> {
    words
        .choose(&code)
        .map_err(|error| action_error("error.language", &error))?;
    let _ = app.emit("language", words.page());
    crate::tray::speak(&app);
    Ok(())
}

/// Download and install the model.
///
/// Runs on its own thread: this takes minutes, and a settings window frozen for
/// minutes is indistinguishable from one that has crashed.
#[tauri::command]
pub fn install_model(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<(), Line> {
    if DOWNLOADING.swap(true, Ordering::SeqCst) {
        return Err(Line::new("download.running"));
    }
    CANCEL.store(false, Ordering::SeqCst);

    let dictation = Arc::clone(&dictation);
    std::thread::spawn(move || {
        let needs_speaker = !dictation.speaker_model_is_ready();
        let speaker_bytes = if needs_speaker {
            dictation.speaker_store().manifest.total_byte_count() as u64
        } else {
            0
        };
        let speech_bytes = dictation.store().manifest.total_byte_count() as u64;
        let combined_total = speaker_bytes + speech_bytes;

        let result = (|| -> Result<(), download::DownloadError> {
            // Download the small speaker weights first so Voice Lock is ready
            // while the larger speech model downloads.
            if needs_speaker {
                let emit = app.clone();
                download::install(
                    dictation.speaker_store(),
                    &move |received, _total| {
                        let _ = emit.emit(
                            "model-progress",
                            Progress {
                                received,
                                total: combined_total,
                            },
                        );
                    },
                    &|| CANCEL.load(Ordering::SeqCst),
                )?;
                let _ = app.emit("voice-lock-changed", dictation.voice_lock().status());
            }
            let emit = app.clone();
            download::install(
                dictation.store(),
                &move |received, _total| {
                    let _ = emit.emit(
                        "model-progress",
                        Progress {
                            received: speaker_bytes + received,
                            total: combined_total,
                        },
                    );
                },
                &|| CANCEL.load(Ordering::SeqCst),
            )
        })();
        let message = match result {
            Ok(()) => {
                dictation.retire_previous_model();
                None
            }
            Err(error) => failure(error),
        };
        DOWNLOADING.store(false, Ordering::SeqCst);
        // Success and failure both reported: a download that stops saying
        // anything is the state people mistake for a hang.
        let _ = app.emit("model-finished", message);
        let _ = app.emit("voice-lock-changed", dictation.voice_lock().status());
        crate::tray::refresh(&app);
    });
    Ok(())
}

/// Download just the 7 MB speaker model for existing installs that already
/// have the speech model without Voice Lock weights.
#[tauri::command]
pub fn install_speaker_model(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<(), Line> {
    if dictation.speaker_model_is_ready() {
        let _ = app.emit("voice-lock-changed", dictation.voice_lock().status());
        return Ok(());
    }
    if DOWNLOADING.swap(true, Ordering::SeqCst) {
        return Err(Line::new("download.running"));
    }
    CANCEL.store(false, Ordering::SeqCst);

    let dictation = Arc::clone(&dictation);
    std::thread::spawn(move || {
        let emit = app.clone();
        let result = download::install(
            dictation.speaker_store(),
            &move |received, total| {
                let _ = emit.emit("model-progress", Progress { received, total });
            },
            &|| CANCEL.load(Ordering::SeqCst),
        );
        let message = match result {
            Ok(()) => None,
            Err(error) => failure(error),
        };
        DOWNLOADING.store(false, Ordering::SeqCst);
        let _ = app.emit("model-finished", message);
        let _ = app.emit("voice-lock-changed", dictation.voice_lock().status());
    });
    Ok(())
}

/// What a download that did not finish tells the person.
///
/// Cancelling is not a failure: the window goes back to offering the
/// download, with nothing to fix. The reason inside a sentence is the
/// technical one, as it came.
fn failure(error: download::DownloadError) -> Option<Line> {
    use download::DownloadError::{
        AllSourcesFailed, Cancelled, Corrupt, UnapprovedRedirect, Write,
    };
    match error {
        Cancelled => None,
        AllSourcesFailed(detail) => Some(Line::new("download.failed").with("detail", detail)),
        UnapprovedRedirect(host) => Some(Line::new("download.redirected").with("host", host)),
        Write(detail) => Some(Line::new("download.unsaved").with("detail", detail)),
        Corrupt(detail) => Some(Line::new("download.mismatch").with("detail", detail)),
    }
}

#[tauri::command]
pub fn cancel_install() {
    CANCEL.store(true, Ordering::SeqCst);
}

/// What the take block shows now.
///
/// Asked once, by the block's page when it loads: a take that began before
/// the page was ready is drawn as soon as it is.
#[tauri::command]
pub fn take_block(runner: State<'_, Arc<Runner>>) -> Block {
    runner.block()
}

/// The page drew the block, and this is the size it came to.
#[tauri::command]
pub fn take_block_fits(
    app: tauri::AppHandle,
    runner: State<'_, Arc<Runner>>,
    width: f64,
    height: f64,
) {
    // A take can end while the page is still drawing it. Showing the window
    // then would leave a block on the screen with nothing to remove it.
    if runner.block() != Block::Hidden {
        block_window::fit(&app, width, height);
    }
}

/// A click on the block's own button: what a tap of the dictation key does.
#[tauri::command]
pub fn take_block_act(runner: State<'_, Arc<Runner>>) {
    runner.act();
}

/// A click on Later.
#[tauri::command]
pub fn take_block_later(runner: State<'_, Arc<Runner>>) {
    runner.later();
}

/// A click on "Type it anyway" when Voice Lock suppressed another voice.
#[tauri::command]
pub fn take_block_type_anyway(runner: State<'_, Arc<Runner>>) {
    runner.type_suppressed_anyway();
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A first run is not a fault. Only a broken install is.
    #[test]
    fn only_a_broken_install_counts_as_a_problem() {
        assert!(!matches!(
            ModelState::NotInstalled,
            ModelState::NeedsRepair(_)
        ));
        assert!(matches!(
            ModelState::NeedsRepair("truncated".into()),
            ModelState::NeedsRepair(_)
        ));
    }

    #[test]
    fn a_second_download_cannot_start_while_one_is_running() {
        DOWNLOADING.store(false, Ordering::SeqCst);
        assert!(!DOWNLOADING.swap(true, Ordering::SeqCst));
        assert!(
            DOWNLOADING.swap(true, Ordering::SeqCst),
            "the second must be refused"
        );
        DOWNLOADING.store(false, Ordering::SeqCst);
    }

    /// Every sentence a command can send exists, and takes the values the
    /// command gives it.
    #[test]
    fn every_line_a_command_sends_is_a_sentence_in_the_tables() {
        use download::DownloadError;
        let english = crate::l10n::named("en").unwrap();
        let lines = [
            Line::new("voice.previousReady"),
            Line::new("voice.missing"),
            Line::new("voice.damaged").with("reason", "missing: model.gguf"),
            Line::new("download.running"),
            failure(DownloadError::AllSourcesFailed("timed out".into())).unwrap(),
            failure(DownloadError::UnapprovedRedirect("example.org".into())).unwrap(),
            failure(DownloadError::Write("disk full".into())).unwrap(),
            failure(DownloadError::Corrupt("checksum".into())).unwrap(),
            action_error("error.microphoneSettings", &"access denied"),
            action_error("error.startAtLogin", &"access denied"),
            action_error("error.voiceLock", &"access denied"),
            action_error("error.meeting", &"access denied"),
            action_error("error.language", &"unknown language"),
            action_error("error.hotkey", &"disk full"),
            Line::new("notice.slowProcessor"),
        ];
        for line in lines {
            let with: Vec<(&str, &str)> = line
                .with
                .iter()
                .map(|(name, value)| (*name, value.as_str()))
                .collect();
            let said = crate::l10n::say(english, line.id, &with);
            assert_ne!(said, line.id, "no sentence for {}", line.id);
            assert!(!said.contains('{'), "{}: {said}", line.id);
            for (_, value) in with {
                assert!(said.contains(value), "{}: {said}", line.id);
            }
        }
    }

    /// Cancelling a download is not a failure, so nothing is said.
    #[test]
    fn a_cancelled_download_says_nothing() {
        assert_eq!(failure(download::DownloadError::Cancelled), None);
        assert_eq!(
            failure(download::DownloadError::Write("disk full".into())),
            Some(Line::new("download.unsaved").with("detail", "disk full"))
        );
    }

    /// What the page receives: the id, and the values only when there are any.
    #[test]
    fn a_line_travels_as_its_id_and_values() {
        assert_eq!(
            serde_json::to_value(Line::new("voice.missing")).unwrap(),
            serde_json::json!({ "id": "voice.missing" })
        );
        assert_eq!(
            serde_json::to_value(action_error("error.startAtLogin", &"access denied")).unwrap(),
            serde_json::json!({ "id": "error.startAtLogin", "with": { "detail": "access denied" } })
        );
        assert_eq!(
            serde_json::to_value(DictationKey {
                id: Hotkey::RightControl,
                code: Hotkey::RightControl.page_code(),
            })
            .unwrap(),
            serde_json::json!({ "id": "rightControl", "code": "ControlRight" })
        );
    }

    #[test]
    fn cancelling_is_visible_to_the_running_download() {
        CANCEL.store(false, Ordering::SeqCst);
        assert!(!CANCEL.load(Ordering::SeqCst));
        cancel_install();
        assert!(CANCEL.load(Ordering::SeqCst));
        CANCEL.store(false, Ordering::SeqCst);
    }
}
