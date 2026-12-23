//! Local on-disk store for meeting recordings, matching macOS `MeetingStore.swift`
//! and `openramble-mcp.py`.
//!
//! Directory layout:
//! ```text
//! <root>/
//!   <UUID>/                published recording
//!     audio.wav            16 kHz stereo 16-bit PCM (L = mic, R = system)
//!     meta.json            MeetingRecordingMetadata (schemaVersion 2)
//!     transcript.json      MeetingTranscript (schemaVersion 1)
//!     peaks.bin            2-channel ORPK v1 waveform peaks
//!   .incomplete/<UUID>/    in progress, or abandoned by a crash
//!   .last-completed        hidden completion marker
//! ```
//!
//! On startup, [`MeetingStore::recover_incomplete`] scans `.incomplete/<UUID>/`,
//! repairs unsealed WAV and peak headers from actual bytes on disk, sets
//! `endReason = "crashRecovered"` and `transcriptionState = "partial"`, and
//! publishes the recording atomically so nothing is lost on a hard kill.

use super::format::{
    is_valid_uuid, MeetingEndReason, MeetingRecordingMetadata, MeetingTranscript,
    MeetingTranscriptionState, SystemAudioSummary, MEETING_SAMPLE_RATE,
};
use super::writer::{MeetingWriter, AUDIO_FILE_NAME, PEAKS_FILE_NAME};
use ramble_history::kept;
use std::collections::HashSet;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

pub const INCOMPLETE_DIR_NAME: &str = ".incomplete";
pub const LAST_COMPLETED_MARKER: &str = ".last-completed";
pub const METADATA_FILE_NAME: &str = "meta.json";
pub const TRANSCRIPT_FILE_NAME: &str = "transcript.json";

/// Resolve the default Recordings directory on this platform.
///
/// Matches `openramble-mcp.py`:
/// - `OPENRAMBLE_RECORDINGS_ROOT` if set and non-empty
/// - Windows: `%LOCALAPPDATA%\OpenRamble\Recordings`
/// - Linux: `$XDG_DATA_HOME/openramble/Recordings` or `~/.local/share/openramble/Recordings`
/// - macOS: `~/Library/Application Support/OpenRamble/Recordings`
pub fn default_recordings_root(support_root: &Path) -> PathBuf {
    recordings_root_from(
        std::env::var("OPENRAMBLE_RECORDINGS_ROOT").ok(),
        support_root,
    )
}

pub fn recordings_root_from(override_root: Option<String>, support_root: &Path) -> PathBuf {
    if let Some(custom) = override_root
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
    {
        return PathBuf::from(custom);
    }
    support_root.join("Recordings")
}

/// On-disk meeting recording store.
#[derive(Debug, Clone)]
pub struct MeetingStore {
    root: PathBuf,
    /// Held while the files of a published recording are changed or removed. Its
    /// words are written down in the background, and the person can give it a
    /// name or delete it in the middle of that.
    changing: Arc<Mutex<()>>,
}

