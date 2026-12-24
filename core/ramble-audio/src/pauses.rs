//! Where a long recording may be cut: at its pauses, judged by its own loudness.
//!
//! One rule for the file server, the desktop app and Android. The Mac's
//! `FilePiecePlanner.swift` carries the same one, and both sides pin the same
//! cut frames in their tests.

use std::ops::Range;

/// Envelope frames per second of audio.
pub const FRAMES_PER_SECOND: usize = 50;
/// Samples of 16 kHz audio in one envelope frame (20 ms).
pub const FRAME: usize = 16_000 / FRAMES_PER_SECOND;

/// Frames on each side of a frame when looking for the quietest point (±100 ms).
const SMOOTH: usize = 5;
/// The furthest a cut moves from an even split: 2.5 s.
const MAX_SHIFT: usize = FRAMES_PER_SECOND * 5 / 2;
/// The share of the cap an even split aims for.
const TARGET: f64 = 0.8;

/// The RMS of every 20 ms frame above about 100 Hz, fed one sample at a time.
///
/// A second-order high-pass at 100 Hz comes before the RMS. Speech lives
/// above it. Below it are rumble, mains hum and the slow swell of pink and
/// brown noise, which lift single frames of a steady floor 12 to 17 dB over
/// its 20th percentile, so the gate kept a participant's whole track. Above
/// 100 Hz one frame in a thousand rises 2.5 to 5.5 dB over it.
#[derive(Default)]
pub struct Envelope {
    frames: Vec<f32>,
    sum: f32,
    count: usize,
    /// The high-pass's last two inputs and outputs, newest first.
    inputs: [f32; 2],
    outputs: [f32; 2],
}

// The high-pass, GAIN (1 - z^-1)^2 / (1 + A1 z^-1 + A2 z^-2): a Butterworth
// filter at 100 Hz through the bilinear transform at 16 kHz.
const GAIN: f32 = 0.972_613_9;
const A1: f32 = -1.944_477_7;
const A2: f32 = 0.945_978;

impl Envelope {
    pub fn push(&mut self, sample: f32) {
        let [x1, x2] = self.inputs;
        let [y1, y2] = self.outputs;
        let high = GAIN * (sample - 2.0 * x1 + x2) - A1 * y1 - A2 * y2;
        self.inputs = [sample, x1];
        self.outputs = [high, y1];
        self.sum += high * high;
        self.count += 1;
        if self.count == FRAME {
            self.close();
        }
    }

    fn close(&mut self) {
        self.frames.push((self.sum / self.count as f32).sqrt());
        self.sum = 0.0;
        self.count = 0;
    }

    /// The frames, the last one possibly shorter than 20 ms.
    pub fn finish(mut self) -> Vec<f32> {
        if self.count > 0 {
            self.close();
        }
        self.frames
    }
}

/// How much louder than the room a frame has to be to stand out: 6 dB.
const OVER_THE_ROOM: f32 = 2.0;
/// A microphone that gives nothing between words has no room to go by: -80 dBFS.
const LOWEST_ROOM: f32 = 1e-4;
/// So many frames that stand out, 100 ms, are more than a tap or a key.
const LONGER_THAN_A_TAP: usize = 5;

/// Whether something longer than a tap stands out from the room after `cut` in
/// 16 kHz `samples`. The room is their quietest tenth.
///
/// The engine's ear for speech misses most last words that are said softly: in
/// a test it let 83 of 111 go. With this beside it 10 were lost.
/// `SpeechSegmenter.standsOut` is the same in the Mac's Swift.
pub fn stands_out_after(samples: &[f32], cut: usize) -> bool {
    let mut envelope = Envelope::default();
    samples.iter().for_each(|sample| envelope.push(*sample));
    let frames = envelope.finish();
    let mut by_loudness = frames.clone();
    by_loudness.sort_by(f32::total_cmp);
    let Some(room) = by_loudness.get(frames.len() / 10) else {
        return false;
    };
    let loud = room.max(LOWEST_ROOM) * OVER_THE_ROOM;
    // With what comes right before the cut: a word may lie across it.
    let after = frames
        .iter()
        .skip((cut / FRAME + 1).saturating_sub(LONGER_THAN_A_TAP));
    after.filter(|frame| **frame > loud).count() >= LONGER_THAN_A_TAP
}

