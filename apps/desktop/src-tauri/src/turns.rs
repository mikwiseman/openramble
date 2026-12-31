//! Where the commands of the pages run.
//!
//! Tauri runs a plain command on the thread that draws the windows and hears
//! every click, and a `command(async)` on one of the few threads that every
//! answer needs. Most commands read or write a file, ask the sound system or
//! wait for another app, and for that long one of the two would stand still.
//!
//! So they run beside both. Commands that change the same things share a thread
//! and run one after another in the order they were asked, as they did on the
//! window's own: a listing asked for after a deletion does not show what was
//! deleted. What only asks, or takes long and is waited for by nobody else, has
//! a thread to itself.

use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::Duration;
use tauri::ipc::Invoke;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Place {
    /// The thread of the windows: only what touches a window itself, or is
    /// answered from memory and must not wait in a line.
    Window,
    Line(Line),
    /// A thread to itself.
    Own,
}

/// What the commands of one line have in common.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Line {
    /// History, recordings, settings: what is on the disk.
    Files,
    Search,
    /// The dictionary, the numbers and the person's other devices.
    Devices,
    /// Starting and ending what listens to the microphone or the speakers.
    Sound,
    /// The recording made in the window.
    Recorder,
    /// The clipboard, and the words that wait in the take block.
    Words,
    /// The lines in History: each row that comes onto the screen asks for its own.
    Voices,
}

const LINES: usize = Line::Voices as usize + 1;

/// A command that is not named here waits in the line of the files: nothing
/// that is added can stop the window by being forgotten.
pub fn place_of(command: &str) -> Place {
    match command {
        "quit"
        | "take_block"
        | "take_block_fits"
        | "app_version"
        | "library_level"
        | "meeting_level"
        | "cancel_install"
        | "open_new_versions"
        | "open_microphone_settings"
        | "open_meetings_folder"
        | "set_appearance"
        // This one is `async` and hands its work on itself.
        | "make_recording_page" => Place::Window,

        "search_everything" => Place::Line(Line::Search),

        "dictionary" | "add_word" | "remove_word" | "numbers" | "devices" | "add_device"
        | "set_adding_device" | "compare_device" | "forget_device" => Place::Line(Line::Devices),

        "start_meeting"
        | "stop_meeting"
        | "pause_meeting"
        | "resume_meeting"
        | "meeting_status"
        | "set_microphone"
        | "set_voice_lock_enabled"
        | "reset_voice_lock"
        | "start_voice_lock_teaching"
        | "stop_voice_lock_teaching"
        | "forget_lesson"
        | "start_voice_game"
        | "voice_game_says"
        | "leave_voice_game"
        | "install_speaker_model" => Place::Line(Line::Sound),

        "library_record" | "add_moment_flag" => Place::Line(Line::Recorder),

        "copy_history_text"
        | "hebrew_action"
        | "take_block_act"
        | "take_block_copy"
        | "take_block_later" => Place::Line(Line::Words),

        "voice_of" => Place::Line(Line::Voices),

        "microphone" | "microphones" | "microphone_name" | "voice_lock_status" | "platform_surface"
        | "retry_dictation" | "lesson_in_a_cafe" | "voice_game_story" | "voice_game_over_the_goose"
        | "play_recording" | "play_dictation" | "pause_recording"
        | "recording_loudness" | "delete_meeting" | "flag_meeting" | "fix_word" | "save_picture"
        // A person reads what the desktop asks for as long as they like.
        | "ask_desktop" => Place::Own,

        _ => Place::Line(Line::Files),
    }
}

pub type Work = Box<dyn FnOnce() + Send>;

/// Do every one of `works` beside the others, so that one that is stuck holds
/// up none of them, and whoever asked no longer than `within`.
pub fn side_by_side(within: Duration, works: impl IntoIterator<Item = Work>) {
    let (done, all_done) = channel::<()>();
    for work in works {
        let done = done.clone();
        std::thread::spawn(move || {
            work();
            drop(done);
        });
    }
    drop(done);
    let _ = all_done.recv_timeout(within);
}

/// The lines, each with a thread that sleeps while its line is empty.
#[derive(Clone)]
pub struct Turns(Arc<[Sender<Work>; LINES]>);

impl Default for Turns {
    fn default() -> Self {
        Turns(Arc::new(std::array::from_fn(|_| {
            let (line, work) = channel::<Work>();
            std::thread::spawn(move || {
                for one in work {
                    // One that fails is no reason to answer none after it.
                    let _ = catch_unwind(AssertUnwindSafe(one));
                }
            });
            line
        })))
    }
}

impl Turns {
    /// Do `work` once everything that stands in this line is done.
    pub fn take(&self, line: Line, work: impl FnOnce() + Send + 'static) {
        let _ = self.0[line as usize].send(Box::new(work));
    }

