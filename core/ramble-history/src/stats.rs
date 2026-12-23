//! Numbers about dictation: how many words, on which day, and how fast.
//!
//! Only counters and calendar days are kept. No words, no file names, nothing
//! that says who or what a dictation was about.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

/// How fast people type on average, to say what speaking saved.
pub const TYPING_WORDS_PER_MINUTE: f64 = 53.0;

/// The page shows four weeks at first, then eight, then twelve.
const WINDOWS: [i64; 3] = [28, 56, 84];

/// What was dictated on one calendar day.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DailyActivity {
    /// `YYYYMMDD` where the person was, e.g. `20261221`.
    pub day: u32,
    pub words: u64,
    pub takes: u32,
}

/// The counters, as they are kept in a file. Older files hold more of them:
/// what is not here is not shown, so it is not kept either.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct RambleStats {
    pub total_words: u64,
    pub total_speaking_seconds: f64,
    pub total_takes: u64,
    pub daily_activity: Vec<DailyActivity>,
}

/// What the page of numbers says on the day it is opened.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Numbers {
    pub words: u64,
    pub words_per_minute: f64,
    /// How much longer typing the same words would have taken.
    pub minutes_saved: f64,
    pub days_in_a_row: u32,
    /// `YYYYMMDD`: the last of `days`.
    pub today: u32,
    /// The words of each day, up to today.
    pub days: Vec<u64>,
    /// The days of the picture of a year.
    pub year: Vec<DailyActivity>,
}

/// Words as a person counts them: a run of letters and digits. An apostrophe or
/// a hyphen does not end one, and a dash on its own is none.
pub fn count_words(text: &str) -> u64 {
    let mut count = 0;
    let mut inside = false;
    for letter in text.chars() {
        if letter.is_alphanumeric() {
            count += u64::from(!inside);
            inside = true;
        } else if !matches!(letter, '\'' | '’' | '-' | '\u{300}'..='\u{36f}' | '\u{591}'..='\u{5c7}')
        {
            inside = false;
        }
    }
    count
}

/// `YYYYMMDD` as days since 1970-01-01 (Howard Hinnant's algorithm).
fn serial(day: u32) -> Option<i64> {
    let (year, month, date) = (i64::from(day / 10_000), day / 100 % 100, day % 100);
    if !(1..=12).contains(&month) || !(1..=31).contains(&date) || year < 1970 {
        return None;
    }
    let year = if month <= 2 { year - 1 } else { year };
    let era = year / 400;
    let year_of_era = year - era * 400;
    let month = i64::from(if month > 2 { month - 3 } else { month + 9 });
    let day_of_year = (153 * month + 2) / 5 + i64::from(date) - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    Some(era * 146_097 + day_of_era - 719_468)
}

impl RambleStats {
    /// Count one dictation said on `day`.
    pub fn record_take(&mut self, words: u64, speaking_seconds: f64, day: u32) {
        self.total_words = self.total_words.saturating_add(words);
        self.total_takes = self.total_takes.saturating_add(1);
        if speaking_seconds.is_finite() && speaking_seconds > 0.0 {
            self.total_speaking_seconds += speaking_seconds;
        }
        match self
            .daily_activity
            .binary_search_by_key(&day, |entry| entry.day)
        {
            Ok(at) => {
                let entry = &mut self.daily_activity[at];
                entry.words = entry.words.saturating_add(words);
                entry.takes = entry.takes.saturating_add(1);
            }
            Err(at) => self.daily_activity.insert(
                at,
                DailyActivity {
                    day,
                    words,
                    takes: 1,
                },
            ),
        }
    }

