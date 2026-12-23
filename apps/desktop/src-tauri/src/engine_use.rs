//! Who uses the recognizer first.
//!
//! There is one, and everything that becomes words goes through it. A person
//! waits for a dictation; nobody stands and waits for an hour of a meeting. So
//! what can wait gives way: the piece that is being recognized is cut short, and
//! is recognized from its beginning once no dictation wants the recognizer.

use ramble_engine::{EngineError, Watch};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};

/// Nobody ever stands and waits.
static NEVER: AtomicBool = AtomicBool::new(false);

#[derive(Default)]
pub struct EngineUse {
    /// The dictations that are being said or written down now.
    dictations: Mutex<usize>,
    none_left: Condvar,
    /// Whether there are any, for the recognition to ask between its steps.
    is_wanted: AtomicBool,
}

/// A dictation is being said or written down for as long as this lives.
pub struct Dictating(Arc<EngineUse>);

impl EngineUse {
    /// A dictation comes first from here on.
    pub fn dictation(self: &Arc<Self>) -> Dictating {
        let dictating = self.recording();
        dictating.has_sound();
        dictating
    }

    /// The key went down. Nothing else begins from here on, but what runs is
    /// not cut short before there is something to recognize: the key may only
    /// be part of a shortcut.
    pub fn recording(self: &Arc<Self>) -> Dictating {
        *self.dictations() += 1;
        Dictating(Arc::clone(self))
    }

    /// Do `work` while there is no dictation, with half of the
    /// processors. A dictation ends it with [`EngineError::Cancelled`], and it is
    /// then done again from the start.
    pub fn when_free<T>(
        &self,
        work: impl Fn(Watch<'_>) -> Result<T, EngineError>,
    ) -> Result<T, EngineError> {
        let watch = Watch {
            stop: Some(&self.is_wanted),
            awaited: Some(&NEVER),
        };
        loop {
            drop(
                self.none_left
                    .wait_while(self.dictations(), |count| *count > 0)
                    .unwrap_or_else(|poisoned| poisoned.into_inner()),
            );
            match work(watch) {
                Err(EngineError::Cancelled) => {}
                done => return done,
            }
        }
    }

    fn dictations(&self) -> MutexGuard<'_, usize> {
        self.dictations
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

impl Dictating {
    /// There is something to recognize now.
    pub fn has_sound(&self) {
        self.0.is_wanted.store(true, Ordering::SeqCst);
    }
}

impl Drop for Dictating {
    fn drop(&mut self) {
        let mut count = self.0.dictations();
        *count -= 1;
        if *count == 0 {
            self.0.is_wanted.store(false, Ordering::SeqCst);
            self.0.none_left.notify_all();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;
    use std::sync::mpsc::channel;
    use std::time::{Duration, Instant};

    /// A long recording is written down, piece after piece, and a dictation
    /// comes. It gets the recognizer before the piece ends, keeps it until its
    /// words are out, and the recording lacks nothing afterwards.
    #[test]
    fn a_dictation_does_not_wait_for_a_piece_of_a_recording() {
        let (turn, engine) = (Arc::<EngineUse>::default(), Mutex::new(()));
        let begun = AtomicUsize::new(0);
        let (is_running, running) = channel();
        std::thread::scope(|scope| {
            let recording = scope.spawn(|| {
                turn.when_free(|watch| {
                    let _engine = engine.lock().unwrap();
                    if begun.fetch_add(1, Ordering::SeqCst) == 0 {
                        is_running.send(()).unwrap();
                        // A piece that takes far longer than anyone waits.
                        let end = Instant::now() + Duration::from_secs(30);
                        while Instant::now() < end {
                            if watch.stop.unwrap().load(Ordering::SeqCst) {
                                return Err(EngineError::Cancelled);
                            }
                            std::thread::yield_now();
                        }
                    }
                    Ok("its words")
                })
            });
            running.recv().unwrap();
            {
                let _dictating = turn.dictation();
                drop(engine.lock().unwrap());
                // Between two pieces of the dictation, too, and until its end.
                std::thread::sleep(Duration::from_millis(20));
                assert_eq!(begun.load(Ordering::SeqCst), 1);
            }
            assert_eq!(recording.join().unwrap().unwrap(), "its words");
        });
        assert_eq!(
            begun.load(Ordering::SeqCst),
            2,
            "once cut short, once whole"
        );
    }

    /// The key of dictation is also part of shortcuts. A press alone does not
    /// throw away ten minutes of work, and lets nothing new begin.
    #[test]
    fn a_press_cuts_nothing_short_before_there_is_sound() {
        let turn = Arc::<EngineUse>::default();
        let pressed = turn.recording();
        assert!(!turn.is_wanted.load(Ordering::SeqCst), "what runs goes on");
        assert_eq!(*turn.dictations(), 1, "and nothing begins");
        pressed.has_sound();
        assert!(turn.is_wanted.load(Ordering::SeqCst));
        drop(pressed);
        assert!(!turn.is_wanted.load(Ordering::SeqCst));
        assert!(turn.when_free(|_| Ok(())).is_ok());
    }

    /// Two dictations can be written down at once: the one that has just been
    /// said, and one made in the window.
    #[test]
    fn the_recognizer_is_free_when_the_last_dictation_ends() {
        let turn = Arc::<EngineUse>::default();
        let (one, other) = (turn.dictation(), turn.dictation());
        drop(one);
        assert!(turn.is_wanted.load(Ordering::SeqCst));
        drop(other);
        assert!(!turn.is_wanted.load(Ordering::SeqCst));
        let failed = turn.when_free(|_| Err::<(), _>(EngineError::Run("broken".into())));
        assert!(
            matches!(failed, Err(EngineError::Run(_))),
            "and is not repeated"
        );
    }
}
