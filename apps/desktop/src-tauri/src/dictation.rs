//! One dictation, run.
//!
//! Everything decidable was decided in `ramble-core` and `ramble-text`; what
//! happens here is the calling. The order below is the product: press starts the
//! microphone, release stops it, and between the two nothing may be lost.

use crate::adapters::capture::{Capture, CaptureError};
use crate::adapters::inject::{self, InjectError, Target};
use crate::adapters::media::{MediaPauseController, Wishes};
use crate::adapters::player::Sound;
use crate::cafe::{self, Cafe};
use crate::engine_use::{Dictating, EngineUse, Line, Place};
use crate::on_disk::{TakeFiles, TakeFolder};
use crate::roadmap::{NextPart, RoadmapService};
use crate::said::{Lengths, Look};
use crate::session::{heard_nothing, heard_only_silence, Outcome, Refusal};
use crate::stream::{
    finish_for_take, settle_pauses, timed, Answer, Heard, LiveWords, Review, Shown, StreamedTake,
};
use crate::take::{Ending, KeyJob, Waiting};
use crate::unfinished::HeldTakes;
use crate::voice_lock::VoiceLockService;
use ramble_audio::quiet;
use ramble_audio::wind::{self, Wind};
use ramble_core::segmenter::{self, SpeechSegmenter};
use ramble_core::session::{DictationState, DurationPolicy, Effect, Event, SessionMachine};
use ramble_core::voice_lock::{TimedWord, VoiceLockFilterMode, VoiceLockWordFilterResult};
use ramble_engine::{Cut, Engine, EngineError, SpeakerConditioning, Watch};
use ramble_history::flags::MomentFlag;
use ramble_history::kept::{self, Unread};
use ramble_history::stats::count_words;
use ramble_history::{HistoryEntry, HistoryStore, ReferenceDate, UnconfirmedWords};
use ramble_model::{Manifest, ModelState, ModelStore};
use ramble_text::paragraphs;
use ramble_text::pipeline::TextPipeline;
use ramble_text::TimedWordSpan;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

mod cleaner;
mod hebrew;
mod second;
pub use second::SecondEarModel;

/// Voice 5.2 can emit a full sentence from continuous babble with the owner
/// silent. Only hold a *whole* take for review. Never remove individual words.
/// The speaker features are already computed for the recognizer, one row per
/// 80 ms (short and long similarity, relative log10 RMS, voiced).
fn crowd_pause(fddt: &[f32], span_ms: u32, vad: impl FnOnce() -> Option<Vec<f32>>) -> bool {
    let n = fddt.len() / 4;
    // At least four seconds, with words spanning 80% of the take. A short
    // reply in the middle or at the end of a noisy recording is not a pause.
    if !(50..=375).contains(&n) || fddt.len() != n * 4 || (span_ms as usize) < n * 64 {
        return false;
    }
    let mut voiced = 0;
    let (mut similarity, mut level, mut power) = (0.0, 0.0, 0.0);
    for row in fddt.chunks_exact(4) {
        if !row.iter().all(|v| v.is_finite()) {
            return false;
        }
        if row[3] >= 0.5 {
            voiced += 1;
            similarity += row[1];
        }
        level += row[2];
        power += row[2] * row[2];
    }
    // Steady level (under 4 dB standard deviation) and weak owner evidence.
    let mean = level / n as f32;
    if voiced * 100 < 98 * n
        || similarity >= 0.10 * voiced as f32
        || power / n as f32 - mean * mean >= 0.04
    {
        return false;
    }
    // Preserve even a single 640 ms owner turn on either time scale.
    for window in fddt.windows(8 * 4).step_by(4) {
        if (0..2).any(|k| window.chunks_exact(4).map(|row| row[k]).sum::<f32>() >= 8.0 * 0.25) {
            return false;
        }
    }
    // Only pay for the speech detector on ambiguous takes. Crowd mixtures
    // have continuous activity with intermittent high-confidence speech.
    let Some(p) = vad() else { return false };
    if p.len().abs_diff(n) > 1 || p.iter().any(|v| !(0.0..=1.0).contains(v)) {
        return false;
    }
    let strong = p.iter().filter(|&&v| v > 0.99).count();
    p.iter().sum::<f32>() > 0.85 * p.len() as f32 && strong * 8 >= p.len() && strong * 2 < p.len()
}

#[derive(Clone, Copy, PartialEq)]
enum VoiceRoute {
    WordFilter,
    Conditioned,
    Review,
    StrangerAlone,
}

impl VoiceRoute {
    fn of(conditioned: bool, review: Option<Review>) -> Self {
        match review {
            Some(Review::Crowd) => Self::Review,
            Some(Review::StrangerAlone) => Self::StrangerAlone,
            None if conditioned => Self::Conditioned,
            None => Self::WordFilter,
        }
    }

    fn conditioned(self) -> bool {
        matches!(self, Self::Conditioned | Self::StrangerAlone)
    }
}

enum NameCheck {
    Automatic(Box<hebrew::Backup>),
    OnTake,
    Second(Box<second::Check>),
    AfterPause,
    TextOnly,
}

/// The model the Mac ships, OpenRamble Voice v5 in Q8_0.
const MAC_MANIFEST: &str =
    include_str!("../../../../Packages/LocalASR/Sources/LocalASR/Resources/model-manifest.json");

/// Download Voice 5.1 on Windows and Linux. Version 0.58.0 shipped 5.2,
/// which must keep working offline until 5.1 is verified on disk.
const CPU_MANIFEST: &str = include_str!("../model-manifest.json");
const PREVIOUS_CPU_MANIFEST: &str = include_str!("../previous-model-manifest.json");
const SPEAKER_MANIFEST: &str = include_str!("../speaker-model-manifest.json");

/// A Mac running this app shares the Swift app's install, which is keyed by
/// model and revision rather than by file, so it must ask for the same file.
const SHIPPING_MANIFEST: &str = if cfg!(target_os = "macos") {
    MAC_MANIFEST
} else {
    CPU_MANIFEST
};

/// Sealed desktop default TDT beam width (`token_reward = 0.0`, no external LM).
const DESKTOP_BEAM_WIDTH: usize = 4;

/// The volume that was found while the sound is turned down for a dictation.
const VOLUME_NOTE: &str = "volume.json";

/// The application's own directory for things it keeps.
pub fn support_root() -> Option<PathBuf> {
    let models = models_root()?;
    // Models live inside it, so its parent is the root itself.
    models.parent().map(Path::to_path_buf)
}

/// Where installed models live on this platform.
///
/// The macOS path matches what the Swift app already uses, so a Mac running both
/// shares one model download rather than keeping two.
pub fn models_root() -> Option<PathBuf> {
    Some(models_root_from(
        std::env::var("OPENRAMBLE_SUPPORT_ROOT").ok(),
        std::env::var("LOCALAPPDATA").ok(),
        std::env::var("XDG_DATA_HOME").ok(),
        home_directory()?,
    ))
}

/// The person's home folder.
pub fn home_directory() -> Option<PathBuf> {
    std::env::var("HOME")
        .or_else(|_| std::env::var("USERPROFILE"))
        .ok()
        .map(PathBuf::from)
}

/// The same decision, with the environment handed in.
///
/// Split out so it can be tested without setting process-wide variables. Rust
/// tests share one environment across parallel threads, so a test that calls
/// `set_var` changes what every other test reads. That is not hypothetical: the
/// version of this that set the variable passed here and failed on Linux, purely
/// on which thread ran first.
pub fn models_root_from(
    support_root: Option<String>,
    local_app_data: Option<String>,
    xdg_data_home: Option<String>,
    home: PathBuf,
) -> PathBuf {
    if let Some(root) = support_root {
        return PathBuf::from(root).join("Models");
    }
    if cfg!(target_os = "macos") {
        home.join("Library/Application Support/OpenRamble/Models")
    } else if cfg!(windows) {
        // Local rather than roaming, so a corporate profile sync does not try to
        // copy 739 MB around.
        local_app_data
            .map(|local| PathBuf::from(local).join("OpenRamble/Models"))
            .unwrap_or_else(|| home.join("AppData/Local/OpenRamble/Models"))
    } else {
        xdg_data_home
            .map(|data| PathBuf::from(data).join("openramble/models"))
            .unwrap_or_else(|| home.join(".local/share/openramble/models"))
    }
}

/// The name of a dictation and the moment it belongs to.
#[derive(Clone)]
struct Stamp {
    id: String,
    date: ReferenceDate,
}

impl Stamp {
    #[cfg(test)]
    fn now() -> Self {
        Stamp {
            id: new_take_id(),
            date: ReferenceDate::now(),
        }
    }

    /// Of the dictation whose sound is in these files: it is said now, and has
    /// their name.
    fn of(files: Option<&TakeFiles>) -> Self {
        Self::for_take(files, None)
    }

    fn for_take(files: Option<&TakeFiles>, take_id: Option<&str>) -> Self {
        let id = take_id
            .map(str::to_string)
            .or_else(|| files.map(|files| files.id().to_string()))
            .unwrap_or_else(new_take_id);
        Stamp {
            id,
            date: ReferenceDate::now(),
        }
    }
}

fn ids(rows: &[HistoryEntry]) -> Vec<String> {
    rows.iter().map(|row| row.id.clone()).collect()
}

fn new_take_id() -> String {
    static LAST: AtomicU64 = AtomicU64::new(0);
    let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    let now = since.map_or(0, |since| {
        u64::try_from(since.as_nanos()).unwrap_or(u64::MAX)
    });
    let mut prev = LAST.load(Ordering::Relaxed);
    let next = loop {
        let candidate = now.max(prev.saturating_add(1));
        match LAST.compare_exchange_weak(prev, candidate, Ordering::Relaxed, Ordering::Relaxed) {
            Ok(_) => break candidate,
            Err(seen) => prev = seen,
        }
    };
    format!("{next:x}")
}

/// How much audio a take actually contains.
///
/// Deliberately not the wall clock. The two differ in exactly the case the
/// silent-input rule exists for: a muted or occupied microphone returns nothing
/// while the clock keeps running, and by the clock that reads as a perfectly
/// good three-second take. It would go to the engine, come back empty, and the
/// person would be told nothing at all.
fn recorded_duration(sample_count: usize, rate: u32) -> std::time::Duration {
    if rate == 0 {
        return std::time::Duration::ZERO;
    }
    std::time::Duration::from_secs_f64(sample_count as f64 / rate as f64)
}

/// How finished words leave the app.
///
/// Handed in rather than called directly, so the rules about words that could
/// not land can be checked without pasting into whatever is in front of the
/// person running the tests.
pub struct Delivery {
    /// Borrow the clipboard, send the paste shortcut, give the clipboard back.
    pub paste: fn(&str, Option<Target>) -> Result<(), InjectError>,
    /// Put the words on the clipboard and leave them there.
    pub copy: fn(&str) -> Result<(), InjectError>,
    /// Whether this desktop lets an application type into other windows at
    /// all. Where it does not, the clipboard is the delivery and the paste is
    /// the person's own.
    pub types_for_you: bool,
}

impl Delivery {
    fn system() -> Self {
        Delivery {
            paste: inject::insert,
            copy: inject::copy,
            types_for_you: session_types_for_you(),
        }
    }
}

fn session_types_for_you() -> bool {
    #[cfg(target_os = "linux")]
    {
        crate::adapters::linux_session::detect()
            .injection
            .types_for_you()
    }
    #[cfg(not(target_os = "linux"))]
    {
        true
    }
}

/// The dictation a recording in the window goes on with, and when it began to.
#[derive(Debug, Clone, PartialEq)]
pub struct Continuing {
    pub entry_id: String,
    pub began: ramble_history::ReferenceDate,
}

/// What became of a take recorded in the app's own window. It is typed
/// nowhere, so the window has to say where it went.
///
/// No `Debug`, for the reason `Outcome` carries no words.
#[derive(Clone, Default, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowTake {
    /// Its words, when History has not kept them and nothing else has them.
    pub unkept: Option<String>,
    /// Voice Lock took it for somebody else's voice.
    pub voice_locked: bool,
    /// It was to go on with a dictation that could not take it, so it is a
    /// dictation of its own.
    pub kept_apart: bool,
    /// Nothing was heard, or cleanup took every word of it back.
    pub nothing_to_insert: bool,
    /// There was sound, and no words were recognized in it. The list has it.
    pub nothing_recognized: bool,
    /// It reached the longest a recording may be, and its last words are missing.
    pub truncated: bool,
}

/// Both sessions share one mapped model. Only ordinary recognition owns
/// the slot in Dictation. A second listen borrows the model and can run
/// out of time without holding up another piece or the next dictation.
struct Sessions {
    words: Engine,
    pause: Mutex<Option<Engine>>,
}

/// How `recognize_slot` applies Voice Lock for a recognition call.
#[derive(Clone, Copy)]
struct VoiceLockUse<'a> {
    service: &'a VoiceLockService,
    device_uid: Option<&'a str>,
    /// True in Reed aloud: use the known voiceprint even if Voice Lock is
    /// toggled off in Settings, and never enroll.
    force_known: bool,
}

/// The recognizer, once it is loaded, and the folder of its model.
type LoadedEngine = Option<(PathBuf, Arc<Sessions>)>;

/// What the person taught, as the engine wants to know it.
#[derive(Clone, Default)]
struct Vocabulary {
    /// The words to lean toward, as they are written.
    words: Vec<String>,
    /// What their dictionary looks for afterwards, which has to stay as it was heard.
    /// This app has no voice snippets, so none are in here.
    forms: Vec<(String, bool)>,
    /// Refresh the forms when either the dictionary or the history changes.
    personal: Arc<[ramble_text::dictionary::DictionaryReplacement]>,
    own_names: Vec<String>,
}

impl Vocabulary {
    fn refresh_forms(&mut self) {
        self.forms =
            ramble_text::taught::taught_forms_with_names(&self.personal, &[], &self.own_names);
    }
}

/// Sound for the engine at its own rate, and where it was cut out of a longer take.
#[derive(Clone, Copy)]
struct Clip<'a> {
    samples: &'a [f32],
    cut: Cut,
    pause: bool,
}

impl<'a> From<&'a [f32]> for Clip<'a> {
    /// A whole one.
    fn from(samples: &'a [f32]) -> Self {
        let cut = Cut::default();
        Clip {
            samples,
            cut,
            pause: false,
        }
    }
}

#[derive(Default)]
struct DeleteGate {
    /// Takes whose microphone has closed and that have not finished publishing
    /// yet, with the retire flag of any raw file on disk.
    in_flight: HashMap<String, Option<Arc<AtomicBool>>>,
    /// In-flight closed takes covered by a `delete_all` call.
    deleted: HashSet<String>,
}

/// Tracks one closed-microphone take from release through History write.
pub(crate) struct TrackedTake {
    id: String,
    gate: Arc<Mutex<DeleteGate>>,
}

impl TrackedTake {
    fn id(&self) -> &str {
        &self.id
    }

    pub(crate) fn is_deleted(&self) -> bool {
        self.gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .deleted
            .contains(&self.id)
    }
}

impl Drop for TrackedTake {
    fn drop(&mut self) {
        let mut gate = self
            .gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        gate.in_flight.remove(&self.id);
        gate.deleted.remove(&self.id);
    }
}

/// One dictation's contribution inside the waiting block.
struct WaitingPart {
    id: Option<String>,
    words: String,
    kept_nowhere_else: bool,
}

/// Waiting words together with each take's own part, so deleting one take
/// removes only its own words.
struct WaitingTake {
    parts: Vec<WaitingPart>,
    waiting: Waiting,
}

impl WaitingTake {
    fn new(id: Option<String>, waiting: Waiting) -> Self {
        let part = WaitingPart {
            id,
            words: waiting.words.clone(),
            kept_nowhere_else: waiting.kept_nowhere_else,
        };
        WaitingTake {
            parts: vec![part],
            waiting,
        }
    }

    fn joined_by(mut self, next: WaitingTake) -> Self {
        self.parts.extend(next.parts);
        WaitingTake {
            parts: self.parts,
            waiting: self.waiting.joined_by(next.waiting),
        }
    }

    fn ids(&self) -> Vec<String> {
        self.parts
            .iter()
            .filter_map(|part| part.id.clone())
            .collect()
    }

    fn has_id(&self, id: &str) -> bool {
        self.parts.iter().any(|part| part.id.as_deref() == Some(id))
    }

    /// Remove parts belonging to `ids`. Returns `(changed, is_empty)`.
    fn remove_ids(&mut self, ids: &[&str]) -> (bool, bool) {
        let before = self.parts.len();
        self.parts
            .retain(|part| part.id.as_deref().is_none_or(|id| !ids.contains(&id)));
        if self.parts.len() == before {
            return (false, self.parts.is_empty());
        }
        if self.parts.is_empty() {
            return (true, true);
        }
        self.waiting.words = self
            .parts
            .iter()
            .map(|part| part.words.as_str())
            .collect::<Vec<_>>()
            .join(" ");
        self.waiting.kept_nowhere_else = self.parts.iter().any(|part| part.kept_nowhere_else);
        // Anything copied earlier included the deleted words too.
        self.waiting.copied = false;
        (true, false)
    }
}

/// The running dictation service.
pub struct Dictation {
    /// Of the take that records.
    machine: Mutex<SessionMachine>,
    /// Of the one that is written down. A next take may record meanwhile.
    writing: Mutex<SessionMachine>,
    /// The dictations that are over and not written down yet.
    line: Arc<Line>,
    capture: Mutex<Option<Capture>>,
    stream: Mutex<Option<StreamedTake>>,
    /// Voice Lock audience `(is_enabled, knows_voice, reset_generation)` when the open take began.
    stream_audience: Mutex<Option<(bool, bool, u64)>>,
    second: second::SecondEars,
    cleaner: cleaner::CleanerSlot,
    machine_capability: OnceLock<cleaner::MachineCapabilitySlot>,
    active_take_policy: Mutex<Option<ramble_core::slow_machine::TakeChainPolicy>>,
    hebrew: hebrew::Switch,
    /// Loaded when the app starts or a dictation begins, and kept.
    ///
    /// Kept, emphatically. Unloading between takes is what made the Mac slow and
    /// unpredictable: the next take pays a cold load, and a person cannot tell a
    /// cold load from a broken app.
    engine: Arc<Mutex<LoadedEngine>>,
    engine_use: Arc<EngineUse>,
    /// What the person taught, for the recognition engine.
    vocabulary: Arc<Mutex<Vocabulary>>,
    pipeline: Mutex<TextPipeline>,
    store: ModelStore,
    speaker_store: ModelStore,
    previous_store: Option<ModelStore>,
    history: HistoryStore,
    preferences: Arc<crate::preferences::PreferencesStore>,
    roadmap: Arc<RoadmapService>,
    dictionary_directory: PathBuf,
    voice_lock: Arc<VoiceLockService>,
    /// The last lesson of the voice, while its page is open.
    cafe: Cafe,
    media: MediaPauseController,
    pub(crate) delivery: Delivery,
    /// Words that could not land. In memory only: they are in History as
    /// well, and keeping them anywhere else would be a third store.
    waiting: Mutex<Option<WaitingTake>>,
    /// The sound of those words, while they are nowhere but in the block: when
    /// Ramble quits or ends, the next start finds it.
    waiting_files: Mutex<Vec<TakeFiles>>,
    /// Tracks closed-microphone takes across transcription and the queued writer
    /// so Delete all suppresses them by take id without touching open ones.
    delete_gate: Arc<Mutex<DeleteGate>>,
    /// Serializes publishing finished or recovered takes against `delete_all`.
    publish: Mutex<()>,
    /// Most recent non-suppressed dictation, its id and its text, kept in
    /// memory so tray "Copy last dictation" works even when retention is Never.
    last_dictation: Mutex<Option<(String, String)>>,
    /// Dictations that are nowhere but here: failed ones, and what Voice Lock
    /// left out, where History keeps nothing.
    held: HeldTakes,
    /// Where the sound of a dictation is until its words are written.
    folder: TakeFolder,
    /// The files of the take that is recording.
    files: Mutex<Option<TakeFiles>>,
    /// Held by whoever recognizes a failed dictation again, so that the button
    /// and the start of the app never write the same one twice.
    retrying: Mutex<()>,
    /// The failed dictation that is being recognized again, with whether it was
    /// marked to be tried at the next start.
    trying: Mutex<Option<(String, bool)>>,
    /// Ramble quits: no other failed dictation is begun.
    is_leaving: AtomicBool,
    /// Who writes the dictations whose words have landed. Until somebody is
    /// named, whoever dictates waits for the disk.
    writer: OnceLock<Box<dyn Fn(Landed) + Send + Sync>>,
    /// Called synchronously before a dictation opens the microphone, so another
    /// feature (such as Reed aloud) can close its microphone first.
    before_recording: OnceLock<Arc<dyn Fn() + Send + Sync>>,
    /// What was understood so far of the take that runs, for the window.
    live: Arc<LiveWords>,
    lengths: Lengths,
    /// In the place of a microphone and a model, for tests of what comes between.
    #[cfg(test)]
    pub(crate) stand_in: Option<StandIn>,
}

/// A microphone that has heard something the moment it opens, and what the
/// recognizer writes for a sound.
#[cfg(test)]
pub(crate) struct StandIn {
    pub hears: Box<dyn Fn() -> Capture + Send + Sync>,
    pub writes: Recognizer,
}

#[cfg(test)]
type Recognizer = Box<dyn Fn(&[f32]) -> String + Send + Sync>;

/// Where the words of a dictation went.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Landing {
    Typed,
    /// On the clipboard, for the person to paste.
    Copied,
    Nowhere,
}

/// What the microphone heard of one take.
struct ChainContext<'a> {
    released: std::time::Instant,
    waiting_since_ms: u64,
    deadline: ramble_core::chain::TakeDeadline,
    take_policy: ramble_core::slow_machine::TakeChainPolicy,
    early_english: Option<cleaner::LiveEarlyEnglish>,
    plain_text: &'a str,
    plain_words: &'a [TimedWordSpan],
    plain_route: VoiceRoute,
    cleaner_outcome: &'a cleaner::CleanedOutcome,
}

struct TakeSound {
    probe: Option<hebrew::Probe>,
    held: std::time::Duration,
    released: std::time::Instant,
    samples: Vec<f32>,
    second: Option<second::Reading>,
    leading: Option<second::leading::Leading>,
    cleaner: Option<cleaner::LiveCleaner>,
    early_english: Option<cleaner::LiveEarlyEnglish>,
    take_policy: ramble_core::slow_machine::TakeChainPolicy,
    rate: u32,
    device_uid: Option<String>,
    /// It reached the longest a take may be.
    truncated: bool,
}

/// A dictation that is over and has yet to get its words. Its sound stays on the
/// disk until it has them, so whoever only drops this loses nothing.
pub struct Ended {
    machine: SessionMachine,
    /// Nothing where no microphone was open.
    sound: Option<TakeSound>,
    stream: Option<StreamedTake>,
    stream_audience: Option<(bool, bool, u64)>,
    files: Option<TakeFiles>,
    take: TrackedTake,
    target: Option<Target>,
    _dictating: Dictating,
    _place: Place,
}

/// A dictation whose words are where they belong, and that has yet to be
/// written: its sound stays on the disk until it is.
pub struct Landed(LandedWrite);

/// What writing a landed dictation or queued History replacement did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LandedOutcome {
    /// A new landed dictation was written or held.
    Stored,
    /// An existing History or held row was replaced.
    Replaced,
    /// Nothing changed because the row was absent, suppressed, edited, or deleted.
    Unchanged,
    /// History could not be updated; the take's History-only retry was kept.
    ReplaceFailed(u64),
}

enum LandedWrite {
    New {
        stamp: Stamp,
        words: String,
        samples: Vec<f32>,
        missing_words: bool,
        files: Option<TakeFiles>,
        take: TrackedTake,
    },
    Replace {
        words: String,
        clears: u64,
        retry: Box<hebrew::Recovery>,
    },
}

impl Dictation {
    pub fn new() -> Option<Self> {
        Self::open(support_root()?, models_root()?)
    }

    /// Read what is there. A second copy of Ramble gets this far before it
    /// finds the first and leaves, so nothing is changed: see `settle`.
    fn open(root: PathBuf, models: PathBuf) -> Option<Self> {
        let manifest = Manifest::parse(SHIPPING_MANIFEST).ok()?;
        let speaker_manifest = Manifest::parse(SPEAKER_MANIFEST).ok()?;
        let previous_store = if cfg!(target_os = "macos") {
            None
        } else {
            Manifest::parse(PREVIOUS_CPU_MANIFEST)
                .ok()
                .map(|manifest| ModelStore::new(manifest, &models))
        };
        let store = ModelStore::new(manifest, models.clone());
        let speaker_store = ModelStore::new(speaker_manifest, models.clone());
        let voice_lock = Arc::new(VoiceLockService::open(&root, &models));
        let preferences = Arc::new(crate::preferences::PreferencesStore::open(&root));
        let roadmap = Arc::new(RoadmapService::open(&root));
        let volume_note = root.join(VOLUME_NOTE);
        let dictation = Dictation {
            machine: Mutex::new(SessionMachine::new()),
            writing: Mutex::new(SessionMachine::new()),
            line: Arc::default(),
            capture: Mutex::new(None),
            stream: Mutex::new(None),
            stream_audience: Mutex::new(None),
            second: second::SecondEars::default(),
            cleaner: cleaner::CleanerSlot::open(&root),
            machine_capability: OnceLock::new(),
            active_take_policy: Mutex::new(None),
            hebrew: hebrew::Switch::default(),
            engine: Arc::new(Mutex::new(None)),
            engine_use: Arc::default(),
            vocabulary: Arc::default(),
            // The supplied terms are on from the start, as they are on the
            // Mac. Someone dictating Russian with English terms should not have
            // to discover a dictionary before the product works for them.
            pipeline: Mutex::new(TextPipeline::with_replacements(
                ramble_text::starter::developer(),
            )),
            store,
            speaker_store,
            previous_store,
            history: HistoryStore::new(root.join("History")),
            folder: TakeFolder::new(&root),
            files: Mutex::new(None),
            preferences,
            roadmap,
            dictionary_directory: root,
            voice_lock,
            cafe: Cafe::default(),
            media: MediaPauseController::system(volume_note),
            delivery: Delivery::system(),
            waiting: Mutex::new(None),
            waiting_files: Mutex::default(),
            delete_gate: Arc::default(),
            publish: Mutex::new(()),
            last_dictation: Mutex::new(None),
            held: HeldTakes::default(),
            retrying: Mutex::new(()),
            trying: Mutex::new(None),
            is_leaving: AtomicBool::new(false),
            writer: OnceLock::new(),
            before_recording: OnceLock::new(),
            live: Arc::default(),
            lengths: Lengths::default(),
            #[cfg(test)]
            stand_in: None,
        };
        // Their own terms are in effect from the first dictation, not from the
        // first time they open settings.
        dictation.reload_pipeline();
        Some(dictation)
    }

    /// Put in order what the last run left, once this is the only copy of
    /// Ramble that runs, and before the person is shown a state. All of it is
    /// quick: the window waits for it.
    pub fn settle(&self) {
        let _ = self.store.recover_interrupted_promotion();
        let _ = self.speaker_store.recover_interrupted_promotion();
        let _ = self
            .preferences
            .mend(|| self.history.entries().is_ok_and(|rows| rows.is_empty()));
        self.media.on_launch();
        self.warm_hebrew();
        self.prepare_chain();
    }

    /// The rest of it, which can take as long as History is long. Before
    /// anybody looks at History, and nothing else waits for it.
    pub fn settle_history(&self) {
        let _ = self.history.mend();
        let _ = self.apply_retention();
        self.find_own_names(&self.history.load());
        self.retire_previous_model();
    }

    /// A dictation service that touches no clipboard and no keyboard, and has
    /// no model: whatever it is asked to deliver goes through `delivery`.
    #[cfg(test)]
    pub(crate) fn for_tests(delivery: Delivery) -> Self {
        Self::for_tests_in(
            std::env::temp_dir().join("openramble-delivery-tests"),
            delivery,
        )
    }

    /// One with a folder of its own, for a test that looks into it.
    #[cfg(test)]
    pub(crate) fn for_tests_in(root: PathBuf, delivery: Delivery) -> Self {
        Dictation {
            machine: Mutex::new(SessionMachine::new()),
            writing: Mutex::new(SessionMachine::new()),
            line: Arc::default(),
            capture: Mutex::new(None),
            stream: Mutex::new(None),
            stream_audience: Mutex::new(None),
            second: second::SecondEars::default(),
            cleaner: cleaner::CleanerSlot::open(&root),
            machine_capability: OnceLock::new(),
            active_take_policy: Mutex::new(None),
            hebrew: hebrew::Switch::default(),
            engine: Arc::new(Mutex::new(None)),
            engine_use: Arc::default(),
            vocabulary: Arc::default(),
            pipeline: Mutex::new(TextPipeline::default()),
            store: ModelStore::new(
                Manifest::parse(SHIPPING_MANIFEST).expect("the shipping manifest parses"),
                root.join("Models"),
            ),
            speaker_store: ModelStore::new(
                Manifest::parse(SPEAKER_MANIFEST).expect("the speaker manifest parses"),
                root.join("Models"),
            ),
            previous_store: None,
            history: HistoryStore::new(root.join("History")),
            folder: TakeFolder::new(&root),
            files: Mutex::new(None),
            preferences: Arc::new(crate::preferences::PreferencesStore::open(&root)),
            roadmap: Arc::new(RoadmapService::open(&root)),
            dictionary_directory: root.clone(),
            voice_lock: Arc::new(VoiceLockService::open(&root, &root.join("Models"))),
            cafe: Cafe::default(),
            media: MediaPauseController::noop(),
            delivery,
            waiting: Mutex::new(None),
            waiting_files: Mutex::default(),
            delete_gate: Arc::default(),
            publish: Mutex::new(()),
            last_dictation: Mutex::new(None),
            held: HeldTakes::default(),
            retrying: Mutex::new(()),
            trying: Mutex::new(None),
            is_leaving: AtomicBool::new(false),
            writer: OnceLock::new(),
            before_recording: OnceLock::new(),
            live: Arc::default(),
            lengths: Lengths::default(),
            stand_in: None,
        }
    }

    /// Rebuild the pipeline from the supplied terms plus the person's own, and
    /// note what the engine has to know. Every recognition gives it to the engine
    /// before it begins, so nobody waits here for the one that is running.
    fn reload_pipeline(&self) {
        let personal = self.personal_terms();
        let words: Vec<String> = {
            let mut seen = std::collections::HashSet::new();
            personal
                .iter()
                .filter(|entry| !entry.no_acoustic_boost && !entry.written.is_empty())
                .filter(|entry| seen.insert(entry.written.clone()))
                .map(|entry| entry.written.clone())
                .collect()
        };
        {
            let mut vocabulary = self
                .vocabulary
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            vocabulary.words = words;
            vocabulary.personal = Arc::from(personal.as_slice());
            vocabulary.refresh_forms();
        }

        let mut replacements = ramble_text::starter::developer();
        replacements.extend(personal);
        let mut pipeline = TextPipeline::with_replacements(replacements);
        pipeline.context.use_built_in_pack = true;
        *self
            .pipeline
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = pipeline;
    }

    fn machine(&self) -> MutexGuard<'_, SessionMachine> {
        self.machine
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Feed the machine an event and carry out what it asks for.
    ///
    /// The machine decides; this only does. Keeping that split is what lets the
    /// rules be tested without a microphone — and what stops a second, subtly
    /// different copy of them growing here.
    fn advance(&self, event: Event) -> Vec<Effect> {
        let ready = self.model_is_ready();
        self.machine().handle(event, ready)
    }

    fn writing(&self) -> MutexGuard<'_, SessionMachine> {
        self.writing
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// The same for the dictation that is written down.
    fn go_on_writing(&self, event: Event) -> Vec<Effect> {
        self.writing().handle(event, true)
    }

    /// Whether a recording takes the computer's sound now.
    pub fn sound_is_recorded(&self, runs: bool) {
        self.media.sound_is_recorded(runs);
    }

    pub fn model_is_ready(&self) -> bool {
        #[cfg(test)]
        if self.stand_in.is_some() {
            return true;
        }
        self.previous_model_is_ready() || self.model_state() == ModelState::Ready
    }

    pub fn model_state(&self) -> ModelState {
        self.store.state()
    }

    /// Whether every byte of the model that hears now is right. Reads all of
    /// it, once for the files as they are. A damaged one leaves the memory:
    /// its successor has the same place, and would never be loaded.
    pub fn active_model_is_whole(&self) -> bool {
        let is_whole = self.active_store().is_whole();
        if !is_whole {
            let mut slot = self
                .engine
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            drop(slot.take());
        }
        is_whole
    }

    pub fn previous_model_is_ready(&self) -> bool {
        self.previous_store
            .as_ref()
            .is_some_and(|store| store.state() == ModelState::Ready)
    }

    pub fn retire_previous_model(&self) {
        let Some(previous) = &self.previous_store else {
            return;
        };
        if self.model_state() != ModelState::Ready {
            return;
        }
        let mut slot = self
            .engine
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        // Windows cannot remove a model while the engine has it mapped.
        if slot
            .as_ref()
            .is_some_and(|(directory, _)| *directory == previous.engine_directory())
        {
            drop(slot.take());
        }
        let _ = std::fs::remove_dir_all(previous.layout.installed_directory());
    }

    pub fn store(&self) -> &ModelStore {
        &self.store
    }

    pub fn speaker_store(&self) -> &ModelStore {
        &self.speaker_store
    }

    pub fn speaker_model_is_ready(&self) -> bool {
        self.speaker_store.state() == ModelState::Ready || self.voice_lock.model_ready()
    }

    /// Metadata-only check for whether `wesep-cleaner-8bit.bin` lies beside the model.
    pub fn cleaner_ready(&self) -> bool {
        self.cleaner.is_file_present(
            &self.store.layout.root,
            Some(&self.active_store().engine_directory()),
        )
    }

    pub fn prepare_chain(&self) {
        if self.preferences.get().cleans_other_voices && self.cleaner_ready() {
            self.machine_capability
                .get_or_init(|| cleaner::MachineCapabilitySlot::open(&self.dictionary_directory))
                .ensure_measured_once();
        }
    }

    /// One-time startup machine capability tier (never re-measured mid-take).
    pub(crate) fn machine_tier(&self) -> ramble_core::slow_machine::ChainTier {
        self.machine_capability.get().map_or(
            ramble_core::slow_machine::ChainTier::VoiceOnly,
            cleaner::MachineCapabilitySlot::current_tier,
        )
    }

