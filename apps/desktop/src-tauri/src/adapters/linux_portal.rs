//! The portal of a Wayland desktop, which gives an app a key and lets it type.
//!
//! Wayland shows no app the keys that are meant for another, and lets none type
//! into another. What X11 allowed everybody, the portal asks the person, in
//! windows of the desktop's own: once which keys they hold to dictate, and once
//! whether Ramble may type. Then the desktop tells about those keys and about
//! nothing else that is typed.
//!
//! Both answers are kept, so both are asked once.

use super::inject::InjectError;
use crate::roadmap::{set_setting, settings};
use gtk::gio::{self, prelude::SettingsExt};
use gtk::glib;
use gtk::glib::variant::{FromVariant, ObjectPath, ToVariant, Variant};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

/// Who asks. The desktop keeps what the person allowed under this name.
const APP: &str = "is.waiwai.dictation";

const PORTAL: &str = "org.freedesktop.portal.Desktop";
const PATH: &str = "/org/freedesktop/portal/desktop";
const SHORTCUTS: &str = "org.freedesktop.portal.GlobalShortcuts";
const TYPING: &str = "org.freedesktop.portal.RemoteDesktop";

/// The keys that are proposed. The person can choose others where they are
/// asked. A right Ctrl alone, as under X11, is not among what GNOME offers, and
/// it would not say when that is let go.
const PROPOSED: &str = "CTRL+LOGO+space";

/// How long the desktop may take where it has nothing to ask the person, while
/// words wait to be pasted.
const ANSWER: Duration = Duration::from_secs(3);
/// And when Ramble starts together with it, right after the person signed in.
const START: Duration = Duration::from_secs(20);

/// What is kept in `settings.json`: the name under which the desktop knows the
/// keys, and the token that stands for the permission to type.
const KEYS_KEPT: &str = "desktopKeys";
const TYPING_KEPT: &str = "desktopTyping";

type Options = HashMap<String, Variant>;

#[derive(Debug)]
pub enum Refused {
    /// The person said no, or closed the window that asked.
    ByThePerson,
    /// It asked the person something it should have known, and was sent away.
    Unanswered,
    /// This desktop cannot do it, or does not answer.
    ByTheDesktop(String),
}

impl From<glib::Error> for Refused {
    fn from(error: glib::Error) -> Self {
        Refused::ByTheDesktop(error.to_string())
    }
}

// ---------- the portal ----------

/// What the thread of the keys is told.
enum Heard {
    /// A signal of the portal, and when it came: what a key starts can take as
    /// long as a microphone takes to open, and the next key waits for it.
    Signal {
        path: String,
        name: String,
        body: Option<Variant>,
        at: Instant,
    },
    /// The person wants to choose the keys. `done` hears when they have.
    Choose { done: Sender<()> },
}

/// A connection of its own, so that nothing else in this program can have spoken
/// to the portal first: an app says its name before anything else, or not at all.
struct Portal {
    bus: gio::DBusConnection,
    /// How long it may take for all but what it asks the person.
    patience: Duration,
}

impl Portal {
    /// Everything that the portal says from now on goes to `line`.
    fn open(line: Sender<Heard>, patience: Duration) -> Result<Self, Refused> {
        let nothing = gio::Cancellable::NONE;
        let address = gio::dbus_address_get_for_bus_sync(gio::BusType::Session, nothing)?;
        let flags = gio::DBusConnectionFlags::AUTHENTICATION_CLIENT
            | gio::DBusConnectionFlags::MESSAGE_BUS_CONNECTION;
        let bus = gio::DBusConnection::for_address_sync(&address, flags, None, nothing)?;
        bus.set_exit_on_close(false);
        bus.add_filter(move |_, message, is_incoming| {
            if is_incoming && message.message_type() == gio::DBusMessageType::Signal {
                let _ = line.send(Heard::Signal {
                    path: message.path().map(String::from).unwrap_or_default(),
                    name: message.member().map(String::from).unwrap_or_default(),
                    body: message.body(),
                    at: Instant::now(),
                });
            }
            Some(message.clone())
        });
        let portal = Portal { bus, patience };
        let gone = "sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0=";
        for signals in [format!("sender='{PORTAL}'"), format!("{gone}'{PORTAL}'")] {
            portal.bus.call_sync(
                Some("org.freedesktop.DBus"),
                "/org/freedesktop/DBus",
                "org.freedesktop.DBus",
                "AddMatch",
                Some(&(format!("type='signal',{signals}"),).to_variant()),
                None,
                gio::DBusCallFlags::NONE,
                limit(patience),
                nothing,
            )?;
        }
        // Older portals have no such call and know an app by how it was started.
        let who = (APP, Options::new()).to_variant();
        let _ = portal.call(
            PATH,
            "org.freedesktop.host.portal.Registry",
            "Register",
            who,
        );
        Ok(portal)
    }

