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

use crate::adapters::capture::{Recording, MAXIMUM_TAKE_SECONDS};
use crate::adapters::hotkey::Hotkey;
use crate::adapters::inject::{self, Target};
use crate::devices::{Desk, Wanted};
use crate::dictation::Dictation;
use crate::session::Outcome;
use crate::take::{Block, Mark, TakeBlock, TAP_LIMIT};
use ramble_sync::{Fate, Wish};
use std::sync::{Arc, Mutex, MutexGuard, TryLockError};
use std::time::{Duration, Instant};

pub struct Runner {
    dictation: Arc<Dictation>,
    block: Arc<TakeBlock>,
    hotkey: Mutex<Hotkey>,
    key: Mutex<Key>,
    /// Held by whoever is starting, finishing or dropping a take.
    ///
    /// A hold over waiting words starts its take from a timer, not from the
    /// key's own thread, so a release can arrive while the microphone is
    /// still opening. Finishing a take that has not started yet would find no
    /// microphone to stop, and the one that opened a moment later would stay
    /// live with nothing left to close it. One at a time rules that out.
    take: Mutex<()>,
    /// Whether another device may write here now: the screen is not locked, and
    /// Ramble records nothing. A meeting counts, and so does the window.
    pub(crate) is_free: fn() -> bool,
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
}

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
            is_free: || !inject::is_locked() && !Recording::is_running(),
        })
    }

    pub fn hotkey(&self) -> Hotkey {
        *self
            .hotkey
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Update the dictation key used on waiting blocks.
    pub fn set_hotkey(&self, key: Hotkey) {
        *self
            .hotkey
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = key;
        if self.dictation.waiting().is_some() {
            self.show_waiting(false);
        }
    }

    /// What the block shows now, for a page that has just loaded.
    pub fn block(&self) -> Block {
        self.block.current()
    }

    /// The dictation key went down.
    ///
    /// `second_tap` is a press inside the double-tap window: the take the first
    /// one opened goes hands-free. Over waiting words it is a tap like any
    /// other, and where the first one opened no take it starts none.
    pub fn key_down(self: &Arc<Self>, second_tap: bool, target: Option<Target>) {
        if second_tap && self.go_hands_free() {
            return;
        }
        self.key().target = target;
        match self.dictation.waiting() {
            // Copied words have nothing left to press: the key dictates again.
            Some(waiting) if waiting.copied => {
                if !second_tap {
                    let _take = self.take();
                    self.begin_over_waiting_words(Instant::now());
                }
            }
            Some(_) => {
                let pressed_at = Instant::now();
                let press = {
                    let mut key = self.key();
                    key.presses += 1;
                    key.pressed_at = Some(pressed_at);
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
                        this.begin_over_waiting_words(pressed_at);
                    }
                });
            }
            None => {
                if !second_tap {
                    let _take = self.take();
                    // A tap from before that is still listening is over.
                    if self.key().tapped.take().is_some() {
                        self.dictation.cancel();
                    }
                    self.begin(Instant::now());
                }
            }
        }
    }

    /// The dictation key came up. A tap waits `after` for a second press; a
    /// hold ends at once, and `after` is zero.
    pub fn key_up(self: &Arc<Self>, after: Duration) {
        let _take = self.take();
        let tap = {
            let mut key = self.key();
            if key.hands_free {
                return;
            }
            let opened_a_take = key.recording_since.is_some() && key.undecided.is_none();
            (opened_a_take && !after.is_zero()).then(|| {
                key.presses += 1;
                key.tapped = Some(key.presses);
                key.presses
            })
        };
        let Some(tap) = tap else {
            return self.finish_take();
        };
        let this = Arc::clone(self);
        std::thread::spawn(move || {
            std::thread::sleep(after + TAP_SLACK);
            let _take = this.take();
            if this.key().tapped != Some(tap) {
                return;
            }
            // Nobody pressed again. A tap is too short to have said anything.
            this.key().clear();
            this.dictation.cancel();
            this.show_what_is_left();
        });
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
            .show(Block::take(Mark::HandsFree, since.elapsed()));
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
                this.key().target = inject::target();
                this.finish_take();
            }
        });
        true
    }

    /// The press that ends a hands-free take. The words go where the person is
    /// now, which need not be where they began.
    pub fn stop_hands_free(&self, target: Option<Target>) {
        let _take = self.take();
        {
            let mut key = self.key();
            if !key.hands_free {
                return;
            }
            key.target = target;
        }
        self.finish_take();
    }

    /// When the dictation that ended after `began` had its words out. Without
    /// words that is now.
    pub fn finished_since(&self, began: Instant) -> Instant {
        let landed_at = self.dictation.landed_at().filter(|at| *at >= began);
        landed_at.unwrap_or_else(Instant::now)
    }

    /// The app leaves with the microphone open: what was said so far is kept.
    pub fn keep_running_take(&self) {
        let _take = self.take();
        self.key().clear();
        self.dictation.keep_running_take();
    }

    /// The take is over: turn it into words. Called with the take held.
    fn finish_take(&self) {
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
        if let Some(recorded) = recorded {
            // The clock stops where the microphone did.
            self.block.show(Block::take(Mark::Closed, recorded));
        }
        let held = pressed_at.map(|at| at.elapsed()).unwrap_or_default();
        let outcome = self.dictation.finish(held, target);
        report(&outcome);
        // A release with no press of its own, such as the second tap of a
        // double tap, ends nothing, so it leaves the block as it is.
        if pressed_at.is_some() {
            self.block.show(Block::after(
                &outcome,
                self.dictation.waiting(),
                self.hotkey(),
            ));
        }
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
        self.act_at(inject::target());
    }

    fn act_at(&self, target: Option<Target>) {
        if self.dictation.waiting().is_none() {
            return;
        }
        match self.dictation.retry_waiting(target) {
            Some(ending) => self.block.show(Block::Ending { ending }),
            None => self.show_waiting(false),
        }
    }

    /// Later: the block leaves and the words stay in History.
    pub fn later(&self) {
        let Some(waiting) = self.dictation.waiting() else {
            return;
        };
        match self.dictation.release_waiting() {
            // They are in the history of the device that heard them.
            Some(_) if waiting.from.is_some() => self.block.show(Block::Hidden),
            Some(ending) => self.block.show(Block::Ending { ending }),
            // History never had them and the clipboard refused them: the
            // block is the only place they are, so it stays.
            None => self.show_waiting(false),
        }
    }

    /// A new take over words that wait. They leave the block first; if they
    /// cannot, because nothing else holds them, the take does not start.
    fn begin_over_waiting_words(&self, pressed_at: Instant) {
        if self.dictation.release_waiting().is_some() {
            self.begin(pressed_at);
        } else {
            self.show_waiting(false);
        }
    }

    fn begin(&self, pressed_at: Instant) {
        self.key().pressed_at = Some(pressed_at);
        let block = &self.block;
        let started = self
            .dictation
            .begin(|| block.show(Block::take(Mark::Starting, Duration::ZERO)));
        match started {
            Ok(()) => {
                self.key().recording_since = Some(Instant::now());
                self.block
                    .show(Block::take(Mark::Recording, Duration::ZERO));
            }
            Err(refusal) => {
                eprintln!("{refusal}");
                self.key().pressed_at = None;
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
                waiting,
                key: self.hotkey(),
                key_down,
            }),
            None => self.block.show(Block::Hidden),
        }
    }

    fn show_what_is_left(&self) {
        self.show_waiting(false);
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

impl Desk for Runner {
    /// The words of another device go the way of a dictation: pasted where the
    /// person is now, or waiting on the block. They are not in History here,
    /// because they are in the history of the device that heard them.
    ///
    /// They never wait for their turn: whoever sent them would not know any more
    /// where they land.
    fn write(&self, from: &str, text: String, wanted: Wanted) -> Fate {
        // Whoever dictates has this until the words are out.
        let _take = match self.take.try_lock() {
            Ok(take) => take,
            Err(TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
            Err(TryLockError::WouldBlock) => return Fate::Busy,
        };
        // Words on the block are the person's, copied ones as long as it says so.
        let waiting = self.dictation.waiting();
        if waiting.is_some_and(|words| !words.copied) || self.block().shows_words() {
            return Fate::Busy;
        }
        let is_free = self.is_free;
        let no = move || match () {
            () if !wanted() => Some(Fate::Refused),
            () if !is_free() => Some(Fate::Busy),
            () => None,
        };
        if let Some(fate) = no() {
            return fate;
        }
        let delivery = &self.dictation.delivery;
        let still = no.clone();
        let target = inject::target().map(|one| one.for_another(move || still().is_none()));
        if delivery.types_for_you && (delivery.paste)(&text, target).is_ok() {
            self.block.show(Block::Wrote { name: from.into() });
            return Fate::Written;
        }
        // It may have been called off on the way.
        if let Some(fate) = no() {
            return fate;
        }
        self.dictation.wait_from(from, text);
        self.show_waiting(false);
        Fate::Waits
    }

    fn ask(&self, wish: Option<Wish>) {
        self.block
            .ask(wish.map(|Wish { id, name }| Block::Asking { id, name }));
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
        Outcome::Truncated => {
            eprintln!("The recording reached the ten-minute limit and was cut short.")
        }
        Outcome::Failed(error) | Outcome::FailedHeld(error) => eprintln!("{error}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
        runner_over(dictation)
    }

    fn runner_over(dictation: Dictation) -> (Arc<Runner>, Arc<Dictation>, Arc<Mutex<Vec<Block>>>) {
        let dictation = Arc::new(dictation);
        let drawn = Arc::new(Mutex::new(Vec::new()));
        let sink = Arc::clone(&drawn);
        let block = TakeBlock::new(move |block| sink.lock().unwrap().push(block.clone()));
        let mut runner = Runner::new(Arc::clone(&dictation), block, Hotkey::RightControl);
        Arc::get_mut(&mut runner).unwrap().is_free = || true;
        (runner, dictation, drawn)
    }

    /// A runner on which nothing waits.
    fn runner_that_is_free(
        paste: fn(&str, Option<Target>) -> Result<(), InjectError>,
        types_for_you: bool,
    ) -> (Arc<Runner>, Arc<Dictation>, Arc<Mutex<Vec<Block>>>) {
        runner_over(Dictation::for_tests(Delivery {
            paste,
            copy: must_not_copy,
            types_for_you,
        }))
    }

    fn must_not_copy(_: &str) -> Result<(), InjectError> {
        panic!("the clipboard is the person's")
    }

    /// The phone waits for the answer, and may write here.
    fn wanted() -> Wanted {
        Arc::new(|| true)
    }

    /// What waits on the block is the person's. A text from a phone moves none of
    /// it, wherever else it is, and leaves the clipboard alone.
    #[test]
    fn words_that_wait_are_not_moved_for_a_phone() {
        for kept_nowhere_else in [true, false] {
            let (runner, dictation, _) = runner_with_waiting_words(
                |words, _| pastes(words),
                must_not_copy,
                kept_nowhere_else,
            );
            runner.show_waiting(false);
            let fate = runner.write("Phone", "Late.".into(), wanted());
            assert_eq!(fate, Fate::Busy);
            assert_eq!(dictation.waiting().unwrap().words, "Ship it Friday.");
            runner.act();
            let fate = runner.write("Phone", "Late.".into(), wanted());
            assert_eq!(fate, Fate::Written);
        }
        // Copied words wait for the person's own paste, as long as the block
        // says so. Then they are gone from it, and only the clipboard has them.
        let (runner, dictation, _) = runner_over(Dictation::for_tests(Delivery {
            paste: |words, _| pastes(words),
            copy: pastes,
            types_for_you: false,
        }));
        dictation.land("Ship it Friday.".into(), |_, _| true, None);
        assert!(dictation.waiting().unwrap().copied);
        runner.show_waiting(false);
        let fate = runner.write("Phone", "Late.".into(), wanted());
        assert_eq!(fate, Fate::Busy);
        runner.block.show(Block::Hidden);
        let fate = runner.write("Phone", "Late.".into(), wanted());
        assert_eq!(fate, Fate::Waits);
    }

    /// Whoever waits for the key would write long after the phone gave up.
    #[test]
    fn a_phone_hears_at_once_that_somebody_dictates() {
        let (mut runner, _, drawn) = runner_that_is_free(|_, _| panic!("not now"), true);
        let take = runner.take();
        let (fate, is_early) = std::thread::scope(|scope| {
            let write = scope.spawn(|| runner.write("Phone", "Late.".into(), wanted()));
            let since = Instant::now();
            while !write.is_finished() && since.elapsed() < Duration::from_secs(5) {
                std::thread::sleep(Duration::from_millis(5));
            }
            let is_early = write.is_finished();
            drop(take);
            (write.join(), is_early)
        });
        assert!(is_early, "it does not wait for the dictation");
        assert_eq!(fate.unwrap(), Fate::Busy);
        // Ramble records in its window, or the screen is locked.
        Arc::get_mut(&mut runner).unwrap().is_free = || false;
        let fate = runner.write("Phone", "Late.".into(), wanted());
        assert_eq!(fate, Fate::Busy);
        assert!(drawn.lock().unwrap().is_empty());
    }

    /// The phone is forgotten, or gone, while the paste is on its way.
    #[test]
    fn a_text_that_nobody_wants_any_more_is_not_kept() {
        let (runner, dictation, drawn) =
            runner_that_is_free(|words, _| clipboard_unusable(words), true);
        let asked = std::sync::atomic::AtomicBool::new(true);
        let once: Wanted = Arc::new(move || asked.swap(false, std::sync::atomic::Ordering::SeqCst));
        let fate = runner.write("Phone", "Late.".into(), once);
        assert_eq!((fate, dictation.waiting()), (Fate::Refused, None));
        assert!(drawn.lock().unwrap().is_empty());
        let (runner, ..) = runner_that_is_free(|_, _| panic!("not wanted"), true);
        let fate = runner.write("Phone", "Late.".into(), Arc::new(|| false));
        assert_eq!(fate, Fate::Refused);
    }

    /// What a phone sent and could not land is on the block with its name, and
    /// on the clipboard only after a click there.
    #[test]
    fn a_text_that_cannot_land_waits_on_the_block_alone() {
        for types_for_you in [true, false] {
            let blocked = |_: &str, _| Err(InjectError::Keystroke("blocked".into()));
            let (runner, dictation, drawn) = runner_that_is_free(blocked, types_for_you);
            let fate = runner.write("Phone", "Late.".into(), wanted());
            assert_eq!(fate, Fate::Waits);
            let waiting = dictation.waiting().unwrap();
            assert_eq!(
                (&*waiting.words, waiting.from, waiting.copied),
                ("Late.", Some("Phone".into()), false)
            );
            assert!(drawn.lock().unwrap().last().unwrap().shows_words());
            assert!(
                dictation.listed().is_empty(),
                "History here has nothing of it"
            );
            // Not now: the phone has them, and that is all.
            runner.later();
            assert_eq!((dictation.waiting(), runner.block()), (None, Block::Hidden));
        }
        let (runner, dictation, _) = runner_over(Dictation::for_tests(Delivery {
            paste: |_, _| panic!("nothing types here"),
            copy: pastes,
            types_for_you: false,
        }));
        runner.write("Phone", "Late.".into(), wanted());
        runner.act();
        assert!(dictation.waiting().unwrap().copied, "after a click");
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
        runner.key_down(false, None);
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
        runner.key_down(false, None);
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
        runner.key_down(true, None);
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
        runner.key_down(false, None);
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
        runner.key_down(false, None);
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
        runner.key_down(true, None);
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
        runner.key_down(true, None);
        assert!(!runner.is_hands_free());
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
        runner.key_down(false, None);
        runner.key_up(WINDOW);
        assert_eq!(dictation.waiting(), None);
        runner.key_down(true, None);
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
}
