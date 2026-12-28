//! The guests' loudspeaker for Reed aloud, fed by [`Crowd`].
//!
//! Each guest's loop lives in `sounds/game-*.opus` as 24 kHz mono, packets of
//! Opus after their length. They are decoded and resampled to the loudspeaker's
//! rate on a thread of their own without holding the [`Crowd`], then lent in a
//! few milliseconds. The audio callback itself never waits: if it cannot have
//! the [`Crowd`] at once, it hands out silence. So it also says by itself how
//! loud everybody was, and whoever wants to know that holds up nobody.
//!
//! The page tells people to take their headphones off, and that the game goes on
//! by itself then. So a loudspeaker that went away is looked for until there is
//! one again.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample, I24, U24};
use ramble_game::crowd::{self, Crowd};
use ramble_game::loud::decibels;
use ramble_game::Guest;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

/// Sample rate of the embedded `game-*.opus` loops.
pub const LOOP_RATE: u32 = 24_000;
/// Opus adds 6.5 ms of encoder lookahead before each sound: 156 samples at 24 kHz.
pub const OPUS_SKIP: usize = 156;
/// Exact length of the four 45 s loops at 24 kHz.
pub const LOOP_SAMPLES: usize = 45 * LOOP_RATE as usize;
/// Exact length of the goose's 24 s loop at 24 kHz.
pub const GOOSE_SAMPLES: usize = 24 * LOOP_RATE as usize;
/// What the [`Crowd`] is asked for while no loudspeaker has said its rate.
const FALLBACK_RATE: u32 = 48_000;
/// Maximum Opus frame size (120 ms at 24 kHz).
const MAX_OPUS_FRAME: usize = LOOP_RATE as usize * 120 / 1000;
/// Loudness of silence.
const SILENCE_DB: f64 = -120.0;
/// How often somebody looks whether the loudspeaker is still there.
const LOOK: Duration = Duration::from_secs(1);
/// So many looks it may take nothing before it counts as gone, whatever the
/// sound system says about it.
const PATIENCE: usize = 3;
/// How fast the guests are back on another loudspeaker, in seconds.
const BACK_WITHIN: f64 = 0.3;

const RADIO: &[u8] = include_bytes!("../../sounds/game-radio.opus");
const CAFE: &[u8] = include_bytes!("../../sounds/game-cafe.opus");
const TALK_EN: &[u8] = include_bytes!("../../sounds/game-talk-en.opus");
const TALK_RU: &[u8] = include_bytes!("../../sounds/game-talk-ru.opus");
const BAND: &[u8] = include_bytes!("../../sounds/game-band.opus");
const GOOSE: &[u8] = include_bytes!("../../sounds/game-goose.opus");

/// What the game asks of its loudspeaker. Implemented by [`Noise`] for real
/// hardware and by a made-up loudspeaker in tests.
pub trait Speaker: Send + Sync {
    /// Exactly these guests make noise, each with its share, faded over `seconds`.
    fn guests(&self, shares: &[(Guest, f64)], seconds: f64);
    /// Overall loudness, 0...1, reached within `seconds`.
    fn volume(&self, volume: f64, seconds: f64);
    /// How loud the last 50 ms handed to the loudspeaker were, in dB (-120 for
    /// silence). It stays as it was when the loudspeaker goes away: so loud
    /// they should be, and the game sees that they are not.
    fn played(&self) -> f64;
    /// How loud one guest is by themselves now, 0...1, for drawing.
    fn loud(&self, guest: Guest) -> f32;
    /// Close the loudspeaker while the game is paused, and keep the loops.
    fn suspend(&self) {}
    /// Open it again.
    fn wake(&self) {}
}

fn locked<T>(what: &Mutex<T>) -> MutexGuard<'_, T> {
    what.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Raw embedded Opus bytes for `guest` in `language` (`talk-ru` in Russian,
/// `talk-en` otherwise).
fn loop_bytes(guest: Guest, language: &str) -> &'static [u8] {
    match guest {
        Guest::Radio => RADIO,
        Guest::Cafe => CAFE,
        Guest::Neighbours if language == "ru" => TALK_RU,
        Guest::Neighbours => TALK_EN,
        Guest::Band => BAND,
        Guest::Goose => GOOSE,
    }
}

