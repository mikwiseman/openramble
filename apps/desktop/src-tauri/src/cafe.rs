//! What a taught voice is good for, shown without a word about it.
//!
//! The lesson is over, and the person has never been in a loud room with
//! Ramble. So their first lines are heard once more as they would have sounded
//! in a café with a stranger talking beside them, and the page shows what
//! Ramble writes there with their voice, and what it would write without it.
//!
//! The sound of the lesson and of the café are in memory only, until the page
//! is left. Nothing plays before somebody presses Play.

use std::sync::{Arc, Mutex, MutexGuard};

use serde::Serialize;

use ramble_audio::ENGINE_SAMPLE_RATE;

/// What the player and the page call its sound.
pub const ID: &str = "cafe";

/// A café and, over it, a stranger who reads a fairy tale without a pause. See
/// `THIRD_PARTY_LICENSES.md` for who recorded them.
const ENGLISH: &[u8] = include_bytes!("../sounds/cafe-en.opus");
const RUSSIAN: &[u8] = include_bytes!("../sounds/cafe-ru.opus");

/// What Ramble writes in the café.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Words {
    pub with_voice: String,
    /// Empty where Ramble writes nothing of two voices at once.
    pub without: String,
    pub seconds: f64,
}

/// The sound of a lesson, 16 kHz mono, and the microphone that heard it.
#[derive(Debug, Clone)]
pub struct Lesson {
    pub sound: Arc<Vec<f32>>,
    pub device_uid: Option<String>,
}

#[derive(Debug, Default)]
struct Kept {
    lesson: Option<Lesson>,
    heard: Option<(Words, Arc<Vec<f32>>)>,
    /// Counts the lessons and the times they were forgotten: what was still
    /// being written then belongs to nobody.
    visit: u64,
}

#[derive(Debug, Default)]
pub struct Cafe(Mutex<Kept>);

impl Cafe {
    fn kept(&self) -> MutexGuard<'_, Kept> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn turn(&self, lesson: Option<Lesson>) {
        let mut kept = self.kept();
        *kept = Kept {
            lesson,
            heard: None,
            visit: kept.visit + 1,
        };
    }

    /// A lesson is whole.
    pub fn remember(&self, sound: Vec<f32>, device_uid: Option<String>) {
        self.turn(Some(Lesson {
            sound: Arc::new(sound),
            device_uid,
        }));
    }

    /// The page is left, or the voice is taught anew or deleted.
    pub fn forget(&self) {
        self.turn(None);
    }

    /// What plays: the person's lines in the café.
    pub fn sound(&self) -> Option<Arc<Vec<f32>>> {
        self.kept().heard.as_ref().map(|(_, mix)| Arc::clone(mix))
    }

    /// Take the last lesson to the café, once. `write` hears a sound with the
    /// voice and without it. `None` when there is no lesson, or nothing to show.
    pub fn visit<E>(
        &self,
        language: &str,
        write: impl FnOnce(&[f32], Option<&str>) -> Result<(String, String), E>,
    ) -> Result<Option<Words>, E> {
        let (lesson, visit) = {
            let kept = self.kept();
            if let Some((words, _)) = &kept.heard {
                return Ok(Some(words.clone()));
            }
            (kept.lesson.clone(), kept.visit)
        };
        let mix = lesson
            .as_ref()
            .and_then(|lesson| ramble_audio::cafe::in_the_cafe(&lesson.sound, &the_cafe(language)));
        let (Some(lesson), Some(mix)) = (lesson, mix) else {
            return Ok(None);
        };
        let (with_voice, without) = write(&mix, lesson.device_uid.as_deref())?;
        if with_voice.trim().is_empty() {
            return Ok(None);
        }
        let words = Words {
            with_voice,
            without,
            seconds: mix.len() as f64 / f64::from(ENGINE_SAMPLE_RATE),
        };
        let mut kept = self.kept();
        if kept.visit != visit {
            return Ok(None);
        }
        kept.heard = Some((words.clone(), Arc::new(mix)));
        Ok(Some(words))
    }
}

