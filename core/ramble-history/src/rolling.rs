//! Rolling Ramble: immutable clip segments grouped under one Ramble ID.
//!
//! Speaking again within the continuation window (default 45 minutes) appends a
//! new immutable clip under the same Ramble ID rather than starting a brand-new
//! note, keeping prior clips untouched while offering a unified merged view.

use std::fmt;

use ramble_model::ReferenceDate;
use serde::{Deserialize, Serialize};

use crate::flags::{sorted_flags, MomentFlag};

/// Default 45-minute continuation window (2,700 seconds).
pub const DEFAULT_CONTINUATION_WINDOW_SECS: f64 = 45.0 * 60.0;

/// One immutable recorded clip inside a [`RollingRamble`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RollingSegment {
    pub segment_id: String,
    pub recorded_at: ReferenceDate,
    pub duration_secs: f64,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_file_name: Option<String>,
    #[serde(default)]
    pub flags: Vec<MomentFlag>,
}

/// Errors returned when appending a segment to a [`RollingRamble`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RollingError {
    WindowExpired,
    DuplicateSegment(String),
    NonMonotonicTimestamp,
}

impl fmt::Display for RollingError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RollingError::WindowExpired => write!(f, "rolling ramble continuation window expired"),
            RollingError::DuplicateSegment(id) => {
                write!(f, "segment '{id}' already exists in this ramble")
            }
            RollingError::NonMonotonicTimestamp => {
                write!(f, "segment timestamp precedes the previous segment")
            }
        }
    }
}

impl std::error::Error for RollingError {}

/// A group of immutable clip segments sharing one Ramble ID.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RollingRamble {
    pub ramble_id: String,
    pub created_at: ReferenceDate,
    pub last_updated_at: ReferenceDate,
    segments: Vec<RollingSegment>,
}

/// Pure policy helper: checks if `now_secs` is within `window_secs` of `last_updated_secs`.
pub fn can_continue_window(last_updated_secs: f64, now_secs: f64, window_secs: f64) -> bool {
    if !last_updated_secs.is_finite()
        || !now_secs.is_finite()
        || !window_secs.is_finite()
        || window_secs < 0.0
    {
        return false;
    }
    let delta = now_secs - last_updated_secs;
    (0.0..=window_secs).contains(&delta)
}

impl RollingRamble {
    pub fn start(ramble_id: impl Into<String>, first: RollingSegment) -> Self {
        let ts = first.recorded_at;
        Self {
            ramble_id: ramble_id.into(),
            created_at: ts,
            last_updated_at: ts,
            segments: vec![first],
        }
    }

    /// Read-only view of all immutable segments in chronological order.
    pub fn segments(&self) -> &[RollingSegment] {
        &self.segments
    }

    /// Whether a new segment arriving at `now` can continue this ramble within `window_secs`.
    pub fn can_continue(&self, now: ReferenceDate, window_secs: f64) -> bool {
        can_continue_window(self.last_updated_at.0, now.0, window_secs)
    }

    /// Convenience check using [`DEFAULT_CONTINUATION_WINDOW_SECS`] (45 minutes).
    pub fn can_continue_default(&self, now: ReferenceDate) -> bool {
        self.can_continue(now, DEFAULT_CONTINUATION_WINDOW_SECS)
    }

    /// Append a new immutable segment if within `window_secs`.
    pub fn append_segment(
        &mut self,
        segment: RollingSegment,
        window_secs: f64,
    ) -> Result<(), RollingError> {
        if self
            .segments
            .iter()
            .any(|existing| existing.segment_id == segment.segment_id)
        {
            return Err(RollingError::DuplicateSegment(segment.segment_id));
        }
        if segment.recorded_at.0 < self.last_updated_at.0 {
            return Err(RollingError::NonMonotonicTimestamp);
        }
        if !self.can_continue(segment.recorded_at, window_secs) {
            return Err(RollingError::WindowExpired);
        }
        self.last_updated_at = segment.recorded_at;
        self.segments.push(segment);
        Ok(())
    }

    /// Merged transcript across all segments in order.
    pub fn merged_transcript(&self) -> String {
        self.segments
            .iter()
            .map(|seg| seg.text.trim())
            .filter(|text| !text.is_empty())
            .collect::<Vec<_>>()
            .join("\n\n")
    }

