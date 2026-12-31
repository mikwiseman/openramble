//! Ramble in a browser tab: everything but the engine and the screen.
//!
//! The engine is a WebAssembly module of its own (`web/ramble/engine.c`). This
//! one holds what stands around it on every other platform too: the sound made
//! ready for the engine, the text pipeline, and the check of the model file.
//!
//! JavaScript and Rust share no types, so they talk over a desk: JavaScript
//! asks for room, lays its bytes there, calls, and reads the answer.

use ramble_audio::{pauses, prepare_for_engine, quiet, resample::resample};
use ramble_model::manifest::Manifest;
use ramble_text::{pipeline::TextPipeline, shape, starter};
use sha2::{Digest, Sha256};
use std::{cell::RefCell, ops::Range};

/// The longest sound the engine is given at once, as on every platform.
const LONGEST_SECONDS: usize = 30;

/// The small model: a tab has as little room as a phone. It has a manifest of
/// its own, because a tab keeps one file and would have to download a newer one
/// before it could write again, where a phone goes on with the file it has.
const MANIFEST: &str = include_str!("../../../web/ramble/model-manifest.json");

#[derive(Default)]
struct Desk {
    given: Vec<u8>,
    answer: Vec<u8>,
    sound: Vec<f32>,
    pieces: Vec<Range<usize>>,
    file: Sha256,
}

impl Desk {
    fn say(&mut self, text: &str) -> usize {
        self.answer = text.as_bytes().to_vec();
        self.answer.len()
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.given).into_owned()
    }

    /// Takes one channel of sound at `rate` and says in how many pieces the
    /// engine gets it. None when the sound cannot be read.
    fn listen(&mut self, rate: u32, dictated: bool) -> usize {
        let samples: Vec<f32> = self
            .given
            .chunks_exact(4)
            .map(|it| f32::from_le_bytes([it[0], it[1], it[2], it[3]]))
            .collect();
        self.given = Vec::new();
        self.sound = resample(&samples, rate).unwrap_or_default();
        if dictated {
            self.sound = quiet::raised(&self.sound).into_owned();
        }
        self.pieces = if self.sound.is_empty() {
            Vec::new()
        } else {
            pauses::pieces(&self.sound, LONGEST_SECONDS)
        };
        self.pieces.len()
    }

    /// Answers with the samples of one piece, and says how many bytes they are.
    fn piece(&mut self, at: usize) -> usize {
        let Some(range) = self.pieces.get(at).cloned() else {
            return 0;
        };
        self.answer = prepare_for_engine(&self.sound[range])
            .iter()
            .flat_map(|sample| sample.to_le_bytes())
            .collect();
        self.answer.len()
    }

    /// Turns what the engine heard into what a person would have typed.
    fn write(&mut self) -> usize {
        let mut pipeline = TextPipeline::with_replacements(starter::developer());
        pipeline.context.use_built_in_pack = true;
        let written = pipeline.process(&self.text()).text;
        self.say(&written)
    }

    fn shape(&mut self, recipe: usize) -> usize {
        let text = self.text();
        match shape::Recipe::ALL.get(recipe) {
            Some(recipe) => self.say(&shape::shape(&text, *recipe)),
            None => self.say(&text),
        }
    }

    /// Where the model is, how large it is, and what its bytes must add up to.
    fn model(&mut self) -> usize {
        let manifest = Manifest::parse(MANIFEST).expect("the manifest is part of this program");
        let file = &manifest.files[0];
        let said = format!(
            "{}\n{}\n{}",
            manifest.sources()[0].url(file),
            file.byte_count,
            file.sha256
        );
        self.say(&said)
    }

    fn sum_more(&mut self) {
        self.file.update(&self.given);
    }

    fn sum(&mut self) -> usize {
        let sum: String = std::mem::take(&mut self.file)
            .finalize()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect();
        self.say(&sum)
    }
}

thread_local! {
    static DESK: RefCell<Desk> = RefCell::default();
}

fn desk<T>(work: impl FnOnce(&mut Desk) -> T) -> T {
    DESK.with(|desk| work(&mut desk.borrow_mut()))
}

/// The names JavaScript calls.
///
/// A name can only leave a WebAssembly module as an unmangled symbol, which
/// Rust counts as unsafe because two of one name would clash. No pointer is
/// followed here: JavaScript gets the places of two buffers and never frees them.
#[allow(unsafe_code)]
mod names {
    use super::desk;

