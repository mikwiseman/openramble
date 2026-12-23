//! Crash-safe stereo WAV and waveform peaks writer for meeting recordings.
//!
//! Matches `Packages/DictationCore/Sources/DictationAudio/MeetingWriter.swift`,
//! `WAVWriter.swift`, and `PeakFile.swift` byte-for-byte:
//! - `audio.wav`: 44-byte RIFF/WAVE header + 16 kHz 2-channel interleaved
//!   signed 16-bit PCM (`L = microphone`, `R = system`). Frames are written
//!   straight to disk as they arrive so a `SIGKILL` mid-meeting loses nothing;
//!   `repair_wav_header` patches the RIFF and `data` chunk sizes from the
//!   actual file length on disk.
//! - `peaks.bin`: 16-byte `"ORPK"` v1 header (`magic: "ORPK"`, `version: u16`,
//!   `channels: u16`, `framesPerBucket: u32`, `bucketCount: u32`) followed by
//!   interleaved 1-byte peaks per 100 ms (`1600` frames at 16 kHz).

use super::format::{MeetingChannel, MEETING_SAMPLE_RATE};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

pub const AUDIO_FILE_NAME: &str = "audio.wav";
pub const PEAKS_FILE_NAME: &str = "peaks.bin";
pub const WAV_HEADER_BYTES: usize = 44;
pub const WAV_CHANNELS: u16 = 2;
pub const WAV_BITS_PER_SAMPLE: u16 = 16;
pub const WAV_BYTES_PER_FRAME: usize = (WAV_CHANNELS as usize) * (WAV_BITS_PER_SAMPLE as usize) / 8;

pub const PEAKS_MAGIC: &[u8; 4] = b"ORPK";
pub const PEAKS_VERSION: u16 = 1;
pub const PEAKS_HEADER_BYTES: usize = 16;
/// 100 ms at 16 kHz, matching `PeakFile.defaultFramesPerBucket`.
pub const DEFAULT_FRAMES_PER_BUCKET: usize = 1_600;

#[derive(Debug, PartialEq)]
pub struct PeakContents {
    pub frames_per_bucket: usize,
    pub channels: Vec<Vec<f32>>,
}

#[derive(Debug)]
pub enum WriterError {
    MismatchedChannels { microphone: usize, system: usize },
    Io(io::Error),
    Malformed(String),
    NotOpen,
}

impl std::fmt::Display for WriterError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            WriterError::MismatchedChannels { microphone, system } => write!(
                f,
                "mismatched channel lengths (microphone={microphone}, system={system})"
            ),
            WriterError::Io(err) => write!(f, "{err}"),
            WriterError::Malformed(detail) => write!(f, "malformed recording file: {detail}"),
            WriterError::NotOpen => write!(f, "meeting writer is not open"),
        }
    }
}

impl std::error::Error for WriterError {}

impl From<io::Error> for WriterError {
    fn from(err: io::Error) -> Self {
        WriterError::Io(err)
    }
}

/// Incremental crash-safe stereo WAV + 2-channel `peaks.bin` writer.
pub struct MeetingWriter {
    audio_path: PathBuf,
    peaks_path: PathBuf,
    sample_rate: u32,
    frames_per_bucket: usize,
    wav_file: Option<File>,
    peaks_file: Option<File>,
    frames_written: usize,
    buckets_written: u32,
    bucket_mic: f32,
    bucket_sys: f32,
    bucket_filled: usize,
    failed: bool,
}

impl MeetingWriter {
    pub fn new(directory: &Path) -> Self {
        Self::with_sample_rate(directory, MEETING_SAMPLE_RATE, DEFAULT_FRAMES_PER_BUCKET)
    }

    pub fn with_sample_rate(directory: &Path, sample_rate: u32, frames_per_bucket: usize) -> Self {
        Self {
            audio_path: directory.join(AUDIO_FILE_NAME),
            peaks_path: directory.join(PEAKS_FILE_NAME),
            sample_rate,
            frames_per_bucket: frames_per_bucket.max(1),
            wav_file: None,
            peaks_file: None,
            frames_written: 0,
            buckets_written: 0,
            bucket_mic: 0.0,
            bucket_sys: 0.0,
            bucket_filled: 0,
            failed: false,
        }
    }

