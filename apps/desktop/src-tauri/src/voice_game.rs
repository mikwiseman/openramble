//! Reed aloud on Windows and Linux: microphone loop, guest loudspeaker,
//! background page recognition, and the commands/events of `BETWEEN.md`.
//!
//! Sound stays in memory only until the game is left. Nothing goes to History,
//! statistics, the dictionary, names, the clipboard, or a log. So the sound of
//! every page belongs to its [`Run`], also while it waits to be written down:
//! who writes asks for it, and gets none once the game was left.

use crate::adapters::capture::{Capture, CaptureError, MAXIMUM_TAKE_SECONDS};
use crate::adapters::noise::{Noise, Speaker};
use crate::commands::action_error;
use crate::dictation::Dictation;
use crate::l10n::Line;
use ramble_game::{
    available_language_pair, two_language_sets, whisper_sets, Beaten, Effect, Event, Game, Guest,
    Hint, LanguageSwitch, Scene, TakeMark, TwoEffect, TwoEvent, TwoHint, TwoLanguagesGame,
    TwoScene, Verdict, View, WhisperEffect, WhisperEvent, WhisperGame, WhisperHint, WhisperScene,
    WhisperVerdict,
};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant, SystemTime};
use tauri::{Emitter, Manager};

/// How often the game loop drains the microphone and updates the page.
const TICK: Duration = Duration::from_millis(50);
/// A gap longer than this between two 50 ms ticks means the computer slept.
const SLEEP_GAP: Duration = Duration::from_secs(2);
/// Same allowance as the Mac. A headset gets twice as long for its first block.
const STREAM_STALL: Duration = Duration::from_millis(2500);
/// Sample amplitude counted as clipped at the end of the scale (matching `microphone.js`).
const CLIP_THRESHOLD: f32 = 0.999;

/// Parsed story from `core/ramble-game/texts/stories-*.json`.
#[derive(Debug, Clone, Deserialize)]
struct RawStory {
    id: String,
    title: String,
    pages: Vec<String>,
    end: Vec<String>,
}

/// Which round of the voice game is chosen or running.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum GameRound {
    #[default]
    Noise,
    Whisper,
    TwoLanguages,
}

/// Where the language changes inside a bilingual page.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LanguageSwitchPayload {
    pub word_index: usize,
    pub byte_offset: usize,
    pub char_offset: usize,
    pub from: String,
    pub to: String,
}

impl From<LanguageSwitch> for LanguageSwitchPayload {
    fn from(sw: LanguageSwitch) -> Self {
        Self {
            word_index: sw.word_index,
            byte_offset: sw.byte_offset,
            char_offset: sw.char_offset,
            from: sw.from,
            to: sw.to,
        }
    }
}

/// What `voice_game_story` returns to the page.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StoryPayload {
    pub round: GameRound,
    pub rounds: Vec<GameRound>,
    pub dictation_languages: Vec<String>,
    pub index: usize,
    pub count: usize,
    pub id: String,
    pub title: String,
    pub titles: Vec<String>,
    pub pages: Vec<String>,
    pub end: Vec<String>,
    pub words: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
}

/// What `voice_game_says` accepts.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Says {
    Again,
    Next,
    Alone,
    Halt,
    Resume,
}

/// What `voice_game_over_the_goose` returns once at the end.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OverTheGoose {
    pub with_voice: String,
    pub without: String,
}

/// One finished page or take inside a `voice-game` event.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LinePayload {
    pub verdict: &'static str,
    pub height: f64,
    pub guests: Vec<&'static str>,
    pub understood: Option<Vec<bool>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub delivery: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub voicing_ratio: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub switches: Option<Vec<LanguageSwitchPayload>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub followed_switch: Option<bool>,
}

/// Final summary inside a `voice-game` event when `scene == "over"`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutcomePayload {
    pub understood: usize,
    pub words: usize,
    pub unwritten: usize,
    pub writing: usize,
    pub beaten: Vec<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub slept: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total_pages: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spoken_done: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub whispered_done: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub whisper_words_caught: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spoken_understood: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spoken_words: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pages_done: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub first_understood: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub first_words: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub second_understood: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub second_words: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub switches_followed: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
}

/// The `voice-game` event payload sent to the main window.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GameEvent {
    pub round: GameRound,
    pub scene: &'static str,
    pub guest: Option<&'static str>,
    pub beaten: Option<&'static str>,
    pub verdict: Option<&'static str>,
    pub page: usize,
    pub of: usize,
    pub guests: Vec<&'static str>,
    pub is_noisy: bool,
    pub inked: usize,
    pub hint: Option<&'static str>,
    pub wind: f64,
    pub loud: BTreeMap<&'static str, f32>,
    pub lines: Vec<LinePayload>,
    pub outcome: Option<OutcomePayload>,
    pub problem: Option<Line>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub take: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page_count: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub delivery: Option<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reeds_asleep: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub switch_word: Option<usize>,
}

fn game_language(language: &str) -> &'static str {
    if language == "ru" {
        "ru"
    } else {
        "en"
    }
}

fn stories_in(language: &str) -> &'static [RawStory] {
    static EN: OnceLock<Vec<RawStory>> = OnceLock::new();
    static RU: OnceLock<Vec<RawStory>> = OnceLock::new();
    if game_language(language) == "ru" {
        RU.get_or_init(|| {
            serde_json::from_str(ramble_game::STORIES_RU).expect("stories-ru.json parses")
        })
    } else {
        EN.get_or_init(|| {
            serde_json::from_str(ramble_game::STORIES_EN).expect("stories-en.json parses")
        })
    }
}

fn words_in(language: &str) -> &'static BTreeMap<String, String> {
    static ALL: OnceLock<BTreeMap<String, BTreeMap<String, String>>> = OnceLock::new();
    let all =
        ALL.get_or_init(|| serde_json::from_str(ramble_game::WORDS).expect("words.json parses"));
    let lang = game_language(language);
    all.get(lang).unwrap_or_else(|| &all["en"])
}

/// Alternate spellings that count as the same word in `language`.
pub fn alike_for(language: &str) -> Vec<(String, String)> {
    static ALL: OnceLock<BTreeMap<String, Vec<[String; 2]>>> = OnceLock::new();
    let all =
        ALL.get_or_init(|| serde_json::from_str(ramble_game::ALIKE).expect("alike.json parses"));
    let lang = game_language(language);
    all.get(lang)
        .or_else(|| all.get("en"))
        .map(|pairs| pairs.iter().map(|[a, b]| (a.clone(), b.clone())).collect())
        .unwrap_or_default()
}

/// Rounds offered to a person in `language` with `dictation_languages`.
/// Two languages is offered only when both languages of a supported pair are
/// among the person's own languages.
pub fn available_rounds_for(language: &str, dictation_languages: &[String]) -> Vec<GameRound> {
    let mut rounds = vec![GameRound::Noise];
    if !whisper_sets(game_language(language)).is_empty() {
        rounds.push(GameRound::Whisper);
    }
    let refs: Vec<&str> = dictation_languages.iter().map(String::as_str).collect();
    if let Some((from, to)) = available_language_pair(&refs) {
        if !two_language_sets(from, to).is_empty() {
            rounds.push(GameRound::TwoLanguages);
        }
    }
    rounds
}

/// Build the payload for `voice_game_story` for the noise round.
pub fn story_for(language: &str, requested: Option<isize>, next_in_prefs: usize) -> StoryPayload {
    round_story_for(language, &[], GameRound::Noise, requested, next_in_prefs)
        .expect("noise stories are bundled")
}

/// Build the payload for `voice_game_story` for any round.
pub fn round_story_for(
    language: &str,
    dictation_languages: &[String],
    round: GameRound,
    requested: Option<isize>,
    next_in_prefs: usize,
) -> Result<StoryPayload, Line> {
    let rounds = available_rounds_for(language, dictation_languages);
    let words = words_in(language).clone();
    let dictation_languages = dictation_languages.to_vec();
    match round {
        GameRound::Noise => {
            let stories = stories_in(language);
            let count = stories.len();
            let index = if count == 0 {
                0
            } else {
                match requested {
                    Some(n) => n.rem_euclid(count as isize) as usize,
                    None => next_in_prefs % count,
                }
            };
            let picked = &stories[index];
            Ok(StoryPayload {
                round,
                rounds,
                dictation_languages,
                index,
                count,
                id: picked.id.clone(),
                title: picked.title.clone(),
                titles: stories.iter().map(|s| s.title.clone()).collect(),
                pages: picked.pages.clone(),
                end: picked.end.clone(),
                words,
                from: None,
                to: None,
            })
        }
        GameRound::Whisper => {
            let sets = whisper_sets(game_language(language));
            if sets.is_empty() {
                return Err(action_error("error.settings", &"no whisper pages"));
            }
            let count = sets.len();
            let index = requested.unwrap_or(0).rem_euclid(count as isize) as usize;
            let picked = &sets[index];
            Ok(StoryPayload {
                round,
                rounds,
                dictation_languages,
                index,
                count,
                id: picked.id.clone(),
                title: picked.title.clone(),
                titles: sets.iter().map(|s| s.title.clone()).collect(),
                pages: picked.pages.iter().map(|p| p.text.clone()).collect(),
                end: Vec::new(),
                words,
                from: None,
                to: None,
            })
        }
        GameRound::TwoLanguages => {
            let refs: Vec<&str> = dictation_languages.iter().map(String::as_str).collect();
            let Some((from, to)) = available_language_pair(&refs) else {
                return Err(action_error(
                    "error.settings",
                    &"two languages round needs two supported languages",
                ));
            };
            let sets = two_language_sets(from, to);
            if sets.is_empty() {
                return Err(action_error("error.settings", &"no two-language pages"));
            }
            let count = sets.len();
            let index = requested.unwrap_or(0).rem_euclid(count as isize) as usize;
            let picked = &sets[index];
            Ok(StoryPayload {
                round,
                rounds,
                dictation_languages,
                index,
                count,
                id: picked.id.clone(),
                title: picked.title.clone(),
                titles: sets.iter().map(|s| s.title.clone()).collect(),
                pages: picked.pages.iter().map(|p| p.text.clone()).collect(),
                end: Vec::new(),
                words,
                from: Some(picked.from.clone()),
                to: Some(picked.to.clone()),
            })
        }
    }
}

/// What the game asks of its microphone. Implemented by [`Capture`] for real
/// hardware and by a made-up microphone in tests.
pub trait GameMic: Send {
    fn sample_rate(&self) -> u32;
    fn device_uid(&self) -> Option<&str>;
    fn drain_samples(&self) -> Vec<f32>;
    fn is_lost(&self) -> bool;
    /// Optional asynchronous notification when the OS reports the mic vanished.
    fn watch_lost(&self, _on_lost: Box<dyn FnOnce() + Send>) {}
}

impl GameMic for Capture {
    fn sample_rate(&self) -> u32 {
        Capture::sample_rate(self)
    }

    fn device_uid(&self) -> Option<&str> {
        Capture::device_uid(self)
    }

    fn drain_samples(&self) -> Vec<f32> {
        Capture::drain_samples(self)
    }

    fn is_lost(&self) -> bool {
        Capture::is_lost(self)
    }

    fn watch_lost(&self, on_lost: Box<dyn FnOnce() + Send>) {
        Capture::when_lost(self, on_lost);
    }
}

/// The sound of a page, 16 kHz mono, or `None` once the game was left. Whoever
/// has to begin anew because of a dictation asks again, and keeps it meanwhile
/// for nobody.
pub type PageSound<'a> = &'a dyn Fn() -> Option<Arc<Vec<f32>>>;

/// Platform boundary for [`VoiceGame`], enabling full end-to-end tests without
/// audio hardware or a Tauri window.
pub trait GameBackend: Send + Sync {
    fn open_mic(&self) -> Result<Box<dyn GameMic>, Line>;
    fn open_speaker(&self, language: &str) -> Arc<dyn Speaker>;
    /// The recognizer's own words of a page, and the cleaned ones.
    fn write_page(
        &self,
        sound: PageSound<'_>,
        device_uid: Option<&str>,
    ) -> Result<(String, String), String>;
    fn write_without_voice(&self, sound: PageSound<'_>) -> Result<String, String>;
    /// A dictation or a recording has first use of the microphone.
    fn microphone_busy(&self) -> bool;
    fn advance_next_story(&self, next_index: usize);
    fn emit(&self, event: GameEvent);

    fn clock(&self) -> (Instant, SystemTime) {
        (Instant::now(), SystemTime::now())
    }

    fn tick_interval(&self) -> Duration {
        TICK
    }

    fn fade_grace(&self, fade_seconds: f64) -> Duration {
        Duration::from_secs_f64((fade_seconds + 0.05).max(0.0))
    }
}

/// Production backend backed by Tauri, [`Capture`], [`Noise`], and [`Dictation`].
pub struct DesktopGameBackend {
    app: tauri::AppHandle,
    dictation: Arc<Dictation>,
}

impl DesktopGameBackend {
    pub fn new(app: tauri::AppHandle, dictation: Arc<Dictation>) -> Self {
        Self { app, dictation }
    }
}

fn capture_error_line(error: CaptureError) -> Line {
    match error {
        CaptureError::PermissionDenied => Line::new("teach.micDenied"),
        CaptureError::NoDevice => Line::new("teach.micMissing"),
        other => action_error("error.voiceLock", &other),
    }
}

impl GameBackend for DesktopGameBackend {
    fn open_mic(&self) -> Result<Box<dyn GameMic>, Line> {
        Capture::start()
            .map(|cap| Box::new(cap) as Box<dyn GameMic>)
            .map_err(capture_error_line)
    }

    fn open_speaker(&self, language: &str) -> Arc<dyn Speaker> {
        Arc::new(Noise::open(language))
    }

    fn write_page(
        &self,
        sound: PageSound<'_>,
        device_uid: Option<&str>,
    ) -> Result<(String, String), String> {
        self.dictation
            .write_game_page(sound, device_uid)
            .map_err(|error| error.to_string())
    }

    fn write_without_voice(&self, sound: PageSound<'_>) -> Result<String, String> {
        self.dictation
            .write_without_voice(sound)
            .map_err(|error| error.to_string())
    }

    fn microphone_busy(&self) -> bool {
        self.dictation.is_being_said()
            || self
                .app
                .state::<crate::commands::LibraryRecorder>()
                .uses_microphone()
            || self
                .app
                .state::<Arc<crate::meetings::MeetingService>>()
                .is_recording()
    }

    fn advance_next_story(&self, next_index: usize) {
        let _ = self.dictation.preferences().update(|prefs| {
            prefs.next_game_story = next_index;
        });
    }

    fn emit(&self, event: GameEvent) {
        let _ = self.app.emit_to("main", "voice-game", event);
    }
}

/// The visit, and the page that has to be written down.
type WriteJob = (u64, usize);

/// A page or take on its way to its words.
struct Unwritten {
    /// At `sample_rate`: that of the microphone first, then the recognizer's.
    sound: Arc<Vec<f32>>,
    sample_rate: u32,
    device_uid: Option<String>,
    /// In-memory metadata for whisper / two-languages takes; never written to disk.
    mark: Option<TakeMark>,
}

struct GoosePage {
    page: usize,
    understood: usize,
    with_voice: String,
    samples_16k: Arc<Vec<f32>>,
}

enum RoundMachine {
    Noise {
        game: Box<Game>,
        speaker: Arc<dyn Speaker>,
        story_index: usize,
        story_count: usize,
        /// Kept goose pages (at most two), held in memory until `leave` or `over_the_goose`.
        goose_pages: Vec<GoosePage>,
        /// Cached answer to `voice_game_over_the_goose` for this run.
        over_the_goose: Option<Option<OverTheGoose>>,
    },
    Whisper {
        game: WhisperGame,
    },
    TwoLanguages {
        game: TwoLanguagesGame,
    },
}

impl RoundMachine {
    fn is_over(&self) -> bool {
        match self {
            RoundMachine::Noise { game, .. } => game.view().scene == Scene::Over,
            RoundMachine::Whisper { game } => game.view().scene == WhisperScene::Over,
            RoundMachine::TwoLanguages { game } => game.view().scene == TwoScene::Over,
        }
    }

    fn is_paused(&self) -> bool {
        match self {
            RoundMachine::Noise { game, .. } => game.view().scene == Scene::Paused,
            RoundMachine::Whisper { game } => game.view().scene == WhisperScene::Paused,
            RoundMachine::TwoLanguages { game } => game.view().scene == TwoScene::Paused,
        }
    }

