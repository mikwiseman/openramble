//! On-disk recording metadata and transcript format, shared with macOS
//! `MeetingRecording.swift` and `openramble-mcp.py`.
//!
//! Every JSON key, enum spelling, ISO-8601 UTC timestamp, and UUID format
//! matches `MeetingRecordingCoding` on macOS so a single reader (including MCP
//! `list_meetings`, `get_meeting`, and `search_meetings`) reads Mac, Windows,
//! and Linux recordings seamlessly.

use serde::de::{self, MapAccess, SeqAccess, Visitor};
use serde::ser::SerializeSeq;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::collections::BTreeMap;
use std::fmt;
use std::hash::{BuildHasher, Hasher};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Current `meta.json` schema version, matching `MeetingRecordingMetadata.currentSchemaVersion`.
pub const METADATA_SCHEMA_VERSION: u32 = 2;

/// Current `transcript.json` schema version, matching `MeetingTranscript.currentSchemaVersion`.
pub const TRANSCRIPT_SCHEMA_VERSION: u32 = 1;

/// Fixed sample rate for meeting stereo WAV recordings (16 kHz).
pub const MEETING_SAMPLE_RATE: u32 = 16_000;

/// The two sides of a conversation, as the two channels of one stereo WAV file.
///
/// Left channel (index 0) = `microphone` ("You").
/// Right channel (index 1) = `system` ("Them").
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MeetingChannel {
    Microphone,
    System,
}

impl MeetingChannel {
    pub const ALL: [MeetingChannel; 2] = [MeetingChannel::Microphone, MeetingChannel::System];

    pub fn channel_index(self) -> usize {
        match self {
            MeetingChannel::Microphone => 0,
            MeetingChannel::System => 1,
        }
    }
}

/// Media captured by a recording (`"audio"` on Windows/Linux).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum RecordingCaptureKind {
    #[default]
    Audio,
    Screen,
}

/// A span on the recording's own timeline, in seconds.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingInterval {
    pub start: f64,
    pub end: f64,
}

/// Why one channel carried no audio and was filled with silence.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MeetingGapReason {
    SystemAudioStalled,
    SystemAudioRouteChange,
    MicrophoneUnavailable,
    ClockUnavailable,
}

/// A stretch where one channel carried no audio and was filled with silence.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingGap {
    pub channel: MeetingChannel,
    pub start: f64,
    pub end: f64,
    pub reason: MeetingGapReason,
}

/// How a recording came to an end. `None` means it is still running.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MeetingEndReason {
    StoppedByUser,
    DiskFull,
    WriteFailed,
    ApplicationQuit,
    CrashRecovered,
}

/// Transcription lifecycle state of a recording.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum MeetingTranscriptionState {
    #[default]
    None,
    Live,
    Complete,
    Partial,
    Failed,
    WaitingForModel,
}

/// What happened on the system-audio side, kept so a one-sided recording can
/// explain itself later.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct SystemAudioSummary {
    #[serde(default)]
    pub was_requested: bool,
    #[serde(default)]
    pub ever_delivered_buffers: bool,
    #[serde(default)]
    pub ever_delivered_audio: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub output_transport: Option<String>,
}

fn default_metadata_schema_version() -> u32 {
    1
}

fn default_sample_rate() -> u32 {
    MEETING_SAMPLE_RATE
}

fn default_channel_layout() -> Vec<MeetingChannel> {
    vec![MeetingChannel::Microphone, MeetingChannel::System]
}

fn default_transcript_schema_version() -> u32 {
    TRANSCRIPT_SCHEMA_VERSION
}

/// One recording, stored as `meta.json` beside `audio.wav`.
///
/// Field names and defaults match `MeetingRecordingMetadata` in
/// `Packages/DictationCore/Sources/DictationCore/MeetingRecording.swift`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingRecordingMetadata {
    #[serde(default = "default_metadata_schema_version")]
    pub schema_version: u32,
    pub id: String,
    /// ISO-8601 UTC timestamp (`YYYY-MM-DDTHH:MM:SSZ`).
    pub started_at: String,
    #[serde(default)]
    pub duration: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default = "default_sample_rate")]
    pub sample_rate: u32,
    #[serde(default = "default_channel_layout")]
    pub channel_layout: Vec<MeetingChannel>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub microphone_device_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub microphone_ever_delivered_audio: Option<bool>,
    #[serde(default)]
    pub system_audio: SystemAudioSummary,
    #[serde(default)]
    pub pauses: Vec<MeetingInterval>,
    #[serde(default)]
    pub gaps: Vec<MeetingGap>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end_reason: Option<MeetingEndReason>,
    #[serde(default)]
    pub transcription_state: MeetingTranscriptionState,
    #[serde(default)]
    pub capture_kind: RecordingCaptureKind,
    #[serde(default)]
    pub speaker_names: BTreeMap<String, String>,
    #[serde(default)]
    pub speaker_embeddings: BTreeMap<String, Vec<f32>>,
}

