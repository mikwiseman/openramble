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

pub mod flags;
pub mod kept;
pub mod rolling;
pub mod stats;

use kept::{seen, Seen, Unread};
pub use ramble_model::ReferenceDate;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::io::ErrorKind;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard};

/// No count: every dictation stays until it is deleted or the time setting
/// ("Keep dictations") lets it go. With that at Forever nothing is deleted for
/// the person.
pub const KEEP_ALL: usize = 0;

fn is_false(value: &bool) -> bool {
    !*value
}

/// History keeps these words for reuse, but they do not teach or count toward
/// totals. Wire-compatible with `UnconfirmedWords` in `DictationPorts.swift`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum UnconfirmedWords {
    Guess,
    TakenBack,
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
    /// Present when words are kept only for review or recovery (e.g. an
    /// uncertain whisper guess or a dictation whose words cleanup took back).
    #[serde(
        rename = "unconfirmedWords",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub unconfirmed_words: Option<UnconfirmedWords>,
}

/// The history on disk.
///
/// The folder is its own: a list, `history.json`, a sound file for each
/// dictation, and a damaged list that was set aside, until the time setting
/// lets it go or the person deletes everything.
pub struct HistoryStore {
    directory: PathBuf,
    /// Held while the list is read, changed and written back.
    changing: Mutex<()>,
    /// The list as it was read or written last, and the file that holds it: a
    /// list of thousands is not read again for every look at it.
    known: Mutex<Option<(Seen, Vec<HistoryEntry>)>>,
    was_damaged: AtomicBool,
}

impl HistoryStore {
    pub fn new(directory: impl Into<PathBuf>) -> Self {
        HistoryStore {
            directory: directory.into(),
            changing: Mutex::default(),
            known: Mutex::default(),
            was_damaged: AtomicBool::default(),
        }
    }

    fn index_path(&self) -> PathBuf {
        self.directory.join("history.json")
    }

    fn changing(&self) -> MutexGuard<'_, ()> {
        self.changing
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Read what is stored, or nothing where it cannot be read now: that must
    /// never cost someone their ability to dictate.
    pub fn load(&self) -> Vec<HistoryEntry> {
        self.entries().unwrap_or_default()
    }

    /// Read what is stored. Of a damaged list, all that is left of it. Nothing
    /// is written.
    ///
    /// A list that is there and cannot be read now, as when another program
    /// holds it on Windows, is an error and not an empty history.
    pub fn entries(&self) -> std::io::Result<Vec<HistoryEntry>> {
        match self.read() {
            Ok(entries) => Ok(entries),
            Err(Unread::Damaged(bytes)) => self.rebuilt(&bytes),
            Err(Unread::Closed(error)) => Err(error),
        }
    }

    /// What is in the file, read only when it is another one than last time.
    fn read(&self) -> Result<Vec<HistoryEntry>, Unread> {
        let index = self.index_path();
        let seen = seen(&index);
        {
            let known = self.known();
            if let Some((_, entries)) = known.as_ref().filter(|(it, _)| Some(it) == seen.as_ref()) {
                return Ok(entries.clone());
            }
        }
        let entries: Vec<HistoryEntry> = kept::read_json(&index)?.unwrap_or_default();
        *self.known() = seen.map(|seen| (seen, entries.clone()));
        Ok(entries)
    }

    fn known(&self) -> MutexGuard<'_, Option<(Seen, Vec<HistoryEntry>)>> {
        self.known
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Whether the list was damaged and has been mended since the app started.
    pub fn was_damaged(&self) -> bool {
        self.was_damaged.load(Ordering::Relaxed)
    }

    /// Repair a damaged list: what was in it is set aside, and all that is left
    /// of it takes its place.
    pub fn mend(&self) -> std::io::Result<()> {
        let _changing = self.changing();
        self.stored().map(drop)
    }

    /// What is stored, to be written back with a change. The caller holds
    /// `changing`.
    fn stored(&self) -> std::io::Result<Vec<HistoryEntry>> {
        match self.read() {
            Ok(entries) => Ok(entries),
            Err(Unread::Damaged(bytes)) => {
                let entries = self.rebuilt(&bytes)?;
                kept::set_aside_copy(&self.index_path(), &bytes)?;
                self.write(&entries)?;
                self.was_damaged.store(true, Ordering::Relaxed);
                Ok(entries)
            }
            Err(Unread::Closed(error)) => Err(error),
        }
    }

