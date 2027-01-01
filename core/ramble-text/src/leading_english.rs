//! The second recognizer writes an English take, and the first one guards it.
//!
//! Pure port of `LeadingEnglish.swift` together with the pure helpers from
//! `LeadingEnglishSource.swift`, `LeadingEarSource.swift` (`mayLead`),
//! `VoiceCleanerSource.swift` (`CleanedTakeReading.hasContent`), and
//! `VoiceCleaningAudit.swift` (`longestLostWordRun` / `hasLostWordRun`).
//!
//! Zero I/O, no clock. The Swift sources are the specification; every constant
//! and guard matches Swift one-for-one.

use std::collections::BTreeSet;
use std::ops::Range;

use unicode_normalization::UnicodeNormalization;

use crate::clean::{self, SENTENCE_ENDING};
use crate::cyrillic::is_russian_letter;
use crate::dictionary::DictionaryReplacement;
use crate::en_numbers;
use crate::leading_ear::{self, HeardWord, Outcome, Reason};
use crate::letters::{is_capital, is_letter, is_word_character};
use crate::paragraphs::{spoken_length_secs, MINIMUM_PAUSE_SECS};
use crate::pipeline::{Run, PARAGRAPH_MARK};
use crate::second_ear::{self, Language};
use crate::whole_numbers;

/// The longest stretch the second recognizer is given at once, in seconds.
pub const LONGEST: f64 = 30.0;
/// A piece that ends with a sentence is at least this long, in seconds.
pub const SHORTEST: f64 = 4.0;
/// More silence than this before and behind the words of a piece isn't given.
pub const KEPT: f64 = 5.0;
/// This many of the first recognizer's words in a row without a match are a hole.
pub const HOLE: usize = 6;
/// In a short piece, more than this share of its words missing is a loss.
pub const MISSING: f64 = 1.0 / 3.0;
/// How many spoken words may stand inside one written token (e.g. `"12,500"`).
const SPOKEN: usize = 4;
/// Unmatched words in a row from the second recognizer (without Voice Lock)
/// that reject the piece as invented.
pub const INVENTED: usize = 6;
/// With Voice Lock, unmatched words in a row from the second recognizer that
/// are cut out as another voice.
pub const FOREIGN: usize = 4;
/// Share of non-number tokens without a partner above which the two heard
/// different things.
pub const STRANGE: f64 = 2.0 / 3.0;
/// Minimum normalized Levenshtein similarity for two spellings to pair.
const ALIKE: f64 = 0.6;
/// Default threshold for [`has_lost_word_run`].
pub const MINIMUM_LOST_RUN: usize = 4;
/// Longest tail (seconds) re-read to preserve a whole sentence (`EnglishWriting.longestRest`).
pub const LONGEST_REST: f64 = 12.0;

/// Minimum voiced-step likeness for a silent taught English reading to stay the
/// owner's (`TaughtEnglish.owner`, 0.3).
pub const TAUGHT_OWNER: f64 = 0.3;
/// Maximum word edit-distance share for a taught English reading to stand as is
/// (`TaughtEnglish.far`, 0.6).
pub const TAUGHT_FAR: f64 = 0.6;
/// Minimum 80 ms steps (1.5 s) before `TaughtEnglish` may judge a silent take
/// to be somebody else's (`TaughtEnglish.shortest`, 19).
pub const TAUGHT_SHORTEST_STEPS: usize = 19;

/// Minimum English words in a row beside Russian to count as a second language
/// rather than borrowed words (`MixedEar.fewestEnglish`, 3).
const MIXED_FEWEST_ENGLISH: usize = 3;
/// Minimum Russian words in a row to establish Russian (`MixedEar.fewestRussian`, 2).
const MIXED_FEWEST_RUSSIAN: usize = 2;

/// Where a text of the second recognizer ends in the take.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Border {
    /// Behind a sentence.
    Sentence,
    /// Anywhere: only what was heard later goes on from there.
    Cut,
    /// Anywhere, and what it has behind its last sentence is read again.
    #[default]
    Open,
}

/// One piece scheduled by [`LeadingEnglish::piece`].
#[derive(Debug, Clone, PartialEq)]
pub struct Piece {
    pub time: Range<f64>,
    pub words: Range<usize>,
}

/// Result of [`parted`]: text split behind its last sentence, and the split time.
#[derive(Debug, Clone, PartialEq)]
pub struct Parted {
    pub sentences: String,
    pub rest: String,
    pub at: f64,
}

/// One live piece heard while the person was still speaking (`EarlyEnglish.Piece`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EarlyPiece {
    /// End offset in 16 kHz samples of the take.
    pub end_samples: usize,
    pub text: Option<String>,
    /// Whether this piece was read with the English Voice Lock lesson (`TaughtEnglish`).
    pub is_taught: bool,
    pub ending: Border,
}

#[derive(Debug, Clone)]
struct Token {
    text: String,
    letters: Vec<char>,
    partner: Option<usize>,
    start: f64,
    end: f64,
    certainty: Option<f64>,
    /// Whether it is a long number of the first one, put in where the second one had
    /// another.
    is_put_in: bool,
}

impl Token {
    fn new(text: impl Into<String>) -> Self {
        let text = text.into();
        let letters = leading_ear::letters(&text);
        Self {
            text,
            letters,
            partner: None,
            start: 0.0,
            end: 0.0,
            certainty: None,
            is_put_in: false,
        }
    }

    fn exchanged(word: &HeardWord, place: usize) -> Self {
        Self {
            is_put_in: true,
            ..Self::from_word(word, place)
        }
    }

    fn from_word(word: &HeardWord, place: usize) -> Self {
        let mut token = Self::new(word.text.clone());
        token.partner = Some(place);
        token.start = word.start;
        token.end = word.end;
        token.certainty = word.certainty;
        token
    }

    fn is_number(&self) -> bool {
        self.letters.iter().all(char::is_ascii_digit)
    }

    fn ends_sentence(&self) -> bool {
        self.text
            .chars()
            .rev()
            .take_while(|&c| !is_word_character(c))
            .any(|c| SENTENCE_ENDING.contains(&c))
    }
}

/// Guarded English writer pairing the second recognizer's clean text with the
/// first recognizer's timed words.
#[derive(Debug, Clone)]
pub struct LeadingEnglish {
    first: Vec<HeardWord>,
    letters: Vec<Vec<char>>,
    length: f64,
    next: usize,
    end: Option<usize>,
    written: Vec<Token>,
    second_pieces: usize,
    first_pieces: usize,
    cuts: Vec<(usize, usize)>,
    /// First recognizer's words before this index were spoken before the last
    /// cut and left unwritten by the second recognizer (`LeadingEnglish.owed`).
    owed: usize,
    /// Whether the active piece begins behind the last cut (`LeadingEnglish.isRead`).
    is_read: bool,
}

impl LeadingEnglish {
    /// Creates a new writer for a take of `length` seconds and `first`'s words.
    pub fn new(first: Vec<HeardWord>, length: f64) -> Self {
        let letters = first
            .iter()
            .map(|w| leading_ear::letters(&w.text))
            .collect();
        Self {
            first,
            letters,
            length,
            next: 0,
            end: None,
            written: Vec::new(),
            second_pieces: 0,
            first_pieces: 0,
            cuts: Vec::new(),
            owed: 0,
            is_read: false,
        }
    }

    /// Initializes a writer pre-populated with live [`EarlyPiece`]s heard while
    /// speaking (`EnglishWriting.begun(_:with:isLast:)`).
    pub fn from_early_pieces(
        first: Vec<HeardWord>,
        length: f64,
        pieces: &[EarlyPiece],
        is_locked: bool,
        is_last: bool,
    ) -> Self {
        let mut writer = Self::new(first, length);
        for piece in pieces {
            if writer
                .piece_until(piece.end_samples as f64 / 16_000.0)
                .is_none()
            {
                continue;
            }
            let is_taught = is_locked && piece.is_taught;
            if piece.ending != Border::Open {
                writer.take_with_taught(piece.text.as_deref(), is_locked, is_taught, piece.ending);
                continue;
            }
            if !is_last && writer.rest() <= LONGEST_REST {
                writer.end = None;
                continue;
            }
            let mut again = writer.clone();
            again.take_with_taught(piece.text.as_deref(), is_locked, is_taught, Border::Open);
            writer.take_with_taught(piece.text.as_deref(), is_locked, is_taught, Border::Cut);
            if !is_last && writer.rest() > 0.0 && again.rest() <= LONGEST_REST {
                writer = again;
            }
        }
        writer
    }

    /// Selects the words up to `time` (seconds) as the next piece where the
    /// second recognizer has already read them. Returns `None` when no unread
    /// word falls before `time`.
    pub fn piece_until(&mut self, time: f64) -> Option<Range<usize>> {
        if self.next >= self.first.len() {
            return None;
        }
        let end = self.first[self.next..]
            .iter()
            .position(|w| (w.start + w.end) / 2.0 >= time)
            .map_or(self.first.len(), |offset| self.next + offset);
        // A later piece can pay back an unfinished word, but there is no
        // such piece once the pause contains the midpoint of the last word.
        if end <= self.next || (end == self.first.len() && self.first[end - 1].end > time) {
            return None;
        }
        self.end = Some(end);
        self.is_read = true;
        Some(self.next..end)
    }

    /// Whether nothing of the take has been given to this writer yet.
    pub fn is_untouched(&self) -> bool {
        self.next == 0 && self.written.is_empty()
    }

    /// Remaining duration of unread audio, in seconds.
    pub fn rest(&self) -> f64 {
        if self.next < self.first.len() {
            (self.over() - self.start()).max(0.0)
        } else {
            0.0
        }
    }

    /// Returns the next stretch for the second recognizer to read, or `None`
    /// once all words of the take are written.
    pub fn piece(&mut self) -> Option<Piece> {
        self.is_read = false;
        if self.next >= self.first.len() {
            return None;
        }
        let start = self.start();
        let over = self.over();
        if over - start <= LONGEST {
            self.end = Some(self.first.len());
            return Some(Piece {
                time: start..start.max(over),
                words: self.next..self.first.len(),
            });
        }
        let limit = start + LONGEST;
        let mut place_word = self.next;
        let mut place_gap = -1.0_f64;
        for index in self.next..self.first.len() - 1 {
            let middle = (self.first[index].end + self.first[index + 1].start) / 2.0;
            if middle > limit {
                break;
            }
            let gap = self.first[index + 1].start - self.first[index].end;
            if middle > start + LONGEST / 2.0 && gap > place_gap {
                place_word = index;
                place_gap = gap;
            }
        }
        if place_gap < 0.0 {
            let past = self.first[self.next..]
                .iter()
                .position(|w| w.end > limit)
                .map_or(self.first.len(), |offset| self.next + offset);
            place_word = self.next.max(past.saturating_sub(1));
        }
        let last = place_word;
        self.end = Some(last + 1);
        if last + 1 >= self.first.len() {
            return Some(Piece {
                time: start..limit.min(over),
                words: self.next..self.first.len(),
            });
        }
        let mid = (self.first[last].end + self.first[last + 1].start) / 2.0;
        let border = limit.min(self.first[last].end + KEPT).min(start.max(mid));
        Some(Piece {
            time: start..border,
            words: self.next..last + 1,
        })
    }