impl MeetingStore {
    pub fn new(root: PathBuf) -> Self {
        Self {
            root,
            changing: Arc::default(),
        }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn incomplete_root(&self) -> PathBuf {
        self.root.join(INCOMPLETE_DIR_NAME)
    }

    pub fn directory(&self, id: &str) -> PathBuf {
        self.root.join(id)
    }

    pub fn incomplete_directory(&self, id: &str) -> PathBuf {
        self.incomplete_root().join(id)
    }

    pub fn audio_path(&self, id: &str) -> Option<PathBuf> {
        let path = self.directory(id).join(AUDIO_FILE_NAME);
        path.is_file().then_some(path)
    }

    pub fn peaks_path(&self, id: &str) -> Option<PathBuf> {
        let path = self.directory(id).join(PEAKS_FILE_NAME);
        path.is_file().then_some(path)
    }

    pub fn is_published(&self, id: &str) -> bool {
        is_valid_uuid(id) && self.directory(id).is_dir()
    }

    /// List every published recording, newest first.
    ///
    /// Only directories whose name is a valid UUID are included, skipping
    /// `.incomplete`, `.DS_Store`, `.last-completed`, and stray entries.
    pub fn list(&self) -> Vec<MeetingRecordingMetadata> {
        let Ok(entries) = fs::read_dir(&self.root) else {
            return Vec::new();
        };
        let mut items: Vec<MeetingRecordingMetadata> = entries
            .flatten()
            .filter_map(|entry| {
                let name = entry.file_name().to_str()?.to_string();
                if name.starts_with('.') || !is_valid_uuid(&name) {
                    return None;
                }
                if !entry.path().is_dir() {
                    return None;
                }
                self.metadata(&name)
            })
            .collect();
        items.sort_by(|a, b| {
            b.started_at
                .cmp(&a.started_at)
                .then_with(|| a.id.cmp(&b.id))
        });
        items
    }

    pub fn metadata(&self, id: &str) -> Option<MeetingRecordingMetadata> {
        if !is_valid_uuid(id) {
            return None;
        }
        read_json(&self.directory(id).join(METADATA_FILE_NAME))
    }

    pub fn transcript(&self, id: &str) -> Option<MeetingTranscript> {
        if !is_valid_uuid(id) {
            return None;
        }
        read_json(&self.transcript_path(id))
    }

    pub fn transcript_path(&self, id: &str) -> PathBuf {
        self.directory(id).join(TRANSCRIPT_FILE_NAME)
    }

    /// Write `meta.json` atomically into either `.incomplete/<id>/` or `<id>/`.
    pub fn write_metadata(
        &self,
        metadata: &MeetingRecordingMetadata,
        incomplete: bool,
    ) -> io::Result<()> {
        if !is_valid_uuid(&metadata.id) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid recording id",
            ));
        }
        let dir = if incomplete {
            self.incomplete_directory(&metadata.id)
        } else {
            self.directory(&metadata.id)
        };
        fs::create_dir_all(&dir)?;
        let bytes = serde_json::to_vec_pretty(metadata).map_err(io::Error::other)?;
        atomic_write(&dir.join(METADATA_FILE_NAME), &bytes)
    }

    /// Change something in `meta.json` of a published recording and leave the
    /// rest as it is. `false` when there is none, or no more.
    pub fn change_metadata(
        &self,
        id: &str,
        change: impl FnOnce(&mut MeetingRecordingMetadata),
    ) -> io::Result<bool> {
        let _one_at_a_time = self.changing.lock().unwrap_or_else(|p| p.into_inner());
        let Some(mut metadata) = self.metadata(id) else {
            return Ok(false);
        };
        change(&mut metadata);
        self.write_metadata(&metadata, false)?;
        Ok(true)
    }

    /// Write `transcript.json` atomically into either `.incomplete/<id>/` or
    /// `<id>/`. A published recording that was deleted meanwhile stays deleted.
    pub fn write_transcript(
        &self,
        id: &str,
        transcript: &MeetingTranscript,
        incomplete: bool,
    ) -> io::Result<()> {
        if !is_valid_uuid(id) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid recording id",
            ));
        }
        let bytes = serde_json::to_vec_pretty(transcript).map_err(io::Error::other)?;
        let _one_at_a_time = self.changing.lock().unwrap_or_else(|p| p.into_inner());
        let dir = if incomplete {
            self.incomplete_directory(id)
        } else {
            self.directory(id)
        };
        if incomplete {
            fs::create_dir_all(&dir)?;
        } else if !dir.is_dir() {
            return Err(io::Error::new(
                io::ErrorKind::NotFound,
                "the recording was deleted",
            ));
        }
        atomic_write(&dir.join(TRANSCRIPT_FILE_NAME), &bytes)
    }

    /// Atomically move `.incomplete/<id>` into `<root>/<id>`.
    pub fn publish(&self, id: &str) -> io::Result<()> {
        if !is_valid_uuid(id) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid recording id",
            ));
        }
        fs::create_dir_all(&self.root)?;
        fs::rename(self.incomplete_directory(id), self.directory(id))
    }

    /// Touch hidden `.last-completed` marker, matching macOS `MeetingStore.markCompleted`.
    pub fn mark_completed(&self, id: &str) {
        if !is_valid_uuid(id) {
            return;
        }
        let _ = fs::create_dir_all(&self.root);
        let _ = atomic_write(
            &self.root.join(LAST_COMPLETED_MARKER),
            format!("{id}\n").as_bytes(),
        );
    }

    /// Delete a published recording directory by UUID. The file that lists it
    /// goes last: one whose sound cannot be removed keeps its row, and the person
    /// can try again.
    pub fn delete(&self, id: &str) -> io::Result<()> {
        if !is_valid_uuid(id) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid recording id",
            ));
        }
        let _one_at_a_time = self.changing.lock().unwrap_or_else(|p| p.into_inner());
        let dir = self.directory(id);
        if dir.exists() {
            for name in [AUDIO_FILE_NAME, PEAKS_FILE_NAME, TRANSCRIPT_FILE_NAME] {
                kept::remove(&dir.join(name))?;
            }
            fs::remove_dir_all(dir)?;
        }
        Ok(())
    }

    /// Scan `.incomplete/<UUID>/`, repair unsealed WAV + peaks headers from
    /// actual file lengths on disk, mark `endReason = "crashRecovered"` and
    /// `transcriptionState = "partial"`, and publish each recovered recording.
    ///
    /// Directories in `active_ids` are skipped so a live recording is never touched.
    pub fn recover_incomplete(&self) -> Vec<MeetingRecordingMetadata> {
        self.recover_incomplete_excluding(&HashSet::new(), SystemTime::now())
    }

    pub fn recover_incomplete_excluding(
        &self,
        active_ids: &HashSet<String>,
        now: SystemTime,
    ) -> Vec<MeetingRecordingMetadata> {
        let Ok(entries) = fs::read_dir(self.incomplete_root()) else {
            return Vec::new();
        };
        let mut recovered = Vec::new();
        for entry in entries.flatten() {
            let Some(id) = entry.file_name().to_str().map(str::to_string) else {
                continue;
            };
            if id.starts_with('.') || !is_valid_uuid(&id) || active_ids.contains(&id) {
                continue;
            }
            let dir = entry.path();
            if !dir.is_dir() {
                continue;
            }
            let audio = dir.join(AUDIO_FILE_NAME);
            if !audio.is_file() {
                // Empty directory with no audio: sweep rather than publish a ghost entry.
                let _ = fs::remove_dir_all(&dir);
                continue;
            }

            let Ok(frames) = MeetingWriter::repair_wav_header(&audio) else {
                continue;
            };
            if frames == 0 {
                // Its microphone never opened: there is nothing in it to hear.
                let _ = fs::remove_dir_all(&dir);
                continue;
            }
            let peaks = dir.join(PEAKS_FILE_NAME);
            if peaks.is_file() {
                let _ = MeetingWriter::repair_peaks_header(&peaks);
            }

            let mut metadata = read_json::<MeetingRecordingMetadata>(&dir.join(METADATA_FILE_NAME))
                .unwrap_or_else(|| {
                    let started = fs::metadata(&audio)
                        .and_then(|m| m.created().or_else(|_| m.modified()))
                        .unwrap_or(now);
                    MeetingRecordingMetadata::new(
                        id.clone(),
                        started,
                        SystemAudioSummary {
                            was_requested: false,
                            ..Default::default()
                        },
                    )
                });
            metadata.id = id.clone();
            let rate = if metadata.sample_rate > 0 {
                metadata.sample_rate
            } else {
                MEETING_SAMPLE_RATE
            };
            metadata.duration = frames as f64 / f64::from(rate);
            metadata.end_reason = Some(MeetingEndReason::CrashRecovered);
            if metadata.transcription_state != MeetingTranscriptionState::Complete {
                metadata.transcription_state = MeetingTranscriptionState::Partial;
            }

            if self.write_metadata(&metadata, true).is_err() {
                continue;
            }
            if self.publish(&id).is_err() {
                continue;
            }
            recovered.push(metadata);
        }
        recovered
    }
}

