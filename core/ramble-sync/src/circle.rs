//! The devices of one person: whom to look for, whom to call, what to show.
//!
//! [`Circle`] is the whole service in the shape of a machine. The app tells it
//! what happened ([`Event`]) and carries out what it returns ([`Effect`]), in
//! order. It opens nothing itself, so all of it is tested without a network,
//! and the app's own part is only sockets, Bonjour and a page.

use std::collections::BTreeMap;

use ramble_history::stats::RambleStats;
use serde::{Deserialize, Serialize};

use crate::book::Book;
use crate::channel::Problem;
use crate::conversation::{self, Conversation, Device, Pair};
use crate::ledger::{Snippet, Word};

/// Codes for more devices than this do not fit in what Bonjour carries.
const MOST_PAIRS: usize = 30;
/// How long a device may take to answer.
const ANSWER_WITHIN: u64 = 10;
/// Two screens are compared by a person.
const COMPARE_WITHIN: u64 = 180;

/// What happened. A call is one connection. The app numbers those it receives
/// from 1 up, the circle numbers those it makes from -1 down.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "camelCase")]
pub enum Event {
    /// The app is running.
    Start,
    /// The app is about to stop. A phone says so when the app leaves the screen.
    Stop,
    /// The person starts adding a device, or stops.
    Adding {
        adding: bool,
    },
    /// The person chose a device of [`View::nearby`].
    Add {
        id: String,
    },
    /// The person compared the digits.
    Compared {
        same: bool,
    },
    /// The person takes a device out.
    Forget {
        id: String,
    },
    /// Something else is written in the dictionary, or one more dictation is
    /// counted. The app waits a few seconds for the next change before it says so.
    Changed,
    /// The local network could not be opened.
    NoNetwork,
    /// Bonjour found `name`, or something new about it.
    Found {
        name: String,
        text: BTreeMap<String, String>,
    },
    Gone {
        name: String,
    },
    Called {
        call: i64,
    },
    Heard {
        call: i64,
        #[serde(with = "frame")]
        frame: Vec<u8>,
    },
    /// The connection could not be made, broke, or was silent for too long.
    Closed {
        call: i64,
    },
}

/// What the app does next.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "camelCase")]
pub enum Effect {
    /// Listen on a port of the local network, and look for the service.
    Open { name: String },
    /// Close both, and every call.
    Close,
    /// Say `text` with the service, under the name it was opened with.
    Announce { text: BTreeMap<String, String> },
    /// Connect to the device found as `name`.
    Call { call: i64, name: String },
    Send {
        call: i64,
        #[serde(with = "frame")]
        frame: Vec<u8>,
    },
    /// The next frame of this call may take so many seconds.
    Wait { call: i64, seconds: u64 },
    /// Close the call once everything is sent.
    Hang { call: i64 },
    /// Write [`Circle::book`] down.
    Save,
    /// These are the words and snippets of this device now.
    Write {
        words: Vec<Word>,
        snippets: Option<Vec<Snippet>>,
    },
    /// [`Circle::view`] is different.
    Show,
}

/// What this device has at the moment. The app reads it for every event, after
/// it has carried out everything the one before came to: a word that was joined
/// and is not in here yet would look like one that the person took out.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct Here {
    /// Nothing when the dictionary could not be read. It is then written again
    /// from what the devices know together: an empty one would look like a
    /// person who took every word out.
    pub words: Option<Vec<Word>>,
    /// Nothing for an app that has no snippets.
    #[serde(default)]
    pub snippets: Option<Vec<Snippet>>,
    pub numbers: RambleStats,
    /// Milliseconds since 1970.
    pub now: u64,
}

/// What the page shows.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct View {
    pub devices: Vec<Known>,
    pub adding: bool,
    pub nearby: Vec<Device>,
    pub asking: Option<Asking>,
    /// Why the last try came to nothing.
    pub problem: Option<Trouble>,
}