    /// Feeds what the second recognizer heard for the pending piece (`None` on
    /// failure/timeout), without an English Voice Lock lesson (`is_taught = false`).
    pub fn take(&mut self, text: Option<&str>, is_locked: bool, ending: Border) {
        self.take_with_taught(text, is_locked, false, ending);
    }

    /// Feeds what the second recognizer heard for the pending piece
    /// (`LeadingEnglish.take(_:isLocked:isTaught:ending:)`, Mac v140).
    pub fn take_with_taught(
        &mut self,
        text: Option<&str>,
        is_locked: bool,
        is_taught: bool,
        ending: Border,
    ) {
        let Some(end) = self.end else {
            return;
        };
        if end <= self.next {
            return;
        }
        self.end = None;

        let raw = text.unwrap_or("");
        let mut tokens = Self::tokens(raw);
        let stands = if is_taught {
            let first_texts: Vec<&str> = self.first[self.next..end]
                .iter()
                .map(|w| w.text.as_str())
                .collect();
            taught_is_near(raw, &first_texts)
        } else {
            false
        };
        self.pair(&mut tokens, self.next..end);
        self.leave_numbers(&mut tokens, self.next..end);
        // Who said a word is asked of the text as it came: a number put in would make
        // a stranger's words beside it too few to be noticed.
        if is_locked && !stands {
            self.cut(&mut tokens, self.next..end);
        }
        if !tokens.is_empty() {
            self.keep_numbers(&mut tokens, self.next..end);
        }
        let is_in_order = Self::is_in_order(&tokens);
        if !is_in_order {
            tokens.clear();
        }
        if self.is_read {
            self.pay(&mut tokens);
        }
        let is_last = end == self.first.len();
        let mut border = end;
        let is_sentence = if !is_last && ending == Border::Open {
            self.sentence(&tokens, end)
        } else {
            None
        };
        if let Some((tok_idx, word_idx)) = is_sentence {
            tokens.truncate(tok_idx);
            border = word_idx;
        } else if !is_last && ending != Border::Sentence {
            if let Some(last) = tokens.iter().rposition(|t| t.partner.is_some()) {
                if let Some(partner) = tokens[last].partner {
                    let lost = end - 1 - partner;
                    let should_trim = if lost == 0 {
                        tokens.len() - last <= 3
                    } else {
                        lost < HOLE
                    };
                    if should_trim {
                        // Half a word where the sound was cut, or the last words
                        // before it, which it leaves out: the next piece has all of them.
                        tokens.truncate(last + 1);
                        border = partner + 1;
                        self.owed = end;
                    }
                }
            }
        }
        if let (Some(echo), Some(before)) = (tokens.first(), self.written.last()) {
            if echo.partner.is_none() && before.letters == echo.letters {
                tokens.remove(0);
            }
        }

        if is_in_order && (stands || self.agrees(&tokens, self.next..border)) {
            // The writer got the phone before the cut. The first reader
            // located it afterwards, so the repair inserted a second copy.
            let at_cut = self
                .cuts
                .last()
                .is_some_and(|cut| cut.0 == self.written.len());
            if let (Some(before), Some(echo)) = (self.written.last_mut(), tokens.first()) {
                if at_cut
                    && before.partner.is_none()
                    && echo.is_put_in
                    && echo.partner.is_some()
                    && before.text.starts_with('+')
                    && echo.text.starts_with('+')
                    && before.letters == echo.letters
                    && digits(&before.letters).len() >= whole_numbers::CODE
                {
                    before.partner = echo.partner;
                    tokens.remove(0);
                }
            }
            self.second_pieces += 1;
            self.written.extend(tokens);
            self.next = border;
        } else {
            let fallback: Vec<Token> = (self.next..end)
                .filter(|&i| !self.letters[i].is_empty())
                .map(|i| Token::from_word(&self.first[i], i))
                .collect();
            self.written.extend(fallback);
            self.first_pieces += 1;
            self.next = end;
        }

        // Mirrors Swift's `defer`: runs after `self.written` is updated.
        if !is_last && is_sentence.is_none() && ending != Border::Sentence {
            self.cuts.push((self.written.len(), border));
        }
    }

    /// Words before a cut that nobody will hear again stand as the first one
    /// wrote them (`LeadingEnglish.pay(_:)`).
    fn pay(&self, tokens: &mut Vec<Token>) {
        let written: BTreeSet<usize> = tokens.iter().filter_map(|t| t.partner).collect();
        let limit = self.next.max(self.owed);
        for place in self.next..limit {
            if written.contains(&place) || self.letters[place].is_empty() {
                continue;
            }
            let pos = tokens
                .iter()
                .rposition(|t| t.partner.is_some_and(|p| p < place))
                .map_or(0, |idx| idx + 1);
            tokens.insert(pos, Token::from_word(&self.first[place], place));
        }
    }

    /// Produces the final text and timed words, with paragraph marks behind
    /// sentences followed by a long pause. Returns `None` when the take is not
    /// finished or when the first recognizer wrote every piece.
    pub fn outcome(&self, keeping: &BTreeSet<usize>) -> Option<Outcome> {
        if self.next < self.first.len()
            || self.second_pieces == 0
            || self.written.is_empty()
            || !Self::is_in_order(&self.written)
        {
            return None;
        }
        let mut written = self.written.clone();
        for &cut in &self.cuts {
            self.join(cut, &mut written);
        }
        self.keep(keeping, &mut written);
        self.time(&mut written, 0..self.first.len());
        let breaks = Self::paragraphs(&written, &self.first);
        let mut text = String::new();
        let mut words = Vec::with_capacity(written.len());
        for (index, token) in written.iter().enumerate() {
            if index > 0 {
                if breaks.contains(&index) {
                    text.push(PARAGRAPH_MARK);
                } else {
                    text.push(' ');
                }
            }
            text.push_str(&token.text);
            for part in token.text.split(' ').filter(|p| !p.is_empty()) {
                words.push(HeardWord {
                    text: part.to_string(),
                    start: token.start,
                    end: token.end,
                    certainty: token.certainty,
                });
            }
        }
        Some(Outcome {
            text,
            words,
            reason: if self.first_pieces == 0 {
                Reason::Led
            } else {
                Reason::Repaired
            },
        })
    }

    fn start(&self) -> f64 {
        let before = if self.next > 0 {
            self.first[self.next - 1].end
        } else {
            0.0
        };
        if self.next >= self.first.len() {
            return before;
        }
        let mid = if self.next > 0 {
            (before + self.first[self.next].start) / 2.0
        } else {
            0.0
        };
        before.max(mid).max(self.first[self.next].start - KEPT)
    }

    fn over(&self) -> f64 {
        let last_end = self.first.last().map_or(0.0, |w| w.end);
        self.length.min(last_end + KEPT)
    }

    fn tokens(text: &str) -> Vec<Token> {
        let mut all: Vec<Token> = Vec::new();
        for raw in text.split_whitespace() {
            let token = Token::new(raw);
            if token.letters.is_empty() && !all.is_empty() {
                if let Some(last) = all.last_mut() {
                    last.text.push(' ');
                    last.text.push_str(&token.text);
                }
            } else {
                all.push(token);
            }
        }
        all.retain(|t| !t.letters.is_empty());
        all
    }

    fn pair(&self, tokens: &mut [Token], words: Range<usize>) {
        let columns = words.len();
        if tokens.is_empty() || columns == 0 {
            return;
        }
        let mut value = vec![0.0_f64; tokens.len() * columns];
        for (row, token) in tokens.iter().enumerate() {
            for col in 0..columns {
                value[row * columns + col] =
                    Self::likeness(&token.letters, &self.letters[words.start + col]);
            }
        }
        let width = columns + 1;
        let mut best = vec![0.0_f64; (tokens.len() + 1) * width];
        for row in 0..tokens.len() {
            for col in 0..columns {
                let up = best[row * width + col + 1];
                let left = best[(row + 1) * width + col];
                let diag = best[row * width + col] + value[row * columns + col];
                best[(row + 1) * width + col + 1] = up.max(left).max(diag);
            }
        }
        let mut row = tokens.len();
        let mut col = columns;
        while row > 0 && col > 0 {
            let here = best[row * width + col];
            let own = value[(row - 1) * columns + (col - 1)];
            if own > 0.0 && here == best[(row - 1) * width + (col - 1)] + own {
                tokens[row - 1].partner = Some(words.start + col - 1);
                row -= 1;
                col -= 1;
            } else if here == best[(row - 1) * width + col] {
                row -= 1;
            } else {
                col -= 1;
            }
        }
    }

    fn likeness(one: &[char], other: &[char]) -> f64 {
        if one == other {
            return if one.is_empty() { 0.0 } else { 1.0 };
        }
        let longer = one.len().max(other.len());
        if (one.len().min(other.len()) as f64) < ALIKE * (longer as f64) {
            return 0.0;
        }
        let mut row: Vec<usize> = (0..=other.len()).collect();
        for (i, &letter) in one.iter().enumerate() {
            let mut diagonal = row[0];
            row[0] = i + 1;
            for (j, &candidate) in other.iter().enumerate() {
                let above = row[j + 1];
                let cost = usize::from(letter != candidate);
                row[j + 1] = (above + 1).min(row[j] + 1).min(diagonal + cost);
                diagonal = above;
            }
        }
        let sim = 1.0 - (row[other.len()] as f64) / (longer as f64);
        if sim >= ALIKE {
            sim / 2.0
        } else {
            0.0
        }
    }

