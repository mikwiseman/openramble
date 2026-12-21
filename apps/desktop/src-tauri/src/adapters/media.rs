//! Platform-safe media auto-pause during dictation.
//!
//! Only pauses media players that are actively playing when recording begins,
//! and resumes only those exact players when the take ends or is cancelled.
//! Platforms without a safe, non-toggling playback-state query (Windows/macOS
//! desktop shell without WinRT/MediaRemote bindings) no-op cleanly rather than
//! sending a blind play/pause keystroke that would start silent media.

use std::sync::{Arc, Mutex};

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

            let Ok(output) = Command::new("playerctl")
                .args([
                    "--all-players",
                    "--format",
                    "{{playerName}}\t{{status}}",
                    "status",
                ])
                .output()
            else {
                return Vec::new();
            };
            if !output.status.success() {
                return Vec::new();
            }
            let stdout = String::from_utf8_lossy(&output.stdout);
            let active = parse_playing_mpris_players(&stdout);
            let mut paused = Vec::new();
            for player in active {
                let ok = Command::new("playerctl")
                    .args(["--player", &player, "pause"])
                    .status()
                    .is_ok_and(|s| s.success());
                if ok {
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
                let _ = Command::new("playerctl")
                    .args(["--player", player, "play"])
                    .status();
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

/// Stateful controller ensuring only players paused by OpenRamble are resumed,
/// and each pause is resumed at most once across finish, cancel, or failure.
pub struct MediaPauseController {
    backend: Arc<dyn MediaBackend>,
    paused_players: Mutex<Vec<String>>,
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
            paused_players: Mutex::new(Vec::new()),
        }
    }

    /// Called when dictation recording begins.
    pub fn on_recording_start(&self, enabled: bool) {
        if !enabled {
            return;
        }
        let mut guard = self
            .paused_players
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if !guard.is_empty() {
            return;
        }
        let paused = self.backend.pause_playing();
        if !paused.is_empty() {
            *guard = paused;
        }
    }

    /// Called when recording finishes, cancels, or fails to open the mic.
    pub fn on_recording_end(&self) {
        let to_resume = {
            let mut guard = self
                .paused_players
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            std::mem::take(&mut *guard)
        };
        if !to_resume.is_empty() {
            self.backend.resume_players(&to_resume);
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
        assert_eq!(*backend.pause_calls.lock().unwrap(), 0);
        assert!(backend.resumed.lock().unwrap().is_empty());

        // Enabled -> pauses once, resumes exact player once, second end is no-op.
        controller.on_recording_start(true);
        controller.on_recording_start(true);
        assert_eq!(*backend.pause_calls.lock().unwrap(), 1);
        controller.on_recording_end();
        controller.on_recording_end();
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
        controller.on_recording_end();
        assert_eq!(*backend.pause_calls.lock().unwrap(), 1);
        assert!(backend.resumed.lock().unwrap().is_empty());
    }
}
