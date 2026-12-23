//! Can the app hear, and through which microphone?
//!
//! The first is asked by the first run, at the moment it needs the
//! microphone, and never at launch. Windows asks a desktop app nothing: its
//! privacy switches are on or off, and an app that is off simply hears
//! nothing. Linux has no such switch, only a device that is there or is not.
//! So the answer is read, not asked, and the decision is a plain function the
//! tests can hold.
//!
//! The second is the person's choice, or the system's own microphone while
//! there is none. Everything that records opens it here, with [`open`]. A
//! chosen one that is not there, or will not open, is no reason to record
//! nothing: the system's own hears then, and [`now`] says so.
//!
//! On Linux ALSA lists plugs and wrappers that nobody recognizes, and it
//! cannot open one microphone of a PipeWire or PulseAudio desktop. The sound
//! server knows them by the names the system's settings show. So it is asked
//! where there is one, and a chosen microphone is heard through it. The
//! system's own is still heard through ALSA's default, as it always was.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::channel;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// How long the sound system has to list or to open a microphone. A headset
/// without a cable takes a second or two to turn its own on.
const PATIENCE: Duration = Duration::from_secs(3);

/// What the first run's microphone step shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Microphone {
    Ready,
    /// Windows' privacy settings keep desktop apps off the microphone.
    Off,
    /// No input device this app can open.
    Missing,
}

/// Every switch Windows keeps for the microphone, as the registry writes
/// it: "Allow", "Deny", or nothing when nobody has touched it.
///
/// Three switches gate a desktop app: the computer's own (set by an
/// administrator), the person's "let apps use the microphone", and the
/// person's "let desktop apps use the microphone". Any one at "Deny" is off.
pub fn allowed(switches: &[Option<&str>]) -> bool {
    !switches.contains(&Some("Deny"))
}

/// The answer: a switch that is off outranks a missing device, because it
/// is the one the person can turn on from here.
pub fn decide(allowed: bool, has_device: bool) -> Microphone {
    if !allowed {
        Microphone::Off
    } else if has_device {
        Microphone::Ready
    } else {
        Microphone::Missing
    }
}

/// Look at this computer.
pub fn check() -> Microphone {
    decide(switches_allow(), has_device())
}

/// A microphone that can be chosen: its id for the sound system, which stays
/// the same when it is unplugged and comes back, and its name for a person.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Choice {
    pub id: String,
    pub name: String,
}

/// The one the person picked, and nothing for the system's own. Kept here
/// rather than handed to everything that records: nothing new can forget it,
/// and the key does not wait for the file it is written in.
static CHOSEN: Mutex<Option<Choice>> = Mutex::new(None);

/// The chosen one is there and would not open, so another one hears.
static REFUSED: AtomicBool = AtomicBool::new(false);

pub fn choose(choice: Option<Choice>) {
    *CHOSEN
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = choice;
    REFUSED.store(false, Ordering::SeqCst);
}

pub fn chosen() -> Option<Choice> {
    CHOSEN
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
}

/// The microphones of this computer, as the pages and the tray show them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Microphones {
    /// The id of the one the person picked, nothing for the system's own.
    pub chosen: Option<String>,
    /// The name of the chosen one while another hears in its place.
    pub missing: Option<String>,
    /// The name of the one that hears now, also behind the system's own.
    pub in_use: Option<String>,
    pub list: Vec<Choice>,
}

impl Microphones {
    fn of(
        chosen: Option<Choice>,
        refused: bool,
        list: Vec<Choice>,
        default: Option<String>,
    ) -> Self {
        let here = chosen.as_ref().and_then(|chosen| {
            let at = position(chosen, &list)?;
            Some(list[at].clone())
        });
        let hears = here.clone().filter(|_| !refused);
        Microphones {
            missing: chosen
                .as_ref()
                .filter(|_| hears.is_none())
                .map(|it| it.name.clone()),
            in_use: hears.map(|it| it.name).or(default),
            chosen: here.or(chosen).map(|it| it.id),
            list,
        }
    }
}

/// Where the chosen microphone is in `list`. One that was plugged into another
/// socket can come back with another id, and is known by its name then.
fn position(chosen: &Choice, list: &[Choice]) -> Option<usize> {
    let known = list.iter().position(|one| one.id == chosen.id);
    known.or_else(|| {
        let mut alike = (0..list.len()).filter(|&at| list[at].name == chosen.name);
        alike.next().filter(|_| alike.next().is_none())
    })
}

