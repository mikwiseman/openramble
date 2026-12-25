//! Reed aloud on the Mac: the story, the noise and the texts of `ramble-game`.
//!
//! The Mac owns the microphone, the loudspeaker and the recognizer. It tells
//! [`FfiGame`] what they gave, does what comes back, and draws the view.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, PoisonError};

use ramble_game::crowd::{self, Crowd};
use ramble_game::{Beaten, Effect, Event, Game, Guest, Hint, Line, Scene, Verdict};
use serde_json::Value;

/// Who makes noise. Mirrors [`Guest`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiGuest {
    Radio,
    Cafe,
    Neighbours,
    Band,
    Goose,
}

impl From<Guest> for FfiGuest {
    fn from(guest: Guest) -> Self {
        match guest {
            Guest::Radio => FfiGuest::Radio,
            Guest::Cafe => FfiGuest::Cafe,
            Guest::Neighbours => FfiGuest::Neighbours,
            Guest::Band => FfiGuest::Band,
            Guest::Goose => FfiGuest::Goose,
        }
    }
}

impl From<FfiGuest> for Guest {
    fn from(guest: FfiGuest) -> Self {
        match guest {
            FfiGuest::Radio => Guest::Radio,
            FfiGuest::Cafe => Guest::Cafe,
            FfiGuest::Neighbours => Guest::Neighbours,
            FfiGuest::Band => Guest::Band,
            FfiGuest::Goose => Guest::Goose,
        }
    }
}

/// Mirrors [`Verdict`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiVerdict {
    Through,
    Lost,
}

impl From<Verdict> for FfiVerdict {
    fn from(verdict: Verdict) -> Self {
        match verdict {
            Verdict::Through => FfiVerdict::Through,
            Verdict::Lost => FfiVerdict::Lost,
        }
    }
}

/// Who was out-read before the next guest comes. Mirrors [`Beaten`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiBeaten {
    Quiet,
    By { guest: FfiGuest },
}

/// Which page is shown. Mirrors [`Scene`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiGameScene {
    Room,
    Comes {
        guest: FfiGuest,
        beaten: Option<FfiBeaten>,
    },
    Missing {
        guest: FfiGuest,
    },
    Page,
    Done {
        verdict: FfiVerdict,
    },
    Paused,
    Over,
}

/// One page that was read. Mirrors [`Line`].
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiGameLine {
    pub verdict: FfiVerdict,
    pub height: f64,
    pub guests: Vec<FfiGuest>,
    pub understood: Option<Vec<bool>>,
}

/// What is on the page now. Mirrors [`ramble_game::View`].
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiGameView {
    pub scene: FfiGameScene,
    pub page: u32,
    pub of: u32,
    pub guests: Vec<FfiGuest>,
    pub is_noisy: bool,
    pub inked: u32,
    /// The key of its text in [`game_words`], as "louder" or "lost.goose".
    pub hint: Option<String>,
    pub wind: f64,
    pub lines: Vec<FfiGameLine>,
}

/// How the story went. Mirrors [`ramble_game::Outcome`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiGameOutcome {
    pub understood: u32,
    pub words: u32,
    pub unwritten: u32,
    pub beaten: Vec<FfiGuest>,
}

/// What happened. Mirrors [`Event`], which says when each is told.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiGameEvent {
    Frame {
        level: f64,
        clipped: f64,
        played: f64,
    },
    Written {
        page: u32,
        words: Option<String>,
    },
    Again,
    Next,
    Alone,
    Halt,
    Resume,
}

impl From<FfiGameEvent> for Event {
    fn from(event: FfiGameEvent) -> Self {
        match event {
            FfiGameEvent::Frame {
                level,
                clipped,
                played,
            } => Event::Frame {
                level,
                clipped,
                played,
            },
            FfiGameEvent::Written { page, words } => Event::Written {
                page: page as usize,
                words,
            },
            FfiGameEvent::Again => Event::Again,
            FfiGameEvent::Next => Event::Next,
            FfiGameEvent::Alone => Event::Alone,
            FfiGameEvent::Halt => Event::Halt,
            FfiGameEvent::Resume => Event::Resume,
        }
    }
}

