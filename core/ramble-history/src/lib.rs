//! Recent dictations, with the audio that produced them.
//!
//! Ported from `apps/macos/OpenRamble/System/DictationHistoryStore.swift`. This
//! is the one place in the product where transcripts and recordings are kept
//! after quit, which is why it is bounded by an explicit retention setting and
//! why deleting an entry takes its audio with it.
//!
//! The on-disk form matches the Mac's exactly, dates included. A plain Swift
//! `JSONEncoder` writes dates as seconds since 2001, and an encoder configured
//! differently from its decoder produces a history that reads back empty —
//! silently, with no error. That has already happened once in this codebase.

pub mod continuity;
pub mod flags;
pub mod markdown_vault;
#[cfg(feature = "orpk")]
mod orpk;
pub mod rolling;
pub mod stats;

pub use ramble_model::ReferenceDate;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// How many takes are kept when nobody chose a number: all of them, as the
/// Mac does. The time setting ("Keep dictations") is what bounds the history;
/// with it at Forever nothing is deleted for the person.
pub const DEFAULT_LIMIT: usize = KEEP_ALL;

/// The most that may be kept, whatever a setting says.
///
/// The number has to stay finite: this is audio, and the folder is the only
/// thing standing between a retention setting and a disk.
pub const MAXIMUM_LIMIT: usize = 50;

/// No count: every dictation stays until it is deleted or the time setting
/// lets it go.
pub const KEEP_ALL: usize = 0;

fn is_false(value: &bool) -> bool {
    !*value
}

/// One finished dictation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HistoryEntry {
    /// The Mac writes a UUID string; kept verbatim so a file round-trips.
    pub id: String,
    pub date: ReferenceDate,
    pub text: String,
    /// The take's audio, if it is still on disk. A file can go missing — someone
    /// may have deleted it, or a crash may have left the record without it — and
    /// an entry whose text is intact is still worth showing.
    #[serde(rename = "audioFileName", skip_serializing_if = "Option::is_none")]
    pub audio_file_name: Option<String>,
    /// True when Voice Lock judged this dictation to be another voice.
    /// Kept covered in History and never surfaced as a normal dictation.
    #[serde(
        rename = "voiceLockSuppressed",
        default,
        skip_serializing_if = "is_false"
    )]
    pub voice_lock_suppressed: bool,
}

/// The history on disk.
pub struct HistoryStore {
    directory: PathBuf,
}

impl HistoryStore {
    pub fn new(directory: impl Into<PathBuf>) -> Self {
        HistoryStore {
            directory: directory.into(),
        }
    }

    fn index_path(&self) -> PathBuf {
        self.directory.join("history.json")
    }

    /// Read what is stored.
    ///
    /// A truncated or hand-edited index reads as empty rather than taking the
    /// application down: history is a convenience, and losing it must never cost
    /// someone their ability to dictate.
    pub fn load(&self) -> Vec<HistoryEntry> {
        let Ok(bytes) = std::fs::read(self.index_path()) else {
            return Vec::new();
        };
        serde_json::from_slice(&bytes).unwrap_or_default()
    }

    fn write(&self, entries: &[HistoryEntry]) -> std::io::Result<()> {
        std::fs::create_dir_all(&self.directory)?;
        let json = serde_json::to_vec(entries).map_err(std::io::Error::other)?;
        std::fs::write(self.index_path(), json)
    }

    /// The audio for an entry, if the file is still there.
    pub fn audio_path(&self, entry: &HistoryEntry) -> Option<PathBuf> {
        let name = entry.audio_file_name.as_ref()?;
        let path = self.directory.join(name);
        path.exists().then_some(path)
    }

    /// Record a finished dictation, moving its audio in beside the transcript.
    ///
    /// Blank text is not a dictation and is not recorded — otherwise every silent
    /// take would leave an empty row.
    pub fn record(
        &self,
        text: &str,
        audio: Option<&Path>,
        limit: usize,
        now: ReferenceDate,
        id: String,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        self.record_marked(text, audio, limit, now, id, false)
    }