/// Of everything the sound system calls an input, what a person knows as a
/// microphone, once each and with a name that tells it from the others.
fn readable<D>(devices: Vec<(Choice, D)>) -> Vec<(Choice, D)> {
    /// ALSA has one sound card under a dozen names. This is the one that takes
    /// whatever format it is asked for.
    const ALSA: &str = "alsa:plughw:CARD=";
    let by_number = |id: &str| {
        let card = id.strip_prefix(ALSA);
        card.is_some_and(|card| card.starts_with(|first: char| first.is_ascii_digit()))
    };
    // cpal adds every card a second time by its number, which changes with
    // what else is plugged in.
    let has_names = devices
        .iter()
        .any(|(it, _)| it.id.starts_with(ALSA) && !by_number(&it.id));
    let mut list: Vec<(Choice, D)> = Vec::new();
    for (mut it, device) in devices {
        let is_a_microphone = if it.id.starts_with("alsa:") {
            it.id.starts_with(ALSA) && !(has_names && by_number(&it.id))
        } else {
            // What the speakers play. Its name is translated, its id is not.
            !(it.id.starts_with("pulseaudio:") && it.id.ends_with(".monitor"))
        };
        it.name = it.name.trim().to_string();
        let is_listed = list.iter().any(|(other, _)| other.id == it.id);
        if !is_a_microphone || it.name.is_empty() || is_listed {
            continue;
        }
        let name = it.name.clone();
        let mut number = 1;
        while list.iter().any(|(other, _)| other.name == it.name) {
            number += 1;
            it.name = format!("{name} ({number})");
        }
        list.push((it, device));
    }
    list
}

/// The microphones that `host` has now. The names are read, and nothing is
/// opened for them.
fn microphones_of(host: &cpal::Host) -> Result<Vec<(Choice, cpal::Device)>, cpal::Error> {
    let devices = host.devices()?.filter_map(|device| {
        let about = device.description().ok()?;
        let choice = Choice {
            id: device.id().ok()?.to_string(),
            name: about.name().to_string(),
        };
        about.supports_input().then_some((choice, device))
    });
    Ok(readable(devices.collect()))
}

/// What everything but a chosen microphone is recorded and played through.
///
/// Nothing where Linux has no sound system that can be asked. A mistake in
/// `~/.asoundrc` is enough for that, and `cpal::default_host` panics then: the
/// command that asked would never answer.
pub fn system() -> Option<cpal::Host> {
    // Left alone, cpal goes to the sound server where there is one. ALSA's
    // default ends there too, and does not wait for two seconds of sound.
    #[cfg(target_os = "linux")]
    return [cpal::HostId::Alsa, cpal::HostId::PulseAudio]
        .into_iter()
        .find_map(|id| cpal::host_from_id(id).ok());
    #[cfg(not(target_os = "linux"))]
    Some(cpal::default_host())
}

#[cfg(target_os = "linux")]
mod server {
    use super::{Arc, Mutex};

    /// One connection for as long as the app runs. cpal never closes one that
    /// nothing was recorded over: each would leave a thread and a socket behind.
    static CONNECTION: Mutex<Option<Arc<cpal::Host>>> = Mutex::new(None);

    fn connection() -> Option<Arc<cpal::Host>> {
        let mut connection = CONNECTION
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if connection.is_none() {
            let server = cpal::host_from_id(cpal::HostId::PulseAudio);
            *connection = server.ok().map(Arc::new);
        }
        connection.clone()
    }

    pub fn forget() {
        *CONNECTION
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
    }

    /// What the sound server answers, and nothing where there is none.
    pub fn ask<T>(question: impl Fn(&cpal::Host) -> Result<T, cpal::Error>) -> Option<T> {
        // It may have been started again since the last time. Then the old
        // connection fails, and a new one does not.
        for _ in 0..2 {
            match question(&*connection()?) {
                Ok(answer) => return Some(answer),
                Err(_) => forget(),
            }
        }
        None
    }
}

/// Do `work` beside this thread and wait for it no longer than [`PATIENCE`].
/// A sound system that hangs must not take the dictation key with it.
fn within<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    let (done, answer) = channel();
    std::thread::spawn(move || {
        let _ = done.send(work());
    });
    let answer = answer.recv_timeout(PATIENCE).ok();
    #[cfg(target_os = "linux")]
    if answer.is_none() {
        server::forget();
    }
    answer
}

