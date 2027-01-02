//! Offline dual-track local meeting recording for Windows and Linux desktop.
//!
//! Uses the exact macOS `Recordings/` on-disk layout (`audio.wav`, `meta.json`,
//! `transcript.json`, `peaks.bin`, `.incomplete/<UUID>/` atomic publish and
//! startup crash recovery), post-recording acoustic echo cancellation, the same
//! `MeetingSegmentPolicy`, and OpenRamble's offline `ramble-engine` + Clean
//! Verbatim meeting pipeline. Zero network surface.

pub mod aligner;
pub mod capture;
pub mod echo;
pub mod format;
pub mod page;
pub mod planner;
pub mod sound;
pub mod store;
pub mod transcribe;
pub mod writer;

use crate::dictation::Dictation;
use crate::l10n::Words;
use capture::{LiveMeetingCapture, MeetingCaptureError};
use format::{
    is_valid_uuid, new_uuid_v4, MeetingEndReason, MeetingGap, MeetingRecordingMetadata,
    MeetingTranscriptionState, MeetingUtterance, SystemAudioSummary,
};
use ramble_history::flags::MomentFlag;
use ramble_history::kept::{self, Seen};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::SystemTime;
use store::{default_recordings_root, MeetingStore};

/// Current meeting recorder state shown by the UI.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingStatus {
    pub state: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_id: Option<String>,
    pub elapsed_seconds: f64,
    pub system_audio_active: bool,
    pub transcribing_count: usize,
}

/// Summary row returned by `list_meetings` and `stop_meeting`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingRow {
    pub id: String,
    pub title: Option<String>,
    pub started_at: String,
    pub started_at_unix: f64,
    pub duration: f64,
    pub transcription_state: MeetingTranscriptionState,
    pub end_reason: Option<MeetingEndReason>,
    pub is_meeting: bool,
    pub utterance_count: usize,
    pub preview: String,
}

/// Full recording + transcript payload returned by `get_meeting_transcript`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingTranscriptView {
    pub id: String,
    pub title: Option<String>,
    pub started_at: String,
    pub started_at_unix: f64,
    pub duration: f64,
    pub transcription_state: MeetingTranscriptionState,
    pub end_reason: Option<MeetingEndReason>,
    pub system_audio: SystemAudioSummary,
    pub gaps: Vec<MeetingGap>,
    pub utterances: Vec<MeetingUtterance>,
    /// The moments that were marked while it ran, in milliseconds of its sound.
    pub flags: Vec<MomentFlag>,
}

/// Called whenever the words of a recording are there, or could not be had.
pub type Changed = Box<dyn Fn() + Send>;

/// Called when the microphone of the recording that runs is gone, with whether
/// the recording stands still now.
pub type MicrophoneLost = Box<dyn FnOnce(bool) + Send>;

struct ActiveSession {
    id: String,
    metadata: MeetingRecordingMetadata,
    capture: LiveMeetingCapture,
}

/// Stateful desktop meeting recorder and library service.
pub struct MeetingService {
    store: MeetingStore,
    dictation: Arc<Dictation>,
    words: Words,
    active: Mutex<Option<ActiveSession>>,
    /// Whether one runs, for whoever must not wait: `active` is held while its
    /// microphone opens.
    is_recording: AtomicBool,
    /// The recordings that were stopped and could not be put into the list, as
    /// on a full disk. They are whole, and wait beside it.
    left_beside: Mutex<HashSet<String>>,
    /// The recordings whose words are being written now, or stand in the line.
    transcribing: Mutex<HashSet<String>>,
    /// Held by the one that is written now: an hour of sound fills memory once.
    turn: Mutex<()>,
    /// Set when the app leaves.
    leaving: AtomicBool,
    /// What the list shows of each transcript, and the file it was read in: a
    /// list of recordings does not read every word that was said in them.
    glances: Mutex<HashMap<String, (Seen, Glance)>>,
}

/// How many lines a transcript has, and what the first one says.
type Glance = (usize, String);

impl MeetingService {
    pub fn open(support_root: &Path, dictation: Arc<Dictation>, words: Words) -> Self {
        let root = default_recordings_root(support_root);
        Self {
            store: MeetingStore::new(root),
            dictation,
            words,
            active: Mutex::new(None),
            is_recording: AtomicBool::new(false),
            left_beside: Mutex::default(),
            transcribing: Mutex::new(HashSet::new()),
            turn: Mutex::new(()),
            leaving: AtomicBool::new(false),
            glances: Mutex::default(),
        }
    }