    fn sentence(&self, tokens: &[Token], end: usize) -> Option<(usize, usize)> {
        if tokens.len() < 2 {
            return None;
        }
        let start = self.start();
        for index in (1..tokens.len()).rev() {
            if !tokens[index - 1].ends_sentence() {
                continue;
            }
            let (Some(after), Some(before)) = (tokens[index].partner, tokens[index - 1].partner)
            else {
                continue;
            };
            if self.letters[after] == tokens[index].letters
                && self.letters[before] == tokens[index - 1].letters
                && after < end
                && self.first[after].start - start > SHORTEST
            {
                return Some((index, before + 1));
            }
        }
        None
    }

    fn gaps(tokens: &[Token], words: Range<usize>) -> Vec<(Range<usize>, Range<usize>)> {
        let mut result = Vec::new();
        let mut before_tok = 0usize;
        let mut before_word = words.start;
        for (index, token) in tokens.iter().enumerate() {
            if let Some(word) = token.partner {
                result.push((before_tok..index, before_word..word.max(before_word)));
                before_tok = index + 1;
                before_word = word + 1;
            }
        }
        result.push((before_tok..tokens.len(), before_word..words.end));
        result
    }

    fn cut(&self, tokens: &mut Vec<Token>, words: Range<usize>) {
        let own_numbers = self.own_numbers(&words);
        let next = words.end;
        for (run, said) in Self::gaps(tokens, words).into_iter().rev() {
            let count = self.spoken_count(&tokens[run.clone()], &own_numbers);
            if count < FOREIGN || count <= 2 * said.len() {
                continue;
            }
            // Only excuse a short tail when its last word and whole code
            // open the next piece, e.g. “use 294-0044” straddling the cut.
            if (2..FOREIGN).contains(&run.len())
                && run.end == tokens.len()
                && next + 1 < self.letters.len()
                && tokens[run.end - 2].letters == self.letters[next]
                && digits(&self.letters[next + 1]).len() >= whole_numbers::CODE
                && digits(&tokens[run.end - 1].letters) == digits(&self.letters[next + 1])
            {
                continue;
            }
            // Their own number may stand there in words, one for each digit.
            let number: Vec<usize> = said
                .clone()
                .filter(|&place| self.letters[place].iter().any(char::is_ascii_digit))
                .collect();
            if number.is_empty() {
                Self::remove(run, tokens);
            } else if let Some(others) = self.others(&run, &said, tokens, &number) {
                for place in others.into_iter().rev() {
                    Self::remove(place, tokens);
                }
            } else {
                let number = number
                    .into_iter()
                    .map(|place| Token::from_word(&self.first[place], place))
                    .collect();
                Self::put(number, run, tokens);
            }
        }
    }

    /// Digit sequences (2+ digits) spoken by the owner anywhere in the piece,
    /// whether written in figures ("4831"), spoken digit by digit ("three one three one"),
    /// or written in English number words ("ninety nine").
    fn own_numbers(&self, words: &Range<usize>) -> Vec<String> {
        let mut found: Vec<String> = Vec::new();
        let mut run_digits: Vec<char> = Vec::new();
        let mut run_number_words: Vec<String> = Vec::new();
        let flush_digits = |run: &mut Vec<char>, out: &mut Vec<String>| {
            if run.len() >= 2 {
                out.push(run.iter().collect());
            }
            run.clear();
        };
        let flush_words = |run: &mut Vec<String>, out: &mut Vec<String>| {
            if !run.is_empty() {
                let text = run.join(" ");
                let written = en_numbers::write(&format!("in {text}"));
                let digits_only: String = written
                    .chars()
                    .skip(3)
                    .filter(char::is_ascii_digit)
                    .collect();
                if digits_only.len() >= 2 {
                    out.push(digits_only);
                }
                run.clear();
            }
        };
        for place in words.clone() {
            let d = digits(&self.letters[place]);
            if !d.is_empty() {
                // Never borrow the join of two codes (“8519 9274” is not “99”).
                if d.len() >= whole_numbers::CODE
                    && place > words.start
                    && digits(&self.letters[place - 1]).len() >= whole_numbers::CODE
                {
                    flush_digits(&mut run_digits, &mut found);
                }
                if d.len() >= 2 {
                    found.push(d.iter().collect());
                }
                run_digits.extend(d);
            } else {
                flush_digits(&mut run_digits, &mut found);
            }
            let word: String = self.letters[place].iter().collect();
            if !word.is_empty() && en_numbers::is_number_word(&word) {
                run_number_words.push(word);
            } else {
                flush_words(&mut run_number_words, &mut found);
            }
        }
        flush_digits(&mut run_digits, &mut found);
        flush_words(&mut run_number_words, &mut found);
        found
    }

    /// Spoken words in a gap: a foreign number of two or more digits ("99", "9999")
    /// beside other words counts as its spoken digits (up to `SPOKEN`), not as a
    /// single token. Any number matching the owner's own digits counts as one.
    fn spoken_count(&self, slice: &[Token], own_numbers: &[String]) -> usize {
        if slice.len() < 2 {
            return slice.len();
        }
        slice
            .iter()
            .map(|token| {
                let is_digit_token = !token.letters.is_empty()
                    && token
                        .letters
                        .iter()
                        .all(|&c| c.is_ascii_digit() || c == '-');
                if !is_digit_token {
                    return 1;
                }
                let d: String = token
                    .letters
                    .iter()
                    .copied()
                    .filter(char::is_ascii_digit)
                    .collect();
                if d.len() < 2 {
                    return 1;
                }
                let matches_own = own_numbers
                    .iter()
                    .any(|own| own.contains(&d) || d.contains(own.as_str()));
                if matches_own {
                    1
                } else {
                    d.len().min(SPOKEN)
                }
            })
            .sum()
    }

    fn remove(run: Range<usize>, tokens: &mut Vec<Token>) {
        let last = &tokens[run.end - 1];
        let mark = last
            .text
            .chars()
            .rev()
            .find(|c| SENTENCE_ENDING.contains(c))
            .filter(|_| last.ends_sentence());
        if let (Some(before), Some(mark)) = (run.start.checked_sub(1), mark) {
            if !tokens[before].ends_sentence() {
                let trimmed = tokens[before]
                    .text
                    .trim_end_matches([',', ';', ':', '-', '\u{2013}', '\u{2014}']);
                tokens[before].text = format!("{trimmed}{mark}");
            }
        }
        tokens.drain(run);
    }

    /// What a stranger said around their long numbers, which stand there in parts ("four
    /// eight three one", "+1 555 801 0134"). One or two words between two of them are
    /// theirs ("read back"), and beside one where they said a word there themselves. None
    /// where the digits can't be theirs: too few or too many of them.
    fn others(
        &self,
        run: &Range<usize>,
        said: &Range<usize>,
        tokens: &[Token],
        number: &[usize],
    ) -> Option<Vec<Range<usize>>> {
        let theirs: Vec<char> = number
            .iter()
            .flat_map(|&place| {
                self.letters[place]
                    .iter()
                    .copied()
                    .filter(char::is_ascii_digit)
            })
            .collect();
        let digits = |place: usize| {
            let digits = digits(&tokens[place].letters);
            if digits.len() < 2 || theirs.windows(digits.len()).any(|part| part == digits) {
                digits.len()
            } else {
                0
            }
        };
        let mut rows: Vec<Range<usize>> = Vec::new();
        for place in run.clone().filter(|&place| digits(place) > 0) {
            match rows.last_mut() {
                Some(last) if last.end == place => last.end += 1,
                _ => rows.push(place..place + 1),
            }
        }
        rows.retain(|row| row.clone().map(digits).sum::<usize>() >= FOREIGN);
        let written: usize = rows.iter().flat_map(Clone::clone).map(digits).sum();
        let (begin, end) = (rows.first()?.start, rows.last()?.end);
        if 2 * written < theirs.len() || written >= theirs.len() + FOREIGN {
            return None;
        }
        let mut around = vec![(run.start..begin, said.start < number[0])];
        around.extend(
            rows.windows(2)
                .map(|pair| (pair[0].end..pair[1].start, true)),
        );
        around.push((end..run.end, number[number.len() - 1] + 1 < said.end));
        around.retain(|(place, is_theirs)| !place.is_empty() && (!is_theirs || place.len() > 2));
        Some(around.into_iter().map(|(place, _)| place).collect())
    }

    fn agrees(&self, tokens: &[Token], words: Range<usize>) -> bool {
        if tokens.is_empty() {
            return !words.clone().any(|i| self.is_said(i));
        }
        let mut spelled_total = 0usize;
        let mut spelled_unpartnered = 0usize;
        for token in tokens {
            if !token.is_number() {
                spelled_total += 1;
                if token.partner.is_none() {
                    spelled_unpartnered += 1;
                }
            }
        }
        if (spelled_unpartnered as f64) > STRANGE * (spelled_total as f64) {
            return false;
        }
        let said = self.said(words.clone());
        let is_loss = |count: isize| count >= 3 && (count as f64) > MISSING * (said.len() as f64);
        let length: usize = tokens
            .iter()
            .map(|t| if t.is_number() { SPOKEN } else { 1 })
            .sum();
        if is_loss(said.len() as isize - length as isize) {
            return false;
        }
        let mut missing = 0usize;
        for (tok_range, word_range) in Self::gaps(tokens, words) {
            let extra = tok_range.len();
            let gone = word_range.clone().filter(|w| said.contains(w)).count();
            if extra >= INVENTED && extra > 2 * word_range.len() {
                return false;
            }
            let lost = if extra > 0 {
                gone.saturating_sub(SPOKEN * extra)
            } else {
                gone
            };
            if lost >= HOLE {
                return false;
            }
            missing += lost;
        }
        !is_loss(missing as isize)
    }

    fn said(&self, words: Range<usize>) -> BTreeSet<usize> {
        let all: Vec<usize> = words.filter(|&i| self.is_said(i)).collect();
        let mut said: BTreeSet<usize> = all.iter().copied().collect();
        for index in 0..all.len() {
            for step in 1..=3 {
                if index + 2 * step <= all.len()
                    && (0..step).all(|k| {
                        self.letters[all[index + k]] == self.letters[all[index + step + k]]
                    })
                {
                    for &id in &all[index..index + step] {
                        said.remove(&id);
                    }
                }
            }
        }
        said
    }

    fn is_said(&self, index: usize) -> bool {
        !self.letters[index].is_empty() && !clean::is_only_hesitation(&self.first[index].text)
    }