impl MeetingRecordingMetadata {
    pub fn new(id: String, started_at: SystemTime, system_audio: SystemAudioSummary) -> Self {
        Self {
            schema_version: METADATA_SCHEMA_VERSION,
            id,
            started_at: format_iso8601_utc(started_at),
            duration: 0.0,
            title: None,
            sample_rate: MEETING_SAMPLE_RATE,
            channel_layout: default_channel_layout(),
            microphone_device_name: None,
            microphone_ever_delivered_audio: None,
            system_audio,
            pauses: Vec::new(),
            gaps: Vec::new(),
            end_reason: None,
            transcription_state: MeetingTranscriptionState::None,
            capture_kind: RecordingCaptureKind::Audio,
            speaker_names: BTreeMap::new(),
            speaker_embeddings: BTreeMap::new(),
        }
    }

    /// Whether system audio was requested (distinguishes a dual-track meeting
    /// from a single-sided voice note).
    pub fn is_meeting(&self) -> bool {
        self.system_audio.was_requested
    }

    /// Unix timestamp in seconds derived from `started_at`.
    pub fn started_at_unix(&self) -> f64 {
        parse_iso8601_utc_seconds(&self.started_at).unwrap_or(0.0)
    }
}

/// A stretch of one channel by frame offset in `audio.wav`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingSegmentRef {
    pub channel: MeetingChannel,
    pub start_frame: usize,
    pub frame_count: usize,
}

impl MeetingSegmentRef {
    pub fn new(channel: MeetingChannel, start_frame: usize, frame_count: usize) -> Self {
        Self {
            channel,
            start_frame,
            frame_count,
        }
    }

    pub fn end_frame(self) -> usize {
        self.start_frame + self.frame_count
    }
}

/// One paragraph of transcript, attributed by channel (`microphone` = You,
/// `system` = Them).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingUtterance {
    pub id: String,
    pub channel: MeetingChannel,
    pub start: f64,
    pub end: f64,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub is_failed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none", rename = "speakerID")]
    pub speaker_id: Option<String>,
}

impl MeetingUtterance {
    pub fn new(
        channel: MeetingChannel,
        start: f64,
        end: f64,
        text: impl Into<String>,
        is_failed: bool,
    ) -> Self {
        Self {
            id: new_uuid_v4(),
            channel,
            start,
            end,
            text: text.into(),
            is_failed,
            speaker_id: None,
        }
    }
}

/// `transcript.json`: chronological utterances plus how far each channel has
/// been decoded.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingTranscript {
    #[serde(default = "default_transcript_schema_version")]
    pub schema_version: u32,
    #[serde(default)]
    pub utterances: Vec<MeetingUtterance>,
    /// Serialized in Swift `JSONEncoder`'s alternating `[channel, frame, ...]`
    /// format so macOS `MeetingStore.transcript(for:)` decodes it cleanly;
    /// deserialized from EITHER that array format OR a `{ "microphone": N }`
    /// JSON object so every writer works seamlessly.
    #[serde(default, with = "swift_channel_map")]
    pub decoded_frames: BTreeMap<MeetingChannel, usize>,
}

impl Default for MeetingTranscript {
    fn default() -> Self {
        Self {
            schema_version: TRANSCRIPT_SCHEMA_VERSION,
            utterances: Vec::new(),
            decoded_frames: BTreeMap::new(),
        }
    }
}

/// Serde codec matching Swift Foundation's `JSONEncoder`/`JSONDecoder`
/// representation of `[MeetingChannel: Int]` (an alternating array
/// `["microphone", 67200, "system", 96000]`) while also accepting a standard
/// JSON object `{"microphone": 67200, "system": 96000}` on read.
mod swift_channel_map {
    use super::*;

    pub fn serialize<S>(
        map: &BTreeMap<MeetingChannel, usize>,
        serializer: S,
    ) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut seq = serializer.serialize_seq(Some(map.len() * 2))?;
        for (channel, frames) in map {
            seq.serialize_element(channel)?;
            seq.serialize_element(frames)?;
        }
        seq.end()
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<BTreeMap<MeetingChannel, usize>, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct ChannelMapVisitor;