/// The microphones of this computer, and the name of the system's own.
fn look() -> (Vec<Choice>, Option<String>) {
    fn ask(host: &cpal::Host) -> Result<(Vec<Choice>, Option<String>), cpal::Error> {
        let list = microphones_of(host)?.into_iter().map(|(it, _)| it);
        let list: Vec<Choice> = list.collect();
        // Without a microphone a sound server's own is what the speakers play.
        // That one is not in the list.
        let own = host.default_input_device().and_then(|it| uid(&it));
        let own = list.iter().find(|it| Some(&it.id) == own.as_ref());
        let name = own.map(|it| it.name.clone());
        Ok((list, name))
    }
    #[cfg(target_os = "linux")]
    if let Some(answer) = server::ask(ask) {
        return answer;
    }
    let answer = system().and_then(|host| ask(&host).ok());
    let (list, name) = answer.unwrap_or_default();
    // ALSA alone calls its own "default", which names no microphone. Where
    // there is only one, it is that one.
    let only = (list.len() == 1).then(|| list[0].name.clone());
    (list, name.or(only))
}

/// The microphones as they are now. Asks the sound system, which can take its
/// time: never on the thread that draws the windows.
pub fn now() -> Microphones {
    let (list, default) = within(look).unwrap_or_default();
    Microphones::of(chosen(), REFUSED.load(Ordering::SeqCst), list, default)
}

/// The id and the name of the microphone that hears now. The id is the one
/// [`crate::adapters::capture::Capture`] reports.
pub fn in_use() -> (Option<String>, Option<String>) {
    let now = now();
    let id = if now.missing.is_none() && now.chosen.is_some() {
        now.chosen
    } else {
        system()
            .and_then(|host| host.default_input_device())
            .and_then(|device| uid(&device))
    };
    (id, now.in_use)
}

fn uid(device: &cpal::Device) -> Option<String> {
    let named = || Some(device.description().ok()?.name().to_string());
    device.id().ok().map(|id| id.to_string()).or_else(named)
}

/// The chosen microphone, if it is here.
fn find(chosen: &Choice) -> Option<Result<Heard, Closed>> {
    let pick = |mut list: Vec<(Choice, cpal::Device)>| {
        let names: Vec<Choice> = list.iter().map(|(it, _)| it.clone()).collect();
        let (_, device) = list.swap_remove(position(chosen, &names)?);
        let config = device.default_input_config();
        Some(
            config
                .map(|config| Heard::of(device, config))
                .map_err(Closed::Configuration),
        )
    };
    #[cfg(target_os = "linux")]
    if let Some(list) = server::ask(microphones_of) {
        return pick(list);
    }
    pick(microphones_of(&system()?).ok()?)
}

/// A microphone that is about to be heard.
pub struct Heard {
    pub device: cpal::Device,
    pub config: cpal::SupportedStreamConfig,
    /// Which one it is, for Voice Lock.
    pub uid: Option<String>,
    pub name: Option<String>,
}

impl Heard {
    fn of(device: cpal::Device, config: cpal::SupportedStreamConfig) -> Self {
        Heard {
            uid: uid(&device),
            name: device
                .description()
                .ok()
                .map(|about| about.name().to_string()),
            config,
            device,
        }
    }
}

/// Why no microphone could be opened.
#[derive(Debug)]
pub enum Closed {
    NoDevice,
    Configuration(cpal::Error),
    Start(cpal::Error),
}

/// A microphone that is open. It is closed when `stream` is dropped.
pub struct Open<T> {
    pub stream: cpal::Stream,
    pub heard: Heard,
    /// What `listen` made beside the stream.
    pub with: T,
}