/// A device that was added.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Known {
    #[serde(flatten)]
    pub device: Device,
    /// When it was last heard, in milliseconds since 1970.
    pub met: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Asking {
    /// The name of the other device.
    pub name: String,
    pub digits: String,
    /// The person said yes here, and the other device has not said it yet.
    pub waits: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Trouble {
    NoNetwork,
    /// One of the two people said that the digits differ.
    Differed,
    NeedsUpdate,
    Lost,
}

struct Found {
    /// What it goes by until it closes.
    id: String,
    /// Tells the devices it knows that it is here.
    hints: String,
    /// What it is called, while a person adds a device there.
    adding: Option<(String, String)>,
}

impl Found {
    fn pair<'a>(&self, book: &'a Book) -> Option<&'a Pair> {
        Pair::find(&book.pairs, &self.id, &self.hints)
    }
}

struct Call {
    conversation: Conversation,
    /// Whether a person waits for it.
    matters: bool,
}

/// Fills a slice from the system's source of randomness.
pub type Random<'a> = &'a mut dyn FnMut(&mut [u8]);

pub struct Circle {
    book: Book,
    /// What this device is called and which kind it is.
    named: (String, String),
    /// What it goes by on the network until it closes. Nothing while closed.
    open: Option<String>,
    found: BTreeMap<String, Found>,
    adding: bool,
    asking: Option<(i64, Asking)>,
    problem: Option<Trouble>,
    calls: BTreeMap<i64, Call>,
    made: i64,
}

impl Circle {
    pub fn new(book: Book, name: &str, kind: &str) -> Self {
        Self {
            book,
            named: (name.to_string(), kind.to_string()),
            open: None,
            found: BTreeMap::new(),
            adding: false,
            asking: None,
            problem: None,
            calls: BTreeMap::new(),
            made: 0,
        }
    }

    /// Everything to keep. Only this person may read it: it holds keys.
    pub fn book(&self) -> &Book {
        &self.book
    }

    pub fn view(&self) -> View {
        let known = |pair: &Pair| Known {
            device: pair.device.clone(),
            met: self.book.met.get(&pair.device.id).copied(),
        };
        let mut nearby: Vec<_> = self
            .found
            .iter()
            .filter(|_| self.adding)
            .filter(|(_, other)| other.pair(&self.book).is_none())
            .filter_map(|(id, other)| {
                let (name, kind) = other.adding.clone()?;
                let id = id.clone();
                Some(Device { id, name, kind })
            })
            .collect();
        nearby.sort_by(|one, two| (&one.name, &one.id).cmp(&(&two.name, &two.id)));
        View {
            devices: self.book.pairs.iter().map(known).collect(),
            adding: self.adding,
            nearby,
            asking: self.asking.as_ref().map(|(_, asking)| asking.clone()),
            problem: self.problem,
        }
    }

    /// The numbers of this device, `mine`, and all others together.
    pub fn numbers(&self, mine: &RambleStats) -> RambleStats {
        let others = self.book.ledger.numbers.iter();
        let others = others.filter_map(|(id, stats)| (*id != self.book.me).then_some(stats));
        RambleStats::together(others.chain([mine]))
    }

    /// [`Circle::on`] in JSON, for an app that is not written in Rust. The
    /// answer holds the effects, the view, the numbers of all other devices
    /// together (`others`) and, when it is different, what to keep (`book`, a
    /// text that only this crate reads).
    pub fn tell(&mut self, event: &str, here: &str, random: Random) -> serde_json::Result<String> {
        #[derive(Serialize)]
        struct Answer {
            effects: Vec<Effect>,
            view: View,
            others: RambleStats,
            #[serde(skip_serializing_if = "Option::is_none")]
            book: Option<String>,
        }
        let effects = self.on(
            serde_json::from_str(event)?,
            &serde_json::from_str(here)?,
            random,
        );
        let saves = effects.contains(&Effect::Save);
        let book = saves.then(|| serde_json::to_string(&self.book));
        serde_json::to_string(&Answer {
            effects,
            view: self.view(),
            others: self.numbers(&RambleStats::default()),
            book: book.transpose()?,
        })
    }

    pub fn on(&mut self, event: Event, here: &Here, random: Random) -> Vec<Effect> {
        let mut effects = Vec::new();
        if here.words.is_some() {
            self.answer(event, here, random, &mut effects);
        } else {
            let here = self.known(&Here {
                words: Some(Vec::new()),
                snippets: here.snippets.as_ref().map(|_| Vec::new()),
                ..here.clone()
            });
            if here.words.as_ref().is_some_and(|words| !words.is_empty()) {
                effects.push(write(&here));
            }
            self.answer(event, &here, random, &mut effects);
        }
        effects
    }