/// Expected loop length in samples at [`LOOP_RATE`].
pub fn expected_loop_samples(guest: Guest) -> usize {
    match guest {
        Guest::Goose => GOOSE_SAMPLES,
        _ => LOOP_SAMPLES,
    }
}

/// Decode one embedded guest loop at 24 kHz mono, drop Opus's 6.5 ms (156-sample)
/// pre-skip, and trim to the exact loop length (45.00 s, or 24.00 s for the goose).
pub fn decode_loop(guest: Guest, language: &str) -> Vec<f32> {
    let mut packets = loop_bytes(guest, language);
    let Ok(mut decoder) = opus::Decoder::new(LOOP_RATE, opus::Channels::Mono) else {
        return Vec::new();
    };
    let wanted = expected_loop_samples(guest);
    let mut sound = Vec::with_capacity(OPUS_SKIP + wanted);
    let mut frame = [0.0_f32; MAX_OPUS_FRAME];
    while let [low, high, rest @ ..] = packets {
        let length = usize::from(u16::from_le_bytes([*low, *high])).min(rest.len());
        let (packet, after) = rest.split_at(length);
        if let Ok(read) = decoder.decode_float(packet, &mut frame, false) {
            sound.extend_from_slice(&frame[..read]);
        }
        packets = after;
    }
    if sound.len() <= OPUS_SKIP {
        return Vec::new();
    }
    sound.drain(..OPUS_SKIP);
    sound.truncate(wanted);
    sound
}

/// The guests, and what the loudspeaker's thread says of them.
struct Room {
    crowd: Mutex<Crowd>,
    /// How loud the last 50 ms were, in dB, as bits.
    played: AtomicU64,
    /// How loud each guest is by themselves, as bits, in the order of [`Guest::ALL`].
    loud: [AtomicU32; Guest::ALL.len()],
    /// The blocks that were asked for: a loudspeaker that is there asks.
    blocks: AtomicUsize,
    /// The last 50 ms that were handed out, silence too.
    last: Mutex<VecDeque<f32>>,
}

impl Room {
    fn new(rate: u32) -> Arc<Self> {
        let window = (f64::from(rate) * ramble_game::FRAME).round().max(1.0) as usize;
        Arc::new(Room {
            crowd: Mutex::new(Crowd::new(rate)),
            played: AtomicU64::new(SILENCE_DB.to_bits()),
            loud: Default::default(),
            blocks: AtomicUsize::new(0),
            last: Mutex::new(vec![0.0; window].into()),
        })
    }

    fn crowd(&self) -> MutexGuard<'_, Crowd> {
        locked(&self.crowd)
    }

    /// Hand out one block, without ever waiting or allocating: silence where
    /// somebody has the [`Crowd`] just now.
    fn fill<T: SizedSample + FromSample<f32>>(&self, block: &mut [T], channels: usize) {
        self.blocks.fetch_add(1, Ordering::Relaxed);
        // Taken only while another loudspeaker opens or `close` empties it.
        let Ok(mut last) = self.last.try_lock() else {
            block.fill(T::from_sample(0.0_f32));
            return;
        };
        let mut crowd = self.crowd.try_lock().ok();
        let channels = channels.max(1);
        let mut one = [0.0_f32; 512];
        for part in block.chunks_mut(one.len() * channels) {
            let one = &mut one[..part.len().div_ceil(channels)];
            if let Some(crowd) = &mut crowd {
                crowd.fill(one);
            }
            for (frame, sample) in part.chunks_mut(channels).zip(one) {
                frame.fill(T::from_sample(*sample));
                last.pop_front();
                last.push_back(*sample);
            }
        }
        let power = last.iter().map(|s| f64::from(*s).powi(2)).sum::<f64>() / last.len() as f64;
        self.tell(decibels(power), |guest| {
            crowd.as_ref().map_or(0.0, |crowd| crowd.loud(guest))
        });
    }

    fn tell(&self, played: f64, loud: impl Fn(Guest) -> f32) {
        self.played.store(played.to_bits(), Ordering::Relaxed);
        for (guest, told) in Guest::ALL.into_iter().zip(&self.loud) {
            told.store(loud(guest).to_bits(), Ordering::Relaxed);
        }
    }
}

