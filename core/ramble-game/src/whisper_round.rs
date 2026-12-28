//! The Whisper Round ("The sleeping goose"): six pages, each said aloud once, then
//! whispered so that nothing wakes.
//!
//! Scoring is purely acoustic for whispered takes: a whisper never loses
//! because the speech recognizer misses words.

use crate::deck_json;
use crate::loud::{self, Levels, Trouble, FRAME};
use crate::mark::{Delivery, RoundKind, TakeMark};
use crate::rules::{ENOUGH, PACE};
use crate::understood;
use crate::voicing::{self, VoiceState};
use crate::{WHISPER_EN, WHISPER_RU};

/// Language registry for Whisper decks.
/// To add another language, drop `texts/whisper-<lang>.json` beside English and
/// Russian and append `("<lang>", include_str!("../texts/whisper-<lang>.json"))` here.
pub const WHISPER_DECKS: &[(&str, &str)] = &[("en", WHISPER_EN), ("ru", WHISPER_RU)];

const ROOM_SETTLE_FRAMES: usize = 8; // 0.4 s
const ROOM_HEAR_FRAMES: usize = 34; // 1.7 s
const RETRY_WAIT_FRAMES: usize = 3; // 0.15 s
const DONE_MIN_FRAMES: usize = 15; // 0.75 s
const DONE_MAX_FRAMES: usize = 30; // 1.5 s
const DONE_SEEN_FRAMES: usize = 12; // 0.6 s

const ABOVE_SPOKEN_DB: f64 = 8.0;
const ABOVE_WHISPER_DB: f64 = 3.5;
const GAP_QUIET: f64 = 0.35;
const OVER_KNOWN: f64 = 1.05;
const OVER_FRESH: f64 = 1.35;
const GIVEN_UP: f64 = 2.6;
const NUDGE: f64 = 5.0;
const PACE_MIN: f64 = 9.0;
const PACE_MAX: f64 = 24.0;
/// Consecutive voiced frames (~150 ms) that wake the sleeping goose.
const WAKE_CONSECUTIVE: usize = 3;
/// Overall voiced-frame share on a whisper take that wakes the goose.
const WAKE_RATIO: f64 = 0.16;
/// A voice in a whisper is heard within so much of the page read aloud just
/// before. A MacBook hums 30 dB under a voice, as loud as a whisper is, and the
/// hum is as even as a voice: of six real whispers there it woke the goose in
/// one, with this in none.
const VOICE_UNDER_SPOKEN_DB: f64 = 20.0;

/// One page in a Whisper round set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WhisperPage {
    pub id: String,
    pub text: String,
}

/// One 6-page set chosen from a language's 12-page Whisper bank.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WhisperSet {
    pub id: String,
    pub title: String,
    pub language: String,
    pub pages: Vec<WhisperPage>,
}

/// Raw JSON for a language's Whisper deck, or `None` if not yet translated.
pub fn whisper_deck_json(language: &str) -> Option<&'static str> {
    let norm = normalize_lang(language);
    WHISPER_DECKS
        .iter()
        .find(|&&(lang, _)| lang == norm)
        .map(|&(_, json)| json)
}

/// Parsed Whisper sets for `language` (2 sets of 6 pages = 12 pages in English and Russian).
pub fn whisper_sets(language: &str) -> Vec<WhisperSet> {
    let Some(raw) = whisper_deck_json(language) else {
        return Vec::new();
    };
    let Some(root) = deck_json::parse(raw) else {
        return Vec::new();
    };
    root.as_array()
        .iter()
        .filter_map(|item| {
            let id = item.get("id")?.as_str()?.to_owned();
            let title = item.get("title")?.as_str()?.to_owned();
            let lang = item.get("language")?.as_str()?.to_owned();
            let pages = item
                .get("pages")?
                .as_array()
                .iter()
                .filter_map(|p| {
                    Some(WhisperPage {
                        id: p.get("id")?.as_str()?.to_owned(),
                        text: p.get("text")?.as_str()?.to_owned(),
                    })
                })
                .collect();
            Some(WhisperSet {
                id,
                title,
                language: lang,
                pages,
            })
        })
        .collect()
}

fn normalize_lang(tag: &str) -> String {
    tag.split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase()
}

