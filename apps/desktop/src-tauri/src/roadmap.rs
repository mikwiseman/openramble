//! What the desktop app keeps beside each dictation, and the policies it
//! shares with the other apps: writing style per app, quiet speech, moment
//! flags, continued dictations, the search over everything, and the numbers.
//!
//! No network here, and no dictated text, query or file name in any log.

use crate::meetings::store::MeetingStore;
use crate::on_disk::TakeFolder;
use crate::preferences::{Preferences, ToneProfileChoice};
use crate::said::JustDeleted;
use chrono::Datelike;
use ramble_history::flags::{sorted_flags, MomentFlag};
use ramble_history::kept::{self, Kept, Unread};
use ramble_history::rolling::{can_continue, joined_words, CONTINUATION_WINDOW_SECS};
use ramble_history::stats::{Numbers, RambleStats};
use ramble_history::{HistoryEntry, HistoryStore, ReferenceDate};
use ramble_recall::{Document, Span};
use ramble_text::tone::ToneProfile;
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

const STATS_FILE: &str = "stats.json";
const FLAGS_FILE: &str = "moment-flags.json";
/// When the last part of each continued dictation was said, and no words.
const CONTINUED_FILE: &str = "continued.json";
/// What 0.64 kept instead: every part again, with its words.
const OLD_PARTS_FILE: &str = "rolling-rambles.json";

fn choice_to_tone(choice: ToneProfileChoice) -> Option<ToneProfile> {
    match choice {
        ToneProfileChoice::Auto => None,
        ToneProfileChoice::Casual => Some(ToneProfile::Casual),
        ToneProfileChoice::Prose => Some(ToneProfile::Prose),
        ToneProfileChoice::Code => Some(ToneProfile::CodeTerminal),
        ToneProfileChoice::Literal => Some(ToneProfile::Literal),
    }
}

fn auto_tone_for_app(app_id: &str) -> Option<ToneProfile> {
    let lower = app_id.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return None;
    }
    const MESSAGING: &[&str] = &[
        "slack",
        "discord",
        "telegram",
        "whatsapp",
        "signal",
        "teams",
        "element",
        "mattermost",
        "zulip",
        "messages",
        "wechat",
        "viber",
    ];
    const CODE_TERMINAL: &[&str] = &[
        "alacritty",
        "kitty",
        "wezterm",
        "ghostty",
        "gnome-terminal",
        "konsole",
        "xterm",
        "foot",
        "terminator",
        "tilix",
        "windowsterminal",
        "wt.exe",
        "powershell",
        "pwsh",
        "cmd.exe",
        "code",
        "vscode",
        "vscodium",
        "zed",
        "neovim",
        "nvim",
        "vim",
        "emacs",
        "idea",
        "pycharm",
        "rustrover",
        "webstorm",
        "sublime_text",
        "xcode",
    ];
    const PROSE: &[&str] = &[
        "obsidian",
        "notion",
        "thunderbird",
        "outlook",
        "mail",
        "firefox",
        "chrome",
        "chromium",
        "brave",
        "edge",
        "msedge",
        "safari",
        "libreoffice",
        "soffice",
        "winword",
        "notepad",
        "gedit",
        "kate",
        "figma",
        "linear",
    ];
    if MESSAGING.iter().any(|key| lower.contains(key)) {
        return Some(ToneProfile::Casual);
    }
    if CODE_TERMINAL.iter().any(|key| lower.contains(key))
        || matches!(lower.as_str(), "wt" | "cmd" | "conhost")
    {
        return Some(ToneProfile::CodeTerminal);
    }
    if PROSE.iter().any(|key| lower.contains(key)) {
        return Some(ToneProfile::Prose);
    }
    None
}

/// Resolve the active deterministic [`ToneProfile`] from user choice, optional
/// target application identifier, and per-app overrides.
pub fn resolve_tone_profile(
    choice: ToneProfileChoice,
    app_id: Option<&str>,
    overrides: &BTreeMap<String, ToneProfileChoice>,
) -> Option<ToneProfile> {
    if let Some(app) = app_id.map(str::trim).filter(|s| !s.is_empty()) {
        let lower = app.to_ascii_lowercase();
        if let Some((_, &override_choice)) = overrides
            .iter()
            .find(|(k, _)| k.trim().eq_ignore_ascii_case(&lower))
        {
            if let Some(explicit) = choice_to_tone(override_choice) {
                return Some(explicit);
            }
        }
    }
    if let Some(explicit) = choice_to_tone(choice) {
        return Some(explicit);
    }
    app_id.and_then(auto_tone_for_app)
}

