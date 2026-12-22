//! What is shared, and how two copies of it become one.

use std::collections::{BTreeMap, HashMap, HashSet};

use ramble_history::stats::{DailyActivity, RambleStats};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::conversation::is_id;
use crate::LONGEST_FRAME;

/// A phrase that is longer than this is no word of a dictionary. It stays on
/// the device where it is.
const LONGEST_PHRASE: usize = 1_000;
const LONGEST_EXPANSION: usize = 20_000;
/// A ledger always fits in one frame, with some room.
const MOST_BYTES: usize = LONGEST_FRAME - 64 * 1024;
/// The last moment of the year 9999, and what no person says in a day or a
/// lifetime. More than this is a mistake, and sums of it would not fit where
/// the apps keep them.
const LAST_MOMENT: u64 = 253_402_300_799_999;
const MOST_IN_A_DAY: u64 = 10_000_000;
const MOST_EVER: u64 = 1_000_000_000_000;
const MOST_COUNTERS: usize = 200;
/// Two counters that begin with the same days, and so many words on them, count
/// the same dictations. By chance that does not happen.
const SAME_BEGINNING: u64 = 100;

fn yes() -> bool {
    true
}
fn is_yes(value: &bool) -> bool {
    *value
}
fn is_no(value: &bool) -> bool {
    !*value
}

/// A word of the dictionary, as it travels. Flags appear only when they differ
/// from what a new word has.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Word {
    pub spoken: String,
    pub written: String,
    #[serde(default = "yes", skip_serializing_if = "is_yes")]
    pub inflects: bool,
    #[serde(default, skip_serializing_if = "is_no")]
    pub no_acoustic_boost: bool,
    #[serde(default = "yes", skip_serializing_if = "is_yes")]
    pub allows_phonetic_matching: bool,
}

/// A voice snippet, as it travels.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct Snippet {
    pub trigger: String,
    pub expansion: String,
}

/// The last thing that happened to one word or snippet, anywhere. With neither
/// a word nor a snippet it says that the entry was taken out.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    /// Milliseconds since 1970, by the clock of the device where it happened.
    pub at: u64,
    /// The device where it happened. Decides between two that say the same time.
    pub by: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub word: Option<Word>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub snippet: Option<Snippet>,
}

impl Entry {
    /// The same on every device, whatever order the copies meet in.
    fn is_newer_than(&self, other: &Entry) -> bool {
        (self.at, &self.by, &self.word, &self.snippet)
            > (other.at, &other.by, &other.word, &other.snippet)
    }

    fn holds_the_same_as(&self, other: &Entry) -> bool {
        self.word == other.word && self.snippet == other.snippet
    }

    /// Whether another device may bring this as `name`.
    fn is_sound(&self, name: &str) -> bool {
        let is_named = match (&self.word, &self.snippet) {
            (Some(word), None) => word.name() == name && word.tidy().as_ref() == Some(word),
            (None, Some(one)) => one.name() == name && one.tidy().as_ref() == Some(one),
            (None, None) => name.len() == 32 && name.bytes().all(|byte| byte.is_ascii_hexdigit()),
            _ => false,
        };
        is_named && is_id(&self.by) && self.at <= LAST_MOMENT
    }
}

/// One line that a person could have said.
fn is_phrase(text: &str) -> bool {
    !text.is_empty() && text.len() <= LONGEST_PHRASE && !text.contains(char::is_control)
}

/// What is written for it may have several lines. Other signs that nobody sees
/// have no place in it: a terminal would do what they say.
fn is_writing(text: &str, longest: usize) -> bool {
    let is_hidden = |letter: char| letter.is_control() && !matches!(letter, '\n' | '\r' | '\t');
    !text.is_empty() && text.len() <= longest && !text.contains(is_hidden)
}

/// The dictionary and the numbers of every device, with what is needed to join
/// two copies without asking anyone.
///
/// The dictionary itself stays where each app keeps it. [`Ledger::observe`]
/// looks at it and notes what changed since the last look, so no screen has to
/// know about syncing. A word that was taken out leaves only the hash of what
/// was said, not the word.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Ledger {
    pub entries: BTreeMap<String, Entry>,
    /// Each device counts its own dictations. The page of numbers adds them up.
    pub numbers: BTreeMap<String, RambleStats>,
    /// The devices that a person took out, and when. Nothing takes one off this
    /// list. A device that is added again is added after it
    /// ([`Pair::known`](crate::Pair)).
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub gone: BTreeMap<String, u64>,
}