    /// `here` with the words and snippets of the ledger.
    fn known(&self, here: &Here) -> Here {
        let ledger = &self.book.ledger;
        let words = here.words.as_deref().unwrap_or_default();
        let snippets = here.snippets.as_ref();
        Here {
            words: Some(ledger.words(words, Word::clone, |word, _| word.clone())),
            snippets: snippets
                .map(|own| ledger.snippets(own, Snippet::clone, |one, _| one.clone())),
            ..here.clone()
        }
    }

    fn answer(&mut self, event: Event, here: &Here, random: Random, to: &mut Vec<Effect>) {
        match event {
            Event::Start => {
                if !self.book.pairs.is_empty() {
                    self.look(random, to);
                }
            }
            Event::Stop => {
                self.adding = false;
                self.problem = None;
                self.close(to);
            }
            Event::Adding { adding } => {
                self.adding = adding;
                self.problem = None;
                if adding {
                    self.look(random, to);
                } else {
                    // A question on the screen stays. A call that has not come
                    // to one goes on, but nobody waits for it any more.
                    let asked = self.asking.as_ref().map(|(call, _)| *call);
                    for (call, known) in &mut self.calls {
                        known.matters &= Some(*call) == asked;
                    }
                    self.stay_or_close(to);
                }
                to.push(Effect::Show);
            }
            Event::Add { id } => {
                if self.adding && self.asking.is_none() && self.found.contains_key(&id) {
                    self.problem = None;
                    let conversation =
                        Conversation::pair(self.me(random, to), self.ledger(here), fresh(random));
                    self.call(id, conversation, true, here, random, to);
                    to.push(Effect::Show);
                }
            }
            Event::Compared { same } => {
                let Some((call, asking)) = &mut self.asking else {
                    return;
                };
                let call = *call;
                if asking.waits {
                    return;
                }
                asking.waits = same;
                to.push(Effect::Show);
                if let Some(known) = self.calls.get_mut(&call) {
                    let next = known.conversation.compared(same);
                    self.carry(call, next, here, random, to);
                }
            }
            Event::Forget { id } => {
                self.book.forget(&id);
                to.push(Effect::Save);
                self.stay_or_close(to);
                to.push(Effect::Show);
            }
            Event::Changed => {
                let all: Vec<_> = self.found.keys().cloned().collect();
                for name in all {
                    self.greet(&name, here, random, to);
                }
            }
            Event::NoNetwork => {
                self.open = None;
                self.found.clear();
                if self.adding {
                    self.problem = Some(Trouble::NoNetwork);
                }
                to.push(Effect::Show);
            }
            Event::Found { name, text } => {
                // Bonjour may give a service another name than it asked for,
                // so what it goes by is in the text.
                let id = text.get("i").cloned().unwrap_or_default();
                if self.open.as_ref().is_none_or(|mine| *mine == id) {
                    return;
                }
                let hints = text.get("p").cloned().unwrap_or_default();
                let kind = text.get("k").cloned().unwrap_or_default();
                let adding = text.get("n").map(|called| (called.clone(), kind));
                let known = self.found.get(&name);
                let is_new = known.is_none_or(|known| (&known.id, &known.hints) != (&id, &hints));
                self.found.insert(name.clone(), Found { id, hints, adding });
                if is_new {
                    self.greet(&name, here, random, to);
                }
                if self.adding {
                    to.push(Effect::Show);
                }
            }
            Event::Gone { name } => {
                self.found.remove(&name);
                if self.adding {
                    to.push(Effect::Show);
                }
            }
            Event::Called { call } => {
                let conversation = Conversation::listen(
                    self.me(random, to),
                    self.book.pairs.clone(),
                    self.adding,
                    self.ledger(here),
                    fresh(random),
                );
                let matters = false;
                self.calls.insert(
                    call,
                    Call {
                        conversation,
                        matters,
                    },
                );
                to.push(Effect::Wait {
                    call,
                    seconds: ANSWER_WITHIN,
                });
            }
            Event::Heard { call, frame } => {
                if let Some(known) = self.calls.get_mut(&call) {
                    let next = known.conversation.hear(&frame);
                    self.carry(call, next, here, random, to);
                }
            }
            Event::Closed { call } => self.over(call, Some(Trouble::Lost), to),
        }
    }

