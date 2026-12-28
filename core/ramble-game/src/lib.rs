//! Reed aloud: a story of twelve pages is read aloud, and after every second
//! page somebody noisier joins in.
//!
//! No files, no microphone, no loudspeaker and no clock. Sound arrives as
//! numbers, one [`Event::Frame`] for every [`FRAME`] of it, and that is also
//! the only time there is. What has to be done leaves as [`Effect`]s, and what
//! is on the page is a [`View`].

pub mod crowd;
mod deck_json;
pub mod game;
pub mod loud;
pub mod mark;
pub mod rules;
pub mod two_languages;
pub mod understood;
pub mod voicing;
pub mod whisper_round;

pub use game::{Effect, Event, Game};
pub use loud::FRAME;
pub use mark::{Delivery, LanguageSwitch, RoundKind, TakeMark};
pub use rules::{Guest, Verdict};
pub use two_languages::{
    available_language_pair, two_language_sets, TwoEffect, TwoEvent, TwoHint, TwoLanguagePage,
    TwoLanguageSet, TwoLanguagesGame, TwoLine, TwoOutcome, TwoScene, TwoView, TWO_LANGUAGE_DECKS,
};
pub use voicing::{
    classify_frame, classify_utterance, is_whisper, FrameVoicing, UtteranceVoicing, VoiceState,
};
pub use whisper_round::{
    whisper_sets, WhisperEffect, WhisperEvent, WhisperGame, WhisperHint, WhisperLine,
    WhisperOutcome, WhisperPage, WhisperScene, WhisperSet, WhisperVerdict, WhisperView,
    WHISPER_DECKS,
};

/// The stories, as JSON: `[{ id, title, pages: [12], end }]`.
pub const STORIES_EN: &str = include_str!("../texts/stories-en.json");
pub const STORIES_RU: &str = include_str!("../texts/stories-ru.json");
/// The Whisper round decks (2 sets of 6 pages = 12 pages per language).
pub const WHISPER_EN: &str = include_str!("../texts/whisper-en.json");
pub const WHISPER_RU: &str = include_str!("../texts/whisper-ru.json");
/// The Two Languages round decks (2 sets of 6 pages = 12 pages per starting language).
pub const TWO_EN_RU: &str = include_str!("../texts/two-en-ru.json");
pub const TWO_RU_EN: &str = include_str!("../texts/two-ru-en.json");
/// Spellings of a word that count as the same, as JSON: `{ en: [[one, other]], ru }`.
pub const ALIKE: &str = include_str!("../texts/alike.json");
/// Everything the game says, as JSON: `{ en: { key: text }, ru: { ... } }`.
pub const WORDS: &str = include_str!("../texts/words.json");

/// One page that was read.
#[derive(Debug, Clone, PartialEq)]
pub struct Line {
    pub verdict: Verdict,
    /// How tall its reed stands, 0...1. At first by loudness, and once the page
    /// is written the part of its words that Ramble understood.
    pub height: f64,
    /// Who made noise while it was read.
    pub guests: Vec<Guest>,
    /// `None` until Ramble has written the page.
    pub understood: Option<Vec<bool>>,
}

/// What is on the page now. The same view may come many times.
#[derive(Debug, Clone, PartialEq)]
pub struct View {
    pub scene: Scene,
    /// The page that is read now or comes next, from 0, and how many there are.
    pub page: usize,
    pub of: usize,
    /// Who has come so far, in their order, and whether they make noise now.
    pub guests: Vec<Guest>,
    pub is_noisy: bool,
    /// So many words of the page are ink.
    pub inked: usize,
    pub hint: Option<Hint>,
    /// How far the voice stands over the noise now, 0...1: the wind.
    pub wind: f64,
    pub lines: Vec<Line>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Scene {
    /// Before the first page: how quiet it is here.
    Room,
    /// Somebody joins in. `beaten` is who was out-read before: a line is said
    /// about them. `Quiet` stands for the two pages without noise.
    Comes {
        guest: Guest,
        beaten: Option<Beaten>,
    },
    /// Nothing of the guests arrives: the sound is off, or in headphones.
    Missing { guest: Guest },
    /// The page is open and waits for the voice.
    Page,
    /// The page was read. Its line is the last of `lines`.
    Done { verdict: Verdict },
    /// The microphone is closed until `Resume`.
    Paused,
    /// The story is read.
    Over,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Beaten {
    Quiet,
    Guest(Guest),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Hint {
    Louder,
    Nudge,
    NudgeLoud,
    Silent,
    TooClose,
    HeardLittle,
    LostTo(Guest),
}

/// How the story went.
#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    /// Words that Ramble understood, of the words on all pages it has written.
    pub understood: usize,
    pub words: usize,
    /// Pages that Ramble has not written, because it could not: 0 as a rule.
    pub unwritten: usize,
    pub beaten: Vec<Guest>,
}