    fn write(&self, entries: &[HistoryEntry]) -> std::io::Result<()> {
        let index = self.index_path();
        kept::write_json(&index, entries)?;
        *self.known() = seen(&index).map(|seen| (seen, entries.to_vec()));
        Ok(())
    }

    /// The dictations that can be read in a damaged list, and one without words
    /// for each sound that none of them names. It can be recognized again.
    fn rebuilt(&self, bytes: &[u8]) -> std::io::Result<Vec<HistoryEntry>> {
        let mut entries: Vec<HistoryEntry> = Vec::new();
        for (_, entry) in readable(bytes) {
            if entries.iter().all(|known| known.id != entry.id) {
                entries.push(entry);
            }
        }
        for (name, said) in self.sounds_beside(&entries)? {
            let Some(id) = name.strip_suffix(SOUND) else {
                continue;
            };
            if entries.iter().all(|known| known.id != id) {
                entries.push(HistoryEntry {
                    id: id.to_string(),
                    date: said,
                    text: String::new(),
                    audio_file_name: Some(name),
                    voice_lock_suppressed: false,
                    unconfirmed_words: None,
                });
            }
        }
        entries.sort_by(|one, other| other.date.0.total_cmp(&one.date.0));
        Ok(entries)
    }

    /// The names of the files in the folder.
    fn files(&self) -> std::io::Result<Vec<String>> {
        let folder = match std::fs::read_dir(&self.directory) {
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
            folder => folder?,
        };
        let names = folder.map(|file| Ok(file?.file_name().into_string().ok()));
        names.filter_map(Result::transpose).collect()
    }

    /// The sounds that no entry names, and when each was written.
    fn sounds_beside(
        &self,
        entries: &[HistoryEntry],
    ) -> std::io::Result<Vec<(String, ReferenceDate)>> {
        let named: HashSet<&str> = entries
            .iter()
            .filter_map(|entry| entry.audio_file_name.as_deref())
            .collect();
        let mut beside = Vec::new();
        for name in self.files()? {
            if name.ends_with(SOUND) && !named.contains(name.as_str()) {
                let written = std::fs::metadata(self.directory.join(&name))?.modified()?;
                beside.push((name, ReferenceDate::from_system_time(written)));
            }
        }
        Ok(beside)
    }

    /// The names of the sounds that are here, asked for once: for a list of
    /// thousands, asking for each of them is what takes the time.
    pub fn sounds(&self) -> HashSet<String> {
        let names = self.files().unwrap_or_default();
        names
            .into_iter()
            .filter(|name| name.ends_with(SOUND))
            .collect()
    }

    /// The audio for an entry, if the file is still there.
    pub fn audio_path(&self, entry: &HistoryEntry) -> Option<PathBuf> {
        let name = entry.audio_file_name.as_ref()?;
        let path = self.directory.join(name);
        path.exists().then_some(path)
    }

    fn remove_audio(&self, entry: &HistoryEntry) -> std::io::Result<()> {
        match &entry.audio_file_name {
            Some(name) => kept::remove(&self.directory.join(name)),
            None => Ok(()),
        }
    }

    /// Record a finished dictation, moving its audio in beside the transcript.
    ///
    /// Blank text is a take that came to no words. It is kept for its sound, to
    /// be recognized again, so without the sound there is nothing to keep, and a
    /// sound that cannot be copied is an error rather than a row with nothing in it.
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
        self.record_entry(text, audio, limit, now, id, voice_lock_suppressed, None)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn record_entry(
        &self,
        text: &str,
        audio: Option<&Path>,
        limit: usize,
        now: ReferenceDate,
        id: String,
        voice_lock_suppressed: bool,
        unconfirmed_words: Option<UnconfirmedWords>,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        let wordless = text.trim().is_empty();
        if wordless && audio.is_none() {
            return Ok(self.load());
        }
        let _changing = self.changing();
        std::fs::create_dir_all(&self.directory)?;

        let mut entries = self.stored()?;
        let mut audio_file_name = None;
        if let Some(source) = audio {
            let name = format!("{id}{SOUND}");
            let stored = self.directory.join(&name);
            match copy_whole(source, &stored) {
                Ok(()) => audio_file_name = Some(name),
                Err(error) => {
                    let _ = std::fs::remove_file(stored);
                    // A take that cannot be copied must not cost the person the text.
                    if wordless {
                        return Err(error);
                    }
                }
            }
        }

        // Newest first: that is the one someone is looking for.
        let entry = HistoryEntry {
            id,
            date: now,
            text: text.to_string(),
            audio_file_name,
            voice_lock_suppressed,
            unconfirmed_words,
        };
        entries.insert(0, entry.clone());
        self.trim(&mut entries, limit);
        if let Err(error) = self.write(&entries) {
            // Without its row nobody could find or delete the sound.
            let _ = self.remove_audio(&entry);
            return Err(error);
        }
        Ok(entries)
    }