    fn call(
        &self,
        path: &str,
        interface: &str,
        method: &str,
        with: Variant,
    ) -> Result<Variant, glib::Error> {
        self.bus.call_sync(
            Some(PORTAL),
            path,
            interface,
            method,
            Some(&with),
            None,
            gio::DBusCallFlags::NONE,
            limit(self.patience),
            gio::Cancellable::NONE,
        )
    }

    /// A call that is answered by a signal, because it may have to ask the
    /// person. `within` is for the calls that should not.
    fn ask(
        &self,
        heard: &Receiver<Heard>,
        (interface, method): (&str, &str),
        with: Variant,
        within: Option<Duration>,
    ) -> Result<Options, Refused> {
        let asked = self.call(PATH, interface, method, with)?;
        let (request,): (ObjectPath,) = read(&asked)?;
        let until = within.map(|within| Instant::now() + within);
        loop {
            let next = match until {
                Some(until) => heard.recv_timeout(until.saturating_duration_since(Instant::now())),
                None => heard.recv().map_err(RecvTimeoutError::from),
            };
            let Ok(next) = next else {
                // Its window goes away with it.
                let request = request.as_str();
                let nothing = ().to_variant();
                let _ = self.call(request, "org.freedesktop.portal.Request", "Close", nothing);
                return Err(Refused::Unanswered);
            };
            match next {
                Heard::Signal {
                    path, name, body, ..
                } if name == "Response" && path == request.as_str() => {
                    let (code, answer): (u32, Options) = read(&body.unwrap_or(().to_variant()))?;
                    return match code {
                        0 => Ok(answer),
                        _ => Err(Refused::ByThePerson),
                    };
                }
                // The window that asks is open already.
                _ => {}
            }
        }
    }

    /// A call that never asks the person: what goes wrong is not their answer.
    fn tell(
        &self,
        heard: &Receiver<Heard>,
        call: (&str, &str),
        with: Variant,
    ) -> Result<Options, Refused> {
        let told = self.ask(heard, call, with, Some(self.patience));
        told.map_err(|refused| match refused {
            Refused::ByTheDesktop(_) => refused,
            _ => Refused::ByTheDesktop(format!("{}: {refused:?}", call.1)),
        })
    }

    fn session(&self, heard: &Receiver<Heard>, interface: &str) -> Result<ObjectPath, Refused> {
        let options = Options::from([("session_handle_token".into(), "ramble".to_variant())]);
        let with = (options,).to_variant();
        let made = self.tell(heard, (interface, "CreateSession"), with)?;
        let session = made
            .get("session_handle")
            .and_then(|handle| handle.get::<String>())
            .and_then(|handle| ObjectPath::try_from(handle).ok());
        session.ok_or_else(|| Refused::ByTheDesktop("no session".into()))
    }

    fn has(&self, interface: &str) -> bool {
        let with = (interface, "version").to_variant();
        self.call(PATH, "org.freedesktop.DBus.Properties", "Get", with)
            .is_ok()
    }
}

/// Whatever was opened with it ends with the connection.
impl Drop for Portal {
    fn drop(&mut self) {
        let _ = self.bus.close_sync(gio::Cancellable::NONE);
    }
}

fn limit(time: Duration) -> i32 {
    i32::try_from(time.as_millis()).unwrap_or(i32::MAX)
}

fn read<T: FromVariant>(answer: &Variant) -> Result<T, Refused> {
    answer
        .get()
        .ok_or_else(|| Refused::ByTheDesktop(format!("an answer of type {}", answer.type_())))
}

// ---------- what this desktop has, and what was allowed ----------