/// Today where the person is, as `YYYYMMDD`.
pub(crate) fn today() -> u32 {
    let day = chrono::Local::now().date_naive();
    day.year().unsigned_abs() * 10_000 + day.month() * 100 + day.day()
}

pub(crate) fn now_unix_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn next_id(prefix: &str) -> String {
    static SEQ: AtomicU64 = AtomicU64::new(1);
    let seq = SEQ.fetch_add(1, Ordering::Relaxed);
    format!("{prefix}-{:x}-{seq}", now_unix_ms().max(0))
}

/// Files that were damaged when they were read, as the sentences that say so,
/// and whether the person has put that sentence away.
static DAMAGED: Mutex<BTreeMap<&'static str, bool>> = Mutex::new(BTreeMap::new());

fn damaged() -> MutexGuard<'static, BTreeMap<&'static str, bool>> {
    DAMAGED
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// The window says `notice` until the person puts it away, or Ramble is
/// started again. It is said once: a file can stay damaged for a while, and is
/// read again and again.
pub(crate) fn say_damaged(notice: &'static str) {
    damaged().entry(notice).or_default();
}

/// Whether `file` is there and cannot be read now, as when another program
/// holds it. What it holds looks empty then, so the window says why until
/// every file can be read again.
pub(crate) fn say_closed(file: &'static str, is_closed: bool) {
    const NOTICE: &str = "notice.filesClosed";
    static CLOSED: Mutex<BTreeSet<&str>> = Mutex::new(BTreeSet::new());
    let mut closed = CLOSED
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if is_closed {
        closed.insert(file);
        say_damaged(NOTICE);
    } else if closed.remove(file) && closed.is_empty() {
        damaged().remove(NOTICE);
    }
}

/// The person has read `notice`.
pub(crate) fn put_away(notice: &str) {
    if let Some(is_away) = damaged().get_mut(notice) {
        *is_away = true;
    }
}

/// The files that were damaged since Ramble started or cannot be read now, each
/// as the id of its sentence, without what was put away.
pub(crate) fn damaged_files() -> Vec<&'static str> {
    let damaged = damaged();
    let said = damaged.iter().filter(|(_, is_away)| !**is_away);
    said.map(|(notice, _)| *notice).collect()
}

/// Open one of the files beside History. A damaged one is set aside, and
/// `notice` says so.
pub(crate) fn open_kept<T>(path: PathBuf, notice: &'static str) -> Kept<T>
where
    T: Serialize + DeserializeOwned + Default + Clone,
{
    let kept = Kept::open(path);
    if kept.was_damaged() {
        say_damaged(notice);
    }
    kept
}

type Settings = serde_json::Map<String, serde_json::Value>;

fn open_settings(file: &Path) -> Kept<Settings> {
    open_kept(file.to_path_buf(), "notice.settingsDamaged")
}

/// What `settings.json` holds: the language, the dictation key, and whether
/// Voice Lock is on.
pub(crate) fn settings(file: &Path) -> Settings {
    open_settings(file).get()
}

/// Change one of them, and leave the others as they are.
pub(crate) fn set_setting(
    file: &Path,
    name: &str,
    value: impl Into<serde_json::Value>,
) -> std::io::Result<()> {
    static CHANGING: Mutex<()> = Mutex::new(());
    let _one_at_a_time = CHANGING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut settings = open_settings(file);
    settings.value()?.insert(name.into(), value.into());
    settings.save()
}

/// Why a dictation was not continued.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContinueError {
    /// The continuation window has passed.
    TooLate,
    Failed(String),
}

impl From<String> for ContinueError {
    fn from(error: String) -> Self {
        ContinueError::Failed(error)
    }
}

/// A Moment Flag set now, so many milliseconds into its recording.
pub fn new_moment_flag(offset_ms: u64, label: Option<String>) -> MomentFlag {
    MomentFlag::new(next_id("flag"), offset_ms, label, now_unix_ms())
}

/// What a person says to go on with a dictation.
pub struct NextPart<'a> {
    /// The name the longer dictation gets.
    pub id: String,
    pub words: &'a str,
    pub samples_16k: &'a [f32],
    pub flags: &'a [MomentFlag],
    /// When they went on, so a long part never outlives the window it started
    /// in.
    pub began: ReferenceDate,
}

