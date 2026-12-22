//! One dictionary and one count of words on all devices of a person.
//!
//! Whom to look for, whom to call and what to share is decided by
//! [`ramble_sync::Circle`]. This carries it out: the network is
//! `adapters/nearby.rs`, the dictionary and the numbers are [`Dictation`]'s.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

use ramble_history::kept::{write_json, Kept};
use ramble_history::stats::Numbers;
use ramble_sync::{Book, Circle, Effect, Event, Fate, Here, View, Wish, Word};
use ramble_text::dictionary::DictionaryReplacement;

use crate::adapters::nearby::{Nearby, Order};
use crate::dictation::Dictation;
use crate::roadmap::{now_unix_ms, open_kept, today};

const FILE: &str = "devices.json";
/// A change waits this long for the next one, so a list that is being typed
/// is sent once.
const SETTLE: Duration = Duration::from_secs(3);

/// Whether a text may still be written: see [`Circle::may_type`].
pub type Wanted = Arc<dyn Fn() -> bool + Send + Sync>;

/// Where the words of another device are written.
pub trait Desk: Send + Sync {
    /// Pastes `text` where the person is now, as long as it is `wanted`, and says
    /// what became of it. The device is called `from`.
    fn write(&self, from: &str, text: String, wanted: Wanted) -> Fate;
    /// A device wants to write here for the first time, or does not any more.
    fn ask(&self, wish: Option<Wish>);
}