    fn join(&self, cut: (usize, usize), tokens: &mut [Token]) {
        let (cut_token, cut_word) = cut;
        if cut_token == 0
            || cut_token >= tokens.len()
            || cut_word == 0
            || cut_word >= self.first.len()
        {
            return;
        }
        let before = &self.first[cut_word - 1];
        let after = &self.first[cut_word];
        let has_stop = tokens[cut_token - 1].text.ends_with('.');
        if has_stop {
            if after.start - before.end >= MINIMUM_PAUSE_SECS
                || Token::new(before.text.clone()).ends_sentence()
            {
                return;
            }
            tokens[cut_token - 1].text.pop();
        } else if tokens[cut_token - 1].ends_sentence() {
            return;
        }
        let next = &tokens[cut_token].text;
        let Some((place, ch)) = next.char_indices().find(|&(_, c)| is_letter(c)) else {
            return;
        };
        let after_place = place + ch.len_utf8();
        if !is_capital(ch)
            || next[after_place..].chars().any(is_capital)
            || next[place..]
                .chars()
                .take_while(|&c| is_letter(c))
                .eq(['I'])
            || after
                .text
                .chars()
                .find(|&c| is_letter(c))
                .is_some_and(is_capital)
        {
            return;
        }
        let lowered: String = ch.to_lowercase().collect();
        tokens[cut_token]
            .text
            .replace_range(place..after_place, &lowered);
    }

    fn keep(&self, keeping: &BTreeSet<usize>, tokens: &mut Vec<Token>) {
        let mut index = if keeping.is_empty() {
            0
        } else {
            self.first.len()
        };
        while index > 0 {
            if !keeping.contains(&(index - 1)) {
                index -= 1;
                continue;
            }
            let last = index;
            while index > 0 && keeping.contains(&(index - 1)) {
                index -= 1;
            }
            let kept = index..last;
            let from = tokens
                .iter()
                .rposition(|t| t.partner.is_some_and(|p| p < kept.start))
                .map_or(0, |pos| pos + 1);
            let to = tokens
                .iter()
                .position(|t| t.partner.is_some_and(|p| p >= kept.end))
                .unwrap_or(tokens.len());
            let found: Vec<usize> = (from..from.max(to))
                .filter(|&i| tokens[i].partner.is_some())
                .collect();
            let place =
                if let (Some(&first_found), Some(&last_found)) = (found.first(), found.last()) {
                    first_found..last_found + 1
                } else {
                    from..from.max(to)
                };
            if place.is_empty() || place.len() > 3 * kept.len() {
                continue;
            }
            let existing_letters: Vec<char> = tokens[place.clone()]
                .iter()
                .flat_map(|t| t.letters.iter().copied())
                .collect();
            let kept_letters: Vec<char> = kept
                .clone()
                .flat_map(|i| self.letters[i].iter().copied())
                .collect();
            if existing_letters == kept_letters {
                continue;
            }
            let names: Vec<Token> = kept
                .filter(|&i| !self.letters[i].is_empty())
                .map(|i| Token::from_word(&self.first[i], i))
                .collect();
            if !names.is_empty() {
                Self::put(names, place, tokens);
            }
        }
    }

    /// The first one's long numbers instead of the second one's (`whole_numbers`). It
    /// writes a code digit by digit and in words ("one one three three"): there the
    /// figures stand, whoever wrote them. A number it wrote as one ("555-0134") stays
    /// as it is.
    fn keep_numbers(&self, tokens: &mut Vec<Token>, words: Range<usize>) {
        let mut timed = tokens.clone();
        self.time(&mut timed, words.clone());
        let word = |letters: &Vec<char>, text: &str, start: f64, end: f64| whole_numbers::Word {
            letters: letters.clone(),
            time: (start, start.max(end)),
            is_amount: whole_numbers::is_amount(text),
        };
        let leading: Vec<_> = timed
            .iter()
            .map(|token| word(&token.letters, &token.text, token.start, token.end))
            .collect();
        let partners: Vec<_> = tokens
            .iter()
            .map(|token| token.partner.map(|partner| partner - words.start))
            .collect();
        let first: Vec<_> = words
            .clone()
            .map(|place| {
                word(
                    &self.letters[place],
                    &self.first[place].text,
                    self.first[place].start,
                    self.first[place].end,
                )
            })
            .collect();
        for place in whole_numbers::places(&leading, &partners, &first, |_| true) {
            let number: Vec<usize> = place
                .number
                .iter()
                .map(|index| index + words.start)
                .collect();
            let mut row = place.words.clone();
            let own: Vec<&[char]> = tokens[row.clone()]
                .iter()
                .map(|token| token.letters.as_slice())
                .collect();
            let other: Vec<&[char]> = number
                .iter()
                .map(|&index| self.letters[index].as_slice())
                .collect();
            // It writes the sign of a dialled number as a word or not at all.
            let is_dialled = number
                .first()
                .is_some_and(|&index| self.first[index].text.contains('+'))
                && !tokens[row.clone()]
                    .iter()
                    .any(|token| token.text.contains('+'));
            let spelled = own
                .iter()
                .filter(|word| word.len() == 1 || whole_numbers::spoken(word).is_some())
                .count();
            let is_spelled = 2 * spelled > own.len();
            let size = |words: &[&[char]]| {
                (
                    words.iter().map(|word| word.len()).sum::<usize>(),
                    words.len(),
                )
            };
            // At a cut, keep the groups of one complete number under one
            // partner so the unpaired tail is not trimmed as a partial word.
            let grouped_at_cut = place.is_same
                && row.len() > 1
                && row.end == tokens.len()
                && words.end < self.first.len()
                && number.len() == 1
                && number[0] + 1 == words.end;
            if place.is_same
                && !is_dialled
                && !grouped_at_cut
                && (!is_spelled || size(&own) <= size(&other))
            {
                continue;
            }
            if is_dialled
                && row.start > 0
                && tokens[row.start - 1].letters.iter().collect::<String>() == "plus"
            {
                row.start -= 1;
            }
            let is_figure = tokens[row.clone()]
                .iter()
                .any(|token| token.text.contains(|c: char| c.is_ascii_digit()));
            if !is_figure || number.is_empty() || place.is_same && is_spelled {
                let number = number
                    .into_iter()
                    .map(|index| Token::exchanged(&self.first[index], index))
                    .collect();
                Self::put(number, row, tokens);
                continue;
            }
            // Its letters and signs around the digits stay: "$12.98" is a price.
            let said: Vec<&str> = number
                .iter()
                .map(|&index| self.first[index].text.as_str())
                .collect();
            let written: Vec<&str> = tokens[place.words]
                .iter()
                .map(|token| token.text.as_str())
                .collect();
            let (groups, _) = whole_numbers::texts(&said, &written);
            let texts = if grouped_at_cut {
                vec![groups.join(" ")]
            } else {
                groups
            };
            let is_word_for_word = texts.len() == number.len();
            let texts: Vec<Token> = texts
                .into_iter()
                .enumerate()
                .map(|(place, text)| {
                    let mut token = Token::new(text);
                    if is_word_for_word {
                        let word = &self.first[number[place]];
                        token.partner = Some(number[place]);
                        token.is_put_in = true;
                        (token.start, token.end) = (word.start, word.end);
                        token.certainty = word.certainty;
                    }
                    token
                })
                .collect();
            tokens.splice(row, texts);
        }
        self.let_go(tokens);
        self.keep_years(tokens, words.clone());
        self.forget_repeats(tokens, words);
    }

    /// Whether the first one's words stand in the order they were heard, each once. All
    /// that lies between two of them is counted on it.
    fn is_in_order(tokens: &[Token]) -> bool {
        let partners: Vec<usize> = tokens.iter().filter_map(|token| token.partner).collect();
        partners.windows(2).all(|pair| pair[0] < pair[1])
    }

    /// A word that was laid beside one on the other side of a number, or beside a digit
    /// of it, has no partner any more.
    fn let_go(&self, tokens: &mut [Token]) {
        if Self::is_in_order(tokens) {
            return;
        }
        let mut least = None;
        for token in tokens.iter_mut().filter(|token| token.partner.is_some()) {
            if token.is_put_in {
                least = least.max(token.partner);
            } else if token.partner <= least {
                token.partner = None;
            }
        }
        let mut most = Some(self.first.len());
        for token in tokens
            .iter_mut()
            .rev()
            .filter(|token| token.partner.is_some())
        {
            if token.is_put_in {
                most = most.min(token.partner);
            } else if token.partner >= most {
                token.partner = None;
            }
        }
    }

    /// A word that is only like one of the first one's doesn't go over a long number that
    /// both have: "3131 not 7891" beside "note 3131 7891". There it has no partner.
    fn leave_numbers(&self, tokens: &mut [Token], words: Range<usize>) {
        for word in words {
            let number = &self.letters[word];
            if number.len() < whole_numbers::CODE || digits(number).len() != number.len() {
                continue;
            }
            // Where the second one has written the same digits, in figures or one by one.
            let mut nearest: Option<Vec<usize>> = None;
            for from in 0..tokens.len() {
                let is_rest = |place: usize| {
                    tokens
                        .get(place)
                        .is_some_and(|token| !digits(&token.letters).is_empty())
                };
                if from > 0 && tokens[from - 1].partner.is_none() && is_rest(from - 1) {
                    continue;
                }
                let (mut written, mut to) = (Vec::new(), from);
                while written.len() < number.len() && is_rest(to) {
                    written.extend(digits(&tokens[to].letters));
                    to += 1;
                }
                if written != *number || is_rest(to) {
                    continue;
                }
                let goes_over = |place: &usize| {
                    tokens[*place].partner.is_some_and(|partner| {
                        *place < from && partner > word || *place >= to && partner < word
                    })
                };
                let over: Vec<usize> = (0..tokens.len()).filter(goes_over).collect();
                if nearest
                    .as_ref()
                    .is_none_or(|other| over.len() < other.len())
                {
                    nearest = Some(over);
                }
            }
            let over = nearest.unwrap_or_default();
            let is_same = |place: &usize| {
                tokens[*place]
                    .partner
                    .is_some_and(|partner| self.letters[partner] == tokens[*place].letters)
            };
            if !over.iter().any(is_same) {
                for place in over {
                    tokens[place].partner = None;
                }
            }
        }
    }

