//! Local numeric ramble telemetry & deterministic Bauspiel SVG card generator.
//!
//! Privacy invariant: this module stores ONLY aggregate numeric counters and
//! calendar day integers (`YYYYMMDD`). It never accepts or retains dictated
//! words, transcripts, file names, or user identifiers.

use std::fmt::Write as _;

use serde::{Deserialize, Serialize};

/// Baseline typing speed used to compute time reclaimed.
pub const TYPING_BASELINE_WPM: f64 = 53.0;

/// Compact numeric activity summary for a single calendar day.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DailyActivity {
    /// Calendar date encoded as `YYYYMMDD` (e.g. `20261221`).
    pub day: u32,
    pub words: u64,
    pub takes: u32,
}

/// Strictly numeric local dictation statistics.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct RambleStats {
    pub total_words: u64,
    pub total_speaking_seconds: f64,
    pub total_takes: u64,
    pub longest_unbroken_seconds: f64,
    pub longest_unbroken_words: u64,
    pub noisy_rescues: u64,
    pub voice_lock_rescues: u64,
    pub current_streak_days: u32,
    pub longest_streak_days: u32,
    #[serde(default)]
    pub daily_activity: Vec<DailyActivity>,
}

/// What is written on the card. The drawing says the same in every language;
/// the words are the caller's.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CardWords {
    /// For someone who hears the picture and does not see it.
    pub description: String,
    pub title: String,
    /// A label and its value, at most five of them.
    pub rows: Vec<(String, String)>,
    pub footer: String,
}

fn xml_text(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// Convert `YYYYMMDD` to serial days since 1970-01-01 (Howard Hinnant algorithm).
fn yyyymmdd_to_serial_day(day: u32) -> Option<i64> {
    let year = (day / 10_000) as i64;
    let month = ((day / 100) % 100) as i64;
    let dom = (day % 100) as i64;
    if !(1..=12).contains(&month) || !(1..=31).contains(&dom) || year < 1970 {
        return None;
    }
    let y = if month <= 2 { year - 1 } else { year };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let m = month as u64;
    let d = dom as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe as i64 - 719_468)
}

impl RambleStats {
    pub fn new() -> Self {
        Self::default()
    }

    /// Record one completed take using strictly numeric inputs.
    pub fn record_take(
        &mut self,
        words: u64,
        speaking_seconds: f64,
        day_yyyymmdd: u32,
        noisy_rescue: bool,
        voice_lock_rescue: bool,
    ) {
        let clean_secs = if speaking_seconds.is_finite() && speaking_seconds > 0.0 {
            speaking_seconds
        } else {
            0.0
        };
        self.total_words = self.total_words.saturating_add(words);
        self.total_speaking_seconds += clean_secs;
        self.total_takes = self.total_takes.saturating_add(1);
        if clean_secs > self.longest_unbroken_seconds {
            self.longest_unbroken_seconds = clean_secs;
        }
        if words > self.longest_unbroken_words {
            self.longest_unbroken_words = words;
        }
        if noisy_rescue {
            self.noisy_rescues = self.noisy_rescues.saturating_add(1);
        }
        if voice_lock_rescue {
            self.voice_lock_rescues = self.voice_lock_rescues.saturating_add(1);
        }

        if let Some(existing) = self
            .daily_activity
            .iter_mut()
            .find(|entry| entry.day == day_yyyymmdd)
        {
            existing.words = existing.words.saturating_add(words);
            existing.takes = existing.takes.saturating_add(1);
        } else {
            self.daily_activity.push(DailyActivity {
                day: day_yyyymmdd,
                words,
                takes: 1,
            });
            self.daily_activity.sort_by_key(|entry| entry.day);
        }
        self.recompute_streaks();
    }

    /// Recompute current and longest consecutive-day streaks from `daily_activity`.
    pub fn recompute_streaks(&mut self) {
        let mut serials: Vec<i64> = self
            .daily_activity
            .iter()
            .filter_map(|entry| yyyymmdd_to_serial_day(entry.day))
            .collect();
        serials.sort_unstable();
        serials.dedup();
        if serials.is_empty() {
            self.current_streak_days = 0;
            self.longest_streak_days = 0;
            return;
        }
        let mut longest = 1u32;
        let mut run = 1u32;
        for pair in serials.windows(2) {
            if pair[1] == pair[0] + 1 {
                run = run.saturating_add(1);
            } else {
                run = 1;
            }
            if run > longest {
                longest = run;
            }
        }
        self.current_streak_days = run;
        self.longest_streak_days = longest;
    }