    pub fn audio_path(&self) -> &Path {
        &self.audio_path
    }

    pub fn peaks_path(&self) -> &Path {
        &self.peaks_path
    }

    pub fn frame_count(&self) -> usize {
        self.frames_written
    }

    pub fn duration_seconds(&self) -> f64 {
        self.frames_written as f64 / f64::from(self.sample_rate)
    }

    pub fn has_write_failure(&self) -> bool {
        self.failed
    }

    /// Create `audio.wav` and `peaks.bin` with placeholder zero-length headers.
    pub fn open(&mut self) -> Result<(), WriterError> {
        if self.wav_file.is_some() {
            return Err(WriterError::NotOpen);
        }
        if let Some(parent) = self.audio_path.parent() {
            fs::create_dir_all(parent)?;
        }

        let mut wav = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(true)
            .open(&self.audio_path)?;
        wav.write_all(&wav_header(self.sample_rate, 0))?;
        wav.flush()?;

        let mut peaks = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(true)
            .open(&self.peaks_path)?;
        peaks.write_all(&peaks_header(
            WAV_CHANNELS,
            self.frames_per_bucket as u32,
            0,
        ))?;
        peaks.flush()?;

        self.wav_file = Some(wav);
        self.peaks_file = Some(peaks);
        self.frames_written = 0;
        self.buckets_written = 0;
        self.bucket_mic = 0.0;
        self.bucket_sys = 0.0;
        self.bucket_filled = 0;
        self.failed = false;
        Ok(())
    }

    /// Append equal-length microphone (L) and system (R) slices directly to disk.
    pub fn append(&mut self, microphone: &[f32], system: &[f32]) -> Result<(), WriterError> {
        if microphone.len() != system.len() {
            return Err(WriterError::MismatchedChannels {
                microphone: microphone.len(),
                system: system.len(),
            });
        }
        if microphone.is_empty() {
            return Ok(());
        }
        if self.failed {
            return Err(WriterError::Io(io::Error::other("a previous write failed")));
        }
        let Some(wav) = self.wav_file.as_mut() else {
            return Err(WriterError::NotOpen);
        };

        let mut pcm = Vec::with_capacity(microphone.len() * WAV_BYTES_PER_FRAME);
        for (&mic, &sys) in microphone.iter().zip(system.iter()) {
            pcm.extend_from_slice(&float_to_i16_le(mic));
            pcm.extend_from_slice(&float_to_i16_le(sys));
        }

        if let Err(err) = wav.write_all(&pcm).and_then(|()| wav.flush()) {
            self.failed = true;
            return Err(WriterError::Io(err));
        }
        self.frames_written += microphone.len();

        if let Err(err) = self.accumulate_peaks(microphone, system) {
            self.failed = true;
            return Err(err);
        }
        Ok(())
    }

    fn accumulate_peaks(&mut self, microphone: &[f32], system: &[f32]) -> Result<(), WriterError> {
        let Some(peaks) = self.peaks_file.as_mut() else {
            return Err(WriterError::NotOpen);
        };
        let mut bytes = Vec::new();
        for (&mic, &sys) in microphone.iter().zip(system.iter()) {
            let m = sanitize_sample(mic).abs();
            let s = sanitize_sample(sys).abs();
            if m > self.bucket_mic {
                self.bucket_mic = m;
            }
            if s > self.bucket_sys {
                self.bucket_sys = s;
            }
            self.bucket_filled += 1;
            if self.bucket_filled == self.frames_per_bucket {
                bytes.push(peak_to_u8(self.bucket_mic));
                bytes.push(peak_to_u8(self.bucket_sys));
                self.buckets_written = self.buckets_written.saturating_add(1);
                self.bucket_mic = 0.0;
                self.bucket_sys = 0.0;
                self.bucket_filled = 0;
            }
        }
        if !bytes.is_empty() {
            peaks.write_all(&bytes)?;
            peaks.flush()?;
        }
        Ok(())
    }