    /// Releases cached voice-cleaner and clean-English Scribe weights.
    pub fn rest_cleaner(&self) {
        self.cleaner.rest();
    }

    /// Removes the persisted 192-float cleaner owner vector and unloads weights.
    pub fn clear_cleaner_owner(&self) {
        self.cleaner.clear_owner();
    }

    /// Extracts and stores the 192-float cleaner owner vector from a completed
    /// Voice Lock teaching lesson when `cleans_other_voices` is enabled.
    pub fn learn_cleaner_owner(&self, samples_16k: &[f32], device_uid: Option<&str>) {
        if !self.preferences.get().cleans_other_voices {
            return;
        }
        let Some(profile) = self.voice_lock.known_voice(device_uid) else {
            return;
        };
        let engine_dir = self.active_store().engine_directory();
        self.cleaner.learn_owner_from_lesson(
            true,
            &self.store.layout.root,
            Some(&engine_dir),
            samples_16k,
            &profile,
        );
    }

    /// Recognizes levelled half-cleaned audio with Voice 5.1 + explicit half-cleaned
    /// Voice Lock conditioning under a deadline abort flag.
    fn recognize_half_cleaned(
        &self,
        half_samples: &[f32],
        half_cond: SpeakerConditioning<'_>,
        stop: &AtomicBool,
    ) -> Option<ramble_engine::Recognized> {
        if stop.load(Ordering::Relaxed) {
            return None;
        }
        let directory = self.active_store().engine_directory();
        let taught = self.vocabulary.try_lock().ok()?.clone();
        let current = self.engine.try_lock().ok()?;
        let (loaded_dir, loaded) = current.as_ref()?;
        if loaded_dir != &directory {
            return None;
        }
        let engine = &loaded.words;
        if !engine.has_speaker_cond() || stop.load(Ordering::Relaxed) {
            return None;
        }
        let _ = engine.set_vocabulary(&taught.words);
        engine.set_taught(&taught.forms).ok()?;
        engine.set_cut(Cut::default());
        let _ = engine.set_languages(&crate::l10n::system_languages());
        let watch = Watch {
            stop: Some(stop),
            awaited: None,
        };
        let raised = quiet::raised(half_samples);
        engine
            .recognize_watching(watch, &raised, Some(half_cond))
            .ok()
    }

    /// The person's own replacements, as stored.
    ///
    /// Reads both the desktop array format and the portable Mac/iPhone
    /// `DictionaryTransfer` v1 envelope (`{"openRambleDictionary": 1, "replacements": [...]}`),
    /// so one exported dictionary file works across macOS, iPhone, Windows, and Linux.
    pub fn personal_terms(&self) -> Vec<ramble_text::dictionary::DictionaryReplacement> {
        self.read_personal_terms().unwrap_or_default()
    }

    /// Nothing when there is a file and it cannot be read, which is not the
    /// same as a dictionary without words.
    pub fn read_personal_terms(
        &self,
    ) -> Option<Vec<ramble_text::dictionary::DictionaryReplacement>> {
        let read = kept::read(&self.dictionary_path(), Self::dictionary_in);
        crate::roadmap::say_closed("dictionary", matches!(read, Err(Unread::Closed(_))));
        match read {
            Ok(entries) => Some(entries.unwrap_or_default()),
            Err(Unread::Damaged(_)) => {
                crate::roadmap::say_damaged("notice.dictionaryDamaged");
                None
            }
            Err(Unread::Closed(_)) => None,
        }
    }

