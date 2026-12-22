//! Platform-safe media auto-pause during dictation.
//!
//! Only pauses media players that are actively playing when recording begins,
//! and resumes only those exact players when the take ends or is cancelled.
//! Platforms without a safe, non-toggling playback-state query (Windows/macOS
//! desktop shell without WinRT/MediaRemote bindings) no-op cleanly rather than
//! sending a blind play/pause keystroke that would start silent media.
//!
//! None of it runs on the dictation key's own path. A player can take its time
//! to answer, or never answer, and the person is already talking.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex, MutexGuard};

/// How long one question to the players may take.
#[cfg(target_os = "linux")]
const PATIENCE: std::time::Duration = std::time::Duration::from_millis(500);

/// Whether this computer lets the app pause what is playing: Linux, with
/// `playerctl` installed. The switch is not offered anywhere else.
pub fn can_pause() -> bool {
    cfg!(target_os = "linux")
        && std::env::var_os("PATH").is_some_and(|path| {
            std::env::split_paths(&path).any(|folder| folder.join("playerctl").is_file())
        })
}

/// What a command printed, or `None` if it could not start or was still
/// running after `limit`; then it is stopped.
#[cfg(any(target_os = "linux", all(test, unix)))]
fn run_within(
    command: &mut std::process::Command,
    limit: std::time::Duration,
) -> Option<std::process::Output> {
    use std::process::Stdio;
    use std::time::{Duration, Instant};

    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let deadline = Instant::now() + limit;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => return child.wait_with_output().ok(),
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(5)),
            Ok(None) | Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
}

/// Platform edge for querying/pausing active media players and resuming them.
pub trait MediaBackend: Send + Sync {
    /// Pause any currently playing media players and return the identifiers
    /// that were actually paused so only they are resumed later.
    fn pause_playing(&self) -> Vec<String>;

    /// Resume the exact players previously paused by [`Self::pause_playing`].
    fn resume_players(&self, players: &[String]);
}

/// Parse lines from `playerctl --all-players --format '{{playerName}}\t{{status}}' status`
/// and return the deduplicated names of players currently in the `Playing` state.
pub fn parse_playing_mpris_players(output: &str) -> Vec<String> {
    let mut playing = Vec::new();
    for line in output.lines() {
        let Some((name, status)) = line.split_once('\t') else {
            continue;
        };
        let name = name.trim();
        let status = status.trim();
        if !name.is_empty()
            && status.eq_ignore_ascii_case("playing")
            && !playing.iter().any(|existing: &String| existing == name)
        {
            playing.push(name.to_string());
        }
    }
    playing
}

/// Real OS media backend (Linux MPRIS via `playerctl`; safe no-op elsewhere).
pub struct SystemMediaBackend;

impl MediaBackend for SystemMediaBackend {
    fn pause_playing(&self) -> Vec<String> {
        #[cfg(target_os = "linux")]
        {
            use std::process::Command;

            let Some(output) = run_within(
                Command::new("playerctl").args([
                    "--all-players",
                    "--format",
                    "{{playerName}}\t{{status}}",
                    "status",
                ]),
                PATIENCE,
            ) else {
                return Vec::new();
            };
            if !output.status.success() {
                return Vec::new();
            }
            let stdout = String::from_utf8_lossy(&output.stdout);
            let active = parse_playing_mpris_players(&stdout);
            let mut paused = Vec::new();
            for player in active {
                let answer = run_within(
                    Command::new("playerctl").args(["--player", &player, "pause"]),
                    PATIENCE,
                );
                // One that did not answer in time may still pause, so it is
                // asked to play again like the rest.
                if answer.is_none_or(|output| output.status.success()) {
                    paused.push(player);
                }
            }
            paused
        }
        #[cfg(not(target_os = "linux"))]
        {
            Vec::new()
        }
    }

    fn resume_players(&self, players: &[String]) {
        #[cfg(target_os = "linux")]
        {
            use std::process::Command;

            for player in players {
                let _ = run_within(
                    Command::new("playerctl").args(["--player", player, "play"]),
                    PATIENCE,
                );
            }
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = players;
        }
    }
}

/// Test backend that never touches host media players.
#[cfg(test)]
pub struct NoopMediaBackend;

