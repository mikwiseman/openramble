//! Dictations that failed where History keeps nothing.
//!
//! A failed dictation keeps its sound, so that it can be recognized again.
//! With History on that is a row in History without words. Where the person
//! chose that nothing is kept, or where the disk refuses the file, the sound
//! stays here, until they try it again, delete it, or Ramble closes. So do the
//! words Voice Lock left out, which are nowhere else either.

use crate::on_disk::TakeFiles;
use ramble_history::{HistoryEntry, UnconfirmedWords};
use std::sync::{Arc, Mutex, MutexGuard};

/// Sound and the rate it was recorded at.
pub type Sound = (Arc<Vec<f32>>, u32);

struct Held {
    entry: HistoryEntry,
    sound: Option<Sound>,
    /// What a crash would leave of it. Gone with the first word.
    files: Option<TakeFiles>,
}

/// The dictations held in memory, newest first.
#[derive(Default)]
pub struct HeldTakes(Mutex<Vec<Held>>);

impl HeldTakes {
    /// Hold a take. Its text is empty while there are no words.
    pub fn add(&self, entry: HistoryEntry, sound: Sound, mut files: Option<TakeFiles>) {
        if entry.voice_lock_suppressed && entry.text.is_empty() {
            TakeFiles::lock_for_retry(&mut files);
        }
        self.held().insert(
            0,
            Held {
                entry,
                sound: Some(sound),
                files,
            },
        );
    }

    /// Hold delivered words whose History write failed, without keeping audio.
    pub fn add_text(&self, entry: HistoryEntry) {
        self.held().insert(
            0,
            Held {
                entry,
                sound: None,
                files: None,
            },
        );
    }

    pub fn list(&self) -> Vec<HistoryEntry> {
        self.held().iter().map(|held| held.entry.clone()).collect()
    }

    pub fn sound(&self, id: &str) -> Option<Sound> {
        let held = self.held();
        let one = held.iter().find(|held| held.entry.id == id)?;
        one.sound.clone()
    }

    pub fn has_sound(&self, id: &str) -> bool {
        self.held()
            .iter()
            .find(|held| held.entry.id == id)
            .is_some_and(|one| one.sound.is_some())
    }

    /// Drop held audio for delivered rows, keeping their text in the list.
    pub fn drop_sound(&self, ids: &[String]) -> bool {
        if ids.is_empty() {
            return false;
        }
        let mut held = self.held();
        let mut dropped = false;
        for one in held.iter_mut() {
            if ids.contains(&one.entry.id) {
                if one.sound.take().is_some() {
                    dropped = true;
                }
                if let Some(files) = one.files.take() {
                    files.remove();
                }
            }
        }
        dropped
    }

    /// Whether recognizing it ended the app itself, at an earlier start.
    pub fn is_tried(&self, id: &str) -> bool {
        self.files_of(id, TakeFiles::is_tried).unwrap_or(false)
    }

    /// Note that a held take is being recognized, or that the app outlived it.
    pub fn note_trying(&self, id: &str, is_trying: bool) {
        self.files_of(id, |files| files.note_trying(is_trying));
    }

    fn files_of<T>(&self, id: &str, ask: impl FnOnce(&TakeFiles) -> T) -> Option<T> {
        let held = self.held();
        let one = held.iter().find(|held| held.entry.id == id)?;
        one.files.as_ref().map(ask)
    }

    /// Put its words on a held take. `false` when it is not held here.
    pub fn write(&self, id: &str, words: &str, voice_lock_suppressed: bool) -> bool {
        let mut held = self.held();
        let Some(one) = held.iter_mut().find(|held| held.entry.id == id) else {
            return false;
        };
        one.entry.text = words.trim().to_string();
        one.entry.voice_lock_suppressed = voice_lock_suppressed;
        if let Some(files) = one.files.take() {
            files.remove();
        }
        true
    }

    /// Put newly recognized words and their `unconfirmed_words` status on a
    /// held take. `false` when it is not held here.
    pub fn write_entry(
        &self,
        id: &str,
        words: &str,
        voice_lock_suppressed: bool,
        unconfirmed_words: Option<UnconfirmedWords>,
    ) -> bool {
        let mut held = self.held();
        let Some(one) = held.iter_mut().find(|held| held.entry.id == id) else {
            return false;
        };
        one.entry.text = words.trim().to_string();
        one.entry.voice_lock_suppressed = voice_lock_suppressed;
        one.entry.unconfirmed_words = unconfirmed_words;
        if voice_lock_suppressed && one.entry.text.is_empty() {
            TakeFiles::lock_for_retry(&mut one.files);
        } else if let Some(files) = one.files.take() {
            files.remove();
        }
        true
    }

    /// Replace a held take's words only when its current text matches `original`.
    pub fn replace_if_matches(&self, id: &str, original: &str, words: &str) -> bool {
        let mut held = self.held();
        let Some(one) = held.iter_mut().find(|held| {
            held.entry.id == id
                && !held.entry.voice_lock_suppressed
                && (held.entry.text == original || held.entry.text.trim() == original.trim())
        }) else {
            return false;
        };
        one.entry.text = words.trim().to_string();
        if let Some(files) = one.files.take() {
            files.remove();
        }
        true
    }

    /// `false` when it is not held here.
    pub fn delete(&self, id: &str) -> bool {
        self.let_go(|held| held.entry.id == id)
    }

    pub fn clear(&self) {
        self.let_go(|_| true);
    }

    fn let_go(&self, which: impl Fn(&Held) -> bool) -> bool {
        let mut held = self.held();
        let (gone, kept) = held.drain(..).partition(which);
        *held = kept;
        let gone: Vec<Held> = gone;
        let any = !gone.is_empty();
        for files in gone.into_iter().filter_map(|held| held.files) {
            files.remove();
        }
        any
    }

    fn held(&self) -> MutexGuard<'_, Vec<Held>> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}