    /// Whether the sound of the entry `id` is here.
    pub fn has_sound(&self, id: &str) -> bool {
        self.directory.join(format!("{id}{SOUND}")).is_file()
    }

    /// Put new text on an entry and leave its date and its sound alone: the
    /// take was recognized again. An entry that is gone stays gone.
    pub fn replace_text(
        &self,
        id: &str,
        text: &str,
        voice_lock_suppressed: bool,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        let _changing = self.changing();
        let mut entries = self.stored()?;
        if let Some(entry) = entries.iter_mut().find(|entry| entry.id == id) {
            entry.text = text.trim().to_string();
            entry.voice_lock_suppressed = voice_lock_suppressed;
            self.write(&entries)?;
        }
        Ok(entries)
    }

    /// Put newly recognized words on an existing entry, setting its
    /// `unconfirmed_words` status as well.
    pub fn replace_text_entry(
        &self,
        id: &str,
        text: &str,
        voice_lock_suppressed: bool,
        unconfirmed_words: Option<UnconfirmedWords>,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        let _changing = self.changing();
        let mut entries = self.stored()?;
        if let Some(entry) = entries.iter_mut().find(|entry| entry.id == id) {
            entry.text = text.trim().to_string();
            entry.voice_lock_suppressed = voice_lock_suppressed;
            entry.unconfirmed_words = unconfirmed_words;
            self.write(&entries)?;
        }
        Ok(entries)
    }

    /// Put new text on an unsuppressed entry only when its current text still
    /// matches `original`, under one mutation lock. Returns `Some` when the
    /// entry was updated, `None` when it is absent, suppressed, or was edited.
    pub fn replace_text_if_matches(
        &self,
        id: &str,
        original: &str,
        text: &str,
    ) -> std::io::Result<Option<Vec<HistoryEntry>>> {
        let _changing = self.changing();
        let mut entries = self.stored()?;
        let Some(entry) = entries.iter_mut().find(|entry| {
            entry.id == id
                && !entry.voice_lock_suppressed
                && (entry.text == original || entry.text.trim() == original.trim())
        }) else {
            return Ok(None);
        };
        entry.text = text.trim().to_string();
        self.write(&entries)?;
        Ok(Some(entries))
    }

    /// Drop entries older than `max_age_secs` relative to `now`, deleting their
    /// audio files, and with them sounds that no entry names and lists that were
    /// set aside. A row whose audio cannot be deleted stays for the next time.
    pub fn prune_older_than(
        &self,
        max_age_secs: f64,
        now: ReferenceDate,
    ) -> std::io::Result<Vec<HistoryEntry>> {
        let _changing = self.changing();
        let mut entries = self.stored()?;
        let before = entries.len();
        let cutoff = now.0 - max_age_secs;
        entries.retain(|entry| entry.date.0 >= cutoff || self.remove_audio(entry).is_err());
        if entries.len() != before {
            self.write(&entries)?;
        }
        for (name, written) in self.sounds_beside(&entries)? {
            if written.0 < cutoff {
                kept::remove(&self.directory.join(name))?;
            }
        }
        for aside in kept::aside(&self.index_path())? {
            let written = ReferenceDate::from_system_time(aside.metadata()?.modified()?);
            let bytes = std::fs::read(&aside)?;
            // The rest of it is as old as the oldest that can be read in it.
            let has_old = |bytes| readable(bytes).iter().any(|(_, one)| one.date.0 < cutoff);
            if written.0 < cutoff || has_old(&bytes) {
                kept::remove(&aside)?;
            }
        }
        Ok(entries)
    }

    /// Drop everything past the limit, taking the audio with it.
    ///
    /// Audio is the expensive part. An entry that falls off the end must not
    /// leave its recording behind, or the folder grows without bound while the
    /// list looks correctly short.
    fn trim(&self, entries: &mut Vec<HistoryEntry>, limit: usize) {
        if limit == KEEP_ALL {
            return;
        }
        let mut place = 0;
        entries.retain(|entry| {
            place += 1;
            place <= limit || self.remove_audio(entry).is_err()
        });
    }