/// Warm outcome of a single take in the Whisper round.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WhisperVerdict {
    /// Said aloud cleanly on the spoken pass.
    Spoken,
    /// Whispered without waking the goose. Never downgraded by missed ASR words.
    Slept,
    /// Voiced speech woke the goose during the whisper pass.
    Woke,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WhisperHint {
    Nudge,
    NudgeWhisper,
    Silent,
    TooClose,
    HeardLittle,
    Woke,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WhisperScene {
    Room,
    Page,
    Done { verdict: WhisperVerdict },
    Paused,
    Over,
}

#[derive(Debug, Clone, PartialEq)]
pub struct WhisperLine {
    pub page: usize,
    pub delivery: Delivery,
    pub verdict: WhisperVerdict,
    pub height: f64,
    pub voicing_ratio: f64,
    pub understood: Option<Vec<bool>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct WhisperView {
    pub scene: WhisperScene,
    /// Current take index `0..of` (two takes per page: spoken then whispered).
    pub take: usize,
    /// Total takes (`pages.len() * 2`, typically 12).
    pub of: usize,
    /// Current story page index `0..pages.len()`.
    pub page: usize,
    pub page_count: usize,
    pub delivery: Delivery,
    /// True while the goose sleeps.
    pub reeds_asleep: bool,
    pub inked: usize,
    pub hint: Option<WhisperHint>,
    pub wind: f64,
    pub lines: Vec<WhisperLine>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WhisperOutcome {
    /// Whispered pages completed without waking the goose.
    pub slept: usize,
    pub total_pages: usize,
    pub spoken_done: usize,
    pub whispered_done: usize,
    /// Bonus count of whispered words the recognizer happened to catch (never penalised).
    pub whisper_words_caught: usize,
    pub spoken_understood: usize,
    pub spoken_words: usize,
    pub unwritten: usize,
}

#[derive(Debug, Clone, PartialEq)]
pub enum WhisperEvent {
    /// Pre-measured 50 ms frame with loudness and voicing classification.
    Frame {
        level: f64,
        clipped: f64,
        voicing: f64,
        is_voiced: bool,
    },
    /// Raw mono PCM frame; classified internally via [`voicing::frame_stats`].
    AudioFrame {
        samples: Vec<f32>,
        sample_rate: u32,
    },
    /// Recognizer finished writing a kept take. Never downgrades a whispered verdict.
    Written {
        take: usize,
        words: Option<String>,
    },
    Again,
    Next,
    Halt,
    Resume,
}

#[derive(Debug, Clone, PartialEq)]
pub enum WhisperEffect {
    Begin { take: usize, mark: TakeMark },
    Keep { take: usize, mark: TakeMark },
    Drop { take: usize },
}

#[derive(Debug, Clone, Copy)]
struct Carry {
    is_second: bool,
    hint: Option<WhisperHint>,
}

#[derive(Debug)]
struct TakeState {
    delivery: Delivery,
    letters: usize,
    words: usize,
    heard: f64,
    still: f64,
    waited: f64,
    levels: Levels,
    clipped_sum: f64,
    active_frames: usize,
    voiced_frames: usize,
    voiced_run: usize,
    max_voiced_run: usize,
    woke: bool,
    is_second: bool,
}

impl TakeState {
    fn new(text: &str, delivery: Delivery, is_second: bool) -> Self {
        Self {
            delivery,
            letters: text.chars().count(),
            words: text.split_whitespace().count(),
            heard: 0.0,
            still: 0.0,
            waited: 0.0,
            levels: Levels::default(),
            clipped_sum: 0.0,
            active_frames: 0,
            voiced_frames: 0,
            voiced_run: 0,
            max_voiced_run: 0,
            woke: false,
            is_second,
        }
    }

    fn part(&self, pace: Option<f64>) -> f64 {
        if self.letters == 0 {
            return 1.0;
        }
        // Whispers tend to be ~15% slower than normal speech.
        let base = pace.unwrap_or(PACE);
        let effective_pace = if self.delivery == Delivery::Whispered {
            base * 0.85
        } else {
            base
        };
        ((self.heard * effective_pace) / self.letters as f64).min(1.0)
    }

    fn inked(&self, pace: Option<f64>) -> usize {
        let count = (self.part(pace) * self.words as f64 + 0.35).floor() as usize;
        count.min(self.words.saturating_sub(1))
    }

    fn voicing_ratio(&self) -> f64 {
        if self.active_frames == 0 {
            0.0
        } else {
            self.voiced_frames as f64 / self.active_frames as f64
        }
    }

    fn is_speech_active(&self) -> bool {
        self.heard > 0.0 && self.still <= GAP_QUIET
    }

    fn read_pace(&self) -> f64 {
        if self.heard <= 0.0 {
            return PACE_MAX;
        }
        (self.letters as f64 / self.heard).clamp(PACE_MIN, PACE_MAX)
    }
}

#[derive(Debug)]
enum Phase {
    RoomSettle {
        left: usize,
    },
    RoomHear {
        heard: Vec<f64>,
    },
    Reading(Box<TakeState>),
    Retry {
        left: usize,
        carry: Carry,
    },
    Done {
        take: usize,
        verdict: WhisperVerdict,
        elapsed: usize,
        written: Option<usize>,
    },
    Paused,
    Over,
}

/// Pure state machine for the Whisper Round.
#[derive(Debug)]
pub struct WhisperGame {
    pages: Vec<WhisperPage>,
    language: String,
    alike: Vec<(String, String)>,
    take: usize,
    room: f64,
    pace: Option<f64>,
    paces: Vec<f64>,
    /// How loud the last page was read aloud, in dB.
    spoken: Option<f64>,
    over: f64,
    inked: usize,
    hint: Option<WhisperHint>,
    lines: Vec<WhisperLine>,
    phase: Phase,
}

impl WhisperGame {
    pub fn new(
        pages: Vec<WhisperPage>,
        language: String,
        alike: Vec<(String, String)>,
    ) -> WhisperGame {
        let phase = if pages.is_empty() {
            Phase::Over
        } else {
            Phase::RoomSettle {
                left: ROOM_SETTLE_FRAMES,
            }
        };
        WhisperGame {
            pages,
            language,
            alike,
            take: 0,
            room: -65.0,
            pace: None,
            paces: Vec::new(),
            spoken: None,
            over: 0.0,
            inked: 0,
            hint: None,
            lines: Vec::new(),
            phase,
        }
    }

    fn total_takes(&self) -> usize {
        self.pages.len() * 2
    }

    fn delivery_of(take: usize) -> Delivery {
        if take % 2 == 0 {
            Delivery::Spoken
        } else {
            Delivery::Whispered
        }
    }

    fn page_of(&self, take: usize) -> usize {
        (take / 2).min(self.pages.len().saturating_sub(1))
    }

    fn mark_for(&self, take: usize, voicing_ratio: Option<f64>) -> TakeMark {
        let page = &self.pages[self.page_of(take)];
        TakeMark {
            round: RoundKind::Whisper,
            page_id: page.id.clone(),
            pair_id: Some(page.id.clone()),
            delivery: Self::delivery_of(take),
            languages: vec![self.language.clone()],
            switches: Vec::new(),
            voicing_ratio,
        }
    }

    pub fn step(&mut self, event: WhisperEvent) -> Vec<WhisperEffect> {
        let mut effects = Vec::new();
        match event {
            WhisperEvent::Frame {
                level,
                clipped,
                voicing,
                is_voiced,
            } => {
                let voice = if voicing::below_silence_floor(level) {
                    VoiceState::Silent
                } else if is_voiced {
                    VoiceState::Voiced
                } else {
                    VoiceState::Whispered
                };
                self.on_frame(level, clipped, voicing, voice, &mut effects);
            }
            WhisperEvent::AudioFrame {
                samples,
                sample_rate,
            } => {
                let (level, clipped, out) = voicing::frame_stats(&samples, sample_rate);
                self.on_frame(level, clipped, out.voicing, out.state, &mut effects);
            }
            WhisperEvent::Written { take, words } => self.on_written(take, words),
            WhisperEvent::Again => self.on_again(&mut effects),
            WhisperEvent::Next => self.on_next(&mut effects),
            WhisperEvent::Halt => self.on_halt(&mut effects),
            WhisperEvent::Resume => self.on_resume(&mut effects),
        }
        effects
    }

    pub fn view(&self) -> WhisperView {
        let (scene, take, reeds_asleep) = match &self.phase {
            Phase::RoomSettle { .. } | Phase::RoomHear { .. } => {
                (WhisperScene::Room, self.take, true)
            }
            Phase::Reading(state) => (
                WhisperScene::Page,
                self.take,
                state.delivery == Delivery::Whispered && !state.woke,
            ),
            Phase::Retry { .. } => (
                WhisperScene::Page,
                self.take,
                Self::delivery_of(self.take) == Delivery::Whispered,
            ),
            Phase::Done { take, verdict, .. } => (
                WhisperScene::Done { verdict: *verdict },
                *take,
                *verdict == WhisperVerdict::Slept,
            ),
            Phase::Paused => (
                WhisperScene::Paused,
                self.take,
                Self::delivery_of(self.take) == Delivery::Whispered,
            ),
            Phase::Over => (WhisperScene::Over, self.total_takes(), true),
        };
        let page = if self.pages.is_empty() {
            0
        } else {
            self.page_of(take)
        };
        WhisperView {
            scene,
            take,
            of: self.total_takes(),
            page,
            page_count: self.pages.len(),
            delivery: Self::delivery_of(take.min(self.total_takes().saturating_sub(1))),
            reeds_asleep,
            inked: self.inked,
            hint: self.hint,
            wind: self.over,
            lines: self.lines.clone(),
        }
    }

    pub fn outcome(&self) -> WhisperOutcome {
        let mut slept = 0;
        let mut spoken_done = 0;
        let mut whispered_done = 0;
        let mut whisper_words_caught = 0;
        let mut spoken_understood = 0;
        let mut spoken_words = 0;
        let mut unwritten = 0;

        for line in &self.lines {
            match line.delivery {
                Delivery::Spoken => {
                    spoken_done += 1;
                    if let Some(bits) = &line.understood {
                        spoken_understood += bits.iter().filter(|&&ok| ok).count();
                        spoken_words += bits.len();
                    } else {
                        unwritten += 1;
                    }
                }
                Delivery::Whispered => {
                    whispered_done += 1;
                    if line.verdict == WhisperVerdict::Slept {
                        slept += 1;
                    }
                    if let Some(bits) = &line.understood {
                        whisper_words_caught += bits.iter().filter(|&&ok| ok).count();
                    }
                }
            }
        }

        WhisperOutcome {
            slept,
            total_pages: self.pages.len(),
            spoken_done,
            whispered_done,
            whisper_words_caught,
            spoken_understood,
            spoken_words,
            unwritten,
        }
    }

    fn on_frame(
        &mut self,
        level: f64,
        clipped: f64,
        voicing_score: f64,
        voice: VoiceState,
        effects: &mut Vec<WhisperEffect>,
    ) {
        if matches!(self.phase, Phase::Paused | Phase::Over) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        match phase {
            Phase::RoomSettle { left } => {
                let left = left.saturating_sub(1);
                if left == 0 {
                    self.phase = Phase::RoomHear {
                        heard: Vec::with_capacity(ROOM_HEAR_FRAMES),
                    };
                } else {
                    self.phase = Phase::RoomSettle { left };
                }
            }
            Phase::RoomHear { mut heard } => {
                heard.push(level);
                if heard.len() >= ROOM_HEAR_FRAMES {
                    self.room = loud::percentile(&heard, 0.5);
                    self.enter_take(
                        Carry {
                            is_second: false,
                            hint: None,
                        },
                        effects,
                    );
                } else {
                    self.phase = Phase::RoomHear { heard };
                }
            }
            Phase::Reading(state) => {
                self.step_reading(*state, level, clipped, voicing_score, voice, effects)
            }
            Phase::Retry { left, carry } => {
                let left = left.saturating_sub(1);
                if left == 0 {
                    self.enter_take(carry, effects);
                } else {
                    self.phase = Phase::Retry { left, carry };
                }
            }
            Phase::Done {
                take,
                verdict,
                elapsed,
                written,
            } => {
                let elapsed = elapsed + 1;
                // Whisper takes never wait long for ASR because ASR doesn't score them.
                let is_whisper_take = Self::delivery_of(take) == Delivery::Whispered;
                let until = if is_whisper_take {
                    DONE_MIN_FRAMES
                } else {
                    written.map_or(DONE_MAX_FRAMES, |at| {
                        DONE_MIN_FRAMES.max(at + DONE_SEEN_FRAMES)
                    })
                };
                if elapsed >= until {
                    self.take = take + 1;
                    if self.take >= self.total_takes() {
                        self.finish_round();
                    } else {
                        self.enter_take(
                            Carry {
                                is_second: false,
                                hint: None,
                            },
                            effects,
                        );
                    }
                } else {
                    self.phase = Phase::Done {
                        take,
                        verdict,
                        elapsed,
                        written,
                    };
                }
            }
            Phase::Paused | Phase::Over => {
                self.phase = phase;
            }
        }
    }

    fn step_reading(
        &mut self,
        mut state: TakeState,
        level: f64,
        clipped: f64,
        voicing_score: f64,
        voice: VoiceState,
        effects: &mut Vec<WhisperEffect>,
    ) {
        state.levels.add(level);
        state.clipped_sum += clipped;
        state.waited += FRAME;

        let threshold = if state.delivery == Delivery::Spoken {
            ABOVE_SPOKEN_DB
        } else {
            ABOVE_WHISPER_DB
        };
        let above = level - self.room;
        // After a muted room even the microphone's noise floor may
        // clear the relative threshold. Silence is not a whisper.
        let active = voice != VoiceState::Silent && above >= threshold;

        if active {
            let carried = if state.heard > 0.0 && state.still <= GAP_QUIET {
                state.still
            } else {
                0.0
            };
            state.heard += FRAME + carried;
            state.still = 0.0;
            state.active_frames += 1;
            let is_room = state.delivery == Delivery::Whispered
                && self
                    .spoken
                    .is_some_and(|spoken| level < spoken - VOICE_UNDER_SPOKEN_DB);
            if voice == VoiceState::Voiced && !is_room {
                state.voiced_frames += 1;
                state.voiced_run += 1;
                if state.voiced_run > state.max_voiced_run {
                    state.max_voiced_run = state.voiced_run;
                }
            } else {
                state.voiced_run = 0;
            }

            if state.delivery == Delivery::Whispered {
                let ratio_woke = state.active_frames >= 10 && state.voicing_ratio() >= WAKE_RATIO;
                if state.max_voiced_run >= WAKE_CONSECUTIVE || ratio_woke {
                    state.woke = true;
                    self.hint = Some(WhisperHint::Woke);
                }
            }
        } else {
            state.still += FRAME;
            state.voiced_run = 0;
        }

        // Visual wind: during whisper pass reeds stay calm unless woken!
        let target_wind = if state.delivery == Delivery::Whispered {
            if state.woke && active {
                (voicing_score.clamp(0.0, 1.0) * 0.7).max(0.25)
            } else if active {
                0.04
            } else {
                0.0
            }
        } else if state.is_speech_active() {
            (above / 24.0).clamp(0.0, 1.0)
        } else {
            0.0
        };
        self.over = if target_wind > self.over {
            target_wind
        } else {
            self.over * 0.82
        };
        self.inked = self.inked.max(state.inked(self.pace));

        if state.waited > NUDGE && state.heard < 0.4 && !state.is_speech_active() {
            self.hint = Some(if state.delivery == Delivery::Whispered {
                WhisperHint::NudgeWhisper
            } else {
                WhisperHint::Nudge
            });
        } else if state.is_speech_active() && !state.woke {
            self.hint = None;
        }

        let over_gap = if self.pace.is_some() {
            OVER_KNOWN
        } else {
            OVER_FRESH
        };
        let done_by_part =
            state.heard >= 0.4 && state.part(self.pace) >= ENOUGH && state.still >= over_gap;
        let done_by_timeout = state.heard >= 0.4 && state.still >= GIVEN_UP;
        if done_by_part || done_by_timeout {
            self.finish_take(state, effects);
        } else {
            self.phase = Phase::Reading(Box::new(state));
        }
    }

    fn finish_take(&mut self, state: TakeState, effects: &mut Vec<WhisperEffect>) {
        self.over = 0.0;
        let measured = state.levels.measure();
        let peaks = if state.levels.is_empty() {
            0.0
        } else {
            state.clipped_sum / state.levels.len() as f64
        };
        let wrong = if state.delivery == Delivery::Spoken {
            loud::trouble(measured, peaks, "")
        } else if measured.voice <= -95.0 {
            Some(Trouble::Silent)
        } else if peaks > 0.001 {
            Some(Trouble::Close)
        } else {
            None
        };
        // Next may end a short reading, but it cannot supply a missing
        // half of the pair. Keep the retry for when somebody speaks.
        let empty = state.active_frames == 0;
        let bad_mic = matches!(wrong, Some(Trouble::Silent | Trouble::Close));

        let should_retry_woke =
            state.delivery == Delivery::Whispered && state.woke && !state.is_second;
        let should_retry_bad = empty || (!state.is_second && bad_mic);

        if should_retry_woke || should_retry_bad {
            effects.push(WhisperEffect::Drop { take: self.take });
            self.inked = 0;
            let retry_hint = if should_retry_woke {
                Some(WhisperHint::Woke)
            } else {
                match wrong {
                    Some(Trouble::Silent) => Some(WhisperHint::Silent),
                    Some(Trouble::Close) => Some(WhisperHint::TooClose),
                    _ => Some(WhisperHint::HeardLittle),
                }
            };
            self.hint = retry_hint;
            self.phase = Phase::Retry {
                left: RETRY_WAIT_FRAMES,
                carry: Carry {
                    is_second: state.is_second || !empty,
                    hint: retry_hint,
                },
            };
            return;
        }

        let ratio = state.voicing_ratio();
        let mark = self.mark_for(self.take, Some(ratio));
        effects.push(WhisperEffect::Keep {
            take: self.take,
            mark,
        });

        let (verdict, height) = match state.delivery {
            Delivery::Spoken => {
                if state.heard >= 0.4 {
                    self.spoken = Some(measured.voice);
                    self.paces.push(state.read_pace());
                    let recent = &self.paces[self.paces.len().saturating_sub(4)..];
                    self.pace = Some(loud::percentile(recent, 0.5));
                }
                (WhisperVerdict::Spoken, 0.85)
            }
            Delivery::Whispered => {
                if state.woke {
                    (WhisperVerdict::Woke, 0.45)
                } else {
                    (WhisperVerdict::Slept, 0.92)
                }
            }
        };

        self.lines.push(WhisperLine {
            page: self.page_of(self.take),
            delivery: state.delivery,
            verdict,
            height,
            voicing_ratio: ratio,
            understood: None,
        });
        self.inked = state.words;
        self.hint = None;
        self.phase = Phase::Done {
            take: self.take,
            verdict,
            elapsed: 0,
            written: None,
        };
    }

    fn on_written(&mut self, take: usize, words: Option<String>) {
        if take >= self.lines.len() {
            return;
        }
        let has_words = words.is_some();
        if let Some(written) = words {
            let page_text = &self.pages[self.lines[take].page].text;
            let alike: Vec<(&str, &str)> = self
                .alike
                .iter()
                .map(|(a, b)| (a.as_str(), b.as_str()))
                .collect();
            let bits = understood::understood(page_text, &written, &alike);
            // Spoken takes reflect understood share in reed height;
            // whispered takes NEVER lose height or verdict on missed ASR words!
            if self.lines[take].delivery == Delivery::Spoken && !bits.is_empty() {
                let share = bits.iter().filter(|&&ok| ok).count() as f64 / bits.len() as f64;
                self.lines[take].height = share.max(0.25);
            }
            self.lines[take].understood = Some(bits);
        }
        if let Phase::Done {
            take: done_take,
            elapsed,
            written,
            ..
        } = &mut self.phase
        {
            if *done_take == take {
                written.get_or_insert(if has_words { *elapsed } else { 0 });
            }
        }
    }

    fn on_again(&mut self, effects: &mut Vec<WhisperEffect>) {
        let is_second = match &self.phase {
            Phase::Reading(state) => state.is_second,
            _ => return,
        };
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        effects.push(WhisperEffect::Drop { take: self.take });
        self.phase = Phase::Retry {
            left: RETRY_WAIT_FRAMES,
            carry: Carry {
                is_second,
                hint: None,
            },
        };
    }

    fn on_next(&mut self, effects: &mut Vec<WhisperEffect>) {
        if !matches!(self.phase, Phase::Reading(_)) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        if let Phase::Reading(state) = phase {
            self.finish_take(*state, effects);
        }
    }

    fn on_halt(&mut self, effects: &mut Vec<WhisperEffect>) {
        if matches!(self.phase, Phase::Over | Phase::Paused) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        match phase {
            Phase::Reading(_) => effects.push(WhisperEffect::Drop { take: self.take }),
            Phase::Done { take, .. } => {
                self.take = take + 1;
            }
            _ => {}
        }
    }

    fn on_resume(&mut self, effects: &mut Vec<WhisperEffect>) {
        if !matches!(self.phase, Phase::Paused) {
            return;
        }
        if self.take >= self.total_takes() {
            self.finish_round();
            return;
        }
        if self.take == 0 {
            self.phase = Phase::RoomSettle {
                left: ROOM_SETTLE_FRAMES,
            };
        } else {
            self.enter_take(
                Carry {
                    is_second: false,
                    hint: None,
                },
                effects,
            );
        }
    }

    fn enter_take(&mut self, carry: Carry, effects: &mut Vec<WhisperEffect>) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = carry.hint;
        let delivery = Self::delivery_of(self.take);
        let text = &self.pages[self.page_of(self.take)].text;
        let mark = self.mark_for(self.take, None);
        effects.push(WhisperEffect::Begin {
            take: self.take,
            mark,
        });
        self.phase = Phase::Reading(Box::new(TakeState::new(text, delivery, carry.is_second)));
    }

    fn finish_round(&mut self) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        self.phase = Phase::Over;
    }
}
