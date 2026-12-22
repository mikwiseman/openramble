use std::collections::BTreeMap;

use ramble_history::stats::RambleStats;
use serde::{Deserialize, Serialize};

use crate::conversation::Pair;
use crate::ledger::{has_more, without, Ledger};

/// So long after Forget the other devices hear of it, in milliseconds. A person
/// who gives a device away forgets all others on it, one after another, and
/// would take them from each other otherwise. And a slip can be made good.
pub(crate) const TOLD_AFTER: u64 = 10 * 60 * 1_000;

/// Everything an app keeps for syncing, in one file of its own.
///
/// It holds the keys of the pairs, so only this person may read the file.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Book {
    /// Made up once, when the first device is added. Says nothing about the
    /// device or the person.
    pub me: String,
    pub pairs: Vec<Pair>,
    /// When each device was last heard, in milliseconds since 1970.
    pub met: BTreeMap<String, u64>,
    pub ledger: Ledger,
    /// The devices that were forgotten here, and when, until the others hear
    /// of it.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub forgotten: BTreeMap<String, u64>,
    /// The name this device counts under, once that is not `me` any more, and
    /// what it had counted by then.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub counter: String,
    #[serde(skip_serializing_if = "is_nothing")]
    pub counted: RambleStats,
}

fn is_nothing(stats: &RambleStats) -> bool {
    *stats == RambleStats::default()
}

impl Book {
    /// Keeps a new pair. The same device added again replaces the old key.
    pub fn keep(&mut self, pair: Pair) {
        self.forgotten.remove(&pair.device.id);
        self.pairs.retain(|known| known.device.id != pair.device.id);
        self.pairs.push(pair);
        self.trust(self.pairs.len() - 1);
    }

    /// The person compared the digits, knowing that this device had been taken
    /// out before.
    fn trust(&mut self, at: usize) {
        let pair = &mut self.pairs[at];
        let gone = self.ledger.gone.get(&pair.device.id);
        pair.known = gone.copied().unwrap_or_default();
    }

    /// Joins the first ledger of a device that was just added. It may say that
    /// the device had been taken out somewhere else before.
    pub(crate) fn join_new(&mut self, id: &str, ledger: &Ledger) {
        self.ledger.join(ledger);
        if let Some(at) = self.pairs.iter().position(|pair| pair.device.id == id) {
            self.trust(at);
        }
    }

    /// Forgets a device. The words it brought stay in the dictionary, and what
    /// was said on it stays counted: it was this person who said it.
    pub fn forget(&mut self, id: &str, now: u64) {
        let known = self.pairs.len();
        self.drop_pairs(|pair| pair.device.id == id);
        if self.pairs.len() < known && !self.pairs.is_empty() {
            self.forgotten.insert(id.to_string(), now);
        }
    }

    fn drop_pairs(&mut self, meant: impl Fn(&Pair) -> bool) {
        let met = &mut self.met;
        self.pairs.retain(|pair| {
            let goes = meant(pair);
            if goes {
                met.remove(&pair.device.id);
            }
            !goes
        });
        // With nobody left there is nobody to tell.
        if self.pairs.is_empty() {
            self.forgotten.clear();
        }
    }

    /// Lets the others hear which devices were forgotten here a while ago.
    /// Returns whether there is one.
    pub(crate) fn tell_forgotten(&mut self, now: u64) -> bool {
        let before = self.forgotten.len();
        let ledger = &mut self.ledger;
        self.forgotten.retain(|id, at| {
            let waits = now.abs_diff(*at) < TOLD_AFTER;
            if !waits {
                ledger.take_out(id, now);
            }
            waits
        });
        self.forgotten.len() < before
    }

    /// Forgets the devices that were taken out on another one, unless they were
    /// added again after that. Returns their ids.
    pub(crate) fn follow(&mut self) -> Vec<String> {
        let gone = &self.ledger.gone;
        let is_out = |pair: &Pair| gone.get(&pair.device.id).is_some_and(|at| *at > pair.known);
        let out = self.pairs.iter().filter(|pair| is_out(pair));
        let out: Vec<_> = out.map(|pair| pair.device.id.clone()).collect();
        self.drop_pairs(|pair| out.contains(&pair.device.id));
        out
    }

    /// Notes what this device has counted, `mine`. Returns whether there is
    /// anything new.
    ///
    /// When the others know more of its days than it does itself, it was put
    /// back to an older one, or there are two of it. The larger number of each
    /// day would then hide what is counted from now on, so it goes on under a
    /// `new` name.
    pub(crate) fn count(&mut self, mine: &RambleStats, new: impl FnOnce() -> String) -> bool {
        let own = without(mine, &self.counted);
        let known = self.ledger.numbers.get(self.counter());
        let is_older =
            known.is_some_and(|known| has_more(known, &own)) || has_more(&self.counted, mine);
        let name = self.counter().to_string();
        let changed = self.ledger.count(&name, &own);
        if is_older {
            self.counter = new();
            self.counted = mine.clone();
        }
        changed || is_older
    }

    fn counter(&self) -> &str {
        if self.counter.is_empty() {
            &self.me
        } else {
            &self.counter
        }
    }

    /// The numbers of all devices, where this one has counted `mine`.
    pub(crate) fn together(&self, mine: &RambleStats) -> RambleStats {
        let own = without(mine, &self.counted);
        self.ledger.together(self.counter(), &own)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Device;

    #[test]
    fn a_device_is_kept_once_and_can_be_forgotten() {
        let pair = |key| Pair {
            device: Device {
                id: "phone".into(),
                name: "Phone".into(),
                kind: "iphone".into(),
            },
            key: [key; 32],
            called: true,
            known: 0,
            writes: None,
        };
        let mut book = Book::default();
        book.keep(pair(1));
        book.keep(pair(2));
        assert_eq!(book.pairs, [pair(2)]);
        let read: Book = serde_json::from_str(&serde_json::to_string(&book).unwrap()).unwrap();
        assert_eq!(read, book);
        book.forget("phone", 1);
        assert!(book.pairs.is_empty());
    }
}