pub struct Devices {
    file: PathBuf,
    dictation: Arc<Dictation>,
    desk: Arc<dyn Desk>,
    circle: Mutex<Circle>,
    /// Not while the file is there and cannot be read. Until then nothing
    /// happens here, so that no empty list is written over it.
    is_read: AtomicBool,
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

fn new_id(kind: &str) -> String {
    let mut id = [0; 8];
    random(&mut id);
    format!("{kind}-{}", u64::from_be_bytes(id))
}

/// What was said, as two devices compare it.
fn plain(said: &str) -> String {
    said.trim().to_lowercase()
}

fn is_same(entry: &DictionaryReplacement, spoken: &str) -> bool {
    plain(&entry.spoken) == plain(spoken)
}

fn as_entry(word: &Word, known: Option<&DictionaryReplacement>) -> DictionaryReplacement {
    let id = known.map_or_else(|| new_id("shared"), |known| known.id.clone());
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

/// What was saved last, and whether it could be read.
fn circle_in(file: &std::path::Path) -> (Circle, bool) {
    let kind = if cfg!(windows) { "windows" } else { "linux" };
    let mut book: Kept<Book> = open_kept(file.to_path_buf(), "notice.devicesDamaged");
    let is_read = book.value().is_ok();
    let circle = Circle::new(book.get(), &computer_name(), kind);
    (circle.takes_texts(), is_read)
}

impl Devices {
    pub fn open(
        dictation: Arc<Dictation>,
        root: &std::path::Path,
        desk: Arc<dyn Desk>,
        changed: impl Fn() + Send + Sync + 'static,
    ) -> Arc<Self> {
        let file = root.join(FILE);
        let (circle, is_read) = circle_in(&file);
        Arc::new_cyclic(|this| Self {
            circle: Mutex::new(circle),
            is_read: AtomicBool::new(is_read),
            file,
            dictation,
            desk,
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

    /// Changes the dictionary as it is now, while nothing from another device
    /// is written in it: what that brought would be lost, and look like words
    /// taken out.
    pub fn edit(
        &self,
        change: impl FnOnce(&mut Vec<DictionaryReplacement>),
    ) -> std::io::Result<()> {
        if self.dictation.read_personal_terms().is_none() {
            // It cannot be read. The others may know what was in it.
            self.tell(Event::Changed);
        }
        let circle = hold(&self.circle);
        let mut entries = self.dictation.personal_terms();
        change(&mut entries);
        self.dictation.set_personal_entries(&entries)?;
        drop(circle);
        self.touched();
        Ok(())
    }

    /// Adds a word, or changes what is written for one that is there.
    pub fn add_word(&self, spoken: &str, written: &str) -> std::io::Result<()> {
        let (spoken, written) = (spoken.trim(), written.trim());
        if spoken.is_empty() || written.is_empty() {
            return Ok(());
        }
        self.edit(
            |entries| match entries.iter_mut().find(|one| is_same(one, spoken)) {
                Some(known) => known.written = written.to_string(),
                None => entries.push(DictionaryReplacement::new(
                    new_id("personal"),
                    spoken,
                    written,
                )),
            },
        )
    }

    pub fn remove_word(&self, spoken: &str) -> std::io::Result<()> {
        self.edit(|entries| entries.retain(|one| !is_same(one, spoken)))
    }

    /// Everything one event comes to is done before the next one is looked at.
    pub fn tell(&self, event: Event) {
        let mut circle = hold(&self.circle);
        if !self.is_read.load(Ordering::Relaxed) {
            let (saved, is_read) = circle_in(&self.file);
            if !is_read {
                return;
            }
            *circle = saved;
            self.is_read.store(true, Ordering::Relaxed);
            if event != Event::Start {
                drop(circle);
                self.tell(Event::Start);
                circle = hold(&self.circle);
            }
        }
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
                Effect::Cut { call } => self.order(call, Order::Cut),
                Effect::Save => {
                    if let Err(error) = write_json(&self.file, circle.book()) {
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
                        let (saved, is_read) = circle_in(&self.file);
                        *circle = saved;
                        self.is_read.store(is_read, Ordering::Relaxed);
                        shows = true;
                        break;
                    }
                }
                Effect::Type { call, name, text } => self.type_here(call, name, text),
                Effect::Show => shows = true,
                Effect::Again { seconds } => self.say_changed(Duration::from_secs(seconds)),
            }
        }
        drop(circle);
        if is_cut_off {
            self.tell(Event::NoNetwork);
        }
        if shows {
            self.desk.ask(self.view().wish);
            (self.changed)();
        }
    }

    /// A paste takes a moment, and what else happens on the network goes on.
    fn type_here(&self, call: i64, name: String, text: String) {
        let (this, desk) = (self.this.clone(), Arc::clone(&self.desk));
        let here = self.this.clone();
        let wanted = move || {
            let here = here.upgrade();
            here.is_some_and(|this| hold(&this.circle).may_type(call))
        };
        std::thread::spawn(move || {
            let fate = desk.write(&name, text, Arc::new(wanted));
            if let Some(this) = this.upgrade() {
                this.tell(Event::Typed { call, fate });
            }
        });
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
            .map(|entry| (plain(&entry.spoken), entry))
            .collect();
        let entries: Vec<_> = words
            .iter()
            .map(|word| as_entry(word, known.get(&plain(&word.spoken)).copied()))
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
    use crate::adapters::hotkey::Hotkey;
    use crate::adapters::inject::{InjectError, Target};
    use crate::adapters::nearby::wire::{between, crowd, sent_away, ON_AIR};
    use crate::dictation::tests::dictation_keeping_history_in;
    use crate::runner::Runner;
    use crate::take::{Block, TakeBlock};
    use ramble_sync::Trouble;
    use std::time::Instant;

    /// What was pasted into the program in front, on whichever computer.
    static PASTED: Mutex<Vec<String>> = Mutex::new(Vec::new());

    /// A paste that has begun and does not end.
    static HELD_UP: AtomicBool = AtomicBool::new(false);

    fn pastes(words: &str, _: Option<Target>) -> Result<(), InjectError> {
        if words.starts_with("Slowly") {
            HELD_UP.store(true, Ordering::SeqCst);
            until("the test goes on", || !HELD_UP.load(Ordering::SeqCst));
            return Err(InjectError::NoTarget);
        }
        if words.starts_with("No field") {
            return Err(InjectError::NoTarget);
        }
        hold(&PASTED).push(words.to_string());
        Ok(())
    }

    struct Computer {
        devices: Arc<Devices>,
        runner: Arc<Runner>,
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
            let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
            dictation.delivery.paste = pastes;
            let dictation = Arc::new(dictation);
            let block = TakeBlock::new(|_| {});
            let mut runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);
            Arc::get_mut(&mut runner).unwrap().is_free = || true;
            let desk = Arc::clone(&runner) as Arc<dyn Desk>;
            Self {
                devices: Devices::open(Arc::clone(&dictation), &root, desk, || {}),
                runner,
                dictation,
                root,
            }
        }

        fn writes(&self, words: &[(&str, &str)]) {
            let words = words
                .iter()
                .map(|(said, written)| DictionaryReplacement::new(new_id("own"), *said, *written));
            let words: Vec<_> = words.collect();
            self.dictation.set_personal_entries(&words).unwrap();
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
            self.finds_at(other, other.port());
        }

        /// Finds the other one where somebody else may answer for it.
        fn finds_at(&self, other: &Computer, port: u16) {
            let found = {
                let (here, there) = (hold(&self.devices.nearby), hold(&other.devices.nearby));
                here.as_ref().unwrap().find(there.as_ref().unwrap(), port)
            };
            self.devices.tell(found);
        }

        fn port(&self) -> u16 {
            hold(&self.devices.nearby).as_ref().unwrap().port()
        }

        /// Calls the other one now, and not once a change has settled.
        fn meets_at(&self, other: &Computer, port: u16) {
            self.finds_at(other, port);
            self.devices.tell(Event::Changed);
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

    /// The page was drawn before another device brought a word, and then a
    /// person adds one and takes one out.
    #[test]
    fn a_change_on_the_page_keeps_what_another_device_brought() {
        let desk = Computer::new("desk-page");
        desk.writes(&[("anna", "Anna"), ("vai vai", "WaiWai")]);
        let mut ends = desk.dictation.personal_terms();
        ends[0].inflects = false;
        desk.dictation.set_personal_entries(&ends).unwrap();
        desk.devices.add_word(" Li ", "Li").unwrap();
        desk.devices.remove_word("Vai Vai").unwrap();
        assert_eq!(desk.dictionary(), ["Anna", "Li"]);
        // A word that is there is written in another way, and stays one word.
        desk.devices.add_word("Anna", "Anya").unwrap();
        desk.devices.add_word("", "nothing").unwrap();
        let now = desk.dictation.personal_terms();
        assert_eq!((now.len(), &*now[0].written), (2, "Anya"));
        assert!(!now[0].inflects && now[0].id == ends[0].id);
    }

    /// A list that is locked for a moment is not an empty one.
    #[test]
    fn a_list_of_devices_that_cannot_be_read_is_not_written_over() {
        let desk = Computer::new("desk-closed");
        desk.devices.tell(Event::Start);
        desk.is_adding();
        desk.devices.tell(Event::Adding { adding: false });
        let file = desk.root.join(FILE);
        let whole = r#"{"name":"kept"}"#;
        let _ = std::fs::remove_file(&file);
        std::fs::create_dir(&file).unwrap();
        let runner = Arc::clone(&desk.runner);
        let devices = Devices::open(Arc::clone(&desk.dictation), &desk.root, runner, || {});
        devices.tell(Event::Adding { adding: true });
        assert!(hold(&devices.nearby).is_none(), "nothing is opened");
        std::fs::remove_dir(&file).unwrap();
        std::fs::write(&file, whole).unwrap();
        assert!(!devices.is_read.load(Ordering::Relaxed));
        devices.tell(Event::Adding { adding: true });
        assert!(devices.is_read.load(Ordering::Relaxed));
        assert!(hold(&devices.nearby).is_some());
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

    fn digits(one: &Computer) -> Option<String> {
        one.devices.view().asking.map(|asking| asking.digits)
    }

    fn added(desk: &Computer, lap: &Computer) {
        compare(desk, lap);
        desk.says(true);
        lap.says(true);
        until("both are added", || {
            [desk, lap]
                .iter()
                .all(|one| one.devices.view().devices.len() == 1)
                && desk.dictionary() == lap.dictionary()
        });
    }

    /// Sends `text` to the only other device, as a phone does.
    fn sends(from: &Computer, text: &str) {
        let id = from.devices.view().devices[0].device.id.clone();
        let text = text.to_string();
        from.devices.tell(Event::Write { id, text });
    }

    fn fate(of: &Computer) -> Option<Fate> {
        of.devices.view().sent.map(|sent| sent.fate)
    }

    /// Over real sockets, through the same paste as a dictation.
    #[test]
    fn words_said_to_one_computer_are_written_on_the_other_after_one_yes() {
        let (phone, desk) = (Computer::new("phone-says"), Computer::new("desk-writes"));
        added(&phone, &desk);
        phone.finds(&desk);
        let said = "Ich komme später — опоздаю 👩\u{200d}💻, “10 minutes”.";
        let pasted = || {
            let all = hold(&PASTED);
            all.iter().filter(|one| **one == said).count()
        };
        sends(&phone, said);
        until("the desk asks", || {
            matches!(desk.runner.block(), Block::Asking { .. })
        });
        until("the phone knows", || fate(&phone) == Some(Fate::Asks));
        assert_eq!(pasted(), 0, "nothing before the yes");
        let Block::Asking { id, .. } = desk.runner.block() else {
            panic!()
        };
        desk.devices.tell(Event::Allow {
            id: id.clone(),
            allow: true,
        });
        until("written", || fate(&phone) == Some(Fate::Written));
        assert_eq!(pasted(), 1, "exactly these words, and once");
        assert!(matches!(desk.runner.block(), Block::Wrote { .. }));

        // Nobody is asked again, a line break presses nothing, and words that
        // find no field wait.
        sends(&phone, &format!("{said}\n"));
        until("again", || pasted() == 2);
        until("told", || fate(&phone) == Some(Fate::Written));
        sends(&phone, "No field\r\nis open.");
        until("they wait", || fate(&phone) == Some(Fate::Waits));
        assert_eq!(desk.dictation.waiting().unwrap().words, "No field is open.");

        desk.devices.tell(Event::Allow { id, allow: false });
        sends(&phone, said);
        until("a no", || fate(&phone) == Some(Fate::Refused));
        assert_eq!(pasted(), 2);
        // What was said on the phone is in no file of the desk.
        for file in ["devices.json", "History/history.json"] {
            let text = std::fs::read_to_string(desk.root.join(file)).unwrap_or_default();
            assert!(!text.contains("No field") && !text.contains("minutes"));
        }
    }

    /// The phone leaves the room while the question is open.
    #[test]
    fn a_question_leaves_with_the_phone_and_nothing_is_written() {
        let (phone, desk) = (Computer::new("phone-left"), Computer::new("desk-asked"));
        added(&phone, &desk);
        phone.finds(&desk);
        sends(&phone, "Nobody waits for this.");
        until("the desk asks", || {
            matches!(desk.runner.block(), Block::Asking { .. })
        });
        phone.devices.tell(Event::Stop);
        until("the question is gone", || {
            desk.runner.block() == Block::Hidden
        });
        let id = desk.devices.view().devices[0].device.id.clone();
        desk.devices.tell(Event::Allow { id, allow: true });
        std::thread::sleep(Duration::from_millis(200));
        assert!(!hold(&PASTED).iter().any(|one| one.starts_with("Nobody")));
    }

    /// The person forgets the phone while its text is on the way to the cursor.
    #[test]
    fn forgetting_the_phone_calls_its_text_off() {
        let (phone, desk) = (Computer::new("phone-out"), Computer::new("desk-out"));
        added(&phone, &desk);
        phone.finds(&desk);
        let id = desk.devices.view().devices[0].device.id.clone();
        desk.devices.tell(Event::Allow {
            id: id.clone(),
            allow: true,
        });
        sends(&phone, "Slowly.");
        until("the paste begins", || HELD_UP.load(Ordering::SeqCst));
        desk.devices.tell(Event::Forget { id });
        HELD_UP.store(false, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(200));
        assert_eq!(desk.dictation.waiting(), None);
        assert_eq!(desk.runner.block(), Block::Hidden);
    }

    /// The best that somebody in between can do: be the lap for the desk, and
    /// the desk for the lap.
    #[test]
    fn somebody_in_the_middle_is_seen() {
        let [desk, lap] = ["desk-mid", "lap-mid"].map(Computer::new);
        let [as_desk, as_lap] = ["as-desk", "as-lap"].map(Computer::new);
        desk.writes(&[("anna", "Anna")]);
        lap.writes(&[("li", "Li")]);
        as_lap.writes(&[("evil", "Evil")]);
        let all = [&desk, &lap, &as_desk, &as_lap];
        all.iter().for_each(|one| one.is_adding());
        desk.finds_at(&lap, as_lap.port());
        as_desk.finds(&lap);
        for one in [&desk, &as_desk] {
            let id = one.devices.view().nearby[0].id.clone();
            one.devices.tell(Event::Add { id });
        }
        until("all show digits", || {
            all.iter().all(|one| digits(one).is_some())
        });
        assert_eq!(digits(&desk), digits(&as_lap));
        assert_eq!(digits(&lap), digits(&as_desk));
        assert_ne!(digits(&desk), digits(&lap), "and a person sees it");
        as_lap.says(true);
        as_desk.says(true);
        desk.says(false);
        lap.says(false);
        until("nobody is asked", || {
            all.iter().all(|one| digits(one).is_none())
        });
        assert_eq!(desk.dictionary(), ["Anna"]);
        assert_eq!(lap.dictionary(), ["Li"]);
        assert!(all.iter().all(|one| one.devices.view().devices.is_empty()));
    }

    /// Every frame of a meeting is changed once, and once the line ends there,
    /// as when a laptop is closed. Nothing that was not said is ever written,
    /// and the next meeting makes up for it.
    #[test]
    fn a_line_that_lies_or_breaks_loses_nothing() {
        let (desk, lap) = (Computer::new("desk-line"), Computer::new("lap-line"));
        added(&desk, &lap);
        let mut all = Vec::new();
        let mut heard = 0;
        for (at, breaks) in [(0, true), (1, true), (0, false), (1, false)] {
            for by_caller in [true, false] {
                let turn = all.len();
                let words = [format!("Desk{turn}"), format!("Lap{turn}")];
                desk.devices.add_word(&words[0], &words[0]).unwrap();
                lap.devices.add_word(&words[1], &words[1]).unwrap();
                all.extend(words);
                all.sort();
                let (tell, told) = std::sync::mpsc::channel();
                let port = between(desk.port(), move |is_caller, nth, mut frame| {
                    let is_it = (is_caller, nth) == (by_caller, at);
                    let _ = tell.send(is_it);
                    if is_it && breaks {
                        return None;
                    }
                    if is_it {
                        let middle = frame.len() / 2;
                        frame[middle] ^= 1;
                    }
                    Some(frame)
                });
                lap.meets_at(&desk, port);
                let wait = Duration::from_secs(5);
                while !told.recv_timeout(wait).expect("the frame comes by") {}
                heard += 1;
                // What arrived is something that was said.
                std::thread::sleep(Duration::from_millis(100));
                for one in [&desk, &lap] {
                    assert!(one.dictionary().iter().all(|word| all.contains(word)));
                }
                lap.meets_at(&desk, desk.port());
                until("the next meeting makes up for it", || {
                    desk.dictionary() == all && lap.dictionary() == all
                });
            }
        }
        assert_eq!(heard, 8);
    }

    #[test]
    fn two_people_who_press_connect_at_once_see_the_same_digits() {
        for _ in 0..5 {
            let (desk, lap) = (Computer::new("desk-both"), Computer::new("lap-both"));
            desk.is_adding();
            lap.is_adding();
            desk.finds(&lap);
            lap.finds(&desk);
            let both = [&desk, &lap];
            let start = std::sync::Barrier::new(2);
            std::thread::scope(|scope| {
                for one in both {
                    let id = one.devices.view().nearby[0].id.clone();
                    let start = &start;
                    scope.spawn(move || {
                        start.wait();
                        one.devices.tell(Event::Add { id });
                    });
                }
            });
            until("both show digits", || {
                both.iter().all(|one| digits(one).is_some())
            });
            assert_eq!(digits(&desk), digits(&lap));
            desk.says(true);
            lap.says(true);
            until("both are added", || {
                both.iter().all(|one| {
                    let view = one.devices.view();
                    view.devices.len() == 1 && view.problem.is_none()
                })
            });
        }
    }

    /// They hold the line and say nothing, or something else.
    #[test]
    fn strangers_who_crowd_the_door_do_not_keep_a_known_device_out() {
        let (desk, lap) = (Computer::new("desk-crowd"), Computer::new("lap-crowd"));
        added(&desk, &lap);
        let crowd = crowd(desk.port(), 40);
        lap.devices.add_word("anna", "Anna").unwrap();
        lap.finds(&desk);
        let start = Instant::now();
        while desk.dictionary() != ["Anna"] {
            let gone = sent_away(&crowd);
            let is_patient = start.elapsed() < Duration::from_secs(10);
            assert!(is_patient, "it stays outside, {gone} of 40 were sent away");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    /// How long a long dictionary takes. By hand:
    /// `cargo test --release -- --ignored --nocapture five_thousand`.
    #[test]
    #[ignore]
    fn five_thousand_words() {
        let (desk, lap) = (Computer::new("desk-long"), Computer::new("lap-long"));
        let words = |who: &str| -> Vec<_> {
            let word = |at| format!("{who} number {at}");
            (0..2_500)
                .map(|at| DictionaryReplacement::new(new_id("own"), word(at), word(at)))
                .collect()
        };
        for (one, who) in [(&desk, "desk"), (&lap, "lap")] {
            one.dictation.set_personal_entries(&words(who)).unwrap();
        }
        let patient = |what: &str, is_so: &dyn Fn() -> bool| {
            let start = Instant::now();
            while !is_so() {
                assert!(start.elapsed() < Duration::from_secs(120), "never: {what}");
                std::thread::sleep(Duration::from_millis(2));
            }
            println!("{what}: {} ms", start.elapsed().as_millis());
        };
        compare(&desk, &lap);
        desk.says(true);
        lap.says(true);
        let count = |one: &Computer| one.dictation.personal_terms().len();
        patient("joined", &|| count(&desk) == 5_000 && count(&lap) == 5_000);
        patient("saved", &|| {
            [&desk, &lap]
                .iter()
                .all(|one| one.devices.view().devices[0].met.is_some())
        });
        lap.finds(&desk);
        std::thread::sleep(Duration::from_secs(2));
        let start = Instant::now();
        lap.devices.add_word("anna", "Anna").unwrap();
        println!("written here: {} ms", start.elapsed().as_millis());
        lap.devices.tell(Event::Changed);
        patient("a change, there", &|| count(&desk) == 5_001);
        println!("from the change: {} ms", start.elapsed().as_millis());
        let file = std::fs::metadata(desk.root.join(FILE)).unwrap();
        println!("devices.json: {} KB", file.len() / 1024);
    }

    /// A phone for the real program, over the real network of this machine:
    /// `scripts/e2e-write-there.sh` starts it, answers the question with a
    /// click, and reads the text field.
    #[test]
    #[ignore]
    fn a_phone_for_the_real_program() {
        let root = PathBuf::from(std::env::var("RAMBLE_ROOT").unwrap());
        let say = |what: &str| println!("phone: {what}");
        let (phone, desk) = (Computer::new("phone-real"), Computer::new("desk-real"));
        added(&phone, &desk);
        // The real program is the computer that was added.
        desk.devices.tell(Event::Stop);
        phone.devices.tell(Event::Stop);
        std::fs::copy(desk.root.join(FILE), root.join(FILE)).unwrap();
        say("added");
        ON_AIR.store(true, Ordering::Relaxed);
        phone.devices.tell(Event::Start);
        let patient = |what: &str, is_so: &dyn Fn() -> bool| {
            let start = Instant::now();
            while !is_so() {
                assert!(start.elapsed() < Duration::from_secs(60), "never: {what}");
                std::thread::sleep(Duration::from_millis(20));
            }
            say(what);
        };
        patient("near", &|| phone.devices.view().devices[0].takes);
        sends(&phone, &std::env::var("RAMBLE_FIRST").unwrap());
        patient("asks", &|| fate(&phone) == Some(Fate::Asks));
        patient("written", &|| fate(&phone) == Some(Fate::Written));
        sends(&phone, &std::env::var("RAMBLE_SECOND").unwrap());
        patient("again", &|| fate(&phone) == Some(Fate::Written));
        patient("sees a lock", &|| root.join("locked").exists());
        sends(&phone, "Nobody is here.");
        patient("busy", &|| fate(&phone) == Some(Fate::Busy));
        ON_AIR.store(false, Ordering::Relaxed);
    }

    /// Needs a network that carries Bonjour, so it runs by hand:
    /// `cargo test -- --ignored find_each_other`.
    #[test]
    #[ignore]
    fn two_computers_find_each_other_over_bonjour() {
        ON_AIR.store(true, Ordering::Relaxed);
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