    pub fn record_marked(
        &self,
        text: &str,
        audio: Option<&Path>,
        limit: usize,
        now: ReferenceDate,
        id: String,
        voice_lock_suppressed: bool,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        if text.trim().is_empty() {
            return Ok(self.load());
        }
        std::fs::create_dir_all(&self.directory)?;

        let audio_file_name = match audio {
            Some(source) => {
                let name = format!("{id}.wav");
                std::fs::copy(source, self.directory.join(&name))?;
                Some(name)
            }
            None => None,
        };

        let mut entries = self.load();
        // Newest first: that is the one someone is looking for.
        entries.insert(
            0,
            HistoryEntry {
                id,
                date: now,
                text: text.to_string(),
                audio_file_name,
                voice_lock_suppressed,
            },
        );
        self.trim(&mut entries, limit)?;
        self.write(&entries)?;
        Ok(entries)
    }

    /// Apply a retention setting to what is already stored.
    ///
    /// Lowering the setting has to act on the existing history, not only on what
    /// arrives next — otherwise a person who reduces it keeps everything they
    /// were trying to remove.
    pub fn apply_limit(&self, limit: usize) -> std::io::Result<Vec<HistoryEntry>> {
        let mut entries = self.load();
        self.trim(&mut entries, limit)?;
        self.write(&entries)?;
        Ok(entries)
    }

    /// Drop entries older than `max_age_secs` relative to `now`, deleting their audio files.
    pub fn prune_older_than(
        &self,
        max_age_secs: f64,
        now: ReferenceDate,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        let mut entries = self.load();
        let before = entries.len();
        let cutoff = now.0 - max_age_secs;
        entries.retain(|entry| {
            let keep = entry.date.0 >= cutoff;
            if !keep {
                if let Some(name) = &entry.audio_file_name {
                    let _ = std::fs::remove_file(self.directory.join(name));
                }
            }
            keep
        });
        if entries.len() != before {
            self.write(&entries)?;
        }
        Ok(entries)
    }

    /// Drop everything past the limit, taking the audio with it.
    ///
    /// Audio is the expensive part. An entry that falls off the end must not
    /// leave its recording behind, or the folder grows without bound while the
    /// list looks correctly short.
    fn trim(&self, entries: &mut Vec<HistoryEntry>, limit: usize) -> std::io::Result<()> {
        if limit == KEEP_ALL {
            return Ok(());
        }
        let limit = limit.min(MAXIMUM_LIMIT);
        for evicted in entries.iter().skip(limit) {
            if let Some(name) = &evicted.audio_file_name {
                let _ = std::fs::remove_file(self.directory.join(name));
            }
        }
        entries.truncate(limit);
        Ok(())
    }

    pub fn delete(&self, id: &str) -> std::io::Result<Vec<HistoryEntry>> {
        let mut entries = self.load();
        if let Some(position) = entries.iter().position(|entry| entry.id == id) {
            let removed = entries.remove(position);
            if let Some(name) = removed.audio_file_name {
                let _ = std::fs::remove_file(self.directory.join(name));
            }
        }
        self.write(&entries)?;
        Ok(entries)
    }

    /// Remove every transcript and every recording.
    pub fn delete_all(&self) -> std::io::Result<()> {
        for entry in self.load() {
            if let Some(name) = entry.audio_file_name {
                let _ = std::fs::remove_file(self.directory.join(name));
            }
        }
        self.write(&[])
    }