#[cfg(test)]
impl MediaBackend for NoopMediaBackend {
    fn pause_playing(&self) -> Vec<String> {
        Vec::new()
    }

    fn resume_players(&self, _players: &[String]) {}
}

enum Job {
    Pause,
    Resume,
    #[cfg(test)]
    Say(Sender<()>),
}

/// Stateful controller ensuring only players paused by OpenRamble are resumed,
/// and each pause is resumed at most once across finish, cancel, or failure.
///
/// One thread does it all, in the order it was asked, so a take that ends
/// while the players are still being paused resumes them right after.
pub struct MediaPauseController {
    backend: Arc<dyn MediaBackend>,
    /// A take is recording, and wants quiet.
    wanted: Arc<AtomicBool>,
    /// The thread's queue, once a take has needed it.
    jobs: Mutex<Option<Sender<Job>>>,
}

impl MediaPauseController {
    pub fn system() -> Self {
        Self::with_backend(Arc::new(SystemMediaBackend))
    }

    #[cfg(test)]
    pub fn noop() -> Self {
        Self::with_backend(Arc::new(NoopMediaBackend))
    }

    pub fn with_backend(backend: Arc<dyn MediaBackend>) -> Self {
        Self {
            backend,
            wanted: Arc::new(AtomicBool::new(false)),
            jobs: Mutex::new(None),
        }
    }

    /// Called once dictation is recording. Returns at once.
    pub fn on_recording_start(&self, enabled: bool) {
        if !enabled {
            return;
        }
        self.wanted.store(true, Ordering::SeqCst);
        let mut jobs = self.jobs();
        if jobs.is_none() {
            *jobs = self.worker();
        }
        if let Some(jobs) = jobs.as_ref() {
            let _ = jobs.send(Job::Pause);
        }
    }

    /// Called when recording finishes or is cancelled. Returns at once.
    pub fn on_recording_end(&self) {
        self.wanted.store(false, Ordering::SeqCst);
        if let Some(jobs) = self.jobs().as_ref() {
            let _ = jobs.send(Job::Resume);
        }
    }

    fn worker(&self) -> Option<Sender<Job>> {
        let (jobs, queue) = channel();
        let backend = Arc::clone(&self.backend);
        let wanted = Arc::clone(&self.wanted);
        std::thread::Builder::new()
            .name("openramble-media".into())
            .spawn(move || {
                let mut paused = Vec::new();
                for job in queue {
                    match job {
                        // A take over before its turn came has nothing to quiet.
                        Job::Pause if paused.is_empty() && wanted.load(Ordering::SeqCst) => {
                            paused = backend.pause_playing();
                        }
                        Job::Pause => {}
                        Job::Resume => {
                            if !paused.is_empty() {
                                backend.resume_players(&std::mem::take(&mut paused));
                            }
                        }
                        #[cfg(test)]
                        Job::Say(done) => {
                            let _ = done.send(());
                        }
                    }
                }
            })
            .ok()
            .map(|_| jobs)
    }