    /// This device, as the others know it. Its id is made up when the first
    /// device is added, and says nothing about the device or the person.
    fn me(&mut self, random: Random, to: &mut Vec<Effect>) -> Device {
        if self.book.me.is_empty() {
            let mut id = [0; 16];
            random(&mut id);
            self.book.me = hex(&id);
            to.push(Effect::Save);
        }
        let (name, kind) = self.named.clone();
        Device {
            id: self.book.me.clone(),
            name,
            kind,
        }
    }

    /// The ledger with what changed on this device a moment ago.
    fn ledger(&mut self, here: &Here) -> crate::Ledger {
        let me = &self.book.me;
        let ledger = &mut self.book.ledger;
        let words = here.words.as_deref().unwrap_or_default();
        ledger.observe(words, here.snippets.as_deref(), me, here.now);
        ledger.count(me, &here.numbers);
        ledger.clone()
    }

    fn look(&mut self, random: Random, to: &mut Vec<Effect>) {
        if self.open.is_none() {
            let mut name = [0; 6];
            random(&mut name);
            let name = hex(&name);
            self.open = Some(name.clone());
            to.push(Effect::Open { name });
        }
        self.me(random, to);
        self.announce(to);
    }

    fn announce(&self, to: &mut Vec<Effect>) {
        let Some(name) = &self.open else { return };
        let pairs = &self.book.pairs;
        let hints = Pair::hints(&pairs[..pairs.len().min(MOST_PAIRS)], name);
        let mut text = BTreeMap::from([
            ("v".to_string(), "1".to_string()),
            ("i".into(), name.clone()),
            ("p".into(), hints),
        ]);
        if self.adding {
            text.insert("n".into(), self.named.0.clone());
            text.insert("k".into(), self.named.1.clone());
        }
        to.push(Effect::Announce { text });
    }

    /// Without a device, and with nobody adding one, nothing stays open.
    fn stay_or_close(&mut self, to: &mut Vec<Effect>) {
        if self.adding || !self.book.pairs.is_empty() {
            self.announce(to);
        } else {
            self.close(to);
        }
    }

    fn close(&mut self, to: &mut Vec<Effect>) {
        if self.open.take().is_some() {
            self.found.clear();
            self.calls.clear();
            self.asking = None;
            to.push(Effect::Close);
            to.push(Effect::Show);
        }
    }

    /// Meets a device that is known. Others are left alone.
    fn greet(&mut self, name: &str, here: &Here, random: Random, to: &mut Vec<Effect>) {
        let Some(other) = self.found.get(name) else {
            return;
        };
        let Some(pair) = other.pair(&self.book).cloned() else {
            return;
        };
        let me = self.me(random, to);
        let conversation = Conversation::greet(me, pair, self.ledger(here), fresh(random));
        self.call(name.to_string(), conversation, false, here, random, to);
    }

    fn call(
        &mut self,
        name: String,
        (conversation, first): (Conversation, Vec<conversation::Effect>),
        matters: bool,
        here: &Here,
        random: Random,
        to: &mut Vec<Effect>,
    ) {
        self.made -= 1;
        let call = self.made;
        self.calls.insert(
            call,
            Call {
                conversation,
                matters,
            },
        );
        to.push(Effect::Call { call, name });
        to.push(Effect::Wait {
            call,
            seconds: ANSWER_WITHIN,
        });
        self.carry(call, first, here, random, to);
    }