    /// Remove one dictation, its audio, and its words in a list that was set
    /// aside. When something of it cannot be removed its row stays.
    pub fn delete(&self, id: &str) -> std::io::Result<Vec<HistoryEntry>> {
        let (entries, done) = self.delete_these(&[id])?;
        done.map(|()| entries)
    }

    /// Remove several at once: the list is written once, however many go. One
    /// that cannot be removed keeps its row and stops none of the others.
    ///
    /// What is left, and what went wrong last.
    pub fn delete_these(
        &self,
        ids: &[&str],
    ) -> std::io::Result<(Vec<HistoryEntry>, std::io::Result<()>)> {
        let gone: HashSet<&str> = ids.iter().copied().collect();
        let _changing = self.changing();
        let mut entries = self.stored()?;
        for aside in kept::aside(&self.index_path())? {
            let whole = std::fs::read(&aside)?;
            let mut bytes = whole.clone();
            for (place, entry) in readable(&whole).into_iter().rev() {
                if gone.contains(entry.id.as_str()) {
                    bytes.drain(place);
                }
            }
            if ids.iter().any(|id| names(&bytes, id)) {
                // Half of it is there, and no telling where that ends. All that
                // is whole in this file is in the list.
                kept::remove(&aside)?;
            } else if bytes.len() != whole.len() {
                kept::write(&aside, &bytes)?;
            }
        }
        let before = entries.len();
        let mut done = Ok(());
        entries.retain(|entry| {
            if !gone.contains(entry.id.as_str()) {
                return true;
            }
            let Err(error) = self.remove_audio(entry) else {
                return false;
            };
            done = Err(error);
            true
        });
        if entries.len() != before {
            self.write(&entries)?;
        }
        Ok((entries, done))
    }

    /// Remove every transcript and every recording, also those that no list
    /// names. What cannot be removed keeps its row, so that it can be tried
    /// again.
    pub fn delete_all(&self) -> std::io::Result<()> {
        let _changing = self.changing();
        let mut entries = self.load();
        // Nothing of it stays in memory either.
        *self.known() = None;
        let mut done = Ok(());
        for name in self.files()? {
            if name.ends_with(SOUND) || name.starts_with("history.") {
                done = done.and(kept::remove(&self.directory.join(name)));
            }
        }
        entries.retain(|entry| self.audio_path(entry).is_some());
        if !entries.is_empty() {
            self.write(&entries)?;
        }
        done
    }
}

/// What the name of a sound file ends with.
const SOUND: &str = ".wav";

/// Copy a sound, and have it on the disk before a row says that it is there.
fn copy_whole(source: &Path, stored: &Path) -> std::io::Result<()> {
    std::fs::copy(source, stored)?;
    std::fs::OpenOptions::new()
        .write(true)
        .open(stored)?
        .sync_all()
}

/// The dictations that can be read in a damaged list, each with its place.
fn readable(bytes: &[u8]) -> Vec<(Range<usize>, HistoryEntry)> {
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(ahead) = bytes[at..].iter().position(|byte| *byte == b'{') {
        let start = at + ahead;
        let mut rest = serde_json::Deserializer::from_slice(&bytes[start..]).into_iter();
        at = start + 1;
        if let Some(Ok(entry)) = rest.next() {
            at = start + rest.byte_offset();
            found.push((start..at, entry));
        }
    }
    found
}

