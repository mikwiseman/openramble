//! The one place in this application that touches the network.
//!
//! The macOS app allows exactly two network areas — explicit model downloads and
//! update checks — and `scripts/check-network-surface.sh` enforces that by
//! filename. This module is the Rust half of the first area, and the gate knows
//! its name for the same reason: a promise that is checked only by intention is
//! not checked.
//!
//! What happens here is deliberately thin. Which URLs exist, in what order, and
//! whether the bytes are the right bytes are all decided by `ramble-model`,
//! which has no network access of its own. This module moves bytes and nothing
//! else, so the rules cannot quietly fork between platforms.

use ramble_model::store::digest_of;
use ramble_model::{ManifestFile, ModelStore};
use reqwest::header::{CONTENT_RANGE, ETAG, IF_RANGE, RANGE};
use reqwest::StatusCode;
use std::io::Write;
use std::path::PathBuf;

#[derive(Debug)]
pub enum DownloadError {
    /// Every source failed. Carries the last reason, which is the one worth
    /// showing.
    AllSourcesFailed(String),
    /// A redirect left the hosts we are willing to talk to.
    ///
    /// Refused rather than followed: a download that can be redirected anywhere
    /// is a download that can be pointed at anything.
    UnapprovedRedirect(String),
    Write(String),
    Corrupt(String),
    Cancelled,
}

impl std::fmt::Display for DownloadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DownloadError::AllSourcesFailed(detail) => write!(
                f,
                "The voice model could not be downloaded: {detail}. \
                 Check the connection and try again."
            ),
            DownloadError::UnapprovedRedirect(host) => write!(
                f,
                "The download was redirected to an unexpected server ({host}) and was stopped."
            ),
            DownloadError::Write(detail) => {
                write!(f, "The voice model could not be saved: {detail}")
            }
            DownloadError::Corrupt(detail) => write!(
                f,
                "The downloaded voice model did not match what was expected ({detail}). \
                 Nothing was installed."
            ),
            DownloadError::Cancelled => write!(f, "The download was cancelled."),
        }
    }
}

impl std::error::Error for DownloadError {}

/// Hosts this application will talk to, after redirects included.
///
/// Both are release-asset or model hosts that redirect to their own CDNs, so the
/// list carries those too. Anything else is refused.
fn is_approved(host: &str) -> bool {
    const APPROVED: &[&str] = &[
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "huggingface.co",
        "hf.co",
        "cdn-lfs.huggingface.co",
        "cdn-lfs-us-1.huggingface.co",
    ];
    APPROVED
        .iter()
        .any(|approved| host == *approved || host.ends_with(&format!(".{approved}")))
}

/// How many times one source is tried before handing over to the next.
///
/// Three. A source that has failed three times running is not blinking: it is
/// down, and the mirror is the better answer. An attempt that brought a good
/// part of the file is no failure of the source.
const ATTEMPTS_PER_SOURCE: usize = 3;

/// Progress, as a fraction and in bytes.
pub type ProgressFn = dyn Fn(u64, u64) + Send + Sync;

/// How often progress is told. A fast line brings thousands of pieces a second,
/// and a page that draws each one is still drawing, and hears no click, long
/// after the last has come.
const TELL_EVERY: std::time::Duration = std::time::Duration::from_millis(100);

/// How much of a file an attempt has to bring to count as going well.
///
/// A line that drops every few minutes still gets there, because every attempt
/// goes on where the last one stopped. Only attempts that bring next to nothing
/// count against a source.
const WORTH_COUNTING: u64 = 8 << 20;

/// A file on its way here, beside the install and not in it.
///
/// It is named after the contents it is to have, so it can only ever be
/// finished as that file, and it outlives a dropped connection and the app.
struct Part {
    bytes: PathBuf,
    /// The address the bytes came from and the version it named, for `If-Range`.
    version: PathBuf,
}

const PART_PREFIX: &str = ".part-";

impl Part {
    fn of(store: &ModelStore, file: &ManifestFile) -> Self {
        let bytes = store.layout.model_directory().join(Self::name(file));
        let version = bytes.with_extension("version");
        Part { bytes, version }
    }

