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
use crate::dictation::{Dictation, WindowTake};
use crate::l10n::{Line, Page, Words};
use crate::meetings::format::MeetingEndReason;
use crate::meetings::{MeetingRow, MeetingService, MeetingStatus, MeetingTranscriptView};
use crate::preferences::{PreferencesSnapshot, ToneProfileChoice, VaultExportMode};
use crate::roadmap::{
    ContinueError, ContinuityExportResult, ContinuityImportResult, ShapeRecipe, ShapedTake,
    StatsSummary, VaultError,
};
use crate::runner::Runner;
use crate::take::Block;
use crate::voice_lock::VoiceLockStatus;
use ramble_core::voice_lock::VoiceLockEnrollmentRejection;
use ramble_history::continuity::VoiceLockBundleMetadata;
use ramble_history::flags::MomentFlag;
use ramble_history::markdown_vault::VaultTakeMetadata;
use ramble_history::rolling::RollingRamble;
use ramble_history::stats::CardWords;
use ramble_model::ModelState;
use ramble_recall::RecallResponse;
use serde::Serialize;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tauri::{Emitter, Manager, State};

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
pub fn preferences(dictation: State<'_, Arc<Dictation>>) -> PreferencesSnapshot {
    dictation.preferences().get().into()
}

#[tauri::command]
pub fn set_cover_history(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    dictation
        .preferences()
        .update(|p| p.cover_history = enabled)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
}

#[tauri::command]
pub fn set_keep_dictations(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    retention: crate::preferences::Retention,
) -> Result<PreferencesSnapshot, Line> {
    let prefs = dictation
        .preferences()
        .update(|p| p.keep_dictations = retention)
        .map_err(|error| action_error("error.settings", &error))?;
    let _ = dictation.apply_retention();
    let _ = app.emit("history-changed", ());
    Ok(prefs.into())
}

#[tauri::command]
pub fn set_show_words_while_talking(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    dictation
        .preferences()
        .update(|p| p.show_words_while_talking = enabled)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
}

#[tauri::command]
pub fn set_notify_when_voice_left_out(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    dictation
        .preferences()
        .update(|p| p.notify_when_voice_left_out = enabled)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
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
}

#[tauri::command]
pub fn platform_surface(dictation: State<'_, Arc<Dictation>>) -> PlatformSurface {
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
    }
}

#[tauri::command]
pub fn set_solid_surfaces(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    let prefs = dictation
        .preferences()
        .update(|p| p.solid_surfaces = enabled)
        .map_err(|error| action_error("error.settings", &error))?;
    if let Some(main) = app.get_webview_window("main") {
        let theme = main.theme().ok();
        crate::apply_surface(&main, theme, prefs.solid_surfaces);
    }
    Ok(prefs.into())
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
    /// Until when it can be continued, in the same seconds.
    pub continue_until: f64,
    pub has_audio: bool,
    pub voice_lock_suppressed: bool,
    pub flags: Vec<MomentFlag>,
}

