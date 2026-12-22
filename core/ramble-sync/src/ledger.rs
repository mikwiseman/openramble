//! What is shared, and how two copies of it become one.

use std::collections::{BTreeMap, HashMap, HashSet};

use ramble_history::stats::RambleStats;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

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
}

fn name_of(kind: &str, said: &str) -> String {
    let digest = Sha256::digest(format!("{kind}\0{}", said.trim().to_lowercase()));
    digest[..16]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

impl Word {
    fn name(&self) -> String {
        name_of("word", &self.spoken)
    }
}

impl Snippet {
    fn name(&self) -> String {
        name_of("snippet", &self.trigger)
    }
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
        for word in words {
            here.insert(word.name(), (Some(word.clone()), None));
        }
        for snippet in snippets.into_iter().flatten() {
            here.insert(snippet.name(), (None, Some(snippet.clone())));
        }
        for (name, entry) in &self.entries {
            if entry.snippet.is_none() || snippets.is_some() {
                here.entry(name.clone()).or_default();
            }
        }

        let mut changed = false;
        for (name, (word, snippet)) in here {
            let known = self.entries.get(&name);
            let next = Entry {
                // Later than what it replaces, even if this clock is behind.
                at: known.map_or(now, |entry| now.max(entry.at + 1)),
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

    /// Puts this device's own numbers in.
    pub fn count(&mut self, me: &str, stats: &RambleStats) {
        self.numbers.insert(me.to_string(), stats.clone());
    }

    /// Joins the copy of another device into this one. Joining twice, or in
    /// another order, gives the same.
    pub fn join(&mut self, other: &Ledger, me: &str) {
        for (name, theirs) in &other.entries {
            if self
                .entries
                .get(name)
                .is_none_or(|ours| theirs.is_newer_than(ours))
            {
                self.entries.insert(name.clone(), theirs.clone());
            }
        }
        for (device, theirs) in &other.numbers {
            // Counters only grow, so the larger copy is the later one. This
            // device knows its own best.
            let is_later = self.numbers.get(device).is_none_or(|ours| {
                (theirs.total_takes, theirs.total_words) > (ours.total_takes, ours.total_words)
            });
            if device != me && is_later {
                self.numbers.insert(device.clone(), theirs.clone());
            }
        }
    }

    /// The numbers of all devices together.
    pub fn together(&self) -> RambleStats {
        RambleStats::together(self.numbers.values())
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
        let shared = self
            .entries
            .iter()
            .filter_map(|(name, entry)| Some((name.as_str(), entry.at, entry.word.as_ref()?)));
        arrange(
            here,
            |item| word(item).name(),
            |item| word(item),
            make,
            shared,
        )
    }

    /// The snippets after a join, by the same rule.
    pub fn snippets<T: Clone>(
        &self,
        here: &[T],
        snippet: impl Fn(&T) -> Snippet,
        make: impl Fn(&Snippet, Option<&T>) -> T,
    ) -> Vec<T> {
        let shared = self
            .entries
            .iter()
            .filter_map(|(name, entry)| Some((name.as_str(), entry.at, entry.snippet.as_ref()?)));
        arrange(
            here,
            |item| snippet(item).name(),
            |item| snippet(item),
            make,
            shared,
        )
    }
}

fn arrange<'a, T: Clone, V: PartialEq + 'a>(
    here: &[T],
    name: impl Fn(&T) -> String,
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
        let name = name(item);
        let Some(now) = by_name.get(name.as_str()) else {
            continue;
        };
        if placed.insert(name) {
            result.push(if value(item) == **now {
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
        both.join(&phone, "mac");
        let mut other = phone.clone();
        other.join(&mac, "phone");
        assert_eq!(both, other);
        assert_eq!(written(&both, &on_mac), ["Kubernetes", "Anna", "WaiWai"]);
        assert_eq!(written(&other, &on_phone), ["WaiWai", "Anna", "Kubernetes"]);

        let again = both.clone();
        both.join(&other, "mac");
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
        mac.join(&phone, "mac");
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
        phone.join(&mac, "phone");
        assert_eq!(written(&phone, &[word("Anna ", "Anya")]), ["Anya", "Jon"]);
    }

    #[test]
    fn a_clock_that_is_behind_does_not_lose_a_change() {
        let mut mac = Ledger::default();
        mac.observe(&[word("anna", "Anna")], Some(&[]), "mac", 9_000);
        let mut phone = Ledger::default();
        phone.join(&mac, "phone");
        phone.observe(&[word("anna", "Anya")], Some(&[]), "phone", 5);
        mac.join(&phone, "mac");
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
            mac.join(&phone, "mac");
            phone.join(&mac, "phone");
        }
        let together = mac.together();
        assert_eq!(together, phone.together());
        assert_eq!((together.total_words, together.total_takes), (150, 3));
        assert_eq!(together.numbers(20261222).days[26..], [120, 30]);

        // An old copy of the phone's numbers does not come back over the new one.
        let old = phone.clone();
        spoken.record_take(5, 2.0, 20261222);
        phone.count("phone", &spoken);
        mac.join(&phone, "mac");
        mac.join(&old, "mac");
        assert_eq!(mac.together().total_words, 155);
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
}