    /// Sum of durations across all segments.
    pub fn total_duration_secs(&self) -> f64 {
        self.segments
            .iter()
            .map(|seg| {
                if seg.duration_secs.is_finite() && seg.duration_secs > 0.0 {
                    seg.duration_secs
                } else {
                    0.0
                }
            })
            .sum()
    }

    /// All moment flags rebased onto the merged timeline.
    pub fn merged_flags(&self) -> Vec<MomentFlag> {
        let mut combined = Vec::new();
        let mut base_ms: u64 = 0;
        for seg in &self.segments {
            for flag in &seg.flags {
                let mut rebased = flag.clone();
                rebased.offset_ms = base_ms.saturating_add(flag.offset_ms);
                combined.push(rebased);
            }
            let seg_ms = if seg.duration_secs.is_finite() && seg.duration_secs > 0.0 {
                (seg.duration_secs * 1_000.0).round() as u64
            } else {
                0
            };
            base_ms = base_ms.saturating_add(seg_ms);
        }
        sorted_flags(&combined)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn seg(id: &str, at: f64, dur: f64, text: &str, flag_ms: Option<u64>) -> RollingSegment {
        RollingSegment {
            segment_id: id.into(),
            recorded_at: ReferenceDate(at),
            duration_secs: dur,
            text: text.into(),
            audio_file_name: Some(format!("{id}.wav")),
            flags: flag_ms
                .map(|ms| {
                    vec![MomentFlag::new(
                        format!("flag-{id}"),
                        ms,
                        Some(id.into()),
                        1,
                    )]
                })
                .unwrap_or_default(),
        }
    }

    #[test]
    fn continues_within_45_minute_window_and_merges_immutably() {
        let s1 = seg("s1", 1_000.0, 30.0, "First thought.", Some(5_000));
        let mut ramble = RollingRamble::start("ramble-42", s1.clone());

        assert!(ramble.can_continue_default(ReferenceDate(1_000.0 + 44.0 * 60.0)));
        assert!(ramble.can_continue_default(ReferenceDate(1_000.0 + 45.0 * 60.0)));
        assert!(!ramble.can_continue_default(ReferenceDate(1_000.0 + 45.0 * 60.0 + 1.0)));

        let s2 = seg(
            "s2",
            1_000.0 + 20.0 * 60.0,
            45.0,
            "Second thought.",
            Some(10_000),
        );
        ramble
            .append_segment(s2, DEFAULT_CONTINUATION_WINDOW_SECS)
            .unwrap();

        // First segment remains completely immutable.
        assert_eq!(ramble.segments()[0], s1);
        assert_eq!(ramble.segments().len(), 2);
        assert_eq!(
            ramble.merged_transcript(),
            "First thought.\n\nSecond thought."
        );
        assert!((ramble.total_duration_secs() - 75.0).abs() < 1e-6);

        let flags = ramble.merged_flags();
        assert_eq!(flags.len(), 2);
        assert_eq!(flags[0].offset_ms, 5_000);
        // Rebased by first segment's 30s duration -> 30_000 + 10_000 = 40_000 ms.
        assert_eq!(flags[1].offset_ms, 40_000);
    }

    #[test]
    fn rejects_expired_window_and_duplicate_segment_ids() {
        let mut ramble = RollingRamble::start("r1", seg("s1", 100.0, 10.0, "One.", None));
        assert_eq!(
            ramble.append_segment(
                seg("s1", 200.0, 10.0, "Dup.", None),
                DEFAULT_CONTINUATION_WINDOW_SECS
            ),
            Err(RollingError::DuplicateSegment("s1".into()))
        );
        assert_eq!(
            ramble.append_segment(
                seg("s2", 100.0 + 46.0 * 60.0, 10.0, "Too late.", None),
                DEFAULT_CONTINUATION_WINDOW_SECS
            ),
            Err(RollingError::WindowExpired)
        );
        assert_eq!(
            ramble.append_segment(
                seg("s3", 50.0, 10.0, "Earlier.", None),
                DEFAULT_CONTINUATION_WINDOW_SECS
            ),
            Err(RollingError::NonMonotonicTimestamp)
        );
    }
}