/// Open the microphone: the chosen one, or the system's own when that one is
/// not there or will not open.
///
/// `listen` builds the stream that hears it, and what the sound goes into. It
/// is called once for each microphone that is tried, and has to make all of it
/// anew: one that was given up can still say a word.
pub fn open<T, L>(listen: L) -> Result<Open<T>, Closed>
where
    T: Send + 'static,
    L: Fn(&Heard) -> Result<(cpal::Stream, T), cpal::Error> + Send + Sync + 'static,
{
    let listen = Arc::new(listen);
    if let Some(chosen) = chosen() {
        let opened = open_chosen(chosen, Arc::clone(&listen));
        if let Err(Some(problem)) = &opened {
            eprintln!("The chosen microphone would not open: {problem:?}");
        }
        REFUSED.store(matches!(opened, Err(Some(_))), Ordering::SeqCst);
        if let Ok(open) = opened {
            return Ok(open);
        }
    }
    let heard = default_microphone()?;
    let (stream, with) = listen(&heard).map_err(Closed::Configuration)?;
    stream.play().map_err(Closed::Start)?;
    Ok(Open {
        stream,
        heard,
        with,
    })
}

/// Open the chosen microphone. The error is empty when it is not here.
#[cfg(not(target_os = "linux"))]
fn open_chosen<T, L>(chosen: Choice, listen: Arc<L>) -> Result<Open<T>, Option<Closed>>
where
    L: Fn(&Heard) -> Result<(cpal::Stream, T), cpal::Error>,
{
    let heard = find(&chosen).ok_or(None)?.map_err(Some)?;
    let configuration = |error| Some(Closed::Configuration(error));
    let (stream, with) = listen(&heard).map_err(configuration)?;
    stream.play().map_err(|error| Some(Closed::Start(error)))?;
    Ok(Open {
        stream,
        heard,
        with,
    })
}

/// The same, over a sound server that may never answer. It says that a
/// microphone is open when the first sound comes, and from a broken one none
/// does: that is given up, and shut on the way out.
#[cfg(target_os = "linux")]
fn open_chosen<T, L>(chosen: Choice, listen: Arc<L>) -> Result<Open<T>, Option<Closed>>
where
    T: Send + 'static,
    L: Fn(&Heard) -> Result<(cpal::Stream, T), cpal::Error> + Send + Sync + 'static,
{
    #[derive(Default)]
    struct Opening {
        given_up: bool,
        stream: Option<Arc<cpal::Stream>>,
    }
    fn lock(opening: &Mutex<Opening>) -> std::sync::MutexGuard<'_, Opening> {
        opening
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
    let opening = Arc::new(Mutex::new(Opening::default()));
    let shared = Arc::clone(&opening);
    let opened = within(move || {
        let heard = find(&chosen).ok_or(None)?.map_err(Some)?;
        let configuration = |error| Some(Closed::Configuration(error));
        let (stream, with) = listen(&heard).map_err(configuration)?;
        let stream = Arc::new(stream);
        {
            let mut opening = lock(&shared);
            if opening.given_up {
                return Err(None);
            }
            opening.stream = Some(Arc::clone(&stream));
        }
        let played = stream.play();
        lock(&shared).stream = None;
        played.map_err(|error| Some(Closed::Start(error)))?;
        // Nobody else has it, unless it was given up this very moment.
        let stream = Arc::into_inner(stream).ok_or(None)?;
        Ok(Open {
            stream,
            heard,
            with,
        })
    });
    opened.unwrap_or_else(|| {
        let mut opening = lock(&opening);
        opening.given_up = true;
        if let Some(stream) = opening.stream.take() {
            std::thread::spawn(move || stream.pause());
        }
        Err(Some(Closed::Start(cpal::Error::with_message(
            cpal::ErrorKind::DeviceNotAvailable,
            "no sound came from it",
        ))))
    })
}

/// The system's own microphone.
fn default_microphone() -> Result<Heard, Closed> {
    let host = system().ok_or(Closed::NoDevice)?;
    let device = host.default_input_device().ok_or(Closed::NoDevice)?;
    let config = device.default_input_config();
    #[cfg(windows)]
    let (device, config) = match config {
        // WASAPI can reject the default-interface activation while the
        // underlying endpoint is still available. Open that same device by ID.
        Err(error) => {
            let Some(endpoint) = device.id().ok().and_then(|id| host.device_by_id(&id)) else {
                return Err(Closed::Configuration(error));
            };
            let config = endpoint.default_input_config();
            (endpoint, config)
        }
        Ok(config) => (device, Ok(config)),
    };
    let config = config.map_err(Closed::Configuration)?;
    Ok(Heard::of(device, config))
}

