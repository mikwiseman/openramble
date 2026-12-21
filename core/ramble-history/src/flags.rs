//! Timestamped moment flags (bookmarks) for rambles and meetings.

use serde::{Deserialize, Serialize};

/// A user-dropped bookmark at a specific millisecond offset in a take.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MomentFlag {
    pub id: String,
    pub offset_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    pub created_at_ms: i64,
}

impl MomentFlag {
    pub fn new(
        id: impl Into<String>,
        offset_ms: u64,
        label: Option<String>,
        created_at_ms: i64,
    ) -> Self {
        let cleaned = label.and_then(|raw| {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        });
        Self {
            id: id.into(),
            offset_ms,
            label: cleaned,
            created_at_ms,
        }
    }

    /// Timestamp formatted as `mm:ss` (or `hh:mm:ss` at >= 1 hour).
    pub fn timestamp_label(&self) -> String {
        format_offset_ms(self.offset_ms)
    }

    /// Render a single Markdown bullet for this bookmark.
    pub fn to_markdown_bullet(&self) -> String {
        let label = self.label.as_deref().unwrap_or("Flagged moment");
        format!("- [{}] {label}", self.timestamp_label())
    }
}

/// Format an offset in milliseconds as `mm:ss`, or `hh:mm:ss` at >= 1 hour.
pub fn format_offset_ms(offset_ms: u64) -> String {
    let total_secs = offset_ms / 1_000;
    let hours = total_secs / 3_600;
    let mins = (total_secs % 3_600) / 60;
    let secs = total_secs % 60;
    if hours > 0 {
        format!("{hours:02}:{mins:02}:{secs:02}")
    } else {
        format!("{mins:02}:{secs:02}")
    }
}

/// Return flags sorted chronologically by `offset_ms`, then `created_at_ms`, then `id`.
pub fn sorted_flags(flags: &[MomentFlag]) -> Vec<MomentFlag> {
    let mut out = flags.to_vec();
    out.sort_by(|a, b| {
        a.offset_ms
            .cmp(&b.offset_ms)
            .then_with(|| a.created_at_ms.cmp(&b.created_at_ms))
            .then_with(|| a.id.cmp(&b.id))
    });
    out
}

/// Render all flags as a chronologically ordered Markdown bullet list.
pub fn format_flags_markdown(flags: &[MomentFlag]) -> String {
    sorted_flags(flags)
        .iter()
        .map(MomentFlag::to_markdown_bullet)
        .collect::<Vec<_>>()
        .join("\n")
}

/// Filter flags whose `offset_ms` falls within the inclusive range `[start_ms, end_ms]`.
pub fn filter_timeline(flags: &[MomentFlag], start_ms: u64, end_ms: u64) -> Vec<MomentFlag> {
    let (lo, hi) = if start_ms <= end_ms {
        (start_ms, end_ms)
    } else {
        (end_ms, start_ms)
    };
    sorted_flags(flags)
        .into_iter()
        .filter(|flag| flag.offset_ms >= lo && flag.offset_ms <= hi)
        .collect()
}

/// Find the flag closest to `offset_ms` within `tolerance_ms`.
pub fn nearest_flag(
    flags: &[MomentFlag],
    offset_ms: u64,
    tolerance_ms: u64,
) -> Option<&MomentFlag> {
    flags
        .iter()
        .filter_map(|flag| {
            let dist = flag.offset_ms.abs_diff(offset_ms);
            (dist <= tolerance_ms).then_some((dist, flag))
        })
        .min_by(|(da, fa), (db, fb)| da.cmp(db).then_with(|| fa.offset_ms.cmp(&fb.offset_ms)))
        .map(|(_, flag)| flag)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_offsets_and_markdown_chronologically() {
        assert_eq!(format_offset_ms(0), "00:00");
        assert_eq!(format_offset_ms(65_400), "01:05");
        assert_eq!(format_offset_ms(3_661_000), "01:01:01");

        let flags = vec![
            MomentFlag::new("f2", 84_000, Some("Budget cap".into()), 200),
            MomentFlag::new("f1", 12_000, None, 100),
        ];
        assert_eq!(
            format_flags_markdown(&flags),
            "- [00:12] Flagged moment\n- [01:24] Budget cap"
        );
    }

    #[test]
    fn filters_timeline_and_finds_nearest_flag() {
        let flags = vec![
            MomentFlag::new("a", 10_000, Some("Intro".into()), 1),
            MomentFlag::new("b", 45_000, Some("Decision".into()), 2),
            MomentFlag::new("c", 120_000, Some("Wrap".into()), 3),
        ];
        let in_window = filter_timeline(&flags, 20_000, 120_000);
        assert_eq!(in_window.len(), 2);
        assert_eq!(in_window[0].id, "b");
        assert_eq!(in_window[1].id, "c");

        assert_eq!(
            nearest_flag(&flags, 47_500, 5_000).map(|f| f.id.as_str()),
            Some("b")
        );
        assert!(nearest_flag(&flags, 80_000, 5_000).is_none());
    }
}