    fn name(file: &ManifestFile) -> String {
        let name = file.sha256.get(..16).unwrap_or(&file.sha256);
        format!("{PART_PREFIX}{name}")
    }

    fn length(&self) -> u64 {
        std::fs::metadata(&self.bytes).map_or(0, |found| found.len())
    }

    fn version_at(&self, url: &str) -> Option<String> {
        let known = std::fs::read_to_string(&self.version).ok()?;
        let (from, version) = known.split_once('\n')?;
        (from == url).then(|| version.to_string())
    }

    /// A weak version says two files read alike, not that they are the same
    /// bytes, so it cannot vouch for a file put together from two answers.
    fn remember_version(&self, url: &str, version: Option<&str>) {
        let _ = match version.filter(|version| !version.starts_with("W/")) {
            Some(version) => std::fs::write(&self.version, format!("{url}\n{version}")),
            None => std::fs::remove_file(&self.version),
        };
    }

    fn forget(&self) {
        let _ = std::fs::remove_file(&self.bytes);
        let _ = std::fs::remove_file(&self.version);
    }
}

/// Remove what is left of downloads, except of the files `wanted` names: each
/// can hold hundreds of megabytes, and nothing else would clean them up.
fn sweep_parts(store: &ModelStore, wanted: &[ManifestFile]) {
    let names: Vec<String> = wanted.iter().map(Part::name).collect();
    let Ok(entries) = std::fs::read_dir(store.layout.model_directory()) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        let is_wanted = names.iter().any(|wanted| name.starts_with(wanted.as_str()));
        if name.starts_with(PART_PREFIX) && !is_wanted {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// Fetch every file the manifest names, verify it, and promote it.
///
/// Nothing becomes the install until every byte has been checked, because a
/// half-downloaded model that loads is worse than none: it fails at dictation
/// time, when a person is mid-sentence.
///
/// What a dropped connection leaves stays for the next attempt, also after the
/// app was closed. What a person cancelled, what a full disk cut short, and what
/// turned out to be the wrong bytes does not: the first said no, the second
/// needs the room, and the third is worth nothing.
pub fn install(
    store: &ModelStore,
    progress: &ProgressFn,
    cancelled: &(dyn Fn() -> bool + Send + Sync),
) -> Result<(), DownloadError> {
    let result = fetch_and_promote(store, progress, cancelled);
    match &result {
        Err(DownloadError::AllSourcesFailed(_) | DownloadError::UnapprovedRedirect(_)) => {}
        Ok(())
        | Err(DownloadError::Cancelled | DownloadError::Write(_) | DownloadError::Corrupt(_)) => {
            sweep_parts(store, &[]);
        }
    }
    result
}

fn fetch_and_promote(
    store: &ModelStore,
    progress: &ProgressFn,
    cancelled: &(dyn Fn() -> bool + Send + Sync),
) -> Result<(), DownloadError> {
    let manifest = &store.manifest;
    // Left over from an attempt that did not finish; each can hold 739 MB.
    let _ = store.sweep_stale_staging();
    sweep_parts(store, &manifest.files);

    let mut fetch = Fetch {
        is_approved,
        pause: std::time::Duration::from_secs(2),
        already_done: 0,
        total: manifest.total_byte_count() as u64,
        progress,
        cancelled,
    };
    for file in &manifest.files {
        let addresses: Vec<String> = manifest
            .sources()
            .iter()
            .map(|source| source.url(file))
            .collect();
        fetch.fetch_one(&addresses, file, &Part::of(store, file))?;
        fetch.already_done += file.byte_count as u64;
    }
    if cancelled() {
        return Err(DownloadError::Cancelled);
    }

    let attempt = format!(
        "{:x}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|since| since.as_nanos())
            .unwrap_or(0)
    );
    let staging = store.layout.staging_directory(&attempt);
    let engine = store.layout.engine_directory_inside(&staging);
    let unwritten = |error: &dyn std::fmt::Display| DownloadError::Write(error.to_string());
    let result = (|| {
        for file in &manifest.files {
            let destination = store
                .layout
                .destination(file, &engine)
                .map_err(|error| unwritten(&error))?;
            if let Some(parent) = destination.parent() {
                std::fs::create_dir_all(parent).map_err(|error| unwritten(&error))?;
            }
            std::fs::rename(Part::of(store, file).bytes, &destination)
                .map_err(|error| unwritten(&error))?;
        }
        store
            .promote(&staging)
            .map_err(|error| DownloadError::Corrupt(error.to_string()))
    })();
    if result.is_err() {
        let _ = std::fs::remove_dir_all(&staging);
    }
    result
}

/// How the bytes of one install are brought here.
struct Fetch<'a> {
    is_approved: fn(&str) -> bool,
    /// How long to wait after a first failure; twice that after the second.
    pause: std::time::Duration,
    /// What the files before this one came to.
    already_done: u64,
    total: u64,
    progress: &'a (dyn Fn(u64, u64) + Send + Sync),
    cancelled: &'a (dyn Fn() -> bool + Send + Sync),
}

impl Fetch<'_> {
    /// Bring one file here whole, from the first address that has it.
    fn fetch_one(
        &self,
        addresses: &[String],
        file: &ManifestFile,
        part: &Part,
    ) -> Result<(), DownloadError> {
        let mut last_error = String::from("no source was reachable");

        for url in addresses {
            let mut failures = 0;
            while failures < ATTEMPTS_PER_SOURCE {
                if (self.cancelled)() {
                    return Err(DownloadError::Cancelled);
                }
                let before = part.length();
                match self.try_fetch(url, file, part) {
                    Ok(()) => return Ok(()),
                    Err(error) => {
                        last_error = worth_another_try(error)?;
                        if part.length() >= before.saturating_add(WORTH_COUNTING) {
                            failures = 0;
                        }
                        failures += 1;
                        // Back off a little between attempts on the same source.
                        if failures < ATTEMPTS_PER_SOURCE {
                            std::thread::sleep(self.pause * (1 << (failures - 1)));
                        }
                    }
                }
            }
        }
        Err(DownloadError::AllSourcesFailed(last_error))
    }

    /// One request: the whole file, or what is still missing of it.
    fn try_fetch(&self, url: &str, file: &ManifestFile, part: &Part) -> Result<(), DownloadError> {
        let expected = file.byte_count as u64;
        let unreachable = |error: &dyn std::fmt::Display| {
            // The address is the app's own, and the person needs only the reason.
            DownloadError::AllSourcesFailed(error.to_string())
        };
        let unwritten = |error: std::io::Error| DownloadError::Write(error.to_string());
        if part.length() > expected {
            part.forget();
        }
        let have = part.length();

        if have < expected {
            let is_approved = self.is_approved;
            let client = reqwest::blocking::Client::builder()
                // Redirects are inspected rather than followed blindly.
                .redirect(reqwest::redirect::Policy::custom(
                    move |attempt| match attempt.url().host_str() {
                        Some(host) if is_approved(host) => attempt.follow(),
                        _ => attempt.stop(),
                    },
                ))
                .build()
                .map_err(|error| unreachable(&error))?;

            let known = part.version_at(url);
            let mut request = client.get(url);
            if have > 0 {
                request = request.header(RANGE, format!("bytes={have}-"));
                // The rest of a file that has changed since is the rest of
                // another file. With this the server sends all of it instead.
                if let Some(version) = &known {
                    request = request.header(IF_RANGE, version);
                }
            }
            let mut response = request.send().map_err(|error| unreachable(&error))?;

            let landed = response.url().host_str().unwrap_or_default().to_string();
            if !is_approved(&landed) {
                return Err(DownloadError::UnapprovedRedirect(landed));
            }
            let named = |name| response.headers().get(name)?.to_str().ok();
            let version = named(ETAG).map(str::to_string);
            let is_the_rest = named(CONTENT_RANGE)
                .is_some_and(|range| range == format!("bytes {have}-{}/{expected}", expected - 1))
                && (known.is_none() || version.is_none() || known == version);
            let status = response.status();
            let from = match status {
                StatusCode::PARTIAL_CONTENT if is_the_rest => have,
                StatusCode::PARTIAL_CONTENT | StatusCode::RANGE_NOT_SATISFIABLE => {
                    // Not the rest of this file: start over at the next attempt.
                    part.forget();
                    return Err(DownloadError::AllSourcesFailed(
                        "the file on the server has changed".into(),
                    ));
                }
                // All of it, from a server that ignores where to go on, or
                // whose file has changed.
                status if status.is_success() => 0,
                status => {
                    return Err(DownloadError::AllSourcesFailed(format!(
                        "the server answered {status}"
                    )));
                }
            };
            // A server that offers something else entirely must not cost what
            // is here already.
            if let Some(offered) = response.content_length().map(|rest| from + rest) {
                if offered != expected {
                    return Err(DownloadError::AllSourcesFailed(format!(
                        "the server offers {offered} bytes, expected {expected}"
                    )));
                }
            }

            if let Some(parent) = part.bytes.parent() {
                std::fs::create_dir_all(parent).map_err(unwritten)?;
            }
            let mut sink = std::fs::OpenOptions::new()
                .create(true)
                .write(true)
                .append(from > 0)
                .truncate(from == 0)
                .open(&part.bytes)
                .map_err(unwritten)?;
            if from == 0 {
                part.remember_version(url, version.as_deref());
            }

            let mut here = from;
            let tell = |here| (self.progress)(self.already_done + here, self.total);
            tell(here);
            let mut told = std::time::Instant::now();
            let mut buffer = vec![0_u8; 1 << 20];
            loop {
                if (self.cancelled)() {
                    return Err(DownloadError::Cancelled);
                }
                let read = std::io::Read::read(&mut response, &mut buffer)
                    .map_err(|error| unreachable(&error))?;
                if read == 0 {
                    break;
                }
                sink.write_all(&buffer[..read]).map_err(unwritten)?;
                here += read as u64;
                if told.elapsed() >= TELL_EVERY {
                    tell(here);
                    told = std::time::Instant::now();
                }
            }
            tell(here);

            // The size is checked here so a truncated transfer goes on, at this
            // source or the next, rather than failing at the very end.
            if here != expected {
                return Err(DownloadError::AllSourcesFailed(format!(
                    "received {here} bytes, expected {expected}"
                )));
            }
        }

        // `promote` checks every file. One put together from several answers is
        // checked here as well, so that a wrong half costs this file and not
        // the whole install.
        if have > 0 {
            let digest = digest_of(&part.bytes).map_err(unwritten)?;
            if !digest.eq_ignore_ascii_case(&file.sha256) {
                part.forget();
                return Err(DownloadError::Corrupt(format!(
                    "{}: the contents do not match the manifest",
                    file.path
                )));
            }
        }
        Ok(())
    }
}