/// Whether an open microphone still hears.
///
/// One can be unplugged in the middle, and what is said then is lost. Some
/// sound systems report it. A sound server may say nothing, and Windows calls
/// the stream invalid also when only another microphone became its own and
/// this one goes on. So its sound decides: a microphone that is there always
/// gives some, and that of a muted one is silence.
pub struct Hearing {
    began: Instant,
    /// When sound came last, in milliseconds since `began`, and 0 before the
    /// first: a headset may take its time to turn its microphone on.
    heard_at: AtomicU64,
    /// The sound system has said that the stream may be over.
    is_doubted: AtomicBool,
    is_over: AtomicBool,
}

impl Default for Hearing {
    fn default() -> Self {
        Hearing {
            began: Instant::now(),
            heard_at: AtomicU64::new(0),
            is_doubted: AtomicBool::new(false),
            is_over: AtomicBool::new(false),
        }
    }
}

impl Hearing {
    /// So many milliseconds without any sound are the end of it, and fewer
    /// where the sound system has its doubts too.
    const SILENT: u64 = 3_000;
    const SILENT_IN_DOUBT: u64 = 1_000;

    /// How often it is looked at while it is open.
    const LOOKS: Duration = Duration::from_millis(250);

    fn time(&self) -> u64 {
        self.began.elapsed().as_millis() as u64
    }

    /// Sound came, also if it is silence.
    pub fn heard(&self) {
        self.heard_at.store(self.time().max(1), Ordering::Relaxed);
    }

    /// The stream reported an error. Most of them are a glitch.
    pub fn failed(&self, error: cpal::ErrorKind) {
        use cpal::ErrorKind::{
            BackendError, DeviceNotAvailable, HostUnavailable, StreamInvalidated,
        };
        match error {
            DeviceNotAvailable | HostUnavailable => self.is_over.store(true, Ordering::Relaxed),
            StreamInvalidated | BackendError => self.is_doubted.store(true, Ordering::Relaxed),
            _ => {}
        }
    }

    /// Whether the sound system has said that the stream is over, or may be.
    /// For one that may be silent for long and still be there.
    pub fn has_failed(&self) -> bool {
        self.is_over.load(Ordering::Relaxed) || self.is_doubted.load(Ordering::Relaxed)
    }

    /// Whether nothing more will come from it.
    pub fn is_lost(&self) -> bool {
        self.is_lost_at(self.time())
    }

    fn is_lost_at(&self, now: u64) -> bool {
        let patience = if self.is_doubted.load(Ordering::Relaxed) {
            Self::SILENT_IN_DOUBT
        } else {
            Self::SILENT
        };
        let heard_at = self.heard_at.load(Ordering::Relaxed);
        self.is_over.load(Ordering::Relaxed)
            || (heard_at > 0 && now.saturating_sub(heard_at) > patience)
    }

    /// Calls `then` when it is lost, on a thread of its own, and not once
    /// nobody holds it any more: then its recording has ended.
    pub fn when_lost(self: &Arc<Self>, then: impl FnOnce() + Send + 'static) {
        let hearing = Arc::downgrade(self);
        let looking = std::thread::Builder::new().name("openramble-microphone".into());
        let looking = looking.spawn(move || {
            let mut was_lost = false;
            #[cfg(target_os = "linux")]
            let mut left = Left::default();
            loop {
                std::thread::sleep(Self::LOOKS);
                #[cfg(target_os = "linux")]
                let is_none_left = left.is_none();
                let Some(hearing) = hearing.upgrade() else {
                    return;
                };
                #[cfg(target_os = "linux")]
                if is_none_left {
                    hearing.failed(cpal::ErrorKind::DeviceNotAvailable);
                }
                // Twice: a computer that wakes up has heard nothing for hours,
                // and hears again a moment later.
                let is_lost = hearing.is_lost();
                if is_lost && was_lost {
                    break;
                }
                was_lost = is_lost;
            }
            then();
        });
        if let Err(error) = looking {
            eprintln!("Nobody looks whether the microphone still hears: {error}");
        }
    }
}

/// Whether the sound server has any microphone left.
///
/// It moves the recording of one that is unplugged to another, which goes on
/// hearing the person. Without another one PulseAudio moves it to what the
/// speakers play, and that would be written down as their words.
#[cfg(target_os = "linux")]
#[derive(Default)]
struct Left {
    looks: u32,
    had_some: bool,
    without: u32,
}

#[cfg(target_os = "linux")]
impl Left {
    /// The server is asked each second.
    const ASKS: u32 = 4;

