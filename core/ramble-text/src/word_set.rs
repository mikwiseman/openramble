//! A set of words too small to hold them: a Bloom filter in a file both the
//! Mac and this crate read. It never forgets a word, and takes about one in a
//! hundred others for one of its own.

use std::sync::OnceLock;

pub(crate) struct WordSet {
    bits: &'static [u8],
    size: u64,
    probes: u64,
}

impl WordSet {
    /// `file`: "RUW1", the number of probes, the number of bits, the bits.
    pub(crate) fn read(file: &'static [u8]) -> Self {
        assert!(file.starts_with(b"RUW1"), "a list of words is damaged");
        let size = u32::from_le_bytes([file[5], file[6], file[7], file[8]]);
        Self {
            bits: &file[9..],
            size: u64::from(size),
            probes: u64::from(file[4]),
        }
    }

    pub(crate) fn has(&self, bytes: impl Iterator<Item = u8>) -> bool {
        let hash = bytes.fold(0xCBF2_9CE4_8422_2325, |hash: u64, byte| {
            (hash ^ u64::from(byte)).wrapping_mul(0x100_0000_01B3)
        });
        let first = hash & 0xFFFF_FFFF;
        let step = (hash >> 32) | 1;
        (0..self.probes).all(|probe| {
            let place = (first + probe * step) % self.size;
            self.bits[(place >> 3) as usize] & (1 << (place & 7)) != 0
        })
    }
}

/// Whether English knows this word, written small: "open", "course".
/// `scripts/build_en_words.py` makes the list.
pub(crate) fn is_ordinary_english(word: &str) -> bool {
    static WORDS: OnceLock<WordSet> = OnceLock::new();
    WORDS
        .get_or_init(|| {
            WordSet::read(include_bytes!(
                "../../../Packages/DictationCore/Sources/DictationCore/Resources/en-words.bloom"
            ))
        })
        .has(word.bytes())
}