    /// The same for a number of four digits and more that it wrote in words, and as
    /// another one: "twenty twenty five" where the first one has 2024.
    fn keep_years(&self, tokens: &mut Vec<Token>, words: Range<usize>) {
        for (row, place) in Self::gaps(tokens, words).into_iter().rev() {
            if place.len() != 1 || row.len() < 2 {
                continue;
            }
            let number = &self.letters[place.start];
            let said: Vec<String> = tokens[row.clone()]
                .iter()
                .map(|token| token.letters.iter().collect())
                .collect();
            if number.len() < 4
                || !number.iter().all(char::is_ascii_digit)
                || !said.iter().all(|word| en_numbers::is_number_word(word))
            {
                continue;
            }
            let value: Vec<char> = en_numbers::write(&format!("in {}", said.join(" ")))
                .chars()
                .skip(3)
                .filter(|&c| c != ',')
                .collect();
            if value.len() == number.len()
                && value != *number
                && value.iter().all(char::is_ascii_digit)
            {
                Self::put(
                    vec![Token::from_word(&self.first[place.start], place.start)],
                    row,
                    tokens,
                );
            }
        }
    }

    /// The sound was cut inside a number, and the next piece has the end of it once
    /// more, or this one the beginning of the next. Only the same digits go, and only
    /// where the first one has none on this side.
    fn forget_repeats(&self, tokens: &mut Vec<Token>, words: Range<usize>) {
        let has_digits = |word: &Vec<char>| !digits(word).is_empty();
        let is_rest = |token: &&Token| token.partner.is_none() && has_digits(&token.letters);
        let is_repeat = |rest: &[char], number: &[char]| {
            // The 2 of a 12 may be the next amount.
            number.len() > 2 && !rest.is_empty() && (rest.len() < number.len() || rest.len() > 3)
        };
        if words.start > 0 && !has_digits(&self.letters[words.start]) {
            let count = tokens.iter().take_while(is_rest).count();
            let rest: Vec<char> = tokens[..count]
                .iter()
                .flat_map(|token| digits(&token.letters))
                .collect();
            let row = self.letters[..words.start]
                .iter()
                .rev()
                .take_while(|word| has_digits(word))
                .count();
            let before: Vec<char> = self.letters[words.start - row..words.start]
                .iter()
                .flat_map(|word| digits(word))
                .collect();
            if is_repeat(&rest, &before) && before.ends_with(&rest) {
                let is_capital = tokens[0]
                    .text
                    .chars()
                    .find(|&c| is_letter(c))
                    .is_some_and(is_capital);
                tokens.drain(..count);
                if let Some(next) = tokens.first_mut().filter(|_| is_capital) {
                    if let Some((place, letter)) =
                        next.text.char_indices().find(|&(_, c)| is_letter(c))
                    {
                        let capital: String = letter.to_uppercase().collect();
                        next.text
                            .replace_range(place..place + letter.len_utf8(), &capital);
                    }
                }
            }
        }
        if words.end < self.first.len() && !has_digits(&self.letters[words.end - 1]) {
            let count = tokens.iter().rev().take_while(is_rest).count();
            let from = tokens.len() - count;
            let rest: Vec<char> = tokens[from..]
                .iter()
                .flat_map(|token| digits(&token.letters))
                .collect();
            let next: Vec<char> = self.letters[words.end..]
                .iter()
                .take_while(|word| has_digits(word))
                .flat_map(|word| digits(word))
                .collect();
            if is_repeat(&rest, &next) && next.starts_with(&rest) {
                tokens.truncate(from);
            }
        }
    }

    /// Words of the first one in this place, with the marks that stood around it.
    /// Where nothing stood they come before the marks of the word before.
    fn put(mut words: Vec<Token>, place: Range<usize>, tokens: &mut Vec<Token>) {
        if place.is_empty() && (words.is_empty() || place.start == 0) {
            tokens.splice(place, words);
            return;
        }
        let is_mark = |c: char| !is_word_character(c);
        if words.is_empty() {
            if place.start > 0 && tokens[place.end - 1].ends_sentence() {
                let last = &tokens[place.end - 1].text;
                let marks = last[last.trim_end_matches(is_mark).len()..].to_string();
                let before = &mut tokens[place.start - 1].text;
                *before = format!("{}{marks}", before.trim_end_matches(is_mark));
            }
            tokens.drain(place);
            return;
        }
        let end = if place.is_empty() {
            place.start - 1
        } else {
            place.end - 1
        };
        let bare = tokens[end].text.trim_end_matches(is_mark).len();
        let marks = tokens[end].text[bare..].to_string();
        let last = words.last_mut().expect("words that are not empty");
        last.text = format!("{}{marks}", last.text.trim_end_matches(is_mark));
        if place.is_empty() {
            tokens[end].text.truncate(bare);
        } else {
            // A phone number keeps its plus, whoever wrote it.
            let head: String = tokens[place.start]
                .text
                .chars()
                .take_while(|&c| is_mark(c))
                .collect();
            let own = words[0]
                .text
                .trim_start_matches(|c| is_mark(c) && (c != '+' || head.contains('+')));
            words[0].text = format!("{head}{own}");
        }
        tokens.splice(place, words);
    }

    fn time(&self, tokens: &mut [Token], words: Range<usize>) {
        let mut index = 0usize;
        while index < tokens.len() {
            if let Some(partner) = tokens[index].partner {
                tokens[index].start = self.first[partner].start;
                tokens[index].end = self.first[partner].end;
                tokens[index].certainty = self.first[partner].certainty;
                index += 1;
                continue;
            }
            let begin = index;
            while index < tokens.len() && tokens[index].partner.is_none() {
                index += 1;
            }
            let before = if begin == 0 {
                None
            } else {
                tokens[begin - 1].partner
            };
            let after = if index == tokens.len() {
                words.end
            } else {
                tokens[index].partner.unwrap_or(words.end)
            };
            let before = before.or_else(|| words.start.checked_sub(1));
            let free_start = before.map_or(0, |b| b + 1);
            let (t0, mut t1) = if free_start >= after {
                let lo = before.map_or(0.0, |b| self.first[b].end);
                let hi = if after < self.first.len() {
                    self.first[after].start
                } else {
                    self.length
                };
                // Overlapping decoder windows leave zero time at the right boundary.
                let lo = lo.min(hi);
                let most: f64 = tokens[begin..index]
                    .iter()
                    .map(|t| spoken_length_secs(&t.text))
                    .sum();
                let hi = if hi - lo > most { lo + most } else { hi };
                (lo, hi)
            } else {
                let lo = self.first[free_start].start;
                let hi = lo.max(self.first[after - 1].end);
                (lo, hi)
            };
            if t1 < t0 {
                t1 = t0;
            }
            let all: f64 = tokens[begin..index]
                .iter()
                .map(|t| t.letters.len() as f64)
                .sum();
            let span = t1 - t0;
            let mut share = 0.0_f64;
            for token in &mut tokens[begin..index] {
                token.start = if all > 0.0 {
                    t0 + span * share / all
                } else {
                    t0
                };
                share += token.letters.len() as f64;
                token.end = if all > 0.0 {
                    t0 + span * share / all
                } else {
                    t1
                };
            }
        }
    }

    fn paragraphs(written: &[Token], first: &[HeardWord]) -> BTreeSet<usize> {
        let mut breaks = BTreeSet::new();
        let paired: Vec<(usize, usize)> = written
            .iter()
            .enumerate()
            .filter_map(|(idx, tok)| tok.partner.map(|w| (idx, w)))
            .collect();
        for pair in paired.windows(2) {
            let (one_tok, one_word) = pair[0];
            let (two_tok, two_word) = pair[1];
            let is_long = (one_word..two_word).any(|word| {
                first[word + 1].start - first[word].start - spoken_length_secs(&first[word].text)
                    >= MINIMUM_PAUSE_SECS
            });
            if !is_long {
                continue;
            }
            if let Some(end) = (one_tok..two_tok).find(|&i| written[i].ends_sentence()) {
                breaks.insert(end + 1);
            }
        }
        breaks
    }
}