    /// A stored retention value, made safe.
    pub fn effective_limit(stored: Option<i64>) -> usize {
        match stored {
            // A number someone chose stays, finite. Zero or nothing means no
            // count; the way to keep nothing is to turn history off.
            Some(value) if value > 0 => (value as usize).min(MAXIMUM_LIMIT),
            _ => KEEP_ALL,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> (tempfile::TempDir, HistoryStore) {
        let directory = tempfile::tempdir().unwrap();
        let store = HistoryStore::new(directory.path());
        (directory, store)
    }

    fn at(seconds: f64) -> ReferenceDate {
        ReferenceDate(seconds)
    }

    fn wav(directory: &Path, name: &str) -> PathBuf {
        let path = directory.join(name);
        std::fs::write(&path, b"fake wav").unwrap();
        path
    }

    /// The point of the feature: it is still there after quit. This also catches
    /// a mismatch between how entries are written and how they are read — a
    /// disagreement about dates loses the whole history at the next launch,
    /// silently and with no error.
    #[test]
    fn entries_survive_a_reload() {
        let (directory, store) = store();
        store
            .record("first take", None, 5, at(1.0), "a".into())
            .unwrap();
        store
            .record("second take", None, 5, at(2.0), "b".into())
            .unwrap();

        let reopened = HistoryStore::new(directory.path()).load();
        assert_eq!(
            reopened.iter().map(|e| e.text.as_str()).collect::<Vec<_>>(),
            vec!["second take", "first take"]
        );
        assert_eq!(reopened[0].date, at(2.0));
    }

    #[test]
    fn blank_text_is_not_a_dictation() {
        let (_directory, store) = store();
        let entries = store
            .record("   \n ", None, 5, at(1.0), "a".into())
            .unwrap();
        assert!(entries.is_empty());
    }

    /// "Keep dictations: Forever" keeps every one, with its audio. The fixed
    /// cap of fifty used to delete the fifty-first.
    #[test]
    fn keep_all_keeps_every_dictation_with_its_audio() {
        let (directory, store) = store();
        for index in 0..60 {
            let source = directory.path().join(format!("source-{index}.wav"));
            std::fs::write(&source, b"fake wav").unwrap();
            store
                .record(
                    &format!("take {index}"),
                    Some(&source),
                    KEEP_ALL,
                    at(index as f64),
                    format!("id{index}"),
                )
                .unwrap();
        }
        let entries = store.load();
        assert_eq!(entries.len(), 60);
        assert!(entries
            .iter()
            .all(|entry| store.audio_path(entry).is_some()));
        assert_eq!(store.apply_limit(KEEP_ALL).unwrap().len(), 60);
    }

    #[test]
    fn the_list_is_trimmed_to_the_limit_newest_first() {
        let (_directory, store) = store();
        for index in 0..8 {
            store
                .record(
                    &format!("take {index}"),
                    None,
                    5,
                    at(index as f64),
                    index.to_string(),
                )
                .unwrap();
        }
        let entries = store.load();
        assert_eq!(entries.len(), 5);
        assert_eq!(entries[0].text, "take 7");
    }

    /// Audio is the expensive part: an evicted entry must not leave its
    /// recording behind while the list looks correctly short.
    #[test]
    fn an_evicted_entry_takes_its_audio_with_it() {
        let (directory, store) = store();
        let source = wav(directory.path(), "source.wav");
        store
            .record("oldest", Some(&source), 1, at(1.0), "old".into())
            .unwrap();
        let stored = directory.path().join("old.wav");
        assert!(stored.exists());

        store
            .record("newest", None, 1, at(2.0), "new".into())
            .unwrap();
        assert_eq!(store.load().len(), 1);
        assert!(
            !stored.exists(),
            "the evicted take's audio is still on disk"
        );
    }

    #[test]
    fn lowering_the_limit_acts_on_what_is_already_stored() {
        let (_directory, store) = store();
        for index in 0..6 {
            store
                .record(
                    &format!("take {index}"),
                    None,
                    10,
                    at(index as f64),
                    index.to_string(),
                )
                .unwrap();
        }
        assert_eq!(store.apply_limit(2).unwrap().len(), 2);
        assert_eq!(store.load()[0].text, "take 5");
    }

    #[test]
    fn deleting_an_entry_removes_it_and_its_audio() {
        let (directory, store) = store();
        let source = wav(directory.path(), "source.wav");
        store
            .record("keep", None, 5, at(1.0), "keep".into())
            .unwrap();
        store
            .record("remove", Some(&source), 5, at(2.0), "gone".into())
            .unwrap();
        let stored = directory.path().join("gone.wav");

        let remaining = store.delete("gone").unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].text, "keep");
        assert!(!stored.exists());
    }