/// Put the sound in `first` and then `samples_16k` into `file`, and return how
/// many milliseconds the first part lasts.
fn join_sound(first: &Path, samples_16k: &[f32], file: &Path) -> Result<u64, String> {
    let (sound, rate) = ramble_audio::read_wav(first).map_err(|error| error.to_string())?;
    let mut joined = ramble_audio::resample(&sound, rate).map_err(|error| error.to_string())?;
    let first_ms = joined.len() as u64 * 1_000 / u64::from(ramble_audio::ENGINE_SAMPLE_RATE);
    joined.extend_from_slice(samples_16k);
    ramble_audio::write_wav(file, &joined, ramble_audio::ENGINE_SAMPLE_RATE)
        .map_err(|error| error.to_string())?;
    Ok(first_ms)
}

/// The continuation times on disk. 0.64 kept the words of every part beside
/// them; its times are taken over and its file is removed.
fn read_continued(root: &Path) -> Kept<BTreeMap<String, f64>> {
    #[derive(Deserialize)]
    struct OldParts {
        last_updated_at: ReferenceDate,
    }
    let mut times = Kept::<BTreeMap<String, f64>>::open(root.join(CONTINUED_FILE));
    let old = root.join(OLD_PARTS_FILE);
    let parts: BTreeMap<String, OldParts> = match kept::read_json(&old) {
        Ok(Some(parts)) => parts,
        Err(Unread::Damaged(_)) => BTreeMap::new(),
        Ok(None) | Err(Unread::Closed(_)) => return times,
    };
    if let Ok(known) = times.value() {
        known.extend(parts.into_iter().map(|(id, it)| (id, it.last_updated_at.0)));
        if times.save().is_ok() {
            let _ = std::fs::remove_file(&old);
        }
    }
    times
}

/// Stateful desktop roadmap service coordinating Wave 1 stores cleanly.
pub struct RoadmapService {
    stats: Mutex<Kept<RambleStats>>,
    flags: Mutex<Kept<BTreeMap<String, Vec<MomentFlag>>>>,
    continued: Mutex<Kept<BTreeMap<String, f64>>>,
    just_deleted: JustDeleted,
}

impl RoadmapService {
    pub fn open(support_root: &Path) -> Self {
        let stats = open_kept(support_root.join(STATS_FILE), "notice.numbersDamaged");
        let flags = open_kept(support_root.join(FLAGS_FILE), "notice.historyDamaged");
        let continued = read_continued(support_root);
        Self {
            stats: Mutex::new(stats),
            flags: Mutex::new(flags),
            continued: Mutex::new(continued),
            just_deleted: JustDeleted::default(),
        }
    }

    /// The dictations and recordings that can still come back.
    pub fn just_deleted(&self) -> &JustDeleted {
        &self.just_deleted
    }

    /// Count one dictation: how many words, and how long it took.
    pub fn count(&self, words: u64, seconds: f64) -> std::io::Result<()> {
        let mut stats = self
            .stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        stats.value()?.record_take(words, seconds, today());
        stats.save()
    }

    /// The counters of this device.
    pub fn stats(&self) -> RambleStats {
        self.stats
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get()
    }

    pub fn numbers(&self) -> Numbers {
        self.stats().numbers(today())
    }

    /// Add a timestamped Moment Flag to an entry and persist it, unless
    /// History keeps nothing.
    ///
    /// A recording that is still running keeps its flags itself, so they end
    /// with it: see `attach_flags`.
    pub fn add_moment_flag(
        &self,
        prefs: &Preferences,
        entry_id: &str,
        offset_ms: u64,
        label: Option<String>,
    ) -> std::io::Result<MomentFlag> {
        let flag = new_moment_flag(offset_ms, label);
        self.attach_flags(prefs, entry_id, vec![flag.clone()])?;
        Ok(flag)
    }

    pub fn get_moment_flags(&self, entry_id: &str) -> Vec<MomentFlag> {
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let all = guard.value().ok();
        all.and_then(|all| all.get(entry_id))
            .map(|list| sorted_flags(list))
            .unwrap_or_default()
    }

    /// Keep `flags` with the entry `entry_id`, and return all it has now.
    pub fn attach_flags(
        &self,
        prefs: &Preferences,
        entry_id: &str,
        flags: Vec<MomentFlag>,
    ) -> std::io::Result<Vec<MomentFlag>> {
        if flags.is_empty() || prefs.keep_dictations.is_never() {
            return Ok(Vec::new());
        }
        self.keep_flags(entry_id, flags)
    }

