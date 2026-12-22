//! One dictionary and one count of words on all devices of a person.
//!
//! Decides when to look for the others, what to tell the page about them, and
//! what happens to this device's dictionary when they meet. The rules of
//! joining are `ramble-sync`, the network is `adapters/nearby.rs`.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

use ramble_history::stats::{Numbers, RambleStats};
use ramble_sync::{Book, Conversation, Device, Ledger, Pair, Problem, Word};
use ramble_text::dictionary::DictionaryReplacement;
use serde::Serialize;

use crate::adapters::nearby::{self, Found, Listener, Nearby, Trouble};
use crate::dictation::Dictation;
use crate::roadmap::{now_unix_ms, read_json_or_default, today, write_private_json};

const FILE: &str = "devices.json";
/// Hints for more devices than this do not fit in what Bonjour carries.
const MOST_PAIRS: usize = 30;
/// A change waits this long for the next one, so a list that is being typed
/// is sent once.
const SETTLE: Duration = Duration::from_secs(3);

/// What the page shows.
#[derive(Debug, Clone, PartialEq, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevicesView {
    pub devices: Vec<KnownDevice>,
    pub adding: bool,
    pub nearby: Vec<NearbyDevice>,
    pub asking: Option<Asking>,
    /// The id of a sentence, when the last try came to nothing.
    pub problem: Option<&'static str>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct KnownDevice {
    pub id: String,
    pub name: String,
    pub kind: String,
    /// When it was last heard, in milliseconds since 1970.
    pub met: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct NearbyDevice {
    /// What to say to [`Devices::add`].
    pub id: String,
    pub name: String,
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Asking {
    pub name: String,
    pub digits: String,
    /// The person said yes here, and the other device has not said it yet.
    pub waits: bool,
}

#[derive(Default)]
struct Now {
    nearby: Option<Nearby>,
    found: HashMap<String, Found>,
    adding: bool,
    asking: Option<(Asking, Option<Sender<bool>>)>,
    problem: Option<&'static str>,
    /// Counts the changes, so that a change waits for the next one.
    changes: u64,
}

pub struct Devices {
    file: PathBuf,
    dictation: Arc<Dictation>,
    book: Mutex<Book>,
    now: Mutex<Now>,
    /// Tells the window that something here is different.
    changed: Box<dyn Fn() + Send + Sync>,
    this: Weak<Self>,
}

fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the system always has randomness");
    bytes
}

fn hold<T>(what: &Mutex<T>) -> MutexGuard<'_, T> {
    what.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn as_word(entry: &DictionaryReplacement) -> Word {
    Word {
        spoken: entry.spoken.clone(),
        written: entry.written.clone(),
        inflects: entry.inflects,
        no_acoustic_boost: entry.no_acoustic_boost,
        allows_phonetic_matching: entry.allows_phonetic_matching,
    }
}

fn as_entry(word: &Word, known: Option<&DictionaryReplacement>) -> DictionaryReplacement {
    let id = known.map_or_else(
        || format!("shared-{}", u64::from_be_bytes(random())),
        |known| known.id.clone(),
    );
    let mut entry = DictionaryReplacement::new(id, &word.spoken, &word.written);
    entry.inflects = word.inflects;
    entry.no_acoustic_boost = word.no_acoustic_boost;
    entry.allows_phonetic_matching = word.allows_phonetic_matching;
    entry
}

/// What other devices call this one.
fn computer_name() -> String {
    #[cfg(windows)]
    let name = std::env::var("COMPUTERNAME").ok();
    #[cfg(not(windows))]
    let name = std::fs::read_to_string("/proc/sys/kernel/hostname").ok();
    name.map(|name| name.trim().to_string())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| if cfg!(windows) { "Windows" } else { "Linux" }.to_string())
}

impl Devices {
    pub fn open(
        dictation: Arc<Dictation>,
        root: &std::path::Path,
        changed: impl Fn() + Send + Sync + 'static,
    ) -> Arc<Self> {
        let file = root.join(FILE);
        Arc::new_cyclic(|this| Self {
            book: Mutex::new(read_json_or_default(&file)),
            file,
            dictation,
            now: Mutex::default(),
            changed: Box::new(changed),
            this: this.clone(),
        })
    }