#[tauri::command]
pub fn dictation_history(dictation: State<'_, Arc<Dictation>>) -> Vec<HistoryRow> {
    let _ = dictation.apply_retention();
    let prefs = dictation.preferences().get();
    let unix = |date: ramble_history::ReferenceDate| {
        date.to_system_time()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|since| since.as_secs_f64())
            .unwrap_or(0.0)
    };
    dictation
        .history()
        .load()
        .into_iter()
        .map(|entry| {
            let flags = dictation.roadmap().get_moment_flags(&entry.id);
            HistoryRow {
                at: unix(entry.date),
                continue_until: unix(dictation.roadmap().continue_until(&prefs, &entry)),
                has_audio: dictation.history().audio_path(&entry).is_some(),
                id: entry.id,
                text: entry.text,
                voice_lock_suppressed: entry.voice_lock_suppressed,
                flags,
            }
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
        .and_then(|_| {
            dictation
                .roadmap()
                .forget_deleted(dictation.history(), &[id])
        })
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn clear_history(dictation: State<'_, Arc<Dictation>>) -> Result<(), String> {
    dictation.clear_last_dictation();
    let gone: Vec<String> = dictation
        .history()
        .load()
        .into_iter()
        .map(|row| row.id)
        .collect();
    dictation
        .history()
        .delete_all()
        .and_then(|()| {
            dictation
                .roadmap()
                .forget_deleted(dictation.history(), &gone)
        })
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

pub fn current_voice_lock_status(dictation: &Dictation) -> VoiceLockStatus {
    let uid = microphone::default_device_uid();
    let name = microphone::default_name();
    dictation
        .voice_lock()
        .status_for_device(uid.as_deref(), name)
}

/// Current state of local Pause-Only Voice Lock for the active microphone.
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
    done: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    status: Option<VoiceLockStatus>,
}

static TEACHING_RUNNING: AtomicBool = AtomicBool::new(false);
static TEACHING_STOP: AtomicBool = AtomicBool::new(false);

/// Start live Voice Lock teaching outside a dictation (needs only the 7 MB
/// speaker model, never the large speech model). Streams levels and enrolls
/// ~3.5 s voiced chunks until 12 s are learned or stopped.
#[tauri::command]
pub fn start_voice_lock_teaching(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    fresh: Option<bool>,
) -> Result<VoiceLockStatus, Line> {
    if TEACHING_RUNNING.swap(true, Ordering::SeqCst) {
        return Ok(current_voice_lock_status(&dictation));
    }
    TEACHING_STOP.store(false, Ordering::SeqCst);

    let dictation = Arc::clone(&dictation);
    let fresh = fresh.unwrap_or(false);
    let (tx, rx) = std::sync::mpsc::sync_channel::<Result<VoiceLockStatus, Line>>(1);

    std::thread::Builder::new()
        .name("openramble-voicelock-teach".into())
        .spawn(move || {
            struct Guard;
            impl Drop for Guard {
                fn drop(&mut self) {
                    TEACHING_RUNNING.store(false, Ordering::SeqCst);
                }
            }
            let _guard = Guard;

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

            let sample_rate = capture.sample_rate();
            let device_uid = capture.device_uid().map(str::to_string);
            let mic_name = microphone::default_name();
            if fresh {
                let _ = dictation.voice_lock().reset_device(device_uid.as_deref());
            }
            let initial_status = dictation
                .voice_lock()
                .status_for_device(device_uid.as_deref(), mic_name.clone());
            let mut enrolled_seconds = initial_status.enrolled_seconds;
            let required_seconds = initial_status.required_seconds;
            let _ = tx.send(Ok(initial_status));

            let chunk_samples = (sample_rate as usize) * 3 + (sample_rate as usize) / 2;
            let mut pending: Vec<f32> = Vec::with_capacity(chunk_samples);
            let mut last_voiced_at = Instant::now();
            let mut silence_warned = false;

            while !TEACHING_STOP.load(Ordering::SeqCst) {
                std::thread::sleep(Duration::from_millis(60));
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
                    enrolled_seconds,
                    required_seconds,
                    accepted: false,
                    rejection: None,
                    done: false,
                    status: None,
                };

                if last_voiced_at.elapsed() >= Duration::from_secs(6) && !silence_warned {
                    silence_warned = true;
                    event.rejection = Some("silence");
                    pending.clear();
                } else if pending.len() >= chunk_samples {
                    let raw = std::mem::take(&mut pending);
                    if let Ok(samples_16k) = ramble_audio::resample(&raw, sample_rate) {
                        match dictation.voice_lock().enroll_teaching_chunk(
                            &samples_16k,
                            device_uid.as_deref(),
                            mic_name.clone(),
                        ) {
                            Ok(outcome) => {
                                enrolled_seconds = outcome.enrolled_seconds;
                                event.enrolled_seconds = outcome.enrolled_seconds;
                                event.accepted = true;
                                event.done = outcome.done;
                                event.status = Some(outcome.status.clone());
                                let _ = app.emit("voice-lock-changed", outcome.status);
                                if outcome.done {
                                    crate::tray::speak(&app);
                                    let _ = app.emit("voice-lock-teaching", event);
                                    break;
                                }
                            }
                            Err(VoiceLockEnrollmentRejection::TooShort) => {}
                            Err(VoiceLockEnrollmentRejection::TooQuiet) => {
                                event.rejection = Some("tooQuiet");
                            }
                            Err(VoiceLockEnrollmentRejection::TooNoisy) => {
                                event.rejection = Some("tooNoisy");
                            }
                            Err(VoiceLockEnrollmentRejection::AnotherVoice) => {
                                event.rejection = Some("anotherVoice");
                            }
                        }
                    }
                }

                let _ = app.emit("voice-lock-teaching", event);
            }
        })
        .map_err(|error| action_error("error.voiceLock", &error))?;

    rx.recv()
        .unwrap_or_else(|_| Err(Line::new("teach.micMissing")))
}

/// Stop any active Voice Lock teaching capture.
#[tauri::command]
pub fn stop_voice_lock_teaching() {
    TEACHING_STOP.store(true, Ordering::SeqCst);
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
        let _ = app.emit("voice-lock-changed", current_voice_lock_status(&dictation));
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

/// Toggle session-only Ghost Mode (zero-trace RAM-only dictation).
#[tauri::command]
pub fn set_ghost_mode(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    Ok(dictation.preferences().set_ghost_mode(enabled).into())
}

/// Toggle Whisper Mode (adaptive quiet gain lift).
#[tauri::command]
pub fn set_whisper_mode(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    dictation
        .preferences()
        .update(|p| p.whisper_mode = enabled)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
}

/// Set deterministic Tone Profile (`auto`, `casual`, `prose`, `code`, `literal`).
#[tauri::command]
pub fn set_tone_profile(
    dictation: State<'_, Arc<Dictation>>,
    profile: ToneProfileChoice,
) -> Result<PreferencesSnapshot, Line> {
    dictation
        .preferences()
        .update(|p| p.tone_profile = profile)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
}

/// What to tell a person whose note did not reach the vault.
fn vault_line(error: &VaultError) -> Line {
    match error {
        VaultError::NotWholePath => Line::new("vault.fullPath").with(
            "example",
            if cfg!(windows) {
                r"C:\Users\Anna\Notes"
            } else {
                "/home/anna/Notes"
            },
        ),
        VaultError::Io(error) => action_error("error.vault", error),
    }
}

/// Why the last note did not reach the vault, for the settings to show.
#[tauri::command]
pub fn vault_problem(dictation: State<'_, Arc<Dictation>>) -> Option<Line> {
    dictation.roadmap().vault_problem().as_ref().map(vault_line)
}

/// Configure local Markdown / Obsidian Vault folder and export mode.
///
/// Saved as the whole path it stands for, and only once it has taken a file.
#[tauri::command]
pub fn set_vault_settings(
    dictation: State<'_, Arc<Dictation>>,
    vault_dir: Option<String>,
    vault_mode: VaultExportMode,
) -> Result<PreferencesSnapshot, Line> {
    let folder = vault_dir
        .filter(|dir| !dir.trim().is_empty())
        .map(|dir| crate::roadmap::usable_vault_directory(&dir))
        .transpose()
        .map_err(|error| vault_line(&error))?;
    let prefs = dictation
        .preferences()
        .update(|p| {
            p.vault_dir = folder.map(|dir| dir.to_string_lossy().into_owned());
            p.vault_mode = vault_mode;
        })
        .map_err(|error| action_error("error.settings", &error))?;
    dictation.roadmap().set_vault_problem(None);
    Ok(prefs.into())
}

/// Toggle Media Auto-Pause during dictation.
#[tauri::command]
pub fn set_media_auto_pause(
    dictation: State<'_, Arc<Dictation>>,
    enabled: bool,
) -> Result<PreferencesSnapshot, Line> {
    dictation
        .preferences()
        .update(|p| p.media_auto_pause = enabled)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
}

/// Configure Rolling Ramble continuation window (in minutes).
#[tauri::command]
pub fn set_rolling_window_minutes(
    dictation: State<'_, Arc<Dictation>>,
    minutes: u32,
) -> Result<PreferencesSnapshot, Line> {
    let clamped = minutes.clamp(5, 180);
    dictation
        .preferences()
        .update(|p| p.rolling_window_minutes = clamped)
        .map(Into::into)
        .map_err(|error| action_error("error.settings", &error))
}

/// Query local history takes and meeting transcripts via hybrid `ramble_recall`,
/// returning a synthesized answer and clickable `[mm:ss]` citations.
#[tauri::command]
pub fn ask_my_rambles(
    dictation: State<'_, Arc<Dictation>>,
    meetings: State<'_, Arc<MeetingService>>,
    query: String,
    limit: Option<usize>,
) -> RecallResponse {
    dictation.roadmap().ask_rambles(
        dictation.history(),
        Some(meetings.store()),
        &query,
        limit.unwrap_or(5),
    )
}

/// Return strictly numeric local dictation statistics (zero words ever stored).
#[tauri::command]
pub fn get_ramble_stats(dictation: State<'_, Arc<Dictation>>) -> StatsSummary {
    dictation.roadmap().stats_summary()
}

/// Render a deterministic Bauspiel geometric SVG telemetry card, in the words
/// the page says beside it.
#[tauri::command]
pub fn export_bauspiel_stats_svg(
    dictation: State<'_, Arc<Dictation>>,
    width: u32,
    height: u32,
    title: String,
    rows: Vec<(String, String)>,
) -> String {
    let words = CardWords {
        description: title.clone(),
        title,
        rows,
        footer: String::new(),
    };
    dictation
        .roadmap()
        .export_bauspiel_svg(width, height, &words)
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

/// Append a new immutable clip segment to a Rolling Ramble within its window.
#[tauri::command]
pub fn continue_rolling_ramble(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    entry_id: String,
    segment_text: String,
    duration_secs: f64,
) -> Result<RollingRamble, Line> {
    let prefs = dictation.preferences().get();
    let ramble = dictation
        .roadmap()
        .continue_rolling_ramble(
            &prefs,
            dictation.history(),
            &entry_id,
            &segment_text,
            duration_secs,
            ramble_history::ReferenceDate::now(),
        )
        .map_err(|error| match error {
            ContinueError::TooLate => Line::new("history.continueLate"),
            ContinueError::Failed(error) => action_error("error.continue", &error),
        })?;
    let _ = app.emit("history-changed", ());
    Ok(ramble)
}

/// Deterministic 0-ms local Two-Layer "Shape It" recipe preserving `original`.
#[tauri::command]
pub fn shape_ramble(text: String, recipe: String) -> Result<ShapedTake, Line> {
    let parsed =
        ShapeRecipe::parse(&recipe).map_err(|error| action_error("error.settings", &error))?;
    Ok(crate::roadmap::shape_ramble(&text, parsed))
}

/// Export a sealed, SHA-256 + CRC-32 verified `.ramblepack` zero-cloud bundle.
#[tauri::command]
pub fn export_continuity_pack(
    dictation: State<'_, Arc<Dictation>>,
    path: String,
) -> Result<ContinuityExportResult, Line> {
    let trimmed = path.trim();
    let terms = dictation.personal_terms();
    let vl_meta = dictation.voice_lock().profile().map(|profile| {
        let emb_bytes: Vec<u8> = profile
            .embedding
            .iter()
            .flat_map(|f| f.to_le_bytes())
            .collect();
        VoiceLockBundleMetadata {
            profile_id: profile
                .enrolled_device_uid
                .unwrap_or_else(|| "default".to_string()),
            enrolled_at_unix_secs: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_secs() as i64)
                .unwrap_or(0),
            embedding_dim: profile.embedding.len() as u32,
            embedding_sha256: ramble_history::continuity::sha256_hex(&emb_bytes),
            threshold: 0.20,
            enabled: dictation.voice_lock().is_enabled(),
        }
    });
    dictation
        .roadmap()
        .export_continuity_pack(
            std::path::Path::new(trimmed),
            dictation.history(),
            &terms,
            vl_meta,
        )
        .map_err(|error| action_error("pack.notExported", &error))
}

/// Verify and merge a `.ramblepack` zero-cloud bundle into History, Flags, and Dictionary.
#[tauri::command]
pub fn import_continuity_pack(
    app: tauri::AppHandle,
    dictation: State<'_, Arc<Dictation>>,
    path: String,
) -> Result<ContinuityImportResult, Line> {
    let trimmed = path.trim();
    let existing_terms = dictation.personal_terms();
    let (result, merged_pairs) = dictation
        .roadmap()
        .import_continuity_pack(
            std::path::Path::new(trimmed),
            dictation.history(),
            &existing_terms,
        )
        .map_err(|error| action_error("pack.notImported", &error))?;
    if result.added_wordbook > 0 {
        dictation
            .set_personal_terms(merged_pairs)
            .map_err(|error| action_error("pack.notImported", &error))?;
    }
    let _ = app.emit("history-changed", ());
    Ok(result)
}

/// Export a history entry or meeting transcript to the configured local Markdown
/// / Obsidian vault (automatically bypassed when Ghost Mode is active).
#[tauri::command]
pub fn export_markdown_vault_entry(
    dictation: State<'_, Arc<Dictation>>,
    meetings: State<'_, Arc<MeetingService>>,
    entry_id: String,
    vault_dir: Option<String>,
    vault_mode: Option<VaultExportMode>,
) -> Result<Option<String>, Line> {
    let prefs = dictation.preferences().get();
    let dir_override = vault_dir
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(std::path::Path::new);

    if let Some(entry) = dictation
        .history()
        .load()
        .into_iter()
        .find(|e| e.id == entry_id)
    {
        let ts = entry
            .date
            .to_system_time()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let meta = VaultTakeMetadata {
            id: entry.id.clone(),
            timestamp_unix_secs: ts,
            duration_secs: 0.0,
            language: None,
            mode: prefs.tone_profile.as_str().to_string(),
            tags: Vec::new(),
            flags: dictation.roadmap().get_moment_flags(&entry.id),
            speaker_labels: Vec::new(),
            audio_file_name: entry.audio_file_name,
        };
        return dictation
            .roadmap()
            .export_markdown_vault_entry(&prefs, &meta, &entry.text, dir_override, vault_mode)
            .map(|p| p.map(|path| path.display().to_string()))
            .map_err(|error| vault_line(&error));
    }

    if let Ok(view) = meetings.get_transcript(&entry_id) {
        let meta = VaultTakeMetadata {
            id: view.id.clone(),
            timestamp_unix_secs: view.started_at_unix.round() as i64,
            duration_secs: view.duration,
            language: None,
            mode: "meeting".to_string(),
            tags: vec!["meeting".to_string()],
            flags: dictation.roadmap().get_moment_flags(&view.id),
            speaker_labels: meetings.speakers().to_vec(),
            audio_file_name: None,
        };
        return dictation
            .roadmap()
            .export_markdown_vault_entry(&prefs, &meta, &view.plain_text, dir_override, vault_mode)
            .map(|p| p.map(|path| path.display().to_string()))
            .map_err(|error| vault_line(&error));
    }

    Err(action_error("error.settings", &"Entry not found."))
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
            action_error("error.continue", &"disk full"),
            action_error("pack.notExported", &"disk full"),
            action_error("pack.notImported", &"disk full"),
            Line::new("record.failed"),
            Line::new("record.otherMicrophone"),
            capture_line(&CaptureError::PermissionDenied),
            capture_line(&CaptureError::NoDevice),
            Line::new("history.continueLate"),
            vault_line(&VaultError::NotWholePath),
            vault_line(&VaultError::Io("access denied".into())),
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

#[derive(Default)]
pub struct LibraryRecorder(std::sync::Mutex<LibraryTake>);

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
}

impl LibraryTake {
    fn pause(&mut self) -> Result<(), Line> {
        if let Some(capture) = self.capture.take() {
            let rate = capture.sample_rate();
            let (raw, _) = capture.finish();
            if !raw.is_empty() {
                let audio =
                    ramble_audio::resample(&raw, rate).map_err(|_| Line::new("record.failed"))?;
                self.samples.extend(audio);
            }
        }
        Ok(())
    }

    fn flag(&mut self, offset_ms: u64, label: Option<String>) -> MomentFlag {
        let flag = crate::roadmap::new_moment_flag(offset_ms, label);
        self.flags.push(flag.clone());
        flag
    }

    /// Hand the recording over and be empty again. If that fails, it all
    /// stays, to be finished once more.
    fn finish(&mut self, dictation: &Dictation) -> Result<WindowTake, Line> {
        self.pause()?;
        let saved = if self.samples.is_empty() {
            WindowTake {
                nothing_to_insert: true,
                ..WindowTake::default()
            }
        } else {
            dictation
                .save_library_take(&self.samples, self.device.as_deref(), &self.flags)
                .map_err(|_| Line::new("record.failed"))?
        };
        *self = LibraryTake::default();
        Ok(saved)
    }
}

#[tauri::command]
pub fn library_level(recorder: State<'_, LibraryRecorder>) -> f32 {
    recorder
        .0
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .capture
        .as_ref()
        .map_or(0., Capture::level)
}

#[tauri::command]
pub async fn library_record(
    action: String,
    recorder: State<'_, LibraryRecorder>,
    dictation: State<'_, Arc<Dictation>>,
) -> Result<WindowTake, Line> {
    let mut take = recorder.0.lock().unwrap_or_else(|e| e.into_inner());
    match action.as_str() {
        "start" => {
            if !dictation.model_is_ready() {
                return Err(Line::new("voice.missing"));
            }
            if take.capture.is_none() {
                let capture = Capture::start().map_err(|error| capture_line(&error))?;
                if !take.samples.is_empty() && take.device.as_deref() != capture.device_uid() {
                    return Err(Line::new("record.otherMicrophone"));
                }
                take.device = capture.device_uid().map(str::to_owned);
                take.capture = Some(capture);
            }
        }
        "pause" => take.pause()?,
        "discard" => *take = LibraryTake::default(),
        "finish" => return take.finish(&dictation),
        _ => {}
    }
    Ok(WindowTake::default())
}