/// Whether a list, damaged or not, says anything about the dictation `id`.
fn names(bytes: &[u8], id: &str) -> bool {
    [format!("\"{id}\""), format!("\"{id}{SOUND}\"")]
        .iter()
        .any(|name| {
            bytes
                .windows(name.len())
                .any(|part| part == name.as_bytes())
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::File;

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
    fn blank_text_without_sound_is_not_a_dictation() {
        let (_directory, store) = store();
        let entries = store
            .record("   \n ", None, 5, at(1.0), "a".into())
            .unwrap();
        assert!(entries.is_empty());
    }

    /// A take whose recognition failed has its sound and no words yet. The
    /// words come when it is recognized again, and nothing else changes.
    #[test]
    fn a_take_without_words_is_kept_for_its_sound() {
        let (directory, store) = store();
        let source = wav(directory.path(), "source.wav");
        store
            .record("", Some(&source), KEEP_ALL, at(1.0), "a".into())
            .unwrap();
        let kept = store.load().remove(0);
        assert_eq!((kept.text.as_str(), kept.date), ("", at(1.0)));
        let sound = store.audio_path(&kept).expect("the sound is there");

        store.replace_text("a", " Ship it Friday. ", false).unwrap();
        store.replace_text("gone", "Nobody.", false).unwrap();
        let rows = store.load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Ship it Friday.");
        assert_eq!(rows[0].date, at(1.0));
        assert_eq!(store.audio_path(&rows[0]), Some(sound));
    }

    #[test]
    fn a_take_with_neither_words_nor_sound_is_an_error_and_no_row() {
        let (directory, store) = store();
        let missing = directory.path().join("missing.wav");
        assert!(store
            .record("", Some(&missing), KEEP_ALL, at(1.0), "a".into())
            .is_err());
        assert!(store.load().is_empty());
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

    /// The Mac keeps the text when the take cannot be copied; so does this.
    #[test]
    fn a_take_that_cannot_be_copied_still_keeps_its_text() {
        let (directory, store) = store();
        let gone = directory.path().join("gone.wav");
        let entries = store
            .record("said", Some(&gone), KEEP_ALL, at(1.0), "a".into())
            .unwrap();
        assert_eq!(entries[0].text, "said");
        assert_eq!(entries[0].audio_file_name, None);
        assert!(!directory.path().join("a.wav").exists());
    }

    /// The index is replaced in one step: what cannot be written leaves the old
    /// one whole, and nothing half-written stays behind.
    #[test]
    fn an_index_that_cannot_be_written_leaves_the_old_one() {
        let (directory, store) = store();
        store
            .record("first", None, KEEP_ALL, at(1.0), "a".into())
            .unwrap();
        // a folder in the way of the new file
        std::fs::create_dir(directory.path().join("history.json.tmp.new")).unwrap();
        assert!(store
            .record("second", None, KEEP_ALL, at(2.0), "b".into())
            .is_err());
        assert_eq!(store.load().len(), 1);
        std::fs::remove_dir(directory.path().join("history.json.tmp.new")).unwrap();
        store
            .record("second", None, KEEP_ALL, at(2.0), "b".into())
            .unwrap();
        assert_eq!(store.load().len(), 2);
        assert!(!directory.path().join("history.json.tmp.new").exists());
    }

    /// An index that is there but cannot be read is not an empty history.
    #[test]
    fn an_index_that_cannot_be_read_is_not_written_over() {
        let (directory, store) = store();
        // reading a folder fails with something other than "not found"
        std::fs::create_dir_all(directory.path().join("history.json")).unwrap();
        assert!(store
            .record("take", None, KEEP_ALL, at(1.0), "a".into())
            .is_err());
        assert!(store.delete("a").is_err());
        assert!(store.load().is_empty());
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

    /// Fifty dictations with their sound, the newest first in the file.
    fn fifty() -> (tempfile::TempDir, HistoryStore) {
        let (directory, store) = store();
        for index in 0..50 {
            let source = wav(directory.path(), "source.tmp");
            let (text, id) = (format!("take {index}"), format!("id{index}"));
            store
                .record(&text, Some(&source), KEEP_ALL, at(index as f64), id)
                .unwrap();
        }
        std::fs::remove_file(directory.path().join("source.tmp")).unwrap();
        (directory, store)
    }

    /// Cut the index as a computer does that stops while it is written.
    fn cut(directory: &Path, bytes: usize) -> Vec<u8> {
        let index = directory.join("history.json");
        let mut whole = std::fs::read(&index).unwrap();
        whole.truncate(whole.len() - bytes);
        std::fs::write(&index, &whole).unwrap();
        whole
    }

    fn files(directory: &Path, end: &str) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(directory)
            .unwrap()
            .map(|file| file.unwrap().file_name().into_string().unwrap())
            .filter(|name| name.ends_with(end))
            .collect();
        names.sort();
        names
    }

    fn set_aside_in(directory: &Path) -> Vec<String> {
        let mut names = files(directory, ".json");
        names.retain(|name| name != "history.json");
        names
    }

    #[test]
    fn a_cut_index_costs_no_dictation() {
        let (directory, store) = fifty();
        let damaged = cut(directory.path(), 10);
        let source = wav(directory.path(), "source.tmp");
        store
            .record("new", Some(&source), KEEP_ALL, at(1e9), "new".into())
            .unwrap();

        let rows = store.load();
        assert_eq!(rows.len(), 51);
        assert!(rows.iter().all(|row| store.audio_path(row).is_some()));
        assert!(rows.is_sorted_by(|one, next| one.date.0 >= next.date.0));
        // The oldest was the last in the file: its words are cut, not its sound.
        let wordless: Vec<&str> = rows
            .iter()
            .filter(|row| row.text.is_empty())
            .map(|row| row.id.as_str())
            .collect();
        assert_eq!(wordless, ["id0"]);
        // What was there is there still, under a name that says when.
        let aside = set_aside_in(directory.path());
        assert_eq!(aside.len(), 1, "{aside:?}");
        assert!(aside[0].starts_with("history.damaged-20"), "{aside:?}");
        let kept = std::fs::read(directory.path().join(&aside[0])).unwrap();
        assert_eq!(kept, damaged);
    }

    /// A page of the file that never reached the disk is empty in the middle.
    #[test]
    fn the_dictations_after_a_hole_come_back_too() {
        let (directory, store) = fifty();
        let index = directory.path().join("history.json");
        let mut bytes = std::fs::read(&index).unwrap();
        let middle = bytes.len() / 2;
        bytes[middle..middle + 200].fill(0);
        std::fs::write(&index, &bytes).unwrap();
        let rows = store.load();
        assert_eq!(rows.len(), 50);
        let words = rows.iter().filter(|row| !row.text.is_empty()).count();
        assert!((45..50).contains(&words), "{words}");
    }

    #[test]
    fn an_empty_index_gives_back_the_sound() {
        let (directory, store) = fifty();
        std::fs::write(directory.path().join("history.json"), b"").unwrap();
        assert_eq!(store.load().len(), 50);
        store.replace_text("id7", "Said again.", false).unwrap();
        let rows = store.load();
        assert_eq!(rows.len(), 50);
        let again = rows.iter().find(|row| row.id == "id7").unwrap();
        assert_eq!(again.text, "Said again.");
    }

    #[test]
    fn deleting_everything_reaches_what_was_set_aside_and_every_sound() {
        let (directory, store) = fifty();
        cut(directory.path(), 10);
        store.delete("id3").unwrap();
        // A sound no entry names, as 0.65.0 could leave.
        wav(directory.path(), "nobody.wav");
        store.delete_all().unwrap();
        assert_eq!(files(directory.path(), ""), Vec::<String>::new());
        assert!(store.load().is_empty());
    }

    #[test]
    fn one_deleted_dictation_leaves_what_was_set_aside_too() {
        let (directory, store) = fifty();
        cut(directory.path(), 10);
        store.delete("id3").unwrap();
        let aside = set_aside_in(directory.path());
        let kept = std::fs::read_to_string(directory.path().join(&aside[0])).unwrap();
        assert!(!kept.contains("take 3\"") && kept.contains("take 4\""));
        // Half of its words are in the file, and nothing else is there to save.
        store.delete("id0").unwrap();
        assert!(set_aside_in(directory.path()).is_empty());
        assert_eq!(store.load().len(), 48);
    }

    #[test]
    fn retention_reaches_what_was_set_aside_and_sound_without_a_dictation() {
        let (directory, store) = fifty();
        cut(directory.path(), 10);
        wav(directory.path(), "nobody.wav");
        let now = ReferenceDate::now().0;
        let source = wav(directory.path(), "source.tmp");
        store
            .record("new", Some(&source), KEEP_ALL, at(now), "new".into())
            .unwrap();
        assert_eq!(set_aside_in(directory.path()).len(), 1);

        // The sounds are younger than a day, the dictations in the file are not.
        store.prune_older_than(86_400.0, at(now)).unwrap();
        assert!(set_aside_in(directory.path()).is_empty());
        assert!(directory.path().join("nobody.wav").exists());
        assert!(store.load().iter().any(|row| row.id == "new"));

        let kept = store
            .prune_older_than(86_400.0, at(now + 2.0 * 86_400.0))
            .unwrap();
        assert!(kept.is_empty());
        assert!(files(directory.path(), ".wav").is_empty());
    }

    /// Put a list that makes no sense where the list is, so that it looks like
    /// the same file: whoever reads it again finds no dictation in it.
    fn trap(directory: &Path) {
        let index = directory.join("history.json");
        let before = std::fs::metadata(&index).unwrap();
        std::fs::write(&index, vec![b' '; before.len() as usize]).unwrap();
        let file = File::options().write(true).open(&index).unwrap();
        file.set_modified(before.modified().unwrap()).unwrap();
    }

    /// A list of thousands is read once and not for every look, nor for the
    /// next dictation. One that something else wrote is read.
    #[test]
    fn a_list_that_is_known_is_not_read_again() {
        let (directory, store) = fifty();
        trap(directory.path());
        assert_eq!(store.load().len(), 50, "it was written here");
        store
            .record("new", None, KEEP_ALL, at(99.0), "new".into())
            .unwrap();
        assert_eq!(HistoryStore::new(directory.path()).load().len(), 51);

        trap(directory.path());
        store.delete("new").unwrap();
        assert_eq!(store.load().len(), 50);

        let other = HistoryStore::new(directory.path());
        other.delete("id7").unwrap();
        assert_eq!(store.load().len(), 49, "another program wrote it");
        std::fs::remove_file(directory.path().join("history.json")).unwrap();
        assert!(store.load().is_empty());
    }

    #[test]
    fn the_sounds_are_listed_at_once() {
        let (directory, store) = fifty();
        std::fs::remove_file(directory.path().join("id7.wav")).unwrap();
        let sounds = store.sounds();
        for entry in store.load() {
            let is_listed = sounds.contains(entry.audio_file_name.as_deref().unwrap());
            assert_eq!(is_listed, store.audio_path(&entry).is_some());
        }
        assert_eq!(sounds.len(), 49);
    }

    /// Hundreds that were chosen at once are one change of the list.
    #[test]
    fn several_are_deleted_at_once_and_one_that_cannot_be_stops_no_other() {
        let (directory, store) = store();
        for id in ["a", "b", "c", "d"] {
            let source = wav(directory.path(), "source");
            store
                .record(id, Some(&source), KEEP_ALL, at(1.0), id.into())
                .unwrap();
        }
        // A folder in the place of its sound cannot be removed as a file.
        let stuck = directory.path().join("b.wav");
        std::fs::remove_file(&stuck).unwrap();
        std::fs::create_dir(&stuck).unwrap();

        let (left, done) = store.delete_these(&["a", "b", "c", "gone"]).unwrap();
        assert!(done.is_err(), "somebody has to say so");
        let ids = |rows: &[HistoryEntry]| rows.iter().map(|row| row.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids(&left), ["d", "b"]);
        assert_eq!(HistoryStore::new(directory.path()).load(), left);
        assert!(!store.has_sound("a") && store.has_sound("d"));

        std::fs::remove_dir(&stuck).unwrap();
        let (left, done) = store.delete_these(&["b"]).unwrap();
        assert!(done.is_ok());
        assert_eq!(ids(&left), ["d"]);
    }

    /// What could not be deleted is still in the list, to be deleted again.
    #[test]
    fn a_sound_that_cannot_be_deleted_keeps_its_row() {
        let (directory, store) = store();
        let source = wav(directory.path(), "source.tmp");
        for id in ["a", "b"] {
            store
                .record(id, Some(&source), KEEP_ALL, at(1.0), id.into())
                .unwrap();
        }
        // a folder is not removed as a file is
        let sound = directory.path().join("a.wav");
        std::fs::remove_file(&sound).unwrap();
        std::fs::create_dir(&sound).unwrap();
        assert!(store.delete("a").is_err());
        assert_eq!(store.load().len(), 2);
        assert!(store.delete_all().is_err());
        assert_eq!(store.load().len(), 1);
        std::fs::remove_dir(&sound).unwrap();
        store.delete_all().unwrap();
        assert!(store.load().is_empty());
    }

    /// The app recognizes failed dictations again on a thread of its own while
    /// a person dictates.
    #[test]
    fn two_changes_at_once_are_both_kept() {
        let (_directory, store) = store();
        std::thread::scope(|scope| {
            for thread in 0..4 {
                let store = &store;
                scope.spawn(move || {
                    for index in 0..10 {
                        store
                            .record("take", None, KEEP_ALL, at(1.0), format!("{thread}-{index}"))
                            .unwrap();
                    }
                });
            }
        });
        assert_eq!(store.load().len(), 40);
    }

    /// Conditional replacement checks and writes under one lock, preserving
    /// edits and distinguishing a write failure from a miss.
    #[test]
    fn conditional_replacement_preserves_edits_and_reports_write_failures() {
        let (directory, store) = store();
        store
            .record("שלום", None, KEEP_ALL, at(1.0), "a".into())
            .unwrap();
        store
            .record_marked("שלום", None, KEEP_ALL, at(2.0), "suppressed".into(), true)
            .unwrap();

        assert_eq!(
            store
                .replace_text_if_matches("missing", "שלום", "One.")
                .unwrap(),
            None
        );
        assert_eq!(
            store
                .replace_text_if_matches("suppressed", "שלום", "One.")
                .unwrap(),
            None
        );

        // A folder in the way of the temp file makes the write fail with Err.
        let blocker = directory.path().join("history.json.tmp.new");
        std::fs::create_dir(&blocker).unwrap();
        assert!(store.replace_text_if_matches("a", "שלום", "One.").is_err());
        assert_eq!(
            store.load().iter().find(|r| r.id == "a").unwrap().text,
            "שלום"
        );
        std::fs::remove_dir(&blocker).unwrap();

        let updated = store
            .replace_text_if_matches("a", "שלום", " One. ")
            .unwrap()
            .expect("matching row updated");
        assert_eq!(updated.iter().find(|r| r.id == "a").unwrap().text, "One.");
        // Once the text changed, an earlier original no longer overwrites it.
        assert_eq!(
            store
                .replace_text_if_matches("a", "שלום", "Other.")
                .unwrap(),
            None
        );
        assert_eq!(
            store.load().iter().find(|r| r.id == "a").unwrap().text,
            "One."
        );
    }

    /// A manual edit racing with conditional replacement under the same lock
    /// is never overwritten by the older original text.
    #[test]
    fn concurrent_conditional_replacement_does_not_overwrite_a_manual_edit() {
        let (_directory, store) = store();
        for round in 0..20 {
            let id = format!("row-{round}");
            store
                .record("שלום", None, KEEP_ALL, at(round as f64), id.clone())
                .unwrap();
            std::thread::scope(|scope| {
                let store = &store;
                let edit_id = id.clone();
                let replace_id = id.clone();
                scope.spawn(move || {
                    store.replace_text(&edit_id, "Edited.", false).unwrap();
                });
                scope.spawn(move || {
                    store
                        .replace_text_if_matches(&replace_id, "שלום", "One.")
                        .unwrap();
                });
            });
            let text = store
                .load()
                .into_iter()
                .find(|row| row.id == id)
                .unwrap()
                .text;
            assert_eq!(text, "Edited.");
        }
    }

    #[test]
    fn unconfirmed_words_round_trip_in_mac_json_format_and_stay_absent_for_confirmed() {
        let (directory, store) = store();
        store
            .record("Confirmed.", None, KEEP_ALL, at(1.0), "c".into())
            .unwrap();
        store
            .record_entry(
                "Scratch that.",
                None,
                KEEP_ALL,
                at(2.0),
                "tb".into(),
                false,
                Some(UnconfirmedWords::TakenBack),
            )
            .unwrap();
        store
            .record_entry(
                "Whisper guess.",
                None,
                KEEP_ALL,
                at(3.0),
                "g".into(),
                false,
                Some(UnconfirmedWords::Guess),
            )
            .unwrap();

        let json = std::fs::read_to_string(directory.path().join("history.json")).unwrap();
        assert!(
            json.contains("\"unconfirmedWords\":\"takenBack\""),
            "{json}"
        );
        assert!(json.contains("\"unconfirmedWords\":\"guess\""), "{json}");

        let reloaded = HistoryStore::new(directory.path()).load();
        assert_eq!(reloaded[0].unconfirmed_words, Some(UnconfirmedWords::Guess));
        assert_eq!(
            reloaded[1].unconfirmed_words,
            Some(UnconfirmedWords::TakenBack)
        );
        assert_eq!(reloaded[2].unconfirmed_words, None);

        // Editing preserves the unconfirmed marker.
        store.replace_text("tb", "Edited.", false).unwrap();
        let after_edit = HistoryStore::new(directory.path()).load();
        assert_eq!(
            after_edit
                .iter()
                .find(|r| r.id == "tb")
                .unwrap()
                .unconfirmed_words,
            Some(UnconfirmedWords::TakenBack)
        );
    }
}