/// Packets of 20 ms, each after its length in two bytes.
fn the_cafe(language: &str) -> Vec<f32> {
    let mut packets = if language == "ru" { RUSSIAN } else { ENGLISH };
    let Ok(mut decoder) = opus::Decoder::new(ENGINE_SAMPLE_RATE, opus::Channels::Mono) else {
        return Vec::new();
    };
    let mut sound = Vec::new();
    let mut frame = [0.0_f32; ENGINE_SAMPLE_RATE as usize / 50];
    while let [low, high, rest @ ..] = packets {
        let length = usize::from(u16::from_le_bytes([*low, *high])).min(rest.len());
        let (packet, after) = rest.split_at(length);
        let read = decoder.decode_float(packet, &mut frame, false);
        sound.extend_from_slice(&frame[..read.unwrap_or(0)]);
        packets = after;
    }
    sound
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lesson() -> Vec<f32> {
        (0..14 * 16_000)
            .map(|n| 0.1 * (n as f32 * 0.07).sin())
            .collect()
    }

    fn written(cafe: &Cafe) -> Option<Words> {
        cafe.visit("en", |_, _| {
            Ok::<_, ()>(("Mine.".into(), "Mine and theirs.".into()))
        })
        .unwrap()
    }

    #[test]
    fn both_strangers_talk_for_thirteen_seconds() {
        for language in ["en", "ru", "de"] {
            let sound = the_cafe(language);
            assert_eq!(sound.len(), 13 * 16_000, "{language}");
            let quietest = sound[8_000..200_000]
                .chunks(8_000)
                .map(|half| half.iter().fold(0.0_f32, |loud, one| loud.max(one.abs())))
                .fold(1.0, f32::min);
            assert!(quietest > 0.03, "{language}: nobody is silent, {quietest}");
        }
        assert_ne!(the_cafe("en"), the_cafe("ru"));
        assert_eq!(the_cafe("en"), the_cafe("de"));
    }

    #[test]
    fn a_lesson_is_heard_in_the_cafe_once_and_then_forgotten() {
        let cafe = Cafe::default();
        assert_eq!(written(&cafe), None);
        cafe.remember(lesson(), Some("mic-A".into()));
        assert!(cafe.sound().is_none());
        let words = cafe
            .visit("en", |mix, uid| {
                assert_eq!(uid, Some("mic-A"));
                assert!(mix.len() > 8 * 16_000);
                Ok::<_, ()>(("Mine.".into(), "Mine and theirs.".into()))
            })
            .unwrap()
            .unwrap();
        assert!(words.seconds > 8.0 && words.seconds < 13.0);
        let again = cafe.visit("en", |_, _| -> Result<_, ()> { unreachable!() });
        assert_eq!(again.unwrap(), Some(words));
        assert!(cafe.sound().is_some());
        cafe.forget();
        assert!(cafe.sound().is_none());
        assert_eq!(written(&cafe), None);
    }

    /// The page is closed while the engine still writes.
    #[test]
    fn what_was_written_for_a_page_that_is_gone_is_not_kept() {
        let cafe = Cafe::default();
        cafe.remember(lesson(), None);
        let late = cafe.visit("en", |_, _| {
            cafe.forget();
            Ok::<_, ()>(("Mine.".into(), "Theirs.".into()))
        });
        assert_eq!(late.unwrap(), None);
        assert!(cafe.sound().is_none());
    }

    #[test]
    fn a_page_without_the_persons_words_is_not_shown() {
        let cafe = Cafe::default();
        cafe.remember(lesson(), None);
        let none = cafe.visit("en", |_, _| Ok::<_, ()>((" ".into(), "Theirs.".into())));
        assert_eq!(none.unwrap(), None);
        // That nothing is written without the voice is worth showing.
        let mine = cafe.visit("en", |_, _| Ok::<_, ()>(("Mine.".into(), String::new())));
        assert_eq!(mine.unwrap().unwrap().without, "");
    }
}
