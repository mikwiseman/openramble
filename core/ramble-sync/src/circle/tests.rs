use super::*;
use std::collections::VecDeque;

/// A device with its app, as far as the circle can tell.
struct App {
    circle: Circle,
    here: Here,
    seed: u64,
    /// The name it goes by, and what it says with it.
    said: Option<(String, BTreeMap<String, String>)>,
    saved: Book,
    calls_received: i64,
    /// The other end of each call.
    lines: BTreeMap<i64, (usize, i64)>,
    /// What was written where the cursor is, with who sent it, and what the
    /// app says became of it. Nothing while it is still at it.
    typed: Vec<(String, String)>,
    lands: Option<Fate>,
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

    fn new(name: &str, seed: u64, words: &[(&str, &str)], takes: u64) -> Self {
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
            typed: Vec::new(),
            lands: Some(Fate::Written),
        }
    }

    /// Something happens on this device alone, and nobody carries out what
    /// comes of it.
    fn hears(&mut self, event: Event) -> Vec<Effect> {
        self.here.now += 1;
        let (here, seed) = (self.here.clone(), &mut self.seed);
        let effects = self.circle.on(event, &here, &mut |bytes| {
            for byte in bytes {
                *seed = seed
                    .wrapping_mul(6_364_136_223_846_793_005)
                    .wrapping_add(1_442_695_040_888_963_407);
                *byte = (*seed >> 56) as u8;
            }
        });
        // An app that stops between the two would otherwise find words missing
        // that it was told about, and take them out everywhere.
        let first = |is_it: fn(&Effect) -> bool| effects.iter().position(is_it);
        if let Some(writes) = first(|one| matches!(one, Effect::Write { .. })) {
            assert!(first(|one| *one == Effect::Save).is_none_or(|saves| writes < saves));
        }
        effects
    }

    fn id(&self) -> &str {
        &self.circle.book().me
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
        for effect in self.apps[at].hears(event) {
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
                for (other, call) in std::mem::take(&mut self.apps[at].lines).into_values() {
                    self.apps[other].lines.remove(&call);
                    self.ahead.push_back((other, Event::Closed { call }));
                }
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
            Effect::Hang { call } | Effect::Cut { call } => {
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
            Effect::Type { call, name, text } => {
                self.apps[at].typed.push((name, text));
                if let Some(fate) = self.apps[at].lands {
                    self.ahead.push_back((at, Event::Typed { call, fate }));
                }
            }
            Effect::Wait { .. } | Effect::Show | Effect::Again { .. } => {}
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

// Somebody else on the same network, who speaks the protocol by hand.

/// What a caller says first and last while a device is added.
fn a_strangers_words(nonce: u8) -> (Vec<u8>, String) {
    use crate::channel::Keys;
    use base64::prelude::{Engine as _, BASE64_STANDARD};
    use sha2::{Digest, Sha256};
    let (key, nonce) = (Keys::new([7; 32]).public, [nonce; 32]);
    let promise = Sha256::new()
        .chain_update(b"ramble promise")
        .chain_update(key)
        .chain_update(nonce)
        .finalize();
    let [promise, key, nonce] =
        [&promise[..], &key[..], &nonce[..]].map(|bytes| BASE64_STANDARD.encode(bytes));
    let device = r#"{"id":"abc","name":"lap","kind":"linux"}"#;
    let first =
        format!(r#"{{"t":"pair","v":1,"from":"abc","device":{device},"promise":"{promise}"}}"#);
    let last = format!(r#"{{"t":"shown","key":"{key}","nonce":"{nonce}"}}"#);
    (first.into_bytes(), last)
}

fn sends(effects: &[Effect]) -> Vec<Vec<u8>> {
    let frames = effects.iter().filter_map(|effect| match effect {
        Effect::Send { frame, .. } => Some(frame.clone()),
        _ => None,
    });
    frames.collect()
}

/// Whoever may write the last open frame in more than one way can try ways
/// until the digits are the ones they need.
#[test]
fn there_is_one_way_to_write_a_frame() {
    let question = |last: &dyn Fn(String) -> String| {
        let mut lap = two().apps.remove(1);
        lap.hears(Event::Adding { adding: true });
        let (first, shown) = a_strangers_words(1);
        lap.hears(Event::Called { call: 1 });
        let frame = first;
        assert_eq!(sends(&lap.hears(Event::Heard { call: 1, frame })).len(), 1);
        let frame = last(shown).into_bytes();
        lap.hears(Event::Heard { call: 1, frame });
        lap.circle.view().asking
    };
    assert!(question(&|shown| shown).is_some());
    let others: [&dyn Fn(String) -> String; 4] = [
        &|shown| format!("{shown} "),
        &|shown| shown.replace(r#"","n"#, r#"", "n"#),
        &|shown| shown.replace('}', r#","x":1}"#),
        &|shown| shown.replace("nonce", r"nonc\u0065"),
    ];
    for other in others {
        assert_eq!(question(other), None);
    }
}

/// A caller knows the digits before this screen shows them, so one who does
/// not like them can go away and call again. Nobody would see it.
#[test]
fn a_stranger_has_few_tries_and_the_person_sees_it() {
    let mut lap = two().apps.remove(1);
    let mut calls = 0;
    let mut tries = |lap: &mut App| {
        (0..20)
            .filter(|nonce| {
                calls += 1;
                let (call, frame) = (calls, a_strangers_words(*nonce).0);
                lap.hears(Event::Called { call });
                let answer = lap.hears(Event::Heard { call, frame });
                lap.hears(Event::Closed { call });
                !sends(&answer).is_empty()
            })
            .count()
    };
    lap.hears(Event::Adding { adding: true });
    assert_eq!(tries(&mut lap), 5);
    let view = lap.circle.view();
    assert_eq!((view.adding, view.problem), (false, Some(Trouble::Lost)));
    lap.hears(Event::Adding { adding: true });
    assert_eq!(tries(&mut lap), 5, "the person tried again");
}

#[test]
fn nobody_is_asked_after_a_change_of_mind() {
    let mut home = two();
    home.add(0, 1);
    let lap = &mut home.apps[1];
    let (first, shown) = a_strangers_words(1);
    lap.hears(Event::Adding { adding: true });
    lap.hears(Event::Called { call: 90 });
    lap.hears(Event::Called { call: 91 });
    lap.hears(Event::Heard {
        call: 90,
        frame: first.clone(),
    });
    lap.hears(Event::Adding { adding: false });
    let (call, frame) = (91, first);
    assert!(sends(&lap.hears(Event::Heard { call, frame })).is_empty());
    let (call, frame) = (90, shown.into_bytes());
    lap.hears(Event::Heard { call, frame });
    assert!(lap.circle.view().asking.is_none());
}

/// The first frame that `at` says to the other device.
fn greeting(home: &mut Home, at: usize) -> Vec<u8> {
    sends(&home.apps[at].hears(Event::Changed)).remove(0)
}

#[test]
fn a_device_does_not_take_itself_for_the_other_one() {
    let mut home = two();
    home.add(0, 1);
    let frame = greeting(&mut home, 0);
    let desk = &mut home.apps[0];
    desk.hears(Event::Called { call: 90 });
    assert!(sends(&desk.hears(Event::Heard { call: 90, frame })).is_empty());

    // A copy of this device, or the same one started twice, is no other device.
    let text = desk.said.clone().unwrap().1;
    let mut copy = App::new("desk", 9, &[], 0);
    copy.circle = Circle::new(desk.circle.book().clone(), "desk", "linux");
    copy.hears(Event::Start);
    let name = "desk again".to_string();
    assert!(sends(&copy.hears(Event::Found { name, text })).is_empty());
}

/// Somebody who heard a greeting at home may say it again somewhere else, to
/// learn whether the same device is there.
#[test]
fn an_old_greeting_is_not_answered_at_another_time() {
    let mut home = two();
    home.add(0, 1);
    let frame = greeting(&mut home, 0);
    let lap = &mut home.apps[1];
    lap.hears(Event::Stop);
    lap.hears(Event::Start);
    lap.hears(Event::Called { call: 90 });
    assert!(sends(&lap.hears(Event::Heard { call: 90, frame })).is_empty());
}

#[test]
fn a_change_made_alone_keeps_its_time() {
    let mut home = two();
    home.add(0, 1);
    home.tell(0, Event::Stop);
    home.tell(1, Event::Stop);
    // The first one is changed on Monday, the second one on Tuesday.
    home.apps[0].here.now = 1_000_000;
    home.apps[0].writes(&[("anna", "Monday"), ("vai vai", "WaiWai")]);
    home.tell(0, Event::Changed);
    home.apps[1].here.now = 2_000_000;
    home.apps[1].writes(&[("anna", "Tuesday"), ("vai vai", "WaiWai")]);
    home.tell(1, Event::Changed);
    for (at, now) in [(0, 3_000_000), (1, 3_000_000)] {
        home.apps[at].here.now = now;
        home.tell(at, Event::Start);
    }
    for at in [0, 1] {
        assert_eq!(home.apps[at].written(), ["Tuesday", "WaiWai"]);
    }
}

#[test]
fn a_forgotten_device_is_cut_off_in_the_middle_of_a_talk() {
    let mut home = two();
    home.apps.push(App::new("phone", 3, &[], 1));
    home.add(0, 1);
    home.add(0, 2);
    let id = home.apps[1].id().to_string();
    let frame = greeting(&mut home, 1);
    let desk = &mut home.apps[0];
    desk.hears(Event::Called { call: 90 });
    assert_eq!(
        sends(&desk.hears(Event::Heard { call: 90, frame })).len(),
        1
    );
    let effects = desk.hears(Event::Forget { id: id.clone() });
    assert!(effects.contains(&Effect::Hang { call: 90 }));
    assert!(!desk.circle.book().met.contains_key(&id));
}

#[test]
fn a_device_that_is_not_reached_is_called_again_less_and_less_often() {
    let mut home = two();
    home.add(0, 1);
    let desk = &mut home.apps[0];
    let mut waits = Vec::new();
    for _ in 0..9 {
        let calls: Vec<_> = desk
            .hears(Event::Changed)
            .into_iter()
            .filter_map(|effect| match effect {
                Effect::Call { call, .. } => Some(call),
                _ => None,
            })
            .collect();
        for call in calls {
            waits.extend(
                desk.hears(Event::Closed { call })
                    .into_iter()
                    .filter_map(|effect| match effect {
                        Effect::Again { seconds } => Some(seconds),
                        _ => None,
                    }),
            );
        }
    }
    let minutes: Vec<_> = waits.iter().map(|wait| wait / 60).collect();
    assert_eq!(minutes, [1, 2, 4, 8, 16, 32, 64, 64, 64]);
    // Once it was reached, it begins with a minute again.
    home.tell(0, Event::Changed);
    let desk = &mut home.apps[0];
    desk.hears(Event::Changed);
    let call = desk.circle.made;
    let after = desk.hears(Event::Closed { call });
    assert_eq!(after, [Effect::Again { seconds: 60 }]);
}

#[test]
fn a_computer_that_is_never_switched_off_takes_another_name() {
    let mut home = two();
    home.add(0, 1);
    let name = |home: &Home| home.apps[0].said.clone().unwrap().0;
    let first = name(&home);
    home.tell(0, Event::Changed);
    assert_eq!(name(&home), first);
    home.apps[0].here.now += SAME_NAME_FOR;
    home.apps[0].writes(&[("anna", "Anya")]);
    home.tell(0, Event::Changed);
    assert_ne!(name(&home), first);
    assert_eq!(home.apps[1].written(), ["Anya"], "and is found again");
}

#[test]
fn the_network_comes_back_by_itself() {
    let mut home = two();
    home.add(0, 1);
    let desk = &mut home.apps[0];
    let effects = desk.hears(Event::NoNetwork);
    assert!(effects.contains(&Effect::Close) && effects.contains(&Effect::Again { seconds: 60 }));
    let effects = desk.hears(Event::Changed);
    assert!(matches!(
        effects[..],
        [Effect::Open { .. }, Effect::Announce { .. }]
    ));
    // Not on a phone that has left the screen.
    desk.hears(Event::Stop);
    desk.writes(&[("anna", "Anya")]);
    assert_eq!(desk.hears(Event::Changed), [Effect::Save]);
}

#[test]
fn what_a_known_device_says_is_repeated_by_others_and_leads_to_few_calls() {
    let mut home = two();
    home.add(0, 1);
    let text = home.apps[1].said.clone().unwrap().1;
    let desk = &mut home.apps[0];
    let calls: usize = (0..1_000)
        .map(|at| {
            let (name, text) = (format!("copy {at}"), text.clone());
            let effects = desk.hears(Event::Found { name, text });
            sends(&effects).len()
        })
        .sum();
    assert_eq!(calls, MOST_CALLS);
    for at in 0..1_000 {
        let text = BTreeMap::from([("i".to_string(), format!("{at}"))]);
        let name = format!("stranger {at}");
        desk.hears(Event::Found { name, text });
    }
    assert_eq!(desk.circle.found.len(), 2 * MOST_FOUND);
}

/// Three devices, of which the first and the last do not know each other. They
/// come and go, break down, change words and count dictations. In the end all
/// have the last thing that was said about each word, and every dictation once.
#[test]
fn devices_that_come_and_go_end_up_the_same() {
    let mut seed = 5u64;
    let mut chance = |end: u64| {
        seed = seed
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        ((seed >> 33) % end) as usize
    };
    for turn in 0..6 {
        let mut home = two();
        home.apps[0].writes(&[]);
        home.apps[1].writes(&[]);
        home.apps.push(App::new("phone", 3 + turn, &[], 0));
        home.add(0, 1);
        home.add(1, 2);
        let mut last: BTreeMap<&str, Option<String>> = BTreeMap::new();
        let mut words = 120;
        let mut now = 10_000;
        for step in 0..60 {
            now += 1_000;
            home.apps.iter_mut().for_each(|app| app.here.now = now);
            let at = chance(3);
            match chance(6) {
                0 => drop(home.tell(at, Event::Stop)),
                1 => drop(home.tell(at, Event::Start)),
                2 => {
                    // It breaks down, and starts with what was saved.
                    let app = &mut home.apps[at];
                    let name = app.said.take().map(|(name, _)| name);
                    app.circle = Circle::new(app.saved.clone(), "again", "linux");
                    app.lines.clear();
                    for other in (0..3).filter(|other| *other != at) {
                        if let Some(name) = name.clone() {
                            home.tell(other, Event::Gone { name });
                        }
                    }
                }
                3 => {
                    let count = 1 + chance(20) as u64;
                    let numbers = &mut home.apps[at].here.numbers;
                    numbers.record_take(count, 1.0, 20_261_220 + chance(3) as u32);
                    words += count;
                    home.tell(at, Event::Changed);
                }
                _ => {
                    let said = ["a", "b", "c", "d"][chance(4)];
                    let list = home.apps[at].here.words.as_mut().unwrap();
                    let had = list.len();
                    list.retain(|word| word.spoken != said);
                    let is = (chance(3) > 0).then(|| format!("{said}{step}"));
                    list.extend(is.iter().map(|is| word(said, is)));
                    // Nobody takes out a word that is not in front of them.
                    if is.is_some() || list.len() < had {
                        last.insert(said, is);
                    }
                    home.tell(at, Event::Changed);
                }
            }
        }
        for at in [0, 1, 2, 0] {
            home.tell(at, Event::Stop);
            home.tell(at, Event::Start);
        }
        let last: Vec<_> = last.values().flatten().collect();
        for at in 0..3 {
            assert_eq!(home.apps[at].written(), last, "turn {turn}, device {at}");
            assert_eq!(home.numbers(at), words, "turn {turn}, device {at}");
        }
    }
}

/// Three devices, each of which knows the two others.
fn three() -> Home {
    let mut home = two();
    home.apps.push(App::new("phone", 3, &[("li", "Li")], 1));
    home.add(0, 1);
    home.add(0, 2);
    home.add(1, 2);
    home
}

impl Home {
    fn knows(&self, one: usize, other: usize) -> bool {
        let devices = self.apps[one].circle.view().devices;
        let id = self.apps[other].id();
        devices.iter().any(|known| known.device.id == id)
    }

    fn forget(&mut self, one: usize, other: usize) {
        let id = self.apps[other].id().to_string();
        self.tell(one, Event::Forget { id });
    }

    /// So many milliseconds pass, and every app that was asked to come back
    /// does.
    fn pass(&mut self, time: u64) {
        for app in &mut self.apps {
            app.here.now += time;
        }
        for at in 0..self.apps.len() {
            if self.apps[at].said.is_some() {
                self.tell(at, Event::Changed);
            }
        }
    }
}

#[test]
fn a_lost_phone_is_forgotten_on_one_computer_and_the_others_follow() {
    let mut home = three();
    home.forget(0, 2);
    assert!(home.knows(1, 2), "a slip can still be made good");
    let mut seconds = home.apps[0].hears(Event::Changed);
    seconds.retain(|one| matches!(one, Effect::Again { .. }));
    assert_eq!(seconds, [Effect::Again { seconds: 600 }]);
    home.pass(TOLD_AFTER);
    assert!(!home.knows(1, 2) && home.knows(1, 0) && home.knows(0, 1));
    assert!(home.apps[0].saved.forgotten.is_empty());

    // Whatever the phone says, nobody listens, and it stays out.
    home.apps[2].writes(&[("li", "Gone")]);
    for _ in 0..3 {
        home.tell(2, Event::Changed);
        home.pass(TOLD_AFTER);
    }
    for at in [0, 1] {
        assert_eq!(
            home.apps[at].written(),
            ["Anna", "Kubernetes", "Li", "WaiWai"]
        );
        assert_eq!(home.numbers(at), 130, "what was said on it stays counted");
        assert!(!home.knows(at, 2));
    }

    // Found again, it is added with six digits, and nobody takes it out again.
    home.add(2, 1);
    home.pass(TOLD_AFTER);
    home.pass(TOLD_AFTER);
    assert!(home.knows(1, 2) && home.knows(2, 1) && !home.knows(0, 2));
    // A device that hears of the old removal only now from the phone itself.
    home.apps.push(App::new("new", 4, &[], 0));
    home.add(3, 2);
    home.pass(TOLD_AFTER);
    assert!(home.knows(3, 2) && home.knows(2, 3));
    // It can be lost a second time.
    home.forget(1, 2);
    home.pass(TOLD_AFTER);
    assert!(!home.knows(1, 2));
    home.add(3, 0);
    home.pass(TOLD_AFTER);
    assert!(!home.knows(3, 2) && home.knows(3, 0));
}

/// Whoever gives a phone away forgets everything on it. The others stay
/// together.
#[test]
fn a_phone_that_forgets_everybody_takes_nobody_from_the_others() {
    let mut home = three();
    home.forget(2, 0);
    home.forget(2, 1);
    home.pass(TOLD_AFTER);
    home.pass(TOLD_AFTER);
    assert!(home.knows(0, 1) && home.knows(1, 0));
    assert!(home.apps[2].saved.forgotten.is_empty());
    assert!(home.apps[2].saved.ledger.gone.is_empty());
}

#[test]
fn a_slip_is_made_good_with_six_digits_and_nobody_hears_of_it() {
    let mut home = three();
    home.forget(0, 2);
    home.add(0, 2);
    home.pass(TOLD_AFTER);
    assert!(home.knows(0, 2) && home.knows(1, 2) && home.knows(2, 1));
}

/// A lost phone can do on the others what its owner could. What it cannot do
/// is come back, and the list of each device says whom it still talks to.
#[test]
fn a_lost_phone_that_forgets_the_others_first_is_still_shown() {
    let mut home = three();
    home.forget(2, 0);
    home.pass(TOLD_AFTER);
    assert!(!home.knows(1, 0) && home.knows(1, 2));
    home.forget(1, 2);
    home.pass(TOLD_AFTER);
    assert!(!home.knows(1, 2));
    home.add(0, 1);
    assert!(home.knows(0, 2), "nobody has said so here");
    home.forget(0, 2);
    home.pass(TOLD_AFTER);
    home.tell(2, Event::Changed);
    assert!(home.knows(0, 1) && home.knows(1, 0));
    assert!(!home.knows(0, 2) && !home.knows(1, 2));
}

#[test]
fn two_devices_that_forget_each_other_stay_apart() {
    let mut home = three();
    home.forget(0, 1);
    home.forget(1, 0);
    home.pass(TOLD_AFTER);
    home.pass(TOLD_AFTER);
    assert!(!home.knows(0, 1) && !home.knows(1, 0));
    let left = [0, 1].map(|at| home.knows(2, at));
    assert!(left == [true, false] || left == [false, true], "{left:?}");
}

#[test]
fn a_device_that_was_away_for_a_year_hears_of_it_at_the_next_meeting() {
    let mut home = three();
    // Its clock is wrong, too.
    home.apps[1].here.now = 90_000_000_000_000;
    home.tell(1, Event::Stop);
    home.forget(0, 2);
    home.pass(TOLD_AFTER);
    home.pass(365 * 24 * 60 * 60 * 1_000);
    home.apps[1].here.now = 5;
    assert!(home.knows(1, 2));
    home.tell(1, Event::Start);
    assert!(!home.knows(1, 2) && home.knows(1, 0));
}

/// Two people press at the same moment, and what each device hears arrives in
/// any order that a network can bring it in.
#[test]
fn two_devices_that_choose_each_other_at_once_show_the_same_digits() {
    let mut chance = 7u64;
    let mut below = |end: usize| {
        chance = chance
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        (chance >> 33) as usize % end
    };
    for turn in 0..40 {
        let mut home = two();
        home.apps[0].seed += 10 * turn;
        for at in [0, 1] {
            home.tell(at, Event::Adding { adding: true });
        }
        let name = |home: &Home, at: usize| home.apps[at].said.clone().unwrap().0;
        for (at, other) in [(0, 1), (1, 0)] {
            let id = name(&home, other);
            home.ahead.push_back((at, Event::Add { id }));
        }
        while !home.ahead.is_empty() {
            // What one call brings stays in order.
            let call = |event: &Event| match event {
                Event::Called { call } | Event::Heard { call, .. } | Event::Closed { call } => {
                    Some(*call)
                }
                _ => None,
            };
            let next = below(home.ahead.len());
            let line = (home.ahead[next].0, call(&home.ahead[next].1));
            let is_first = |(at, event): &(usize, Event)| (*at, call(event)) == line;
            let first = home.ahead.iter().position(is_first).unwrap();
            let (at, event) = home.ahead.remove(first).unwrap();
            home.step(at, event);
            let problem = home.apps[at].circle.view().problem;
            assert_eq!(problem, None, "turn {turn}, device {at}");
        }
        let digits = [0, 1].map(|at| home.apps[at].circle.view().asking.unwrap().digits);
        assert_eq!(digits[0], digits[1], "turn {turn}");
        home.tell(0, Event::Compared { same: true });
        home.tell(1, Event::Compared { same: true });
        assert!(home.knows(0, 1) && home.knows(1, 0));
        assert_eq!(home.apps[0].written(), home.apps[1].written());
        for app in &home.apps {
            assert!(app.circle.calls.is_empty() && app.circle.chosen.is_none());
        }
    }
}

#[test]
fn a_second_click_changes_nothing_and_another_choice_replaces_the_first() {
    let mut home = two();
    home.apps.push(App::new("phone", 3, &[], 0));
    for at in 0..3 {
        home.tell(at, Event::Adding { adding: true });
    }
    let id = |home: &Home, at: usize| home.apps[at].said.clone().unwrap().0;
    let (lap, phone) = (id(&home, 1), id(&home, 2));
    let first = home.apps[0].hears(Event::Add { id: lap.clone() });
    assert_eq!(sends(&first).len(), 1);
    assert!(home.apps[0].hears(Event::Add { id: lap }).is_empty());
    let other = home.apps[0].hears(Event::Add { id: phone });
    assert!(matches!(other[0], Effect::Hang { call: -1 }));
    // The first one closes, and that is not what the person waits for.
    home.apps[0].hears(Event::Closed { call: -1 });
    assert!(home.apps[0].circle.view().problem.is_none());
    // Somebody else who asks meanwhile is not answered.
    let (frame, _) = a_strangers_words(1);
    home.apps[0].hears(Event::Called { call: 1 });
    let answer = home.apps[0].hears(Event::Heard { call: 1, frame });
    assert!(sends(&answer).is_empty());
}

/// Eight can be let in. Somebody who opens many calls and says nothing does
/// not keep a known device out, or the one whose digits are on the screen.
#[test]
fn silent_strangers_make_room() {
    let mut home = two();
    home.add(0, 1);
    let frame = greeting(&mut home, 1);
    let desk = &mut home.apps[0];
    desk.hears(Event::Adding { adding: true });
    let (first, shown) = a_strangers_words(1);
    desk.hears(Event::Called { call: 100 });
    let (call, last) = (100, shown.into_bytes());
    desk.hears(Event::Heard { call, frame: first });
    desk.hears(Event::Heard { call, frame: last });
    assert!(desk.circle.view().asking.is_some());
    desk.hears(Event::Called { call: 101 });
    let answer = desk.hears(Event::Heard { call: 101, frame });
    assert_eq!(sends(&answer).len(), 1);
    let cut: Vec<_> = (200..300)
        .flat_map(|call| desk.hears(Event::Called { call }))
        .filter_map(|effect| match effect {
            Effect::Cut { call } => Some(call),
            _ => None,
        })
        .collect();
    assert_eq!(cut, (200..294).collect::<Vec<_>>());
    assert_eq!(desk.circle.calls.len(), 8);
}

/// Each device counts what is said on it, whatever happens to the files.
#[test]
fn every_dictation_counts_once() {
    let day = 20_261_201;
    let say = |home: &mut Home, at: usize, words: u64, day: u32| {
        home.apps[at].here.numbers.record_take(words, 1.0, day);
        home.tell(at, Event::Changed);
    };
    let mut home = two();
    home.apps[0].here.numbers = RambleStats::default();
    home.apps[1].here.numbers = RambleStats::default();
    say(&mut home, 0, 500, day);
    say(&mut home, 1, 300, day);
    home.add(0, 1);
    say(&mut home, 1, 40, day + 1);
    let all = |home: &Home, words: u64| {
        for at in 0..home.apps.len() {
            assert_eq!(home.numbers(at), words, "device {at}");
        }
    };
    all(&home, 840);

    // Forgotten, used alone, and added again.
    home.forget(0, 1);
    home.forget(1, 0);
    say(&mut home, 1, 60, day + 1);
    home.add(1, 0);
    all(&home, 900);

    // A new phone that was set up from the backup of the old one. The list of
    // devices is not in a backup. Both are used for a while.
    let mut new = App::new("new phone", 9, &[], 0);
    new.here.numbers = home.apps[1].here.numbers.clone();
    home.apps.push(new);
    say(&mut home, 2, 7, day + 2);
    say(&mut home, 1, 3, day + 3);
    home.add(2, 0);
    all(&home, 910);
    say(&mut home, 2, 5, day + 3);
    all(&home, 915);

    // A whole computer that was copied, with its list of devices.
    let mut copy = App::new("copy", 11, &[], 0);
    copy.circle = Circle::new(home.apps[0].saved.clone(), "copy", "linux");
    copy.here = home.apps[0].here.clone();
    home.apps.push(copy);
    say(&mut home, 0, 20, day + 4);
    home.tell(3, Event::Start);
    all(&home, 935);
    say(&mut home, 3, 10, day + 4);
    say(&mut home, 0, 4, day + 4);
    say(&mut home, 3, 1, day + 5);
    all(&home, 950);

    // The file with the numbers is lost, or put back to an older day.
    home.apps[1].here.numbers = RambleStats::default();
    home.tell(1, Event::Changed);
    all(&home, 950);
    say(&mut home, 1, 2, day + 5);
    say(&mut home, 1, 2, day + 1);
    all(&home, 954);
    // Only what happened tells a device apart from its older self: at rest no
    // new names are made.
    let names = home.apps[0].saved.ledger.numbers.len();
    for _ in 0..5 {
        home.pass(1);
    }
    assert_eq!(home.apps[0].saved.ledger.numbers.len(), names);
}

/// A phone and a computer that know each other. The computer can write.
fn phone_and_desk() -> Home {
    let mut home = two();
    let desk = App::new("desk", 1, &[], 0);
    home.apps[0].circle = desk.circle.takes_texts();
    home.add(0, 1);
    home
}

impl Home {
    /// The lap sends `text` to the desk. Returns what it hears.
    fn send(&mut self, text: &str) -> Option<Fate> {
        let id = self.apps[1].circle.view().devices[0].device.id.clone();
        let text = text.to_string();
        let view = self.tell(1, Event::Write { id, text });
        view.sent.map(|sent| sent.fate)
    }

    fn allow(&mut self, allow: bool) -> Option<Fate> {
        let id = self.apps[1].id().to_string();
        self.tell(0, Event::Allow { id, allow });
        self.fate()
    }

    fn fate(&self) -> Option<Fate> {
        self.apps[1].circle.view().sent.map(|sent| sent.fate)
    }

    fn typed(&self) -> Vec<&str> {
        self.apps[0].typed.iter().map(|(_, text)| &**text).collect()
    }

    /// The lap sends `text` as nobody but a changed one would: as it is, and
    /// without waiting for the one before. Returns its call.
    fn send_raw(&mut self, text: &str) -> i64 {
        let pair = self.apps[1].saved.pairs[0].clone();
        let there = self.apps[0].said.clone().unwrap().0;
        let app = &mut self.apps[1];
        app.circle.made -= 1;
        let call = app.circle.made;
        let mut random = [9; 64];
        random[0] = call as u8;
        let (talk, first) = Conversation::write(pair, &there, text.into(), random);
        let mut new = Call::new(talk, None, false);
        new.is_text = true;
        app.circle.calls.insert(call, new);
        self.carry(1, Effect::Call { call, name: there });
        for one in first {
            if let conversation::Effect::Send(frame) = one {
                self.carry(1, Effect::Send { call, frame });
            }
        }
        self.tell(1, Event::Changed);
        call
    }
}

#[test]
fn a_text_is_written_there_after_one_yes_and_from_then_on() {
    let mut home = phone_and_desk();
    assert!(
        home.apps[1].circle.view().devices[0].takes,
        "it can be sent"
    );
    assert_eq!(home.send("Hello.\nI am late.\n"), Some(Fate::Asks));
    let view = home.apps[0].circle.view();
    assert_eq!(view.wish.unwrap().name, "lap");
    assert!(home.typed().is_empty(), "nothing before the yes");
    assert_eq!(home.allow(true), Some(Fate::Written));
    assert_eq!(home.typed(), ["Hello. I am late."]);
    assert_eq!(home.apps[0].typed[0].0, "lap");
    assert!(home.apps[0].circle.view().wish.is_none());

    // The yes is kept, and only for this device.
    let saved = home.apps[0].saved.clone();
    assert_eq!(saved.pairs[0].writes, Some(true));
    assert_eq!(home.send("Again."), Some(Fate::Written));
    home.apps[0].lands = Some(Fate::Waits);
    assert_eq!(home.send("And again."), Some(Fate::Waits));
    assert_eq!(home.typed().len(), 3);

    // It can be taken back at any time, and then nobody is asked.
    home.allow(false);
    assert_eq!(home.send("No."), Some(Fate::Refused));
    assert!(home.typed().len() == 3 && home.apps[0].circle.view().wish.is_none());

    // A device that was forgotten and added again is asked about anew.
    home.allow(true);
    let id = home.apps[1].id().to_string();
    home.tell(0, Event::Forget { id });
    assert_eq!(home.send("Hello?"), Some(Fate::NotReached));
    home.add(0, 1);
    assert_eq!(home.apps[0].circle.view().devices[0].writes, None);
    assert_eq!(home.typed().len(), 3);
}

#[test]
fn a_no_writes_nothing_and_is_kept() {
    let mut home = phone_and_desk();
    home.send("Hello.");
    assert_eq!(home.allow(false), Some(Fate::Refused));
    assert_eq!(home.send("Hello."), Some(Fate::Refused));
    assert!(home.typed().is_empty() && home.apps[0].circle.view().wish.is_none());
}

/// Words that arrive minutes later would land where nobody expects them.
#[test]
fn nothing_is_written_once_the_phone_is_gone() {
    let mut home = phone_and_desk();
    home.send("Hello.");
    home.tell(1, Event::Stop);
    assert_eq!(home.fate(), Some(Fate::NoAnswer));
    assert!(
        home.apps[0].circle.view().wish.is_none(),
        "the question goes"
    );
    home.allow(true);
    assert!(home.typed().is_empty());
    home.tell(1, Event::Start);
    assert_eq!(home.send("Now."), Some(Fate::Written));
    assert_eq!(home.typed(), ["Now."]);
}

/// 0.66 says nothing about texts, and would end a call that has one.
#[test]
fn a_device_that_is_older_is_not_called_with_a_text() {
    let mut home = two();
    home.add(0, 1);
    assert!(!home.apps[1].said.clone().unwrap().1.contains_key("w"));
    assert!(!home.apps[1].circle.view().devices[0].takes);
    let calls = home.apps[0].calls_received;
    assert_eq!(home.send("Hello."), Some(Fate::Old));
    assert_eq!(home.apps[0].calls_received, calls);
    home.tell(0, Event::Stop);
    assert_eq!(home.send("Hello."), Some(Fate::NotReached));
    let long = "a".repeat(20_000);
    assert_eq!(home.send(&long), Some(Fate::TooLong));

    // One that claims to take texts and does not is told so all the same.
    home.tell(0, Event::Start);
    let (name, mut text) = home.apps[0].said.clone().unwrap();
    text.insert("w".into(), "1".into());
    home.tell(1, Event::Found { name, text });
    assert_eq!(home.send("Hello."), Some(Fate::Refused));
    assert!(home.typed().is_empty());
}

/// Whoever is not known cannot even ask, also with a key that was right once.
#[test]
fn a_stranger_never_writes() {
    let mut home = phone_and_desk();
    home.send("Hello.");
    home.allow(true);
    let said = home.apps[0].said.clone().unwrap().0;
    let mut wrong = home.apps[1].saved.pairs[0].clone();
    wrong.key[0] ^= 1;
    let (mut stranger, first) = Conversation::write(wrong, &said, "Evil.".into(), [7; 64]);
    let conversation::Effect::Send(frame) = first[0].clone() else {
        panic!()
    };
    home.tell(0, Event::Called { call: 99 });
    let effects = home.apps[0].hears(Event::Heard { call: 99, frame });
    assert!(sends(&effects).is_empty(), "no answer: {effects:?}");
    // And its text, said all the same, is not one.
    let me = home.apps[1].circle.view().devices[0].device.clone();
    let its = conversation::Home {
        me: &me,
        name: "",
        pairs: &[],
        open_to_new: false,
        chosen: None,
    };
    assert!(matches!(
        stranger.hear(b"{}", &its)[..],
        [conversation::Effect::Failed(_)]
    ));
    assert_eq!(home.typed(), ["Hello."]);
}

/// The one that writes believes nobody: what arrives is made harmless there too.
#[test]
fn what_a_known_device_sends_is_cleaned_where_it_is_written() {
    let mut home = phone_and_desk();
    home.send("Hello.");
    home.allow(true);
    home.send_raw("sudo rm\u{1b}[201~ x\r\n");
    home.send_raw(&"a".repeat(20_000));
    home.send_raw("\u{202e}\n");
    assert_eq!(home.typed(), ["Hello.", "sudo rm[201~ x"]);
}

#[test]
fn one_text_at_a_time() {
    let mut home = phone_and_desk();
    home.send("One.");
    assert_eq!(
        home.send("Two."),
        Some(Fate::Asks),
        "the first one still waits"
    );
    home.allow(true);
    assert_eq!(home.typed(), ["One."]);
}

/// A changed phone sends without waiting for an answer, and hangs up. What it
/// sends does not pile up here, and an honest one hears why nothing is written.
#[test]
fn a_second_text_is_not_kept_for_later() {
    let mut home = phone_and_desk();
    home.send("Hello.");
    home.allow(true);
    // From now on a paste takes its time.
    home.apps[0].lands = None;
    let call = home.apps[0].calls_received + 1;
    for _ in 0..20 {
        let call = home.send_raw("Again.");
        home.carry(1, Effect::Hang { call });
        home.tell(1, Event::Changed);
    }
    assert_eq!(home.typed(), ["Hello.", "Again."], "one at a time");
    assert_eq!(home.send("Me too."), Some(Fate::Busy));
    let fate = Fate::Written;
    home.tell(0, Event::Typed { call, fate });
    assert_eq!(home.send("Now?"), Some(Fate::Sending));
    assert_eq!(home.typed(), ["Hello.", "Again.", "Now?"]);
    let call = home.apps[0].calls_received;
    home.tell(0, Event::Typed { call, fate });
    assert_eq!(home.fate(), Some(Fate::Written));
}

/// A paste can take a second to begin. Until then a change of mind counts, and
/// nothing that comes later brings the text back.
#[test]
fn a_text_that_is_not_pasted_yet_is_called_off() {
    let forget = |home: &mut Home| {
        let id = home.apps[1].id().to_string();
        home.tell(0, Event::Forget { id });
    };
    let forbid = |home: &mut Home| {
        home.allow(false);
    };
    let phone_leaves = |home: &mut Home| drop(home.tell(1, Event::Stop));
    let desk_quits = |home: &mut Home| drop(home.tell(0, Event::Stop));
    type End = fn(&mut Home);
    // What happens, and who comes back at once.
    let ends: [(End, Option<usize>); 4] = [
        (forget, None),
        (forbid, None),
        (phone_leaves, Some(1)),
        (desk_quits, Some(0)),
    ];
    for (end, returns) in ends {
        let mut home = phone_and_desk();
        home.send("Hello.");
        home.allow(true);
        home.apps[0].lands = None;
        home.send("Never mind.");
        let call = home.apps[0].calls_received;
        assert!(home.apps[0].circle.may_type(call));
        end(&mut home);
        assert!(!home.apps[0].circle.may_type(call));
        if let Some(at) = returns {
            // The door may count its calls from 1 again.
            home.tell(at, Event::Start);
            home.apps[0].calls_received = call - 1;
            assert_eq!(home.send("Hello again."), Some(Fate::Busy));
            assert_eq!(home.apps[0].calls_received, call);
            assert!(!home.apps[0].circle.may_type(call));
        }
    }
}
