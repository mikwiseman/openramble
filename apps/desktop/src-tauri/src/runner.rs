//! The dictation key, the take and the block, together.
//!
//! The gesture machine says what the key did; the dictation service runs the
//! take; the block says what is happening. This is where the three meet, and
//! it holds the one rule that belongs to none of them alone: what the key
//! means while words wait.
//!
//! Over waiting words a tap does what the block says, and the microphone
//! does not open for it. A hold is a new take: the waiting words are in
//! History already, and the new take is the news. Which of the two a press
//! is, its release decides, or `TAP_LIMIT` does. The same rule as the Mac's.
//!
//! Two quick presses let go of the key and keep listening: hands-free. So a
//! tap waits out the moment in which a second one could follow before its take
//! is dropped. A hold is over when the key comes up, with no wait.
//!
//! The next take can be said while the last one is still written down: the
//! microphone opens at the press and closes at the release, and the words come
//! after, in a line, each into the window its own key went down in. The block
//! belongs to the take that records. How the one before it ended is said when
//! nobody speaks any more.

use crate::adapters::capture::MAXIMUM_TAKE_SECONDS;
use crate::adapters::hotkey::Hotkey;
use crate::adapters::inject::{self, Target};
use crate::dictation::{Dictation, Ended};
use crate::session::{Outcome, Refusal};
use crate::take::{Block, Mark, TakeBlock, TAP_LIMIT};
use ramble_core::session::DurationPolicy;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::mpsc::{channel, SendError, Sender};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

pub struct Runner {
    dictation: Arc<Dictation>,
    block: Arc<TakeBlock>,
    hotkey: Mutex<Hotkey>,
    key: Mutex<Key>,
    /// Held by whoever is starting, ending or dropping a take. Not while its
    /// words are written: the next press does not wait for them.
    ///
    /// A hold over waiting words starts its take from a timer, not from the
    /// key's own thread, so a release can arrive while the microphone is
    /// still opening. Finishing a take that has not started yet would find no
    /// microphone to stop, and the one that opened a moment later would stay
    /// live with nothing left to close it. One at a time rules that out.
    take: Mutex<()>,
    /// Who writes down the dictations that are over, one after another. Until
    /// there is somebody, the thread of the key does it.
    writer: OnceLock<Sender<Over>>,
    /// Tells which window is in front after a press, see `Key::came_late`.
    look: OnceLock<Look>,
    after: Mutex<After>,
    all_written: Condvar,
}

type Look = Box<dyn Fn() -> Option<Target> + Send + Sync>;

/// A dictation whose key is up, on its way to its words.
struct Over {
    ended: Ended,
    suggest_longer_hold: bool,
    /// How long the microphone was open.
    recorded: Option<Duration>,
    /// Its microphone was unplugged.
    is_lost: bool,
}

/// What comes after a take.
#[derive(Default)]
struct After {
    /// The dictations that are over and not written down yet.
    unwritten: usize,
    /// How long the last one was.
    recorded: Duration,
    /// How one of them ended, to be said once the block is free.
    owed: Option<Block>,
    /// Whether `owed` has already waited out the end of another take (e.g.
    /// behind waiting words). Routine notices are dropped when another take
    /// begins; loss notices survive until shown.
    owed_passed_a_finish: bool,
}

impl After {
    fn owe(&mut self, block: Block) {
        if self.owed.as_ref().is_some_and(Block::is_loss) && !block.is_loss() {
            return;
        }
        self.owed = Some(block);
        self.owed_passed_a_finish = false;
    }

    fn take_owed_loss(&mut self) -> Option<Block> {
        let owed = self.owed.take()?;
        self.owed_passed_a_finish = false;
        owed.is_loss().then_some(owed)
    }

    fn clear_owed(&mut self) {
        self.owed = None;
        self.owed_passed_a_finish = false;
    }
}

/// Where the key is in its gesture.
#[derive(Default)]
struct Key {
    /// Set on press, before the hold timer, overlay or recognition can change focus.
    target: Option<Target>,
    /// When the press that is still down happened.
    pressed_at: Option<Instant>,
    /// When the microphone opened for the take in progress.
    recording_since: Option<Instant>,
    /// The key is down over waiting words and has not yet said whether it is
    /// a tap or a hold. The number tells one press from the next, so a timer
    /// from an earlier press cannot decide a later one.
    undecided: Option<u64>,
    /// The key was tapped and its take still listens, for the second press
    /// that would make it hands-free. Numbered like `undecided`.
    tapped: Option<u64>,
    /// The take in progress goes on until the next press.
    hands_free: bool,
    /// This press started nothing, because there is no speech model.
    no_model: bool,
    presses: u64,
}

impl Key {
    /// Forget the gesture. Its number stays, so that no timer of it decides
    /// anything about the next one.
    fn clear(&mut self) {
        *self = Key {
            presses: self.presses,
            ..Key::default()
        };
    }

    /// A hands-free take ends in whatever window is in front. The words go to
    /// the one where it began, and to this one only if it began in none.
    fn aim(&mut self, front: Option<Target>) {
        self.target = self.target.take().or(front);
    }

    /// The window in front a moment after the press of `at`. Whoever clicks into
    /// a window and presses at once is faster than the system, which still names
    /// the one they left. `false` once that press is over.
    fn came_late(&mut self, at: Instant, front: Option<Target>) -> bool {
        let is_down = self.pressed_at == Some(at);
        if is_down {
            self.target = front.or(self.target.take());
        }
        is_down
    }
}

/// Nobody presses the key and then goes to another window in less: what comes
/// forward so soon after a press was on its way before it. The same as on the
/// Mac.
const COMES_LATE: Duration = Duration::from_millis(250);

/// How often that is looked at.
const LOOKS_EVERY: Duration = Duration::from_millis(25);

/// How much longer than the double-tap window a tap waits: the second press is
/// counted by when it happened, and is handled a moment later.
const TAP_SLACK: Duration = Duration::from_millis(50);

impl Runner {
    pub fn new(dictation: Arc<Dictation>, block: Arc<TakeBlock>, hotkey: Hotkey) -> Arc<Self> {
        Arc::new(Runner {
            dictation,
            block,
            hotkey: Mutex::new(hotkey),
            key: Mutex::new(Key::default()),
            take: Mutex::new(()),
            writer: OnceLock::new(),
            look: OnceLock::new(),
            after: Mutex::default(),
            all_written: Condvar::new(),
        })
    }

    /// Have the dictations written down beside the thread of the key, which can
    /// start the next take meanwhile.
    pub fn write_beside(self: &Arc<Self>) {
        let (line, overs) = channel();
        if self.writer.set(line).is_err() {
            return;
        }
        let this = Arc::downgrade(self);
        std::thread::spawn(move || {
            for over in overs {
                let Some(this) = this.upgrade() else { return };
                let written = this.write_down(over);
                let _take = this.take();
                this.say(written);
            }
        });
    }

    /// Correct a press by the window that comes forward right after it. `look`
    /// names the window in front, and none where that is one of Ramble's own.
    pub fn look_after_a_press(&self, look: impl Fn() -> Option<Target> + Send + Sync + 'static) {
        let _ = self.look.set(Box::new(look));
    }

    fn look_again(self: &Arc<Self>, at: Instant) {
        if self.look.get().is_none() || at.elapsed() >= COMES_LATE {
            return;
        }
        let this = Arc::downgrade(self);
        std::thread::spawn(move || loop {
            std::thread::sleep(LOOKS_EVERY);
            let Some(this) = this.upgrade() else { return };
            let front = this.look.get().and_then(|look| look());
            if !this.key().came_late(at, front) || at.elapsed() >= COMES_LATE {
                return;
            }
        });
    }

