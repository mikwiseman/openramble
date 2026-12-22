//! What two devices say to each other, and in which order.
//!
//! A new pair: the caller sends a promise of its key, the listener sends its
//! key, the caller shows the one it promised. Both screens then show six
//! digits made of everything said. Somebody in the middle would have to choose
//! keys before seeing the other ones, so the digits would match once in a
//! million tries. A caller knows the digits before the listener shows them, so
//! [`Circle`](crate::Circle) lets only a few of them try. When both people say
//! that the digits match, the pair is kept.
//!
//! A known pair: each side shows that it holds the pair's key, over a fresh
//! key for this conversation only. Then the caller sends its ledger, the
//! listener joins it and sends the result back. Or the caller sends one text,
//! and the listener says what became of it.

use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::channel::{derive, digits, tag, Channel, Keys, Problem, Transcript};
use crate::ledger::Ledger;
use crate::text::{seen, Fate};
use crate::LONGEST_FRAME;

const VERSION: u32 = 1;
/// The longest frame before the other side is known.
pub(crate) const LONGEST_GREETING: usize = 2 * 1024;
const MOST_LETTERS: usize = 64;
/// What Bonjour carries as one value is at most 255 bytes, with its name.
const LONGEST_NAME: usize = 200;

/// A device, as it introduces itself.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Device {
    pub id: String,
    pub name: String,
    /// `mac`, `iphone`, `ipad`, `android`, `windows` or `linux`. Picks a sign.
    pub kind: String,
}

/// Another device of this person, with the key only the two hold.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pair {
    pub device: Device,
    #[serde(with = "bytes")]
    pub key: [u8; 32],
    /// Whether this device called when the two were added. The other one did
    /// not, so neither takes its own words, or those of its copy, for the
    /// other's.
    #[serde(default)]
    pub called: bool,
    /// When the other device had been taken out before, as far as was known
    /// when the digits were compared. Only a later removal ends this pair.
    #[serde(default, skip_serializing_if = "is_never")]
    pub known: u64,
    /// Whether the person lets the other device write on this one. Nothing until
    /// it wants to for the first time. A pair that is made anew asks anew.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub writes: Option<bool>,
}

fn is_never(at: &u64) -> bool {
    *at == 0
}

impl Pair {
    /// Shows that this device, or the other one, holds the key of the pair.
    fn shows(&self, is_me: bool, what: &str, parts: &[&[u8]]) -> Hmac<Sha256> {
        let mut mac = tag(&self.key, what, &[&[u8::from(self.called == is_me)]]);
        parts.iter().for_each(|part| mac.update(part));
        mac
    }

    /// What a device says about this pair to everybody on the network, so that
    /// the other one knows whom to call. It is made with the key they share and
    /// the `name` it goes by today, so it tells nobody else anything.
    fn hint(&self, is_me: bool, name: &str) -> String {
        let code = self.shows(is_me, "ramble here", &[name.as_bytes()]);
        let code = code.finalize().into_bytes();
        code[..4].iter().map(|byte| format!("{byte:02x}")).collect()
    }

    /// The hints of all pairs, for this device, which goes by `name`.
    pub(crate) fn hints(pairs: &[Pair], name: &str) -> String {
        pairs.iter().map(|pair| pair.hint(true, name)).collect()
    }

    /// Which of `pairs` the device that goes by `name` is, by its hints.
    pub(crate) fn find<'a>(pairs: &'a [Pair], name: &str, hints: &str) -> Option<&'a Pair> {
        pairs.iter().find(|pair| {
            let hint = pair.hint(false, name);
            hints.as_bytes().chunks(8).any(|one| one == hint.as_bytes())
        })
    }
}

/// What this device is at the moment, for a conversation that hears something.
pub(crate) struct Home<'a> {
    pub me: &'a Device,
    /// What it goes by on the network.
    pub name: &'a str,
    pub pairs: &'a [Pair],
    /// Whether the person is adding a device.
    pub open_to_new: bool,
    /// What the device goes by that the person chose here.
    pub chosen: Option<&'a str>,
}

impl Home<'_> {
    /// Whether the call of `from`, who wants to be added, is the one to go on
    /// with. When two people press at once, each device calls the other one:
    /// then the call of the smaller name counts, on both. The other call is left
    /// alone, because its end could be heard before the first one is.
    fn answers(&self, from: &str) -> Result<bool, Problem> {
        match self.chosen {
            Some(chosen) if chosen == from => Ok(self.open_to_new && from < self.name),
            None if self.open_to_new => Ok(true),
            _ => Err(Problem::Stranger),
        }
    }
}

