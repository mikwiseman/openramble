//! Plays a recording, or a dictation, through this computer's speakers.
//!
//! Here and not in the page: the web view on Linux needs a media framework that
//! many computers do not have, and the page's own policy allows no sound. The
//! file is read as it plays, so a recording of hours starts as fast as one of a
//! minute and takes no more memory.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample, I24, U24};
use std::collections::VecDeque;
use std::fs::File;
use std::io::{self, BufReader, Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU8, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex, MutexGuard};
use std::time::Duration;

/// How often the page hears where the sound is.
const TICK: Duration = Duration::from_millis(50);

/// How long the speakers may take nothing before they count as gone.
const PATIENCE: Duration = Duration::from_secs(3);

/// Where the sound is, as the page draws it.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Playing {
    pub id: String,
    /// Seconds from the beginning.
    pub at: f64,
    /// From 0 for silence to 1 for a loud voice. Only drawn.
    pub level: f32,
    /// Whether it goes on.
    pub playing: bool,
    /// It came to its end by itself.
    pub ended: bool,
}

/// What the thread that plays is told.
const GO_ON: u8 = 0;
/// The person paused: say where, once more.
const PAUSE: u8 = 1;
/// Something else plays now, or the recording is going: say nothing more.
const LEAVE: u8 = 2;

/// One recording at a time.
#[derive(Default)]
pub struct Player(Mutex<Option<(String, Arc<AtomicU8>)>>);

impl Player {
    /// Play `sound` instead of whatever plays now. `tell` hears where it is
    /// until it ends or is stopped.
    pub fn play(
        &self,
        id: &str,
        sound: Sound,
        tell: impl Fn(Playing) + Send + 'static,
    ) -> Result<(), String> {
        let mut now = self.now();
        if let Some((_, order)) = now.take() {
            order.store(LEAVE, Ordering::SeqCst);
        }
        let order = Arc::new(AtomicU8::new(GO_ON));
        let (opened, open) = mpsc::channel();
        let (of, ordered) = (id.to_owned(), Arc::clone(&order));
        // The speakers are opened and closed on the thread that feeds them.
        std::thread::spawn(move || run(of, sound, &ordered, &opened, tell));
        open.recv()
            .map_err(|_| "the speakers did not open".to_string())??;
        *now = Some((id.to_owned(), order));
        Ok(())
    }

    /// Stop. The page has heard where, and says so when it plays on.
    pub fn pause(&self) {
        if let Some((_, order)) = self.now().take() {
            order.store(PAUSE, Ordering::SeqCst);
        }
    }

    /// Stop if it is this recording that plays: it is about to be deleted.
    pub fn let_go(&self, id: &str) {
        let mut now = self.now();
        if now.as_ref().is_some_and(|(playing, _)| playing == id) {
            if let Some((_, order)) = now.take() {
                order.store(LEAVE, Ordering::SeqCst);
                // Windows deletes no file that is open: one tick closes it.
                std::thread::sleep(TICK * 2);
            }
        }
    }

