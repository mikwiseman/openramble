//! The sound of a recording, small enough to send: `audio.wav` is 230 MB an
//! hour, and in Opus the same hour is about 11 MB.
//!
//! Both voices go onto one channel, because one ear each is how they were
//! recorded and not how anyone wants to hear them. The file is WebM, which
//! every browser plays, and it is written here because that takes a few lines.

use super::format::MEETING_SAMPLE_RATE;
use std::fs::File;
use std::io::{self, BufReader, Read, Seek, SeekFrom};
use std::path::Path;

/// What a browser calls it.
pub const KIND: &str = "audio/webm";

const HEADER_BYTES: u64 = 44;
/// 20 ms, the length Opus is best at.
const FRAME: usize = MEETING_SAMPLE_RATE as usize / 50;
const FRAME_MS: u64 = 20;
const BITS_PER_SECOND: i32 = 24_000;
/// Frames in one block of the file: a player can jump to the start of each.
const CLUSTER: usize = 250;

/// Turns `audio.wav` of a recording into a small WebM.
pub fn compress(audio: &Path) -> io::Result<Vec<u8>> {
    let mut file = File::open(audio)?;
    file.seek(SeekFrom::Start(HEADER_BYTES))?;
    let mut reader = BufReader::with_capacity(256 * 1024, file);
    let mut encoder = opus::Encoder::new(
        MEETING_SAMPLE_RATE,
        opus::Channels::Mono,
        opus::Application::Voip,
    )
    .map_err(io::Error::other)?;
    encoder
        .set_bitrate(opus::Bitrate::Bits(BITS_PER_SECOND))
        .map_err(io::Error::other)?;
    // Opus counts at 48 kHz whatever goes in.
    let skip = encoder.get_lookahead().map_err(io::Error::other)?.max(0) as u16 * 3;

    let mut packets = Vec::new();
    let mut bytes = vec![0_u8; FRAME * 4];
    loop {
        let read = fill(&mut reader, &mut bytes)?;
        if read == 0 {
            break;
        }
        bytes[read..].fill(0);
        let both: Vec<i16> = bytes
            .chunks_exact(4)
            .map(|frame| {
                let of = |at: usize| i32::from(i16::from_le_bytes([frame[at], frame[at + 1]]));
                (of(0) + of(2)).clamp(i32::from(i16::MIN), i32::from(i16::MAX)) as i16
            })
            .collect();
        packets.push(encoder.encode_vec(&both, 1_500).map_err(io::Error::other)?);
        if read < bytes.len() {
            break;
        }
    }
    Ok(webm(&packets, skip))
}

/// Reads until `bytes` is full or the file ends.
pub(super) fn fill(reader: &mut impl Read, bytes: &mut [u8]) -> io::Result<usize> {
    let mut read = 0;
    while read < bytes.len() {
        match reader.read(&mut bytes[read..])? {
            0 => break,
            more => read += more,
        }
    }
    Ok(read)
}

/// One element: its name, how long it is, and what is in it.
fn element(name: u32, content: &[u8]) -> Vec<u8> {
    let name = name.to_be_bytes();
    let from = name.iter().position(|&byte| byte != 0).unwrap_or(3);
    let mut all = name[from..].to_vec();
    // The length says by its first bits how many bytes it takes itself. An hour
    // has 180,000 packets, so the short forms save two megabytes.
    match content.len() as u64 {
        length @ 0..0x7F => all.push(length as u8 | 0x80),
        length @ 0x7F..0x3FFF => all.extend((length as u16 | 0x4000).to_be_bytes()),
        length => all.extend((length | 1 << 56).to_be_bytes()),
    }
    all.extend(content);
    all
}

fn number(name: u32, value: u64) -> Vec<u8> {
    element(name, &value.to_be_bytes())
}

