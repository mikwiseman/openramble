//! What two devices say to each other, and in which order.
//!
//! A new pair: the caller sends a promise of its key, the listener sends its
//! key, the caller shows the one it promised. Both screens then show six
//! digits made of everything said. Somebody in the middle would have to choose
//! keys before seeing the other ones, so the digits would match once in a
//! million tries, and each try is in front of the person. When both people say
//! that the digits match, the pair is kept.
//!
//! A known pair: each side shows that it holds the pair's key, over a fresh
//! key for this conversation only. Then the caller sends its ledger, the
//! listener joins it and sends the result back.

use hmac::Mac;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::channel::{derive, digits, tag, Channel, Keys, Problem, Transcript};
use crate::ledger::Ledger;
use crate::LONGEST_FRAME;

const VERSION: u32 = 1;
/// The longest frame before the other side is known.
const LONGEST_GREETING: usize = 2 * 1024;
const LONGEST_NAME: usize = 64;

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
}

impl Pair {
    /// What a device says about this pair to everybody on the network, so that
    /// the other one knows whom to call. It is made with the key they share and
    /// the `name` it goes by today, so it tells nobody else anything.
    fn hint(&self, name: &str) -> String {
        let code = tag(&self.key, "ramble here", &[name.as_bytes()])
            .finalize()
            .into_bytes();
        code[..4].iter().map(|byte| format!("{byte:02x}")).collect()
    }

    /// The hints of all pairs, for a device that goes by `name`.
    pub fn hints(pairs: &[Pair], name: &str) -> String {
        pairs.iter().map(|pair| pair.hint(name)).collect()
    }

    /// Which of `pairs` the device that goes by `name` is, by its hints.
    pub fn find<'a>(pairs: &'a [Pair], name: &str, hints: &str) -> Option<&'a Pair> {
        pairs.iter().find(|pair| {
            let hint = pair.hint(name);
            hints.as_bytes().chunks(8).any(|one| one == hint.as_bytes())
        })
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
    /// Keep the pair.
    Paired(Pair),
    /// Join what the device `from` sent into the ledger of the app.
    Join {
        from: String,
        ledger: Ledger,
    },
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

#[derive(Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Sealed {
    Match,
    Differ,
    Ledger { ledger: Ledger },
}

enum Step {
    /// Waits for the first word of whoever called.
    Listening {
        pairs: Vec<Pair>,
        open_to_new: bool,
    },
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
    /// Waits for the ledger of this device.
    Sharing(Channel, Device),
    Over,
}

/// One conversation, from the side of one device.
pub struct Conversation {
    me: Device,
    keys: Keys,
    nonce: [u8; 32],
    ledger: Ledger,
    called: bool,
    transcript: Transcript,
    step: Step,
}

impl Conversation {
    fn new(me: Device, ledger: Ledger, random: Randomness, called: bool, step: Step) -> Self {
        let (mut key, mut nonce) = ([0; 32], [0; 32]);
        key.copy_from_slice(&random[..32]);
        nonce.copy_from_slice(&random[32..]);
        Self {
            me,
            keys: Keys::new(key),
            nonce,
            ledger,
            called,
            transcript: Transcript::default(),
            step,
        }
    }

    /// Calls a device that is not known yet.
    pub fn pair(me: Device, ledger: Ledger, random: Randomness) -> (Self, Vec<Effect>) {
        let mut this = Self::new(me, ledger, random, true, Step::Promised);
        let first = this.say(&Open::Pair {
            v: VERSION,
            device: this.me.clone(),
            promise: promise(&this.keys.public, &this.nonce),
        });
        (this, vec![first])
    }