    fn speaker(&self) -> Option<&Arc<dyn Speaker>> {
        match self {
            RoundMachine::Noise { speaker, .. } => Some(speaker),
            RoundMachine::Whisper { .. } | RoundMachine::TwoLanguages { .. } => None,
        }
    }
}

struct Run {
    visit: u64,
    machine: RoundMachine,
    mic: Option<Box<dyn GameMic>>,
    sample_rate: u32,
    device_uid: Option<String>,
    /// Samples waiting to complete the next 50 ms frame.
    pending_frame: Vec<f32>,
    /// The part of a sample the frames are behind: 50 ms need not be whole ones.
    behind: f64,
    /// Samples recorded for the currently open page/take (from `Begin` to `Keep`/`Drop`).
    recording: Option<(usize, Vec<f32>)>,
    /// How often a page or take was begun, also again.
    begun: usize,
    /// Pages or takes that wait to be written down, or are.
    writing: BTreeMap<usize, Unwritten>,
    /// In-memory marks of takes kept in this run (whisper pairs and language switches).
    /// Cleared on leaving or starting the next set. Nothing is written or sent.
    kept_marks: Vec<TakeMark>,
    /// Problem displayed in `Paused` (for example, a lost microphone).
    problem: Option<Line>,
    last_mono: Instant,
    last_wall: SystemTime,
    audio_deadline: Instant,
}

#[derive(Default)]
struct State {
    /// Bumped on every `start` and `leave`. In-flight recognition checks this
    /// and discards its result if the game was left or restarted.
    visit: u64,
    /// Bumped on every `start`, `leave`, `halt`, and `resume`. Stops stale
    /// ticker threads, lost-mic callbacks, and fade-out timers.
    generation: u64,
    /// The loudspeaker can still be opening outside the lock.
    starting: bool,
    run: Option<Run>,
}

/// Manages the active Reed aloud session, its 50 ms microphone thread, and its
/// sequential background page-writing thread.
pub struct VoiceGame {
    backend: Arc<dyn GameBackend>,
    /// Open and drop the microphone under the same lock as Halt. Otherwise
    /// the dictation key could see no microphone just as one was opening.
    /// Emit under it too, so no earlier frame can follow Paused or Over.
    inner: Mutex<State>,
    writer: Sender<WriteJob>,
    /// Held while the loudspeaker is closed after a halt, and while `resume`
    /// says that it is needed again: so none closes that was just opened.
    closing: Mutex<()>,
}

impl VoiceGame {
    pub fn new(backend: Arc<dyn GameBackend>) -> Arc<Self> {
        let (writer, jobs) = mpsc::channel::<WriteJob>();
        let game = Arc::new(VoiceGame {
            backend,
            inner: Mutex::new(State::default()),
            writer,
            closing: Mutex::new(()),
        });
        let weak = Arc::downgrade(&game);
        let _ = std::thread::Builder::new()
            .name("openramble-game-write".into())
            .spawn(move || {
                for (visit, page) in jobs {
                    let Some(this) = weak.upgrade() else {
                        return;
                    };
                    this.write_page(visit, page);
                }
            });
        game
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Start a noise story from the front or end page.
    pub fn start(self: &Arc<Self>, language: &str, story: isize) -> Result<(), Line> {
        self.start_round(language, &[], GameRound::Noise, story)
    }

    /// Start any round (`noise`, `whisper`, `twoLanguages`). Two languages only
    /// starts when both languages of a supported pair are among `dictation_languages`.
    pub fn start_round(
        self: &Arc<Self>,
        language: &str,
        dictation_languages: &[String],
        round: GameRound,
        story: isize,
    ) -> Result<(), Line> {
        enum Prepared {
            Noise {
                story_index: usize,
                story_count: usize,
                game: Game,
            },
            Whisper(WhisperGame),
            TwoLanguages(TwoLanguagesGame),
        }
        let prepared = match round {
            GameRound::Noise => {
                let stories = stories_in(language);
                let count = stories.len();
                let index = story.rem_euclid(count as isize) as usize;
                Prepared::Noise {
                    story_index: index,
                    story_count: count,
                    game: Game::new(stories[index].pages.clone(), alike_for(language)),
                }
            }
            GameRound::Whisper => {
                let sets = whisper_sets(game_language(language));
                if sets.is_empty() {
                    return Err(action_error("error.settings", &"no whisper pages"));
                }
                let index = story.rem_euclid(sets.len() as isize) as usize;
                let picked = sets.into_iter().nth(index).expect("index in bounds");
                let alike = alike_for(&picked.language);
                Prepared::Whisper(WhisperGame::new(picked.pages, picked.language, alike))
            }
            GameRound::TwoLanguages => {
                let refs: Vec<&str> = dictation_languages.iter().map(String::as_str).collect();
                let Some((from, to)) = available_language_pair(&refs) else {
                    return Err(action_error(
                        "error.settings",
                        &"two languages round needs two supported languages",
                    ));
                };
                let sets = two_language_sets(from, to);
                if sets.is_empty() {
                    return Err(action_error("error.settings", &"no two-language pages"));
                }
                let index = story.rem_euclid(sets.len() as isize) as usize;
                let picked = sets.into_iter().nth(index).expect("index in bounds");
                let mut alike = alike_for(&picked.from);
                if picked.to != picked.from {
                    alike.extend(alike_for(&picked.to));
                }
                Prepared::TwoLanguages(TwoLanguagesGame::new(picked.pages, alike))
            }
        };

        let (visit, generation, old_run) = {
            let mut state = self.state();
            // Like Begin on the Mac, a second click cannot discard an
            // unfinished round, even while opening a device or paused.
            if state.starting || state.run.as_ref().is_some_and(|run| !run.machine.is_over()) {
                return Ok(());
            }
            state.starting = true;
            state.visit += 1;
            state.generation += 1;
            (state.visit, state.generation, state.run.take())
        };
        drop(old_run);

        // Only the noise round plays guests through the loudspeaker. A slow
        // loudspeaker must not delay the dictation key.
        let speaker =
            matches!(prepared, Prepared::Noise { .. }).then(|| self.backend.open_speaker(language));
        let mut state = self.state();
        if state.visit != visit {
            return Ok(());
        }
        // The lock protects us through open_mic, including its error path.
        state.starting = false;
        let mic = if state.generation == generation && !self.backend.microphone_busy() {
            let mic = self.backend.open_mic()?;
            self.arm_mic_lost(mic.as_ref(), visit, generation);
            Some(mic)
        } else {
            None
        };
        let (last_mono, last_wall) = self.backend.clock();
        let machine = match prepared {
            Prepared::Noise {
                story_index,
                story_count,
                game,
            } => RoundMachine::Noise {
                game: Box::new(game),
                speaker: speaker.expect("speaker opened for noise round"),
                story_index,
                story_count,
                goose_pages: Vec::new(),
                over_the_goose: None,
            },
            Prepared::Whisper(game) => RoundMachine::Whisper { game },
            Prepared::TwoLanguages(game) => RoundMachine::TwoLanguages { game },
        };
        let mut run = Run {
            visit,
            machine,
            sample_rate: mic.as_ref().map_or(1, |mic| mic.sample_rate().max(1)),
            device_uid: mic
                .as_ref()
                .and_then(|mic| mic.device_uid())
                .map(str::to_owned),
            mic,
            pending_frame: Vec::new(),
            behind: 0.0,
            recording: None,
            begun: 0,
            writing: BTreeMap::new(),
            kept_marks: Vec::new(),
            problem: None,
            last_mono,
            last_wall,
            audio_deadline: last_mono + 2 * STREAM_STALL,
        };
        if run.mic.is_none() {
            self.step_halt(&mut run);
            if run.machine.speaker().is_some() {
                self.schedule_suspend(visit, state.generation, 0.0);
            }
        } else {
            self.spawn_ticker(visit, generation);
        }
        self.backend.emit(build_event(&run));
        state.run = Some(run);
        Ok(())
    }

    /// In-memory metadata marks for takes kept during the active run.
    /// Cleared on `leave`; never written to disk or sent over the network.
    pub fn kept_marks(&self) -> Vec<TakeMark> {
        self.state()
            .run
            .as_ref()
            .map(|run| run.kept_marks.clone())
            .unwrap_or_default()
    }

    /// Carry out a command from the page (`again`, `next`, `alone`, `halt`, `resume`).
    pub fn says(self: &Arc<Self>, what: Says) -> Result<(), Line> {
        match what {
            Says::Halt => {
                self.halt(None);
                return Ok(());
            }
            Says::Resume => return self.resume(),
            Says::Again | Says::Next | Says::Alone => {}
        }
        let mut state = self.state();
        let begun = state.run.as_ref().map(|run| run.begun);
        // First what was heard before the click. That can halt the game, or
        // begin another attempt than the one the click was meant for.
        if !self.hear(&mut state) {
            return Ok(());
        }
        if let Some(run) = state.run.as_mut().filter(|run| Some(run.begun) == begun) {
            // Next ends the page, with the sound that is not a whole frame yet.
            if let (Says::Next, Some((_, buf))) = (what, &mut run.recording) {
                buf.extend(&run.pending_frame);
                buf.truncate(run.sample_rate as usize * MAXIMUM_TAKE_SECONDS);
            }
            match what {
                Says::Again => self.step_again(run),
                Says::Next => self.step_next(run),
                Says::Alone => self.step_alone(run),
                Says::Halt | Says::Resume => unreachable!(),
            }
            self.backend.emit(build_event(run));
        }
        Ok(())
    }

    fn begin_take(run: &mut Run, index: usize) {
        run.recording = Some((index, Vec::new()));
        run.begun += 1;
    }

    fn drop_take(run: &mut Run) {
        run.recording = None;
    }

    fn keep_take(&self, run: &mut Run, index: usize, mark: Option<TakeMark>) {
        let Some((open, samples)) = run.recording.take() else {
            return;
        };
        debug_assert_eq!(open, index);
        // Only Keep carries the final voicing measurement. A dropped or
        // interrupted attempt must never leave a provisional mark behind.
        debug_assert_eq!(
            mark.is_none(),
            matches!(run.machine, RoundMachine::Noise { .. })
        );
        if let Some(mark) = &mark {
            run.kept_marks.push(mark.clone());
        }
        run.writing.insert(
            index,
            Unwritten {
                sound: Arc::new(samples),
                sample_rate: run.sample_rate,
                device_uid: run.device_uid.clone(),
                mark,
            },
        );
        if self.writer.send((run.visit, index)).is_err() {
            run.writing.remove(&index);
            match &mut run.machine {
                RoundMachine::Noise { game, .. } => {
                    game.step(Event::Written {
                        page: index,
                        words: None,
                    });
                }
                RoundMachine::Whisper { game } => {
                    game.step(WhisperEvent::Written {
                        take: index,
                        words: None,
                    });
                }
                RoundMachine::TwoLanguages { game } => {
                    game.step(TwoEvent::Written {
                        page: index,
                        words: None,
                    });
                }
            }
        }
    }

    /// The rules own the fades and decide when a page is kept. Only its
    /// number goes to the writer, so leaving discards all the waiting sound.
    fn apply_noise(&self, run: &mut Run, effects: Vec<Effect>) {
        for effect in effects {
            match effect {
                Effect::Guests { shares, seconds } => {
                    if let Some(speaker) = run.machine.speaker() {
                        speaker.guests(&shares, seconds);
                    }
                }
                Effect::Volume { volume, seconds } => {
                    if let Some(speaker) = run.machine.speaker() {
                        speaker.volume(volume, seconds);
                    }
                }
                Effect::Begin { page } => Self::begin_take(run, page),
                Effect::Drop { .. } => Self::drop_take(run),
                Effect::Keep { page } => self.keep_take(run, page, None),
            }
        }
    }

    fn apply_whisper(&self, run: &mut Run, effects: Vec<WhisperEffect>) {
        for effect in effects {
            match effect {
                WhisperEffect::Begin { take, .. } => Self::begin_take(run, take),
                WhisperEffect::Drop { .. } => Self::drop_take(run),
                WhisperEffect::Keep { take, mark } => self.keep_take(run, take, Some(mark)),
            }
        }
    }

    fn apply_two(&self, run: &mut Run, effects: Vec<TwoEffect>) {
        for effect in effects {
            match effect {
                TwoEffect::Begin { page, .. } => Self::begin_take(run, page),
                TwoEffect::Drop { .. } => Self::drop_take(run),
                TwoEffect::Keep { page, mark } => self.keep_take(run, page, Some(mark)),
            }
        }
    }

    fn step_again(&self, run: &mut Run) {
        match &mut run.machine {
            RoundMachine::Noise { game, .. } => {
                let effects = game.step(Event::Again);
                self.apply_noise(run, effects);
            }
            RoundMachine::Whisper { game } => {
                let effects = game.step(WhisperEvent::Again);
                self.apply_whisper(run, effects);
            }
            RoundMachine::TwoLanguages { game } => {
                let effects = game.step(TwoEvent::Again);
                self.apply_two(run, effects);
            }
        }
    }

    fn step_next(&self, run: &mut Run) {
        match &mut run.machine {
            RoundMachine::Noise { game, .. } => {
                let effects = game.step(Event::Next);
                self.apply_noise(run, effects);
            }
            RoundMachine::Whisper { game } => {
                let effects = game.step(WhisperEvent::Next);
                self.apply_whisper(run, effects);
            }
            RoundMachine::TwoLanguages { game } => {
                let effects = game.step(TwoEvent::Next);
                self.apply_two(run, effects);
            }
        }
    }

    fn step_alone(&self, run: &mut Run) {
        if let RoundMachine::Noise { game, .. } = &mut run.machine {
            let effects = game.step(Event::Alone);
            self.apply_noise(run, effects);
        }
    }

    fn step_halt(&self, run: &mut Run) {
        match &mut run.machine {
            RoundMachine::Noise { game, .. } => {
                let effects = game.step(Event::Halt);
                self.apply_noise(run, effects);
            }
            RoundMachine::Whisper { game } => {
                let effects = game.step(WhisperEvent::Halt);
                self.apply_whisper(run, effects);
            }
            RoundMachine::TwoLanguages { game } => {
                let effects = game.step(TwoEvent::Halt);
                self.apply_two(run, effects);
            }
        }
    }

    fn step_resume(&self, run: &mut Run) {
        match &mut run.machine {
            RoundMachine::Noise { game, .. } => {
                let effects = game.step(Event::Resume);
                self.apply_noise(run, effects);
            }
            RoundMachine::Whisper { game } => {
                let effects = game.step(WhisperEvent::Resume);
                self.apply_whisper(run, effects);
            }
            RoundMachine::TwoLanguages { game } => {
                let effects = game.step(TwoEvent::Resume);
                self.apply_two(run, effects);
            }
        }
    }

    fn step_frame(&self, run: &mut Run, chunk: &[f32]) {
        match &mut run.machine {
            RoundMachine::Noise { game, speaker, .. } => {
                let (level, clipped) = frame_stats(chunk);
                let played = speaker.played();
                let effects = game.step(Event::Frame {
                    level,
                    clipped,
                    played,
                });
                self.apply_noise(run, effects);
            }
            RoundMachine::Whisper { game } => {
                let effects = game.step(WhisperEvent::AudioFrame {
                    samples: chunk.to_vec(),
                    sample_rate: run.sample_rate,
                });
                self.apply_whisper(run, effects);
            }
            RoundMachine::TwoLanguages { game } => {
                let (level, clipped) = frame_stats(chunk);
                let effects = game.step(TwoEvent::Frame { level, clipped });
                self.apply_two(run, effects);
            }
        }
    }

    /// Halt before another job opens the microphone. A second halt can
    /// arrive from the page when it sees the new recording too.
    pub fn halt(self: &Arc<Self>, problem: Option<Line>) {
        self.halt_locked(&mut self.state(), problem);
    }

    fn halt_locked(self: &Arc<Self>, state: &mut State, problem: Option<Line>) {
        state.generation += 1;
        let Some(run) = state.run.as_mut() else {
            return;
        };
        let has_speaker = run.machine.speaker().is_some();
        if run.machine.is_paused() {
            // Already paused; still schedule speaker suspend if any.
        } else if run.machine.is_over() {
            // A dictation can also interrupt the longer closing fade.
            if let Some(speaker) = run.machine.speaker() {
                speaker.volume(0.0, 0.3);
            }
        } else {
            self.step_halt(run);
            run.pending_frame.clear();
            run.mic = None;
            run.problem = problem;
            self.backend.emit(build_event(run));
        }
        if has_speaker {
            self.schedule_suspend(run.visit, state.generation, 0.3);
        }
    }

    fn resume(self: &Arc<Self>) -> Result<(), Line> {
        let _closing = self.closing();
        let (visit, generation, speaker) = {
            let state = self.state();
            let Some(run) = state.run.as_ref() else {
                return Ok(());
            };
            if !run.machine.is_paused() || self.backend.microphone_busy() {
                return Ok(());
            }
            (
                state.visit,
                state.generation,
                run.machine.speaker().cloned(),
            )
        };
        if let Some(speaker) = &speaker {
            speaker.wake();
        }
        let mut state = self.state();
        // Another halt while waking the speakers takes precedence.
        if state.visit != visit || state.generation != generation {
            return Ok(());
        }
        if self.backend.microphone_busy() {
            if speaker.is_some() {
                self.schedule_suspend(visit, generation, 0.0);
            }
            return Ok(());
        }
        let mic = match self.backend.open_mic() {
            Ok(mic) => mic,
            Err(problem) => {
                if speaker.is_some() {
                    self.schedule_suspend(visit, generation, 0.0);
                }
                return Err(problem);
            }
        };
        state.generation += 1;
        let generation = state.generation;
        self.arm_mic_lost(mic.as_ref(), visit, generation);
        let run = state.run.as_mut().expect("same visit");
        run.sample_rate = mic.sample_rate().max(1);
        run.device_uid = mic.device_uid().map(str::to_owned);
        run.mic = Some(mic);
        run.problem = None;
        (run.last_mono, run.last_wall) = self.backend.clock();
        run.audio_deadline = run.last_mono + 2 * STREAM_STALL;
        run.behind = 0.0;
        self.step_resume(run);
        if self.show_progress(run, generation) {
            self.spawn_ticker(visit, generation);
        }
        Ok(())
    }

    /// Close the microphone in step with the dictation key. Close the
    /// loudspeaker outside the lock, once nobody can find this visit.
    pub fn leave(&self) {
        let mut state = self.state();
        state.visit += 1;
        state.generation += 1;
        state.starting = false;
        let mut old = state.run.take();
        if let Some(run) = &mut old {
            run.mic = None;
        }
        drop(state);
        drop(old);
    }

    /// Once at the end of a noise story: the goose page with the most understood
    /// words, as cleaned text with the person's voice and without it.
    pub fn over_the_goose(&self) -> Option<OverTheGoose> {
        let (visit, page, with_voice) = {
            let mut state = self.state();
            let visit = state.visit;
            let run = state.run.as_mut()?;
            if !run.writing.is_empty() {
                return None;
            }
            let RoundMachine::Noise {
                game,
                goose_pages,
                over_the_goose,
                ..
            } = &mut run.machine
            else {
                return None;
            };
            if game.view().scene != Scene::Over {
                return None;
            }
            if let Some(cached) = over_the_goose {
                return cached.clone();
            }
            let best = goose_pages
                .iter()
                .filter(|page| !page.with_voice.trim().is_empty())
                .max_by(|a, b| {
                    a.understood
                        .cmp(&b.understood)
                        .then_with(|| b.page.cmp(&a.page))
                });
            let Some(best) = best else {
                *over_the_goose = Some(None);
                goose_pages.clear();
                return None;
            };
            (visit, best.page, best.with_voice.clone())
        };

        let sound = || {
            let state = self.state();
            let run = state.run.as_ref().filter(|run| run.visit == visit)?;
            let RoundMachine::Noise { goose_pages, .. } = &run.machine else {
                return None;
            };
            let best = goose_pages.iter().find(|one| one.page == page)?;
            Some(Arc::clone(&best.samples_16k))
        };
        let without = self.backend.write_without_voice(&sound).ok()?;
        let result = OverTheGoose {
            with_voice,
            without,
        };

        let mut state = self.state();
        if state.visit != visit {
            return None;
        }
        if let Some(run) = state.run.as_mut() {
            if let RoundMachine::Noise {
                goose_pages,
                over_the_goose,
                ..
            } = &mut run.machine
            {
                *over_the_goose = Some(Some(result.clone()));
                goose_pages.clear();
            }
        }
        Some(result)
    }

    fn arm_mic_lost(self: &Arc<Self>, mic: &dyn GameMic, visit: u64, generation: u64) {
        let weak = Arc::downgrade(self);
        mic.watch_lost(Box::new(move || {
            if let Some(this) = weak.upgrade() {
                let mut state = this.state();
                if state.visit == visit && state.generation == generation {
                    this.halt_locked(&mut state, Some(Line::new("teach.micMissing")));
                }
            }
        }));
    }

    fn spawn_ticker(self: &Arc<Self>, visit: u64, generation: u64) {
        let weak = Arc::downgrade(self);
        let _ = std::thread::Builder::new()
            .name("openramble-voice-game".into())
            .spawn(move || loop {
                let Some(this) = weak.upgrade() else {
                    return;
                };
                let interval = this.backend.tick_interval();
                drop(this);
                std::thread::sleep(interval);
                let Some(this) = weak.upgrade() else {
                    return;
                };
                if !this.tick(visit, generation) {
                    return;
                }
            });
    }

    /// Run one 50 ms tick for `(visit, generation)`. Returns `false` when the
    /// ticker thread should stop.
    fn tick(self: &Arc<Self>, visit: u64, generation: u64) -> bool {
        let mut state = self.state();
        state.visit == visit && state.generation == generation && self.hear(&mut state)
    }

    /// Take in the sound that has come. Returns `false` when the game no longer
    /// listens: it is over, or was just halted.
    fn hear(self: &Arc<Self>, state: &mut State) -> bool {
        let generation = state.generation;
        let Some(run) = state.run.as_mut() else {
            return false;
        };
        let Some(mic) = run.mic.as_ref() else {
            return false;
        };
        let (now, wall) = self.backend.clock();
        let slept = now.saturating_duration_since(run.last_mono) > SLEEP_GAP
            || wall
                .duration_since(run.last_wall)
                .unwrap_or_else(|e| e.duration())
                > SLEEP_GAP;
        if slept || mic.is_lost() {
            let problem = (!slept).then(|| Line::new("teach.micMissing"));
            self.halt_locked(state, problem);
            return false;
        }
        (run.last_mono, run.last_wall) = (now, wall);

        let samples = mic.drain_samples();
        if !samples.is_empty() {
            run.audio_deadline = now + STREAM_STALL;
        } else if now >= run.audio_deadline {
            self.halt_locked(state, Some(Line::new("teach.micMissing")));
            return false;
        }
        let mut pending = std::mem::take(&mut run.pending_frame);
        pending.extend(samples);
        let frame = f64::from(run.sample_rate) * ramble_game::FRAME;
        let max_page_samples = run.sample_rate as usize * MAXIMUM_TAKE_SECONDS;
        let mut offset = 0;
        while offset + (run.behind + frame) as usize <= pending.len() {
            let frame_samples = (run.behind + frame) as usize;
            run.behind = (run.behind + frame).fract();
            let end = offset + frame_samples;
            let chunk = &pending[offset..end];
            if let Some((_, buf)) = &mut run.recording {
                let room = max_page_samples.saturating_sub(buf.len());
                buf.extend_from_slice(&chunk[..chunk.len().min(room)]);
            }
            offset = end;
            self.step_frame(run, chunk);
            if run.machine.is_over() {
                break;
            }
        }
        pending.drain(..offset);
        run.pending_frame = pending;
        self.show_progress(run, generation)
    }

    /// Only Frame and Resume can finish a round. Stop the ticker even
    /// when the writer still owes the page a final count.
    fn show_progress(self: &Arc<Self>, run: &mut Run, generation: u64) -> bool {
        let over = run.machine.is_over();
        if over {
            run.mic = None;
            run.pending_frame.clear();
            if let RoundMachine::Noise {
                story_index,
                story_count,
                ..
            } = &run.machine
            {
                let next_story = (*story_index + 1) % *story_count;
                self.schedule_suspend(run.visit, generation, 1.2);
                self.backend.advance_next_story(next_story);
            }
        }
        self.backend.emit(build_event(run));
        !over
    }

    /// One page of the visit that still waits for its words.
    fn unwritten<T>(
        &self,
        visit: u64,
        page: usize,
        look: impl FnOnce(&mut Unwritten) -> T,
    ) -> Option<T> {
        let mut state = self.state();
        let run = state.run.as_mut().filter(|run| run.visit == visit)?;
        run.writing.get_mut(&page).map(look)
    }

    /// Write one page down. After the game was left its words belong to nobody.
    fn write_page(&self, visit: u64, page: usize) {
        let Some((heard, rate, device_uid)) = self.unwritten(visit, page, |one| {
            (
                Arc::clone(&one.sound),
                one.sample_rate,
                one.device_uid.clone(),
            )
        }) else {
            return;
        };
        let resampled = if heard.is_empty() {
            Ok(Vec::new())
        } else {
            ramble_audio::resample(&heard, rate).map_err(|_| ())
        };
        drop(heard);
        let written = resampled.and_then(|samples_16k| {
            let kept = self.unwritten(visit, page, |one| {
                one.sound = Arc::new(samples_16k);
                one.sample_rate = ramble_audio::ENGINE_SAMPLE_RATE;
            });
            kept.ok_or(())?;
            let sound = || self.unwritten(visit, page, |one| Arc::clone(&one.sound));
            self.backend
                .write_page(&sound, device_uid.as_deref())
                .map_err(|_| ())
        });

        {
            let mut state = self.state();
            let Some(run) = state.run.as_mut().filter(|run| run.visit == visit) else {
                return;
            };
            let Some(Unwritten { sound, .. }) = run.writing.remove(&page) else {
                return;
            };
            let (words, cleaned) = written.map_or((None, String::new()), |(words, cleaned)| {
                (Some(words), cleaned)
            });
            match &mut run.machine {
                RoundMachine::Noise {
                    game, goose_pages, ..
                } => {
                    let _ = game.step(Event::Written { page, words });
                    let view = game.view();
                    if let Some(line) = view.lines.get(page) {
                        if line.guests.contains(&Guest::Goose) && !cleaned.trim().is_empty() {
                            let understood = line.understood.as_deref().unwrap_or_default();
                            goose_pages.push(GoosePage {
                                page,
                                understood: understood.iter().filter(|&&ok| ok).count(),
                                with_voice: cleaned,
                                samples_16k: sound,
                            });
                        }
                    }
                }
                RoundMachine::Whisper { game } => {
                    let _ = game.step(WhisperEvent::Written { take: page, words });
                }
                RoundMachine::TwoLanguages { game } => {
                    let _ = game.step(TwoEvent::Written { page, words });
                }
            }
            self.backend.emit(build_event(run));
        }
    }

    fn closing(&self) -> MutexGuard<'_, ()> {
        self.closing
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn schedule_suspend(self: &Arc<Self>, visit: u64, generation: u64, fade_seconds: f64) {
        let wait = self.backend.fade_grace(fade_seconds);
        let weak = Arc::downgrade(self);
        let _ = std::thread::Builder::new()
            .name("openramble-game-fade".into())
            .spawn(move || {
                if !wait.is_zero() {
                    std::thread::sleep(wait);
                }
                let Some(this) = weak.upgrade() else {
                    return;
                };
                let _closing = this.closing();
                let speaker = {
                    let state = this.state();
                    if state.visit != visit || state.generation != generation {
                        return;
                    }
                    state
                        .run
                        .as_ref()
                        .and_then(|run| run.machine.speaker().cloned())
                };
                if let Some(speaker) = speaker {
                    speaker.suspend();
                }
            });
    }
}

/// Loudness in dB and clipped-sample fraction for one 50 ms frame.
pub fn frame_stats(samples: &[f32]) -> (f64, f64) {
    if samples.is_empty() {
        return (-120.0, 0.0);
    }
    let mut sum_sq = 0.0_f64;
    let mut clipped = 0usize;
    for &sample in samples {
        let s = f64::from(sample);
        sum_sq += s * s;
        if sample.abs() >= CLIP_THRESHOLD {
            clipped += 1;
        }
    }
    let level = ramble_game::loud::decibels(sum_sq / samples.len() as f64);
    let clip_part = clipped as f64 / samples.len() as f64;
    (level, clip_part)
}

fn hint_key(hint: Hint) -> &'static str {
    match hint {
        Hint::Louder => "louder",
        Hint::Nudge => "nudge",
        Hint::NudgeLoud => "nudgeLoud",
        Hint::Silent => "silent",
        Hint::TooClose => "tooClose",
        Hint::HeardLittle => "heardLittle",
        Hint::LostTo(Guest::Radio) => "lost.radio",
        Hint::LostTo(Guest::Cafe) => "lost.cafe",
        Hint::LostTo(Guest::Neighbours) => "lost.neighbours",
        Hint::LostTo(Guest::Band) => "lost.band",
        Hint::LostTo(Guest::Goose) => "lost.goose",
    }
}

fn whisper_hint_key(hint: WhisperHint) -> &'static str {
    match hint {
        WhisperHint::Nudge => "nudge",
        WhisperHint::NudgeWhisper => "whisperHint.nudge",
        WhisperHint::Silent => "silent",
        WhisperHint::TooClose => "tooClose",
        WhisperHint::HeardLittle => "heardLittle",
        WhisperHint::Woke => "whisperHint.woke",
    }
}