    /// Looks for the devices that were added before. Without any, nothing is
    /// opened.
    pub fn start(&self) {
        if !hold(&self.book).pairs.is_empty() {
            self.look();
        }
    }

    pub fn view(&self) -> DevicesView {
        let book = hold(&self.book);
        let now = hold(&self.now);
        let mut nearby: Vec<_> = now
            .found
            .values()
            .filter(|other| Pair::find(&book.pairs, &other.name, &other.hints).is_none())
            .filter_map(|other| {
                let (name, kind) = other.adding.clone()?;
                Some(NearbyDevice {
                    id: other.name.clone(),
                    name,
                    kind,
                })
            })
            .collect();
        nearby.sort_by(|one, two| (&one.name, &one.id).cmp(&(&two.name, &two.id)));
        DevicesView {
            devices: book
                .pairs
                .iter()
                .map(|pair| KnownDevice {
                    id: pair.device.id.clone(),
                    name: pair.device.name.clone(),
                    kind: pair.device.kind.clone(),
                    met: book.met.get(&pair.device.id).copied(),
                })
                .collect(),
            adding: now.adding,
            nearby: if now.adding { nearby } else { Vec::new() },
            asking: now.asking.as_ref().map(|(asking, _)| asking.clone()),
            problem: now.problem,
        }
    }

    /// The numbers of this device and all others together.
    pub fn numbers(&self) -> Numbers {
        let book = hold(&self.book);
        let mine = self.dictation.roadmap().stats();
        let others = book.ledger.numbers.iter();
        let others = others.filter_map(|(id, stats)| (*id != book.me).then_some(stats));
        RambleStats::together(others.chain([&mine])).numbers(today())
    }

    /// The person is adding a device, or has finished.
    pub fn set_adding(&self, adding: bool) {
        {
            let mut now = hold(&self.now);
            now.adding = adding;
            now.problem = None;
        }
        if adding {
            self.look();
        } else if hold(&self.book).pairs.is_empty() {
            let nearby = hold(&self.now).nearby.take();
            hold(&self.now).found.clear();
            drop(nearby);
        } else {
            self.announce();
        }
        (self.changed)();
    }

    /// Calls a device of [`DevicesView::nearby`] to add it.
    pub fn add(&self, id: &str) {
        let Some(other) = hold(&self.now).found.get(id).cloned() else {
            return;
        };
        hold(&self.now).problem = None;
        let conversation = Conversation::pair(self.me(), self.fresh_ledger(), random());
        self.call(other, conversation);
    }

    /// The person compared the digits.
    pub fn answer(&self, same: bool) {
        if let Some((asking, answer)) = &mut hold(&self.now).asking {
            if let Some(answer) = answer.take() {
                asking.waits = same;
                let _ = answer.send(same);
            }
        }
        (self.changed)();
    }

    pub fn forget(&self, id: &str) {
        {
            let mut book = hold(&self.book);
            book.forget(id);
            self.save(&book);
        }
        if hold(&self.book).pairs.is_empty() && !hold(&self.now).adding {
            self.set_adding(false);
        } else {
            self.announce();
            (self.changed)();
        }
    }

    /// Something here is different: the dictionary, or one more dictation is
    /// counted. The others hear about it once it has settled.
    pub fn touched(&self) {
        if hold(&self.book).pairs.is_empty() {
            return;
        }
        let change = {
            let mut now = hold(&self.now);
            now.changes += 1;
            now.changes
        };
        let Some(this) = self.this.upgrade() else {
            return;
        };
        std::thread::spawn(move || {
            std::thread::sleep(SETTLE);
            let now = hold(&this.now);
            if now.changes == change {
                let found: Vec<_> = now.found.values().cloned().collect();
                drop(now);
                for other in found {
                    this.greet(other);
                }
            }
        });
    }