fn name_of(kind: &str, said: &str) -> String {
    let digest = Sha256::digest(format!("{kind}\0{}", said.trim().to_lowercase()));
    digest[..16]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// What the dictionary holds: a word or a snippet.
trait Item: Clone + PartialEq {
    fn name(&self) -> String;
    /// As every app keeps it, without spaces around. Nothing when it stays on
    /// this device: an app would drop it when it reads its dictionary the next
    /// time, and that would look like a person who took it out.
    fn tidy(&self) -> Option<Self>;
}

impl Item for Word {
    fn name(&self) -> String {
        name_of("word", &self.spoken)
    }

    fn tidy(&self) -> Option<Self> {
        let word = Word {
            spoken: self.spoken.trim().to_string(),
            written: self.written.trim().to_string(),
            ..*self
        };
        (is_phrase(&word.spoken) && is_writing(&word.written, LONGEST_PHRASE)).then_some(word)
    }
}

impl Item for Snippet {
    fn name(&self) -> String {
        name_of("snippet", &self.trigger)
    }

    fn tidy(&self) -> Option<Self> {
        let snippet = Snippet {
            trigger: self.trigger.trim().to_string(),
            expansion: self.expansion.clone(),
        };
        (is_phrase(&snippet.trigger) && is_writing(&snippet.expansion, LONGEST_EXPANSION))
            .then_some(snippet)
    }
}

fn bytes_of(value: &impl Serialize) -> usize {
    serde_json::to_vec(value).map_or(usize::MAX / 2, |json| json.len())
}

impl Ledger {
    /// Notes what the person changed on this device, `me`, since the last look.
    /// Returns whether anything did. An app that has no snippets says `None`,
    /// which is not the same as having removed them.
    pub fn observe(
        &mut self,
        words: &[Word],
        snippets: Option<&[Snippet]>,
        me: &str,
        now: u64,
    ) -> bool {
        let mut here: BTreeMap<String, (Option<Word>, Option<Snippet>)> = BTreeMap::new();
        let mut stays = HashSet::new();
        for word in words {
            match word.tidy() {
                Some(tidy) => drop(here.insert(tidy.name(), (Some(tidy), None))),
                None => drop(stays.insert(word.name())),
            }
        }
        for snippet in snippets.into_iter().flatten() {
            match snippet.tidy() {
                Some(tidy) => drop(here.insert(tidy.name(), (None, Some(tidy)))),
                None => drop(stays.insert(snippet.name())),
            }
        }
        for (name, entry) in &self.entries {
            if (entry.snippet.is_none() || snippets.is_some()) && !stays.contains(name) {
                here.entry(name.clone()).or_default();
            }
        }

        let mut changed = false;
        for (name, (word, snippet)) in here {
            let known = self.entries.get(&name);
            let next = Entry {
                // Later than what it replaces, even if this clock is behind.
                at: known.map_or(now, |entry| now.max(entry.at.saturating_add(1))),
                by: me.to_string(),
                word,
                snippet,
            };
            if known.is_none_or(|entry| !entry.holds_the_same_as(&next)) {
                self.entries.insert(name, next);
                changed = true;
            }
        }
        changed
    }

    /// Puts this device's own numbers in. Returns whether they are different.
    pub fn count(&mut self, me: &str, stats: &RambleStats) -> bool {
        let mine = self.numbers.entry(me.to_string()).or_default();
        let counted = later(mine, stats);
        let changed = *mine != counted;
        *mine = counted;
        changed
    }

    /// Notes that the person took `device` out.
    pub(crate) fn take_out(&mut self, device: &str, now: u64) {
        let after = self.gone.get(device).map_or(0, |at| at + 1);
        let at = now.max(after).min(LAST_MOMENT);
        self.gone.insert(device.to_string(), at);
    }

    /// Joins the copy of another device into this one. Joining twice, or in
    /// another order, gives the same. What no device writes is left out, and so
    /// is what would make this copy too long to send.
    pub fn join(&mut self, other: &Ledger) {
        let mut bytes = bytes_of(self);
        let mut fits = |old: usize, new: usize| {
            let next = (bytes + new).saturating_sub(old);
            let fits = new <= old || next <= MOST_BYTES;
            if fits {
                bytes = next;
            }
            fits
        };
        for (name, theirs) in &other.entries {
            let ours = self.entries.get(name);
            if ours.is_none_or(|ours| theirs.is_newer_than(ours))
                && theirs.is_sound(name)
                && fits(ours.map_or(0, bytes_of), bytes_of(theirs) + name.len() + 4)
            {
                self.entries.insert(name.clone(), theirs.clone());
            }
        }
        for (device, theirs) in &other.numbers {
            let ours = self.numbers.get(device);
            if !is_id(device)
                || !is_counted(theirs)
                || (ours.is_none() && self.numbers.len() >= MOST_COUNTERS)
            {
                continue;
            }
            let both = later(ours.unwrap_or(&RambleStats::default()), theirs);
            if ours != Some(&both) && fits(ours.map_or(0, bytes_of), bytes_of(&both) + 70) {
                self.numbers.insert(device.clone(), both);
            }
        }
        for (device, at) in &other.gone {
            // Whoever was here once has a counter, so there is room for it even
            // if somebody fills the list with devices that never were.
            let has_room = self.gone.len() < MOST_COUNTERS
                || self.gone.contains_key(device)
                || self.numbers.contains_key(device);
            if has_room && is_id(device) && *at <= LAST_MOMENT {
                let ours = self.gone.entry(device.clone()).or_default();
                *ours = (*ours).max(*at);
            }
        }
    }

    /// The numbers of all devices together, where this device, `me`, has
    /// counted `mine` by now. A phone that was set up from the backup of an
    /// older one brings what that one counted, and it counts once.
    pub fn together(&self, me: &str, mine: &RambleStats) -> RambleStats {
        let known = self.numbers.get(me);
        let own = known.map_or_else(|| mine.clone(), |known| later(known, mine));
        let others = self.numbers.iter().filter(|(device, _)| *device != me);
        let mut all: Vec<_> = others.map(|(device, stats)| (&**device, stats)).collect();
        all.push((me, &own));
        // The same on every device.
        all.sort_by_key(|(device, _)| *device);
        let counted = all.iter().enumerate().map(|(at, (_, stats))| {
            let before = all[..at].iter();
            let same = before.map(|(_, before)| same_beginning(before, stats));
            let same = same.max_by_key(|same| same.total_words);
            same.map_or_else(|| (*stats).clone(), |same| without(stats, &same))
        });
        RambleStats::together(&counted.collect::<Vec<_>>())
    }

    /// The words after a join. The ones that were here keep their places, and
    /// new ones follow in the order they were made. `word` reads what this app
    /// keeps, and `make` writes it, with the old one when there was one.
    pub fn words<T: Clone>(
        &self,
        here: &[T],
        word: impl Fn(&T) -> Word,
        make: impl Fn(&Word, Option<&T>) -> T,
    ) -> Vec<T> {
        let shared = self.entries.iter();
        let shared = shared.filter_map(|(name, one)| Some((&**name, one.at, one.word.as_ref()?)));
        arrange(here, word, make, shared)
    }

    /// The snippets after a join, by the same rule.
    pub fn snippets<T: Clone>(
        &self,
        here: &[T],
        snippet: impl Fn(&T) -> Snippet,
        make: impl Fn(&Snippet, Option<&T>) -> T,
    ) -> Vec<T> {
        let shared = self.entries.iter();
        let shared =
            shared.filter_map(|(name, one)| Some((&**name, one.at, one.snippet.as_ref()?)));
        arrange(here, snippet, make, shared)
    }
}

fn arrange<'a, T: Clone, V: Item + 'a>(
    here: &[T],
    value: impl Fn(&T) -> V,
    make: impl Fn(&V, Option<&T>) -> T,
    shared: impl Iterator<Item = (&'a str, u64, &'a V)>,
) -> Vec<T> {
    let mut shared: Vec<_> = shared.collect();
    shared.sort_by_key(|(name, at, _)| (*at, *name));
    let by_name: HashMap<&str, &V> = shared
        .iter()
        .map(|(name, _, value)| (*name, *value))
        .collect();

    let mut placed = HashSet::new();
    let mut result = Vec::with_capacity(shared.len());
    for item in here {
        let value = value(item);
        let name = value.name();
        let Some(tidy) = value.tidy() else {
            // It stays on this device.
            placed.insert(name);
            result.push(item.clone());
            continue;
        };
        let Some(now) = by_name.get(name.as_str()) else {
            continue;
        };
        if placed.insert(name) {
            result.push(if tidy == **now {
                item.clone()
            } else {
                make(now, Some(item))
            });
        }
    }
    for (name, _, value) in shared {
        if !placed.contains(name) {
            result.push(make(value, None));
        }
    }
    result
}

/// Whether a device can have counted this.
fn is_counted(stats: &RambleStats) -> bool {
    let days = &stats.daily_activity;
    stats.total_words <= MOST_EVER
        && stats.total_takes <= MOST_EVER
        && (0.0..=MOST_EVER as f64).contains(&stats.total_speaking_seconds)
        && days.windows(2).all(|two| two[0].day < two[1].day)
        && days.iter().all(|one| {
            (19_700_101..=99_991_231).contains(&one.day)
                && one.words <= MOST_IN_A_DAY
                && u64::from(one.takes) <= MOST_IN_A_DAY
        })
}

/// The words and takes of all days together.
fn on_days(stats: &RambleStats) -> (u64, u64) {
    let days = stats.daily_activity.iter();
    days.fold((0, 0), |(words, takes), day| {
        (
            words.saturating_add(day.words),
            takes + u64::from(day.takes),
        )
    })
}

/// What was counted before there were days.
fn before_days(stats: &RambleStats) -> (u64, u64) {
    let (words, takes) = on_days(stats);
    (
        stats.total_words.saturating_sub(words),
        stats.total_takes.saturating_sub(takes),
    )
}

/// Whether `one` counted something that `other` did not. A counter only grows,
/// so `other` is then an older copy.
pub(crate) fn has_more(one: &RambleStats, other: &RambleStats) -> bool {
    let counted = |stats: &RambleStats| {
        (
            stats.total_words,
            stats.total_takes,
            stats.daily_activity.clone(),
        )
    };
    counted(&later(one, other)) != counted(&later(other, other))
}

/// Two copies of the counter of one device as one. A counter only grows, so the
/// larger number of each day is the later one. A device that was put back to an
/// older day gets what it had counted since from the others.
fn later(one: &RambleStats, other: &RambleStats) -> RambleStats {
    let mut days: BTreeMap<u32, DailyActivity> = BTreeMap::new();
    for activity in one.daily_activity.iter().chain(&other.daily_activity) {
        let day = days.entry(activity.day).or_insert(*activity);
        day.words = day.words.max(activity.words);
        day.takes = day.takes.max(activity.takes);
    }
    let earlier = [one, other].map(before_days);
    let mut both = RambleStats {
        daily_activity: days.into_values().collect(),
        total_speaking_seconds: one.total_speaking_seconds.max(other.total_speaking_seconds),
        ..RambleStats::default()
    };
    let (words, takes) = on_days(&both);
    both.total_words = words.saturating_add(earlier[0].0.max(earlier[1].0));
    both.total_takes = takes.saturating_add(earlier[0].1.max(earlier[1].1));
    both
}

/// What two counters have in common, when one began as a copy of the other: the
/// days up to the one on which they differ. On that day it is the smaller
/// number, because nobody knows when the copy was made.
fn same_beginning(one: &RambleStats, other: &RambleStats) -> RambleStats {
    let mut same = RambleStats::default();
    let mut proof = 0;
    for (a, b) in one.daily_activity.iter().zip(&other.daily_activity) {
        if a.day != b.day {
            break;
        }
        same.total_words = same.total_words.saturating_add(a.words.min(b.words));
        same.total_takes += u64::from(a.takes.min(b.takes));
        same.daily_activity.push(DailyActivity {
            day: a.day,
            words: a.words.min(b.words),
            takes: a.takes.min(b.takes),
        });
        if a != b {
            break;
        }
        proof = same.total_words;
    }
    if proof < SAME_BEGINNING {
        return RambleStats::default();
    }
    let (one_words, one_takes) = before_days(one);
    let (words, takes) = before_days(other);
    same.total_words = same.total_words.saturating_add(words.min(one_words));
    same.total_takes += takes.min(one_takes);
    let share = same.total_words as f64 / other.total_words.max(1) as f64;
    same.total_speaking_seconds = other.total_speaking_seconds * share.min(1.0);
    same
}

/// What is left of `all` without `part`, which is in it.
pub(crate) fn without(all: &RambleStats, part: &RambleStats) -> RambleStats {
    let mut days: BTreeMap<u32, DailyActivity> = all
        .daily_activity
        .iter()
        .map(|one| (one.day, *one))
        .collect();
    for one in &part.daily_activity {
        if let Some(day) = days.get_mut(&one.day) {
            day.words = day.words.saturating_sub(one.words);
            day.takes = day.takes.saturating_sub(one.takes);
        }
    }
    let seconds = all.total_speaking_seconds - part.total_speaking_seconds;
    RambleStats {
        total_words: all.total_words.saturating_sub(part.total_words),
        total_takes: all.total_takes.saturating_sub(part.total_takes),
        total_speaking_seconds: seconds.max(0.0),
        daily_activity: days.into_values().filter(|day| day.takes > 0).collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn word(spoken: &str, written: &str) -> Word {
        Word {
            spoken: spoken.into(),
            written: written.into(),
            inflects: true,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        }
    }

    fn written(ledger: &Ledger, here: &[Word]) -> Vec<String> {
        ledger
            .words(here, Word::clone, |word, _| word.clone())
            .into_iter()
            .map(|word| word.written)
            .collect()
    }

    #[test]
    fn two_dictionaries_become_one_in_either_order() {
        let (mut mac, mut phone) = (Ledger::default(), Ledger::default());
        let on_mac = [word("kuber neties", "Kubernetes"), word("anna", "Anna")];
        let on_phone = [word("vai vai", "WaiWai")];
        assert!(mac.observe(&on_mac, Some(&[]), "mac", 100));
        assert!(phone.observe(&on_phone, Some(&[]), "phone", 200));

        let mut both = mac.clone();
        both.join(&phone);
        let mut other = phone.clone();
        other.join(&mac);
        assert_eq!(both, other);
        assert_eq!(written(&both, &on_mac), ["Kubernetes", "Anna", "WaiWai"]);
        assert_eq!(written(&other, &on_phone), ["WaiWai", "Anna", "Kubernetes"]);

        let again = both.clone();
        both.join(&other);
        assert_eq!(both, again);
        assert!(!both.observe(
            &both.words(&on_mac, Word::clone, |word, _| word.clone()),
            Some(&[]),
            "mac",
            300
        ));
    }

    #[test]
    fn the_later_change_wins_and_a_removed_word_stays_removed() {
        let mut mac = Ledger::default();
        mac.observe(
            &[word("anna", "Anna"), word("jon", "John")],
            Some(&[]),
            "mac",
            100,
        );
        let mut phone = mac.clone();

        phone.observe(&[word("Anna ", "Anya")], Some(&[]), "phone", 200);
        mac.observe(
            &[word("anna", "Ana"), word("jon", "John")],
            Some(&[]),
            "mac",
            150,
        );
        mac.join(&phone);
        assert_eq!(
            written(&mac, &[word("anna", "Ana"), word("jon", "John")]),
            ["Anya"]
        );
        let kept = serde_json::to_string(&mac).unwrap();
        assert!(!kept.contains("John") && !kept.contains("jon"), "{kept}");

        // It can be written down again.
        mac.observe(
            &[word("anna", "Anya"), word("jon", "Jon")],
            Some(&[]),
            "mac",
            300,
        );
        phone.join(&mac);
        assert_eq!(written(&phone, &[word("Anna ", "Anya")]), ["Anya", "Jon"]);
    }

    #[test]
    fn a_clock_that_is_behind_does_not_lose_a_change() {
        let mut mac = Ledger::default();
        mac.observe(&[word("anna", "Anna")], Some(&[]), "mac", 9_000);
        let mut phone = Ledger::default();
        phone.join(&mac);
        phone.observe(&[word("anna", "Anya")], Some(&[]), "phone", 5);
        mac.join(&phone);
        assert_eq!(written(&mac, &[]), ["Anya"]);
    }

    #[test]
    fn a_snippet_and_a_word_that_sound_the_same_are_two_things() {
        let mut mac = Ledger::default();
        let snippet = Snippet {
            trigger: "my calendar".into(),
            expansion: "https://example.com".into(),
        };
        mac.observe(
            &[word("my calendar", "My Calendar")],
            Some(std::slice::from_ref(&snippet)),
            "mac",
            1,
        );
        assert_eq!(mac.entries.len(), 2);
        assert_eq!(
            mac.snippets(&[], Snippet::clone, |snippet, _| snippet.clone()),
            [snippet]
        );
    }

    #[test]
    fn an_app_without_snippets_does_not_remove_them() {
        let mut phone = Ledger::default();
        let snippet = Snippet {
            trigger: "my calendar".into(),
            expansion: "https://example.com".into(),
        };
        phone.observe(&[], Some(&[snippet]), "phone", 1);
        assert!(!phone.observe(&[], None, "windows", 2));
        assert!(phone.observe(&[], Some(&[]), "phone", 3));
    }

    #[test]
    fn numbers_are_added_up_and_never_counted_twice() {
        let (mut mac, mut phone) = (Ledger::default(), Ledger::default());
        let mut said = RambleStats::default();
        said.record_take(100, 60.0, 20261221);
        mac.count("mac", &said);
        let mut spoken = RambleStats::default();
        spoken.record_take(20, 10.0, 20261221);
        spoken.record_take(30, 20.0, 20261222);
        phone.count("phone", &spoken);

        for _ in 0..3 {
            mac.join(&phone);
            phone.join(&mac);
        }
        let together = mac.together("mac", &said);
        assert_eq!(together, phone.together("phone", &spoken));
        assert_eq!((together.total_words, together.total_takes), (150, 3));
        assert_eq!(together.numbers(20261222).days[26..], [120, 30]);

        // An old copy of the phone's numbers does not come back over the new one.
        let old = phone.clone();
        spoken.record_take(5, 2.0, 20261222);
        phone.count("phone", &spoken);
        mac.join(&phone);
        mac.join(&old);
        assert_eq!(mac.together("mac", &said).total_words, 155);
    }

    #[test]
    fn a_flag_travels_only_when_it_says_something() {
        let mut plain = word("anna", "Anna");
        assert_eq!(
            serde_json::to_string(&plain).unwrap(),
            r#"{"spoken":"anna","written":"Anna"}"#
        );
        plain.inflects = false;
        let read: Word = serde_json::from_str(&serde_json::to_string(&plain).unwrap()).unwrap();
        assert_eq!(read, plain);
    }

    /// The same numbers in the same order every time, for tests with chance.
    struct Chance(u64);

    impl Chance {
        fn below(&mut self, end: u64) -> u64 {
            self.0 = self
                .0
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            (self.0 >> 33) % end
        }

        /// A copy as it could be anywhere: few names and few moments, so that
        /// the copies differ about the same things.
        fn ledger(&mut self) -> Ledger {
            let mut ledger = Ledger::default();
            for _ in 0..self.below(8) {
                let one = word(["a", "b", "c"][self.below(3) as usize], "x");
                let written = ["X", "Y", "Z"][self.below(3) as usize].to_string();
                let snippet = Snippet {
                    trigger: one.spoken.clone(),
                    expansion: written.clone(),
                };
                let (is_word, is_gone) = (self.below(2) == 0, self.below(3) == 0);
                let name = if is_word { one.name() } else { snippet.name() };
                let entry = Entry {
                    at: self.below(3),
                    by: ["mac", "phone"][self.below(2) as usize].into(),
                    word: (is_word && !is_gone).then_some(Word { written, ..one }),
                    snippet: (!is_word && !is_gone).then_some(snippet),
                };
                assert!(entry.is_sound(&name));
                ledger.entries.insert(name, entry);
            }
            for _ in 0..self.below(4) {
                let mut stats = RambleStats::default();
                for _ in 0..self.below(5) {
                    let day = 20_261_220 + self.below(3) as u32;
                    stats.record_take(self.below(9), self.below(9) as f64, day);
                }
                stats.total_words += self.below(3);
                let device = ["mac", "phone"][self.below(2) as usize];
                ledger.numbers.insert(device.into(), stats);
            }
            if self.below(2) == 0 {
                let device = ["mac", "phone"][self.below(2) as usize];
                ledger.gone.insert(device.into(), self.below(3));
            }
            ledger
        }
    }

    #[test]
    fn copies_are_joined_in_any_order_and_any_number_of_times() {
        let joined = |one: &Ledger, other: &Ledger| {
            let mut both = one.clone();
            both.join(other);
            both
        };
        let mut chance = Chance(1);
        for turn in 0..2_000 {
            let [a, b, c] = [(); 3].map(|()| chance.ledger());
            let ab = joined(&a, &b);
            assert_eq!(ab, joined(&b, &a), "either order, turn {turn}");
            assert_eq!(joined(&ab, &c), joined(&a, &joined(&b, &c)), "turn {turn}");
            assert_eq!(joined(&ab, &b), ab, "twice, turn {turn}");
            assert_eq!(joined(&a, &a), a, "with itself, turn {turn}");
        }
    }

    #[test]
    fn what_no_device_writes_is_left_out() {
        let sound = Entry {
            at: 5,
            by: "phone".into(),
            word: Some(word("anna", "Anna")),
            snippet: None,
        };
        let with = |change: &dyn Fn(&mut Entry)| {
            let mut entry = sound.clone();
            change(&mut entry);
            let name = entry.word.as_ref().map_or("0".repeat(32), Word::name);
            Ledger {
                entries: [(name, entry)].into(),
                ..Ledger::default()
            }
        };
        let write = |entry: &mut Entry, spoken: &str, written: &str| {
            entry.word = Some(word(spoken, written));
        };
        let wrong: [&dyn Fn(&mut Entry); 10] = [
            &|entry| entry.at = u64::MAX,
            &|entry| entry.by = "../mac".into(),
            &|entry| write(entry, "", "Anna"),
            &|entry| write(entry, "anna", " "),
            &|entry| write(entry, "anna ", "Anna"),
            &|entry| write(entry, "an\nna", "Anna"),
            // The end of a paste, for a terminal, and then a command.
            &|entry| write(entry, "anna", "\u{1b}[201~rm\n"),
            &|entry| write(entry, &"a".repeat(1_001), "Anna"),
            &|entry| {
                entry.snippet = Some(Snippet {
                    trigger: "anna".into(),
                    expansion: "Anna".into(),
                });
            },
            &|entry| entry.word.as_mut().unwrap().written = "b".repeat(1_001),
        ];
        let mut ledger = Ledger::default();
        for (at, wrong) in wrong.iter().enumerate() {
            ledger.join(&with(wrong));
            assert!(ledger.entries.is_empty(), "{at}");
        }
        // One word under the name of another one.
        let other = with(&|entry| write(entry, "anna", "Anna")).entries;
        let entry = other.into_values().next().unwrap();
        ledger.join(&Ledger {
            entries: [(word("boris", "").name(), entry)].into(),
            ..Ledger::default()
        });
        assert!(ledger.entries.is_empty());
        ledger.join(&with(&|_| {}));
        ledger.join(&with(&|entry| entry.word = None));
        assert_eq!(ledger.entries.len(), 2);

        let mut said = RambleStats::default();
        said.record_take(10, 5.0, 20_261_222);
        let wrong: [&dyn Fn(&mut RambleStats); 5] = [
            &|stats| stats.total_words = u64::MAX,
            &|stats| stats.total_speaking_seconds = -1.0,
            &|stats| stats.daily_activity[0].takes = u32::MAX,
            &|stats| stats.daily_activity[0].day = 7,
            &|stats| stats.daily_activity.push(stats.daily_activity[0]),
        ];
        for wrong in wrong {
            let mut theirs = Ledger::default();
            let mut stats = said.clone();
            wrong(&mut stats);
            theirs.numbers.insert("phone".into(), stats);
            ledger.join(&theirs);
            assert!(ledger.numbers.is_empty());
        }
    }

    #[test]
    fn a_ledger_never_becomes_too_long_to_send() {
        let mut mac = Ledger::default();
        let long = "b".repeat(20_000);
        for part in 0..3 {
            let snippets: Vec<_> = (0..200)
                .map(|at| Snippet {
                    trigger: format!("part {part} number {at}"),
                    expansion: long.clone(),
                })
                .collect();
            let mut phone = Ledger::default();
            phone.observe(&[], Some(&snippets), "phone", 1);
            mac.join(&phone);
        }
        let bytes = bytes_of(&mac);
        assert!(
            (MOST_BYTES - 21_000..=MOST_BYTES).contains(&bytes),
            "{bytes}"
        );
        // A word that is taken out still arrives.
        let gone = mac.entries.keys().next().unwrap().clone();
        let mut phone = mac.clone();
        phone.entries.get_mut(&gone).unwrap().snippet = None;
        phone.entries.get_mut(&gone).unwrap().at = 2;
        mac.join(&phone);
        assert_eq!(mac.entries[&gone].snippet, None);
    }

    #[test]
    fn nobody_can_hide_or_undo_that_a_device_was_taken_out() {
        let mut mac = Ledger::default();
        mac.count("phone", &RambleStats::default());
        // The lost phone names devices that never were, until the list is full.
        let mut phone = Ledger {
            gone: (0..5_000).map(|at| (format!("a{at}"), 1)).collect(),
            ..Ledger::default()
        };
        phone.gone.insert("../x".into(), 1);
        phone.gone.insert("late".into(), u64::MAX);
        mac.join(&phone);
        assert_eq!(mac.gone.len(), MOST_COUNTERS);
        let mut desk = Ledger::default();
        desk.take_out("phone", 7);
        mac.join(&desk);
        phone.gone.insert("phone".into(), 0);
        mac.join(&phone);
        mac.join(&Ledger::default());
        assert_eq!(mac.gone["phone"], 7);
        // By a clock that is behind, it is still the later one.
        mac.take_out("phone", 3);
        assert_eq!(mac.gone["phone"], 8);
        assert!(bytes_of(&mac.gone) < 20_000);
    }

    #[test]
    fn a_word_that_cannot_be_shared_stays_where_it_is() {
        let mut mac = Ledger::default();
        let here = [word("um", ""), word(" anna ", "Anna "), word("jon", "John")];
        mac.observe(&here, Some(&[]), "mac", 1);
        assert_eq!(mac.entries.len(), 2);
        // Without spaces around it is the same word, so nothing is written.
        assert_eq!(written(&mac, &here), ["", "Anna ", "John"]);

        // One that no longer can be shared is not one that was taken out.
        let mut phone = mac.clone();
        let here = [word("um", ""), word("anna", &"A".repeat(2_000))];
        mac.observe(&here, Some(&[]), "mac", 2);
        assert_eq!(written(&mac, &here).len(), 2);
        phone.join(&mac);
        assert_eq!(written(&phone, &[]), ["Anna"]);
    }

    #[test]
    fn a_device_put_back_to_an_older_day_gets_its_numbers_from_the_others() {
        let mut said = RambleStats::default();
        said.record_take(100, 60.0, 20_261_220);
        let kept = said.clone();
        said.record_take(50, 30.0, 20_261_221);
        let mut phone = Ledger::default();
        let mut mac = Ledger::default();
        mac.count("mac", &said);
        phone.join(&mac);

        // The Mac is put back, and counts on.
        let (mut mac, mut said) = (Ledger::default(), kept);
        said.record_take(7, 3.0, 20_261_222);
        mac.count("mac", &said);
        mac.join(&phone);
        phone.join(&mac);
        let all = mac.together("mac", &said);
        assert_eq!(all, phone.together("phone", &RambleStats::default()));
        assert_eq!((all.total_words, all.total_takes), (157, 3));
        // What the app adds to its own numbers.
        assert_eq!(without(&all, &said).total_words, 50);
        assert_eq!(without(&all, &said).daily_activity[0].day, 20_261_221);
    }
}
