//! Files that hold what a person said or chose: how they are read, written,
//! and kept when they are damaged.
//!
//! - A new file is written beside the old one and on the disk before it takes
//!   its place, so a computer that stops in the middle has one of the two.
//! - A file that is there and makes no sense is set aside under a name that
//!   says when, and never written over.
//! - A file that is there and cannot be read now, because it is locked or not
//!   allowed, is not damaged: nothing starts from empty, and nothing is written.

use serde::{de::DeserializeOwned, Serialize};
use std::io::{Error, ErrorKind, Result, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Why there is a file and not what is in it.
#[derive(Debug)]
pub enum Unread {
    /// It makes no sense. This is what is in it.
    Damaged(Vec<u8>),
    /// It cannot be read now, which says nothing about what is in it.
    Closed(Error),
}

impl From<Unread> for Error {
    fn from(unread: Unread) -> Self {
        match unread {
            Unread::Damaged(_) => ErrorKind::InvalidData.into(),
            Unread::Closed(error) => error,
        }
    }
}

/// What is in a file, or nothing when there is none.
pub fn read<T>(
    path: &Path,
    parse: impl FnOnce(&[u8]) -> Option<T>,
) -> std::result::Result<Option<T>, Unread> {
    match patiently(|| std::fs::read(path)) {
        Ok(bytes) => parse(&bytes).map(Some).ok_or(Unread::Damaged(bytes)),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
        Err(error) => Err(Unread::Closed(error)),
    }
}

pub fn read_json<T: DeserializeOwned>(path: &Path) -> std::result::Result<Option<T>, Unread> {
    read(path, |bytes| serde_json::from_slice(bytes).ok())
}

/// Put `bytes` in the place of a file in one step. Only this person's account
/// may read it. Whatever goes wrong, the file that was there stays.
pub fn write(path: &Path, bytes: &[u8]) -> Result<()> {
    // One name for the new file, so that one that was left behind is replaced
    // by the next, and one writer at a time for that name.
    static WRITING: Mutex<()> = Mutex::new(());
    let _one_at_a_time = WRITING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());

    let folder = path.parent().unwrap_or(Path::new(""));
    std::fs::create_dir_all(folder)?;
    let new = named(path, |name| format!("{name}.tmp.new"));
    remove(&new)?;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let written = options
        .open(&new)
        .and_then(|mut file| {
            file.write_all(bytes)?;
            file.sync_all()
        })
        .and_then(|()| patiently(|| std::fs::rename(&new, path)));
    if written.is_err() {
        let _ = std::fs::remove_file(&new);
        return written;
    }
    // The new name is in the folder, which is on the disk only after this.
    #[cfg(unix)]
    if let Ok(folder) = std::fs::File::open(folder) {
        let _ = folder.sync_all();
    }
    Ok(())
}

pub fn write_json<T: Serialize + ?Sized>(path: &Path, value: &T) -> Result<()> {
    write(path, &serde_json::to_vec(value).map_err(Error::other)?)
}

/// Give a damaged file a name that says when, such as
/// `dictionary.damaged-2026-12-22T18-40-11Z.json`.
pub fn set_aside(path: &Path) -> Result<()> {
    let aside = free_name(path);
    patiently(|| std::fs::rename(path, &aside))
}

/// Keep what was in a damaged file under such a name, and leave the file where
/// it is until something whole takes its place.
pub fn set_aside_copy(path: &Path, bytes: &[u8]) -> Result<()> {
    write(&free_name(path), bytes)
}

/// The files under such names that were once this one.
pub fn aside(path: &Path) -> Result<Vec<PathBuf>> {
    let folder = match std::fs::read_dir(path.parent().unwrap_or(Path::new(""))) {
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
        folder => folder?,
    };
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let start = format!("{stem}{DAMAGED}");
    let mut found = Vec::new();
    for file in folder {
        let file = file?;
        if file.file_name().to_string_lossy().starts_with(&start) {
            found.push(file.path());
        }
    }
    Ok(found)
}

/// How a file is told from the one that takes its place: every one that is
/// written is a new file. For whoever remembers what was in it.
pub type Seen = (u64, SystemTime);