        impl<'de> Visitor<'de> for ChannelMapVisitor {
            type Value = BTreeMap<MeetingChannel, usize>;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("a Swift alternating [channel, frame] array or a channel map")
            }

            fn visit_seq<A>(self, mut seq: A) -> Result<Self::Value, A::Error>
            where
                A: SeqAccess<'de>,
            {
                let mut map = BTreeMap::new();
                while let Some(channel) = seq.next_element::<MeetingChannel>()? {
                    let frames = seq
                        .next_element::<usize>()?
                        .ok_or_else(|| de::Error::custom("missing frame count after channel"))?;
                    map.insert(channel, frames);
                }
                Ok(map)
            }

            fn visit_map<A>(self, mut access: A) -> Result<Self::Value, A::Error>
            where
                A: MapAccess<'de>,
            {
                let mut map = BTreeMap::new();
                while let Some((channel, frames)) = access.next_entry::<MeetingChannel, usize>()? {
                    map.insert(channel, frames);
                }
                Ok(map)
            }
        }

        deserializer.deserialize_any(ChannelMapVisitor)
    }
}

/// Generate an uppercase RFC 4122 v4 UUID (`XXXXXXXX-XXXX-4XXX-YXXX-XXXXXXXXXXXX`),
/// matching Swift's `UUID().uuidString`.
pub fn new_uuid_v4() -> String {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let seq = COUNTER.fetch_add(1, Ordering::Relaxed);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();

    let state_a = std::collections::hash_map::RandomState::new();
    let mut h1 = state_a.build_hasher();
    h1.write_u128(now);
    h1.write_u64(seq);
    h1.write_u32(std::process::id());
    let hi = h1.finish();

    let state_b = std::collections::hash_map::RandomState::new();
    let mut h2 = state_b.build_hasher();
    h2.write_u64(hi.rotate_left(17));
    h2.write_u64(seq.wrapping_mul(0x9E37_79B9_7F4A_7C15));
    let lo = h2.finish();

    let mut bytes = [0u8; 16];
    bytes[..8].copy_from_slice(&hi.to_be_bytes());
    bytes[8..].copy_from_slice(&lo.to_be_bytes());
    // Set version 4 and RFC 4122 variant 10xx.
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;

    format!(
        "{:02X}{:02X}{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}",
        bytes[0],
        bytes[1],
        bytes[2],
        bytes[3],
        bytes[4],
        bytes[5],
        bytes[6],
        bytes[7],
        bytes[8],
        bytes[9],
        bytes[10],
        bytes[11],
        bytes[12],
        bytes[13],
        bytes[14],
        bytes[15]
    )
}

/// Whether `text` is a valid canonical 36-character UUID (case-insensitive hex).
///
/// Also prevents directory traversal when a UUID comes from a Tauri command or
/// directory scan.
pub fn is_valid_uuid(text: &str) -> bool {
    let bytes = text.as_bytes();
    if bytes.len() != 36 {
        return false;
    }
    bytes.iter().enumerate().all(|(index, &byte)| {
        if matches!(index, 8 | 13 | 18 | 23) {
            byte == b'-'
        } else {
            byte.is_ascii_hexdigit()
        }
    })
}

/// Format a `SystemTime` as `YYYY-MM-DDTHH:MM:SSZ` (exact match with Swift
/// `JSONEncoder.DateEncodingStrategy.iso8601`).
pub fn format_iso8601_utc(time: SystemTime) -> String {
    let secs = time
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    format_unix_seconds_iso8601(secs)
}

/// Format Unix epoch seconds as `YYYY-MM-DDTHH:MM:SSZ` using Howard Hinnant's
/// civil-from-days algorithm.
pub fn format_unix_seconds_iso8601(unix_secs: i64) -> String {
    let days = unix_secs.div_euclid(86_400);
    let secs_of_day = unix_secs.rem_euclid(86_400);
    let hour = secs_of_day / 3_600;
    let minute = (secs_of_day % 3_600) / 60;
    let second = secs_of_day % 60;

    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + i64::from(m <= 2);

    format!("{year:04}-{m:02}-{d:02}T{hour:02}:{minute:02}:{second:02}Z")
}