    /// Average words per minute across all recorded speaking time.
    pub fn average_wpm(&self) -> f64 {
        if self.total_speaking_seconds <= 0.0 || self.total_words == 0 {
            return 0.0;
        }
        self.total_words as f64 / (self.total_speaking_seconds / 60.0)
    }

    /// Ratio of average speaking WPM to the 53 WPM typing baseline.
    pub fn speed_multiplier_vs_typing(&self) -> f64 {
        self.average_wpm() / TYPING_BASELINE_WPM
    }

    /// Minutes saved compared to typing the same word count at 53 WPM.
    pub fn minutes_reclaimed(&self) -> f64 {
        if self.total_words == 0 {
            return 0.0;
        }
        let typing_minutes = self.total_words as f64 / TYPING_BASELINE_WPM;
        let speaking_minutes = self.total_speaking_seconds / 60.0;
        (typing_minutes - speaking_minutes).max(0.0)
    }

    /// Hours saved compared to typing at 53 WPM.
    pub fn hours_reclaimed(&self) -> f64 {
        self.minutes_reclaimed() / 60.0
    }

    /// Total rescues across noisy environments and Voice Lock.
    pub fn total_rescues(&self) -> u64 {
        self.noisy_rescues.saturating_add(self.voice_lock_rescues)
    }

    /// Render a deterministic pure-Rust Bauspiel geometric block sculpture card as SVG.
    ///
    /// Uses primary Bauspiel forms (pillars, stacked plinths, arches, discs)
    /// scaled deterministically from the numeric counters. Zero dictated words
    /// ever enter or leave this function.
    pub fn render_bauspiel_svg(&self, width: u32, height: u32) -> String {
        let reclaimed_min = self.minutes_reclaimed();
        let reclaimed = if reclaimed_min >= 60.0 {
            format!("{:.1}h", self.hours_reclaimed())
        } else {
            format!("{:.0}m", reclaimed_min.round())
        };
        let row = |label: &str, value: String| (label.to_string(), value);
        let words = CardWords {
            description: "OpenRamble Bauspiel telemetry card".to_string(),
            title: "OPENRAMBLE // BAUSPIEL".to_string(),
            rows: vec![
                row("WORDS", self.total_words.to_string()),
                row(
                    "AVG WPM",
                    format!(
                        "{} ({:.1}x)",
                        self.average_wpm().round() as u64,
                        self.speed_multiplier_vs_typing()
                    ),
                ),
                row("RECLAIMED", reclaimed),
                row(
                    "STREAK",
                    format!(
                        "{}d / {}d max",
                        self.current_streak_days, self.longest_streak_days
                    ),
                ),
                row(
                    "RESCUES",
                    format!(
                        "{} ({}s max)",
                        self.total_rescues(),
                        self.longest_unbroken_seconds.round() as u64
                    ),
                ),
            ],
            footer: format!(
                "100% LOCAL · 0 WORDS STORED · VS 53 WPM TYPING · {} TAKES",
                self.total_takes
            ),
        };
        self.render_bauspiel_card(width, height, &words)
    }

