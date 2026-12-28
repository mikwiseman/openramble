//! Reed aloud on the Mac: the story, the noise and the texts of `ramble-game`.
//!
//! The Mac owns the microphone, the loudspeaker and the recognizer. It tells
//! [`FfiGame`] what they gave, does what comes back, and draws the view.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, PoisonError};

use ramble_game::crowd::{self, Crowd};
use ramble_game::{
    available_language_pair, classify_frame, classify_utterance, is_whisper, two_language_sets,
    whisper_sets, Beaten, Delivery, Effect, Event, FrameVoicing, Game, Guest, Hint, LanguageSwitch,
    Line, RoundKind, Scene, TakeMark, TwoEffect, TwoEvent, TwoHint, TwoLanguagePage,
    TwoLanguageSet, TwoLanguagesGame, TwoLine, TwoOutcome, TwoScene, TwoView, UtteranceVoicing,
    Verdict, VoiceState, WhisperEffect, WhisperEvent, WhisperGame, WhisperHint, WhisperLine,
    WhisperOutcome, WhisperPage, WhisperScene, WhisperSet, WhisperVerdict, WhisperView,
};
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

// MARK: - Voicing, Whisper round, Two Languages round, and Take Marks

/// Which round of the voice game is running. Mirrors [`RoundKind`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiRoundKind {
    Noise,
    Whisper,
    TwoLanguages,
}

impl From<RoundKind> for FfiRoundKind {
    fn from(kind: RoundKind) -> Self {
        match kind {
            RoundKind::Noise => FfiRoundKind::Noise,
            RoundKind::Whisper => FfiRoundKind::Whisper,
            RoundKind::TwoLanguages => FfiRoundKind::TwoLanguages,
        }
    }
}

/// How a page was read. Mirrors [`Delivery`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum FfiDelivery {
    Spoken,
    Whispered,
}

impl From<Delivery> for FfiDelivery {
    fn from(delivery: Delivery) -> Self {
        match delivery {
            Delivery::Spoken => FfiDelivery::Spoken,
            Delivery::Whispered => FfiDelivery::Whispered,
        }
    }
}

/// Acoustic voicing classification of a frame or utterance. Mirrors [`VoiceState`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiVoiceState {
    Silent,
    Whispered,
    Voiced,
}

impl From<VoiceState> for FfiVoiceState {
    fn from(state: VoiceState) -> Self {
        match state {
            VoiceState::Silent => FfiVoiceState::Silent,
            VoiceState::Whispered => FfiVoiceState::Whispered,
            VoiceState::Voiced => FfiVoiceState::Voiced,
        }
    }
}

/// Voicing measurement of one frame. Mirrors [`FrameVoicing`].
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiFrameVoicing {
    pub state: FfiVoiceState,
    pub voicing: f64,
    pub level_db: f64,
    pub pitch_hz: Option<f64>,
}

impl From<FrameVoicing> for FfiFrameVoicing {
    fn from(v: FrameVoicing) -> Self {
        Self {
            state: v.state.into(),
            voicing: v.voicing,
            level_db: v.level_db,
            pitch_hz: v.pitch_hz,
        }
    }
}

/// Voicing summary across an utterance. Mirrors [`UtteranceVoicing`].
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiUtteranceVoicing {
    pub state: FfiVoiceState,
    pub voiced_ratio: f64,
    pub active_frames: u32,
    pub voiced_frames: u32,
    pub max_voiced_run: u32,
    pub mean_voicing: f64,
}

impl From<UtteranceVoicing> for FfiUtteranceVoicing {
    fn from(u: UtteranceVoicing) -> Self {
        Self {
            state: u.state.into(),
            voiced_ratio: u.voiced_ratio,
            active_frames: u.active_frames as u32,
            voiced_frames: u.voiced_frames as u32,
            max_voiced_run: u.max_voiced_run as u32,
            mean_voicing: u.mean_voicing,
        }
    }
}

/// Pure voicing classifier on one frame of mono audio.
#[uniffi::export]
pub fn game_classify_frame(samples: Vec<f32>, sample_rate: u32) -> FfiFrameVoicing {
    classify_frame(&samples, sample_rate).into()
}

/// Pure voicing classifier across a whole utterance of mono audio.
#[uniffi::export]
pub fn game_classify_utterance(samples: Vec<f32>, sample_rate: u32) -> FfiUtteranceVoicing {
    classify_utterance(&samples, sample_rate).into()
}

/// True when `samples` contains active speech that stayed whispered.
#[uniffi::export]
pub fn game_is_whisper(samples: Vec<f32>, sample_rate: u32) -> bool {
    is_whisper(&samples, sample_rate)
}

