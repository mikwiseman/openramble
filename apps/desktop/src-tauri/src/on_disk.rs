//! The sound of a dictation on the disk, from its first moment until its words
//! are written.
//!
//! A dictation is recorded into memory, and beside it into a file, so that a
//! crash or a power cut in the middle loses nothing: the next start finds the
//! file and brings it back as a dictation to try again. The file belongs to the
//! person's account alone and goes as soon as the words are written, or when
//! the person deletes the dictation. That is so with "Keep dictations: Never"
//! too, and `docs/privacy.md` says it.
//!
//! A recording in the window can be paused and go on, with another microphone
//! even, so a dictation is one file for each time the microphone was open. A
//! file is bare 16-bit sound with its rate in its name: nothing in it has to be
//! mended after a crash.

use ramble_history::{kept, ReferenceDate};
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, Weak};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// How much of the last sound a power cut may take.
const TO_DISK_EVERY: Duration = Duration::from_secs(1);

/// Where the capture sends what it hears. Never waits for the disk.
pub type Sink = Sender<Vec<f32>>;

/// The folder the unfinished dictations are in.
pub struct TakeFolder {
    path: PathBuf,
    /// The names of those whose files somebody in this run holds.
    held: Mutex<Vec<Weak<str>>>,
    /// Count of clears, so files claimed from an earlier run are not restored
    /// after Delete all.
    clears: AtomicU64,
}

impl TakeFolder {
    pub fn new(support_root: &Path) -> Self {
        TakeFolder {
            path: support_root.join("Unfinished"),
            held: Mutex::default(),
            clears: AtomicU64::new(0),
        }
    }

    /// A new dictation. Nothing is written before its microphone is open.
    pub fn begin(&self, id: String) -> TakeFiles {
        let id: Arc<str> = id.into();
        let mut held = self.held.lock().unwrap_or_else(|gone| gone.into_inner());
        held.retain(|one| one.strong_count() > 0);
        held.push(Arc::downgrade(&id));
        TakeFiles {
            folder: self.path.clone(),
            id,
            parts: Vec::new(),
            writer: None,
            is_gone: Arc::default(),
            cleared_at: self.clears.load(Ordering::SeqCst),
        }
    }

    fn unheld(&self, id: String, cleared_at: u64) -> TakeFiles {
        TakeFiles {
            folder: self.path.clone(),
            id: id.into(),
            parts: Vec::new(),
            writer: None,
            is_gone: Arc::default(),
            cleared_at,
        }
    }

    /// The dictations that are here and belong to nobody: asked for at the
    /// start, before the first one of this run.
    pub fn left_behind(&self) -> Vec<TakeFiles> {
        let cleared_at = self.clears.load(Ordering::SeqCst);
        let mut takes: Vec<TakeFiles> = Vec::new();
        let mut names: Vec<String> = self.names().collect();
        names.sort();
        let mut notes = Vec::new();
        for name in names {
            let Some((id, _)) = part_of(&name) else {
                if name.ends_with(".wav") {
                    // A copy on its way into History.
                    let _ = kept::remove(&self.path.join(name));
                } else if name.ends_with(TRIED) || name.ends_with(LOCKED) {
                    notes.push(name);
                }
                continue;
            };
            let part = self.path.join(&name);
            match takes.last_mut().filter(|take| *take.id == *id) {
                Some(take) => take.parts.push(part),
                None => {
                    let mut take = self.unheld(id.to_string(), cleared_at);
                    take.parts.push(part);
                    takes.push(take);
                }
            }
        }
        for name in notes {
            let path = self.path.join(name);
            if !takes
                .iter()
                .any(|take| take.note() == path || take.lock_note() == path)
            {
                let _ = kept::remove(&path);
            }
        }
        takes
    }

    pub fn clears(&self) -> u64 {
        self.clears.load(Ordering::SeqCst)
    }

    /// Whether the folder was cleared after `files` was claimed.
    pub fn was_cleared_since(&self, files: &TakeFiles) -> bool {
        self.clears.load(Ordering::SeqCst) != files.cleared_at
    }

