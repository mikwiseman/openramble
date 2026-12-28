//! The Two Languages Round ("Two languages in one breath"): offered only to
//! somebody who dictates in two supported languages. Six pages begin in one
//! language and end in the other, marked with exact language-change offsets.

use crate::deck_json;
use crate::loud::{self, Levels, Trouble, FRAME};
use crate::mark::{switch_at_word, Delivery, LanguageSwitch, RoundKind, TakeMark};
use crate::rules::{Reader, Verdict};
use crate::understood;
use crate::{TWO_EN_RU, TWO_RU_EN};

/// Registry of Two Languages decks `(from, to, json)`.
/// To add another language pair, drop `texts/two-<from>-<to>.json` beside these
/// files and append one tuple here.
pub const TWO_LANGUAGE_DECKS: &[(&str, &str, &str)] =
    &[("en", "ru", TWO_EN_RU), ("ru", "en", TWO_RU_EN)];

const ROOM_SETTLE_FRAMES: usize = 8; // 0.4 s
const ROOM_HEAR_FRAMES: usize = 34; // 1.7 s
const RETRY_WAIT_FRAMES: usize = 3; // 0.15 s
const DONE_MIN_FRAMES: usize = 15; // 0.75 s
const DONE_MAX_FRAMES: usize = 30; // 1.5 s
const DONE_SEEN_FRAMES: usize = 12; // 0.6 s
const NUDGE: f64 = 5.0;

/// Normalizes a BCP-47 / POSIX language tag (`"en-US"`, `"ru_RU"`) to its
/// lowercase primary language code (`"en"`, `"ru"`).
pub fn normalize_language(tag: &str) -> String {
    tag.split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase()
}

/// Returns the first supported `(from, to)` language pair among a person's
/// dictation languages, preserving preference order — or `None` if they dictate
/// in fewer than two supported languages.
pub fn available_language_pair(
    dictation_languages: &[&str],
) -> Option<(&'static str, &'static str)> {
    let mut unique: Vec<String> = Vec::new();
    for raw in dictation_languages {
        let code = normalize_language(raw);
        if !code.is_empty() && !unique.contains(&code) {
            unique.push(code);
        }
    }
    if unique.len() < 2 {
        return None;
    }
    for (i, first) in unique.iter().enumerate() {
        for second in &unique[i + 1..] {
            if let Some(&(from, to, _)) = TWO_LANGUAGE_DECKS
                .iter()
                .find(|&&(f, t, _)| f == first && t == second)
            {
                return Some((from, to));
            }
        }
    }
    None
}

/// Raw JSON for a `(from, to)` Two Languages deck, if available.
pub fn two_language_deck_json(from: &str, to: &str) -> Option<&'static str> {
    let f_norm = normalize_language(from);
    let t_norm = normalize_language(to);
    TWO_LANGUAGE_DECKS
        .iter()
        .find(|&&(f, t, _)| f == f_norm && t == t_norm)
        .map(|&(_, _, json)| json)
}

/// One bilingual page with explicit language-change locations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwoLanguagePage {
    pub id: String,
    pub text: String,
    pub from: String,
    pub to: String,
    pub switches: Vec<LanguageSwitch>,
}

/// One 6-page set chosen from a `(from, to)` 12-page bilingual deck.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwoLanguageSet {
    pub id: String,
    pub title: String,
    pub from: String,
    pub to: String,
    pub pages: Vec<TwoLanguagePage>,
}