/// The reason of a failure that another attempt can mend, or the failure itself.
///
/// A redirect off the allowlist is a property of the address, not a bad
/// minute: repeating it knocks on a disallowed host again. And a full disk is
/// as full after half a gigabyte more.
fn worth_another_try(error: DownloadError) -> Result<String, DownloadError> {
    match error {
        DownloadError::AllSourcesFailed(reason) | DownloadError::Corrupt(reason) => Ok(reason),
        DownloadError::Cancelled
        | DownloadError::UnapprovedRedirect(_)
        | DownloadError::Write(_) => Err(error),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_hosts_we_talk_to_are_the_ones_the_manifest_names() {
        assert!(is_approved("github.com"));
        assert!(is_approved("huggingface.co"));
        assert!(is_approved("hf.co"));
        // The CDNs those two redirect to.
        assert!(is_approved("objects.githubusercontent.com"));
        assert!(is_approved("cdn-lfs.huggingface.co"));
        assert!(is_approved("us.aws.cdn.hf.co"));
        assert!(is_approved("cas-bridge.xethub.hf.co"));
    }

    /// A download that can be redirected anywhere is a download that can be
    /// pointed at anything.
    #[test]
    fn anything_else_is_refused_including_lookalikes() {
        for host in [
            "evil.example",
            "github.com.evil.example",
            "nothuggingface.co",
            "nothf.co",
            "hf.co.evil.example",
            "",
        ] {
            assert!(!is_approved(host), "{host} should be refused");
        }
    }

    /// Subdomains of an approved host are approved; a suffix that merely ends
    /// with the same letters is not.
    #[test]
    fn the_match_is_on_a_domain_boundary_not_a_string_suffix() {
        assert!(is_approved("us-1.cdn-lfs.huggingface.co"));
        assert!(!is_approved("evilgithub.com"));
    }

    /// A full disk is said at once, as what it is, and not after six
    /// downloads as a bad connection.
    #[test]
    fn only_a_bad_connection_is_tried_again() {
        let again = worth_another_try(DownloadError::AllSourcesFailed("timed out".into()));
        assert_eq!(
            again.unwrap(),
            "timed out",
            "the reason, without a sentence"
        );
        assert!(matches!(
            worth_another_try(DownloadError::Write("no space left".into())),
            Err(DownloadError::Write(reason)) if reason == "no space left"
        ));
        assert!(
            worth_another_try(DownloadError::UnapprovedRedirect("evil.example".into())).is_err()
        );
        assert!(worth_another_try(DownloadError::Cancelled).is_err());
    }

    #[test]
    fn a_source_is_tried_three_times_before_the_mirror_takes_over() {
        // Three, because the model is 739 MB and a source that failed three
        // times running is down rather than blinking.
        assert_eq!(ATTEMPTS_PER_SOURCE, 3);
    }

    const BODY: &[u8] = b"The quick brown fox jumps over the lazy dog.";

    fn sample() -> ManifestFile {
        ManifestFile {
            path: "voice.gguf".into(),
            byte_count: BODY.len() as i64,
            // printf 'The quick brown fox jumps over the lazy dog.' | sha256sum
            sha256: "ef537f25c895bfa782526529a9b63d97aa631564d5d789c2b765448c8635fb6c".into(),
        }
    }

    /// A folder of the test's own, gone when the test is.
    struct Folder(PathBuf);

    impl Folder {
        fn new() -> Self {
            static NUMBER: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
            let number = NUMBER.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let name = format!("openramble-download-{}-{number}", std::process::id());
            let folder = std::env::temp_dir().join(name);
            std::fs::create_dir_all(&folder).unwrap();
            Folder(folder)
        }

        fn path(&self) -> &std::path::Path {
            &self.0
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// A server that gives each connection the next answer and hangs up, and
    /// remembers what was asked.
    fn server(answers: Vec<Vec<u8>>) -> (String, std::sync::Arc<std::sync::Mutex<Vec<String>>>) {
        use std::io::Read;
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}/voice.gguf", listener.local_addr().unwrap());
        let asked = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen = std::sync::Arc::clone(&asked);
        std::thread::spawn(move || {
            for answer in answers {
                let (mut connection, _) = listener.accept().unwrap();
                let mut request = Vec::new();
                let mut byte = [0_u8; 1];
                while !request.ends_with(b"\r\n\r\n") && connection.read(&mut byte).unwrap() == 1 {
                    request.push(byte[0]);
                }
                seen.lock()
                    .unwrap()
                    .push(String::from_utf8(request).unwrap().to_ascii_lowercase());
                connection.write_all(&answer).unwrap();
            }
        });
        (address, asked)
    }

    /// An answer whose connection breaks after `sent` bytes of `body`.
    fn answer(status: &str, headers: &str, body: &[u8], sent: usize) -> Vec<u8> {
        let head = format!(
            "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n{headers}\r\n",
            body.len()
        );
        [head.as_bytes(), &body[..sent]].concat()
    }

    fn the_rest(from: usize, version: &str) -> Vec<u8> {
        let all = BODY.len();
        let headers = format!(
            "Content-Range: bytes {from}-{}/{all}\r\nETag: {version}\r\n",
            all - 1
        );
        answer("206 Partial Content", &headers, &BODY[from..], all - from)
    }

    fn part_in(directory: &std::path::Path) -> Part {
        Part {
            bytes: directory.join("part"),
            version: directory.join("part.version"),
        }
    }

    fn fetch(addresses: &[String], part: &Part) -> (Result<(), DownloadError>, Vec<u64>) {
        fetch_file(addresses, &sample(), part)
    }

    fn fetch_file(
        addresses: &[String],
        file: &ManifestFile,
        part: &Part,
    ) -> (Result<(), DownloadError>, Vec<u64>) {
        let seen = std::sync::Mutex::new(Vec::new());
        // Borrowed for one call; the progress callback has to be `Send + Sync`.
        let progress = |received: u64, _: u64| seen.lock().unwrap().push(received);
        let result = Fetch {
            is_approved: |host| host == "127.0.0.1",
            pause: std::time::Duration::ZERO,
            already_done: 0,
            total: file.byte_count as u64,
            progress: &progress,
            cancelled: &|| false,
        }
        .fetch_one(addresses, file, part);
        let seen = seen.lock().unwrap().clone();
        (result, seen)
    }

    /// A connection that drops costs what was on the way and nothing more.
    #[test]
    fn a_dropped_download_goes_on_where_it_stopped() {
        let directory = Folder::new();
        let part = part_in(directory.path());
        let (address, asked) = server(vec![
            answer("200 OK", "ETag: \"one\"\r\n", BODY, 20),
            the_rest(20, "\"one\""),
        ]);
        let (result, progress) = fetch(&[address], &part);
        result.unwrap();
        assert_eq!(std::fs::read(&part.bytes).unwrap(), BODY);
        let asked = asked.lock().unwrap();
        assert!(!asked[0].contains("range:"));
        assert!(asked[1].contains("\r\nrange: bytes=20-\r\n"), "{asked:?}");
        assert!(asked[1].contains("\r\nif-range: \"one\"\r\n"), "{asked:?}");
        assert!(
            progress.is_sorted(),
            "it never runs backwards: {progress:?}"
        );
    }

    /// The page draws every word of progress, so a fast line must not flood it.
    #[test]
    fn a_fast_download_tells_its_progress_ten_times_a_second() {
        let directory = Folder::new();
        let part = part_in(directory.path());
        let body = vec![7_u8; 32 << 20];
        let file = ManifestFile {
            byte_count: body.len() as i64,
            ..sample()
        };
        let (address, _) = server(vec![answer("200 OK", "", &body, body.len())]);
        let start = std::time::Instant::now();
        let (result, progress) = fetch_file(&[address], &file, &part);
        result.unwrap();
        let most = 2 + start.elapsed().as_millis() / TELL_EVERY.as_millis();
        assert!(progress.len() as u128 <= most, "{} times", progress.len());
        assert_eq!(progress.last(), Some(&(body.len() as u64)));
    }

    /// The bytes outlive the app, and the mirror can finish what the first
    /// source began. What the first source calls its version means nothing there.
    #[test]
    fn another_source_and_another_day_go_on_too() {
        let directory = Folder::new();
        let part = part_in(directory.path());
        std::fs::write(&part.bytes, &BODY[..12]).unwrap();
        part.remember_version("https://huggingface.co/voice.gguf", Some("\"one\""));
        let (address, asked) = server(vec![the_rest(12, "\"mirror\"")]);
        fetch(&[address], &part).0.unwrap();
        assert_eq!(std::fs::read(&part.bytes).unwrap(), BODY);
        assert!(!asked.lock().unwrap()[0].contains("if-range"));

        // All of it is here already: nothing is asked, and it is still checked.
        fetch(&["http://127.0.0.1:9/none".into()], &part).0.unwrap();
    }

    /// A server that ignores the range, or whose file has changed, sends all
    /// of it. It replaces what is here instead of joining it.
    #[test]
    fn a_whole_answer_starts_from_the_beginning() {
        let directory = Folder::new();
        let part = part_in(directory.path());
        std::fs::write(&part.bytes, b"another file").unwrap();
        let (address, _) = server(vec![answer("200 OK", "", BODY, BODY.len())]);
        fetch(&[address], &part).0.unwrap();
        assert_eq!(std::fs::read(&part.bytes).unwrap(), BODY);
    }

    /// Whatever the server says, a file of the wrong bytes is thrown away and
    /// fetched again whole.
    #[test]
    fn halves_that_do_not_belong_together_are_never_kept() {
        let directory = Folder::new();
        let whole = || answer("200 OK", "", BODY, BODY.len());
        // The rest of a changed file, though the version was named.
        let part = part_in(directory.path());
        std::fs::write(&part.bytes, b"another file").unwrap();
        let (address, _) = server(vec![the_rest(12, "\"two\""), whole()]);
        part.remember_version(&address, Some("\"one\""));
        fetch(&[address], &part).0.unwrap();
        assert_eq!(std::fs::read(&part.bytes).unwrap(), BODY);

        // The same without a version to compare: the contents tell.
        std::fs::write(&part.bytes, b"another file").unwrap();
        let (address, asked) = server(vec![the_rest(12, "\"two\""), whole()]);
        fetch(&[address], &part).0.unwrap();
        assert_eq!(std::fs::read(&part.bytes).unwrap(), BODY);
        assert!(!asked.lock().unwrap()[1].contains("range:"));

        // A range that begins somewhere else, and one that cannot be met.
        for wrong in [
            the_rest(3, "\"one\""),
            answer("416 Range Not Satisfiable", "", b"", 0),
        ] {
            std::fs::write(&part.bytes, &BODY[..12]).unwrap();
            let (address, _) = server(vec![wrong, whole()]);
            fetch(&[address], &part).0.unwrap();
            assert_eq!(std::fs::read(&part.bytes).unwrap(), BODY);
        }
    }

    /// An answer that is not the file, as a sign-in page is, must not cost
    /// what is here already. Nor does a source that is down.
    #[test]
    fn what_is_here_survives_a_source_that_has_nothing() {
        let directory = Folder::new();
        let part = part_in(directory.path());
        std::fs::write(&part.bytes, &BODY[..12]).unwrap();
        let (address, _) = server(vec![
            answer("200 OK", "", b"<html>", 6),
            answer("503 Service Unavailable", "", b"", 0),
            answer("503 Service Unavailable", "", b"", 0),
        ]);
        let (result, _) = fetch(&[address], &part);
        assert!(matches!(result, Err(DownloadError::AllSourcesFailed(_))));
        assert_eq!(std::fs::read(&part.bytes).unwrap(), &BODY[..12]);
    }

    /// A full disk is said at once, and the room is given back.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_full_disk_is_said_at_once() {
        let directory = Folder::new();
        let part = part_in(directory.path());
        std::os::unix::fs::symlink("/dev/full", &part.bytes).unwrap();
        let (address, asked) = server(vec![answer("200 OK", "", BODY, BODY.len())]);
        assert!(matches!(
            fetch(&[address], &part).0,
            Err(DownloadError::Write(_))
        ));
        assert_eq!(asked.lock().unwrap().len(), 1);
    }

    #[test]
    fn only_the_parts_of_files_still_wanted_are_kept() {
        let directory = Folder::new();
        let manifest = ramble_model::Manifest::parse(include_str!("../../model-manifest.json"));
        let store = ModelStore::new(manifest.unwrap(), directory.path());
        let part = Part::of(&store, &store.manifest.files[0]);
        let old = part.bytes.with_file_name(".part-0123456789abcdef");
        std::fs::create_dir_all(part.bytes.parent().unwrap()).unwrap();
        for file in [&part.bytes, &part.version, &old] {
            std::fs::write(file, b"part").unwrap();
        }
        sweep_parts(&store, &store.manifest.files);
        assert!(part.bytes.exists() && part.version.exists() && !old.exists());
        sweep_parts(&store, &[]);
        assert!(!part.bytes.exists() && !part.version.exists());
    }
}