    /// Remove everything that is here, but for the dictations whose files
    /// somebody holds.
    pub fn clear(&self) -> io::Result<()> {
        self.clear_including(&HashSet::new())
    }

    /// Remove everything unheld, plus any held dictations named in `also`.
    pub fn clear_including(&self, also: &HashSet<String>) -> io::Result<()> {
        self.clears.fetch_add(1, Ordering::SeqCst);
        let held = self.held.lock().unwrap_or_else(|gone| gone.into_inner());
        let held: Vec<Arc<str>> = held.iter().filter_map(Weak::upgrade).collect();
        let mut done = Ok(());
        for name in self.read_names()? {
            let id = name.split(['-', '.']).next();
            let keep =
                id.is_some_and(|id| held.iter().any(|one| &**one == id) && !also.contains(id));
            if !keep {
                done = done.and(kept::remove(&self.path.join(name)));
            }
        }
        done
    }

    /// Where a file may stand for a moment, out of everybody else's sight.
    pub fn passing(&self, id: &str) -> PathBuf {
        // If this fails, so does writing there, and that is where it is seen.
        let _ = make_private(&self.path);
        self.path.join(format!("{id}.wav"))
    }

    /// Remember that a dictation in History waits for the recognizer. One that
    /// was heard and came to nothing does not: the start of the app would try
    /// it for ever.
    pub fn mark(&self, id: &str) {
        if let Err(error) = make_private(&self.path).and_then(|()| File::create(self.marked(id))) {
            eprintln!("A dictation will not be tried again by itself: {error}");
        }
    }

    pub fn is_marked(&self, id: &str) -> bool {
        self.marked(id).exists()
    }

    pub fn unmark(&self, id: &str) {
        let _ = kept::remove(&self.marked(id));
    }

    /// Forget the marks of dictations that are no longer in History.
    pub fn unmark_all_but(&self, ids: &[String]) {
        for name in self.names() {
            if let Some(id) = name.strip_suffix(".again") {
                if !ids.iter().any(|kept| kept == id) {
                    self.unmark(id);
                }
            }
        }
    }

    fn marked(&self, id: &str) -> PathBuf {
        self.path.join(format!("{id}.again"))
    }

    fn read_names(&self) -> io::Result<Vec<String>> {
        let entries = match fs::read_dir(&self.path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            entries => entries?,
        };
        let names = entries.map(|entry| Ok(entry?.file_name().into_string().ok()));
        names.filter_map(Result::transpose).collect()
    }

    fn names(&self) -> impl Iterator<Item = String> {
        self.read_names().unwrap_or_default().into_iter()
    }
}

/// What the name of the note ends with that a dictation was tried again.
const TRIED: &str = ".tried";
/// This audio may only be read again at the person's request.
const LOCKED: &str = ".locked";

/// The files of one dictation. Dropping it leaves them where they are, for the
/// next start to find: only [`TakeFiles::remove`] takes them away.
pub struct TakeFiles {
    folder: PathBuf,
    id: Arc<str>,
    parts: Vec<PathBuf>,
    writer: Option<JoinHandle<()>>,
    /// Set before the files are removed, for a writer that has yet to make one.
    is_gone: Arc<AtomicBool>,
    /// Clear count of the folder when these files were opened or claimed.
    cleared_at: u64,
}

impl TakeFiles {
    /// The dictation has this name in History too, so that the next start sees
    /// what is written already, wherever a crash comes.
    pub fn id(&self) -> &str {
        &self.id
    }

