//! Local language identification. Label positions belong to the same pinned
//! weights as the feature filters. No label file or runtime is needed.
use std::ffi::c_void;
use std::ptr::NonNull;

extern "C" {
    fn ore_lid_open(bytes: *const u8, count: usize) -> *mut c_void;
    fn ore_lid_close(model: *mut c_void);
    fn ore_lid_scores(model: *mut c_void, pcm: *const f32, count: i32, scores: *mut f32) -> i32;
}

pub struct LanguageDetector(NonNull<c_void>);

// SAFETY: the instance owns its pool and weights. Only one caller can have
// the mutable reference that runs it.
unsafe impl Send for LanguageDetector {}

impl Drop for LanguageDetector {
    fn drop(&mut self) {
        // SAFETY: uniquely owned and returned by ore_lid_open.
        unsafe { ore_lid_close(self.0.as_ptr()) }
    }
}

impl LanguageDetector {
    pub const BYTES: usize = 26_602_386;

    pub fn open(bytes: &[u8]) -> Option<Self> {
        // SAFETY: the function checks length and digest and makes its own copy.
        NonNull::new(unsafe { ore_lid_open(bytes.as_ptr(), bytes.len()) }).map(Self)
    }

    /// The caller chooses the prefix. Never silently shorten or pad it.
    pub fn hebrew(&mut self, pcm: &[f32]) -> Option<(f64, f64)> {
        let mut scores = [0.0; 107];
        let count = i32::try_from(pcm.len()).ok()?;
        // SAFETY: both slices live through the synchronous call. The output
        // is exactly 107 floats. The instance is exclusively borrowed.
        let ok =
            unsafe { ore_lid_scores(self.0.as_ptr(), pcm.as_ptr(), count, scores.as_mut_ptr()) };
        (ok == 1).then(|| probabilities(&scores)).flatten()
    }
}

// Order from lid-labels.txt, SHA-256
// 8be3791b6a1dfe2db769f32e93d6e7571a42662f3336a33ad837409745d5af04.
// iw, bg cs da de el en es et fi fr hr hu it lt lv mt nl pl pt ro ru sk sl sv uk
const IW: usize = 44;
const SUPPORTED: [usize; 26] = [
    IW, 8, 15, 17, 18, 19, 20, 22, 23, 26, 28, 36, 38, 43, 56, 57, 65, 68, 73, 75, 76, 77, 82, 83,
    89, 99,
];

fn probabilities(scores: &[f32; 107]) -> Option<(f64, f64)> {
    if !scores.iter().all(|v| v.is_finite()) {
        return None;
    }
    // Subtracting the same log normalizer from every score cancels in
    // both softmaxes. Use a separate maximum for the smaller set.
    let probability = |indices: &[usize]| {
        let value = |&i: &usize| f64::from(scores[i]);
        let max = indices.iter().map(value).fold(f64::NEG_INFINITY, f64::max);
        let sum: f64 = indices.iter().map(|i| (value(i) - max).exp()).sum();
        (((value(&IW) - max).exp() / sum) * 1e6).round_ties_even() / 1e6
    };
    Some((
        probability(&std::array::from_fn::<_, 107, _>(|i| i)),
        probability(&SUPPORTED),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_denominators_include_hebrew_once() {
        let mut z = [0.; 107];
        assert_eq!(probabilities(&z), Some((0.009346, 0.038462)));
        z[0] = 1000.;
        assert_eq!(probabilities(&z), Some((0., 0.038462)));
        z[IW] = 1000.;
        assert_eq!(probabilities(&z), Some((0.5, 1.)));
        z[77] = 1000.;
        assert_eq!(probabilities(&z), Some((0.333333, 0.5)));
        z[106] = f32::NAN;
        assert_eq!(probabilities(&z), None);
        assert!(LanguageDetector::open(&[0; 4]).is_none());
    }
}
