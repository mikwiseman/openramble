//! The whole game as one machine: events in, effects out.

use std::collections::VecDeque;

use crate::loud::{self, Levels, Trouble};
pub use crate::rules::BEATEN;
use crate::rules::{self, Reader};
use crate::{Beaten, Guest, Hint, Line, Outcome, Scene, Verdict, View};

/// The loudness of a noise loop at full volume, in dB: all of them are made alike.
const FULL: f64 = -17.0;
/// What the microphone is taken to hear of a guest before anybody measured it.
const FIRST_VOLUME: f64 = 0.14;
/// Sound needs so long from here to a loudspeaker and back, in frames.
const LATE: usize = 9;
/// Nobody reads for so many seconds: the page asks again.
const NUDGE: f64 = 5.0;
/// A guest who is too quiet is waited for so long, in seconds.
const PATIENCE: f64 = 8.0;

const FADE_GUESTS: f64 = 0.5;
const FADE_VOLUME: f64 = 0.15;
const FADE_HALT: f64 = 0.3;
const FADE_OVER: f64 = 1.2;

// Timers counted in frames (1 frame = 0.05 s).
const ROOM_SETTLE_FRAMES: usize = 8; // 0.4 s
const ROOM_HEAR_FRAMES: usize = 34; // 1.7 s
const COMES_WAIT_FRAMES: usize = 22; // 1.1 s
const COMES_HEAR_FRAMES: usize = 12; // 0.6 s
const COMES_SETTLE_FRAMES: usize = 5; // 0.25 s
const COMES_WAY_FRAMES: usize = 14; // 0.7 s
const MISSING_WINDOW_FRAMES: usize = 14; // 0.7 s
const MISSING_MIN_FRAMES: usize = 10;
const MISSING_POLL_FRAMES: usize = 4; // 0.2 s
const GONE_WINDOW_FRAMES: usize = 24; // 1.2 s
const GONE_MIN_FRAMES: usize = 20;
const GONE_AWAY_FRAMES: usize = 12; // 0.6 s
const RETRY_WAIT_FRAMES: usize = 3; // 0.15 s
const DONE_MIN_FRAMES: usize = 15; // 0.75 s
/// So long the next page waits for Ramble's words.
const DONE_MAX_FRAMES: usize = 30; // 1.5 s
/// So long they can be seen once they have come.
const DONE_SEEN_FRAMES: usize = 12; // 0.6 s

#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    /// One FRAME of sound went by while the microphone is open.
    Frame {
        /// What the microphone heard, in dB.
        level: f64,
        /// The part of its samples at the end of the scale, 0...1.
        clipped: f64,
        /// How loud the guests were in what was handed to the loudspeaker in
        /// this frame, in dB, volume included. -120 for silence.
        played: f64,
    },
    /// Ramble has written the page that was kept. `None`: it could not.
    Written {
        page: usize,
        words: Option<String>,
    },
    Again,
    Next,
    /// "Go on without noise".
    Alone,
    /// The microphone went away, a dictation began, or the person paused.
    Halt,
    /// The microphone is open again.
    Resume,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Effect {
    /// These make noise from now on, each with its share (see `rules::shares`),
    /// faded in or out over so many seconds. Empty: nobody.
    Guests {
        shares: Vec<(Guest, f64)>,
        seconds: f64,
    },
    /// The loudness of all together, 0...1, reached within so many seconds.
    Volume { volume: f64, seconds: f64 },
    /// From the next frame on the sound of the microphone belongs to this page.
    Begin { page: usize },
    /// The page was read: write it down, then say `Written`.
    Keep { page: usize },
    /// Its sound is thrown away: it is read again.
    Drop { page: usize },
}

#[derive(Debug, Clone, Copy)]
struct PageCarry {
    is_second: bool,
    hint: Option<Hint>,
}

#[derive(Debug)]
enum ComesStage {
    Wait { left: usize },
    Hear { heard: Vec<f64> },
    Settle { left: usize },
    Way { from: Vec<f64>, to: Vec<f64> },
}