    #[test]
    fn deleting_everything_leaves_nothing_behind() {
        let (directory, store) = store();
        let source = wav(directory.path(), "source.wav");
        store
            .record("one", Some(&source), 5, at(1.0), "one".into())
            .unwrap();
        store.delete_all().unwrap();
        assert!(store.load().is_empty());
        assert!(!directory.path().join("one.wav").exists());
    }

    /// A record whose file has gone is still worth showing: the text is the part
    /// people came for.
    #[test]
    fn an_entry_whose_audio_vanished_still_loads() {
        let (directory, store) = store();
        let source = wav(directory.path(), "source.wav");
        store
            .record("with audio", Some(&source), 5, at(1.0), "x".into())
            .unwrap();
        std::fs::remove_file(directory.path().join("x.wav")).unwrap();

        let entry = &store.load()[0];
        assert_eq!(entry.text, "with audio");
        assert_eq!(store.audio_path(entry), None);
    }

    /// A truncated index must not take the application down. Losing history is a
    /// nuisance; losing the ability to dictate is not.
    #[test]
    fn a_corrupt_index_reads_as_empty() {
        let (directory, store) = store();
        std::fs::create_dir_all(directory.path()).unwrap();
        std::fs::write(directory.path().join("history.json"), b"{ not json").unwrap();
        assert!(store.load().is_empty());
    }

    #[test]
    fn the_retention_setting_keeps_all_unless_a_number_was_chosen() {
        assert_eq!(HistoryStore::effective_limit(None), KEEP_ALL);
        assert_eq!(HistoryStore::effective_limit(Some(0)), KEEP_ALL);
        assert_eq!(HistoryStore::effective_limit(Some(-3)), KEEP_ALL);
        assert_eq!(HistoryStore::effective_limit(Some(20)), 20);
        assert_eq!(HistoryStore::effective_limit(Some(10_000)), MAXIMUM_LIMIT);
    }

    /// A history written by the Mac must read here, dates included.
    #[test]
    fn a_history_written_by_the_mac_is_understood() {
        let (directory, store) = store();
        std::fs::create_dir_all(directory.path()).unwrap();
        std::fs::write(
            directory.path().join("history.json"),
            r#"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","date":808763809.006857,
                 "text":"\u043f\u0440\u0438\u0432\u0435\u0442","audioFileName":"E621E1F8.wav"}]"#
                .as_bytes(),
        )
        .unwrap();

        let entries = store.load();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].date, at(808_763_809.006_857));
        assert_eq!(entries[0].audio_file_name.as_deref(), Some("E621E1F8.wav"));
        // Asserted explicitly: a parse failure returns an empty history rather
        // than an error, so only checking the count would let the exact defect
        // this test exists for slip through as a pass.
        assert_eq!(
            entries[0].text,
            "\u{043f}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}"
        );
        assert!(!entries[0].voice_lock_suppressed);
    }

    #[test]
    fn voice_lock_suppressed_flag_persists_and_defaults_false() {
        let (directory, store) = store();
        store
            .record_marked("stranger words", None, 5, at(1.0), "s".into(), true)
            .unwrap();
        store
            .record("owner words", None, 5, at(2.0), "o".into())
            .unwrap();

        let reopened = HistoryStore::new(directory.path()).load();
        assert_eq!(reopened.len(), 2);
        assert!(!reopened[0].voice_lock_suppressed);
        assert!(reopened[1].voice_lock_suppressed);
    }

    #[test]
    fn prune_older_than_removes_expired_entries_and_audio() {
        let (directory, store) = store();
        let old_wav = wav(directory.path(), "src-old.wav");
        let fresh_wav = wav(directory.path(), "src-fresh.wav");
        store
            .record("old", Some(&old_wav), 10, at(1_000.0), "old".into())
            .unwrap();
        store
            .record("fresh", Some(&fresh_wav), 10, at(9_500.0), "fresh".into())
            .unwrap();

        let kept = store.prune_older_than(3_600.0, at(10_000.0)).unwrap();
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].id, "fresh");
        assert!(!directory.path().join("old.wav").exists());
        assert!(directory.path().join("fresh.wav").exists());
    }
}