/// Splits a second-recognizer text behind its last sentence, returning the
/// sentence prefix, trailing rest, and split time in seconds
/// (`LeadingEnglish.parted(_:of:)`).
pub fn parted(text: &str, first: &[HeardWord]) -> Option<Parted> {
    let length = first.last().map_or(0.0, |w| w.end);
    let take = LeadingEnglish::new(first.to_vec(), length);
    let mut tokens = LeadingEnglish::tokens(text);
    take.pair(&mut tokens, 0..first.len());
    let (tok_idx, word_idx) = take.sentence(&tokens, first.len())?;
    let sentences = tokens[..tok_idx]
        .iter()
        .map(|t| t.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let rest = tokens[tok_idx..]
        .iter()
        .map(|t| t.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let at = (first[word_idx - 1].end + first[word_idx].start) / 2.0;
    Some(Parted {
        sentences,
        rest,
        at,
    })
}

/// Converts a time range in seconds to a clamped 16 kHz sample range inside
/// `0..count` (`LeadingEnglishSource.place(of:in:)`).
pub fn place(time: Range<f64>, count: usize) -> Range<usize> {
    let max_i = count as isize;
    let from = ((time.start * 16_000.0).round() as isize).clamp(0, max_i);
    let to = ((time.end * 16_000.0).round() as isize)
        .min(max_i)
        .max(from);
    (from as usize)..(to as usize)
}

/// Maps `SecondEar.keeping` plain-word indices back onto `words` indices
/// (`SecondEarSource.keeping(in:words:afterDictionary:)`).
///
/// Returns `None` when `text` does not match `words`'s non-empty tokens.
pub fn keeping_word_indices(
    text: &str,
    words: &[HeardWord],
    after_dictionary: &str,
    taught: &[DictionaryReplacement],
) -> Option<BTreeSet<usize>> {
    let text_tokens: Vec<&str> = text.split_whitespace().collect();
    let word_tokens: Vec<&str> = words
        .iter()
        .map(|w| w.text.as_str())
        .filter(|t| !t.is_empty())
        .collect();
    if text_tokens != word_tokens {
        return None;
    }
    let kept = second_ear::keeping(text, after_dictionary, taught);
    if kept.is_empty() {
        return Some(BTreeSet::new());
    }
    let mut places = BTreeSet::new();
    let mut next = 0usize;
    for (index, word) in words.iter().enumerate() {
        let count = second_ear::plain_words(&word.text).len();
        if (next..next + count).any(|p| kept.contains(&p)) {
            places.insert(index);
        }
        next += count;
    }
    Some(places)
}

/// Whether a take led by the second recognizer may replace the first one's
/// (`SecondEarSource.mayLead(_:insteadOf:of:unbroken:)`).
///
/// Checks that the trailing command, emptiness, spoken line breaks, take-backs,
/// and dictionary words all survive (without requiring `keeps_only_known_words`,
/// because leading may rephrase whole sentences).
pub fn may_lead(
    text: &str,
    first: &Run,
    second: &Run,
    unbroken_first: &Run,
    unbroken_second: &Run,
) -> bool {
    second.output.command == first.output.command
        && second.output.text.is_empty() == first.output.text.is_empty()
        && second_ear::may_replace_opt(text, unbroken_first, unbroken_second, None)
}

/// Keeps symbols and dictionary entries written as punctuation, while rejecting
/// bare recognizer punctuation (`"..."`) and standalone hesitations
/// (`CleanedTakeReading.hasContent(in:from:)`).
pub fn cleaned_has_content(run: &Run, recognized: &str) -> bool {
    let text = &run.output.text;
    if text.chars().any(is_unicode_symbol) {
        return true;
    }
    let words: String = text
        .chars()
        .filter(|&c| is_word_character(c) || c.is_whitespace())
        .collect();
    if words.chars().any(|c| !c.is_whitespace()) {
        return !clean::is_only_hesitation(&words);
    }
    text.chars().any(is_unicode_punctuation)
        && recognized.chars().any(is_word_character)
        && !run
            .provenance
            .after_dictionary
            .chars()
            .any(is_word_character)
}

/// Longest contiguous run of normalized words in `plain` missing from `cleaned`
/// (`VoiceCleaningAudit.longestLostWordRun`).
pub fn longest_lost_word_run(plain: &str, cleaned: &str) -> usize {
    let old = second_ear::letters_of(plain);
    if old.is_empty() {
        return 0;
    }
    let new = second_ear::letters_of(cleaned);
    if new.is_empty() {
        return old.len();
    }
    second_ear::steps(&old, &new)
        .into_iter()
        .filter(|step| !step.same)
        .map(|step| step.old.len())
        .max()
        .unwrap_or(0)
}

/// True when `minimum_run` or more words in a row of `plain` do not appear in
/// order in `cleaned` (`VoiceCleaningAudit.hasLostWordRun`).
pub fn has_lost_word_run(plain: &str, cleaned: &str, minimum_run: usize) -> bool {
    if minimum_run == 0 {
        return true;
    }
    longest_lost_word_run(plain, cleaned) >= minimum_run
}

/// Mean of `(sim_short + sim_long) / 2` across all voiced 80 ms FDDT rows
/// (`lock[step + 3] > 0.0`), or `None` when no step is voiced
/// (`TaughtEnglish.likeness(of:)`).
pub fn taught_likeness(lock: &[f32]) -> Option<f64> {
    if lock.len() < 4 {
        return None;
    }
    let mut sum = 0.0_f64;
    let mut voiced = 0usize;
    for row in lock.chunks_exact(4) {
        if row[3] > 0.0 {
            sum += (f64::from(row[0]) + f64::from(row[1])) / 2.0;
            voiced += 1;
        }
    }
    (voiced > 0).then(|| sum / voiced as f64)
}

/// TaughtEnglish.loudest compares the average once as Float. Pieces
/// of long takes never use a lesson intended for a whole recording.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EnglishLesson {
    Free,
    Locked,
    Unsure,
}

pub fn english_lesson(recorded: &[f32], whole_take: bool) -> EnglishLesson {
    if !whole_take || recorded.len() < 4 * TAUGHT_SHORTEST_STEPS || recorded.len() % 4 != 0 {
        return EnglishLesson::Free;
    }
    let Some(likeness) = leading_ear::loudest(recorded, 0.5).map(|x| x as f32) else {
        // A complete but unvoiced recording scores zero (TaughtEnglish).
        return EnglishLesson::Locked;
    };
    if likeness <= 0.20 {
        EnglishLesson::Locked
    } else if likeness <= 0.45 {
        EnglishLesson::Unsure
    } else {
        EnglishLesson::Free
    }
}

fn share(first: &[Vec<char>], text: &str) -> f64 {
    let other = taught_keys(text);
    word_edit_distance(first, &other) as f64 / first.len().max(other.len()).max(1) as f64
}

/// A free reading can be reconsidered once, using the length at key-up
/// even if a cached pause ended sooner.
pub fn reconsider(lesson: EnglishLesson, frozen: usize, first: &str, free: &str) -> bool {
    if lesson != EnglishLesson::Unsure || frozen > 12 * 16_000 {
        return false;
    }
    let words = taught_keys(first);
    !words.is_empty() && share(&words, free) > 0.2
}

pub fn nearer_to_first(locked: &str, free: &str, first: &str) -> bool {
    let first = taught_keys(first);
    share(&first, free) - share(&first, locked) > 0.2
}

/// EmptyTakeFallback.hasSpokenContent accepts symbols as well as words.
pub fn has_spoken_content(text: &str) -> bool {
    text.chars()
        .any(|c| c.is_alphanumeric() || is_unicode_symbol(c))
}

pub fn runaway(text: &str, samples: usize) -> bool {
    taught_keys(text).len() as f64 > 8.0 * samples as f64 / 16_000.0
}

/// Hesitation sounds ignored when checking whether a long helper reading
/// collapses to repeated short phrases (`CleanVerbatim.hesitationSounds`).
const LOOP_HESITATION_SOUNDS: &[&str] = &["uh", "uhh", "uhm", "um", "umm", "er", "erm"];

/// Whether a text says the same few words again and again (`EnglishEyesRule.loops`).
///
/// Exempts genuine lists ("No eggs, no milk, no sugar...") and paired digits
/// ("zero zero one, zero zero two...") where something new follows each repeat.
pub fn loops(text: &str) -> bool {
    use std::collections::{HashMap, HashSet};

    let words = taught_keys(text);
    if words.len() < 12 {
        return false;
    }
    let mut grouped: HashMap<&[char], Vec<usize>> = HashMap::new();
    for (index, word) in words.iter().enumerate() {
        grouped.entry(word.as_slice()).or_default().push(index);
    }
    for (word, places) in grouped {
        if places.len() * 5 <= words.len() * 2 {
            continue;
        }
        // "No eggs, no milk, no sugar": in a list something new comes after it each time.
        let after: Vec<&[char]> = places
            .iter()
            .filter_map(|&idx| words.get(idx + 1).map(Vec::as_slice))
            .collect();
        let different: HashSet<&[char]> = after.iter().copied().filter(|&w| w != word).collect();
        if different.len() * 2 > after.len() {
            continue;
        }
        // In "zero zero one, zero zero two..." each pair still leads to a new item.
        let paired = places.len() == 2 * different.len()
            && places.last().copied() != Some(words.len() - 1)
            && after
                .iter()
                .enumerate()
                .all(|(offset, &next)| (next == word) == (offset % 2 == 0));
        if !paired {
            return true;
        }
    }
    if goes_in_circles(&words) {
        return true;
    }
    if words.len() < 24 {
        return false;
    }
    let mut kept: Vec<&[char]> = Vec::new();
    for word in &words {
        let lower: String = word.iter().collect();
        if LOOP_HESITATION_SOUNDS.contains(&lower.as_str()) {
            continue;
        }
        kept.push(word.as_slice());
        for length in 1..=3 {
            if kept.len() >= length * 2
                && kept[kept.len() - length..] == kept[kept.len() - 2 * length..kept.len() - length]
            {
                kept.truncate(kept.len() - length);
                break;
            }
        }
    }
    kept.len() * 2 < words.len()
}

/// Whether four to twelve words come five times in a row (`EnglishEyesRule.goesInCircles`).
fn goes_in_circles(words: &[Vec<char>]) -> bool {
    (4..=12).any(|length| {
        let mut same = 0usize;
        for place in length..words.len() {
            if words[place] == words[place - length] {
                same += 1;
                if same >= 4 * length {
                    return true;
                }
            } else {
                same = 0;
            }
        }
        false
    })
}

/// Whether nobody but others spoke in a sound where the taught English helper
/// wrote `text` (`TaughtEnglish.isSomebodyElses(_:_:)`). Unsure, it is the owner's.
pub fn taught_is_somebody_elses(text: &str, lock: &[f32]) -> bool {
    if !taught_keys(text).is_empty() || lock.len() < 4 * TAUGHT_SHORTEST_STEPS {
        return false;
    }
    taught_likeness(lock).is_some_and(|l| l < TAUGHT_OWNER)
}

/// Whether `text` says about what the first recognizer heard there
/// (`TaughtEnglish.isNear(_:to:)`).
pub fn taught_is_near(text: &str, first: &[&str]) -> bool {
    let first_keys: Vec<Vec<char>> = first
        .iter()
        .map(|w| taught_key(w))
        .filter(|k| !k.is_empty())
        .collect();
    let second_keys = taught_keys(text);
    if second_keys.is_empty() {
        return false;
    }
    if first_keys.is_empty() {
        return true;
    }
    let dist = word_edit_distance(&first_keys, &second_keys);
    (dist as f64) <= TAUGHT_FAR * (first_keys.len().max(second_keys.len()) as f64)
}

fn taught_keys(text: &str) -> Vec<Vec<char>> {
    text.split_whitespace()
        .map(taught_key)
        .filter(|k| !k.is_empty())
        .collect()
}

fn taught_key(word: &str) -> Vec<char> {
    word.nfc()
        .collect::<String>()
        .to_lowercase()
        .chars()
        .filter(|&c| is_word_character(c))
        .collect()
}

fn word_edit_distance(one: &[Vec<char>], other: &[Vec<char>]) -> usize {
    let mut row: Vec<usize> = (0..=other.len()).collect();
    for (i, word) in one.iter().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        for (j, candidate) in other.iter().enumerate() {
            let above = row[j + 1];
            let cost = usize::from(word != candidate);
            row[j + 1] = (above + 1).min(row[j] + 1).min(diagonal + cost);
            diagonal = above;
        }
    }
    row[other.len()]
}