    /// The counters of several devices as one.
    pub fn together<'a>(devices: impl IntoIterator<Item = &'a RambleStats>) -> RambleStats {
        let mut sum = RambleStats::default();
        let mut days: BTreeMap<u32, DailyActivity> = BTreeMap::new();
        for one in devices {
            sum.total_words = sum.total_words.saturating_add(one.total_words);
            sum.total_takes = sum.total_takes.saturating_add(one.total_takes);
            sum.total_speaking_seconds += one.total_speaking_seconds;
            for activity in &one.daily_activity {
                let day = days.entry(activity.day).or_insert(DailyActivity {
                    day: activity.day,
                    words: 0,
                    takes: 0,
                });
                day.words = day.words.saturating_add(activity.words);
                day.takes = day.takes.saturating_add(activity.takes);
            }
        }
        sum.daily_activity = days.into_values().collect();
        sum
    }

    /// Every day of up to twelve months, without a gap, for the picture of a year.
    /// It begins with a month: eleven before the one of `today`, or, if that is
    /// later, the one of the first words. It ends today, and with nothing said in
    /// them it is empty.
    pub fn year(&self, today: u32) -> Vec<DailyActivity> {
        // Months are counted from the year 0, so that eleven before is a subtraction.
        let month_of = |day: u32| day / 10_000 * 12 + (day / 100 % 100).saturating_sub(1);
        let begins = |month: u32| month / 12 * 10_000 + (month % 12 + 1) * 100 + 1;
        // A clock that was wrong for a while leaves days that have not come yet.
        let said = || self.daily_activity.iter().filter(|one| one.day <= today);
        let spoken = said().filter(|one| one.words > 0 && serial(one.day).is_some());
        let earliest = month_of(today).saturating_sub(11);
        let Some((first, last)) = spoken
            .map(|one| month_of(one.day))
            .fold(None, |ends, month| {
                let (first, last) = ends.unwrap_or((month, month));
                Some((month.min(first), month.max(last)))
            })
        else {
            return Vec::new();
        };
        if last < earliest {
            return Vec::new();
        }
        let first = first.max(earliest);
        let days = (first..=month_of(today)).flat_map(|month| {
            let long = serial(begins(month + 1)).zip(serial(begins(month)));
            let long = long.map_or(0, |(next, this)| (next - this) as u32);
            (0..long).map(move |date| begins(month) + date)
        });
        days.take_while(|&day| day <= today)
            .map(|day| {
                let known = said().find(|one| one.day == day).copied();
                known.unwrap_or(DailyActivity {
                    day,
                    words: 0,
                    takes: 0,
                })
            })
            .collect()
    }

    /// The page of numbers, opened on `today`.
    pub fn numbers(&self, today: u32) -> Numbers {
        let minutes = self.total_speaking_seconds / 60.0;
        let mut numbers = Numbers {
            words: self.total_words,
            words_per_minute: if minutes > 0.0 {
                self.total_words as f64 / minutes
            } else {
                0.0
            },
            minutes_saved: (self.total_words as f64 / TYPING_WORDS_PER_MINUTE - minutes).max(0.0),
            days_in_a_row: 0,
            today,
            days: Vec::new(),
            year: self.year(today),
        };
        let Some(last) = serial(today) else {
            return numbers;
        };
        // How many days ago, and how much was said. A clock that was wrong
        // for a while leaves days that have not come yet: they wait.
        let days: Vec<(i64, u64)> = self
            .daily_activity
            .iter()
            .filter_map(|entry| Some((last - serial(entry.day)?, entry.words)))
            .filter(|(ago, _)| *ago >= 0)
            .collect();

        // Today may still come, so a row that ended yesterday is not broken.
        let mut next = i64::from(!days.iter().any(|(ago, _)| *ago == 0));
        while days.iter().any(|(ago, _)| *ago == next) {
            numbers.days_in_a_row += 1;
            next += 1;
        }

        let first = days.iter().map(|(ago, _)| *ago).max().unwrap_or(0);
        let window = WINDOWS
            .into_iter()
            .find(|window| first < *window)
            .unwrap_or(WINDOWS[2]);
        numbers.days = vec![0; window as usize];
        for (ago, words) in days {
            if ago < window {
                numbers.days[(window - 1 - ago) as usize] += words;
            }
        }
        numbers
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn said(days: &[(u32, u64)]) -> RambleStats {
        let mut stats = RambleStats::default();
        for (day, words) in days {
            stats.record_take(*words, 30.0, *day);
        }
        stats
    }

    /// The Mac, iPhone and Android tests hold the same numbers.
    #[test]
    fn a_new_year_does_not_break_the_row_and_speed_is_measured_over_everything() {
        let mut stats = RambleStats::default();
        stats.record_take(159, 60.0, 20261230);
        stats.record_take(106, 60.0, 20261231);
        stats.record_take(200, 90.0, 20270101);
        stats.record_take(65, 30.0, 20270101);
        let numbers = stats.numbers(20270101);
        assert_eq!(numbers.words, 530);
        assert_eq!(numbers.days_in_a_row, 3);
        assert!((numbers.words_per_minute - 132.5).abs() < 1e-9);
        assert!((numbers.minutes_saved - 6.0).abs() < 1e-9);
        assert_eq!(numbers.days.len(), 28);
        assert_eq!(numbers.days[25..], [159, 106, 265]);
        assert_eq!(stats.total_takes, 4);
        assert_eq!(stats.daily_activity.len(), 3);
    }

    #[test]
    fn a_row_waits_for_today_and_ends_the_day_after() {
        let stats = said(&[(20260227, 5), (20260228, 5), (20260301, 5)]);
        assert_eq!(stats.numbers(20260301).days_in_a_row, 3);
        assert_eq!(stats.numbers(20260302).days_in_a_row, 3);
        assert_eq!(stats.numbers(20260303).days_in_a_row, 0);
        let again = said(&[(20260227, 5), (20260301, 5)]);
        assert_eq!(again.numbers(20260301).days_in_a_row, 1);
    }

    #[test]
    fn the_field_grows_from_four_weeks_to_twelve() {
        let days = |first| {
            let numbers = said(&[(first, 7), (20261222, 3)]).numbers(20261222);
            (
                numbers.days.len(),
                numbers.days[0],
                *numbers.days.last().unwrap(),
            )
        };
        assert_eq!(days(20261125), (28, 7, 3));
        assert_eq!(days(20261124), (56, 0, 3));
        assert_eq!(days(20261028), (56, 7, 3));
        assert_eq!(days(20260930), (84, 7, 3));
        assert_eq!(days(20250101), (84, 0, 3));
    }

    #[test]
    fn nothing_said_yet_is_an_empty_field() {
        let numbers = RambleStats::default().numbers(20261222);
        assert_eq!(numbers.days, vec![0; 28]);
        assert_eq!((numbers.words, numbers.days_in_a_row), (0, 0));
        assert_eq!(
            (numbers.words_per_minute, numbers.minutes_saved),
            (0.0, 0.0)
        );
    }

    #[test]
    fn a_day_that_has_not_come_yet_waits() {
        let stats = said(&[(20261222, 3), (20270301, 9)]);
        assert_eq!(stats.numbers(20261222).days_in_a_row, 1);
        assert_eq!(stats.numbers(20261222).days.iter().sum::<u64>(), 3);
        assert_eq!(stats.numbers(20270301).days.last(), Some(&9));
    }

    /// The Mac, iPhone and Android tests hold the same days.
    #[test]
    fn a_year_begins_with_a_month_and_has_every_day_until_today() {
        let ends = |said_on: &[(u32, u64)], today| {
            let year = said(said_on).year(today);
            let days: Vec<u32> = year.iter().map(|one| one.day).collect();
            assert!(days.windows(2).all(|two| two[0] < two[1]));
            (days.first().copied(), days.last().copied(), days.len())
        };
        // A young history begins with the month of its first dictation.
        assert_eq!(
            ends(&[(20261120, 7), (20261222, 3)], 20261223),
            (Some(20261101), Some(20261223), 53)
        );
        // An old one has twelve months, and leap years their day.
        assert_eq!(
            ends(&[(20230301, 7), (20240201, 2)], 20240301),
            (Some(20230401), Some(20240301), 336)
        );
        // Whoever was away for longer has no picture of nothing.
        assert_eq!(ends(&[(20230301, 7)], 20240301), (None, None, 0));
        assert_eq!(
            ends(&[(20261102, 0), (20261205, 4)], 20261223),
            (Some(20261201), Some(20261223), 23)
        );
        assert_eq!(
            ends(&[(20251231, 7)], 20260101),
            (Some(20251201), Some(20260101), 32)
        );
        assert_eq!(ends(&[], 20261223), (None, None, 0));
        assert_eq!(ends(&[(20270301, 9)], 20261223), (None, None, 0));
    }

    #[test]
    fn a_day_of_the_year_has_its_words_and_its_dictations() {
        let year = said(&[(20261221, 5), (20261221, 6), (20261223, 2)]).year(20261223);
        let last: Vec<_> = year[20..]
            .iter()
            .map(|one| (one.words, one.takes))
            .collect();
        assert_eq!(last, [(11, 2), (0, 0), (2, 1)]);
    }

    #[test]
    fn a_file_from_0_64_opens() {
        let old = r#"{"total_words":265,"total_speaking_seconds":120.0,"total_takes":2,
            "longest_unbroken_seconds":60.0,"longest_unbroken_words":159,"noisy_rescues":1,
            "voice_lock_rescues":1,"current_streak_days":2,"longest_streak_days":2,
            "daily_activity":[{"day":20261221,"words":159,"takes":1},{"day":20261222,"words":106,"takes":1}]}"#;
        let stats: RambleStats = serde_json::from_str(old).unwrap();
        assert_eq!(stats.numbers(20261222).days[26..], [159, 106]);
    }

    /// The Mac, iPhone and Android tests hold the same sentences.
    #[test]
    fn words_are_counted_as_a_person_counts_them() {
        for (text, count) in [
            ("", 0),
            (" - — … ", 0),
            ("Don't stop, it’s a well-known trick.", 6),
            ("Привет — это я.", 3),
            ("Встретимся в 9:30.", 4),
            ("שלום עולם", 2),
            ("caf\u{65}\u{301}s", 1),
        ] {
            assert_eq!(count_words(text), count, "{text}");
        }
    }
}