    fn dictionary_in(bytes: &[u8]) -> Option<Vec<ramble_text::dictionary::DictionaryReplacement>> {
        if let Ok(entries) =
            serde_json::from_slice::<Vec<ramble_text::dictionary::DictionaryReplacement>>(bytes)
        {
            return Some(entries);
        }
        #[derive(serde::Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct PortableEntry {
            spoken: String,
            written: String,
            #[serde(default = "default_portable_true")]
            inflects: bool,
            #[serde(default)]
            no_acoustic_boost: bool,
            #[serde(default = "default_portable_true")]
            allows_phonetic_matching: bool,
        }
        #[derive(serde::Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct PortableEnvelope {
            open_ramble_dictionary: u32,
            #[serde(default)]
            replacements: Vec<PortableEntry>,
        }
        fn default_portable_true() -> bool {
            true
        }
        let envelope = serde_json::from_slice::<PortableEnvelope>(bytes)
            .ok()
            .filter(|envelope| envelope.open_ramble_dictionary <= 1)?;
        let entries = envelope
            .replacements
            .into_iter()
            .enumerate()
            .filter_map(|(index, entry)| {
                let spoken = entry.spoken.trim();
                let written = entry.written.trim();
                if spoken.is_empty() || written.is_empty() {
                    return None;
                }
                let mut item = ramble_text::dictionary::DictionaryReplacement::new(
                    format!("portable-{index}"),
                    spoken,
                    written,
                );
                item.inflects = entry.inflects;
                item.no_acoustic_boost = entry.no_acoustic_boost;
                item.allows_phonetic_matching = entry.allows_phonetic_matching;
                Some(item)
            })
            .collect();
        Some(entries)
    }

    /// Store the person's replacements and put them into effect at once.
    ///
    /// Their own entries come after the supplied ones, so a person who disagrees
    /// with a shipped term simply wins: replacements layer, and the later rule
    /// rewrites what the earlier produced.
    pub fn set_personal_entries(
        &self,
        entries: &[ramble_text::dictionary::DictionaryReplacement],
    ) -> std::io::Result<()> {
        let file = self.dictionary_path();
        match kept::read(&file, Self::dictionary_in) {
            Ok(_) => {}
            // It stays in its place until the new one takes it: a dictionary
            // that is missing would tell other devices to remove every word.
            Err(Unread::Damaged(bytes)) => kept::set_aside_copy(&file, &bytes)?,
            Err(Unread::Closed(error)) => return Err(error),
        }
        let json = serde_json::to_vec_pretty(entries).map_err(std::io::Error::other)?;
        kept::write(&file, &json)?;
        self.reload_pipeline();
        Ok(())
    }

    fn dictionary_path(&self) -> PathBuf {
        self.dictionary_directory.join("dictionary.json")
    }

    pub fn history(&self) -> &HistoryStore {
        &self.history
    }

    /// The dictations in History, for a person to look at: a list that cannot
    /// be read now is said, and does not only look empty.
    pub fn listed(&self) -> Vec<HistoryEntry> {
        let entries = self.history.entries();
        crate::roadmap::say_closed("history", entries.is_err());
        entries.unwrap_or_default()
    }

    /// The rows of the window's list, newest first, and of each whether it is
    /// only held in memory. Without what was deleted a moment ago.
    pub fn rows(&self) -> Vec<(HistoryEntry, bool)> {
        let held = self.held.list().into_iter().map(|entry| (entry, true));
        let mut rows: Vec<_> = held.collect();
        let any_held = !rows.is_empty();
        rows.extend(self.listed().into_iter().map(|entry| (entry, false)));
        // Newest first, as History itself is. The sort keeps equal dates in place.
        if any_held {
            rows.sort_by(|(one, _), (other, _)| other.date.0.total_cmp(&one.date.0));
        }
        let deleted = self.roadmap.just_deleted().all();
        rows.retain(|(entry, _)| !deleted.contains(&entry.id));
        rows
    }

    /// The names of the same dictations.
    pub fn ids(&self) -> HashSet<String> {
        let deleted = self.roadmap.just_deleted().all();
        let rows = self.held.list().into_iter().chain(self.history.load());
        let ids = rows.map(|entry| entry.id);
        ids.filter(|id| !deleted.contains(id)).collect()
    }

    /// Ask how long the sounds of a list are. `there` are the files History has.
    pub fn look_at_sounds(&self, there: &HashSet<String>) -> Look<'_> {
        self.lengths.look(there, Lengths::PATIENCE)
    }

    /// Whether this dictation has a sound to play.
    pub fn has_sound(&self, entry: &HistoryEntry, held: bool, sounds: &HashSet<String>) -> bool {
        if held {
            return self.held.has_sound(&entry.id);
        }
        entry
            .audio_file_name
            .as_ref()
            .is_some_and(|name| sounds.contains(name))
    }

    /// How long a dictation in the list is, in seconds. Nothing without a sound.
    pub fn seconds(&self, entry: &HistoryEntry, held: bool, sounds: &mut Look<'_>) -> Option<f64> {
        if held {
            let (samples, rate) = self.held.sound(&entry.id)?;
            return Some(recorded_duration(samples.len(), rate).as_secs_f64());
        }
        let name = entry.audio_file_name.as_deref()?;
        sounds.seconds(name, || self.history.audio_path(entry))
    }

    pub fn voice_lock(&self) -> &Arc<VoiceLockService> {
        &self.voice_lock
    }

    pub fn cafe(&self) -> &Cafe {
        &self.cafe
    }

    /// What Ramble writes of the last lesson in a café, with the voice and
    /// without it.
    pub fn write_in_the_cafe(&self, language: &str) -> Result<Option<cafe::Words>, String> {
        let written = self.cafe.visit(language, |mix, device_uid| {
            // Somebody waits for it: with every thread.
            let awaited = None;
            let (_, with_voice, suppressed) = self
                .engine_use
                .when_free(|watch| self.write_down(mix, device_uid, Watch { awaited, ..watch }))?;
            let directory = self.active_store().engine_directory();
            let everybody = self.engine_use.when_free(|watch| {
                let watch = Watch { awaited, ..watch };
                let nobody = None;
                Self::recognize_slot(
                    &self.engine,
                    &self.vocabulary,
                    &directory,
                    mix.into(),
                    nobody,
                    false,
                    watch,
                )
            })?;
            let without = self.pipeline_for_current_prefs(None);
            let with_voice = if suppressed {
                String::new()
            } else {
                with_voice
            };
            Ok((with_voice, without.process(&everybody.recognized.text).text))
        });
        written.map_err(|error: EngineError| error.to_string())
    }

    /// Write one 16 kHz page of Reed aloud over the same recognition path as a
    /// dictation with Voice Lock on, yielding immediately to any dictation.
    /// Returns `(raw_after_voice_lock, cleaned)`. Writes nothing to History,
    /// statistics, the dictionary, names, the clipboard, or any log. `sound` is
    /// asked for every time it begins, and gives none once nobody waits for it.
    pub fn write_game_page(
        &self,
        sound: impl Fn() -> Option<Arc<Vec<f32>>>,
        device_uid: Option<&str>,
    ) -> Result<(String, String), EngineError> {
        let awaited = None;
        let (raw, cleaned, suppressed) = self.engine_use.when_free(|watch| {
            let sound = sound().ok_or_else(Self::nobody_waits)?;
            if sound.is_empty() {
                return Ok((String::new(), String::new(), false));
            }
            self.write_down_inner(&sound, device_uid, Watch { awaited, ..watch }, true)
        })?;
        if suppressed {
            Ok((String::new(), String::new()))
        } else {
            Ok((raw, cleaned))
        }
    }

    /// Write a 16 kHz recording without Voice Lock, cleaned, yielding to any
    /// dictation. Used at the end of Reed aloud for `voice_game_over_the_goose`.
    pub fn write_without_voice(
        &self,
        sound: impl Fn() -> Option<Arc<Vec<f32>>>,
    ) -> Result<String, EngineError> {
        let awaited = None;
        let directory = self.active_store().engine_directory();
        let everybody = self.engine_use.when_free(|watch| {
            let sound = sound().ok_or_else(Self::nobody_waits)?;
            #[cfg(test)]
            if let Some(stand_in) = &self.stand_in {
                return Ok((stand_in.writes)(&sound));
            }
            if sound.is_empty() {
                return Ok(String::new());
            }
            let heard = Self::recognize_slot(
                &self.engine,
                &self.vocabulary,
                &directory,
                self.without_silent_end(&sound).into(),
                None,
                false,
                Watch { awaited, ..watch },
            )?;
            Ok(heard.recognized.text)
        })?;
        Ok(self
            .pipeline_for_current_prefs(None)
            .process(&everybody)
            .text)
    }

    fn nobody_waits() -> EngineError {
        EngineError::Run("Nobody waits for it any more.".into())
    }

    /// Whether somebody dictates now: from the press on, before the microphone
    /// is open, and until the recording ends.
    pub fn is_being_said(&self) -> bool {
        matches!(
            self.machine().state(),
            DictationState::Preparing | DictationState::Listening
        )
    }

    /// Register a synchronous hook that runs before a dictation opens the
    /// microphone (so Reed aloud halts and closes its microphone first).
    pub fn before_recording(&self, hook: impl Fn() + Send + Sync + 'static) {
        let _ = self.before_recording.set(Arc::new(hook));
    }

    pub fn roadmap(&self) -> &Arc<RoadmapService> {
        &self.roadmap
    }

    /// Look for the person's names in the dictations that are kept. Done when
    /// those change, after the words have landed: nobody waits for it.
    fn find_own_names(&self, rows: &[HistoryEntry]) {
        let texts: Vec<&str> = rows
            .iter()
            .filter(|row| !row.voice_lock_suppressed && row.unconfirmed_words.is_none())
            .map(|row| row.text.as_str())
            .collect();
        let found = ramble_text::own_names::found(&texts);
        let mut vocabulary = self
            .vocabulary
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if vocabulary.own_names != found {
            vocabulary.own_names = found;
            vocabulary.refresh_forms();
        }
    }

    fn pipeline_for_current_prefs(&self, app_id: Option<&str>) -> TextPipeline {
        let mut pipeline = self
            .pipeline
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        pipeline.context.own_names = self
            .vocabulary
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .own_names
            .clone();
        let prefs = self.preferences.get();
        let resolved = crate::roadmap::resolve_tone_profile(
            prefs.tone_profile,
            app_id,
            &prefs.tone_app_overrides,
        );
        pipeline.tone_profile = resolved;
        if let Some(profile) = resolved {
            pipeline.mode = match profile {
                ramble_text::tone::ToneProfile::Casual | ramble_text::tone::ToneProfile::Prose => {
                    ramble_text::clean::PromptMode::Prose
                }
                ramble_text::tone::ToneProfile::CodeTerminal
                | ramble_text::tone::ToneProfile::Literal => {
                    ramble_text::clean::PromptMode::Verbatim
                }
            };
        }
        pipeline
    }

    /// How much a person is being asked to download, so the number can be shown
    /// before they commit to it rather than after. Includes the small speaker
    /// weights when they are not yet installed.
    pub fn download_byte_count(&self) -> i64 {
        let speech = self.store.manifest.total_byte_count();
        let speaker = if self.speaker_model_is_ready() {
            0
        } else {
            self.speaker_store.manifest.total_byte_count()
        };
        speech + speaker
    }

    /// Begin recording.
    ///
    /// `accepted` runs once the take is certain to start and before the
    /// microphone is opened, which is the moment the take block appears: a
    /// press that starts nothing must not flash a block.
    pub fn begin(&self, accepted: impl FnOnce()) -> Result<(), Refusal> {
        if self.advance(Event::Pressed).is_empty() {
            return Err(if self.model_is_ready() {
                Refusal::Busy
            } else {
                Refusal::NoModel
            });
        }
        accepted();
        if let Some(before) = self.before_recording.get() {
            before();
        }
        self.hebrew.next_press();
        let hebrew = self.plan_hebrew();
        #[cfg(test)]
        if let Some(stand_in) = &self.stand_in {
            let heard = (stand_in.hears)();
            if let Some(plan) = hebrew {
                self.listen_for_hebrew(plan, &heard);
            }
            let capture = self.capture.lock();
            *capture.unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(heard);
            self.advance(Event::CaptureStarted);
            return Ok(());
        }

        let store = self.active_store();
        let engine_dir = store.engine_directory();
        let cleaner_engine_dir = engine_dir.clone();
        let holds_a_crowd = Self::holds_a_crowd(store);
        let engine_ref = Arc::clone(&self.engine);
        // The whole take comes first and not only while its pieces are
        // recognized: the engine keeps the sound of the last one, to be asked
        // how its words sounded.
        let dictating = self.engine_use.recording();
        let before = self.line.as_it_is();
        let vocab_ref = Arc::clone(&self.vocabulary);
        let voice_lock_ref = Arc::clone(&self.voice_lock);
        let live = self.live.begin();
        let mut started_stream: Option<StreamedTake> = None;
        let mut files = self.begin_files();
        let prefs = self.preferences.get();
        // Freeze this before capture callbacks, including the fileless case.
        let take_policy = ramble_core::slow_machine::TakeChainPolicy::for_take(
            self.machine_tier(),
            hebrew.is_none() && prefs.cleans_other_voices && self.cleaner_ready(),
        );

        // The optional policy waits for release. No speculative recognition
        // or name check can occupy the Voice session on one of these takes.
        let started_audience = self.voice_lock_audience();
        let opened = if hebrew.is_some() {
            Capture::start_kept(&mut files)
        } else {
            Capture::start_streaming(
                &mut files,
                SpeechSegmenter::new,
                |sample_rate, device_uid| {
                    let (stream, sink) = StreamedTake::start_for_take(
                        sample_rate,
                        live,
                        take_policy.enabled(),
                        move |segment, what, watch| {
                            let whole = what == crate::stream::ListenFor::Whole;
                            dictating.has_sound();
                            let resampled = ramble_audio::resample(segment, sample_rate)
                                .map_err(|e| e.to_string())?;
                            before.wait_until_written();
                            let cut = Cut {
                                before: !whole,
                                after: !whole,
                            };
                            Self::recognize_slot(
                                &engine_ref,
                                &vocab_ref,
                                &engine_dir,
                                Clip {
                                    samples: &resampled,
                                    cut,
                                    pause: what == crate::stream::ListenFor::Pause,
                                },
                                Some(VoiceLockUse {
                                    service: &voice_lock_ref,
                                    device_uid: device_uid.as_deref(),
                                    force_known: false,
                                }),
                                whole && holds_a_crowd,
                                watch,
                            )
                            .map_err(|error| error.to_string())
                        },
                    );
                    started_stream = Some(stream);
                    sink
                },
            )
        };
        match opened {
            Ok(capture) => {
                *self
                    .active_take_policy
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(take_policy);
                let early_english_active = self.cleaner.start_live_take(
                    take_policy,
                    prefs.tone_profile,
                    &self.store.layout.root,
                    Some(&cleaner_engine_dir),
                    &capture,
                    &self.voice_lock,
                );
                if let Some(plan) = hebrew {
                    self.listen_for_hebrew(plan, &capture);
                } else if !holds_a_crowd {
                    self.follow_second(&capture, take_policy, early_english_active);
                }
                *self.files() = Some(files);
                *self
                    .stream
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner()) = started_stream;
                *self
                    .stream_audience
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(started_audience);
                *self
                    .capture
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(capture);
                self.advance(Event::CaptureStarted);
                // The microphone first: nobody waits for a music player.
                let preferences = self.preferences.get();
                self.media.on_recording_start(Wishes {
                    pause: preferences.media_auto_pause,
                    quieter: preferences.quieter_sound,
                });
                Ok(())
            }
            Err(error) => {
                files.remove();
                if let Some(mut stream) = started_stream {
                    stream.cancel();
                }
                self.advance(Event::CaptureFailed);
                Err(match error {
                    CaptureError::PermissionDenied => {
                        Refusal::MicrophonePermission(error.to_string())
                    }
                    _ => Refusal::Microphone(error.to_string()),
                })
            }
        }
    }

    /// The words of the takes that run, on their way to the window.
    pub fn live(&self) -> &Arc<LiveWords> {
        &self.live
    }

    /// Whether the window shows the words of a take before it is over. Not
    /// where it covers them, and not where only the person's own voice counts:
    /// whose words they are is known when all of them were heard.
    fn shows_live_words(&self) -> bool {
        !self.preferences.get().cover_history && !self.voice_lock.requires_match()
    }

    /// What was heard so far, as cleanup leaves it, or nothing where nothing is
    /// to be shown. The take's app is not known yet, so its style is not either.
    pub fn live_words(&self, heard: &Heard) -> Option<String> {
        if !self.live.is_shown(heard) || !self.shows_live_words() {
            return None;
        }
        let words = self
            .pipeline_for_current_prefs(None)
            .process(&heard.text)
            .text;
        (!words.trim().is_empty()).then_some(words)
    }

    /// Recognize the pieces of a recording in the window while it goes on, only
    /// to show them. The words that are kept come from its whole sound at the
    /// end, as if this did not exist, so a cut at a pause changes none of them.
    /// It gives way to every dictation, also to the end of this recording.
    pub fn show_pieces(&self) -> Option<Shown> {
        if !self.shows_live_words() {
            return None;
        }
        let directory = self.active_store().engine_directory();
        let engine = Arc::clone(&self.engine);
        let engine_use = Arc::clone(&self.engine_use);
        let vocabulary = Arc::clone(&self.vocabulary);
        let voice_lock = Arc::clone(&self.voice_lock);
        Some(Shown::start(self.live.begin(), move |piece, is_over| {
            let heard = engine_use.when_free(|watch| {
                if is_over.load(Ordering::Relaxed) {
                    return Err(EngineError::Run("The recording is over.".into()));
                }
                let voice_lock = Some(VoiceLockUse {
                    service: &voice_lock,
                    device_uid: None,
                    force_known: false,
                });
                let cut = Cut {
                    before: true,
                    after: true,
                };
                Self::recognize_slot(
                    &engine,
                    &vocabulary,
                    &directory,
                    Clip {
                        samples: piece,
                        cut,
                        pause: false,
                    },
                    voice_lock,
                    false,
                    watch,
                )
            });
            heard.ok().map(|answer| answer.recognized.text)
        }))
    }

    /// How loud the microphone is right now, from 0 to 1, while a take records.
    pub fn level(&self) -> Option<f32> {
        self.capture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .as_ref()
            .map(Capture::level)
    }

    pub(crate) fn should_suggest_longer_hold(&self, held: std::time::Duration) -> bool {
        self.capture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .as_ref()
            .is_some_and(|capture| capture.should_suggest_longer_hold(held))
    }

    /// Whether the microphone of the take that records is gone.
    pub fn microphone_is_lost(&self) -> bool {
        let capture = self.capture.lock();
        let capture = capture.unwrap_or_else(|poisoned| poisoned.into_inner());
        capture.as_ref().is_some_and(Capture::is_lost)
    }

    /// Calls `then` when it goes while the take still records.
    pub fn when_microphone_is_lost(&self, then: impl FnOnce() + Send + 'static) {
        let capture = self.capture.lock();
        let capture = capture.unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(capture) = capture.as_ref() {
            capture.when_lost(then);
        }
    }

    /// Whose words are written has changed (Voice Lock toggled or reset).
    /// Discard any committed or speculative streamed segments, optional live
    /// helpers, and live preview words so the take falls back to whole-take
    /// recognition under the current Voice Lock setting.
    pub fn audience_changed(&self) {
        if let Some(mut stream) = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
        {
            stream.cancel();
        }
        *self
            .stream_audience
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
        self.second.take();
        self.second.take_leading();
        self.cleaner.take_live();
        self.cleaner.take_early_english();
        self.live.clear();
    }

    fn voice_lock_audience(&self) -> (bool, bool, u64) {
        (
            self.voice_lock.is_enabled(),
            self.voice_lock.knows_voice(),
            self.voice_lock.reset_generation(),
        )
    }

    /// A take that records with `capture`, for whoever has neither a model nor
    /// a microphone.
    #[cfg(test)]
    pub(crate) fn record_with(&self, capture: Capture) {
        self.machine().handle(Event::Pressed, true);
        self.machine().handle(Event::CaptureStarted, true);
        *self
            .stream_audience
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(self.voice_lock_audience());
        *self.capture.lock().unwrap() = Some(capture);
    }

    /// The files for a dictation that begins. The recognizer wakes meanwhile.
    pub fn begin_files(&self) -> TakeFiles {
        self.wake_engine();
        self.folder.begin(new_take_id())
    }

    /// Load the model, have all of it in memory and the engine's tables built
    /// while the person speaks, so that the words wait for none of it when the
    /// key comes up. Not when the app starts: that is often with the computer,
    /// which then has no gigabyte to spare, on the disk or in memory.
    fn wake_engine(&self) {
        let directory = self.active_store().engine_directory();
        let engine = Arc::clone(&self.engine);
        std::thread::spawn(move || {
            // Whoever holds the engine is using it: then it is awake.
            let read_ahead = engine.try_lock().ok().and_then(|mut slot| {
                let loaded = Self::loaded(&mut slot, &directory).ok()?;
                Some(loaded.words.read_ahead())
            });
            let Some(read_ahead) = read_ahead else { return };
            read_ahead();
            if let Some((_, loaded)) = engine.try_lock().ok().as_deref().and_then(Option::as_ref) {
                loaded.words.prepare();
            }
        });
    }

    fn files(&self) -> MutexGuard<'_, Option<TakeFiles>> {
        self.files
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn delete_gate(&self) -> MutexGuard<'_, DeleteGate> {
        self.delete_gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn publish_lock(&self) -> MutexGuard<'_, ()> {
        self.publish
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn track_closed(&self, id: String, files: Option<&TakeFiles>) -> TrackedTake {
        let mut gate = self.delete_gate();
        self.track_closed_locked(&mut gate, id, files)
    }

    fn track_closed_locked(
        &self,
        gate: &mut DeleteGate,
        id: String,
        files: Option<&TakeFiles>,
    ) -> TrackedTake {
        let gone = files.map(TakeFiles::gone_flag);
        gate.in_flight.insert(id.clone(), gone);
        TrackedTake {
            id,
            gate: Arc::clone(&self.delete_gate),
        }
    }

    /// Close `capture` and register the take as closed in one step with
    /// respect to `delete_all`, without holding the lock across recognition.
    pub(crate) fn close_and_track(
        &self,
        capture: Capture,
        files: Option<&TakeFiles>,
    ) -> ((Vec<f32>, bool), TrackedTake) {
        let id = files
            .as_ref()
            .map_or_else(new_take_id, |files| files.id().to_string());
        let mut gate = self.delete_gate();
        let closed = capture.finish();
        let tracked = self.track_closed_locked(&mut gate, id, files);
        (closed, tracked)
    }

    pub(crate) fn track_files(&self, files: Option<&TakeFiles>) -> TrackedTake {
        let id = files
            .as_ref()
            .map_or_else(new_take_id, |files| files.id().to_string());
        self.track_closed(id, files)
    }

    /// Reopen a paused window take unless Delete all already covered it.
    /// Returns `false` when it was deleted and must be discarded instead.
    pub(crate) fn untrack_if_alive(&self, tracked: &mut Option<TrackedTake>) -> bool {
        let Some(current) = tracked.as_ref() else {
            return true;
        };
        let mut gate = self.delete_gate();
        if gate.deleted.contains(&current.id) {
            return false;
        }
        gate.in_flight.remove(&current.id);
        drop(gate);
        *tracked = None;
        true
    }

    /// The app leaves while a take records: keep its sound, to be recognized
    /// when Ramble next opens. A brushed key is nothing to keep.
    pub fn keep_running_take(&self) {
        let taken = self
            .capture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        let Some(capture) = taken else {
            return;
        };
        let rate = capture.sample_rate();
        let (samples, _) = capture.finish();
        let seconds = recorded_duration(samples.len(), rate).as_secs_f64();
        if DurationPolicy::is_worth_transcribing(seconds) {
            let files = self.files().take();
            self.keep_for_next_start(&samples, rate, files);
        }
        self.cancel();
    }

    /// The app leaves and this sound has no words yet. History takes it, or
    /// else its files stay where the next start finds them.
    pub fn keep_for_next_start(&self, samples: &[f32], rate: u32, files: Option<TakeFiles>) {
        self.keep_for_next_start_tracked(samples, rate, files, None);
    }

    pub(crate) fn keep_for_next_start_tracked(
        &self,
        samples: &[f32],
        rate: u32,
        mut files: Option<TakeFiles>,
        take: Option<&TrackedTake>,
    ) {
        if let Some(files) = &mut files {
            files.settle();
        }
        let _publish = self.publish_lock();
        if take.is_some_and(TrackedTake::is_deleted) {
            if let Some(files) = files {
                files.remove();
            }
            return;
        }
        let stamp = Stamp::for_take(files.as_ref(), take.map(TrackedTake::id));
        let id = stamp.id.clone();
        if let Ok(true) = self.store_take(stamp, "", samples, rate, false, &[]) {
            self.folder.mark(&id);
            if let Some(files) = files {
                files.remove();
            }
        }
    }

    /// What an earlier run left on the disk because it was cut off. Asked once,
    /// at the start, before anything of this run is there.
    pub fn left_behind(&self) -> Vec<TakeFiles> {
        self.folder.left_behind()
    }

    /// Bring back the dictations that a crash or a power cut left without
    /// words, to be tried again. `true` when there is one.
    pub fn bring_back(&self, left: Vec<TakeFiles>) -> bool {
        self.bring_back_with(left, || {})
    }

    fn bring_back_with(&self, left: Vec<TakeFiles>, mut after_read: impl FnMut()) -> bool {
        let mut any = false;
        for take in left {
            if self.folder.was_cleared_since(&take) {
                take.remove();
                continue;
            }
            // While the list cannot be read, nobody knows which of them it has. They
            // wait for the next start.
            let Ok(written) = self.history.entries() else {
                return any;
            };
            // The crash came after History had it, and only its file was left.
            if written.iter().any(|row| row.id == take.id()) {
                take.remove();
                continue;
            }
            let (samples, recorded) = match take.read() {
                Ok(sound) => sound,
                Err(error) => {
                    if self.folder.was_cleared_since(&take) {
                        take.remove();
                        continue;
                    }
                    eprintln!("An unfinished dictation could not be read: {error}");
                    continue;
                }
            };
            let rate = ramble_audio::ENGINE_SAMPLE_RATE;
            let seconds = recorded_duration(samples.len(), rate).as_secs_f64();
            if !DurationPolicy::is_worth_transcribing(seconds) || heard_nothing(&samples) {
                take.remove();
                continue;
            }
            after_read();
            let _publish = self.publish_lock();
            if self.folder.was_cleared_since(&take) {
                drop(_publish);
                take.remove();
                continue;
            }
            let Ok(written) = self.history.entries() else {
                return any;
            };
            if written.iter().any(|row| row.id == take.id()) {
                drop(_publish);
                take.remove();
                continue;
            }
            // The time setting counts from when the person can first see it.
            let limit = self.preferences.get().keep_dictations.max_age_secs();
            let mut stamp = Stamp::of(Some(&take));
            if limit.is_none_or(|limit| stamp.date.0 - recorded.0 < limit) {
                stamp.date = recorded;
            }
            let mut files = Some(take);
            self.keep_wordless(stamp, &samples, rate, &mut files);
            if let Some(files) = files {
                files.remove();
            }
            any = true;
        }
        any
    }

    /// The key is up: close the microphone, and take what it heard out of the
    /// way of the next take. Quick, because the next press may come at once.
    pub fn end(&self, held: std::time::Duration, target: Option<Target>) -> Ended {
        self.end_at(held, target, std::time::Instant::now())
    }

    pub(crate) fn end_at(
        &self,
        held: std::time::Duration,
        target: Option<Target>,
        released: std::time::Instant,
    ) -> Ended {
        self.end_at_with(held, target, released, || {})
    }

    fn end_at_with(
        &self,
        held: std::time::Duration,
        target: Option<Target>,
        released: std::time::Instant,
        after_close: impl FnOnce(),
    ) -> Ended {
        self.advance(Event::Released { held });
        let capture = self
            .capture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        let stream = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        let stream_audience = self
            .stream_audience
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        if let Some(stream) = &stream {
            stream.key_up();
        }
        let leading = self.second.take_leading();
        if let Some(ref active) = leading {
            active.signal_key_up();
        }
        let second = self.second.take();
        if let Some(ref s) = second {
            s.signal_key_up();
        }
        let cleaner = self.cleaner.take_live();
        if let Some(ref c) = cleaner {
            c.signal_key_up();
        }
        let early_english = self.cleaner.take_early_english();
        if let Some(ref e) = early_english {
            e.signal_key_up();
        }
        let take_policy = self
            .active_take_policy
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
            .unwrap_or_else(|| {
                ramble_core::slow_machine::TakeChainPolicy::for_take(self.machine_tier(), false)
            });
        let probe = self.hebrew.take();
        let files = self.files().take();
        let id = files
            .as_ref()
            .map_or_else(new_take_id, |files| files.id().to_string());
        // Close the microphone and register the closed take in one step so
        // Delete all cannot snapshot between them.
        let (sound, take) = {
            let mut gate = self.delete_gate();
            let sound = capture.map(|capture| {
                let rate = capture.sample_rate();
                let device_uid = capture.device_uid().map(str::to_string);
                let (samples, truncated) = capture.finish();
                TakeSound {
                    probe,
                    held,
                    released,
                    samples,
                    second,
                    leading,
                    cleaner,
                    early_english,
                    take_policy,
                    rate,
                    device_uid,
                    truncated,
                }
            });
            after_close();
            let take = self.track_closed_locked(&mut gate, id, files.as_ref());
            (sound, take)
        };
        self.media.on_recording_end();
        Ended {
            machine: std::mem::take(&mut *self.machine()),
            sound,
            stream,
            stream_audience,
            files,
            take,
            target,
            _dictating: self.engine_use.dictation(),
            _place: self.line.stand(),
        }
    }

    /// Stop recording and produce the text.
    pub fn finish(&self, held: std::time::Duration, target: Option<Target>) -> Outcome {
        self.write(self.end(held, target))
    }

    /// Produce the text of a dictation that is over. One after another, in the
    /// order they were said.
    pub fn write(&self, ended: Ended) -> Outcome {
        let Ended {
            machine,
            sound,
            stream,
            stream_audience,
            mut files,
            take,
            target,
            _dictating,
            _place,
        } = ended;
        *self.writing() = machine;
        let mut take = Some(take);
        let outcome = self.write_sound(
            sound,
            stream,
            stream_audience,
            target,
            &mut files,
            &mut take,
        );
        // Whoever holds a dictation that has no words yet has taken its files.
        if let Some(files) = files {
            files.remove();
        }
        outcome
    }

    fn write_sound(
        &self,
        sound: Option<TakeSound>,
        mut active_stream: Option<StreamedTake>,
        stream_audience: Option<(bool, bool, u64)>,
        target: Option<Target>,
        files: &mut Option<TakeFiles>,
        take: &mut Option<TrackedTake>,
    ) -> Outcome {
        if stream_audience != Some(self.voice_lock_audience()) {
            if let Some(mut stale) = active_stream.take() {
                stale.cancel();
            }
        }
        let Some(TakeSound {
            probe,
            held,
            released,
            samples: raw_samples,
            second,
            leading,
            cleaner: live_cleaner,
            early_english,
            take_policy,
            rate,
            device_uid,
            truncated,
        }) = sound
        else {
            self.go_on_writing(Event::CancelRequested);
            return Outcome::DroppedSilently;
        };

        // How much audio there actually is, not how long the key was down. Those
        // differ in exactly the case the silent-input rule exists for: a muted or
        // occupied microphone returns nothing while the clock keeps running.
        let recorded = recorded_duration(raw_samples.len(), rate);
        let effects = self.go_on_writing(Event::CaptureFinished {
            recorded,
            truncated,
        });

        if take_policy.enabled()
            && !raw_samples.is_empty()
            && (effects.contains(&Effect::FinishSilently)
                || effects.contains(&Effect::ReportSilentInput))
        {
            // Even a sub-minimum recording may be a word. Keep the original
            // sound for Retry but never submit it to a helper.
            if let Ok(samples) = ramble_audio::resample(&raw_samples, rate) {
                if !samples.is_empty() && !ramble_core::empty_take::heard_only_silence(&samples) {
                    return self.keep_wordless_for_retry(
                        &samples,
                        &[],
                        files,
                        self.voice_lock.requires_match(),
                        take.as_ref(),
                    );
                }
            }
        }
        if effects.contains(&Effect::FinishSilently) {
            return Outcome::DroppedSilently;
        }
        if effects.contains(&Effect::ReportSilentInput) {
            return Outcome::SilentInput;
        }

        // Try what was recognized while the person spoke first: the whole take
        // at its last pause, or pause-bounded segments (only decoding the tail
        // at key-up). Any failure or unstreamed short take falls back cleanly to
        // whole-take recognition so words are never lost.
        //
        // The whole take at the engine's rate is for that, for Voice Lock and
        // for History. It is made meanwhile: a long one takes a while, and the
        // words must not wait for it.
        let now = Watch::default();
        let pauses = active_stream.as_ref().map(StreamedTake::pauses);
        let mut verified_piece = false;
        let (streamed_recognized, samples) = std::thread::scope(|scope| {
            let whole = scope.spawn(|| ramble_audio::resample(&raw_samples, rate));
            let streamed = active_stream.and_then(|stream| {
                let mut outcome = stream.finish(&raw_samples);
                let is_silent = |after| self.is_silent_after(&raw_samples, rate, after);
                let whole = outcome.whole_take(is_silent);
                // As on the Mac, after a second listen we use only the text
                // for names, so we need no cached sound for this take.
                let heard = pauses.as_ref().and_then(|pauses| pauses.lock().ok());
                let listened = heard.is_some_and(|pauses| pauses.has_listened());
                if let Some(whole) = whole.filter(|whole| listened || self.is_last_heard(whole.run))
                {
                    return Some((whole.recognized, false, whole.review, whole.run));
                }
                let mut verify = |words: &[ramble_engine::Word], sound: &[f32]| {
                    verified_piece = true;
                    let sound = ramble_audio::resample(sound, rate).ok()?;
                    let spans = words
                        .iter()
                        .map(|w| TimedWord {
                            start_seconds: f64::from(w.start_ms) / 1000.0,
                            end_seconds: f64::from(w.end_ms.max(w.start_ms)) / 1000.0,
                        })
                        .collect::<Vec<_>>();
                    Some(
                        self.voice_lock
                            .filter_words(&sound, &spans, device_uid.as_deref()),
                    )
                };
                finish_for_take(
                    outcome,
                    &raw_samples,
                    rate,
                    is_silent,
                    |tail, cut| {
                        let resampled =
                            ramble_audio::resample(tail, rate).map_err(|e| e.to_string())?;
                        let tail = Clip {
                            samples: &resampled,
                            cut,
                            pause: false,
                        };
                        self.recognize_for_dictation(tail, device_uid.as_deref(), false, now)
                            .map(|answer| answer.recognized)
                            .map_err(|error| error.to_string())
                    },
                    |cut, window| {
                        let Ok(samples) = ramble_audio::resample(window, rate) else {
                            return false;
                        };
                        let cut = (cut as u64 * 16_000 / u64::from(rate)) as usize;
                        self.has_speech_after(cut, &samples)
                    },
                    if take_policy.enabled() && !truncated {
                        Some(&mut verify)
                    } else {
                        None
                    },
                )
                .ok()
                .flatten()
                .map(|recognized| (recognized, true, None, 0))
            });
            let whole = whole.join().expect("resampling does not panic");
            (streamed, whole)
        });

        let samples = match samples {
            Ok(samples) => samples,
            Err(error) => {
                return self.failed_take(
                    error.to_string(),
                    &raw_samples,
                    rate,
                    files,
                    take.as_ref(),
                )
            }
        };
        drop(raw_samples);
        let mut language_check = None;
        let streamed_recognized = if let Some(probe) = probe {
            match self.choose_language(probe, released, &samples, device_uid.as_deref()) {
                Ok(Some((answer, check))) => {
                    language_check = Some(check);
                    Some((answer.recognized, false, answer.review, answer.run))
                }
                Ok(None) => None,
                Err(error) => {
                    return self.failed_take(
                        error.to_string(),
                        &samples,
                        ramble_audio::ENGINE_SAMPLE_RATE,
                        files,
                        take.as_ref(),
                    )
                }
            }
        } else {
            streamed_recognized
        };
        let (recognized, heard_in_pieces, review, run) = match streamed_recognized {
            Some(streamed) => streamed,
            None => {
                let device_uid = device_uid.as_deref();
                let spoken = self.without_silent_end(&samples);
                match self.recognize_for_dictation(spoken.into(), device_uid, !truncated, now) {
                    Ok(heard) => (heard.recognized, false, heard.review, heard.run),
                    Err(error) => {
                        let rate = ramble_audio::ENGINE_SAMPLE_RATE;
                        return self.failed_take(
                            error.to_string(),
                            &samples,
                            rate,
                            files,
                            take.as_ref(),
                        );
                    }
                }
            }
        };
        let missing_words = recognized.truncated;
        let truncated = truncated || missing_words;
        let route = VoiceRoute::of(
            recognized.used_speaker_conditioning,
            review.filter(|_| !truncated),
        );
        let mut pauses = pauses
            .map(|pauses| {
                let mut held = pauses
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                std::mem::take(&mut *held)
            })
            .unwrap_or_default();
        let engine = Arc::clone(&self.engine);
        let vocabulary = Arc::clone(&self.vocabulary);
        let voice_lock = Arc::clone(&self.voice_lock);
        let device = device_uid.clone();
        let (mut text, mut timed_words) =
            settle_pauses(&mut pauses, recognized, &samples, move |stretch, watch| {
                let directory = engine.try_lock().ok()?.as_ref()?.0.clone();
                Self::recognize_slot(
                    &engine,
                    &vocabulary,
                    &directory,
                    Clip {
                        pause: true,
                        ..stretch.into()
                    },
                    Some(VoiceLockUse {
                        service: &voice_lock,
                        device_uid: device.as_deref(),
                        force_known: false,
                    }),
                    false,
                    watch,
                )
                .ok()
                .map(|answer| answer.recognized)
            });
        if !take_policy.enabled()
            || !self.preferences.get().cleans_other_voices
            || truncated
            || verified_piece
        {
            return self.process_and_deliver_recognized_with_chain(
                text,
                timed_words,
                if let Some(check) = language_check {
                    check
                } else if heard_in_pieces {
                    NameCheck::TextOnly
                } else if pauses.has_listened() {
                    NameCheck::AfterPause
                } else {
                    self.on_take(second, run)
                },
                route,
                &samples,
                device_uid.as_deref(),
                truncated,
                missing_words,
                target,
                files,
                held,
                take,
                None,
            );
        }
        let deadline = ramble_core::chain::TakeDeadline::new(0, live_cleaner.is_some());
        let plain_text = text.clone();
        let plain_words = timed_words.clone();
        let plain_route = route;
        let plain_is_locked = route.conditioned();
        // Anchor for Mac v140 rule 2(c): on takes > 30 s a person waits ONCE
        // for the helper (including any post-first-reading voice look).
        let waiting_since_ms = released.elapsed().as_millis() as u64;
        let prefs = self.preferences.get();
        let app_id = target.as_ref().and_then(Target::app_id);
        let cleaner_pipeline = self.pipeline_for_current_prefs(app_id);
        let detected_lang = ramble_text::second_ear::desktop_language(&text);
        let is_russian = detected_lang == Some(ramble_text::second_ear::Language::Russian);
        let is_english = detected_lang == Some(ramble_text::second_ear::Language::English);
        let plain_heard: Vec<ramble_text::leading_ear::HeardWord> = plain_words
            .iter()
            .map(|w| ramble_text::leading_ear::HeardWord {
                text: w.text.clone(),
                start: w.start_ms.max(0) as f64 / 1000.0,
                end: w.end_ms.max(w.start_ms).max(0) as f64 / 1000.0,
                certainty: None,
            })
            .collect();
        let is_for_or_mixed = is_russian
            && (ramble_text::leading_ear::is_for(&plain_heard)
                || ramble_text::leading_english::is_mixed_ru_en(&plain_heard));
        let leading = leading.filter(|ear| {
            prefs.checks_words_twice
                && take_policy.may_use_russian_helper()
                && plain_is_locked
                && ear.current(&self.voice_lock, device_uid.as_deref())
        });
        let russian_helper_may_lead = leading.is_some() && is_russian && is_for_or_mixed;
        let recover_empty = leading.is_some()
            && !ramble_text::leading_english::has_spoken_content(&text)
            && samples.len() <= ramble_core::chain::SECOND_EAR_LONGEST_SAMPLES
            && !ramble_core::empty_take::heard_only_silence(&samples);
        let en_scribe = second::models::find_english_scribe_beside(
            &self.store.layout.root,
            Some(&self.active_store().engine_directory()),
        );
        let has_en_scribe = en_scribe.is_some();
        let has_english_writing = take_policy.may_use_english_helper()
            && crate::adapters::memory::fits_second_reader()
            && has_en_scribe
            && prefs.tone_profile != crate::preferences::ToneProfileChoice::Literal;
        let take_check = ramble_core::chain::CleanerTakeCheck {
            has_plain_text: ramble_text::leading_english::has_spoken_content(&text),
            has_camera_hints: false,
            whisper_recovered: false,
            owner_valid: self.voice_lock.is_on(),
            russian_helper_may_lead,
            is_whispered: false,
            has_english_writing,
            is_english,
            sample_count: samples.len(),
            english_written_soon: false,
        };
        let mut route = route;
        let mut cleaner_outcome = self.cleaner.finish_take(
            live_cleaner,
            take_policy,
            take_check,
            recover_empty,
            released,
            &samples,
            &text,
            plain_is_locked,
            device_uid.as_deref(),
            &self.voice_lock,
            &cleaner_pipeline,
            |half_samples, half_cond, stop| {
                self.recognize_half_cleaned(half_samples, half_cond, stop)
            },
        );
        if !self
            .cleaner
            .still_matches(&cleaner_outcome, &self.voice_lock, device_uid.as_deref())
        {
            cleaner_outcome = cleaner::CleanedOutcome::none();
        }
        if let Some(cleaned_rec) = cleaner_outcome.cleaned_recognized.take() {
            text = cleaned_rec.text;
            timed_words = timed(&cleaned_rec.words);
            route = VoiceRoute::Conditioned;
        }
        let mut russian_written = false;
        if let Some(ear) = leading.filter(|_| russian_helper_may_lead || recover_empty) {
            let mix = cleaner_outcome.take_mix();
            let end = released + std::time::Duration::from_millis(deadline.second(samples.len()));
            if !recover_empty || mix.as_ref().is_some_and(|m| m.recovery) {
                let parts = ear.finish(&samples, &plain_heard, mix, end, released);
                let written = second::leading::write(
                    &parts,
                    &plain_heard,
                    &text,
                    &cleaner_pipeline,
                    recover_empty,
                );
                if let Some((words, spans)) = written.filter(|_| {
                    ear.current(&self.voice_lock, device_uid.as_deref())
                        && self.cleaner.still_matches(
                            &cleaner_outcome,
                            &self.voice_lock,
                            device_uid.as_deref(),
                        )
                        && self.preferences.get().checks_words_twice
                }) {
                    russian_written = true;
                    if spans.is_empty() {
                        route = VoiceRoute::Review;
                    } else {
                        text = words;
                        timed_words = spans;
                        route = VoiceRoute::Conditioned;
                    }
                }
            }
        }
        // Only a whole recording with a local lesson needs another voice
        // pass. It shares the English patience window, capped by the take deadline.
        let voice_end = deadline.english(waiting_since_ms, Some(waiting_since_ms), samples.len());
        if has_english_writing
            && is_english
            && plain_is_locked
            && early_english.is_none()
            && cleaner_outcome.plain_fddt.is_none()
            && samples.len() <= ramble_core::chain::SECOND_EAR_LONGEST_SAMPLES
            && en_scribe.as_ref().is_some_and(|model| model.has_lesson())
            && released.elapsed().as_millis() < u128::from(voice_end)
        {
            let abort =
                cleaner::deadline_abort(released + std::time::Duration::from_millis(voice_end));
            if let Some(plain_voice) = self.voice_lock.build_fddt_with_whole(
                &samples,
                device_uid.as_deref(),
                Some(&abort.flag),
            ) {
                cleaner_outcome.plain_owner_embedding = Some(plain_voice.owner_embedding);
                cleaner_outcome.plain_fddt = Some(ramble_engine::SpeakerFddt {
                    features: plain_voice.fddt,
                    steps: plain_voice.steps,
                });
            }
        }
        self.process_and_deliver_recognized_with_chain(
            text,
            timed_words,
            // Only a single, unchanged hearing can supply scores for names.
            if let Some(check) = language_check {
                check
            } else if russian_written || cleaner_outcome.used_cleaned || heard_in_pieces {
                NameCheck::TextOnly
            } else if pauses.has_listened() {
                NameCheck::AfterPause
            } else {
                self.on_take(second, run)
            },
            route,
            &samples,
            device_uid.as_deref(),
            truncated,
            false,
            target,
            files,
            held,
            take,
            Some(ChainContext {
                released,
                waiting_since_ms,
                deadline,
                take_policy,
                early_english,
                plain_text: &plain_text,
                plain_words: &plain_words,
                plain_route,
                cleaner_outcome: &cleaner_outcome,
            }),
        )
    }

    // The library shares speaker checks with hotkey dictation. It never inserts
    // into the focused application or writes to the clipboard.
    pub fn save_library_take(
        &self,
        samples: &[f32],
        device_uid: Option<&str>,
        flags: &[MomentFlag],
        continuing: Option<&Continuing>,
        files: &mut Option<TakeFiles>,
    ) -> Result<WindowTake, String> {
        let take = self.track_files(files.as_ref());
        self.save_library_take_tracked(samples, device_uid, flags, continuing, files, &take)
    }

    pub(crate) fn save_library_take_tracked(
        &self,
        samples: &[f32],
        device_uid: Option<&str>,
        flags: &[MomentFlag],
        continuing: Option<&Continuing>,
        files: &mut Option<TakeFiles>,
        take: &TrackedTake,
    ) -> Result<WindowTake, String> {
        let _dictating = self.engine_use.dictation();
        let written = self.write_down(samples, device_uid, Watch::default());
        self.finish_library_take(written, samples, flags, continuing, files, take)
    }

    fn finish_library_take(
        &self,
        written: Result<(String, String, bool), EngineError>,
        samples: &[f32],
        flags: &[MomentFlag],
        continuing: Option<&Continuing>,
        files: &mut Option<TakeFiles>,
        take: &TrackedTake,
    ) -> Result<WindowTake, String> {
        let (text, words, suppressed) = match written {
            Ok(heard) => heard,
            Err(error) => {
                if take.is_deleted() {
                    if let Some(files) = files.take() {
                        files.remove();
                    }
                    return Ok(WindowTake::default());
                }
                return Err(error.to_string());
            }
        };
        let _publish = self.publish_lock();
        if take.is_deleted() {
            if let Some(files) = files.take() {
                files.remove();
            }
            // Deliver permitted words once through `unkept` while suppressing
            // all persistence.
            let unkept = (!suppressed && !words.trim().is_empty()).then_some(words);
            return Ok(WindowTake {
                unkept,
                ..WindowTake::default()
            });
        }
        if text.trim().is_empty() {
            let held = recorded_duration(samples.len(), ramble_audio::ENGINE_SAMPLE_RATE);
            let silent =
                self.keep_unrecognized_locked(samples, flags, files, held, suppressed, Some(take))
                    == Outcome::OnlySilence;
            return Ok(WindowTake {
                nothing_to_insert: silent,
                nothing_recognized: !silent,
                ..WindowTake::default()
            });
        }
        let stamp = Stamp::for_take(files.as_ref(), Some(take.id()));
        self.keep_window_take(stamp, &text, words, samples, suppressed, flags, continuing)
            .map_err(|e| e.to_string())
    }

    /// A whole recording as words: as they were heard, as cleanup leaves them,
    /// and whether Voice Lock took them for somebody else's.
    fn write_down(
        &self,
        samples: &[f32],
        device_uid: Option<&str>,
        watch: Watch<'_>,
    ) -> Result<(String, String, bool), EngineError> {
        self.write_down_inner(samples, device_uid, watch, false)
    }

    fn write_down_inner(
        &self,
        samples: &[f32],
        device_uid: Option<&str>,
        watch: Watch<'_>,
        force_known: bool,
    ) -> Result<(String, String, bool), EngineError> {
        let spoken = self.without_silent_end(samples);
        let Answer {
            recognized, review, ..
        } = self.recognize_for_dictation_inner(
            spoken.into(),
            device_uid,
            true,
            watch,
            force_known,
        )?;
        let route = VoiceRoute::of(recognized.used_speaker_conditioning, review);
        if route == VoiceRoute::StrangerAlone {
            return Ok((String::new(), String::new(), true));
        }
        let timed_words = timed(&recognized.words);
        let (text, timed_words, suppressed) = self.filter_speaker_inner(
            recognized.text,
            timed_words,
            route,
            samples,
            device_uid,
            force_known,
        );
        let marked = paragraphs::mark(&text, &timed_words);
        let words = self.pipeline_for_current_prefs(None).process(&marked).text;
        Ok((text, words, suppressed))
    }

    /// Keep what a recording in the window came to: `words`, or, when cleanup
    /// took every one back, what was `heard`, as `keep_taken_back` does.
    ///
    /// Words said to go on with a dictation join it. Where it cannot take
    /// them (it was deleted meanwhile, or too much time has passed), and
    /// where the voice is not the owner's, they are a dictation of their own.
    #[allow(clippy::too_many_arguments)]
    fn keep_window_take(
        &self,
        stamp: Stamp,
        heard: &str,
        words: String,
        samples: &[f32],
        voice_locked: bool,
        flags: &[MomentFlag],
        continuing: Option<&Continuing>,
    ) -> std::io::Result<WindowTake> {
        if words.trim().is_empty() {
            if !heard.trim().is_empty() {
                self.remember_entry(
                    stamp,
                    heard,
                    samples,
                    voice_locked,
                    Some(UnconfirmedWords::TakenBack),
                    flags,
                )?;
            }
            return Ok(WindowTake {
                nothing_to_insert: true,
                ..WindowTake::default()
            });
        }
        if let Some(continuing) = continuing.filter(|_| !voice_locked) {
            let part = NextPart {
                id: stamp.id.clone(),
                words: &words,
                samples_16k: samples,
                flags,
                began: continuing.began,
            };
            let entry_id = &continuing.entry_id;
            let joined =
                self.roadmap
                    .continue_dictation(&self.history, &self.folder, entry_id, part);
            if let Ok(longer) = joined {
                // Whoever deletes the longer one deletes these words too.
                if let Some((last, _)) = self.last().as_mut().filter(|(id, _)| id == entry_id) {
                    *last = longer;
                }
                self.count(&words, samples, voice_locked);
                return Ok(WindowTake::default());
            }
        }
        let kept = self.remember_marked(stamp, &words, samples, voice_locked, flags)?;
        Ok(WindowTake {
            unkept: (!kept).then_some(words),
            voice_locked,
            kept_apart: continuing.is_some(),
            ..WindowTake::default()
        })
    }

    fn filter_speaker(
        &self,
        raw_text: String,
        timed_words: Vec<TimedWordSpan>,
        route: VoiceRoute,
        samples: &[f32],
        device_uid: Option<&str>,
    ) -> (String, Vec<TimedWordSpan>, bool) {
        self.filter_speaker_inner(raw_text, timed_words, route, samples, device_uid, false)
    }

    fn filter_speaker_inner(
        &self,
        raw_text: String,
        timed_words: Vec<TimedWordSpan>,
        route: VoiceRoute,
        samples: &[f32],
        device_uid: Option<&str>,
        force_known: bool,
    ) -> (String, Vec<TimedWordSpan>, bool) {
        // When native TS-FastConformer in-encoder conditioning already ran on
        // this take, bypass post-hoc Viterbi word deletion so real-room owner
        // speech is preserved intact. Legacy v3/v4 models keep post-hoc Voice
        // Lock verbatim (and unenrolled v5 takes still enroll here).
        if route != VoiceRoute::WordFilter || raw_text.trim().is_empty() {
            (raw_text, timed_words, route == VoiceRoute::Review)
        } else {
            let viterbi_words: Vec<TimedWord> = timed_words
                .iter()
                .map(|w| TimedWord {
                    start_seconds: (w.start_ms.max(0) as f64) / 1000.0,
                    end_seconds: (w.end_ms.max(w.start_ms).max(0) as f64) / 1000.0,
                })
                .collect();
            let filter_result = if force_known {
                self.voice_lock
                    .filter_words_for_game(samples, &viterbi_words, device_uid)
            } else {
                self.voice_lock
                    .filter_words(samples, &viterbi_words, device_uid)
            };
            let requires_match = if force_known {
                self.voice_lock.knows_voice()
            } else {
                self.voice_lock.requires_match()
            };
            match filter_result {
                VoiceLockWordFilterResult::PassThrough(reason) => {
                    let unverified = requires_match
                        && reason != ramble_core::voice_lock::VoiceLockKeepReason::SpeakerMatched;
                    (raw_text, timed_words, unverified)
                }
                VoiceLockWordFilterResult::SuppressAll { .. } => (raw_text, timed_words, true),
                VoiceLockWordFilterResult::KeepSubset { kept_indices } => {
                    let kept_words: Vec<TimedWordSpan> = kept_indices
                        .into_iter()
                        .filter_map(|i| timed_words.get(i).cloned())
                        .collect();
                    let kept_text = kept_words
                        .iter()
                        .map(|w| w.text.trim())
                        .filter(|t| !t.is_empty())
                        .collect::<Vec<_>>()
                        .join(" ");
                    if kept_text.is_empty() {
                        (raw_text, timed_words, true)
                    } else {
                        (kept_text, kept_words, false)
                    }
                }
            }
        }
    }

    #[cfg(test)]
    #[allow(clippy::too_many_arguments)]
    fn process_and_deliver_recognized(
        &self,
        raw_text: String,
        timed_words: Vec<TimedWordSpan>,
        name_check: NameCheck,
        route: VoiceRoute,
        samples: &[f32],
        device_uid: Option<&str>,
        truncated: bool,
        target: Option<Target>,
        files: &mut Option<TakeFiles>,
    ) -> Outcome {
        self.process_and_deliver_recognized_with_chain(
            raw_text,
            timed_words,
            name_check,
            route,
            samples,
            device_uid,
            truncated,
            false,
            target,
            files,
            std::time::Duration::ZERO,
            &mut None,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn process_and_deliver_recognized_with_chain(
        &self,
        raw_text: String,
        timed_words: Vec<TimedWordSpan>,
        name_check: NameCheck,
        route: VoiceRoute,
        samples: &[f32],
        device_uid: Option<&str>,
        truncated: bool,
        missing_words: bool,
        target: Option<Target>,
        files: &mut Option<TakeFiles>,
        held: std::time::Duration,
        take: &mut Option<TrackedTake>,
        chain: Option<ChainContext<'_>>,
    ) -> Outcome {
        let heard_count = timed_words.len();
        let (effective_text, effective_words, mut suppressed_all) =
            self.filter_speaker(raw_text, timed_words, route, samples, device_uid);
        let app_id = target.as_ref().and_then(Target::app_id);
        let pipeline = self.pipeline_for_current_prefs(app_id);
        // A long pause after a sentence marks a paragraph; the pipeline decides
        // whether the app the words are going to wants one.
        let marked = paragraphs::mark(&effective_text, &effective_words);
        let mut backup = None;
        let prefs = self.preferences.get();
        let active_engine_dir = self.active_store().engine_directory();
        let opted_in = chain.is_some();
        let original = chain
            .as_ref()
            .map(|take| (take.plain_text, take.plain_words, take.cleaner_outcome));
        let mut stranger = false;
        let plain_route = chain.as_ref().map_or(route, |take| take.plain_route);
        // A cleaned reading or the Russian helper may already have replaced the
        // original. An empty answer requesting review supplies no new words.
        let mut second_wrote =
            plain_route == VoiceRoute::StrangerAlone && route == VoiceRoute::Conditioned;
        let mut helper_end = chain.as_ref().map(|take| {
            let limit = take.deadline.second(samples.len());
            take.released + std::time::Duration::from_millis(limit)
        });
        let mut chain = chain;
        let mut try_lead_english = |first_run: &ramble_text::Run| -> Option<ramble_text::Output> {
            let ChainContext {
                released,
                waiting_since_ms,
                deadline,
                take_policy,
                early_english,
                plain_words,
                plain_route,
                cleaner_outcome,
                ..
            } = chain.take()?;
            if !take_policy.may_use_english_helper()
                || suppressed_all
                || !self.preferences.get().cleans_other_voices
                || truncated
                || effective_words.is_empty()
                || heard_count != effective_words.len()
            {
                if let Some(early) = early_english {
                    early.cancel();
                }
                return None;
            }
            let elapsed = released.elapsed().as_millis() as u64;
            let end_ms = deadline.english(elapsed, Some(waiting_since_ms), samples.len());
            if crate::adapters::memory::fits_second_reader()
                && ramble_text::second_ear::desktop_language(&marked)
                    == Some(ramble_text::second_ear::Language::English)
                && prefs.tone_profile != crate::preferences::ToneProfileChoice::Literal
                && second::models::find_english_scribe_beside(
                    &self.store.layout.root,
                    Some(&active_engine_dir),
                )
                .is_some()
            {
                helper_end = helper_end
                    .map(|limit| limit.min(released + std::time::Duration::from_millis(end_ms)));
            }
            let written = self.cleaner.lead_english(
                take_policy,
                early_english,
                prefs.tone_profile,
                &self.store.layout.root,
                Some(&active_engine_dir),
                &marked,
                plain_words,
                &effective_words,
                plain_route.conditioned(),
                route.conditioned(),
                samples,
                cleaner_outcome,
                &pipeline,
                first_run,
                released,
                end_ms,
                &mut stranger,
            );
            second_wrote |= written.is_some();
            written
        };
        let mut output = match name_check {
            NameCheck::Automatic(saved) => {
                backup = Some(saved);
                pipeline.process(&marked)
            }
            NameCheck::OnTake | NameCheck::Second(_) if !effective_words.is_empty() => {
                let scorer = |candidate: &str, start_ms: i64, end_ms: i64| {
                    self.score_span(candidate, start_ms, end_ms)
                };
                let first = pipeline.run_with_acoustic(&marked, &effective_words, Some(&scorer));
                if let Some(led) = try_lead_english(&first) {
                    led
                } else {
                    match name_check {
                        NameCheck::Second(check)
                            if !suppressed_all
                                && !stranger
                                && !truncated
                                && !first.output.text.trim().is_empty()
                                && heard_count == effective_words.len() =>
                        {
                            check
                                .corrected(
                                    &marked,
                                    samples,
                                    &effective_words,
                                    &pipeline,
                                    &first,
                                    helper_end,
                                )
                                .inspect(|_| second_wrote = true)
                                .unwrap_or(first.output)
                        }
                        _ => first.output,
                    }
                }
            }
            NameCheck::AfterPause => {
                let first = pipeline.run_with_acoustic(&marked, &effective_words, None);
                try_lead_english(&first).unwrap_or(first.output)
            }
            _ => {
                let first = pipeline.run(&marked);
                try_lead_english(&first).unwrap_or(first.output)
            }
        };

        // A model update or a reset invalidates both the mixed words and
        // a cached decision that nobody but a stranger spoke.
        if let Some((plain, words, result)) = original {
            if !self
                .cleaner
                .still_matches(result, &self.voice_lock, device_uid)
            {
                output = pipeline
                    .run_with_acoustic(&paragraphs::mark(plain, words), words, None)
                    .output;
                stranger = false;
                second_wrote = false;
            }
        }
        // The check was on the first reading. An accepted replacement stands
        // on its own. Neither cleanup nor a failed paste may save refused words.
        if plain_route == VoiceRoute::StrangerAlone && !second_wrote {
            self.go_on_writing(Event::Transcribed {
                heard: false,
                is_empty: true,
            });
            return self.keep_wordless_for_retry(samples, &[], files, true, take.as_ref());
        }
        suppressed_all |= stranger;
        let heard = if opted_in {
            ramble_text::leading_english::has_spoken_content(&effective_text)
        } else {
            !effective_text.trim().is_empty()
        };
        let effects = self.go_on_writing(Event::Transcribed {
            heard,
            is_empty: output.text.is_empty() || !heard,
        });
        if effects.contains(&Effect::FinishSilently) {
            let locked =
                suppressed_all || (route.conditioned() && self.voice_lock.requires_match());
            // The cleaner path keeps non-flat short audio for Retry; the
            // ordinary path applies the brief-hold room-noise rule.
            if opted_in
                && !samples.is_empty()
                && !ramble_core::empty_take::heard_only_silence(samples)
            {
                return self.keep_wordless_for_retry(samples, &[], files, locked, take.as_ref());
            }
            return self.keep_unrecognized(samples, &[], files, held, locked, take.as_ref());
        }
        if effects.contains(&Effect::ReportTakenBack) {
            return self.keep_taken_back_take(&effective_text, samples, files, take.as_ref());
        }

        if opted_in
            && !suppressed_all
            && !truncated
            && prefs.checks_words_twice
            && !take.as_ref().is_some_and(TrackedTake::is_deleted)
        {
            self.second.confirm(&output.text);
        }

        // The words first, and nobody waits for a disk: until History has them,
        // the sound of this dictation stays where the next start finds it.
        let rate = ramble_audio::ENGINE_SAMPLE_RATE;
        let stamp = Stamp::for_take(files.as_ref(), take.as_ref().map(TrackedTake::id));
        if suppressed_all {
            let _publish = self.publish_lock();
            if take.as_ref().is_some_and(TrackedTake::is_deleted) {
                if let Some(files) = files.take() {
                    files.remove();
                }
                self.go_on_writing(Event::Inserted);
                return Outcome::DroppedSilently;
            }
            let written = self.keep_take(&stamp, &output.text, (samples, true), false, files);
            let kept = written.unwrap_or(false);
            self.go_on_writing(Event::Inserted);
            if kept {
                return Outcome::VoiceLocked;
            }
            // The lock can be wrong about its own person. Nothing was typed and
            // History has nothing, so this is the only place the words are.
            self.hold(stamp, &output.text, true, (samples, rate), files);
            return Outcome::VoiceLockedHeld;
        }

        let receipt = backup
            .as_ref()
            .and_then(|_| inject::Receipt::before(target.as_ref()?, &output.text));
        let (landed, landing) = self.deliver(&output.text, target.clone());
        let inserted = if missing_words {
            Outcome::MissingWords
        } else if truncated {
            Outcome::Truncated
        } else {
            Outcome::Inserted
        };
        let mut to_write = None;
        {
            let _publish = self.publish_lock();
            if take.as_ref().is_some_and(TrackedTake::is_deleted) {
                if let Some(files) = files.take() {
                    files.remove();
                }
                // The person still waits for these words. Where they could not
                // land, the block has them, and nothing else does.
                if let Some(waiting) = self.waiting_from(landed, output.text.clone(), true) {
                    self.store_waiting(Some(stamp.id.clone()), waiting);
                    self.go_on_writing(Event::InsertionFailed);
                    return Outcome::WordsWait;
                }
                self.go_on_writing(Event::Inserted);
                return inserted;
            }
            self.note_last(&stamp.id, &output.text);
            let did_land = if landing == Landing::Typed {
                let tracked = take
                    .take()
                    .unwrap_or_else(|| self.track_closed(stamp.id.clone(), files.as_ref()));
                to_write = Some(Landed(LandedWrite::New {
                    stamp: stamp.clone(),
                    words: output.text.clone(),
                    samples: samples.to_vec(),
                    files: files.take(),
                    missing_words,
                    take: tracked,
                }));
                true
            } else {
                let on_clipboard = landing == Landing::Copied;
                let written =
                    self.keep_take(&stamp, &output.text, (samples, false), on_clipboard, files);
                let refused = written.is_err();
                let nowhere_else = !written.unwrap_or(false);
                if let Some(waiting) = self.waiting_from(landed, output.text.clone(), nowhere_else)
                {
                    self.store_waiting(Some(stamp.id.clone()), waiting);
                }
                if missing_words && nowhere_else {
                    self.hold(stamp.clone(), "", false, (samples, rate), files);
                } else if refused {
                    // In the list until Ramble quits, which says so beside it.
                    if on_clipboard {
                        self.hold_text(stamp.clone(), &output.text);
                    } else {
                        self.hold(
                            stamp.clone(),
                            &output.text,
                            false,
                            (samples, rate),
                            &mut None,
                        );
                    }
                }
                if self.waiting().is_some_and(|waiting| waiting.is_only_here()) {
                    self.waiting_files().extend(files.take());
                }
                false
            };
            if let Some(saved) = backup {
                self.hebrew.remember(
                    *saved,
                    &stamp.id,
                    samples,
                    device_uid,
                    target,
                    &output.text,
                    did_land,
                    receipt,
                );
            }
        }
        if let Some(landed) = to_write {
            self.write_soon(landed);
            self.go_on_writing(Event::Inserted);
            return inserted;
        }
        self.go_on_writing(Event::InsertionFailed);
        Outcome::WordsWait
    }

    /// Have the landed words written by `line`, after what stands in it already,
    /// and not by the thread that waits for the next press of the key.
    pub fn write_with(&self, line: impl Fn(Landed) + Send + Sync + 'static) {
        let _ = self.writer.set(Box::new(line));
    }

    fn write_soon(&self, landed: Landed) {
        match self.writer.get() {
            Some(line) => line(landed),
            None => {
                self.write_landed(landed);
            }
        }
    }

    /// Replace a corrected take's History or held row through the serialized writer.
    fn replace_corrected(&self, retry: hebrew::Recovery, words: String) {
        self.write_soon(Landed(LandedWrite::Replace {
            words,
            clears: self.folder.clears(),
            retry: Box::new(retry),
        }));
    }

    /// Write a dictation to History whose words are where they belong.
    /// Returns `true` when an existing History or held row was replaced.
    pub fn write_landed(&self, landed: Landed) -> bool {
        self.write_landed_outcome(landed) == LandedOutcome::Replaced
    }

    /// Write a landed dictation or History replacement and report what happened.
    pub fn write_landed_outcome(&self, landed: Landed) -> LandedOutcome {
        let _publish = self.publish_lock();
        match landed.0 {
            LandedWrite::New {
                stamp,
                words,
                samples,
                missing_words,
                mut files,
                take,
            } => {
                if take.is_deleted() {
                    if let Some(files) = files {
                        files.remove();
                    }
                    return LandedOutcome::Stored;
                }
                let sound = (samples.as_slice(), false);
                let written = self.keep_take(&stamp, &words, sound, true, &mut files);
                if missing_words && !matches!(written, Ok(true)) {
                    self.hold(
                        stamp,
                        "",
                        false,
                        (&samples, ramble_audio::ENGINE_SAMPLE_RATE),
                        &mut files,
                    );
                } else if written.is_err() {
                    // In the list until Ramble quits, which says so beside it.
                    self.hold_text(stamp, &words);
                }
                if let Some(files) = files {
                    files.remove();
                }
                LandedOutcome::Stored
            }
            LandedWrite::Replace {
                words,
                clears,
                retry,
            } => {
                if self.folder.clears() != clears {
                    return LandedOutcome::Unchanged;
                }
                if self
                    .held
                    .replace_if_matches(retry.id(), retry.original(), &words)
                {
                    return LandedOutcome::Replaced;
                }
                match self
                    .history
                    .replace_text_if_matches(retry.id(), retry.original(), &words)
                {
                    Ok(Some(rows)) => {
                        crate::roadmap::say_closed("history", false);
                        self.find_own_names(&rows);
                        LandedOutcome::Replaced
                    }
                    Ok(None) => {
                        crate::roadmap::say_closed("history", false);
                        LandedOutcome::Unchanged
                    }
                    Err(error) => {
                        eprintln!("A corrected dictation could not be updated in History: {error}");
                        crate::roadmap::say_closed("history", true);
                        let take = retry.take_id();
                        if self.hebrew.restore_if_empty(*retry) {
                            LandedOutcome::ReplaceFailed(take)
                        } else {
                            LandedOutcome::Unchanged
                        }
                    }
                }
            }
        }
    }

    /// Write a take to History and count it. `true` when it is there.
    fn keep_take(
        &self,
        stamp: &Stamp,
        words: &str,
        (samples, voice_locked): (&[f32], bool),
        has_landed: bool,
        files: &mut Option<TakeFiles>,
    ) -> std::io::Result<bool> {
        let rate = ramble_audio::ENGINE_SAMPLE_RATE;
        self.count(words, samples, voice_locked);
        let store = || self.store_take(stamp.clone(), words, samples, rate, voice_locked, &[]);
        let written = store();
        // On a full disk it is often the raw sound of this very take that is
        // in the way of the words, or of the sound beside them. With its
        // words landed it has done its work.
        let whole = match written {
            Ok(kept) => !kept || self.history.has_sound(&stamp.id),
            Err(_) => false,
        };
        if whole || !has_landed {
            return written;
        }
        if let Some(files) = files.take() {
            files.remove();
        }
        let _ = self.history.delete(&stamp.id);
        store()
    }

    #[cfg(test)]
    fn deliver_after_voice_lock(
        &self,
        text: String,
        samples: &[f32],
        device_uid: Option<&str>,
        truncated: bool,
    ) -> Outcome {
        let decision = self.voice_lock.evaluate_take(samples, device_uid);
        let suppressed = !decision.should_keep();
        let keep = |words: &str, _: Landing| {
            self.remember_marked(Stamp::now(), words, samples, suppressed, &[])
                .unwrap_or(false)
        };

        if suppressed {
            keep(&text, Landing::Nowhere);
            self.go_on_writing(Event::Inserted);
            return Outcome::VoiceLocked;
        }

        if !self.land(text, keep, None) {
            self.go_on_writing(Event::InsertionFailed);
            return Outcome::WordsWait;
        }
        self.go_on_writing(Event::Inserted);

        if truncated {
            Outcome::Truncated
        } else {
            Outcome::Inserted
        }
    }

    /// Nothing was recognized. Silence is not kept: a muted, dead or wrong
    /// microphone, or nobody spoke. Sound is, because it may hold words the
    /// person still wants, and trying it again is one click. The Mac's
    /// `endWordlessTake`.
    fn keep_unrecognized(
        &self,
        samples: &[f32],
        flags: &[MomentFlag],
        files: &mut Option<TakeFiles>,
        held: std::time::Duration,
        locked: bool,
        take: Option<&TrackedTake>,
    ) -> Outcome {
        let _publish = self.publish_lock();
        self.keep_unrecognized_locked(samples, flags, files, held, locked, take)
    }

    fn keep_unrecognized_locked(
        &self,
        samples: &[f32],
        flags: &[MomentFlag],
        files: &mut Option<TakeFiles>,
        held: std::time::Duration,
        locked: bool,
        take: Option<&TrackedTake>,
    ) -> Outcome {
        if take.is_some_and(TrackedTake::is_deleted) {
            if let Some(files) = files.take() {
                files.remove();
            }
            return Outcome::DroppedSilently;
        }
        let real_hold = held.as_secs_f64() >= DurationPolicy::MINIMUM_HOLD_FOR_SILENT_INPUT_SECONDS;
        let silent = samples.is_empty() || ramble_core::empty_take::heard_only_silence(samples);
        // A real microphone always hears the room, so a brief hold with quiet
        // room noise is dropped unless Voice Lock conditioned the take.
        let is_room = !real_hold && !locked && heard_only_silence(samples);
        if silent || is_room {
            return Outcome::OnlySilence;
        }
        self.keep_wordless_for_retry_locked(samples, flags, files, locked, take)
    }

    fn keep_wordless_for_retry(
        &self,
        samples: &[f32],
        flags: &[MomentFlag],
        files: &mut Option<TakeFiles>,
        locked: bool,
        take: Option<&TrackedTake>,
    ) -> Outcome {
        let _publish = self.publish_lock();
        self.keep_wordless_for_retry_locked(samples, flags, files, locked, take)
    }

    fn keep_wordless_for_retry_locked(
        &self,
        samples: &[f32],
        flags: &[MomentFlag],
        files: &mut Option<TakeFiles>,
        locked: bool,
        take: Option<&TrackedTake>,
    ) -> Outcome {
        if take.is_some_and(TrackedTake::is_deleted) {
            if let Some(files) = files.take() {
                files.remove();
            }
            return Outcome::DroppedSilently;
        }
        let rate = ramble_audio::ENGINE_SAMPLE_RATE;
        let stamp = Stamp::for_take(files.as_ref(), take.map(TrackedTake::id));
        if let Ok(true) = self.store_take(stamp.clone(), "", samples, rate, locked, flags) {
            return Outcome::NothingRecognized;
        }
        self.hold(stamp, "", locked, (samples, rate), files);
        Outcome::NothingRecognizedHeld
    }

    /// Keep a take whose every word cleanup took back.
    ///
    /// Nothing was inserted, so History is the only copy of what was heard. A
    /// write that fails is reported: telling the person the take was kept
    /// when it was not would discard it silently. Where History keeps nothing
    /// by choice, the block says only that nothing was inserted.
    #[cfg(test)]
    fn keep_taken_back(
        &self,
        heard: &str,
        samples: &[f32],
        files: &mut Option<TakeFiles>,
    ) -> Outcome {
        self.keep_taken_back_take(heard, samples, files, None)
    }

    fn keep_taken_back_take(
        &self,
        heard: &str,
        samples: &[f32],
        files: &mut Option<TakeFiles>,
        take: Option<&TrackedTake>,
    ) -> Outcome {
        let _publish = self.publish_lock();
        if take.is_some_and(TrackedTake::is_deleted) {
            if let Some(files) = files.take() {
                files.remove();
            }
            return Outcome::DroppedSilently;
        }
        // What was heard, not what cleanup left: that is what a person
        // needs to undo a take-back they did not mean. Marked unconfirmed so it
        // stays out of Copy last dictation, word totals, OwnNames, and Continue.
        let stamp = Stamp::for_take(files.as_ref(), take.map(TrackedTake::id));
        match self.remember_entry(
            stamp.clone(),
            heard,
            samples,
            false,
            Some(UnconfirmedWords::TakenBack),
            &[],
        ) {
            Ok(true) => Outcome::TakenBack,
            Ok(false) => Outcome::NothingToInsert,
            Err(_) => {
                let sound = (samples, ramble_audio::ENGINE_SAMPLE_RATE);
                self.hold_entry(
                    stamp,
                    heard,
                    false,
                    Some(UnconfirmedWords::TakenBack),
                    sound,
                    files,
                );
                Outcome::FailedHeld(
                    "Nothing left to insert after cleanup, and the take couldn't be saved to History."
                        .into(),
                )
            }
        }
    }

    fn deliver(
        &self,
        words: &str,
        target: Option<Target>,
    ) -> (Result<(), Option<InjectError>>, Landing) {
        let landed = if self.delivery.types_for_you {
            (self.delivery.paste)(words, target).map_err(Some)
        } else {
            (self.delivery.copy)(words).map_err(|_| None)
        };
        let landing = match &landed {
            Ok(()) if self.delivery.types_for_you => Landing::Typed,
            Ok(()) | Err(Some(InjectError::Keystroke(_))) => Landing::Copied,
            Err(_) => Landing::Nowhere,
        };
        (landed, landing)
    }

    fn waiting_from(
        &self,
        landed: Result<(), Option<InjectError>>,
        words: String,
        nowhere_else: bool,
    ) -> Option<Waiting> {
        match landed {
            Ok(()) if self.delivery.types_for_you => None,
            Err(Some(error)) => Some(Waiting::after_paste(&error, words, nowhere_else)),
            copied => Some(Waiting::after_copy(copied.is_ok(), words, nowhere_else)),
        }
    }

    /// Put the words where the person was typing, and then `keep` them, which
    /// is told where they are, and says whether History has them now.
    ///
    /// `false` when they could not land. Then they wait, in full, and
    /// `waiting` has them.
    #[cfg(test)]
    pub(crate) fn land(
        &self,
        words: String,
        keep: impl FnOnce(&str, Landing) -> bool,
        target: Option<Target>,
    ) -> bool {
        let (landed, landing) = self.deliver(&words, target);
        let nowhere_else = !keep(&words, landing);
        let Some(waiting) = self.waiting_from(landed, words, nowhere_else) else {
            return true;
        };
        self.store_waiting(None, waiting);
        false
    }

    fn store_waiting(&self, id: Option<String>, waiting: Waiting) {
        let next = WaitingTake::new(id, waiting);
        let mut slot = self.waiting_slot();
        *slot = Some(match slot.take() {
            // This take was said before those words were known to wait. The new
            // ones are the news, unless the block is all there is of the others.
            Some(older) if older.waiting.is_only_here() => older.joined_by(next),
            _ => next,
        });
    }

    fn waiting_slot(&self) -> MutexGuard<'_, Option<WaitingTake>> {
        self.waiting
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn waiting_files(&self) -> MutexGuard<'_, Vec<TakeFiles>> {
        self.waiting_files
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// The waiting words are somewhere now, or nobody wants them.
    fn forget_waiting_sound(&self) {
        for files in self.waiting_files().drain(..) {
            files.remove();
        }
    }

    fn remove_waiting_files(&self, ids: &[&str]) {
        if ids.is_empty() {
            return;
        }
        let mut files = self.waiting_files();
        let (gone, kept): (Vec<_>, Vec<_>) =
            files.drain(..).partition(|file| ids.contains(&file.id()));
        *files = kept;
        drop(files);
        for file in gone {
            file.remove();
        }
    }

    /// Waiting words have landed or been copied: drop recovery files and any
    /// audio held only for those rows.
    fn finish_waiting_sound(&self, ids: &[String]) {
        self.forget_waiting_sound();
        self.held.drop_sound(ids);
    }

    /// Stop waiting delivery and Hebrew recovery for `ids` and remove their
    /// waiting recovery files. Returns `true` when the block should refresh.
    pub fn cancel_delivery(&self, ids: &[&str]) -> bool {
        if ids.is_empty() {
            return false;
        }
        let mut forgot_hebrew = false;
        self.hebrew.forget(|id| {
            let hit = ids.contains(&id);
            forgot_hebrew = hit;
            hit
        });
        let (waiting_changed, still_only_here) = {
            let mut slot = self.waiting_slot();
            match slot.as_mut() {
                Some(entry) => {
                    let (changed, empty) = entry.remove_ids(ids);
                    if empty {
                        *slot = None;
                    }
                    let only_here = slot.as_ref().is_some_and(|one| one.waiting.is_only_here());
                    (changed, only_here)
                }
                None => (false, false),
            }
        };
        self.remove_waiting_files(ids);
        if waiting_changed && !still_only_here {
            self.forget_waiting_sound();
        }
        waiting_changed || forgot_hebrew
    }

    /// The words that wait, or `None` once they no longer do.
    pub fn waiting(&self) -> Option<Waiting> {
        self.waiting_slot().as_ref().map(|one| one.waiting.clone())
    }

    #[cfg(test)]
    pub(crate) fn set_waiting(&self, waiting: Option<Waiting>) -> Option<Waiting> {
        std::mem::replace(
            &mut *self.waiting_slot(),
            waiting.map(|waiting| WaitingTake::new(None, waiting)),
        )
        .map(|one| one.waiting)
    }

    #[cfg(test)]
    pub(crate) fn set_waiting_for(&self, id: &str, waiting: Waiting) {
        self.store_waiting(Some(id.to_string()), waiting);
    }

    /// Do what the dictation key says while words wait: try the paste again,
    /// or copy where this desktop cannot type.
    ///
    /// `Some` once the words have landed, `None` while they still wait.
    /// Copied words have nothing left to try.
    pub fn retry_waiting(&self, target: Option<Target>) -> Option<Ending> {
        let mut slot = self.waiting_slot();
        let entry = slot.as_mut()?;
        if entry.waiting.copied {
            return None;
        }
        match entry.waiting.job {
            KeyJob::Paste => match (self.delivery.paste)(&entry.waiting.words, target) {
                Ok(()) => {
                    let ids = slot.take().map_or_else(Vec::new, |one| one.ids());
                    drop(slot);
                    self.finish_waiting_sound(&ids);
                    return Some(Ending::Pasted);
                }
                Err(error) => {
                    let words = std::mem::take(&mut entry.waiting.words);
                    entry.waiting =
                        Waiting::after_paste(&error, words, entry.waiting.kept_nowhere_else);
                }
            },
            KeyJob::Copy => {
                entry.waiting.copied = (self.delivery.copy)(&entry.waiting.words).is_ok();
            }
        }
        if entry.waiting.copied {
            let ids = entry.ids();
            drop(slot);
            self.finish_waiting_sound(&ids);
        }
        None
    }

    /// Copy waiting words for Home and consume the matching waiting item on
    /// success so memory-only words are delivered at most once.
    pub fn copy_waiting(&self, expected: &str) -> Result<bool, InjectError> {
        let mut slot = self.waiting_slot();
        let Some(entry) = slot.as_ref() else {
            return Ok(false);
        };
        if entry.waiting.words != expected {
            return Ok(false);
        }
        (self.delivery.copy)(&entry.waiting.words)?;
        let ids = slot.take().map_or_else(Vec::new, |one| one.ids());
        drop(slot);
        self.finish_waiting_sound(&ids);
        self.hebrew.forget(|id| ids.iter().any(|gone| gone == id));
        Ok(true)
    }

    /// Let the waiting words leave the block, for Later or for a new take.
    ///
    /// They are in History already, so nothing more is needed, unless History
    /// could not keep them. Then they go to the clipboard first, and if that
    /// fails too they stay: the block is the only place they are, and
    /// dropping them would discard what the person said.
    ///
    /// `None` when nothing waits, or when the words cannot leave yet.
    pub fn release_waiting(&self) -> Option<Ending> {
        let mut slot = self.waiting_slot();
        let waiting = &slot.as_ref()?.waiting;
        let ending = if !waiting.kept_nowhere_else {
            Ending::Kept
        } else if waiting.copied || (self.delivery.copy)(&waiting.words).is_ok() {
            Ending::Copied
        } else {
            return None;
        };
        let ids = slot.take().map_or_else(Vec::new, |one| one.ids());
        drop(slot);
        self.finish_waiting_sound(&ids);
        Some(ending)
    }

    #[cfg(test)]
    fn failed(
        &self,
        detail: String,
        samples: &[f32],
        rate: u32,
        files: &mut Option<TakeFiles>,
    ) -> Outcome {
        self.failed_take(detail, samples, rate, files, None)
    }

    fn failed_take(
        &self,
        detail: String,
        samples: &[f32],
        rate: u32,
        files: &mut Option<TakeFiles>,
        take: Option<&TrackedTake>,
    ) -> Outcome {
        self.go_on_writing(Event::TranscriptionFailed);
        let _publish = self.publish_lock();
        if take.is_some_and(TrackedTake::is_deleted) {
            if let Some(files) = files.take() {
                files.remove();
            }
            return Outcome::DroppedSilently;
        }
        if self.keep_wordless(
            Stamp::for_take(files.as_ref(), take.map(TrackedTake::id)),
            samples,
            rate,
            files,
        ) {
            Outcome::Failed(detail)
        } else {
            Outcome::FailedHeld(detail)
        }
    }

    /// Keep the sound of a take that was not recognized, to be tried again.
    ///
    /// `true` when History has it. Where History keeps nothing by choice, or
    /// cannot be written, it is held here and this is `false`.
    fn keep_wordless(
        &self,
        stamp: Stamp,
        samples: &[f32],
        rate: u32,
        files: &mut Option<TakeFiles>,
    ) -> bool {
        let locked = files.as_ref().is_some_and(TakeFiles::is_locked);
        if let Ok(true) = self.store_take(stamp.clone(), "", samples, rate, locked, &[]) {
            if !locked {
                self.folder.mark(&stamp.id);
            }
            return true;
        }
        self.hold(stamp, "", locked, (samples, rate), files);
        false
    }

    /// Hold a dictation that is nowhere else. Its files stay too, so that a
    /// crash does not take it.
    fn hold(
        &self,
        stamp: Stamp,
        words: &str,
        voice_locked: bool,
        (samples, rate): (&[f32], u32),
        files: &mut Option<TakeFiles>,
    ) {
        self.hold_entry(stamp, words, voice_locked, None, (samples, rate), files);
    }

    fn hold_entry(
        &self,
        stamp: Stamp,
        words: &str,
        voice_locked: bool,
        unconfirmed_words: Option<UnconfirmedWords>,
        (samples, rate): (&[f32], u32),
        files: &mut Option<TakeFiles>,
    ) {
        let mut files = files.take();
        if let Some(files) = &mut files {
            files.settle();
        }
        let entry = HistoryEntry {
            id: stamp.id,
            date: stamp.date,
            text: words.trim().to_string(),
            audio_file_name: None,
            voice_lock_suppressed: voice_locked,
            unconfirmed_words,
        };
        self.held
            .add(entry, (Arc::new(samples.to_vec()), rate), files);
    }

    /// Hold delivered words that History could not write, without keeping audio.
    fn hold_text(&self, stamp: Stamp, words: &str) {
        let entry = HistoryEntry {
            id: stamp.id,
            date: stamp.date,
            text: words.trim().to_string(),
            audio_file_name: None,
            voice_lock_suppressed: false,
            unconfirmed_words: None,
        };
        self.held.add_text(entry);
    }

    /// The dictations that are in the list and not in History.
    pub fn held(&self) -> &HeldTakes {
        &self.held
    }

    /// Recognize a failed dictation again and put its words where its sound
    /// is. `false` when no word was heard this time either.
    pub fn retry_failed(&self, id: &str) -> Result<bool, String> {
        self.retry_recording(id, true)
    }

    fn retry_recording(&self, id: &str, explicit: bool) -> Result<bool, String> {
        self.retry_with(id, explicit, |samples| {
            let written = self.engine_use.when_free(|watch| {
                // Somebody may have asked for it: with every thread.
                let awaited = None;
                self.write_down(samples, None, Watch { awaited, ..watch })
            });
            written.map_err(|error| error.to_string())
        })
    }

    /// The sound of a dictation, wherever it is.
    pub fn sound(&self, id: &str) -> Result<Sound, String> {
        // Windows removes no file that plays.
        if self.roadmap.just_deleted().has(id) {
            return Err("The recording is gone.".into());
        }
        if let Some((samples, rate)) = self.held.sound(id) {
            return Ok(Sound::held(samples, rate));
        }
        if id == cafe::ID {
            let sound = self.cafe.sound().ok_or("The recording is gone.")?;
            return Ok(Sound::held(sound, ramble_audio::ENGINE_SAMPLE_RATE));
        }
        let file = self.sound_file(id).ok_or("The recording is gone.")?;
        Sound::open(&file).map_err(|error| error.to_string())
    }

    /// How loud a dictation is along its length. Nothing without a sound.
    pub fn wind(&self, id: &str) -> Wind {
        if let Some((samples, rate)) = self.held.sound(id) {
            return wind::of_samples(&samples, rate);
        }
        let file = self.sound_file(id);
        file.and_then(|file| wind::of_file(&file).ok())
            .unwrap_or_default()
    }

    fn sound_file(&self, id: &str) -> Option<PathBuf> {
        let rows = self.history.load();
        let row = rows.iter().find(|row| row.id == id)?;
        self.history.audio_path(row)
    }

    /// Write the `index`-th word of a dictation as `written`, and say what
    /// stood there.
    pub fn fix_word(&self, id: &str, index: usize, written: &str) -> Result<String, String> {
        let mut rows = self.held.list().into_iter().chain(self.history.load());
        let row = rows
            .find(|row| row.id == id)
            .ok_or("The dictation is gone.")?;
        let (text, heard) =
            ramble_text::word_fix::rewrite(&row.text, index, written).ok_or("The word is gone.")?;
        if !self.held.write(id, &text, row.voice_lock_suppressed) {
            self.history
                .replace_text(id, &text, row.voice_lock_suppressed)
                .map(|rows| self.find_own_names(&rows))
                .map_err(|error| error.to_string())?;
        }
        Ok(heard)
    }

    #[cfg(test)]
    fn retry_failed_with(
        &self,
        id: &str,
        write_down: impl FnOnce(&[f32]) -> Result<(String, String, bool), String>,
    ) -> Result<bool, String> {
        self.retry_with(id, false, write_down)
    }

    fn retry_with(
        &self,
        id: &str,
        explicit: bool,
        write_down: impl FnOnce(&[f32]) -> Result<(String, String, bool), String>,
    ) -> Result<bool, String> {
        let _one_at_a_time = self
            .retrying
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut rows = self.held.list().into_iter().chain(self.history.load());
        let row = rows
            .find(|row| row.id == id)
            .ok_or("The dictation is gone.")?;
        if !row.text.trim().is_empty() {
            return Ok(true);
        }
        // Check the current row under the retry lock. A previous attempt may
        // have identified another voice since the automatic queue was made.
        if row.voice_lock_suppressed && !explicit {
            return Ok(false);
        }
        let (samples, rate) = match self.held.sound(id) {
            Some(sound) => sound,
            None => {
                let file = self
                    .history
                    .audio_path(&row)
                    .ok_or("The recording is gone.")?;
                let (samples, rate) =
                    ramble_audio::read_wav(&file).map_err(|error| error.to_string())?;
                (Arc::new(samples), rate)
            }
        };
        let samples = ramble_audio::resample(&samples, rate).map_err(|error| error.to_string())?;
        // Said first and taken back by an ordinary error, or by quitting: a sound
        // that ends the app itself is tried again when the person asks, and not at
        // every start.
        let clears = self.folder.clears();
        let is_marked = {
            let mut trying = self.trying();
            if self.is_leaving.load(Ordering::Relaxed) {
                return Err("Ramble quits.".into());
            }
            let is_marked = self.folder.is_marked(id);
            *trying = Some((id.into(), is_marked));
            self.folder.unmark(id);
            is_marked
        };
        self.held.note_trying(id, true);
        let samples = Arc::new(samples);
        let written = if row.voice_lock_suppressed {
            self.write_without_voice(|| Some(Arc::clone(&samples)))
                .map(|words| (String::new(), words, false))
                .map_err(|error| error.to_string())
        } else {
            write_down(&samples)
        };
        let tried = written.and_then(|heard| self.fill_in(id, heard, &samples, clears));
        let mut trying = self.trying();
        *trying = None;
        if tried.is_err() {
            self.held.note_trying(id, false);
            if is_marked && self.folder.clears() == clears {
                self.folder.mark(id);
            }
        }
        drop(trying);
        tried
    }

    fn trying(&self) -> std::sync::MutexGuard<'_, Option<(String, bool)>> {
        self.trying
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Put the words that were heard now where the sound of a dictation is.
    /// `false` when there are none.
    fn fill_in(
        &self,
        id: &str,
        (heard, words, suppressed): (String, String, bool),
        samples: &[f32],
        clears: u64,
    ) -> Result<bool, String> {
        // As a dictation keeps it: where cleanup took every word back, what
        // was heard, marked unconfirmed so it stays out of totals and names.
        let taken_back = words.trim().is_empty() && !heard.trim().is_empty();
        let words = if taken_back { heard } else { words };
        let empty = words.trim().is_empty();
        if empty && !suppressed {
            return Ok(false);
        }
        let unconfirmed = taken_back.then_some(UnconfirmedWords::TakenBack);
        let _publish = self.publish_lock();
        if self.folder.clears() != clears {
            return Ok(false);
        }
        if !self.held.write_entry(id, &words, suppressed, unconfirmed) {
            let rows = self
                .history
                .replace_text_entry(id, &words, suppressed, unconfirmed)
                .map_err(|error| error.to_string())?;
            self.find_own_names(&rows);
            if !rows.iter().any(|row| row.id == id) {
                return Ok(false);
            }
        }
        if !empty && !taken_back {
            self.count(&words, samples, suppressed);
        }
        Ok(!empty)
    }

    /// Retry unheard recordings on launch and all unlocked, blank recordings
    /// when a model arrives. `changed` runs after each that has words now.
    pub fn retry_all_failed(&self, every: bool, changed: impl Fn()) {
        if !self.model_is_ready() {
            return;
        }
        let rows = self.history.entries();
        if let Ok(rows) = &rows {
            self.folder.unmark_all_but(&ids(rows));
        }
        let rows = rows.unwrap_or_default();
        let held = self.held.list().into_iter();
        let held = held.filter(|row| every || !self.held.is_tried(&row.id));
        let kept = rows.into_iter().filter(|row| {
            (every || self.folder.is_marked(&row.id)) && self.history.audio_path(row).is_some()
        });
        for row in held
            .chain(kept)
            .filter(|row| row.text.trim().is_empty() && !row.voice_lock_suppressed)
        {
            match self.retry_recording(&row.id, false) {
                Ok(true) => changed(),
                Ok(false) => {}
                Err(error) => eprintln!("A dictation could not be recognized again: {error}"),
            }
        }
    }

    /// Abandon the take without inserting anything.
    pub fn cancel(&self) {
        self.hebrew.take();
        self.second.take();
        self.second.take_leading();
        self.cleaner.take_live();
        self.cleaner.take_early_english();
        let _ = self
            .active_take_policy
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take();
        if let Some(mut stream) = self
            .stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .take()
        {
            stream.cancel();
        }
        *self
            .stream_audience
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
        *self
            .capture
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
        if let Some(files) = self.files().take() {
            files.remove();
        }
        self.media.on_recording_end();
        self.advance(Event::CancelRequested);
    }

    pub fn preferences(&self) -> &crate::preferences::PreferencesStore {
        &self.preferences
    }

    pub fn last_dictation_text(&self) -> Option<String> {
        let deleted = self.roadmap.just_deleted().all();
        let in_memory = self.last().clone();
        if let Some((_, text)) = in_memory.filter(|(id, _)| !deleted.contains(id)) {
            return Some(text);
        }
        self.history
            .load()
            .into_iter()
            .filter(|entry| !deleted.contains(&entry.id))
            .find(|entry| {
                !entry.voice_lock_suppressed
                    && entry.unconfirmed_words.is_none()
                    && !entry.text.trim().is_empty()
            })
            .map(|entry| entry.text)
    }

    fn last(&self) -> MutexGuard<'_, Option<(String, String)>> {
        self.last_dictation
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn note_last(&self, id: &str, text: &str) {
        if !text.trim().is_empty() {
            *self.last() = Some((id.to_string(), text.to_string()));
        }
    }

    pub fn clear_last_dictation(&self) {
        *self.last() = None;
    }

    /// Delete these dictations, in History or held in memory, with everything
    /// that is kept beside them. One whose sound cannot be removed keeps its
    /// row, and that is the error.
    pub fn delete(&self, ids: &[&str]) -> std::io::Result<()> {
        self.cancel_delivery(ids);
        self.last().take_if(|(id, _)| ids.contains(&id.as_str()));
        let stored: Vec<&str> = ids
            .iter()
            .copied()
            .filter(|id| !self.held.delete(id))
            .collect();
        if stored.is_empty() {
            return Ok(());
        }
        let (rows, done) = self.history.delete_these(&stored)?;
        self.find_own_names(&rows);
        let left: HashSet<&str> = rows.iter().map(|row| row.id.as_str()).collect();
        let gone = stored.iter().filter(|id| !left.contains(**id));
        let gone: Vec<String> = gone.map(|id| id.to_string()).collect();
        done.and(self.roadmap.forget_deleted(&rows, &gone))
    }

    /// Delete every dictation: in History, held in memory, waiting in the
    /// block, unfinished on the disk, and what is left of damaged lists. A take
    /// whose microphone is still open goes on as usual; one whose microphone is
    /// already closed may still deliver its words once, and nothing of it stays.
    pub fn delete_all(&self) -> std::io::Result<()> {
        let _publish = self.publish_lock();
        self.hebrew.forget(|_| true);
        let deleted_ids = {
            let mut gate = self.delete_gate();
            let mut ids = HashSet::with_capacity(gate.in_flight.len());
            for (id, gone) in &gate.in_flight {
                if let Some(gone) = gone {
                    gone.store(true, Ordering::SeqCst);
                }
                ids.insert(id.clone());
            }
            gate.deleted.extend(ids.iter().cloned());
            ids
        };
        let open_id = self.files().as_ref().map(|files| files.id().to_string());
        {
            let mut waiting = self.waiting_slot();
            if waiting
                .as_ref()
                .is_none_or(|entry| open_id.as_deref().is_none_or(|open| !entry.has_id(open)))
            {
                *waiting = None;
                self.forget_waiting_sound();
            }
        }
        self.clear_last_dictation();
        self.second.forget_last();
        self.held.clear();
        let before = self.history.load();
        let cleared = self
            .history
            .delete_all()
            .and(self.folder.clear_including(&deleted_ids))
            .and(self.roadmap.forget_damaged());
        let after = self.history.entries().and_then(|left| {
            self.find_own_names(&left);
            self.roadmap.forget_deleted(&left, &ids(&before))
        });
        // Which story the game reads next says how often somebody played.
        let reset = if self.preferences.get().next_game_story != 0 {
            self.preferences
                .update(|it| it.next_game_story = 0)
                .map(drop)
        } else {
            Ok(())
        };
        cleared.and(after).and(reset)
    }

    /// Let go of what the time setting no longer keeps. Forever keeps all of
    /// it, so nothing is read for that.
    pub fn apply_retention(&self) -> std::io::Result<()> {
        let Some(retention) = self.preferences.retention() else {
            return Ok(());
        };
        let Some(max_age) = retention.max_age_secs() else {
            return Ok(());
        };
        let before = self.history.load();
        let left = if retention.is_never() {
            self.history.delete_all()?;
            self.roadmap.forget_damaged()?;
            self.history.entries()?
        } else {
            self.history
                .prune_older_than(max_age, ReferenceDate::now())?
        };
        self.find_own_names(&left);
        self.roadmap.forget_deleted(&left, &ids(&before))
    }

    /// Count the words said and the time it took, and nothing else about them.
    fn count(&self, words: &str, samples: &[f32], voice_locked: bool) {
        let said = count_words(words);
        if said > 0 && !voice_locked {
            let seconds = samples.len() as f64 / f64::from(ramble_audio::ENGINE_SAMPLE_RATE);
            let _ = self.roadmap.count(said, seconds);
        }
    }

    /// Keep a take in History with the audio that produced it, and say whether
    /// it is there: with History off, it is not.
    ///
    /// The caller decides what a failure means. Where the words have appeared
    /// in another app, History is a convenience, and an error about it at that
    /// moment would be worse than the missing row. Where nothing is inserted,
    /// History is the only copy, and a failure has to be said.
    fn remember_marked(
        &self,
        stamp: Stamp,
        text: &str,
        samples: &[f32],
        voice_lock_suppressed: bool,
        flags: &[MomentFlag],
    ) -> std::io::Result<bool> {
        self.remember_entry(stamp, text, samples, voice_lock_suppressed, None, flags)
    }

    fn remember_entry(
        &self,
        stamp: Stamp,
        text: &str,
        samples: &[f32],
        voice_lock_suppressed: bool,
        unconfirmed_words: Option<UnconfirmedWords>,
        flags: &[MomentFlag],
    ) -> std::io::Result<bool> {
        let confirmed = !voice_lock_suppressed && unconfirmed_words.is_none();
        if confirmed {
            self.note_last(&stamp.id, text);
        }
        self.count(text, samples, !confirmed);
        let rate = ramble_audio::ENGINE_SAMPLE_RATE;
        self.store_take_entry(
            stamp,
            text,
            samples,
            rate,
            voice_lock_suppressed,
            unconfirmed_words,
            flags,
        )
    }

    /// Write a take to History, and say whether it is there.
    fn store_take(
        &self,
        stamp: Stamp,
        text: &str,
        samples: &[f32],
        rate: u32,
        voice_lock_suppressed: bool,
        flags: &[MomentFlag],
    ) -> std::io::Result<bool> {
        self.store_take_entry(
            stamp,
            text,
            samples,
            rate,
            voice_lock_suppressed,
            None,
            flags,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn store_take_entry(
        &self,
        stamp: Stamp,
        text: &str,
        samples: &[f32],
        rate: u32,
        voice_lock_suppressed: bool,
        unconfirmed_words: Option<UnconfirmedWords>,
        flags: &[MomentFlag],
    ) -> std::io::Result<bool> {
        if self.preferences.keeps_nothing() {
            return Ok(false);
        }
        let prefs = self.preferences.get();
        let retention = prefs.keep_dictations;
        let Stamp { id, date } = stamp;
        // Only the time setting bounds the history: Forever keeps every take.
        let limit = ramble_history::KEEP_ALL;
        // Not in the system's folder for such files, which everybody can read.
        let audio = self.folder.passing(&id);
        let written = ramble_audio::write_wav(&audio, samples, rate);
        if let (Err(error), true) = (&written, text.trim().is_empty()) {
            // Its sound is all there is of it.
            let _ = std::fs::remove_file(&audio);
            return Err(std::io::Error::other(error.to_string()));
        }
        let source = written.is_ok().then_some(audio.as_path());
        let kept = self.history.record_entry(
            text,
            source,
            limit,
            date,
            id.clone(),
            voice_lock_suppressed,
            unconfirmed_words,
        );
        let _ = std::fs::remove_file(&audio);
        let mut rows = kept?;
        let before = ids(&rows);
        if let Some(max_age) = retention.max_age_secs() {
            if let Ok(left) = self.history.prune_older_than(max_age, ReferenceDate::now()) {
                rows = left;
            }
        }
        self.find_own_names(&rows);
        let _ = self.roadmap.forget_deleted(&rows, &before);
        let _ = self.roadmap.attach_flags(&prefs, &id, flags.to_vec());
        Ok(true)
    }

    fn active_store(&self) -> &ModelStore {
        if self.store.state() == ModelState::Ready {
            &self.store
        } else if let Some(previous) = self
            .previous_store
            .as_ref()
            .filter(|store| store.state() == ModelState::Ready)
        {
            previous
        } else {
            &self.store
        }
    }

    fn for_dictation(engine: Engine) -> Engine {
        engine.set_for_dictation(true);
        engine.set_beam_width(DESKTOP_BEAM_WIDTH);
        engine
    }

    /// The engine for the model in `directory`, loaded now when it is not yet.
    fn loaded<'a>(
        slot: &'a mut LoadedEngine,
        directory: &Path,
    ) -> Result<&'a Sessions, EngineError> {
        if slot
            .as_ref()
            .is_none_or(|(current, _)| current.as_path() != directory)
        {
            *slot = None;
            let loaded = Self::for_dictation(Engine::load(directory)?);
            if let Some(notice) = loaded.report().notice() {
                eprintln!("{notice}");
            }
            let sessions = Sessions {
                words: loaded,
                pause: Mutex::default(),
            };
            *slot = Some((directory.to_path_buf(), Arc::new(sessions)));
        }
        Ok(&slot.as_ref().expect("just loaded").1)
    }

    fn recognize_slot(
        engine: &Mutex<LoadedEngine>,
        vocabulary: &Mutex<Vocabulary>,
        directory: &Path,
        clip: Clip<'_>,
        voice_lock: Option<VoiceLockUse<'_>>,
        check_crowd: bool,
        watch: Watch<'_>,
    ) -> Result<Answer, EngineError> {
        Self::recognize_slot_inner(
            engine,
            vocabulary,
            directory,
            clip,
            voice_lock,
            check_crowd,
            watch,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn recognize_slot_inner(
        engine: &Mutex<LoadedEngine>,
        vocabulary: &Mutex<Vocabulary>,
        directory: &Path,
        clip: Clip<'_>,
        voice_lock: Option<VoiceLockUse<'_>>,
        check_crowd: bool,
        watch: Watch<'_>,
        scores: Option<&mut hebrew::Scores>,
    ) -> Result<Answer, EngineError> {
        let Clip {
            samples,
            cut,
            pause,
        } = clip;
        let taught = vocabulary
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        // A pause takes only a reference. Never queue obsolete checks, or
        // change the active model for one that has already been replaced.
        let (mut current, mut snapshot);
        let slot = if pause {
            snapshot = engine
                .try_lock()
                .map_err(|_| EngineError::Cancelled)?
                .clone();
            if snapshot.as_ref().is_none_or(|(path, _)| path != directory) {
                return Err(EngineError::Cancelled);
            }
            &mut snapshot
        } else {
            current = engine.lock().unwrap_or_else(|e| e.into_inner());
            &mut *current
        };
        if watch.stop.is_some_and(|stop| stop.load(Ordering::Relaxed)) {
            return Err(EngineError::Cancelled);
        }
        let loaded = Self::loaded(slot, directory)?;
        let mut second;
        let loaded = if pause {
            second = loaded
                .pause
                .try_lock()
                .map_err(|_| EngineError::Cancelled)?;
            if second.is_none() {
                *second = Some(Self::for_dictation(loaded.words.new_session()?));
            }
            second.as_ref().expect("opened above")
        } else {
            &loaded.words
        };
        let _ = loaded.set_vocabulary(&taught.words);
        // Without this list a word the person taught could be respelled and lost.
        loaded.set_taught(&taught.forms)?;
        loaded.set_cut(cut);
        // Only a dictation brings a voice to look for, and only a dictation is
        // surely the person's own: a file can hold anybody's voice.
        let languages = match voice_lock {
            Some(_) => crate::l10n::system_languages(),
            None => Vec::new(),
        };
        let _ = loaded.set_languages(&languages);
        // A deadline can pass while the session is being prepared.
        if watch.stop.is_some_and(|stop| stop.load(Ordering::Relaxed)) {
            return Err(EngineError::Cancelled);
        }
        let filter_mode =
            VoiceLockFilterMode::resolve(loaded.has_speaker_cond(), voice_lock.is_some());
        let prepared_cond = if filter_mode.use_native_cond {
            voice_lock.and_then(|vl| {
                if vl.force_known {
                    vl.service.prepare_speaker_conditioning_for_game(
                        samples,
                        vl.device_uid,
                        pause,
                        watch.stop,
                    )
                } else {
                    vl.service.prepare_speaker_conditioning_watching(
                        samples,
                        vl.device_uid,
                        pause,
                        watch.stop,
                    )
                }
            })
        } else {
            None
        };
        if watch.stop.is_some_and(|stop| stop.load(Ordering::Relaxed)) {
            return Err(EngineError::Cancelled);
        }
        let cond = prepared_cond.as_ref().map(|p| SpeakerConditioning {
            owner_embedding: &p.owner_embedding,
            fddt: (!p.fddt.is_empty()).then_some(p.fddt.as_slice()),
            fddt_steps: p.steps,
        });
        // Only a dictation brings a voice to look for. In one, a quiet voice is
        // raised for the engine alone: Voice Lock and History get the sound as
        // the microphone heard it.
        let raised;
        let input = if voice_lock.is_some() {
            raised = quiet::raised(samples);
            &raised[..]
        } else {
            samples
        };
        let heard = if let Some(out) = scores {
            let start = std::time::Instant::now();
            let (heard, tokens) = loaded.recognize_scored(watch, input, cond)?;
            out.duration = start.elapsed();
            out.tokens = tokens;
            heard
        } else {
            loaded.recognize_watching(watch, input, cond)?
        };
        let review = prepared_cond.as_ref().and_then(|features| {
            let vl = voice_lock?;
            if !heard.used_speaker_conditioning || heard.text.trim().is_empty() {
                return None;
            }
            // A pause, a cut or an engine split says too little about the full
            // recording. A game reading is judged as before.
            if !vl.force_known
                && !pause
                && cut == Cut::default()
                && !heard.truncated
                && samples.len() <= ramble_engine::MAX_RUN_SAMPLES
                && vl
                    .service
                    .should_hold_stranger(&features.fddt, samples, vl.device_uid)
            {
                return Some(Review::StrangerAlone);
            }
            if !check_crowd {
                return None;
            }
            let span = heard
                .words
                .last()?
                .start_ms
                .saturating_sub(heard.words.first()?.start_ms);
            let crowd = crowd_pause(&features.fddt, span, || {
                loaded.vad_probs(samples).ok().flatten()
            });
            let may_hold = || {
                if vl.force_known {
                    vl.service.can_hold_take_for_game(samples, vl.device_uid)
                } else {
                    vl.service.can_hold_take(samples, vl.device_uid)
                }
            };
            (crowd && may_hold()).then_some(Review::Crowd)
        });
        Ok(Answer {
            recognized: heard,
            review,
            run: loaded.runs(),
        })
    }

    /// Only Voice 5.2 writes down a crowd, so only its takes are held for it.
    fn holds_a_crowd(store: &ModelStore) -> bool {
        store.manifest.model_id == "openramble-voice-v5-2-gguf"
    }

    fn recognize_for_dictation(
        &self,
        clip: Clip<'_>,
        device_uid: Option<&str>,
        whole: bool,
        watch: Watch<'_>,
    ) -> Result<Answer, EngineError> {
        self.recognize_for_dictation_inner(clip, device_uid, whole, watch, false)
    }

    fn recognize_for_dictation_inner(
        &self,
        clip: Clip<'_>,
        device_uid: Option<&str>,
        whole: bool,
        watch: Watch<'_>,
        force_known: bool,
    ) -> Result<Answer, EngineError> {
        #[cfg(test)]
        if let Some(stand_in) = &self.stand_in {
            return Ok(Answer {
                recognized: ramble_engine::Recognized {
                    text: (stand_in.writes)(clip.samples),
                    words: Vec::new(),
                    truncated: false,
                    used_speaker_conditioning: true,
                },
                review: None,
                run: 0,
            });
        }
        let store = self.active_store();
        Self::recognize_slot(
            &self.engine,
            &self.vocabulary,
            &store.engine_directory(),
            clip,
            Some(VoiceLockUse {
                service: &self.voice_lock,
                device_uid,
                force_known,
            }),
            whole && Self::holds_a_crowd(store),
            watch,
        )
    }

    /// Whether the engine still has the sound of this recognition, and can be
    /// asked how a word of it sounded: nothing was recognized since.
    fn is_last_heard(&self, run: u64) -> bool {
        let slot = self
            .engine
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        slot.as_ref()
            .is_some_and(|(_, loaded)| loaded.words.runs() == run)
    }

    /// Whether nobody speaks after the first `cut` samples, as the Mac decides
    /// it: where it is not quite still, nothing may stand out from the room and
    /// the engine's ear has to hear nobody, because a last word can be soft.
    fn is_silent_after(&self, samples: &[f32], rate: u32, cut: usize) -> bool {
        if !segmenter::can_skip_silent_tail(samples, cut, segmenter::DEFAULT_SPEECH_PEAK) {
            return false;
        }
        if segmenter::post_cut_peak(samples, cut) < segmenter::DEFAULT_NEURAL_VAD_FLOOR {
            return true;
        }
        let start = cut.saturating_sub(2 * rate as usize);
        let Ok(heard) = ramble_audio::resample(&samples[start..], rate) else {
            return false;
        };
        let cut = (cut - start) as u64 * u64::from(ramble_audio::ENGINE_SAMPLE_RATE);
        let cut = (cut / u64::from(rate)) as usize;
        if ramble_audio::pauses::stands_out_after(&heard, cut) {
            return false;
        }
        let slot = self
            .engine
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        slot.as_ref().is_some_and(|(_, loaded)| {
            let speaks = loaded.words.has_speech_after(cut, &heard);
            matches!(speaks, Ok(Some(false)))
        })
    }

    /// A take for the engine, without a long end in which nobody speaks. The
    /// engine can write words there that nobody said, and who stops with the
    /// mouse is silent for a while first. The Mac leaves it out too.
    fn without_silent_end<'a>(&self, samples: &'a [f32]) -> &'a [f32] {
        let rate = ramble_audio::ENGINE_SAMPLE_RATE;
        let is_loud = |sample: &f32| sample.abs() >= segmenter::DEFAULT_SPEECH_PEAK;
        let Some(last) = samples.iter().rposition(is_loud) else {
            return samples;
        };
        // What the Mac keeps after the last word, so that it can fade away.
        let end = last + 1 + rate as usize * 2 / 5;
        let is_long = samples.len() > end + rate as usize;
        if is_long && self.is_silent_after(samples, rate, end) {
            return &samples[..end];
        }
        samples
    }

    fn score_span(&self, text: &str, start_ms: i64, end_ms: i64) -> Option<f32> {
        if start_ms < 0 || end_ms < start_ms {
            return None;
        }
        let t0 = u32::try_from(start_ms).ok()?;
        let t1 = u32::try_from(end_ms).ok()?;
        let slot = self
            .engine
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        slot.as_ref()
            .and_then(|(_, loaded)| loaded.words.score_span(text, t0, t1))
    }

    /// Only an affirmative answer allows a blank piece to be read again.
    pub(crate) fn has_speech_after(&self, cut: usize, samples: &[f32]) -> bool {
        let slot = self.engine.lock().unwrap_or_else(|e| e.into_inner());
        slot.as_ref().is_some_and(|(_, loaded)| {
            matches!(loaded.words.has_speech_after(cut, samples), Ok(Some(true)))
        })
    }

    /// Transcribe one 16 kHz mono meeting segment using the shared offline
    /// engine, while no dictation wants it.
    pub(crate) fn transcribe_meeting_segment(
        &self,
        samples: &[f32],
    ) -> Result<ramble_engine::Recognized, String> {
        let directory = self.active_store().engine_directory();
        let heard = self.engine_use.when_free(|watch| {
            Self::recognize_slot(
                &self.engine,
                &self.vocabulary,
                &directory,
                samples.into(),
                None,
                false,
                watch,
            )
        });
        heard
            .map(|answer| answer.recognized)
            .map_err(|error| error.to_string())
    }

    /// Build a Clean Verbatim text pipeline configured for meeting transcripts
    /// (removes fillers/stutters, keeps `"scratch that"` and short replies,
    /// includes starter developer terms and the user's personal dictionary).
    pub(crate) fn meeting_text_pipeline(&self) -> TextPipeline {
        let mut replacements = ramble_text::starter::developer();
        replacements.extend(self.personal_terms());
        crate::meetings::transcribe::meeting_pipeline(replacements)
    }

    /// Drop the model and stop the engine's threads before the process exits.
    ///
    /// Where the person chose that nothing is kept, the list promised its
    /// dictations until Ramble quits, and this is when it does.
    ///
    /// The failed dictation that is being recognized again waits for the next
    /// start, and none is begun after it.
    pub fn shutdown(&self) {
        self.is_leaving.store(true, Ordering::Relaxed);
        self.rest_second();
        self.rest_cleaner();
        self.media.on_quit();
        if let Some((id, true)) = &*self.trying() {
            self.folder.mark(id);
        }
        if self.preferences.get().keep_dictations.is_never() {
            self.held.clear();
        }
        drop(
            self.engine
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .take(),
        );
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::cell::RefCell;

    #[test]
    fn a_busy_pause_skips_another_listen_and_leaves_the_words_free() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../engine/tests");
        let sessions = Arc::new(Sessions {
            words: Dictation::for_dictation(Engine::load_with_threads(&dir, 1).unwrap()),
            pause: Mutex::default(),
        });
        let slot = Mutex::new(Some((dir.clone(), Arc::clone(&sessions))));
        let taught = Mutex::default();
        let samples = vec![0.2; 48_000];
        let hear = |pause| {
            Dictation::recognize_slot(
                &slot,
                &taught,
                &dir,
                Clip {
                    samples: &samples,
                    cut: Cut::default(),
                    pause,
                },
                None,
                false,
                Watch::default(),
            )
        };
        let first = hear(false).unwrap();
        assert!(sessions.pause.lock().unwrap().is_none());
        assert_eq!(hear(true).unwrap().recognized, first.recognized);
        assert_eq!(sessions.words.runs(), first.run);
        let _busy = sessions.pause.lock().unwrap();
        assert!(matches!(hear(true), Err(EngineError::Cancelled)));
        assert_eq!(hear(false).unwrap().recognized, first.recognized);
    }

    /// The 0.58.0 checkpoint picks up other speakers during pauses. Keep
    /// it available to existing users offline, outside the download path.
    #[test]
    fn desktop_downloads_51_and_recognizes_an_existing_52_install() {
        let cpu = Manifest::parse(CPU_MANIFEST).unwrap();
        let fallback = Manifest::parse(PREVIOUS_CPU_MANIFEST).unwrap();
        assert_eq!(cpu.model_id, "openramble-voice-v5-gguf");
        assert_eq!(cpu.quantization, "Q8_0");
        assert_eq!(cpu.files.len(), 1);
        assert_eq!(cpu.files[0].path, "openramble-voice-v5-Q8_0.gguf");
        assert_eq!(
            cpu.files[0].sha256,
            "2e016d73aa546beb3577ef8787ddc6978ded961026af7a9e913e9f6b705d05ac"
        );
        assert_eq!(cpu.total_byte_count(), 894_238_180);
        assert!(cpu.mirror.is_some());
        assert_eq!(fallback.model_id, "openramble-voice-v5-2-gguf");
        assert_eq!(fallback.quantization, "Q8_0");
        assert_eq!(fallback.files[0].path, "openramble-voice-v5.2-Q8_0.gguf");
        assert_eq!(fallback.total_byte_count(), 1_165_703_108);
    }

    /// Quitting calls this from the tray menu, and the exit handler calls it
    /// again. Both paths exist on purpose — a person can quit either way — so
    /// the second call must be harmless rather than a double free of a model.
    #[test]
    fn shutdown_is_safe_with_no_engine_and_safe_twice() {
        let dictation = dictation_delivering(typing(pastes));
        dictation.shutdown();
        dictation.shutdown();
    }

    fn pastes(_: &str, _: Option<Target>) -> Result<(), InjectError> {
        Ok(())
    }

    fn shortcut_not_sent(_: &str, _: Option<Target>) -> Result<(), InjectError> {
        Err(InjectError::Keystroke("blocked".into()))
    }

    fn clipboard_unusable(_: &str) -> Result<(), InjectError> {
        Err(InjectError::Clipboard("busy".into()))
    }

    fn must_not_paste(_: &str) -> Result<(), InjectError> {
        panic!("a session that cannot type must never send a paste")
    }

    fn dictation_delivering(delivery: Delivery) -> Dictation {
        Dictation::for_tests(delivery)
    }

    fn typing(paste: fn(&str, Option<Target>) -> Result<(), InjectError>) -> Delivery {
        Delivery {
            paste,
            copy: |_| Ok(()),
            types_for_you: true,
        }
    }

    /// A queued press has no trustworthy destination. The adapter must
    /// refuse it before opening the clipboard or sending any keys.
    #[test]
    fn a_missing_target_keeps_the_words_for_a_fresh_gesture() {
        let dictation = dictation_delivering(typing(inject::insert));
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| false, None));
        assert_eq!(dictation.retry_waiting(None), None);
        let waiting = dictation.waiting().expect("still waiting");
        assert!(!waiting.copied && waiting.kept_nowhere_else);
        assert_eq!(waiting.words, "Ship it Friday.");
    }

    #[test]
    fn a_paste_that_lands_leaves_nothing_waiting() {
        let dictation = dictation_delivering(typing(pastes));
        assert!(dictation.land("Ship it Friday.".into(), |_, _| true, None));
        assert_eq!(dictation.waiting(), None);
    }

    /// The clipboard is written before the shortcut is sent, so a shortcut
    /// that could not be sent leaves the words one paste away. The block says
    /// that, and the key has nothing left to do.
    #[test]
    fn a_shortcut_that_could_not_be_sent_leaves_the_words_copied() {
        let dictation = dictation_delivering(typing(shortcut_not_sent));
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| true, None));
        let waiting = dictation.waiting().expect("the words wait");
        assert_eq!(waiting.words, "Ship it Friday.");
        assert!(waiting.copied);
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(dictation.waiting().is_some(), "copied words stay put");
    }

    /// The whole of what a tap does: the same paste again. When it lands the
    /// words stop waiting; when it does not, they are still there, in full.
    #[test]
    fn a_tap_tries_the_paste_again_until_it_lands() {
        let mut dictation = dictation_delivering(typing(|words, _| clipboard_unusable(words)));
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| true, None));
        assert!(!dictation.waiting().expect("the words wait").copied);

        assert_eq!(dictation.retry_waiting(None), None);
        assert_eq!(
            dictation.waiting().expect("still waiting").words,
            "Ship it Friday."
        );

        dictation.delivery.paste = pastes;
        assert_eq!(dictation.retry_waiting(None), Some(Ending::Pasted));
        assert_eq!(dictation.waiting(), None);
    }

    /// Where the desktop forbids typing into other windows, a paste would be
    /// sent to nothing and the old clipboard put back over the words. The
    /// clipboard is the delivery there, and the paste is the person's own.
    #[test]
    fn a_session_that_cannot_type_copies_and_never_pastes() {
        let dictation = dictation_delivering(Delivery {
            paste: |words, _| must_not_paste(words),
            copy: |_| Ok(()),
            types_for_you: false,
        });
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| true, None));
        let waiting = dictation.waiting().expect("the words wait");
        assert!(waiting.copied);
        assert_eq!(waiting.job, KeyJob::Copy);
    }

    #[test]
    fn where_the_copy_failed_a_tap_copies_again() {
        let mut dictation = dictation_delivering(Delivery {
            paste: |words, _| must_not_paste(words),
            copy: clipboard_unusable,
            types_for_you: false,
        });
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| true, None));
        assert!(!dictation.waiting().expect("the words wait").copied);

        dictation.delivery.copy = |_| Ok(());
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(dictation.waiting().expect("still on the block").copied);
    }

    /// Later is a promise that the words are somewhere. In History when
    /// History kept them; on the clipboard when it could not; and if neither,
    /// they do not leave the block.
    #[test]
    fn words_leave_the_block_only_for_somewhere_they_can_be_found() {
        let dictation = dictation_delivering(typing(|words, _| clipboard_unusable(words)));
        dictation.land("Ship it Friday.".into(), |_, _| true, None);
        assert_eq!(dictation.release_waiting(), Some(Ending::Kept));
        assert_eq!(dictation.waiting(), None);
        assert_eq!(dictation.release_waiting(), None, "nothing waits now");

        let mut unkept = dictation_delivering(typing(|words, _| clipboard_unusable(words)));
        unkept.delivery.copy = clipboard_unusable;
        unkept.land("Ship it Friday.".into(), |_, _| false, None);
        assert_eq!(unkept.release_waiting(), None);
        assert_eq!(
            unkept.waiting().expect("they must not be dropped").words,
            "Ship it Friday."
        );

        unkept.delivery.copy = |_| Ok(());
        assert_eq!(unkept.release_waiting(), Some(Ending::Copied));
        assert_eq!(unkept.waiting(), None);
    }

    /// Two dictations in a row could not land, and the second was said before the
    /// first was known to wait. What History has makes room for the news; what is
    /// nowhere else stays, in front of it.
    #[test]
    fn words_that_wait_are_not_pushed_out_by_the_next_ones() {
        for (kept, expected) in [(true, "Two."), (false, "One. Two.")] {
            let refused = dictation_delivering(typing(|words, _| clipboard_unusable(words)));
            refused.land("One.".into(), |_, _| kept, None);
            refused.land("Two.".into(), |_, _| true, None);
            let waiting = refused.waiting().unwrap();
            assert_eq!(waiting.words, expected);
            assert_eq!(waiting.kept_nowhere_else, !kept);
        }
    }

    pub(crate) fn dictation_keeping_history_in(history: PathBuf, root: &Path) -> Dictation {
        Dictation {
            machine: Mutex::new(SessionMachine::new()),
            writing: Mutex::new(SessionMachine::new()),
            line: Arc::default(),
            capture: Mutex::new(None),
            stream: Mutex::new(None),
            stream_audience: Mutex::new(None),
            second: second::SecondEars::default(),
            cleaner: cleaner::CleanerSlot::open(root),
            machine_capability: OnceLock::new(),
            active_take_policy: Mutex::new(None),
            hebrew: hebrew::Switch::default(),
            engine: Arc::new(Mutex::new(None)),
            engine_use: Arc::default(),
            vocabulary: Arc::default(),
            pipeline: Mutex::new(TextPipeline::default()),
            store: ModelStore::new(
                Manifest::parse(SHIPPING_MANIFEST).expect("the shipping manifest parses"),
                root.join("Models"),
            ),
            speaker_store: ModelStore::new(
                Manifest::parse(SPEAKER_MANIFEST).expect("the speaker manifest parses"),
                root.join("Models"),
            ),
            previous_store: None,
            history: HistoryStore::new(history),
            folder: TakeFolder::new(root),
            files: Mutex::new(None),
            preferences: Arc::new(crate::preferences::PreferencesStore::open(root)),
            roadmap: Arc::new(RoadmapService::open(root)),
            dictionary_directory: root.to_path_buf(),
            voice_lock: Arc::new(VoiceLockService::open(root, &root.join("Models"))),
            cafe: Cafe::default(),
            media: MediaPauseController::noop(),
            delivery: typing(pastes),
            waiting: Mutex::new(None),
            waiting_files: Mutex::default(),
            delete_gate: Arc::default(),
            publish: Mutex::new(()),
            last_dictation: Mutex::new(None),
            held: HeldTakes::default(),
            retrying: Mutex::new(()),
            trying: Mutex::new(None),
            is_leaving: AtomicBool::new(false),
            writer: OnceLock::new(),
            before_recording: OnceLock::new(),
            live: Arc::default(),
            lengths: Lengths::default(),
            stand_in: None,
        }
    }

    #[test]
    fn the_previous_voice_remains_ready_until_its_replacement_is_verified() {
        let root =
            std::env::temp_dir().join(format!("openramble-voice-migration-{}", std::process::id()));
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        let fixture = |source| {
            let mut manifest = Manifest::parse(source).unwrap();
            manifest.files[0].byte_count = 5;
            manifest.files[0].sha256 =
                "c57d7e92019708b614c90fa3685cd644f543a60153fb99ec9b67c381a245fb2a".into();
            ModelStore::new(manifest, root.join("Models"))
        };
        let install = |store: &ModelStore| {
            let staging = store.layout.staging_directory("fixture");
            let engine = store.layout.engine_directory_inside(&staging);
            std::fs::create_dir_all(&engine).unwrap();
            std::fs::write(engine.join(&store.manifest.files[0].path), b"voice").unwrap();
            store.promote(&staging).unwrap();
        };
        dictation.store = fixture(CPU_MANIFEST);
        let previous = fixture(PREVIOUS_CPU_MANIFEST);
        let previous_directory = previous.layout.installed_directory();
        let previous_engine = previous.engine_directory();
        install(&previous);
        dictation.previous_store = Some(previous);

        assert_eq!(dictation.model_state(), ModelState::NotInstalled);
        assert!(dictation.model_is_ready());
        assert_eq!(
            dictation.active_store().manifest.model_id,
            "openramble-voice-v5-2-gguf"
        );
        assert_eq!(dictation.active_store().engine_directory(), previous_engine);
        dictation.retire_previous_model();
        assert!(previous_directory.exists());

        // A failed replacement must leave the existing voice usable.
        let bad = dictation.store().layout.staging_directory("broken");
        std::fs::create_dir_all(&bad).unwrap();
        assert!(dictation.store().promote(&bad).is_err());
        dictation.retire_previous_model();
        assert_eq!(dictation.active_store().engine_directory(), previous_engine);
        assert!(dictation.model_is_ready());

        install(dictation.store());
        assert_eq!(
            dictation.active_store().manifest.model_id,
            "openramble-voice-v5-gguf"
        );
        assert_eq!(
            dictation.active_store().engine_directory(),
            dictation.store().engine_directory()
        );
        dictation.retire_previous_model();
        assert_eq!(dictation.model_state(), ModelState::Ready);
        assert!(!previous_directory.exists());
        std::fs::remove_dir_all(root).unwrap();
    }

    /// A take whose every word cleanup took back inserts nothing, so History
    /// is the only copy of what was heard. A write that fails is said, never
    /// swallowed: the person must not be told the take is kept when it is not.
    #[test]
    fn a_taken_back_take_history_cannot_keep_is_reported_not_dropped() {
        let root = std::env::temp_dir().join(format!(
            "openramble-taken-back-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        // A file where the History folder belongs: nothing can be written there.
        let blocked = root.join("Blocked");
        std::fs::write(&blocked, b"not a folder").unwrap();
        let samples = [0.0_f32; 1_600];

        let failing = dictation_keeping_history_in(blocked, &root);
        assert!(
            matches!(
                failing.keep_taken_back("Ship it Friday. Scratch that.", &samples, &mut None),
                Outcome::FailedHeld(_)
            ),
            "a take-back History could not keep must not read as kept"
        );
        assert_eq!(
            failing.held().list()[0].text,
            "Ship it Friday. Scratch that."
        );

        let kept = dictation_keeping_history_in(root.join("History"), &root);
        assert_eq!(
            kept.keep_taken_back("Ship it Friday. Scratch that.", &samples, &mut None),
            Outcome::TakenBack
        );
        assert_eq!(kept.history().load().len(), 1);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn taken_back_words_stay_in_history_but_out_of_last_copy_totals_names_and_continuation() {
        let root = fresh_root("taken-back-isolation");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let samples = [0.1_f32; 16_000];

        // One confirmed dictation first.
        dictation
            .keep_window_take(
                Stamp::now(),
                "Send the draft to Elena.",
                "Send the draft to Elena.".into(),
                &samples,
                false,
                &[],
                None,
            )
            .unwrap();
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Send the draft to Elena.")
        );
        let words_before = dictation.roadmap().stats().total_words;
        assert_eq!(words_before, 5);

        // Two taken-back takes containing a Latin name inside Russian text (which would
        // normally meet OwnNames::MINIMUM_TAKES == 2 and teach the vocabulary).
        for _ in 0..2 {
            assert_eq!(
                dictation.keep_taken_back(
                    "Открыть Zorgon завтра утром. Scratch that.",
                    &samples,
                    &mut None
                ),
                Outcome::TakenBack
            );
        }
        // And a window take where cleanup removed every word.
        let window = dictation
            .keep_window_take(
                Stamp::now(),
                "Позвонить Xylar сейчас. Scratch that.",
                String::new(),
                &samples,
                false,
                &[],
                None,
            )
            .unwrap();
        assert!(window.nothing_to_insert);

        let rows = dictation.history().load();
        assert_eq!(
            rows.len(),
            4,
            "taken-back takes remain in History for recovery"
        );
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Send the draft to Elena."),
            "Copy last dictation must not return taken-back words"
        );
        // Even after a restart (in-memory cache empty), History fallback skips taken-back rows.
        dictation.clear_last_dictation();
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Send the draft to Elena."),
            "History fallback for Copy last dictation must skip taken-back entries"
        );
        assert_eq!(
            dictation.roadmap().stats().total_words,
            words_before,
            "taken-back words must not count toward totals"
        );
        assert!(
            !dictation
                .vocabulary
                .lock()
                .unwrap()
                .own_names
                .iter()
                .any(|name| name == "Zorgon"),
            "taken-back words must not teach OwnNames"
        );
        let taken_back_id = &rows[0].id;
        let part = NextPart {
            id: "next-part".into(),
            words: "More words.",
            samples_16k: &samples,
            flags: &[],
            began: ReferenceDate::now(),
        };
        assert!(
            dictation
                .roadmap()
                .continue_dictation(dictation.history(), &dictation.folder, taken_back_id, part)
                .is_err(),
            "a taken-back dictation must not be continuable"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A History that keeps nothing is the person's choice, so nothing failed. But "Saved to History" would be a lie, and words that
    /// are nowhere else must be handed over or said to be so.
    #[test]
    fn where_history_keeps_nothing_no_take_claims_it_did() {
        use crate::preferences::Retention;

        let root = fresh_root("unkept");
        let samples = [0.0_f32; 1_600];
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);

        let window = dictation
            .keep_window_take(
                Stamp::now(),
                "",
                "Ship it Friday.".into(),
                &samples,
                false,
                &[],
                None,
            )
            .unwrap();
        assert_eq!(window.unkept, None, "History has it");

        dictation
            .preferences()
            .update(|p| p.keep_dictations = Retention::Never)
            .unwrap();
        assert_eq!(
            dictation.keep_taken_back("Ship it Friday. Scratch that.", &samples, &mut None),
            Outcome::NothingToInsert
        );
        for voice_locked in [false, true] {
            let window = dictation
                .keep_window_take(
                    Stamp::now(),
                    "",
                    "Ship it Friday.".into(),
                    &samples,
                    voice_locked,
                    &[],
                    None,
                )
                .unwrap();
            assert_eq!(window.unkept.as_deref(), Some("Ship it Friday."));
            assert_eq!(window.voice_locked, voice_locked);
        }

        // Words that cannot land: the block is the only place they are.
        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Ship it Friday.".into(),
                vec![],
                NameCheck::OnTake,
                VoiceRoute::Conditioned,
                &samples,
                None,
                false,
                None,
                &mut None,
            ),
            Outcome::WordsWait
        );
        assert!(dictation.waiting().unwrap().kept_nowhere_else);

        // Voice Lock can take its own person for somebody else. What it left
        // out is in the list, covered, until Ramble quits.
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Ship it Friday.".into(),
                vec![],
                NameCheck::OnTake,
                VoiceRoute::Review,
                &samples,
                None,
                false,
                None,
                &mut None,
            ),
            Outcome::VoiceLockedHeld
        );
        let held = dictation.held().list().remove(0);
        assert!(held.voice_lock_suppressed && held.text == "Ship it Friday.");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Recognition failed: what was said is still there, and trying again
    /// puts the words where the sound is.
    #[test]
    fn a_dictation_that_failed_keeps_its_sound_until_it_has_words() {
        let root = fresh_root("failed-take");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let samples = vec![0.25_f32; 48_000];
        assert!(matches!(
            dictation.failed("the engine stopped".into(), &samples, 48_000, &mut None),
            Outcome::Failed(_)
        ));
        let row = dictation.history().load().remove(0);
        assert_eq!(row.text, "");
        let (sound, rate) =
            ramble_audio::read_wav(&dictation.history().audio_path(&row).unwrap()).unwrap();
        assert_eq!((sound.len(), rate), (48_000, 48_000));
        assert_eq!(dictation.last_dictation_text(), None);

        // It fails again, or hears nothing: the sound stays.
        assert!(dictation
            .retry_failed_with(&row.id, |_| Err("still stopped".into()))
            .is_err());
        let nothing = |_: &[f32]| Ok((String::new(), String::new(), false));
        assert_eq!(dictation.retry_failed_with(&row.id, nothing), Ok(false));
        assert_eq!(dictation.history().load()[0], row);

        let heard = std::cell::Cell::new(0);
        let words = dictation.retry_failed_with(&row.id, |samples| {
            heard.set(samples.len());
            Ok(("um ship it Friday".into(), "Ship it Friday.".into(), false))
        });
        assert_eq!(words, Ok(true));
        assert!(heard.get().abs_diff(16_000) < 200, "the engine's own rate");
        let written = dictation.history().load().remove(0);
        assert_eq!(written.text, "Ship it Friday.");
        assert_eq!(written.date, row.date);
        assert!(dictation.history().audio_path(&written).is_some());

        // Words are never written over by a second try.
        let again = dictation.retry_failed_with(&row.id, |_| panic!("it has its words"));
        assert_eq!(again, Ok(true));
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A word is put right where the dictation is, in History or in memory,
    /// and both can be heard. Nothing else about it changes.
    #[test]
    fn one_word_is_put_right_wherever_the_dictation_is() {
        use crate::preferences::Retention;

        for never in [false, true] {
            let root = fresh_root("word-fix");
            let dictation = dictation_keeping_history_in(root.join("History"), &root);
            let samples = vec![0.2_f32; 16_000];
            if never {
                let keep = |p: &mut crate::preferences::Preferences| {
                    p.keep_dictations = Retention::Never;
                };
                dictation.preferences().update(keep).unwrap();
                let sound = (samples.as_slice(), 16_000);
                dictation.hold(Stamp::now(), "Ask Sentri, now.", true, sound, &mut None);
            } else {
                let stamp = Stamp::now();
                let kept =
                    dictation.remember_marked(stamp, "Ask Sentri, now.", &samples, false, &[]);
                assert!(kept.unwrap());
            }
            let row = || {
                let mut rows = dictation.held().list();
                rows.extend(dictation.history().load());
                assert_eq!(rows.len(), 1);
                rows.remove(0)
            };
            let before = row();
            let fixed = dictation.fix_word(&before.id, 1, "Sentry");
            assert_eq!(fixed, Ok("Sentri".into()));
            let after = row();
            assert_eq!(after.text, "Ask Sentry, now.");
            assert_eq!(after.voice_lock_suppressed, never);
            assert_eq!(after.date, before.date);
            assert_eq!(dictation.sound(&after.id).unwrap().seconds(), 1.0);
            let wind = dictation.wind(&after.id);
            assert_eq!((wind.seconds, wind.parts.len()), (1.0, 16));
            assert_eq!(dictation.wind("gone"), Wind::default());

            assert!(dictation.fix_word(&after.id, 9, "Sentry").is_err());
            assert!(dictation.fix_word("gone", 1, "Sentry").is_err());
            assert!(dictation.sound("gone").is_err());
            assert_eq!(row(), after);
            assert_eq!(root.join("History/history.json").exists(), !never);
            let _ = std::fs::remove_dir_all(&root);
        }
    }

    /// Where the person chose that nothing is kept, or the disk refuses, the
    /// sound of a failed dictation is held in memory and nowhere else.
    #[test]
    fn where_history_keeps_nothing_a_failed_dictation_waits_in_memory() {
        use crate::preferences::Retention;

        let root = fresh_root("failed-held");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation
            .preferences()
            .update(|p| p.keep_dictations = Retention::Never)
            .unwrap();
        assert!(matches!(
            dictation.failed(
                "the engine stopped".into(),
                &[0.25; 16_000],
                16_000,
                &mut None
            ),
            Outcome::FailedHeld(_)
        ));
        assert!(!root.join("History").exists(), "nothing was written");
        let held = dictation.held().list().remove(0);
        let words = |_: &[f32]| Ok(("Ship it.".into(), "Ship it.".into(), false));
        assert_eq!(dictation.retry_failed_with(&held.id, words), Ok(true));
        assert_eq!(dictation.held().list()[0].text, "Ship it.");
        assert!(dictation.held().delete(&held.id));
        assert!(dictation.held().list().is_empty());

        let blocked = root.join("Blocked");
        std::fs::write(&blocked, b"not a folder").unwrap();
        dictation
            .preferences()
            .update(|p| p.keep_dictations = Retention::Forever)
            .unwrap();
        let refused = dictation_keeping_history_in(blocked, &root);
        assert!(!refused.keep_wordless(Stamp::now(), &[0.25; 1_600], 16_000, &mut None));
        assert_eq!(refused.held().list().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The words were typed, and still the list has to show them: a person
    /// looks for them there, and an empty place would look like a loss.
    #[test]
    fn words_that_a_full_disk_refuses_are_in_the_list_until_ramble_quits() {
        let root = fresh_root("refused");
        std::fs::create_dir_all(&root).unwrap();
        let blocked = root.join("Blocked");
        std::fs::write(&blocked, b"not a folder").unwrap();
        let dictation = dictation_keeping_history_in(blocked, &root);
        let mut files = Some(on_disk(&dictation, &[0.25; 16_000]));

        dictation.process_and_deliver_recognized(
            "Ship it Friday.".into(),
            vec![],
            NameCheck::OnTake,
            VoiceRoute::Conditioned,
            &[0.25; 16_000],
            None,
            false,
            None,
            &mut files,
        );

        assert!(files.is_none(), "the raw sound makes room");
        let list = dictation.held().list();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].text, "Ship it Friday.");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Words that wait in the block are nowhere else where History keeps
    /// nothing. Quitting then leaves their sound to the next start, and once
    /// they land it goes.
    #[test]
    fn words_that_wait_in_the_block_outlive_quitting() {
        let root = fresh_root("waiting-quit");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        keep_nothing(&dictation);
        let sound = [0.25; 32_000];
        let finish = |dictation: &Dictation, route: VoiceRoute| {
            let mut files = Some(on_disk(dictation, &sound));
            let outcome = dictation.process_and_deliver_recognized(
                "Ship it Friday.".into(),
                vec![],
                NameCheck::TextOnly,
                route,
                &sound,
                None,
                false,
                None,
                &mut files,
            );
            if let Some(files) = files {
                files.remove();
            }
            outcome
        };
        let on_the_disk = || TakeFolder::new(&root).left_behind().len();

        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        assert_eq!(
            finish(&dictation, VoiceRoute::Conditioned),
            Outcome::WordsWait
        );
        dictation.shutdown();
        assert_eq!(on_the_disk(), 1, "the words were only in the block");
        dictation.delivery.paste = pastes;
        assert_eq!(dictation.retry_waiting(None), Some(Ending::Pasted));
        assert_eq!(on_the_disk(), 0);

        // On the clipboard they are delivered.
        dictation.delivery = typing(shortcut_not_sent);
        assert_eq!(
            finish(&dictation, VoiceRoute::Conditioned),
            Outcome::WordsWait
        );
        assert_eq!(on_the_disk(), 0);

        // What Voice Lock left out is in the list until Ramble quits, and only
        // a crash brings it back.
        assert_eq!(
            finish(&dictation, VoiceRoute::Review),
            Outcome::VoiceLockedHeld
        );
        assert_eq!(on_the_disk(), 1);
        dictation.shutdown();
        assert_eq!(on_the_disk(), 0);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A dictation whose sound is on the disk, as one that is recording has it.
    fn on_disk(dictation: &Dictation, sound: &[f32]) -> TakeFiles {
        let mut files = dictation.begin_files();
        files.open(16_000).send(sound.to_vec()).unwrap();
        files.settle();
        files
    }

    /// A second copy of Ramble reads the same files, finds the first one and
    /// leaves. It must not delete or mend anything under the first one's hands.
    #[test]
    fn a_second_copy_changes_nothing_before_it_knows_that_it_is_alone() {
        let root = fresh_root("second-copy");
        let first = dictation_keeping_history_in(root.join("History"), &root);
        remember(&first, "Ship it Friday.", &[0.1; 1_600]);
        keep_nothing(&first);

        let second = Dictation::open(root.clone(), root.join("Models")).unwrap();
        assert_eq!(second.history().load().len(), 1);
        second.settle();
        second.settle_history();
        assert!(second.history().load().is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The settings cannot be read, and they may say Never: nothing is stored,
    /// nothing is deleted, and a dictation without words waits on the disk.
    #[test]
    fn while_the_settings_cannot_be_read_nothing_is_stored_and_nothing_deleted() {
        let root = fresh_root("settings-held");
        remember(
            &dictation_keeping_history_in(root.join("History"), &root),
            "Ship it Friday.",
            &[0.1; 1_600],
        );
        // Another program holds the file. A folder in its place fails alike.
        std::fs::create_dir(root.join("preferences.json")).unwrap();
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25; 32_000];
        let stored = dictation.remember_marked(Stamp::now(), "Bring it.", &sound, false, &[]);
        assert!(!stored.unwrap());
        dictation.apply_retention().unwrap();
        assert_eq!(dictation.history().load().len(), 1);

        let mut files = Some(on_disk(&dictation, &sound));
        dictation.failed("stopped".into(), &sound, 16_000, &mut files);
        dictation.shutdown();
        assert_eq!(dictation.left_behind().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Delete all means all: also a dictation that no start could read, one
    /// that waits for its words, and what is left of damaged files. Only what
    /// is being said now goes on.
    #[test]
    fn deleting_everything_leaves_only_the_dictation_of_this_moment() {
        let root = fresh_root("delete-all");
        std::fs::write(root.join("moment-flags.json"), b"{\"a\": [{\"id\"").unwrap();
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        remember(&dictation, "Ship it Friday.", &[0.1; 1_600]);
        drop(on_disk(&dictation, &[0.25; 32_000]));
        dictation.folder.mark("17f");
        let aside = || {
            let files = std::fs::read_dir(&root).unwrap().flatten();
            let names = files.map(|file| file.file_name().into_string().unwrap());
            names.filter(|name| name.contains(".damaged-")).count()
        };
        assert_eq!(aside(), 1);

        keep_nothing(&dictation);
        let failed = on_disk(&dictation, &[0.25; 32_000]);
        dictation.failed("stopped".into(), &[0.25; 32_000], 16_000, &mut Some(failed));
        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        dictation.process_and_deliver_recognized(
            "Bring the contract.".into(),
            vec![],
            NameCheck::TextOnly,
            VoiceRoute::Conditioned,
            &[0.25; 32_000],
            None,
            false,
            None,
            &mut Some(on_disk(&dictation, &[0.25; 32_000])),
        );
        let said_now = on_disk(&dictation, &[0.25; 32_000]);

        dictation
            .preferences()
            .update(|p| p.next_game_story = 3)
            .unwrap();
        dictation.delete_all().unwrap();
        assert_eq!(dictation.preferences().get().next_game_story, 0);
        assert!(dictation.history().load().is_empty() && dictation.held().list().is_empty());
        assert_eq!(aside(), 0);
        assert!(!dictation.folder.is_marked("17f"));
        let left = dictation.left_behind();
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].id(), said_now.id());
        let _ = std::fs::remove_dir_all(&root);
    }

    fn remember(dictation: &Dictation, words: &str, sound: &[f32]) {
        let kept = dictation.remember_marked(Stamp::now(), words, sound, false, &[]);
        assert!(kept.unwrap());
    }

    fn keep_nothing(dictation: &Dictation) {
        dictation
            .preferences()
            .update(|p| p.keep_dictations = crate::preferences::Retention::Never)
            .unwrap();
    }

    /// The app was killed while it recorded. The next start has the dictation,
    /// with its sound and without words, and it is tried again by itself. One
    /// that was brushed, or has no sound in it at all, is nothing to bring back.
    #[test]
    fn a_dictation_cut_off_by_a_crash_comes_back_at_the_next_start() {
        let root = fresh_root("cut-off");
        let killed = dictation_keeping_history_in(root.join("History"), &root);
        for sound in [&[0.25; 32_000][..], &[0.25; 1_600], &[0.0002; 32_000]] {
            drop(on_disk(&killed, sound));
        }

        let next = dictation_keeping_history_in(root.join("History"), &root);
        assert!(next.bring_back(next.left_behind()));
        let rows = next.history().load();
        assert_eq!((rows.len(), rows[0].text.as_str()), (1, ""));
        assert!(next.folder.is_marked(&rows[0].id));
        let sound = next.history().audio_path(&rows[0]).unwrap();
        assert_eq!(ramble_audio::read_wav(&sound).unwrap().0.len(), 32_000);
        assert!(next.left_behind().is_empty(), "History has the sound now");

        // Heard, and nothing in it: the next start leaves it alone.
        let nothing = |_: &[f32]| Ok((String::new(), String::new(), false));
        assert_eq!(next.retry_failed_with(&rows[0].id, nothing), Ok(false));
        assert!(!next.folder.is_marked(&rows[0].id));

        // Nobody has listened to a whisper yet, so nobody can call it silence.
        drop(on_disk(&next, &[0.01; 32_000]));
        assert!(next.bring_back(next.left_behind()));
        assert_eq!(next.history().load().len(), 2);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The app was killed after History had the words, and before the sound
    /// was taken from the disk: it was one dictation, and stays one.
    #[test]
    fn a_dictation_that_history_has_does_not_come_back_as_a_second_one() {
        let root = fresh_root("cut-off-late");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25; 32_000];
        let mut files = Some(on_disk(&dictation, &sound));
        let raw = dictation.folder.left_behind().remove(0);
        let raw = raw.files().next().unwrap().to_path_buf();
        let still_here = std::fs::read(&raw).unwrap();
        let outcome = dictation.process_and_deliver_recognized(
            "Ship it Friday.".into(),
            vec![],
            NameCheck::TextOnly,
            VoiceRoute::Conditioned,
            &sound,
            None,
            false,
            None,
            &mut files,
        );
        assert_eq!(outcome, Outcome::Inserted);
        std::fs::write(&raw, still_here).unwrap();

        // While the list cannot be read, it is not known to have the dictation.
        let next = dictation_keeping_history_in(root.join("History"), &root);
        let (list, aside) = (root.join("History/history.json"), root.join("aside"));
        std::fs::rename(&list, &aside).unwrap();
        std::fs::create_dir(&list).unwrap();
        assert!(!next.bring_back(next.left_behind()));
        assert_eq!(next.left_behind().len(), 1);
        std::fs::remove_dir(&list).unwrap();
        std::fs::rename(&aside, &list).unwrap();

        assert!(!next.bring_back(next.left_behind()));
        assert_eq!(next.history().load().len(), 1);
        assert!(next.left_behind().is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A sound that ends the app itself is tried once by itself, and then it
    /// waits in the list for the person, with its sound.
    #[test]
    fn a_sound_that_ends_the_app_is_not_tried_at_every_start() {
        let root = fresh_root("ends-the-app");
        let first = dictation_keeping_history_in(root.join("History"), &root);
        drop(on_disk(&first, &[0.25; 32_000]));
        assert!(first.bring_back(first.left_behind()));
        let id = first.history().load().remove(0).id;
        let start = || dictation_keeping_history_in(root.join("History"), &root);
        let failed = first.retry_failed_with(&id, |_| {
            // The app ends here, and this is the next start.
            assert!(!start().folder.is_marked(&id));
            Err("only an ordinary error".into())
        });
        assert!(failed.is_err());
        assert!(start().folder.is_marked(&id), "an ordinary error may pass");

        // Quitting is no fault of the sound, and begins no other one.
        let quits = start();
        let failed = quits.retry_failed_with(&id, |_| {
            quits.shutdown();
            assert!(start().folder.is_marked(&id), "the app only quit");
            Err("the engine stopped".into())
        });
        assert!(failed.is_err());
        assert!(quits.retry_failed_with(&id, |_| unreachable!()).is_err());
        assert!(start().folder.is_marked(&id));
        first.history().delete_all().unwrap();

        // Where History keeps nothing the file is all there is.
        keep_nothing(&first);
        drop(on_disk(&first, &[0.25; 32_000]));
        assert!(first.bring_back(first.left_behind()));
        let id = first.held().list().remove(0).id;
        assert!(!first.held().is_tried(&id));
        let failed = first.retry_failed_with(&id, |_| {
            let next = start();
            assert!(next.bring_back(next.left_behind()));
            assert_eq!(next.held().list()[0].id, id, "it is still in the list");
            assert!(next.held().is_tried(&id));
            Err("only an ordinary error".into())
        });
        assert!(failed.is_err() && !first.held().is_tried(&id));
        assert!(first.held().delete(&id));
        assert_eq!(
            std::fs::read_dir(root.join("Unfinished")).unwrap().count(),
            1
        );
        first.folder.unmark_all_but(&[]);
        assert_eq!(
            std::fs::read_dir(root.join("Unfinished")).unwrap().count(),
            0
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    /// With "Keep dictations: Never" the sound on the disk is there for a crash
    /// and for nothing else: it goes with the first word, with Delete, and
    /// when Ramble quits.
    #[test]
    fn where_history_keeps_nothing_the_sound_leaves_the_disk_with_the_words() {
        let root = fresh_root("cut-off-never");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        keep_nothing(&dictation);
        drop(on_disk(&dictation, &[0.25; 32_000]));
        let words = |_: &[f32]| Ok(("Ship it.".into(), "Ship it.".into(), false));

        for ending in 0..3 {
            if ending > 0 {
                drop(on_disk(&dictation, &[0.25; 32_000]));
            }
            assert!(dictation.bring_back(dictation.left_behind()));
            assert!(!root.join("History").exists());
            let held = dictation.held().list().remove(0);
            assert_eq!(held.text, "");
            assert_eq!(dictation.left_behind().len(), 1, "a second crash may come");
            match ending {
                0 => assert_eq!(dictation.retry_failed_with(&held.id, words), Ok(true)),
                1 => assert!(dictation.held().delete(&held.id)),
                _ => dictation.shutdown(),
            }
            assert!(dictation.left_behind().is_empty());
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Ramble quits, or the computer does, in the middle of a dictation.
    #[test]
    fn a_dictation_that_quitting_cut_off_is_there_at_the_next_start() {
        let root = fresh_root("quit");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25; 32_000];
        let files = on_disk(&dictation, &sound);
        dictation.keep_for_next_start(&sound, 16_000, Some(files));
        assert_eq!(dictation.history().load().len(), 1);
        assert!(dictation.left_behind().is_empty());

        keep_nothing(&dictation);
        let files = on_disk(&dictation, &sound);
        dictation.keep_for_next_start(&sound, 16_000, Some(files));
        dictation.shutdown();
        assert_eq!(dictation.left_behind().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The recognizer found no words. Sound is kept and that is said, as on the
    /// Mac; silence is not kept, and that is said too.
    #[test]
    fn a_take_without_words_is_never_dropped_in_silence() {
        let root = fresh_root("unrecognized");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let finish = |sound: &[f32]| {
            for event in [
                Event::Pressed,
                Event::CaptureStarted,
                Event::CaptureFinished {
                    recorded: std::time::Duration::from_secs(2),
                    truncated: false,
                },
            ] {
                dictation.writing().handle(event, true);
            }
            let mut files = Some(on_disk(&dictation, sound));
            let outcome = dictation.process_and_deliver_recognized(
                String::new(),
                vec![],
                NameCheck::OnTake,
                VoiceRoute::WordFilter,
                sound,
                None,
                false,
                None,
                &mut files,
            );
            if let Some(files) = files {
                files.remove();
            }
            outcome
        };
        assert_eq!(finish(&[0.001; 32_000]), Outcome::OnlySilence);
        assert!(dictation.history().load().is_empty());

        assert_eq!(finish(&[0.1; 32_000]), Outcome::NothingRecognized);
        let row = dictation.history().load().remove(0);
        assert_eq!(row.text, "");
        assert!(dictation.history().audio_path(&row).is_some());
        assert!(!dictation.folder.is_marked(&row.id), "it has been heard");
        assert!(dictation.left_behind().is_empty());

        keep_nothing(&dictation);
        assert_eq!(finish(&[0.1; 32_000]), Outcome::NothingRecognizedHeld);
        assert_eq!(dictation.held().list().len(), 1);
        assert_eq!(dictation.left_behind().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// With the default cleaner setting off, a hold of at least 1.5 s with
    /// varying quiet audio (such as a whisper peaking at 0.01) is kept for
    /// Retry instead of being discarded as silence.
    #[test]
    fn a_real_hold_keeps_a_quiet_whisper_for_retry() {
        let root = fresh_root("whisper-retry");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        assert!(!dictation.preferences().get().cleans_other_voices);

        let whisper = [0.01_f32, -0.01].repeat(16_000);
        let flat = vec![0.001_f32; 32_000];

        let run = |dictation: &mut Dictation, sound: &[f32], held: std::time::Duration| {
            let captured = sound.to_vec();
            dictation.stand_in = Some(StandIn {
                hears: Box::new(move || Capture::that_heard(&captured)),
                writes: Box::new(|_| String::new()),
            });
            dictation.begin(|| {}).unwrap();
            *dictation.files() = Some(on_disk(dictation, sound));
            dictation.finish(held, None)
        };

        // Brief hold (< 1.5 s) with quiet room-level audio is still dropped.
        assert_eq!(
            run(&mut dictation, &whisper, std::time::Duration::from_secs(1)),
            Outcome::OnlySilence
        );
        assert!(dictation.history().load().is_empty());
        assert!(dictation.left_behind().is_empty());

        // Real hold (>= 1.5 s) with flat audio is still silence.
        assert_eq!(
            run(&mut dictation, &flat, std::time::Duration::from_secs(2)),
            Outcome::OnlySilence
        );
        assert!(dictation.history().load().is_empty());
        assert!(dictation.left_behind().is_empty());

        // Real hold (>= 1.5 s) with varying 0.01 audio is kept for Retry.
        assert_eq!(
            run(&mut dictation, &whisper, std::time::Duration::from_secs(2)),
            Outcome::NothingRecognized
        );
        let row = dictation.history().load().remove(0);
        assert_eq!(row.text, "");
        assert!(!row.voice_lock_suppressed);
        assert!(dictation.history().audio_path(&row).is_some());
        assert!(dictation.left_behind().is_empty());

        keep_nothing(&dictation);
        assert_eq!(
            run(&mut dictation, &whisper, std::time::Duration::from_secs(2)),
            Outcome::NothingRecognizedHeld
        );
        let held = dictation.held().list().remove(0);
        assert_eq!(held.text, "");
        assert!(!held.voice_lock_suppressed);
        assert_eq!(dictation.left_behind().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// With the cleaner path active, a short (1 s) non-flat quiet take peaking
    /// at 0.01 stays kept for Retry; flat silence is still dropped, and the
    /// ordinary path keeps its brief-hold room-noise rule.
    #[test]
    fn the_cleaner_path_still_keeps_a_short_quiet_non_flat_take_for_retry() {
        let root = fresh_root("cleaner-short-quiet");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let whisper = [0.01_f32, -0.01].repeat(8_000);
        let flat = vec![0.001_f32; 16_000];
        let short_hold = std::time::Duration::from_secs(1);

        let finish = |sound: &[f32], with_chain: bool, take: &mut Option<TrackedTake>| {
            for event in [
                Event::Pressed,
                Event::CaptureStarted,
                Event::CaptureFinished {
                    recorded: short_hold,
                    truncated: false,
                },
            ] {
                dictation.writing().handle(event, true);
            }
            let cleaner_outcome = cleaner::CleanedOutcome::none();
            let chain = with_chain.then(|| ChainContext {
                released: std::time::Instant::now(),
                waiting_since_ms: 0,
                deadline: ramble_core::chain::TakeDeadline::new(0, false),
                take_policy: ramble_core::slow_machine::TakeChainPolicy::for_take(
                    ramble_core::slow_machine::ChainTier::Full,
                    true,
                ),
                early_english: None,
                plain_text: "",
                plain_words: &[],
                plain_route: VoiceRoute::WordFilter,
                cleaner_outcome: &cleaner_outcome,
            });
            let mut files = Some(on_disk(&dictation, sound));
            let outcome = dictation.process_and_deliver_recognized_with_chain(
                String::new(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::WordFilter,
                sound,
                None,
                false,
                false,
                None,
                &mut files,
                short_hold,
                take,
                chain,
            );
            if let Some(files) = files {
                files.remove();
            }
            outcome
        };

        // Ordinary path drops a 1 s quiet take as room noise.
        assert_eq!(finish(&whisper, false, &mut None), Outcome::OnlySilence);
        assert!(dictation.history().load().is_empty());

        // Cleaner path still drops flat silence.
        assert_eq!(finish(&flat, true, &mut None), Outcome::OnlySilence);
        assert!(dictation.history().load().is_empty());

        // Cleaner path keeps non-flat 1 s quiet audio for Retry.
        assert_eq!(
            finish(&whisper, true, &mut None),
            Outcome::NothingRecognized
        );
        let row = dictation.history().load().remove(0);
        assert_eq!(row.text, "");
        assert!(!row.voice_lock_suppressed);
        assert!(dictation.history().audio_path(&row).is_some());

        // Delete all still suppresses a covered cleaner-path take.
        let mut deleted = Some(dictation.track_closed("covered".into(), None));
        dictation.delete_all().unwrap();
        assert_eq!(
            finish(&whisper, true, &mut deleted),
            Outcome::DroppedSilently
        );
        assert!(dictation.history().load().is_empty());

        keep_nothing(&dictation);
        assert_eq!(
            finish(&whisper, true, &mut None),
            Outcome::NothingRecognizedHeld
        );
        let held = dictation.held().list().remove(0);
        assert_eq!(held.text, "");
        assert!(!held.voice_lock_suppressed);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A flag marks a moment of one recording. It goes where that recording
    /// goes, and with one that came to nothing it goes nowhere.
    #[test]
    fn a_window_recordings_flags_are_only_ever_its_own() {
        let root = fresh_root("window-flags");
        let samples = [0.0_f32; 1_600];
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let flags = [crate::roadmap::new_moment_flag(5_000, None)];
        let newest = || dictation.history().load().remove(0);
        let flagged = |id: &str| dictation.roadmap().get_moment_flags(id).len();

        // Nothing was heard: nothing is kept, and that is said.
        let silent = dictation
            .keep_window_take(
                Stamp::now(),
                " ",
                String::new(),
                &samples,
                false,
                &flags,
                None,
            )
            .unwrap();
        assert!(silent.nothing_to_insert && silent.unkept.is_none());
        assert!(dictation.history().load().is_empty());

        remember(&dictation, "Ship it Friday.", &samples);
        assert_eq!(flagged(&newest().id), 0, "a dictation took another's flags");

        dictation
            .keep_window_take(
                Stamp::now(),
                "",
                "Bring the contract.".into(),
                &samples,
                false,
                &flags,
                None,
            )
            .unwrap();
        assert_eq!(newest().text, "Bring the contract.");
        assert_eq!(flagged(&newest().id), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Cleanup took every word back. As with the key, History keeps what was
    /// heard, so a take-back nobody meant can be undone.
    #[test]
    fn a_window_recording_that_cleanup_empties_is_said_and_kept_as_heard() {
        let root = fresh_root("window-emptied");
        let samples = [0.0_f32; 1_600];
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let heard = "Ship it Friday. Scratch that.";
        let finish = || {
            dictation
                .keep_window_take(
                    Stamp::now(),
                    heard,
                    String::new(),
                    &samples,
                    false,
                    &[],
                    None,
                )
                .unwrap()
        };
        assert!(finish().nothing_to_insert);
        assert_eq!(dictation.history().load()[0].text, heard);

        dictation
            .preferences()
            .update(|p| p.keep_dictations = crate::preferences::Retention::Never)
            .unwrap();
        assert!(finish().nothing_to_insert);
        assert_eq!(dictation.history().load().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Continue: what is said now joins the dictation, words and sound. Where
    /// it cannot, the words are kept as a dictation of their own.
    #[test]
    fn a_window_recording_goes_on_with_the_dictation_it_was_started_for() {
        let root = fresh_root("window-continue");
        let samples = [0.1_f32; 1_600];
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        remember(&dictation, "Ship it Friday.", &samples);
        let go_on = |entry_id: &str, voice_locked: bool| {
            let continuing = Continuing {
                entry_id: entry_id.into(),
                began: ramble_history::ReferenceDate::now(),
            };
            dictation
                .keep_window_take(
                    Stamp::now(),
                    "",
                    "Bring the contract.".into(),
                    &samples,
                    voice_locked,
                    &[],
                    Some(&continuing),
                )
                .unwrap()
        };

        let first = dictation.history().load().remove(0);
        assert!(!go_on(&first.id, false).kept_apart);
        let rows = dictation.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Ship it Friday.\n\nBring the contract.");

        // Somebody else's words never join the owner's.
        assert!(go_on(&rows[0].id, true).kept_apart);
        assert_eq!(dictation.history().load().len(), 2);
        // It was deleted while the person spoke.
        assert!(go_on("gone", false).kept_apart);
        assert_eq!(dictation.history().load().len(), 3);
        // Its words are not the owner's numbers either.
        assert_eq!(dictation.roadmap().numbers().words, 9);
        let _ = std::fs::remove_dir_all(&root);
    }

    fn fresh_root(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!(
            "openramble-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        root
    }

    thread_local! {
        /// Where the files of a test are, and whether a paste found any there.
        static AT_THE_PASTE: RefCell<(PathBuf, bool)> = RefCell::default();
    }

    /// Nobody waits for a disk: the words are in the field before History, its
    /// sound or the numbers are written. Until they are, the sound that was
    /// recorded is still on the disk, so a crash in between loses nothing. And
    /// words that did not land say truthfully whether History has them.
    #[test]
    fn the_words_land_before_anything_is_written() {
        let root = fresh_root("land-first");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25; 32_000];
        let said = |dictation: &Dictation, files: &mut Option<TakeFiles>| {
            dictation.process_and_deliver_recognized(
                "Ship it Friday.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                files,
            )
        };

        dictation.delivery = typing(|_, _| {
            AT_THE_PASTE.with_borrow_mut(|(root, is_written)| {
                *is_written = root.join("History").exists() || root.join("stats.json").exists();
            });
            Ok(())
        });
        AT_THE_PASTE.set((root.clone(), true));
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(said(&dictation, &mut files), Outcome::Inserted);
        assert!(!AT_THE_PASTE.take().1, "the paste waited for a file");
        assert_eq!(dictation.history().load().len(), 1);
        assert_eq!(dictation.roadmap().numbers().words, 3);
        assert!(dictation.left_behind().is_empty());

        // The thread of the key writes nothing at all once somebody else does.
        let (line, landed) = std::sync::mpsc::channel();
        dictation.write_with(move |one| line.send(one).unwrap());
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(said(&dictation, &mut files), Outcome::Inserted);
        assert_eq!(dictation.history().load().len(), 1);
        assert_eq!(dictation.roadmap().numbers().words, 3);
        assert_eq!(dictation.left_behind().len(), 1, "the sound is still here");
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Ship it Friday.")
        );
        dictation.write_landed(landed.recv().unwrap());
        assert_eq!(dictation.history().load().len(), 2);
        assert_eq!(dictation.roadmap().numbers().words, 6);
        assert!(dictation.left_behind().is_empty());

        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        assert_eq!(said(&dictation, &mut files), Outcome::WordsWait);
        assert_eq!(dictation.history().load().len(), 3);
        assert!(!dictation.waiting().unwrap().kept_nowhere_else);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Without an engine to ask, only a real silence is one: -54 dBFS at most.
    #[test]
    fn a_whispered_end_is_not_a_silent_one() {
        let dictation = dictation_delivering(typing(pastes));
        let mut sound = vec![0.25; 48_000];
        sound.extend([0.001; 48_000]);
        assert!(dictation.is_silent_after(&sound, 48_000, 48_000));
        assert!(!dictation.is_silent_after(&sound, 48_000, 40_000));
        assert!(!dictation.is_silent_after(&sound, 48_000, 0));
        sound.extend([0.003; 4_800]);
        assert!(!dictation.is_silent_after(&sound, 48_000, 48_000));
    }

    /// Only a long still end is kept from the engine: not the pause before the
    /// key goes up, not one with a whisper in it, and never a whole whisper.
    #[test]
    fn a_long_silent_end_is_not_written_down() {
        let dictation = dictation_delivering(typing(pastes));
        let take = |ends: &[(f32, usize)]| -> Vec<f32> {
            let parts = ends.iter().map(|&(level, count)| vec![level; count]);
            parts.collect::<Vec<_>>().concat()
        };
        let heard = |sound: &[f32]| dictation.without_silent_end(sound).len();
        assert_eq!(heard(&take(&[(0.25, 48_000), (0.001, 48_000)])), 54_400);
        assert_eq!(heard(&take(&[(0.25, 48_000), (0.001, 16_000)])), 64_000);
        let whisper = take(&[(0.25, 48_000), (0.001, 32_000), (0.003, 16_000)]);
        assert_eq!(heard(&whisper), whisper.len());
        assert_eq!(heard(&[0.01; 80_000]), 80_000);
    }

    /// The words fit on a full disk and their sound does not: the raw sound
    /// goes, now that the words have landed, and the row is written once.
    #[test]
    fn the_raw_sound_makes_room_for_the_sound_in_history() {
        let root = fresh_root("room-for-sound");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.delivery = typing(pastes);
        let mut files = Some(on_disk(&dictation, &[0.25; 16_000]));
        let id = Stamp::of(files.as_ref()).id;
        // Nothing can be written where the sound belongs.
        std::fs::create_dir_all(root.join("History").join(format!("{id}.wav"))).unwrap();

        let outcome = dictation.process_and_deliver_recognized(
            "Ship it Friday.".into(),
            vec![],
            NameCheck::TextOnly,
            VoiceRoute::Conditioned,
            &[0.25; 16_000],
            None,
            false,
            None,
            &mut files,
        );

        assert_eq!(outcome, Outcome::Inserted);
        assert!(files.is_none(), "the raw sound makes room");
        let rows = dictation.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Ship it Friday.");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Flag times say when a person spoke and for how long, so they go with
    /// the take they belong to, however it leaves. A meeting's flags are kept
    /// under the same roof and stay.
    #[test]
    fn retention_takes_a_takes_flag_times_with_it() {
        use crate::preferences::Retention;

        let root = fresh_root("retention-flags");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let roadmap = dictation.roadmap();
        let prefs = dictation.preferences().get();
        let keep = |id: &str, age_secs: f64| {
            let now = ramble_history::ReferenceDate::now();
            dictation
                .history()
                .record(
                    "Ship it Friday.",
                    None,
                    ramble_history::KEEP_ALL,
                    ramble_history::ReferenceDate(now.0 - age_secs),
                    id.into(),
                )
                .unwrap();
        };
        for id in ["old", "older", "new", "a-meeting"] {
            roadmap.add_moment_flag(&prefs, id, 5_000, None).unwrap();
        }
        let flagged = |id: &str| !roadmap.get_moment_flags(id).is_empty();

        // The setting itself.
        keep("older", 9.0 * 86_400.0);
        keep("new", 60.0);
        dictation
            .preferences()
            .update(|p| p.keep_dictations = Retention::Days7)
            .unwrap();
        dictation.apply_retention().unwrap();
        assert!(!flagged("older"));
        assert!(flagged("new") && flagged("a-meeting"));

        // The next take prunes too.
        keep("old", 8.0 * 86_400.0);
        remember(&dictation, "Bring the contract.", &[0.0; 1_600]);
        assert_eq!(dictation.history().load().len(), 2);
        assert!(!flagged("old"));
        assert!(flagged("new") && flagged("a-meeting"));

        dictation
            .preferences()
            .update(|p| p.keep_dictations = Retention::Never)
            .unwrap();
        dictation.apply_retention().unwrap();
        assert!(!flagged("new"));
        assert!(flagged("a-meeting"));

        let _ = std::fs::remove_dir_all(&root);
    }

    /// A held key with a silent microphone must read as no audio, not as a
    /// take as long as the hold.
    #[test]
    fn a_microphone_that_gave_nothing_reads_as_nothing() {
        assert_eq!(recorded_duration(0, 48_000), std::time::Duration::ZERO);
        assert_eq!(
            recorded_duration(48_000, 48_000),
            std::time::Duration::from_secs(1)
        );
        // A device that reported no rate cannot divide; zero, not a panic.
        assert_eq!(recorded_duration(1_000, 0), std::time::Duration::ZERO);
    }

    #[test]
    fn the_models_root_is_per_platform_and_absolute() {
        let root = models_root().expect("a home directory must resolve");
        assert!(root.is_absolute(), "{}", root.display());
        assert!(
            root.to_string_lossy().to_lowercase().contains("openramble"),
            "{}",
            root.display()
        );
    }

    /// A Mac running both apps must share one model download, not keep two.
    #[cfg(target_os = "macos")]
    #[test]
    fn macos_uses_the_same_location_as_the_swift_app() {
        let root = models_root().unwrap();
        assert!(
            root.ends_with("Library/Application Support/OpenRamble/Models"),
            "{}",
            root.display()
        );
    }

    /// The same override the Mac app uses, so a debug launch cannot touch a
    /// person's real install.
    ///
    /// Handed in rather than set on the process: the version of this test that
    /// used `set_var` broke a different test depending on which thread ran
    /// first, and did it only on Linux.
    #[test]
    fn an_explicit_support_root_is_honoured_for_isolated_runs() {
        assert_eq!(
            models_root_from(
                Some("/tmp/isolated-run".into()),
                None,
                None,
                PathBuf::from("/home/someone")
            ),
            PathBuf::from("/tmp/isolated-run/Models")
        );
    }

    #[test]
    fn without_an_override_the_location_is_under_the_home_directory() {
        let root = models_root_from(None, None, None, PathBuf::from("/home/someone"));
        assert!(root.starts_with("/home/someone"), "{}", root.display());
        assert!(
            root.to_string_lossy().to_lowercase().contains("openramble"),
            "{}",
            root.display()
        );
    }

    /// The words a person typed in are never written over because the file they
    /// are in could not be read.
    #[test]
    fn a_dictionary_that_cannot_be_read_is_never_written_over() {
        let root = std::env::temp_dir().join(format!("openramble-unread-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let file = root.join("dictionary.json");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let word = |id: &str| {
            [ramble_text::dictionary::DictionaryReplacement::new(
                id, "vai", "Wai",
            )]
        };

        // Locked for a moment. A folder in its place fails in the same way.
        std::fs::create_dir(&file).unwrap();
        assert!(dictation.set_personal_entries(&word("a")).is_err());
        assert!(file.is_dir());
        std::fs::remove_dir(&file).unwrap();

        // Damaged: it stays where it is, and is kept beside the new one.
        std::fs::write(&file, "[{\"id\":\"b").unwrap();
        assert!(dictation.read_personal_terms().is_none());
        assert_eq!(std::fs::read(&file).unwrap(), b"[{\"id\":\"b");
        assert!(crate::roadmap::damaged_files().contains(&"notice.dictionaryDamaged"));
        dictation.set_personal_entries(&word("c")).unwrap();
        assert_eq!(dictation.read_personal_terms().unwrap()[0].id, "c");
        let aside = std::fs::read_dir(&root)
            .unwrap()
            .map(|file| file.unwrap().path())
            .find(|path| path.to_string_lossy().contains("dictionary.damaged-"))
            .expect("the damaged file is there");
        assert_eq!(std::fs::read(aside).unwrap(), b"[{\"id\":\"b");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The window asks for the devices while the dictionary changes, and must
    /// not stand still for as long as the engine is busy.
    #[test]
    fn a_change_of_the_dictionary_does_not_wait_for_the_engine() {
        let root = fresh_root("busy-engine");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let word = ramble_text::dictionary::DictionaryReplacement::new("a", "wai wai", "WaiWai");
        let busy = dictation.engine.lock().unwrap();
        std::thread::scope(|scope| {
            let (done, is_done) = std::sync::mpsc::channel();
            let dictation = &dictation;
            scope.spawn(move || {
                dictation.set_personal_entries(&[word]).unwrap();
                done.send(()).unwrap();
            });
            let waited = is_done.recv_timeout(std::time::Duration::from_secs(20));
            drop(busy);
            assert!(waited.is_ok(), "it waited for the engine");
        });
        let taught = dictation.vocabulary.lock().unwrap().clone();
        assert_eq!(taught.words, ["WaiWai"]);
        // Both ends of the entry stay as the engine hears them.
        let forms = ["wai wai", "WaiWai"].map(|form| (form.to_string(), true));
        assert_eq!(taught.forms, forms);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn portable_dictionary_envelope_loads_personal_terms() {
        let root = std::env::temp_dir().join(format!(
            "openramble-portable-dict-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let json = r#"{
            "openRambleDictionary": 1,
            "replacements": [
                {"spoken": "open ramble", "written": "OpenRamble"},
                {"spoken": "wai", "written": "WaiWai", "inflects": false, "noAcousticBoost": true}
            ]
        }"#;
        std::fs::write(root.join("dictionary.json"), json).unwrap();

        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let terms = dictation.personal_terms();
        assert_eq!(terms.len(), 2);
        assert_eq!(terms[0].written, "OpenRamble");
        assert!(terms[0].inflects);
        assert_eq!(terms[1].written, "WaiWai");
        assert!(!terms[1].inflects);
        assert!(terms[1].no_acoustic_boost);

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Release starts the clock of a pause that is being heard, without waiting
    /// for it, and its answer stops it. One heard before costs nothing.
    #[test]
    fn a_pause_is_charged_only_from_release_to_its_answer() {
        use std::time::Duration;
        for listening in [true, false] {
            let dictation = dictation_delivering(typing(pastes));
            let (begins, begun) = std::sync::mpsc::channel();
            let (release, released) = std::sync::mpsc::channel::<()>();
            let (stream, mut send) =
                StreamedTake::start(16_000, dictation.live.begin(), move |_, what, _| {
                    if what != crate::stream::ListenFor::Whole {
                        begins.send(()).unwrap();
                        let _ = released.recv_timeout(Duration::from_secs(20));
                    }
                    let words = [("Мы", 100), ("хотели.", 500), ("Поехать", 4_100)];
                    Ok(Answer {
                        recognized: ramble_engine::Recognized {
                            text: "Мы хотели. Поехать".into(),
                            words: words
                                .map(|(text, start_ms)| ramble_engine::Word {
                                    text: text.into(),
                                    start_ms,
                                    end_ms: start_ms + 300,
                                })
                                .into(),
                            ..Default::default()
                        },
                        review: None,
                        run: 0,
                    })
                });
            let samples = [vec![0.3; 16_000], vec![0.0; 48_000], vec![0.3; 16_000]].concat();
            send(crate::stream::Piece::MaybeLast(samples.clone()));
            drop(send);
            begun.recv_timeout(Duration::from_secs(20)).unwrap();
            let pauses = stream.pauses();
            if !listening {
                release.send(()).unwrap();
                drop(pauses.lock().unwrap());
            }
            *dictation.stream.lock().unwrap() = Some(stream);
            dictation.record_with(Capture::that_heard(&samples));
            let _ended = dictation.end(Duration::from_secs(5), None);
            let answered = Duration::from_millis(70);
            std::thread::sleep(answered);
            if listening {
                release.send(()).unwrap();
            }
            let waited = pauses.lock().unwrap().waited;
            assert_eq!(waited >= answered, listening, "{waited:?}");
            assert_eq!(waited.is_zero(), !listening, "{waited:?}");
        }
    }

    #[test]
    fn crowd_pause_requires_continuous_speech_and_no_owner_turn() {
        let features = [0.06, 0.04, -0.1, 1.0].repeat(100);
        let speech = || {
            let mut p = vec![0.86; 100];
            p[..25].fill(0.999);
            Some(p)
        };
        assert!(crowd_pause(&features, 7200, speech));
        assert!(!crowd_pause(&features, 3200, || panic!("brief turn")));
        assert!(!crowd_pause(&features[..120], 2300, || panic!(
            "short reply"
        )));
        assert!(!crowd_pause(&features, 7200, || None));
        assert!(!crowd_pause(&features, 7200, || Some(vec![0.999; 100])));
        assert!(!crowd_pause(&features, 7200, || Some(vec![0.65; 100])));
        assert!(!crowd_pause(&features, 7200, || Some(vec![0.94; 30])));
        for k in [0, 1] {
            for start in [0, 45, 92] {
                let mut owner = features.clone();
                for t in start..start + 8 {
                    owner[4 * t + k] = 0.38;
                }
                assert!(!crowd_pause(&owner, 7200, || panic!("owner turn")));
            }
        }
        let mut dynamic = features.clone();
        for t in 0..50 {
            dynamic[4 * t + 2] = -0.8;
        }
        assert!(!crowd_pause(&dynamic, 7200, speech));
    }

    #[test]
    fn voice_lock_keeps_no_draft_when_the_second_reader_also_refuses() {
        let root = fresh_root("stranger-second");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let cleaner = cleaner::CleanedOutcome::none();
        let chain = ChainContext {
            released: std::time::Instant::now(),
            waiting_since_ms: 0,
            deadline: ramble_core::chain::TakeDeadline::new(0, false),
            take_policy: ramble_core::slow_machine::TakeChainPolicy::for_take(
                ramble_core::slow_machine::ChainTier::Full,
                true,
            ),
            early_english: None,
            plain_text: "проверим завтра",
            plain_words: &[],
            plain_route: VoiceRoute::StrangerAlone,
            cleaner_outcome: &cleaner,
        };
        dictation.process_and_deliver_recognized_with_chain(
            chain.plain_text.into(),
            vec![],
            NameCheck::TextOnly,
            VoiceRoute::Review,
            &[0.2; 32_000],
            None,
            false,
            false,
            None,
            &mut None,
            std::time::Duration::ZERO,
            &mut None,
            Some(chain),
        );
        let row = dictation.history().load().remove(0);
        assert!(row.text.is_empty() && row.voice_lock_suppressed);
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn voice_lock_recognized_on_a_retry_stays_locked() {
        let root = fresh_root("stranger-retry");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = vec![0.25; 32_000];
        dictation.failed("stopped".into(), &sound, 16_000, &mut None);
        let row = dictation.history().load().remove(0);
        let locked = |_: &[f32]| Ok((String::new(), String::new(), true));
        assert_eq!(dictation.retry_failed_with(&row.id, locked), Ok(false));
        let after = dictation.history().load().remove(0);
        assert!(after.text.is_empty() && after.voice_lock_suppressed);
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn voice_lock_survives_a_crash_while_only_the_unfinished_file_exists() {
        let root = fresh_root("stranger-crash");
        let first = dictation_keeping_history_in(root.join("History"), &root);
        keep_nothing(&first);
        let sound = vec![0.25; 32_000];
        let mut files = Some(on_disk(&first, &sound));
        first.keep_wordless_for_retry(&sound, &[], &mut files, true, None);
        let next = dictation_keeping_history_in(root.join("History"), &root);
        assert!(next.bring_back(next.left_behind()));
        let row = next.held().list().remove(0);
        assert!(row.text.is_empty() && row.voice_lock_suppressed);
        assert!(next.held().delete(&row.id));
        assert!(next.left_behind().is_empty());
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn voice_lock_keeps_only_sound_until_an_explicit_retry() {
        for never in [false, true] {
            let root = fresh_root(if never {
                "stranger-held"
            } else {
                "stranger-kept"
            });
            let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
            if never {
                keep_nothing(&dictation);
            }
            dictation.stand_in = Some(StandIn {
                hears: Box::new(|| Capture::that_heard(&[])),
                writes: Box::new(|_| "we meet tomorrow".into()),
            });
            let sound = vec![0.25; 32_000];
            dictation.process_and_deliver_recognized(
                "we meet tomorrow".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::StrangerAlone,
                &sound,
                None,
                false,
                None,
                &mut None,
            );
            let row = || {
                if never {
                    dictation.held().list().remove(0)
                } else {
                    dictation.history().load().remove(0)
                }
            };
            let before = row();
            assert!(before.text.is_empty() && before.voice_lock_suppressed);
            assert!(dictation.waiting().is_none() && dictation.last_dictation_text().is_none());
            assert_eq!(dictation.sound(&before.id).unwrap().seconds(), 2.0);
            dictation.retry_all_failed(false, || panic!("startup must not unlock a take"));
            dictation.retry_all_failed(true, || panic!("a model update must not unlock a take"));
            assert_eq!(row(), before);
            assert_eq!(dictation.retry_failed(&before.id), Ok(true));
            let after = row();
            assert_eq!(after.id, before.id);
            assert!(!after.voice_lock_suppressed);
            assert_eq!(after.text, "We meet tomorrow");
            let _ = std::fs::remove_dir_all(root);
        }
    }

    #[test]
    fn voice_lock_suppresses_stranger_without_pasting_and_keeps_in_history() {
        use ramble_core::voice_lock::{VoiceEmbedder, EMBEDDING_DIMENSION, SAMPLE_RATE};

        struct SpeakerEmbedder;
        impl VoiceEmbedder for SpeakerEmbedder {
            fn is_available(&self) -> bool {
                true
            }
            fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
                let mut crossings = 0usize;
                for w in samples.windows(2) {
                    if (w[0] >= 0.0) != (w[1] >= 0.0) {
                        crossings += 1;
                    }
                }
                let hz = (crossings as f64 / 2.0) / (samples.len() as f64 / f64::from(SAMPLE_RATE));
                let mut v = vec![0.0_f32; EMBEDDING_DIMENSION];
                v[if hz < 220.0 { 0 } else { 1 }] = 1.0;
                Some(v)
            }
        }

        let tone = |dur: f64, hz: f64| -> Vec<f32> {
            let n = (dur * f64::from(SAMPLE_RATE)) as usize;
            let two_pi = 2.0 * std::f64::consts::PI;
            (0..n)
                .map(|i| {
                    let t = i as f64 / f64::from(SAMPLE_RATE);
                    0.2 * (0.75 * (two_pi * hz * t).sin() + 0.25 * (two_pi * hz * 2.0 * t).sin())
                        as f32
                })
                .collect()
        };

        let root = std::env::temp_dir().join(format!(
            "openramble-dictation-vl-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();

        let voice_lock = Arc::new(VoiceLockService::with_embedder(
            &root,
            Arc::new(SpeakerEmbedder),
        ));
        voice_lock.set_enabled(true).unwrap();

        let user_audio = tone(4.2, 150.0);
        for _ in 0..3 {
            voice_lock.evaluate_take_sync(&user_audio, Some("mic-A"));
        }
        assert!(voice_lock.requires_match());

        // Stranger clip must NOT invoke paste, but MUST archive in History.
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.voice_lock = Arc::clone(&voice_lock);
        dictation.delivery = Delivery {
            paste: |words, _| must_not_paste(words),
            copy: must_not_paste,
            types_for_you: true,
        };
        let stranger_audio = tone(2.5, 290.0);
        let outcome = dictation.deliver_after_voice_lock(
            "Can I get a latte?".into(),
            &stranger_audio,
            Some("mic-A"),
            false,
        );
        assert_eq!(outcome, Outcome::VoiceLocked);
        assert_eq!(dictation.history().load().len(), 1);
        assert_eq!(dictation.history().load()[0].text, "Can I get a latte?");
        assert!(dictation.history().load()[0].voice_lock_suppressed);

        // Speaker manifest parses and installs where OreSpeakerEmbedder looks.
        let speaker = Manifest::parse(SPEAKER_MANIFEST).expect("speaker manifest parses");
        assert_eq!(speaker.total_byte_count(), 7_243_904);
        let fresh = dictation_keeping_history_in(root.join("HistoryFresh"), &root);
        assert_eq!(
            fresh.download_byte_count(),
            fresh.store().manifest.total_byte_count() + speaker.total_byte_count(),
            "download_byte_count includes speaker weights before speaker model is installed"
        );
        assert_eq!(
            dictation.download_byte_count(),
            dictation.store().manifest.total_byte_count(),
            "download_byte_count omits speaker weights once speaker model is ready"
        );
        let installed_weight = dictation
            .speaker_store()
            .layout
            .destination(
                &speaker.files[0],
                &dictation.speaker_store().engine_directory(),
            )
            .unwrap();
        std::fs::create_dir_all(installed_weight.parent().unwrap()).unwrap();
        std::fs::write(&installed_weight, vec![0_u8; 7_243_904]).unwrap();
        let probe = crate::voice_lock::OreSpeakerEmbedder::from_models_root(root.join("Models"));
        assert_eq!(
            probe.model_file_path().as_deref(),
            Some(installed_weight.as_path())
        );

        // User clip pastes normally.
        dictation.delivery = typing(pastes);
        let kept = dictation.deliver_after_voice_lock(
            "Ship the release.".into(),
            &user_audio,
            Some("mic-A"),
            false,
        );
        assert_eq!(kept, Outcome::Inserted);

        // When in-encoder TS-FastConformer conditioning already ran
        // (`used_speaker_conditioning == true`), post-hoc Voice Lock deletion
        // MUST be bypassed even if the post-hoc embedder would score low.
        let mut conditioned_dictation = dictation_keeping_history_in(root.join("History2"), &root);
        conditioned_dictation.voice_lock = Arc::clone(&voice_lock);
        conditioned_dictation.delivery = typing(pastes);
        let bypassed = conditioned_dictation.process_and_deliver_recognized(
            "Ship the release.".into(),
            vec![TimedWordSpan {
                text: "Ship".into(),
                start_ms: 0,
                end_ms: 500,
            }],
            NameCheck::TextOnly,
            VoiceRoute::Conditioned,
            &stranger_audio,
            Some("mic-A"),
            false,
            None,
            &mut None,
        );
        assert_eq!(bypassed, Outcome::Inserted);

        // A whole-take hold bypasses deletion too. Nothing is pasted or copied,
        // and History has every word.
        let mut review = dictation_keeping_history_in(root.join("Review"), &root);
        review.delivery = Delivery {
            paste: |words, _| must_not_paste(words),
            copy: must_not_paste,
            types_for_you: true,
        };
        let held = review.process_and_deliver_recognized(
            "Keep the middle and the end.".into(),
            vec![],
            NameCheck::OnTake,
            VoiceRoute::Review,
            &stranger_audio,
            Some("mic-A"),
            false,
            None,
            &mut None,
        );
        assert_eq!(held, Outcome::VoiceLocked);
        assert_eq!(
            review.history().load()[0].text,
            "Keep the middle and the end."
        );
        assert!(review.history().load()[0].voice_lock_suppressed);

        // Without in-encoder conditioning (`used_speaker_conditioning == false`),
        // legacy post-hoc Voice Lock still suppresses the stranger take.
        let mut unconditioned_dictation =
            dictation_keeping_history_in(root.join("History3"), &root);
        unconditioned_dictation.voice_lock = Arc::clone(&voice_lock);
        unconditioned_dictation.delivery = Delivery {
            paste: |words, _| must_not_paste(words),
            copy: must_not_paste,
            types_for_you: true,
        };
        let suppressed = unconditioned_dictation.process_and_deliver_recognized(
            "Can I get a latte?".into(),
            vec![TimedWordSpan {
                text: "latte".into(),
                start_ms: 0,
                end_ms: 500,
            }],
            NameCheck::TextOnly,
            VoiceRoute::WordFilter,
            &stranger_audio,
            Some("mic-A"),
            false,
            None,
            &mut None,
        );
        assert_eq!(suppressed, Outcome::VoiceLocked);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_pause_in_a_streamed_take_keeps_the_names_written_from_text() {
        let root = fresh_root("streamed-names");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.pipeline.lock().unwrap().context.use_built_in_pack = true;
        dictation.pipeline.lock().unwrap().replacements =
            vec![ramble_text::dictionary::DictionaryReplacement::new(
                "1", "Smurfit", "Smurfit",
            )];
        let mut samples = vec![0.2; 17 * 16_000];
        samples[16_000..48_000].fill(0.0);
        let (heard, again) = std::sync::mpsc::channel();
        let (stream, mut send) =
            StreamedTake::start(16_000, dictation.live.begin(), move |s, _, _| {
                let (text, starts) = if s.len() == 17 * 16_000 {
                    (
                        "План готов. Мы открыли квен и смерфит вместе.",
                        vec![100, 500, 3100, 3900, 5000, 5500, 6100, 6900],
                    )
                } else {
                    heard.send(()).unwrap();
                    ("готов. Мы", vec![500, 1600])
                };
                Ok(Answer {
                    recognized: ramble_engine::Recognized {
                        text: text.into(),
                        words: text
                            .split_whitespace()
                            .zip(starts)
                            .map(|(word, start_ms)| ramble_engine::Word {
                                text: word.into(),
                                start_ms,
                                end_ms: start_ms + 300,
                            })
                            .collect(),
                        ..Default::default()
                    },
                    review: None,
                    run: 0,
                })
            });
        dictation.record_with(Capture::that_heard(&samples));
        send(crate::stream::Piece::Finished(samples));
        drop(send);
        again
            .recv_timeout(std::time::Duration::from_secs(2))
            .unwrap();
        *dictation.stream.lock().unwrap() = Some(stream);
        assert_eq!(
            dictation.finish(std::time::Duration::from_secs(17), None),
            Outcome::Inserted
        );
        let rows = dictation.history().load();
        let _ = std::fs::remove_dir_all(&root);
        assert_eq!(
            rows[0].text,
            "План готов. Мы открыли Qwen и Smurfit вместе."
        );
    }

    #[test]
    fn committed_streamed_segments_are_discarded_when_voice_lock_changes_mid_take() {
        let root = fresh_root("audience-change");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.2; 6 * 16_000])),
            writes: Box::new(|_| "Whole take with everyone speaking.".into()),
        });
        dictation.voice_lock().set_enabled(true).unwrap();

        let samples = vec![0.2; 6 * 16_000];
        let (committed, done) = std::sync::mpsc::channel();
        let (stream, mut send) =
            StreamedTake::start(16_000, dictation.live.begin(), move |_, _, _| {
                committed.send(()).unwrap();
                // Committed while Voice Lock was on: dropped the words as another voice.
                Ok(Answer {
                    recognized: ramble_engine::Recognized {
                        text: String::new(),
                        words: Vec::new(),
                        truncated: false,
                        used_speaker_conditioning: true,
                    },
                    review: None,
                    run: 0,
                })
            });
        dictation.record_with(Capture::that_heard(&samples));
        send(crate::stream::Piece::Finished(samples));
        drop(send);
        done.recv_timeout(std::time::Duration::from_secs(2))
            .unwrap();
        *dictation.stream.lock().unwrap() = Some(stream);

        // Turn Voice Lock off before the take finishes.
        dictation.voice_lock().set_enabled(false).unwrap();

        assert_eq!(
            dictation.finish(std::time::Duration::from_secs(6), None),
            Outcome::Inserted,
            "changing Voice Lock mid-take must discard earlier committed segments and run whole-take recognition"
        );
        let rows = dictation.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Whole take with everyone speaking.");

        // Also check explicit audience_changed(): cancels active stream and stops live preview words.
        let heard_rx = dictation.live().listen();
        let live_take = dictation.live.begin();
        live_take.hear("Stranger words");
        let preview = heard_rx.recv().unwrap();
        assert_eq!(
            dictation.live_words(&preview).as_deref(),
            Some("Stranger words")
        );
        let (stream2, _send2) = StreamedTake::start(16_000, live_take, |_, _, _| unreachable!());
        *dictation.stream.lock().unwrap() = Some(stream2);
        dictation.audience_changed();
        assert!(dictation.stream.lock().unwrap().is_none());
        assert_eq!(dictation.live_words(&preview), None);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn an_exact_personal_rule_still_applies_after_a_second_listen() {
        let root = fresh_root("taught-at-pause");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let mut entry =
            ramble_text::dictionary::DictionaryReplacement::new("1", "рейкост", "Raycast");
        entry.no_acoustic_boost = true;
        dictation.set_personal_entries(&[entry]).unwrap();
        let taught = dictation.vocabulary.lock().unwrap().clone();
        assert!(taught.words.is_empty());
        assert!(taught.forms.iter().any(|(word, _)| word == "рейкост"));
        let text = "Мы хотели открыть рейкост.";
        let words = text
            .split_whitespace()
            .zip([100, 500, 3100, 3800])
            .map(|(word, start_ms)| TimedWordSpan {
                text: word.into(),
                start_ms,
                end_ms: start_ms + 300,
            })
            .collect();
        let outcome = dictation.process_and_deliver_recognized(
            text.into(),
            words,
            NameCheck::AfterPause,
            VoiceRoute::Conditioned,
            &[0.1; 80_000],
            None,
            false,
            None,
            &mut None,
        );
        assert_eq!(outcome, Outcome::Inserted);
        let rows = dictation.history().load();
        assert_eq!(rows[0].text, "Мы хотели открыть Raycast.");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_second_listen_cannot_turn_a_word_into_an_unverified_name() {
        let root = fresh_root("pause-name");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.pipeline.lock().unwrap().replacements =
            vec![ramble_text::dictionary::DictionaryReplacement::new(
                "1", "Raycast", "Raycast",
            )];
        let text = "Мы хотели открыть рейкост.";
        let words = text
            .split_whitespace()
            .enumerate()
            .map(|(i, word)| TimedWordSpan {
                text: word.into(),
                start_ms: i as i64 * 300,
                end_ms: (i as i64 + 1) * 300,
            })
            .collect();
        let outcome = dictation.process_and_deliver_recognized(
            text.into(),
            words,
            NameCheck::AfterPause,
            VoiceRoute::Conditioned,
            &[0.1; 32_000],
            None,
            false,
            None,
            &mut None,
        );
        assert_eq!(outcome, Outcome::Inserted);
        let rows = dictation.history().load();
        let _ = std::fs::remove_dir_all(&root);
        assert_eq!(rows[0].text, text);
    }

    #[test]
    fn the_writing_style_and_the_numbers_go_through_the_whole_dictation() {
        let root = std::env::temp_dir().join(format!(
            "openramble-dictation-roadmap-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();

        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation
            .preferences()
            .update(|p| p.tone_profile = crate::preferences::ToneProfileChoice::Casual)
            .unwrap();

        let samples = vec![0.1_f32; 32_000];
        let outcome = dictation.process_and_deliver_recognized(
            "Sounds good to me.".into(),
            vec![],
            NameCheck::TextOnly,
            VoiceRoute::Conditioned,
            &samples,
            None,
            false,
            None,
            &mut None,
        );
        assert_eq!(outcome, Outcome::Inserted);
        let rows = dictation.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Sounds good to me");
        assert_eq!(dictation.roadmap().numbers().words, 4);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn per_app_tone_profile_auto_and_overrides_apply_from_foreground_target() {
        let root = std::env::temp_dir().join(format!(
            "openramble-dictation-app-tone-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();

        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation
            .preferences()
            .update(|p| {
                p.tone_profile = crate::preferences::ToneProfileChoice::Auto;
                p.tone_app_overrides
                    .insert("slack".into(), crate::preferences::ToneProfileChoice::Prose);
                p.tone_app_overrides.insert(
                    "obsidian".into(),
                    crate::preferences::ToneProfileChoice::Literal,
                );
            })
            .unwrap();

        let samples = vec![0.1_f32; 16_000];

        // Auto -> Casual for messaging app (Discord)
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Sounds good to me.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &samples,
                None,
                false,
                Some(Target::for_app_id("discord")),
                &mut None,
            ),
            Outcome::Inserted
        );
        assert_eq!(dictation.history().load()[0].text, "Sounds good to me");

        // Per-app override -> Prose for Slack (overrides Auto's Casual)
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "hello world. second sentence.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &samples,
                None,
                false,
                Some(Target::for_app_id("Slack")),
                &mut None,
            ),
            Outcome::Inserted
        );
        assert_eq!(
            dictation.history().load()[0].text,
            "Hello world. Second sentence."
        );

        // Auto -> CodeTerminal for terminal emulator (Alacritty)
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "cargo test\n--all-targets.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &samples,
                None,
                false,
                Some(Target::for_app_id("Alacritty")),
                &mut None,
            ),
            Outcome::Inserted
        );
        assert_eq!(
            dictation.history().load()[0].text,
            "Cargo test --all-targets"
        );

        // Per-app override -> Literal for Obsidian (zero cleanup, keeps fillers & casing)
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "um, raw AS spoken.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &samples,
                None,
                false,
                Some(Target::for_app_id("obsidian")),
                &mut None,
            ),
            Outcome::Inserted
        );
        assert_eq!(dictation.history().load()[0].text, "um, raw AS spoken.");

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Two thoughts with a long pause between them are two paragraphs in a
    /// letter and one line in a terminal, where a line break can run a command.
    #[test]
    fn a_long_pause_after_a_sentence_starts_a_paragraph_where_prose_goes() {
        let root = fresh_root("paragraph");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let spoken = [("Ship", 0), ("it.", 300), ("Then", 3000), ("rest.", 3300)];
        for (app, expected) in [
            ("thunderbird", "Ship it.\n\nThen rest."),
            ("Alacritty", "Ship it. Then rest"),
            ("an unknown app", "Ship it. Then rest."),
        ] {
            dictation.process_and_deliver_recognized(
                "Ship it. Then rest.".into(),
                spoken
                    .map(|(text, start_ms)| TimedWordSpan {
                        text: text.into(),
                        start_ms,
                        end_ms: start_ms + 300,
                    })
                    .to_vec(),
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &[0.1; 16_000],
                None,
                false,
                Some(Target::for_app_id(app)),
                &mut None,
            );
            assert_eq!(dictation.history().load()[0].text, expected, "{app}");
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn media_auto_pause_resumes_paused_players_on_cancel() {
        use crate::adapters::media::{MediaBackend, MediaPauseController};

        struct SpyMedia {
            resumed: Mutex<Vec<Vec<String>>>,
        }
        impl MediaBackend for SpyMedia {
            fn pause_playing(&self) -> Vec<String> {
                vec!["spotify".into()]
            }
            fn resume_players(&self, players: &[String]) {
                self.resumed.lock().unwrap().push(players.to_vec());
            }
        }

        let spy = Arc::new(SpyMedia {
            resumed: Mutex::new(Vec::new()),
        });
        let mut dictation = dictation_delivering(typing(pastes));
        dictation.media = MediaPauseController::with_backend(Arc::clone(&spy) as _);

        dictation.media.on_recording_start(Wishes {
            pause: true,
            quieter: false,
        });
        dictation.media.settle();
        dictation.cancel();
        dictation.media.settle();
        assert_eq!(
            *spy.resumed.lock().unwrap(),
            vec![vec!["spotify".to_string()]]
        );
    }

    /// What was deleted is gone from every place at once and comes back to every
    /// place, and then really goes: the row, the sound, the flags, and the words
    /// in the tray.
    #[test]
    fn a_deleted_dictation_is_nowhere_and_undo_brings_it_back() {
        let root = fresh_root("just-deleted");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let flag = crate::roadmap::new_moment_flag(100, None);
        for (text, flags) in [("Call Anna.", vec![flag]), ("Ship it.", vec![])] {
            let stored =
                dictation.remember_marked(Stamp::now(), text, &[0.25; 8_000], false, &flags);
            assert!(stored.unwrap());
        }
        let sound = (&[0.25_f32; 48_000][..], 48_000);
        dictation.hold(Stamp::now(), "", false, sound, &mut None);
        let texts = || {
            let rows = dictation.rows().into_iter();
            rows.map(|(row, held)| (row.text, held)).collect::<Vec<_>>()
        };
        let all = [("", true), ("Ship it.", false), ("Call Anna.", false)]
            .map(|(text, held)| (text.to_string(), held));
        assert_eq!(texts(), all);
        {
            let sounds = dictation.history().sounds();
            let mut look = dictation.look_at_sounds(&sounds);
            let rows = dictation.rows().into_iter();
            let lengths: Vec<_> = rows
                .map(|(row, held)| dictation.seconds(&row, held, &mut look))
                .collect();
            assert_eq!(lengths, [Some(1.0), Some(0.5), Some(0.5)]);
        }

        let ids: Vec<String> = dictation.rows().into_iter().map(|row| row.0.id).collect();
        let deleted = dictation.roadmap().just_deleted();
        deleted.hide(ids[..2].to_vec());
        assert_eq!(texts(), all[2..]);
        assert_eq!(dictation.ids(), HashSet::from([ids[2].clone()]));
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Call Anna."),
            "the tray copies nothing that was deleted"
        );
        assert!(dictation.sound(&ids[0]).is_err() && dictation.sound(&ids[1]).is_err());
        assert_eq!(dictation.history().load().len(), 2, "its files stay");

        assert_eq!(deleted.put_back(), ids[..2]);
        assert_eq!(texts(), all);
        assert_eq!(dictation.last_dictation_text().as_deref(), Some("Ship it."));

        let ids: Vec<&str> = ids.iter().map(String::as_str).collect();
        dictation.delete(&ids).unwrap();
        assert!(dictation.rows().is_empty() && dictation.history().sounds().is_empty());
        assert!(dictation.roadmap().get_moment_flags(ids[2]).is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Words said to go on with a dictation that was deleted meanwhile are not
    /// lost with it: they are a dictation of their own.
    #[test]
    fn a_deleted_dictation_takes_no_more_words() {
        let root = fresh_root("continue-deleted");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25; 8_000];
        dictation
            .remember_marked(Stamp::now(), "Ship it.", &sound, false, &[])
            .unwrap();
        let first = dictation.rows().remove(0).0.id;
        let go_on = |words: &str| {
            let continuing = Continuing {
                entry_id: first.clone(),
                began: ReferenceDate::now(),
            };
            let words = words.to_string();
            let stamp = Stamp::now();
            dictation
                .keep_window_take(stamp, "", words, &sound, false, &[], Some(&continuing))
                .unwrap();
        };
        dictation.roadmap().just_deleted().hide(vec![first.clone()]);
        go_on("On Friday.");
        let texts = |rows: Vec<(HistoryEntry, bool)>| -> Vec<String> {
            rows.into_iter().map(|(row, _)| row.text).collect()
        };
        assert_eq!(texts(dictation.rows()), ["On Friday."]);
        dictation.roadmap().just_deleted().put_back();
        assert_eq!(texts(dictation.rows()), ["On Friday.", "Ship it."]);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A name that stands in two dictations is written the same way in the
    /// next, and a deleted history is a forgotten name.
    #[test]
    fn a_name_keeps_the_spelling_it_had_in_the_history() {
        let root = fresh_root("own-names");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25; 8_000];
        let keep = |words: &str, stranger: bool| {
            dictation
                .remember_marked(Stamp::now(), words, &sound, stranger, &[])
                .unwrap();
        };
        let written = || {
            let pipeline = dictation.pipeline_for_current_prefs(None);
            pipeline.process("сборка упала в битрайз").text
        };
        let vocabulary = || dictation.vocabulary.lock().unwrap().clone();
        keep("Открой Bitrise сейчас.", false);
        keep("Чужой Bitrise молчит.", true);
        assert_eq!(written(), "Сборка упала в битрайз");
        assert!(vocabulary().forms.is_empty());
        keep("Упал Bitrise ночью.", false);
        assert_eq!(written(), "Сборка упала в Bitrise");
        assert_eq!(vocabulary().forms, [("битрайз".into(), true)]);
        assert!(vocabulary().words.is_empty());
        dictation.delete_all().unwrap();
        assert_eq!(written(), "Сборка упала в битрайз");
        assert!(vocabulary().forms.is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The window shows words while they are said, cleaned like the final ones,
    /// and none where it covers them.
    #[test]
    fn live_words_are_cleaned_and_covered_ones_are_not_sent() {
        let root = fresh_root("live-words");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        let heard = dictation.live().listen();
        let take = dictation.live().begin();
        take.hear("Um, ship it on Friday.");
        let heard = heard.recv().unwrap();
        let shown = dictation.live_words(&heard).unwrap();
        let raw = "Um, ship it on Friday.";
        assert_eq!(
            shown,
            dictation.pipeline_for_current_prefs(None).process(raw).text
        );
        assert!(!shown.contains("Um"), "{shown}");
        assert!(dictation.show_pieces().is_some());

        let cover = |cover| {
            let kept = dictation.preferences().update(|p| p.cover_history = cover);
            kept.unwrap();
        };
        cover(true);
        assert_eq!(dictation.live_words(&heard), None);
        assert!(dictation.show_pieces().is_none(), "nothing is recognized");
        cover(false);
        drop(take);
        assert_eq!(dictation.live_words(&heard), None, "it is over");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// `write_game_page` uses the real `Dictation` recognition path (yielding
    /// via `engine_use.when_free`), never writes to History/stats/dictionary,
    /// and never triggers media auto-pause even when enabled in preferences.
    #[test]
    fn dictation_game_recognition_leaves_history_stats_and_media_untouched() {
        use crate::adapters::media::{MediaBackend, MediaPauseController};

        #[derive(Default)]
        struct Media(AtomicBool);
        impl MediaBackend for Media {
            fn pause_playing(&self) -> Vec<String> {
                self.0.store(true, Ordering::SeqCst);
                Vec::new()
            }

            fn resume_players(&self, _: &[String]) {
                self.0.store(true, Ordering::SeqCst);
            }
        }

        let root = fresh_root("game-privacy");
        let mut dictation = Dictation::for_tests_in(
            root.clone(),
            Delivery {
                paste: |_, _| panic!("game must never paste"),
                copy: |_| panic!("game must never touch clipboard"),
                types_for_you: true,
            },
        );
        let media = Arc::new(Media::default());
        dictation.media = MediaPauseController::with_backend(Arc::clone(&media) as _);
        dictation
            .preferences()
            .update(|p| p.media_auto_pause = true)
            .unwrap();
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[])),
            writes: Box::new(|_| "nineteen for the goose".into()),
        });

        let samples = Arc::new(vec![0.1_f32; 16_000]);
        let sound = || Some(Arc::clone(&samples));
        let (raw, cleaned) = dictation
            .write_game_page(sound, Some("mic-1"))
            .expect("write_game_page succeeds");
        assert_eq!(raw, "nineteen for the goose");
        assert!(!cleaned.is_empty());
        // The game takes the same route as writing down a whole take.
        let (heard, words, suppressed) = dictation
            .write_down(&samples, Some("mic-1"), Watch::default())
            .unwrap();
        assert!(!suppressed);
        assert_eq!((raw, cleaned), (heard, words));

        let without = dictation
            .write_without_voice(sound)
            .expect("write_without_voice succeeds");
        assert!(!without.is_empty());
        // A page that was left is not written, however long it had to wait.
        assert!(dictation.write_game_page(|| None, None).is_err());
        assert!(dictation.write_without_voice(|| None).is_err());

        dictation.media.settle();
        assert!(!media.0.load(Ordering::SeqCst));
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert!(dictation.last_dictation_text().is_none());
        assert!(dictation.waiting().is_none());
        assert_eq!(dictation.roadmap().numbers().words, 0);
        assert!(dictation.personal_terms().is_empty());
        assert!(!root.join("History").exists());
        assert!(!root.join("Takes").exists());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Delete all retires takes whose microphone is already closed — whether
    /// still being transcribed or queued in the History writer — while letting
    /// their words reach the person once and storing an open-microphone take as
    /// usual.
    #[test]
    fn delete_all_drops_closed_takes_after_delivery_and_keeps_an_open_one() {
        use std::sync::atomic::AtomicUsize;

        thread_local! {
            static DELIVERED: RefCell<Vec<String>> = RefCell::default();
        }
        fn record_paste(words: &str, _: Option<Target>) -> Result<(), InjectError> {
            DELIVERED.with_borrow_mut(|list| list.push(words.to_string()));
            Ok(())
        }

        let root = fresh_root("delete-all-closed");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.delivery = typing(record_paste);
        let step = AtomicUsize::new(0);
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(move |_| match step.fetch_add(1, Ordering::SeqCst) {
                0 => "Closed take.".into(),
                1 => "Queued take.".into(),
                2 => "Open take.".into(),
                3 => "Undelivered take.".into(),
                _ => String::new(),
            }),
        });

        // Closed microphone waiting for recognition: Delete all removes its
        // crash file at once; delivery still pastes once, and nothing stays.
        remember(&dictation, "Earlier.", &[0.25; 16_000]);
        DELIVERED.with_borrow_mut(Vec::clear);
        let closed_files = on_disk(&dictation, &[0.25; 32_000]);
        *dictation.files() = Some(closed_files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));
        let closed = dictation.end(std::time::Duration::from_secs(2), None);
        dictation.delete_all().unwrap();
        assert!(
            dictation.left_behind().is_empty(),
            "closed take keeps no recovery file after Delete all"
        );
        assert_eq!(dictation.write(closed), Outcome::Inserted);
        assert_eq!(DELIVERED.take(), ["Closed take."]);
        assert!(dictation.history().load().is_empty());
        assert!(dictation.history().sounds().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert_eq!(dictation.waiting(), None);
        assert!(dictation.left_behind().is_empty());

        // Queued History write vs an open-microphone take: Delete all drops the
        // queued take by its id and leaves the open take untouched.
        let (line, landed) = std::sync::mpsc::channel();
        dictation.write_with(move |one| line.send(one).unwrap());
        let queued_files = on_disk(&dictation, &[0.25; 32_000]);
        *dictation.files() = Some(queued_files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));
        let queued = dictation.end(std::time::Duration::from_secs(2), None);
        assert_eq!(dictation.write(queued), Outcome::Inserted);
        assert_eq!(DELIVERED.take(), ["Queued take."]);
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Queued take.")
        );

        let open_files = on_disk(&dictation, &[0.25; 32_000]);
        let open_id = open_files.id().to_string();
        *dictation.files() = Some(open_files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));

        dictation.delete_all().unwrap();
        assert_eq!(dictation.last_dictation_text(), None);
        let remaining = dictation.left_behind();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].id(), open_id);

        dictation.write_landed(landed.recv().unwrap());
        assert!(dictation.history().load().is_empty());
        assert!(dictation.history().sounds().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);

        let open_ended = dictation.end(std::time::Duration::from_secs(2), None);
        assert_eq!(dictation.write(open_ended), Outcome::Inserted);
        assert_eq!(DELIVERED.take(), ["Open take."]);
        dictation.write_landed(landed.recv().unwrap());
        let rows = dictation.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Open take.");
        assert!(dictation.history().has_sound(&rows[0].id));
        assert_eq!(
            dictation.last_dictation_text().as_deref(),
            Some("Open take.")
        );
        assert!(dictation.left_behind().is_empty());

        // Closed take whose paste fails after Delete all: its words wait in the
        // block, and nothing of it is kept anywhere else.
        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        let undelivered_files = on_disk(&dictation, &[0.25; 32_000]);
        *dictation.files() = Some(undelivered_files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));
        let undelivered = dictation.end(std::time::Duration::from_secs(2), None);
        dictation.delete_all().unwrap();
        assert_eq!(dictation.write(undelivered), Outcome::WordsWait);
        let waiting = dictation.waiting().expect("the words wait in the block");
        assert_eq!(waiting.words, "Undelivered take.");
        assert!(waiting.is_only_here());
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert!(dictation.left_behind().is_empty());

        // Closed take with no recognized words after Delete all stores nothing.
        let empty_files = on_disk(&dictation, &[0.25; 32_000]);
        *dictation.files() = Some(empty_files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));
        let empty = dictation.end(std::time::Duration::from_secs(2), None);
        dictation.delete_all().unwrap();
        assert_eq!(dictation.write(empty), Outcome::DroppedSilently);
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert!(dictation.left_behind().is_empty());

        // Finished window recording hit by Delete all while transcribing still
        // returns its permitted words once through `unkept` and leaves nothing
        // in History, memory, stats, or disk.
        let (started, is_started) = std::sync::mpsc::channel();
        let (resume, may_resume) = std::sync::mpsc::channel();
        let started = Mutex::new(started);
        let may_resume = Mutex::new(may_resume);
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(move |_| {
                let _ = started.lock().unwrap().send(());
                let _ = may_resume
                    .lock()
                    .unwrap()
                    .recv_timeout(std::time::Duration::from_secs(5));
                "Window take.".into()
            }),
        });
        let words_before = dictation.roadmap().numbers().words;
        let window_files = Some(on_disk(&dictation, &[0.25; 32_000]));
        std::thread::scope(|scope| {
            // Lives inside the scope so unwinding drops it before joining the worker.
            let release = resume;
            let dictation = &dictation;
            let saving = scope.spawn(move || {
                let mut files = window_files;
                dictation
                    .save_library_take(&[0.25; 32_000], None, &[], None, &mut files)
                    .unwrap()
            });
            is_started
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
            dictation.delete_all().unwrap();
            release.send(()).unwrap();
            let result = saving.join().unwrap();
            assert_eq!(result.unkept.as_deref(), Some("Window take."));
            assert!(
                !result.voice_locked
                    && !result.kept_apart
                    && !result.nothing_to_insert
                    && !result.nothing_recognized
            );
        });
        assert!(dictation.history().load().is_empty());
        assert!(dictation.history().sounds().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert_eq!(dictation.waiting(), None);
        assert_eq!(dictation.roadmap().numbers().words, words_before);
        assert!(dictation.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// A deleted window recording delivers only unsuppressed, non-empty words
    /// after cleanup: Voice Lock suppression and taken-back words stay empty.
    #[test]
    fn deleted_window_take_delivers_only_permitted_words_through_unkept() {
        let root = fresh_root("delete-all-window-rules");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25_f32; 32_000];

        // Cleanup takes every word back: nothing to deliver or keep.
        let mut files = Some(on_disk(&dictation, &sound));
        let take = dictation.track_files(files.as_ref());
        dictation.delete_all().unwrap();
        let taken_back = dictation
            .finish_library_take(
                Ok(("Ship it. Scratch that.".into(), String::new(), false)),
                &sound,
                &[],
                None,
                &mut files,
                &take,
            )
            .unwrap();
        assert_eq!(taken_back.unkept, None);
        assert!(!taken_back.nothing_to_insert && !taken_back.nothing_recognized);

        // Voice Lock suppressed another voice: nothing to deliver or keep.
        let mut files = Some(on_disk(&dictation, &sound));
        let take = dictation.track_files(files.as_ref());
        dictation.delete_all().unwrap();
        let locked = dictation
            .finish_library_take(
                Ok(("Other voice.".into(), "Other voice.".into(), true)),
                &sound,
                &[],
                None,
                &mut files,
                &take,
            )
            .unwrap();
        assert_eq!(locked.unkept, None);
        assert!(!locked.voice_locked);

        // Cleanup runs on the stand-in path too ("scratch that" empties words).
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(|_| "Ship it today. No, scratch that.".into()),
        });
        let mut files = Some(on_disk(&dictation, &sound));
        let take = dictation.track_files(files.as_ref());
        dictation.delete_all().unwrap();
        let cleaned = dictation
            .save_library_take_tracked(&sound, None, &[], None, &mut files, &take)
            .unwrap();
        assert_eq!(cleaned.unkept, None);
        assert!(dictation.history().load().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert!(dictation.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Microphone closure and closed-take registration happen in one step for
    /// Delete all, so a deletion racing right at key-up cannot miss the take.
    #[test]
    fn delete_all_cannot_miss_a_take_between_microphone_close_and_registration() {
        let root = fresh_root("delete-all-close-race");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.delivery = typing(pastes);
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(|_| "Just closed.".into()),
        });
        let files = on_disk(&dictation, &[0.25; 32_000]);
        *dictation.files() = Some(files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));

        let (closed_tx, closed_rx) = std::sync::mpsc::channel();
        let (deleted_tx, deleted_rx) = std::sync::mpsc::channel();
        let ended = std::thread::scope(|scope| {
            let close_signal = closed_tx;
            let dictation = &dictation;
            let deleting = scope.spawn(move || {
                if closed_rx
                    .recv_timeout(std::time::Duration::from_secs(5))
                    .is_ok()
                {
                    dictation.delete_all().unwrap();
                    let _ = deleted_tx.send(());
                }
            });
            let ended = dictation.end_at_with(
                std::time::Duration::from_secs(2),
                None,
                std::time::Instant::now(),
                || {
                    close_signal.send(()).unwrap();
                    assert!(
                        deleted_rx
                            .recv_timeout(std::time::Duration::from_millis(80))
                            .is_err(),
                        "Delete all ran between microphone close and registration"
                    );
                },
            );
            deleting.join().unwrap();
            ended
        });

        assert!(dictation.left_behind().is_empty());
        assert_eq!(dictation.write(ended), Outcome::Inserted);
        assert!(dictation.history().load().is_empty());
        assert!(dictation.history().sounds().is_empty());
        assert!(dictation.held().list().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        assert!(dictation.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// A recording left behind by an earlier run cannot come back after Delete
    /// all, even when startup has already read its PCM samples from disk or
    /// started retrying it.
    #[test]
    fn delete_all_stops_left_behind_recordings_from_returning() {
        let root = fresh_root("delete-all-recovery");
        let earlier = dictation_keeping_history_in(root.join("History"), &root);
        remember(&earlier, "Earlier entry.", &[0.25; 16_000]);
        let old = on_disk(&earlier, &[0.25; 32_000]);
        let old_id = old.id().to_string();
        drop(old);

        let next = dictation_keeping_history_in(root.join("History"), &root);
        let left = next.left_behind();
        assert_eq!(left.len(), 1);
        let (read_done, is_read) = std::sync::mpsc::channel();
        let (resume, may_resume) = std::sync::mpsc::channel();
        let read_done = Mutex::new(read_done);
        let may_resume = Mutex::new(may_resume);
        std::thread::scope(|scope| {
            let release = resume;
            let next = &next;
            let recovering = scope.spawn(move || {
                next.bring_back_with(left, || {
                    let _ = read_done.lock().unwrap().send(());
                    let _ = may_resume
                        .lock()
                        .unwrap()
                        .recv_timeout(std::time::Duration::from_secs(5));
                })
            });
            is_read
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
            next.delete_all().unwrap();
            assert!(
                next.left_behind().is_empty(),
                "Delete all removes files claimed from an earlier run"
            );
            release.send(()).unwrap();
            assert!(!recovering.join().unwrap());
        });
        assert!(next.history().load().is_empty());
        assert!(next.history().sounds().is_empty());
        assert!(next.held().list().is_empty());
        assert_eq!(next.last_dictation_text(), None);
        assert_eq!(next.waiting(), None);
        assert!(!next.folder.is_marked(&old_id));
        assert!(next.left_behind().is_empty());

        // The same post-read race when Keep dictations is Never (recovered into memory).
        keep_nothing(&next);
        drop(on_disk(&next, &[0.25; 32_000]));
        let left = next.left_behind();
        assert_eq!(left.len(), 1);
        let (read_done, is_read) = std::sync::mpsc::channel();
        let (resume, may_resume) = std::sync::mpsc::channel();
        let read_done = Mutex::new(read_done);
        let may_resume = Mutex::new(may_resume);
        std::thread::scope(|scope| {
            let release = resume;
            let next = &next;
            let recovering = scope.spawn(move || {
                next.bring_back_with(left, || {
                    let _ = read_done.lock().unwrap().send(());
                    let _ = may_resume
                        .lock()
                        .unwrap()
                        .recv_timeout(std::time::Duration::from_secs(5));
                })
            });
            is_read
                .recv_timeout(std::time::Duration::from_secs(5))
                .unwrap();
            next.delete_all().unwrap();
            release.send(()).unwrap();
            assert!(!recovering.join().unwrap());
        });
        assert!(next.history().load().is_empty());
        assert!(next.held().list().is_empty());
        assert_eq!(next.last_dictation_text(), None);
        assert_eq!(next.waiting(), None);
        assert!(next.left_behind().is_empty());

        // A retry already running when Delete all fires neither counts deleted
        // words nor re-marks the deleted take to be retried on restart.
        next.preferences()
            .update(|p| p.keep_dictations = crate::preferences::Retention::Forever)
            .unwrap();
        drop(on_disk(&next, &[0.25; 32_000]));
        assert!(next.bring_back(next.left_behind()));
        let id = next.history().load().remove(0).id;
        assert!(next.folder.is_marked(&id));
        let words_before = next.roadmap().numbers().words;
        let retried = next.retry_failed_with(&id, |_| {
            next.delete_all().unwrap();
            Ok(("Old words.".into(), "Old words.".into(), false))
        });
        assert_eq!(retried, Ok(false));
        assert!(next.history().load().is_empty());
        assert!(!next.folder.is_marked(&id));
        assert_eq!(next.roadmap().numbers().words, words_before);

        drop(on_disk(&next, &[0.25; 32_000]));
        assert!(next.bring_back(next.left_behind()));
        let id = next.history().load().remove(0).id;
        let failed = next.retry_failed_with(&id, |_| {
            next.delete_all().unwrap();
            Err("stopped".into())
        });
        assert!(failed.is_err());
        assert!(!next.folder.is_marked(&id));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn missing_speech_leaves_the_recording_for_retry_even_with_history_off() {
        let root = fresh_root("missing-speech");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        keep_nothing(&dictation);
        let sound = [0.25_f32; 16_000];
        let mut files = Some(on_disk(&dictation, &sound));
        let outcome = dictation.process_and_deliver_recognized_with_chain(
            "First words.".into(),
            vec![],
            NameCheck::TextOnly,
            VoiceRoute::WordFilter,
            &sound,
            None,
            true,
            true,
            None,
            &mut files,
            std::time::Duration::ZERO,
            &mut None,
            None,
        );
        assert_eq!(outcome, Outcome::MissingWords);
        let held = dictation.held().list().remove(0);
        assert!(held.text.is_empty());
        assert!(dictation.sound(&held.id).is_ok());
        dictation.shutdown();
        let _ = std::fs::remove_dir_all(&root);
    }

    /// After successful delivery and a failed History write, the held fallback
    /// keeps only the text and reports no playable sound. Undelivered words and
    /// failed recognition still keep their audio fallback.
    #[test]
    fn a_delivered_take_whose_history_write_fails_keeps_no_playable_sound() {
        let root = fresh_root("held-text-only");
        let blocked = root.join("Blocked");
        std::fs::write(&blocked, b"not a folder").unwrap();
        let mut dictation = dictation_keeping_history_in(blocked, &root);
        let sound = [0.25_f32; 16_000];
        let sounds = dictation.history().sounds();

        // Pasted successfully, History unwritable: text-only held row.
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Ship it Friday.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::Inserted
        );
        assert!(files.is_none());
        let rows = dictation.rows();
        assert_eq!(rows.len(), 1);
        let (row, held) = &rows[0];
        assert!(*held && row.text == "Ship it Friday.");
        assert!(!dictation.has_sound(row, *held, &sounds));
        {
            let mut look = dictation.look_at_sounds(&sounds);
            assert_eq!(dictation.seconds(row, *held, &mut look), None);
        }
        assert!(dictation.sound(&row.id).is_err());
        assert_eq!(dictation.wind(&row.id), Wind::default());
        assert!(dictation.left_behind().is_empty());

        // Copied on a copy-only desktop, History unwritable: also text-only.
        dictation.delivery = Delivery {
            paste: |words, _| must_not_paste(words),
            copy: |_| Ok(()),
            types_for_you: false,
        };
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Copied words.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        let (copied_row, copied_held) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text == "Copied words.")
            .unwrap();
        assert!(copied_held);
        assert!(!dictation.has_sound(&copied_row, copied_held, &sounds));
        assert!(dictation.sound(&copied_row.id).is_err());

        // Undelivered words and failed recognition still keep their audio.
        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Undelivered.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut None,
            ),
            Outcome::WordsWait
        );
        let (undelivered_row, undelivered_held) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text == "Undelivered.")
            .unwrap();
        assert!(undelivered_held);
        assert!(dictation.has_sound(&undelivered_row, undelivered_held, &sounds));
        assert!(dictation.sound(&undelivered_row.id).is_ok());

        assert!(matches!(
            dictation.failed("stopped".into(), &sound, 16_000, &mut None),
            Outcome::FailedHeld(_)
        ));
        let (failed_row, failed_held) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text.is_empty())
            .unwrap();
        assert!(failed_held);
        assert!(dictation.has_sound(&failed_row, failed_held, &sounds));
        assert!(dictation.sound(&failed_row.id).is_ok());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Delete all clears completed waiting words so they cannot be pasted,
    /// copied from Home, or dismissed as "Saved to History."
    #[test]
    fn delete_all_clears_waiting_words_and_their_saved_state() {
        let root = fresh_root("delete-all-waiting");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        let sound = [0.25_f32; 32_000];

        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Ship it Friday.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        if let Some(files) = files {
            files.remove();
        }
        let waiting = dictation.waiting().expect("words wait");
        assert_eq!(waiting.words, "Ship it Friday.");
        assert!(!waiting.kept_nowhere_else);

        dictation.delete_all().unwrap();
        assert_eq!(dictation.waiting(), None);
        assert_eq!(dictation.release_waiting(), None);
        dictation.delivery.paste = pastes;
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(dictation.history().load().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);

        // Waiting words kept nowhere else (Retention::Never) are also cleared
        // along with their waiting recovery file.
        keep_nothing(&dictation);
        dictation.delivery = typing(|words, _| clipboard_unusable(words));
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Only in block.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        assert!(dictation.waiting().unwrap().is_only_here());
        assert_eq!(dictation.left_behind().len(), 1);

        dictation.delete_all().unwrap();
        assert_eq!(dictation.waiting(), None);
        assert_eq!(dictation.release_waiting(), None);
        assert!(dictation.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Deleting one waiting dictation cancels only its delivery and removes its
    /// recovery file; other takes combined in the same block remain pasteable.
    #[test]
    fn deleting_one_waiting_dictation_stops_its_delivery_and_keeps_others() {
        thread_local! {
            static PASTED: RefCell<Vec<String>> = RefCell::default();
        }
        fn record_paste(words: &str, _: Option<Target>) -> Result<(), InjectError> {
            PASTED.with_borrow_mut(|list| list.push(words.to_string()));
            Ok(())
        }

        let root = fresh_root("delete-one-waiting");
        let sound = [0.25_f32; 32_000];
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.delivery = typing(|words, _| clipboard_unusable(words));

        // 1. Stored waiting dictation: deleting it cancels delivery so a later
        // tap never pastes it.
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Delete me.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        if let Some(files) = files {
            files.remove();
        }
        let id = dictation.rows().remove(0).0.id;
        assert!(dictation.cancel_delivery(&[id.as_str()]));
        assert_eq!(dictation.waiting(), None);
        dictation.delete(&[id.as_str()]).unwrap();
        PASTED.with_borrow_mut(Vec::clear);
        dictation.delivery = typing(record_paste);
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(PASTED.take().is_empty());

        // 2. Unwritable History with two takes combined in one waiting block:
        // deleting the first removes only its words and PCM recovery file,
        // leaving the second pasteable and recoverable.
        let blocked = root.join("Blocked");
        std::fs::write(&blocked, b"not a folder").unwrap();
        let mut held = dictation_keeping_history_in(blocked, &root);
        held.delivery = typing(|words, _| clipboard_unusable(words));

        let mut first_files = Some(on_disk(&held, &sound));
        let first_id = first_files.as_ref().unwrap().id().to_string();
        assert_eq!(
            held.process_and_deliver_recognized(
                "First take.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut first_files,
            ),
            Outcome::WordsWait
        );
        assert!(first_files.is_none());

        let mut second_files = Some(on_disk(&held, &sound));
        let second_id = second_files.as_ref().unwrap().id().to_string();
        assert_eq!(
            held.process_and_deliver_recognized(
                "Second take.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut second_files,
            ),
            Outcome::WordsWait
        );
        assert!(second_files.is_none());
        assert_eq!(held.waiting().unwrap().words, "First take. Second take.");
        assert_eq!(held.left_behind().len(), 2);

        held.delete(&[first_id.as_str()]).unwrap();
        let remaining = held.waiting().expect("second take still waits");
        assert_eq!(remaining.words, "Second take.");
        assert!(remaining.kept_nowhere_else);
        let on_disk_left = held.left_behind();
        assert_eq!(on_disk_left.len(), 1);
        assert_eq!(on_disk_left[0].id(), second_id);

        PASTED.with_borrow_mut(Vec::clear);
        held.delivery = typing(record_paste);
        assert_eq!(held.retry_waiting(None), Some(Ending::Pasted));
        assert_eq!(PASTED.take(), ["Second take."]);
        assert!(held.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Home's Copy action consumes matching waiting words on success so
    /// memory-only words after Delete all are delivered at most once, while
    /// keeping them pending on clipboard failure.
    #[test]
    fn copy_waiting_consumes_matching_words_once_and_keeps_them_on_failure() {
        thread_local! {
            static COPIED: RefCell<Vec<String>> = RefCell::default();
            static PASTED: RefCell<Vec<String>> = RefCell::default();
        }
        fn record_copy(words: &str) -> Result<(), InjectError> {
            COPIED.with_borrow_mut(|list| list.push(words.to_string()));
            Ok(())
        }
        fn record_paste(words: &str, _: Option<Target>) -> Result<(), InjectError> {
            PASTED.with_borrow_mut(|list| list.push(words.to_string()));
            Ok(())
        }

        let root = fresh_root("copy-waiting-once");
        let mut dictation = dictation_keeping_history_in(root.join("History"), &root);
        dictation.delivery = Delivery {
            paste: |words, _| clipboard_unusable(words),
            copy: clipboard_unusable,
            types_for_you: true,
        };
        dictation.stand_in = Some(StandIn {
            hears: Box::new(|| Capture::that_heard(&[0.25; 32_000])),
            writes: Box::new(|_| "Closed words.".into()),
        });

        let files = on_disk(&dictation, &[0.25; 32_000]);
        *dictation.files() = Some(files);
        dictation.record_with(Capture::that_heard(&[0.25; 32_000]));
        let closed = dictation.end(std::time::Duration::from_secs(2), None);
        dictation.delete_all().unwrap();
        assert_eq!(dictation.write(closed), Outcome::WordsWait);
        assert_eq!(dictation.waiting().unwrap().words, "Closed words.");

        // Clipboard failure keeps the waiting item armed.
        assert!(dictation.copy_waiting("Closed words.").is_err());
        assert_eq!(dictation.waiting().unwrap().words, "Closed words.");

        // Non-matching words neither copy nor consume.
        COPIED.with_borrow_mut(Vec::clear);
        dictation.delivery.copy = record_copy;
        assert_eq!(dictation.copy_waiting("Other words."), Ok(false));
        assert!(COPIED.take().is_empty());
        assert_eq!(dictation.waiting().unwrap().words, "Closed words.");

        // Matching copy succeeds once and disarms both future pastes and copies.
        assert_eq!(dictation.copy_waiting("Closed words."), Ok(true));
        assert_eq!(COPIED.take(), ["Closed words."]);
        assert_eq!(dictation.waiting(), None);
        assert_eq!(dictation.copy_waiting("Closed words."), Ok(false));
        assert!(COPIED.take().is_empty());

        PASTED.with_borrow_mut(Vec::clear);
        dictation.delivery.paste = record_paste;
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(PASTED.take().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// After a failed History write and failed paste, a successful paste retry
    /// or fallback copy removes the held row's playable audio while keeping its
    /// text.
    #[test]
    fn retrying_or_copying_waiting_words_drops_held_audio_and_keeps_the_text() {
        let root = fresh_root("retry-drops-held-audio");
        let blocked = root.join("Blocked");
        std::fs::write(&blocked, b"not a folder").unwrap();
        let sound = [0.25_f32; 16_000];

        let mut dictation = dictation_keeping_history_in(blocked, &root);
        let sounds = dictation.history().sounds();

        // 1. Retry paste succeeds.
        dictation.delivery = Delivery {
            paste: |words, _| clipboard_unusable(words),
            copy: clipboard_unusable,
            types_for_you: true,
        };
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Retry paste.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        let (row, held) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text == "Retry paste.")
            .unwrap();
        assert!(held && dictation.has_sound(&row, true, &sounds));
        assert!(dictation.sound(&row.id).is_ok());

        // Failed retry keeps the audio.
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(dictation.has_sound(&row, true, &sounds));
        assert_eq!(dictation.left_behind().len(), 1);

        // Successful retry drops the held audio and keeps the text row.
        dictation.delivery.paste = pastes;
        assert_eq!(dictation.retry_waiting(None), Some(Ending::Pasted));
        assert!(!dictation.has_sound(&row, true, &sounds));
        {
            let mut look = dictation.look_at_sounds(&sounds);
            assert_eq!(dictation.seconds(&row, true, &mut look), None);
        }
        assert!(dictation.sound(&row.id).is_err());
        assert_eq!(dictation.wind(&row.id), Wind::default());
        assert!(dictation.left_behind().is_empty());
        assert!(dictation
            .rows()
            .iter()
            .any(|(entry, held)| *held && entry.id == row.id && entry.text == "Retry paste."));

        // 2. Fallback copy via release_waiting succeeds.
        dictation.delivery = Delivery {
            paste: |words, _| clipboard_unusable(words),
            copy: |_| Ok(()),
            types_for_you: true,
        };
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Later copy.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        let (later_row, _) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text == "Later copy.")
            .unwrap();
        assert!(dictation.has_sound(&later_row, true, &sounds));
        assert_eq!(dictation.release_waiting(), Some(Ending::Copied));
        assert!(!dictation.has_sound(&later_row, true, &sounds));
        assert!(dictation.sound(&later_row.id).is_err());
        assert!(dictation.left_behind().is_empty());

        // 3. Home copy_waiting succeeds.
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Home copy.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        let (home_row, _) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text == "Home copy.")
            .unwrap();
        assert!(dictation.has_sound(&home_row, true, &sounds));
        assert_eq!(dictation.copy_waiting("Home copy."), Ok(true));
        assert!(!dictation.has_sound(&home_row, true, &sounds));
        assert!(dictation.sound(&home_row.id).is_err());
        assert!(dictation.left_behind().is_empty());

        // 4. Copy-only desktop retry succeeds.
        dictation.delivery = Delivery {
            paste: |words, _| must_not_paste(words),
            copy: clipboard_unusable,
            types_for_you: false,
        };
        let mut files = Some(on_disk(&dictation, &sound));
        assert_eq!(
            dictation.process_and_deliver_recognized(
                "Wayland copy.".into(),
                vec![],
                NameCheck::TextOnly,
                VoiceRoute::Conditioned,
                &sound,
                None,
                false,
                None,
                &mut files,
            ),
            Outcome::WordsWait
        );
        let (copy_row, _) = dictation
            .rows()
            .into_iter()
            .find(|(entry, _)| entry.text == "Wayland copy.")
            .unwrap();
        assert!(dictation.has_sound(&copy_row, true, &sounds));
        dictation.delivery.copy = |_| Ok(());
        assert_eq!(dictation.retry_waiting(None), None);
        assert!(dictation.waiting().unwrap().copied);
        assert!(!dictation.has_sound(&copy_row, true, &sounds));
        assert!(dictation.sound(&copy_row.id).is_err());
        assert!(dictation.left_behind().is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Delete all must fail when `Unfinished` cannot be listed rather than
    /// reporting success while an old recording remains hidden inside it.
    #[test]
    fn delete_all_reports_an_unreadable_unfinished_folder() {
        let root = fresh_root("delete-all-unreadable-unfinished");
        let dictation = dictation_keeping_history_in(root.join("History"), &root);
        remember(&dictation, "Earlier.", &[0.25; 16_000]);
        // `remember` has made the folder; a file stands in its place.
        std::fs::remove_dir_all(root.join("Unfinished")).unwrap();
        std::fs::write(root.join("Unfinished"), b"not a folder").unwrap();
        assert!(dictation.delete_all().is_err());
        assert!(dictation.history().load().is_empty());
        assert_eq!(dictation.last_dictation_text(), None);
        let _ = std::fs::remove_dir_all(&root);
    }
}