/// 64 bytes from the system's source of randomness, new for each conversation.
pub type Randomness = [u8; 64];

/// What the app has to do next.
#[derive(Debug, Clone, PartialEq)]
pub enum Effect {
    Send(Vec<u8>),
    /// Show the digits, and ask whether the other screen shows the same.
    Compare {
        digits: String,
        device: Device,
    },
    /// Somebody who is not known wants to be added, and was answered.
    Tried,
    /// This is the device with this id, which is known.
    Met(String),
    /// Keep the pair.
    Paired(Pair),
    /// Join what the device `from` sent into the ledger of the app.
    Join {
        from: String,
        ledger: Ledger,
    },
    /// Give the ledger as it is now to [`Conversation::share`].
    Share,
    /// This known device wants this text written here. What becomes of it goes to
    /// [`Conversation::wrote`].
    Text {
        from: Device,
        text: String,
    },
    /// What became of the text of this device.
    Fate(Fate),
    /// Everything is said. Close the connection.
    Done,
    /// Close the connection. Nothing was joined after this.
    Failed(Problem),
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Open {
    Pair {
        v: u32,
        /// What the caller goes by on the network.
        from: String,
        device: Device,
        #[serde(with = "bytes")]
        promise: [u8; 32],
    },
    Key {
        v: u32,
        device: Device,
        #[serde(with = "bytes")]
        key: [u8; 32],
        #[serde(with = "bytes")]
        nonce: [u8; 32],
    },
    Shown {
        #[serde(with = "bytes")]
        key: [u8; 32],
        #[serde(with = "bytes")]
        nonce: [u8; 32],
    },
    Hello {
        v: u32,
        #[serde(with = "bytes")]
        key: [u8; 32],
        #[serde(with = "bytes")]
        tag: [u8; 32],
    },
}

/// `Ledger` is written by [`Conversation::share`].
#[derive(Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Sealed {
    Match,
    Differ,
    Ledger {
        ledger: Ledger,
    },
    /// Never said to a device that does not announce that it takes a text: one
    /// that is older would end the call.
    Text {
        text: String,
    },
    Fate {
        fate: Fate,
    },
}

enum Step {
    /// Waits for the first word of whoever called.
    Listening,
    /// Has promised a key, waits for the other one.
    Promised,
    /// Has sent its key, waits for the promised one.
    Waiting {
        device: Device,
        promise: [u8; 32],
    },
    /// Both screens show the digits.
    Comparing {
        channel: Channel,
        pair: Pair,
        i_agree: bool,
        they_agree: bool,
    },
    /// Has greeted a known device, waits for its answer.
    Greeted(Pair),
    /// Waits for the ledger of this device, or for a text of it.
    Sharing(Channel, Device),
    /// Has a text of the other device to write here.
    Writing(Channel),
    /// Has sent a text, waits to hear what became of it.
    Sent(Channel),
    Over,
}

/// One conversation, from the side of one device.
pub(crate) struct Conversation {
    keys: Keys,
    nonce: [u8; 32],
    called: bool,
    transcript: Transcript,
    step: Step,
    /// What is sent instead of the ledger, once the other device is known.
    text: Option<String>,
}

impl Conversation {
    fn new(random: Randomness, called: bool, step: Step) -> Self {
        let (mut key, mut nonce) = ([0; 32], [0; 32]);
        key.copy_from_slice(&random[..32]);
        nonce.copy_from_slice(&random[32..]);
        Self {
            keys: Keys::new(key),
            nonce,
            called,
            transcript: Transcript::default(),
            step,
            text: None,
        }
    }

    /// Calls a device that is not known yet. This one, `me`, goes by `name`.
    pub fn pair(me: &Device, name: &str, random: Randomness) -> (Self, Vec<Effect>) {
        let mut this = Self::new(random, true, Step::Promised);
        let first = this.say(&Open::Pair {
            v: VERSION,
            from: name.to_string(),
            device: me.clone(),
            promise: promise(&this.keys.public, &this.nonce),
        });
        (this, vec![first])
    }

    /// Calls a device that is known and goes by `name`. The greeting is made
    /// for that name, so nobody can say it again when the device has another.
    pub fn greet(with: Pair, name: &str, random: Randomness) -> (Self, Vec<Effect>) {
        let mut this = Self::new(random, true, Step::Over);
        let parts = [&this.keys.public[..], name.as_bytes()];
        let shown = with.shows(true, "ramble hello", &parts);
        let first = this.say(&Open::Hello {
            v: VERSION,
            key: this.keys.public,
            tag: shown.finalize().into_bytes().into(),
        });
        this.step = Step::Greeted(with);
        (this, vec![first])
    }

