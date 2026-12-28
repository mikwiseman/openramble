//! Who joins in when, how loud they are, and what was heard of a page. A port
//! of `web/voices/game/rules.js`, held to it by `tests/rules-recorded.json`.

use crate::loud::{decibels, mean, percentile, FRAME};

/// So many pages are read before somebody else joins in.
pub const PAGES: usize = 2;
/// Everybody reads at a pace of their own: letters in a second of voice.
pub const PACE: f64 = 14.5;
/// The part of a page that has to come through.
pub const ENOUGH: f64 = 0.6;
/// The share of words Ramble must understand on a guest's two pages to beat them.
/// Of 30 people who read their pages fairly in this noise, two thirds sent 5
/// away: they had 44 to 59 %. A wrong page never had more than 11 %, a silent
/// one nothing.
pub const BEATEN: f64 = 2.0 / 5.0;

/// The new one is heard over those who are there already.
const OLD: f64 = 0.45;
/// So much must a frame stand over the noise to be a voice, in dB. In a room
/// that is quiet, more.
const ABOVE: f64 = 3.0;
const ABOVE_ROOM: f64 = 9.0;
/// Bounds on a person's reading pace, in letters a second.
const PACE_MIN: f64 = 9.0;
const PACE_MAX: f64 = 24.0;
/// Between two words nobody is silent: such a gap is still speech, in seconds.
/// Noise swallows whole words out of a voice, so there it may be longer.
const GAP_QUIET: f64 = 0.3;
const GAP_LOUD: f64 = 0.8;
/// So long nothing is said once a page was read. Who has just begun gets longer,
/// because their pace isn't known.
const OVER_KNOWN: f64 = 1.1;
const OVER_FRESH: f64 = 1.5;
/// So long nothing is said and most of the page is missing: the noise was
/// louder, or the person stopped.
const GIVEN_UP: f64 = 2.6;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Guest {
    Radio,
    Cafe,
    Neighbours,
    Band,
    Goose,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Through,
    Lost,
}

impl Guest {
    /// In the order in which they join in.
    pub const ALL: [Guest; 5] = [
        Guest::Radio,
        Guest::Cafe,
        Guest::Neighbours,
        Guest::Band,
        Guest::Goose,
    ];

    /// As the words, the drawings and the sounds call them.
    pub fn name(self) -> &'static str {
        match self {
            Guest::Radio => "radio",
            Guest::Cafe => "cafe",
            Guest::Neighbours => "neighbours",
            Guest::Band => "band",
            Guest::Goose => "goose",
        }
    }
}

/// So much louder than everybody together is the voice that a person has in a
/// quiet room. They raise it by 8 to 10 dB against noise without knowing it.
/// Counted with real speech and these sounds, 300 pages each: whoever raises it
/// by 6 dB loses no page before the goose, and one in twenty to her. Whoever
/// doesn't raise it at all loses a quarter to the band and nearly all to her.
pub fn under(guest: Guest) -> f64 {
    match guest {
        Guest::Radio => 14.0,
        Guest::Cafe => 11.0,
        Guest::Neighbours => 8.0,
        Guest::Band => 5.0,
        Guest::Goose => 2.0,
    }
}

/// Who makes noise at page `at`, from 0 on: nobody for the first `PAGES` pages.
pub fn guests_at(at: usize) -> Vec<Guest> {
    let count = (at / PAGES).min(Guest::ALL.len());
    Guest::ALL[..count].to_vec()
}

/// The one that comes in right before page `at`, or `None`.
pub fn comer(at: usize) -> Option<Guest> {
    if at >= PAGES && at % PAGES == 0 {
        guests_at(at).last().copied()
    } else {
        None
    }
}

/// How loud each of `guests` is, for the same loudness of all together.
pub fn shares(guests: &[Guest]) -> Vec<(Guest, f64)> {
    if guests.is_empty() {
        return Vec::new();
    }
    let last = guests.len() - 1;
    let whole = guests
        .iter()
        .enumerate()
        .map(|(turn, _)| {
            let weight = if turn == last { 1.0 } else { OLD };
            weight * weight
        })
        .sum::<f64>()
        .sqrt();
    guests
        .iter()
        .enumerate()
        .map(|(turn, &guest)| {
            let weight = if turn == last { 1.0 } else { OLD };
            (guest, weight / whole)
        })
        .collect()
}

/// Loudness of several sounds at once.
pub fn together(levels: &[f64]) -> f64 {
    let sum: f64 = levels
        .iter()
        .map(|&level| 10.0_f64.powf(level / 10.0))
        .sum();
    decibels(sum)
}

/// Follows a page while it is read. Feed it every frame, and it says how far
/// the voice has come.
#[derive(Debug, Clone)]
pub struct Reader {
    letters: usize,
    words: usize,
    pace: Option<f64>,
    /// Seconds of speech.
    heard: f64,
    /// Seconds since the last of it.
    still: f64,
    /// Seconds since the page came.
    waited: f64,
    gap: f64,
    /// How far the voice stood over the noise, frame by frame.
    over: Vec<f64>,
}

impl Reader {
    /// `pace` is how fast this person reads, or `None` as long as nobody knows.
    pub fn new(text: &str, pace: Option<f64>) -> Reader {
        Reader {
            letters: text.chars().count(),
            words: text.split_whitespace().count(),
            pace,
            heard: 0.0,
            still: 0.0,
            waited: 0.0,
            gap: GAP_QUIET,
            over: Vec::new(),
        }
    }