    fn now(&self) -> MutexGuard<'_, Option<(String, Arc<AtomicU8>)>> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// What the speakers take their sound from.
#[derive(Default)]
struct Shared {
    waiting: Mutex<VecDeque<f32>>,
    /// Samples that went out, at the speakers' rate.
    heard: AtomicUsize,
    /// The level of the last ones, as bits.
    level: AtomicU32,
    failed: AtomicBool,
}

impl Shared {
    /// Hand out one block. Silence where there is nothing yet.
    fn fill<T: SizedSample + FromSample<f32>>(&self, block: &mut [T], channels: usize) {
        let Ok(mut waiting) = self.waiting.lock() else {
            return;
        };
        let (mut taken, mut power) = (0, 0.0);
        for frame in block.chunks_mut(channels) {
            let sample = waiting.pop_front();
            taken += usize::from(sample.is_some());
            let sample = sample.unwrap_or(0.0);
            power += sample * sample;
            frame.fill(T::from_sample(sample));
        }
        let level = (power / (taken.max(1) as f32)).sqrt() * 5.0;
        self.level
            .store(level.min(1.0).to_bits(), Ordering::Relaxed);
        self.heard.fetch_add(taken, Ordering::Relaxed);
    }
}

/// Whether an error means that the speakers are gone. Most pass by themselves:
/// PulseAudio complains about a stream that is still opening, and a busy
/// computer misses a moment now and then.
fn is_final(error: cpal::ErrorKind) -> bool {
    use cpal::ErrorKind::{
        DeviceNotAvailable, HostUnavailable, PermissionDenied, StreamInvalidated,
    };
    matches!(
        error,
        DeviceNotAvailable | HostUnavailable | PermissionDenied | StreamInvalidated
    )
}

/// Sees when the speakers take nothing any more, whatever they say about it.
#[derive(Default)]
struct Watch {
    heard: usize,
    idle: Duration,
}

impl Watch {
    /// One tick later. `false` when the sound has stood still for too long.
    fn goes_on(&mut self, heard: usize, is_waiting: bool) -> bool {
        self.idle = if is_waiting && heard == self.heard {
            self.idle + TICK
        } else {
            Duration::ZERO
        };
        self.heard = heard;
        self.idle < PATIENCE
    }
}

fn run(
    id: String,
    mut sound: Sound,
    order: &AtomicU8,
    opened: &mpsc::Sender<Result<(), String>>,
    tell: impl Fn(Playing),
) {
    let shared = Arc::new(Shared::default());
    let (stream, rate) = match speakers(&shared) {
        Ok(open) => open,
        Err(error) => {
            let _ = opened.send(Err(error));
            return;
        }
    };
    let _ = opened.send(Ok(()));

    let from = sound.at();
    let mut stretch = Stretch::new(sound.rate, rate);
    let mut ended = false;
    let mut watch = Watch::default();
    let say = |playing, ended| {
        let heard = shared.heard.load(Ordering::Relaxed) as f64 / f64::from(rate);
        tell(Playing {
            id: id.clone(),
            at: from + heard,
            level: f32::from_bits(shared.level.load(Ordering::Relaxed)),
            playing,
            ended,
        });
    };
    while order.load(Ordering::SeqCst) == GO_ON && !shared.failed.load(Ordering::SeqCst) {
        let waiting = shared.waiting.lock().map_or(0, |waiting| waiting.len());
        if waiting < rate as usize / 2 {
            // Read outside the lock: the speakers must never wait for a disk.
            let Ok(more) = sound.read(sound.rate as usize / 4) else {
                break; // It stops where the file can no longer be read.
            };
            if more.is_empty() && waiting == 0 {
                ended = true;
                break;
            }
            let more = stretch.push(&more);
            if let Ok(mut waiting) = shared.waiting.lock() {
                waiting.extend(more);
            }
        }
        if !watch.goes_on(shared.heard.load(Ordering::Relaxed), waiting > 0) {
            break;
        }
        say(true, false);
        std::thread::sleep(TICK);
    }
    drop(stream);
    if order.load(Ordering::SeqCst) != LEAVE {
        say(false, ended);
    }
}

/// Open the speakers this computer uses now.
fn speakers(shared: &Arc<Shared>) -> Result<(cpal::Stream, u32), String> {
    let device = super::microphone::system()
        .and_then(|host| host.default_output_device())
        .ok_or("no speakers")?;
    let config = device
        .default_output_config()
        .map_err(|error| error.to_string())?;
    let rate = config.sample_rate();
    let format = config.sample_format();
    let config: cpal::StreamConfig = config.into();
    let stream = match format {
        SampleFormat::F32 => output::<f32>(&device, config, shared),
        SampleFormat::F64 => output::<f64>(&device, config, shared),
        SampleFormat::I8 => output::<i8>(&device, config, shared),
        SampleFormat::I16 => output::<i16>(&device, config, shared),
        SampleFormat::I24 => output::<I24>(&device, config, shared),
        SampleFormat::I32 => output::<i32>(&device, config, shared),
        SampleFormat::U8 => output::<u8>(&device, config, shared),
        SampleFormat::U16 => output::<u16>(&device, config, shared),
        SampleFormat::U24 => output::<U24>(&device, config, shared),
        SampleFormat::U32 => output::<u32>(&device, config, shared),
        _ => return Err(format!("unsupported sound format: {format}")),
    }
    .map_err(|error| error.to_string())?;
    stream.play().map_err(|error| error.to_string())?;
    Ok((stream, rate))
}

fn output<T: SizedSample + FromSample<f32>>(
    device: &cpal::Device,
    config: cpal::StreamConfig,
    shared: &Arc<Shared>,
) -> Result<cpal::Stream, cpal::Error> {
    let channels = usize::from(config.channels.max(1));
    let (from, broken) = (Arc::clone(shared), Arc::clone(shared));
    device.build_output_stream(
        config,
        move |block: &mut [T], _| from.fill(block, channels),
        move |error| {
            // Headphones that were pulled out: what is left does not start to
            // sound from somewhere else.
            if is_final(error.kind()) {
                eprintln!("speaker error: {error}");
                broken.failed.store(true, Ordering::SeqCst);
            }
        },
        None,
    )
}

/// What is played, read piece by piece as one voice.
pub struct Sound {
    source: Source,
    rate: u32,
    frame: u64,
    frames: u64,
}

enum Source {
    /// A recording on disk: 16-bit PCM, where one voice on the left and one on
    /// the right is how it was recorded and not how anyone wants to hear it.
    File {
        file: BufReader<File>,
        channels: usize,
    },
    /// A dictation that is only in memory, and is not written down to be heard.
    Held(Arc<Vec<f32>>),
}

const HEADER: u64 = 44;

impl Sound {
    pub fn open(path: &Path) -> io::Result<Self> {
        let file = File::open(path)?;
        let length = file.metadata()?.len();
        let mut file = BufReader::new(file);
        let mut head = [0_u8; HEADER as usize];
        file.read_exact(&mut head)?;
        let short = |at: usize| u16::from_le_bytes([head[at], head[at + 1]]);
        let rate = u32::from_le_bytes([head[24], head[25], head[26], head[27]]);
        let channels = usize::from(short(22));
        let is_ours = &head[0..4] == b"RIFF" && &head[36..40] == b"data" && short(34) == 16;
        if !is_ours || channels == 0 || rate == 0 {
            return Err(io::Error::other("not a recording of ours"));
        }
        Ok(Sound {
            source: Source::File { file, channels },
            rate,
            frame: 0,
            frames: length.saturating_sub(HEADER) / (channels as u64 * 2),
        })
    }