    pub fn hotkey(&self) -> Hotkey {
        *self
            .hotkey
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Update the dictation key used on waiting blocks.
    pub fn set_hotkey(&self, key: Hotkey) {
        let _take = self.take();
        *self
            .hotkey
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = key;
        if self.key().recording_since.is_none()
            && self.after().unwritten == 0
            && self.dictation.waiting().is_some()
        {
            self.show_waiting(false);
        }
    }

    /// What the block shows now, for a page that has just loaded.
    pub fn block(&self) -> Block {
        self.block.current()
    }

    /// The block shows itself, because its size was changed.
    pub fn show_sample(&self) {
        self.block.show_sample();
    }

    /// The dictation key went down.
    ///
    /// `second_tap` is a press inside the double-tap window: the take the first
    /// one opened goes hands-free. Over waiting words it is a tap like any
    /// other, and where the first one opened no take it starts none.
    ///
    /// `at` is when the key went down. Its turn can come later, behind a
    /// dictation that is still being written down.
    pub fn key_down(self: &Arc<Self>, second_tap: bool, target: Option<Target>, at: Instant) {
        if second_tap && self.go_hands_free() {
            return;
        }
        // Before looking for waiting words: a take that is ending on another
        // thread may be about to leave some.
        let _take = self.take();
        self.key().target = target;
        // Words that came to wait while the next dictation was said or written
        // have not been seen yet, so this press is not about them.
        let is_seen = self.after().unwritten == 0 || self.block.current().shows_words();
        match self.dictation.waiting().filter(|_| is_seen) {
            // Copied words have nothing left to press: the key dictates again.
            Some(waiting) if waiting.copied => {
                if !second_tap {
                    self.begin_over_waiting_words(at);
                }
            }
            Some(_) => {
                let press = {
                    let mut key = self.key();
                    key.presses += 1;
                    key.pressed_at = Some(at);
                    key.undecided = Some(key.presses);
                    key.presses
                };
                self.show_waiting(true);
                let this = Arc::clone(self);
                std::thread::spawn(move || {
                    std::thread::sleep(TAP_LIMIT);
                    let _take = this.take();
                    // Still down, and still the same press: a hold.
                    let is_hold = {
                        let mut key = this.key();
                        let same_press = key.undecided == Some(press);
                        if same_press {
                            key.undecided = None;
                        }
                        same_press
                    };
                    if is_hold {
                        this.begin_over_waiting_words(at);
                    }
                });
            }
            None => {
                if !second_tap {
                    // A tap from before that is still listening is over.
                    if self.key().tapped.take().is_some() {
                        self.dictation.cancel();
                    }
                    self.begin(at);
                }
            }
        }
        self.look_again(at);
    }

    /// The dictation key came up. A tap waits `after` for a second press; a
    /// hold ends at once, and `after` is zero.
    pub fn key_up(self: &Arc<Self>, after: Duration) {
        let released = Instant::now();
        let _take = self.take();
        let (tap, pressed) = {
            let mut key = self.key();
            if key.hands_free {
                return;
            }
            let opened_a_take = key.recording_since.is_some() && key.undecided.is_none();
            let tap = (opened_a_take && !after.is_zero()).then(|| {
                key.presses += 1;
                key.tapped = Some(key.presses);
                key.presses
            });
            (tap, key.pressed_at.filter(|_| opened_a_take))
        };
        let suggest_longer_hold = pressed.is_some_and(|at| {
            self.dictation
                .should_suggest_longer_hold(released.duration_since(at))
        });
        let Some(tap) = tap else {
            return self.finish_at(released, suggest_longer_hold);
        };
        let this = Arc::clone(self);
        std::thread::spawn(move || {
            std::thread::sleep(after + TAP_SLACK);
            let _take = this.take();
            if this.key().tapped != Some(tap) {
                return;
            }
            // Only now do we know the press wasn't part of a double tap.
            this.key().clear();
            this.dictation.cancel();
            if suggest_longer_hold {
                let mut after = this.after();
                if after.owed.is_none() {
                    after.owe(Block::Ending {
                        ending: crate::take::Ending::TooShort,
                    });
                }
            }
            this.show_what_is_left();
        });
    }

    /// Whether the last press wanted a dictation and there is no speech model
    /// for it. Answered once, and asked when the gesture has turned out to be
    /// a dictation: Ctrl+C with the same key wanted none.
    pub fn needs_model(&self) -> bool {
        std::mem::take(&mut self.key().no_model)
    }

    /// Whether a hands-free take is running.
    pub fn is_hands_free(&self) -> bool {
        self.key().hands_free
    }

    /// The second press: the take that the first one opened goes on by itself.
    /// `false` when there is none.
    fn go_hands_free(self: &Arc<Self>) -> bool {
        let _take = self.take();
        let since = {
            let mut key = self.key();
            let (Some(_), Some(since)) = (key.tapped.take(), key.recording_since) else {
                return false;
            };
            key.hands_free = true;
            since
        };
        self.block
            .show(Block::hands_free(since.elapsed(), self.hotkey()));
        // Nobody holds the key, so the limit of a take has to end it. What was
        // heard is typed, as after a hold that long.
        let limit = Duration::from_secs(MAXIMUM_TAKE_SECONDS as u64) + TAP_SLACK;
        let this = Arc::clone(self);
        std::thread::spawn(move || {
            std::thread::sleep(limit.saturating_sub(since.elapsed()));
            let _take = this.take();
            let is_the_same = {
                let key = this.key();
                key.hands_free && key.recording_since == Some(since)
            };
            if is_the_same {
                this.key().aim(inject::target());
                this.finish_take();
            }
        });
        true
    }

    /// The press that ends a hands-free take.
    pub fn stop_hands_free(&self, target: Option<Target>) {
        let _take = self.take();
        {
            let mut key = self.key();
            if !key.hands_free {
                return;
            }
            key.aim(target);
        }
        self.finish_take();
    }

    /// The app leaves with the microphone open: what was said so far is kept, and
    /// the words that are on their way arrive.
    pub fn keep_running_take(&self) {
        {
            let _take = self.take();
            self.key().clear();
            self.dictation.keep_running_take();
        }
        drop(
            self.all_written
                .wait_while(self.after(), |after| after.unwritten > 0)
                .unwrap_or_else(|poisoned| poisoned.into_inner()),
        );
    }

    /// End the take when its microphone is unplugged, as if the key came up:
    /// what was heard is typed. Nobody would hear the rest of it.
    fn watch_the_microphone(self: &Arc<Self>, since: Instant) {
        let this = Arc::downgrade(self);
        self.dictation.when_microphone_is_lost(move || {
            let Some(this) = this.upgrade() else { return };
            let _take = this.take();
            {
                let mut key = this.key();
                if key.recording_since != Some(since) {
                    return;
                }
                if key.hands_free {
                    key.aim(inject::target());
                }
            }
            this.finish_take();
        });
    }

    /// The take is over: close the microphone, and have it turned into words.
    /// Called with the take held.
    fn finish_take(&self) {
        self.finish_at(Instant::now(), false);
    }

    fn finish_at(&self, released: Instant, suggest_longer_hold: bool) {
        let (was_tap, pressed_at, recorded, target) = {
            let mut key = self.key();
            key.tapped = None;
            key.hands_free = false;
            (
                key.undecided.take().is_some(),
                key.pressed_at.take(),
                key.recording_since.take().map(|since| since.elapsed()),
                key.target.take(),
            )
        };
        if was_tap {
            self.act_at(target);
            return;
        }
        // A release with no press of its own, such as the second tap of a
        // double tap, ends nothing, so it leaves the block as it is.
        let Some(pressed_at) = pressed_at else {
            return;
        };
        if let Some(recorded) = recorded {
            // The clock stops where the microphone did.
            self.block.show(Block::take(Mark::Closed, recorded));
        }
        let is_lost = self.dictation.microphone_is_lost();
        let over = Over {
            ended: self
                .dictation
                .end_at(pressed_at.elapsed(), target, released),
            suggest_longer_hold,
            recorded,
            is_lost,
        };
        {
            let mut after = self.after();
            after.unwritten += 1;
            after.recorded = recorded.unwrap_or_default();
        }
        let left = match self.writer.get() {
            Some(line) => line.send(over).err().map(|SendError(over)| over),
            None => Some(over),
        };
        if let Some(over) = left {
            let written = self.write_down(over);
            self.say(written);
        }
    }

    /// Turn it into words, and put them where they belong. Returns what the block
    /// has to say about it.
    fn write_down(&self, over: Over) -> Block {
        let writing = AssertUnwindSafe(|| self.dictation.write(over.ended));
        // Its sound is on the disk until it has words, so the next start finds
        // it, and the dictations after it are written all the same.
        let outcome = catch_unwind(writing)
            .unwrap_or_else(|_| Outcome::Failed("The dictation could not be written down.".into()));
        let outcome = heard(outcome, over.recorded);
        report(&outcome);
        if over.suggest_longer_hold && !over.is_lost && outcome == Outcome::DroppedSilently {
            return Block::Ending {
                ending: crate::take::Ending::TooShort,
            };
        }
        let ending = Block::after(&outcome, None, self.hotkey());
        if over.is_lost {
            ending.without_its_microphone()
        } else {
            ending
        }
    }

    /// A dictation is written down: say how it ended. Called with the take held.
    ///
    /// The block belongs to a take that records, and to the next dictation in the
    /// line. Whatever is to be said then waits for them.
    fn say(&self, ending: Block) {
        {
            let mut after = self.after();
            after.unwritten -= 1;
            if ending != Block::Hidden {
                after.owe(ending);
            }
            if after.unwritten > 0 || self.key().recording_since.is_some() {
                self.all_written.notify_all();
                return;
            }
        }
        self.show_what_is_left();
        self.all_written.notify_all();
    }

    /// The hold turned out to be a shortcut: drop the recording without
    /// inserting or saying anything. Words that were waiting still are.
    pub fn shortcut(&self) {
        let _take = self.take();
        let was_down = {
            let mut key = self.key();
            let was_down = key.pressed_at.is_some();
            key.clear();
            was_down
        };
        self.dictation.cancel();
        if was_down {
            self.show_what_is_left();
        }
    }

    /// A tap of the dictation key over waiting words, or a click on the
    /// block's own button: the same paste again.
    pub fn act(&self) {
        let target = inject::target();
        let _take = self.take();
        if self.key().recording_since.is_some() {
            return;
        }
        self.act_at(target);
    }

    /// Called with `take` held.
    fn act_at(&self, target: Option<Target>) {
        if self.dictation.waiting().is_none() {
            return;
        }
        match self.dictation.retry_waiting(target) {
            Some(ending) => {
                let next = self
                    .after()
                    .take_owed_loss()
                    .unwrap_or(Block::Ending { ending });
                self.block.show(next);
            }
            None => self.show_waiting(false),
        }
    }

    /// Only the take named by the button can be recovered. The command
    /// queue does the reread, leaving the hotkey and the window free.
    pub fn hebrew_action(&self, take: u64, dismiss: bool) {
        let history_only = !dismiss && self.dictation.hebrew_history_pending(take);
        let changed = if dismiss {
            self.dictation.dismiss_hebrew(take)
        } else {
            self.dictation.not_hebrew(take)
        };
        if !changed {
            return;
        }
        let _take = self.take();
        if self.key().recording_since.is_some() || self.after().unwritten > 0 {
            return;
        }
        if self.dictation.waiting().is_some() {
            self.show_waiting(false);
        } else if let Some((take, retry)) = self.dictation.hebrew_offer() {
            self.block.show(Block::Hebrew { take, retry });
        } else if dismiss || history_only {
            self.block.show(Block::Hidden);
        } else {
            self.block.show(Block::Ending {
                ending: crate::take::Ending::Pasted,
            });
        }
    }

    /// Offer retry on the block after a queued History replacement failed.
    pub fn show_hebrew_retry(&self, take: u64) {
        let _take = self.take();
        if self.key().recording_since.is_some() || self.after().unwritten > 0 {
            return;
        }
        if self.dictation.waiting().is_none() && self.dictation.hebrew_offer() == Some((take, true))
        {
            self.block.show(Block::Hebrew { take, retry: true });
        }
    }

    /// Later: the block leaves and the words stay in History.
    pub fn later(&self) {
        let _take = self.take();
        if self.key().recording_since.is_some() || self.dictation.waiting().is_none() {
            return;
        }
        let correction = self.dictation.hebrew_offer();
        match self.dictation.release_waiting() {
            Some(ending) => {
                if let Some((id, _)) = correction {
                    self.dictation.dismiss_hebrew(id);
                }
                let next = self
                    .after()
                    .take_owed_loss()
                    .unwrap_or(Block::Ending { ending });
                self.block.show(next);
            }
            // History never had them and the clipboard refused them: the
            // block is the only place they are, so it stays.
            None => self.show_waiting(false),
        }
    }

    /// Refresh the block after Delete all retired waiting words or Hebrew
    /// recovery, without disturbing a take whose microphone is still open.
    pub fn after_delete_all(&self) {
        let _take = self.take();
        self.after().clear_owed();
        if self.key().recording_since.is_some() {
            return;
        }
        if self.key().undecided.is_some() && self.dictation.waiting().is_none() {
            self.key().clear();
        }
        if matches!(
            self.block.current(),
            Block::Waiting { .. } | Block::Hebrew { .. }
        ) {
            self.show_what_is_left();
        }
    }

    /// A new take over words that wait. They leave the block first; if they
    /// cannot, because nothing else holds them, the take does not start.
    fn begin_over_waiting_words(self: &Arc<Self>, pressed_at: Instant) {
        if self.dictation.release_waiting().is_some() {
            self.begin(pressed_at);
        } else {
            self.show_waiting(false);
        }
    }

    fn begin(self: &Arc<Self>, pressed_at: Instant) {
        {
            let mut key = self.key();
            key.pressed_at = Some(pressed_at);
            key.no_model = false;
        }
        let block = &self.block;
        let started = self
            .dictation
            .begin(|| block.show(Block::take(Mark::Starting, Duration::ZERO)));
        match started {
            Ok(()) => {
                {
                    let mut after = self.after();
                    if after.owed_passed_a_finish
                        && !after.owed.as_ref().is_some_and(Block::is_loss)
                    {
                        after.clear_owed();
                    }
                }
                let since = Instant::now();
                self.key().recording_since = Some(since);
                self.watch_the_microphone(since);
                self.block
                    .show(Block::take(Mark::Recording, Duration::ZERO));
            }
            Err(refusal) => {
                eprintln!("{refusal}");
                {
                    let mut key = self.key();
                    key.pressed_at = None;
                    key.no_model = refusal == Refusal::NoModel;
                }
                // No take, so no take block. Words that waited and have
                // just been let go must not stay drawn either. A microphone
                // that will not open is said where the take would have been.
                match self.dictation.waiting() {
                    Some(_) => self.show_what_is_left(),
                    None => self.block.show(Block::refused(&refusal)),
                }
            }
        }
    }

    fn show_waiting(&self, key_down: bool) {
        match self.dictation.waiting() {
            Some(waiting) => self.block.show(Block::Waiting {
                correction: self.dictation.waiting_correction(&waiting),
                waiting,
                key: self.hotkey(),
                key_down,
            }),
            None => self.block.show(Block::Hidden),
        }
    }

    /// The take that recorded is gone without a word. What the block shows then:
    /// words that wait, a dictation that is still written down, or how it ended.
    fn show_what_is_left(&self) {
        if self.dictation.waiting().is_some() {
            {
                let mut after = self.after();
                if after.unwritten == 0 && after.owed.is_some() {
                    after.owed_passed_a_finish = true;
                }
            }
            self.show_waiting(false);
            return;
        }
        let left = {
            let mut after = self.after();
            if after.unwritten > 0 {
                Some(Block::take(Mark::Working, after.recorded))
            } else {
                after.owed_passed_a_finish = false;
                after.owed.take()
            }
        };
        match left {
            Some(left) => self.block.show(left),
            None => match self.dictation.hebrew_offer() {
                Some((take, retry)) => self.block.show(Block::Hebrew { take, retry }),
                None => self.block.show(Block::Hidden),
            },
        }
    }

    fn after(&self) -> MutexGuard<'_, After> {
        self.after
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn take(&self) -> MutexGuard<'_, ()> {
        self.take
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn key(&self) -> MutexGuard<'_, Key> {
        self.key
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// What the take came to, given how long the microphone was open for it.
///
/// Speech that was over before the microphone opened was not heard, and the
/// microphone is not at fault: nothing says that it is missing.
fn heard(outcome: Outcome, open: Option<Duration>) -> Outcome {
    let too_late =
        open.is_some_and(|open| !DurationPolicy::is_worth_transcribing(open.as_secs_f64()));
    match outcome {
        Outcome::SilentInput if too_late => Outcome::OnlySilence,
        outcome => outcome,
    }
}

/// Say what the block does not.
///
/// Never the words: `Outcome` carries none, on purpose.
fn report(outcome: &Outcome) {
    match outcome {
        // The words in the field, or the block, already say it.
        Outcome::Inserted
        | Outcome::DroppedSilently
        | Outcome::WordsWait
        | Outcome::SilentInput
        | Outcome::TakenBack
        | Outcome::NothingToInsert
        | Outcome::NothingRecognized
        | Outcome::NothingRecognizedHeld
        | Outcome::OnlySilence
        | Outcome::VoiceLocked
        | Outcome::VoiceLockedHeld => {}
        Outcome::MissingWords => eprintln!("Some of the words are missing."),
        Outcome::Truncated => {
            eprintln!("The recording reached the ten-minute limit and was cut short.")
        }
        Outcome::Failed(error) | Outcome::FailedHeld(error) => eprintln!("{error}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::adapters::capture::Capture;
    use crate::adapters::inject::InjectError;
    use crate::dictation::Delivery;
    use crate::take::Ending;

    fn pastes(_: &str) -> Result<(), InjectError> {
        Ok(())
    }

    fn clipboard_unusable(_: &str) -> Result<(), InjectError> {
        Err(InjectError::Clipboard("busy".into()))
    }

    /// A runner whose words could not land, over a dictation service with no
    /// model: a press that reaches for the microphone is refused before any
    /// microphone is opened, so these tests record nothing.
    fn runner_with_waiting_words(
        retry: fn(&str, Option<Target>) -> Result<(), InjectError>,
        copy: fn(&str) -> Result<(), InjectError>,
        kept_nowhere_else: bool,
    ) -> (Arc<Runner>, Arc<Dictation>, Arc<Mutex<Vec<Block>>>) {
        let mut dictation = Dictation::for_tests(Delivery {
            paste: |words, _| clipboard_unusable(words),
            copy,
            types_for_you: true,
        });
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| !kept_nowhere_else, None));
        dictation.delivery.paste = retry;
        let dictation = Arc::new(dictation);

        let drawn = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&drawn);
        let block = TakeBlock::new(move |block| sink.lock().unwrap().push(block.clone()));
        let runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);
        (runner, dictation, drawn)
    }

