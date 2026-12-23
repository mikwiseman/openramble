//! Crosses out what a person takes back while they dictate: "Send it to Anna,
//! no, to Peter" becomes "Send it to Peter".
//!
//! A small net, one for each language, says for every word how surely it goes.
//! The [`gate`] then lets words go only where a person corrects themselves, and
//! only when the net is sure. [`remaining`] writes the text without them.
//!
//! Nothing here reads a file, a clock or the network. The caller brings the
//! bytes of the model, and may map them into memory: they are read in place.

mod dense;
mod file;
mod gate;
mod net;
mod pieces;
mod remaining;
mod words;

pub use file::BadFile;
pub use gate::Language;
pub use remaining::remaining;

use net::Net;
use pieces::Pieces;
use std::ops::Range;

/// A word of the text, or one sign of punctuation.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Word {
    /// Where it stands in the text, in bytes.
    pub at: Range<usize>,
    pub goes: bool,
}

pub struct Tagger<'a> {
    language: Language,
    pieces: Pieces<'a>,
    net: Net<'a>,
}

impl<'a> Tagger<'a> {
    /// `bytes` is what `convert.py` writes.
    pub fn new(bytes: &'a [u8]) -> Result<Self, BadFile> {
        file::read(bytes)
    }

    /// Every word of the text, and whether it goes.
    pub fn mark(&self, text: &str) -> Vec<Word> {
        let at = words::cut(text);
        let words: Vec<&str> = at.iter().map(|at| &text[at.clone()]).collect();
        let goes = if gate::can_open(&words, self.language) {
            gate::goes(&words, &self.chances(&words), self.language)
        } else {
            vec![false; words.len()]
        };
        at.into_iter()
            .zip(goes)
            .map(|(at, goes)| Word { at, goes })
            .collect()
    }

    /// How surely each word goes, from 0 to 1. The first piece of a word
    /// decides, and a word without pieces stays.
    pub fn chances(&self, words: &[&str]) -> Vec<f32> {
        let mut chances = vec![0.0; words.len()];
        for stretch in self.stretches(words) {
            let mut ids = vec![self.pieces.start];
            let mut firsts = Vec::new();
            for (word, pieces) in stretch {
                firsts.push((word, ids.len()));
                ids.extend(pieces);
            }
            ids.push(self.pieces.end);
            let places: Vec<usize> = firsts.iter().map(|(_, place)| *place).collect();
            for ((word, _), chance) in firsts.iter().zip(self.net.chances(&ids, &places)) {
                chances[*word] = chance;
            }
        }
        chances
    }

    /// The words with their pieces, in as many stretches as the net needs to
    /// read them. A long text is cut after a sentence where there is one.
    fn stretches(&self, words: &[&str]) -> Vec<Stretch> {
        let room = self.net.positions - 2;
        let mut stretches = Vec::new();
        let mut open = Stretch::new();
        for (index, word) in words.iter().enumerate() {
            let mut pieces = self.pieces.of(word);
            pieces.truncate(room);
            if pieces.is_empty() {
                continue;
            }
            while length(&open) + pieces.len() > room {
                let end = open
                    .iter()
                    .rposition(|(word, _)| words::ends_sentence(words[*word]))
                    .map_or(open.len(), |at| at + 1);
                let next = open.split_off(end);
                stretches.push(std::mem::replace(&mut open, next));
            }
            open.push((index, pieces));
        }
        stretches.push(open);
        stretches
    }
}

/// Words by their place in the text, each with its pieces.
type Stretch = Vec<(usize, Vec<u32>)>;

fn length(stretch: &Stretch) -> usize {
    stretch.iter().map(|(_, pieces)| pieces.len()).sum()
}