    fn is_none(&mut self) -> bool {
        self.looks += 1;
        if self.looks % Self::ASKS == 0 {
            let count = || server::ask(|host| Ok(microphones_of(host)?.len()));
            self.counted(within(count).flatten());
        }
        self.without > 1
    }

    /// Nothing where no server answered. Twice without any, because a headset
    /// that changes how it is connected goes away and comes back.
    fn counted(&mut self, count: Option<usize>) {
        match count {
            Some(0) if self.had_some => self.without += 1,
            Some(0) | None => {}
            Some(_) => {
                self.had_some = true;
                self.without = 0;
            }
        }
    }
}

/// How the sound of `device` is to arrive.
pub fn stream_config(
    device: &cpal::Device,
    config: &cpal::SupportedStreamConfig,
) -> cpal::StreamConfig {
    #[cfg_attr(not(target_os = "linux"), allow(unused_mut))]
    let mut wanted: cpal::StreamConfig = (*config).into();
    // A sound server hands over two seconds at a time unless it is told not
    // to: nothing would move while a person speaks, and what they said last
    // would be missing.
    #[cfg(target_os = "linux")]
    if device
        .id()
        .is_ok_and(|id| id.host() == cpal::HostId::PulseAudio)
    {
        wanted.buffer_size = cpal::BufferSize::Fixed((config.sample_rate() / 25).max(1));
    }
    #[cfg(not(target_os = "linux"))]
    let _ = device;
    wanted
}

#[cfg(windows)]
fn switches_allow() -> bool {
    use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
    use winreg::RegKey;
    const STORE: &str = r"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
    let read = |root, path: &str| -> Option<String> {
        RegKey::predef(root)
            .open_subkey(path)
            .and_then(|key| key.get_value::<String, _>("Value"))
            .ok()
    };
    let machine = read(HKEY_LOCAL_MACHINE, STORE);
    let apps = read(HKEY_CURRENT_USER, STORE);
    let desktop_apps = read(HKEY_CURRENT_USER, &format!(r"{STORE}\NonPackaged"));
    allowed(&[machine.as_deref(), apps.as_deref(), desktop_apps.as_deref()])
}

#[cfg(not(windows))]
fn switches_allow() -> bool {
    true
}

fn has_device() -> bool {
    if chosen().is_some() && now().missing.is_none() {
        return true;
    }
    let Some(device) = system().and_then(|host| host.default_input_device()) else {
        return false;
    };
    // Windows names a default input only when one exists. ALSA always names
    // "default", so on Linux the device has to be opened far enough to say
    // what it records; that is a moment, and nothing is recorded.
    cfg!(windows) || device.default_input_config().is_ok()
}