    /// Calls a device that is known.
    pub fn greet(
        me: Device,
        with: Pair,
        ledger: Ledger,
        random: Randomness,
    ) -> (Self, Vec<Effect>) {
        let mut this = Self::new(me, ledger, random, true, Step::Over);
        let first = this.say(&Open::Hello {
            v: VERSION,
            key: this.keys.public,
            tag: tag(&with.key, "ramble hello", &[&this.keys.public])
                .finalize()
                .into_bytes()
                .into(),
        });
        this.step = Step::Greeted(with);
        (this, vec![first])
    }

    /// Answers whoever calls. A device that is not known is answered only while
    /// the person is adding one, which is what `open_to_new` says.
    pub fn listen(
        me: Device,
        pairs: Vec<Pair>,
        open_to_new: bool,
        ledger: Ledger,
        random: Randomness,
    ) -> Self {
        let step = Step::Listening { pairs, open_to_new };
        Self::new(me, ledger, random, false, step)
    }

    /// Whether everything is said, so a connection that closes now lost nothing.
    pub fn is_over(&self) -> bool {
        matches!(self.step, Step::Over)
    }

    /// The other device sent `frame`.
    pub fn hear(&mut self, frame: &[u8]) -> Vec<Effect> {
        let limit = match self.step {
            Step::Comparing { .. } | Step::Sharing(..) => LONGEST_FRAME,
            _ => LONGEST_GREETING,
        };
        let step = std::mem::replace(&mut self.step, Step::Over);
        let heard = if frame.len() > limit {
            Err(Problem::Damaged)
        } else {
            self.answer(step, frame)
        };
        heard.unwrap_or_else(|problem| {
            self.step = Step::Over;
            vec![Effect::Failed(problem)]
        })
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

    fn answer(&mut self, step: Step, frame: &[u8]) -> Result<Vec<Effect>, Problem> {
        match step {
            Step::Listening { pairs, open_to_new } => match self.read(frame)? {
                Open::Pair {
                    device, promise, ..
                } if open_to_new => {
                    let device = introduced(device)?;
                    let key = self.say(&Open::Key {
                        v: VERSION,
                        device: self.me.clone(),
                        key: self.keys.public,
                        nonce: self.nonce,
                    });
                    self.step = Step::Waiting { device, promise };
                    Ok(vec![key])
                }
                Open::Hello {
                    key, tag: shown, ..
                } => {
                    let pair = pairs
                        .into_iter()
                        .find(|pair| {
                            tag(&pair.key, "ramble hello", &[&key])
                                .verify_slice(&shown)
                                .is_ok()
                        })
                        .ok_or(Problem::Stranger)?;
                    let answer = self.say(&Open::Hello {
                        v: VERSION,
                        key: self.keys.public,
                        tag: tag(&pair.key, "ramble answer", &[&key, &self.keys.public])
                            .finalize()
                            .into_bytes()
                            .into(),
                    });
                    self.step = Step::Sharing(self.channel(key, &pair.key)?, pair.device);
                    Ok(vec![answer])
                }
                Open::Pair { .. } => Err(Problem::Stranger),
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
                Sealed::Ledger { .. } => Err(Problem::Damaged),
            },
            Step::Greeted(pair) => {
                let Open::Hello {
                    key, tag: shown, ..
                } = self.read(frame)?
                else {
                    return Err(Problem::Damaged);
                };
                tag(&pair.key, "ramble answer", &[&self.keys.public, &key])
                    .verify_slice(&shown)
                    .map_err(|_| Problem::Stranger)?;
                let mut channel = self.channel(key, &pair.key)?;
                let ledger = self.share(&mut channel);
                self.step = Step::Sharing(channel, pair.device);
                Ok(vec![ledger])
            }
            Step::Sharing(mut channel, device) => {
                let Sealed::Ledger { ledger } = unseal(&mut channel, frame)? else {
                    return Err(Problem::Damaged);
                };
                self.ledger.join(&ledger, &self.me.id);
                let from = device.id;
                let mut effects = vec![Effect::Join { from, ledger }];
                if !self.called {
                    effects.push(self.share(&mut channel));
                }
                effects.push(Effect::Done);
                Ok(effects)
            }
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
        mut channel: Channel,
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
        effects.push(Effect::Paired(pair.clone()));
        if self.called {
            effects.push(self.share(&mut channel));
        }
        self.step = Step::Sharing(channel, pair.device);
    }

    fn channel(&self, theirs: [u8; 32], pair: &[u8; 32]) -> Result<Channel, Problem> {
        let mut secret = self.keys.agree(theirs)?.to_vec();
        secret.extend_from_slice(pair);
        Ok(Channel::new(&self.transcript.hash(), &secret, self.called))
    }

    fn share(&self, channel: &mut Channel) -> Effect {
        let ledger = self.ledger.clone();
        seal(channel, &Sealed::Ledger { ledger })
    }

    /// Something said in the open. Both sides add it to the transcript.
    fn say(&mut self, words: &Open) -> Effect {
        let frame = serde_json::to_vec(words).expect("these are plain values");
        self.transcript.add(&frame);
        Effect::Send(frame)
    }

    fn read(&mut self, frame: &[u8]) -> Result<Open, Problem> {
        #[derive(Deserialize)]
        struct Version {
            v: Option<u32>,
        }
        let version: Version = serde_json::from_slice(frame).map_err(|_| Problem::Damaged)?;
        if version.v.is_some_and(|version| version > VERSION) {
            return Err(Problem::NeedsUpdate);
        }
        self.transcript.add(frame);
        serde_json::from_slice(frame).map_err(|_| Problem::Damaged)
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

/// A name is shown on this screen, so it is one short line.
fn introduced(mut device: Device) -> Result<Device, Problem> {
    let is_id = (1..=64).contains(&device.id.len())
        && device.id.bytes().all(|byte| byte.is_ascii_alphanumeric());
    if !is_id {
        return Err(Problem::Damaged);
    }
    device.name = device
        .name
        .chars()
        .filter(|letter| !letter.is_control())
        .take(LONGEST_NAME)
        .collect();
    Ok(device)
}

fn seal(channel: &mut Channel, words: &Sealed) -> Effect {
    let plain = serde_json::to_vec(words).expect("these are plain values");
    Effect::Send(channel.seal(&plain))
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

    /// What each side was told, without the frames.
    #[derive(Default, Debug)]
    struct Told {
        caller: Vec<Effect>,
        listener: Vec<Effect>,
    }

    /// Carries frames both ways until nobody has anything to say. `wire` may
    /// change a frame on its way.
    fn carry(
        caller: &mut Conversation,
        listener: &mut Conversation,
        first: Vec<Effect>,
        from_caller: bool,
        told: &mut Told,
        wire: &mut dyn FnMut(&mut Vec<u8>),
    ) {
        let mut waiting: std::collections::VecDeque<_> = first
            .into_iter()
            .map(|effect| (from_caller, effect))
            .collect();
        while let Some((from_caller, effect)) = waiting.pop_front() {
            match effect {
                Effect::Send(mut frame) => {
                    wire(&mut frame);
                    let to = if from_caller {
                        &mut *listener
                    } else {
                        &mut *caller
                    };
                    let next = to.hear(&frame);
                    waiting.extend(next.into_iter().map(|effect| (!from_caller, effect)));
                }
                other if from_caller => told.caller.push(other),
                other => told.listener.push(other),
            }
        }
    }

    fn paired() -> (Pair, Pair, Told) {
        let (mut mac, first) = Conversation::pair(device("mac"), ledger("mac", "anna"), random(1));
        let mut phone = Conversation::listen(
            device("phone"),
            vec![],
            true,
            ledger("phone", "boris"),
            random(2),
        );
        let mut told = Told::default();
        carry(&mut mac, &mut phone, first, true, &mut told, &mut |_| {});
        let [Effect::Compare {
            digits: on_mac,
            device: seen,
        }] = &told.caller[..]
        else {
            panic!("{told:?}")
        };
        let [Effect::Compare {
            digits: on_phone, ..
        }] = &told.listener[..]
        else {
            panic!("{told:?}")
        };
        assert_eq!(on_mac, on_phone);
        assert_eq!((on_mac.len(), seen), (6, &device("phone")));

        let mut told = Told::default();
        let yes = phone.compared(true);
        carry(&mut mac, &mut phone, yes, false, &mut told, &mut |_| {});
        assert!(
            told.caller.is_empty() && told.listener.is_empty(),
            "one yes is not enough"
        );
        let yes = mac.compared(true);
        carry(&mut mac, &mut phone, yes, true, &mut told, &mut |_| {});
        assert!(mac.is_over() && phone.is_over());
        let (Effect::Paired(with_phone), Effect::Paired(with_mac)) =
            (told.caller.remove(0), told.listener.remove(0))
        else {
            panic!("no pair")
        };
        (with_phone, with_mac, told)
    }

    #[test]
    fn two_people_compare_six_digits_and_the_dictionaries_meet() {
        let (with_phone, with_mac, told) = paired();
        assert_eq!(with_phone.key, with_mac.key);
        assert_eq!(with_mac.device, device("mac"));
        let [Effect::Join {
            from,
            ledger: on_mac,
        }, Effect::Done] = &told.caller[..]
        else {
            panic!("{told:?}")
        };
        let [Effect::Join { .. }, Effect::Done] = &told.listener[..] else {
            panic!("{told:?}")
        };
        assert_eq!((from.as_str(), on_mac.entries.len()), ("phone", 2));
    }

    #[test]
    fn a_known_device_is_greeted_without_a_question() {
        let (with_phone, with_mac, _) = paired();
        let other = Pair {
            key: [9; 32],
            ..with_mac.clone()
        };
        let (mut mac, first) =
            Conversation::greet(device("mac"), with_phone, ledger("mac", "vera"), random(3));
        let mut phone = Conversation::listen(
            device("phone"),
            vec![other, with_mac],
            false,
            ledger("phone", "gleb"),
            random(4),
        );
        let mut told = Told::default();
        let mut open = Vec::new();
        carry(&mut mac, &mut phone, first, true, &mut told, &mut |frame| {
            open.push(frame.clone())
        });
        for side in [&told.caller, &told.listener] {
            assert!(
                matches!(&side[..], [Effect::Join { .. }, Effect::Done]),
                "{told:?}"
            );
        }
        // Nothing on the wire says a word, a name or which device it is.
        for frame in open {
            let text = String::from_utf8_lossy(&frame);
            assert!(!text.contains("vera") && !text.contains("person") && !text.contains("phone"));
        }
    }

    #[test]
    fn a_known_device_is_found_by_a_hint_that_changes_with_its_name() {
        let (with_phone, with_mac, _) = paired();
        let other = Pair {
            key: [9; 32],
            device: device("other"),
        };
        let hints = Pair::hints(&[other.clone(), with_mac], "a1b2");
        let pairs = [with_phone.clone(), other.clone()];
        assert_eq!(Pair::find(&pairs[..1], "a1b2", &hints), Some(&with_phone));
        assert_eq!(Pair::find(&pairs, "c3d4", &hints), None);
        assert_eq!(Pair::find(&pairs[1..], "a1b2", &hints[8..]), None);
        assert_eq!(Pair::find(&pairs, "a1b2", "é"), None);
    }

    #[test]
    fn a_stranger_is_not_answered() {
        let (with_phone, _, _) = paired();
        let forgotten = |first: Vec<Effect>| {
            let mut phone =
                Conversation::listen(device("phone"), vec![], false, Ledger::default(), random(4));
            let Effect::Send(frame) = &first[0] else {
                panic!()
            };
            assert_eq!(phone.hear(frame), [Effect::Failed(Problem::Stranger)]);
            assert!(phone.is_over());
        };
        forgotten(Conversation::greet(device("mac"), with_phone, Ledger::default(), random(3)).1);
        forgotten(Conversation::pair(device("mac"), Ledger::default(), random(3)).1);
    }

    #[test]
    fn digits_that_differ_keep_nothing() {
        let (mut mac, first) = Conversation::pair(device("mac"), ledger("mac", "anna"), random(1));
        let mut phone =
            Conversation::listen(device("phone"), vec![], true, Ledger::default(), random(2));
        carry(
            &mut mac,
            &mut phone,
            first,
            true,
            &mut Told::default(),
            &mut |_| {},
        );
        let mut told = Told::default();
        let no = phone.compared(false);
        carry(&mut mac, &mut phone, no, false, &mut told, &mut |_| {});
        assert_eq!(told.caller, [Effect::Failed(Problem::Refused)]);
        assert_eq!(told.listener, [Effect::Failed(Problem::Refused)]);
        assert!(mac.compared(true).is_empty());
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
        let (mut mac, asked) = Conversation::pair(device("mac"), Ledger::default(), random(1));
        let mut as_phone =
            Conversation::listen(device("phone"), vec![], true, Ledger::default(), random(5));
        let (mut as_mac, forged) = Conversation::pair(device("mac"), Ledger::default(), random(6));
        let mut phone =
            Conversation::listen(device("phone"), vec![], true, Ledger::default(), random(2));

        let key = as_phone.hear(&frame(&asked));
        let on_mac = digits_of(mac.hear(&frame(&key)));
        let key = phone.hear(&frame(&forged));
        let shown = as_mac.hear(&frame(&key));
        let on_phone = digits_of(phone.hear(&frame(&shown)));
        assert!(on_mac.is_some() && on_phone.is_some());
        assert_ne!(on_mac, on_phone);
    }

    #[test]
    fn a_frame_changed_on_the_way_ends_the_conversation() {
        let (with_phone, with_mac, _) = paired();
        for damaged in 0..4 {
            for at in [0.2, 0.5, 0.9] {
                let (mut mac, first) = Conversation::greet(
                    device("mac"),
                    with_phone.clone(),
                    ledger("mac", "vera"),
                    random(3),
                );
                let mut phone = Conversation::listen(
                    device("phone"),
                    vec![with_mac.clone()],
                    false,
                    ledger("phone", "gleb"),
                    random(4),
                );
                let (mut told, mut count) = (Told::default(), 0);
                carry(&mut mac, &mut phone, first, true, &mut told, &mut |frame| {
                    if count == damaged {
                        let at = (frame.len() as f64 * at) as usize;
                        frame[at] ^= 1;
                    }
                    count += 1;
                });
                let failed = |side: &[Effect]| matches!(side.last(), Some(Effect::Failed(_)));
                assert!(
                    failed(&told.caller) || failed(&told.listener),
                    "frame {damaged}: {told:?}"
                );
            }
        }
    }

    #[test]
    fn a_later_version_asks_for_an_update_and_noise_is_closed() {
        let listener =
            || Conversation::listen(device("phone"), vec![], true, Ledger::default(), random(2));
        assert_eq!(
            listener().hear(br#"{"t":"something new","v":2}"#),
            [Effect::Failed(Problem::NeedsUpdate)]
        );
        for noise in [&b""[..], b"GET / HTTP/1.1", b"{}", &[b' '; 4096]] {
            assert_eq!(listener().hear(noise), [Effect::Failed(Problem::Damaged)]);
        }
    }

    #[test]
    fn a_name_is_one_short_line() {
        let long = Device {
            name: format!("a\n\u{7}{}", "b".repeat(500)),
            ..device("mac")
        };
        let name = introduced(long).unwrap().name;
        assert!(name.starts_with("ab") && name.len() == LONGEST_NAME);
        assert!(introduced(Device {
            id: "../x".into(),
            ..device("mac")
        })
        .is_err());
    }
}