fn two_hint_key(hint: TwoHint) -> &'static str {
    match hint {
        TwoHint::Nudge => "nudge",
        TwoHint::Silent => "silent",
        TwoHint::TooClose => "tooClose",
        TwoHint::HeardLittle => "heardLittle",
    }
}

fn verdict_name(verdict: Verdict) -> &'static str {
    match verdict {
        Verdict::Through => "through",
        Verdict::Lost => "lost",
    }
}

fn whisper_verdict_name(verdict: WhisperVerdict) -> &'static str {
    match verdict {
        WhisperVerdict::Spoken => "spoken",
        WhisperVerdict::Slept => "slept",
        WhisperVerdict::Woke => "woke",
    }
}

fn beaten_name(beaten: Beaten) -> &'static str {
    match beaten {
        Beaten::Quiet => "quiet",
        Beaten::Guest(guest) => guest.name(),
    }
}

fn build_event(run: &Run) -> GameEvent {
    match &run.machine {
        RoundMachine::Noise { game, speaker, .. } => {
            let view: View = game.view();
            let (scene, guest, beaten, verdict) = match view.scene {
                Scene::Room => ("room", None, None, None),
                Scene::Comes { guest, beaten } => {
                    ("comes", Some(guest.name()), beaten.map(beaten_name), None)
                }
                Scene::Missing { guest } => ("missing", Some(guest.name()), None, None),
                Scene::Page => ("page", None, None, None),
                Scene::Done { verdict } => ("done", None, None, Some(verdict_name(verdict))),
                Scene::Paused => ("paused", None, None, None),
                Scene::Over => ("over", None, None, None),
            };
            let mut loud = BTreeMap::new();
            if view.is_noisy {
                for &g in &view.guests {
                    loud.insert(g.name(), speaker.loud(g));
                }
            }
            let lines = view
                .lines
                .into_iter()
                .map(|line| LinePayload {
                    verdict: verdict_name(line.verdict),
                    height: line.height,
                    guests: line.guests.into_iter().map(Guest::name).collect(),
                    understood: line.understood,
                    page: None,
                    delivery: None,
                    voicing_ratio: None,
                    switches: None,
                    followed_switch: None,
                })
                .collect();
            let outcome = if view.scene == Scene::Over {
                let raw = game.outcome();
                let writing = run.writing.len();
                let unwritten = raw.unwritten.saturating_sub(writing);
                Some(OutcomePayload {
                    understood: raw.understood,
                    words: raw.words,
                    unwritten,
                    writing,
                    beaten: raw.beaten.into_iter().map(Guest::name).collect(),
                    slept: None,
                    total_pages: None,
                    spoken_done: None,
                    whispered_done: None,
                    whisper_words_caught: None,
                    spoken_understood: None,
                    spoken_words: None,
                    pages_done: None,
                    first_understood: None,
                    first_words: None,
                    second_understood: None,
                    second_words: None,
                    switches_followed: None,
                    from: None,
                    to: None,
                })
            } else {
                None
            };
            let problem = if view.scene == Scene::Paused {
                run.problem.clone()
            } else {
                None
            };
            GameEvent {
                round: GameRound::Noise,
                scene,
                guest,
                beaten,
                verdict,
                page: view.page,
                of: view.of,
                guests: view.guests.into_iter().map(Guest::name).collect(),
                is_noisy: view.is_noisy,
                inked: view.inked,
                hint: view.hint.map(hint_key),
                wind: view.wind,
                loud,
                lines,
                outcome,
                problem,
                take: None,
                page_count: None,
                delivery: None,
                reeds_asleep: None,
                from: None,
                to: None,
                switch_word: None,
            }
        }
        RoundMachine::Whisper { game } => {
            let view = game.view();
            let (scene, verdict) = match view.scene {
                WhisperScene::Room => ("room", None),
                WhisperScene::Page => ("page", None),
                WhisperScene::Done { verdict } => ("done", Some(whisper_verdict_name(verdict))),
                WhisperScene::Paused => ("paused", None),
                WhisperScene::Over => ("over", None),
            };
            let lines = view
                .lines
                .into_iter()
                .map(|line| LinePayload {
                    verdict: whisper_verdict_name(line.verdict),
                    height: line.height,
                    guests: Vec::new(),
                    understood: line.understood,
                    page: Some(line.page),
                    delivery: Some(line.delivery.name()),
                    voicing_ratio: Some(line.voicing_ratio),
                    switches: None,
                    followed_switch: None,
                })
                .collect();
            let outcome = if view.scene == WhisperScene::Over {
                let raw = game.outcome();
                let writing = run.writing.len();
                let spoken_writing = run
                    .writing
                    .values()
                    .filter_map(|take| take.mark.as_ref())
                    .filter(|mark| mark.delivery == ramble_game::Delivery::Spoken)
                    .count();
                let unwritten = raw.unwritten.saturating_sub(spoken_writing);
                Some(OutcomePayload {
                    understood: raw.spoken_understood,
                    words: raw.spoken_words,
                    unwritten,
                    writing,
                    beaten: Vec::new(),
                    slept: Some(raw.slept),
                    total_pages: Some(raw.total_pages),
                    spoken_done: Some(raw.spoken_done),
                    whispered_done: Some(raw.whispered_done),
                    whisper_words_caught: Some(raw.whisper_words_caught),
                    spoken_understood: Some(raw.spoken_understood),
                    spoken_words: Some(raw.spoken_words),
                    pages_done: None,
                    first_understood: None,
                    first_words: None,
                    second_understood: None,
                    second_words: None,
                    switches_followed: None,
                    from: None,
                    to: None,
                })
            } else {
                None
            };
            let problem = if view.scene == WhisperScene::Paused {
                run.problem.clone()
            } else {
                None
            };
            GameEvent {
                round: GameRound::Whisper,
                scene,
                guest: None,
                beaten: None,
                verdict,
                page: view.page,
                of: view.of,
                guests: Vec::new(),
                is_noisy: false,
                inked: view.inked,
                hint: view.hint.map(whisper_hint_key),
                wind: view.wind,
                loud: BTreeMap::new(),
                lines,
                outcome,
                problem,
                take: Some(view.take),
                page_count: Some(view.page_count),
                delivery: Some(view.delivery.name()),
                reeds_asleep: Some(view.reeds_asleep),
                from: None,
                to: None,
                switch_word: None,
            }
        }
        RoundMachine::TwoLanguages { game } => {
            let view = game.view();
            let (scene, verdict) = match view.scene {
                TwoScene::Room => ("room", None),
                TwoScene::Page => ("page", None),
                TwoScene::Done { verdict } => ("done", Some(verdict_name(verdict))),
                TwoScene::Paused => ("paused", None),
                TwoScene::Over => ("over", None),
            };
            let lines = view
                .lines
                .into_iter()
                .map(|line| LinePayload {
                    verdict: verdict_name(line.verdict),
                    height: line.height,
                    guests: Vec::new(),
                    understood: line.understood,
                    page: None,
                    delivery: None,
                    voicing_ratio: None,
                    switches: Some(line.switches.into_iter().map(Into::into).collect()),
                    followed_switch: line.followed_switch,
                })
                .collect();
            let outcome = if view.scene == TwoScene::Over {
                let raw = game.outcome();
                let writing = run.writing.len();
                let unwritten = raw.unwritten.saturating_sub(writing);
                Some(OutcomePayload {
                    understood: raw.understood,
                    words: raw.words,
                    unwritten,
                    writing,
                    beaten: Vec::new(),
                    slept: None,
                    total_pages: Some(raw.total_pages),
                    spoken_done: None,
                    whispered_done: None,
                    whisper_words_caught: None,
                    spoken_understood: None,
                    spoken_words: None,
                    pages_done: Some(raw.pages_done),
                    first_understood: Some(raw.first_understood),
                    first_words: Some(raw.first_words),
                    second_understood: Some(raw.second_understood),
                    second_words: Some(raw.second_words),
                    switches_followed: Some(raw.switches_followed),
                    from: Some(raw.from),
                    to: Some(raw.to),
                })
            } else {
                None
            };
            let problem = if view.scene == TwoScene::Paused {
                run.problem.clone()
            } else {
                None
            };
            GameEvent {
                round: GameRound::TwoLanguages,
                scene,
                guest: None,
                beaten: None,
                verdict,
                page: view.page,
                of: view.of,
                guests: Vec::new(),
                is_noisy: false,
                inked: view.inked,
                hint: view.hint.map(two_hint_key),
                wind: view.wind,
                loud: BTreeMap::new(),
                lines,
                outcome,
                problem,
                take: None,
                page_count: None,
                delivery: None,
                reeds_asleep: None,
                from: Some(view.from),
                to: Some(view.to),
                switch_word: view.switch_word,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dictation::{Delivery, StandIn};
    use ramble_game::crowd::Crowd;
    use std::f64::consts::TAU;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::Condvar;

    const TEST_RATE: u32 = 16_000;
    const FRAME_SAMPLES: usize = (TEST_RATE as usize) / 20; // 800 samples = 50 ms

    /// Made-up loudspeaker backed by a real [`Crowd`] whose 50 ms frames are
    /// rendered on demand and acoustically coupled into the made-up microphone.
    struct FakeSpeaker {
        crowd: Mutex<Crowd>,
        suspended: AtomicBool,
        volume_calls: Mutex<Vec<(f64, f64)>>,
    }

    impl FakeSpeaker {
        fn new(rate: u32) -> Arc<Self> {
            let mut crowd = Crowd::new(rate);
            // Give all 5 guests distinct orthogonal sine loops at -17 dB RMS.
            let freqs = [173.0, 257.0, 389.0, 541.0, 727.0];
            let amp = 10.0_f64.powf(-17.0 / 20.0) * 2.0_f64.sqrt();
            for (guest, freq) in Guest::ALL.into_iter().zip(freqs) {
                let samples: Vec<f32> = (0..rate as usize)
                    .map(|i| (amp * (TAU * freq * i as f64 / f64::from(rate)).sin()) as f32)
                    .collect();
                crowd.lend(guest, samples, rate);
            }
            Arc::new(Self {
                crowd: Mutex::new(crowd),
                suspended: AtomicBool::new(false),
                volume_calls: Mutex::new(Vec::new()),
            })
        }

        fn render_frame(&self, len: usize) -> Vec<f32> {
            let mut out = vec![0.0_f32; len];
            if !self.suspended.load(Ordering::Relaxed) {
                self.crowd.lock().unwrap().fill(&mut out);
            }
            out
        }
    }

    impl Speaker for FakeSpeaker {
        fn guests(&self, shares: &[(Guest, f64)], seconds: f64) {
            self.crowd.lock().unwrap().guests(shares, seconds);
        }

        fn volume(&self, volume: f64, seconds: f64) {
            self.volume_calls.lock().unwrap().push((volume, seconds));
            self.crowd.lock().unwrap().volume(volume, seconds);
        }

        fn played(&self) -> f64 {
            if self.suspended.load(Ordering::Relaxed) {
                -120.0
            } else {
                self.crowd.lock().unwrap().played()
            }
        }

        fn loud(&self, guest: Guest) -> f32 {
            if self.suspended.load(Ordering::Relaxed) {
                0.0
            } else {
                self.crowd.lock().unwrap().loud(guest)
            }
        }

        fn suspend(&self) {
            self.suspended.store(true, Ordering::SeqCst);
        }

        fn wake(&self) {
            self.suspended.store(false, Ordering::SeqCst);
        }
    }

    /// Shared handle for controlling a made-up microphone from the test thread.
    struct FakeMicControl {
        rate: u32,
        buffer: Mutex<Vec<f32>>,
        lost: AtomicBool,
        closed: AtomicBool,
        on_lost: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    }

    impl FakeMicControl {
        fn new(rate: u32) -> Arc<Self> {
            Arc::new(Self {
                rate,
                buffer: Mutex::new(Vec::new()),
                lost: AtomicBool::new(false),
                closed: AtomicBool::new(false),
                on_lost: Mutex::new(None),
            })
        }

        fn push(&self, samples: &[f32]) {
            self.buffer.lock().unwrap().extend_from_slice(samples);
        }

        fn lose(&self) {
            self.lost.store(true, Ordering::SeqCst);
            if let Some(cb) = self.on_lost.lock().unwrap().take() {
                cb();
            }
        }

        fn is_closed(&self) -> bool {
            self.closed.load(Ordering::SeqCst)
        }
    }

    struct FakeMic {
        control: Arc<FakeMicControl>,
        device_uid: Option<String>,
    }

    impl GameMic for FakeMic {
        fn sample_rate(&self) -> u32 {
            self.control.rate
        }

        fn device_uid(&self) -> Option<&str> {
            self.device_uid.as_deref()
        }

        fn drain_samples(&self) -> Vec<f32> {
            std::mem::take(&mut *self.control.buffer.lock().unwrap())
        }

        fn is_lost(&self) -> bool {
            self.control.lost.load(Ordering::SeqCst)
        }

        fn watch_lost(&self, on_lost: Box<dyn FnOnce() + Send>) {
            *self.control.on_lost.lock().unwrap() = Some(on_lost);
        }
    }

    impl Drop for FakeMic {
        fn drop(&mut self) {
            self.control.closed.store(true, Ordering::SeqCst);
        }
    }

    type WriteFn =
        Box<dyn Fn(&[f32], Option<&str>) -> Result<(String, String), String> + Send + Sync>;
    type WithoutFn = Box<dyn Fn(&[f32]) -> Result<String, String> + Send + Sync>;

    struct TestBackend {
        /// Of the microphone.
        rate: u32,
        mics: Mutex<Vec<Arc<FakeMicControl>>>,
        speaker: Arc<FakeSpeaker>,
        speaker_opens: AtomicUsize,
        events: Mutex<Vec<GameEvent>>,
        events_cv: Condvar,
        write_fn: WriteFn,
        without_fn: WithoutFn,
        dictation: Option<Arc<Dictation>>,
        advanced_to: Mutex<Vec<usize>>,
        clock_offset: Mutex<Duration>,
        fail_open_mic: Mutex<Option<Line>>,
        /// Runs while the microphone opens.
        while_opening: Mutex<Option<Box<dyn FnOnce() + Send>>>,
        while_opening_speaker: Mutex<Option<Box<dyn FnOnce() + Send>>>,
        is_dictating: AtomicBool,
        tick: Duration,
    }

    impl TestBackend {
        fn new(write_fn: WriteFn, without_fn: WithoutFn) -> Arc<Self> {
            Arc::new(Self {
                rate: TEST_RATE,
                mics: Mutex::new(Vec::new()),
                speaker: FakeSpeaker::new(TEST_RATE),
                speaker_opens: AtomicUsize::new(0),
                events: Mutex::new(Vec::new()),
                events_cv: Condvar::new(),
                write_fn,
                without_fn,
                dictation: None,
                advanced_to: Mutex::new(Vec::new()),
                clock_offset: Mutex::new(Duration::ZERO),
                fail_open_mic: Mutex::new(None),
                while_opening: Mutex::new(None),
                while_opening_speaker: Mutex::new(None),
                is_dictating: AtomicBool::new(false),
                tick: Duration::from_millis(2),
            })
        }

        fn with_dictation(
            dictation: Arc<Dictation>,
            write_fn: WriteFn,
            without_fn: WithoutFn,
        ) -> Arc<Self> {
            Arc::new(Self {
                dictation: Some(dictation),
                ..Arc::try_unwrap(Self::new(write_fn, without_fn))
                    .ok()
                    .unwrap()
            })
        }

        fn current_mic(&self) -> Arc<FakeMicControl> {
            self.mics.lock().unwrap().last().cloned().unwrap()
        }

        fn last_event(&self) -> Option<GameEvent> {
            self.events.lock().unwrap().last().cloned()
        }

        fn wait_event(&self, desc: &str, pred: impl Fn(&GameEvent) -> bool) -> GameEvent {
            let deadline = Instant::now() + Duration::from_secs(10);
            let mut guard = self.events.lock().unwrap();
            loop {
                if let Some(ev) = guard.last().filter(|e| pred(e)) {
                    return ev.clone();
                }
                let remaining = deadline.saturating_duration_since(Instant::now());
                assert!(
                    !remaining.is_zero(),
                    "timed out waiting for {desc}; last event: {:?}",
                    guard.last()
                );
                let (next, _) = self
                    .events_cv
                    .wait_timeout(guard, remaining.min(Duration::from_millis(20)))
                    .unwrap();
                guard = next;
            }
        }

        /// Feed one 50 ms frame of acoustic room noise + coupled loudspeaker +
        /// optional voice into the current microphone.
        fn feed_frame(&self, voice_db: Option<f64>, coupling_db: Option<f64>) {
            let played = self.speaker.render_frame(FRAME_SAMPLES);
            let coupling = coupling_db
                .map(|db| 10.0_f64.powf(db / 20.0))
                .unwrap_or(0.0);
            let room_amp = 10.0_f64.powf(-62.0 / 20.0) * 2.0_f64.sqrt();
            let voice_amp = voice_db
                .map(|db| 10.0_f64.powf(db / 20.0) * 2.0_f64.sqrt())
                .unwrap_or(0.0);
            let mut frame = Vec::with_capacity(FRAME_SAMPLES);
            for (i, &spk) in played.iter().enumerate() {
                let t = i as f64 / f64::from(TEST_RATE);
                let room = room_amp * (TAU * 97.0 * t).sin();
                let voice = voice_amp * (TAU * 431.0 * t).sin();
                frame.push((room + f64::from(spk) * coupling + voice) as f32);
            }
            self.current_mic().push(&frame);
        }

        /// Feed frames until the latest event satisfies `pred`.
        fn drive_until(
            &self,
            limit: usize,
            voice_db: Option<f64>,
            coupling_db: Option<f64>,
            pred: impl Fn(&GameEvent) -> bool,
        ) -> GameEvent {
            for _ in 0..limit {
                if let Some(ev) = self.last_event().filter(&pred) {
                    return ev;
                }
                self.hear(1, voice_db, coupling_db);
                std::thread::sleep(Duration::from_millis(2));
            }
            self.wait_event("condition after drive_until", pred)
        }

        /// Feed so many frames, each once the game has taken the one before.
        fn hear(&self, frames: usize, voice_db: Option<f64>, coupling_db: Option<f64>) {
            for _ in 0..frames {
                self.feed_frame(voice_db, coupling_db);
                let deadline = Instant::now() + Duration::from_secs(10);
                while !self.current_mic().buffer.lock().unwrap().is_empty()
                    && !self.current_mic().is_closed()
                    && Instant::now() < deadline
                {
                    std::thread::sleep(Duration::from_millis(1));
                }
            }
        }
    }

    impl GameBackend for TestBackend {
        fn open_mic(&self) -> Result<Box<dyn GameMic>, Line> {
            if let Some(err) = self.fail_open_mic.lock().unwrap().clone() {
                return Err(err);
            }
            let ctrl = FakeMicControl::new(self.rate);
            self.mics.lock().unwrap().push(Arc::clone(&ctrl));
            let meanwhile = self.while_opening.lock().unwrap().take();
            if let Some(meanwhile) = meanwhile {
                meanwhile();
            }
            Ok(Box::new(FakeMic {
                control: ctrl,
                device_uid: Some("test-mic".into()),
            }))
        }

        fn open_speaker(&self, _language: &str) -> Arc<dyn Speaker> {
            self.speaker_opens.fetch_add(1, Ordering::SeqCst);
            let meanwhile = self.while_opening_speaker.lock().unwrap().take();
            if let Some(meanwhile) = meanwhile {
                meanwhile();
            }
            Arc::clone(&self.speaker) as Arc<dyn Speaker>
        }

        fn write_page(
            &self,
            sound: PageSound<'_>,
            device_uid: Option<&str>,
        ) -> Result<(String, String), String> {
            (self.write_fn)(&sound().ok_or("left")?, device_uid)
        }

        fn write_without_voice(&self, sound: PageSound<'_>) -> Result<String, String> {
            (self.without_fn)(&sound().ok_or("left")?)
        }

        fn microphone_busy(&self) -> bool {
            self.is_dictating.load(Ordering::SeqCst)
        }

        fn advance_next_story(&self, next_index: usize) {
            self.advanced_to.lock().unwrap().push(next_index);
            if let Some(dictation) = &self.dictation {
                let _ = dictation
                    .preferences()
                    .update(|p| p.next_game_story = next_index);
            }
        }

        fn emit(&self, event: GameEvent) {
            self.events.lock().unwrap().push(event);
            self.events_cv.notify_all();
        }

        fn clock(&self) -> (Instant, SystemTime) {
            let offset = *self.clock_offset.lock().unwrap();
            (Instant::now() + offset, SystemTime::now() + offset)
        }

        fn tick_interval(&self) -> Duration {
            self.tick
        }

        fn fade_grace(&self, _fade_seconds: f64) -> Duration {
            Duration::from_millis(15)
        }
    }

    fn test_dictation(name: &str) -> (std::path::PathBuf, Arc<Dictation>) {
        let root = std::env::temp_dir().join(format!(
            "openramble-game-test-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let dictation = Dictation::for_tests_in(
            root.clone(),
            Delivery {
                paste: |_, _| Ok(()),
                copy: |_| Ok(()),
                types_for_you: true,
            },
        );
        (root, Arc::new(dictation))
    }

    #[test]
    fn story_for_parses_stories_words_and_wraps_indices() {
        let en0 = story_for("en", None, 0);
        assert_eq!(en0.index, 0);
        assert_eq!(en0.count, 6);
        assert_eq!(en0.id, "lift");
        assert_eq!(en0.titles.len(), 6);
        assert_eq!(en0.titles[0], en0.title);
        assert_eq!(en0.pages.len(), 12);
        assert!(!en0.end.is_empty());
        assert!(en0.words.contains_key("door"));
        assert!(en0.words.contains_key("lost.goose"));

        let en_next = story_for("en", None, 7);
        assert_eq!(en_next.index, 1);
        assert_eq!(en_next.id, "soup");

        let en_neg = story_for("en", Some(-1), 0);
        assert_eq!(en_neg.index, 5);

        let ru = story_for("ru", Some(0), 0);
        assert_eq!(ru.index, 0);
        assert_eq!(ru.count, 6);
        assert_eq!(ru.id, "lift");
        assert_ne!(ru.title, en0.title);
        assert_ne!(ru.words["door"], en0.words["door"]);

        // Unsupported languages fall back to English.
        let de = story_for("de", Some(2), 0);
        assert_eq!(de.title, story_for("en", Some(2), 0).title);

        assert!(!alike_for("en").is_empty());
        assert!(!alike_for("ru").is_empty());
    }

    /// Every `Hint` variant maps to a key present in both English and Russian `words.json`.
    #[test]
    fn every_hint_key_exists_in_english_and_russian_words() {
        let hints = [
            Hint::Louder,
            Hint::Nudge,
            Hint::NudgeLoud,
            Hint::Silent,
            Hint::TooClose,
            Hint::HeardLittle,
            Hint::LostTo(Guest::Radio),
            Hint::LostTo(Guest::Cafe),
            Hint::LostTo(Guest::Neighbours),
            Hint::LostTo(Guest::Band),
            Hint::LostTo(Guest::Goose),
        ];
        for lang in ["en", "ru"] {
            let words = words_in(lang);
            for hint in hints {
                let key = hint_key(hint);
                assert!(words.contains_key(key), "{lang} missing hint {key}");
            }
        }
    }

    /// One Frame per 50 ms of sound that came (not per wall-clock tick).
    #[test]
    fn frames_follow_arriving_audio_samples_not_wall_time() {
        let backend = TestBackend::new(
            Box::new(|_, _| Ok((String::new(), String::new()))),
            Box::new(|_| Ok(String::new())),
        );
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();

        // With zero audio arriving, Room never advances even across many ticks.
        std::thread::sleep(Duration::from_millis(40));
        assert_eq!(backend.last_event().unwrap().scene, "room");

        // Feed 41 frames (2.05 s) in jagged chunks (300 samples at a time): still Room.
        let quiet = vec![0.0005_f32; 41 * FRAME_SAMPLES];
        for chunk in quiet.chunks(300) {
            backend.current_mic().push(chunk);
        }
        std::thread::sleep(Duration::from_millis(40));
        assert_eq!(backend.last_event().unwrap().scene, "room");

        // One more 50 ms frame (42nd = 2.1 s total) opens page 0.
        backend.current_mic().push(&vec![0.0005_f32; FRAME_SAMPLES]);
        let ev = backend.wait_event("page 0", |e| e.scene == "page" && e.page == 0);
        assert_eq!(ev.page, 0);
        game.leave();
    }

    /// A game at a microphone of `rate` that takes its sound only in `ticks`,
    /// and the sound of the pages it writes down.
    fn game_ticked_by_hand(
        rate: u32,
    ) -> (Arc<TestBackend>, Arc<VoiceGame>, mpsc::Receiver<Vec<f32>>) {
        let (write, written) = mpsc::channel();
        let backend = TestBackend::new(
            Box::new(move |sound, _| {
                write.send(sound.to_vec()).unwrap();
                Ok((String::new(), String::new()))
            }),
            Box::new(|_| Ok(String::new())),
        );
        let backend = Arc::new(TestBackend {
            rate,
            tick: Duration::from_secs(3_600),
            ..Arc::try_unwrap(backend).ok().unwrap()
        });
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        (backend, game, written)
    }

    fn ticks(backend: &TestBackend, game: &Arc<VoiceGame>, samples: &[f32]) -> &'static str {
        backend.current_mic().push(samples);
        assert!(game.tick(1, 1));
        backend.last_event().unwrap().scene
    }

    /// 50 ms are 1102.5 samples at 22 050 Hz, and 42 frames still 2.1 s.
    #[test]
    fn frames_keep_time_where_50_ms_are_not_whole_samples() {
        for rate in [16_000, 22_050] {
            let (backend, game, _) = game_ticked_by_hand(rate);
            let almost = vec![0.0005; rate as usize * 21 / 10 - 1];
            assert_eq!(ticks(&backend, &game, &almost), "room", "{rate}");
            assert_eq!(ticks(&backend, &game, &[0.0005]), "page", "{rate}");
        }
    }

    /// Whatever the microphone heard before Next belongs to the page, whether
    /// a tick has taken it or not, up to the ten minutes a page may have.
    #[test]
    fn next_keeps_the_sound_no_frame_has_taken_yet() {
        let frame = [0.0005; FRAME_SAMPLES];
        let longest = TEST_RATE as usize * MAXIMUM_TAKE_SECONDS;
        for (ticked, waiting, before) in [
            (0, FRAME_SAMPLES, FRAME_SAMPLES),
            (300, 0, FRAME_SAMPLES),
            (400, 400, FRAME_SAMPLES),
            (300, 200, longest - 100),
        ] {
            let (backend, game, written) = game_ticked_by_hand(TEST_RATE);
            assert_eq!(ticks(&backend, &game, &frame.repeat(42)), "page");
            // Nothing was read: the page begins again after three frames.
            game.says(Says::Next).unwrap();
            ticks(&backend, &game, &frame.repeat(3));
            let mut page = vec![0.0005; before];
            game.state().run.as_mut().unwrap().recording = Some((0, page.clone()));

            let end = vec![0.125; ticked + waiting];
            ticks(&backend, &game, &end[..ticked]);
            backend.current_mic().push(&end[ticked..]);
            game.says(Says::Next).unwrap();
            page.extend(end);
            page.truncate(longest);
            let kept = written.recv_timeout(Duration::from_secs(30)).unwrap();
            assert!(kept == page, "{ticked} {waiting}: {} samples", kept.len());
        }
    }

    /// Sound that waits when the person clicks was heard before: it counts for
    /// the attempt it was said in, and none of it goes to the next one.
    #[test]
    fn what_was_heard_before_a_click_stays_before_it() {
        let quiet = [0.0005; FRAME_SAMPLES];
        let loud = [0.125; FRAME_SAMPLES];
        for click in [Says::Next, Says::Again] {
            let (backend, game, _written) = game_ticked_by_hand(TEST_RATE);
            assert_eq!(ticks(&backend, &game, &quiet.repeat(42)), "page");
            backend.current_mic().push(&quiet.repeat(3));
            backend.current_mic().push(&loud);
            game.says(click).unwrap();
            // The page begins again after three frames.
            ticks(&backend, &game, &quiet.repeat(5));
            let again = game.state().run.as_ref().unwrap().recording.clone();
            assert!(again == Some((0, quiet.repeat(2))), "{click:?}");
        }

        let (backend, game, written) = game_ticked_by_hand(TEST_RATE);
        ticks(&backend, &game, &quiet.repeat(42));
        game.says(Says::Next).unwrap();
        ticks(&backend, &game, &quiet.repeat(3));
        backend.current_mic().push(&loud);
        game.says(Says::Next).unwrap();
        // Take the first Done event, before the background writer replaces
        // height with the empty stand-in recognition's word share (0.12).
        let done = backend
            .events
            .lock()
            .unwrap()
            .iter()
            .find(|event| event.scene == "done")
            .cloned()
            .unwrap();
        assert!(done.lines[0].height > 0.12, "the last frame was not judged");
        assert!(written.recv_timeout(Duration::from_secs(30)).is_ok());
    }

    /// The waiting sound may end an attempt and begin the next. The click was
    /// meant for the one the person saw.
    #[test]
    fn a_click_does_not_reach_an_attempt_that_began_after_it() {
        let (backend, game, _written) = game_ticked_by_hand(TEST_RATE);
        ticks(&backend, &game, &[0.0005; 42 * FRAME_SAMPLES]);
        ticks(&backend, &game, &[0.125; 10 * FRAME_SAMPLES]);
        // Given up after 2.6 s without a voice, and begun again 0.15 s later.
        ticks(&backend, &game, &[0.0005; 50 * FRAME_SAMPLES]);
        assert_eq!(backend.last_event().unwrap().hint, None);
        backend.current_mic().push(&[0.0005; 8 * FRAME_SAMPLES]);
        game.says(Says::Next).unwrap();
        let now = backend.last_event().unwrap();
        assert_eq!((now.scene, now.hint), ("page", Some("heardLittle")));
        assert!(now.lines.is_empty(), "nobody has read the second attempt");
    }

    /// A lost microphone or a sleep that no tick has noticed yet halts the game
    /// before the click counts, and Continue reads the page again.
    #[test]
    fn a_click_after_an_interruption_ends_no_page() {
        for is_lost in [true, false] {
            let (backend, game, written) = game_ticked_by_hand(TEST_RATE);
            ticks(&backend, &game, &[0.0005; 42 * FRAME_SAMPLES]);
            game.says(Says::Next).unwrap();
            ticks(&backend, &game, &[0.0005; 5 * FRAME_SAMPLES]);
            backend.current_mic().push(&[0.125; FRAME_SAMPLES]);
            if is_lost {
                backend.current_mic().lost.store(true, Ordering::SeqCst);
            } else {
                *backend.clock_offset.lock().unwrap() += Duration::from_secs(30);
            }
            game.says(Says::Next).unwrap();
            let now = backend.last_event().unwrap();
            assert_eq!(now.scene, "paused", "lost: {is_lost}");
            assert_eq!(now.problem.is_some(), is_lost);
            assert!(now.lines.is_empty() && backend.current_mic().is_closed());
            game.says(Says::Resume).unwrap();
            assert_eq!(backend.last_event().unwrap().scene, "room");
            game.leave();
            assert!(written.try_recv().is_err());
        }
    }

    /// Full 12-page story with made-up microphone and loudspeaker (real Crowd):
    /// checks every scene, ALIKE matching, goose comparison picking the page
    /// with the most understood words, next_game_story advancing only at Over,
    /// and that zero words land in History, statistics, dictionary, or files.
    #[test]
    fn whole_story_runs_to_end_picks_best_goose_page_and_leaves_no_trace() {
        let (root, dictation) = test_dictation("whole-story");
        let story = story_for("en", Some(0), 0);
        let pages = story.pages.clone();
        let page_counter = Arc::new(AtomicUsize::new(0));
        let pages_for_write = pages.clone();
        let counter_for_write = Arc::clone(&page_counter);

        let (finish, wait) = mpsc::channel();
        let wait = Mutex::new(wait);
        let last_sound = Arc::new(Mutex::new(Vec::new()));
        let written = Arc::clone(&last_sound);
        let backend = TestBackend::with_dictation(
            Arc::clone(&dictation),
            Box::new(move |samples, uid| {
                assert_eq!(uid, Some("test-mic"));
                let idx = counter_for_write.fetch_add(1, Ordering::SeqCst);
                let text = &pages_for_write[idx];
                match idx {
                    3 => Ok((text.replace("Steven", "Stephen"), text.clone())),
                    9 => Ok((text.clone(), "19 votes.".into())),
                    // Goose page 10: only 3 words understood.
                    10 => Ok(("write that we".into(), "Write that we.".into())),
                    // Goose page 11: all words understood (must win over page 10!).
                    11 => {
                        *written.lock().unwrap() = samples.to_vec();
                        wait.lock()
                            .unwrap()
                            .recv_timeout(Duration::from_secs(30))
                            .unwrap();
                        Ok((text.to_lowercase(), format!("Cleaned: {text}")))
                    }
                    _ => Ok((text.to_lowercase(), text.clone())),
                }
            }),
            Box::new(move |samples| {
                assert!(!samples.is_empty());
                assert!(last_sound.lock().unwrap().as_slice() == samples);
                Ok("Without voice over goose.".into())
            }),
        );

        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        assert_eq!(dictation.preferences().get().next_game_story, 0);

        // Room -> page 0.
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);

        for (idx, page_text) in pages.iter().enumerate() {
            // Wait through `comes` when a new guest joins.
            backend.drive_until(260, None, Some(-8.0), |e| {
                e.scene == "page" && e.page == idx
            });
            // Preference has NOT moved on mid-story.
            assert_eq!(dictation.preferences().get().next_game_story, 0);

            // Speak the page, raising voice over louder guests.
            let voice_db = -28.0 + 2.0 * (idx / 2) as f64;
            let spoken_frames =
                (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 6;
            backend.hear(spoken_frames, Some(voice_db), Some(-8.0));
            // Pause quietly until the page finishes (`done`).
            backend.drive_until(120, None, Some(-8.0), |e| {
                e.scene == "done" && e.page == idx
            });
            // Let `done` complete to the next scene.
            backend.drive_until(60, None, Some(-8.0), |e| {
                !(e.scene == "done" && e.page == idx)
            });
        }

        let counting = backend.wait_event("the last page is still being written", |e| {
            e.scene == "over" && e.outcome.as_ref().is_some_and(|o| o.writing == 1)
        });
        assert_eq!(counting.outcome.unwrap().unwritten, 0);
        assert!(backend.current_mic().is_closed());
        assert_eq!(game.over_the_goose(), None);
        finish.send(()).unwrap();
        let over = backend.wait_event("over with all pages written", |e| {
            e.scene == "over" && e.outcome.as_ref().is_some_and(|o| o.writing == 0)
        });
        let outcome = over.outcome.as_ref().unwrap();
        assert_eq!(outcome.unwritten, 0);
        assert_eq!(outcome.writing, 0);
        assert!(outcome.words > 100);
        assert!(outcome.understood > 100);
        assert_eq!(over.lines.len(), 12);
        // Page 3 matched "Stephen" against "Steven" via ALIKE.
        assert!(over.lines[3]
            .understood
            .as_ref()
            .unwrap()
            .iter()
            .all(|&ok| ok));
        // The cleaned version has only two words. All of the raw page counts.
        assert!(over.lines[9]
            .understood
            .as_ref()
            .unwrap()
            .iter()
            .all(|&ok| ok));
        let payload = serde_json::to_value(&over).unwrap();
        assert_eq!(payload["isNoisy"], false);
        assert_eq!(payload["outcome"]["writing"], 0);
        assert!(!payload.to_string().contains("Cleaned"));
        assert_eq!(*backend.advanced_to.lock().unwrap(), vec![1]);
        // Preference advanced to story 1 once the story reached Over.
        assert_eq!(dictation.preferences().get().next_game_story, 1);
        // Microphone closed automatically at Over.
        assert!(backend.current_mic().is_closed());

        // `voice_game_over_the_goose` chooses page 11 (more understood words than page 10)
        // and returns cleaned text with voice and without.
        let goose = game.over_the_goose().expect("goose comparison");
        assert_eq!(goose.with_voice, format!("Cleaned: {}", pages[11]));
        assert_eq!(goose.without, "Without voice over goose.");
        assert_eq!(
            serde_json::to_value(&goose).unwrap()["withVoice"],
            goose.with_voice
        );
        // Calling a second time returns the cached answer without re-running.
        assert_eq!(game.over_the_goose(), Some(goose));

        // Privacy promises: nothing went to History, stats, dictionary, clipboard, or disk.
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert!(dictation.last_dictation_text().is_none());
        assert!(dictation.waiting().is_none());
        assert_eq!(dictation.roadmap().numbers().words, 0);
        assert!(dictation.personal_terms().is_empty());
        assert!(!root.join("History").exists());
        assert!(!root.join("Takes").exists());

        game.leave();
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A dictation key while the game runs: the game halts first, its
    /// microphone is closed BEFORE the dictation opens its own microphone,
    /// the noise fades to silence within 0.3 s, and Continue resumes cleanly.
    #[test]
    fn dictation_halts_game_and_closes_its_microphone_before_opening_dictation_mic() {
        let (root, mut dictation) = {
            let root = std::env::temp_dir().join(format!(
                "openramble-game-dictation-{}-{:?}",
                std::process::id(),
                std::thread::current().id()
            ));
            let _ = std::fs::remove_dir_all(&root);
            std::fs::create_dir_all(&root).unwrap();
            let d = Dictation::for_tests_in(
                root.clone(),
                Delivery {
                    paste: |_, _| Ok(()),
                    copy: |_| Ok(()),
                    types_for_you: true,
                },
            );
            (root, d)
        };

        let backend = TestBackend::new(
            Box::new(|_, _| Ok(("ok".into(), "Ok.".into()))),
            Box::new(|_| Ok(String::new())),
        );
        let mic_was_closed_before_dictation = Arc::new(AtomicBool::new(false));
        let check_backend = Arc::clone(&backend);
        let check_flag = Arc::clone(&mic_was_closed_before_dictation);
        dictation.stand_in = Some(StandIn {
            hears: Box::new(move || {
                // This runs when the dictation opens its microphone!
                check_flag.store(check_backend.current_mic().is_closed(), Ordering::SeqCst);
                Capture::that_heard(&[0.1; 1_600])
            }),
            writes: Box::new(|_| "hello".into()),
        });
        let dictation = Arc::new(dictation);
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        let game_for_hook = Arc::clone(&game);
        dictation.before_recording(move || game_for_hook.halt(None));

        // Start game and reach page 0.
        game.start("en", 0).unwrap();
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);
        let mic_before = backend.current_mic();
        assert!(!mic_before.is_closed());

        // Dictation begins (simulating a dictation key press).
        dictation
            .begin(|| assert!(dictation.is_being_said()))
            .expect("dictation begins");
        assert!(dictation.is_being_said());
        assert!(
            mic_was_closed_before_dictation.load(Ordering::SeqCst),
            "game microphone MUST be closed before dictation opens its microphone"
        );
        assert!(mic_before.is_closed());
        let paused = backend.wait_event("paused", |e| e.scene == "paused");
        assert_eq!(paused.problem, None);
        // Noise was told to fade to 0.0 within 0.3 s.
        assert!(backend
            .speaker
            .volume_calls
            .lock()
            .unwrap()
            .iter()
            .any(|&(v, secs)| v == 0.0 && secs <= 0.3));
        dictation.cancel();
        assert!(!dictation.is_being_said());

        // Resuming opens a new microphone and restarts cleanly.
        game.says(Says::Resume).unwrap();
        let resumed_mic = backend.current_mic();
        assert!(!Arc::ptr_eq(&mic_before, &resumed_mic));
        assert!(!resumed_mic.is_closed());
        backend.wait_event("resumed", |e| e.scene == "room" || e.scene == "page");

        game.leave();
        assert!(resumed_mic.is_closed());
        let _ = std::fs::remove_dir_all(&root);
    }

    fn quiet_game() -> (Arc<TestBackend>, Arc<VoiceGame>) {
        let backend = TestBackend::new(
            Box::new(|_, _| Ok(("ok".into(), "Ok.".into()))),
            Box::new(|_| Ok(String::new())),
        );
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        (backend, game)
    }

    /// A dictation goes first: neither Begin nor Continue opens a microphone
    /// beside it.
    #[test]
    fn while_somebody_dictates_the_game_waits() {
        let (backend, game) = quiet_game();
        backend.is_dictating.store(true, Ordering::SeqCst);
        game.start("en", 0).unwrap();
        assert_eq!(backend.last_event().unwrap().scene, "paused");
        game.says(Says::Resume).unwrap();
        assert_eq!(backend.last_event().unwrap().scene, "paused");
        assert!(backend.mics.lock().unwrap().is_empty());

        backend.is_dictating.store(false, Ordering::SeqCst);
        game.says(Says::Resume).unwrap();
        assert!(!backend.current_mic().is_closed());
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);
        game.leave();
        assert!(backend.current_mic().is_closed());
    }

    #[test]
    fn a_dictation_that_begins_while_the_microphone_opens_closes_it() {
        let (backend, game) = quiet_game();
        for starting in [true, false] {
            let pressing = Arc::clone(&game);
            let checking = Arc::clone(&backend);
            let (done, closed) = mpsc::channel();
            *backend.while_opening.lock().unwrap() = Some(Box::new(move || {
                let (began, wait) = mpsc::channel();
                std::thread::spawn(move || {
                    began.send(()).unwrap();
                    pressing.halt(None);
                    done.send(checking.current_mic().is_closed()).unwrap();
                });
                wait.recv_timeout(Duration::from_secs(5)).unwrap();
                // The driver is still opening. The key must not proceed yet.
                std::thread::sleep(Duration::from_millis(20));
            }));
            if starting {
                game.start("en", 0).unwrap();
            } else {
                game.says(Says::Resume).unwrap();
            }
            assert!(closed.recv_timeout(Duration::from_secs(5)).unwrap());
            assert_eq!(backend.last_event().unwrap().scene, "paused");
        }
        assert_eq!(backend.mics.lock().unwrap().len(), 2);
        game.leave();
    }

    /// The loudspeaker is closed a moment after a halt, but not if the person
    /// went on before.
    #[test]
    fn going_on_at_once_keeps_the_loudspeaker_open() {
        let (backend, game) = quiet_game();
        game.start("en", 0).unwrap();
        for _ in 0..20 {
            game.halt(None);
            game.says(Says::Resume).unwrap();
        }
        std::thread::sleep(Duration::from_millis(60));
        assert!(!backend.speaker.suspended.load(Ordering::SeqCst));

        // The dictation halts it, and then the page that hears of the dictation.
        game.halt(None);
        game.halt(None);
        let began = Instant::now();
        while !backend.speaker.suspended.load(Ordering::SeqCst) {
            assert!(began.elapsed() < Duration::from_secs(10));
            std::thread::sleep(Duration::from_millis(2));
        }
        // No microphone to go on with: it stays closed.
        *backend.fail_open_mic.lock().unwrap() = Some(Line::new("teach.micMissing"));
        assert!(game.says(Says::Resume).is_err());
        std::thread::sleep(Duration::from_millis(60));
        assert!(backend.speaker.suspended.load(Ordering::SeqCst));
        game.leave();
    }

    /// A microphone that disappears halts the game with `teach.micMissing`,
    /// closes it, silences noise within 0.3 s, and lets Resume continue.
    #[test]
    fn lost_microphone_pauses_game_with_problem_and_allows_resume() {
        let backend = TestBackend::new(
            Box::new(|_, _| Ok(("ok".into(), "Ok.".into()))),
            Box::new(|_| Ok(String::new())),
        );
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);

        let first_mic = backend.current_mic();
        first_mic.lose();

        let paused = backend.wait_event("paused on lost mic", |e| e.scene == "paused");
        assert_eq!(paused.problem, Some(Line::new("teach.micMissing")));
        assert!(first_mic.is_closed());

        // If Resume fails because mic is still missing, game stays Paused and returns the error.
        *backend.fail_open_mic.lock().unwrap() = Some(Line::new("teach.micMissing"));
        assert_eq!(game.says(Says::Resume), Err(Line::new("teach.micMissing")));
        assert_eq!(backend.last_event().unwrap().scene, "paused");

        // Once the microphone is back, Resume succeeds and clears the problem.
        *backend.fail_open_mic.lock().unwrap() = None;
        game.says(Says::Resume).unwrap();
        let ev = backend.wait_event("resumed after reconnect", |e| e.scene != "paused");
        assert_eq!(ev.problem, None);
        game.leave();
    }

    /// Computer sleep (clock jump > 2 s) halts the game cleanly with no error.
    #[test]
    fn computer_sleep_halts_game_cleanly() {
        let backend = TestBackend::new(
            Box::new(|_, _| Ok(("ok".into(), "Ok.".into()))),
            Box::new(|_| Ok(String::new())),
        );
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);
        let mic = backend.current_mic();

        *backend.clock_offset.lock().unwrap() = Duration::from_secs(30);
        let paused = backend.wait_event("paused on sleep", |e| e.scene == "paused");
        assert_eq!(paused.problem, None);
        assert!(mic.is_closed());
        game.leave();
    }

    /// Leaving in the middle of writing: what is still being written belongs to
    /// nobody (checked via `visit`, as in `cafe.rs`) and never touches a later game.
    #[test]
    fn leaving_mid_write_discards_late_recognition_result() {
        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let release_rx = Mutex::new(release_rx);
        let call_num = Arc::new(AtomicUsize::new(0));
        let call_num_clone = Arc::clone(&call_num);

        let backend = TestBackend::new(
            Box::new(move |_, _| {
                if call_num_clone.fetch_add(1, Ordering::SeqCst) == 0 {
                    let _ = entered_tx.send(());
                    let _ = release_rx.lock().unwrap().recv();
                    Ok(("stale words from old game".into(), "Stale.".into()))
                } else {
                    Ok(("fresh words".into(), "Fresh.".into()))
                }
            }),
            Box::new(|_| Ok(String::new())),
        );

        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);

        // Speak enough frames to pass the 0.4 s + 60% threshold, or press Next twice:
        // first Next on a silent page drops & retries once; second Next keeps it as Lost
        // and kicks off the background write.
        backend.hear(10, Some(-28.0), Some(-8.0));
        game.says(Says::Next).unwrap();
        backend.drive_until(20, None, Some(-8.0), |e| {
            e.scene == "page" && e.page == 0 && e.hint.is_some()
        });
        // The page opens again after 0.15 s, and Next does nothing before.
        backend.hear(5, None, Some(-8.0));
        game.says(Says::Next).unwrap();
        entered_rx
            .recv_timeout(Duration::from_secs(5))
            .expect("writer entered write_page");

        // Page one stays with the writer. Page two can be read, interrupted,
        // started at the top and queued without waiting for any words.
        backend.drive_until(60, None, None, |e| e.scene == "page" && e.page == 1);
        backend.hear(10, Some(-28.0), None);
        game.says(Says::Halt).unwrap();
        assert_eq!(backend.last_event().unwrap().lines.len(), 1);
        game.says(Says::Resume).unwrap();
        let resumed = backend.last_event().unwrap();
        assert_eq!((resumed.scene, resumed.page, resumed.inked), ("page", 1, 0));
        game.says(Says::Next).unwrap();
        backend.hear(5, None, None);
        game.says(Says::Next).unwrap();
        let queued = game
            .unwritten(1, 1, |one| Arc::downgrade(&one.sound))
            .unwrap();
        assert!(queued.upgrade().is_some());
        assert_eq!(call_num.load(Ordering::SeqCst), 1);

        // Leave while the first page is still being recognized.
        let events_before_leave = {
            game.leave();
            backend.events.lock().unwrap().len()
        };

        // Nobody holds the sound of a page that was left, whoever still waits.
        assert!(game.state().run.is_none());
        assert!(game.unwritten(1, 0, |_| ()).is_none());
        assert!(queued.upgrade().is_none());

        // Release the stale write and give the writer thread time to finish.
        release_tx.send(()).unwrap();
        std::thread::sleep(Duration::from_millis(50));

        // No event or second recognition after Leave.
        assert_eq!(call_num.load(Ordering::SeqCst), 1);
        assert_eq!(backend.events.lock().unwrap().len(), events_before_leave);

        // Starting a fresh game is completely unaffected by the abandoned run.
        game.start("en", 1).unwrap();
        let fresh = backend.wait_event("fresh room", |e| e.scene == "room" && e.lines.is_empty());
        assert!(fresh.lines.is_empty());
        game.leave();
    }

    /// Leaving while `voice_game_over_the_goose` is still recognizing discards
    /// its result and returns `None`.
    #[test]
    fn leaving_during_over_the_goose_discards_result() {
        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let release_rx = Mutex::new(release_rx);
        let story = story_for("en", Some(0), 0);
        let pages = story.pages.clone();
        let page_counter = Arc::new(AtomicUsize::new(0));
        let pages_for_write = pages.clone();
        let counter_for_write = Arc::clone(&page_counter);

        let backend = TestBackend::new(
            Box::new(move |_, _| {
                let idx = counter_for_write.fetch_add(1, Ordering::SeqCst);
                let text = &pages_for_write[idx];
                Ok((text.to_lowercase(), text.clone()))
            }),
            Box::new(move |_| {
                let _ = entered_tx.send(());
                let _ = release_rx.lock().unwrap().recv();
                Ok("Should never be returned after leave.".into())
            }),
        );

        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        backend.drive_until(80, None, Some(-8.0), |e| e.scene == "page" && e.page == 0);
        for (idx, page_text) in pages.iter().enumerate() {
            backend.drive_until(260, None, Some(-8.0), |e| {
                e.scene == "page" && e.page == idx
            });
            let voice_db = -28.0 + 2.0 * (idx / 2) as f64;
            let spoken_frames =
                (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 6;
            backend.hear(spoken_frames, Some(voice_db), Some(-8.0));
            backend.drive_until(120, None, Some(-8.0), |e| {
                e.scene == "done" && e.page == idx
            });
            backend.drive_until(60, None, Some(-8.0), |e| {
                !(e.scene == "done" && e.page == idx)
            });
        }
        backend.wait_event("over", |e| {
            e.scene == "over" && e.outcome.as_ref().is_some_and(|o| o.writing == 0)
        });

        let game_for_thread = Arc::clone(&game);
        let handle = std::thread::spawn(move || game_for_thread.over_the_goose());
        entered_rx
            .recv_timeout(Duration::from_secs(5))
            .expect("entered write_without_voice");
        game.leave();
        release_tx.send(()).unwrap();
        assert_eq!(handle.join().unwrap(), None);
    }

    /// Muted speakers enter `missing`, choosing `alone` finishes quietly, and
    /// `voice_game_over_the_goose` returns `None` when the goose never played.
    #[test]
    fn missing_speakers_and_alone_produce_no_goose_comparison() {
        let story = story_for("en", Some(0), 0);
        let pages = story.pages.clone();
        let page_counter = Arc::new(AtomicUsize::new(0));
        let pages_for_write = pages.clone();
        let counter_for_write = Arc::clone(&page_counter);
        let backend = TestBackend::new(
            Box::new(move |_, _| {
                let idx = counter_for_write.fetch_add(1, Ordering::SeqCst);
                if idx == 4 {
                    return Err("private recognition failure".into());
                }
                let text = &pages_for_write[idx];
                Ok((text.to_lowercase(), text.clone()))
            }),
            Box::new(|_| unreachable!("without-voice must not run when alone")),
        );

        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start("en", 0).unwrap();
        backend.drive_until(80, None, None, |e| e.scene == "page" && e.page == 0);

        // Read quiet pages 0 and 1.
        for (idx, page_text) in pages.iter().enumerate().take(2) {
            backend.drive_until(80, None, None, |e| e.scene == "page" && e.page == idx);
            let spoken_frames =
                (page_text.chars().count() as f64 / 14.5 / 0.05).ceil() as usize + 6;
            backend.hear(spoken_frames, Some(-28.0), None);
            backend.drive_until(120, None, None, |e| e.scene == "done" && e.page == idx);
            backend.drive_until(60, None, None, |e| !(e.scene == "done" && e.page == idx));
        }

        // Speakers are muted (coupling = None) -> enters Missing(radio).
        let missing = backend.drive_until(260, None, None, |e| e.scene == "missing");
        assert_eq!(missing.guest, Some("radio"));

        // Choose Alone -> enters page 2 quietly.
        game.says(Says::Alone).unwrap();
        let page2 = backend.wait_event("page 2 alone", |e| {
            e.scene == "page" && e.page == 2 && !e.is_noisy
        });
        assert!(!page2.is_noisy);

        // Skip through remaining pages with Next (each silent page retries once,
        // then keeps as Lost on the second Next).
        for idx in 2..12 {
            backend.drive_until(80, None, None, |e| e.scene == "page" && e.page == idx);
            game.says(Says::Next).unwrap();
            backend.drive_until(20, None, None, |e| {
                e.scene == "page" && e.page == idx && e.hint.is_some()
            });
            backend.hear(5, None, None);
            game.says(Says::Next).unwrap();
            backend.drive_until(80, None, None, |e| !(e.scene == "done" && e.page == idx));
        }

        let over = backend.wait_event("over alone", |e| {
            e.scene == "over" && e.outcome.as_ref().is_some_and(|o| o.writing == 0)
        });
        assert_eq!(over.outcome.as_ref().unwrap().unwritten, 1);
        assert!(over.lines[4].understood.is_none());
        assert!(!serde_json::to_string(&over).unwrap().contains("private"));
        assert_eq!(game.over_the_goose(), None);
        game.leave();
    }

    /// Deterministic voiced 50 ms frame (~200 Hz harmonics at -24 dB) for scripted tests.
    fn scripted_voiced_frame() -> Vec<f32> {
        (0..FRAME_SAMPLES)
            .map(|i| {
                let t = i as f64 / f64::from(TEST_RATE);
                (0.06
                    * ((TAU * 200.0 * t).sin()
                        + 0.5 * (TAU * 400.0 * t).sin()
                        + 0.3 * (TAU * 600.0 * t).sin())) as f32
            })
            .collect()
    }

    /// Deterministic unvoiced breathy 50 ms frame (~-40 dB) that classifies as Whispered.
    fn scripted_whisper_frame(seed: &mut u64) -> Vec<f32> {
        let mut out = Vec::with_capacity(FRAME_SAMPLES);
        let mut prev = 0.0_f32;
        for _ in 0..FRAME_SAMPLES {
            let mut x = *seed;
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            *seed = x;
            let white = ((x >> 11) as f64 / ((1_u64 << 53) as f64) * 2.0 - 1.0) as f32;
            // Mild high-pass emphasis like breathy unvoiced air.
            let breath = (white - 0.6 * prev) * 0.018;
            prev = white;
            out.push(breath);
        }
        out
    }

    /// Round chooser offers Noise and Whisper always, and Two Languages only
    /// when both languages of a supported pair are among the person's own.
    #[test]
    fn round_story_for_gates_two_languages_and_loads_sleeping_goose_words() {
        let mono = vec!["en-US".to_owned()];
        assert_eq!(
            available_rounds_for("en", &mono),
            vec![GameRound::Noise, GameRound::Whisper]
        );
        assert!(round_story_for("en", &mono, GameRound::TwoLanguages, Some(0), 0).is_err());

        let unsupported = vec!["en-US".to_owned(), "de-DE".to_owned()];
        assert_eq!(
            available_rounds_for("en", &unsupported),
            vec![GameRound::Noise, GameRound::Whisper]
        );
        assert!(round_story_for("en", &unsupported, GameRound::TwoLanguages, Some(0), 0).is_err());

        let en_ru = vec!["en-US".to_owned(), "ru-RU".to_owned()];
        assert_eq!(
            available_rounds_for("en", &en_ru),
            vec![
                GameRound::Noise,
                GameRound::Whisper,
                GameRound::TwoLanguages
            ]
        );
        let whisper = round_story_for("en", &en_ru, GameRound::Whisper, Some(0), 0).unwrap();
        assert_eq!(whisper.round, GameRound::Whisper);
        assert_eq!(whisper.count, 2);
        assert_eq!(whisper.pages.len(), 6);
        assert_eq!(whisper.words["round.whisper"], "The sleeping goose");
        assert!(whisper.words["whisperFront"].contains("goose"));

        let whisper_ru = round_story_for("ru", &en_ru, GameRound::Whisper, Some(-1), 0).unwrap();
        assert_eq!(whisper_ru.index, 1);
        assert_eq!(whisper_ru.words["round.whisper"], "Спящий гусь");

        let two = round_story_for("en", &en_ru, GameRound::TwoLanguages, Some(0), 0).unwrap();
        assert_eq!(two.round, GameRound::TwoLanguages);
        assert_eq!(two.from.as_deref(), Some("en"));
        assert_eq!(two.to.as_deref(), Some("ru"));
        assert_eq!(two.count, 2);
        assert_eq!(two.pages.len(), 6);

        let ru_en = vec!["ru_RU".to_owned(), "en_GB".to_owned()];
        let two_ru = round_story_for("ru", &ru_en, GameRound::TwoLanguages, Some(1), 0).unwrap();
        assert_eq!(two_ru.from.as_deref(), Some("ru"));
        assert_eq!(two_ru.to.as_deref(), Some("en"));
        assert_eq!(two_ru.index, 1);
    }

    /// Full 6-page (12-take) Whisper round ("The sleeping goose") with scripted
    /// voiced and whispered audio: pairs each page aloud then whispered, catches
    /// a voiced leak with `whisperHint.woke`, never penalises missed ASR words
    /// on whisper takes, keeps paired in-memory `TakeMark`s, opens no speaker,
    /// and leaves zero trace on disk or in History.
    #[test]
    fn whisper_round_runs_six_pairs_tags_marks_and_leaves_no_trace() {
        let room = [0.0005_f32; FRAME_SAMPLES];
        let voiced = scripted_voiced_frame();
        let mut seed = 0x5eed_cafe_1234_5678_u64;
        let sample_whisper = scripted_whisper_frame(&mut seed);
        assert_eq!(
            ramble_game::classify_frame(&voiced, TEST_RATE).state,
            ramble_game::VoiceState::Voiced
        );
        assert_eq!(
            ramble_game::classify_frame(&sample_whisper, TEST_RATE).state,
            ramble_game::VoiceState::Whispered
        );

        let (root, dictation) = test_dictation("whisper-round");
        let set = round_story_for("en", &[], GameRound::Whisper, Some(0), 0).unwrap();
        let pages = set.pages.clone();
        let pages_for_write = pages.clone();
        let take_counter = Arc::new(AtomicUsize::new(0));
        let counter_for_write = Arc::clone(&take_counter);

        let backend = TestBackend::with_dictation(
            Arc::clone(&dictation),
            Box::new(move |_, uid| {
                assert_eq!(uid, Some("test-mic"));
                let take = counter_for_write.fetch_add(1, Ordering::SeqCst);
                let page_text = &pages_for_write[take / 2];
                if take % 2 == 0 {
                    Ok((page_text.to_lowercase(), page_text.clone()))
                } else if take == 1 {
                    // Missed every whispered word: must NEVER downgrade `slept`!
                    Ok((String::new(), String::new()))
                } else {
                    // Recognizer caught first 2 whispered words as a bonus.
                    let two_words = page_text
                        .split_whitespace()
                        .take(2)
                        .collect::<Vec<_>>()
                        .join(" ");
                    Ok((two_words.to_lowercase(), two_words))
                }
            }),
            Box::new(|_| unreachable!("whisper round never runs over_the_goose")),
        );
        let backend = Arc::new(TestBackend {
            tick: Duration::from_secs(3_600),
            ..Arc::try_unwrap(backend).ok().unwrap()
        });
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start_round("en", &[], GameRound::Whisper, 0).unwrap();
        assert_eq!(backend.speaker_opens.load(Ordering::SeqCst), 0);

        let push_and_tick = |samples: &[f32]| {
            backend.current_mic().push(samples);
            let _ = game.tick(1, 1);
            backend.last_event().unwrap()
        };

        // 42 quiet frames measure the room and open take 0 (page 0, spoken).
        let ev = push_and_tick(&room.repeat(42));
        assert_eq!(ev.round, GameRound::Whisper);
        assert_eq!(ev.scene, "page");
        assert_eq!(ev.take, Some(0));
        assert_eq!(ev.of, 12);
        assert_eq!(ev.delivery, Some("spoken"));
        assert_eq!(ev.reeds_asleep, Some(false));

        for page_idx in 0..6 {
            // 1. Spoken take (even take index).
            let spoken_take = page_idx * 2;
            let now = backend.last_event().unwrap();
            assert_eq!(
                (now.scene, now.take, now.page, now.delivery),
                ("page", Some(spoken_take), page_idx, Some("spoken"))
            );
            for _ in 0..16 {
                push_and_tick(&voiced);
            }
            game.says(Says::Next).unwrap();
            let done_spoken = backend
                .events
                .lock()
                .unwrap()
                .iter()
                .rev()
                .find(|e| e.scene == "done" && e.take == Some(spoken_take))
                .cloned()
                .unwrap();
            assert_eq!(done_spoken.verdict, Some("spoken"));
            // Words arriving just before the 30-frame timeout stay for 12 frames.
            for _ in 0..42 {
                let e = push_and_tick(&room);
                if e.scene == "page" && e.take == Some(spoken_take + 1) {
                    break;
                }
            }

            // 2. Whispered take (odd take index).
            let whisper_take = spoken_take + 1;
            let now = backend.last_event().unwrap();
            assert_eq!(
                (
                    now.scene,
                    now.take,
                    now.page,
                    now.delivery,
                    now.reeds_asleep
                ),
                (
                    "page",
                    Some(whisper_take),
                    page_idx,
                    Some("whispered"),
                    Some(true)
                )
            );
            // On page 0's first whisper attempt, leak voiced speech to wake the goose -> retry!
            if page_idx == 0 {
                for _ in 0..6 {
                    push_and_tick(&voiced);
                }
                let woke = backend.last_event().unwrap();
                assert_eq!(woke.reeds_asleep, Some(false));
                assert_eq!(woke.hint, Some("whisperHint.woke"));
                game.says(Says::Next).unwrap();
                // Retries after 3 frames.
                for _ in 0..4 {
                    push_and_tick(&room);
                }
                let retry = backend.last_event().unwrap();
                assert_eq!((retry.scene, retry.take), ("page", Some(whisper_take)));
            }
            for _ in 0..18 {
                let wf = scripted_whisper_frame(&mut seed);
                push_and_tick(&wf);
            }
            game.says(Says::Next).unwrap();
            let done_whisper = backend
                .events
                .lock()
                .unwrap()
                .iter()
                .rev()
                .find(|e| e.scene == "done" && e.take == Some(whisper_take))
                .cloned()
                .unwrap();
            assert_eq!(done_whisper.verdict, Some("slept"));
            assert_eq!(done_whisper.reeds_asleep, Some(true));
            for _ in 0..20 {
                let e = push_and_tick(&room);
                if e.scene == "over" || (e.scene == "page" && e.take == Some(whisper_take + 1)) {
                    break;
                }
            }
        }

        let over = backend.wait_event("whisper over with all 12 takes written", |e| {
            e.scene == "over" && e.outcome.as_ref().is_some_and(|o| o.writing == 0)
        });
        assert_eq!(over.round, GameRound::Whisper);
        assert!(backend.current_mic().is_closed());
        assert_eq!(backend.speaker_opens.load(Ordering::SeqCst), 0);
        assert_eq!(game.over_the_goose(), None);
        // next_game_story preference belongs to the noise round only.
        assert_eq!(dictation.preferences().get().next_game_story, 0);

        let outcome = over.outcome.as_ref().unwrap();
        assert_eq!(outcome.slept, Some(6));
        assert_eq!(outcome.total_pages, Some(6));
        assert_eq!(outcome.spoken_done, Some(6));
        assert_eq!(outcome.whispered_done, Some(6));
        assert_eq!(outcome.unwritten, 0);
        assert!(
            outcome.whisper_words_caught.unwrap_or(0) >= 10,
            "bonus caught words: {:?}",
            outcome.whisper_words_caught
        );
        // Take 1 had 0 ASR words yet stayed `slept` with full height!
        assert_eq!(over.lines[1].verdict, "slept");
        assert!(over.lines[1].height >= 0.9);
        assert_eq!(over.lines[1].delivery, Some("whispered"));

        // Verify paired in-memory TakeMarks: 12 takes = 6 spoken/whispered pairs.
        let marks = game.kept_marks();
        assert_eq!(marks.len(), 12);
        for (i, mark) in marks.iter().enumerate() {
            assert_eq!(mark.round, ramble_game::RoundKind::Whisper);
            assert_eq!(mark.pair_id.as_deref(), Some(mark.page_id.as_str()));
            assert_eq!(mark.languages, vec!["en"]);
            assert!(mark.voicing_ratio.is_some());
            if i % 2 == 0 {
                assert_eq!(mark.delivery, ramble_game::Delivery::Spoken);
                assert!(mark.file_stem().ends_with(".spoken"));
            } else {
                assert_eq!(mark.delivery, ramble_game::Delivery::Whispered);
                assert!(mark.file_stem().ends_with(".whispered"));
                assert_eq!(mark.pair_id, marks[i - 1].pair_id);
            }
            assert!(mark.to_json().contains("\"round\":\"whisper\""));
        }

        // Verify JSON wire shape matches `whisperViewOf` expectations.
        let json = serde_json::to_value(&over).unwrap();
        assert_eq!(json["round"], "whisper");
        assert_eq!(json["outcome"]["slept"], 6);
        assert_eq!(json["outcome"]["totalPages"], 6);

        // Privacy: nothing went to History, stats, dictionary, clipboard, or disk.
        assert!(dictation.history().load().is_empty());
        assert_eq!(dictation.roadmap().numbers().words, 0);
        assert!(!root.join("History").exists());
        assert!(!root.join("Takes").exists());

        game.leave();
        assert!(game.kept_marks().is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Full 6-page Two Languages round with scripted audio: gated on bilingual
    /// languages, scores both halves and language switches, attaches exact
    /// switch offsets to in-memory `TakeMark`s, opens no speaker, and leaves no trace.
    #[test]
    fn two_languages_round_gates_pairs_scores_switches_and_leaves_no_trace() {
        let room = [0.0005_f32; FRAME_SAMPLES];
        let voiced = scripted_voiced_frame();

        let (root, dictation) = test_dictation("two-languages-round");
        let en_ru = vec!["en-US".to_owned(), "ru-RU".to_owned()];
        let set = round_story_for("en", &en_ru, GameRound::TwoLanguages, Some(0), 0).unwrap();
        let pages = set.pages.clone();
        let pages_for_write = pages.clone();
        let page_counter = Arc::new(AtomicUsize::new(0));
        let counter_for_write = Arc::clone(&page_counter);

        let backend = TestBackend::with_dictation(
            Arc::clone(&dictation),
            Box::new(move |_, uid| {
                assert_eq!(uid, Some("test-mic"));
                let idx = counter_for_write.fetch_add(1, Ordering::SeqCst);
                let text = &pages_for_write[idx];
                Ok((text.to_lowercase(), text.clone()))
            }),
            Box::new(|_| unreachable!("two languages round never runs over_the_goose")),
        );
        let backend = Arc::new(TestBackend {
            tick: Duration::from_secs(3_600),
            ..Arc::try_unwrap(backend).ok().unwrap()
        });
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);

        // Refused when fewer than two supported languages are among the person's.
        for disallowed in [
            vec![],
            vec!["en-US".to_owned()],
            vec!["ru-RU".to_owned()],
            vec!["en-US".to_owned(), "en-GB".to_owned()],
            vec!["ru-RU".to_owned(), "de-DE".to_owned()],
            vec!["en-US".to_owned(), "de-DE".to_owned()],
        ] {
            assert!(round_story_for("en", &disallowed, GameRound::TwoLanguages, None, 0).is_err());
            assert!(game
                .start_round("en", &disallowed, GameRound::TwoLanguages, 0)
                .is_err());
        }
        assert!(backend.mics.lock().unwrap().is_empty());
        assert_eq!(backend.speaker_opens.load(Ordering::SeqCst), 0);

        game.start_round("en", &en_ru, GameRound::TwoLanguages, 0)
            .unwrap();
        assert_eq!(backend.speaker_opens.load(Ordering::SeqCst), 0);

        let push_and_tick = |samples: &[f32]| {
            backend.current_mic().push(samples);
            let _ = game.tick(1, 1);
            backend.last_event().unwrap()
        };

        let ev = push_and_tick(&room.repeat(42));
        assert_eq!(ev.round, GameRound::TwoLanguages);
        assert_eq!(ev.scene, "page");
        assert_eq!(ev.page, 0);
        assert_eq!(ev.of, 6);
        assert_eq!(ev.from.as_deref(), Some("en"));
        assert_eq!(ev.to.as_deref(), Some("ru"));
        assert!(ev.switch_word.is_some());

        for page_idx in 0..6 {
            let now = backend.last_event().unwrap();
            assert_eq!((now.scene, now.page), ("page", page_idx));
            // A whole bilingual sentence at the reader's initial pace.
            // A short burst followed by Next correctly asks for a retry.
            push_and_tick(&voiced.repeat(120));
            game.says(Says::Next).unwrap();
            let done = backend.last_event().unwrap();
            assert_eq!((done.scene, done.verdict), ("done", Some("through")));
            for _ in 0..42 {
                let e = push_and_tick(&room);
                if e.scene == "over" || (e.scene == "page" && e.page == page_idx + 1) {
                    break;
                }
            }
        }

        let over = backend.wait_event("two languages over with all pages written", |e| {
            e.scene == "over" && e.outcome.as_ref().is_some_and(|o| o.writing == 0)
        });
        assert_eq!(over.round, GameRound::TwoLanguages);
        assert!(backend.current_mic().is_closed());
        assert_eq!(backend.speaker_opens.load(Ordering::SeqCst), 0);
        assert_eq!(game.over_the_goose(), None);
        assert_eq!(dictation.preferences().get().next_game_story, 0);

        let outcome = over.outcome.as_ref().unwrap();
        assert_eq!(outcome.total_pages, Some(6));
        assert_eq!(outcome.pages_done, Some(6));
        assert_eq!(outcome.switches_followed, Some(6));
        assert_eq!(outcome.unwritten, 0);
        assert_eq!(outcome.understood, outcome.words);
        assert!(outcome.first_words.unwrap_or(0) > 20);
        assert!(outcome.second_words.unwrap_or(0) > 20);
        assert_eq!(outcome.from.as_deref(), Some("en"));
        assert_eq!(outcome.to.as_deref(), Some("ru"));

        let marks = game.kept_marks();
        assert_eq!(marks.len(), 6);
        for (i, mark) in marks.iter().enumerate() {
            assert_eq!(mark.round, ramble_game::RoundKind::TwoLanguages);
            assert_eq!(mark.delivery, ramble_game::Delivery::Spoken);
            assert_eq!(mark.languages, vec!["en", "ru"]);
            assert_eq!(mark.switches.len(), 1);
            let sw = &mark.switches[0];
            assert_eq!((sw.from.as_str(), sw.to.as_str()), ("en", "ru"));
            assert!(pages[i].is_char_boundary(sw.byte_offset));
            assert!(mark.file_stem().contains(".en-ru.w"));
        }

        let json = serde_json::to_value(&over).unwrap();
        assert_eq!(json["round"], "twoLanguages");
        assert_eq!(json["outcome"]["switchesFollowed"], 6);
        assert_eq!(json["outcome"]["totalPages"], 6);

        assert!(dictation.history().load().is_empty());
        assert_eq!(dictation.roadmap().numbers().words, 0);
        assert!(!root.join("History").exists());
        assert!(!root.join("Takes").exists());

        game.leave();
        assert!(game.kept_marks().is_empty());

        // Preference order ru-RU, en-US starts the Russian -> English deck.
        let ru_en = vec!["ru-RU".to_owned(), "en-US".to_owned()];
        game.start_round("ru", &ru_en, GameRound::TwoLanguages, 0)
            .unwrap();
        assert_eq!(backend.last_event().unwrap().from.as_deref(), Some("ru"));
        assert_eq!(backend.last_event().unwrap().to.as_deref(), Some("en"));
        game.leave();
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Interruption checks, pre-click audio ordering, and dictation microphone
    /// handoff work identically in the Whisper and Two Languages rounds.
    #[test]
    fn new_rounds_keep_interruption_safety_and_tail_sound() {
        let room = [0.0005_f32; FRAME_SAMPLES];
        let voiced = scripted_voiced_frame();
        let en_ru = vec!["en-US".to_owned(), "ru-RU".to_owned()];

        for round in [GameRound::Whisper, GameRound::TwoLanguages] {
            // Lost mic before Next halts instead of finishing the page.
            let (write, written) = mpsc::channel();
            let backend = TestBackend::new(
                Box::new(move |sound, _| {
                    write.send(sound.to_vec()).unwrap();
                    Ok((String::new(), String::new()))
                }),
                Box::new(|_| Ok(String::new())),
            );
            let backend = Arc::new(TestBackend {
                tick: Duration::from_secs(3_600),
                ..Arc::try_unwrap(backend).ok().unwrap()
            });
            let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
            game.start_round("en", &en_ru, round, 0).unwrap();
            backend.current_mic().push(&room.repeat(42));
            assert!(game.tick(1, 1));
            assert_eq!(backend.last_event().unwrap().scene, "page");

            backend.current_mic().push(&voiced.repeat(12));
            assert!(game.tick(1, 1));
            backend.current_mic().lost.store(true, Ordering::SeqCst);
            game.says(Says::Next).unwrap();
            let paused = backend.last_event().unwrap();
            assert_eq!(paused.scene, "paused", "{round:?}");
            assert!(paused.problem.is_some());
            assert!(backend.current_mic().is_closed());
            assert!(written.try_recv().is_err());

            // Resume restarts cleanly, and Next keeps sub-frame tail samples.
            game.says(Says::Resume).unwrap();
            assert_eq!(backend.last_event().unwrap().scene, "room", "{round:?}");
            // Both the halt and the resume retire the previous ticker.
            backend.current_mic().push(&room.repeat(42));
            assert!(!game.tick(1, 1));
            assert!(game.tick(1, 3));
            assert_eq!(backend.last_event().unwrap().scene, "page");
            let reading = voiced.repeat(if round == GameRound::TwoLanguages {
                120
            } else {
                12
            });
            backend.current_mic().push(&reading);
            assert!(game.tick(1, 3));
            let tail = vec![0.125_f32; 300];
            backend.current_mic().push(&tail);
            game.says(Says::Next).unwrap();
            let kept = written.recv_timeout(Duration::from_secs(30)).unwrap();
            assert_eq!(kept.len(), reading.len() + tail.len());
            assert!(
                kept.starts_with(&reading) && kept.ends_with(&tail),
                "{round:?} lost sound"
            );
            assert_eq!(game.kept_marks().len(), 1);
            game.leave();
            assert!(game.kept_marks().is_empty());
        }
    }

    #[test]
    fn another_start_cannot_replace_a_live_or_paused_round() {
        let languages = ["en".into(), "ru".into()];
        let (backend, game) = quiet_game();
        game.start_round("en", &languages, GameRound::Whisper, 0)
            .unwrap();
        let mic = backend.current_mic();
        mic.push(&[0.0; FRAME_SAMPLES * 42]);
        backend.wait_event("spoken page", |e| e.scene == "page");
        mic.push(&scripted_voiced_frame().repeat(20));
        game.says(Says::Next).unwrap();
        let marks = game.kept_marks();
        assert_eq!(marks.len(), 1);
        game.start_round("en", &languages, GameRound::TwoLanguages, 1)
            .unwrap();
        assert!(!mic.is_closed());
        assert_eq!(game.kept_marks(), marks);

        game.halt(None);
        assert!(mic.is_closed());
        game.start("en", 1).unwrap();
        assert_eq!(backend.last_event().unwrap().scene, "paused");
        assert_eq!(backend.speaker_opens.load(Ordering::SeqCst), 0);
        assert_eq!(backend.mics.lock().unwrap().len(), 1);
        game.says(Says::Resume).unwrap();
        let resumed = backend.last_event().unwrap();
        assert_eq!(
            (resumed.take, resumed.delivery),
            (Some(1), Some("whispered"))
        );
        assert_eq!(game.kept_marks(), marks);
        game.leave();
    }

    #[test]
    fn another_start_while_the_speaker_opens_cannot_steal_the_microphone() {
        let (backend, game) = quiet_game();
        let other = Arc::clone(&game);
        *backend.while_opening_speaker.lock().unwrap() = Some(Box::new(move || {
            other.start_round("en", &[], GameRound::Whisper, 0).unwrap();
        }));
        game.start("en", 0).unwrap();
        assert_eq!(backend.last_event().unwrap().round, GameRound::Noise);
        assert_eq!(backend.mics.lock().unwrap().len(), 1);
        game.leave();
        // A failed attempt must not leave the start guard set.
        *backend.fail_open_mic.lock().unwrap() = Some(Line::new("teach.micMissing"));
        assert!(game.start_round("en", &[], GameRound::Whisper, 0).is_err());
        *backend.fail_open_mic.lock().unwrap() = None;
        game.start_round("en", &[], GameRound::Whisper, 0).unwrap();
        assert_eq!(backend.last_event().unwrap().round, GameRound::Whisper);
        game.leave();
    }

    #[test]
    fn leaving_new_rounds_forgets_pending_sound_marks_and_late_words() {
        for round in [GameRound::Whisper, GameRound::TwoLanguages] {
            let languages = ["ru".into(), "en".into()];
            let (entered, waiting) = mpsc::channel();
            let (release, proceed) = mpsc::channel();
            let proceed = Mutex::new(proceed);
            let backend = TestBackend::new(
                Box::new(move |_, _| {
                    entered.send(()).unwrap();
                    proceed
                        .lock()
                        .unwrap()
                        .recv_timeout(Duration::from_secs(10))
                        .unwrap();
                    Ok(("old".into(), String::new()))
                }),
                Box::new(|_| unreachable!()),
            );
            let backend = Arc::new(TestBackend {
                tick: Duration::from_secs(3600),
                ..Arc::try_unwrap(backend).ok().unwrap()
            });
            let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
            game.start_round("ru", &languages, round, 0).unwrap();
            let mic = backend.current_mic();
            let room = [0.0005; FRAME_SAMPLES];
            let voice = scripted_voiced_frame();
            ticks(&backend, &game, &room.repeat(42));
            // An abandoned attempt should never acquire a mark.
            mic.push(&voice.repeat(10));
            game.says(Says::Again).unwrap();
            assert!(game.kept_marks().is_empty());
            ticks(&backend, &game, &room.repeat(3));
            mic.push(&voice.repeat(120));
            game.says(Says::Next).unwrap();
            waiting.recv_timeout(Duration::from_secs(5)).unwrap();
            ticks(&backend, &game, &room.repeat(30));
            assert_eq!(backend.last_event().unwrap().scene, "page");
            if round == GameRound::Whisper {
                let mut seed = 0xaced;
                mic.push(&scripted_whisper_frame(&mut seed).repeat(20));
            } else {
                mic.push(&voice.repeat(120));
            }
            game.says(Says::Next).unwrap();
            let marks = game.kept_marks();
            assert_eq!(marks.len(), 2);
            for (i, mark) in marks.iter().enumerate() {
                let attached = game.unwritten(1, i, |one| one.mark.clone()).unwrap();
                assert_eq!(attached.as_ref(), Some(mark));
                match round {
                    GameRound::Whisper => {
                        assert_eq!(mark.pair_id, marks[0].pair_id);
                        assert!(mark.voicing_ratio.is_some());
                    }
                    GameRound::TwoLanguages => {
                        assert_eq!(mark.languages, languages);
                        assert_eq!(mark.switches.len(), 1);
                        let switch = &mark.switches[0];
                        assert!(switch.byte_offset > switch.char_offset);
                    }
                    GameRound::Noise => unreachable!(),
                }
            }
            let queued = game
                .unwritten(1, 1, |one| Arc::downgrade(&one.sound))
                .unwrap();
            game.leave();
            assert!(mic.is_closed());
            assert!(game.kept_marks().is_empty());
            assert!(queued.upgrade().is_none());

            // The same index in the next visit must not get those words.
            game.start_round("ru", &languages, round, 1).unwrap();
            backend.current_mic().push(&room.repeat(42));
            // Show the new page before clicking. A click from Room must not
            // finish an attempt which started while draining that sound.
            assert!(game.tick(3, 3));
            assert_eq!(backend.last_event().unwrap().scene, "page");
            backend.current_mic().push(&voice.repeat(120));
            game.says(Says::Next).unwrap();
            release.send(()).unwrap();
            waiting.recv_timeout(Duration::from_secs(5)).unwrap();
            let fresh = backend.last_event().unwrap();
            assert_eq!(fresh.lines.len(), 1);
            assert!(fresh.lines[0].understood.is_none());
            release.send(()).unwrap();
            backend.wait_event("fresh words", |e| e.lines[0].understood.is_some());
            game.leave();
        }
    }

    #[test]
    fn a_stalled_microphone_pauses_but_quiet_samples_still_count_time() {
        for round in [GameRound::Whisper, GameRound::TwoLanguages] {
            let backend = TestBackend::new(
                Box::new(|_, _| unreachable!()),
                Box::new(|_| unreachable!()),
            );
            let backend = Arc::new(TestBackend {
                tick: Duration::from_secs(3600),
                ..Arc::try_unwrap(backend).ok().unwrap()
            });
            let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
            game.start_round("en", &["en".into(), "ru".into()], round, 0)
                .unwrap();
            let second = || *backend.clock_offset.lock().unwrap() += Duration::from_secs(1);
            // Give a new headset longer to deliver its first samples.
            for _ in 0..4 {
                second();
                assert!(game.tick(1, 1));
            }
            second();
            assert!(!game.tick(1, 1));
            assert!(backend.current_mic().is_closed());
            assert!(backend.last_event().unwrap().problem.is_some());
            game.says(Says::Resume).unwrap();
            for _ in 0..6 {
                backend.current_mic().push(&[0.0; FRAME_SAMPLES * 20]);
                second();
                assert!(game.tick(1, 3));
            }
            assert_eq!(backend.last_event().unwrap().scene, "page");
            for _ in 0..2 {
                game.says(Says::Next).unwrap();
                backend.current_mic().push(&[0.0; FRAME_SAMPLES * 4]);
                assert!(game.tick(1, 3));
            }
            assert!(game.kept_marks().is_empty());
            assert!(backend.last_event().unwrap().lines.is_empty());
            for _ in 0..2 {
                second();
                assert!(game.tick(1, 3));
            }
            second();
            assert!(!game.tick(1, 3));
            assert_eq!(backend.last_event().unwrap().scene, "paused");
            assert!(backend.current_mic().is_closed());
            game.leave();
        }
    }

    #[test]
    fn hearing_only_one_language_never_earns_a_switch() {
        let pages = two_language_sets("ru", "en").remove(0).pages;
        let first = &pages[0];
        let split = &first.switches[0];
        let heard = first.text[..split.byte_offset].to_owned();
        let cleaned = first.text.clone();
        let backend = TestBackend::new(
            Box::new(move |_, _| Ok((heard.clone(), cleaned.clone()))),
            Box::new(|_| unreachable!()),
        );
        let backend = Arc::new(TestBackend {
            tick: Duration::from_secs(3600),
            ..Arc::try_unwrap(backend).ok().unwrap()
        });
        let game = VoiceGame::new(Arc::clone(&backend) as Arc<dyn GameBackend>);
        game.start_round(
            "en",
            &["ru".into(), "en".into()],
            GameRound::TwoLanguages,
            0,
        )
        .unwrap();
        ticks(&backend, &game, &[0.0; FRAME_SAMPLES * 42]);
        backend
            .current_mic()
            .push(&scripted_voiced_frame().repeat(120));
        game.says(Says::Next).unwrap();
        let result = backend.wait_event("first language", |e| {
            e.lines
                .first()
                .is_some_and(|line| line.followed_switch.is_some())
        });
        let line = &result.lines[0];
        assert_eq!(line.followed_switch, Some(false));
        let (first, second) = line.understood.as_ref().unwrap().split_at(split.word_index);
        assert!(first.iter().all(|&ok| ok));
        assert!(second.iter().all(|&ok| !ok));
        game.leave();
    }

    /// Neither `voice_game.rs` nor `adapters/noise.rs` logs any user or story words.
    #[test]
    fn game_modules_never_log_words() {
        let game_src = include_str!("voice_game.rs");
        let noise_src = include_str!("adapters/noise.rs");
        // Split at #[cfg(test)] to inspect shipping code only.
        let game_ship = game_src.split("#[cfg(test)]").next().unwrap();
        let noise_ship = noise_src.split("#[cfg(test)]").next().unwrap();
        assert!(!game_ship.contains("println!("));
        assert!(!game_ship.contains("eprintln!("));
        assert!(!game_ship.contains("dbg!("));
        // `noise.rs` only logs hardware speaker errors (never any user or story words).
        assert!(!noise_ship.contains("dbg!("));
        for line in noise_ship.lines() {
            if line.contains("println!(") {
                assert!(
                    line.contains("game speaker"),
                    "unexpected log line in noise.rs: {line}"
                );
            }
        }
    }
}
