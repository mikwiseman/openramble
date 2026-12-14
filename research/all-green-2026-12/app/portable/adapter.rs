//! C boundary and the Swift CoreMLSpeakerDiarizer window policy.
//! Kept outside shipping targets until the numerical and resource checks pass.
use ramble_core::voice_lock::{
    active_sub_window_ranges, cosine_similarity, l2_normalize, VoiceEmbedder, VoiceSimilarity,
    EMBEDDING_DIMENSION as DIM, MINIMUM_VOICE_EMBEDDING_SAMPLES as MIN, SAMPLE_RATE,
};
use std::ops::Range;

const WINDOW: usize = 160_000;

#[allow(unsafe_code)]
mod ffi {
    use super::{DIM, MIN, WINDOW};

    unsafe extern "C" {
        fn or_speaker_validate(data: *const u8, size: usize) -> i32;
        fn or_speaker_window(
            data: *const u8,
            size: usize,
            pcm: *const f32,
            samples: usize,
            bounds: *const u32,
            rows: usize,
            out: *mut f32,
        ) -> i32;
    }

    pub(super) fn valid(bytes: &[u8]) -> bool {
        // SAFETY: immutable bytes, checked length in C, nothing retained.
        unsafe { or_speaker_validate(bytes.as_ptr(), bytes.len()) == 1 }
    }

    pub(super) fn run(bytes: &[u8], pcm: &[f32], bounds: &[[u32; 2]]) -> Option<Vec<Vec<f32>>> {
        if !(MIN..=WINDOW).contains(&pcm.len()) || !(1..=6).contains(&bounds.len()) {
            return None;
        }
        let mut out = vec![0.0; bounds.len() * DIM];
        // SAFETY: each row supplies exactly two indices and receives 256
        // floats. Inputs stay borrowed for the call, output is disjoint.
        let result = unsafe {
            or_speaker_window(
                bytes.as_ptr(),
                bytes.len(),
                pcm.as_ptr(),
                pcm.len(),
                bounds.as_ptr().cast(),
                bounds.len(),
                out.as_mut_ptr(),
            )
        };
        if result != 1
            || out.chunks_exact(DIM).any(|row| {
                let norm = row.iter().map(|x| x * x).sum::<f32>();
                !norm.is_finite() || (norm - 1.0).abs() > 0.0001
            })
        {
            return None;
        }
        Some(out.chunks_exact(DIM).map(|row| row.to_vec()).collect())
    }
}

pub struct Portable<'a>(&'a [u8]);
pub struct Query(Vec<Vec<f32>>);

impl Query {
    pub fn against(&self, voiceprint: &[f32]) -> Option<VoiceSimilarity> {
        self.score(&target(voiceprint)?)
    }

    fn score(&self, target: &[f32]) -> Option<VoiceSimilarity> {
        let mut scores = self.0.iter().map(|v| cosine_similarity(v, target));
        let whole = scores.next()?;
        Some(VoiceSimilarity {
            whole,
            max_sub_window: scores.fold(whole, f32::max),
        })
    }
}

fn target(voiceprint: &[f32]) -> Option<Vec<f32>> {
    if voiceprint.len() != DIM {
        return None;
    }
    let normalized = l2_normalize(voiceprint)?;
    // A finite but overflowing profile can normalize to a vector of zeroes.
    // It must not turn a missing score into evidence against the speaker.
    let norm = normalized.iter().map(|x| x * x).sum::<f32>();
    ((norm - 1.0).abs() <= 0.0001).then_some(normalized)
}

impl<'a> Portable<'a> {
    /// Caller verifies the manifest SHA-256 before handing over the bytes.
    pub fn from_verified(bytes: &'a [u8]) -> Option<Self> {
        ffi::valid(bytes).then_some(Self(bytes))
    }

    fn masked(&self, samples: &[f32], ranges: &[Range<usize>]) -> Option<Vec<Vec<f32>>> {
        if !(MIN..=WINDOW).contains(&samples.len()) {
            return None;
        }
        let mut bounds = vec![[0, samples.len() as u32]];
        bounds.extend(ranges.iter().map(|r| [r.start as u32, r.end as u32]));
        ffi::run(self.0, samples, &bounds)
    }

    pub fn query(&self, samples: &[f32]) -> Option<Query> {
        let ranges = active_sub_window_ranges(samples, SAMPLE_RATE as usize);
        if samples.len() <= WINDOW {
            // Swift uses the same tiled acoustic context for every short mask.
            return Some(Query(self.masked(samples, &ranges)?));
        }
        let mut embeddings = vec![self.embed(samples)?];
        for range in ranges {
            embeddings.push(self.embed(&samples[range])?);
        }
        Some(Query(embeddings))
    }
}

impl VoiceEmbedder for Portable<'_> {
    fn is_available(&self) -> bool {
        ffi::valid(self.0)
    }

    fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
        if samples.len() <= WINDOW {
            return self.masked(samples, &[])?.pop();
        }
        let count = samples.len().div_ceil(WINDOW).min(3);
        let mut sum = vec![0.0; DIM];
        for i in 0..count {
            let start = i * (samples.len() - WINDOW) / (count - 1);
            let row = self.masked(&samples[start..start + WINDOW], &[])?.pop()?;
            for (dest, value) in sum.iter_mut().zip(row) {
                *dest += value;
            }
        }
        l2_normalize(&sum)
    }

    fn similarity(&self, samples: &[f32], voiceprint: &[f32]) -> Option<VoiceSimilarity> {
        let target = target(voiceprint)?;
        self.query(samples)?.score(&target)
    }
}