/// An open loudspeaker that takes its sound from a [`Room`]. Dropping it closes it.
struct Open {
    rate: u32,
    room: Arc<Room>,
    _stream: Box<dyn Send>,
    failed: Arc<AtomicBool>,
}

/// Opens the loudspeaker this computer uses now. It gets the room that was there
/// before with its rate, and makes a new one where the rate is another.
type Opener = Box<dyn Fn(Option<(u32, Arc<Room>)>) -> Result<Open, String> + Send + Sync>;

struct Now {
    open: Option<Open>,
    /// The room of the last loudspeaker, with its rate and its loops.
    last: Option<(u32, Arc<Room>)>,
    /// Nobody hears it before there is a loudspeaker.
    empty: Arc<Room>,
    /// Between `wake` and `suspend`.
    is_wanted: bool,
    /// Who should be heard, and how loud: another loudspeaker has to know.
    shares: Vec<(Guest, f64)>,
    volume: f64,
    stop_loading: Arc<AtomicBool>,
    /// It was said already that there is no loudspeaker.
    has_complained: bool,
}

impl Now {
    fn room(&self) -> &Arc<Room> {
        self.last.as_ref().map_or(&self.empty, |(_, room)| room)
    }

    fn is_playing(&self) -> bool {
        self.open
            .as_ref()
            .is_some_and(|open| !open.failed.load(Ordering::Relaxed))
    }
}

struct Shared {
    language: String,
    opener: Opener,
    now: Mutex<Now>,
}

impl Shared {
    /// Open a loudspeaker, unless there is one or nobody wants it. The sound
    /// system may take its time, and meanwhile nobody waits for `now`.
    fn open(self: &Arc<Self>) {
        let (last, failed) = {
            let mut now = locked(&self.now);
            if !now.is_wanted || now.is_playing() {
                return;
            }
            (now.last.clone(), now.open.take())
        };
        // A device that allows one stream is busy until this one is closed.
        drop(failed);
        let opened = (self.opener)(last);
        // What closes is dropped after `now` is free again.
        let mut old = None;
        let mut now = locked(&self.now);
        match opened {
            Ok(open) if now.is_wanted && !now.is_playing() => {
                if !Arc::ptr_eq(now.room(), &open.room) {
                    {
                        let mut crowd = open.room.crowd();
                        crowd.guests(&now.shares, BACK_WITHIN);
                        crowd.volume(now.volume, BACK_WITHIN);
                    }
                    // So loud they should be again.
                    let played = now.room().played.load(Ordering::Relaxed);
                    open.room.played.store(played, Ordering::Relaxed);
                    now.stop_loading.store(true, Ordering::Relaxed);
                    now.stop_loading = self.load(&open);
                }
                now.last = Some((open.rate, Arc::clone(&open.room)));
                now.has_complained = false;
                old = now.open.replace(open);
            }
            // Left meanwhile, or somebody else was faster.
            Ok(open) => old = Some(open),
            Err(error) => {
                if !now.has_complained {
                    eprintln!("game speakers could not open: {error}");
                }
                now.has_complained = true;
            }
        }
        drop(now);
        drop(old);
    }

    /// Lend the guests their loops, on a thread of their own.
    fn load(&self, open: &Open) -> Arc<AtomicBool> {
        let stop = Arc::new(AtomicBool::new(false));
        let (room, rate) = (Arc::clone(&open.room), open.rate);
        let (language, stopped) = (self.language.clone(), Arc::clone(&stop));
        let loading = std::thread::Builder::new().name("openramble-game-sounds".into());
        if let Err(error) =
            loading.spawn(move || load_all_guests(&room.crowd, rate, &language, &stopped))
        {
            eprintln!("game speakers have no sounds: {error}");
        }
        stop
    }