    /// The same for a recording, which the time setting of dictations has
    /// nothing to say about.
    pub fn flag_recording(&self, id: &str, offset_ms: u64) -> std::io::Result<()> {
        let flags = vec![new_moment_flag(offset_ms, None)];
        self.keep_flags(id, flags).map(drop)
    }

    fn keep_flags(
        &self,
        entry_id: &str,
        flags: Vec<MomentFlag>,
    ) -> std::io::Result<Vec<MomentFlag>> {
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let list = guard.value()?.entry(entry_id.to_string()).or_default();
        list.extend(flags);
        let ordered = sorted_flags(list);
        *list = ordered.clone();
        guard.save()?;
        Ok(ordered)
    }

    /// The recording `id` is deleted, and its flags with it.
    pub fn forget_flags(&self, id: &str) -> std::io::Result<()> {
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if guard.value()?.remove(id).is_some() {
            guard.save()?;
        }
        Ok(())
    }

    /// Forget what is kept beside deleted takes: the flags of the takes `gone`,
    /// and the continuation times of those not among `rows`, which is all that
    /// History has now.
    pub fn forget_deleted(&self, rows: &[HistoryEntry], gone: &[String]) -> std::io::Result<()> {
        let kept: BTreeSet<&str> = rows.iter().map(|row| row.id.as_str()).collect();
        {
            let mut guard = self
                .continued
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let times = guard.value()?;
            let before = times.len();
            times.retain(|id, _| kept.contains(id.as_str()));
            if times.len() != before {
                guard.save()?;
            }
        }
        let mut guard = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let flags = guard.value()?;
        let before = flags.len();
        flags.retain(|id, _| kept.contains(id.as_str()) || !gone.contains(id));
        if flags.len() != before {
            guard.save()?;
        }
        Ok(())
    }

    /// Remove the damaged files that were set aside: the flags in them are of
    /// dictations that are deleted now.
    pub fn forget_damaged(&self) -> std::io::Result<()> {
        let flags = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        flags.forget_damaged()?;
        let continued = self
            .continued
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        continued.forget_damaged()
    }

    /// When the last part of this dictation was said. Its row keeps the date
    /// of the first.
    fn last_part(&self, entry: &HistoryEntry) -> f64 {
        let mut times = self
            .continued
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let times = times.value().ok();
        times
            .and_then(|times| times.get(&entry.id).copied())
            .unwrap_or(entry.date.0)
    }

    /// Until when a dictation can be continued.
    pub fn continue_until(&self, entry: &HistoryEntry) -> ReferenceDate {
        ReferenceDate(self.last_part(entry) + CONTINUATION_WINDOW_SECS)
    }

    /// Add what was said now to the end of the dictation `entry_id`: its words
    /// after the words, its sound after the sound, its flags after the flags.
    /// Returns the id of the longer dictation.
    pub fn continue_dictation(
        &self,
        history: &HistoryStore,
        folder: &TakeFolder,
        entry_id: &str,
        part: NextPart,
    ) -> Result<String, ContinueError> {
        let is_deleted = || self.just_deleted.has(entry_id);
        let entry = history
            .load()
            .into_iter()
            .find(|row| row.id == entry_id && !is_deleted())
            .ok_or_else(|| "History entry not found.".to_string())?;
        if entry.unconfirmed_words.is_some() {
            return Err("Unconfirmed dictation cannot be continued."
                .to_string()
                .into());
        }
        if !can_continue(self.last_part(&entry), part.began.0) {
            return Err(ContinueError::TooLate);
        }

        // A dictation kept without its sound stays without it: half a
        // recording would play under the wrong words. The sound of both stands
        // in the app's own folder for a moment, and in no one else's sight.
        let first = history.audio_path(&entry);
        let file = folder.passing(&part.id);
        let joined = first
            .as_ref()
            .map(|first| join_sound(first, part.samples_16k, &file))
            .transpose();

        // The longer dictation is stored under a new id first, so a failure
        // leaves the first one and its sound untouched.
        let longer = part.id;
        let recorded = joined.and_then(|first_ms| {
            let source = first_ms.map(|_| file.as_path());
            let rows = history
                .record_marked(
                    &joined_words(&entry.text, part.words),
                    source,
                    ramble_history::KEEP_ALL,
                    entry.date,
                    longer.clone(),
                    entry.voice_lock_suppressed,
                )
                .map_err(|error| error.to_string())?;
            // On a full disk the words fit and the sound does not. Then the
            // first dictation stays, which has its sound.
            let is_whole = source.is_none()
                || rows
                    .iter()
                    .any(|row| row.id == longer && row.audio_file_name.is_some());
            if !is_whole {
                let _ = history.delete(&longer);
                return Err("The sound could not be saved.".to_string());
            }
            // Deleted while the two were joined: its words must not live on in
            // the longer one, and Undo finds it as it was.
            if is_deleted() {
                let _ = history.delete(&longer);
                return Err("History entry not found.".to_string());
            }
            Ok(first_ms.unwrap_or(0))
        });
        let _ = kept::remove(&file);
        let first_ms = recorded?;
        let _ = history.delete(&entry.id);

        let mut file = self
            .flags
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Ok(kept) = file.value() {
            let mut all = kept.remove(&entry.id).unwrap_or_default();
            all.extend(part.flags.iter().cloned().map(|mut flag| {
                flag.offset_ms += first_ms;
                flag
            }));
            if !all.is_empty() {
                kept.insert(longer.clone(), sorted_flags(&all));
                let _ = file.save();
            }
        }
        drop(file);

        let mut times = self
            .continued
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Ok(known) = times.value() {
            known.remove(&entry.id);
            known.insert(longer.clone(), part.began.0);
            let _ = times.save();
        }
        Ok(longer)
    }