    pub fn store(&self) -> &MeetingStore {
        &self.store
    }

    /// What the two sides of a meeting are called: the person at this
    /// computer, and everyone else.
    pub fn speakers(&self) -> [String; 2] {
        ["meetings.you", "meetings.them"].map(|id| self.words.say(id, &[]))
    }

    /// Recover any incomplete recordings left behind by an earlier crash.
    pub fn recover_incomplete(&self) -> Vec<MeetingRecordingMetadata> {
        self.recover_beside(&self.active())
    }

    fn recover_beside(&self, active: &Option<ActiveSession>) -> Vec<MeetingRecordingMetadata> {
        let active_ids = active.iter().map(|session| session.id.clone()).collect();
        self.store
            .recover_incomplete_excluding(&active_ids, SystemTime::now())
    }

    /// Put into the list what could not be put there when it was stopped. The
    /// next start does it too, and nobody should have to wait for that.
    fn bring_back(&self) {
        let mut left = self.left_beside();
        if left.is_empty() {
            return;
        }
        // The list does not wait for a microphone that is being opened.
        let Ok(active) = self.active.try_lock() else {
            return;
        };
        self.recover_beside(&active);
        left.retain(|id| self.store.incomplete_directory(id).exists());
    }

    fn left_beside(&self) -> MutexGuard<'_, HashSet<String>> {
        self.left_beside.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Whether a recording runs. Answered at once, also while one starts.
    pub fn is_recording(&self) -> bool {
        self.is_recording.load(Ordering::SeqCst)
    }

    pub fn status(&self) -> MeetingStatus {
        let transcribing_count = self.transcribing_count();
        let active = self.active();
        if let Some(session) = active.as_ref() {
            MeetingStatus {
                state: if session.capture.is_paused() {
                    "paused"
                } else {
                    "recording"
                },
                active_id: Some(session.id.clone()),
                elapsed_seconds: session.capture.elapsed_seconds(),
                system_audio_active: session.capture.system_audio_active(),
                transcribing_count,
            }
        } else if transcribing_count > 0 {
            MeetingStatus {
                state: "transcribing",
                active_id: None,
                elapsed_seconds: 0.0,
                system_audio_active: false,
                transcribing_count,
            }
        } else {
            MeetingStatus {
                state: "idle",
                active_id: None,
                elapsed_seconds: 0.0,
                system_audio_active: false,
                transcribing_count: 0,
            }
        }
    }

    /// Start a new dual-track meeting recording in `.incomplete/<UUID>/`.
    pub fn start(
        self: &Arc<Self>,
        capture_system: bool,
        lost: MicrophoneLost,
    ) -> Result<MeetingStatus, String> {
        let mut active = self.active();
        if active.is_some() {
            return Err("A meeting recording is already running.".into());
        }

        let id = new_uuid_v4();
        let metadata = MeetingRecordingMetadata::new(
            id.clone(),
            SystemTime::now(),
            SystemAudioSummary {
                was_requested: capture_system,
                ..Default::default()
            },
        );
        self.store
            .write_metadata(&metadata, true)
            .map_err(|e| e.to_string())?;

        let incomplete_dir = self.store.incomplete_directory(&id);
        let capture = match LiveMeetingCapture::start(&incomplete_dir, capture_system) {
            Ok(capture) => capture,
            Err(err) => {
                let _ = std::fs::remove_dir_all(&incomplete_dir);
                return Err(capture_error_message(err));
            }
        };

        self.watch_the_microphone(&capture, lost);
        let system_audio_active = capture.system_audio_active();
        *active = Some(ActiveSession {
            id: id.clone(),
            metadata,
            capture,
        });
        self.is_recording.store(true, Ordering::SeqCst);
        self.dictation.sound_is_recorded(system_audio_active);
        let transcribing_count = self.transcribing_count();

        Ok(MeetingStatus {
            state: "recording",
            active_id: Some(id),
            elapsed_seconds: 0.0,
            system_audio_active,
            transcribing_count,
        })
    }

    /// Close the microphone and the sound of the computer until `resume`. The
    /// recording is still the one that runs.
    pub fn pause(&self) -> MeetingStatus {
        if let Some(session) = self.active().as_mut() {
            session.capture.pause();
        }
        self.status()
    }

    /// Go on with it. One whose microphone does not open stays paused.
    pub fn resume(self: &Arc<Self>, lost: MicrophoneLost) -> Result<MeetingStatus, String> {
        {
            let mut active = self.active();
            let session = active.as_mut().ok_or_else(nothing_runs)?;
            if session.capture.is_paused() {
                session.capture.resume().map_err(capture_error_message)?;
                self.watch_the_microphone(&session.capture, lost);
            }
        }
        Ok(self.status())
    }