    /// Close it. The loops stay, silent also for one that is just opening.
    fn close(&self) {
        let (open, room) = {
            let mut now = locked(&self.now);
            now.is_wanted = false;
            now.room().crowd().volume(0.0, 0.0);
            (now.open.take(), Arc::clone(now.room()))
        };
        // Only then does it say nothing more about the guests.
        drop(open);
        locked(&room.last).make_contiguous().fill(0.0);
        room.tell(SILENCE_DB, |_| 0.0);
    }
}

/// Look for the loudspeaker as long as the game is there.
fn keep_open(shared: &Weak<Shared>, look: Duration) {
    let (mut blocks, mut idle) = (0, 0);
    loop {
        std::thread::sleep(look);
        let Some(shared) = shared.upgrade() else {
            return;
        };
        {
            let now = locked(&shared.now);
            let asked = now.room().blocks.load(Ordering::Relaxed);
            idle = if now.is_wanted && now.open.is_some() && asked == blocks {
                idle + 1
            } else {
                0
            };
            blocks = asked;
            if let (Some(open), true) = (&now.open, idle >= PATIENCE) {
                open.failed.store(true, Ordering::Relaxed);
                idle = 0;
            }
        }
        shared.open();
    }
}

/// The real loudspeaker for Reed aloud. Dropping it closes it, and nothing of
/// it is kept.
pub struct Noise(Arc<Shared>);

impl Noise {
    pub fn open(language: &str) -> Self {
        Self::with(language, Box::new(default_speakers), LOOK)
    }

    fn with(language: &str, opener: Opener, look: Duration) -> Self {
        let shared = Arc::new(Shared {
            language: language.to_owned(),
            opener,
            now: Mutex::new(Now {
                open: None,
                last: None,
                empty: Room::new(FALLBACK_RATE),
                is_wanted: true,
                shares: Vec::new(),
                volume: 0.0,
                stop_loading: Arc::default(),
                has_complained: false,
            }),
        });
        shared.open();
        let kept = Arc::downgrade(&shared);
        let keeping = std::thread::Builder::new().name("openramble-game-speakers".into());
        if let Err(error) = keeping.spawn(move || keep_open(&kept, look)) {
            eprintln!("game speakers are not looked after: {error}");
        }
        Noise(shared)
    }
}

impl Drop for Noise {
    fn drop(&mut self) {
        locked(&self.0.now)
            .stop_loading
            .store(true, Ordering::Relaxed);
        self.0.close();
    }
}

impl Speaker for Noise {
    fn guests(&self, shares: &[(Guest, f64)], seconds: f64) {
        let mut now = locked(&self.0.now);
        now.shares = shares.to_vec();
        now.room().crowd().guests(shares, seconds);
    }

    fn volume(&self, volume: f64, seconds: f64) {
        let mut now = locked(&self.0.now);
        now.volume = volume;
        now.room().crowd().volume(volume, seconds);
    }

    fn played(&self) -> f64 {
        f64::from_bits(locked(&self.0.now).room().played.load(Ordering::Relaxed))
    }

    fn loud(&self, guest: Guest) -> f32 {
        let now = locked(&self.0.now);
        let told = Guest::ALL.iter().position(|one| *one == guest);
        match told {
            Some(at) if now.is_playing() => {
                f32::from_bits(now.room().loud[at].load(Ordering::Relaxed))
            }
            _ => 0.0,
        }
    }

    fn suspend(&self) {
        self.0.close();
    }

    fn wake(&self) {
        let mut now = locked(&self.0.now);
        now.is_wanted = true;
        now.room().crowd().volume(now.volume, BACK_WITHIN);
        drop(now);
        self.0.open();
    }
}

fn load_all_guests(crowd: &Mutex<Crowd>, rate: u32, language: &str, stop: &AtomicBool) {
    for guest in Guest::ALL {
        if stop.load(Ordering::Relaxed) {
            return;
        }
        let mut sound = decode_loop(guest, language);
        if sound.is_empty() {
            continue;
        }
        if rate != LOOP_RATE {
            sound = crowd::resample_loop(&sound, LOOP_RATE, rate);
        }
        if stop.load(Ordering::Relaxed) {
            return;
        }
        locked(crowd).lend(guest, sound, rate);
    }
}

