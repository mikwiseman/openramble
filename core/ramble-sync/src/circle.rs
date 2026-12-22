//! The devices of one person: whom to look for, whom to call, what to show.
//!
//! [`Circle`] is the whole service in the shape of a machine. The app tells it
//! what happened ([`Event`]) and carries out what it returns ([`Effect`]), in
//! order. It opens nothing itself, so all of it is tested without a network,
//! and the app's own part is only sockets, Bonjour and a page.

use std::collections::BTreeMap;

use ramble_history::stats::RambleStats;
use serde::{Deserialize, Serialize};

use crate::book::{Book, TOLD_AFTER};
use crate::channel::Problem;
use crate::conversation::{self, one_line, one_word, Conversation, Device, Pair, LONGEST_GREETING};
use crate::ledger::{without, Ledger, Snippet, Word};
use crate::text::{one_paragraph, Fate};
use crate::LONGEST_FRAME;

/// Codes for more devices than this do not fit in what Bonjour carries.
const MOST_PAIRS: usize = 30;
/// How long a device may take to answer.
const ANSWER_WITHIN: u64 = 10;
/// Two screens are compared by a person.
const COMPARE_WITHIN: u64 = 180;
/// So often others may ask to be added before the person presses again. Each
/// time they could guess the six digits, and nobody would see it.
const MOST_TRIES: u32 = 5;
/// Enough for a household. A stranger can say anything on the network, and as
/// often as they like.
const MOST_FOUND: usize = 200;
const MOST_CALLS: usize = 40;
/// So many of those who called may be unknown at a time. The door lets a few
/// more in, so a device that is known always finds a place.
const MOST_STRANGERS: usize = 6;
/// This device takes another name after so long, in milliseconds, so that
/// nobody can follow a computer that is never switched off.
const SAME_NAME_FOR: u64 = 60 * 60 * 1_000;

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
    /// The person sends `text` to be written on the known device `id`.
    Write {
        id: String,
        text: String,
    },
    /// The person says whether the known device `id` may write here.
    Allow {
        id: String,
        allow: bool,
    },
    /// What became of [`Effect::Type`].
    Typed {
        call: i64,
        fate: Fate,
    },
    /// Something else is written in the dictionary, or one more dictation is
    /// counted. The app waits a few seconds for the next change before it says so.
    /// Also what [`Effect::Again`] asks for.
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
    /// The next frame of this call may take so many seconds, and have at most
    /// so many bytes.
    Wait {
        call: i64,
        seconds: u64,
        longest: usize,
    },
    /// Close the call once everything is sent.
    Hang { call: i64 },
    /// Close the call at once: it is a stranger's, and others need its place.
    Cut { call: i64 },
    /// Write [`Circle::book`] down.
    Save,
    /// These are the words and snippets of this device now.
    Write {
        words: Vec<Word>,
        snippets: Option<Vec<Snippet>>,
    },
    /// Paste `text` where the cursor is, and nothing after it: the device called
    /// `name` sent it. Ask [`Circle::may_type`] last, and say [`Event::Typed`]
    /// then, whatever became of it. The next one comes only after that.
    Type {
        call: i64,
        name: String,
        text: String,
    },
    /// [`Circle::view`] is different.
    Show,
    /// A device that is near was not reached, or something can be told later.
    /// Say [`Event::Changed`] after so many seconds, if nothing says it earlier.
    Again { seconds: u64 },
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
    /// A device that wants to write here for the first time.
    pub wish: Option<Wish>,
    /// The text that was sent last from here, until the next one.
    pub sent: Option<Sent>,
}

/// A device that was added.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Known {
    #[serde(flatten)]
    pub device: Device,
    /// When it was last heard, in milliseconds since 1970.
    pub met: Option<u64>,
    /// It is near, and a text can be written there. Its person may still say no.
    pub takes: bool,
    /// Whether it may write here. Nothing as long as it never wanted to.
    pub writes: Option<bool>,
}

/// The device that wants to write here. Its words are not shown: they are
/// written, or they are gone.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Wish {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Sent {
    /// The device it was sent to.
    pub id: String,
    pub name: String,
    pub fate: Fate,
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
    /// Whether it says that a text can be written there. A device that is older
    /// than that says nothing about it.
    takes: bool,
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
    /// The id of the other device, once it is known to be that one.
    with: Option<String>,
    /// The two agreed on six digits in this call, and share for the first time.
    is_first: bool,
    /// It is about one text, and nothing is shared in it.
    is_text: bool,
    /// The other device showed that it is the one that is known.
    is_heard: bool,
}