fn read_json<T: serde::de::DeserializeOwned>(path: &Path) -> Option<T> {
    let bytes = fs::read(path).ok()?;
    serde_json::from_slice(&bytes).ok()
}

fn atomic_write(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "missing parent directory"))?;
    fs::create_dir_all(parent)?;
    let tmp = parent.join(format!(
        ".{}.tmp.{}",
        path.file_name().and_then(|n| n.to_str()).unwrap_or("file"),
        std::process::id()
    ));
    {
        let mut file = fs::File::create(&tmp)?;
        io::Write::write_all(&mut file, bytes)?;
        file.sync_all()?;
    }
    fs::rename(&tmp, path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::meetings::format::{
        new_uuid_v4, system_time_from_unix_secs, MeetingChannel, MeetingUtterance,
    };
    use crate::meetings::writer::read_stereo_wav;

    fn temp_store(name: &str) -> (PathBuf, MeetingStore) {
        let dir = std::env::temp_dir().join(format!(
            "openramble-meeting-store-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let store = MeetingStore::new(dir.clone());
        (dir, store)
    }

    #[test]
    fn published_recordings_list_newest_first_and_skip_incomplete_and_strays() {
        let (dir, store) = temp_store("list");
        fs::create_dir_all(dir.join("not-a-uuid")).unwrap();
        fs::write(dir.join(".DS_Store"), b"").unwrap();

        let older_id = new_uuid_v4();
        let newer_id = new_uuid_v4();
        let draft_id = new_uuid_v4();

        let older = MeetingRecordingMetadata::new(
            older_id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary {
                was_requested: true,
                ..Default::default()
            },
        );
        let newer = MeetingRecordingMetadata::new(
            newer_id.clone(),
            system_time_from_unix_secs(1_756_901_000),
            SystemAudioSummary {
                was_requested: true,
                ..Default::default()
            },
        );
        let draft = MeetingRecordingMetadata::new(
            draft_id.clone(),
            system_time_from_unix_secs(1_756_902_000),
            SystemAudioSummary {
                was_requested: true,
                ..Default::default()
            },
        );

        store.write_metadata(&older, false).unwrap();
        store.write_metadata(&newer, false).unwrap();
        store.write_metadata(&draft, true).unwrap();

        let ids: Vec<String> = store.list().into_iter().map(|m| m.id).collect();
        assert_eq!(ids, vec![newer_id, older_id]);

        // One whose sound cannot be removed is still in the list. A folder with
        // something in it stands for a file that another app holds.
        let sound = store.directory(&ids[0]).join(AUDIO_FILE_NAME);
        fs::create_dir_all(sound.join("held")).unwrap();
        assert!(store.delete(&ids[0]).is_err());
        assert_eq!(store.list().len(), 2);
        fs::remove_dir_all(&sound).unwrap();

        store.delete(&ids[0]).unwrap();
        assert_eq!(store.list().len(), 1);
        let is_there = store.change_metadata(&ids[0], |meta| meta.title = Some("Late".into()));
        assert!(!is_there.unwrap(), "a name does not bring it back");
        assert_eq!(store.list().len(), 1);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn crash_recovery_repairs_unsealed_wav_and_publishes_with_zero_lost_frames() {
        let (dir, store) = temp_store("crash-recovery");
        let id = new_uuid_v4();
        let mut meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary {
                was_requested: true,
                ever_delivered_buffers: true,
                ever_delivered_audio: true,
                output_transport: Some("wasapi-loopback".into()),
            },
        );
        meta.transcription_state = MeetingTranscriptionState::Live;
        store.write_metadata(&meta, true).unwrap();

        // Write 2.5 seconds of stereo audio across 5 chunks and abandon without sealing.
        let mut writer = MeetingWriter::new(&store.incomplete_directory(&id));
        writer.open().unwrap();
        for chunk in 0..5 {
            let mic = vec![0.2 + 0.05 * chunk as f32; 8_000];
            let sys = vec![-0.1 - 0.02 * chunk as f32; 8_000];
            writer.append(&mic, &sys).unwrap();
        }
        writer.abandon();

        // Nothing listed yet before recovery.
        assert!(store.list().is_empty());

        let recovered = store.recover_incomplete();
        assert_eq!(recovered.len(), 1);
        let rec = &recovered[0];
        assert_eq!(rec.id, id);
        assert!(
            (rec.duration - 2.5).abs() < 1e-6,
            "duration={}",
            rec.duration
        );
        assert_eq!(rec.end_reason, Some(MeetingEndReason::CrashRecovered));
        assert_eq!(rec.transcription_state, MeetingTranscriptionState::Partial);

        // Published cleanly and removed from .incomplete.
        assert!(store.is_published(&id));
        assert!(!store.incomplete_directory(&id).exists());
        assert_eq!(store.list().len(), 1);

        // WAV header is repaired and all 40,000 stereo frames are intact.
        let audio_path = store.audio_path(&id).unwrap();
        assert_eq!(MeetingWriter::frame_count_at(&audio_path), 40_000);
        let (mic, sys, rate) = read_stereo_wav(&audio_path).unwrap();
        assert_eq!(rate, 16_000);
        assert_eq!(mic.len(), 40_000);
        assert_eq!(sys.len(), 40_000);
        assert!((mic[0] - 0.2).abs() < 1e-3);
        assert!((mic[39_999] - 0.4).abs() < 1e-3);
        assert!((sys[39_999] + 0.18).abs() < 1e-3);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn empty_incomplete_directory_is_swept_and_active_recording_is_skipped() {
        let (dir, store) = temp_store("sweep-and-active");

        let empty_id = new_uuid_v4();
        let meta = MeetingRecordingMetadata::new(
            empty_id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary::default(),
        );
        store.write_metadata(&meta, true).unwrap();

        let active_id = new_uuid_v4();
        let mut active_writer = MeetingWriter::new(&store.incomplete_directory(&active_id));
        active_writer.open().unwrap();
        active_writer
            .append(&vec![0.1; 1_600], &vec![0.0; 1_600])
            .unwrap();

        let mut active_set = HashSet::new();
        active_set.insert(active_id.clone());

        let recovered = store.recover_incomplete_excluding(&active_set, SystemTime::now());
        assert!(recovered.is_empty());
        assert!(!store.incomplete_directory(&empty_id).exists());
        assert!(store.incomplete_directory(&active_id).exists());

        let _ = active_writer.finish();
        let _ = fs::remove_dir_all(&dir);
    }

    /// Ramble was quit while the sound system had still not opened a microphone.
    #[test]
    fn a_recording_that_never_heard_anything_does_not_come_back() {
        let (dir, store) = temp_store("never-heard");
        let id = new_uuid_v4();
        let meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary::default(),
        );
        store.write_metadata(&meta, true).unwrap();
        let mut writer = MeetingWriter::new(&store.incomplete_directory(&id));
        writer.open().unwrap();
        writer.abandon();
        assert!(store
            .incomplete_directory(&id)
            .join(AUDIO_FILE_NAME)
            .is_file());

        let recovered = store.recover_incomplete();
        assert!(recovered.is_empty(), "{recovered:?}");
        assert!(store.list().is_empty());
        assert!(!store.incomplete_directory(&id).exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn transcript_round_trips_and_matches_mcp_schema() {
        let (dir, store) = temp_store("transcript");
        let id = new_uuid_v4();
        let meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary {
                was_requested: true,
                ever_delivered_buffers: true,
                ever_delivered_audio: true,
                output_transport: Some("pipewire-monitor".into()),
            },
        );
        store.write_metadata(&meta, false).unwrap();

        let mut transcript = MeetingTranscript::default();
        transcript.utterances.push(MeetingUtterance::new(
            MeetingChannel::Microphone,
            0.0,
            2.5,
            "Let's review the roadmap.",
            false,
        ));
        transcript.utterances.push(MeetingUtterance::new(
            MeetingChannel::System,
            2.8,
            5.1,
            "Sounds good, starting with desktop meetings.",
            false,
        ));
        transcript
            .decoded_frames
            .insert(MeetingChannel::Microphone, 40_000);
        transcript
            .decoded_frames
            .insert(MeetingChannel::System, 81_600);

        store.write_transcript(&id, &transcript, false).unwrap();
        let loaded = store.transcript(&id).unwrap();
        assert_eq!(loaded, transcript);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn recordings_root_honors_override_and_defaults_under_support_root() {
        let support = PathBuf::from("/tmp/example-openramble");
        assert_eq!(
            recordings_root_from(None, &support),
            PathBuf::from("/tmp/example-openramble/Recordings")
        );
        assert_eq!(
            recordings_root_from(Some("  /custom/recs  ".into()), &support),
            PathBuf::from("/custom/recs")
        );
    }
}
