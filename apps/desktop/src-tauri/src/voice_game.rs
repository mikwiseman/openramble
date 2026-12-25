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
use ramble_game::{Beaten, Effect, Event, Game, Guest, Hint, Scene, Verdict, View};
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

/// What `voice_game_story` returns to the page.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StoryPayload {
    pub index: usize,
    pub count: usize,
    pub id: String,
    pub title: String,
    pub titles: Vec<String>,
    pub pages: Vec<String>,
    pub end: Vec<String>,
    pub words: BTreeMap<String, String>,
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

/// One finished page inside a `voice-game` event.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LinePayload {
    pub verdict: &'static str,
    pub height: f64,
    pub guests: Vec<&'static str>,
    pub understood: Option<Vec<bool>>,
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
}

/// The `voice-game` event payload sent to the main window.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GameEvent {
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

/// Build the payload for `voice_game_story`.
pub fn story_for(language: &str, requested: Option<isize>, next_in_prefs: usize) -> StoryPayload {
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
    StoryPayload {
        index,
        count,
        id: picked.id.clone(),
        title: picked.title.clone(),
        titles: stories.iter().map(|s| s.title.clone()).collect(),
        pages: picked.pages.clone(),
        end: picked.end.clone(),
        words: words_in(language).clone(),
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

/// A page on its way to its words.
struct Unwritten {
    /// At `sample_rate`: that of the microphone first, then the recognizer's.
    sound: Arc<Vec<f32>>,
    sample_rate: u32,
    device_uid: Option<String>,
}

struct GoosePage {
    page: usize,
    understood: usize,
    with_voice: String,
    samples_16k: Arc<Vec<f32>>,
}

struct Run {
    visit: u64,
    story_index: usize,
    story_count: usize,
    game: Game,
    speaker: Arc<dyn Speaker>,
    mic: Option<Box<dyn GameMic>>,
    sample_rate: u32,
    device_uid: Option<String>,
    /// Samples waiting to complete the next 50 ms frame.
    pending_frame: Vec<f32>,
    /// Samples recorded for the currently open page (from `Begin` to `Keep`/`Drop`).
    recording: Option<(usize, Vec<f32>)>,
    /// Pages that wait to be written down, or are.
    writing: BTreeMap<usize, Unwritten>,
    /// Kept goose pages (at most two), held in memory until `leave` or `over_the_goose`.
    goose_pages: Vec<GoosePage>,
    /// Cached answer to `voice_game_over_the_goose` for this run.
    over_the_goose: Option<Option<OverTheGoose>>,
    /// Problem displayed in `Scene::Paused` (for example, a lost microphone).
    problem: Option<Line>,
    last_mono: Instant,
    last_wall: SystemTime,
}

#[derive(Default)]
struct State {
    /// Bumped on every `start` and `leave`. In-flight recognition checks this
    /// and discards its result if the game was left or restarted.
    visit: u64,
    /// Bumped on every `start`, `leave`, `halt`, and `resume`. Stops stale
    /// ticker threads, lost-mic callbacks, and fade-out timers.
    generation: u64,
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

    /// Start a new story in `language`. Closes any previous game first, opens
    /// the microphone and loudspeaker, emits the initial event, and starts the
    /// 50 ms loop.
    pub fn start(self: &Arc<Self>, language: &str, story: isize) -> Result<(), Line> {
        let stories = stories_in(language);
        let count = stories.len();
        let index = story.rem_euclid(count as isize) as usize;
        let (visit, generation, old_run) = {
            let mut state = self.state();
            state.visit += 1;
            state.generation += 1;
            let mut old = state.run.take();
            if let Some(run) = &mut old {
                run.mic = None;
            }
            (state.visit, state.generation, old)
        };
        drop(old_run);

        // A slow loudspeaker must not delay the dictation key.
        let speaker = self.backend.open_speaker(language);
        let mut state = self.state();
        if state.visit != visit {
            return Ok(());
        }
        let mic = if state.generation == generation && !self.backend.microphone_busy() {
            let mic = self.backend.open_mic()?;
            self.arm_mic_lost(mic.as_ref(), visit, generation);
            Some(mic)
        } else {
            None
        };
        let (last_mono, last_wall) = self.backend.clock();
        let mut run = Run {
            visit,
            story_index: index,
            story_count: count,
            game: Game::new(stories[index].pages.clone(), alike_for(language)),
            speaker,
            sample_rate: mic.as_ref().map_or(1, |mic| mic.sample_rate().max(1)),
            device_uid: mic
                .as_ref()
                .and_then(|mic| mic.device_uid())
                .map(str::to_owned),
            mic,
            pending_frame: Vec::new(),
            recording: None,
            writing: BTreeMap::new(),
            goose_pages: Vec::new(),
            over_the_goose: None,
            problem: None,
            last_mono,
            last_wall,
        };
        if run.mic.is_none() {
            self.step(&mut run, Event::Halt);
            self.schedule_suspend(visit, state.generation, 0.0);
        } else {
            self.spawn_ticker(visit, generation);
        }
        self.backend.emit(build_event(&run));
        state.run = Some(run);
        Ok(())
    }

    /// Carry out a command from the page (`again`, `next`, `alone`, `halt`, `resume`).
    pub fn says(self: &Arc<Self>, what: Says) -> Result<(), Line> {
        let event = match what {
            Says::Halt => {
                self.halt(None);
                return Ok(());
            }
            Says::Resume => return self.resume(),
            Says::Again => Event::Again,
            Says::Next => Event::Next,
            Says::Alone => Event::Alone,
        };
        if let Some(run) = self.state().run.as_mut() {
            self.step(run, event);
            self.backend.emit(build_event(run));
        }
        Ok(())
    }

    /// The rules own the fades and decide when a page is kept. Only its
    /// number goes to the writer, so leaving discards all the waiting sound.
    fn step(&self, run: &mut Run, event: Event) {
        for effect in run.game.step(event) {
            match effect {
                Effect::Guests { shares, seconds } => run.speaker.guests(&shares, seconds),
                Effect::Volume { volume, seconds } => run.speaker.volume(volume, seconds),
                Effect::Begin { page } => run.recording = Some((page, Vec::new())),
                Effect::Drop { .. } => run.recording = None,
                Effect::Keep { page } => {
                    let Some((open, samples)) = run.recording.take() else {
                        continue;
                    };
                    debug_assert_eq!(open, page);
                    run.writing.insert(
                        page,
                        Unwritten {
                            sound: Arc::new(samples),
                            sample_rate: run.sample_rate,
                            device_uid: run.device_uid.clone(),
                        },
                    );
                    if self.writer.send((run.visit, page)).is_err() {
                        run.writing.remove(&page);
                        run.game.step(Event::Written { page, words: None });
                    }
                }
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
        match run.game.view().scene {
            Scene::Paused => {}
            // A dictation can also interrupt the longer closing fade.
            Scene::Over => run.speaker.volume(0.0, 0.3),
            _ => {
                self.step(run, Event::Halt);
                run.pending_frame.clear();
                run.mic = None;
                run.problem = problem;
                self.backend.emit(build_event(run));
            }
        }
        self.schedule_suspend(run.visit, state.generation, 0.3);
    }

    fn resume(self: &Arc<Self>) -> Result<(), Line> {
        let _closing = self.closing();
        let (visit, generation, speaker) = {
            let state = self.state();
            let Some(run) = state.run.as_ref() else {
                return Ok(());
            };
            if run.game.view().scene != Scene::Paused || self.backend.microphone_busy() {
                return Ok(());
            }
            (state.visit, state.generation, Arc::clone(&run.speaker))
        };
        speaker.wake();
        let mut state = self.state();
        // Another halt while waking the speakers takes precedence.
        if state.visit != visit || state.generation != generation {
            return Ok(());
        }
        if self.backend.microphone_busy() {
            self.schedule_suspend(visit, generation, 0.0);
            return Ok(());
        }
        let mic = match self.backend.open_mic() {
            Ok(mic) => mic,
            Err(problem) => {
                self.schedule_suspend(visit, generation, 0.0);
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
        self.step(run, Event::Resume);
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
        let mut old = state.run.take();
        if let Some(run) = &mut old {
            run.mic = None;
        }
        drop(state);
        drop(old);
    }

    /// Once at the end of a story: the goose page with the most understood
    /// words, as cleaned text with the person's voice and without it.
    pub fn over_the_goose(&self) -> Option<OverTheGoose> {
        let (visit, page, with_voice) = {
            let mut state = self.state();
            let visit = state.visit;
            let run = state.run.as_mut()?;
            if run.game.view().scene != Scene::Over || !run.writing.is_empty() {
                return None;
            }
            if let Some(cached) = &run.over_the_goose {
                return cached.clone();
            }
            let best = run
                .goose_pages
                .iter()
                .filter(|page| !page.with_voice.trim().is_empty())
                .max_by(|a, b| {
                    a.understood
                        .cmp(&b.understood)
                        .then_with(|| b.page.cmp(&a.page))
                });
            let Some(best) = best else {
                run.over_the_goose = Some(None);
                run.goose_pages.clear();
                return None;
            };
            (visit, best.page, best.with_voice.clone())
        };

        let sound = || {
            let state = self.state();
            let run = state.run.as_ref().filter(|run| run.visit == visit)?;
            let best = run.goose_pages.iter().find(|one| one.page == page)?;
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
            run.over_the_goose = Some(Some(result.clone()));
            run.goose_pages.clear();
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
        if state.visit != visit || state.generation != generation {
            return false;
        }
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
            self.halt_locked(&mut state, problem);
            return false;
        }
        (run.last_mono, run.last_wall) = (now, wall);

        run.pending_frame.extend(mic.drain_samples());
        let frame_samples = (f64::from(run.sample_rate) * ramble_game::FRAME)
            .round()
            .max(1.0) as usize;
        let max_page_samples = run.sample_rate as usize * MAXIMUM_TAKE_SECONDS;
        let mut offset = 0;
        while offset + frame_samples <= run.pending_frame.len() {
            let chunk = &run.pending_frame[offset..offset + frame_samples];
            offset += frame_samples;
            if let Some((_, buf)) = &mut run.recording {
                let room = max_page_samples.saturating_sub(buf.len());
                buf.extend_from_slice(&chunk[..chunk.len().min(room)]);
            }
            let (level, clipped) = frame_stats(chunk);
            let played = run.speaker.played();
            self.step(
                run,
                Event::Frame {
                    level,
                    clipped,
                    played,
                },
            );
            if run.game.view().scene == Scene::Over {
                break;
            }
        }
        run.pending_frame.drain(..offset);
        self.show_progress(run, generation)
    }

    /// Only Frame and Resume can finish a story. Stop the ticker even
    /// when the writer still owes the page a final count.
    fn show_progress(self: &Arc<Self>, run: &mut Run, generation: u64) -> bool {
        let over = run.game.view().scene == Scene::Over;
        if over {
            run.mic = None;
            run.pending_frame.clear();
            self.schedule_suspend(run.visit, generation, 1.2);
            self.backend
                .advance_next_story((run.story_index + 1) % run.story_count);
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
            let _ = run.game.step(Event::Written { page, words });
            let view = run.game.view();
            if let Some(line) = view.lines.get(page) {
                if line.guests.contains(&Guest::Goose) && !cleaned.trim().is_empty() {
                    let understood = line.understood.as_deref().unwrap_or_default();
                    run.goose_pages.push(GoosePage {
                        page,
                        understood: understood.iter().filter(|&&ok| ok).count(),
                        with_voice: cleaned,
                        samples_16k: sound,
                    });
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
                    state.run.as_ref().map(|run| Arc::clone(&run.speaker))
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

fn verdict_name(verdict: Verdict) -> &'static str {
    match verdict {
        Verdict::Through => "through",
        Verdict::Lost => "lost",
    }
}

fn beaten_name(beaten: Beaten) -> &'static str {
    match beaten {
        Beaten::Quiet => "quiet",
        Beaten::Guest(guest) => guest.name(),
    }
}

fn build_event(run: &Run) -> GameEvent {
    let view: View = run.game.view();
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
            loud.insert(g.name(), run.speaker.loud(g));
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
        })
        .collect();
    let outcome = if view.scene == Scene::Over {
        let raw = run.game.outcome();
        let writing = run.writing.len();
        let unwritten = raw.unwritten.saturating_sub(writing);
        Some(OutcomePayload {
            understood: raw.understood,
            words: raw.words,
            unwritten,
            writing,
            beaten: raw.beaten.into_iter().map(Guest::name).collect(),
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
        mics: Mutex<Vec<Arc<FakeMicControl>>>,
        speaker: Arc<FakeSpeaker>,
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
        is_dictating: AtomicBool,
        tick: Duration,
    }

    impl TestBackend {
        fn new(write_fn: WriteFn, without_fn: WithoutFn) -> Arc<Self> {
            Arc::new(Self {
                mics: Mutex::new(Vec::new()),
                speaker: FakeSpeaker::new(TEST_RATE),
                events: Mutex::new(Vec::new()),
                events_cv: Condvar::new(),
                write_fn,
                without_fn,
                dictation: None,
                advanced_to: Mutex::new(Vec::new()),
                clock_offset: Mutex::new(Duration::ZERO),
                fail_open_mic: Mutex::new(None),
                while_opening: Mutex::new(None),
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
            let ctrl = FakeMicControl::new(TEST_RATE);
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