impl Call {
    fn new(conversation: Conversation, with: Option<String>, matters: bool) -> Self {
        Self {
            conversation,
            matters,
            with,
            is_first: false,
            is_text: false,
            is_heard: false,
        }
    }
}

/// Fills a slice from the system's source of randomness.
pub type Random<'a> = &'a mut dyn FnMut(&mut [u8]);

pub struct Circle {
    book: Book,
    /// What this device is called and which kind it is.
    named: (String, String),
    /// What it goes by on the network until it closes. Nothing while closed.
    open: Option<String>,
    /// Since when it goes by that name.
    since: u64,
    /// The app is running, and on the screen of a phone.
    runs: bool,
    found: BTreeMap<String, Found>,
    adding: bool,
    /// How many others asked to be added since the person pressed.
    tries: u32,
    asking: Option<(i64, Asking)>,
    /// The call to the device that the person chose, and what that one goes by.
    chosen: Option<(i64, String)>,
    problem: Option<Trouble>,
    calls: BTreeMap<i64, Call>,
    made: i64,
    /// How often in a row a known device was not reached, and whether the app
    /// has been asked to try again.
    missed: u32,
    tries_again: bool,
    /// Whether this app can write what another device sends.
    takes: bool,
    /// The text of a device that may not write here yet, for as long as the
    /// question is open and that device waits for the answer.
    wish: Option<(i64, Wish, String)>,
    /// The call whose text the app is writing here, until it says what became
    /// of it, or 0 once nobody waits for that text any more.
    typing: Option<i64>,
    /// The call with the text that was sent last from here, and what became of
    /// it.
    sent: Option<(i64, Sent)>,
}

impl Circle {
    pub fn new(book: Book, name: &str, kind: &str) -> Self {
        Self {
            book,
            named: (one_line(name), one_word(kind)),
            open: None,
            since: 0,
            runs: false,
            found: BTreeMap::new(),
            adding: false,
            tries: 0,
            asking: None,
            chosen: None,
            problem: None,
            calls: BTreeMap::new(),
            made: 0,
            missed: 0,
            tries_again: false,
            takes: false,
            wish: None,
            typing: None,
            sent: None,
        }
    }

    /// For an app that carries out [`Effect::Type`]. Without this no device is
    /// let to write here, and none is asked about.
    pub fn takes_texts(mut self) -> Self {
        self.takes = true;
        self
    }

    /// Whether the text of `call` may still be written here: its device waits
    /// for the answer, and the person lets it. To be asked right before the
    /// paste, which can take a moment to begin.
    pub fn may_type(&self, call: i64) -> bool {
        let from = self.calls.get(&call).and_then(|known| known.with.as_ref());
        let mut pairs = self.book.pairs.iter();
        self.typing == Some(call)
            && pairs.any(|pair| Some(&pair.device.id) == from && pair.writes == Some(true))
    }

    /// Everything to keep. Only this person may read it: it holds keys.
    pub fn book(&self) -> &Book {
        &self.book
    }

    pub fn view(&self) -> View {
        let known = |pair: &Pair| Known {
            device: pair.device.clone(),
            met: self.book.met.get(&pair.device.id).copied(),
            takes: self
                .near(&pair.device.id)
                .any(|(_, other)| other.takes && self.open.is_some()),
            writes: pair.writes,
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
            wish: self.wish.as_ref().map(|(_, wish, _)| wish.clone()),
            sent: self.sent.as_ref().map(|(_, sent)| sent.clone()),
        }
    }