    /// Seal both headers with final counts, sync to disk, and close.
    pub fn finish(&mut self) -> Result<usize, WriterError> {
        let wav = self.wav_file.take().ok_or(WriterError::NotOpen)?;
        let peaks = self.peaks_file.take().ok_or(WriterError::NotOpen)?;

        let result = (|| -> Result<usize, WriterError> {
            let mut peaks = peaks;
            if self.bucket_filled > 0 {
                peaks.write_all(&[peak_to_u8(self.bucket_mic), peak_to_u8(self.bucket_sys)])?;
                self.buckets_written = self.buckets_written.saturating_add(1);
                self.bucket_mic = 0.0;
                self.bucket_sys = 0.0;
                self.bucket_filled = 0;
            }
            peaks.seek(SeekFrom::Start(0))?;
            peaks.write_all(&peaks_header(
                WAV_CHANNELS,
                self.frames_per_bucket as u32,
                self.buckets_written,
            ))?;
            peaks.sync_all()?;

            let mut wav = wav;
            let data_bytes =
                (self.frames_written * WAV_BYTES_PER_FRAME).min(u32::MAX as usize - 36) as u32;
            wav.seek(SeekFrom::Start(0))?;
            wav.write_all(&wav_header(self.sample_rate, data_bytes))?;
            wav.sync_all()?;
            Ok(self.frames_written)
        })();

        if result.is_err() {
            self.failed = true;
        }
        result
    }

    /// Drop handles without sealing headers — leaves the exact on-disk shape
    /// a `SIGKILL` mid-recording leaves behind so crash recovery can be tested.
    pub fn abandon(&mut self) {
        if let Some(mut wav) = self.wav_file.take() {
            let _ = wav.flush();
        }
        if let Some(mut peaks) = self.peaks_file.take() {
            let _ = peaks.flush();
        }
    }

    /// Rewrite the WAV RIFF and `data` chunk sizes from the file's actual size
    /// on disk, matching `MeetingWriter.repairHeader(at:)` on macOS.
    ///
    /// Returns the repaired stereo frame count.
    pub fn repair_wav_header(path: &Path) -> Result<usize, WriterError> {
        let mut file = OpenOptions::new().read(true).write(true).open(path)?;
        let mut head = [0u8; WAV_HEADER_BYTES];
        let read = file.read(&mut head)?;
        if read < WAV_HEADER_BYTES
            || &head[0..4] != b"RIFF"
            || &head[8..12] != b"WAVE"
            || &head[36..40] != b"data"
        {
            return Err(WriterError::Malformed(
                "not a WAV written by OpenRamble".into(),
            ));
        }

        let total = file.seek(SeekFrom::End(0))? as usize;
        let aligned_data_bytes =
            (total.saturating_sub(WAV_HEADER_BYTES) / WAV_BYTES_PER_FRAME) * WAV_BYTES_PER_FRAME;
        let expected_len = (WAV_HEADER_BYTES + aligned_data_bytes) as u64;
        if total as u64 != expected_len {
            file.set_len(expected_len)?;
        }

        let data_bytes_u32 = aligned_data_bytes.min(u32::MAX as usize - 36) as u32;
        let riff_size_u32 = 36u32.saturating_add(data_bytes_u32);

        file.seek(SeekFrom::Start(4))?;
        file.write_all(&riff_size_u32.to_le_bytes())?;
        file.seek(SeekFrom::Start(40))?;
        file.write_all(&data_bytes_u32.to_le_bytes())?;
        file.sync_all()?;

        Ok(aligned_data_bytes / WAV_BYTES_PER_FRAME)
    }