    /// Does what the conversation of `call` came to.
    fn carry(
        &mut self,
        call: i64,
        next: Vec<conversation::Effect>,
        here: &Here,
        random: Random,
        to: &mut Vec<Effect>,
    ) {
        use conversation::Effect as Next;
        let mut joined = None;
        for next in next {
            match next {
                Next::Send(frame) => to.push(Effect::Send { call, frame }),
                Next::Compare { digits, device } => {
                    if self.asking.is_some() {
                        // One question at a time.
                        self.calls.remove(&call);
                        to.push(Effect::Hang { call });
                        return;
                    }
                    if let Some(known) = self.calls.get_mut(&call) {
                        known.matters = true;
                    }
                    self.problem = None;
                    self.asking = Some((
                        call,
                        Asking {
                            name: device.name,
                            digits,
                            waits: false,
                        },
                    ));
                    to.push(Effect::Wait {
                        call,
                        seconds: COMPARE_WITHIN,
                    });
                    to.push(Effect::Show);
                }
                Next::Paired(pair) => {
                    self.book.keep(pair);
                    self.adding = false;
                    self.asking = None;
                    if let Some(known) = self.calls.get_mut(&call) {
                        known.matters = false;
                    }
                    to.push(Effect::Save);
                    to.push(Effect::Wait {
                        call,
                        seconds: ANSWER_WITHIN,
                    });
                    self.announce(to);
                    to.push(Effect::Show);
                }
                Next::Join { from, ledger } => {
                    // What changed here while the two talked is noted first.
                    let before = self.ledger(here);
                    self.book.ledger.join(&ledger, &self.book.me);
                    let is_news = self.book.ledger != before;
                    self.book.met.insert(from, here.now);
                    let after = self.known(here);
                    if after != *here {
                        to.push(write(&after));
                    }
                    to.push(Effect::Save);
                    to.push(Effect::Show);
                    joined = is_news.then_some(after);
                }
                Next::Done => {
                    self.calls.remove(&call);
                    to.push(Effect::Hang { call });
                }
                Next::Failed(problem) => {
                    to.push(Effect::Hang { call });
                    let trouble = match problem {
                        Problem::Refused => Some(Trouble::Differed),
                        Problem::NeedsUpdate => Some(Trouble::NeedsUpdate),
                        Problem::Damaged => Some(Trouble::Lost),
                        Problem::Stranger => None,
                    };
                    self.over(call, trouble, to);
                }
            }
        }
        // What one device brought, the others hear from this one.
        if let Some(here) = joined.filter(|_| self.book.pairs.len() > 1) {
            let all: Vec<_> = self.found.keys().cloned().collect();
            for name in all {
                self.greet(&name, &here, random, to);
            }
        }
    }

    fn over(&mut self, call: i64, trouble: Option<Trouble>, to: &mut Vec<Effect>) {
        let Some(known) = self.calls.remove(&call) else {
            return;
        };
        if self
            .asking
            .as_ref()
            .is_some_and(|(asked, _)| *asked == call)
        {
            self.asking = None;
        }
        if known.matters {
            self.problem = trouble;
            to.push(Effect::Show);
        }
    }
}

fn write(here: &Here) -> Effect {
    Effect::Write {
        words: here.words.clone().unwrap_or_default(),
        snippets: here.snippets.clone(),
    }
}

