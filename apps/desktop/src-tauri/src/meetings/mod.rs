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
    format_plain_text, is_valid_uuid, new_uuid_v4, MeetingEndReason, MeetingGap,
    MeetingRecordingMetadata, MeetingTranscriptionState, MeetingUtterance, SystemAudioSummary,
};
use serde::Serialize;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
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
    pub plain_text: String,
}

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
    transcribing: Arc<Mutex<HashSet<String>>>,
}

impl MeetingService {
    pub fn open(support_root: &Path, dictation: Arc<Dictation>, words: Words) -> Self {
        let root = default_recordings_root(support_root);
        Self {
            store: MeetingStore::new(root),
            dictation,
            words,
            active: Mutex::new(None),
            transcribing: Arc::new(Mutex::new(HashSet::new())),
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
        let active_ids: HashSet<String> = self
            .active
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .as_ref()
            .map(|s| s.id.clone())
            .into_iter()
            .collect();
        self.store
            .recover_incomplete_excluding(&active_ids, SystemTime::now())
    }

    pub fn status(&self) -> MeetingStatus {
        let transcribing_count = self
            .transcribing
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .len();
        let active = self.active.lock().unwrap_or_else(|p| p.into_inner());
        if let Some(session) = active.as_ref() {
            MeetingStatus {
                state: "recording",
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
    pub fn start(&self, capture_system: bool) -> Result<MeetingStatus, String> {
        let mut active = self.active.lock().unwrap_or_else(|p| p.into_inner());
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

        let system_audio_active = capture.system_audio_active();
        *active = Some(ActiveSession {
            id: id.clone(),
            metadata,
            capture,
        });

        let transcribing_count = self
            .transcribing
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .len();

        Ok(MeetingStatus {
            state: "recording",
            active_id: Some(id),
            elapsed_seconds: 0.0,
            system_audio_active,
            transcribing_count,
        })
    }

    /// Stop the active meeting recording, publish it atomically, and optionally
    /// start background offline transcription (calling `on_transcribed` when done).
    pub fn stop(
        &self,
        reason: MeetingEndReason,
        on_transcribed: Option<Box<dyn FnOnce(String) + Send>>,
    ) -> Result<MeetingRow, String> {
        let session = self
            .active
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .take()
            .ok_or_else(|| "No meeting recording is currently running.".to_string())?;

        let summary = session.capture.stop(reason);
        let mut metadata = session.metadata;
        metadata.duration = summary.duration;
        metadata.microphone_device_name = summary.microphone_device_name;
        metadata.microphone_ever_delivered_audio = Some(summary.microphone_ever_delivered_audio);
        metadata.system_audio = summary.system_audio;
        metadata.gaps = summary.gaps;
        metadata.end_reason = Some(summary.end_reason);

        let will_transcribe = summary.frame_count > 0 && self.dictation.model_is_ready();
        metadata.transcription_state = if summary.frame_count == 0 {
            MeetingTranscriptionState::Complete
        } else if will_transcribe {
            MeetingTranscriptionState::Live
        } else {
            MeetingTranscriptionState::WaitingForModel
        };

        self.store
            .write_metadata(&metadata, true)
            .map_err(|e| e.to_string())?;
        self.store.publish(&session.id).map_err(|e| e.to_string())?;

        if will_transcribe {
            self.spawn_transcription(session.id.clone(), on_transcribed);
        }

        Ok(self.row_from_metadata(metadata))
    }

    /// Cleanly seal and publish an active recording if the app is quitting.
    pub fn shutdown(&self) {
        let _ = self.stop(MeetingEndReason::ApplicationQuit, None);
    }

    /// Queue offline transcription on a background thread for an already-published recording.
    pub fn spawn_transcription(
        &self,
        id: String,
        on_transcribed: Option<Box<dyn FnOnce(String) + Send>>,
    ) {
        if !self.dictation.model_is_ready() || !is_valid_uuid(&id) {
            return;
        }
        {
            let mut active = self.transcribing.lock().unwrap_or_else(|p| p.into_inner());
            if !active.insert(id.clone()) {
                return;
            }
        }

        let store = self.store.clone();
        let dictation = Arc::clone(&self.dictation);
        let transcribing = Arc::clone(&self.transcribing);

        let _ = std::thread::Builder::new()
            .name("openramble-meeting-transcribe".into())
            .spawn(move || {
                let pipeline = dictation.meeting_text_pipeline();
                let result = transcribe::transcribe_recording_with(
                    &store,
                    &id,
                    &pipeline,
                    |_channel, samples| dictation.transcribe_meeting_segment(samples),
                );
                if let Err(err) = result {
                    eprintln!("Meeting transcription failed for {id}: {err}");
                    if let Some(mut meta) = store.metadata(&id) {
                        meta.transcription_state = MeetingTranscriptionState::Failed;
                        let _ = store.write_metadata(&meta, false);
                    }
                }
                transcribing
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .remove(&id);
                if let Some(callback) = on_transcribed {
                    callback(id);
                }
            });
    }

    /// List every published recording, newest first.
    pub fn list(&self) -> Vec<MeetingRow> {
        self.store
            .list()
            .into_iter()
            .map(|meta| self.row_from_metadata(meta))
            .collect()
    }

    /// Read one recording's full metadata and chronological utterances.
    pub fn get_transcript(&self, id: &str) -> Result<MeetingTranscriptView, String> {
        if !is_valid_uuid(id) {
            return Err("Invalid recording identifier.".into());
        }
        let meta = self
            .store
            .metadata(id)
            .ok_or_else(|| "Recording not found.".to_string())?;
        let transcript = self.store.transcript(id).unwrap_or_default();
        let [you, them] = self.speakers();
        let plain_text = format_plain_text(&transcript.utterances, &you, &them);
        Ok(MeetingTranscriptView {
            started_at_unix: meta.started_at_unix(),
            id: meta.id,
            title: meta.title,
            started_at: meta.started_at,
            duration: meta.duration,
            transcription_state: meta.transcription_state,
            end_reason: meta.end_reason,
            system_audio: meta.system_audio,
            gaps: meta.gaps,
            utterances: transcript.utterances,
            plain_text,
        })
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
        page::save(folder, title, &page.with(&sound.unwrap_or_default()))
            .map_err(|error| error.to_string())
    }

    /// Permanently delete a published recording directory.
    pub fn delete(&self, id: &str) -> Result<(), String> {
        self.store.delete(id).map_err(|e| e.to_string())
    }

    fn row_from_metadata(&self, meta: MeetingRecordingMetadata) -> MeetingRow {
        let transcript = self.store.transcript(&meta.id);
        let (utterance_count, preview) = match transcript {
            Some(tx) => {
                let preview = tx
                    .utterances
                    .iter()
                    .find(|u| !u.text.trim().is_empty())
                    .map(|u| u.text.trim().to_string())
                    .unwrap_or_default();
                (tx.utterances.len(), preview)
            }
            None => (0, String::new()),
        };
        MeetingRow {
            started_at_unix: meta.started_at_unix(),
            is_meeting: meta.is_meeting(),
            id: meta.id,
            title: meta.title,
            started_at: meta.started_at,
            duration: meta.duration,
            transcription_state: meta.transcription_state,
            end_reason: meta.end_reason,
            utterance_count,
            preview,
        }
    }
}

fn capture_error_message(error: MeetingCaptureError) -> String {
    error.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dictation::Delivery;
    use crate::meetings::format::{
        system_time_from_unix_secs, MeetingChannel, MeetingTranscript, MeetingUtterance,
    };
    use crate::meetings::writer::MeetingWriter;

    fn test_service(name: &str) -> (std::path::PathBuf, MeetingService) {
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
            transcribing: Arc::new(Mutex::new(HashSet::new())),
        };
        (dir, service)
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

        let view = service.get_transcript(&id).unwrap();
        assert_eq!(view.utterances.len(), 2);
        assert!(view.plain_text.contains("You: Testing You channel."));
        assert!(view.plain_text.contains("Them: Testing Them channel."));

        // The names of the two sides follow the app's language.
        service.words.choose("ru").unwrap();
        let russian = service.get_transcript(&id).unwrap().plain_text;
        assert!(russian.contains("Вы: Testing You channel."), "{russian}");

        // One page with the words and the sound, never over another file.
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
}
