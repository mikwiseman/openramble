//! Reads the binary `.ramblepack` that the Mac and iPhone apps write.
//!
//! The layout is `ContinuityBundle.swift`'s: `ORPK`, a big-endian version, a
//! compression flag (1 is raw deflate, 0 is none), the SHA-256 of the body,
//! and the body, which is JSON. The words of each take, its flag times and
//! the dictionary come across. Sound, shaped text, snippets and the voice
//! profile stay behind: a bundle here has no place for them.

use ramble_model::ReferenceDate;
use serde::{Deserialize, Deserializer};
use std::time::{Duration, UNIX_EPOCH};

use crate::continuity::{
    sha256_hex, BundleTakeFlags, ContinuityBundle, ContinuityError, ContinuityPayload, WordBookItem,
};
use crate::flags::MomentFlag;
use crate::HistoryEntry;

pub(crate) const MAGIC: &[u8] = b"ORPK";
const HEADER: usize = 4 + 4 + 1 + 32;
const VERSION: u32 = 1;
/// The Swift reader's own limit, so a damaged file cannot fill the memory.
const MAX_BODY: usize = 128 * 1024 * 1024;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Payload {
    #[serde(deserialize_with = "swift_date")]
    created_at: i64,
    source_platform: String,
    takes: Vec<Take>,
    dictionary_entries: Vec<Term>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Take {
    id: String,
    #[serde(deserialize_with = "swift_date")]
    created_at: i64,
    text: String,
    moment_flags: Vec<Flag>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Flag {
    id: String,
    offset_seconds: f64,
    label: Option<String>,
    #[serde(deserialize_with = "swift_date")]
    created_at: i64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Term {
    id: String,
    spoken: String,
    written: String,
    inflects: bool,
    no_acoustic_boost: bool,
    allows_phonetic_matching: bool,
}

/// Verify and read a binary pack.
pub(crate) fn read(bytes: &[u8]) -> Result<ContinuityBundle, ContinuityError> {
    let Some((header, body)) = bytes.split_at_checked(HEADER) else {
        return Err(ContinuityError::Io("the file ends too early".into()));
    };
    let version = header[4..8]
        .iter()
        .fold(0, |sum, byte| (sum << 8) | u32::from(*byte));
    if version != VERSION {
        return Err(ContinuityError::UnsupportedSchemaVersion(version));
    }
    let expected: String = header[9..].iter().map(|b| format!("{b:02x}")).collect();
    let actual = sha256_hex(body);
    if expected != actual {
        return Err(ContinuityError::Sha256Mismatch { expected, actual });
    }
    let unpacked;
    let json = match header[8] {
        0 => body,
        1 => {
            unpacked = miniz_oxide::inflate::decompress_to_vec_with_limit(body, MAX_BODY)
                .map_err(|error| ContinuityError::Io(error.to_string()))?;
            &unpacked
        }
        other => {
            let message = format!("unknown compression {other}");
            return Err(ContinuityError::Io(message));
        }
    };
    let payload: Payload = serde_json::from_slice(json)
        .map_err(|error| ContinuityError::Serialization(error.to_string()))?;
    ContinuityBundle::seal(payload.into())
}

impl From<Payload> for ContinuityPayload {
    fn from(pack: Payload) -> Self {
        let mut takes = Vec::new();
        let mut moment_flags = Vec::new();
        // History keeps no blank take, so none may count as imported.
        for take in pack.takes {
            if take.text.trim().is_empty() {
                continue;
            }
            if !take.moment_flags.is_empty() {
                moment_flags.push(BundleTakeFlags {
                    take_id: take.id.clone(),
                    flags: take.moment_flags.into_iter().map(Into::into).collect(),
                });
            }
            let since_1970 = Duration::from_secs(take.created_at.max(0).unsigned_abs());
            takes.push(HistoryEntry {
                id: take.id,
                date: ReferenceDate::from_system_time(UNIX_EPOCH + since_1970),
                text: take.text,
                audio_file_name: None,
                voice_lock_suppressed: false,
            });
        }
        let word = |term: Term| WordBookItem {
            id: term.id,
            spoken: term.spoken,
            written: term.written,
            inflects: term.inflects,
            no_acoustic_boost: term.no_acoustic_boost,
            allows_phonetic_matching: term.allows_phonetic_matching,
        };
        ContinuityPayload {
            exported_at_unix_secs: pack.created_at,
            source_device_label: Some(pack.source_platform),
            takes,
            moment_flags,
            wordbook: pack.dictionary_entries.into_iter().map(word).collect(),
            voice_lock: None,
        }
    }
}

impl From<Flag> for MomentFlag {
    fn from(flag: Flag) -> Self {
        let offset_ms = (flag.offset_seconds.max(0.0) * 1_000.0).round() as u64;
        MomentFlag::new(flag.id, offset_ms, flag.label, flag.created_at * 1_000)
    }
}

fn swift_date<'de, D: Deserializer<'de>>(from: D) -> Result<i64, D::Error> {
    let text = String::deserialize(from)?;
    unix_secs(&text).ok_or_else(|| serde::de::Error::custom("a date is not in ISO 8601"))
}

/// `2026-12-21T14:30:05Z`, the one form Swift's `.iso8601` writes.
fn unix_secs(text: &str) -> Option<i64> {
    let bytes = text.as_bytes();
    let marks = [4, 7, 10, 13, 16, 19].map(|at| bytes.get(at).copied());
    if text.len() != 20 || marks != b"--T::Z".map(Some) {
        return None;
    }
    let part = |from: usize, to: usize| -> Option<i64> {
        let digits = text.get(from..to)?;
        let plain = digits.bytes().all(|byte| byte.is_ascii_digit());
        plain.then(|| digits.parse().ok())?
    };
    let (year, month, day) = (part(0, 4)?, part(5, 7)?, part(8, 10)?);
    let (hour, minute, second) = (part(11, 13)?, part(14, 16)?, part(17, 19)?);
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) || hour > 23 || minute > 59 {
        return None;
    }
    // Days since 1970, by Howard Hinnant's days_from_civil.
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year.rem_euclid(400);
    let of_year = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    let days = era * 146_097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719_468;
    Some(days * 86_400 + hour * 3_600 + minute * 60 + second)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Written by the Swift apps' own `ContinuityBundle.write`, from made-up
    /// content. It is a recording: write it again rather than edit it.
    const FROM_SWIFT: &[u8] = include_bytes!("../tests/fixtures/from-swift.ramblepack");

    #[test]
    fn a_pack_the_swift_apps_wrote_comes_across() {
        let bundle = ContinuityBundle::from_bytes(FROM_SWIFT).unwrap();
        bundle.verify().unwrap();
        let pack = &bundle.payload;
        assert_eq!(pack.source_device_label.as_deref(), Some("iOS"));
        assert_eq!(pack.exported_at_unix_secs, 1_797_867_005);

        let since_1970 = |take: &HistoryEntry| {
            let since = take.date.to_system_time().duration_since(UNIX_EPOCH);
            since.unwrap().as_secs()
        };
        assert_eq!(pack.takes.len(), 2);
        assert_eq!(pack.takes[0].id, "00000000-0000-4000-8000-000000000010");
        assert_eq!(
            pack.takes[0].text,
            "Bring the printed contract on Wednesday."
        );
        assert_eq!(since_1970(&pack.takes[0]), 1_797_863_405);
        // The sound is not carried, so no row may say it is there.
        assert_eq!(pack.takes[0].audio_file_name, None);
        assert_eq!(
            pack.takes[1].text,
            "Поезд уходит в шесть.\nВстретимся у «третьего» вагона 🚆"
        );
        // 29 February.
        assert_eq!(since_1970(&pack.takes[1]), 1_709_208_000);

        assert_eq!(pack.moment_flags.len(), 1);
        assert_eq!(pack.moment_flags[0].take_id, pack.takes[0].id);
        let flags = &pack.moment_flags[0].flags;
        assert_eq!((flags[0].offset_ms, flags[1].offset_ms), (4_200, 9_000));
        assert_eq!(flags[0].label.as_deref(), Some("Contract"));
        assert_eq!(flags[1].label, None);

        assert_eq!(pack.wordbook.len(), 1);
        let word = &pack.wordbook[0];
        assert_eq!(
            (word.spoken.as_str(), word.written.as_str()),
            ("сентри", "Sentry")
        );
        assert!(!word.inflects && word.no_acoustic_boost && !word.allows_phonetic_matching);
    }

    #[test]
    fn a_damaged_or_newer_pack_is_refused() {
        let refused = |bytes: &[u8]| ContinuityBundle::from_bytes(bytes).unwrap_err();
        assert!(matches!(refused(&FROM_SWIFT[..40]), ContinuityError::Io(_)));

        let mut flipped = FROM_SWIFT.to_vec();
        *flipped.last_mut().unwrap() ^= 1;
        assert!(matches!(
            refused(&flipped),
            ContinuityError::Sha256Mismatch { .. }
        ));

        let mut newer = FROM_SWIFT.to_vec();
        newer[7] = 2;
        assert_eq!(
            refused(&newer),
            ContinuityError::UnsupportedSchemaVersion(2)
        );
    }

    #[test]
    fn dates_are_read_strictly() {
        assert_eq!(unix_secs("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(unix_secs("2000-03-01T00:00:00Z"), Some(951_868_800));
        for wrong in [
            "",
            "2026-12-21",
            "2026-12-21T14:30:05+01:00",
            "2026-13-21T14:30:05Z",
            "2026-12-21T1é:30:5Z",
        ] {
            assert_eq!(unix_secs(wrong), None, "{wrong:?}");
        }
    }
}