    /// Look after the microphone while it is open. Unplugged, it hears nothing
    /// more, and the person would learn it from the finished recording.
    fn watch_the_microphone(self: &Arc<Self>, capture: &LiveMeetingCapture, lost: MicrophoneLost) {
        let service = Arc::downgrade(self);
        capture.when_microphone_is_lost(move || {
            let service = service.upgrade();
            if let Some(is_paused) = service.and_then(|it| it.go_on_without_microphone()) {
                lost(is_paused);
            }
        });
    }

    /// Answers whether the recording stands still now, or with nothing where
    /// another one runs already.
    fn go_on_without_microphone(&self) -> Option<bool> {
        let mut active = self.active();
        let capture = &mut active.as_mut()?.capture;
        capture.microphone_is_lost().then(|| {
            capture.go_on_without_microphone();
            capture.is_paused()
        })
    }

    /// Mark this moment of the recording that runs, and answer where it is in
    /// its sound, in milliseconds.
    pub fn flag(&self) -> Result<u64, String> {
        let active = self.active();
        let session = active.as_ref().ok_or_else(nothing_runs)?;
        let offset_ms = (session.capture.elapsed_seconds() * 1000.0) as u64;
        self.dictation
            .roadmap()
            .flag_recording(&session.id, offset_ms)
            .map_err(|e| e.to_string())?;
        Ok(offset_ms)
    }

    /// How loud the recording that runs is now, from 0 to 1. Asked for every
    /// picture that is drawn, so it never waits: nothing is heard while a
    /// microphone opens.
    pub fn level(&self) -> f32 {
        let active = self.active.try_lock();
        let session = active.as_ref().ok().and_then(|active| active.as_ref());
        session.map_or(0.0, |session| session.capture.level())
    }

    fn active(&self) -> MutexGuard<'_, Option<ActiveSession>> {
        self.active.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Stop the active meeting recording, publish it atomically, and write its
    /// words down in the background (calling `changed` when done).
    pub fn stop(
        self: &Arc<Self>,
        reason: MeetingEndReason,
        changed: Changed,
    ) -> Result<MeetingRow, String> {
        // Held until it is published: the name that is typed for it while the
        // button is pressed finds it, as the one that runs or in the list.
        let mut active = self.active();
        self.is_recording.store(false, Ordering::SeqCst);
        self.dictation.sound_is_recorded(false);
        let session = active.take().ok_or_else(nothing_runs)?;

        let summary = session.capture.stop(reason);
        let mut metadata = session.metadata;
        metadata.duration = summary.duration;
        metadata.microphone_device_name = summary.microphone_device_name;
        metadata.microphone_ever_delivered_audio = Some(summary.microphone_ever_delivered_audio);
        metadata.system_audio = summary.system_audio;
        metadata.gaps = summary.gaps;
        metadata.pauses = summary.pauses;
        metadata.end_reason = Some(summary.end_reason);

        let will_transcribe = summary.frame_count > 0 && self.dictation.model_is_ready();
        metadata.transcription_state = if summary.frame_count == 0 {
            MeetingTranscriptionState::Complete
        } else if will_transcribe {
            MeetingTranscriptionState::Live
        } else {
            MeetingTranscriptionState::WaitingForModel
        };

        let written = self.store.write_metadata(&metadata, true);
        if let Err(error) = written.and_then(|()| self.store.publish(&session.id)) {
            // Its sound is whole on the disk, and comes into the list later.
            self.left_beside().insert(session.id);
            return Err(error.to_string());
        }
        drop(active);

        if will_transcribe {
            self.transcribe(vec![session.id], changed);
        }

        Ok(self.row_from_metadata(metadata))
    }

    /// Cleanly seal and publish an active recording if the app is quitting.
    /// The next start writes its words down.
    pub fn shutdown(self: &Arc<Self>) {
        self.leaving.store(true, Ordering::SeqCst);
        for id in self.being_transcribed().iter() {
            self.note_state(id, MeetingTranscriptionState::Live);
        }
        crate::said::end_before_leaving(&self.dictation, self);
        // Last: it waits for a microphone that is being opened.
        let _ = self.stop(MeetingEndReason::ApplicationQuit, Box::new(|| {}));
    }