    fn key_is_drawn_down(block: &Block) -> bool {
        matches!(block, Block::Waiting { key_down: true, .. })
    }

    /// Wait for a hold to be recognised, without betting on the scheduler.
    fn until(what: &str, done: impl Fn() -> bool) {
        let deadline = Instant::now() + Duration::from_secs(10);
        while !done() {
            assert!(Instant::now() < deadline, "timed out waiting for {what}");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    /// A tap does what the block says. The drawn key goes down with the real
    /// one, the paste is tried again, and green says it landed.
    #[test]
    fn a_tap_over_waiting_words_pastes_them() {
        let (runner, dictation, drawn) =
            runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        runner.key_down(false, None, Instant::now());
        assert!(key_is_drawn_down(&runner.block()));

        runner.key_up(Duration::ZERO);
        assert_eq!(
            runner.block(),
            Block::Ending {
                ending: Ending::Pasted
            }
        );
        assert_eq!(dictation.waiting(), None);
        // Nothing but the waiting block and its ending was ever drawn: a tap
        // does not open the microphone.
        assert!(drawn
            .lock()
            .unwrap()
            .iter()
            .all(|block| !matches!(block, Block::Take { .. })));
    }

    #[test]
    fn a_tap_that_does_not_land_leaves_the_words_where_they_were() {
        let (runner, dictation, _) =
            runner_with_waiting_words(|words, _| clipboard_unusable(words), pastes, false);
        runner.key_down(false, None, Instant::now());
        runner.key_up(Duration::ZERO);
        assert!(matches!(
            runner.block(),
            Block::Waiting {
                key_down: false,
                ..
            }
        ));
        assert_eq!(
            dictation.waiting().expect("still waiting").words,
            "Ship it Friday."
        );
    }

    /// The second tap of a double tap is a tap like the first. Hands-free
    /// never starts while words wait.
    #[test]
    fn a_second_tap_over_waiting_words_is_still_a_tap() {
        let (runner, dictation, _) =
            runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        runner.key_down(true, None, Instant::now());
        runner.key_up(Duration::ZERO);
        assert_eq!(dictation.waiting(), None);
    }

    #[test]
    fn later_says_where_the_words_went() {
        let (runner, dictation, _) =
            runner_with_waiting_words(|words, _| clipboard_unusable(words), pastes, false);
        runner.later();
        assert_eq!(
            runner.block(),
            Block::Ending {
                ending: Ending::Kept
            }
        );
        assert_eq!(dictation.waiting(), None);
    }

    /// A hold is a new take: the words are in History already, so they leave
    /// the block for it. Here the take is then refused, for want of a model,
    /// and the words that were let go must not stay drawn.
    #[test]
    fn a_hold_over_waiting_words_lets_them_go() {
        let (runner, dictation, _) =
            runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        runner.key_down(false, None, Instant::now());
        until("the hold", || dictation.waiting().is_none());
        until("the block to clear", || runner.block() == Block::Hidden);
        runner.key_up(Duration::ZERO);
        assert_eq!(runner.block(), Block::Hidden);
    }

    /// History never had these words and the clipboard refuses them. A new
    /// take would drop the only copy, so the hold starts nothing.
    #[test]
    fn words_nothing_else_holds_survive_a_hold() {
        let (runner, dictation, _) = runner_with_waiting_words(
            |words, _| clipboard_unusable(words),
            clipboard_unusable,
            true,
        );
        runner.key_down(false, None, Instant::now());
        until("the hold to be refused", || {
            matches!(
                runner.block(),
                Block::Waiting {
                    key_down: false,
                    ..
                }
            )
        });
        runner.key_up(Duration::ZERO);
        assert_eq!(dictation.waiting().expect("kept").words, "Ship it Friday.");
        runner.later();
        assert!(
            runner.block().shows_words(),
            "Later cannot drop them either"
        );
    }

    /// A runner in the middle of a take, as far as the key knows: there is no
    /// microphone in a test, so what it heard is nothing.
    fn runner_with_a_take() -> (Arc<Runner>, Arc<Mutex<Vec<Block>>>) {
        let (runner, dictation, drawn) =
            runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        dictation.release_waiting();
        let now = Instant::now();
        {
            let mut key = runner.key();
            key.pressed_at = Some(now);
            key.recording_since = Some(now);
        }
        (runner, drawn)
    }

    fn is_hands_free_block(block: &Block) -> bool {
        matches!(
            block,
            Block::Take {
                mark: Mark::HandsFree,
                ..
            }
        )
    }

    const WINDOW: Duration = Duration::from_millis(40);

    /// A press, a second one in time, and the key is free: the take goes on
    /// through every release until the next press ends it.
    #[test]
    fn a_second_press_lets_go_of_the_key_and_the_next_one_ends_the_take() {
        let (runner, _) = runner_with_a_take();
        runner.key_up(Duration::from_secs(5));
        assert!(!runner.is_hands_free());
        runner.key_down(true, None, Instant::now());
        assert!(runner.is_hands_free());
        assert!(is_hands_free_block(&runner.block()));

        runner.key_up(WINDOW);
        std::thread::sleep(WINDOW + TAP_SLACK * 2);
        assert!(runner.is_hands_free(), "a release means nothing now");
        assert!(is_hands_free_block(&runner.block()));

        runner.stop_hands_free(None);
        assert!(!runner.is_hands_free());
        assert_eq!(runner.block(), Block::Hidden);
        assert!(runner.key().recording_since.is_none());
    }

    /// Begun in the chat, ended while reading in the browser: the words are
    /// for the chat.
    #[test]
    fn hands_free_words_go_to_the_window_where_the_take_began() {
        let app = |target: &Option<Target>| target.as_ref()?.app_id().map(str::to_string);
        let mut key = Key {
            target: Some(Target::for_app_id("chat")),
            ..Key::default()
        };
        key.aim(Some(Target::for_app_id("browser")));
        assert_eq!(app(&key.target).as_deref(), Some("chat"));

        // It began on the empty desktop.
        key.target = None;
        key.aim(Some(Target::for_app_id("browser")));
        assert_eq!(app(&key.target).as_deref(), Some("browser"));
    }

    /// A click into the browser and the key at once: the system still names the
    /// chat, and the browser comes a moment later.
    #[test]
    fn a_press_right_after_a_change_of_window_is_for_the_new_one() {
        let app = |key: &Key| key.target.as_ref()?.app_id().map(str::to_string);
        let at = Instant::now();
        let mut key = Key {
            target: Some(Target::for_app_id("chat")),
            pressed_at: Some(at),
            ..Key::default()
        };
        assert!(key.came_late(at, None), "one goes, the next is not there");
        assert_eq!(app(&key).as_deref(), Some("chat"));
        assert!(key.came_late(at, Some(Target::for_app_id("browser"))));
        assert_eq!(app(&key).as_deref(), Some("browser"));

        // That key is up, and the next one went down in the notes.
        key.pressed_at = Some(at + Duration::from_millis(1));
        key.target = Some(Target::for_app_id("notes"));
        assert!(!key.came_late(at, Some(Target::for_app_id("browser"))));
        assert_eq!(app(&key).as_deref(), Some("notes"));
    }

    /// Unplugged while the key is held or hands-free: the take ends there, says
    /// so, and the release that comes later changes nothing.
    #[test]
    fn a_take_ends_when_its_microphone_is_unplugged() {
        for hands_free in [false, true] {
            let (runner, _) = runner_with_a_take();
            let since = runner.key().recording_since.unwrap();
            runner.key().hands_free = hands_free;
            let capture = Capture::that_heard(&[0.1; 160]);
            capture.lose();
            runner.dictation.record_with(capture);
            runner.watch_the_microphone(since);
            let lost = Block::Ending {
                ending: Ending::NoMicrophone,
            };
            until("the take to end", || runner.block() == lost);
            assert!(!runner.is_hands_free() && runner.key().recording_since.is_none());
            runner.key_up(Duration::ZERO);
            assert_eq!(runner.block(), lost);
        }
    }

    /// The take that was watched is over, and another one records.
    #[test]
    fn the_next_take_does_not_end_with_the_microphone_of_the_last() {
        let (runner, _) = runner_with_a_take();
        let capture = Capture::that_heard(&[0.1; 160]);
        capture.lose();
        runner.dictation.record_with(capture);
        runner.watch_the_microphone(Instant::now() - Duration::from_secs(9));
        std::thread::sleep(Duration::from_secs(1));
        assert!(runner.key().recording_since.is_some());
    }

    /// One tap says nothing, as before, only a moment later.
    #[test]
    fn a_tap_alone_drops_its_take() {
        let (runner, drawn) = runner_with_a_take();
        runner.key_up(WINDOW);
        until("the tap to end", || runner.key().recording_since.is_none());
        until("the block to clear", || {
            drawn.lock().unwrap().last() == Some(&Block::Hidden)
        });
        // Too late for a second press.
        runner.key_down(true, None, Instant::now());
        assert!(!runner.is_hands_free());
    }

    #[test]
    fn a_short_take_with_sound_waits_for_a_possible_second_press() {
        for (held, wait, hands_free) in [
            (300, WINDOW, false),
            (300, Duration::from_secs(5), true),
            (400, Duration::ZERO, false),
        ] {
            let (runner, _) = runner_with_a_take();
            runner
                .dictation
                .record_with(Capture::that_heard(&[0.1; 4_800]));
            runner.key().pressed_at = Some(Instant::now() - Duration::from_millis(held));
            runner.key_up(wait);
            if hands_free {
                runner.key_down(true, None, Instant::now());
                runner.stop_hands_free(None);
                assert_eq!(runner.block(), Block::Hidden);
            } else {
                until("the tap to end", || runner.key().recording_since.is_none());
                let _take = runner.take();
                assert_eq!(
                    runner.block(),
                    Block::Ending {
                        ending: Ending::TooShort
                    }
                );
            }
        }
    }

    /// Holding stays what it was: the release ends the take there and then.
    #[test]
    fn a_hold_ends_at_its_release() {
        let (runner, _) = runner_with_a_take();
        runner.key_up(Duration::ZERO);
        assert!(runner.key().recording_since.is_none());
        assert_eq!(runner.block(), Block::Hidden);
    }

    /// A tap that pasted waiting words opened no take, so a second press has
    /// none to go on with, and must not open a microphone nobody asked for.
    #[test]
    fn a_second_press_after_a_paste_does_not_start_listening() {
        let (runner, dictation, _) =
            runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        runner.key_down(false, None, Instant::now());
        runner.key_up(WINDOW);
        assert_eq!(dictation.waiting(), None);
        runner.key_down(true, None, Instant::now());
        assert!(!runner.is_hands_free());
        assert_eq!(
            runner.block(),
            Block::Ending {
                ending: Ending::Pasted
            }
        );
    }

    /// A release with no press of its own ends nothing, so it must not wipe
    /// what the block is saying.
    #[test]
    fn a_stray_release_leaves_the_block_alone() {
        let (runner, _, _) =
            runner_with_waiting_words(|words, _| clipboard_unusable(words), pastes, false);
        runner.later();
        runner.key_up(Duration::ZERO);
        assert_eq!(
            runner.block(),
            Block::Ending {
                ending: Ending::Kept
            }
        );
    }

    /// A press can wait its turn behind a dictation that is still being
    /// written down. It is counted from the key and not from its turn: who
    /// spoke for two seconds and was not heard is told so.
    #[test]
    fn a_press_counts_from_when_the_key_went_down() {
        let (runner, _, _) = runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        let pressed = Instant::now() - Duration::from_secs(2);
        runner.key_down(false, None, pressed);
        assert_eq!(runner.key().pressed_at, Some(pressed));
        runner.shortcut();
    }

    /// The microphone works, and came too late for the words. "No microphone"
    /// would send the person to look for a fault that is not there.
    #[test]
    fn a_microphone_that_opened_too_late_is_not_called_missing() {
        let open = |millis| Some(Duration::from_millis(millis));
        assert_eq!(heard(Outcome::SilentInput, open(120)), Outcome::OnlySilence);
        assert_eq!(
            heard(Outcome::SilentInput, open(2_000)),
            Outcome::SilentInput
        );
        assert_eq!(heard(Outcome::Inserted, open(120)), Outcome::Inserted);
    }

    /// Without a speech model a dictation cannot start. That is said when the
    /// gesture was one, and never for Ctrl+C with the same key.
    #[test]
    fn a_missing_model_is_said_after_a_hold_and_not_after_a_shortcut() {
        let (runner, dictation, _) =
            runner_with_waiting_words(|words, _| pastes(words), pastes, false);
        dictation.release_waiting();

        runner.key_down(false, None, Instant::now());
        runner.key_up(Duration::ZERO);
        assert!(runner.needs_model());
        assert!(!runner.needs_model(), "it is said once");

        runner.key_down(false, None, Instant::now());
        runner.shortcut();
        assert!(!runner.needs_model(), "Ctrl+C is not a dictation");

        // A tap says nothing by itself, and a second one asks for hands-free.
        runner.key_down(false, None, Instant::now());
        runner.key_up(WINDOW);
        runner.key_down(true, None, Instant::now());
        assert!(runner.needs_model());
    }

    /// The ten-minute limit ends a take on a thread of its own. A press at
    /// that moment waits for it, and must see the words it left behind: a take
    /// over them would be the end of the only copy.
    #[test]
    fn a_press_that_waited_sees_the_words_that_came_meanwhile() {
        let (runner, dictation, _) = runner_with_waiting_words(
            |words, _| clipboard_unusable(words),
            clipboard_unusable,
            true,
        );
        let words = dictation.set_waiting(None);
        let ending = runner.take();
        let pressing = {
            let runner = Arc::clone(&runner);
            std::thread::spawn(move || runner.key_down(false, None, Instant::now()))
        };
        std::thread::sleep(Duration::from_millis(100));
        dictation.set_waiting(words);
        drop(ending);
        pressing.join().unwrap();
        assert!(
            key_is_drawn_down(&runner.block()),
            "the key is about the words"
        );
        runner.key_up(Duration::ZERO);
        assert_eq!(dictation.waiting().expect("kept").words, "Ship it Friday.");
    }

    // MARK: the next take while the last one is written down

    /// What was pasted, and into which window, by every test of this kind. Each
    /// has words of its own.
    static PASTED: Mutex<Vec<(String, Option<String>)>> = Mutex::new(Vec::new());

    fn note_paste(words: &str, target: Option<Target>) -> Result<(), InjectError> {
        if target.is_none() {
            return Err(InjectError::NoTarget);
        }
        let window = target.as_ref().and_then(Target::app_id).map(str::to_string);
        let mut pasted = PASTED.lock().unwrap_or_else(|error| error.into_inner());
        pasted.push((words.trim().into(), window));
        Ok(())
    }

    fn pasted(name: &str) -> Vec<(String, String)> {
        let pasted = PASTED.lock().unwrap_or_else(|error| error.into_inner());
        let of_this = pasted.iter().filter(|(words, _)| words.contains(name));
        of_this
            .map(|(words, window)| (words.clone(), window.clone().unwrap_or_default()))
            .collect()
    }

    /// A runner with a microphone that hears one second at a time and a
    /// recognizer that writes nothing before it is let.
    struct Desk {
        root: std::path::PathBuf,
        runner: Arc<Runner>,
        dictation: Arc<Dictation>,
        drawn: Arc<Mutex<Vec<Block>>>,
        opened: Arc<Mutex<usize>>,
        let_write: std::sync::mpsc::Sender<()>,
    }

    /// `says` is what the first take, the second and so on come to.
    fn desk(says: &'static [&'static str]) -> Desk {
        use std::sync::atomic::{AtomicU32, Ordering};
        static DESKS: AtomicU32 = AtomicU32::new(0);
        let number = DESKS.fetch_add(1, Ordering::Relaxed);
        let root = format!("openramble-queue-{}-{number}", std::process::id());
        let root = std::env::temp_dir().join(root);
        let _ = std::fs::remove_dir_all(&root);
        let mut dictation = Dictation::for_tests_in(
            root.clone(),
            Delivery {
                paste: note_paste,
                copy: pastes,
                types_for_you: true,
            },
        );
        let opened = Arc::new(Mutex::new(0));
        let (let_write, may_write) = channel::<()>();
        let (opens, may_write) = (Arc::clone(&opened), Mutex::new(may_write));
        dictation.stand_in = Some(crate::dictation::StandIn {
            // How loud it is tells which take it was.
            hears: Box::new(move || {
                let mut opens = opens.lock().unwrap();
                *opens += 1;
                Capture::that_heard(&[0.1 * *opens as f32; 16_000])
            }),
            writes: Box::new(move |sound| {
                let _ = may_write.lock().unwrap().recv();
                says[(sound[0] * 10.0).round() as usize - 1].into()
            }),
        });
        let dictation = Arc::new(dictation);
        let drawn = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&drawn);
        let block = TakeBlock::new(move |block| sink.lock().unwrap().push(block.clone()));
        let runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);
        runner.write_beside();
        Desk {
            root,
            runner,
            dictation,
            drawn,
            opened,
            let_write,
        }
    }

    impl Drop for Desk {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.root);
        }
    }

    impl Desk {
        fn press(&self, window: &str) {
            let target = Some(Target::for_app_id(window));
            self.runner.key_down(false, target, Instant::now());
        }

        fn release(&self) {
            self.runner.key_up(Duration::ZERO);
        }

        fn say(&self, window: &str) {
            self.press(window);
            self.release();
        }

        fn opened(&self) -> usize {
            *self.opened.lock().unwrap()
        }

        fn write_one(&self) {
            self.let_write.send(()).unwrap();
        }

        fn is_marked(&self, wanted: Mark) -> bool {
            matches!(self.runner.block(), Block::Take { mark, .. } if mark == wanted)
        }

        fn all_is_written(&self) -> bool {
            self.runner.after().unwritten == 0
        }
    }

    /// The person goes on talking before the words of the last dictation are
    /// there. The microphone opens at the press, and both land, in order and
    /// each where its key went down.
    #[test]
    fn the_next_take_is_heard_while_the_last_one_is_written() {
        let desk = desk(&["Heron one.", "Heron two.", "Heron three."]);
        desk.say("Letter");
        assert!(!desk.is_marked(Mark::Recording));

        desk.press("Chat");
        assert_eq!(desk.opened(), 2, "nobody waits for the first one's words");
        assert!(desk.is_marked(Mark::Recording));
        assert!(pasted("Heron").is_empty());

        // The first one lands while the second is said, and its end changes
        // nothing on the block.
        desk.write_one();
        until("the first words", || desk.all_is_written());
        assert_eq!(pasted("Heron"), [("Heron one.".into(), "Letter".into())]);
        assert!(desk.is_marked(Mark::Recording));

        // And a third one while the second waits for its turn.
        desk.release();
        desk.say("Notes");
        assert_eq!(desk.opened(), 3);
        desk.write_one();
        desk.write_one();
        until("all words", || desk.runner.block() == Block::Hidden);
        let landed = [("one", "Letter"), ("two", "Chat"), ("three", "Notes")]
            .map(|(words, window)| (format!("Heron {words}."), window.to_string()));
        assert_eq!(pasted("Heron"), landed);
    }

    /// The key goes down in the moment of a click, and once more long before one.
    #[test]
    fn words_go_to_the_window_that_came_forward_right_after_the_press() {
        let desk = desk(&["Dunlin one.", "Dunlin two."]);
        let front = Arc::new(Mutex::new("Letter"));
        let seen = Arc::clone(&front);
        let look = move || Some(Target::for_app_id(*seen.lock().unwrap()));
        desk.runner.look_after_a_press(look);

        desk.press("Letter");
        *front.lock().unwrap() = "Chat";
        let is_for = |window: &str| {
            let key = desk.runner.key();
            key.target.as_ref().and_then(Target::app_id) == Some(window)
        };
        until("the press to be for the chat", || is_for("Chat"));
        desk.release();
        desk.write_one();

        desk.press("Chat");
        std::thread::sleep(COMES_LATE + LOOKS_EVERY * 4);
        *front.lock().unwrap() = "Notes";
        std::thread::sleep(LOOKS_EVERY * 4);
        desk.release();
        desk.write_one();
        until("all words", || desk.runner.block() == Block::Hidden);
        let landed = [("one", "Chat"), ("two", "Chat")]
            .map(|(words, window)| (format!("Dunlin {words}."), window.to_string()));
        assert_eq!(pasted("Dunlin"), landed);
    }

    /// Ctrl+C with the dictation key, or a tap: the second take is dropped, and
    /// the first one is none of its business.
    #[test]
    fn dropping_the_next_take_leaves_the_last_one_alone() {
        for (is_tap, says, name) in [
            (false, &["Otter one."][..], "Otter"),
            (true, &["Badger one."][..], "Badger"),
        ] {
            let desk = desk(says);
            desk.say("Letter");
            desk.press("Letter");
            assert_eq!(desk.opened(), 2);
            if is_tap {
                desk.runner.key_up(WINDOW);
                until("the tap to end", || desk.is_marked(Mark::Working));
            } else {
                desk.runner.shortcut();
            }
            assert!(desk.is_marked(Mark::Working), "the first is still written");
            assert!(desk.runner.key().recording_since.is_none());
            desk.write_one();
            until("the first words", || desk.runner.block() == Block::Hidden);
            assert_eq!(pasted(name).len(), 1);
        }
    }

    /// Two quick presses while the last one is written: hands-free, as ever.
    #[test]
    fn the_next_take_can_go_hands_free() {
        let desk = desk(&["Marten one.", "Marten two."]);
        desk.say("Letter");
        desk.press("Letter");
        desk.runner.key_up(Duration::from_secs(5));
        desk.runner.key_down(true, None, Instant::now());
        assert!(desk.runner.is_hands_free());
        desk.write_one();
        until("the first words", || desk.all_is_written());
        assert!(is_hands_free_block(&desk.runner.block()));
        let letter = Some(Target::for_app_id("Letter"));
        desk.runner.stop_hands_free(letter);
        desk.write_one();
        until("all words", || desk.runner.block() == Block::Hidden);
        assert_eq!(pasted("Marten")[1], ("Marten two.".into(), "Letter".into()));
    }

    /// The first words cannot land. The block belongs to the voice that is heard
    /// now, and shows them right after.
    #[test]
    fn words_that_wait_are_shown_when_the_next_take_is_over() {
        let desk = desk(&["Falcon one.", "Falcon two.", "Falcon three."]);
        desk.runner.key_down(false, None, Instant::now());
        desk.release();
        desk.press("Letter");
        desk.write_one();
        until("the first one to wait", || desk.all_is_written());
        assert_eq!(desk.dictation.waiting().unwrap().words, "Falcon one.");
        assert!(desk.is_marked(Mark::Recording));
        desk.release();

        // Nobody has seen them yet, so another press is another take.
        desk.press("Letter");
        assert_eq!(desk.opened(), 3);
        desk.release();
        desk.write_one();
        desk.write_one();
        until("them to be shown", || desk.runner.block().shows_words());
        assert_eq!(desk.dictation.waiting().unwrap().words, "Falcon one.");
        assert_eq!(pasted("Falcon").len(), 2);

        // And now the key is about them.
        desk.press("Letter");
        assert!(key_is_drawn_down(&desk.runner.block()));
        desk.release();
        assert_eq!(pasted("Falcon").len(), 3);
        assert_eq!(desk.opened(), 3);
    }

    /// The first one came to nothing, which is said, only not over the voice
    /// that is heard now.
    #[test]
    fn how_a_take_ended_is_said_when_the_next_one_is_over() {
        let nothing = Block::Ending {
            ending: Ending::NothingRecognized,
        };
        let desk = desk(&["", "Plover two."]);
        desk.say("Letter");
        desk.press("Letter");
        desk.write_one();
        until("the first one", || desk.all_is_written());
        assert!(desk.is_marked(Mark::Recording));
        desk.release();
        assert!(!desk.drawn.lock().unwrap().contains(&nothing));
        desk.write_one();
        until("it to be said", || desk.runner.block() == nothing);
        assert_eq!(pasted("Plover").len(), 1);
    }

    /// Ramble quits while words are on their way: they arrive first.
    #[test]
    fn quitting_waits_for_the_words_that_are_on_their_way() {
        let desk = desk(&["Curlew one."]);
        desk.say("Letter");
        let runner = Arc::clone(&desk.runner);
        let quitting = std::thread::spawn(move || runner.keep_running_take());
        std::thread::sleep(Duration::from_millis(50));
        assert!(!quitting.is_finished());
        desk.write_one();
        quitting.join().unwrap();
        assert_eq!(pasted("Curlew").len(), 1);
    }

    /// The release of the second tap of a double tap and other strays: they are
    /// no dictation, and must not keep the block from leaving.
    #[test]
    fn a_stray_release_does_not_stand_in_the_line() {
        let desk = desk(&["Siskin one."]);
        desk.say("Letter");
        desk.release();
        desk.write_one();
        until("the words", || desk.runner.block() == Block::Hidden);
        assert!(desk.all_is_written());
    }

    /// Delete all clears waiting words from the block (and returns Home's
    /// phase to Idle), without disturbing a take whose microphone is still open.
    #[test]
    fn delete_all_hides_a_waiting_block_and_leaves_a_live_take_alone() {
        let root = std::env::temp_dir().join(format!(
            "openramble-runner-delete-all-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        let mut dictation = Dictation::for_tests_in(
            root.clone(),
            Delivery {
                paste: |words, _| clipboard_unusable(words),
                copy: pastes,
                types_for_you: true,
            },
        );
        assert!(!dictation.land("Ship it Friday.".into(), |_, _| true, None));
        dictation.delivery.paste = |words, _| pastes(words);
        let dictation = Arc::new(dictation);
        let block = TakeBlock::new(|_| {});
        let runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);

        runner.show_waiting(false);
        assert!(runner.block().shows_words());
        assert_eq!(
            crate::take::Phase::of(&runner.block()),
            crate::take::Phase::Waiting
        );

        dictation.delete_all().unwrap();
        runner.after_delete_all();
        assert_eq!(runner.block(), Block::Hidden);
        assert_eq!(
            crate::take::Phase::of(&runner.block()),
            crate::take::Phase::Idle
        );
        runner.act();
        runner.later();
        assert_eq!(runner.block(), Block::Hidden);

        let (live, _) = runner_with_a_take();
        live.block
            .show(Block::take(Mark::Recording, Duration::ZERO));
        live.after_delete_all();
        assert!(live.block().is_listening());

        let _ = std::fs::remove_dir_all(&root);
    }

    /// Button-driven updates (`act`, `later`) serialize with `after_delete_all`
    /// under `take`, so a failed retry cannot republish deleted words after
    /// Delete all has cleared the block.
    #[test]
    fn button_actions_serialize_with_delete_all_refresh() {
        type Gate = (Sender<()>, std::sync::mpsc::Receiver<()>);
        static ACT_GATE: Mutex<Option<Gate>> = Mutex::new(None);

        fn blocking_unusable(_: &str, _: Option<Target>) -> Result<(), InjectError> {
            let gate = ACT_GATE.lock().unwrap().take();
            if let Some((entered, release)) = gate {
                let _ = entered.send(());
                let _ = release.recv_timeout(Duration::from_secs(5));
            }
            Err(InjectError::Clipboard("busy".into()))
        }

        let make = |name: &str, paste: fn(&str, Option<Target>) -> Result<(), InjectError>| {
            let root = std::env::temp_dir().join(format!(
                "openramble-runner-{name}-{}-{:?}",
                std::process::id(),
                std::thread::current().id()
            ));
            let _ = std::fs::remove_dir_all(&root);
            let mut dictation = Dictation::for_tests_in(
                root.clone(),
                Delivery {
                    paste: |words, _| clipboard_unusable(words),
                    copy: clipboard_unusable,
                    types_for_you: true,
                },
            );
            assert!(!dictation.land("Ship it Friday.".into(), |_, _| false, None));
            dictation.delivery.paste = paste;
            let dictation = Arc::new(dictation);
            let block = TakeBlock::new(|_| {});
            let runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);
            runner.show_waiting(false);
            (root, runner, dictation)
        };

        // `act` waits behind `take`; once Delete all clears waiting words it
        // cannot republish them.
        let (root_a, runner_a, dictation_a) =
            make("act-after-delete", |words, _| clipboard_unusable(words));
        let refresh = runner_a.take();
        let (started_tx, started_rx) = channel();
        let (done_tx, done_rx) = channel();
        let worker = {
            let runner = Arc::clone(&runner_a);
            std::thread::spawn(move || {
                started_tx.send(()).unwrap();
                runner.act();
                let _ = done_tx.send(());
            })
        };
        started_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        let blocked = done_rx.recv_timeout(Duration::from_millis(80)).is_err();
        dictation_a.delete_all().unwrap();
        runner_a.block.show(Block::Hidden);
        drop(refresh);
        worker.join().unwrap();
        assert!(blocked, "act must wait for the runner refresh lock");
        assert_eq!(runner_a.block(), Block::Hidden);
        assert_eq!(dictation_a.waiting(), None);
        let _ = std::fs::remove_dir_all(&root_a);

        // `later` waits behind `take` in the same way.
        let (root_b, runner_b, dictation_b) =
            make("later-after-delete", |words, _| clipboard_unusable(words));
        let refresh = runner_b.take();
        let (started_tx, started_rx) = channel();
        let (done_tx, done_rx) = channel();
        let worker = {
            let runner = Arc::clone(&runner_b);
            std::thread::spawn(move || {
                started_tx.send(()).unwrap();
                runner.later();
                let _ = done_tx.send(());
            })
        };
        started_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        let blocked = done_rx.recv_timeout(Duration::from_millis(80)).is_err();
        dictation_b.delete_all().unwrap();
        runner_b.block.show(Block::Hidden);
        drop(refresh);
        worker.join().unwrap();
        assert!(blocked, "later must wait for the runner refresh lock");
        assert_eq!(runner_b.block(), Block::Hidden);
        assert_eq!(dictation_b.waiting(), None);
        let _ = std::fs::remove_dir_all(&root_b);

        // Conversely, `after_delete_all` waits for an in-progress `act` so the
        // refresh runs last and cannot be overtaken by a stale `show_waiting`.
        let (root_c, runner_c, _) = make("delete-after-act", blocking_unusable);
        let (entered_tx, entered_rx) = channel();
        let (release_tx, release_rx) = channel();
        *ACT_GATE.lock().unwrap() = Some((entered_tx, release_rx));
        let act_worker = {
            let runner = Arc::clone(&runner_c);
            std::thread::spawn(move || runner.act())
        };
        let entered = entered_rx.recv_timeout(Duration::from_secs(5)).is_ok();
        let (refresh_tx, refresh_rx) = channel();
        let refresh_worker = {
            let runner = Arc::clone(&runner_c);
            std::thread::spawn(move || {
                runner.after_delete_all();
                let _ = refresh_tx.send(());
            })
        };
        let waited = refresh_rx.recv_timeout(Duration::from_millis(80)).is_err();
        let _ = release_tx.send(());
        act_worker.join().unwrap();
        refresh_worker.join().unwrap();
        assert!(entered, "act should reach retry_waiting");
        assert!(waited, "after_delete_all must wait for an in-progress act");
        let _ = std::fs::remove_dir_all(&root_c);
    }

    /// Delete all during an actual open take clears an earlier take's History
    /// and owed ending while letting the live microphone finish, land and save;
    /// a pending press over deleted waiting words is cleared so neither release
    /// nor the hold timer acts on it.
    #[test]
    fn delete_all_during_an_open_take_keeps_it_and_clears_pending_runner_state() {
        let nothing = Block::Ending {
            ending: Ending::NothingRecognized,
        };
        let live = desk(&["", "Osprey two."]);
        live.say("Letter");
        live.press("Letter");
        assert_eq!(live.opened(), 2);
        assert!(live.is_marked(Mark::Recording));

        // The first take finishes wordless while the second microphone is open,
        // queuing an owed NothingRecognized ending and a History row.
        live.write_one();
        until("the first take to finish", || live.all_is_written());
        assert_eq!(live.dictation.history().load().len(), 1);
        assert_eq!(live.runner.after().owed, Some(nothing.clone()));

        live.dictation.delete_all().unwrap();
        live.runner.after_delete_all();
        assert!(live.is_marked(Mark::Recording));
        assert!(live.runner.key().recording_since.is_some());
        assert_eq!(live.runner.after().owed, None);
        assert!(live.dictation.history().load().is_empty());

        live.release();
        live.write_one();
        until("the open take to finish", || {
            live.all_is_written() && live.runner.block() == Block::Hidden
        });
        assert_eq!(pasted("Osprey"), [("Osprey two.".into(), "Letter".into())]);
        let rows = live.dictation.history().load();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].text, "Osprey two.");
        assert_eq!(
            live.dictation.last_dictation_text().as_deref(),
            Some("Osprey two.")
        );
        assert!(!live.drawn.lock().unwrap().contains(&nothing));

        // Pending press (`undecided`) over waiting words is cleared by Delete all.
        let pending = desk(&["Kestrel one.", "Kestrel two."]);
        pending.runner.key_down(false, None, Instant::now());
        pending.release();
        pending.write_one();
        until("waiting words", || pending.runner.block().shows_words());

        pending.press("Letter");
        assert!(pending.runner.key().undecided.is_some());
        assert!(key_is_drawn_down(&pending.runner.block()));

        pending.dictation.delete_all().unwrap();
        pending.runner.after_delete_all();
        assert_eq!(pending.runner.block(), Block::Hidden);
        assert!(pending.runner.key().undecided.is_none());
        assert!(pending.runner.key().pressed_at.is_none());

        pending.release();
        std::thread::sleep(TAP_LIMIT + Duration::from_millis(80));
        assert_eq!(pending.opened(), 1);
        assert!(pasted("Kestrel").is_empty());
        assert_eq!(pending.runner.block(), Block::Hidden);
    }

    /// A routine ending on the next take (e.g. a spoken take-back that ends in
    /// Kept) must not overwrite an owed failure/loss from the take before it.
    #[test]
    fn a_routine_ending_does_not_overwrite_an_owed_failure() {
        let nothing = Block::Ending {
            ending: Ending::NothingRecognized,
        };
        let desk = desk(&["", "Take two. Scratch that."]);
        desk.say("Letter");
        desk.press("Letter");
        desk.write_one();
        until("the first take to finish", || desk.all_is_written());
        assert_eq!(desk.runner.after().owed, Some(nothing.clone()));

        desk.release();
        desk.write_one();
        until("the second take to finish", || desk.all_is_written());
        assert_eq!(desk.runner.block(), nothing);
    }

    /// An owed failure/loss must not be discarded when the next take ends in
    /// waiting words: once the waiting words paste, go to Later, or yield to a
    /// third take, the failure is still shown. By contrast, a routine earlier
    /// notice does not follow across waiting words into a third take.
    #[test]
    fn an_owed_failure_survives_waiting_words_and_is_shown_when_they_leave() {
        let nothing = Block::Ending {
            ending: Ending::NothingRecognized,
        };

        // Case 1: waiting words are pasted by tapping the key.
        let on_paste = desk(&["", "Kite two."]);
        on_paste.say("Letter");
        on_paste.runner.key_down(false, None, Instant::now());
        on_paste.write_one();
        until("first take", || on_paste.all_is_written());
        on_paste.release();
        on_paste.write_one();
        until("waiting words", || on_paste.runner.block().shows_words());
        on_paste.press("Letter");
        on_paste.release();
        assert_eq!(pasted("Kite"), [("Kite two.".into(), "Letter".into())]);
        assert_eq!(on_paste.runner.block(), nothing);

        // Case 2: waiting words are set aside with Later.
        let on_later = desk(&["", "Gull two."]);
        on_later.say("Letter");
        on_later.runner.key_down(false, None, Instant::now());
        on_later.write_one();
        until("first take", || on_later.all_is_written());
        on_later.release();
        on_later.write_one();
        until("waiting words", || on_later.runner.block().shows_words());
        on_later.runner.later();
        assert_eq!(on_later.runner.block(), nothing);

        // Case 3: waiting words yield to a third take that lands cleanly.
        let on_third = desk(&["", "Tern two.", "Tern three."]);
        on_third.say("Letter");
        on_third.runner.key_down(false, None, Instant::now());
        on_third.write_one();
        until("first take", || on_third.all_is_written());
        on_third.release();
        on_third.write_one();
        until("waiting words", || on_third.runner.block().shows_words());
        on_third.press("Letter");
        until("third take to open", || on_third.opened() == 3);
        on_third.release();
        on_third.write_one();
        until("third take to finish", || on_third.all_is_written());
        assert_eq!(pasted("Tern"), [("Tern three.".into(), "Letter".into())]);
        assert_eq!(on_third.runner.block(), nothing);

        // Case 4: a routine earlier notice (Kept) does NOT survive across
        // waiting words to blame a third take.
        let routine = desk(&["Drop this. Scratch that.", "Wren two.", "Wren three."]);
        routine.say("Letter");
        routine.runner.key_down(false, None, Instant::now());
        routine.write_one();
        until("first take", || routine.all_is_written());
        routine.release();
        routine.write_one();
        until("waiting words", || routine.runner.block().shows_words());
        routine.press("Letter");
        until("third take to open", || routine.opened() == 3);
        routine.release();
        routine.write_one();
        until("third take to finish", || routine.all_is_written());
        assert_eq!(pasted("Wren"), [("Wren three.".into(), "Letter".into())]);
        assert_eq!(routine.runner.block(), Block::Hidden);
    }
}