#[derive(Debug)]
struct ComesState {
    guest: Guest,
    beaten: Option<Beaten>,
    volume: f64,
    waited: f64,
    turn: usize,
    stage: ComesStage,
    carry: PageCarry,
}

#[derive(Debug)]
enum MissingOrigin {
    Comes { state: ComesState, next_volume: f64 },
    Page { carry: PageCarry },
}

#[derive(Debug)]
struct ReadingState {
    reader: Reader,
    levels: Levels,
    clipped_sum: f64,
    heard: VecDeque<f64>,
    wanted: VecDeque<f64>,
    away: usize,
    is_second: bool,
    retry_hint: Option<Hint>,
}

#[derive(Debug)]
enum Phase {
    RoomSettle {
        left: usize,
    },
    RoomHear {
        heard: Vec<f64>,
    },
    Comes(ComesState),
    Missing {
        guest: Guest,
        heard: VecDeque<f64>,
        ticks: usize,
        origin: Box<MissingOrigin>,
    },
    PageReading(Box<ReadingState>),
    PageRetry {
        left: usize,
        carry: PageCarry,
    },
    Done {
        page: usize,
        verdict: Verdict,
        elapsed: usize,
        /// When the words came, by `elapsed`.
        written: Option<usize>,
    },
    Paused,
    Over,
}

#[derive(Debug)]
pub struct Game {
    pages: Vec<String>,
    alike: Vec<(String, String)>,
    at: usize,
    room: f64,
    voice: Option<f64>,
    way: Option<f64>,
    pace: Option<f64>,
    is_alone: bool,
    over: f64,
    inked: usize,
    hint: Option<Hint>,
    shown_guests: Vec<Guest>,
    played: VecDeque<f64>,
    voices: Vec<f64>,
    paces: Vec<f64>,
    lines: Vec<Line>,
    phase: Phase,
}

impl Game {
    /// `pages` are the pages of a story. The first frame may follow at once.
    pub fn new(pages: Vec<String>, alike: Vec<(String, String)>) -> Game {
        let phase = if pages.is_empty() {
            Phase::Over
        } else {
            Phase::RoomSettle {
                left: ROOM_SETTLE_FRAMES,
            }
        };
        Game {
            pages,
            alike,
            at: 0,
            room: -70.0,
            voice: None,
            way: None,
            pace: None,
            is_alone: false,
            over: 0.0,
            inked: 0,
            hint: None,
            shown_guests: Vec::new(),
            played: VecDeque::with_capacity(LATE),
            voices: Vec::new(),
            paces: Vec::new(),
            lines: Vec::new(),
            phase,
        }
    }

    pub fn step(&mut self, event: Event) -> Vec<Effect> {
        let mut effects = Vec::new();
        match event {
            Event::Frame {
                level,
                clipped,
                played,
            } => self.on_frame(level, clipped, played, &mut effects),
            Event::Written { page, words } => self.on_written(page, words),
            Event::Again => self.on_again(&mut effects),
            Event::Next => self.on_next(&mut effects),
            Event::Alone => self.on_alone(&mut effects),
            Event::Halt => self.on_halt(&mut effects),
            Event::Resume => self.on_resume(&mut effects),
        }
        effects
    }

    pub fn view(&self) -> View {
        let (scene, page, is_noisy) = match &self.phase {
            Phase::RoomSettle { .. } | Phase::RoomHear { .. } => (Scene::Room, self.at, false),
            Phase::Comes(state) => (
                Scene::Comes {
                    guest: state.guest,
                    beaten: state.beaten,
                },
                self.at,
                true,
            ),
            Phase::Missing { guest, .. } => (Scene::Missing { guest: *guest }, self.at, true),
            Phase::PageReading(_) | Phase::PageRetry { .. } => {
                (Scene::Page, self.at, !self.active_guests().is_empty())
            }
            Phase::Done { page, verdict, .. } => (
                Scene::Done { verdict: *verdict },
                *page,
                !self.is_alone && !rules::guests_at(*page).is_empty(),
            ),
            Phase::Paused => (Scene::Paused, self.at, false),
            Phase::Over => (Scene::Over, self.pages.len(), false),
        };
        View {
            scene,
            page,
            of: self.pages.len(),
            guests: self.shown_guests.clone(),
            is_noisy,
            inked: self.inked,
            hint: self.hint,
            wind: self.over,
            lines: self.lines.clone(),
        }
    }