    /// Write down the words of every recording that still waits for them: made
    /// before the speech model was there, or left when the app was quit.
    pub fn transcribe_waiting(self: &Arc<Self>, changed: Changed) {
        let waiting = self
            .store
            .list()
            .into_iter()
            .filter(|meta| waits_for_words(meta, || self.store.transcript(&meta.id).is_some()))
            .map(|meta| meta.id)
            .collect();
        self.transcribe(waiting, changed);
    }

    /// Write down the words of published recordings on a background thread,
    /// one after another.
    pub fn transcribe(self: &Arc<Self>, ids: Vec<String>, changed: Changed) {
        if self.leaving.load(Ordering::SeqCst) || !self.dictation.model_is_ready() {
            return;
        }
        let ids: Vec<String> = {
            let mut line = self.being_transcribed();
            ids.into_iter()
                .filter(|id| is_valid_uuid(id) && line.insert(id.clone()))
                .collect()
        };
        if ids.is_empty() {
            return;
        }
        let service = Arc::clone(self);
        let _ = std::thread::Builder::new()
            .name("openramble-meeting-transcribe".into())
            .spawn(move || {
                for id in ids {
                    service.transcribe_one(&id);
                    service.being_transcribed().remove(&id);
                    changed();
                }
            });
    }

    fn transcribe_one(&self, id: &str) {
        let _turn = self.turn.lock().unwrap_or_else(|p| p.into_inner());
        let goes_on = || !self.leaving.load(Ordering::SeqCst) && self.store.is_published(id);
        if !goes_on() {
            return;
        }
        // Said first and taken back by success: a recording that ends the app
        // itself is tried again when the person asks, and not at every start.
        self.note_state(id, MeetingTranscriptionState::Failed);
        let pipeline = self.dictation.meeting_text_pipeline();
        let result = transcribe::transcribe_recording_with(
            &self.store,
            id,
            &pipeline,
            goes_on,
            |cut, samples| self.dictation.has_speech_after(cut, samples),
            |_channel, samples| self.dictation.transcribe_meeting_segment(samples),
        );
        if let Err(err) = result {
            eprintln!("Meeting transcription failed for {id}: {err}");
        }
    }

    fn being_transcribed(&self) -> MutexGuard<'_, HashSet<String>> {
        self.transcribing.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// How many the person waits for.
    fn transcribing_count(&self) -> usize {
        let just_deleted = self.dictation.roadmap().just_deleted().all();
        let transcribing = self.being_transcribed();
        transcribing.difference(&just_deleted).count()
    }

    /// Writes where the words of a recording stand. One that was deleted stays so.
    fn note_state(&self, id: &str, state: MeetingTranscriptionState) {
        let _ = self
            .store
            .change_metadata(id, |meta| meta.transcription_state = state);
    }

    /// What the person sees of it: written now, or as the disk has it.
    fn state_of(&self, meta: &MeetingRecordingMetadata) -> MeetingTranscriptionState {
        if self.being_transcribed().contains(&meta.id) {
            MeetingTranscriptionState::Live
        } else {
            meta.transcription_state
        }
    }

    /// List every published recording, newest first.
    pub fn list(&self) -> Vec<MeetingRow> {
        self.bring_back();
        let just_deleted = self.dictation.roadmap().just_deleted().all();
        self.store
            .list()
            .into_iter()
            .filter(|meta| !just_deleted.contains(&meta.id))
            .map(|meta| self.row_from_metadata(meta))
            .collect()
    }

    /// Whether the person has this recording: published, and not deleted a
    /// moment ago.
    pub fn is_here(&self, id: &str) -> bool {
        self.store.is_published(id) && !self.dictation.roadmap().just_deleted().has(id)
    }

    /// Give a recording a name, also the one that runs. Nothing takes it away.
    pub fn rename(&self, id: &str, title: Option<String>) -> Result<(), String> {
        let title = title
            .map(|title| title.trim().to_string())
            .filter(|title| !title.is_empty());
        // Held to the end, for the reason `stop` holds it.
        let mut active = self.active();
        if let Some(session) = active.as_mut().filter(|session| session.id == id) {
            session.metadata.title = title;
            return self
                .store
                .write_metadata(&session.metadata, true)
                .map_err(|e| e.to_string());
        }
        let is_renamed = self.is_here(id)
            && self
                .store
                .change_metadata(id, |meta| meta.title = title)
                .map_err(|e| e.to_string())?;
        is_renamed
            .then_some(())
            .ok_or_else(|| "Recording not found.".to_string())
    }

