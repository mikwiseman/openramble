//! One dictionary and one count of words on all devices of a person.
//!
//! Whom to look for, whom to call and what to share is decided by
//! [`ramble_sync::Circle`]. This carries it out: the network is
//! `adapters/nearby.rs`, the dictionary and the numbers are [`Dictation`]'s.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

use ramble_history::stats::Numbers;
use ramble_sync::{Circle, Effect, Event, Here, View, Word};
use ramble_text::dictionary::DictionaryReplacement;

use crate::adapters::nearby::{Nearby, Order};
use crate::dictation::Dictation;
use crate::roadmap::{now_unix_ms, read_json_or_default, today, write_private_json};

const FILE: &str = "devices.json";
/// A change waits this long for the next one, so a list that is being typed
/// is sent once.
const SETTLE: Duration = Duration::from_secs(3);

pub struct Devices {
    file: PathBuf,
    dictation: Arc<Dictation>,
    circle: Mutex<Circle>,
    nearby: Mutex<Option<Nearby>>,
    /// Counts the changes, so that a change waits for the next one.
    changes: AtomicU64,
    /// Tells the window that something here is different.
    changed: Box<dyn Fn() + Send + Sync>,
    this: Weak<Self>,
}

fn random(bytes: &mut [u8]) {
    getrandom::fill(bytes).expect("the system always has randomness");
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
        || {
            let mut id = [0; 8];
            random(&mut id);
            format!("shared-{}", u64::from_be_bytes(id))
        },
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

fn circle_in(file: &std::path::Path) -> Circle {
    let kind = if cfg!(windows) { "windows" } else { "linux" };
    Circle::new(read_json_or_default(file), &computer_name(), kind)
}

impl Devices {
    pub fn open(
        dictation: Arc<Dictation>,
        root: &std::path::Path,
        changed: impl Fn() + Send + Sync + 'static,
    ) -> Arc<Self> {
        let file = root.join(FILE);
        Arc::new_cyclic(|this| Self {
            circle: Mutex::new(circle_in(&file)),
            file,
            dictation,
            nearby: Mutex::default(),
            changes: AtomicU64::default(),
            changed: Box::new(changed),
            this: this.clone(),
        })
    }

    pub fn view(&self) -> View {
        hold(&self.circle).view()
    }

    /// The numbers of this device and all others together.
    pub fn numbers(&self) -> Numbers {
        let mine = self.dictation.roadmap().stats();
        hold(&self.circle).numbers(&mine).numbers(today())
    }

    /// Something here is different: the dictionary, or one more dictation is
    /// counted. The others hear about it once it has settled.
    pub fn touched(&self) {
        self.changes.fetch_add(1, Ordering::Relaxed);
        if !self.view().devices.is_empty() {
            self.say_changed(SETTLE);
        }
    }

    /// Says after `wait` that something changed, if nothing else has by then.
    fn say_changed(&self, wait: Duration) {
        let change = self.changes.load(Ordering::Relaxed);
        let this = self.this.clone();
        std::thread::spawn(move || {
            std::thread::sleep(wait);
            if let Some(this) = this.upgrade() {
                if this.changes.load(Ordering::Relaxed) == change {
                    this.tell(Event::Changed);
                }
            }
        });
    }

    /// Changes the dictionary while nothing from another device is written in
    /// it: what that brought would be lost, and look like words taken out.
    pub fn edit<T>(&self, change: impl FnOnce() -> T) -> T {
        let _circle = hold(&self.circle);
        change()
    }

    /// Everything one event comes to is done before the next one is looked at.
    pub fn tell(&self, event: Event) {
        let mut circle = hold(&self.circle);
        let effects = circle.on(event, &self.here(), &mut random);
        let (mut shows, mut is_cut_off) = (false, false);
        for effect in effects {
            match effect {
                Effect::Open { name } => match self.open_network(name) {
                    Ok(nearby) => *hold(&self.nearby) = Some(nearby),
                    Err(_) => is_cut_off = true,
                },
                Effect::Close => drop(hold(&self.nearby).take()),
                Effect::Announce { text } => {
                    if let Some(nearby) = &*hold(&self.nearby) {
                        let _ = nearby.announce(&text);
                    }
                }
                Effect::Call { call, name } => {
                    if let Some(nearby) = &*hold(&self.nearby) {
                        nearby.call(call, &name);
                    }
                }
                Effect::Send { call, frame } => self.order(call, Order::Send(frame)),
                Effect::Wait {
                    call,
                    seconds,
                    longest,
                } => {
                    self.order(call, Order::Wait(Duration::from_secs(seconds)));
                    if let Some(nearby) = &*hold(&self.nearby) {
                        nearby.allow(call, longest);
                    }
                }
                Effect::Hang { call } => self.order(call, Order::Hang),
                Effect::Save => {
                    if let Err(error) = write_private_json(&self.file, circle.book()) {
                        eprintln!("The list of devices could not be saved: {error}");
                    }
                }
                Effect::Write { words, .. } => {
                    if let Err(error) = self.write(&words) {
                        // Words that could not be written would look like words
                        // that were taken out. So this device goes back to what
                        // was saved last, and is quiet until the next start.
                        eprintln!("The dictionary could not be saved: {error}");
                        drop(hold(&self.nearby).take());
                        *circle = circle_in(&self.file);
                        shows = true;
                        break;
                    }
                }
                Effect::Show => shows = true,
                Effect::Again { seconds } => self.say_changed(Duration::from_secs(seconds)),
            }
        }
        drop(circle);
        if is_cut_off {
            self.tell(Event::NoNetwork);
        }
        if shows {
            (self.changed)();
        }
    }

    fn open_network(&self, name: String) -> Result<Nearby, String> {
        let this = self.this.clone();
        let listener = move |event| {
            if let Some(this) = this.upgrade() {
                this.tell(event);
            }
        };
        Nearby::open(name, Arc::new(listener))
    }

    fn here(&self) -> Here {
        let words = self.dictation.read_personal_terms();
        Here {
            words: words.map(|all| all.iter().map(as_word).collect()),
            snippets: None,
            numbers: self.dictation.roadmap().stats(),
            now: now_unix_ms().max(0) as u64,
        }
    }

    /// Puts what was joined into this device's dictionary. A word that was
    /// here keeps its place and its id.
    fn write(&self, words: &[Word]) -> Result<(), String> {
        let here = self.dictation.personal_terms();
        let known: HashMap<_, _> = here
            .iter()
            .map(|entry| (entry.spoken.trim().to_lowercase(), entry))
            .collect();
        let entries: Vec<_> = words
            .iter()
            .map(|word| as_entry(word, known.get(&word.spoken.trim().to_lowercase()).copied()))
            .collect();
        self.dictation
            .set_personal_entries(&entries)
            .map_err(|error| error.to_string())
    }

    fn order(&self, call: i64, order: Order) {
        if let Some(nearby) = &*hold(&self.nearby) {
            nearby.order(call, order);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dictation::tests::dictation_keeping_history_in;
    use ramble_sync::Trouble;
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

        fn finds(&self, other: &Computer) {
            let found = {
                let (here, there) = (hold(&self.devices.nearby), hold(&other.devices.nearby));
                here.as_ref().unwrap().find(there.as_ref().unwrap())
            };
            self.devices.tell(found);
        }

        fn is_open(&self) -> bool {
            hold(&self.devices.nearby).is_some()
        }

        fn is_adding(&self) {
            self.devices.tell(Event::Adding { adding: true });
        }

        fn says(&self, same: bool) {
            self.devices.tell(Event::Compared { same });
        }
    }

    fn until(what: &str, is_so: impl Fn() -> bool) {
        let start = Instant::now();
        while !is_so() {
            assert!(start.elapsed() < Duration::from_secs(10), "never: {what}");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    /// Both add a device, and the first one calls until both see digits.
    fn compare(desk: &Computer, lap: &Computer) {
        desk.is_adding();
        lap.is_adding();
        desk.finds(lap);
        let id = desk.devices.view().nearby[0].id.clone();
        desk.devices.tell(Event::Add { id });
        let digits = |one: &Computer| one.devices.view().asking.map(|asking| asking.digits);
        until("both show digits", || {
            digits(desk).is_some() && digits(lap).is_some()
        });
        assert_eq!(digits(desk), digits(lap));
    }

    #[test]
    fn two_computers_are_added_with_six_digits_and_then_meet_by_themselves() {
        let (desk, lap) = (Computer::new("desk"), Computer::new("lap"));
        desk.writes(&[("kuber neties", "Kubernetes"), ("anna", "Anna")]);
        lap.writes(&[("vai vai", "WaiWai")]);
        let kept = desk.dictation.personal_terms();
        desk.dictation.roadmap().count(100, 60.0).unwrap();
        lap.dictation.roadmap().count(20, 10.0).unwrap();
        desk.devices.tell(Event::Start);
        assert!(!desk.is_open(), "nothing is open before a device is added");

        compare(&desk, &lap);
        assert_eq!(
            desk.dictionary().len(),
            2,
            "nothing is shared before both agree"
        );
        lap.says(true);
        desk.says(true);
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
        assert_eq!(
            desk.dictation.personal_terms()[..2],
            kept[..],
            "with their ids"
        );
        assert_eq!(desk.devices.numbers().words, 120);
        assert_eq!(lap.devices.numbers().words, 120);
        let own = desk.dictation.roadmap().numbers().words;
        assert_eq!(own, 100, "each counts its own");
        assert!(desk.devices.view().devices[0].met.is_some());

        // The next time nobody is asked. A word removed there is removed here.
        lap.writes(&[("vai vai", "WaiWai"), ("anna", "Anya")]);
        lap.finds(&desk);
        until("the change arrives", || {
            desk.dictionary() == ["Anya", "WaiWai"]
        });
        // A file that broke comes back, and takes no words from the other one.
        std::fs::write(lap.root.join("dictionary.json"), "[{").unwrap();
        lap.devices.tell(Event::Changed);
        assert_eq!(lap.dictionary(), ["Anya", "WaiWai"]);
        assert!(desk.devices.view().asking.is_none());

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let file = std::fs::metadata(desk.root.join(FILE)).unwrap();
            let mode = file.permissions().mode();
            assert_eq!(mode & 0o777, 0o600, "the keys are for this person only");
        }

        // A forgotten device closes the door, and its words stay.
        let id = desk.devices.view().devices[0].device.id.clone();
        desk.devices.tell(Event::Forget { id });
        assert!(!desk.is_open(), "the door is closed again");
        assert_eq!(desk.dictionary(), ["Anya", "WaiWai"]);
        assert_eq!(desk.devices.numbers().words, 120);
    }

    #[test]
    fn digits_that_differ_share_nothing_and_both_say_so() {
        let (desk, lap) = (Computer::new("desk-no"), Computer::new("lap-no"));
        desk.writes(&[("anna", "Anna")]);
        compare(&desk, &lap);
        lap.says(false);
        until("both say why", || {
            [&desk, &lap].iter().all(|one| {
                let view = one.devices.view();
                view.problem == Some(Trouble::Differed) && view.asking.is_none()
            })
        });
        assert!(lap.dictionary().is_empty() && lap.devices.view().devices.is_empty());
    }

    #[test]
    fn a_dictionary_that_cannot_be_written_takes_no_words_from_the_others() {
        let (desk, lap) = (Computer::new("desk-full"), Computer::new("lap-full"));
        desk.writes(&[("anna", "Anna")]);
        compare(&desk, &lap);
        // A folder stands where the dictionary should be written.
        std::fs::create_dir_all(lap.root.join("dictionary.json")).unwrap();
        lap.says(true);
        desk.says(true);
        until("the lap gives up", || !lap.is_open());
        lap.devices.tell(Event::Changed);
        std::thread::sleep(Duration::from_millis(200));
        assert_eq!(desk.dictionary(), ["Anna"]);
    }

    /// Needs a network that carries Bonjour, so it runs by hand:
    /// `cargo test -- --ignored find_each_other`.
    #[test]
    #[ignore]
    fn two_computers_find_each_other_over_bonjour() {
        let (desk, lap) = (Computer::new("desk-air"), Computer::new("lap-air"));
        desk.writes(&[("anna", "Anna")]);
        desk.is_adding();
        lap.is_adding();
        let sees = |one: &Computer| one.devices.view().nearby.first().cloned();
        until("each lists the other", || {
            sees(&desk).is_some() && sees(&lap).is_some()
        });
        let id = sees(&desk).unwrap().id;
        desk.devices.tell(Event::Add { id });
        until("both show digits", || {
            [&desk, &lap]
                .iter()
                .all(|one| one.devices.view().asking.is_some())
        });
        desk.says(true);
        lap.says(true);
        until("one dictionary", || lap.dictionary() == ["Anna"]);
        // A change travels by itself.
        lap.writes(&[("anna", "Anna"), ("vai vai", "WaiWai")]);
        lap.devices.touched();
        until("the change arrives", || {
            desk.dictionary() == ["Anna", "WaiWai"]
        });
    }
}
