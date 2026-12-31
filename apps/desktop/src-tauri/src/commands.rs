//! What the settings window can ask for.
//!
//! Kept small on purpose. Every command here is a question a person asked by
//! clicking something; nothing polls, and nothing runs on its own.
//!
//! No command answers with a sentence. What a person is to be told is a
//! [`Line`]: the sentence's id in the language tables and what goes into it.
//! The page says it in the language in use, and says it again in the next one.

use crate::adapters::block_window;
use crate::adapters::capture::{Capture, CaptureError};
use crate::adapters::download;
use crate::adapters::hotkey::{Hotkey, HotkeyStore};
use crate::adapters::microphone;
use crate::adapters::player::{Player, Sound};
use crate::devices::Devices;
use crate::dictation::{Continuing, Dictation, TrackedTake, WindowTake};
use crate::l10n::{Line, Page, Words};
use crate::meetings::format::MeetingEndReason;
use crate::meetings::{MeetingRow, MeetingService, MeetingStatus, MeetingTranscriptView};
use crate::on_disk::TakeFiles;
use crate::preferences::{Preferences, ToneProfileChoice, WindowSize};
use crate::runner::Runner;
use crate::stream::{Shown, ShownPauses};
use crate::take::Block;
use crate::voice_game::{GameRound, OverTheGoose, Says, StoryPayload, VoiceGame};
use crate::voice_lock::{NotTaught, VoiceLockStatus};
use ramble_core::voice_lock::{VoiceLockEnrollmentRejection, VoiceLockLessonPiece};
use ramble_history::flags::MomentFlag;
use ramble_history::stats::Numbers;
use ramble_model::ModelState;
use ramble_recall::Found;
use ramble_sync::Event;
use serde::Serialize;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, TryLockError};
use std::time::{Duration, Instant};
use tauri::{Emitter, Manager, State};

/// How the model looks to the settings window.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelReport {
    pub hebrew_paused: bool,
    /// The files put there by hand: the Hebrew model, and beside it the one that
    /// hears which language it is.
    pub hebrew_ready: bool,
    pub hebrew_hears: bool,
    pub ready: bool,
    pub second_ears: Vec<crate::dictation::SecondEarModel>,
    pub cleaner_ready: bool,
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
        hebrew_paused: dictation.hebrew_paused(),
        hebrew_ready: dictation.hebrew_is_ready(false),
        hebrew_hears: dictation.hebrew_is_ready(true),
        ready: state == ModelState::Ready,
        second_ears: dictation.second_models(),
        cleaner_ready: dictation.cleaner_ready(),
        previous_ready,
        problem: matches!(state, ModelState::NeedsRepair(_)),
        detail: match &state {
            ModelState::Ready => None,
            ModelState::NotInstalled if previous_ready => Some(Line::new("voice.previousReady")),
            ModelState::NotInstalled => Some(Line::new("voice.missing")),
            // What to do next. The reason names a file and is English: it helps
            // nobody who reads this.
            ModelState::NeedsRepair(_) => Some(Line::new("voice.damaged")),
        },
        download_bytes: dictation.download_byte_count(),
    }
}

/// Whether the key can be heard. It is found out on a thread of its own, after
/// the window may already have asked.
#[derive(Default)]
pub struct KeyWatch {
    pub stopped: AtomicBool,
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
/// A file of the person's that was damaged is said here too, until the person
/// puts it away or Ramble is started again, and one that another program holds,
/// until it can be read.
///
/// Each notice is the id of its sentence in the language tables.
#[tauri::command]
pub fn session_notices(
    key: State<'_, KeyWatch>,
    dictation: State<'_, Arc<Dictation>>,
) -> Vec<&'static str> {
    // Windows and macOS place no restrictions comparable to a Linux
    // session's on a tool that has been granted its permissions.
    #[cfg(target_os = "linux")]
    let mut notices = {
        use crate::adapters::{linux_portal, linux_session};
        linux_session::detect().notices(linux_session::Allowed {
            keys: crate::l10n::has_desktop_keys(),
            typing: linux_portal::may_type(),
        })
    };
    #[cfg(not(target_os = "linux"))]
    let mut notices = Vec::new();
    // The engine words this for the command line, in English. The window
    // says the same thing from its own table.
    if ramble_engine::processor_notice().is_some() {
        notices.push("notice.slowProcessor");
    }
    if key.stopped.load(Ordering::SeqCst) {
        notices.push("notice.keyStopped");
    }
    if dictation.history().was_damaged() {
        crate::roadmap::say_damaged("notice.historyDamaged");
    }
    notices.extend(crate::roadmap::damaged_files());
    notices
}

/// The person has read that a file was damaged.
#[tauri::command]
pub fn put_notice_away(notice: String) {
    crate::roadmap::put_away(&notice);
}

/// Can the app hear? The first run asks when it reaches the microphone, and
/// again when the person comes back from fixing it.
#[tauri::command]
pub fn microphone() -> microphone::Microphone {
    microphone::check()
}

#[tauri::command]
pub fn microphone_name() -> Option<String> {
    microphone::now().in_use
}

#[tauri::command]
pub fn preferences(dictation: State<'_, Arc<Dictation>>) -> Preferences {
    dictation.preferences().get()
}