/// Whether an error means that the loudspeaker is gone: see `player.rs`.
fn is_final(error: cpal::ErrorKind) -> bool {
    use cpal::ErrorKind::{
        DeviceNotAvailable, HostUnavailable, PermissionDenied, StreamInvalidated,
    };
    matches!(
        error,
        DeviceNotAvailable | HostUnavailable | PermissionDenied | StreamInvalidated
    )
}

fn default_speakers(last: Option<(u32, Arc<Room>)>) -> Result<Open, String> {
    let device = super::microphone::system()
        .and_then(|host| host.default_output_device())
        .ok_or("no speakers")?;
    let config = device
        .default_output_config()
        .map_err(|error| error.to_string())?;
    let rate = config.sample_rate();
    let format = config.sample_format();
    let config: cpal::StreamConfig = config.into();
    let room = match last {
        Some((its_rate, room)) if its_rate == rate => room,
        _ => Room::new(rate),
    };
    let failed = Arc::new(AtomicBool::new(false));
    let stream = match format {
        SampleFormat::F32 => output::<f32>(&device, config, &room, &failed),
        SampleFormat::F64 => output::<f64>(&device, config, &room, &failed),
        SampleFormat::I8 => output::<i8>(&device, config, &room, &failed),
        SampleFormat::I16 => output::<i16>(&device, config, &room, &failed),
        SampleFormat::I24 => output::<I24>(&device, config, &room, &failed),
        SampleFormat::I32 => output::<i32>(&device, config, &room, &failed),
        SampleFormat::I64 => output::<i64>(&device, config, &room, &failed),
        SampleFormat::U8 => output::<u8>(&device, config, &room, &failed),
        SampleFormat::U16 => output::<u16>(&device, config, &room, &failed),
        SampleFormat::U24 => output::<U24>(&device, config, &room, &failed),
        SampleFormat::U32 => output::<u32>(&device, config, &room, &failed),
        SampleFormat::U64 => output::<u64>(&device, config, &room, &failed),
        _ => return Err(format!("unsupported sound format: {format}")),
    }
    .map_err(|error| error.to_string())?;
    stream.play().map_err(|error| error.to_string())?;
    Ok(Open {
        rate,
        room,
        _stream: Box::new(stream),
        failed,
    })
}