fn webm(packets: &[Vec<u8>], skip: u16) -> Vec<u8> {
    let head = element(
        0x1A45_DFA3,
        &[
            number(0x4286, 1),
            number(0x42F7, 1),
            number(0x42F2, 4),
            number(0x42F3, 8),
            element(0x4282, b"webm"),
            number(0x4287, 4),
            number(0x4285, 2),
        ]
        .concat(),
    );
    let length = (packets.len() as u64 * FRAME_MS) as f64;
    let info = element(
        0x1549_A966,
        &[
            number(0x2A_D7B1, 1_000_000),
            element(0x4489, &length.to_be_bytes()),
            element(0x4D80, b"Ramble"),
            element(0x5741, b"Ramble"),
        ]
        .concat(),
    );
    let mut opus_head = b"OpusHead\x01\x01".to_vec();
    opus_head.extend(skip.to_le_bytes());
    opus_head.extend(MEETING_SAMPLE_RATE.to_le_bytes());
    opus_head.extend([0, 0, 0]);
    let voice = [element(0xB5, &48_000_f64.to_be_bytes()), number(0x9F, 1)].concat();
    let track = [
        number(0xD7, 1),
        number(0x73C5, 1),
        number(0x83, 2),
        number(0x9C, 0),
        element(0x86, b"A_OPUS"),
        number(0x56AA, u64::from(skip) * 1_000_000_000 / 48_000),
        number(0x56BB, 80_000_000),
        element(0x63A2, &opus_head),
        element(0xE1, &voice),
    ]
    .concat();
    let tracks = element(0x1654_AE6B, &element(0xAE, &track));

    let clusters: Vec<Vec<u8>> = packets
        .chunks(CLUSTER)
        .enumerate()
        .map(|(at, chunk)| {
            let mut content = number(0xE7, (at * CLUSTER) as u64 * FRAME_MS);
            for (frame, packet) in chunk.iter().enumerate() {
                let time = (frame as u64 * FRAME_MS) as i16;
                let mut block = vec![0x81];
                block.extend(time.to_be_bytes());
                block.push(0x80);
                block.extend(packet);
                content.extend(element(0xA3, &block));
            }
            element(0x1F43_B675, &content)
        })
        .collect();
    // The index stands before the sound, so its own length has to be known:
    // every number in it takes eight bytes, whatever it says.
    let cues = |from: u64| {
        let mut place = from;
        let mut points = Vec::new();
        for (at, cluster) in clusters.iter().enumerate() {
            let position = [number(0xF7, 1), number(0xF1, place)].concat();
            let point = [
                number(0xB3, (at * CLUSTER) as u64 * FRAME_MS),
                element(0xB7, &position),
            ]
            .concat();
            points.extend(element(0xBB, &point));
            place += cluster.len() as u64;
        }
        element(0x1C53_BB6B, &points)
    };
    let before = (info.len() + tracks.len() + cues(0).len()) as u64;
    let segment = [info, tracks, cues(before), clusters.concat()].concat();
    [head, element(0x1853_8067, &segment)].concat()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Two seconds: a tone on the left, then one on the right.
    fn recording(seconds: usize) -> Vec<u8> {
        let mut wav = vec![0; HEADER_BYTES as usize];
        let rate = MEETING_SAMPLE_RATE as usize;
        for at in 0..rate * seconds {
            let tone = ((at as f32 * 0.17).sin() * 9_000.0) as i16;
            let left = at < rate * seconds / 2;
            wav.extend(if left { tone } else { 0 }.to_le_bytes());
            wav.extend(if left { 0 } else { tone }.to_le_bytes());
        }
        wav
    }

    fn compressed(name: &str, wav: &[u8]) -> Vec<u8> {
        let path = std::env::temp_dir().join(format!("ramble-{name}-{}.wav", std::process::id()));
        std::fs::write(&path, wav).unwrap();
        let sound = compress(&path).unwrap();
        std::fs::remove_file(&path).unwrap();
        sound
    }

    #[test]
    fn an_hour_is_a_few_megabytes() {
        let sound = compressed("short", &recording(20));
        assert_eq!(&sound[..4], [0x1A, 0x45, 0xDF, 0xA3]);
        assert!(sound.windows(8).any(|it| it == b"OpusHead"));
        // 24 kbit a second and what the file itself takes.
        assert!(sound.len() < 20 * 5_000, "{} bytes", sound.len());
    }

    #[test]
    fn every_place_in_the_index_is_the_start_of_a_block() {
        let sound = compressed("index", &recording(12));
        let after = |name: &[u8], from: usize| {
            from + sound[from..]
                .windows(name.len())
                .position(|it| it == name)
                .unwrap()
                + name.len()
        };
        let segment = after(&[0x18, 0x53, 0x80, 0x67], 0) + 8;
        let mut at = after(&[0x1C, 0x53, 0xBB, 0x6B], segment);
        for _ in 0..3 {
            at = after(&[0xF1, 0x88], at);
            let place = u64::from_be_bytes(sound[at..at + 8].try_into().unwrap()) as usize;
            assert_eq!(
                &sound[segment + place..segment + place + 4],
                [0x1F, 0x43, 0xB6, 0x75]
            );
        }
    }

    #[test]
    fn a_recording_without_sound_is_still_a_file() {
        assert!(!compressed("empty", &[0; HEADER_BYTES as usize]).is_empty());
        // Half a frame at the end is kept, with silence behind it.
        assert!(compressed("half", &[7; HEADER_BYTES as usize + 640]).len() > 300);
    }
}