    /// The known device `id` as Bonjour found it. A copy of it is a second one.
    fn near<'a>(&'a self, id: &'a str) -> impl Iterator<Item = (&'a String, &'a Found)> {
        self.found.iter().filter(move |(_, other)| {
            other
                .pair(&self.book)
                .is_some_and(|pair| pair.device.id == id)
        })
    }

    /// The numbers of this device, `mine`, and all others together.
    pub fn numbers(&self, mine: &RambleStats) -> RambleStats {
        self.book.together(mine)
    }

    /// [`Circle::on`] in JSON, for an app that is not written in Rust. The
    /// answer holds the effects, the view, what to add to the numbers of this
    /// device (`others`) and, when it is different, what to keep (`book`, a text
    /// that only this crate reads).
    pub fn tell(&mut self, event: &str, here: &str, random: Random) -> serde_json::Result<String> {
        #[derive(Serialize)]
        struct Answer {
            effects: Vec<Effect>,
            view: View,
            others: RambleStats,
            #[serde(skip_serializing_if = "Option::is_none")]
            book: Option<String>,
        }
        let here: Here = serde_json::from_str(here)?;
        let effects = self.on(serde_json::from_str(event)?, &here, random);
        let saves = effects.contains(&Effect::Save);
        let book = saves.then(|| serde_json::to_string(&self.book));
        serde_json::to_string(&Answer {
            effects,
            view: self.view(),
            others: without(&self.numbers(&here.numbers), &here.numbers),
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
            // Without another device nobody knows it better.
            let is_known = here.words.as_ref().is_some_and(|words| !words.is_empty());
            if is_known && !self.book.pairs.is_empty() {
                effects.push(write(&here));
            }
            self.answer(event, &here, random, &mut effects);
        }
        self.end_texts(&mut effects);
        once(effects)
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
                self.runs = true;
                self.note(here, random, to);
                if !self.book.pairs.is_empty() {
                    self.look(here, random, to);
                }
                self.come_back(here, to);
            }
            Event::Stop => {
                self.runs = false;
                self.note(here, random, to);
                self.adding = false;
                self.problem = None;
                self.close(to);
            }
            Event::Adding { adding } => {
                self.adding = adding;
                self.tries = 0;
                self.problem = None;
                if adding {
                    self.runs = true;
                    self.look(here, random, to);
                } else {
                    self.stop_adding(to);
                }
                to.push(Effect::Show);
            }
            Event::Add { id } => {
                let is_called = self.chosen.as_ref().map(|(_, name)| name);
                let new = self.found.get(&id).map(|found| found.id.clone());
                let new = new.filter(|new| is_called != Some(new));
                if let (true, None, Some(new)) = (self.adding, &self.asking, new) {
                    self.problem = None;
                    // The person chose another one instead.
                    self.leave_chosen(to);
                    let me = self.me(random, to);
                    let name = self.open.clone().unwrap_or_default();
                    let started = Conversation::pair(&me, &name, fresh(random));
                    self.chosen = Some((self.made - 1, new));
                    self.call(id, started, None, here, random, to);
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
                self.book.forget(&id, here.now);
                self.hang(|_, known| known.with.as_ref() == Some(&id), to);
                to.push(Effect::Save);
                self.stay_or_close(to);
                self.come_back(here, to);
                to.push(Effect::Show);
            }
            Event::Write { id, text } => self.write_there(id, &text, here, random, to),
            Event::Allow { id, allow } => {
                let Some(pair) = self.book.pairs.iter_mut().find(|one| one.device.id == id) else {
                    return;
                };
                pair.writes = Some(allow);
                to.push(Effect::Save);
                to.push(Effect::Show);
                if let Some((call, wish, text)) = self.wish.take_if(|(_, wish, _)| wish.id == id) {
                    if allow {
                        self.type_here(call, wish.name, text, to);
                    } else {
                        self.tell_fate(call, Fate::Refused, here, random, to);
                    }
                }
            }
            Event::Typed { call, fate } => {
                self.typing.take_if(|one| *one == call || *one == 0);
                self.tell_fate(call, fate, here, random, to);
            }
            Event::Changed => {
                self.tries_again = false;
                self.note(here, random, to);
                if !self.runs || self.book.pairs.is_empty() {
                    return;
                }
                self.come_back(here, to);
                let is_old = here.now.abs_diff(self.since) > SAME_NAME_FOR;
                if is_old && self.calls.is_empty() && !self.adding {
                    self.close(to);
                }
                if self.open.is_none() {
                    // The others are found anew, and then greeted.
                    self.look(here, random, to);
                } else {
                    self.greet_all(here, random, to);
                }
            }
            Event::NoNetwork => {
                self.close(to);
                if self.adding {
                    self.problem = Some(Trouble::NoNetwork);
                }
                if !self.book.pairs.is_empty() {
                    self.try_again(to);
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
                let kind = one_word(text.get("k").map_or("", |kind| kind));
                let adding = text.get("n").map(|called| (one_line(called), kind));
                let takes = text.contains_key("w");
                let known = self.found.get(&name);
                let is_new = known.is_none_or(|known| (&known.id, &known.hints) != (&id, &hints));
                let found = Found {
                    id,
                    hints,
                    adding,
                    takes,
                };
                let is_known = found.pair(&self.book).is_some();
                let most = if is_known { 2 * MOST_FOUND } else { MOST_FOUND };
                if known.is_none() && self.found.len() >= most {
                    return;
                }
                self.found.insert(name.clone(), found);
                if is_new {
                    self.greet(&name, here, random, to);
                }
                if self.adding || (is_new && is_known && takes) {
                    to.push(Effect::Show);
                }
            }
            Event::Gone { name } => {
                let took = self.found.remove(&name).is_some_and(|one| one.takes);
                if self.adding || took {
                    to.push(Effect::Show);
                }
            }
            Event::Called { call } => {
                let asked = self.asking.as_ref().map(|(call, _)| *call);
                let strangers = self.calls.iter().filter(|(call, known)| {
                    **call > 0 && known.with.is_none() && Some(**call) != asked
                });
                let strangers: Vec<_> = strangers.map(|(call, _)| *call).collect();
                if strangers.len() >= MOST_STRANGERS {
                    self.calls.remove(&strangers[0]);
                    to.push(Effect::Cut { call: strangers[0] });
                }
                let new = Call::new(Conversation::listen(fresh(random)), None, false);
                self.calls.insert(call, new);
                to.push(wait(call, ANSWER_WITHIN, LONGEST_GREETING));
            }
            Event::Heard { call, frame } => {
                let me = self.me(random, to);
                let home = conversation::Home {
                    me: &me,
                    name: self.open.as_deref().unwrap_or_default(),
                    pairs: &self.book.pairs,
                    open_to_new: self.adding && self.asking.is_none() && self.tries < MOST_TRIES,
                    chosen: self.chosen.as_ref().map(|(_, name)| &**name),
                };
                if let Some(known) = self.calls.get_mut(&call) {
                    let next = known.conversation.hear(&frame, &home);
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
            self.book.me = new_id(random);
            to.push(Effect::Save);
        }
        let (name, kind) = self.named.clone();
        Device {
            id: self.book.me.clone(),
            name,
            kind,
        }
    }

    /// Writes what changed on this device into the ledger, and returns whether
    /// anything did.
    fn look_at(&mut self, here: &Here, random: Random) -> bool {
        let Book { me, ledger, .. } = &mut self.book;
        let words = here.words.as_deref().unwrap_or_default();
        let is_other = ledger.observe(words, here.snippets.as_deref(), me, here.now);
        let is_counted = self.book.count(&here.numbers, || new_id(random));
        self.book.tell_forgotten(here.now) || is_counted || is_other
    }

    /// Notes a change when it happens, near another device or not: later on the
    /// others can only be told when it was noted.
    fn note(&mut self, here: &Here, random: Random, to: &mut Vec<Effect>) {
        if !self.book.pairs.is_empty() && self.look_at(here, random) {
            to.push(Effect::Save);
        }
    }

    /// Asks the app to come back when the others may hear of a device that was
    /// forgotten here.
    fn come_back(&self, here: &Here, to: &mut Vec<Effect>) {
        if let Some(at) = self.book.forgotten.values().min() {
            let waits = TOLD_AFTER.saturating_sub(here.now.abs_diff(*at));
            let seconds = waits.div_ceil(1_000).max(1);
            to.push(Effect::Again { seconds });
        }
    }

    fn look(&mut self, here: &Here, random: Random, to: &mut Vec<Effect>) {
        if self.open.is_none() {
            let mut name = [0; 6];
            random(&mut name);
            let name = hex(&name);
            self.open = Some(name.clone());
            self.since = here.now;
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
        if self.takes {
            text.insert("w".into(), "1".into());
        }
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
            self.chosen = None;
            to.push(Effect::Close);
            to.push(Effect::Show);
        }
    }

    /// Nobody is added any longer. A question that is on the screen stays.
    fn stop_adding(&mut self, to: &mut Vec<Effect>) {
        self.adding = false;
        self.chosen = None;
        let asked = self.asking.as_ref().map(|(call, _)| *call);
        self.hang(
            |call, known| known.conversation.is_new() && Some(call) != asked,
            to,
        );
        self.stay_or_close(to);
    }

    /// Leaves the device that the person chose, with nothing to say about it.
    fn leave_chosen(&mut self, to: &mut Vec<Effect>) {
        if let Some((chosen, _)) = self.chosen.take() {
            self.hang(|call, _| call == chosen, to);
        }
    }

    /// Whether anybody else is near who does not know yet what `from` said. A
    /// copy of `from` counts: it is a second one of the same pair.
    fn others_are_near(&self, from: &str) -> bool {
        let near = self.found.values().filter_map(|one| one.pair(&self.book));
        let near: Vec<_> = near.map(|pair| &*pair.device.id).collect();
        near.len() > 1 || near.iter().any(|id| *id != from)
    }

    fn greet_all(&mut self, here: &Here, random: Random, to: &mut Vec<Effect>) {
        let all: Vec<_> = self.found.keys().cloned().collect();
        for name in all {
            self.greet(&name, here, random, to);
        }
    }

    /// Asks the app to come back in a minute, and less and less often.
    fn try_again(&mut self, to: &mut Vec<Effect>) {
        if !self.tries_again {
            self.tries_again = true;
            to.push(Effect::Again {
                seconds: 60 << self.missed.min(6),
            });
            self.missed += 1;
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
        if self.calls.len() >= MOST_CALLS {
            return self.try_again(to);
        }
        let with = Some(pair.device.id.clone());
        let started = Conversation::greet(pair, &other.id, fresh(random));
        self.call(name.to_string(), started, with, here, random, to);
    }

    /// Sends `text` to be written on the known device `id`. One at a time.
    fn write_there(
        &mut self,
        id: String,
        text: &str,
        here: &Here,
        random: Random,
        to: &mut Vec<Effect>,
    ) {
        let is_busy = self
            .sent
            .as_ref()
            .is_some_and(|(_, one)| one.fate.is_open());
        let pair = self.book.pairs.iter().find(|one| one.device.id == id);
        let (false, Some(pair)) = (is_busy, pair.cloned()) else {
            return;
        };
        let text = match one_paragraph(text) {
            Ok(Some(text)) => Ok(text),
            Ok(None) => return,
            Err(fate) => Err(fate),
        };
        let mut near: Vec<_> = self.near(&id).collect();
        near.sort_by_key(|(_, other)| !other.takes);
        let there = match near.first() {
            Some((name, other)) if other.takes => Ok(((*name).clone(), other.id.clone())),
            Some(_) => Err(Fate::Old),
            None => Err(Fate::NotReached),
        };
        let name = pair.device.name.clone();
        let sent = |call, fate| self.sent = Some((call, Sent { id, name, fate }));
        to.push(Effect::Show);
        match (text, there) {
            (Err(fate), _) | (_, Err(fate)) => sent(0, fate),
            (Ok(text), Ok((found, there))) => {
                sent(self.made - 1, Fate::Sending);
                let with = Some(pair.device.id.clone());
                let started = Conversation::write(pair, &there, text, fresh(random));
                self.call(found, started, with, here, random, to);
                if let Some(call) = self.calls.get_mut(&self.made) {
                    call.is_text = true;
                }
            }
        }
    }

    /// The device `from` wants `text` written here.
    fn write_here(
        &mut self,
        call: i64,
        from: Device,
        text: &str,
        here: &Here,
        random: Random,
        to: &mut Vec<Effect>,
    ) {
        if let Some(known) = self.calls.get_mut(&call) {
            known.is_text = true;
        }
        let pair = self.book.pairs.iter().find(|one| one.device.id == from.id);
        let writes = pair.filter(|_| self.takes).map(|pair| pair.writes);
        let text = one_paragraph(text).ok().flatten();
        let (Some(writes), Some(text)) = (writes, text) else {
            return self.tell_fate(call, Fate::Refused, here, random, to);
        };
        let Device { id, name, .. } = from;
        // One at a time, whoever sends: a text that waited for its turn would
        // land where nobody expects it any more.
        let is_busy = self.wish.is_some() || self.typing.is_some();
        match writes {
            Some(false) => self.tell_fate(call, Fate::Refused, here, random, to),
            _ if is_busy => self.tell_fate(call, Fate::Busy, here, random, to),
            Some(true) => self.type_here(call, name, text, to),
            None => {
                self.wish = Some((call, Wish { id, name }, text));
                to.push(wait(call, COMPARE_WITHIN, LONGEST_GREETING));
                to.push(Effect::Show);
                self.tell_fate(call, Fate::Asks, here, random, to);
            }
        }
    }

    /// Has the app write `text`. The device of `call` waits for that meanwhile.
    fn type_here(&mut self, call: i64, name: String, text: String, to: &mut Vec<Effect>) {
        self.typing = Some(call);
        to.push(wait(call, COMPARE_WITHIN, LONGEST_GREETING));
        to.push(Effect::Type { call, name, text });
    }

    /// Tells the device of `call` what became of its text.
    fn tell_fate(
        &mut self,
        call: i64,
        fate: Fate,
        here: &Here,
        random: Random,
        to: &mut Vec<Effect>,
    ) {
        if let Some(known) = self.calls.get_mut(&call) {
            let next = known.conversation.wrote(fate);
            self.carry(call, next, here, random, to);
        }
    }

    /// A question about a device that is gone is taken back, and its text with
    /// it: nothing is written here after the other person stopped waiting, also
    /// when a new call has the same number. And a text whose call is over will
    /// not be heard of any more.
    fn end_texts(&mut self, to: &mut Vec<Effect>) {
        let calls = &self.calls;
        let is_over = |call: &i64| !calls.contains_key(call);
        let mut shows = self.wish.take_if(|(call, ..)| is_over(call)).is_some();
        if let Some(call) = self.typing.as_mut().filter(|call| is_over(call)) {
            *call = 0;
        }
        if let Some((call, sent)) = &mut self.sent {
            if sent.fate.is_open() && is_over(call) {
                sent.fate = Fate::NoAnswer;
                shows = true;
            }
        }
        if shows {
            to.push(Effect::Show);
        }
    }

    /// Calls the device found as `name`: a known one, `with`, or a new one that
    /// a person waits for.
    fn call(
        &mut self,
        name: String,
        (conversation, first): (Conversation, Vec<conversation::Effect>),
        with: Option<String>,
        here: &Here,
        random: Random,
        to: &mut Vec<Effect>,
    ) {
        self.made -= 1;
        let call = self.made;
        let matters = with.is_none();
        let new = Call::new(conversation, with, matters);
        self.calls.insert(call, new);
        to.push(Effect::Call { call, name });
        to.push(wait(call, ANSWER_WITHIN, LONGEST_GREETING));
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
        // What this device has, once something was joined.
        let mut after = None;
        let mut is_news = false;
        for next in next {
            match next {
                Next::Send(frame) => to.push(Effect::Send { call, frame }),
                Next::Tried => {
                    self.tries += 1;
                    // Its call goes on, and not the one of this device.
                    self.leave_chosen(to);
                }
                Next::Met(id) => {
                    if let Some(known) = self.calls.get_mut(&call) {
                        known.with = Some(id);
                        known.is_heard = true;
                    }
                    to.push(wait(call, ANSWER_WITHIN, LONGEST_FRAME));
                }
                Next::Text { from, text } => {
                    self.write_here(call, from, &text, here, random, to);
                }
                Next::Fate(fate) => {
                    if let Some((_, sent)) = self.sent.as_mut().filter(|(one, _)| *one == call) {
                        sent.fate = fate;
                    }
                    if fate == Fate::Asks {
                        to.push(wait(call, COMPARE_WITHIN, LONGEST_GREETING));
                    }
                    to.push(Effect::Show);
                }
                Next::Share => {
                    if after.is_none() {
                        self.look_at(here, random);
                    }
                    let Some(known) = self.calls.get_mut(&call) else {
                        // It has just been taken out.
                        break;
                    };
                    match known.conversation.share(&self.book.ledger) {
                        Next::Send(frame) => to.push(Effect::Send { call, frame }),
                        _ => {
                            to.push(Effect::Hang { call });
                            return self.over(call, Some(Trouble::Lost), to);
                        }
                    }
                }
                Next::Compare { digits, device } => {
                    if self.asking.is_some() {
                        // One question at a time.
                        self.calls.remove(&call);
                        to.push(Effect::Cut { call });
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
                    if self.chosen.as_ref().is_some_and(|(one, _)| *one != call) {
                        self.leave_chosen(to);
                    }
                    to.push(wait(call, COMPARE_WITHIN, LONGEST_GREETING));
                    to.push(Effect::Show);
                }
                Next::Paired(pair) => {
                    if let Some(known) = self.calls.get_mut(&call) {
                        known.matters = false;
                        known.is_first = true;
                        known.with = Some(pair.device.id.clone());
                    }
                    self.book.keep(pair);
                    self.asking = None;
                    self.chosen = None;
                    to.push(Effect::Save);
                    to.push(wait(call, ANSWER_WITHIN, LONGEST_FRAME));
                    self.stop_adding(to);
                    to.push(Effect::Show);
                }
                Next::Join { from, ledger } => {
                    // What changed here while the two talked is noted first.
                    self.look_at(here, random);
                    let before: Ledger = self.book.ledger.clone();
                    let is_first = self.calls.get(&call).is_some_and(|known| known.is_first);
                    if is_first {
                        self.book.join_new(&from, &ledger);
                    } else {
                        self.book.ledger.join(&ledger);
                    }
                    self.book.met.insert(from.clone(), here.now);
                    self.follow(to);
                    is_news = self.book.ledger != before && self.others_are_near(&from);
                    let joined = self.known(here);
                    if joined != *here {
                        to.push(write(&joined));
                    }
                    to.push(Effect::Save);
                    to.push(Effect::Show);
                    after = Some(joined);
                }
                Next::Done => {
                    self.missed = 0;
                    self.calls.remove(&call);
                    to.push(Effect::Hang { call });
                }
                Next::Failed(problem) => {
                    // Nothing was said to a stranger, who may stay on the line.
                    let known = self.calls.get(&call);
                    let is_stranger =
                        known.is_some_and(|known| !known.matters && known.with.is_none());
                    to.push(if is_stranger {
                        Effect::Cut { call }
                    } else {
                        Effect::Hang { call }
                    });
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
        if let Some(here) = after.filter(|_| is_news) {
            self.greet_all(&here, random, to);
        }
    }

    /// Forgets the devices that were taken out on another one.
    fn follow(&mut self, to: &mut Vec<Effect>) {
        let out = self.book.follow();
        if !out.is_empty() {
            let is_out = |id: &String| out.contains(id);
            self.hang(|_, known| known.with.as_ref().is_some_and(is_out), to);
            self.stay_or_close(to);
        }
    }

    fn over(&mut self, call: i64, trouble: Option<Trouble>, to: &mut Vec<Effect>) {
        let Some(known) = self.calls.remove(&call) else {
            return;
        };
        self.chosen.take_if(|(chosen, _)| *chosen == call);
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
        // The device was near and did not take the call, so nothing was sent.
        if let Some((_, sent)) = self.sent.as_mut().filter(|(one, _)| *one == call) {
            if known.is_text && !known.is_heard && sent.fate.is_open() {
                sent.fate = Fate::NotReached;
                to.push(Effect::Show);
            }
        }
        if known.with.is_some() && !known.is_text {
            self.try_again(to);
        }
        if self.adding && self.tries >= MOST_TRIES && self.asking.is_none() {
            self.problem.get_or_insert(Trouble::Lost);
            self.stop_adding(to);
            to.push(Effect::Show);
        }
    }

    /// Ends the calls that are `meant`, with nothing more to say.
    fn hang(&mut self, meant: impl Fn(i64, &Call) -> bool, to: &mut Vec<Effect>) {
        self.calls.retain(|call, known| {
            let ends = meant(*call, known);
            if ends {
                to.push(Effect::Hang { call: *call });
            }
            !ends
        });
    }
}

fn wait(call: i64, seconds: u64, longest: usize) -> Effect {
    Effect::Wait {
        call,
        seconds,
        longest,
    }
}

fn write(here: &Here) -> Effect {
    Effect::Write {
        words: here.words.clone().unwrap_or_default(),
        snippets: here.snippets.clone(),
    }
}

/// One time to come back is enough: the first one.
fn once(mut effects: Vec<Effect>) -> Vec<Effect> {
    let seconds = effects.iter().filter_map(|effect| match effect {
        Effect::Again { seconds } => Some(*seconds),
        _ => None,
    });
    if let Some(seconds) = seconds.min() {
        effects.retain(|effect| !matches!(effect, Effect::Again { .. }));
        effects.push(Effect::Again { seconds });
    }
    effects
}

/// A name that says nothing about whom it is for.
fn new_id(random: Random) -> String {
    let mut id = [0; 16];
    random(&mut id);
    hex(&id)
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
mod tests;