    /// Patch `peaks.bin`'s header bucket count from its actual size on disk.
    pub fn repair_peaks_header(path: &Path) -> Result<usize, WriterError> {
        let mut file = OpenOptions::new().read(true).write(true).open(path)?;
        let mut head = [0u8; PEAKS_HEADER_BYTES];
        let read = file.read(&mut head)?;
        if read < PEAKS_HEADER_BYTES || &head[0..4] != PEAKS_MAGIC {
            return Err(WriterError::Malformed("not an ORPK peak file".into()));
        }
        let channels = u16::from_le_bytes([head[6], head[7]]) as usize;
        if channels == 0 {
            return Err(WriterError::Malformed("zero channels in peaks.bin".into()));
        }
        let total = file.seek(SeekFrom::End(0))? as usize;
        let buckets = total.saturating_sub(PEAKS_HEADER_BYTES) / channels;
        let aligned_len = (PEAKS_HEADER_BYTES + buckets * channels) as u64;
        if total as u64 != aligned_len {
            file.set_len(aligned_len)?;
        }
        file.seek(SeekFrom::Start(12))?;
        file.write_all(&(buckets.min(u32::MAX as usize) as u32).to_le_bytes())?;
        file.sync_all()?;
        Ok(buckets)
    }

    /// Frame count inferred from `audio.wav` file size.
    pub fn frame_count_at(path: &Path) -> usize {
        let size = fs::metadata(path).map(|m| m.len() as usize).unwrap_or(0);
        size.saturating_sub(WAV_HEADER_BYTES) / WAV_BYTES_PER_FRAME
    }
}

/// Read an interleaved stereo 16-bit PCM WAV into `(microphone, system, sample_rate)`.
///
/// Works on both sealed files and live unsealed files (reads up to the actual
/// file length when `data` size is zero).
pub fn read_stereo_wav(path: &Path) -> Result<(Vec<f32>, Vec<f32>, u32), WriterError> {
    let mut file = File::open(path)?;
    let mut head = [0u8; WAV_HEADER_BYTES];
    file.read_exact(&mut head)?;
    if &head[0..4] != b"RIFF" || &head[8..12] != b"WAVE" || &head[36..40] != b"data" {
        return Err(WriterError::Malformed("invalid WAV header".into()));
    }
    let channels = u16::from_le_bytes([head[22], head[23]]);
    let sample_rate = u32::from_le_bytes([head[24], head[25], head[26], head[27]]);
    let bits = u16::from_le_bytes([head[34], head[35]]);
    let header_data_bytes = u32::from_le_bytes([head[40], head[41], head[42], head[43]]) as usize;
    if channels != WAV_CHANNELS || bits != WAV_BITS_PER_SAMPLE {
        return Err(WriterError::Malformed(format!(
            "expected stereo 16-bit PCM WAV, got {channels} ch / {bits}-bit"
        )));
    }

    let there = (file.metadata()?.len() as usize).saturating_sub(WAV_HEADER_BYTES);
    let usable_bytes = match header_data_bytes {
        0 => there,
        bytes => bytes.min(there),
    };
    let frames = usable_bytes / WAV_BYTES_PER_FRAME;
    let mut microphone = Vec::with_capacity(frames);
    let mut system = Vec::with_capacity(frames);

    // A piece at a time: an hour is 230 MB in the file, and twice that here.
    let mut sound = file.take((frames * WAV_BYTES_PER_FRAME) as u64);
    let mut piece = vec![0_u8; WAV_BYTES_PER_FRAME << 16];
    loop {
        let read = super::sound::fill(&mut sound, &mut piece)?;
        for frame in piece[..read].chunks_exact(WAV_BYTES_PER_FRAME) {
            let of = |at: usize| f32::from(i16::from_le_bytes([frame[at], frame[at + 1]]));
            microphone.push(of(0) / 32_768.0);
            system.push(of(2) / 32_768.0);
        }
        if read < piece.len() {
            break;
        }
    }
    Ok((microphone, system, sample_rate))
}

/// Read one channel slice from an interleaved stereo 16-bit PCM WAV.
pub fn read_channel_window(
    path: &Path,
    channel: MeetingChannel,
    start_frame: usize,
    frame_count: usize,
) -> Result<Vec<f32>, WriterError> {
    if frame_count == 0 {
        return Ok(Vec::new());
    }
    let mut file = File::open(path)?;
    let offset = (WAV_HEADER_BYTES + start_frame * WAV_BYTES_PER_FRAME) as u64;
    file.seek(SeekFrom::Start(offset))?;
    let mut raw = vec![0u8; frame_count * WAV_BYTES_PER_FRAME];
    file.read_exact(&mut raw)?;

    let ch_offset = channel.channel_index() * 2;
    let mut out = Vec::with_capacity(frame_count);
    for frame in 0..frame_count {
        let pos = frame * WAV_BYTES_PER_FRAME + ch_offset;
        let sample = i16::from_le_bytes([raw[pos], raw[pos + 1]]);
        out.push(f32::from(sample) / 32_768.0);
    }
    Ok(out)
}