    /// What is known so far. Whole once the scene is `Over` and nothing is being written.
    pub fn outcome(&self) -> Outcome {
        let mut understood = 0;
        let mut words = 0;
        let mut unwritten = 0;
        for line in &self.lines {
            if let Some(bits) = &line.understood {
                understood += bits.iter().filter(|&&ok| ok).count();
                words += bits.len();
            } else {
                unwritten += 1;
            }
        }
        let beaten = Guest::ALL
            .into_iter()
            .filter(|&guest| self.is_guest_beaten(guest))
            .collect();
        Outcome {
            understood,
            words,
            unwritten,
            beaten,
        }
    }

    pub fn is_guest_beaten(&self, guest: Guest) -> bool {
        let mut got = 0usize;
        let mut total = 0usize;
        for (page, line) in self.lines.iter().enumerate() {
            if line.guests.last() != Some(&guest) {
                continue;
            }
            let (page_got, page_total) = self.page_credit(page, line);
            got += page_got;
            total += page_total;
        }
        total > 0 && (got as f64 / total as f64) >= BEATEN
    }

    fn page_credit(&self, page: usize, line: &Line) -> (usize, usize) {
        if let Some(bits) = &line.understood {
            let got = bits.iter().filter(|&&ok| ok).count();
            (got, bits.len())
        } else {
            let words = self.pages[page].split_whitespace().count();
            let got = if line.verdict == Verdict::Through {
                words
            } else {
                0
            };
            (got, words)
        }
    }

    fn active_guests(&self) -> Vec<Guest> {
        if self.is_alone {
            Vec::new()
        } else {
            rules::guests_at(self.at)
        }
    }

    fn beaten_before(&self, at: usize) -> Option<Beaten> {
        let names = rules::guests_at(at);
        if names.len() >= 2 {
            let previous = names[names.len() - 2];
            self.is_guest_beaten(previous)
                .then_some(Beaten::Guest(previous))
        } else {
            let end = rules::PAGES.min(self.lines.len());
            let mut got = 0usize;
            let mut total = 0usize;
            for page in 0..end {
                let (page_got, page_total) = self.page_credit(page, &self.lines[page]);
                got += page_got;
                total += page_total;
            }
            (total > 0 && (got as f64 / total as f64) >= BEATEN).then_some(Beaten::Quiet)
        }
    }

    fn push_played(&mut self, played: f64) {
        if self.played.len() == LATE {
            self.played.pop_front();
        }
        self.played.push_back(played);
    }