    /// Wait until everything that was asked for is done, but not for ever: the
    /// app leaves, and a sound system may never answer.
    /// `false` when something was not.
    pub fn finish(&self, within: Duration) -> bool {
        let (done, all_done) = channel::<()>();
        for line in self.0.iter() {
            let done = done.clone();
            let _ = line.send(Box::new(move || drop(done)));
        }
        drop(done);
        all_done.recv_timeout(within) == Err(RecvTimeoutError::Disconnected)
    }

    /// `handler`, with every command in its place.
    pub fn in_place<R: tauri::Runtime>(
        &self,
        handler: impl Fn(Invoke<R>) -> bool + Send + Sync + 'static,
    ) -> impl Fn(Invoke<R>) -> bool + Send + Sync + 'static {
        let (turns, handler) = (self.clone(), Arc::new(handler));
        move |invoke| {
            let place = place_of(invoke.message.command());
            if place == Place::Window {
                return handler(invoke);
            }
            let handler = Arc::clone(&handler);
            let work = move || {
                let resolver = invoke.resolver.clone();
                if !handler(invoke) {
                    resolver.reject("There is no such command.");
                }
            };
            match place {
                Place::Line(line) => turns.take(line, work),
                _ => drop(tauri::async_runtime::spawn_blocking(work)),
            }
            true
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;
    use std::time::Instant;

    #[test]
    fn a_line_keeps_the_order_and_outlives_a_failure() {
        let turns = Turns::default();
        let done = Arc::new(Mutex::new(Vec::new()));
        for number in 0..200 {
            let done = Arc::clone(&done);
            turns.take(Line::Files, move || {
                assert_ne!(number, 50, "one command fails");
                done.lock().unwrap().push(number);
            });
        }
        turns.finish(Duration::from_secs(10));
        let wanted: Vec<_> = (0..200).filter(|number| *number != 50).collect();
        assert_eq!(*done.lock().unwrap(), wanted);
    }

    /// A sound system that never answers holds up nothing but itself, and the
    /// app can still leave.
    #[test]
    fn a_line_that_is_stuck_holds_up_no_other() {
        let turns = Turns::default();
        let (release, held) = channel::<()>();
        turns.take(Line::Sound, move || {
            let _ = held.recv();
        });
        let (answer, answered) = channel();
        turns.take(Line::Files, move || answer.send(()).unwrap());
        answered.recv_timeout(Duration::from_secs(10)).unwrap();
        assert!(!turns.finish(Duration::from_millis(20)));
        drop(release);
        assert!(turns.finish(Duration::from_secs(10)));
    }

    /// The app leaves while a recording still waits for its microphone: what
    /// is being said into another one is kept, and Quit quits.
    #[test]
    fn what_is_stuck_keeps_nothing_else_from_being_done() {
        let (release, held) = channel::<()>();
        let (keep, kept) = channel();
        let stuck: Work = Box::new(move || {
            let _ = held.recv();
        });
        let keeps: Work = Box::new(move || keep.send(()).unwrap());
        let began = Instant::now();
        side_by_side(Duration::from_millis(500), [stuck, keeps]);
        assert!(kept.recv_timeout(Duration::from_secs(10)).is_ok());
        assert!(began.elapsed() < Duration::from_secs(10));
        drop(release);
    }

    /// The thread of the windows does nothing that can wait for a file, a
    /// device or another app, and what one command changes the next one sees.
    #[test]
    fn commands_that_can_wait_are_not_on_the_thread_of_the_windows() {
        for (command, line) in [
            ("dictation_history", Line::Files),
            ("delete_history_entry", Line::Files),
            ("clear_history", Line::Files),
            ("set_keep_dictations", Line::Files),
            ("list_meetings", Line::Files),
            ("model_report", Line::Files),
            ("a_command_of_tomorrow", Line::Files),
            ("start_meeting", Line::Sound),
            ("stop_meeting", Line::Sound),
            ("meeting_status", Line::Sound),
            ("set_microphone", Line::Sound),
            ("start_voice_game", Line::Sound),
            ("voice_game_says", Line::Sound),
            ("leave_voice_game", Line::Sound),
            ("library_record", Line::Recorder),
            ("add_moment_flag", Line::Recorder),
            ("copy_history_text", Line::Words),
            ("take_block_copy", Line::Words),
            ("voice_of", Line::Voices),
        ] {
            assert_eq!(place_of(command), Place::Line(line), "{command}");
        }
        assert_eq!(place_of("voice_game_story"), Place::Own);
        assert_eq!(place_of("voice_game_over_the_goose"), Place::Own);
    }

    /// `command(async)` would run on the few threads that every answer needs.
    #[test]
    fn no_command_blocks_the_threads_that_answer() {
        let commands = include_str!("commands.rs");
        assert!(!commands.contains(concat!("command(", "async)")));
    }
}