/// Parse an ISO-8601 UTC string (`YYYY-MM-DDTHH:MM:SSZ` or with fractional
/// seconds / `+00:00`) into Unix epoch seconds.
pub fn parse_iso8601_utc_seconds(text: &str) -> Option<f64> {
    let s = text.trim();
    if s.len() < 19 {
        return None;
    }
    let year: i64 = s.get(0..4)?.parse().ok()?;
    if s.as_bytes().get(4) != Some(&b'-') {
        return None;
    }
    let month: u32 = s.get(5..7)?.parse().ok()?;
    if s.as_bytes().get(7) != Some(&b'-') {
        return None;
    }
    let day: u32 = s.get(8..10)?.parse().ok()?;
    if !matches!(s.as_bytes().get(10), Some(b'T' | b't' | b' ')) {
        return None;
    }
    let hour: u32 = s.get(11..13)?.parse().ok()?;
    if s.as_bytes().get(13) != Some(&b':') {
        return None;
    }
    let minute: u32 = s.get(14..16)?.parse().ok()?;
    if s.as_bytes().get(16) != Some(&b':') {
        return None;
    }
    let second: u32 = s.get(17..19)?.parse().ok()?;

    if !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || hour > 23
        || minute > 59
        || second > 60
    {
        return None;
    }

    // Howard Hinnant's days-from-civil.
    let y = year - i64::from(month <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let m = month as u64;
    let d = day as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe as i64 - 719_468;

    let total_secs =
        days * 86_400 + i64::from(hour) * 3_600 + i64::from(minute) * 60 + i64::from(second);
    Some(total_secs as f64)
}

/// Convert Unix seconds to `SystemTime`.
pub fn system_time_from_unix_secs(secs: u64) -> SystemTime {
    UNIX_EPOCH + Duration::from_secs(secs)
}

/// Format seconds as `mm:ss` or `h:mm:ss` for transcript timestamps.
pub fn format_clock(seconds: f64) -> String {
    let total = seconds.max(0.0).round() as u64;
    let hours = total / 3_600;
    let minutes = (total % 3_600) / 60;
    let secs = total % 60;
    if hours > 0 {
        format!("{hours}:{minutes:02}:{secs:02}")
    } else {
        format!("{minutes:02}:{secs:02}")
    }
}

/// Format a transcript as clean plain text (`You:` / `Them:`).
pub fn format_plain_text(
    utterances: &[MeetingUtterance],
    you_label: &str,
    them_label: &str,
) -> String {
    utterances
        .iter()
        .filter(|u| !u.text.trim().is_empty())
        .map(|u| {
            let speaker = match u.channel {
                MeetingChannel::Microphone => you_label,
                MeetingChannel::System => them_label,
            };
            format!("[{}] {}: {}", format_clock(u.start), speaker, u.text.trim())
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn iso8601_matches_swift_foundation_pinned_timestamp() {
        // Matches MeetingRecordingCodableTests.swift line 49.
        assert_eq!(
            format_unix_seconds_iso8601(1_756_900_000),
            "2025-09-03T11:46:40Z"
        );
        assert_eq!(
            parse_iso8601_utc_seconds("2025-09-03T11:46:40Z"),
            Some(1_756_900_000.0)
        );
        assert_eq!(format_unix_seconds_iso8601(0), "1970-01-01T00:00:00Z");
        assert_eq!(
            format_unix_seconds_iso8601(1_709_164_800),
            "2024-02-29T00:00:00Z"
        );
    }

    #[test]
    fn generated_uuids_are_valid_v4_and_distinct() {
        let a = new_uuid_v4();
        let b = new_uuid_v4();
        assert!(is_valid_uuid(&a), "invalid uuid: {a}");
        assert!(is_valid_uuid(&b), "invalid uuid: {b}");
        assert_ne!(a, b);
        assert_eq!(&a[14..15], "4");
        assert!(!is_valid_uuid("../etc/passwd"));
        assert!(!is_valid_uuid("not-a-uuid"));
    }

    #[test]
    fn metadata_json_matches_macos_schema_fields_and_defaults() {
        let id = "6F9619FF-8B86-4011-B42D-00C04FC964FF".to_string();
        let mut meta = MeetingRecordingMetadata::new(
            id.clone(),
            system_time_from_unix_secs(1_756_900_000),
            SystemAudioSummary {
                was_requested: true,
                ever_delivered_buffers: true,
                ever_delivered_audio: true,
                output_transport: Some("wasapi-loopback".into()),
            },
        );
        meta.duration = 42.5;
        meta.microphone_device_name = Some("USB Mic".into());
        meta.microphone_ever_delivered_audio = Some(true);
        meta.end_reason = Some(MeetingEndReason::StoppedByUser);
        meta.transcription_state = MeetingTranscriptionState::Complete;
        meta.gaps.push(MeetingGap {
            channel: MeetingChannel::System,
            start: 10.0,
            end: 12.0,
            reason: MeetingGapReason::SystemAudioStalled,
        });

        let json: serde_json::Value =
            serde_json::from_str(&serde_json::to_string_pretty(&meta).unwrap()).unwrap();
        assert_eq!(json["schemaVersion"], 2);
        assert_eq!(json["id"], id);
        assert_eq!(json["startedAt"], "2025-09-03T11:46:40Z");
        assert_eq!(json["sampleRate"], 16_000);
        assert_eq!(
            json["channelLayout"],
            serde_json::json!(["microphone", "system"])
        );
        assert_eq!(json["captureKind"], "audio");
        assert_eq!(json["endReason"], "stoppedByUser");
        assert_eq!(json["transcriptionState"], "complete");
        assert_eq!(json["systemAudio"]["wasRequested"], true);
        assert_eq!(json["systemAudio"]["outputTransport"], "wasapi-loopback");
        assert_eq!(json["gaps"][0]["channel"], "system");
        assert_eq!(json["gaps"][0]["reason"], "systemAudioStalled");
        assert_eq!(json["speakerNames"], serde_json::json!({}));
        assert_eq!(json["speakerEmbeddings"], serde_json::json!({}));

        let round_trip: MeetingRecordingMetadata = serde_json::from_value(json).unwrap();
        assert_eq!(round_trip, meta);

        // Minimal v1 file from an earlier Mac version still decodes.
        let minimal: MeetingRecordingMetadata = serde_json::from_str(
            r#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","startedAt":"2025-09-03T11:46:40Z"}"#,
        )
        .unwrap();
        assert_eq!(minimal.schema_version, 1);
        assert_eq!(minimal.sample_rate, 16_000);
        assert_eq!(
            minimal.channel_layout,
            vec![MeetingChannel::Microphone, MeetingChannel::System]
        );
        assert_eq!(minimal.capture_kind, RecordingCaptureKind::Audio);
    }

    #[test]
    fn transcript_reads_both_swift_array_and_json_object_decoded_frames() {
        let mut transcript = MeetingTranscript::default();
        transcript.utterances.push(MeetingUtterance {
            id: "11111111-2222-4333-8444-555555555555".into(),
            channel: MeetingChannel::Microphone,
            start: 0.5,
            end: 3.0,
            text: "Hello everyone.".into(),
            is_failed: false,
            speaker_id: None,
        });
        transcript.utterances.push(MeetingUtterance {
            id: "66666666-7777-4888-8999-AAAAAAAAAAAA".into(),
            channel: MeetingChannel::System,
            start: 3.5,
            end: 6.2,
            text: "Hi there.".into(),
            is_failed: false,
            speaker_id: Some("Speaker 1".into()),
        });
        transcript
            .decoded_frames
            .insert(MeetingChannel::Microphone, 67_200);
        transcript
            .decoded_frames
            .insert(MeetingChannel::System, 96_000);

        let serialized = serde_json::to_string_pretty(&transcript).unwrap();
        let value: serde_json::Value = serde_json::from_str(&serialized).unwrap();
        assert_eq!(value["schemaVersion"], 1);
        assert_eq!(value["utterances"][0]["channel"], "microphone");
        assert_eq!(value["utterances"][1]["channel"], "system");
        assert_eq!(value["utterances"][1]["speakerID"], "Speaker 1");
        assert_eq!(
            value["decodedFrames"],
            serde_json::json!(["microphone", 67_200, "system", 96_000])
        );

        let decoded: MeetingTranscript = serde_json::from_str(&serialized).unwrap();
        assert_eq!(decoded, transcript);

        // Object representation also decodes cleanly.
        let as_object = r#"{
            "schemaVersion": 1,
            "utterances": [],
            "decodedFrames": { "microphone": 16000, "system": 32000 }
        }"#;
        let from_obj: MeetingTranscript = serde_json::from_str(as_object).unwrap();
        assert_eq!(
            from_obj.decoded_frames.get(&MeetingChannel::Microphone),
            Some(&16_000)
        );
        assert_eq!(
            from_obj.decoded_frames.get(&MeetingChannel::System),
            Some(&32_000)
        );
    }
}