/// Where the language changes within a bilingual page. Mirrors [`LanguageSwitch`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLanguageSwitch {
    pub word_index: u32,
    pub byte_offset: u32,
    pub char_offset: u32,
    pub from: String,
    pub to: String,
}

impl From<LanguageSwitch> for FfiLanguageSwitch {
    fn from(sw: LanguageSwitch) -> Self {
        Self {
            word_index: sw.word_index as u32,
            byte_offset: sw.byte_offset as u32,
            char_offset: sw.char_offset as u32,
            from: sw.from,
            to: sw.to,
        }
    }
}

impl From<FfiLanguageSwitch> for LanguageSwitch {
    fn from(sw: FfiLanguageSwitch) -> Self {
        Self {
            word_index: sw.word_index as usize,
            byte_offset: sw.byte_offset as usize,
            char_offset: sw.char_offset as usize,
            from: sw.from,
            to: sw.to,
        }
    }
}

/// Pure take metadata attached to kept audio in memory (spoken/whispered & switches).
/// Nothing is written to disk or sent over the network.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTakeMark {
    pub round: FfiRoundKind,
    pub page_id: String,
    pub pair_id: Option<String>,
    pub delivery: FfiDelivery,
    pub languages: Vec<String>,
    pub switches: Vec<FfiLanguageSwitch>,
    pub voicing_ratio: Option<f64>,
    pub file_stem: String,
    pub metadata_json: String,
}

impl From<TakeMark> for FfiTakeMark {
    fn from(mark: TakeMark) -> Self {
        let file_stem = mark.file_stem();
        let metadata_json = mark.to_json();
        Self {
            round: mark.round.into(),
            page_id: mark.page_id,
            pair_id: mark.pair_id,
            delivery: mark.delivery.into(),
            languages: mark.languages,
            switches: mark.switches.into_iter().map(Into::into).collect(),
            voicing_ratio: mark.voicing_ratio,
            file_stem,
            metadata_json,
        }
    }
}

// --- Whisper Round FFI ---

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiWhisperPage {
    pub id: String,
    pub text: String,
}

impl From<WhisperPage> for FfiWhisperPage {
    fn from(page: WhisperPage) -> Self {
        Self {
            id: page.id,
            text: page.text,
        }
    }
}