    /// Lets Delete all retire a closed take's file before its owner drops it.
    pub fn gone_flag(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.is_gone)
    }

    #[cfg(test)]
    pub fn files(&self) -> impl Iterator<Item = &Path> {
        self.parts.iter().map(PathBuf::as_path)
    }

    /// Whether recognizing it again was begun and never came to an end: its
    /// sound ends the app itself.
    pub fn is_tried(&self) -> bool {
        self.note().exists()
    }

    /// Note that it is being tried, or that the app has outlived it.
    pub fn note_trying(&self, is_trying: bool) {
        let _ = if is_trying {
            File::create(self.note()).map(drop)
        } else {
            kept::remove(&self.note())
        };
    }

    fn lock_note(&self) -> PathBuf {
        self.folder.join(format!("{}{LOCKED}", self.id))
    }

    pub fn is_locked(&self) -> bool {
        self.lock_note().try_exists().unwrap_or(true)
    }

    /// If the folder cannot remember the refusal, keep just the in-memory
    /// copy. An unmarked recording would be read automatically after a crash.
    pub fn lock_for_retry(files: &mut Option<Self>) {
        if let Some(take) = files.take() {
            if take.lock_note().exists() || create_private(&take.lock_note()).is_ok() {
                *files = Some(take);
            } else {
                take.remove();
            }
        }
    }

    fn note(&self) -> PathBuf {
        self.folder.join(format!("{}{TRIED}", self.id))
    }

    /// The microphone opens. The file is made beside it: a disk that is busy
    /// with something else costs no first word. When it refuses the file, the
    /// dictation goes on in memory.
    pub fn open(&mut self, rate: u32) -> Sink {
        let name = format!("{}-{:03}-{rate}.pcm", self.id, self.parts.len());
        let path = self.folder.join(name);
        self.parts.push(path.clone());
        let (folder, is_gone) = (self.folder.clone(), Arc::clone(&self.is_gone));
        let (sink, sound) = channel();
        self.writer = Some(std::thread::spawn(move || {
            match make_private(&folder).and_then(|()| create_private(&path)) {
                // The dictation was over before its file was there.
                Ok(_) if is_gone.load(Ordering::SeqCst) => drop(kept::remove(&path)),
                Ok(file) => {
                    write_down(file, &sound, &is_gone);
                    if is_gone.load(Ordering::SeqCst) {
                        let _ = kept::remove(&path);
                    }
                }
                Err(error) => {
                    eprintln!("The sound of this dictation is only in memory: {error}");
                }
            }
        }));
        sink
    }

    /// Wait until everything heard is in the file. For when the microphone has
    /// closed.
    pub fn settle(&mut self) {
        if let Some(writer) = self.writer.take() {
            let _ = writer.join();
        }
    }

    /// The whole dictation at the engine's rate, and when it was recorded.
    pub fn read(&self) -> io::Result<(Vec<f32>, ReferenceDate)> {
        let mut whole = Vec::new();
        let mut recorded = ReferenceDate::now();
        for part in &self.parts {
            let name = part.file_name().and_then(|name| name.to_str());
            let Some((_, rate)) = name.and_then(part_of) else {
                continue;
            };
            let bytes = fs::read(part)?;
            let sound: Vec<f32> = bytes
                .chunks_exact(2)
                .map(|pair| f32::from(i16::from_le_bytes([pair[0], pair[1]])) / 32_768.0)
                .collect();
            whole.extend(ramble_audio::resample(&sound, rate).map_err(io::Error::other)?);
            recorded = ReferenceDate::from_system_time(fs::metadata(part)?.modified()?);
        }
        Ok((whole, recorded))
    }

    /// The words are written, or nobody wants them.
    ///
    /// On Windows a scanner can hold a file for a moment, so this is patient:
    /// one that stayed would bring the dictation back at the next start.
    pub fn remove(self) {
        self.is_gone.store(true, Ordering::SeqCst);
        for file in self.parts.iter().chain([&self.note(), &self.lock_note()]) {
            if let Err(error) = kept::remove(file) {
                eprintln!("The sound of a finished dictation could not be deleted: {error}");
            }
        }
    }
}

/// The dictation and the rate that a file's name gives.
fn part_of(name: &str) -> Option<(&str, u32)> {
    let mut pieces = name.strip_suffix(".pcm")?.split('-');
    let (id, _, rate) = (pieces.next()?, pieces.next()?, pieces.next()?);
    Some((id, rate.parse().ok().filter(|rate| *rate > 0)?))
}