/// Whether `words` alone stand in both Russian and English — not merely one or
/// two borrowed Latin words inside Russian (`MixedEar.isMixed(_:)`).
pub fn is_mixed_ru_en(words: &[HeardWord]) -> bool {
    let word_lang = |word: &str| -> Option<Language> {
        let has_ru = word.chars().any(is_russian_letter);
        let has_en = word.chars().any(|c| c.is_ascii_alphabetic());
        if has_ru == has_en {
            None
        } else if has_ru {
            Some(Language::Russian)
        } else {
            Some(Language::English)
        }
    };
    let marks: Vec<Language> = words.iter().filter_map(|w| word_lang(&w.text)).collect();
    if !marks.contains(&Language::Russian) || !marks.contains(&Language::English) {
        return false;
    }
    let mut plain: Vec<(Language, usize)> = Vec::new();
    for lang in marks {
        if let Some(last) = plain.last_mut() {
            if last.0 == lang {
                last.1 += 1;
                continue;
            }
        }
        plain.push((lang, 1));
    }
    let mut has_ru = false;
    let mut has_en = false;
    for (index, &(lang, count)) in plain.iter().enumerate() {
        let effective =
            if plain.len() > 1 && lang == Language::English && count < MIXED_FEWEST_ENGLISH {
                let lo = index.saturating_sub(1);
                let hi = (index + 2).min(plain.len());
                let is_borrowed = plain[lo..hi]
                    .iter()
                    .any(|&(l, c)| l == Language::Russian && c >= MIXED_FEWEST_RUSSIAN);
                if is_borrowed {
                    Some(Language::Russian)
                } else {
                    None
                }
            } else if plain.len() > 1 && lang == Language::Russian && count < MIXED_FEWEST_RUSSIAN {
                None
            } else {
                Some(lang)
            };
        match effective {
            Some(Language::Russian) => has_ru = true,
            Some(Language::English) => has_en = true,
            None => {}
        }
    }
    has_ru && has_en
}

/// Matches Unicode General Category `S*` (Sm, Sc, Sk, So), matching Swift's
/// `Character.isSymbol`.
fn is_unicode_symbol(c: char) -> bool {
    match c {
        '$' | '+' | '<' | '=' | '>' | '^' | '`' | '|' | '~' => true,
        '\u{00A2}'..='\u{00A6}'
        | '\u{00A8}'..='\u{00A9}'
        | '\u{00AC}'
        | '\u{00AE}'..='\u{00B1}'
        | '\u{00B4}'
        | '\u{00B8}'
        | '\u{00D7}'
        | '\u{00F7}'
        | '\u{02C2}'..='\u{02C5}'
        | '\u{02D2}'..='\u{02DF}'
        | '\u{02E5}'..='\u{02EB}'
        | '\u{02ED}'
        | '\u{02EF}'..='\u{02FF}'
        | '\u{20A0}'..='\u{20CF}'
        | '\u{2190}'..='\u{27BF}'
        | '\u{2900}'..='\u{2BFF}'
        | '\u{1F000}'..='\u{1FAFF}' => true,
        '\u{2100}'..='\u{214F}' => !is_word_character(c),
        _ => false,
    }
}

/// Matches Unicode General Category `P*` (Pc, Pd, Ps, Pe, Pi, Pf, Po), matching
/// Swift's `Character.isPunctuation`.
fn is_unicode_punctuation(c: char) -> bool {
    if c.is_ascii() {
        return c.is_ascii_punctuation() && !is_unicode_symbol(c);
    }
    matches!(
        c,
        '\u{00A1}'
            | '\u{00A7}'
            | '\u{00AB}'
            | '\u{00B6}'..='\u{00B7}'
            | '\u{00BB}'
            | '\u{00BF}'
            | '\u{2010}'..='\u{2027}'
            | '\u{2030}'..='\u{205E}'
            | '\u{3001}'..='\u{3003}'
            | '\u{3008}'..='\u{3011}'
            | '\u{3014}'..='\u{301F}'
            | '\u{FE30}'..='\u{FE6B}'
            | '\u{FF01}'..='\u{FF0F}'
            | '\u{FF1A}'..='\u{FF20}'
            | '\u{FF3B}'..='\u{FF40}'
            | '\u{FF5B}'..='\u{FF65}'
    )
}