    /// Read one recording's full metadata and chronological utterances.
    pub fn get_transcript(&self, id: &str) -> Result<MeetingTranscriptView, String> {
        if !is_valid_uuid(id) {
            return Err("Invalid recording identifier.".into());
        }
        let meta = self
            .store
            .metadata(id)
            .filter(|_| self.is_here(id))
            .ok_or_else(|| "Recording not found.".to_string())?;
        let transcript = self.store.transcript(id).unwrap_or_default();
        Ok(MeetingTranscriptView {
            started_at_unix: meta.started_at_unix(),
            transcription_state: self.state_of(&meta),
            id: meta.id,
            title: meta.title,
            started_at: meta.started_at,
            duration: meta.duration,
            end_reason: meta.end_reason,
            system_audio: meta.system_audio,
            gaps: meta.gaps,
            utterances: transcript.utterances,
            flags: self.dictation.roadmap().get_moment_flags(id),
        })
    }

    /// The sound of a recording, to be played.
    pub fn sound_file(&self, id: &str) -> Result<PathBuf, String> {
        self.is_here(id)
            .then(|| self.store.audio_path(id))
            .flatten()
            .ok_or_else(|| "Recording not found.".to_string())
    }

    /// How loud a recording is along its length, in as many slices as the
    /// field has reeds. Empty when there is nothing to draw.
    pub fn loudness(&self, id: &str) -> Vec<u32> {
        let peaks = self
            .is_here(id)
            .then(|| self.store.peaks_path(id))
            .flatten()
            .and_then(|path| std::fs::read(path).ok())
            .unwrap_or_default();
        ramble_page::slices(&ramble_page::loudness(&peaks))
    }

    /// Makes one page of a recording, with its words and its sound, and saves it
    /// into `folder`. `title` and `when` are what stands at its head.
    pub fn make_page(
        &self,
        id: &str,
        title: &str,
        when: &str,
        folder: &Path,
    ) -> Result<PathBuf, String> {
        if !is_valid_uuid(id) {
            return Err("Invalid recording identifier.".into());
        }
        let meta = self
            .store
            .metadata(id)
            .filter(|_| self.is_here(id))
            .ok_or_else(|| "Recording not found.".to_string())?;
        let transcript = self.store.transcript(id).unwrap_or_default();
        let peaks = self
            .store
            .peaks_path(id)
            .and_then(|path| std::fs::read(path).ok())
            .unwrap_or_default();
        let sound = self
            .store
            .audio_path(id)
            .map(|path| sound::compress(&path))
            .transpose()
            .map_err(|error| error.to_string())?;
        let head = [title.to_owned(), when.to_owned()];
        let page = page::page_of(
            &meta,
            &transcript,
            &peaks,
            sound.is_some(),
            head,
            &self.words,
        );
        let page = page.with(&sound.unwrap_or_default());
        page::save(folder, &ramble_page::file_name(title), page.as_bytes())
            .map_err(|error| error.to_string())
    }

    /// Permanently delete a published recording directory.
    pub fn delete(&self, id: &str) -> Result<(), String> {
        self.store.delete(id).map_err(|e| e.to_string())?;
        self.glances().remove(id);
        // It is gone whatever happens to its flags, which nobody can see now.
        if let Err(error) = self.dictation.roadmap().forget_flags(id) {
            eprintln!("The flags of a deleted recording stay on the disk: {error}");
        }
        Ok(())
    }

    fn glances(&self) -> MutexGuard<'_, HashMap<String, (Seen, Glance)>> {
        self.glances.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn glance(&self, id: &str) -> Glance {
        let Some(seen) = kept::seen(&self.store.transcript_path(id)) else {
            return Glance::default();
        };
        if let Some((_, known)) = self.glances().get(id).filter(|(it, _)| *it == seen) {
            return known.clone();
        }
        let lines = self.store.transcript(id).unwrap_or_default().utterances;
        let mut said = lines.iter().map(|line| line.text.trim());
        let first = said.find(|text| !text.is_empty()).unwrap_or_default();
        let glance = (lines.len(), first.to_string());
        self.glances().insert(id.into(), (seen, glance.clone()));
        glance
    }

    fn row_from_metadata(&self, meta: MeetingRecordingMetadata) -> MeetingRow {
        let (utterance_count, preview) = self.glance(&meta.id);
        MeetingRow {
            started_at_unix: meta.started_at_unix(),
            transcription_state: self.state_of(&meta),
            is_meeting: meta.is_meeting(),
            id: meta.id,
            title: meta.title,
            started_at: meta.started_at,
            duration: meta.duration,
            end_reason: meta.end_reason,
            utterance_count,
            preview,
        }
    }
}