    /// Greets a known device to have `text` written there.
    pub fn write(with: Pair, name: &str, text: String, random: Randomness) -> (Self, Vec<Effect>) {
        let (mut this, first) = Self::greet(with, name, random);
        this.text = Some(text);
        (this, first)
    }

    /// Answers whoever calls.
    pub fn listen(random: Randomness) -> Self {
        Self::new(random, false, Step::Listening)
    }

    /// Whether this is about adding a device, and both have not agreed yet.
    pub fn is_new(&self) -> bool {
        matches!(
            self.step,
            Step::Promised | Step::Waiting { .. } | Step::Comparing { .. }
        )
    }

    /// The other device sent `frame`.
    pub fn hear(&mut self, frame: &[u8], home: &Home) -> Vec<Effect> {
        let limit = match self.step {
            Step::Sharing(..) => LONGEST_FRAME,
            _ => LONGEST_GREETING,
        };
        let step = std::mem::replace(&mut self.step, Step::Over);
        let heard = if frame.len() > limit {
            Err(Problem::Damaged)
        } else {
            self.answer(step, frame, home)
        };
        heard.unwrap_or_else(|problem| {
            self.step = Step::Over;
            vec![Effect::Failed(problem)]
        })
    }

    /// Sends the ledger, after [`Effect::Share`]. The listener's is the last
    /// word.
    pub fn share(&mut self, ledger: &Ledger) -> Effect {
        #[derive(Serialize)]
        #[serde(tag = "t", rename = "ledger")]
        struct Words<'a> {
            ledger: &'a Ledger,
        }
        let Step::Sharing(channel, _) = &mut self.step else {
            return Effect::Failed(Problem::Damaged);
        };
        let shared = seal(channel, &Words { ledger });
        if !self.called {
            self.step = Step::Over;
        }
        shared
    }

    /// Tells the other device what became of its text, after [`Effect::Text`].
    pub fn wrote(&mut self, fate: Fate) -> Vec<Effect> {
        let Step::Writing(channel) = &mut self.step else {
            return Vec::new();
        };
        let mut effects = vec![seal(channel, &Sealed::Fate { fate })];
        if fate.is_last_answer() {
            self.step = Step::Over;
            effects.push(Effect::Done);
        }
        effects
    }

    /// The person looked at both screens.
    pub fn compared(&mut self, same: bool) -> Vec<Effect> {
        let step = std::mem::replace(&mut self.step, Step::Over);
        let Step::Comparing {
            mut channel,
            pair,
            they_agree,
            ..
        } = step
        else {
            self.step = step;
            return Vec::new();
        };
        if !same {
            let no = seal(&mut channel, &Sealed::Differ);
            return vec![no, Effect::Failed(Problem::Refused)];
        }
        let mut effects = vec![seal(&mut channel, &Sealed::Match)];
        self.agree(channel, pair, true, they_agree, &mut effects);
        effects
    }

    fn answer(&mut self, step: Step, frame: &[u8], home: &Home) -> Result<Vec<Effect>, Problem> {
        match step {
            Step::Listening => match self.read(frame)? {
                Open::Pair {
                    from,
                    device,
                    promise,
                    ..
                } => {
                    if !home.answers(&from)? {
                        // The other device answers the call of this one.
                        return Ok(Vec::new());
                    }
                    let device = introduced(device)?;
                    let key = self.say(&Open::Key {
                        v: VERSION,
                        device: home.me.clone(),
                        key: self.keys.public,
                        nonce: self.nonce,
                    });
                    self.step = Step::Waiting { device, promise };
                    Ok(vec![Effect::Tried, key])
                }
                Open::Hello { key, tag, .. } => {
                    let parts = [&key[..], home.name.as_bytes()];
                    let pair = home
                        .pairs
                        .iter()
                        .find(|pair| {
                            pair.shows(false, "ramble hello", &parts)
                                .verify_slice(&tag)
                                .is_ok()
                        })
                        .ok_or(Problem::Stranger)?;
                    let shown = pair.shows(true, "ramble answer", &[&key, &self.keys.public]);
                    let answer = self.say(&Open::Hello {
                        v: VERSION,
                        key: self.keys.public,
                        tag: shown.finalize().into_bytes().into(),
                    });
                    self.step = Step::Sharing(self.channel(key, &pair.key)?, pair.device.clone());
                    Ok(vec![Effect::Met(pair.device.id.clone()), answer])
                }
                _ => Err(Problem::Damaged),
            },
            Step::Promised => {
                let Open::Key { device, key, .. } = self.read(frame)? else {
                    return Err(Problem::Damaged);
                };
                let device = introduced(device)?;
                let shown = self.say(&Open::Shown {
                    key: self.keys.public,
                    nonce: self.nonce,
                });
                let compare = self.compare(key, device)?;
                Ok(vec![shown, compare])
            }
            Step::Waiting {
                device,
                promise: promised,
            } => {
                let Open::Shown { key, nonce } = self.read(frame)? else {
                    return Err(Problem::Damaged);
                };
                if promise(&key, &nonce) != promised {
                    return Err(Problem::Damaged);
                }
                Ok(vec![self.compare(key, device)?])
            }
            Step::Comparing {
                mut channel,
                pair,
                i_agree,
                ..
            } => match unseal(&mut channel, frame)? {
                Sealed::Match => {
                    let mut effects = Vec::new();
                    self.agree(channel, pair, i_agree, true, &mut effects);
                    Ok(effects)
                }
                Sealed::Differ => Err(Problem::Refused),
                _ => Err(Problem::Damaged),
            },
            Step::Greeted(pair) => {
                let Open::Hello { key, tag, .. } = self.read(frame)? else {
                    return Err(Problem::Damaged);
                };
                pair.shows(false, "ramble answer", &[&self.keys.public, &key])
                    .verify_slice(&tag)
                    .map_err(|_| Problem::Stranger)?;
                let met = Effect::Met(pair.device.id.clone());
                let mut channel = self.channel(key, &pair.key)?;
                if let Some(text) = self.text.take() {
                    let sent = seal(&mut channel, &Sealed::Text { text });
                    self.step = Step::Sent(channel);
                    return Ok(vec![met, sent]);
                }
                self.step = Step::Sharing(channel, pair.device);
                Ok(vec![met, Effect::Share])
            }
            Step::Sharing(mut channel, device) => {
                let ledger = match unseal(&mut channel, frame)? {
                    Sealed::Ledger { ledger } => ledger,
                    Sealed::Text { text } if !self.called => {
                        self.step = Step::Writing(channel);
                        return Ok(vec![Effect::Text { from: device, text }]);
                    }
                    _ => return Err(Problem::Damaged),
                };
                let from = device.id.clone();
                let mut effects = vec![Effect::Join { from, ledger }];
                if !self.called {
                    self.step = Step::Sharing(channel, device);
                    effects.push(Effect::Share);
                }
                effects.push(Effect::Done);
                Ok(effects)
            }
            Step::Sent(mut channel) => match unseal(&mut channel, frame)? {
                Sealed::Fate { fate } if fate.is_last_answer() => {
                    Ok(vec![Effect::Fate(fate), Effect::Done])
                }
                Sealed::Fate { fate } if fate.is_answer() => {
                    self.step = Step::Sent(channel);
                    Ok(vec![Effect::Fate(fate)])
                }
                _ => Err(Problem::Damaged),
            },
            // One text for each call.
            Step::Writing(_) => Err(Problem::Damaged),
            Step::Over => Ok(Vec::new()),
        }
    }

    /// Both keys are known: the digits, and the pair they stand for.
    fn compare(&mut self, theirs: [u8; 32], device: Device) -> Result<Effect, Problem> {
        let transcript = self.transcript.hash();
        let secret = self.keys.agree(theirs)?;
        self.step = Step::Comparing {
            channel: Channel::new(&transcript, &secret, self.called),
            pair: Pair {
                device: device.clone(),
                key: derive(&transcript, &secret, "ramble pair"),
                called: self.called,
                known: 0,
                writes: None,
            },
            i_agree: false,
            they_agree: false,
        };
        Ok(Effect::Compare {
            digits: digits(&transcript),
            device,
        })
    }

    fn agree(
        &mut self,
        channel: Channel,
        pair: Pair,
        i_agree: bool,
        they_agree: bool,
        effects: &mut Vec<Effect>,
    ) {
        if !(i_agree && they_agree) {
            self.step = Step::Comparing {
                channel,
                pair,
                i_agree,
                they_agree,
            };
            return;
        }
        self.step = Step::Sharing(channel, pair.device.clone());
        effects.push(Effect::Paired(pair));
        if self.called {
            effects.push(Effect::Share);
        }
    }

    fn channel(&self, theirs: [u8; 32], pair: &[u8; 32]) -> Result<Channel, Problem> {
        let mut secret = self.keys.agree(theirs)?.to_vec();
        secret.extend_from_slice(pair);
        Ok(Channel::new(&self.transcript.hash(), &secret, self.called))
    }

    /// Something said in the open. Both sides add it to the transcript.
    fn say(&mut self, words: &Open) -> Effect {
        let frame = serde_json::to_vec(words).expect("these are plain values");
        self.transcript.add(&frame);
        Effect::Send(frame)
    }

    /// There is one way to write a frame. If there were two, somebody could try
    /// ways to write their last one until the six digits fit.
    fn read(&mut self, frame: &[u8]) -> Result<Open, Problem> {
        #[derive(Deserialize)]
        struct Version {
            v: Option<u32>,
        }
        let version: Version = serde_json::from_slice(frame).map_err(|_| Problem::Damaged)?;
        if version.v.is_some_and(|version| version > VERSION) {
            return Err(Problem::NeedsUpdate);
        }
        let words = serde_json::from_slice(frame).map_err(|_| Problem::Damaged)?;
        if serde_json::to_vec(&words).ok().as_deref() != Some(frame) {
            return Err(Problem::Damaged);
        }
        self.transcript.add(frame);
        Ok(words)
    }
}

