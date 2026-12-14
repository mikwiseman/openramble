//! Port of DictationCore's VoiceLockPhrases. All samples share the take's clock.
use super::{VoiceLockDecision, SAMPLE_RATE};
use crate::segmenter::DEFAULT_NEURAL_VAD_FLOOR;
use std::ops::Range;

/// Cut halfway through a sustained quiet stretch when sound resumes.
pub fn ranges(samples: &[f32]) -> Vec<Range<usize>> {
    const FRAME: usize = 160;
    const MIN_PAUSE: usize = 35 * FRAME;
    let mut result = Vec::new();
    let mut start = 0;
    let mut last_sound = None;
    for (index, frame) in samples.chunks(FRAME).enumerate() {
        if !frame.iter().any(|x| x.abs() >= DEFAULT_NEURAL_VAD_FLOOR) {
            continue;
        }
        let offset = index * FRAME;
        if let Some(previous) = last_sound {
            if offset - previous >= MIN_PAUSE {
                let cut = previous + (offset - previous) / 2;
                result.push(start..cut);
                start = cut;
            }
        }
        last_sound = Some(offset + frame.len());
    }
    if !samples.is_empty() {
        result.push(start..samples.len());
    }
    result
}

/// Word times in seconds. Missing or ambiguous evidence preserves the word.
pub fn kept_indices(
    times: &[(f64, f64)],
    ranges: &[Range<usize>],
    decisions: &[VoiceLockDecision],
) -> Vec<usize> {
    if ranges.is_empty()
        || ranges.len() != decisions.len()
        || ranges[0].start != 0
        || ranges.iter().any(Range::is_empty)
        || ranges.windows(2).any(|pair| pair[0].end != pair[1].start)
    {
        return (0..times.len()).collect();
    }
    let mut part = 0;
    let mut last_start = 0.0;
    let end_time = |i: usize| ranges[i].end as f64 / f64::from(SAMPLE_RATE);
    (0..times.len())
        .filter(|&i| {
            let (start, end) = times[i];
            if !start.is_finite() || !end.is_finite() || start < last_start || end <= start {
                return true;
            }
            last_start = start;
            while part + 1 < ranges.len() && start >= end_time(part) {
                part += 1;
            }
            end > end_time(part) || decisions[part].should_keep()
        })
        .collect()
}