/// Whether the portal of this desktop has keys to give, and a keyboard to lend.
pub fn offered() -> (bool, bool) {
    let (line, _heard) = mpsc::channel();
    let portal = Portal::open(line, START);
    portal.map_or((false, false), |portal| {
        (portal.has(SHORTCUTS), portal.has(TYPING))
    })
}

static SETTINGS: OnceLock<PathBuf> = OnceLock::new();

/// Where the answers are kept. Before anything here is asked.
pub fn open(root: &Path) {
    let _ = SETTINGS.set(root.join("settings.json"));
    if let Err(error) = introduce(&glib::user_data_dir()) {
        eprintln!("The desktop could not be told who Ramble is: {error}");
    }
}

/// The desktop believes a name only when an app of that name is installed, and
/// the packages install one of another. It stays out of the menu of apps.
fn introduce(data: &Path) -> std::io::Result<()> {
    let program = std::env::var_os("APPIMAGE").map(PathBuf::from);
    let program = program.map_or_else(std::env::current_exe, Ok)?;
    let mut quoted = String::new();
    for sign in program.to_string_lossy().chars() {
        match sign {
            '"' | '`' | '$' => quoted.extend(['\\', '\\', sign]),
            _ => quoted.push(sign),
        }
    }
    let entry = format!(
        "[Desktop Entry]\nType=Application\nName=Ramble\nExec=\"{quoted}\"\n\
         Icon=openramble-desktop\nNoDisplay=true\n"
    );
    let file = data.join("applications").join(format!("{APP}.desktop"));
    if std::fs::read_to_string(&file).is_ok_and(|now| now == entry) {
        return Ok(());
    }
    std::fs::create_dir_all(data.join("applications"))?;
    std::fs::write(file, entry)
}

fn kept(name: &str) -> Option<String> {
    let kept = settings(SETTINGS.get()?);
    Some(kept.get(name)?.as_str()?.to_owned())
}

fn keep(name: &str, value: Option<&str>) {
    if kept(name).as_deref() == value {
        return;
    }
    let Some(file) = SETTINGS.get() else { return };
    let value = value.map_or(serde_json::Value::Null, Into::into);
    if let Err(error) = set_setting(file, name, value) {
        eprintln!("What the desktop allowed could not be kept: {error}");
    }
}

/// Whether the person has chosen keys, as far as is known before the desktop
/// says what they are.
pub fn has_keys() -> bool {
    kept(KEYS_KEPT).is_some()
}

/// Whether the person has let Ramble type.
pub fn may_type() -> bool {
    kept(TYPING_KEPT).is_some()
}

// ---------- the keys ----------

/// How the desktop repeats a key that is held: after so long, and then so often.
#[derive(Debug, Clone, Copy)]
struct Repeat {
    after: Duration,
    every: Duration,
}

/// A repeat may come so much later than it should, on a computer that is busy.
const LATE: Duration = Duration::from_millis(125);

/// Nobody lets go of a chord and presses it anew in so short a time.
const TWICE: Duration = Duration::from_millis(200);

impl Repeat {
    /// GNOME tells about a held key again and again, and not always about its
    /// release: nothing when a Ctrl goes up before the last key of the chord, or
    /// when a picture of the screen was begun in the hold. All that can be noticed
    /// then is that it repeats no more. Another key ends the repeats too, and with
    /// them the hold: better that than a microphone that stays open.
    fn of_this_desktop() -> Option<Self> {
        const KEYBOARD: &str = "org.gnome.desktop.peripherals.keyboard";
        gio::SettingsSchemaSource::default()?.lookup(KEYBOARD, true)?;
        let keyboard = gio::Settings::new(KEYBOARD);
        let millis = |name| Duration::from_millis(u64::from(keyboard.uint(name)));
        (gnome_answers() && keyboard.boolean("repeat")).then(|| Repeat {
            after: millis("delay"),
            every: millis("repeat-interval"),
        })
    }
}

/// Asks GNOME for something small. It answers between two repeats of a key, so
/// while it stands still this waits. Any other desktop answers nothing.
fn gnome_answers() -> bool {
    let nothing = gio::Cancellable::NONE;
    let version = ("org.gnome.Shell", "ShellVersion").to_variant();
    gio::bus_get_sync(gio::BusType::Session, nothing).is_ok_and(|bus| {
        bus.call_sync(
            Some("org.gnome.Shell"),
            "/org/gnome/Shell",
            "org.freedesktop.DBus.Properties",
            "Get",
            Some(&version),
            None,
            gio::DBusCallFlags::NO_AUTO_START,
            limit(START),
            nothing,
        )
        .is_ok()
    })
}