/// Nothing when there is no such file.
pub fn seen(path: &Path) -> Option<Seen> {
    let there = std::fs::metadata(path).ok().filter(|it| it.is_file())?;
    Some((there.len(), there.modified().ok()?))
}

/// Remove a file. One that is not there is removed already.
pub fn remove(path: &Path) -> Result<()> {
    match patiently(|| std::fs::remove_file(path)) {
        Err(error) if error.kind() != ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

/// A file that is read when the app starts and then lives in memory.
#[derive(Debug)]
pub struct Kept<T> {
    path: PathBuf,
    /// Nothing while the file is there and cannot be read.
    value: Option<T>,
    was_damaged: bool,
}

impl<T: Serialize + DeserializeOwned + Default + Clone> Kept<T> {
    pub fn open(path: PathBuf) -> Self {
        let mut kept = Kept {
            path,
            value: None,
            was_damaged: false,
        };
        let _ = kept.value();
        kept
    }

    /// Whether the file was damaged, and is set aside now.
    pub fn was_damaged(&self) -> bool {
        self.was_damaged
    }

    /// What is in the file. One that could not be read is tried again.
    pub fn value(&mut self) -> Result<&mut T> {
        let value = match self.value.take() {
            Some(value) => value,
            None => match read_json(&self.path) {
                Ok(value) => value.unwrap_or_default(),
                Err(Unread::Damaged(_)) => {
                    set_aside(&self.path)?;
                    self.was_damaged = true;
                    T::default()
                }
                Err(Unread::Closed(error)) => return Err(error),
            },
        };
        Ok(self.value.insert(value))
    }

    /// Remove what was damaged and set aside.
    pub fn forget_damaged(&self) -> Result<()> {
        aside(&self.path)?.iter().try_for_each(|file| remove(file))
    }

    /// What is in the file, or how it all starts while it cannot be read.
    pub fn get(&mut self) -> T {
        self.value().cloned().unwrap_or_default()
    }

    /// Write what is in memory, unless the file could not be read.
    pub fn save(&mut self) -> Result<()> {
        self.value()?;
        write_json(&self.path, &self.value)
    }

    /// Write `value`, and keep it once it is written.
    pub fn put(&mut self, value: T) -> Result<()> {
        self.value()?;
        write_json(&self.path, &value)?;
        self.value = Some(value);
        Ok(())
    }
}

/// On Windows a virus scanner or a backup holds a file for a moment.
fn patiently<T>(mut attempt: impl FnMut() -> Result<T>) -> Result<T> {
    const ACCESS_DENIED: i32 = 5;
    const SHARING_VIOLATION: i32 = 32;
    const LOCK_VIOLATION: i32 = 33;
    let mut left = if cfg!(windows) { 20 } else { 0 };
    loop {
        match attempt() {
            Err(error)
                if left > 0
                    && matches!(
                        error.raw_os_error(),
                        Some(ACCESS_DENIED | SHARING_VIOLATION | LOCK_VIOLATION)
                    ) =>
            {
                left -= 1;
                std::thread::sleep(Duration::from_millis(25));
            }
            result => return result,
        }
    }
}

fn named(path: &Path, name: impl FnOnce(&str) -> String) -> PathBuf {
    let old = path.file_name().unwrap_or_default().to_string_lossy();
    path.with_file_name(name(&old))
}

/// What the name of a damaged file has after the name it had.
const DAMAGED: &str = ".damaged-";

fn free_name(path: &Path) -> PathBuf {
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let end = path.extension().unwrap_or_default().to_string_lossy();
    let when = moment(SystemTime::now());
    let mut free = path.with_file_name(format!("{stem}{DAMAGED}{when}.{end}"));
    let mut number = 2;
    while free.symlink_metadata().is_ok() {
        free = path.with_file_name(format!("{stem}{DAMAGED}{when}-{number}.{end}"));
        number += 1;
    }
    free
}

/// `2026-12-22T18-40-11Z`: Windows allows no colon in a name.
fn moment(time: SystemTime) -> String {
    let seconds = time
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs());
    // Howard Hinnant's algorithm, as in `stats`, the other way round.
    let days = seconds / 86_400 + 719_468;
    let (era, day_of_era) = (days / 146_097, days % 146_097);
    let year_of_era =
        (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let month = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * month + 2) / 5 + 1;
    let month = if month < 10 { month + 3 } else { month - 9 };
    let year = year_of_era + era * 400 + u64::from(month <= 2);
    let (hour, minute, second) = (seconds / 3_600 % 24, seconds / 60 % 60, seconds % 60);
    format!("{year:04}-{month:02}-{day:02}T{hour:02}-{minute:02}-{second:02}Z")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(folder: &Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(folder)
            .unwrap()
            .map(|file| file.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }

    #[test]
    fn a_damaged_file_is_set_aside_and_said() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("numbers.json");
        for damaged in ["", "[1,", "{\"other\": 1}"] {
            std::fs::write(&path, damaged).unwrap();
            let mut kept = Kept::<Vec<u32>>::open(path.clone());
            assert!(kept.was_damaged());
            kept.value().unwrap().push(7);
            kept.save().unwrap();
            let mut again = Kept::<Vec<u32>>::open(path.clone());
            assert!(!again.was_damaged(), "it is said once");
            assert_eq!(again.get(), [7]);
        }
        let names = names(folder.path());
        assert_eq!(names.len(), 4, "each has a name of its own: {names:?}");
        assert!(names[0].starts_with("numbers.damaged-20"), "{names:?}");
        let mut kept: Vec<String> = names[..3]
            .iter()
            .map(|name| std::fs::read_to_string(folder.path().join(name)).unwrap())
            .collect();
        kept.sort();
        assert_eq!(kept, ["", "[1,", "{\"other\": 1}"]);

        std::fs::write(folder.path().join("words.damaged-1.json"), "").unwrap();
        Kept::<Vec<u32>>::open(path).forget_damaged().unwrap();
        assert_eq!(
            self::names(folder.path()),
            ["numbers.json", "words.damaged-1.json"]
        );
    }

    /// Locked, or not allowed. A folder in its place fails in the same way.
    #[test]
    fn a_file_that_cannot_be_read_now_is_not_written_and_comes_back() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("numbers.json");
        std::fs::create_dir(&path).unwrap();
        let mut kept = Kept::<Vec<u32>>::open(path.clone());
        assert!(!kept.was_damaged());
        assert!(kept.get().is_empty());
        assert!(kept.save().is_err() && kept.put(vec![1]).is_err());
        assert_eq!(names(folder.path()), ["numbers.json"]);

        // Now it can be read, and what was in it is there.
        std::fs::remove_dir(&path).unwrap();
        std::fs::write(&path, "[1,2]").unwrap();
        kept.value().unwrap().push(3);
        kept.save().unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"[1,2,3]");
    }

    #[test]
    fn what_was_not_written_is_not_there() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("numbers.json");
        let mut kept = Kept::<Vec<u32>>::open(path.clone());
        kept.put(vec![1]).unwrap();
        // a folder in the way of the new file
        std::fs::create_dir(folder.path().join("numbers.json.tmp.new")).unwrap();
        assert!(kept.put(vec![2]).is_err());
        assert_eq!(kept.get(), [1]);
        assert_eq!(std::fs::read(&path).unwrap(), b"[1]");
    }

    #[test]
    fn one_that_was_left_behind_is_replaced() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("numbers.json");
        std::fs::write(folder.path().join("numbers.json.tmp.new"), "[1, 2, 3").unwrap();
        write_json(&path, &[4]).unwrap();
        assert_eq!(names(folder.path()), ["numbers.json"]);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600, "for this person only");
        }
    }

    #[test]
    fn the_name_says_when() {
        let at = |seconds| moment(UNIX_EPOCH + Duration::from_secs(seconds));
        assert_eq!(at(0), "1970-01-01T00-00-00Z");
        assert_eq!(at(1_709_210_096), "2024-02-29T12-34-56Z");
        assert_eq!(at(1_798_761_599), "2026-12-31T23-59-59Z");
    }
}