/// Parsed Two Languages sets for `(from, to)` (2 sets of 6 pages = 12 pages).
pub fn two_language_sets(from: &str, to: &str) -> Vec<TwoLanguageSet> {
    let Some(raw) = two_language_deck_json(from, to) else {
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
            let from_lang = item.get("from")?.as_str()?.to_owned();
            let to_lang = item.get("to")?.as_str()?.to_owned();
            let pages = item
                .get("pages")?
                .as_array()
                .iter()
                .filter_map(|p| {
                    let page_id = p.get("id")?.as_str()?.to_owned();
                    let text = p.get("text")?.as_str()?.to_owned();
                    let switch_word = p.get("switchWord")?.as_usize()?;
                    let sw = switch_at_word(&text, switch_word, &from_lang, &to_lang)?;
                    Some(TwoLanguagePage {
                        id: page_id,
                        text,
                        from: from_lang.clone(),
                        to: to_lang.clone(),
                        switches: vec![sw],
                    })
                })
                .collect();
            Some(TwoLanguageSet {
                id,
                title,
                from: from_lang,
                to: to_lang,
                pages,
            })
        })
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TwoHint {
    Nudge,
    Silent,
    TooClose,
    HeardLittle,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TwoScene {
    Room,
    Page,
    Done { verdict: Verdict },
    Paused,
    Over,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TwoLine {
    pub verdict: Verdict,
    pub height: f64,
    pub switches: Vec<LanguageSwitch>,
    pub understood: Option<Vec<bool>>,
    /// True once written and at least half of both halves came through.
    pub followed_switch: Option<bool>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TwoView {
    pub scene: TwoScene,
    pub page: usize,
    pub of: usize,
    pub from: String,
    pub to: String,
    pub switch_word: Option<usize>,
    pub inked: usize,
    pub hint: Option<TwoHint>,
    pub wind: f64,
    pub lines: Vec<TwoLine>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwoOutcome {
    pub pages_done: usize,
    pub total_pages: usize,
    pub understood: usize,
    pub words: usize,
    pub first_understood: usize,
    pub first_words: usize,
    pub second_understood: usize,
    pub second_words: usize,
    pub switches_followed: usize,
    pub unwritten: usize,
    pub from: String,
    pub to: String,
}

#[derive(Debug, Clone, PartialEq)]
pub enum TwoEvent {
    Frame { level: f64, clipped: f64 },
    Written { page: usize, words: Option<String> },
    Again,
    Next,
    Halt,
    Resume,
}

#[derive(Debug, Clone, PartialEq)]
pub enum TwoEffect {
    Begin { page: usize, mark: TakeMark },
    Keep { page: usize, mark: TakeMark },
    Drop { page: usize },
}

#[derive(Debug, Clone, Copy)]
struct Carry {
    is_second: bool,
    hint: Option<TwoHint>,
}

#[derive(Debug)]
struct ReadingState {
    reader: Reader,
    levels: Levels,
    clipped_sum: f64,
    is_second: bool,
}

#[derive(Debug)]
enum Phase {
    RoomSettle {
        left: usize,
    },
    RoomHear {
        heard: Vec<f64>,
    },
    Reading(Box<ReadingState>),
    Retry {
        left: usize,
        carry: Carry,
    },
    Done {
        page: usize,
        verdict: Verdict,
        elapsed: usize,
        written: Option<usize>,
    },
    Paused,
    Over,
}

/// Pure state machine for the Two Languages round.
#[derive(Debug)]
pub struct TwoLanguagesGame {
    pages: Vec<TwoLanguagePage>,
    alike: Vec<(String, String)>,
    at: usize,
    room: f64,
    pace: Option<f64>,
    paces: Vec<f64>,
    over: f64,
    inked: usize,
    hint: Option<TwoHint>,
    lines: Vec<TwoLine>,
    phase: Phase,
}

impl TwoLanguagesGame {
    pub fn new(pages: Vec<TwoLanguagePage>, alike: Vec<(String, String)>) -> TwoLanguagesGame {
        let phase = if pages.is_empty() {
            Phase::Over
        } else {
            Phase::RoomSettle {
                left: ROOM_SETTLE_FRAMES,
            }
        };
        TwoLanguagesGame {
            pages,
            alike,
            at: 0,
            room: -70.0,
            pace: None,
            paces: Vec::new(),
            over: 0.0,
            inked: 0,
            hint: None,
            lines: Vec::new(),
            phase,
        }
    }

    fn mark_for(&self, page: usize) -> TakeMark {
        let item = &self.pages[page];
        TakeMark {
            round: RoundKind::TwoLanguages,
            page_id: item.id.clone(),
            pair_id: None,
            delivery: Delivery::Spoken,
            languages: vec![item.from.clone(), item.to.clone()],
            switches: item.switches.clone(),
            voicing_ratio: None,
        }
    }

    pub fn step(&mut self, event: TwoEvent) -> Vec<TwoEffect> {
        let mut effects = Vec::new();
        match event {
            TwoEvent::Frame { level, clipped } => self.on_frame(level, clipped, &mut effects),
            TwoEvent::Written { page, words } => self.on_written(page, words),
            TwoEvent::Again => self.on_again(&mut effects),
            TwoEvent::Next => self.on_next(&mut effects),
            TwoEvent::Halt => self.on_halt(&mut effects),
            TwoEvent::Resume => self.on_resume(&mut effects),
        }
        effects
    }

    pub fn view(&self) -> TwoView {
        let (scene, page) = match &self.phase {
            Phase::RoomSettle { .. } | Phase::RoomHear { .. } => (TwoScene::Room, self.at),
            Phase::Reading(_) | Phase::Retry { .. } => (TwoScene::Page, self.at),
            Phase::Done { page, verdict, .. } => (TwoScene::Done { verdict: *verdict }, *page),
            Phase::Paused => (TwoScene::Paused, self.at),
            Phase::Over => (TwoScene::Over, self.pages.len()),
        };
        let shown = self.pages.get(page.min(self.pages.len().saturating_sub(1)));
        TwoView {
            scene,
            page,
            of: self.pages.len(),
            from: shown.map(|p| p.from.clone()).unwrap_or_default(),
            to: shown.map(|p| p.to.clone()).unwrap_or_default(),
            switch_word: shown.and_then(|p| p.switches.first().map(|s| s.word_index)),
            inked: self.inked,
            hint: self.hint,
            wind: self.over,
            lines: self.lines.clone(),
        }
    }

    pub fn outcome(&self) -> TwoOutcome {
        let mut understood_total = 0;
        let mut words_total = 0;
        let mut first_understood = 0;
        let mut first_words = 0;
        let mut second_understood = 0;
        let mut second_words = 0;
        let mut switches_followed = 0;
        let mut unwritten = 0;

        for line in &self.lines {
            if let Some(bits) = &line.understood {
                understood_total += bits.iter().filter(|&&ok| ok).count();
                words_total += bits.len();
                let split = line
                    .switches
                    .first()
                    .map(|s| s.word_index.min(bits.len()))
                    .unwrap_or(bits.len());
                let (a, b) = bits.split_at(split);
                first_understood += a.iter().filter(|&&ok| ok).count();
                first_words += a.len();
                second_understood += b.iter().filter(|&&ok| ok).count();
                second_words += b.len();
                if line.followed_switch == Some(true) {
                    switches_followed += 1;
                }
            } else {
                unwritten += 1;
            }
        }

        let from = self
            .pages
            .first()
            .map(|p| p.from.clone())
            .unwrap_or_default();
        let to = self.pages.first().map(|p| p.to.clone()).unwrap_or_default();
        TwoOutcome {
            pages_done: self.lines.len(),
            total_pages: self.pages.len(),
            understood: understood_total,
            words: words_total,
            first_understood,
            first_words,
            second_understood,
            second_words,
            switches_followed,
            unwritten,
            from,
            to,
        }
    }

    fn on_frame(&mut self, level: f64, clipped: f64, effects: &mut Vec<TwoEffect>) {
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
                    self.enter_page(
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
            Phase::Reading(state) => self.step_reading(*state, level, clipped, effects),
            Phase::Retry { left, carry } => {
                let left = left.saturating_sub(1);
                if left == 0 {
                    self.enter_page(carry, effects);
                } else {
                    self.phase = Phase::Retry { left, carry };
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
                    if self.at >= self.pages.len() {
                        self.finish_round();
                    } else {
                        self.enter_page(
                            Carry {
                                is_second: false,
                                hint: None,
                            },
                            effects,
                        );
                    }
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

    fn step_reading(
        &mut self,
        mut state: ReadingState,
        level: f64,
        clipped: f64,
        effects: &mut Vec<TwoEffect>,
    ) {
        state.levels.add(level);
        state.clipped_sum += clipped;
        // The microphone may have been muted during calibration. Even
        // then, count a silent frame as time in the room without a voice.
        let heard = if crate::voicing::below_silence_floor(level) {
            self.room
        } else {
            level
        };
        state.reader.feed(heard, self.room, true);

        let loud = if state.reader.is_voice() {
            ((level - self.room) / 24.0).clamp(0.0, 1.0)
        } else {
            0.0
        };
        self.over = if loud > self.over {
            loud
        } else {
            self.over * 0.82
        };
        self.inked = self.inked.max(state.reader.inked());

        if state.reader.waited() > NUDGE && state.reader.heard() < 0.4 && !state.reader.is_voice() {
            self.hint = Some(TwoHint::Nudge);
        } else if state.reader.is_voice() {
            self.hint = None;
        }

        if let Some(verdict) = state.reader.verdict() {
            self.finish_reading(state, verdict, effects);
        } else {
            self.phase = Phase::Reading(Box::new(state));
        }
    }

    fn finish_reading(
        &mut self,
        state: ReadingState,
        verdict: Verdict,
        effects: &mut Vec<TwoEffect>,
    ) {
        self.over = 0.0;
        let measured = state.levels.measure();
        let peaks = if state.levels.is_empty() {
            0.0
        } else {
            state.clipped_sum / state.levels.len() as f64
        };
        let wrong = loud::trouble(measured, peaks, "");
        let bad_mic = matches!(wrong, Some(Trouble::Silent | Trouble::Close));

        // A second reading can be lost. An empty attempt isn't a reading,
        // however often Next is pressed, and doesn't use up the retry.
        let empty = state.reader.heard() == 0.0;
        if empty || (!state.is_second && (verdict == Verdict::Lost || bad_mic)) {
            effects.push(TwoEffect::Drop { page: self.at });
            self.inked = 0;
            let retry_hint = match wrong {
                Some(Trouble::Silent) => Some(TwoHint::Silent),
                Some(Trouble::Close) => Some(TwoHint::TooClose),
                _ => Some(TwoHint::HeardLittle),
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

        let mark = self.mark_for(self.at);
        effects.push(TwoEffect::Keep {
            page: self.at,
            mark,
        });
        self.lines.push(TwoLine {
            verdict,
            height: state.reader.height(),
            switches: self.pages[self.at].switches.clone(),
            understood: None,
            followed_switch: None,
        });
        if verdict == Verdict::Through {
            self.paces.push(state.reader.read());
            let recent = &self.paces[self.paces.len().saturating_sub(4)..];
            self.pace = Some(loud::percentile(recent, 0.5));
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
            let bits = understood::understood(&self.pages[page].text, &written, &alike);
            let part = if bits.is_empty() {
                0.0
            } else {
                bits.iter().filter(|&&ok| ok).count() as f64 / bits.len() as f64
            };
            let split = self.lines[page]
                .switches
                .first()
                .map(|s| s.word_index.min(bits.len()))
                .unwrap_or(bits.len());
            let (first, second) = bits.split_at(split);
            let first_ok =
                !first.is_empty() && first.iter().filter(|&&ok| ok).count() * 2 >= first.len();
            let second_ok =
                !second.is_empty() && second.iter().filter(|&&ok| ok).count() * 2 >= second.len();
            self.lines[page].height = part.max(0.2);
            self.lines[page].followed_switch = Some(first_ok && second_ok);
            self.lines[page].understood = Some(bits);
        }
        if let Phase::Done {
            page: done_page,
            elapsed,
            written,
            ..
        } = &mut self.phase
        {
            if *done_page == page {
                written.get_or_insert(if has_words { *elapsed } else { 0 });
            }
        }
    }

    fn on_again(&mut self, effects: &mut Vec<TwoEffect>) {
        let is_second = match &self.phase {
            Phase::Reading(state) => state.is_second,
            _ => return,
        };
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        effects.push(TwoEffect::Drop { page: self.at });
        self.phase = Phase::Retry {
            left: RETRY_WAIT_FRAMES,
            carry: Carry {
                is_second,
                hint: None,
            },
        };
    }

    fn on_next(&mut self, effects: &mut Vec<TwoEffect>) {
        if !matches!(self.phase, Phase::Reading(_)) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        if let Phase::Reading(state) = phase {
            let verdict = if state.reader.heard() >= 0.4 {
                state.reader.judged()
            } else {
                Verdict::Lost
            };
            self.finish_reading(*state, verdict, effects);
        }
    }

    fn on_halt(&mut self, effects: &mut Vec<TwoEffect>) {
        if matches!(self.phase, Phase::Over | Phase::Paused) {
            return;
        }
        let phase = std::mem::replace(&mut self.phase, Phase::Paused);
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        match phase {
            Phase::Reading(_) => effects.push(TwoEffect::Drop { page: self.at }),
            Phase::Done { page, .. } => {
                self.at = page + 1;
            }
            _ => {}
        }
    }

    fn on_resume(&mut self, effects: &mut Vec<TwoEffect>) {
        if !matches!(self.phase, Phase::Paused) {
            return;
        }
        if self.at >= self.pages.len() {
            self.finish_round();
            return;
        }
        if self.at == 0 {
            self.phase = Phase::RoomSettle {
                left: ROOM_SETTLE_FRAMES,
            };
        } else {
            self.enter_page(
                Carry {
                    is_second: false,
                    hint: None,
                },
                effects,
            );
        }
    }

    fn enter_page(&mut self, carry: Carry, effects: &mut Vec<TwoEffect>) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = carry.hint;
        let reader = Reader::new(&self.pages[self.at].text, self.pace);
        let mark = self.mark_for(self.at);
        effects.push(TwoEffect::Begin {
            page: self.at,
            mark,
        });
        self.phase = Phase::Reading(Box::new(ReadingState {
            reader,
            levels: Levels::default(),
            clipped_sum: 0.0,
            is_second: carry.is_second,
        }));
    }

    fn finish_round(&mut self) {
        self.over = 0.0;
        self.inked = 0;
        self.hint = None;
        self.phase = Phase::Over;
    }
}

/// Keep FRAME re-exported/used cleanly so silence/timing stays synced with `loud::FRAME`.
pub const TWO_FRAME: f64 = FRAME;