    /// A place for `bytes` bytes, for the next call to read.
    #[no_mangle]
    pub extern "C" fn ramble_room(bytes: usize) -> *mut u8 {
        desk(|it| {
            it.given.clear();
            it.given.resize(bytes, 0);
            it.given.as_mut_ptr()
        })
    }

    /// Where the last answer lies. Its length is what the call returned.
    #[no_mangle]
    pub extern "C" fn ramble_answer() -> *const u8 {
        desk(|it| it.answer.as_ptr())
    }

    #[no_mangle]
    pub extern "C" fn ramble_listen(rate: u32, dictated: bool) -> usize {
        desk(|it| it.listen(rate, dictated))
    }

    #[no_mangle]
    pub extern "C" fn ramble_piece(at: usize) -> usize {
        desk(|it| it.piece(at))
    }

    #[no_mangle]
    pub extern "C" fn ramble_write() -> usize {
        desk(|it| it.write())
    }

    #[no_mangle]
    pub extern "C" fn ramble_shape(recipe: usize) -> usize {
        desk(|it| it.shape(recipe))
    }

    #[no_mangle]
    pub extern "C" fn ramble_model() -> usize {
        desk(|it| it.model())
    }

    #[no_mangle]
    pub extern "C" fn ramble_sum_more() {
        desk(|it| it.sum_more())
    }

    #[no_mangle]
    pub extern "C" fn ramble_sum() -> usize {
        desk(|it| it.sum())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn given(bytes: &[u8]) -> Desk {
        Desk {
            given: bytes.to_vec(),
            ..Desk::default()
        }
    }

    fn sound(samples: impl Iterator<Item = f32>) -> Desk {
        given(&samples.flat_map(f32::to_le_bytes).collect::<Vec<u8>>())
    }

    fn answer(desk: &Desk, length: usize) -> &str {
        assert_eq!(desk.answer.len(), length);
        std::str::from_utf8(&desk.answer).unwrap()
    }

    #[test]
    fn words_are_written_as_on_every_platform() {
        let mut desk =
            given("Um, so the deploy failed, uh, scratch that, the deploy passed.".as_bytes());
        let length = desk.write();
        assert_eq!(answer(&desk, length), "The deploy passed.");
    }

    #[test]
    fn a_list_is_shaped_and_an_unknown_shape_changes_nothing() {
        let mut desk = given(b"Buy milk. Call Anna.");
        let length = desk.shape(0);
        assert!(answer(&desk, length).starts_with("- "));
        let length = desk.shape(99);
        assert_eq!(answer(&desk, length), "Buy milk. Call Anna.");
    }

    #[test]
    fn a_minute_from_a_microphone_comes_in_pieces_and_nothing_is_lost() {
        let rate = 48_000;
        let tone = |at: usize| 0.2 * (at as f32 * 0.03).sin() * ((at / rate) % 7).min(1) as f32;
        let mut desk = sound((0..rate * 60).map(tone));
        let pieces = desk.listen(rate as u32, true);
        assert!(pieces >= 2);
        let samples: usize = (0..pieces).map(|at| desk.piece(at) / 4).sum();
        assert!((samples as i64 - 60 * 16_000).abs() < 200, "{samples}");
        assert_eq!(desk.piece(pieces), 0);
    }

    #[test]
    fn no_sound_is_no_piece() {
        assert_eq!(given(&[]).listen(48_000, true), 0);
        assert_eq!(sound([0.1].into_iter()).listen(0, true), 0);
    }

    #[test]
    fn the_model_is_the_small_one_and_its_sum_can_be_checked_in_parts() {
        let mut desk = Desk::default();
        let length = desk.model();
        let said = answer(&desk, length).to_owned();
        let lines: Vec<&str> = said.lines().collect();
        assert!(lines[0].starts_with("https://huggingface.co/mikwiseman/"));
        assert_eq!(lines[1].parse::<u64>().unwrap(), 489_487_844);
        assert_eq!(lines[2].len(), 64);

        for part in [&b"ab"[..], b"c"] {
            desk.given = part.to_vec();
            desk.sum_more();
        }
        let length = desk.sum();
        assert_eq!(
            answer(&desk, length),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }
}