#[derive(Clone, Copy)]
struct Down {
    since: Instant,
    /// When the desktop last told about the keys.
    last: Instant,
    /// When it answered, asked in a silence since then.
    awake: Option<Instant>,
}

/// Makes one press and one release of all that the desktop tells about a hold.
struct Hold {
    /// Unknown where only the desktop says when a hold ends.
    repeat: Option<Repeat>,
    down: Option<Down>,
}

impl Hold {
    /// How long to wait for the next repeat.
    fn until(&self) -> Option<Instant> {
        let (down, repeat) = (self.down?, self.repeat?);
        let next = if down.last == down.since {
            repeat.after
        } else {
            repeat.every
        };
        let due = down.last + next;
        Some(down.awake.map_or(due, |awake| awake.max(due)) + LATE)
    }

    /// Whether another press, while the keys are down, is only a repeat. How late
    /// it comes says nothing: whoever was awake has called [`Hold::silence`].
    fn is_repeat(&self, at: Instant) -> bool {
        let Some((down, repeat)) = self.down.zip(self.repeat) else {
            // Only the desktop says there when a hold ends.
            return true;
        };
        // Sooner than the first repeat it is a second press, and hands-free begins.
        let repeats = down.last > down.since || at + LATE >= down.since + repeat.after;
        repeats || at <= down.last + TWICE
    }

    /// `true` is a press, `false` a release.
    fn hear(&mut self, is_pressed: bool, at: Instant) -> Vec<(bool, Instant)> {
        match (self.down, is_pressed) {
            (Some(Down { since, .. }), true) if self.is_repeat(at) => {
                self.down = Some(Down {
                    since,
                    last: at,
                    awake: None,
                });
                vec![]
            }
            (_, true) => {
                let mut moves = self.over();
                self.down = Some(Down {
                    since: at,
                    last: at,
                    awake: None,
                });
                moves.push((true, at));
                moves
            }
            (_, false) => self.down.take().map(|_| (false, at)).into_iter().collect(),
        }
    }

    /// Nothing was heard until [`Hold::until`]. Either the keys are up, or the
    /// desktop stands still and cannot tell: `ask` waits for it, and says when it
    /// was awake. If it is and still tells nothing, the keys are up.
    fn silence(&mut self, ask: impl FnOnce() -> Instant) -> Vec<(bool, Instant)> {
        match &mut self.down {
            Some(down) if down.awake.is_none() => {
                down.awake = Some(ask());
                vec![]
            }
            _ => self.over(),
        }
    }

    /// The keys are up since they were last heard of.
    fn over(&mut self) -> Vec<(bool, Instant)> {
        let down = self.down.take();
        down.map(|down| (false, down.last)).into_iter().collect()
    }
}

/// The keys that the desktop tells about.
struct Keys {
    /// They last as long as this connection.
    _portal: Portal,
    session: ObjectPath,
    id: String,
    /// How the desktop calls them: `Ctrl+Super+Space`.
    name: String,
}

impl Keys {
    /// Asks for the keys. A desktop that has already been told about `id` asks
    /// the person nothing.
    fn bind(
        (line, heard): (&Sender<Heard>, &Receiver<Heard>),
        id: String,
        title: &str,
    ) -> Result<Self, Refused> {
        let portal = Portal::open(line.clone(), START)?;
        let session = portal.session(heard, SHORTCUTS)?;
        let about = Options::from([
            ("description".into(), title.to_variant()),
            ("preferred_trigger".into(), PROPOSED.to_variant()),
        ]);
        let with = (&session, vec![(&id, about)], "", Options::new()).to_variant();
        let answer = portal.ask(heard, (SHORTCUTS, "BindShortcuts"), with, None)?;
        let bound = answer.get("shortcuts").ok_or(Refused::ByThePerson)?;
        // Added with its keys taken out, there is nothing to hold.
        let name = name_of(&id, bound).ok_or(Refused::ByThePerson)?;
        Ok(Keys {
            _portal: portal,
            session,
            id,
            name,
        })
    }