/// How loud one guest is beside the others.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct FfiGuestShare {
    pub guest: FfiGuest,
    pub share: f64,
}

/// What has to be done. Mirrors [`Effect`].
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiGameEffect {
    Guests {
        shares: Vec<FfiGuestShare>,
        seconds: f64,
    },
    Volume {
        volume: f64,
        seconds: f64,
    },
    Begin {
        page: u32,
    },
    Keep {
        page: u32,
    },
    Drop {
        page: u32,
    },
}

impl From<Effect> for FfiGameEffect {
    fn from(effect: Effect) -> Self {
        match effect {
            Effect::Guests { shares, seconds } => FfiGameEffect::Guests {
                shares: shares
                    .into_iter()
                    .map(|(guest, share)| FfiGuestShare {
                        guest: guest.into(),
                        share,
                    })
                    .collect(),
                seconds,
            },
            Effect::Volume { volume, seconds } => FfiGameEffect::Volume { volume, seconds },
            Effect::Begin { page } => FfiGameEffect::Begin { page: page as u32 },
            Effect::Keep { page } => FfiGameEffect::Keep { page: page as u32 },
            Effect::Drop { page } => FfiGameEffect::Drop { page: page as u32 },
        }
    }
}

fn scene(scene: Scene) -> FfiGameScene {
    match scene {
        Scene::Room => FfiGameScene::Room,
        Scene::Comes { guest, beaten } => FfiGameScene::Comes {
            guest: guest.into(),
            beaten: beaten.map(|beaten| match beaten {
                Beaten::Quiet => FfiBeaten::Quiet,
                Beaten::Guest(guest) => FfiBeaten::By {
                    guest: guest.into(),
                },
            }),
        },
        Scene::Missing { guest } => FfiGameScene::Missing {
            guest: guest.into(),
        },
        Scene::Page => FfiGameScene::Page,
        Scene::Done { verdict } => FfiGameScene::Done {
            verdict: verdict.into(),
        },
        Scene::Paused => FfiGameScene::Paused,
        Scene::Over => FfiGameScene::Over,
    }
}

fn hint(hint: Hint) -> String {
    match hint {
        Hint::Louder => "louder".into(),
        Hint::Nudge => "nudge".into(),
        Hint::NudgeLoud => "nudgeLoud".into(),
        Hint::Silent => "silent".into(),
        Hint::TooClose => "tooClose".into(),
        Hint::HeardLittle => "heardLittle".into(),
        Hint::LostTo(guest) => format!("lost.{}", guest.name()),
    }
}

fn line(line: Line) -> FfiGameLine {
    FfiGameLine {
        verdict: line.verdict.into(),
        height: line.height,
        guests: guests(line.guests),
        understood: line.understood,
    }
}

fn guests(guests: Vec<Guest>) -> Vec<FfiGuest> {
    guests.into_iter().map(FfiGuest::from).collect()
}

/// A panic elsewhere must not silence the noise or the story for good.
fn whole<T>(kept: &Mutex<T>) -> MutexGuard<'_, T> {
    kept.lock().unwrap_or_else(PoisonError::into_inner)
}

/// One story while it is read. Wraps [`Game`].
#[derive(uniffi::Object)]
pub struct FfiGame {
    game: Mutex<Game>,
}

#[uniffi::export]
impl FfiGame {
    /// `language` is the story's, "en" or "ru": it says which spellings count as
    /// the same word.
    #[uniffi::constructor]
    pub fn new(pages: Vec<String>, language: String) -> Self {
        Self {
            game: Mutex::new(Game::new(pages, alike(&language))),
        }
    }

    pub fn step(&self, event: FfiGameEvent) -> Vec<FfiGameEffect> {
        whole(&self.game)
            .step(event.into())
            .into_iter()
            .map(FfiGameEffect::from)
            .collect()
    }

    pub fn view(&self) -> FfiGameView {
        let view = whole(&self.game).view();
        FfiGameView {
            scene: scene(view.scene),
            page: view.page as u32,
            of: view.of as u32,
            guests: guests(view.guests),
            is_noisy: view.is_noisy,
            inked: view.inked as u32,
            hint: view.hint.map(hint),
            wind: view.wind,
            lines: view.lines.into_iter().map(line).collect(),
        }
    }