/// Whether the words of a recording are still to be written, without anybody
/// asking. A failure is not: the person sees it and can try again.
fn waits_for_words(meta: &MeetingRecordingMetadata, has_transcript: impl FnOnce() -> bool) -> bool {
    match meta.transcription_state {
        MeetingTranscriptionState::WaitingForModel | MeetingTranscriptionState::Live => true,
        // Found again after a crash, before anything was written down.
        MeetingTranscriptionState::Partial => !has_transcript(),
        _ => false,
    }
}

fn capture_error_message(error: MeetingCaptureError) -> String {
    error.to_string()
}

fn nothing_runs() -> String {
    "No meeting recording is currently running.".into()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dictation::Delivery;
    use crate::meetings::format::{
        system_time_from_unix_secs, MeetingChannel, MeetingTranscript, MeetingUtterance,
    };
    use crate::meetings::writer::MeetingWriter;

    fn test_service(name: &str) -> (std::path::PathBuf, Arc<MeetingService>) {
        let dir = std::env::temp_dir().join(format!(
            "openramble-meeting-service-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let dictation = Arc::new(Dictation::for_tests(Delivery {
            paste: |_, _| Ok(()),
            copy: |_| Ok(()),
            types_for_you: true,
        }));
        let service = MeetingService {
            store: MeetingStore::new(dir.join("Recordings")),
            dictation,
            words: Words::with_system(&dir, vec!["en".into()]),
            active: Mutex::new(None),
            is_recording: AtomicBool::new(false),
            left_beside: Mutex::default(),
            transcribing: Mutex::new(HashSet::new()),
            turn: Mutex::new(()),
            leaving: AtomicBool::new(false),
            glances: Mutex::default(),
        };
        (dir, Arc::new(service))
    }

    /// No recording is left without its words and without a word about it.
    #[test]
    fn a_recording_without_words_waits_for_them_until_it_fails() {
        use MeetingTranscriptionState::{Complete, Failed, Live, Partial, WaitingForModel};
        let (dir, service) = test_service("waiting");
        let id = new_uuid_v4();
        let mut meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary::default(),
        );
        for (state, has_transcript, waits) in [
            (WaitingForModel, false, true),
            (Live, false, true),
            (Partial, false, true),
            (Partial, true, false),
            (Failed, false, false),
            (Complete, false, false),
        ] {
            meta.transcription_state = state;
            assert_eq!(
                waits_for_words(&meta, || has_transcript),
                waits,
                "{state:?}"
            );
        }

        // Quit in the middle of it: the next start goes on, and until then
        // the row does not call it a failure.
        meta.transcription_state = Failed;
        service.store().write_metadata(&meta, false).unwrap();
        service.being_transcribed().insert(id.clone());
        assert_eq!(service.list()[0].transcription_state, Live);
        service.shutdown();
        assert_eq!(
            service.store().metadata(&id).unwrap().transcription_state,
            Live
        );

        // One that is deleted meanwhile does not come back.
        service.delete(&id).unwrap();
        service.note_state(&id, Failed);
        service.transcribe_one(&id);
        assert!(!service.store().directory(&id).exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn service_recovers_lists_reads_transcript_and_deletes_meetings() {
        let (dir, service) = test_service("lifecycle");
        assert_eq!(service.status().state, "idle");
        assert!(service.list().is_empty());

        // Simulate a crashed dual-track recording left in .incomplete/<UUID>/.
        let id = new_uuid_v4();
        let mut meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary {
                was_requested: true,
                ever_delivered_buffers: true,
                ever_delivered_audio: true,
                output_transport: Some("pipewire-monitor".into()),
            },
        );
        meta.transcription_state = MeetingTranscriptionState::Live;
        service.store().write_metadata(&meta, true).unwrap();

        let mut writer = MeetingWriter::new(&service.store().incomplete_directory(&id));
        writer.open().unwrap();
        writer
            .append(&vec![0.25; 16_000], &vec![-0.15; 16_000])
            .unwrap();
        writer.abandon();

        let recovered = service.recover_incomplete();
        assert_eq!(recovered.len(), 1);
        assert_eq!(
            recovered[0].end_reason,
            Some(MeetingEndReason::CrashRecovered)
        );
        assert_eq!(
            recovered[0].transcription_state,
            MeetingTranscriptionState::Partial
        );

        let mut tx = MeetingTranscript::default();
        tx.utterances.push(MeetingUtterance::new(
            MeetingChannel::Microphone,
            0.0,
            0.5,
            "Testing You channel.",
            false,
        ));
        tx.utterances.push(MeetingUtterance::new(
            MeetingChannel::System,
            0.5,
            1.0,
            "Testing Them channel.",
            false,
        ));
        tx.decoded_frames.insert(MeetingChannel::Microphone, 16_000);
        tx.decoded_frames.insert(MeetingChannel::System, 16_000);
        service.store().write_transcript(&id, &tx, false).unwrap();

        let rows = service.list();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, id);
        assert!(rows[0].is_meeting);
        assert_eq!(rows[0].utterance_count, 2);
        assert_eq!(rows[0].preview, "Testing You channel.");

        // An hour of words is not read again for every look at the list. This
        // one makes no sense and looks like the same file.
        let path = service.store().transcript_path(&id);
        let (words, was) = (
            std::fs::read(&path).unwrap(),
            std::fs::metadata(&path).unwrap(),
        );
        std::fs::write(&path, vec![b' '; words.len()]).unwrap();
        let file = std::fs::File::options().write(true).open(&path).unwrap();
        file.set_modified(was.modified().unwrap()).unwrap();
        assert_eq!(service.list()[0].preview, "Testing You channel.");
        // Words that were written meanwhile are.
        tx.utterances.remove(0);
        service.store().write_transcript(&id, &tx, false).unwrap();
        let row = service.list().remove(0);
        assert_eq!(
            (row.utterance_count, &*row.preview),
            (1, "Testing Them channel.")
        );
        std::fs::write(&path, words).unwrap();

        let view = service.get_transcript(&id).unwrap();
        assert_eq!(view.utterances.len(), 2);

        // One page with the words and the sound, in the app's language, never
        // over another file.
        service.words.choose("ru").unwrap();
        let folder = dir.join("downloads");
        std::fs::create_dir_all(&folder).unwrap();
        let first = service
            .make_page(&id, "Созвон: пятница", "14:00", &folder)
            .unwrap();
        let second = service
            .make_page(&id, "Созвон: пятница", "14:00", &folder)
            .unwrap();
        assert_eq!(first, folder.join("Созвон. пятница.html"));
        assert_eq!(second, folder.join("Созвон. пятница 2.html"));
        let page = std::fs::read_to_string(first).unwrap();
        for part in [
            "lang=\"ru\"",
            ">Я</b>",
            "Testing You channel.",
            "src=\"data:audio/webm;base64,GkXf",
        ] {
            assert!(page.contains(part), "{part}");
        }
        assert!(service
            .make_page("../etc/passwd", "x", "", &folder)
            .is_err());

        // Invalid UUID must be rejected cleanly (no path traversal).
        assert!(service.get_transcript("../etc/passwd").is_err());
        assert!(service.delete("../etc/passwd").is_err());

        service.delete(&id).unwrap();
        assert!(service.list().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A published recording of half a second, as `stop` leaves it.
    fn published(service: &MeetingService) -> String {
        let id = new_uuid_v4();
        let meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary::default(),
        );
        service.store().write_metadata(&meta, false).unwrap();
        let mut writer = MeetingWriter::new(&service.store().directory(&id));
        writer.open().unwrap();
        writer
            .append(&vec![0.25; 8_000], &vec![0.0; 8_000])
            .unwrap();
        writer.finish().unwrap();
        id
    }

    /// One that runs and has heard a second, with the computer's sound or
    /// without it.
    fn one_that_runs(service: &MeetingService, capture_system: bool) -> String {
        let id = new_uuid_v4();
        let metadata = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary::default(),
        );
        service.store().write_metadata(&metadata, true).unwrap();
        let beside = service.store().incomplete_directory(&id);
        let capture = LiveMeetingCapture::that_heard_a_second(&beside, capture_system);
        *service.active() = Some(ActiveSession {
            id: id.clone(),
            metadata,
            capture,
        });
        id
    }

    /// Unplugged, it is said. The other side of a call is still recorded, and
    /// where nothing is left to hear the recording stands still with its sound.
    #[test]
    fn a_recording_goes_on_without_its_microphone_only_while_it_hears_the_computer() {
        let microphone = MeetingChannel::Microphone;
        // A headset takes both with it.
        let headset = [MeetingChannel::System, microphone];
        for (capture_system, unplugged, state) in [
            (false, &headset[1..], "paused"),
            (true, &headset[1..], "recording"),
            (true, &headset[..], "paused"),
        ] {
            let (dir, service) = test_service("unplugged");
            let id = one_that_runs(&service, capture_system);
            let (say, told) = std::sync::mpsc::channel();
            {
                let active = service.active();
                let capture = &active.as_ref().unwrap().capture;
                let lost = Box::new(move |is_paused| say.send(is_paused).unwrap());
                service.watch_the_microphone(capture, lost);
                unplugged.iter().for_each(|one| capture.lose(*one));
            }
            let said = told.recv_timeout(std::time::Duration::from_secs(10));
            assert_eq!(said, Ok(state == "paused"));
            assert_eq!(service.status().state, state);

            let kept = service.stop(MeetingEndReason::StoppedByUser, Box::new(|| {}));
            let kept = kept.unwrap();
            assert_eq!(kept.id, id);
            assert!(kept.duration >= 1.0, "{}", kept.duration);
            let _ = std::fs::remove_dir_all(&dir);
        }
    }

    /// It could not be put into the list when it was stopped. It does not run
    /// any more, its sound is there, and the list has it as soon as it can.
    #[test]
    fn a_recording_that_could_not_be_stopped_well_comes_into_the_list_later() {
        let (dir, service) = test_service("left-beside");
        let id = one_that_runs(&service, false);
        let beside = service.store().incomplete_directory(&id);
        assert_eq!(service.status().state, "recording");

        // Something stands in its place, as when the disk is full or closed.
        let place = service.store().directory(&id);
        std::fs::create_dir(&place).unwrap();
        std::fs::write(place.join("in the way"), "").unwrap();
        let stopped = service.stop(MeetingEndReason::StoppedByUser, Box::new(|| {}));
        assert!(stopped.is_err());
        assert!(!service.is_recording());
        assert_eq!(service.status().state, "idle");
        assert!(service.resume(Box::new(|_| {})).is_err());
        assert!(service.list().is_empty() && beside.exists());

        std::fs::remove_dir_all(&place).unwrap();
        let rows = service.list();
        assert_eq!((rows.len(), &rows[0].id, rows[0].duration), (1, &id, 1.0));
        assert!(!beside.exists() && service.left_beside().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Its words are written down in the background, and what that notes about
    /// it does not take away a name that was given meanwhile, or the other way.
    #[test]
    fn a_name_and_the_state_of_its_words_leave_each_other_alone() {
        let (dir, service) = test_service("rename");
        let id = published(&service);
        std::thread::scope(|scope| {
            scope.spawn(|| {
                for _ in 0..20 {
                    service.note_state(&id, MeetingTranscriptionState::Failed);
                    service.note_state(&id, MeetingTranscriptionState::Complete);
                }
            });
            for number in 0..20 {
                service
                    .rename(&id, Some(format!(" Call {number} ")))
                    .unwrap();
            }
        });
        let row = service.list().remove(0);
        assert_eq!(row.title.as_deref(), Some("Call 19"));
        assert_eq!(row.transcription_state, MeetingTranscriptionState::Complete);

        service.rename(&id, Some("  ".into())).unwrap();
        assert_eq!(service.get_transcript(&id).unwrap().title, None);
        assert!(service.rename(&new_uuid_v4(), None).is_err());
        assert!(service.rename("../etc", Some("x".into())).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_recording_shows_its_flags_and_is_nowhere_once_it_is_deleted() {
        let (dir, service) = test_service("flags");
        let id = published(&service);
        assert!(service.flag().is_err(), "nothing runs");
        assert_eq!(service.level(), 0.0);
        assert_eq!(service.pause().state, "idle");
        assert!(service.resume(Box::new(|_| {})).is_err());
        let roadmap = service.dictation.roadmap();
        for offset_ms in [400, 100] {
            roadmap.flag_recording(&id, offset_ms).unwrap();
        }
        let view = service.get_transcript(&id).unwrap();
        let moments: Vec<u64> = view.flags.iter().map(|flag| flag.offset_ms).collect();
        assert_eq!(moments, [100, 400]);

        service.being_transcribed().insert(id.clone());
        roadmap.just_deleted().hide(vec![id.clone()]);
        assert!(service.list().is_empty() && !service.is_here(&id));
        assert!(service.get_transcript(&id).is_err());
        assert!(service.sound_file(&id).is_err() && service.loudness(&id).is_empty());
        assert!(service.rename(&id, None).is_err());
        assert_eq!(service.status().state, "idle", "nobody waits for its words");
        roadmap.just_deleted().put_back();
        assert_eq!(service.list().len(), 1);
        assert_eq!(service.status().state, "transcribing");
        service.being_transcribed().clear();

        // The app leaves while it could still come back.
        roadmap.just_deleted().hide(vec![id.clone()]);
        service.shutdown();
        assert!(!service.store().directory(&id).exists());
        assert!(roadmap.get_moment_flags(&id).is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