/// Split one region into pieces of at most `cap` frames, cutting at pauses.
pub fn cut(envelope: &[f32], region: Range<usize>, cap: usize) -> Vec<Range<usize>> {
    let length = region.len();
    if length <= cap {
        return vec![region];
    }
    let n = (length as f64 / (TARGET * cap as f64)).ceil() as usize;
    let longest_even = length.div_ceil(n);
    let reach = MAX_SHIFT.min(cap.saturating_sub(longest_even) / 2);
    let loudness = |frame: usize| -> f32 {
        let from = frame.saturating_sub(SMOOTH).max(region.start);
        let to = (frame + SMOOTH + 1).min(region.end);
        envelope[from..to].iter().sum()
    };
    let mut pieces = Vec::with_capacity(n);
    let mut start = region.start;
    for k in 1..n {
        let even = region.start + k * length / n;
        let from = even.saturating_sub(reach).max(start + 1);
        let to = (even + reach).min(region.end - 1);
        let at = (from..=to)
            .min_by(|&a, &b| {
                loudness(a)
                    .total_cmp(&loudness(b))
                    .then(a.abs_diff(even).cmp(&b.abs_diff(even)))
                    .then(a.cmp(&b))
            })
            .unwrap_or(even);
        pieces.push(start..at);
        start = at;
    }
    pieces.push(start..region.end);
    pieces
}

/// The pieces of 16 kHz audio, in samples: contiguous, covering all of it, each
/// at most `cap_s` seconds. Nothing is left out, however quiet it is.
pub fn pieces(samples: &[f32], cap_s: usize) -> Vec<Range<usize>> {
    let mut envelope = Envelope::default();
    if samples.len() > cap_s * FRAMES_PER_SECOND * FRAME {
        samples.iter().for_each(|sample| envelope.push(*sample));
    }
    pieces_of(&envelope.finish(), samples.len(), cap_s)
}

/// [`pieces`] for audio whose loudness was measured as it was read.
pub fn pieces_of(envelope: &[f32], samples: usize, cap_s: usize) -> Vec<Range<usize>> {
    let whole = 0..samples;
    if samples <= cap_s * FRAMES_PER_SECOND * FRAME {
        return vec![whole];
    }
    cut(envelope, 0..envelope.len(), cap_s * FRAMES_PER_SECOND)
        .into_iter()
        .map(|piece| piece.start * FRAME..(piece.end * FRAME).min(samples))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pieces_cover_the_audio_in_order_and_none_is_too_long() {
        for seconds in [0.0, 1.0, 29.9, 30.0, 30.02, 34.0, 61.5, 600.0] {
            let samples = vec![0.1f32; (seconds * 16_000.0) as usize];
            let pieces = pieces(&samples, 30);
            assert!(pieces.iter().all(|p| p.len() <= 30 * 16_000), "{seconds} s");
            assert_eq!(pieces.first().unwrap().start, 0);
            assert_eq!(pieces.last().unwrap().end, samples.len());
            assert!(pieces.windows(2).all(|pair| pair[0].end == pair[1].start));
        }
        assert_eq!(pieces(&vec![0.1f32; 30 * 16_000], 30).len(), 1);
    }

    /// Two seconds of speech and one of a room with a fan, 0.4 s of it before the
    /// cut. `SpeechSegmenterTests` hears the same in the Mac's Swift.
    #[test]
    fn a_soft_word_stands_out_from_the_room_and_a_tap_does_not() {
        let ending_at = |begin: usize, level: f32, ms: usize| {
            let mut noise = 1u32;
            let samples = (0..48_000usize).map(|at| {
                noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let fan = (noise >> 16) as f32 / 65_536.0 * 0.006 - 0.003;
                let tone = (at as f32 * 0.2).sin();
                match at {
                    0..32_000 => fan + 0.3 * tone,
                    _ if (begin..begin + ms * 16).contains(&at) => fan + level * tone,
                    _ => fan,
                }
            });
            stands_out_after(&samples.collect::<Vec<_>>(), 38_400)
        };
        let ending = |level, ms| ending_at(40_000, level, ms);
        assert!(!ending(0.0, 0), "a room with a fan");
        assert!(!ending(0.012, 40), "a tap");
        assert!(ending(0.012, 250), "a soft word");
        assert!(
            ending_at(38_400 - 640, 0.012, 100),
            "a soft word across the cut"
        );
        assert!(!ending_at(36_800, 0.012, 100), "a soft word before the cut");
        assert!(!stands_out_after(&[], 0));
        assert!(!stands_out_after(&[0.3; 1_600], 1_600), "nothing is left");
    }

    /// A stop consonant holds the mouth shut for one frame, which is quieter
    /// than a real pause in a room with a fan. The cut belongs in the pause.
    #[test]
    fn the_cut_lands_in_the_pause_and_not_inside_a_word() {
        let tone = |i: usize, level: f32| level * ((i as f32) * 0.37).sin();
        let mut samples: Vec<f32> = (0..40 * 16_000).map(|i| tone(i, 0.3)).collect();
        let closure = 21 * 16_000..21 * 16_000 + 320;
        let pause = 19 * 16_000..19 * 16_000 + 6_400;
        for i in closure.clone() {
            samples[i] = tone(i, 0.0001);
        }
        for i in pause.clone() {
            samples[i] = tone(i, 0.003);
        }
        let cut = pieces(&samples, 30)[0].end;
        assert!(pause.contains(&cut), "cut at {} s", cut as f32 / 16_000.0);
    }
}