fn fresh(random: Random) -> conversation::Randomness {
    let mut bytes = [0; 64];
    random(&mut bytes);
    bytes
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// A frame as base64, for an app that speaks to the circle in JSON.
mod frame {
    use base64::prelude::{Engine as _, BASE64_STANDARD};
    use serde::{de::Error, Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(bytes: &[u8], to: S) -> Result<S::Ok, S::Error> {
        to.serialize_str(&BASE64_STANDARD.encode(bytes))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(from: D) -> Result<Vec<u8>, D::Error> {
        let text = String::deserialize(from)?;
        BASE64_STANDARD.decode(text).map_err(D::Error::custom)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;

    /// A device with its app, as far as the circle can tell.
    struct App {
        circle: Circle,
        here: Here,
        seed: u8,
        /// The name it goes by, and what it says with it.
        said: Option<(String, BTreeMap<String, String>)>,
        saved: Book,
        calls_received: i64,
        /// The other end of each call.
        lines: BTreeMap<i64, (usize, i64)>,
    }

    /// Several devices on one network.
    struct Home {
        apps: Vec<App>,
        ahead: VecDeque<(usize, Event)>,
    }

    fn word(spoken: &str, written: &str) -> Word {
        Word {
            spoken: spoken.into(),
            written: written.into(),
            inflects: true,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        }
    }

    fn all(words: &[(&str, &str)]) -> Option<Vec<Word>> {
        Some(words.iter().map(|(said, is)| word(said, is)).collect())
    }

    impl App {
        fn writes(&mut self, words: &[(&str, &str)]) {
            self.here.words = all(words);
        }

        fn new(name: &str, seed: u8, words: &[(&str, &str)], takes: u64) -> Self {
            let mut numbers = RambleStats::default();
            for _ in 0..takes {
                numbers.record_take(10, 5.0, 20_261_222);
            }
            Self {
                circle: Circle::new(Book::default(), name, "linux"),
                here: Here {
                    words: all(words),
                    snippets: Some(Vec::new()),
                    numbers,
                    now: 1_000,
                },
                seed,
                said: None,
                saved: Book::default(),
                calls_received: 0,
                lines: BTreeMap::new(),
            }
        }

        fn written(&self) -> Vec<&str> {
            let words = self.here.words.iter().flatten();
            let mut all: Vec<_> = words.map(|word| &*word.written).collect();
            all.sort_unstable();
            all
        }
    }

    impl Home {
        fn new(apps: Vec<App>) -> Self {
            Self {
                apps,
                ahead: VecDeque::new(),
            }
        }

        /// Tells one device something, and carries everything out until all
        /// are quiet. Returns what the page of that device shows.
        fn tell(&mut self, at: usize, event: Event) -> View {
            self.ahead.push_back((at, event));
            let mut steps = 0;
            while let Some((at, event)) = self.ahead.pop_front() {
                steps += 1;
                assert!(steps < 1_000, "they never stop talking");
                self.step(at, event);
            }
            self.apps[at].circle.view()
        }

        fn step(&mut self, at: usize, event: Event) {
            // What the app would send as JSON comes back the same.
            let event = serde_json::from_str(&serde_json::to_string(&event).unwrap()).unwrap();
            let app = &mut self.apps[at];
            app.here.now += 1;
            let (here, seed) = (app.here.clone(), &mut app.seed);
            let effects = app.circle.on(event, &here, &mut |bytes| {
                for byte in bytes {
                    *seed = seed.wrapping_mul(141).wrapping_add(3);
                    *byte = *seed;
                }
            });
            for effect in effects {
                self.carry(at, effect);
            }
        }

        fn carry(&mut self, at: usize, effect: Effect) {
            match effect {
                Effect::Open { name } => {
                    self.apps[at].said = Some((name, BTreeMap::new()));
                    for other in 0..self.apps.len() {
                        if let Some((name, text)) = self.apps[other].said.clone() {
                            if other != at && !text.is_empty() {
                                self.ahead.push_back((at, Event::Found { name, text }));
                            }
                        }
                    }
                }
                Effect::Announce { text } => {
                    let (name, said) = self.apps[at].said.as_mut().unwrap();
                    *said = text.clone();
                    let name = name.clone();
                    for other in 0..self.apps.len() {
                        if self.apps[other].said.is_some() {
                            let (name, text) = (name.clone(), text.clone());
                            self.ahead.push_back((other, Event::Found { name, text }));
                        }
                    }
                }
                Effect::Close => {
                    let (name, _) = self.apps[at].said.take().unwrap();
                    for other in 0..self.apps.len() {
                        let name = name.clone();
                        self.ahead.push_back((other, Event::Gone { name }));
                    }
                }
                Effect::Call { call, name } => {
                    let is_it = |app: &App| app.said.as_ref().is_some_and(|(it, _)| *it == name);
                    let Some(other) = self.apps.iter().position(is_it) else {
                        self.ahead.push_back((at, Event::Closed { call }));
                        return;
                    };
                    self.apps[other].calls_received += 1;
                    let theirs = self.apps[other].calls_received;
                    self.apps[at].lines.insert(call, (other, theirs));
                    self.apps[other].lines.insert(theirs, (at, call));
                    self.ahead
                        .push_back((other, Event::Called { call: theirs }));
                }
                Effect::Send { call, frame } => {
                    if let Some((other, call)) = self.apps[at].lines.get(&call).copied() {
                        self.ahead.push_back((other, Event::Heard { call, frame }));
                    }
                }
                Effect::Hang { call } => {
                    if let Some((other, call)) = self.apps[at].lines.remove(&call) {
                        self.ahead.push_back((other, Event::Closed { call }));
                    }
                }
                Effect::Save => {
                    let book = self.apps[at].circle.book();
                    self.apps[at].saved =
                        serde_json::from_str(&serde_json::to_string(book).unwrap()).unwrap();
                }
                Effect::Write { words, snippets } => {
                    self.apps[at].here.words = Some(words);
                    self.apps[at].here.snippets = snippets;
                }
                Effect::Wait { .. } | Effect::Show => {}
            }
        }

        fn add(&mut self, one: usize, other: usize) {
            self.tell(one, Event::Adding { adding: true });
            self.tell(other, Event::Adding { adding: true });
            let wanted = self.apps[other].said.clone().unwrap().0;
            let nearby = self.apps[one].circle.view().nearby;
            assert!(nearby.iter().any(|device| device.id == wanted));
            self.tell(one, Event::Add { id: wanted });
            let digits = |home: &Self, at: usize| home.apps[at].circle.view().asking.unwrap();
            assert_eq!(digits(self, one).digits, digits(self, other).digits);
            let waits = self.tell(one, Event::Compared { same: true });
            assert!(waits.asking.unwrap().waits);
            self.tell(other, Event::Compared { same: true });
            for at in [one, other] {
                let view = self.apps[at].circle.view();
                assert!(view.asking.is_none() && !view.adding && view.problem.is_none());
            }
        }

        fn numbers(&self, at: usize) -> u64 {
            let app = &self.apps[at];
            app.circle.numbers(&app.here.numbers).total_words
        }
    }

    fn two() -> Home {
        Home::new(vec![
            App::new(
                "desk",
                1,
                &[("kuber neties", "Kubernetes"), ("anna", "Anna")],
                10,
            ),
            App::new("lap", 2, &[("vai vai", "WaiWai")], 2),
        ])
    }

    #[test]
    fn nothing_is_open_before_a_device_is_added() {
        let mut home = two();
        home.tell(0, Event::Start);
        home.tell(0, Event::Changed);
        assert!(home.apps[0].said.is_none());
        let view = home.tell(0, Event::Adding { adding: true });
        assert!(view.adding && view.nearby.is_empty());
        let text = home.apps[0].said.clone().unwrap().1;
        assert_eq!((&*text["n"], &*text["k"]), ("desk", "linux"));
        home.tell(0, Event::Adding { adding: false });
        assert!(
            home.apps[0].said.is_none(),
            "and nothing after a change of mind"
        );
    }

    #[test]
    fn two_devices_are_added_and_then_meet_by_themselves() {
        let mut home = two();
        home.add(0, 1);
        for at in [0, 1] {
            assert_eq!(home.apps[at].written(), ["Anna", "Kubernetes", "WaiWai"]);
            assert_eq!(home.numbers(at), 120);
            let text = home.apps[at].said.clone().unwrap().1;
            assert!(!text.contains_key("n"), "the name is not said any longer");
            assert!(home.apps[at].circle.view().devices[0].met.is_some());
        }

        // A change travels by itself, and so does a word that was taken out.
        home.apps[1].writes(&[("vai vai", "WaiWai"), ("anna", "Anya")]);
        home.tell(1, Event::Changed);
        assert_eq!(home.apps[0].written(), ["Anya", "WaiWai"]);

        // A phone that leaves the screen is not here, and comes back by itself.
        home.tell(0, Event::Stop);
        assert!(home.apps[0].said.is_none());
        home.apps[1].writes(&[("vai vai", "WaiWai"), ("anna", "Anya"), ("bo", "Bo")]);
        home.tell(1, Event::Changed);
        assert_eq!(home.apps[0].written(), ["Anya", "WaiWai"]);
        home.tell(0, Event::Start);
        assert_eq!(home.apps[0].written(), ["Anya", "Bo", "WaiWai"]);
        home.apps[1].writes(&[("vai vai", "WaiWai"), ("anna", "Anya")]);
        home.tell(1, Event::Changed);

        // Off and on again, with what was saved. Meanwhile the other one changed.
        let saved = home.apps[0].saved.clone();
        home.apps[0].circle = Circle::new(saved, "desk", "linux");
        home.apps[0].said = None;
        home.apps[1].writes(&[("vai vai", "WaiWai"), ("anna", "Anya"), ("li", "Li")]);
        home.tell(0, Event::Start);
        assert_eq!(home.apps[0].written(), ["Anya", "Li", "WaiWai"]);

        // A forgotten device is not answered. Its words and numbers stay.
        let id = home.apps[0].circle.view().devices[0].device.id.clone();
        let view = home.tell(0, Event::Forget { id });
        assert!(view.devices.is_empty() && home.apps[0].said.is_none());
        home.apps[1].writes(&[]);
        home.tell(1, Event::Changed);
        assert_eq!(home.apps[0].written(), ["Anya", "Li", "WaiWai"]);
        assert_eq!(home.numbers(0), 120);
    }

    #[test]
    fn digits_that_differ_share_nothing_and_both_say_so() {
        let mut home = two();
        for at in [0, 1] {
            home.tell(at, Event::Adding { adding: true });
        }
        let id = home.apps[1].said.clone().unwrap().0;
        home.tell(0, Event::Add { id });
        home.tell(1, Event::Compared { same: false });
        for at in [0, 1] {
            let view = home.apps[at].circle.view();
            assert_eq!(view.problem, Some(Trouble::Differed));
            assert!(view.asking.is_none() && view.devices.is_empty());
        }
        assert_eq!(home.apps[1].written(), ["WaiWai"]);
        // Another try begins clean.
        assert!(home
            .tell(1, Event::Adding { adding: true })
            .problem
            .is_none());
    }

    #[test]
    fn a_stranger_and_a_lost_call_do_not_bother_anyone() {
        let mut home = two();
        home.add(0, 1);
        // Somebody connects and says nothing that counts.
        home.tell(0, Event::Called { call: 77 });
        let frame = b"{\"t\":\"pair\"}".to_vec();
        let view = home.tell(0, Event::Heard { call: 77, frame });
        assert!(view.problem.is_none());
        home.tell(0, Event::Called { call: 78 });
        assert!(home.tell(0, Event::Closed { call: 78 }).problem.is_none());
        // The one a person waits for is another matter.
        home.tell(0, Event::Adding { adding: true });
        let text = [("i", "gone"), ("n", "Phone")]
            .map(|(key, said)| (key.to_string(), said.to_string()))
            .into();
        let name = "gone".to_string();
        let id = name.clone();
        home.tell(0, Event::Found { name, text });
        let view = home.tell(0, Event::Add { id });
        assert_eq!(view.problem, Some(Trouble::Lost));
        // Without a network it says that instead.
        let view = home.tell(0, Event::NoNetwork);
        assert_eq!(view.problem, Some(Trouble::NoNetwork));
    }

    #[test]
    fn a_dictionary_that_cannot_be_read_comes_back_and_takes_nothing_away() {
        let mut home = two();
        home.apps[1].here.words = None;
        home.tell(1, Event::Start);
        assert!(home.apps[1].here.words.is_none(), "nothing better is known");
        home.apps[1].writes(&[("vai vai", "WaiWai")]);
        home.add(0, 1);
        home.apps[1].here.words = None;
        home.tell(1, Event::Changed);
        for at in [0, 1] {
            assert_eq!(home.apps[at].written(), ["Anna", "Kubernetes", "WaiWai"]);
        }
    }

    #[test]
    fn a_third_device_hears_from_the_second() {
        let mut home = two();
        home.apps.push(App::new("phone", 3, &[("li", "Li")], 1));
        home.add(0, 1);
        home.add(1, 2);
        let all = ["Anna", "Kubernetes", "Li", "WaiWai"];
        for at in 0..3 {
            assert_eq!(home.apps[at].written(), all, "{at}");
            assert_eq!(home.numbers(at), 130);
        }
    }

    #[test]
    fn another_language_tells_it_what_happened() {
        let mut circle = Circle::new(Book::default(), "Pixel", "android");
        let here = r#"{"words":[{"spoken":"anna","written":"Anna"}],"snippets":[],
            "numbers":{"total_words":5,"total_speaking_seconds":1.0,"total_takes":1,"daily_activity":[]},
            "now":1}"#;
        let random = &mut |bytes: &mut [u8]| bytes.fill(7);
        let told = circle
            .tell(r#"{"t":"adding","adding":true}"#, here, random)
            .unwrap();
        let told: serde_json::Value = serde_json::from_str(&told).unwrap();
        let effects = told["effects"].as_array().unwrap();
        let kinds: Vec<_> = effects.iter().map(|one| &one["t"]).collect();
        assert_eq!(kinds, ["open", "save", "announce", "show"]);
        assert_eq!(told["effects"][2]["text"]["n"], "Pixel");
        assert_eq!(told["view"]["adding"], true);
        assert_eq!(told["others"]["total_words"], 0);
        let book: Book = serde_json::from_str(told["book"].as_str().unwrap()).unwrap();
        assert_eq!(&book, circle.book());
        assert!(circle.tell(r#"{"t":"unheard of"}"#, here, random).is_err());
    }
}