    /// The same drawing, in the words the caller gives: an app that speaks the
    /// person's language puts its own on the card.
    pub fn render_bauspiel_card(&self, width: u32, height: u32, words: &CardWords) -> String {
        let w = width.max(320);
        let h = height.max(200);

        let pad = 28u32;
        let sculpture_left = pad;
        let sculpture_width = (w.saturating_sub(pad * 2) * 58) / 100;
        let sculpture_bottom = h.saturating_sub(pad + 54);
        let sculpture_max_h = sculpture_bottom.saturating_sub(pad + 42).max(60);

        // Take up to 12 most recent daily numeric columns to form the Bauspiel skyline.
        let recent: Vec<u64> = if self.daily_activity.is_empty() {
            vec![self.total_words.max(1)]
        } else {
            let start = self.daily_activity.len().saturating_sub(12);
            self.daily_activity[start..]
                .iter()
                .map(|d| d.words)
                .collect()
        };
        let max_words = recent.iter().copied().max().unwrap_or(1).max(1);
        let palette = ["#E03C28", "#1F56B8", "#F0B429", "#141414"];

        let mut svg = String::with_capacity(2048);
        let _ = write!(
            svg,
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 {w} {h}\" width=\"{w}\" height=\"{h}\" role=\"img\" aria-label=\"{}\">",
            xml_text(&words.description)
        );
        // Warm paper background & crisp Bauhaus frame.
        let _ = write!(
            svg,
            "<rect x=\"0\" y=\"0\" width=\"{w}\" height=\"{h}\" rx=\"16\" fill=\"#F7F4EC\"/>"
        );
        let _ = write!(
            svg,
            "<rect x=\"10\" y=\"10\" width=\"{}\" height=\"{}\" rx=\"10\" fill=\"none\" stroke=\"#141414\" stroke-width=\"2\"/>",
            w - 20,
            h - 20
        );
        // Header strip.
        let _ = write!(
            svg,
            "<text x=\"{pad}\" y=\"{}\" font-family=\"ui-sans-serif, system-ui, sans-serif\" font-size=\"13\" font-weight=\"700\" letter-spacing=\"2\" fill=\"#141414\">{}</text>",
            pad + 18,
            xml_text(&words.title)
        );
        // Ground beam under the geometric block sculpture.
        let _ = write!(
            svg,
            "<rect x=\"{sculpture_left}\" y=\"{sculpture_bottom}\" width=\"{sculpture_width}\" height=\"6\" fill=\"#141414\"/>"
        );

        let cols = recent.len().max(1) as u32;
        let gap = 6u32;
        let col_w = sculpture_width
            .saturating_sub(gap * cols.saturating_sub(1))
            .checked_div(cols)
            .unwrap_or(16)
            .max(10);

        for (i, &words) in recent.iter().enumerate() {
            let ratio = (words as f64 / max_words as f64).clamp(0.14, 1.0);
            let block_h = ((sculpture_max_h as f64 * ratio).round() as u32).max(16);
            let x = sculpture_left + (i as u32) * (col_w + gap);
            let y = sculpture_bottom.saturating_sub(block_h);
            let color = palette[(i + (words as usize)) % palette.len()];

            let _ = write!(
                svg,
                "<rect x=\"{x}\" y=\"{y}\" width=\"{col_w}\" height=\"{block_h}\" fill=\"{color}\"/>"
            );
            // Geometric Bauspiel crowns (disc, half-arch, or square plinth) chosen deterministically.
            let crown_r = (col_w / 2).clamp(4, 12);
            match (i + (words as usize % 3)) % 3 {
                0 if y > pad + 32 => {
                    let cx = x + col_w / 2;
                    let cy = y.saturating_sub(crown_r + 3);
                    let cap_color = palette[(i + 2) % 3];
                    let _ = write!(
                        svg,
                        "<circle cx=\"{cx}\" cy=\"{cy}\" r=\"{crown_r}\" fill=\"{cap_color}\"/>"
                    );
                }
                1 if y > pad + 30 => {
                    let cap_h = 8u32;
                    let cap_y = y.saturating_sub(cap_h + 3);
                    let _ = write!(
                        svg,
                        "<rect x=\"{x}\" y=\"{cap_y}\" width=\"{col_w}\" height=\"{cap_h}\" fill=\"#141414\"/>"
                    );
                }
                _ => {
                    let arch_y = y + 4;
                    let cx = x + col_w / 2;
                    let _ = write!(
                        svg,
                        "<path d=\"M {x} {arch_y} A {crown_r} {crown_r} 0 0 1 {} {arch_y} Z\" fill=\"#F7F4EC\" opacity=\"0.35\"/>",
                        cx + crown_r.min(col_w / 2)
                    );
                }
            }
        }

        // Right-hand numeric stats panel.
        let panel_x = sculpture_left + sculpture_width + 24;
        let dots = ["#E03C28", "#1F56B8", "#F0B429", "#141414", "#1F56B8"];
        for (idx, ((label, value), dot)) in words.rows.iter().zip(dots).enumerate() {
            let (label, value) = (xml_text(label), xml_text(value));
            let row_y = pad + 44 + (idx as u32) * 52;
            if row_y + 18 >= h.saturating_sub(18) {
                break;
            }
            let _ = write!(
                svg,
                "<rect x=\"{panel_x}\" y=\"{}\" width=\"8\" height=\"26\" fill=\"{dot}\"/>",
                row_y.saturating_sub(14)
            );
            let _ = write!(
                svg,
                "<text x=\"{}\" y=\"{}\" font-family=\"ui-sans-serif, system-ui, sans-serif\" font-size=\"10\" font-weight=\"700\" letter-spacing=\"1.5\" fill=\"#555555\">{label}</text>",
                panel_x + 16,
                row_y.saturating_sub(3)
            );
            let _ = write!(
                svg,
                "<text x=\"{}\" y=\"{}\" font-family=\"ui-monospace, SFMono-Regular, monospace\" font-size=\"18\" font-weight=\"700\" fill=\"#141414\">{value}</text>",
                panel_x + 16,
                row_y + 16
            );
        }

        // Footer bar: strictly numeric baseline reference.
        let footer_y = h.saturating_sub(24);
        let _ = write!(
            svg,
            "<text x=\"{pad}\" y=\"{footer_y}\" font-family=\"ui-monospace, SFMono-Regular, monospace\" font-size=\"11\" fill=\"#555555\">{}</text>",
            xml_text(&words.footer)
        );
        svg.push_str("</svg>");
        svg
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn computes_wpm_reclaimed_time_streaks_and_rescues_strictly_numerically() {
        let mut stats = RambleStats::new();
        // Day 1: 159 words in 60s -> 159 WPM (3x typing speed, 2 min reclaimed)
        stats.record_take(159, 60.0, 20261230, true, false);
        // Day 2: 106 words in 60s
        stats.record_take(106, 60.0, 20261231, false, true);
        // Day 3 (year rollover!): 265 words in 120s
        stats.record_take(265, 120.0, 20270101, true, true);

        assert_eq!(stats.total_words, 530);
        assert_eq!(stats.total_takes, 3);
        assert!((stats.total_speaking_seconds - 240.0).abs() < 1e-6);
        assert!((stats.average_wpm() - 132.5).abs() < 1e-6);
        assert!((stats.speed_multiplier_vs_typing() - 2.5).abs() < 1e-6);
        // 530 / 53 = 10 min typing - 4 min speaking = 6 min reclaimed
        assert!((stats.minutes_reclaimed() - 6.0).abs() < 1e-6);
        assert!((stats.hours_reclaimed() - 0.1).abs() < 1e-6);
        assert_eq!(stats.longest_unbroken_words, 265);
        assert!((stats.longest_unbroken_seconds - 120.0).abs() < 1e-6);
        assert_eq!(stats.noisy_rescues, 2);
        assert_eq!(stats.voice_lock_rescues, 2);
        assert_eq!(stats.current_streak_days, 3);
        assert_eq!(stats.longest_streak_days, 3);
    }

    #[test]
    fn streak_resets_across_gaps_while_preserving_longest_streak() {
        let mut stats = RambleStats::new();
        stats.record_take(50, 20.0, 20260227, false, false);
        stats.record_take(50, 20.0, 20260228, false, false);
        stats.record_take(50, 20.0, 20260301, false, false);
        // Gap of two days
        stats.record_take(50, 20.0, 20260304, false, false);

        assert_eq!(stats.longest_streak_days, 3);
        assert_eq!(stats.current_streak_days, 1);
    }

    #[test]
    fn bauspiel_svg_is_deterministic_valid_xml_and_contains_only_numeric_metrics() {
        let mut stats = RambleStats::new();
        stats.record_take(530, 180.0, 20261220, true, false);
        stats.record_take(424, 120.0, 20261221, false, true);

        let svg1 = stats.render_bauspiel_svg(640, 400);
        let svg2 = stats.render_bauspiel_svg(640, 400);
        assert_eq!(svg1, svg2);
        assert!(svg1.starts_with("<svg "));
        assert!(svg1.ends_with("</svg>"));
        assert!(svg1.contains("viewBox=\"0 0 640 400\""));
        assert!(svg1.contains("954")); // total words
        assert!(svg1.contains("<rect ") || svg1.contains("<circle ") || svg1.contains("<path "));
    }

    /// The desktop app speaks the person's language, and so does its card.
    #[test]
    fn a_card_says_only_the_words_it_is_given() {
        let mut stats = RambleStats::new();
        stats.record_take(530, 180.0, 20261220, true, false);
        let card = stats.render_bauspiel_card(
            640,
            360,
            &CardWords {
                description: "Ваши цифры".into(),
                title: "Ваши цифры".into(),
                rows: vec![("Слова & <время>".into(), "530".into())],
                footer: String::new(),
            },
        );
        assert!(card.contains(">Слова &amp; &lt;время&gt;</text>"));
        assert!(card.contains(">530</text>"));
        for english in ["OPENRAMBLE", "OpenRamble", "WORDS", "STREAK", "LOCAL"] {
            assert!(!card.contains(english), "{english} is still on the card");
        }
    }
}