#[tauri::command]
pub fn set_cover_history(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<Preferences, Line> {
    dictation
        .preferences()
        .update(|p| p.cover_history = enabled)
        .map_err(|error| action_error("error.settings", &error))
}

#[tauri::command]
pub fn set_keep_dictations(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    runner: State<'_, Arc<Runner>>,
    recorder: State<'_, LibraryRecorder>,
    player: State<'_, Player>,
    retention: crate::preferences::Retention,
) -> Result<Preferences, Line> {
    let saved = change_keep_dictations(&dictation, &runner, &recorder, &player, retention, || {
        crate::said::end_undo(&app)
    });
    let _ = app.emit("history-changed", ());
    // The choice stands, and what it promises to delete is still there.
    saved
}

fn delete_all_with(
    dictation: &Dictation,
    runner: &Runner,
    recorder: &LibraryRecorder,
    player: &Player,
    end_undo: impl FnOnce(),
) -> Result<(), Line> {
    player.pause();
    end_undo();
    dictation.clear_last_dictation();
    let deleted = dictation.delete_all();
    recorder.retire_deleted();
    runner.after_delete_all();
    deleted.map_err(|error| action_error("error.delete", &error))
}

fn change_keep_dictations(
    dictation: &Dictation,
    runner: &Runner,
    recorder: &LibraryRecorder,
    player: &Player,
    retention: crate::preferences::Retention,
    end_undo: impl FnOnce(),
) -> Result<Preferences, Line> {
    let prefs = dictation
        .preferences()
        .update(|p| p.keep_dictations = retention)
        .map_err(|error| action_error("error.settings", &error))?;
    if retention.is_never() {
        delete_all_with(dictation, runner, recorder, player, end_undo)?;
    } else {
        end_undo();
        dictation
            .apply_retention()
            .map_err(|error| action_error("error.delete", &error))?;
    }
    Ok(prefs)
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlatformSurface {
    pub os: &'static str,
    pub win11: bool,
    pub transparency_enabled: bool,
    pub solid_surfaces: bool,
    /// Whether this computer lets the app pause what is playing.
    pub can_pause_media: bool,
    /// Whether this computer lets the app turn its sound down.
    pub can_turn_down_sound: bool,
    /// Whether the desktop shows the app's tray icon. GNOME has no tray.
    pub tray: bool,
}

#[tauri::command]
pub fn platform_surface(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> PlatformSurface {
    let prefs = dictation.preferences().get();
    PlatformSurface {
        os: if cfg!(target_os = "windows") {
            "windows"
        } else if cfg!(target_os = "macos") {
            "macos"
        } else {
            "linux"
        },
        win11: crate::is_windows_11(),
        transparency_enabled: crate::windows_transparency_enabled(),
        solid_surfaces: prefs.solid_surfaces,
        can_pause_media: crate::adapters::media::can_pause(),
        can_turn_down_sound: crate::adapters::volume::can_turn_down(),
        tray: app.tray_by_id(crate::tray::ID).is_some() && tray_is_shown(),
    }
}

/// Whether the desktop has a place for tray icons.
fn tray_is_shown() -> bool {
    #[cfg(target_os = "linux")]
    return crate::adapters::linux_tray::is_there();
    #[cfg(not(target_os = "linux"))]
    true
}

/// Quit from the window, for a desktop without a tray.
#[tauri::command]
pub fn quit(app: tauri::AppHandle) {
    crate::keep_and_quit(&app);
}

/// Open the page with new versions in the person's browser. The app itself
/// asks nobody whether there is one.
#[tauri::command]
pub fn open_new_versions() -> Result<(), Line> {
    tauri_plugin_opener::open_url("https://ramble.is", None::<&str>)
        .map_err(|error| action_error("error.website", &error))
}

#[tauri::command]
pub fn set_solid_surfaces(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<Preferences, Line> {
    let prefs = dictation
        .preferences()
        .update(|p| p.solid_surfaces = enabled)
        .map_err(|error| action_error("error.settings", &error))?;
    if let Some(main) = app.get_webview_window("main") {
        let theme = main.theme().ok();
        crate::apply_surface(&main, theme, prefs.solid_surfaces);
    }
    Ok(prefs)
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
    /// Until when it can be continued, in the same seconds.
    pub continue_until: f64,
    pub has_audio: bool,
    /// How long its sound is, and nothing without one.
    pub seconds: Option<f64>,
    pub voice_lock_suppressed: bool,
    pub flags: Vec<MomentFlag>,
    /// In memory only: a dictation that failed where History keeps nothing.
    pub held: bool,
}

/// Look into a file, and tell the window when something is to be said about it
/// that was not a moment ago, or no longer is.
fn looking<T>(app: &tauri::AppHandle, look: impl FnOnce() -> T) -> T {
    let before = crate::roadmap::damaged_files();
    let found = look();
    if crate::roadmap::damaged_files() != before {
        let _ = app.emit_to("main", "notices-changed", ());
    }
    found
}

#[tauri::command]
pub fn dictation_history(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Vec<HistoryRow> {
    let rows = looking(&app, || {
        let _ = dictation.apply_retention();
        dictation.rows()
    });
    let unix = |date: ramble_history::ReferenceDate| {
        date.to_system_time()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|since| since.as_secs_f64())
            .unwrap_or(0.0)
    };
    let sounds = dictation.history().sounds();
    let mut lengths = dictation.look_at_sounds(&sounds);
    rows.into_iter()
        .map(|(entry, held)| {
            let flags = dictation.roadmap().get_moment_flags(&entry.id);
            let has_audio = dictation.has_sound(&entry, held, &sounds);
            HistoryRow {
                at: unix(entry.date),
                // There is no stored dictation for a held one to grow in, and
                // unconfirmed (e.g. taken-back) words are never continued.
                continue_until: if held || entry.unconfirmed_words.is_some() {
                    0.0
                } else {
                    unix(dictation.roadmap().continue_until(&entry))
                },
                has_audio,
                seconds: has_audio
                    .then(|| dictation.seconds(&entry, held, &mut lengths))
                    .flatten(),
                id: entry.id,
                text: entry.text,
                voice_lock_suppressed: entry.voice_lock_suppressed,
                flags,
                held,
            }
        })
        .collect()
}

/// Try again: recognize a dictation that failed once more.
#[tauri::command]
pub fn retry_dictation(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    id: String,
) -> Result<(), Line> {
    if !dictation.model_is_ready() {
        return Err(Line::new("voice.missing"));
    }
    match dictation.retry_failed(&id) {
        Ok(true) => {
            let _ = app.emit("history-changed", ());
            Ok(())
        }
        Ok(false) => Err(Line::new("history.stillNothing")),
        Err(error) => {
            eprintln!("A dictation could not be recognized again: {error}");
            Err(Line::new("history.retryFailed"))
        }
    }
}

/// The app opens: bring back what a crash cut off, and recognize what has not
/// been yet, on a thread of its own.
pub fn go_on_with_dictations(
    app: &tauri::AppHandle,
    dictation: &Arc<Dictation>,
    left: Vec<TakeFiles>,
) {
    let (app, dictation) = (app.clone(), Arc::clone(dictation));
    std::thread::spawn(move || {
        let changed = || {
            let _ = app.emit("history-changed", ());
        };
        if dictation.bring_back(left) {
            changed();
        }
        dictation.retry_all_failed(false, changed);
    });
}

#[tauri::command]
pub fn copy_history_text(text: String) -> Result<(), Line> {
    crate::adapters::inject::copy(&text).map_err(|error| action_error("error.copy", &error))
}

#[tauri::command]
pub fn delete_history_entry(
    dictation: State<'_, Arc<Dictation>>,
    runner: State<'_, Arc<Runner>>,
    player: State<'_, Player>,
    id: String,
) -> Result<(), Line> {
    player.let_go(&id);
    let cancelled = dictation.cancel_delivery(&[id.as_str()]);
    let deleted = dictation.delete(&[&id]);
    if cancelled {
        runner.after_delete_all();
    }
    deleted.map_err(|error| action_error("error.delete", &error))
}

#[tauri::command]
pub fn clear_history(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    runner: State<'_, Arc<Runner>>,
    recorder: State<'_, LibraryRecorder>,
    player: State<'_, Player>,
) -> Result<(), Line> {
    delete_all_with(&dictation, &runner, &recorder, &player, || {
        crate::said::end_undo(&app)
    })
}

/// A personal replacement, as the window shows it.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DictionaryRow {
    pub spoken: String,
    pub written: String,
}

#[tauri::command]
pub fn dictionary(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Vec<DictionaryRow> {
    looking(&app, || dictation.personal_terms())
        .into_iter()
        .map(|entry| DictionaryRow {
            spoken: entry.spoken,
            written: entry.written,
        })
        .collect()
}

/// Adds a word to the personal dictionary, or changes how one is written.
///
/// The page sends the change and never the list: a word that another device
/// brought after the page was drawn would look like one that was taken out.
#[tauri::command]
pub fn add_word(
    devices: State<'_, Arc<Devices>>,
    spoken: String,
    written: String,
) -> Result<(), Line> {
    let added = devices.add_word(&spoken, &written);
    added.map_err(|error| action_error("error.dictionary", &error))
}

#[tauri::command]
pub fn remove_word(devices: State<'_, Arc<Devices>>, spoken: String) -> Result<(), Line> {
    let removed = devices.remove_word(&spoken);
    removed.map_err(|error| action_error("error.dictionary", &error))
}

/// Does OpenRamble start with the computer?
#[tauri::command]
pub fn start_at_login(app: tauri::AppHandle) -> Result<bool, Line> {
    use tauri_plugin_autostart::ManagerExt;
    app.autolaunch()
        .is_enabled()
        .map_err(|error| action_error("error.startAtLogin", &error.to_string()))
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

pub fn current_voice_lock_status(dictation: &Dictation) -> VoiceLockStatus {
    let (uid, name) = microphone::in_use();
    dictation
        .voice_lock()
        .status_for_device(uid.as_deref(), name)
}

/// Current state of local Pause-Only Voice Lock.
#[tauri::command]
pub fn voice_lock_status(dictation: State<'_, Arc<Dictation>>) -> VoiceLockStatus {
    current_voice_lock_status(&dictation)
}

/// Turn local Pause-Only Voice Lock on or off (opt-in, off by default).
#[tauri::command]
pub fn set_voice_lock_enabled(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<VoiceLockStatus, Line> {
    dictation
        .voice_lock()
        .set_enabled(enabled)
        .map_err(|error| action_error("error.voiceLock", &error))?;
    dictation.audience_changed();
    crate::said::clear_live_words(&app);
    let status = current_voice_lock_status(&dictation);
    crate::tray::speak(&app);
    Ok(status)
}

/// Delete the locally learned Voice Lock voiceprint.
#[tauri::command]
pub fn reset_voice_lock(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<VoiceLockStatus, Line> {
    dictation
        .voice_lock()
        .reset()
        .map_err(|error| action_error("error.voiceLock", &error))?;
    dictation.audience_changed();
    crate::said::clear_live_words(&app);
    dictation.clear_cleaner_owner();
    dictation.cafe().forget();
    if let Some(game) = app.try_state::<Arc<VoiceGame>>() {
        game.leave();
    }
    let status = current_voice_lock_status(&dictation);
    crate::tray::speak(&app);
    Ok(status)
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct TeachingEvent {
    level: f32,
    enrolled_seconds: f64,
    required_seconds: f64,
    accepted: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    rejection: Option<&'static str>,
    /// What ended the lesson before it was whole.
    #[serde(skip_serializing_if = "Option::is_none")]
    problem: Option<Line>,
    done: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    status: Option<VoiceLockStatus>,
}

/// The lesson that is running. Another start, or a stop, ends it by counting on.
static LESSON: AtomicU64 = AtomicU64::new(0);

/// Start teaching Ramble the voice, outside a dictation (needs only the 7 MB
/// speaker model, never the large speech model). Streams levels and enrolls
/// ~3.5 s voiced chunks until 12 s are learned or stopped. A voice that is
/// known stays as it is until the new one is whole.
#[tauri::command]
pub fn start_voice_lock_teaching(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<VoiceLockStatus, Line> {
    if let Some(game) = app.try_state::<Arc<VoiceGame>>() {
        game.halt(None);
    }
    let mine = LESSON.fetch_add(1, Ordering::SeqCst) + 1;
    let stopped = move || LESSON.load(Ordering::SeqCst) != mine;

    let dictation = Arc::clone(&dictation);
    let (tx, rx) = std::sync::mpsc::sync_channel::<Result<VoiceLockStatus, Line>>(1);

    std::thread::Builder::new()
        .name("openramble-voicelock-teach".into())
        .spawn(move || {
            let capture = match Capture::start() {
                Ok(cap) => cap,
                Err(CaptureError::PermissionDenied) => {
                    let _ = tx.send(Err(Line::new("teach.micDenied")));
                    return;
                }
                Err(CaptureError::NoDevice) => {
                    let _ = tx.send(Err(Line::new("teach.micMissing")));
                    return;
                }
                Err(error) => {
                    let _ = tx.send(Err(action_error("error.voiceLock", &error)));
                    return;
                }
            };

            run_voice_lock_lesson(
                capture,
                &dictation,
                stopped,
                Duration::from_millis(60),
                |initial| {
                    let _ = tx.send(initial);
                },
                |event| {
                    let _ = app.emit("voice-lock-teaching", event);
                },
                || crate::tray::speak(&app),
            );
        })
        .map_err(|error| action_error("error.voiceLock", &error))?;

    rx.recv()
        .unwrap_or_else(|_| Err(Line::new("teach.micMissing")))
}

fn run_voice_lock_lesson(
    capture: Capture,
    dictation: &Dictation,
    stopped: impl Fn() -> bool,
    tick: Duration,
    on_start: impl FnOnce(Result<VoiceLockStatus, Line>),
    mut emit: impl FnMut(TeachingEvent),
    mut on_end: impl FnMut(),
) {
    if stopped() {
        drop(capture);
        on_start(Err(Line::new("teach.micMissing")));
        return;
    }
    let sample_rate = capture.sample_rate();
    let device_uid = capture.device_uid().map(str::to_string);
    let mic_name = capture
        .device_name()
        .map(str::to_string)
        .or_else(|| microphone::now().in_use);
    let voice_lock = dictation.voice_lock();
    let status = || voice_lock.status_for_device(device_uid.as_deref(), mic_name.clone());
    let mut lesson = voice_lock.begin_lesson(device_uid.as_deref());
    dictation.cafe().forget();
    // What was read, for the café after it.
    let mut read: Vec<f32> = Vec::new();
    let initial_status = status();
    let required_seconds = initial_status.required_seconds;
    on_start(Ok(initial_status));

    let mut piece = VoiceLockLessonPiece::new();
    let mut pending: Vec<f32> = Vec::new();
    let mut last_voiced_at = Instant::now();
    let mut silence_warned = false;

    while !stopped() {
        std::thread::sleep(tick);
        if stopped() {
            break;
        }
        if capture.is_lost() {
            emit(TeachingEvent {
                level: 0.0,
                enrolled_seconds: lesson.seconds(),
                required_seconds,
                accepted: false,
                rejection: None,
                problem: Some(Line::new("teach.micMissing")),
                done: false,
                status: Some(status()),
            });
            on_end();
            break;
        }
        let level = capture.level();
        if level > 0.08 {
            last_voiced_at = Instant::now();
            silence_warned = false;
        }
        let drained = capture.drain_samples();
        if !drained.is_empty() {
            pending.extend_from_slice(&drained);
        }

        let mut event = TeachingEvent {
            level,
            enrolled_seconds: lesson.seconds(),
            required_seconds,
            accepted: false,
            rejection: None,
            problem: None,
            done: false,
            status: None,
        };

        if last_voiced_at.elapsed() >= Duration::from_secs(6) && !silence_warned {
            silence_warned = true;
            event.rejection = Some("silence");
            pending.clear();
            piece.begin_anew();
        } else if pending.len() as f64 >= piece.seconds * f64::from(sample_rate) {
            let raw = std::mem::take(&mut pending);
            if let Ok(samples_16k) = ramble_audio::resample(&raw, sample_rate) {
                let heard = voice_lock.hear(&samples_16k);
                if stopped() {
                    break;
                }
                let taught = heard.and_then(|heard| voice_lock.teach(&mut lesson, heard));
                // A breath between two lines: what was said before it still counts.
                if let Err(NotTaught::Rejected(VoiceLockEnrollmentRejection::TooShort)) = taught {
                    if piece.is_kept_with_too_little_voice() {
                        pending = raw;
                    }
                } else {
                    piece.begin_anew();
                }
                match taught {
                    Ok(done) => {
                        read.extend_from_slice(&samples_16k);
                        if done {
                            let read = std::mem::take(&mut read);
                            dictation.learn_cleaner_owner(&read, device_uid.as_deref());
                            dictation.cafe().remember(read, device_uid.clone());
                        }
                        event.enrolled_seconds = lesson.seconds();
                        event.accepted = true;
                        event.done = done;
                        event.status = Some(status());
                    }
                    Err(NotTaught::Rejected(reason)) => {
                        event.rejection = match reason {
                            // Only a lesson in whispering can say this, and there is none here yet.
                            VoiceLockEnrollmentRejection::TooShort
                            | VoiceLockEnrollmentRejection::NotAWhisper => None,
                            VoiceLockEnrollmentRejection::TooQuiet => Some("tooQuiet"),
                            VoiceLockEnrollmentRejection::TooNoisy => Some("tooNoisy"),
                            VoiceLockEnrollmentRejection::AnotherVoice => Some("anotherVoice"),
                        };
                    }
                    Err(NotTaught::Failed(error)) => {
                        event.problem = Some(action_error("error.voiceLock", &error));
                        event.status = Some(status());
                    }
                }
            }
        }

        let ended = event.done || event.problem.is_some();
        emit(event);
        if ended {
            on_end();
            break;
        }
    }
}

/// Stop any active Voice Lock teaching capture.
#[tauri::command]
pub fn stop_voice_lock_teaching() {
    LESSON.fetch_add(1, Ordering::SeqCst);
}

/// The lesson that was just read, as Ramble writes it in a café: see `cafe.rs`.
/// `None` when there is none, or nothing to show of it.
#[tauri::command]
pub fn lesson_in_a_cafe(
    dictation: State<'_, Arc<Dictation>>,
    l10n: State<'_, Words>,
) -> Result<Option<crate::cafe::Words>, Line> {
    dictation
        .write_in_the_cafe(l10n.language().code)
        .map_err(|error| action_error("error.voiceLock", &error))
}

/// The page of the lesson is left, and with it goes its sound.
#[tauri::command]
pub fn forget_lesson(dictation: State<'_, Arc<Dictation>>) {
    dictation.cafe().forget();
}

/// One story or round set of Reed aloud and all its words, in the app's language.
#[tauri::command]
pub fn voice_game_story(
    dictation: State<'_, Arc<Dictation>>,
    l10n: State<'_, Words>,
    story: Option<isize>,
    round: Option<GameRound>,
) -> Result<StoryPayload, Line> {
    let next = dictation.preferences().get().next_game_story;
    crate::voice_game::round_story_for(
        l10n.language().code,
        l10n.system_languages(),
        round.unwrap_or_default(),
        story,
        next,
    )
}

/// Open the microphone and start a round of Reed aloud.
#[tauri::command]
pub fn start_voice_game(
    app: tauri::AppHandle,
    game: State<'_, Arc<VoiceGame>>,
    l10n: State<'_, Words>,
    story: isize,
    round: Option<GameRound>,
) -> Result<(), Line> {
    stop_voice_lock_teaching();
    if let Some(player) = app.try_state::<Player>() {
        player.pause();
    }
    game.start_round(
        l10n.language().code,
        l10n.system_languages(),
        round.unwrap_or_default(),
        story,
    )
}

/// Answer from the page of Reed aloud: `again`, `next`, `alone`, `halt`, `resume`.
#[tauri::command]
pub fn voice_game_says(
    app: tauri::AppHandle,
    game: State<'_, Arc<VoiceGame>>,
    what: Says,
) -> Result<(), Line> {
    if what == Says::Resume {
        stop_voice_lock_teaching();
        if let Some(player) = app.try_state::<Player>() {
            player.pause();
        }
    }
    game.says(what)
}

/// Once at the end of a story: the goose page with the most understood words,
/// with the voice and without it.
#[tauri::command]
pub fn voice_game_over_the_goose(game: State<'_, Arc<VoiceGame>>) -> Option<OverTheGoose> {
    game.over_the_goose()
}

/// Leave Reed aloud: close microphone and loudspeaker, forget all sound.
#[tauri::command]
pub fn leave_voice_game(game: State<'_, Arc<VoiceGame>>) {
    game.leave();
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
    if let Some(game) = app.try_state::<Arc<VoiceGame>>() {
        game.halt(None);
    }
    let status = meetings
        .start(capture_system.unwrap_or(true), microphone_lost(&app))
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
    let row = meetings.stop(MeetingEndReason::StoppedByUser, meetings_changed(&app));
    // Also when it failed: it does not run any more, and nobody may show that
    // it does.
    let _ = app.emit("meetings-changed", ());
    crate::tray::speak(&app);
    row.map_err(|error| action_error("error.meeting", &error))
}

/// Tells the page that a recording changed.
pub fn meetings_changed(app: &tauri::AppHandle) -> crate::meetings::Changed {
    let app = app.clone();
    Box::new(move || {
        let _ = app.emit("meetings-changed", ());
    })
}

/// What the page hears when the microphone of a recording is unplugged.
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct MicrophoneLost {
    /// Nothing else is left to hear, so the recording stands still.
    is_paused: bool,
    problem: Line,
}

/// Tells the page that the microphone of a call is gone. Whoever records with
/// the window closed would miss it until the end, so the window opens.
pub fn microphone_lost(app: &tauri::AppHandle) -> crate::meetings::MicrophoneLost {
    let app = app.clone();
    Box::new(move |is_paused| {
        let problem = capture_line(&CaptureError::NoDevice);
        let _ = app.emit("meetings-changed", ());
        let _ = app.emit_to(
            "main",
            "microphone-lost",
            MicrophoneLost { is_paused, problem },
        );
        if !crate::main_is_open() {
            crate::present_settings(&app);
        }
    })
}

/// The same for the recording in the window. What it heard is kept, as after a
/// pause.
fn pause_without_microphone(app: &tauri::AppHandle) {
    let recorder = app.state::<LibraryRecorder>();
    let dictation = app.state::<Arc<Dictation>>();
    let mut take = recorder.0.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(problem) = take.pause_if_lost_with(Some(&dictation)) {
        let lost = MicrophoneLost {
            is_paused: true,
            problem,
        };
        let _ = app.emit_to("main", "microphone-lost", lost);
    }
}

/// Write the words of a recording down once more, after that failed.
#[tauri::command]
pub fn transcribe_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    dictation: State<'_, Arc<Dictation>>,
    id: String,
) -> Result<(), Line> {
    if !dictation.model_is_ready() {
        return Err(Line::new("voice.missing"));
    }
    meetings.transcribe(vec![id], meetings_changed(&app));
    Ok(())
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

/// Where a person finds what the app made for them.
fn downloads(app: &tauri::AppHandle) -> Result<PathBuf, tauri::Error> {
    // A small Linux desktop may name no folder for downloads.
    let named = app.path().download_dir();
    named.or_else(|_| Ok(app.path().home_dir()?.join("Downloads")))
}

/// File name for a saved picture: `"Ramble goose.png"` for Reed aloud, or
/// `"Ramble <year>.png"` for the picture of a year.
fn picture_filename(headers: &tauri::http::HeaderMap) -> String {
    match headers
        .get("x-ramble-picture")
        .and_then(|value| value.to_str().ok())
    {
        Some("goose") => "Ramble goose.png".to_owned(),
        _ => format!("Ramble {}.png", crate::roadmap::today() / 10_000),
    }
}

/// Puts a picture (PNG) into Downloads and opens it.
#[tauri::command]
pub fn save_picture(app: tauri::AppHandle, picture: tauri::ipc::Request<'_>) -> Result<(), Line> {
    let failed = |error: &dyn std::fmt::Display| action_error("error.picture", error);
    let tauri::ipc::InvokeBody::Raw(png) = picture.body() else {
        return Err(failed(&"no picture"));
    };
    let folder = downloads(&app).map_err(|error| failed(&error))?;
    std::fs::create_dir_all(&folder).map_err(|error| failed(&error))?;
    let name = picture_filename(picture.headers());
    let file = crate::meetings::page::save(&folder, &name, png).map_err(|error| failed(&error))?;
    // It is saved, also where no program opens it, and the page says where it is.
    let _ = tauri_plugin_opener::open_path(file, None::<&str>);
    Ok(())
}

/// Turns a recording into one page, puts it into Downloads and opens it.
#[tauri::command]
pub async fn make_recording_page(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    id: String,
    title: String,
    when: String,
) -> Result<(), Line> {
    let folder = downloads(&app).map_err(|error| action_error("error.page", &error))?;
    let meetings = Arc::clone(&meetings);
    // An hour of sound takes some seconds to pack.
    let page = tauri::async_runtime::spawn_blocking(move || {
        std::fs::create_dir_all(&folder).map_err(|error| error.to_string())?;
        meetings.make_page(&id, &title, &when, &folder)
    })
    .await
    .map_err(|error| action_error("error.page", &error))?
    .map_err(|error| action_error("error.page", &error))?;
    tauri_plugin_opener::open_path(page, None::<&str>)
        .map_err(|error| action_error("error.page", &error))
}

/// Play a recording from a moment, in seconds. The page hears where it is.
#[tauri::command]
pub fn play_recording(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    player: State<'_, Player>,
    id: String,
    from: f64,
) -> Result<(), Line> {
    let sound = meetings
        .sound_file(&id)
        .and_then(|file| Sound::open(&file).map_err(|error| error.to_string()));
    play(&app, &player, &id, from, sound)
}

fn play(
    app: &tauri::AppHandle,
    player: &Player,
    id: &str,
    from: f64,
    sound: Result<Sound, String>,
) -> Result<(), Line> {
    let app = app.clone();
    let tell = move |playing| {
        let _ = app.emit_to("main", "recording-plays", playing);
    };
    sound
        .and_then(|sound| sound.from(from).map_err(|error| error.to_string()))
        .and_then(|sound| player.play(id, sound, tell))
        .map_err(|error| action_error("error.play", &error))
}

/// The sound of a dictation as its line in History is drawn from it.
#[derive(Debug, Clone, Serialize)]
pub struct Voice {
    pub seconds: f64,
    /// How loud each part of it is, in half decibels below full scale.
    pub wind: Vec<u8>,
}

/// Measure how loud a dictation is along its length. Nothing without a sound.
#[tauri::command]
pub fn voice_of(dictation: State<'_, Arc<Dictation>>, id: String) -> Voice {
    let ramble_audio::wind::Wind { seconds, parts } = dictation.wind(&id);
    Voice {
        seconds,
        wind: parts,
    }
}

/// How long before a word its sound begins. When it was said is reckoned from
/// its place in the text, so the ear is given a moment to find it.
const BEFORE_A_WORD: f64 = 1.0;

/// Play a dictation from a moment, in seconds, or for a word: `share` is how
/// much of the text stands before it, from 0 to 1.
#[tauri::command]
pub fn play_dictation(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    player: State<'_, Player>,
    id: String,
    from: f64,
    share: Option<f64>,
) -> Result<(), Line> {
    let sound = dictation.sound(&id);
    let from = match (&sound, share) {
        (Ok(sound), Some(share)) => sound.seconds() * share - BEFORE_A_WORD,
        _ => from,
    };
    play(&app, &player, &id, from, sound)
}

/// Write one word of a dictation as the person spells it, and with `always`
/// in every later dictation too.
#[tauri::command]
pub fn fix_word(
    dictation: State<'_, Arc<Dictation>>,
    devices: State<'_, Arc<Devices>>,
    id: String,
    index: usize,
    written: String,
    always: bool,
) -> Result<(), Line> {
    let heard = dictation
        .fix_word(&id, index, &written)
        .map_err(|error| action_error("error.meeting", &error))?;
    if always {
        let taught = devices.add_word(&heard, &written);
        taught.map_err(|error| action_error("error.dictionary", &error))?;
    }
    Ok(())
}

/// Whether a word is one people say all the time, so that putting it right
/// once is no rule for later.
#[tauri::command]
pub fn is_ordinary_word(word: String) -> bool {
    crate::ordinary::is_ordinary(&word)
}

#[tauri::command]
pub fn pause_recording(player: State<'_, Player>) {
    player.pause();
}

/// How loud a recording is along its length, for the field that shows it.
#[tauri::command]
pub fn recording_loudness(meetings: State<'_, Arc<MeetingService>>, id: String) -> Vec<u32> {
    meetings.loudness(&id)
}

#[tauri::command]
pub fn delete_meeting(
    app: tauri::AppHandle,
    meetings: State<'_, Arc<MeetingService>>,
    player: State<'_, Player>,
    id: String,
) -> Result<(), Line> {
    player.let_go(&id);
    meetings
        .delete(&id)
        .map_err(|error| action_error("error.meeting", &error))?;
    let _ = app.emit("meetings-changed", ());
    Ok(())
}

#[tauri::command]
pub fn meetings_folder(meetings: State<'_, Arc<MeetingService>>) -> String {
    meetings.store().root().display().to_string()
}

#[tauri::command]
pub fn open_meetings_folder(meetings: State<'_, Arc<MeetingService>>) -> Result<(), Line> {
    let root = meetings.store().root();
    let _ = std::fs::create_dir_all(root);
    tauri_plugin_opener::open_path(root, None::<&str>)
        .map_err(|error| action_error("error.meeting", &error.to_string()))
}

#[tauri::command]
pub fn app_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

/// Per-action failure line: names what could not be done, then includes the
/// underlying system detail.
pub fn action_error(id: &'static str, error: &dyn std::fmt::Display) -> Line {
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

/// Whether there is a key to hold now.
fn hotkey_available() -> bool {
    #[cfg(target_os = "linux")]
    {
        use crate::adapters::linux_session::{detect, HotkeyCapability};
        match detect().hotkey {
            HotkeyCapability::Unavailable => return false,
            HotkeyCapability::Portal => return crate::l10n::has_desktop_keys(),
            _ => {}
        }
    }
    true
}

/// Have a Wayland desktop ask the person what they have not allowed yet: which
/// keys to hold, and whether Ramble may type. With `other_keys` it asks for the
/// keys although it has some. Returns when they have answered.
#[tauri::command]
pub fn ask_desktop(app: tauri::AppHandle, other_keys: bool) {
    #[cfg(target_os = "linux")]
    {
        use crate::adapters::linux_portal;
        if other_keys || !crate::l10n::has_desktop_keys() {
            linux_portal::choose_keys();
        }
        if crate::l10n::has_desktop_keys() && !linux_portal::may_type() {
            linux_portal::ask_to_type();
        }
    }
    #[cfg(not(target_os = "linux"))]
    let _ = other_keys;
    let _ = app.emit_to("main", "notices-changed", ());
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
                let _ = app.emit("voice-lock-changed", current_voice_lock_status(&dictation));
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
                app.state::<Arc<MeetingService>>()
                    .transcribe_waiting(meetings_changed(&app));
                // Another ear: everything without words gets one more try.
                let (changed, dictation) = (app.clone(), Arc::clone(&dictation));
                std::thread::spawn(move || {
                    dictation.retry_all_failed(true, || {
                        let _ = changed.emit("history-changed", ());
                    });
                });
                None
            }
            Err(error) => failure(error),
        };
        DOWNLOADING.store(false, Ordering::SeqCst);
        // Success and failure both reported: a download that stops saying
        // anything is the state people mistake for a hang.
        let _ = app.emit("model-finished", message);
        let _ = app.emit("voice-lock-changed", current_voice_lock_status(&dictation));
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
        let _ = app.emit("voice-lock-changed", current_voice_lock_status(&dictation));
        return Ok(());
    }
    if DOWNLOADING.swap(true, Ordering::SeqCst) {
        return Err(Line::new("download.running"));
    }
    CANCEL.store(false, Ordering::SeqCst);

    let dictation = Arc::clone(&dictation);
    std::thread::spawn(move || {
        let result = download::install(dictation.speaker_store(), &|_, _| {}, &|| {
            CANCEL.load(Ordering::SeqCst)
        });
        DOWNLOADING.store(false, Ordering::SeqCst);
        // Its own event: the speech model has nothing to do with it.
        let _ = app.emit("voice-lock-problem", result.err().and_then(failure));
        let _ = app.emit("voice-lock-changed", current_voice_lock_status(&dictation));
    });
    Ok(())
}

/// The page chooses a language. Only a published, pinned manifest can
/// supply the destination and file. No address is accepted from the page.
#[tauri::command]
pub fn install_second_model(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    language: String,
) -> Result<(), Line> {
    let store = dictation
        .second_download(&language)
        .ok_or_else(|| Line::new("voice.missing"))?;
    if DOWNLOADING.swap(true, Ordering::SeqCst) {
        return Err(Line::new("download.running"));
    }
    CANCEL.store(false, Ordering::SeqCst);
    std::thread::spawn(move || {
        let report = app.clone();
        let result = download::install(
            &store,
            &move |received, total| {
                let _ = report.emit("second-ear-progress", Progress { received, total });
            },
            &|| CANCEL.load(Ordering::SeqCst),
        );
        DOWNLOADING.store(false, Ordering::SeqCst);
        let _ = app.emit("second-ear-finished", result.err().and_then(failure));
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
pub fn take_block(app: tauri::AppHandle, runner: State<'_, Arc<Runner>>) -> block_window::Shown {
    block_window::Shown::new(&app, runner.block())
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
pub fn take_block_act(app: tauri::AppHandle, runner: State<'_, Arc<Runner>>) {
    runner.act();
    let _ = app.emit("history-changed", ());
}

/// Copy waiting words from Home and consume the matching waiting item on
/// success so memory-only words are delivered at most once.
#[tauri::command]
pub fn take_block_copy(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    runner: State<'_, Arc<Runner>>,
    words: String,
) -> Result<bool, Line> {
    let copied = dictation
        .copy_waiting(&words)
        .map_err(|error| action_error("error.copy", &error))?;
    if copied {
        runner.after_delete_all();
        let _ = app.emit("history-changed", ());
    }
    Ok(copied)
}

/// A click on Later.
#[tauri::command]
pub fn take_block_later(app: tauri::AppHandle, runner: State<'_, Arc<Runner>>) {
    runner.later();
    let _ = app.emit("history-changed", ());
}

/// Set deterministic Tone Profile (`auto`, `casual`, `prose`, `code`, `literal`).
#[tauri::command]
pub fn set_tone_profile(
    dictation: State<'_, Arc<Dictation>>,
    profile: ToneProfileChoice,
) -> Result<Preferences, Line> {
    dictation
        .preferences()
        .update(|p| p.tone_profile = profile)
        .map_err(|error| action_error("error.settings", &error))
}

/// Toggle Media Auto-Pause during dictation.
#[tauri::command]
pub fn set_media_auto_pause(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<Preferences, Line> {
    dictation
        .preferences()
        .update(|p| p.media_auto_pause = enabled)
        .map_err(|error| action_error("error.settings", &error))
}

/// Turn the computer's own sound down during a dictation, or leave it.
#[tauri::command]
pub fn set_quieter_sound(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<Preferences, Line> {
    dictation
        .preferences()
        .update(|p| p.quieter_sound = enabled)
        .map_err(|error| action_error("error.settings", &error))
}

#[tauri::command]
pub fn set_hebrew(
    dictation: State<'_, Arc<Dictation>>,
    mode: crate::preferences::HebrewMode,
) -> Result<Preferences, Line> {
    let saved = dictation
        .preferences()
        .update(|p| p.hebrew = mode)
        .map_err(|error| action_error("error.settings", &error))?;
    dictation.warm_hebrew();
    Ok(saved)
}

#[tauri::command]
pub fn hebrew_action(
    app: tauri::AppHandle,
    runner: State<'_, Arc<Runner>>,
    take: u64,
    dismiss: bool,
) {
    runner.hebrew_action(take, dismiss);
    if !dismiss {
        let _ = app.emit("hebrew-paused", ());
    }
}

#[tauri::command]
pub fn set_checks_words_twice(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<Preferences, Line> {
    let kept = dictation
        .preferences()
        .update(|p| p.checks_words_twice = enabled)
        .map_err(|error| action_error("error.settings", &error))?;
    if !enabled {
        dictation.rest_second();
    }
    Ok(kept)
}

#[tauri::command]
pub fn set_cleans_other_voices(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<Preferences, Line> {
    let kept = dictation
        .preferences()
        .update(|p| p.cleans_other_voices = enabled)
        .map_err(|error| action_error("error.settings", &error))?;
    if enabled {
        dictation.prepare_chain();
    } else {
        dictation.rest_cleaner();
    }
    Ok(kept)
}

/// How large the take block is while somebody speaks. It shows itself in the
/// size that was chosen.
#[tauri::command]
pub fn set_window_size(
    dictation: State<'_, Arc<Dictation>>,
    runner: State<'_, Arc<Runner>>,
    size: WindowSize,
) -> Result<Preferences, Line> {
    let kept = dictation
        .preferences()
        .update(|p| p.window_size = size)
        .map_err(|error| action_error("error.settings", &error))?;
    runner.show_sample();
    Ok(kept)
}

/// Everything that was said, searched: dictations and whole recordings. Years
/// of them take a while, and the window goes on meanwhile.
#[tauri::command]
pub fn search_everything(
    dictation: State<'_, Arc<Dictation>>,
    meetings: State<'_, Arc<MeetingService>>,
    query: String,
) -> Found {
    dictation
        .roadmap()
        .search(dictation.history(), Some(meetings.store()), &query)
}

/// What the page of numbers shows today.
#[tauri::command]
pub fn numbers(devices: State<'_, Arc<Devices>>) -> Numbers {
    devices.numbers()
}

/// The other devices of this person, and what is happening with them.
#[tauri::command]
pub fn devices(devices: State<'_, Arc<Devices>>) -> ramble_sync::View {
    devices.view()
}

/// The person starts adding a device, or stops.
#[tauri::command]
pub fn set_adding_device(devices: State<'_, Arc<Devices>>, adding: bool) {
    devices.tell(Event::Adding { adding });
}

#[tauri::command]
pub fn add_device(devices: State<'_, Arc<Devices>>, id: String) {
    devices.tell(Event::Add { id });
}

/// Whether both screens show the same digits.
#[tauri::command]
pub fn compare_device(devices: State<'_, Arc<Devices>>, same: bool) {
    devices.tell(Event::Compared { same });
}

#[tauri::command]
pub fn forget_device(devices: State<'_, Arc<Devices>>, id: String) {
    devices.tell(Event::Forget { id });
}

/// Add a timestamped Moment Flag bookmark (to an existing entry or active take).
#[tauri::command]
pub fn add_moment_flag(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    recorder: State<'_, LibraryRecorder>,
    entry_id: Option<String>,
    offset_ms: u64,
    label: Option<String>,
) -> Result<MomentFlag, Line> {
    let Some(entry_id) = entry_id else {
        let mut take = recorder.0.lock().unwrap_or_else(|e| e.into_inner());
        return Ok(take.flag(offset_ms, label));
    };
    let prefs = dictation.preferences().get();
    let flag = dictation
        .roadmap()
        .add_moment_flag(&prefs, &entry_id, offset_ms, label)
        .map_err(|error| action_error("error.settings", &error))?;
    let _ = app.emit("history-changed", ());
    Ok(flag)
}

/// List chronologically sorted Moment Flags for an entry.
#[tauri::command]
pub fn get_moment_flags(dictation: State<'_, Arc<Dictation>>, entry_id: String) -> Vec<MomentFlag> {
    dictation.roadmap().get_moment_flags(&entry_id)
}

/// The words in another shape: a list, tasks, a letter. The dictation keeps
/// its own.
#[tauri::command]
pub fn shape_ramble(text: String, recipe: String) -> Result<String, Line> {
    let recipe = ramble_text::shape::Recipe::named(&recipe)
        .ok_or_else(|| action_error("error.settings", &"Unknown shape."))?;
    Ok(ramble_text::shape::shape(&text, recipe))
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

    /// The flags set in a recording leave with it, however it ends.
    #[test]
    fn a_recording_in_the_window_takes_its_flags_with_it() {
        let dictation = Dictation::for_tests(crate::dictation::Delivery {
            paste: |_, _| Ok(()),
            copy: |_| Ok(()),
            types_for_you: true,
        });
        let mut take = LibraryTake::default();
        take.flag(5_000, None);
        let ended = take.finish(&dictation).unwrap();
        assert!(ended.nothing_to_insert, "a silent recording says so");
        assert!(
            take.flags.is_empty(),
            "the next recording got this one's flag"
        );

        // Without a model the words cannot be had yet, so nothing may be lost.
        take.samples = vec![0.1; 1_600];
        take.flag(7_000, None);
        assert_eq!(
            take.finish(&dictation).err(),
            Some(Line::new("record.failed"))
        );
        assert_eq!((take.samples.len(), take.flags.len()), (1_600, 1));
    }

    /// A dictation service with a History of its own.
    fn dictation_in(name: &str) -> (std::path::PathBuf, Dictation) {
        let root = std::env::temp_dir().join(format!("openramble-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let delivery = crate::dictation::Delivery {
            paste: |_, _| Ok(()),
            copy: |_| Ok(()),
            types_for_you: true,
        };
        (root.clone(), Dictation::for_tests_in(root, delivery))
    }

    /// Unplugged in the middle: it stands still with what it heard, and says so
    /// once.
    #[test]
    fn a_voice_lock_lesson_stops_and_explains_when_its_microphone_is_lost() {
        let (root, dictation) = dictation_in("lesson-lost-mic");
        let capture = Capture::that_heard(&[]);
        capture.lose();

        // Safety cap so the unfixed loop cannot spin forever during red-first testing.
        let polls = std::sync::atomic::AtomicUsize::new(0);
        let mut events = Vec::new();
        let mut ended = false;
        run_voice_lock_lesson(
            capture,
            &dictation,
            || polls.fetch_add(1, Ordering::SeqCst) >= 4,
            Duration::from_millis(1),
            |initial| assert!(initial.is_ok()),
            |event| events.push(event),
            || ended = true,
        );
        assert!(ended, "lesson must end itself when the microphone is lost");
        assert_eq!(
            events.last().and_then(|e| e.problem.clone()),
            Some(Line::new("teach.micMissing")),
            "lesson must explain that the microphone was lost"
        );
        assert_eq!(
            events.len(),
            1,
            "lesson must stop on the first tick after losing its microphone"
        );

        // If stopped before the microphone finishes opening, keep any earlier café sound
        // untouched and do not emit a started status.
        let voice: Vec<f32> = (0..48_000).map(|i| 0.2 * (i as f32 * 0.1).sin()).collect();
        dictation.cafe().remember(voice, None);
        assert!(dictation
            .cafe()
            .visit::<()>("en", |_, _| Ok(("Hello".into(), "Bye".into())))
            .unwrap()
            .is_some());
        let mut started = None;
        run_voice_lock_lesson(
            Capture::that_heard(&[]),
            &dictation,
            || true,
            Duration::from_millis(1),
            |initial| started = Some(initial),
            |_| panic!("a stopped lesson must emit no events"),
            || panic!("a stopped lesson must not call on_end"),
        );
        assert!(
            dictation.cafe().sound().is_some(),
            "stopping before open must not wipe an earlier café recording"
        );
        assert!(
            matches!(started, Some(Err(_))),
            "stopping before open must not report the lesson as started"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_recording_in_the_window_pauses_when_its_microphone_is_unplugged() {
        let mut take = LibraryTake {
            capture: Some(Capture::that_heard(&[0.1; 1_600])),
            ..LibraryTake::default()
        };
        assert_eq!(take.pause_if_lost(), None);
        assert!(take.capture.is_some(), "it still hears");
        take.capture.as_ref().unwrap().lose();
        assert_eq!(take.pause_if_lost(), Some(Line::new("take.noMicrophone")));
        assert!(take.capture.is_none());
        assert_eq!(take.samples.len(), 1_600);
        assert_eq!(take.pause_if_lost(), None);
    }

    /// Its last words are missing, whichever of its stretches was cut.
    #[test]
    fn a_recording_in_the_window_that_was_cut_says_so() {
        let (root, dictation) = dictation_in("cut");
        let longest = crate::adapters::capture::MAXIMUM_TAKE_SECONDS;
        let whole = vec![0.0; longest * ramble_audio::ENGINE_SAMPLE_RATE as usize + 1];
        for (sound, is_cut) in [(&whole[..], true), (&whole[..1_600], false)] {
            let mut take = LibraryTake {
                capture: Some(Capture::that_heard(sound)),
                ..LibraryTake::default()
            };
            take.pause().unwrap();
            take.capture = Some(Capture::that_heard(&[0.0; 160]));
            assert_eq!(take.finish(&dictation).unwrap().truncated, is_cut);
            assert!(!take.truncated, "the next recording is not cut");
        }
        let _ = std::fs::remove_dir_all(root);
    }

    /// The app is quit while it records, stands still, or has just lost its
    /// microphone. Here without a model: the sound waits in History.
    #[test]
    fn a_recording_in_the_window_is_kept_when_the_app_is_quit() {
        for state in ["live", "paused", "lost"] {
            let (root, dictation) = dictation_in(&format!("quit-{state}"));
            let recorder = LibraryRecorder::default();
            {
                let mut take = recorder.0.lock().unwrap();
                take.capture = Some(Capture::that_heard(&[0.1; 32_000]));
                match state {
                    "paused" => take.pause().unwrap(),
                    "lost" => take.capture.as_ref().unwrap().lose(),
                    _ => {}
                }
            }
            recorder.keep(&dictation);
            // The session ends too, and asks once more.
            recorder.keep(&dictation);
            let rows = dictation.listed();
            assert_eq!(rows.len(), 1, "{state}");
            let mut sounds = dictation.look_at_sounds(&dictation.history().sounds());
            let seconds = dictation.seconds(&rows[0], false, &mut sounds);
            assert_eq!(seconds, Some(2.0), "{state}");
            let _ = std::fs::remove_dir_all(root);
        }
    }

    /// F5 and Ctrl+R are keys of the web view. A page that starts anew knows
    /// nothing of the recording it was showing.
    #[test]
    fn the_page_does_not_load_again_over_a_recording() {
        let recorder = LibraryRecorder::default();
        assert!(recorder.lets_the_page_reload(), "the first load");

        recorder.0.lock().unwrap().samples = vec![0.1; 1_600];
        assert!(!recorder.lets_the_page_reload(), "a paused recording");

        recorder.0.lock().unwrap().discard();
        let writing = recorder.0.lock().unwrap();
        assert!(!recorder.lets_the_page_reload(), "its words are written");
        drop(writing);
        assert!(recorder.lets_the_page_reload(), "nothing is left to lose");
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
            Line::new("voice.damaged"),
            Line::new("download.running"),
            failure(DownloadError::AllSourcesFailed("timed out".into())).unwrap(),
            failure(DownloadError::UnapprovedRedirect("example.org".into())).unwrap(),
            failure(DownloadError::Write("disk full".into())).unwrap(),
            failure(DownloadError::Corrupt("checksum".into())).unwrap(),
            action_error("error.microphoneSettings", &"access denied"),
            action_error("error.copy", &"no clipboard"),
            action_error("error.delete", &"access denied"),
            action_error("error.dictionary", &"disk full"),
            action_error("error.settings", &"disk full"),
            action_error("error.page", &"disk full"),
            action_error("error.startAtLogin", &"access denied"),
            action_error("error.voiceLock", &"access denied"),
            action_error("error.meeting", &"access denied"),
            action_error("error.play", &"no speakers"),
            action_error("error.language", &"unknown language"),
            action_error("error.hotkey", &"disk full"),
            Line::new("history.stillNothing"),
            Line::new("history.retryFailed"),
            Line::new("record.failed"),
            capture_line(&CaptureError::PermissionDenied),
            capture_line(&CaptureError::NoDevice),
            Line::new("notice.slowProcessor"),
            Line::new("notice.keyStopped"),
            Line::new("notice.devicesDamaged"),
            Line::new("notice.dictionaryDamaged"),
            Line::new("notice.filesClosed"),
            Line::new("notice.historyDamaged"),
            Line::new("notice.numbersDamaged"),
            Line::new("notice.settingsDamaged"),
            Line::new("teach.micDenied"),
            Line::new("teach.micMissing"),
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
    fn picture_filename_uses_goose_name_for_the_game_and_year_otherwise() {
        let mut headers = tauri::http::HeaderMap::new();
        assert_eq!(
            picture_filename(&headers),
            format!("Ramble {}.png", crate::roadmap::today() / 10_000)
        );
        headers.insert("x-ramble-picture", "goose".parse().unwrap());
        assert_eq!(picture_filename(&headers), "Ramble goose.png");
        headers.insert("x-ramble-picture", "../etc/passwd".parse().unwrap());
        assert_eq!(
            picture_filename(&headers),
            format!("Ramble {}.png", crate::roadmap::today() / 10_000)
        );
    }

    #[test]
    fn game_waits_for_a_window_recording_including_while_it_opens() {
        let recorder = LibraryRecorder::default();
        assert!(!recorder.uses_microphone());
        let mut starting = recorder.0.lock().unwrap();
        assert!(recorder.uses_microphone());
        starting.capture = Some(Capture::that_heard(&[0.1; 1600]));
        drop(starting);
        assert!(recorder.uses_microphone());
        recorder.0.lock().unwrap().pause().unwrap();
        assert!(!recorder.uses_microphone());
    }

    #[test]
    fn cancelling_is_visible_to_the_running_download() {
        CANCEL.store(false, Ordering::SeqCst);
        assert!(!CANCEL.load(Ordering::SeqCst));
        cancel_install();
        assert!(CANCEL.load(Ordering::SeqCst));
        CANCEL.store(false, Ordering::SeqCst);
    }

    fn write_unfinished(dictation: &Dictation, sound: &[f32]) -> TakeFiles {
        let mut files = dictation.begin_files();
        files.open(16_000).send(sound.to_vec()).unwrap();
        files.settle();
        files
    }

    /// A stopped window recording whose Finish failed stays registered so
    /// Delete all removes its recovery file immediately, drops its samples,
    /// and prevents Quit from saving it again.
    #[test]
    fn a_failed_window_recording_is_retired_by_delete_all_and_never_returns_on_quit() {
        let (root, dictation) = dictation_in("failed-window-delete-all");
        let recorder = LibraryRecorder::default();
        let sound = vec![0.25_f32; 32_000];
        let files = write_unfinished(&dictation, &sound);
        {
            let mut take = recorder.0.lock().unwrap();
            take.capture = Some(Capture::that_heard(&sound));
            take.files = Some(files);
            assert_eq!(
                take.finish(&dictation).err(),
                Some(Line::new("record.failed"))
            );
            assert!(!take.samples.is_empty());
            assert!(take.files.is_some());
            assert!(take.tracked.is_some());
        }

        dictation.delete_all().unwrap();
        assert!(
            dictation.left_behind().is_empty(),
            "Delete all removes the failed take's recovery file at once"
        );
        assert!(recorder.lets_the_page_reload());

        // Ordinary Quit must honor the deletion instead of saving the failed take.
        recorder.keep(&dictation);
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert!(dictation.left_behind().is_empty());
        assert!(recorder.0.lock().unwrap().samples.is_empty());

        // retire_deleted (as clear_history calls) clears samples right away too.
        let files = write_unfinished(&dictation, &sound);
        {
            let mut take = recorder.0.lock().unwrap();
            take.capture = Some(Capture::that_heard(&sound));
            take.files = Some(files);
            assert_eq!(
                take.finish(&dictation).err(),
                Some(Line::new("record.failed"))
            );
        }
        dictation.delete_all().unwrap();
        recorder.retire_deleted();
        assert!(recorder.0.lock().unwrap().samples.is_empty());
        assert!(dictation.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(root);
    }

    /// Window recording closes its microphone and registers as closed before
    /// resampling so Delete all arriving during resampling retires persistence
    /// and delivers words once through `unkept`, while an open microphone is
    /// still stored as usual.
    #[test]
    fn delete_all_during_window_recording_resampling_retires_persistence_and_delivers_unkept() {
        let (root, mut dictation) = dictation_in("window-close-race");
        let sound = vec![0.25_f32; 32_000];
        dictation.stand_in = Some(crate::dictation::StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(|_| "Window words.".into()),
        });

        // Open microphone: Delete all leaves it untouched and Finish saves it.
        let mut open_take = LibraryTake {
            capture: Some(Capture::that_heard(&sound)),
            files: Some(write_unfinished(&dictation, &sound)),
            ..LibraryTake::default()
        };
        dictation.delete_all().unwrap();
        assert_eq!(dictation.left_behind().len(), 1);
        let kept = open_take.finish(&dictation).unwrap();
        assert_eq!(kept.unkept, None);
        assert_eq!(dictation.history().load().len(), 1);

        // Closed microphone during resampling: Delete all removes its recovery
        // file before recognition begins, suppresses persistence, and returns
        // the words through `unkept`.
        let mut closed_take = LibraryTake {
            capture: Some(Capture::that_heard(&sound)),
            files: Some(write_unfinished(&dictation, &sound)),
            ..LibraryTake::default()
        };
        let ended = closed_take
            .finish_with(&dictation, || {
                dictation.delete_all().unwrap();
                assert!(dictation.left_behind().is_empty());
            })
            .unwrap();
        assert_eq!(ended.unkept.as_deref(), Some("Window words."));
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert!(dictation.left_behind().is_empty());
        assert!(closed_take.samples.is_empty());

        let _ = std::fs::remove_dir_all(root);
    }

    /// Explicitly switching Keep dictations to Never runs the full deletion
    /// operation and refreshes the runner, while routine `apply_retention`
    /// under Never leaves in-memory state intact.
    #[test]
    fn switching_keep_dictations_to_never_runs_full_deletion_unlike_routine_retention() {
        use crate::adapters::inject::InjectError;
        use crate::preferences::Retention;
        use crate::take::{TakeBlock, Waiting};

        let root = std::env::temp_dir().join(format!(
            "openramble-never-delete-all-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let mut dictation = Dictation::for_tests_in(
            root.clone(),
            crate::dictation::Delivery {
                paste: |_, _| Err(InjectError::Clipboard("busy".into())),
                copy: |_| Err(InjectError::Clipboard("busy".into())),
                types_for_you: true,
            },
        );
        dictation.stand_in = Some(crate::dictation::StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(|_| "Old stored.".into()),
        });
        let sound = vec![0.25_f32; 32_000];
        // Populate History and in-memory Last via the real window-take path.
        assert_eq!(
            dictation
                .save_library_take(&sound, None, &[], None, &mut None)
                .unwrap()
                .unkept,
            None
        );
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Old stored.")
        );
        // Remove the stand-in model so the failed LibraryTake below fails Finish.
        dictation.stand_in = None;
        let dictation = Arc::new(dictation);
        let block = TakeBlock::new(|_| {});
        let runner = Runner::new(
            Arc::clone(&dictation),
            block,
            crate::adapters::hotkey::Hotkey::RightControl,
        );
        let recorder = LibraryRecorder::default();
        let player = Player::default();

        // Populate waiting block, held take, unfinished file, and a failed
        // window recording.
        dictation.held().add_text(ramble_history::HistoryEntry {
            id: "held-1".into(),
            date: ramble_history::ReferenceDate::now(),
            text: "Old held.".into(),
            audio_file_name: None,
            voice_lock_suppressed: false,
            unconfirmed_words: None,
        });
        dictation.set_waiting_for(
            "wait-1",
            Waiting::after_paste(
                &InjectError::Clipboard("busy".into()),
                "Old waiting.".into(),
                true,
            ),
        );
        runner.later();
        assert!(runner.block().shows_words());
        drop(write_unfinished(&dictation, &sound));
        {
            let mut take = recorder.0.lock().unwrap();
            take.capture = Some(Capture::that_heard(&sound));
            take.files = Some(write_unfinished(&dictation, &sound));
            assert!(take.finish(&dictation).is_err());
        }

        let prefs = change_keep_dictations(
            &dictation,
            &runner,
            &recorder,
            &player,
            Retention::Never,
            || {},
        )
        .unwrap();
        assert_eq!(prefs.keep_dictations, Retention::Never);
        assert!(dictation.history().load().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert_eq!(dictation.waiting(), None);
        assert!(dictation.held().list().is_empty());
        assert!(dictation.left_behind().is_empty());
        assert!(recorder.0.lock().unwrap().samples.is_empty());
        assert_eq!(runner.block(), Block::Hidden);

        // Routine retention checks under Never must stay separate and leave
        // newly waiting words and held takes intact.
        dictation.held().add_text(ramble_history::HistoryEntry {
            id: "held-2".into(),
            date: ramble_history::ReferenceDate::now(),
            text: "New held.".into(),
            audio_file_name: None,
            voice_lock_suppressed: false,
            unconfirmed_words: None,
        });
        dictation.set_waiting_for(
            "wait-2",
            Waiting::after_paste(
                &InjectError::Clipboard("busy".into()),
                "New waiting.".into(),
                true,
            ),
        );
        dictation.apply_retention().unwrap();
        assert_eq!(dictation.held().list().len(), 1);
        assert_eq!(dictation.waiting().unwrap().words, "New waiting.");

        let _ = std::fs::remove_dir_all(root);
    }
}

#[derive(Default)]
pub struct LibraryRecorder(std::sync::Mutex<LibraryTake>);

impl LibraryRecorder {
    /// A recorder starting or finishing holds the lock. Never let the game
    /// wait for it here, since starting a recording also halts the game.
    pub(crate) fn uses_microphone(&self) -> bool {
        match self.0.try_lock() {
            Ok(take) => take.capture.is_some(),
            Err(TryLockError::Poisoned(e)) => e.into_inner().capture.is_some(),
            Err(TryLockError::WouldBlock) => true,
        }
    }

    /// Drop samples and recovery files of a closed window take covered by
    /// Delete all without blocking a recording that is currently finishing.
    pub fn retire_deleted(&self) {
        let mut take = match self.0.try_lock() {
            Ok(take) => take,
            Err(TryLockError::Poisoned(e)) => e.into_inner(),
            Err(TryLockError::WouldBlock) => return,
        };
        take.retire_if_deleted();
    }

    /// The app leaves: what was recorded in the window goes into History.
    /// Where History keeps nothing, words written now would reach nobody, so
    /// the sound stays on the disk for the next start.
    pub fn keep(&self, dictation: &Dictation) {
        let mut take = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if take.retire_if_deleted() {
            return;
        }
        let never = dictation.preferences().keeps_nothing();
        if !never && take.finish(dictation).is_ok() {
            return;
        }
        if take.retire_if_deleted() {
            return;
        }
        let _ = take.pause_with(Some(dictation));
        if take.retire_if_deleted() || take.samples.is_empty() {
            return take.discard();
        }
        let LibraryTake {
            samples,
            files,
            tracked,
            ..
        } = std::mem::take(&mut *take);
        dictation.keep_for_next_start_tracked(
            &samples,
            ramble_audio::ENGINE_SAMPLE_RATE,
            files,
            tracked.as_ref(),
        );
    }

    /// The page may load again. While it records, or its words are being
    /// written (which holds the lock), a page that starts anew would show
    /// nothing of that, and the microphone would stay open unseen.
    pub fn lets_the_page_reload(&self) -> bool {
        let take = match self.0.try_lock() {
            Ok(take) => take,
            Err(std::sync::TryLockError::Poisoned(e)) => e.into_inner(),
            Err(std::sync::TryLockError::WouldBlock) => return false,
        };
        take.capture.is_none() && (take.samples.is_empty() || take.is_deleted())
    }
}

/// Why the microphone did not start, as the block says it.
fn capture_line(error: &CaptureError) -> Line {
    Line::new(match error {
        CaptureError::PermissionDenied => "take.microphonePermission",
        _ => "take.noMicrophone",
    })
}

#[derive(Default)]
struct LibraryTake {
    capture: Option<Capture>,
    samples: Vec<f32>,
    device: Option<String>,
    /// Set while it was recorded. Its own, so that they end with it.
    flags: Vec<MomentFlag>,
    /// The dictation it goes on with.
    continuing: Option<Continuing>,
    /// The same sound on the disk, until there are words.
    files: Option<TakeFiles>,
    /// Keeps a closed take registered across resampling, failed recognition,
    /// and Quit so Delete all can retire it and its recovery file.
    tracked: Option<TrackedTake>,
    /// What shows its words while it goes on, where they are shown.
    shown: Option<Shown>,
    /// A stretch of it reached the longest a recording may be.
    truncated: bool,
}

impl LibraryTake {
    fn is_deleted(&self) -> bool {
        self.tracked.as_ref().is_some_and(TrackedTake::is_deleted)
    }

    fn retire_if_deleted(&mut self) -> bool {
        if self.is_deleted() {
            self.discard();
            return true;
        }
        false
    }

    #[cfg(test)]
    fn pause(&mut self) -> Result<(), Line> {
        self.pause_with(None)
    }

    fn pause_with(&mut self, dictation: Option<&Dictation>) -> Result<(), Line> {
        if let Some(capture) = self.capture.take() {
            let rate = capture.sample_rate();
            let (raw, truncated) = match dictation {
                Some(dictation) => {
                    let (closed, tracked) = dictation.close_and_track(capture, self.files.as_ref());
                    self.tracked = Some(tracked);
                    closed
                }
                None => capture.finish(),
            };
            self.truncated |= truncated;
            if let Some(shown) = &self.shown {
                shown.paused_after(&raw, rate);
            }
            if !raw.is_empty() {
                let audio =
                    ramble_audio::resample(&raw, rate).map_err(|_| Line::new("record.failed"))?;
                self.samples.extend(audio);
            }
        } else if let Some(dictation) = dictation.filter(|_| {
            self.tracked.is_none() && (!self.samples.is_empty() || self.files.is_some())
        }) {
            self.tracked = Some(dictation.track_files(self.files.as_ref()));
        }
        Ok(())
    }

    #[cfg(test)]
    fn pause_if_lost(&mut self) -> Option<Line> {
        self.pause_if_lost_with(None)
    }

    /// Pauses when the microphone is gone, and answers with what to say of it.
    fn pause_if_lost_with(&mut self, dictation: Option<&Dictation>) -> Option<Line> {
        self.capture.as_ref().filter(|it| it.is_lost())?;
        let paused = self.pause_with(dictation);
        Some(
            paused
                .err()
                .unwrap_or(capture_line(&CaptureError::NoDevice)),
        )
    }

    fn flag(&mut self, offset_ms: u64, label: Option<String>) -> MomentFlag {
        let flag = crate::roadmap::new_moment_flag(offset_ms, label);
        self.flags.push(flag.clone());
        flag
    }

    /// Hand the recording over and be empty again. If that fails, it all
    /// stays, to be finished once more.
    fn finish(&mut self, dictation: &Dictation) -> Result<WindowTake, Line> {
        self.finish_with(dictation, || {})
    }

    fn finish_with(
        &mut self,
        dictation: &Dictation,
        after_close: impl FnOnce(),
    ) -> Result<WindowTake, Line> {
        if self.retire_if_deleted() {
            return Ok(WindowTake::default());
        }
        let was_open = self.capture.is_some();
        // The words that count are written now, and nothing may hold them up.
        self.shown = None;
        if let Err(error) = self.pause_with(Some(dictation)) {
            if self.retire_if_deleted() {
                return Ok(WindowTake::default());
            }
            return Err(error);
        }
        after_close();
        if !was_open && self.retire_if_deleted() {
            return Ok(WindowTake::default());
        }
        let saved = if self.samples.is_empty() {
            if self.retire_if_deleted() {
                return Ok(WindowTake::default());
            }
            WindowTake {
                nothing_to_insert: true,
                ..WindowTake::default()
            }
        } else {
            let tracked = self
                .tracked
                .take()
                .unwrap_or_else(|| dictation.track_files(self.files.as_ref()));
            let result = dictation.save_library_take_tracked(
                &self.samples,
                self.device.as_deref(),
                &self.flags,
                self.continuing.as_ref(),
                &mut self.files,
                &tracked,
            );
            self.tracked = Some(tracked);
            result.map_err(|_| Line::new("record.failed"))?
        };
        let truncated = self.truncated;
        let is_deleted = self.is_deleted();
        self.discard();
        Ok(WindowTake {
            truncated: truncated && (!is_deleted || saved.unkept.is_some()),
            ..saved
        })
    }

    /// The words are written, or the person threw the recording away.
    fn discard(&mut self) {
        let taken = std::mem::take(self);
        if let Some(files) = taken.files {
            files.remove();
        }
        drop(taken.tracked);
    }
}

/// How loud it is right now. Whoever holds the recording is opening or closing
/// its microphone or writes its words, and then there is nothing to hear.
#[tauri::command]
pub fn library_level(recorder: State<'_, LibraryRecorder>) -> f32 {
    let take = match recorder.0.try_lock() {
        Ok(take) => take,
        Err(TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
        Err(TryLockError::WouldBlock) => return 0.,
    };
    take.capture.as_ref().map_or(0., Capture::level)
}

#[tauri::command]
pub fn library_record(
    app: tauri::AppHandle,
    action: String,
    continuing: Option<String>,
    recorder: State<'_, LibraryRecorder>,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<WindowTake, Line> {
    let mut take = recorder.0.lock().unwrap_or_else(|e| e.into_inner());
    match action.as_str() {
        "start" => {
            take.retire_if_deleted();
            if !dictation.model_is_ready() {
                return Err(Line::new("voice.missing"));
            }
            if let Some(game) = app.try_state::<Arc<VoiceGame>>() {
                game.halt(None);
            }
            if take.capture.is_none() {
                if !dictation.untrack_if_alive(&mut take.tracked) {
                    take.discard();
                }
                let take = &mut *take;
                let files = take.files.get_or_insert_with(|| dictation.begin_files());
                if take.shown.is_none() {
                    take.shown = dictation.show_pieces();
                }
                let capture = match &take.shown {
                    Some(shown) => Capture::start_streaming(files, ShownPauses::new, |rate, _| {
                        shown.sink(rate)
                    }),
                    None => Capture::start_kept(files),
                };
                let capture = match capture {
                    Ok(capture) => capture,
                    Err(error) => {
                        if !take.samples.is_empty() || take.files.is_some() {
                            take.tracked = Some(dictation.track_files(take.files.as_ref()));
                        }
                        return Err(capture_line(&error));
                    }
                };
                if take.samples.is_empty() {
                    take.continuing = continuing.map(|entry_id| Continuing {
                        entry_id,
                        began: ramble_history::ReferenceDate::now(),
                    });
                }
                take.device = capture.device_uid().map(str::to_owned);
                capture.when_lost(move || pause_without_microphone(&app));
                take.capture = Some(capture);
            }
        }
        "pause" => take.pause_with(Some(&dictation))?,
        "discard" => take.discard(),
        "finish" => return take.finish(&dictation),
        _ => {}
    }
    Ok(WindowTake::default())
}