    fn on_frame(&mut self, level: f64, clipped: f64, played: f64, effects: &mut Vec<Effect>) {
        if matches!(self.phase, Phase::Paused | Phase::Over) {
            return;
        }
        self.push_played(played);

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
                    self.advance_to_page(effects);
                } else {
                    self.phase = Phase::RoomHear { heard };
                }
            }
            Phase::Comes(state) => self.step_comes(state, level, played, effects),
            Phase::Missing {
                guest,
                mut heard,
                mut ticks,
                origin,
            } => {
                if heard.len() == MISSING_WINDOW_FRAMES {
                    heard.pop_front();
                }
                heard.push_back(level);
                ticks += 1;
                if ticks % MISSING_POLL_FRAMES == 0
                    && heard.len() >= MISSING_MIN_FRAMES
                    && loud::mean(heard.make_contiguous()) >= self.room + 5.0
                {
                    match *origin {
                        MissingOrigin::Comes {
                            mut state,
                            next_volume,
                        } => {
                            // Heard again: leave the missing screen and finish tuning.
                            state.beaten = None;
                            if state.volume == 1.0 {
                                state.waited += 0.85;
                            }
                            state.volume = next_volume;
                            state.turn += 1;
                            state.stage = ComesStage::Settle {
                                left: COMES_SETTLE_FRAMES,
                            };
                            effects.push(Effect::Volume {
                                volume: state.volume,
                                seconds: FADE_VOLUME,
                            });
                            self.phase = Phase::Comes(state);
                        }
                        MissingOrigin::Page { carry } => {
                            self.enter_comes(guest, None, carry, effects);
                        }
                    }
                } else {
                    self.phase = Phase::Missing {
                        guest,
                        heard,
                        ticks,
                        origin,
                    };
                }
            }
            Phase::PageReading(state) => self.step_reading(*state, level, clipped, effects),
            Phase::PageRetry { left, carry } => {
                let left = left.saturating_sub(1);
                if left == 0 {
                    self.enter_page(carry, effects);
                } else {
                    self.phase = Phase::PageRetry { left, carry };
                }
            }
            Phase::Done {
                page,
                verdict,
                elapsed,
                written,
            } => {
                let elapsed = elapsed + 1;
                let until = written.map_or(DONE_MAX_FRAMES, |at| {
                    DONE_MIN_FRAMES.max(at + DONE_SEEN_FRAMES)
                });
                if elapsed >= until {
                    self.at = page + 1;
                    self.advance_to_page(effects);
                } else {
                    self.phase = Phase::Done {
                        page,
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

    fn step_comes(
        &mut self,
        mut state: ComesState,
        level: f64,
        played: f64,
        effects: &mut Vec<Effect>,
    ) {
        let stage = std::mem::replace(&mut state.stage, ComesStage::Wait { left: 0 });
        match stage {
            ComesStage::Wait { left } => {
                let left = left.saturating_sub(1);
                state.stage = if left == 0 {
                    ComesStage::Hear {
                        heard: Vec::with_capacity(COMES_HEAR_FRAMES),
                    }
                } else {
                    ComesStage::Wait { left }
                };
                self.phase = Phase::Comes(state);
            }
            ComesStage::Hear { mut heard } => {
                heard.push(level);
                if heard.len() < COMES_HEAR_FRAMES {
                    state.stage = ComesStage::Hear { heard };
                    self.phase = Phase::Comes(state);
                    return;
                }
                let heard_mean = loud::mean(&heard);
                let loud = self.voice.unwrap_or(self.room + 25.0);
                let under = rules::under(state.guest);
                let now = rules::tune(heard_mean, self.room, loud, state.volume, under);
                // At full volume nothing can change, which doesn't make it loud enough.
                let is_right = now.is_there
                    && (now.is_enough || state.volume < 1.0)
                    && (20.0 * (now.volume / state.volume).log10()).abs() < 2.5;
                if now.is_there {
                    self.hint = if now.is_enough || state.volume < 1.0 {
                        None
                    } else {
                        Some(Hint::Louder)
                    };
                }
                if is_right
                    || (now.is_there
                        && !now.is_enough
                        && state.volume == 1.0
                        && state.waited > PATIENCE)
                    || (state.turn > 5 && now.is_there && now.is_enough)
                {
                    state.stage = ComesStage::Way {
                        from: Vec::with_capacity(COMES_WAY_FRAMES),
                        to: Vec::with_capacity(COMES_WAY_FRAMES),
                    };
                    self.phase = Phase::Comes(state);
                    return;
                }
                if !now.is_there && state.volume == 1.0 {
                    let guest = state.guest;
                    self.enter_missing(
                        guest,
                        MissingOrigin::Comes {
                            state,
                            next_volume: now.volume,
                        },
                        effects,
                    );
                    return;
                }
                if state.volume == 1.0 {
                    state.waited += 0.85;
                }
                state.volume = now.volume;
                state.turn += 1;
                effects.push(Effect::Volume {
                    volume: state.volume,
                    seconds: FADE_VOLUME,
                });
                state.stage = ComesStage::Settle {
                    left: COMES_SETTLE_FRAMES,
                };
                self.phase = Phase::Comes(state);
            }
            ComesStage::Settle { left } => {
                let left = left.saturating_sub(1);
                state.stage = if left == 0 {
                    ComesStage::Hear {
                        heard: Vec::with_capacity(COMES_HEAR_FRAMES),
                    }
                } else {
                    ComesStage::Settle { left }
                };
                self.phase = Phase::Comes(state);
            }
            ComesStage::Way { mut from, mut to } => {
                from.push(played);
                to.push(level);
                if to.len() >= COMES_WAY_FRAMES {
                    // What of them arrives here, for telling the voice from it.
                    self.way = Some(loud::mean(&to) - loud::mean(&from));
                    self.enter_page(state.carry, effects);
                } else {
                    state.stage = ComesStage::Way { from, to };
                    self.phase = Phase::Comes(state);
                }
            }
        }
    }

    fn step_reading(
        &mut self,
        mut state: ReadingState,
        level: f64,
        clipped: f64,
        effects: &mut Vec<Effect>,
    ) {
        let active = self.active_guests();
        let is_quiet = active.is_empty();
        let noise = if is_quiet {
            self.room
        } else {
            rules::expected(
                self.played.make_contiguous(),
                self.way.unwrap_or(0.0),
                self.room,
            )
        };

        state.levels.add(level);
        state.clipped_sum += clipped;
        state.reader.feed(level, noise, is_quiet);

        if state.heard.len() == GONE_WINDOW_FRAMES {
            state.heard.pop_front();
            state.wanted.pop_front();
        }
        state.heard.push_back(level);
        state.wanted.push_back(noise);

        let loud = if state.reader.is_voice() {
            ((level - noise) / 24.0).clamp(0.0, 1.0)
        } else {
            0.0
        };
        self.over = if loud > self.over {
            loud
        } else {
            self.over * 0.82
        };
        self.inked = self.inked.max(state.reader.inked());

        if let Some(&guest) = active.last() {
            let gone_now = state.heard.len() > GONE_MIN_FRAMES
                && rules::are_gone(
                    state.heard.make_contiguous(),
                    loud::mean(state.wanted.make_contiguous()),
                    self.room,
                );
            state.away = if gone_now { state.away + 1 } else { 0 };
            if state.away > GONE_AWAY_FRAMES {
                self.over = 0.0;
                self.inked = 0;
                effects.push(Effect::Drop { page: self.at });
                let carry = PageCarry {
                    is_second: state.is_second,
                    hint: state.retry_hint,
                };
                self.enter_missing(guest, MissingOrigin::Page { carry }, effects);
                return;
            }
        }

        // Too little for a verdict also means: nobody will ever say what became of this page.
        if state.reader.waited() > NUDGE && state.reader.heard() < 0.4 && !state.reader.is_voice() {
            self.hint = Some(if is_quiet {
                Hint::Nudge
            } else {
                Hint::NudgeLoud
            });
        } else if state.reader.is_voice() {
            self.hint = None;
        }

        if let Some(verdict) = state.reader.verdict() {
            self.finish_reading(state, verdict, effects);
        } else {
            self.phase = Phase::PageReading(Box::new(state));
        }
    }

    fn finish_reading(&mut self, state: ReadingState, verdict: Verdict, effects: &mut Vec<Effect>) {
        self.over = 0.0;
        let measured = state.levels.measure();
        let loud = measured.voice;
        let peaks = if state.levels.is_empty() {
            0.0
        } else {
            state.clipped_sum / state.levels.len() as f64
        };
        let active = self.active_guests();
        let wrong = if active.is_empty() {
            loud::trouble(measured, peaks, "")
        } else {
            None
        };
        let bad_mic = matches!(wrong, Some(Trouble::Silent | Trouble::Close));

        if !state.is_second && (verdict == Verdict::Lost || bad_mic) {
            effects.push(Effect::Drop { page: self.at });
            self.inked = 0;
            let retry_hint = match wrong {
                Some(Trouble::Silent) => Some(Hint::Silent),
                Some(Trouble::Close) => Some(Hint::TooClose),
                _ => match active.last().copied() {
                    Some(guest) => Some(Hint::LostTo(guest)),
                    None => Some(Hint::HeardLittle),
                },
            };
            self.hint = retry_hint;
            self.phase = Phase::PageRetry {
                left: RETRY_WAIT_FRAMES,
                carry: PageCarry {
                    is_second: true,
                    hint: retry_hint,
                },
            };
            return;
        }

        effects.push(Effect::Keep { page: self.at });
        self.lines.push(Line {
            verdict,
            height: state.reader.height(),
            guests: active.clone(),
            understood: None,
        });
        if verdict == Verdict::Through && active.is_empty() {
            self.paces.push(state.reader.read());
            let recent = &self.paces[self.paces.len().saturating_sub(4)..];
            self.pace = Some(loud::percentile(recent, 0.5));
            self.voices.push(loud);
            self.voice = Some(loud::mean(&self.voices));
        }
        if verdict == Verdict::Through {
            self.inked = state.reader.words();
        }
        self.hint = None;
        self.phase = Phase::Done {
            page: self.at,
            verdict,
            elapsed: 0,
            written: None,
        };
    }

    fn on_written(&mut self, page: usize, words: Option<String>) {
        if page >= self.lines.len() {
            return;
        }
        let has_words = words.is_some();
        if let Some(written) = words {
            let alike: Vec<(&str, &str)> = self
                .alike
                .iter()
                .map(|(a, b)| (a.as_str(), b.as_str()))
                .collect();
            let bits = crate::understood::understood(&self.pages[page], &written, &alike);
            let part = if bits.is_empty() {
                0.0
            } else {
                bits.iter().filter(|&&ok| ok).count() as f64 / bits.len() as f64
            };
            self.lines[page].height = part.max(0.12);
            self.lines[page].understood = Some(bits);
        }
        if let Phase::Done {
            page: read,
            elapsed,
            written,
            ..
        } = &mut self.phase
        {
            if *read == page {
                // Without words there is nothing to look at.
                written.get_or_insert(if has_words { *elapsed } else { 0 });
            }
        }
    }

    fn on_again(&mut self, effects: &mut Vec<Effect>) {
        let is_second = match &self.phase {
            Phase::PageReading(state) => state.is_second,
            _ => return,
        };
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        effects.push(Effect::Drop { page: self.at });
        self.phase = Phase::PageRetry {
            left: RETRY_WAIT_FRAMES,
            carry: PageCarry {
                is_second,
                hint: None,
            },
        };
    }

    fn on_next(&mut self, effects: &mut Vec<Effect>) {
        if !matches!(self.phase, Phase::PageReading(_)) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        if let Phase::PageReading(state) = phase {
            let verdict = if state.reader.heard() >= 0.4 {
                state.reader.judged()
            } else {
                Verdict::Lost
            };
            self.finish_reading(*state, verdict, effects);
        }
    }

    fn on_alone(&mut self, effects: &mut Vec<Effect>) {
        if !matches!(self.phase, Phase::Missing { .. }) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        if let Phase::Missing { origin, .. } = phase {
            self.is_alone = true;
            effects.push(Effect::Volume {
                volume: 0.0,
                seconds: FADE_VOLUME,
            });
            effects.push(Effect::Guests {
                shares: Vec::new(),
                seconds: FADE_VOLUME,
            });
            let carry = match *origin {
                MissingOrigin::Comes { state, .. } => state.carry,
                MissingOrigin::Page { carry } => carry,
            };
            self.enter_page(carry, effects);
        }
    }

    fn on_halt(&mut self, effects: &mut Vec<Effect>) {
        if matches!(self.phase, Phase::Over | Phase::Paused) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        self.played.clear();
        effects.push(Effect::Volume {
            volume: 0.0,
            seconds: FADE_HALT,
        });
        match phase {
            Phase::PageReading(_) => {
                effects.push(Effect::Drop { page: self.at });
            }
            Phase::Done { page, .. } => {
                // This page was already kept: Resume continues with the next one.
                self.at = page + 1;
            }
            _ => {}
        }
    }

    fn on_resume(&mut self, effects: &mut Vec<Effect>) {
        if !matches!(self.phase, Phase::Paused) {
            return;
        }
        if self.at >= self.pages.len() {
            self.finish_story(effects);
            return;
        }
        if self.at == 0 {
            self.over = 0.0;
            self.inked = 0;
            self.hint = None;
            self.shown_guests.clear();
            self.phase = Phase::RoomSettle {
                left: ROOM_SETTLE_FRAMES,
            };
            return;
        }
        let active = self.active_guests();
        let new_comer = rules::comer(self.at);
        if !active.is_empty() && new_comer.is_none() {
            let last_guest = *active.last().unwrap();
            self.enter_comes(
                last_guest,
                None,
                PageCarry {
                    is_second: false,
                    hint: None,
                },
                effects,
            );
        } else {
            self.advance_to_page(effects);
        }
    }

    fn advance_to_page(&mut self, effects: &mut Vec<Effect>) {
        if self.at >= self.pages.len() {
            self.finish_story(effects);
            return;
        }
        let carry = PageCarry {
            is_second: false,
            hint: None,
        };
        if let Some(guest) = rules::comer(self.at) {
            if !self.is_alone {
                let beaten = self.beaten_before(self.at);
                self.enter_comes(guest, beaten, carry, effects);
            } else {
                self.enter_page(carry, effects);
            }
        } else {
            self.enter_page(carry, effects);
        }
    }

    fn enter_comes(
        &mut self,
        guest: Guest,
        beaten: Option<Beaten>,
        carry: PageCarry,
        effects: &mut Vec<Effect>,
    ) {
        let loud = self.voice.unwrap_or(self.room + 25.0);
        let under = rules::under(guest);
        let names = rules::guests_at(self.at);
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        self.shown_guests = names.clone();
        let volume = match self.way {
            None => FIRST_VOLUME,
            Some(way) => {
                let raw = 10.0_f64.powf((loud - under - way - FULL) / 20.0);
                if raw.is_finite() {
                    raw.clamp(0.01, 1.0)
                } else {
                    FIRST_VOLUME
                }
            }
        };
        effects.push(Effect::Volume {
            volume,
            seconds: FADE_GUESTS,
        });
        effects.push(Effect::Guests {
            shares: rules::shares(&names),
            seconds: FADE_GUESTS,
        });
        self.phase = Phase::Comes(ComesState {
            guest,
            beaten,
            volume,
            waited: 0.0,
            turn: 0,
            stage: ComesStage::Wait {
                left: COMES_WAIT_FRAMES,
            },
            carry,
        });
    }

    fn enter_missing(&mut self, guest: Guest, origin: MissingOrigin, effects: &mut Vec<Effect>) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        self.shown_guests = rules::guests_at(self.at);
        effects.push(Effect::Volume {
            volume: 1.0,
            seconds: FADE_VOLUME,
        });
        self.phase = Phase::Missing {
            guest,
            heard: VecDeque::with_capacity(MISSING_WINDOW_FRAMES),
            ticks: 0,
            origin: Box::new(origin),
        };
    }

    fn enter_page(&mut self, carry: PageCarry, effects: &mut Vec<Effect>) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = carry.hint;
        self.shown_guests = rules::guests_at(self.at);
        let reader = Reader::new(&self.pages[self.at], self.pace);
        effects.push(Effect::Begin { page: self.at });
        self.phase = Phase::PageReading(Box::new(ReadingState {
            reader,
            levels: Levels::default(),
            clipped_sum: 0.0,
            heard: VecDeque::with_capacity(GONE_WINDOW_FRAMES),
            wanted: VecDeque::with_capacity(GONE_WINDOW_FRAMES),
            away: 0,
            is_second: carry.is_second,
            retry_hint: carry.hint,
        }));
    }

    fn finish_story(&mut self, effects: &mut Vec<Effect>) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        self.shown_guests = if self.pages.is_empty() {
            Vec::new()
        } else {
            rules::guests_at(self.pages.len() - 1)
        };
        effects.push(Effect::Volume {
            volume: 0.0,
            seconds: FADE_OVER,
        });
        self.phase = Phase::Over;
    }
}