impl From<FfiWhisperPage> for WhisperPage {
    fn from(page: FfiWhisperPage) -> Self {
        Self {
            id: page.id,
            text: page.text,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiWhisperSet {
    pub id: String,
    pub title: String,
    pub language: String,
    pub pages: Vec<FfiWhisperPage>,
}

impl From<WhisperSet> for FfiWhisperSet {
    fn from(set: WhisperSet) -> Self {
        Self {
            id: set.id,
            title: set.title,
            language: set.language,
            pages: set.pages.into_iter().map(Into::into).collect(),
        }
    }
}

/// The 6-page Whisper sets for `language` (2 sets = 12 pages in English and Russian).
#[uniffi::export]
pub fn game_whisper_sets(language: String) -> Vec<FfiWhisperSet> {
    whisper_sets(&language)
        .into_iter()
        .map(Into::into)
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWhisperVerdict {
    Spoken,
    Slept,
    Woke,
}

impl From<WhisperVerdict> for FfiWhisperVerdict {
    fn from(v: WhisperVerdict) -> Self {
        match v {
            WhisperVerdict::Spoken => FfiWhisperVerdict::Spoken,
            WhisperVerdict::Slept => FfiWhisperVerdict::Slept,
            WhisperVerdict::Woke => FfiWhisperVerdict::Woke,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWhisperScene {
    Room,
    Page,
    Done { verdict: FfiWhisperVerdict },
    Paused,
    Over,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiWhisperLine {
    pub page: u32,
    pub delivery: FfiDelivery,
    pub verdict: FfiWhisperVerdict,
    pub height: f64,
    pub voicing_ratio: f64,
    pub understood: Option<Vec<bool>>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiWhisperView {
    pub scene: FfiWhisperScene,
    pub take: u32,
    pub of: u32,
    pub page: u32,
    pub page_count: u32,
    pub delivery: FfiDelivery,
    pub reeds_asleep: bool,
    pub inked: u32,
    pub hint: Option<String>,
    pub wind: f64,
    pub lines: Vec<FfiWhisperLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiWhisperOutcome {
    pub slept: u32,
    pub total_pages: u32,
    pub spoken_done: u32,
    pub whispered_done: u32,
    pub whisper_words_caught: u32,
    pub spoken_understood: u32,
    pub spoken_words: u32,
    pub unwritten: u32,
}

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiWhisperEvent {
    Frame {
        level: f64,
        clipped: f64,
        voicing: f64,
        is_voiced: bool,
    },
    AudioFrame {
        samples: Vec<f32>,
        sample_rate: u32,
    },
    Written {
        take: u32,
        words: Option<String>,
    },
    Again,
    Next,
    Halt,
    Resume,
}

impl From<FfiWhisperEvent> for WhisperEvent {
    fn from(ev: FfiWhisperEvent) -> Self {
        match ev {
            FfiWhisperEvent::Frame {
                level,
                clipped,
                voicing,
                is_voiced,
            } => WhisperEvent::Frame {
                level,
                clipped,
                voicing,
                is_voiced,
            },
            FfiWhisperEvent::AudioFrame {
                samples,
                sample_rate,
            } => WhisperEvent::AudioFrame {
                samples,
                sample_rate,
            },
            FfiWhisperEvent::Written { take, words } => WhisperEvent::Written {
                take: take as usize,
                words,
            },
            FfiWhisperEvent::Again => WhisperEvent::Again,
            FfiWhisperEvent::Next => WhisperEvent::Next,
            FfiWhisperEvent::Halt => WhisperEvent::Halt,
            FfiWhisperEvent::Resume => WhisperEvent::Resume,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiWhisperEffect {
    Begin { take: u32, mark: FfiTakeMark },
    Keep { take: u32, mark: FfiTakeMark },
    Drop { take: u32 },
}

impl From<WhisperEffect> for FfiWhisperEffect {
    fn from(eff: WhisperEffect) -> Self {
        match eff {
            WhisperEffect::Begin { take, mark } => FfiWhisperEffect::Begin {
                take: take as u32,
                mark: mark.into(),
            },
            WhisperEffect::Keep { take, mark } => FfiWhisperEffect::Keep {
                take: take as u32,
                mark: mark.into(),
            },
            WhisperEffect::Drop { take } => FfiWhisperEffect::Drop { take: take as u32 },
        }
    }
}

fn whisper_hint(hint: WhisperHint) -> String {
    match hint {
        WhisperHint::Nudge => "nudge".into(),
        WhisperHint::NudgeWhisper => "whisperHint.nudge".into(),
        WhisperHint::Silent => "silent".into(),
        WhisperHint::TooClose => "tooClose".into(),
        WhisperHint::HeardLittle => "heardLittle".into(),
        WhisperHint::Woke => "whisperHint.woke".into(),
    }
}

fn whisper_view(view: WhisperView) -> FfiWhisperView {
    let scene = match view.scene {
        WhisperScene::Room => FfiWhisperScene::Room,
        WhisperScene::Page => FfiWhisperScene::Page,
        WhisperScene::Done { verdict } => FfiWhisperScene::Done {
            verdict: verdict.into(),
        },
        WhisperScene::Paused => FfiWhisperScene::Paused,
        WhisperScene::Over => FfiWhisperScene::Over,
    };
    FfiWhisperView {
        scene,
        take: view.take as u32,
        of: view.of as u32,
        page: view.page as u32,
        page_count: view.page_count as u32,
        delivery: view.delivery.into(),
        reeds_asleep: view.reeds_asleep,
        inked: view.inked as u32,
        hint: view.hint.map(whisper_hint),
        wind: view.wind,
        lines: view
            .lines
            .into_iter()
            .map(|l: WhisperLine| FfiWhisperLine {
                page: l.page as u32,
                delivery: l.delivery.into(),
                verdict: l.verdict.into(),
                height: l.height,
                voicing_ratio: l.voicing_ratio,
                understood: l.understood,
            })
            .collect(),
    }
}

/// One Whisper round session. Wraps [`WhisperGame`].
#[derive(uniffi::Object)]
pub struct FfiWhisperGame {
    game: Mutex<WhisperGame>,
}

#[uniffi::export]
impl FfiWhisperGame {
    #[uniffi::constructor]
    pub fn new(pages: Vec<FfiWhisperPage>, language: String) -> Self {
        let pages = pages.into_iter().map(Into::into).collect();
        let pairs = alike(&language);
        Self {
            game: Mutex::new(WhisperGame::new(pages, language, pairs)),
        }
    }

    pub fn step(&self, event: FfiWhisperEvent) -> Vec<FfiWhisperEffect> {
        whole(&self.game)
            .step(event.into())
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn view(&self) -> FfiWhisperView {
        whisper_view(whole(&self.game).view())
    }

    pub fn outcome(&self) -> FfiWhisperOutcome {
        let o: WhisperOutcome = whole(&self.game).outcome();
        FfiWhisperOutcome {
            slept: o.slept as u32,
            total_pages: o.total_pages as u32,
            spoken_done: o.spoken_done as u32,
            whispered_done: o.whispered_done as u32,
            whisper_words_caught: o.whisper_words_caught as u32,
            spoken_understood: o.spoken_understood as u32,
            spoken_words: o.spoken_words as u32,
            unwritten: o.unwritten as u32,
        }
    }
}

// --- Two Languages Round FFI ---

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLanguagePair {
    pub from: String,
    pub to: String,
}

/// Returns the first supported `(from, to)` language pair when a person dictates
/// in at least two supported languages, or `None` otherwise.
#[uniffi::export]
pub fn game_two_language_pair(dictation_languages: Vec<String>) -> Option<FfiLanguagePair> {
    let refs: Vec<&str> = dictation_languages.iter().map(String::as_str).collect();
    available_language_pair(&refs).map(|(from, to)| FfiLanguagePair {
        from: from.to_owned(),
        to: to.to_owned(),
    })
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiTwoLanguagePage {
    pub id: String,
    pub text: String,
    pub from: String,
    pub to: String,
    pub switches: Vec<FfiLanguageSwitch>,
}

impl From<TwoLanguagePage> for FfiTwoLanguagePage {
    fn from(p: TwoLanguagePage) -> Self {
        Self {
            id: p.id,
            text: p.text,
            from: p.from,
            to: p.to,
            switches: p.switches.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<FfiTwoLanguagePage> for TwoLanguagePage {
    fn from(p: FfiTwoLanguagePage) -> Self {
        Self {
            id: p.id,
            text: p.text,
            from: p.from,
            to: p.to,
            switches: p.switches.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiTwoLanguageSet {
    pub id: String,
    pub title: String,
    pub from: String,
    pub to: String,
    pub pages: Vec<FfiTwoLanguagePage>,
}

impl From<TwoLanguageSet> for FfiTwoLanguageSet {
    fn from(s: TwoLanguageSet) -> Self {
        Self {
            id: s.id,
            title: s.title,
            from: s.from,
            to: s.to,
            pages: s.pages.into_iter().map(Into::into).collect(),
        }
    }
}

/// The 6-page Two Languages sets for `(from, to)` (2 sets = 12 pages per direction).
#[uniffi::export]
pub fn game_two_language_sets(from: String, to: String) -> Vec<FfiTwoLanguageSet> {
    two_language_sets(&from, &to)
        .into_iter()
        .map(Into::into)
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiTwoScene {
    Room,
    Page,
    Done { verdict: FfiVerdict },
    Paused,
    Over,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTwoLine {
    pub verdict: FfiVerdict,
    pub height: f64,
    pub switches: Vec<FfiLanguageSwitch>,
    pub understood: Option<Vec<bool>>,
    pub followed_switch: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTwoView {
    pub scene: FfiTwoScene,
    pub page: u32,
    pub of: u32,
    pub from: String,
    pub to: String,
    pub switch_word: Option<u32>,
    pub inked: u32,
    pub hint: Option<String>,
    pub wind: f64,
    pub lines: Vec<FfiTwoLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiTwoOutcome {
    pub pages_done: u32,
    pub total_pages: u32,
    pub understood: u32,
    pub words: u32,
    pub first_understood: u32,
    pub first_words: u32,
    pub second_understood: u32,
    pub second_words: u32,
    pub switches_followed: u32,
    pub unwritten: u32,
    pub from: String,
    pub to: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiTwoEvent {
    Frame { level: f64, clipped: f64 },
    Written { page: u32, words: Option<String> },
    Again,
    Next,
    Halt,
    Resume,
}

impl From<FfiTwoEvent> for TwoEvent {
    fn from(ev: FfiTwoEvent) -> Self {
        match ev {
            FfiTwoEvent::Frame { level, clipped } => TwoEvent::Frame { level, clipped },
            FfiTwoEvent::Written { page, words } => TwoEvent::Written {
                page: page as usize,
                words,
            },
            FfiTwoEvent::Again => TwoEvent::Again,
            FfiTwoEvent::Next => TwoEvent::Next,
            FfiTwoEvent::Halt => TwoEvent::Halt,
            FfiTwoEvent::Resume => TwoEvent::Resume,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum FfiTwoEffect {
    Begin { page: u32, mark: FfiTakeMark },
    Keep { page: u32, mark: FfiTakeMark },
    Drop { page: u32 },
}

impl From<TwoEffect> for FfiTwoEffect {
    fn from(eff: TwoEffect) -> Self {
        match eff {
            TwoEffect::Begin { page, mark } => FfiTwoEffect::Begin {
                page: page as u32,
                mark: mark.into(),
            },
            TwoEffect::Keep { page, mark } => FfiTwoEffect::Keep {
                page: page as u32,
                mark: mark.into(),
            },
            TwoEffect::Drop { page } => FfiTwoEffect::Drop { page: page as u32 },
        }
    }
}

fn two_hint(hint: TwoHint) -> String {
    match hint {
        TwoHint::Nudge => "nudge".into(),
        TwoHint::Silent => "silent".into(),
        TwoHint::TooClose => "tooClose".into(),
        TwoHint::HeardLittle => "heardLittle".into(),
    }
}

fn two_view(view: TwoView) -> FfiTwoView {
    let scene = match view.scene {
        TwoScene::Room => FfiTwoScene::Room,
        TwoScene::Page => FfiTwoScene::Page,
        TwoScene::Done { verdict } => FfiTwoScene::Done {
            verdict: verdict.into(),
        },
        TwoScene::Paused => FfiTwoScene::Paused,
        TwoScene::Over => FfiTwoScene::Over,
    };
    FfiTwoView {
        scene,
        page: view.page as u32,
        of: view.of as u32,
        from: view.from,
        to: view.to,
        switch_word: view.switch_word.map(|w| w as u32),
        inked: view.inked as u32,
        hint: view.hint.map(two_hint),
        wind: view.wind,
        lines: view
            .lines
            .into_iter()
            .map(|l: TwoLine| FfiTwoLine {
                verdict: l.verdict.into(),
                height: l.height,
                switches: l.switches.into_iter().map(Into::into).collect(),
                understood: l.understood,
                followed_switch: l.followed_switch,
            })
            .collect(),
    }
}

/// One Two Languages round session. Wraps [`TwoLanguagesGame`].
#[derive(uniffi::Object)]
pub struct FfiTwoLanguagesGame {
    game: Mutex<TwoLanguagesGame>,
}

#[uniffi::export]
impl FfiTwoLanguagesGame {
    #[uniffi::constructor]
    pub fn new(pages: Vec<FfiTwoLanguagePage>) -> Self {
        let mut pairs = Vec::new();
        if let Some(first) = pages.first() {
            pairs.extend(alike(&first.from));
            if first.to != first.from {
                pairs.extend(alike(&first.to));
            }
        }
        let pages = pages.into_iter().map(Into::into).collect();
        Self {
            game: Mutex::new(TwoLanguagesGame::new(pages, pairs)),
        }
    }

    pub fn step(&self, event: FfiTwoEvent) -> Vec<FfiTwoEffect> {
        whole(&self.game)
            .step(event.into())
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn view(&self) -> FfiTwoView {
        two_view(whole(&self.game).view())
    }

    pub fn outcome(&self) -> FfiTwoOutcome {
        let o: TwoOutcome = whole(&self.game).outcome();
        FfiTwoOutcome {
            pages_done: o.pages_done as u32,
            total_pages: o.total_pages as u32,
            understood: o.understood as u32,
            words: o.words as u32,
            first_understood: o.first_understood as u32,
            first_words: o.first_words as u32,
            second_understood: o.second_understood as u32,
            second_words: o.second_words as u32,
            switches_followed: o.switches_followed as u32,
            unwritten: o.unwritten as u32,
            from: o.from,
            to: o.to,
        }
    }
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

    #[test]
    fn whisper_and_two_languages_decks_and_hints_cross_the_boundary() {
        for language in ["en", "ru"] {
            let sets = game_whisper_sets(language.into());
            assert_eq!(sets.len(), 2);
            assert!(sets.iter().all(|s| s.pages.len() == 6));
            let words = game_words(language.into());
            for h in [
                WhisperHint::Nudge,
                WhisperHint::NudgeWhisper,
                WhisperHint::Silent,
                WhisperHint::TooClose,
                WhisperHint::HeardLittle,
                WhisperHint::Woke,
            ] {
                assert!(words.contains_key(&whisper_hint(h)));
            }
        }
        assert_eq!(game_two_language_pair(vec!["en".into()]), None);
        assert_eq!(
            game_two_language_pair(vec!["en-US".into(), "ru-RU".into()]),
            Some(FfiLanguagePair {
                from: "en".into(),
                to: "ru".into()
            })
        );
        for (from, to) in [("en", "ru"), ("ru", "en")] {
            let sets = game_two_language_sets(from.into(), to.into());
            assert_eq!(sets.len(), 2);
            assert!(sets.iter().all(|s| s.pages.len() == 6));
            for set in sets {
                for page in set.pages {
                    assert_eq!(page.switches.len(), 1);
                }
            }
        }
    }
}