/// Open the page of Windows Settings where the microphone switches are.
/// Elsewhere there is no such page, so nothing is opened.
pub fn open_settings() -> Result<(), String> {
    #[cfg(windows)]
    {
        tauri_plugin_opener::open_url("ms-settings:privacy-microphone", None::<&str>)
            .map_err(|error| error.to_string())
    }
    #[cfg(not(windows))]
    {
        Err("this system has no microphone settings page".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn one(id: &str, name: &str) -> Choice {
        Choice {
            id: id.into(),
            name: name.into(),
        }
    }

    fn names(devices: &[(&str, &str)]) -> Vec<(String, String)> {
        let devices = devices.iter().map(|(id, name)| (one(id, name), ()));
        readable(devices.collect())
            .into_iter()
            .map(|(it, ())| (it.id, it.name))
            .collect()
    }

    fn listed(devices: &[(&str, &str)]) -> Vec<(String, String)> {
        devices
            .iter()
            .map(|(id, name)| (id.to_string(), name.to_string()))
            .collect()
    }

    /// What `arecord -L` says on a laptop with a USB microphone, as cpal hands
    /// it on.
    #[test]
    fn alsa_shows_each_card_once_under_its_own_name() {
        let seen = names(&[
            (
                "alsa:null",
                "Discard all samples (playback) or generate zero samples",
            ),
            (
                "alsa:default",
                "Default ALSA Output (currently PipeWire Media Server)",
            ),
            ("alsa:pipewire", "PipeWire Sound Server"),
            ("alsa:hw:CARD=PCH,DEV=0", "HDA Intel PCH, ALC257 Analog"),
            ("alsa:plughw:CARD=PCH,DEV=0", "HDA Intel PCH, ALC257 Analog"),
            ("alsa:sysdefault:CARD=PCH", "HDA Intel PCH, ALC257 Analog"),
            ("alsa:front:CARD=PCH,DEV=0", "HDA Intel PCH, ALC257 Analog"),
            ("alsa:plughw:CARD=Yeti,DEV=0", "Blue Yeti, USB Audio"),
            ("alsa:dsnoop:CARD=Yeti,DEV=0", "Blue Yeti, USB Audio"),
            ("alsa:plughw:CARD=0,DEV=0", "HDA Intel PCH, ALC257 Analog"),
            ("alsa:plughw:CARD=1,DEV=0", "Blue Yeti, USB Audio"),
        ]);
        assert_eq!(
            seen,
            listed(&[
                ("alsa:plughw:CARD=PCH,DEV=0", "HDA Intel PCH, ALC257 Analog"),
                ("alsa:plughw:CARD=Yeti,DEV=0", "Blue Yeti, USB Audio"),
            ])
        );
        // Without the names, the numbers are all there is.
        let numbered = [("alsa:plughw:CARD=1,DEV=0", "Blue Yeti, USB Audio")];
        assert_eq!(names(&numbered), listed(&numbered));
    }

    #[test]
    fn what_the_speakers_play_is_no_microphone() {
        let yeti = (
            "pulseaudio:alsa_input.usb-Blue_Yeti-00.analog-stereo",
            "Blue Yeti",
        );
        let seen = names(&[
            (
                "pulseaudio:alsa_output.pci-0000_00_1f.3.analog-stereo.monitor",
                "Аудиомонитор встроенного звука",
            ),
            yeti,
        ]);
        assert_eq!(seen, listed(&[yeti]));
    }

    #[test]
    fn two_alike_are_told_apart_and_one_without_a_name_is_left_out() {
        let seen = names(&[
            ("wasapi:{a}", "Microphone (USB Audio)"),
            ("wasapi:{b}", " Microphone (USB Audio) "),
            ("wasapi:{b}", "Microphone (USB Audio)"),
            ("wasapi:{c}", "  "),
        ]);
        assert_eq!(
            seen,
            listed(&[
                ("wasapi:{a}", "Microphone (USB Audio)"),
                ("wasapi:{b}", "Microphone (USB Audio) (2)"),
            ])
        );
    }

    #[test]
    fn without_a_choice_the_systems_own_hears() {
        let list = vec![one("a", "Built-in"), one("b", "Yeti")];
        let now = Microphones::of(None, false, list.clone(), Some("Built-in".into()));
        assert_eq!(
            serde_json::to_value(now).unwrap(),
            serde_json::json!({
                "chosen": null,
                "missing": null,
                "inUse": "Built-in",
                "list": [{ "id": "a", "name": "Built-in" }, { "id": "b", "name": "Yeti" }],
            })
        );
        let nothing = Microphones::of(None, false, Vec::new(), None);
        assert_eq!(nothing.in_use, None);
    }

    #[test]
    fn the_chosen_one_hears_while_it_is_here() {
        let list = vec![one("a", "Built-in"), one("b", "Yeti")];
        let yeti = Some(one("b", "Yeti"));
        let here = Microphones::of(yeti.clone(), false, list.clone(), Some("Built-in".into()));
        assert_eq!(here.chosen.as_deref(), Some("b"));
        assert_eq!(here.missing, None);
        assert_eq!(here.in_use.as_deref(), Some("Yeti"));

        // Unplugged: it stays the choice, and the page says who hears.
        let gone = Microphones::of(
            yeti.clone(),
            false,
            vec![list[0].clone()],
            Some("Built-in".into()),
        );
        assert_eq!(gone.chosen.as_deref(), Some("b"));
        assert_eq!(gone.missing.as_deref(), Some("Yeti"));
        assert_eq!(gone.in_use.as_deref(), Some("Built-in"));

        // There, but another program holds it.
        let refused = Microphones::of(yeti, true, list, Some("Built-in".into()));
        assert_eq!(refused.missing.as_deref(), Some("Yeti"));
        assert_eq!(refused.in_use.as_deref(), Some("Built-in"));
    }

    /// Windows gives a microphone another id in another socket.
    #[test]
    fn the_chosen_one_is_known_by_its_name_in_another_socket() {
        let yeti = one("old", "Yeti");
        let moved = vec![one("a", "Built-in"), one("new", "Yeti")];
        let now = Microphones::of(Some(yeti.clone()), false, moved, None);
        assert_eq!(now.chosen.as_deref(), Some("new"));
        assert_eq!(now.missing, None);
        // Which of two would be a guess.
        let two = [one("x", "Yeti"), one("y", "Yeti")];
        assert_eq!(position(&yeti, &two), None);
    }

    #[test]
    fn any_switch_at_deny_turns_the_microphone_off() {
        assert!(allowed(&[None, None, None]));
        assert!(allowed(&[Some("Allow"), Some("Allow"), Some("Allow")]));
        assert!(!allowed(&[Some("Allow"), Some("Allow"), Some("Deny")]));
        assert!(!allowed(&[Some("Deny"), None, None]));
        // Something Windows might write one day is not a refusal.
        assert!(allowed(&[Some("Prompt"), None, None]));
    }

    /// A buffer that ran over is a glitch, and a microphone that is gone is not.
    #[test]
    fn a_microphone_is_lost_when_it_is_gone_and_not_when_it_stumbles() {
        use cpal::ErrorKind;
        let hearing = Hearing::default();
        // Before its first sound it may take its time.
        assert!(!hearing.is_lost_at(60_000));
        hearing.heard();
        let at = hearing.heard_at.load(Ordering::Relaxed);
        for glitch in [
            ErrorKind::Xrun,
            ErrorKind::RealtimeDenied,
            ErrorKind::DeviceChanged,
            ErrorKind::DeviceBusy,
        ] {
            hearing.failed(glitch);
        }
        assert!(!hearing.is_lost_at(at + 2_000));
        assert!(
            hearing.is_lost_at(at + 3_001),
            "a sound server says nothing"
        );

        // Another microphone became the system's own, and this one goes on.
        hearing.failed(ErrorKind::StreamInvalidated);
        assert!(!hearing.is_lost_at(at + 900));
        assert!(hearing.is_lost_at(at + 1_001));

        hearing.failed(ErrorKind::DeviceNotAvailable);
        assert!(hearing.is_lost_at(at), "unplugged");
    }

    /// Where the list never had one, the one that hears is just not in it.
    #[test]
    #[cfg(target_os = "linux")]
    fn no_microphone_is_left_only_where_there_was_one() {
        let mut left = Left::default();
        for count in [Some(0), None, Some(0), Some(2), Some(0), None, Some(1)] {
            left.counted(count);
            assert!(left.without < 2, "{count:?}");
        }
        left.counted(Some(0));
        left.counted(Some(0));
        assert_eq!(left.without, 2);
    }

    #[test]
    fn a_lost_microphone_is_told_once_and_a_recording_that_ended_is_not() {
        let (say, told) = channel();
        let tell = |what: &'static str| {
            let say = say.clone();
            move || say.send(what).unwrap()
        };
        let [lost, ended, hears] = [0, 1, 2].map(|_| Arc::new(Hearing::default()));
        for one in [&lost, &ended, &hears] {
            one.heard();
        }
        lost.when_lost(tell("lost"));
        ended.when_lost(tell("ended"));
        hears.when_lost(tell("hears"));
        lost.failed(cpal::ErrorKind::DeviceNotAvailable);
        ended.failed(cpal::ErrorKind::DeviceNotAvailable);
        drop(ended);
        assert_eq!(told.recv_timeout(PATIENCE), Ok("lost"));
        assert!(told.recv_timeout(Hearing::LOOKS * 3).is_err());
    }

    /// The switch is the person's to turn on from here, so it is asked first.
    #[test]
    fn a_switch_that_is_off_comes_before_a_missing_device() {
        assert_eq!(decide(false, false), Microphone::Off);
        assert_eq!(decide(false, true), Microphone::Off);
        assert_eq!(decide(true, false), Microphone::Missing);
        assert_eq!(decide(true, true), Microphone::Ready);
    }

    #[test]
    fn the_page_reads_the_answer_as_a_word() {
        assert_eq!(
            serde_json::to_value(Microphone::Off).unwrap(),
            serde_json::json!("off")
        );
        assert_eq!(
            serde_json::to_value(Microphone::Missing).unwrap(),
            serde_json::json!("missing")
        );
        assert_eq!(
            serde_json::to_value(Microphone::Ready).unwrap(),
            serde_json::json!("ready")
        );
    }
}
