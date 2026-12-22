//! Dictations that failed where History keeps nothing.
//!
//! A failed dictation keeps its sound, so that it can be recognized again.
//! With History on that is a row in History without words. Where the person
//! chose that nothing is kept, or where the disk refuses the file, the sound
//! stays here: in memory only, until they try it again, delete it, or Ramble
//! closes.

use ramble_history::{HistoryEntry, ReferenceDate};
use std::sync::{Arc, Mutex, MutexGuard};

/// Sound and the rate it was recorded at.
pub type Sound = (Arc<Vec<f32>>, u32);

struct Held {
    entry: HistoryEntry,
    sound: Sound,
}

/// The dictations held in memory, newest first.
#[derive(Default)]
pub struct HeldTakes(Mutex<Vec<Held>>);

impl HeldTakes {
    /// Hold a take. `words` are empty while there are none.
    pub fn add(&self, id: String, words: &str, samples: &[f32], rate: u32) {
        let entry = HistoryEntry {
            id,
            date: ReferenceDate::now(),
            text: words.trim().to_string(),
            audio_file_name: None,
            voice_lock_suppressed: false,
        };
        let sound = (Arc::new(samples.to_vec()), rate);
        self.held().insert(0, Held { entry, sound });
    }

    pub fn list(&self) -> Vec<HistoryEntry> {
        self.held().iter().map(|held| held.entry.clone()).collect()
    }

    pub fn sound(&self, id: &str) -> Option<Sound> {
        let held = self.held();
        let one = held.iter().find(|held| held.entry.id == id)?;
        Some(one.sound.clone())
    }

    /// Put its words on a held take. `false` when it is not held here.
    pub fn write(&self, id: &str, words: &str, voice_lock_suppressed: bool) -> bool {
        let mut held = self.held();
        let Some(one) = held.iter_mut().find(|held| held.entry.id == id) else {
            return false;
        };
        one.entry.text = words.trim().to_string();
        one.entry.voice_lock_suppressed = voice_lock_suppressed;
        true
    }

    /// `false` when it is not held here.
    pub fn delete(&self, id: &str) -> bool {
        let mut held = self.held();
        let before = held.len();
        held.retain(|held| held.entry.id != id);
        held.len() != before
    }

    pub fn clear(&self) {
        self.held().clear();
    }

    fn held(&self) -> MutexGuard<'_, Vec<Held>> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}