    pub fn held(samples: Arc<Vec<f32>>, rate: u32) -> Self {
        Sound {
            frames: samples.len() as u64,
            source: Source::Held(samples),
            rate: rate.max(1),
            frame: 0,
        }
    }

    /// The same sound from a moment on, in seconds. NaN and anything before the
    /// beginning are the beginning.
    pub fn from(mut self, seconds: f64) -> io::Result<Self> {
        self.frame = ((seconds.max(0.0) * f64::from(self.rate)) as u64).min(self.frames);
        if let Source::File { file, channels } = &mut self.source {
            file.seek(SeekFrom::Start(HEADER + self.frame * *channels as u64 * 2))?;
        }
        Ok(self)
    }

    /// How long it is.
    pub fn seconds(&self) -> f64 {
        self.frames as f64 / f64::from(self.rate)
    }

    /// Where the next piece begins, in seconds.
    fn at(&self) -> f64 {
        self.frame as f64 / f64::from(self.rate)
    }

    /// The next `frames`, or fewer at the end.
    fn read(&mut self, frames: usize) -> io::Result<Vec<f32>> {
        let frames = (frames as u64).min(self.frames - self.frame);
        let begin = self.frame as usize;
        let (file, channels) = match &mut self.source {
            Source::File { file, channels } => (file, *channels),
            Source::Held(samples) => {
                self.frame += frames;
                return Ok(samples[begin..self.frame as usize].to_vec());
            }
        };
        let mut bytes = vec![0_u8; frames as usize * channels * 2];
        file.read_exact(&mut bytes)?;
        self.frame += frames;
        Ok(bytes
            .chunks_exact(channels * 2)
            .map(|frame| {
                let voices = frame.chunks_exact(2);
                let sum: f32 = voices
                    .map(|one| f32::from(i16::from_le_bytes([one[0], one[1]])) / 32_768.0)
                    .sum();
                sum.clamp(-1.0, 1.0)
            })
            .collect())
    }
}

/// Brings the sound to the speakers' rate, a piece at a time and without a
/// seam, along a curve through the four samples around each moment.
struct Stretch {
    /// Samples of the recording for one of the speakers'.
    step: f64,
    /// Where the next one falls in `held`, which starts one sample early.
    at: f64,
    held: Vec<f32>,
}

impl Stretch {
    fn new(from: u32, to: u32) -> Self {
        Stretch {
            step: f64::from(from) / f64::from(to.max(1)),
            at: 1.0,
            held: vec![0.0],
        }
    }