    fn me(&self) -> Device {
        let mut book = hold(&self.book);
        let is_new = book.me.is_empty();
        let id = book.me(random()).to_string();
        if is_new {
            self.save(&book);
        }
        Device {
            id,
            name: computer_name(),
            kind: if cfg!(windows) { "windows" } else { "linux" }.to_string(),
        }
    }

    /// The ledger with what changed on this device a moment ago.
    fn fresh_ledger(&self) -> Ledger {
        let me = self.me().id;
        let mut book = hold(&self.book);
        self.note(&mut book, &me);
        book.ledger.clone()
    }

    fn note(&self, book: &mut Book, me: &str) {
        let words: Vec<_> = self
            .dictation
            .personal_terms()
            .iter()
            .map(as_word)
            .collect();
        book.ledger
            .observe(&words, None, me, now_unix_ms().max(0) as u64);
        book.ledger.count(me, &self.dictation.roadmap().stats());
    }

    fn save(&self, book: &Book) {
        if let Err(error) = write_private_json(&self.file, book) {
            eprintln!("The list of devices could not be saved: {error}");
        }
    }

    fn look(&self) {
        let is_open = hold(&self.now).nearby.is_some();
        if !is_open {
            let Some(this) = self.this.upgrade() else {
                return;
            };
            let name: String = random::<6>()
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect();
            match Nearby::open(name, this) {
                Ok(nearby) => hold(&self.now).nearby = Some(nearby),
                Err(_) => {
                    hold(&self.now).problem = Some("devices.noNetwork");
                    return;
                }
            }
        }
        self.announce();
    }

    fn announce(&self) {
        let me = self.me();
        let pairs = hold(&self.book).pairs.clone();
        let now = hold(&self.now);
        if let Some(nearby) = &now.nearby {
            let hints = Pair::hints(&pairs[..pairs.len().min(MOST_PAIRS)], nearby.name());
            let _ = nearby.announce(&hints, now.adding.then_some(&me));
        }
    }

    /// Meets a device that is known. Others are left alone.
    fn greet(&self, other: Found) {
        let pairs = hold(&self.book).pairs.clone();
        let Some(pair) = Pair::find(&pairs, &other.name, &other.hints) else {
            return;
        };
        let conversation =
            Conversation::greet(self.me(), pair.clone(), self.fresh_ledger(), random());
        self.call(other, conversation);
    }

    fn call(&self, other: Found, conversation: (Conversation, Vec<ramble_sync::Effect>)) {
        if let Some(this) = self.this.upgrade() {
            std::thread::spawn(move || nearby::call(&other, conversation, &*this));
        }
    }
}

impl Listener for Devices {
    fn found(&self, other: Found) {
        let known = hold(&self.now)
            .found
            .insert(other.name.clone(), other.clone());
        if known.is_none_or(|known| known.hints != other.hints) {
            self.greet(other);
        }
        (self.changed)();
    }

    fn gone(&self, name: &str) {
        hold(&self.now).found.remove(name);
        (self.changed)();
    }

    fn called(&self) -> Conversation {
        let ledger = self.fresh_ledger();
        let pairs = hold(&self.book).pairs.clone();
        let adding = hold(&self.now).adding;
        Conversation::listen(self.me(), pairs, adding, ledger, random())
    }

    fn compare(&self, digits: String, device: Device, answer: Sender<bool>) {
        let name = device.name;
        let asking = Asking {
            name,
            digits,
            waits: false,
        };
        hold(&self.now).asking = Some((asking, Some(answer)));
        (self.changed)();
    }

    fn keep(&self, pair: Pair) {
        {
            let mut book = hold(&self.book);
            book.keep(pair);
            self.save(&book);
        }
        hold(&self.now).adding = false;
        self.announce();
    }