fn output<T: SizedSample + FromSample<f32>>(
    device: &cpal::Device,
    config: cpal::StreamConfig,
    room: &Arc<Room>,
    failed: &Arc<AtomicBool>,
) -> Result<cpal::Stream, cpal::Error> {
    let channels = usize::from(config.channels.max(1));
    let (room, failed) = (Arc::clone(room), Arc::clone(failed));
    device.build_output_stream(
        config,
        move |block: &mut [T], _| room.fill(block, channels),
        move |error| {
            if is_final(error.kind()) {
                eprintln!("game speaker error: {error}");
                failed.store(true, Ordering::Relaxed);
            }
        },
        None,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rms_db(samples: &[f32]) -> f64 {
        let power = samples
            .iter()
            .map(|&s| {
                let x = f64::from(s);
                x * x
            })
            .sum::<f64>()
            / samples.len().max(1) as f64;
        ramble_game::loud::decibels(power)
    }

    /// Every embedded game loop decodes at 24 kHz, drops 156 pre-skip samples,
    /// has the exact expected length (45 s, or 24 s for the goose), is audible,
    /// and uses Russian neighbours only in Russian.
    #[test]
    fn every_embedded_game_loop_decodes_to_exact_length_and_loudness() {
        for guest in Guest::ALL {
            let expected = expected_loop_samples(guest);
            let en = decode_loop(guest, "en");
            assert_eq!(en.len(), expected, "{guest:?} en length");
            let db = rms_db(&en);
            assert!(
                (-22.0..-12.0).contains(&db),
                "{guest:?} en loudness was {db:.2} dB"
            );
            assert!(
                en.iter().all(|s| s.is_finite()),
                "{guest:?} en had non-finite sample"
            );
        }

        let talk_en = decode_loop(Guest::Neighbours, "en");
        let talk_ru = decode_loop(Guest::Neighbours, "ru");
        let talk_de = decode_loop(Guest::Neighbours, "de");
        assert_eq!(talk_ru.len(), LOOP_SAMPLES);
        assert_ne!(talk_en, talk_ru, "Russian neighbours use talk-ru");
        assert_eq!(talk_en, talk_de, "non-Russian falls back to talk-en");
        let ru_db = rms_db(&talk_ru);
        assert!(
            (-22.0..-12.0).contains(&ru_db),
            "neighbours ru loudness was {ru_db:.2} dB"
        );
    }

    /// The audio callback never waits: while somebody has the `Crowd` (for
    /// example in `lend`), it hands out silence at once.
    #[test]
    fn callback_writes_silence_without_waiting_when_crowd_is_locked() {
        let room = Room::new(LOOP_RATE);
        {
            let mut crowd = room.crowd();
            crowd.lend(Guest::Radio, vec![0.5_f32; 4_800], LOOP_RATE);
            crowd.volume(1.0, 0.0);
            crowd.guests(&[(Guest::Radio, 1.0)], 0.0);
            let mut block = [9.0_f32; 128];
            room.fill(&mut block, 2);
            assert!(block.iter().all(|&s| s == 0.0));
        }

        // Once it is free, both channels get what the guests say, also in a
        // block that ends in the middle of a frame.
        let mut block = [9.0_f32; 2_049];
        room.fill(&mut block, 2);
        assert!(block.iter().all(|s| (s - 0.5).abs() < 1e-4));
        // And it says how loud that was, for whoever does not want to lock it.
        let played = f64::from_bits(room.played.load(Ordering::Relaxed));
        assert!((played - room.crowd().played()).abs() < 1e-9);
        assert!(played > -9.0, "{played}");
        assert!(f32::from_bits(room.loud[0].load(Ordering::Relaxed)) > 0.5);
        assert_eq!(f32::from_bits(room.loud[4].load(Ordering::Relaxed)), 0.0);
    }

    /// The game compares the voice with what was handed out in the last 50 ms,
    /// so every silence among it counts, also after the [`Crowd`] is back.
    #[test]
    fn silence_without_the_crowd_counts_in_the_last_50_ms() {
        let room = Room::new(LOOP_RATE);
        {
            let mut crowd = room.crowd();
            let rising = (0..4_800).map(|at| at as f32 / 9_600.0).collect();
            crowd.lend(Guest::Radio, rising, LOOP_RATE);
            crowd.volume(1.0, 0.0);
            crowd.guests(&[(Guest::Radio, 1.0)], 0.0);
        }
        let mut handed_out = vec![0.0_f32; 1_200];
        let mut hand_out = |ms: usize| {
            let mut block = vec![9.0_f32; ms * 24 * 2];
            room.fill(&mut block, 2);
            handed_out.extend(block.iter().step_by(2));
            let played = f64::from_bits(room.played.load(Ordering::Relaxed));
            let wanted = rms_db(&handed_out[handed_out.len() - 1_200..]);
            assert!((played - wanted).abs() < 1e-6, "{played} {wanted}");
            (played, f32::from_bits(room.loud[0].load(Ordering::Relaxed)))
        };
        for _ in 0..7 {
            assert!(hand_out(10).1 > 0.0);
        }
        for blocks in [vec![10; 4], vec![10; 6], vec![100]] {
            let crowd = room.crowd();
            for ms in &blocks {
                assert_eq!(hand_out(*ms).1, 0.0, "nobody is heard now");
            }
            let is_all_silent = blocks.iter().sum::<usize>() >= 50;
            assert_eq!(hand_out(0).0 == SILENCE_DB, is_all_silent);
            drop(crowd);
            assert!(hand_out(10).1 > 0.0);
            hand_out(50);
        }
    }

    /// Background loading stops cleanly before finishing when cancelled.
    #[test]
    fn loader_respects_early_stop() {
        let crowd = Mutex::new(Crowd::new(LOOP_RATE));
        load_all_guests(&crowd, LOOP_RATE, "en", &AtomicBool::new(true));
        let mut crowd = crowd.lock().unwrap();
        crowd.volume(1.0, 0.0);
        crowd.guests(&[(Guest::Radio, 1.0)], 0.0);
        let mut out = [0.0_f32; 256];
        crowd.fill(&mut out);
        assert!(out.iter().all(|&s| s == 0.0));
    }

    /// One loudspeaker after another, as the computer has them. Each allows
    /// one stream, and is busy until that is closed.
    #[derive(Default)]
    struct MadeUp {
        /// The rate of the one that is there now. 0: none.
        rate: AtomicU32,
        opened: Mutex<Vec<Opened>>,
    }

    /// Its room, whether it failed, and whether it is closed.
    type Opened = (Arc<Room>, Arc<AtomicBool>, Arc<AtomicBool>);

    /// Says when it is closed.
    struct Stream(Arc<AtomicBool>);

    impl Drop for Stream {
        fn drop(&mut self) {
            self.0.store(true, Ordering::SeqCst);
        }
    }

    const QUICK: Duration = Duration::from_millis(20);

    impl MadeUp {
        fn noise(self: &Arc<Self>) -> Noise {
            let there = Arc::clone(self);
            let opener: Opener = Box::new(move |last| {
                let rate = there.rate.load(Ordering::SeqCst);
                if rate == 0 {
                    return Err("no speakers".into());
                }
                let is_closed = |one: &Opened| one.2.load(Ordering::SeqCst);
                if !there.opened.lock().unwrap().iter().all(is_closed) {
                    return Err("busy".into());
                }
                let room = match last {
                    Some((its_rate, room)) if its_rate == rate => room,
                    _ => Room::new(rate),
                };
                let (failed, closed) = (Arc::<AtomicBool>::default(), Arc::default());
                there.opened.lock().unwrap().push((
                    Arc::clone(&room),
                    Arc::clone(&failed),
                    Arc::clone(&closed),
                ));
                Ok(Open {
                    rate,
                    room,
                    _stream: Box::new(Stream(closed)),
                    failed,
                })
            });
            Noise::with("en", opener, QUICK)
        }

        fn count(&self) -> usize {
            self.opened.lock().unwrap().len()
        }

        fn last(&self) -> Opened {
            self.opened.lock().unwrap().last().unwrap().clone()
        }

        /// The last one takes sound until `is_done`, as a real one would.
        fn plays_until(&self, what: &str, is_done: impl Fn() -> bool) {
            let began = std::time::Instant::now();
            while !is_done() {
                assert!(began.elapsed() < Duration::from_secs(60), "{what}");
                let room = self
                    .opened
                    .lock()
                    .unwrap()
                    .last()
                    .map(|(room, ..)| Arc::clone(room));
                if let Some(room) = room {
                    room.fill(&mut [0.0_f32; 480], 1);
                }
                std::thread::sleep(Duration::from_millis(1));
            }
        }
    }

    /// Headphones are pulled out, as the page asks for: the game goes on by
    /// itself from the loudspeaker that is there then, with the same guests.
    #[test]
    fn another_loudspeaker_goes_on_with_the_same_guests() {
        let there = Arc::new(MadeUp::default());
        there.rate.store(24_000, Ordering::SeqCst);
        let noise = there.noise();
        noise.volume(0.8, 0.0);
        noise.guests(&[(Guest::Radio, 1.0)], 0.0);
        there.plays_until("the radio plays", || noise.played() > -40.0);
        assert!(noise.loud(Guest::Radio) > 0.0);

        // Gone, and there is no other: so loud it should be, and nobody is heard.
        there.rate.store(0, Ordering::SeqCst);
        std::thread::sleep(QUICK * 6);
        let before = there.count();
        let (first, failed, closed) = there.last();
        failed.store(true, Ordering::SeqCst);
        std::thread::sleep(QUICK * 6);
        assert!(noise.played() > -40.0);
        assert_eq!(noise.loud(Guest::Radio), 0.0);
        assert_eq!(there.count(), before);

        // There is one again, and it wants another rate.
        there.rate.store(16_000, Ordering::SeqCst);
        there.plays_until("the other one opens", || there.count() > before);
        let second = there.last().0;
        assert!(!Arc::ptr_eq(&first, &second));
        there.plays_until("the radio is back", || {
            noise.loud(Guest::Radio) > 0.0 && second.crowd().played() > -40.0
        });
        assert!(closed.load(Ordering::SeqCst), "the first one is closed");
        assert_eq!(noise.loud(Guest::Goose), 0.0);
    }

    /// A sound server may say nothing when a loudspeaker is gone.
    #[test]
    fn one_that_takes_nothing_is_opened_anew() {
        let there = Arc::new(MadeUp::default());
        there.rate.store(24_000, Ordering::SeqCst);
        let _noise = there.noise();
        let began = std::time::Instant::now();
        while there.count() < 2 {
            assert!(began.elapsed() < Duration::from_secs(30));
            std::thread::sleep(QUICK);
        }
        let opened = there.opened.lock().unwrap();
        assert!(Arc::ptr_eq(&opened[0].0, &opened[1].0), "the loops stay");
    }

    #[test]
    fn a_closed_loudspeaker_stays_closed_until_it_is_woken() {
        let there = Arc::new(MadeUp::default());
        there.rate.store(24_000, Ordering::SeqCst);
        let noise = there.noise();
        noise.volume(1.0, 0.0);
        noise.guests(&[(Guest::Radio, 1.0)], 0.0);
        noise.suspend();
        std::thread::sleep(QUICK * 6);
        let is_closed = || there.last().2.load(Ordering::SeqCst);
        assert!(is_closed());
        assert_eq!(noise.played(), SILENCE_DB);
        let before = there.count();
        std::thread::sleep(QUICK * 10);
        assert_eq!(there.count(), before);
        noise.wake();
        assert!(there.count() > before);
        assert!(!is_closed());
        there.plays_until("the radio is back", || noise.played() > -40.0);
        drop(noise);
        std::thread::sleep(QUICK * 6);
        assert!(is_closed(), "leaving closes it");
        let before = there.count();
        std::thread::sleep(QUICK * 10);
        assert_eq!(there.count(), before);
    }

    /// A loudspeaker asks for sound as soon as it opens. Who left meanwhile
    /// hears nobody any more, though it has the same room.
    #[test]
    fn one_that_opens_after_leaving_gets_silence() {
        let (opening, opens) = std::sync::mpsc::channel();
        let (leave, left) = std::sync::mpsc::channel::<()>();
        let left = Mutex::new(left);
        let opener: Opener = Box::new(move |last| {
            let mut block = [0.0_f32; 240];
            let room = last.map_or_else(|| Room::new(LOOP_RATE), |(_, room)| room);
            if room.blocks.load(Ordering::Relaxed) > 0 {
                opening.send(None).unwrap();
                left.lock().unwrap().recv().unwrap();
                room.fill(&mut block, 1);
                opening.send(Some(block)).unwrap();
            }
            Ok(Open {
                rate: LOOP_RATE,
                room,
                _stream: Box::new(()),
                failed: Arc::default(),
            })
        });
        let noise = Noise::with("en", opener, Duration::from_millis(1));
        noise.volume(1.0, 0.0);
        noise.guests(&[(Guest::Radio, 1.0)], 0.0);
        let room = Arc::clone(locked(&noise.0.now).room());
        // The second one opens because this one takes no more than a block.
        let mut block = [0.0_f32; 240];
        while block == [0.0; 240] {
            room.fill(&mut block, 1);
        }
        let wait = Duration::from_secs(30);
        assert_eq!(opens.recv_timeout(wait), Ok(None));
        drop(noise);
        leave.send(()).unwrap();
        assert_eq!(opens.recv_timeout(wait), Ok(Some([0.0; 240])));
        let played = f64::from_bits(room.played.load(Ordering::Relaxed));
        assert_eq!(played, SILENCE_DB);
    }
}