    fn push(&mut self, more: &[f32]) -> Vec<f32> {
        self.held.extend_from_slice(more);
        let mut out = Vec::with_capacity((more.len() as f64 / self.step) as usize + 1);
        while self.at as usize + 2 < self.held.len() {
            let here = self.at as usize;
            let t = (self.at - here as f64) as f32;
            let [a, b, c, d] =
                [-1_i32, 0, 1, 2].map(|by| self.held[here.saturating_add_signed(by as isize)]);
            let curve = b + 0.5
                * t
                * (c - a + t * (2.0 * a - 5.0 * b + 4.0 * c - d + t * (3.0 * (b - c) + d - a)));
            out.push(curve.clamp(-1.0, 1.0));
            self.at += self.step;
        }
        let past = (self.at as usize - 1).min(self.held.len());
        self.held.drain(..past);
        self.at -= past as f64;
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn recording(name: &str, frames: &[[i16; 2]]) -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "openramble-player-{name}-{}.wav",
            std::process::id()
        ));
        let data = (frames.len() * 4) as u32;
        let mut bytes = Vec::new();
        bytes.extend(b"RIFF");
        bytes.extend((36 + data).to_le_bytes());
        bytes.extend(b"WAVEfmt ");
        bytes.extend(16_u32.to_le_bytes());
        bytes.extend(1_u16.to_le_bytes());
        bytes.extend(2_u16.to_le_bytes());
        bytes.extend(1_000_u32.to_le_bytes());
        bytes.extend(4_000_u32.to_le_bytes());
        bytes.extend(4_u16.to_le_bytes());
        bytes.extend(16_u16.to_le_bytes());
        bytes.extend(b"data");
        bytes.extend(data.to_le_bytes());
        for frame in frames.iter().flatten() {
            bytes.extend(frame.to_le_bytes());
        }
        std::fs::write(&path, bytes).unwrap();
        path
    }

    /// Both people are heard on both sides, from the moment that was asked for.
    #[test]
    fn a_recording_is_read_as_one_voice_from_any_moment() {
        let frames: Vec<[i16; 2]> = (0..1_000).map(|at| [at, 8_192]).collect();
        let path = recording("read", &frames);
        let from = |at| Sound::open(&path).unwrap().from(at).unwrap();
        let mut sound = from(0.5);
        assert_eq!((sound.at(), sound.seconds()), (0.5, 1.0));
        let piece = sound.read(100).unwrap();
        assert_eq!(piece.len(), 100);
        assert_eq!(piece[0], (500.0 + 8_192.0) / 32_768.0);
        assert_eq!(sound.read(10_000).unwrap().len(), 400, "the rest of it");
        assert!(sound.read(100).unwrap().is_empty(), "and then nothing");
        for (asked, at) in [(-3.0, 0.0), (f64::NAN, 0.0), (99.0, 1.0)] {
            assert_eq!(from(asked).at(), at);
        }
        std::fs::write(
            &path,
            b"not a recording, whatever its name says, not at all",
        )
        .unwrap();
        assert!(Sound::open(&path).is_err());
        let _ = std::fs::remove_file(path);
    }

    /// A dictation in History is a file that `write_wav` made, and one that is
    /// kept nowhere is played from memory. Both sound the same.
    #[test]
    fn a_dictation_is_read_from_its_file_or_from_memory() {
        let samples: Vec<f32> = (0..1_600)
            .map(|at| (at as f32 * 0.05).sin() / 2.0)
            .collect();
        let path = recording("dictation", &[]);
        ramble_audio::write_wav(&path, &samples, 16_000).unwrap();
        let held = Sound::held(Arc::new(samples), 16_000);
        for sound in [Sound::open(&path).unwrap(), held] {
            assert_eq!(sound.seconds(), 0.1);
            let mut sound = sound.from(0.05).unwrap();
            let first = sound.read(400).unwrap();
            assert!((first[0] - (800.0_f32 * 0.05).sin() / 2.0).abs() < 1e-3);
            assert_eq!(sound.read(9_000).unwrap().len(), 400);
            assert!(sound.read(1).unwrap().is_empty());
        }
        let _ = std::fs::remove_file(path);
    }

    /// Pieces come out as the whole would: a click between two of them would
    /// be heard four times a second.
    #[test]
    fn a_stretched_sound_has_no_seams() {
        let wave: Vec<f32> = (0..4_000)
            .map(|at| (at as f32 * 0.05).sin() * 0.5)
            .collect();
        let whole = Stretch::new(16_000, 44_100).push(&wave);
        let mut stretch = Stretch::new(16_000, 44_100);
        let pieces: Vec<f32> = wave
            .chunks(777)
            .flat_map(|piece| stretch.push(piece))
            .collect();
        assert!(whole.len().abs_diff(4_000 * 441 / 160) < 8);
        assert_eq!(whole.len(), pieces.len());
        for (at, (one, other)) in whole.iter().zip(&pieces).enumerate() {
            assert!((one - other).abs() < 1e-4, "{at}: {one} {other}");
            let true_one = (at as f32 * 160.0 / 441.0 * 0.05).sin() * 0.5;
            assert!((one - true_one).abs() < 2e-3, "{at}: {one} {true_one}");
        }
        assert_eq!(
            Stretch::new(8, 8).push(&[0.1, 0.2, 0.3, 0.4])[..2],
            [0.1, 0.2]
        );
    }

    /// Recordings did not play at all where PulseAudio needs a moment to open.
    #[test]
    fn only_speakers_that_are_gone_stop_the_sound() {
        use cpal::ErrorKind;
        assert!(is_final(ErrorKind::DeviceNotAvailable));
        assert!(is_final(ErrorKind::StreamInvalidated));
        for passing in [
            ErrorKind::BackendError,
            ErrorKind::Xrun,
            ErrorKind::DeviceChanged,
            ErrorKind::RealtimeDenied,
        ] {
            assert!(!is_final(passing), "{passing:?}");
        }
    }

    #[test]
    fn speakers_that_take_nothing_for_three_seconds_are_gone_too() {
        let ticks = |watch: &mut Watch, heard, is_waiting| {
            (0..100)
                .take_while(|_| watch.goes_on(heard, is_waiting))
                .count()
        };
        assert_eq!(ticks(&mut Watch::default(), 0, true), 59);
        assert_eq!(ticks(&mut Watch::default(), 0, false), 100, "a slow disk");
        let mut watch = Watch::default();
        assert!((1..200).all(|heard| watch.goes_on(heard, true)), "it plays");
    }

    /// What goes out is counted by what was heard, so silence while the disk
    /// is slow does not move the time.
    #[test]
    fn the_time_moves_with_the_sound() {
        let shared = Shared::default();
        shared.waiting.lock().unwrap().extend([0.5, -0.5, 0.5]);
        let mut block = [9.0_f32; 8];
        shared.fill(&mut block, 2);
        assert_eq!(block, [0.5, 0.5, -0.5, -0.5, 0.5, 0.5, 0.0, 0.0]);
        assert_eq!(shared.heard.load(Ordering::Relaxed), 3);
        assert_eq!(f32::from_bits(shared.level.load(Ordering::Relaxed)), 1.0);
    }
}
