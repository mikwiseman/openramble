use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::conversation::Pair;
use crate::ledger::Ledger;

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
}

impl Book {
    /// The id of this device, made of `random` the first time.
    pub fn me(&mut self, random: [u8; 16]) -> &str {
        if self.me.is_empty() {
            self.me = random.iter().map(|byte| format!("{byte:02x}")).collect();
        }
        &self.me
    }

    /// Keeps a new pair. The same device added again replaces the old key.
    pub fn keep(&mut self, pair: Pair) {
        self.pairs.retain(|known| known.device.id != pair.device.id);
        self.pairs.push(pair);
    }

    /// Forgets a device. The words it brought stay in the dictionary, and what
    /// was said on it stays counted: it was this person who said it.
    pub fn forget(&mut self, id: &str) {
        self.pairs.retain(|known| known.device.id != id);
        self.met.remove(id);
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
        };
        let mut book = Book::default();
        assert_eq!(book.me([0xab; 16]).len(), 32);
        let me = book.me.clone();
        assert_eq!(book.me([1; 16]), me);
        book.keep(pair(1));
        book.keep(pair(2));
        assert_eq!(book.pairs, [pair(2)]);
        let read: Book = serde_json::from_str(&serde_json::to_string(&book).unwrap()).unwrap();
        assert_eq!(read, book);
        book.forget("phone");
        assert!(book.pairs.is_empty());
    }
}