/// Read an `ORPK` waveform peak file back into per-channel `[0, 1]` peak arrays.
pub fn read_peaks(path: &Path) -> Result<PeakContents, WriterError> {
    let data = fs::read(path)?;
    if data.len() < PEAKS_HEADER_BYTES || &data[0..4] != PEAKS_MAGIC {
        return Err(WriterError::Malformed("not an ORPK peak file".into()));
    }
    let channels = u16::from_le_bytes([data[6], data[7]]) as usize;
    let frames_per_bucket = u32::from_le_bytes([data[8], data[9], data[10], data[11]]) as usize;
    if channels == 0 || frames_per_bucket == 0 {
        return Err(WriterError::Malformed(
            "empty channel or bucket size".into(),
        ));
    }
    let available = (data.len() - PEAKS_HEADER_BYTES) / channels;
    let mut out = vec![Vec::with_capacity(available); channels];
    for bucket in 0..available {
        let base = PEAKS_HEADER_BYTES + bucket * channels;
        for ch in 0..channels {
            out[ch].push(f32::from(data[base + ch]) / 255.0);
        }
    }
    Ok(PeakContents {
        frames_per_bucket,
        channels: out,
    })
}

fn sanitize_sample(sample: f32) -> f32 {
    if sample.is_nan() {
        0.0
    } else if sample == f32::INFINITY {
        1.0
    } else if sample == f32::NEG_INFINITY {
        -1.0
    } else {
        sample.clamp(-1.0, 1.0)
    }
}

fn float_to_i16_le(sample: f32) -> [u8; 2] {
    let clamped = sanitize_sample(sample);
    ((clamped * 32_767.0) as i16).to_le_bytes()
}

fn peak_to_u8(peak: f32) -> u8 {
    (peak.clamp(0.0, 1.0) * 255.0).round() as u8
}

fn wav_header(sample_rate: u32, data_bytes: u32) -> [u8; WAV_HEADER_BYTES] {
    let byte_rate = sample_rate * u32::from(WAV_CHANNELS) * u32::from(WAV_BITS_PER_SAMPLE) / 8;
    let block_align = WAV_CHANNELS * WAV_BITS_PER_SAMPLE / 8;
    let riff_size = 36u32.saturating_add(data_bytes);

    let mut header = [0u8; WAV_HEADER_BYTES];
    header[0..4].copy_from_slice(b"RIFF");
    header[4..8].copy_from_slice(&riff_size.to_le_bytes());
    header[8..12].copy_from_slice(b"WAVE");
    header[12..16].copy_from_slice(b"fmt ");
    header[16..20].copy_from_slice(&16u32.to_le_bytes());
    header[20..22].copy_from_slice(&1u16.to_le_bytes()); // PCM
    header[22..24].copy_from_slice(&WAV_CHANNELS.to_le_bytes());
    header[24..28].copy_from_slice(&sample_rate.to_le_bytes());
    header[28..32].copy_from_slice(&byte_rate.to_le_bytes());
    header[32..34].copy_from_slice(&block_align.to_le_bytes());
    header[34..36].copy_from_slice(&WAV_BITS_PER_SAMPLE.to_le_bytes());
    header[36..40].copy_from_slice(b"data");
    header[40..44].copy_from_slice(&data_bytes.to_le_bytes());
    header
}