    pub fn outcome(&self) -> FfiGameOutcome {
        let outcome = whole(&self.game).outcome();
        FfiGameOutcome {
            understood: outcome.understood as u32,
            words: outcome.words as u32,
            unwritten: outcome.unwritten as u32,
            beaten: guests(outcome.beaten),
        }
    }
}

/// A stretch of noise for the loudspeaker, and how loud its last 50 ms are, in dB.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiNoise {
    pub samples: Vec<f32>,
    pub played: f64,
}

/// Everybody who makes noise, mixed. Wraps [`Crowd`].
///
/// It hands out memory, so it is asked ahead of time from a thread of its own,
/// never from the loudspeaker's.
#[derive(uniffi::Object)]
pub struct FfiCrowd {
    rate: u32,
    crowd: Mutex<Crowd>,
}

#[uniffi::export]
impl FfiCrowd {
    /// `rate` is what the loudspeaker takes, for example 48 000.
    #[uniffi::constructor]
    pub fn new(rate: u32) -> Self {
        Self {
            rate,
            crowd: Mutex::new(Crowd::new(rate)),
        }
    }

    /// Give a guest their loop, mono. Before that they are silent. It takes a
    /// while, and the noise goes on meanwhile.
    pub fn lend(&self, guest: FfiGuest, sound: Vec<f32>, rate: u32) {
        let sound = if rate == self.rate {
            sound
        } else {
            crowd::resample_loop(&sound, rate, self.rate)
        };
        whole(&self.crowd).lend(guest.into(), sound, self.rate);
    }

    /// Exactly these make noise. The game's effect says so.
    pub fn guests(&self, shares: Vec<FfiGuestShare>, seconds: f64) {
        let shares: Vec<_> = shares
            .into_iter()
            .map(|one| (one.guest.into(), one.share))
            .collect();
        whole(&self.crowd).guests(&shares, seconds);
    }

    /// The loudness of all together, 0...1.
    pub fn volume(&self, volume: f64, seconds: f64) {
        whole(&self.crowd).volume(volume, seconds);
    }

    /// The next `count` samples, mono.
    pub fn next(&self, count: u32) -> FfiNoise {
        let mut samples = vec![0.0; count as usize];
        let mut crowd = whole(&self.crowd);
        crowd.fill(&mut samples);
        FfiNoise {
            samples,
            played: crowd.played(),
        }
    }

    /// How loud a guest is by themselves now, 0...1. Only drawn.
    pub fn loud(&self, guest: FfiGuest) -> f32 {
        whole(&self.crowd).loud(guest.into())
    }
}

/// A story to read aloud.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiStory {
    pub id: String,
    pub title: String,
    pub pages: Vec<String>,
}

/// The stories of a language, "en" or "ru", in their order. Of another language none.
#[uniffi::export]
pub fn game_stories(language: String) -> Vec<FfiStory> {
    let stories = match language.as_str() {
        "en" => ramble_game::STORIES_EN,
        "ru" => ramble_game::STORIES_RU,
        _ => return Vec::new(),
    };
    let text = |value: &Value| value.as_str().unwrap_or_default().to_owned();
    list(&json(stories))
        .iter()
        .map(|story| FfiStory {
            id: text(&story["id"]),
            title: text(&story["title"]),
            pages: list(&story["pages"]).iter().map(text).collect(),
        })
        .collect()
}

/// Everything the game says in a language, "en" or "ru", by its key.
#[uniffi::export]
pub fn game_words(language: String) -> HashMap<String, String> {
    let words = json(ramble_game::WORDS);
    let Some(words) = words[&language].as_object() else {
        return HashMap::new();
    };
    words
        .iter()
        .filter_map(|(key, text)| Some((key.clone(), text.as_str()?.to_owned())))
        .collect()
}

fn alike(language: &str) -> Vec<(String, String)> {
    list(&json(ramble_game::ALIKE)[language])
        .iter()
        .filter_map(|pair| Some((pair[0].as_str()?.to_owned(), pair[1].as_str()?.to_owned())))
        .collect()
}

/// The texts are the crate's own, and a test reads all of them.
fn json(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or_default()
}