    fn join(&self, from: &str, ledger: Ledger) {
        let me = self.me().id;
        let mut book = hold(&self.book);
        // What changed here while the two talked is noted before it is joined.
        self.note(&mut book, &me);
        let before = book.ledger.clone();
        book.ledger.join(&ledger, &me);
        book.met
            .insert(from.to_string(), now_unix_ms().max(0) as u64);
        let is_new = book.ledger != before;
        let here = self.dictation.personal_terms();
        let joined = book.ledger.words(&here, as_word, as_entry);
        if joined != here {
            if let Err(error) = self.dictation.set_personal_entries(&joined) {
                eprintln!("The dictionary could not be saved: {error}");
                return;
            }
        }
        self.save(&book);
        // What one device brought, the others hear from this one.
        let passes_on = is_new && book.pairs.len() > 1;
        drop(book);
        if passes_on {
            self.touched();
        }
    }

    fn over(&self, asked: bool, end: Result<(), Trouble>) {
        {
            let mut now = hold(&self.now);
            // Only a person who is adding a device waits for an answer.
            let waits = asked || now.adding;
            if asked {
                now.asking = None;
            }
            now.problem = match end {
                Err(trouble) if waits => match trouble {
                    // A device that was forgotten here calls again.
                    Trouble::Said(Problem::Stranger) => None,
                    Trouble::Said(Problem::Refused) => Some("devices.differed"),
                    Trouble::Said(Problem::NeedsUpdate) => Some("devices.needsUpdate"),
                    Trouble::Said(Problem::Damaged) | Trouble::Lost => Some("devices.lost"),
                },
                _ => None,
            };
        }
        (self.changed)();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dictation::tests::dictation_keeping_history_in;
    use std::time::Instant;

    struct Computer {
        devices: Arc<Devices>,
        dictation: Arc<Dictation>,
        root: PathBuf,
    }

    impl Drop for Computer {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.root);
        }
    }

    impl Computer {
        fn new(name: &str) -> Self {
            let root = std::env::temp_dir()
                .join(format!("openramble-devices-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&root);
            std::fs::create_dir_all(&root).unwrap();
            let dictation = Arc::new(dictation_keeping_history_in(root.join("History"), &root));
            Self {
                devices: Devices::open(Arc::clone(&dictation), &root, || {}),
                dictation,
                root,
            }
        }

        fn writes(&self, words: &[(&str, &str)]) {
            let words = words
                .iter()
                .map(|(said, written)| (said.to_string(), written.to_string()));
            self.dictation.set_personal_terms(words.collect()).unwrap();
        }

        fn dictionary(&self) -> Vec<String> {
            let mut words: Vec<_> = self
                .dictation
                .personal_terms()
                .into_iter()
                .map(|word| word.written)
                .collect();
            words.sort();
            words
        }

        /// As the other one sees it, without waiting for Bonjour.
        fn seen(&self) -> Found {
            let pairs = hold(&self.devices.book).pairs.clone();
            let now = hold(&self.devices.now);
            let nearby = now.nearby.as_ref().unwrap();
            let hints = Pair::hints(&pairs, nearby.name());
            nearby.found_here(
                hints,
                now.adding.then(|| ("A computer".into(), "linux".into())),
            )
        }
    }

    fn until(what: &str, is_so: impl Fn() -> bool) {
        let start = Instant::now();
        while !is_so() {
            assert!(start.elapsed() < Duration::from_secs(10), "never: {what}");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn two_computers_are_added_with_six_digits_and_then_meet_by_themselves() {
        let (desk, lap) = (Computer::new("desk"), Computer::new("lap"));
        desk.writes(&[("kuber neties", "Kubernetes"), ("anna", "Anna")]);
        lap.writes(&[("vai vai", "WaiWai")]);
        desk.dictation.roadmap().count(100, 60.0).unwrap();
        lap.dictation.roadmap().count(20, 10.0).unwrap();
        assert!(
            hold(&desk.devices.now).nearby.is_none(),
            "nothing is open before a device is added"
        );

        desk.devices.set_adding(true);
        lap.devices.set_adding(true);
        let seen = lap.seen();
        desk.devices.found(seen.clone());
        let listed = desk.devices.view().nearby;
        assert!(listed.iter().any(|one| one.id == seen.name), "{listed:?}");

        desk.devices.add(&seen.name);
        until("both show digits", || {
            desk.devices.view().asking.is_some() && lap.devices.view().asking.is_some()
        });
        let digits = |computer: &Computer| computer.devices.view().asking.unwrap().digits;
        assert_eq!(digits(&desk), digits(&lap));
        assert_eq!(
            desk.dictionary().len(),
            2,
            "nothing is shared before both agree"
        );
        lap.devices.answer(true);
        desk.devices.answer(true);

        let all = ["Anna", "Kubernetes", "WaiWai"];
        until("one dictionary", || {
            desk.dictionary() == all && lap.dictionary() == all
        });
        until("nobody waits", || {
            [&desk, &lap].iter().all(|one| {
                let view = one.devices.view();
                view.asking.is_none() && !view.adding && view.problem.is_none()
            })
        });
        assert_eq!(desk.devices.numbers().words, 120);
        assert_eq!(lap.devices.numbers().words, 120);
        assert_eq!(
            desk.dictation.roadmap().numbers().words,
            100,
            "each counts its own"
        );
        assert!(desk.devices.view().devices[0].met.is_some());

        // The next time nobody is asked. A word removed there is removed here.
        lap.writes(&[("vai vai", "WaiWai"), ("anna", "Anya")]);
        lap.devices.found(desk.seen());
        until("the change arrives", || {
            desk.dictionary() == ["Anya", "WaiWai"]
        });
        assert!(desk.devices.view().asking.is_none());

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(desk.root.join(FILE))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o600, "the keys are for this person only");
        }

        // A forgotten device is not answered, and its words stay.
        let id = desk.devices.view().devices[0].id.clone();
        desk.devices.forget(&id);
        assert!(
            hold(&desk.devices.now).nearby.is_none(),
            "the door is closed again"
        );
        assert_eq!(desk.dictionary(), ["Anya", "WaiWai"]);
        assert_eq!(desk.devices.numbers().words, 120);
    }

    #[test]
    fn digits_that_differ_share_nothing_and_say_so() {
        let (desk, lap) = (Computer::new("desk-no"), Computer::new("lap-no"));
        desk.writes(&[("anna", "Anna")]);
        desk.devices.set_adding(true);
        lap.devices.set_adding(true);
        let seen = lap.seen();
        desk.devices.found(seen.clone());
        desk.devices.add(&seen.name);
        until("both show digits", || {
            desk.devices.view().asking.is_some() && lap.devices.view().asking.is_some()
        });
        lap.devices.answer(false);
        until("the desk says why", || {
            desk.devices.view().problem == Some("devices.differed")
        });
        assert!(desk.devices.view().asking.is_none());
        assert!(desk.devices.view().devices.is_empty() && lap.devices.view().devices.is_empty());
        assert!(lap.dictionary().is_empty());
    }

    /// Needs a network that carries Bonjour, so it runs by hand:
    /// `cargo test -- --ignored finds`.
    #[test]
    #[ignore]
    fn two_computers_find_each_other_over_bonjour() {
        let (desk, lap) = (Computer::new("desk-air"), Computer::new("lap-air"));
        desk.writes(&[("anna", "Anna")]);
        desk.devices.set_adding(true);
        lap.devices.set_adding(true);
        until("each lists the other", || {
            !desk.devices.view().nearby.is_empty() && !lap.devices.view().nearby.is_empty()
        });
        let near = desk.devices.view().nearby[0].id.clone();
        desk.devices.add(&near);
        until("both show digits", || {
            desk.devices.view().asking.is_some() && lap.devices.view().asking.is_some()
        });
        desk.devices.answer(true);
        lap.devices.answer(true);
        until("one dictionary", || lap.dictionary() == ["Anna"]);
        // A change travels by itself.
        lap.writes(&[("anna", "Anna"), ("vai vai", "WaiWai")]);
        lap.devices.touched();
        until("the change arrives", || {
            desk.dictionary() == ["Anna", "WaiWai"]
        });
    }
}