fn promise(key: &[u8; 32], nonce: &[u8; 32]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"ramble promise")
        .chain_update(key)
        .chain_update(nonce)
        .finalize()
        .into()
}

fn introduced(device: Device) -> Result<Device, Problem> {
    if !is_id(&device.id) {
        return Err(Problem::Damaged);
    }
    Ok(Device {
        id: device.id,
        name: one_line(&device.name),
        kind: one_word(&device.kind),
    })
}

/// Whether `text` can be the id of a device.
pub(crate) fn is_id(text: &str) -> bool {
    (1..=64).contains(&text.len()) && text.bytes().all(|byte| byte.is_ascii_alphanumeric())
}

/// A name as it is shown and said: one short line, with nothing in it that
/// nobody sees or that turns the words around it.
pub(crate) fn one_line(name: &str) -> String {
    let is_break = |letter: char| letter.is_control() || matches!(letter, '\u{2028}' | '\u{2029}');
    let mut line = String::new();
    for letter in seen(&name.replace(is_break, ""))
        .trim()
        .chars()
        .take(MOST_LETTERS)
    {
        if line.len() + letter.len_utf8() <= LONGEST_NAME {
            line.push(letter);
        }
    }
    line
}

/// The kind of a device, or nothing when it is no word.
pub(crate) fn one_word(kind: &str) -> String {
    let is_word = kind.len() <= 16 && kind.bytes().all(|byte| byte.is_ascii_lowercase());
    if is_word {
        kind.to_string()
    } else {
        String::new()
    }
}