    /// Whether these keys are meant, and not those of another app.
    fn are_in(&self, body: &Option<Variant>) -> bool {
        let body = body.as_ref().and_then(Variant::get::<Told>);
        body.is_some_and(|(session, id, ..)| session == self.session && id == self.id)
    }

    /// Whether their session was closed, or the portal is gone from the bus.
    fn are_over(&self, path: &str, body: &Option<Variant>) -> bool {
        let owners = body
            .as_ref()
            .and_then(Variant::get::<(String, String, String)>);
        path == self.session.as_str() || owners.is_some_and(|(.., now)| now.is_empty())
    }
}

type Told = (ObjectPath, String, u64, Options);

/// What the keys with this id are called, in a list of shortcuts.
fn name_of(id: &str, shortcuts: &Variant) -> Option<String> {
    let shortcuts: Vec<(String, Options)> = shortcuts.get()?;
    let (_, about) = shortcuts.into_iter().find(|(one, _)| one == id)?;
    let said: String = about.get("trigger_description")?.get()?;
    Some(readable(&said)).filter(|name| !name.is_empty())
}

/// GNOME says `Press <Control><Super>space` in the language of the desktop, KDE
/// `Ctrl+Meta+Space`.
fn readable(said: &str) -> String {
    let is_key = |word: &&str| word.contains('<') || is_name_of_a_key(word);
    let Some(keys) = said.split_whitespace().find(is_key) else {
        return said.trim().to_owned();
    };
    let mut names: Vec<_> = keys.split(['<', '>']).filter(|n| !n.is_empty()).collect();
    let last = names.pop().map(|key| match key {
        "space" => "Space".to_owned(),
        _ if key.chars().count() == 1 => key.to_uppercase(),
        _ => key.replace('_', " "),
    });
    let names = names.into_iter().map(|name| match name {
        "Control" | "Primary" => "Ctrl",
        _ => name,
    });
    let names: Vec<_> = names.map(str::to_owned).chain(last).collect();
    names.join("+")
}

fn is_name_of_a_key(word: &str) -> bool {
    use gtk::gdk::keys::{constants::VoidSymbol, Key};
    *Key::from_name(word) != *VoidSymbol
}

/// The way to the thread that listens.
static LINE: Mutex<Option<Sender<Heard>>> = Mutex::new(None);

/// What is known of the keys.
#[derive(Clone, Copy, PartialEq)]
enum Hands {
    Down,
    /// The desktop said so, and when.
    Up(Instant),
    /// It told nothing more since then. They are up, or another key was pressed.
    Quiet(Instant),
}

static HANDS: Mutex<Option<Hands>> = Mutex::new(None);
static HANDS_MOVED: Condvar = Condvar::new();