    fn jobs(&self) -> MutexGuard<'_, Option<Sender<Job>>> {
        self.jobs
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Wait until everything asked so far has been done.
    #[cfg(test)]
    pub fn settle(&self) {
        let (done, wait) = channel();
        if let Some(jobs) = self.jobs().as_ref() {
            jobs.send(Job::Say(done)).unwrap();
            wait.recv().unwrap();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct RecordingBackend {
        playing: Mutex<Vec<String>>,
        pause_calls: Mutex<usize>,
        resumed: Mutex<Vec<Vec<String>>>,
    }

    impl RecordingBackend {
        fn new(playing: &[&str]) -> Self {
            Self {
                playing: Mutex::new(playing.iter().map(|s| (*s).to_string()).collect()),
                pause_calls: Mutex::new(0),
                resumed: Mutex::new(Vec::new()),
            }
        }
    }

    impl MediaBackend for RecordingBackend {
        fn pause_playing(&self) -> Vec<String> {
            *self.pause_calls.lock().unwrap() += 1;
            self.playing.lock().unwrap().clone()
        }

        fn resume_players(&self, players: &[String]) {
            self.resumed.lock().unwrap().push(players.to_vec());
        }
    }

    #[test]
    fn parse_playing_mpris_players_selects_only_playing_and_deduplicates() {
        let sample = "\
firefox\tPaused\n\
spotify\tPlaying\n\
vlc\tStopped\n\
spotify\tPlaying\n\
mpv\tplaying\n\
\tPlaying\n";
        assert_eq!(parse_playing_mpris_players(sample), vec!["spotify", "mpv"]);
        assert!(parse_playing_mpris_players("firefox\tPaused\n").is_empty());
        assert!(parse_playing_mpris_players("").is_empty());
    }

    #[test]
    fn controller_pauses_and_resumes_only_when_enabled_and_active() {
        let backend = Arc::new(RecordingBackend::new(&["spotify"]));
        let controller = MediaPauseController::with_backend(Arc::clone(&backend) as _);

        // Disabled -> never touches backend.
        controller.on_recording_start(false);
        controller.on_recording_end();
        controller.settle();
        assert_eq!(*backend.pause_calls.lock().unwrap(), 0);
        assert!(backend.resumed.lock().unwrap().is_empty());

        // Enabled -> pauses once, resumes exact player once, second end is no-op.
        controller.on_recording_start(true);
        controller.on_recording_start(true);
        controller.settle();
        assert_eq!(*backend.pause_calls.lock().unwrap(), 1);
        controller.on_recording_end();
        controller.on_recording_end();
        controller.settle();
        assert_eq!(
            *backend.resumed.lock().unwrap(),
            vec![vec!["spotify".to_string()]]
        );
    }

    #[test]
    fn controller_never_resumes_when_nothing_was_playing() {
        let backend = Arc::new(RecordingBackend::new(&[]));
        let controller = MediaPauseController::with_backend(Arc::clone(&backend) as _);

        controller.on_recording_start(true);
        controller.settle();
        controller.on_recording_end();
        controller.settle();
        assert_eq!(*backend.pause_calls.lock().unwrap(), 1);
        assert!(backend.resumed.lock().unwrap().is_empty());
    }

    /// A player that is slow to answer holds up neither the key nor the end of
    /// the take, and a take shorter than its answer still gives the music back.
    #[test]
    fn a_slow_player_never_holds_the_key_and_is_always_resumed() {
        struct SlowBackend {
            asked: Sender<()>,
            answer: Mutex<std::sync::mpsc::Receiver<()>>,
            resumed: Mutex<Vec<Vec<String>>>,
        }
        impl MediaBackend for SlowBackend {
            fn pause_playing(&self) -> Vec<String> {
                self.asked.send(()).unwrap();
                self.answer.lock().unwrap().recv().unwrap();
                vec!["spotify".into()]
            }
            fn resume_players(&self, players: &[String]) {
                self.resumed.lock().unwrap().push(players.to_vec());
            }
        }

        let (asked, was_asked) = channel();
        let (answer, waits) = channel();
        let backend = Arc::new(SlowBackend {
            asked,
            answer: Mutex::new(waits),
            resumed: Mutex::new(Vec::new()),
        });
        let controller = MediaPauseController::with_backend(Arc::clone(&backend) as _);

        // Both return while the player has not answered: were either to wait
        // for it, this test would never get to the answer below.
        controller.on_recording_start(true);
        was_asked.recv().unwrap();
        controller.on_recording_end();
        assert!(backend.resumed.lock().unwrap().is_empty());

        answer.send(()).unwrap();
        controller.settle();
        assert_eq!(
            *backend.resumed.lock().unwrap(),
            vec![vec!["spotify".to_string()]]
        );
    }

    #[cfg(unix)]
    #[test]
    fn a_command_that_hangs_is_stopped() {
        use std::process::Command;
        use std::time::{Duration, Instant};

        let started = Instant::now();
        let hung = run_within(Command::new("sleep").arg("30"), Duration::from_millis(100));
        assert!(hung.is_none());
        assert!(started.elapsed() < Duration::from_secs(10));

        let answered = run_within(Command::new("echo").arg("spotify"), Duration::from_secs(10));
        assert_eq!(answered.unwrap().stdout, b"spotify\n");
    }
}