fn seal(channel: &mut Channel, words: &impl Serialize) -> Effect {
    let plain = serde_json::to_vec(words).expect("these are plain values");
    let sealed = channel.seal(&plain);
    if sealed.len() > LONGEST_FRAME {
        return Effect::Failed(Problem::Damaged);
    }
    Effect::Send(sealed)
}

fn unseal(channel: &mut Channel, frame: &[u8]) -> Result<Sealed, Problem> {
    serde_json::from_slice(&channel.open(frame)?).map_err(|_| Problem::Damaged)
}

/// 32 bytes as base64.
mod bytes {
    use base64::prelude::{Engine as _, BASE64_STANDARD};
    use serde::{de::Error, Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(bytes: &[u8; 32], to: S) -> Result<S::Ok, S::Error> {
        to.serialize_str(&BASE64_STANDARD.encode(bytes))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(from: D) -> Result<[u8; 32], D::Error> {
        let text = String::deserialize(from)?;
        BASE64_STANDARD
            .decode(text)
            .ok()
            .and_then(|bytes| bytes.try_into().ok())
            .ok_or_else(|| D::Error::custom("not 32 bytes"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Word;

    fn device(id: &str) -> Device {
        Device {
            id: id.into(),
            name: format!("{id} of a person"),
            kind: "mac".into(),
        }
    }

    fn ledger(id: &str, spoken: &str) -> Ledger {
        let mut ledger = Ledger::default();
        let word = Word {
            spoken: spoken.into(),
            written: spoken.to_uppercase(),
            inflects: true,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        };
        ledger.observe(&[word], None, id, 1);
        ledger
    }

    fn random(seed: u8) -> Randomness {
        std::array::from_fn(|at| seed.wrapping_mul(31).wrapping_add(at as u8))
    }

    /// One side: a conversation, and the device that has it.
    struct Side {
        talk: Conversation,
        me: Device,
        ledger: Ledger,
        pairs: Vec<Pair>,
        open_to_new: bool,
        /// What it was told, without the frames.
        told: Vec<Effect>,
    }

    impl Side {
        fn new(id: &str, spoken: &str, pairs: Vec<Pair>, talk: Conversation) -> Self {
            Self {
                talk,
                me: device(id),
                ledger: ledger(id, spoken),
                open_to_new: pairs.is_empty(),
                pairs,
                told: Vec::new(),
            }
        }

        /// Answers, waiting for somebody to call.
        fn listens(id: &str, spoken: &str, pairs: Vec<Pair>, seed: u8) -> Self {
            Self::new(id, spoken, pairs, Conversation::listen(random(seed)))
        }

        fn hear(&mut self, frame: &[u8]) -> Vec<Effect> {
            let home = Home {
                me: &self.me,
                name: &self.me.id,
                pairs: &self.pairs,
                open_to_new: self.open_to_new,
                chosen: None,
            };
            self.talk.hear(frame, &home)
        }

        /// What was told here since the last look, but for the news that are
        /// not about words.
        fn news(&mut self) -> Vec<Effect> {
            let told = std::mem::take(&mut self.told).into_iter();
            told.filter(|one| !matches!(one, Effect::Tried | Effect::Met(_)))
                .collect()
        }
    }

    fn adds(id: &str, spoken: &str, seed: u8) -> (Side, Vec<Effect>) {
        let (talk, first) = Conversation::pair(&device(id), id, random(seed));
        (Side::new(id, spoken, vec![], talk), first)
    }

    /// `id` calls the phone.
    fn greets(id: &str, spoken: &str, with: &Pair, seed: u8) -> (Side, Vec<Effect>) {
        let (talk, first) = Conversation::greet(with.clone(), "phone", random(seed));
        (Side::new(id, spoken, vec![with.clone()], talk), first)
    }

    /// Carries frames both ways until nobody has anything to say. `wire` may
    /// change a frame on its way.
    fn carry(
        caller: &mut Side,
        listener: &mut Side,
        first: Vec<Effect>,
        from_caller: bool,
        wire: &mut dyn FnMut(&mut Vec<u8>),
    ) {
        let mut waiting: std::collections::VecDeque<_> = first
            .into_iter()
            .map(|effect| (from_caller, effect))
            .collect();
        while let Some((from_caller, effect)) = waiting.pop_front() {
            let (from, to) = if from_caller {
                (&mut *caller, &mut *listener)
            } else {
                (&mut *listener, &mut *caller)
            };
            match effect {
                Effect::Send(mut frame) => {
                    wire(&mut frame);
                    let next = to.hear(&frame);
                    waiting.extend(next.into_iter().map(|effect| (!from_caller, effect)));
                }
                Effect::Share => waiting.push_front((from_caller, from.talk.share(&from.ledger))),
                other => {
                    if let Effect::Join { ledger, .. } = &other {
                        from.ledger.join(ledger);
                    }
                    from.told.push(other);
                }
            }
        }
    }

    /// The pair as the Mac keeps it, as the phone keeps it, and what both were
    /// told after that.
    fn paired() -> (Pair, Pair, Vec<Effect>, Vec<Effect>) {
        let (mut mac, first) = adds("mac", "anna", 1);
        let mut phone = Side::listens("phone", "boris", vec![], 2);
        carry(&mut mac, &mut phone, first, true, &mut |_| {});
        let (on_mac, on_phone) = (mac.news(), phone.news());
        let [Effect::Compare {
            digits: mine,
            device: seen,
        }] = &on_mac[..]
        else {
            panic!("{on_mac:?}")
        };
        let [Effect::Compare { digits, .. }] = &on_phone[..] else {
            panic!("{on_phone:?}")
        };
        assert_eq!(mine, digits);
        assert_eq!((digits.len(), seen), (6, &device("phone")));

        let yes = phone.talk.compared(true);
        carry(&mut mac, &mut phone, yes, false, &mut |_| {});
        assert!(
            mac.told.is_empty() && phone.told.is_empty(),
            "one yes is not enough"
        );
        let yes = mac.talk.compared(true);
        carry(&mut mac, &mut phone, yes, true, &mut |_| {});
        assert!([&mac, &phone]
            .iter()
            .all(|one| matches!(one.talk.step, Step::Over)));
        let (Effect::Paired(with_phone), Effect::Paired(with_mac)) =
            (mac.told.remove(0), phone.told.remove(0))
        else {
            panic!("no pair")
        };
        (with_phone, with_mac, mac.told, phone.told)
    }

    #[test]
    fn two_people_compare_six_digits_and_the_dictionaries_meet() {
        let (with_phone, with_mac, on_mac, on_phone) = paired();
        assert_eq!(with_phone.key, with_mac.key);
        assert_eq!((with_phone.called, with_mac.called), (true, false));
        assert_eq!(with_mac.device, device("mac"));
        let [Effect::Join { from, ledger }, Effect::Done] = &on_mac[..] else {
            panic!("{on_mac:?}")
        };
        assert!(matches!(on_phone[..], [Effect::Join { .. }, Effect::Done]));
        assert_eq!((from.as_str(), ledger.entries.len()), ("phone", 2));
    }

    #[test]
    fn a_known_device_is_greeted_without_a_question() {
        let (with_phone, with_mac, ..) = paired();
        let other = Pair {
            key: [9; 32],
            ..with_mac.clone()
        };
        let (mut mac, first) = greets("mac", "vera", &with_phone, 3);
        let mut phone = Side::listens("phone", "gleb", vec![other, with_mac], 4);
        let mut open = Vec::new();
        carry(&mut mac, &mut phone, first, true, &mut |frame| {
            open.push(frame.clone())
        });
        assert_eq!(mac.told[0], Effect::Met("phone".into()));
        assert_eq!(phone.told[0], Effect::Met("mac".into()));
        for side in [&mut mac, &mut phone] {
            let told = side.news();
            assert!(
                matches!(told[..], [Effect::Join { .. }, Effect::Done]),
                "{told:?}"
            );
            assert_eq!(side.ledger.entries.len(), 2);
        }
        // Nothing on the wire says a word, a name or which device it is.
        for frame in open {
            let text = String::from_utf8_lossy(&frame);
            assert!(!text.contains("vera") && !text.contains("person") && !text.contains("phone"));
        }
    }

    #[test]
    fn a_known_device_is_found_by_a_hint_that_changes_with_its_name() {
        let (with_phone, with_mac, ..) = paired();
        let other = Pair {
            key: [9; 32],
            device: device("other"),
            called: true,
            known: 0,
            writes: None,
        };
        // As the phone says it.
        let hints = Pair::hints(&[other.clone(), with_mac.clone()], "a1b2");
        let pairs = [with_phone.clone(), other.clone()];
        assert_eq!(Pair::find(&pairs, "a1b2", &hints), Some(&with_phone));
        assert_eq!(Pair::find(&pairs, "c3d4", &hints), None);
        assert_eq!(Pair::find(&pairs[1..], "a1b2", &hints), None);
        assert_eq!(Pair::find(&pairs, "a1b2", "é"), None);
        // The phone does not find itself.
        assert_eq!(Pair::find(&[with_mac], "a1b2", &hints), None);
    }

    #[test]
    fn a_stranger_is_not_answered() {
        let (with_phone, ..) = paired();
        for (_, first) in [greets("mac", "", &with_phone, 3), adds("mac", "", 3)] {
            let mut phone = Side::listens("phone", "", vec![], 4);
            phone.open_to_new = false;
            let Effect::Send(frame) = &first[0] else {
                panic!()
            };
            assert_eq!(phone.hear(frame), [Effect::Failed(Problem::Stranger)]);
            assert!(matches!(phone.talk.step, Step::Over));
        }
    }

    #[test]
    fn digits_that_differ_keep_nothing() {
        let (mut mac, first) = adds("mac", "anna", 1);
        let mut phone = Side::listens("phone", "boris", vec![], 2);
        carry(&mut mac, &mut phone, first, true, &mut |_| {});
        (mac.told, phone.told) = (Vec::new(), Vec::new());
        let no = phone.talk.compared(false);
        carry(&mut mac, &mut phone, no, false, &mut |_| {});
        assert_eq!(mac.told, [Effect::Failed(Problem::Refused)]);
        assert_eq!(phone.told, [Effect::Failed(Problem::Refused)]);
        assert!(mac.talk.compared(true).is_empty());
    }

    /// Somebody between the two, with keys of their own on both sides.
    #[test]
    fn somebody_in_the_middle_gives_other_digits() {
        let digits_of = |effects: Vec<Effect>| {
            effects.into_iter().find_map(|effect| match effect {
                Effect::Compare { digits, .. } => Some(digits),
                _ => None,
            })
        };
        let frame = |effects: &[Effect]| match &effects[0] {
            Effect::Send(frame) => frame.clone(),
            other => panic!("{other:?}"),
        };
        let (mut mac, asked) = adds("mac", "", 1);
        let mut as_phone = Side::listens("phone", "", vec![], 5);
        let (mut as_mac, forged) = adds("mac", "", 6);
        let mut phone = Side::listens("phone", "", vec![], 2);

        let key = as_phone.hear(&frame(&asked)).split_off(1);
        let on_mac = digits_of(mac.hear(&frame(&key)));
        let key = phone.hear(&frame(&forged)).split_off(1);
        let shown = as_mac.hear(&frame(&key));
        let on_phone = digits_of(phone.hear(&frame(&shown)));
        assert!(on_mac.is_some() && on_phone.is_some());
        assert_ne!(on_mac, on_phone);
    }

    #[test]
    fn a_frame_changed_on_the_way_ends_the_conversation() {
        let (with_phone, with_mac, ..) = paired();
        for damaged in 0..4 {
            for at in [0.2, 0.5, 0.9] {
                let (mut mac, first) = greets("mac", "vera", &with_phone, 3);
                let mut phone = Side::listens("phone", "gleb", vec![with_mac.clone()], 4);
                let mut count = 0;
                carry(&mut mac, &mut phone, first, true, &mut |frame| {
                    if count == damaged {
                        let at = (frame.len() as f64 * at) as usize;
                        frame[at] ^= 1;
                    }
                    count += 1;
                });
                let failed = |side: &Side| matches!(side.told.last(), Some(Effect::Failed(_)));
                assert!(
                    failed(&mac) || failed(&phone),
                    "frame {damaged}: {:?}",
                    mac.told
                );
            }
        }
    }

    #[test]
    fn a_later_version_asks_for_an_update_and_noise_is_closed() {
        let listener = || Side::listens("phone", "", vec![], 2);
        assert_eq!(
            listener().hear(br#"{"t":"something new","v":2}"#),
            [Effect::Failed(Problem::NeedsUpdate)]
        );
        for noise in [&b""[..], b"GET / HTTP/1.1", b"{}", &[b' '; 4096]] {
            assert_eq!(listener().hear(noise), [Effect::Failed(Problem::Damaged)]);
        }
    }

    /// Until the digits are compared, the other one can be anybody.
    #[test]
    fn a_long_frame_is_heard_only_from_a_known_device() {
        let (mut mac, first) = adds("mac", "", 1);
        let mut phone = Side::listens("phone", "", vec![], 2);
        carry(&mut mac, &mut phone, first, true, &mut |_| {});
        let long = [0; LONGEST_GREETING + 1];
        assert_eq!(phone.hear(&long), [Effect::Failed(Problem::Damaged)]);
    }

    #[test]
    fn a_ledger_that_is_too_long_is_not_sent() {
        let (with_phone, with_mac, ..) = paired();
        let (mut mac, first) = greets("mac", "vera", &with_phone, 3);
        let mut phone = Side::listens("phone", "gleb", vec![with_mac], 4);
        let word = Word {
            spoken: "a".into(),
            written: "b".repeat(LONGEST_FRAME),
            inflects: true,
            no_acoustic_boost: false,
            allows_phonetic_matching: true,
        };
        mac.ledger.entries.values_mut().next().unwrap().word = Some(word);
        carry(&mut mac, &mut phone, first, true, &mut |_| {});
        assert_eq!(mac.told.last(), Some(&Effect::Failed(Problem::Damaged)));
    }

    #[test]
    fn a_name_is_one_short_line() {
        let long = Device {
            name: format!("a\n\u{7}{}", "b".repeat(500)),
            ..device("mac")
        };
        let name = introduced(long).unwrap().name;
        assert!(name.starts_with("ab") && name.len() == MOST_LETTERS);
        assert!(one_line(&"😀".repeat(80)).len() <= LONGEST_NAME);
        // Nothing in it turns the digits beside it around.
        assert_eq!(
            one_line("\u{200b} Mik\u{2019}s \u{202e}M\u{61c}ac\u{2028} 👩\u{200d}💻\u{3164} "),
            "Mik\u{2019}s Mac 👩\u{200d}💻"
        );
        assert_eq!(
            (one_word("iphone"), one_word("<b>")),
            ("iphone".into(), String::new())
        );
        assert!(introduced(Device {
            id: "../x".into(),
            ..device("mac")
        })
        .is_err());
    }
}