    /// Everything that was said, searched for `query`: dictations, and the
    /// whole transcripts of recordings. Not what was deleted a moment ago.
    pub fn search(
        &self,
        history: &HistoryStore,
        meetings: Option<&MeetingStore>,
        query: &str,
    ) -> ramble_recall::Found {
        let deleted = self.just_deleted.all();
        let mut documents: Vec<Document> = history
            .load()
            .into_iter()
            .filter(|entry| !entry.voice_lock_suppressed && !entry.text.trim().is_empty())
            .filter(|entry| !deleted.contains(&entry.id))
            .map(|entry| Document {
                created_at_ms: entry
                    .date
                    .to_system_time()
                    .duration_since(UNIX_EPOCH)
                    .map_or(0, |since| since.as_millis() as i64),
                id: entry.id,
                title: String::new(),
                text: entry.text,
                spans: Vec::new(),
            })
            .collect();
        if let Some(store) = meetings {
            documents.extend(
                store
                    .list()
                    .into_iter()
                    .filter(|meta| !deleted.contains(&meta.id))
                    .filter_map(|meta| recording_document(store, meta)),
            );
        }
        ramble_recall::find(&documents, query)
    }
}

/// A recording's transcript for the search, with the start of every sentence.
fn recording_document(
    store: &MeetingStore,
    meta: crate::meetings::format::MeetingRecordingMetadata,
) -> Option<Document> {
    let spans: Vec<Span> = store
        .transcript(&meta.id)?
        .utterances
        .into_iter()
        .filter(|utterance| !utterance.text.trim().is_empty())
        .map(|utterance| Span {
            start_ms: (utterance.start.max(0.0) * 1_000.0).round() as u64,
            text: utterance.text,
        })
        .collect();
    let lines: Vec<&str> = spans.iter().map(|span| span.text.trim()).collect();
    let text = lines.join("\n");
    (!text.is_empty()).then(|| Document {
        created_at_ms: (meta.started_at_unix() * 1_000.0).round() as i64,
        title: meta.title.unwrap_or_default(),
        id: meta.id,
        text,
        spans,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_root(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "openramble-roadmap-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// It is said for as long as one of them cannot be read.
    #[test]
    fn files_that_cannot_be_read_now_are_said_until_they_can() {
        let is_said = || damaged_files().contains(&"notice.filesClosed");
        say_closed("one", true);
        say_closed("two", true);
        say_closed("one", false);
        assert!(is_said());
        put_away("notice.filesClosed");
        say_closed("two", true);
        assert!(!is_said(), "the person has read it");
        say_closed("two", false);
    }

    #[test]
    fn numbers_are_kept_on_disk() {
        let root = temp_root("stats");
        let service = RoadmapService::open(&root);
        service.count(159, 60.0).unwrap();
        service.count(106, 60.0).unwrap();

        let numbers = RoadmapService::open(&root).numbers();
        assert_eq!(numbers, service.numbers());
        assert_eq!((numbers.words, numbers.days_in_a_row), (265, 1));
        assert_eq!(numbers.days.last(), Some(&265));

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Nothing is counted from zero over the numbers of a year.
    #[test]
    fn numbers_that_cannot_be_read_are_not_written_over() {
        let root = temp_root("stats-unread");
        let file = root.join(STATS_FILE);
        RoadmapService::open(&root).count(159, 60.0).unwrap();
        let whole = std::fs::read(&file).unwrap();

        // Closed for a moment, as by a virus scanner: a folder fails like that.
        std::fs::remove_file(&file).unwrap();
        std::fs::create_dir(&file).unwrap();
        let service = RoadmapService::open(&root);
        assert!(service.count(1, 1.0).is_err());
        std::fs::remove_dir(&file).unwrap();
        std::fs::write(&file, &whole).unwrap();
        service.count(1, 1.0).unwrap();
        assert_eq!(service.stats().total_words, 160);

        // Cut by a computer that stopped.
        std::fs::write(&file, &whole[..whole.len() / 2]).unwrap();
        RoadmapService::open(&root).count(2, 1.0).unwrap();
        assert!(damaged_files().contains(&"notice.numbersDamaged"));
        let aside = std::fs::read_dir(&root)
            .unwrap()
            .map(|file| file.unwrap().path())
            .find(|path| path != &file)
            .expect("the damaged file is there");
        assert_eq!(std::fs::read(aside).unwrap(), &whole[..whole.len() / 2]);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A file that stays damaged is read again and again, and said once.
    #[test]
    fn a_notice_that_was_put_away_does_not_come_back() {
        let is_said = || damaged_files().contains(&"notice.test");
        put_away("notice.test");
        assert!(!is_said());
        say_damaged("notice.test");
        assert!(is_said());
        put_away("notice.test");
        say_damaged("notice.test");
        assert!(!is_said());
    }

    #[test]
    fn settings_that_cannot_be_read_are_not_written_over() {
        let root = temp_root("settings");
        let file = root.join("settings.json");
        std::fs::create_dir(&file).unwrap();
        assert!(set_setting(&file, "language", "ru").is_err());
        std::fs::remove_dir(&file).unwrap();

        std::fs::write(&file, r#"{"language":"ru","dictationK"#).unwrap();
        assert!(settings(&file).is_empty());
        assert!(damaged_files().contains(&"notice.settingsDamaged"));
        set_setting(&file, "voiceLockEnabled", true).unwrap();
        set_setting(&file, "language", "de").unwrap();
        assert_eq!(settings(&file).len(), 2);
        assert_eq!(std::fs::read_dir(&root).unwrap().count(), 2);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn tone_profile_resolves_per_app() {
        let mut overrides = BTreeMap::new();
        overrides.insert("slack".into(), ToneProfileChoice::Prose);

        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Auto, Some("discord"), &overrides),
            Some(ToneProfile::Casual)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Auto, Some("slack"), &overrides),
            Some(ToneProfile::Prose)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Auto, Some("alacritty"), &overrides),
            Some(ToneProfile::CodeTerminal)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Casual, None, &overrides),
            Some(ToneProfile::Casual)
        );
        assert_eq!(
            resolve_tone_profile(ToneProfileChoice::Literal, None, &overrides),
            Some(ToneProfile::Literal)
        );
    }

    #[test]
    fn moment_flags_persist_and_sort_chronologically() {
        let root = temp_root("flags");
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();

        // Set while it was recorded, and handed over once it has an entry.
        let live = vec![
            new_moment_flag(45_000, Some("Decision".into())),
            new_moment_flag(10_000, Some("Intro".into())),
        ];
        let attached = service.attach_flags(&prefs, "take-77", live).unwrap();
        assert_eq!(attached.len(), 2);
        assert_eq!(attached[0].offset_ms, 10_000);
        assert_eq!(attached[1].offset_ms, 45_000);

        // Reload from disk and verify chronological order.
        let reloaded = RoadmapService::open(&root);
        let loaded = reloaded.get_moment_flags("take-77");
        assert_eq!(loaded.len(), 2);
        assert_eq!(loaded[0].timestamp_label(), "00:10");
        assert_eq!(loaded[1].timestamp_label(), "00:45");

        let _ = std::fs::remove_dir_all(&root);
    }

    /// A dictation kept with `seconds` of sound, said `ago` seconds ago.
    fn keep(history: &HistoryStore, id: &str, text: &str, seconds: f32, ago: f64) {
        let file = std::env::temp_dir().join(format!("{}.wav", next_id("test")));
        let samples = vec![0.1_f32; (seconds * ramble_audio::ENGINE_SAMPLE_RATE as f32) as usize];
        ramble_audio::write_wav(&file, &samples, ramble_audio::ENGINE_SAMPLE_RATE).unwrap();
        let said = ReferenceDate(ReferenceDate::now().0 - ago);
        history
            .record(text, Some(&file), ramble_history::KEEP_ALL, said, id.into())
            .unwrap();
        std::fs::remove_file(file).unwrap();
    }

    fn part<'a>(id: &str, words: &'a str, samples_16k: &'a [f32]) -> NextPart<'a> {
        NextPart {
            id: id.into(),
            words,
            samples_16k,
            flags: &[],
            began: ReferenceDate::now(),
        }
    }

    #[test]
    fn a_continued_dictation_holds_both_parts_in_words_sound_and_flags() {
        let root = temp_root("continue");
        let history = HistoryStore::new(root.join("History"));
        let service = RoadmapService::open(&root);
        let prefs = Preferences::default();
        keep(&history, "first", "Ship it Friday.", 2.0, 600.0);
        service.add_moment_flag(&prefs, "first", 500, None).unwrap();

        let second = vec![0.1_f32; 16_000];
        let flags = [new_moment_flag(250, None)];
        let folder = TakeFolder::new(&root);
        let said = NextPart {
            flags: &flags,
            ..part("both", " And tell Anna. ", &second)
        };
        let now = said.began;
        let longer = service
            .continue_dictation(&history, &folder, "first", said)
            .unwrap();
        let passing = std::fs::read_dir(root.join("Unfinished")).unwrap();
        assert_eq!(
            passing.count(),
            0,
            "both parts passed here, and nowhere else"
        );

        let rows = history.load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, longer);
        assert_eq!(rows[0].text, "Ship it Friday.\n\nAnd tell Anna.");
        let (sound, rate) = ramble_audio::read_wav(&history.audio_path(&rows[0]).unwrap()).unwrap();
        assert_eq!(sound.len(), rate as usize * 3);
        let times: Vec<u64> = service
            .get_moment_flags(&longer)
            .iter()
            .map(|flag| flag.offset_ms)
            .collect();
        assert_eq!(times, [500, 2_250], "the new flag counts from the start");
        assert!(service.get_moment_flags("first").is_empty());

        // Its window counts from the last part, also after a restart, and no
        // words are kept outside History.
        let reopened = RoadmapService::open(&root);
        let until = reopened.continue_until(&rows[0]);
        assert!((until.0 - now.0 - CONTINUATION_WINDOW_SECS).abs() < 0.01);
        let beside = std::fs::read_to_string(root.join(CONTINUED_FILE)).unwrap();
        assert!(!beside.contains("Anna"));

        let rows = history.delete(&longer).unwrap();
        service.forget_deleted(&rows, &[longer]).unwrap();
        assert_eq!(read_continued(&root).get(), BTreeMap::new());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_dictation_that_cannot_be_continued_stays_as_it_was() {
        let root = temp_root("continue-not");
        let history = HistoryStore::new(root.join("History"));
        let service = RoadmapService::open(&root);
        keep(&history, "old", "Ship it Friday.", 1.0, 46.0 * 60.0);
        let before = history.load();
        let go_on = |id: &str| {
            let said = part("both", "More.", &[0.1; 800]);
            service.continue_dictation(&history, &TakeFolder::new(&root), id, said)
        };
        assert_eq!(go_on("old"), Err(ContinueError::TooLate));
        assert!(matches!(go_on("gone"), Err(ContinueError::Failed(_))));

        // It was deleted while more was said, and can still come back.
        keep(&history, "deleted", "Call Anna.", 1.0, 60.0);
        service.just_deleted().hide(vec!["deleted".into()]);
        assert!(matches!(go_on("deleted"), Err(ContinueError::Failed(_))));
        service.just_deleted().put_back();
        history.delete("deleted").unwrap();

        // Its sound cannot be read, so the two could not play as one.
        keep(&history, "broken", "Bring the contract.", 1.0, 60.0);
        let broken = history.load().remove(0);
        std::fs::write(history.audio_path(&broken).unwrap(), b"not a sound").unwrap();
        assert!(matches!(go_on("broken"), Err(ContinueError::Failed(_))));
        assert_eq!(history.load(), [vec![broken], before].concat());

        // The disk takes the words of both and not their sound. A folder in
        // the place of the sound fails in the same way.
        keep(&history, "whole", "Call Anna.", 1.0, 60.0);
        let before = history.load();
        std::fs::create_dir(root.join("History").join("both.wav")).unwrap();
        assert!(matches!(go_on("whole"), Err(ContinueError::Failed(_))));
        assert_eq!(history.load(), before);
        assert!(history.audio_path(&before[0]).is_some());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// The flags of a recording are its own: "Keep dictations: Never" is about
    /// dictations.
    #[test]
    fn a_recording_keeps_its_flags_until_it_is_deleted() {
        let root = temp_root("recording-flags");
        let service = RoadmapService::open(&root);
        service.flag_recording("recording", 84_000).unwrap();
        service.flag_recording("recording", 12_000).unwrap();
        // Every dictation is deleted.
        service.forget_deleted(&[], &["note".into()]).unwrap();

        let reopened = RoadmapService::open(&root);
        let flags = reopened.get_moment_flags("recording");
        let times: Vec<u64> = flags.iter().map(|flag| flag.offset_ms).collect();
        assert_eq!(times, [12_000, 84_000]);
        reopened.forget_flags("recording").unwrap();
        let again = RoadmapService::open(&root);
        assert!(again.get_moment_flags("recording").is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// 0.64 kept every part of a continued dictation again, with its words.
    #[test]
    fn the_second_copy_of_the_words_that_0_64_kept_is_removed() {
        let root = temp_root("old-parts");
        std::fs::write(
            root.join(OLD_PARTS_FILE),
            r#"{"roll-1": {"ramble_id": "roll-1", "created_at": 100.0, "last_updated_at": 900.0,
                "segments": [{"segment_id": "a", "recorded_at": 100.0, "duration_secs": 1.0,
                "text": "Ship it Friday."}]}}"#,
        )
        .unwrap();
        let service = RoadmapService::open(&root);
        assert!(!root.join(OLD_PARTS_FILE).exists());
        assert_eq!(
            service.continued.lock().unwrap().get(),
            BTreeMap::from([("roll-1".to_string(), 900.0)])
        );
        assert_eq!(read_continued(&root).get().len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn the_search_finds_dictations_and_the_place_in_a_recording() {
        use crate::meetings::format::{
            new_uuid_v4, system_time_from_unix_secs, MeetingChannel, MeetingRecordingMetadata,
            MeetingTranscript, MeetingUtterance, SystemAudioSummary,
        };
        let root = temp_root("search");
        let history = HistoryStore::new(root.join("History"));
        let service = RoadmapService::open(&root);
        keep(&history, "note", "The budget is final.", 0.1, 60.0);
        history
            .record_marked(
                "Somebody else's budget.",
                None,
                ramble_history::KEEP_ALL,
                ReferenceDate::now(),
                "stranger".into(),
                true,
            )
            .unwrap();

        let meetings = MeetingStore::new(root.join("Recordings"));
        let id = new_uuid_v4();
        std::fs::create_dir_all(meetings.directory(&id)).unwrap();
        let meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_700_000_000),
            SystemAudioSummary::default(),
        );
        meetings.write_metadata(&meta, false).unwrap();
        let mut transcript = MeetingTranscript::default();
        for (start, text) in [(0.0, "Good morning."), (85.0, "We doubled the budget.")] {
            transcript.utterances.push(MeetingUtterance::new(
                MeetingChannel::System,
                start,
                start + 4.0,
                text,
                false,
            ));
        }
        meetings.write_transcript(&id, &transcript, false).unwrap();

        let found = service.search(&history, Some(&meetings), "budget");
        let places: Vec<(&str, Option<u64>)> = found
            .exact
            .iter()
            .map(|hit| (hit.id.as_str(), hit.start_ms))
            .collect();
        assert_eq!(places, [("note", None), (id.as_str(), Some(85_000))]);
        assert!(found.related.is_empty(), "another voice is not an answer");

        // Deleted a moment ago, and brought back.
        let deleted = service.just_deleted();
        deleted.hide(vec!["note".into(), id.clone()]);
        let nothing = service.search(&history, Some(&meetings), "budget");
        assert!(nothing.exact.is_empty() && nothing.related.is_empty());
        deleted.put_back();
        let again = service.search(&history, Some(&meetings), "budget");
        assert_eq!(again.exact.len(), 2);
        let _ = std::fs::remove_dir_all(&root);
    }
}