    /// `level` is what the microphone hears, `noise` what it would hear without
    /// the person. Without guests that is the room.
    pub fn feed(&mut self, level: f64, noise: f64, is_quiet: bool) {
        self.gap = if is_quiet { GAP_QUIET } else { GAP_LOUD };
        self.waited += FRAME;
        let above = level - noise;
        if above >= if is_quiet { ABOVE_ROOM } else { ABOVE } {
            let carried = if self.heard > 0.0 && self.still <= self.gap {
                self.still
            } else {
                0.0
            };
            self.heard += FRAME + carried;
            self.still = 0.0;
            // The part of the loudness that is the voice alone.
            let voice = (10.0_f64.powf(level / 10.0) - 10.0_f64.powf(noise / 10.0)).max(1e-12);
            self.over.push(decibels(voice) - noise);
        } else {
            self.still += FRAME;
        }
    }

    pub fn heard(&self) -> f64 {
        self.heard
    }

    pub fn still(&self) -> f64 {
        self.still
    }

    pub fn waited(&self) -> f64 {
        self.waited
    }

    pub fn words(&self) -> usize {
        self.words
    }

    pub fn is_voice(&self) -> bool {
        self.heard > 0.0 && self.still <= GAP_QUIET
    }

    /// The part of the page that has come through, 0...1.
    pub fn part(&self) -> f64 {
        if self.letters == 0 {
            return 1.0;
        }
        ((self.heard * self.pace.unwrap_or(PACE)) / self.letters as f64).min(1.0)
    }

    /// So many of its words are ink. The last one waits until the page is over.
    pub fn inked(&self) -> usize {
        let count = (self.part() * self.words as f64 + 0.35).floor() as usize;
        count.min(self.words.saturating_sub(1))
    }

    /// `None` while it is read, then `Through` or `Lost`.
    pub fn verdict(&self) -> Option<Verdict> {
        if self.heard < 0.4 {
            return None;
        }
        let over = if self.pace.is_some_and(|p| p != 0.0) {
            OVER_KNOWN
        } else {
            OVER_FRESH
        };
        if self.part() >= ENOUGH && self.still >= over {
            return Some(Verdict::Through);
        }
        if self.still >= GIVEN_UP {
            Some(self.judged())
        } else {
            None
        }
    }

    /// What it is when the person says that they have read it.
    pub fn judged(&self) -> Verdict {
        if self.part() >= ENOUGH {
            Verdict::Through
        } else {
            Verdict::Lost
        }
    }

    /// How far the voice stood over the noise, 0...1: this is how tall its reed grows.
    pub fn height(&self) -> f64 {
        if self.over.is_empty() {
            0.12
        } else {
            ((mean(&self.over) + 2.0) / 26.0).clamp(0.12, 1.0)
        }
    }

    /// The pace of whoever read this page whole.
    pub fn read(&self) -> f64 {
        if self.heard <= 0.0 {
            return PACE_MAX;
        }
        (self.letters as f64 / self.heard).clamp(PACE_MIN, PACE_MAX)
    }
}

/// Answer of [`tune`]: the volume, 0...1, whether the computer can be that loud,
/// and whether anything of the guests arrived at all.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Tuned {
    pub is_there: bool,
    pub volume: f64,
    pub is_enough: bool,
}

/// How loud the guests have to play. `heard` is what the microphone heard while
/// they played with `volume` and nobody spoke, `room` what it hears without
/// them, `voice` the person in quiet.
pub fn tune(heard: f64, room: f64, voice: f64, volume: f64, under: f64) -> Tuned {
    let is_there = heard >= room + 4.0;
    if !is_there {
        return Tuned {
            is_there,
            volume: (volume * 2.5).min(1.0),
            is_enough: false,
        };
    }
    let alone = decibels((10.0_f64.powf(heard / 10.0) - 10.0_f64.powf(room / 10.0)).max(1e-12));
    // Never quieter than what can be told from the room.
    let wanted = (voice - under).max(room + 7.0);
    let step = (wanted - alone).clamp(-14.0, 14.0);
    let next = volume * 10.0_f64.powf(step / 20.0);
    Tuned {
        is_there,
        volume: next.clamp(0.01, 1.0),
        is_enough: next <= 1.6,
    }
}

/// What the microphone would hear now without the person: the guests as loud as
/// they play, over `way` (from the loudspeaker to the microphone, in dB), and
/// the room. Sound arrives late, by a wireless loudspeaker even more, so the
/// loudest of the last moments counts.
pub fn expected(played: &[f64], way: f64, room: f64) -> f64 {
    let loudest = played.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    together(&[loudest + way, room])
}

/// The guests are gone, although they should play: `heard` and `expected` over
/// the last second.
pub fn are_gone(heard: &[f64], wanted: f64, room: f64) -> bool {
    wanted > room + 6.0 && percentile(heard, 0.5) < wanted - 12.0
}

/// The browser game's loudness-only result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LoudnessResult {
    pub through: usize,
    pub of: usize,
    pub beaten: Vec<Guest>,
}

/// The result of a game by loudness alone: `verdicts` holds one verdict for
/// every page that was read.
pub fn result(verdicts: &[Verdict]) -> LoudnessResult {
    let through = verdicts.iter().filter(|&&v| v == Verdict::Through).count();
    // Beaten is who made noise while a page came through.
    let beaten = Guest::ALL
        .iter()
        .enumerate()
        .filter_map(|(turn, &guest)| {
            let start = (turn + 1) * PAGES;
            let end = ((turn + 2) * PAGES).min(verdicts.len());
            (start < end && verdicts[start..end].contains(&Verdict::Through)).then_some(guest)
        })
        .collect();
    LoudnessResult {
        through,
        of: verdicts.len(),
        beaten,
    }
}