/// The digits a word is, "seven" and "294-0044", or none.
fn digits(word: &[char]) -> Vec<char> {
    if let Some(digit) = whole_numbers::spoken(word) {
        return vec![digit];
    }
    let digits: Vec<char> = word.iter().copied().filter(|&c| c != '-').collect();
    if digits.iter().all(char::is_ascii_digit) {
        digits
    } else {
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clean::PromptMode;
    use crate::pipeline::{Output, Provenance, TextPipeline};

    fn words(list: &[&str]) -> Vec<HeardWord> {
        list.iter()
            .enumerate()
            .map(|(i, &t)| HeardWord {
                text: t.to_string(),
                start: i as f64 * 0.5,
                end: i as f64 * 0.5 + 0.4,
                certainty: Some(0.95),
            })
            .collect()
    }

    #[test]
    fn clean_english_writing_and_times() {
        let first = words(&["um", "I", "think", "we", "we", "should", "ship", "it"]);
        let mut writer = LeadingEnglish::new(first, 4.5);
        assert!(writer.is_untouched());
        let piece = writer.piece().unwrap();
        assert_eq!(piece.words, 0..8);
        writer.take(Some("I think we should ship it."), false, Border::Open);
        assert!(writer.piece().is_none());
        let out = writer.outcome(&BTreeSet::new()).unwrap();
        assert_eq!(out.text, "I think we should ship it.");
        assert_eq!(out.reason, Reason::Led);
        assert_eq!(out.words.len(), 6);
        assert!((out.words[0].start - 0.5).abs() < 1e-9);
    }

    /// The English text of `second` where the first one has these words, each with its times.
    fn english(second: &str, first: &[(&str, f64, f64)], is_locked: bool) -> Option<String> {
        let first: Vec<HeardWord> = first
            .iter()
            .map(|&(text, start, end)| HeardWord {
                text: text.to_string(),
                start,
                end,
                certainty: Some(0.95),
            })
            .collect();
        let length = first.last().map_or(0.0, |word| word.end) + 0.5;
        let mut take = LeadingEnglish::new(first, length);
        while take.piece().is_some() {
            take.take(Some(second), is_locked, Border::Open);
        }
        take.outcome(&BTreeSet::new()).map(|out| out.text)
    }

    /// The first one has lost the word between two codes. It ended the app on the Mac: the
    /// same number stood before the word and behind it.
    #[test]
    fn the_same_code_twice_with_a_word_between() {
        let first = [
            ("read", 0.52, 0.86),
            ("table", 0.88, 1.14),
            ("4831", 1.16, 1.24),
            ("4831", 1.25, 1.99),
            ("by", 2.17, 2.48),
        ];
        let spelled = "Read table four eight three one or four eight three one.";
        assert_eq!(
            english(spelled, &first, true).as_deref(),
            Some("Read table 4831 or 4831.")
        );
        assert_eq!(
            english("Read table 4831 or 4831 by.", &first, true).as_deref(),
            Some("Read table 4831 or 4831 by.")
        );
    }

    #[test]
    fn a_word_never_goes_over_a_number() {
        let first = [
            ("deliver", 0.0, 0.3),
            ("note", 0.4, 0.7),
            ("3131", 0.8, 1.1),
            ("7891", 1.2, 1.5),
        ];
        let spelled = "Deliver three one three one not seven eight nine one";
        for is_locked in [true, false] {
            assert_eq!(
                english(spelled, &first, is_locked).as_deref(),
                Some("Deliver 3131 not 7891")
            );
        }
    }

    /// Times that run backwards, as where two windows of a recognizer overlap, end nothing.
    #[test]
    fn numbers_with_times_in_a_wrong_order_end_nothing() {
        let first = [
            ("code", 0.0, 0.3),
            ("4831", 2.4, 2.9),
            ("7891", 0.9, 1.2),
            ("for", 1.1, 1.0),
            ("4831", 0.4, 0.2),
            ("now", 3.0, 3.2),
        ];
        let turned: Vec<_> = first.iter().rev().copied().collect();
        for second in [
            "Code 4831 7891 for 4831 now",
            "Code four eight three one for seven eight nine one or 4831 now",
            "Code 48 31 for 78 91 now",
            "+",
            "Code for 4831 for 7891 for",
            "Now 4831 code 7891 for four",
        ] {
            for order in [&first[..], &turned, &first[2..]] {
                for is_locked in [true, false] {
                    assert_ne!(english(second, order, is_locked).as_deref(), Some(""));
                }
            }
        }
    }

    #[test]
    fn locked_foreign_run_cut_and_unlocked_invented_run_refused() {
        let first = words(&["we", "ship", "the", "release", "tomorrow"]);
        let noisy = "We ship the release, someone else said four extra words, tomorrow.";

        // Unlocked with 6 extra words -> rejected
        let mut unlocked = LeadingEnglish::new(first.clone(), 4.0);
        unlocked.piece();
        unlocked.take(
            Some("We ship the release one two three four five six tomorrow."),
            false,
            Border::Open,
        );
        assert!(unlocked.outcome(&BTreeSet::new()).is_none());

        // Locked with 5 extra words -> cut out, sentence kept
        let mut locked = LeadingEnglish::new(first, 4.0);
        locked.piece();
        locked.take(Some(noisy), true, Border::Open);
        let out = locked.outcome(&BTreeSet::new()).unwrap();
        assert_eq!(out.text, "We ship the release, tomorrow.");
        assert_eq!(out.reason, Reason::Led);
    }

    #[test]
    fn locked_foreign_run_ending_sentence_moves_period_to_previous_word() {
        let first = words(&["please", "check", "the", "build"]);
        let mut locked = LeadingEnglish::new(first, 3.0);
        locked.piece();
        locked.take(
            Some("Please check the build, and tell Bob hello today."),
            true,
            Border::Open,
        );
        let out = locked.outcome(&BTreeSet::new()).unwrap();
        assert_eq!(out.text, "Please check the build.");
    }

    /// The same cases as `testTheFirstOnesNumbersStayWhole` on the Mac.
    #[test]
    fn a_grouped_number_at_a_cut_stays_in_the_first_piece() {
        for (said, written, wanted) in [
            ("+441234", "plus 441 234", "+441 234"),
            ("+15550199", "+1 555 0199", "+1 555 0199"),
            ("4831", "48 31", "48 31"),
        ] {
            for locked in [false, true] {
                let heard = words(&["please", "call", said, "lunch", "in", "2024", "today"]);
                let mut writer = LeadingEnglish::new(heard, 4.0);
                assert_eq!(writer.piece_until(1.5), Some(0..3));
                writer.take(
                    Some(&format!("Please call {written}.")),
                    locked,
                    Border::Cut,
                );
                assert_eq!(writer.piece().unwrap().words, 3..7);
                writer.take(Some("After lunch in 2024 today."), locked, Border::Open);
                let outcome = writer.outcome(&BTreeSet::new()).unwrap();
                assert_eq!(
                    outcome.text,
                    format!("Please call {wanted} after lunch in 2024 today.")
                );
                assert!(outcome.words.windows(2).all(|w| w[0].start <= w[1].start));
            }
        }
    }

    #[test]
    fn the_first_ones_numbers_stay_whole() {
        let written = |first: &str, text: &str, is_locked: bool| {
            let heard = words(&first.split(' ').collect::<Vec<_>>());
            let length = heard.last().map_or(0.0, |word| word.end) + 0.2;
            let mut writer = LeadingEnglish::new(heard, length);
            writer.piece();
            writer.take(Some(text), is_locked, Border::Open);
            writer.outcome(&BTreeSet::new()).expect(first).text
        };
        for is_locked in [false, true] {
            for (first, second, whole) in [
                (
                    "the next one is 1133 then the number 54433 and here it ends",
                    "The next one is one one three three. Then the number five four four three three, and here it ends.",
                    "The next one is 1133. Then the number 54433, and here it ends.",
                ),
                (
                    "please write the code B7 7 0 1 and send it to the shop",
                    "Please write the code, and send it to the shop.",
                    "Please write the code B7 7 0 1, and send it to the shop.",
                ),
                (
                    "my number is 9955093 please call me tomorrow",
                    "My number is 99550. Please call me tomorrow.",
                    "My number is 9955093. Please call me tomorrow.",
                ),
                (
                    "please call +441234 today",
                    "Please call plus 441 234 today.",
                    "Please call +441 234 today.",
                ),
                (
                    "please call 5550134 today",
                    "Please call 555-0134 today.",
                    "Please call 555-0134 today.",
                ),
                (
                    "we moved here in 2024 and bought the shop",
                    "We moved here in twenty twenty five, and bought the shop.",
                    "We moved here in 2024, and bought the shop.",
                ),
                (
                    "2 or 3 people come at 9",
                    "Two or three people come at nine.",
                    "Two or three people come at nine.",
                ),
                (
                    "we need 25 sheets by noon",
                    "We need twenty five sheets by noon.",
                    "We need twenty five sheets by noon.",
                ),
                (
                    "the code is 1445. 3-1 and nothing more",
                    "The code is 144531, and nothing more.",
                    "The code is 144531, and nothing more.",
                ),
                (
                    "the code is one two three four",
                    "The code is 1234.",
                    "The code is 1234.",
                ),
            ] {
                assert_eq!(written(first, second, is_locked), whole, "{is_locked}");
            }
        }
        assert_eq!(
            written(
                "we moved here in 2010 and bought the shop",
                "We moved here in two thousand and ten and bought the shop.",
                true
            ),
            "We moved here in 2010 and bought the shop."
        );
        assert_eq!(
            written(
                "please leave slip 1234 by the door",
                "Please leave send 9999 now one two three four by the door.",
                true
            ),
            "Please leave 1234 by the door."
        );
    }

    #[test]
    fn hole_of_six_words_refuses_piece() {
        let first = words(&[
            "red", "blue", "green", "white", "black", "brown", "pink", "grey", "gold", "silver",
        ]);
        let mut writer = LeadingEnglish::new(first, 6.0);
        writer.piece();
        writer.take(Some("Red grey gold silver."), false, Border::Open);
        assert!(writer.outcome(&BTreeSet::new()).is_none());
    }

    #[test]
    fn keeping_preserves_taught_name_with_second_ear_marks() {
        let first = words(&["please", "ask", "Zhanna", "about", "the", "paper"]);
        let mut writer = LeadingEnglish::new(first, 4.0);
        writer.piece();
        writer.take(
            Some("Please ask \"Jana,\" about the paper."),
            false,
            Border::Open,
        );
        let keeping: BTreeSet<usize> = [2].into_iter().collect();
        let out = writer.outcome(&keeping).unwrap();
        assert_eq!(out.text, "Please ask \"Zhanna,\" about the paper.");

        let two_first = words(&["we", "move", "to", "Port", "Orlo", "next", "week"]);
        let mut two = LeadingEnglish::new(two_first, 4.0);
        two.piece();
        two.take(Some("We move to Portola next week."), false, Border::Open);
        let keeping_two: BTreeSet<usize> = [3, 4].into_iter().collect();
        assert_eq!(
            two.outcome(&keeping_two).unwrap().text,
            "We move to Port Orlo next week."
        );
    }

    #[test]
    fn cleaned_has_content_matches_swift_rules() {
        let make_run = |text: &str, after_dict: &str| Run {
            output: Output {
                text: text.to_string(),
                command: None,
            },
            provenance: Provenance {
                after_dictionary: after_dict.to_string(),
                final_text: text.to_string(),
                spans: Vec::new(),
            },
        };
        assert!(!cleaned_has_content(&make_run("...", "..."), "..."));
        assert!(!cleaned_has_content(&make_run("Um.", "Um."), "Um."));
        assert!(cleaned_has_content(&make_run("Uh-uh.", "Uh-uh."), "Uh-uh."));
        assert!(cleaned_has_content(&make_run("$", "$"), "$"));
        assert!(cleaned_has_content(&make_run("...", "..."), "ellipsis"));
        assert!(cleaned_has_content(&make_run("Hello.", "Hello."), "Hello."));

        // Also test via TextPipeline
        let pipe = TextPipeline {
            mode: PromptMode::Prose,
            ..Default::default()
        };
        let r = pipe.run("Hello world.");
        assert!(cleaned_has_content(&r, "Hello world."));
    }

    #[test]
    fn lost_word_run_counts_contiguous_missing_words() {
        assert_eq!(longest_lost_word_run("a b c d e f", "a f"), 4);
        assert!(has_lost_word_run("a b c d e f", "a f", MINIMUM_LOST_RUN));
        assert!(!has_lost_word_run("a b c d e", "a e", MINIMUM_LOST_RUN));
    }

    #[test]
    fn place_rounds_and_clamps() {
        assert_eq!(place(-1.0..1.5, 32_000), 0..24_000);
        assert_eq!(place(1.0..5.0, 32_000), 16_000..32_000);
        assert_eq!(place(3.0..1.0, 32_000), 32_000..32_000);
    }

    #[test]
    fn two_adjacent_codes_do_not_excuse_a_strangers_number() {
        let heard = words(&["close", "draft", "8519", "9274", "by"]);
        let mut writer = LeadingEnglish::new(heard, 3.0);
        writer.piece();
        writer.take(
            Some("Close draft eight five one nine not nine two seven four by 99 wire quartz."),
            true,
            Border::Open,
        );
        assert_eq!(
            writer.outcome(&BTreeSet::new()).unwrap().text,
            "Close draft 8519 not 9274 by."
        );
    }

    #[test]
    fn complete_phone_read_just_across_the_cut() {
        let heard = words(&[
            "green", "lantern", "parcel", "blue", "slip", "violet", "folder", "plain", "use",
            "294-0044", "share", "it", "with", "anyone", "today",
        ]);
        let mut writer = LeadingEnglish::new(heard, 8.0);
        assert_eq!(writer.piece_until(4.0), Some(0..8));
        writer.take(
            Some("Green lantern amber parcel blue slip violet folder plain ticket use 294-0044."),
            true,
            Border::Open,
        );
        writer.piece();
        writer.take(
            Some("Never share it with anyone today."),
            true,
            Border::Open,
        );
        let text = writer.outcome(&BTreeSet::new()).unwrap().text;
        assert_eq!(text.matches("294-0044").count(), 1, "{text}");
    }

    #[test]
    fn early_phone_and_recovered_copy_share_one_time() {
        let heard = words(&[
            "green",
            "lantern",
            "amber",
            "parcel",
            "blue",
            "violet",
            "folder",
            "plain",
            "call",
            "+49301234",
            "after",
            "lunch",
            "in",
            "2024",
            "today",
        ]);
        let mut writer = LeadingEnglish::new(heard, 8.0);
        assert_eq!(writer.piece_until(4.0), Some(0..8));
        writer.take(
            Some("Green lantern amber parcel blue slip violet folder plain ticket please call +49301234."),
            false,
            Border::Open,
        );
        writer.piece();
        writer.take(
            Some("After lunch twenty twenty four today."),
            false,
            Border::Open,
        );
        let out = writer.outcome(&BTreeSet::new()).unwrap();
        let phones: Vec<_> = out
            .words
            .iter()
            .filter(|w| w.text.contains("+49301234"))
            .collect();
        assert_eq!(phones.len(), 1, "{}", out.text);
        assert_eq!(phones[0].start, 4.5);
    }

    #[test]
    fn second_spoken_phone_still_appears_twice() {
        let heard = words(&["please", "call", "+49301234", "+49301234", "after", "lunch"]);
        let mut writer = LeadingEnglish::new(heard, 3.0);
        assert_eq!(writer.piece_until(1.5), Some(0..3));
        writer.take(Some("Please call +49301234."), false, Border::Open);
        writer.piece();
        writer.take(Some("+49301234 after lunch."), false, Border::Open);
        let out = writer.outcome(&BTreeSet::new()).unwrap();
        let times: Vec<_> = out
            .words
            .iter()
            .filter(|w| w.text.contains("+49301234"))
            .map(|w| w.start)
            .collect();
        assert_eq!(times, vec![1.0, 1.5], "{}", out.text);
    }

    #[test]
    fn loops_detects_circles_and_repetitions_while_keeping_lists_and_paired_digits() {
        // Too short to judge as a loop.
        assert!(!loops("yes yes yes yes yes yes yes yes yes yes yes"));
        // Dominant single word (> 40%) without new items after it.
        assert!(loops("yes yes yes yes yes yes yes yes yes yes yes yes"));
        // Genuine list: "no" is 50% of 14 words, yet every occurrence introduces a new item.
        assert!(!loops(
            "No eggs, no milk, no sugar, no butter, no flour, no salt, no bread."
        ));
        // Paired-digit list: "zero" is 67% of 15 words, each pair followed by a new digit.
        assert!(!loops(
            "zero zero one, zero zero two, zero zero three, zero zero four, zero zero five"
        ));
        // 4-word circle repeated 4 times is allowed; 5 times is a loop.
        assert!(!loops(&"check the draft now ".repeat(4)));
        assert!(loops(&"check the draft now ".repeat(5)));
        // 24+ words: strictly less than half survive after stripping hesitations and
        // collapsing 1..=3 word repeats.
        assert!(!loops(
            "one two one two three four three four five six five six \
             seven eight seven eight nine ten nine ten eleven twelve eleven twelve"
        ));
        assert!(loops(
            "one two one two one two three four three four five six five six \
             seven eight seven eight nine ten nine ten eleven twelve eleven twelve"
        ));
        // Normal English prose does not loop.
        assert!(!loops(
            "We should call the printer tomorrow morning and ask about the heavy paper stock \
             for the invitations before Friday afternoon."
        ));
    }
}