fn write_down(mut file: File, sound: &Receiver<Vec<f32>>, is_gone: &AtomicBool) {
    let mut on_disk = Instant::now();
    for samples in sound {
        if is_gone.load(Ordering::SeqCst) {
            return;
        }
        let bytes: Vec<u8> = samples
            .iter()
            .flat_map(|sample| ((sample.clamp(-1.0, 1.0) * 32_767.0) as i16).to_le_bytes())
            .collect();
        if let Err(error) = file.write_all(&bytes) {
            eprintln!("The rest of this dictation is only in memory: {error}");
            return;
        }
        if on_disk.elapsed() >= TO_DISK_EVERY {
            let _ = file.sync_data();
            on_disk = Instant::now();
        }
    }
}

/// Close the app's own folder to other accounts of this computer: the sound of
/// dictations and recordings is in it. Also one that an earlier version made.
pub fn close_to_others(folder: &Path) -> io::Result<()> {
    make_private(folder)?;
    #[cfg(unix)]
    fs::set_permissions(folder, std::os::unix::fs::PermissionsExt::from_mode(0o700))?;
    Ok(())
}

/// On Windows the folder already belongs to the person's account alone.
fn make_private(folder: &Path) -> io::Result<()> {
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(folder)
}

fn create_private(path: &Path) -> io::Result<File> {
    let mut options = File::options();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    options.open(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn nobody_else_can_open_the_folder_of_an_earlier_version_either() {
        use std::os::unix::fs::PermissionsExt;
        let root = std::env::temp_dir().join(format!("openramble-closed-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        fs::set_permissions(&root, PermissionsExt::from_mode(0o755)).unwrap();
        close_to_others(&root).unwrap();
        let mode = fs::metadata(&root).unwrap().permissions().mode();
        fs::remove_dir_all(&root).unwrap();
        assert_eq!(mode & 0o777, 0o700);
    }

    fn folder(name: &str) -> (PathBuf, TakeFolder) {
        let root = std::env::temp_dir().join(format!("openramble-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let folder = TakeFolder::new(&root);
        (root, folder)
    }

    /// The app is killed while it records: what was said until then is there at
    /// the next start, whole, with both openings of the microphone in order.
    #[test]
    fn a_dictation_cut_off_by_a_crash_is_found_with_all_its_sound() {
        let (root, takes) = folder("crash");
        assert!(takes.left_behind().is_empty());

        let mut take = takes.begin("18a".into());
        let first = take.open(16_000);
        first.send(vec![0.5; 8_000]).unwrap();
        first.send(vec![0.25; 8_000]).unwrap();
        drop(first);
        take.settle();
        let second = take.open(16_000);
        second.send(vec![-0.5; 4_000]).unwrap();
        // No goodbye: the file has what the disk was given.
        let file = take.parts[1].clone();
        while fs::metadata(&file).map_or(0, |it| it.len()) < 8_000 {
            std::thread::sleep(Duration::from_millis(1));
        }
        std::mem::forget((take, second));

        let mut found = TakeFolder::new(&root).left_behind();
        assert_eq!(found.len(), 1);
        let found = found.remove(0);
        let (sound, recorded) = found.read().unwrap();
        assert_eq!(sound.len(), 20_000);
        assert!((sound[100] - 0.5).abs() < 0.001 && (sound[12_000] - 0.25).abs() < 0.001);
        assert!((sound[19_000] + 0.5).abs() < 0.001);
        assert!((ReferenceDate::now().0 - recorded.0).abs() < 60.0);

        found.remove();
        assert!(takes.left_behind().is_empty());
        let _ = fs::remove_dir_all(root);
    }

    /// What was said is nobody else's to read, on a computer with more than one
    /// account.
    #[cfg(unix)]
    #[test]
    fn the_sound_on_disk_is_the_persons_alone() {
        use std::os::unix::fs::PermissionsExt;
        let (root, takes) = folder("private");
        let mut take = takes.begin("18a".into());
        drop(take.open(48_000));
        take.settle();
        let mode = |path: &Path| fs::metadata(path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(&take.parts[0]), 0o600);
        assert_eq!(mode(&takes.path), 0o700);
        take.remove();
        let _ = fs::remove_dir_all(root);
    }

    /// A disk that takes nothing costs the file, never the dictation.
    #[test]
    fn a_disk_that_refuses_leaves_the_dictation_in_memory() {
        let (root, takes) = folder("refused");
        fs::create_dir_all(&root).unwrap();
        fs::write(&takes.path, b"a file where the folder belongs").unwrap();
        let mut take = takes.begin("18a".into());
        let sink = take.open(16_000);
        let _ = sink.send(vec![0.5; 8_000]);
        drop(sink);
        take.settle();
        take.remove();
        assert!(takes.left_behind().is_empty());
        let _ = fs::remove_dir_all(root);
    }

    /// The file is made by its writer, so a dictation that ends at once can be
    /// over before that. No file may stay: it would come back as a dictation.
    #[test]
    fn a_dictation_over_before_its_file_is_there_leaves_none() {
        let (root, takes) = folder("brushed");
        for number in 0..200 {
            let mut take = takes.begin(format!("{number:x}"));
            let sink = take.open(16_000);
            let writer = take.writer.take().unwrap();
            take.remove();
            drop(sink);
            writer.join().unwrap();
        }
        assert_eq!(takes.names().count(), 0);
        let _ = fs::remove_dir_all(root);
    }

    /// Delete all takes what an earlier start could not read, and the marks. A
    /// dictation that is being said, or written now, goes on.
    #[test]
    fn clearing_leaves_only_what_is_in_somebodys_hands() {
        let (root, takes) = folder("clear");
        let mut said_now = takes.begin("18a".into());
        drop(said_now.open(16_000));
        let mut left = takes.begin("17f".into());
        drop(left.open(16_000));
        left.settle();
        drop(left);
        takes.mark("17f");
        said_now.settle();
        takes.clear().unwrap();
        assert_eq!(takes.names().collect::<Vec<_>>(), ["18a-000-16000.pcm"]);
        drop(said_now);
        takes.clear().unwrap();
        assert_eq!(takes.names().count(), 0);
        let _ = fs::remove_dir_all(root);
    }

    #[test]
    fn only_marked_dictations_are_tried_again_by_themselves() {
        let (root, takes) = folder("marks");
        takes.mark("a");
        takes.mark("b");
        assert!(takes.is_marked("a") && takes.is_marked("b") && !takes.is_marked("c"));
        assert!(takes.left_behind().is_empty(), "a mark is no dictation");
        takes.unmark("a");
        takes.unmark_all_but(&["a".into()]);
        assert!(!takes.is_marked("a") && !takes.is_marked("b"));
        let _ = fs::remove_dir_all(root);
    }

    /// Delete all must report an unreadable folder instead of claiming success
    /// while old unfinished recordings stay hidden inside it.
    #[test]
    fn clearing_reports_an_unreadable_folder_and_allows_a_missing_one() {
        let (root, takes) = folder("clear-unreadable");
        takes.clear().unwrap();

        fs::create_dir_all(&root).unwrap();
        fs::write(&takes.path, b"not a folder").unwrap();
        assert!(takes.clear().is_err());
        let _ = fs::remove_dir_all(root);
    }

    #[cfg(unix)]
    #[test]
    fn clearing_reports_a_denied_directory_and_keeps_its_recording_until_readable() {
        use std::os::unix::fs::PermissionsExt;

        struct Restore(PathBuf);
        impl Drop for Restore {
            fn drop(&mut self) {
                let _ = fs::set_permissions(&self.0, PermissionsExt::from_mode(0o700));
            }
        }

        let (root, takes) = folder("clear-denied");
        let mut left = takes.begin("18a".into());
        let sink = left.open(16_000);
        sink.send(vec![0.25; 8_000]).unwrap();
        drop(sink);
        left.settle();
        drop(left);

        fs::set_permissions(&takes.path, PermissionsExt::from_mode(0o000)).unwrap();
        let restore = Restore(takes.path.clone());
        let denied = fs::read_dir(&takes.path).is_err();
        if denied {
            assert!(takes.clear().is_err());
        }
        drop(restore);

        if denied {
            assert_eq!(takes.left_behind().len(), 1);
            takes.clear().unwrap();
        }
        assert!(takes.left_behind().is_empty());
        let _ = fs::remove_dir_all(root);
    }
}