fn list(value: &Value) -> &[Value] {
    value.as_array().map(Vec::as_slice).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_languages_have_their_stories_and_say_the_same_things() {
        for language in ["en", "ru"] {
            let stories = game_stories(language.into());
            assert_eq!(stories.len(), 6);
            for story in &stories {
                assert!(!story.id.is_empty() && !story.title.is_empty());
                assert_eq!(story.pages.len(), 12);
                assert!(story.pages.iter().all(|page| !page.is_empty()));
            }
            assert!(alike(language).len() > 10);
        }
        let keys = |language: &str| {
            let mut keys: Vec<_> = game_words(language.into()).into_keys().collect();
            keys.sort();
            keys
        };
        assert!(keys("en").len() > 40);
        assert_eq!(keys("en"), keys("ru"));
        assert!(game_stories("he".into()).is_empty() && game_words("he".into()).is_empty());
    }

    #[test]
    fn every_hint_and_guest_has_its_words() {
        for language in ["en", "ru"] {
            let words = game_words(language.into());
            for guest in Guest::ALL {
                assert!(words.contains_key(&hint(Hint::LostTo(guest))));
                assert!(words.contains_key(&format!("comes.{}", guest.name())));
                assert!(words.contains_key(&format!("missing.{}", guest.name())));
                assert_eq!(Guest::from(FfiGuest::from(guest)), guest);
            }
            for one in [
                Hint::Louder,
                Hint::Nudge,
                Hint::NudgeLoud,
                Hint::Silent,
                Hint::TooClose,
                Hint::HeardLittle,
            ] {
                assert!(words.contains_key(&hint(one)));
            }
        }
    }

    /// A reader without a voice of their own: loud while a page is open, and
    /// quiet between two of them. The recognizer hears every word.
    #[test]
    fn a_story_is_read_to_its_end_across_the_boundary() {
        let story = game_stories("en".into()).remove(0);
        let game = FfiGame::new(story.pages.clone(), "en".into());
        let crowd = FfiCrowd::new(48_000);
        // As loud as the real loops: -17 dB.
        let loop_ = [0.141f32, -0.141].repeat(12_000);
        for guest in Guest::ALL {
            crowd.lend(guest.into(), loop_.clone(), 24_000);
        }
        let (mut noise, mut spoken, mut kept) = (-120.0f64, 0usize, Vec::new());
        for _ in 0..20 * 60 * 10 {
            let view = game.view();
            if view.scene == FfiGameScene::Over {
                break;
            }
            // It reads until the page is ink, then it is silent.
            let words = story.pages[(view.page as usize).min(11)].split(' ').count();
            let reads = view.scene == FfiGameScene::Page && (view.inked as usize) + 1 < words;
            spoken += usize::from(reads);
            // The loudspeaker arrives 20 dB quieter than it plays, in a room of -60 dB.
            let level = if reads {
                -20.0
            } else {
                (noise - 20.0).max(-60.0)
            };
            let mut effects = game.step(FfiGameEvent::Frame {
                level,
                clipped: 0.0,
                played: noise,
            });
            while let Some(effect) = effects.pop() {
                match effect {
                    FfiGameEffect::Guests { shares, seconds } => crowd.guests(shares, seconds),
                    FfiGameEffect::Volume { volume, seconds } => crowd.volume(volume, seconds),
                    FfiGameEffect::Keep { page } => {
                        kept.push(page);
                        effects.extend(game.step(FfiGameEvent::Written {
                            page,
                            words: Some(story.pages[page as usize].clone()),
                        }));
                    }
                    FfiGameEffect::Begin { .. } | FfiGameEffect::Drop { .. } => {}
                }
            }
            let block = crowd.next(2_400);
            assert_eq!(block.samples.len(), 2_400);
            noise = block.played;
        }
        assert!(spoken > 0);
        assert_eq!(game.view().scene, FfiGameScene::Over);
        assert_eq!(kept, (0..12).collect::<Vec<u32>>());
        let outcome = game.outcome();
        assert_eq!(outcome.understood, outcome.words);
        assert_eq!(outcome.unwritten, 0);
        assert_eq!(outcome.beaten, guests(Guest::ALL.to_vec()));
    }
}