fn locked<T>(what: &'static Mutex<T>) -> MutexGuard<'static, T> {
    what.lock().unwrap_or_else(|error| error.into_inner())
}

/// Listens for as long as Ramble runs. `on_key` is told of each press and each
/// release, and `on_change` what the keys are called, or that there are none.
pub fn listen(
    title: impl Fn() -> String,
    mut on_key: impl FnMut(bool, Instant),
    on_change: impl Fn(Option<&str>),
) {
    let (line, heard) = mpsc::channel();
    *locked(&LINE) = Some(line.clone());
    let bind = |id: String| Keys::bind((&line, &heard), id, &title());
    let mut hold = Hold {
        repeat: Repeat::of_this_desktop(),
        down: None,
    };
    let mut tell = |moves: Vec<(bool, Instant)>, up: fn(Instant) -> Hands| {
        for (is_pressed, at) in moves {
            *locked(&HANDS) = Some(if is_pressed { Hands::Down } else { up(at) });
            HANDS_MOVED.notify_all();
            on_key(is_pressed, at);
        }
    };
    let settle = |keys: Result<Keys, Refused>| {
        match &keys {
            Ok(keys) => keep(KEYS_KEPT, Some(&keys.id)),
            Err(Refused::ByTheDesktop(problem)) => eprintln!("There are no keys: {problem}"),
            Err(_) => keep(KEYS_KEPT, None),
        }
        let keys = keys.ok();
        on_change(keys.as_ref().map(|keys| keys.name.as_str()));
        keys
    };

    let mut keys = kept(KEYS_KEPT).and_then(|id| settle(bind(id)));
    loop {
        let next = match hold.until() {
            Some(until) => heard.recv_timeout(until.saturating_duration_since(Instant::now())),
            None => heard.recv().map_err(RecvTimeoutError::from),
        };
        let (path, name, body, at) = match next {
            Ok(Heard::Signal {
                path,
                name,
                body,
                at,
            }) => (path, name, body, at),
            Ok(Heard::Choose { done }) => {
                tell(hold.over(), Hands::Quiet);
                // A desktop asks once about each id. Those that the person had
                // stay theirs when they change their mind.
                let before = keys.take().map(|keys| keys.id.clone());
                let chosen = bind(next_id(before.as_deref()));
                keys = settle(match (chosen, before) {
                    (Err(Refused::ByThePerson), Some(before)) => bind(before),
                    (chosen, _) => chosen,
                });
                let _ = done.send(());
                continue;
            }
            Err(_) => {
                let ask = || {
                    gnome_answers();
                    Instant::now()
                };
                tell(hold.silence(ask), Hands::Quiet);
                continue;
            }
        };
        let Some(mine) = &mut keys else { continue };
        match name.as_str() {
            "Activated" if mine.are_in(&body) => tell(hold.hear(true, at), Hands::Quiet),
            "Deactivated" if mine.are_in(&body) => {
                tell(hold.hear(false, at), Hands::Up);
                // A Ctrl was down all through a silence. One key alone is in the
                // way of nothing.
                if mine.name.contains('+') {
                    *locked(&HANDS) = Some(Hands::Up(at));
                    HANDS_MOVED.notify_all();
                }
            }
            // Chosen anew in the settings of the desktop.
            "ShortcutsChanged" => {
                let changed = body.and_then(|body| body.get::<(ObjectPath, Variant)>());
                let changed = changed.filter(|(session, _)| *session == mine.session);
                if let Some(name) = changed.and_then(|(_, all)| name_of(&mine.id, &all)) {
                    mine.name = name;
                    on_change(Some(&mine.name));
                }
            }
            // The portal has ended, and forgotten. Asking starts it again.
            "Closed" | "NameOwnerChanged" if mine.are_over(&path, &body) => {
                tell(hold.over(), Hands::Quiet);
                let id = mine.id.clone();
                drop(keys.take());
                keys = settle(bind(id));
            }
            _ => {}
        }
    }
}

fn next_id(before: Option<&str>) -> String {
    let number = before.and_then(|id| id.rsplit('-').next()?.parse::<u32>().ok());
    format!("dictate-{}", number.unwrap_or(0).wrapping_add(1))
}

/// Has the desktop ask which keys to hold, and waits for the person.
pub fn choose_keys() {
    let (done, is_done) = mpsc::channel();
    let line = locked(&LINE).clone();
    if line.is_some_and(|line| line.send(Heard::Choose { done }).is_ok()) {
        let _ = is_done.recv();
    }
}

// ---------- typing ----------

/// A keyboard that the desktop lends for a moment.
struct Keyboard {
    portal: Portal,
    session: ObjectPath,
}

/// What a keyboard is in the list of devices of the portal.
const KEYBOARD: u32 = 1;

impl Keyboard {
    fn borrow(within: Option<Duration>) -> Result<Self, Refused> {
        let (line, heard) = mpsc::channel();
        let portal = Portal::open(line, ANSWER)?;
        let session = portal.session(&heard, TYPING)?;
        let mut wanted = Options::from([
            ("types".into(), KEYBOARD.to_variant()),
            // Until the person takes it back.
            ("persist_mode".into(), 2u32.to_variant()),
        ]);
        if let Some(token) = kept(TYPING_KEPT) {
            wanted.insert("restore_token".into(), token.to_variant());
        }
        let with = (&session, wanted).to_variant();
        portal.tell(&heard, (TYPING, "SelectDevices"), with)?;
        let with = (&session, "", Options::new()).to_variant();
        let started = portal.ask(&heard, (TYPING, "Start"), with, within)?;
        let devices = started.get("devices").and_then(Variant::get::<u32>);
        if devices.unwrap_or(0) & KEYBOARD == 0 {
            return Err(Refused::ByThePerson);
        }
        let token = started.get("restore_token").and_then(Variant::str);
        keep(TYPING_KEPT, token);
        Ok(Keyboard { portal, session })
    }

    fn press(&self, code: i32, is_down: bool) -> Result<(), InjectError> {
        let with = (&self.session, Options::new(), code, u32::from(is_down)).to_variant();
        self.portal
            .call(PATH, TYPING, "NotifyKeyboardKeycode", with)
            .map(drop)
            .map_err(|error| InjectError::Keystroke(error.to_string()))
    }
}

/// Has the desktop ask whether Ramble may type, and waits for the person.
pub fn ask_to_type() {
    if let Err(Refused::ByTheDesktop(problem)) = Keyboard::borrow(None) {
        eprintln!("The desktop lends no keyboard: {problem}");
    }
}

/// How long a hand takes to leave a chord, after its last key went up.
const HANDS_OFF: Duration = Duration::from_millis(200);

/// How long the hands still need. A Ctrl or a Super that the person holds makes
/// another shortcut of the paste, and the paste is the end of their hold. They
/// hold them for the next dictation, and these words wait for its end.
fn hands_need() -> Duration {
    match *locked(&HANDS) {
        Some(Hands::Down) => HANDS_OFF,
        Some(Hands::Up(at) | Hands::Quiet(at)) => HANDS_OFF.saturating_sub(at.elapsed()),
        None => Duration::ZERO,
    }
}

/// Whether the keys were still down when something was typed just now, and made
/// another shortcut of it. That is known only when they go up, so this waits for
/// it: until the next press at the latest, and not for ever.
pub fn hands_were_in_the_way() -> bool {
    const LONGEST_HOLD: Duration = Duration::from_secs(120);
    let is_quiet = |hands: &mut Option<Hands>| matches!(hands, Some(Hands::Quiet(_)));
    let hands = locked(&HANDS);
    if !matches!(*hands, Some(Hands::Quiet(_))) {
        return false;
    }
    let waited = HANDS_MOVED.wait_timeout_while(hands, LONGEST_HOLD, is_quiet);
    let (hands, _) = waited.unwrap_or_else(|error| error.into_inner());
    matches!(*hands, Some(Hands::Up(_)))
}

/// Lends `typing` the way to press a key, by its number in the Linux kernel.
pub fn with_keyboard(
    typing: impl FnOnce(&dyn Fn(i32, bool) -> Result<(), InjectError>) -> Result<(), InjectError>,
) -> Result<(), InjectError> {
    let keyboard = loop {
        while !hands_need().is_zero() {
            std::thread::sleep(hands_need());
        }
        if !may_type() {
            return Err(InjectError::Keystroke("it is not allowed yet".into()));
        }
        let keyboard = Keyboard::borrow(Some(ANSWER));
        // It takes a moment, and the next hold may have begun in it.
        if hands_need().is_zero() {
            break keyboard;
        }
    };
    let keyboard = keyboard.map_err(|refused| {
        // It was taken back, and the window says so.
        if !matches!(refused, Refused::ByTheDesktop(_)) {
            keep(TYPING_KEPT, None);
        }
        InjectError::Keystroke(format!("the desktop lends no keyboard: {refused:?}"))
    })?;
    typing(&|code, is_down| keyboard.press(code, is_down))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// With GNOME's own times for a repeat.
    fn hold(repeats: bool) -> Hold {
        let millis = Duration::from_millis;
        let (after, every) = (millis(500), millis(30));
        Hold {
            repeat: repeats.then_some(Repeat { after, every }),
            down: None,
        }
    }

    /// What a hold makes of what the desktop tells, `(is it a press, when)` in
    /// milliseconds.
    fn heard(told: &[(bool, u64)], repeats: bool) -> Vec<(bool, u128)> {
        heard_through(told, repeats, 0..0)
    }

    /// The same on a desktop that stands still for a while.
    fn heard_through(
        told: &[(bool, u64)],
        repeats: bool,
        still: std::ops::Range<u64>,
    ) -> Vec<(bool, u128)> {
        let begin = Instant::now();
        let millis = Duration::from_millis;
        let mut hold = hold(repeats);
        let mut moves = vec![];
        let answers = |asked: Instant| {
            let is_still = asked >= begin + millis(still.start);
            asked.max(begin + millis(if is_still { still.end } else { 0 }))
        };
        for (is_pressed, at) in told {
            let at = begin + millis(*at);
            while let Some(until) = hold.until().filter(|until| *until < at) {
                moves.extend(hold.silence(|| answers(until)));
            }
            moves.extend(hold.hear(*is_pressed, at));
        }
        while let Some(until) = hold.until() {
            moves.extend(hold.silence(|| answers(until)));
        }
        let since = |at: Instant| at.duration_since(begin).as_millis();
        moves.into_iter().map(|(is, at)| (is, since(at))).collect()
    }

    #[test]
    fn a_hold_is_one_press_and_one_release() {
        let (down, up) = (true, false);
        // Space goes up first, and the desktop tells.
        let told = [(down, 0), (down, 500), (down, 530), (up, 550)];
        assert_eq!(heard(&told, true), [(down, 0), (up, 550)]);
        // Ctrl goes up first: the repeats end, and nothing is told.
        let told = [
            (down, 0),
            (down, 500),
            (down, 530),
            (down, 3000),
            (up, 3050),
        ];
        let holds = [(down, 0), (up, 530), (down, 3000), (up, 3050)];
        assert_eq!(heard(&told, true), holds);
        // On a busy computer a repeat comes late.
        let told = [(down, 0), (down, 700), (down, 900), (up, 930)];
        assert_eq!(heard(&told, true), [(down, 0), (up, 930)]);
    }

    /// Seen on a real Ubuntu that stood still for three seconds.
    #[test]
    fn a_desktop_that_stands_still_ends_no_hold() {
        let (down, up) = (true, false);
        let told = [0, 500, 530, 3886, 3916, 3950, 8510].map(|at| (down, at));
        let mut told = told.to_vec();
        told.splice(6..6, (3980..8500).step_by(30).map(|at| (down, at)));
        let holds = [(down, 0), (up, 8510)];
        assert_eq!(heard_through(&told, true, 540..3880), holds);
        // It was Ramble that stood still, and had no time to notice a silence.
        let (begin, millis) = (Instant::now(), Duration::from_millis);
        let mut hold = hold(true);
        let moves = [0, 500, 530, 3530, 3560].map(|at| hold.hear(down, begin + millis(at)));
        assert_eq!(moves.concat(), [(down, begin)]);
        // The desktop was awake, and what it told came late for another reason:
        // then these are two holds, and never quick presses that begin hands-free.
        let holds = [(down, 0), (up, 530), (down, 3886), (up, 8510)];
        assert_eq!(heard(&told, true), holds);
    }

    #[test]
    fn two_quick_presses_stay_two() {
        let (down, up) = (true, false);
        let told = [(down, 0), (up, 80), (down, 200), (up, 260)];
        assert_eq!(heard(&told, true), told.map(|(is, at)| (is, at.into())));
        // Ctrl went up first both times, so neither release was told.
        let holds = [(down, 0), (up, 0), (down, 250), (up, 250)];
        assert_eq!(heard(&[(down, 0), (down, 250)], true), holds);
    }

    #[test]
    fn a_desktop_that_nothing_is_known_about_may_repeat_too() {
        let (down, up) = (true, false);
        let told = [(down, 0), (down, 500), (down, 530), (up, 9000)];
        assert_eq!(heard(&told, false), [(down, 0), (up, 9000)]);
    }

    #[test]
    fn keys_are_called_as_on_the_keyboard() {
        for (said, name) in [
            ("Press <Control><Super>space", "Ctrl+Super+Space"),
            ("Appuyez sur <Control><Super>space", "Ctrl+Super+Space"),
            ("Press F9", "F9"),
            ("Press <Shift><Alt>d", "Shift+Alt+D"),
            ("Press Page_Up", "Page Up"),
            ("Ctrl+Meta+Space", "Ctrl+Meta+Space"),
        ] {
            assert_eq!(readable(said), name);
        }
    }

    #[test]
    fn other_keys_are_asked_for_under_a_new_name() {
        assert_eq!(next_id(None), "dictate-1");
        assert_eq!(next_id(Some("dictate-1")), "dictate-2");
    }
}