fn peaks_header(
    channels: u16,
    frames_per_bucket: u32,
    bucket_count: u32,
) -> [u8; PEAKS_HEADER_BYTES] {
    let mut header = [0u8; PEAKS_HEADER_BYTES];
    header[0..4].copy_from_slice(PEAKS_MAGIC);
    header[4..6].copy_from_slice(&PEAKS_VERSION.to_le_bytes());
    header[6..8].copy_from_slice(&channels.to_le_bytes());
    header[8..12].copy_from_slice(&frames_per_bucket.to_le_bytes());
    header[12..16].copy_from_slice(&bucket_count.to_le_bytes());
    header
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "openramble-meeting-writer-{name}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn stereo_wav_and_peaks_round_trip_with_exact_channel_separation() {
        let dir = temp_dir("roundtrip");
        let mut writer = MeetingWriter::new(&dir);
        writer.open().unwrap();

        let frames = 3_200; // 200 ms = 2 peak buckets
        let mic: Vec<f32> = (0..frames).map(|i| (i as f32 * 0.05).sin() * 0.6).collect();
        let sys: Vec<f32> = (0..frames).map(|i| (i as f32 * 0.11).cos() * 0.3).collect();
        writer.append(&mic, &sys).unwrap();
        let total = writer.finish().unwrap();
        assert_eq!(total, frames);

        let (read_mic, read_sys, rate) = read_stereo_wav(writer.audio_path()).unwrap();
        assert_eq!(rate, 16_000);
        assert_eq!(read_mic.len(), frames);
        assert_eq!(read_sys.len(), frames);
        for i in 0..frames {
            assert!((read_mic[i] - mic[i]).abs() < 1e-3, "mic[{i}]");
            assert!((read_sys[i] - sys[i]).abs() < 1e-3, "sys[{i}]");
        }

        let window_sys =
            read_channel_window(writer.audio_path(), MeetingChannel::System, 800, 400).unwrap();
        assert_eq!(window_sys.len(), 400);
        assert!((window_sys[0] - sys[800]).abs() < 1e-3);

        let peaks = read_peaks(writer.peaks_path()).unwrap();
        assert_eq!(peaks.frames_per_bucket, 1_600);
        assert_eq!(peaks.channels.len(), 2);
        assert_eq!(peaks.channels[0].len(), 2);
        assert!((peaks.channels[0][0] - 0.6).abs() < 0.02);
        assert!((peaks.channels[1][0] - 0.3).abs() < 0.02);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn abandoned_wav_header_repairs_without_losing_frames() {
        let dir = temp_dir("repair");
        let mut writer = MeetingWriter::new(&dir);
        writer.open().unwrap();
        writer
            .append(&vec![0.4; 8_000], &vec![-0.2; 8_000])
            .unwrap();
        writer.append(&vec![0.5; 8_000], &vec![0.1; 8_000]).unwrap();
        // Simulate SIGKILL: drop without sealing.
        writer.abandon();

        // Header still claims 0 data bytes before repair.
        let raw_before = fs::read(writer.audio_path()).unwrap();
        assert_eq!(
            u32::from_le_bytes(raw_before[40..44].try_into().unwrap()),
            0
        );
        assert_eq!(
            raw_before.len(),
            WAV_HEADER_BYTES + 16_000 * WAV_BYTES_PER_FRAME
        );

        let repaired = MeetingWriter::repair_wav_header(writer.audio_path()).unwrap();
        assert_eq!(repaired, 16_000);

        let raw_after = fs::read(writer.audio_path()).unwrap();
        let expected_data = (16_000 * WAV_BYTES_PER_FRAME) as u32;
        assert_eq!(
            u32::from_le_bytes(raw_after[40..44].try_into().unwrap()),
            expected_data
        );
        assert_eq!(
            u32::from_le_bytes(raw_after[4..8].try_into().unwrap()),
            36 + expected_data
        );

        let (mic, sys, rate) = read_stereo_wav(writer.audio_path()).unwrap();
        assert_eq!(rate, 16_000);
        assert_eq!(mic.len(), 16_000);
        assert!((mic[0] - 0.4).abs() < 1e-3);
        assert!((mic[15_999] - 0.5).abs() < 1e-3);
        assert!((sys[0] + 0.2).abs() < 1e-3);
        assert!((sys[15_999] - 0.1).abs() < 1e-3);

        let _ = fs::remove_dir_all(&dir);
    }
}
