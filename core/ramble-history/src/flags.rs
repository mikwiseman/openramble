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
}

/// Format an offset in milliseconds as `mm:ss`, or `hh:mm:ss` at >= 1 hour.
fn format_offset_ms(offset_ms: u64) -> String {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offsets_read_as_minutes_or_hours() {
        let at = |ms| MomentFlag::new("f", ms, None, 1).timestamp_label();
        assert_eq!(at(0), "00:00");
        assert_eq!(at(65_400), "01:05");
        assert_eq!(at(3_661_000), "01:01:01");
    }

    #[test]
    fn flags_come_in_the_order_they_were_dropped() {
        let flags = [
            MomentFlag::new("late", 84_000, Some("Budget cap".into()), 200),
            MomentFlag::new("early", 12_000, Some("  ".into()), 100),
        ];
        let sorted = sorted_flags(&flags);
        assert_eq!(sorted[0].id, "early");
        assert_eq!(sorted[0].label, None);
        assert_eq!(sorted[1].label.as_deref(), Some("Budget cap"));
    }
}
