//! The two bounded reads of a blank piece, as in DictationCore's EmptyPiece.
//! Only the suffix is new. Words already delivered keep their spelling and clock.

use crate::Recognized;

pub struct PieceRetry<'a> {
    samples: &'a [f32],
    cut: usize,
    rate: usize,
}

impl<'a> PieceRetry<'a> {
    /// The previous piece followed by the one that came back blank.
    pub fn new(samples: &'a [f32], cut: usize, rate: u32) -> Self {
        let rate = rate as usize;
        let cut = cut.min(samples.len());
        let start = cut.min(samples.len().saturating_sub(30 * rate));
        Self {
            samples: &samples[start..],
            cut: cut - start,
            rate,
        }
    }

    /// Only the speech head can authorize another read. The quiet-tail
    /// shortcut also treats an unavailable detector as possible speech.
    pub fn probe(&self) -> (usize, &[f32]) {
        let context = self.cut.min(2 * self.rate);
        (context, &self.samples[self.cut - context..])
    }

    pub fn read<E>(
        &self,
        previous: &str,
        mut recognize: impl FnMut(&[f32]) -> Result<Recognized, E>,
    ) -> Result<Recognized, E> {
        let mut tried = 0;
        for context in [self.probe().0, self.cut] {
            if context <= tried || self.rate == 0 {
                continue;
            }
            tried = context;
            let mut heard = recognize(&self.samples[self.cut - context..])?;
            let boundary = (context * 1000 / self.rate) as u32;
            if heard.words.is_empty() {
                heard.text = suffix(previous, &heard.text);
            } else {
                if context > self.probe().0 {
                    if let Some(at) = heard
                        .words
                        .iter()
                        .rposition(|w| w.start_ms < boundary && w.end_ms > boundary)
                    {
                        let before = at.checked_sub(1).map_or("", |i| &heard.words[i].text);
                        if !is_written(&heard.words[at].text, before, previous) {
                            heard.words[at].start_ms = boundary;
                        }
                    }
                }
                heard.words.retain(|w| w.start_ms >= boundary);
                for word in &mut heard.words {
                    word.start_ms -= boundary;
                    word.end_ms = word.end_ms.saturating_sub(boundary);
                }
                heard.text = heard
                    .words
                    .iter()
                    .map(|w| w.text.as_str())
                    .collect::<Vec<_>>()
                    .join(" ");
            }
            if heard.text.chars().any(char::is_alphanumeric) || heard.used_speaker_conditioning {
                return Ok(heard);
            }
        }
        Ok(Recognized {
            truncated: true,
            ..Recognized::default()
        })
    }
}

fn key(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric())
        .collect::<String>()
        .to_lowercase()
        .replace('ё', "е")
}

/// The word at the cut already ends the text: the same word, perhaps cut
/// off, or the one before a last word that was only half heard.
fn is_written(word: &str, before: &str, text: &str) -> bool {
    let mut end = text.split_whitespace().rev().map(key);
    let word = key(word);
    let Some(last) = end.next() else {
        return true;
    };
    let short = last.chars().count().min(word.chars().count());
    last == word
        || short >= 3 && (last.starts_with(&word) || word.starts_with(&last))
        || end.next() == Some(word) && end.next() == Some(key(before))
}

fn suffix(previous: &str, combined: &str) -> String {
    let left: Vec<_> = previous.split_whitespace().map(key).collect();
    let words: Vec<_> = combined.split_whitespace().collect();
    let right: Vec<_> = words.iter().map(|s| key(s)).collect();
    for n in (1..=left.len().min(right.len())).rev() {
        if left[left.len() - n..] == right[..n] && !right[n - 1].is_empty() {
            return words[n..].join(" ");
        }
    }
    String::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_an_anchored_suffix_can_be_used_without_times() {
        assert_eq!(
            suffix("First part.", "first part and the rest"),
            "and the rest"
        );
        assert_eq!(suffix("go go", "go go go"), "go");
        assert_eq!(suffix("First part.", "changed part and the rest"), "");
        assert_eq!(suffix("First part.", "part."), "");
    }

    #[test]
    fn the_word_at_the_cut_comes_once() {
        for (word, before, text, written) in [
            ("yellow", "wide", "a wide yellow beard.", true),
            ("rainbow", "the", "ideas about the rainbows.", true),
            ("версия", "новая", "Это новая верс", true),
            ("to", "go", "I want to go", false),
            ("tomorrow", "said", "we said", false),
            ("word", "", "", true),
        ] {
            assert_eq!(is_written(word, before, text), written, "{text}");
        }
    }

    #[test]
    fn a_long_pair_keeps_the_entire_new_piece_and_never_reads_a_window_twice() {
        for (cut, expected) in [(25, vec![17, 30]), (2, vec![17]), (1, vec![16])] {
            let mut calls = vec![];
            let pair = vec![0.0; cut + 15];
            let result = PieceRetry::new(&pair, cut, 1)
                .read("", |audio| {
                    calls.push(audio.len());
                    Ok::<_, ()>(Recognized::default())
                })
                .unwrap();
            assert_eq!(calls, expected);
            assert!(result.truncated);
        }
    }
}
