//! Zero-Cloud Continuity Bundle (`.ramblepack`).
//!
//! Portable, integrity-checked (SHA-256 + IEEE CRC-32) JSON bundle carrying
//! takes, moment flags, WordBook entries, and optional Voice Lock metadata for
//! offline AirDrop / Files / QR transfer between devices — zero network.

use std::collections::HashSet;
use std::fmt;
use std::path::Path;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::flags::MomentFlag;
use crate::HistoryEntry;

/// Canonical bundle format identifier.
pub const RAMBLEPACK_FORMAT: &str = "openramble.ramblepack.v1";
/// Current bundle schema version.
pub const RAMBLEPACK_SCHEMA_VERSION: u32 = 1;
/// Standard file extension for continuity bundles.
pub const RAMBLEPACK_EXTENSION: &str = "ramblepack";

/// Moment flags attached to a specific take ID.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BundleTakeFlags {
    pub take_id: String,
    pub flags: Vec<MomentFlag>,
}

/// Portable WordBook replacement entry carried inside a continuity bundle.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordBookItem {
    pub id: String,
    pub spoken: String,
    pub written: String,
    #[serde(default)]
    pub inflects: bool,
    #[serde(default)]
    pub no_acoustic_boost: bool,
    #[serde(default)]
    pub allows_phonetic_matching: bool,
}

/// Optional Voice Lock profile metadata carried in a continuity bundle.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct VoiceLockBundleMetadata {
    pub profile_id: String,
    pub enrolled_at_unix_secs: i64,
    pub embedding_dim: u32,
    pub embedding_sha256: String,
    pub threshold: f32,
    pub enabled: bool,
}

/// Unsealed payload inside a `.ramblepack` bundle.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ContinuityPayload {
    pub exported_at_unix_secs: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_device_label: Option<String>,
    #[serde(default)]
    pub takes: Vec<HistoryEntry>,
    #[serde(default)]
    pub moment_flags: Vec<BundleTakeFlags>,
    #[serde(default)]
    pub wordbook: Vec<WordBookItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub voice_lock: Option<VoiceLockBundleMetadata>,
}

/// Sealed, integrity-checked `.ramblepack` envelope.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ContinuityBundle {
    pub format: String,
    pub schema_version: u32,
    pub payload_crc32: u32,
    pub payload_sha256: String,
    pub payload: ContinuityPayload,
}

/// Errors raised while verifying or reading a `.ramblepack` bundle.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContinuityError {
    UnsupportedFormat(String),
    UnsupportedSchemaVersion(u32),
    CrcMismatch { expected: u32, actual: u32 },
    Sha256Mismatch { expected: String, actual: String },
    Serialization(String),
    Io(String),
}

impl fmt::Display for ContinuityError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ContinuityError::UnsupportedFormat(fmt_id) => {
                write!(f, "unsupported continuity bundle format: {fmt_id}")
            }
            ContinuityError::UnsupportedSchemaVersion(v) => {
                write!(f, "unsupported continuity schema version: {v}")
            }
            ContinuityError::CrcMismatch { expected, actual } => {
                write!(
                    f,
                    "bundle CRC-32 mismatch: expected {expected:#010x}, got {actual:#010x}"
                )
            }
            ContinuityError::Sha256Mismatch { expected, actual } => {
                write!(
                    f,
                    "bundle SHA-256 mismatch: expected {expected}, got {actual}"
                )
            }
            ContinuityError::Serialization(msg) => write!(f, "bundle JSON error: {msg}"),
            ContinuityError::Io(msg) => write!(f, "bundle I/O error: {msg}"),
        }
    }
}

impl std::error::Error for ContinuityError {}

/// Compute standard IEEE 802.3 CRC-32 checksum.
pub fn crc32_ieee(bytes: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for &byte in bytes {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xEDB8_8320 & mask);
        }
    }
    !crc
}

/// Compute lowercase hex SHA-256 digest.
pub fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut out = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write as _;
        let _ = write!(out, "{b:02x}");
    }
    out
}

fn canonical_payload_bytes(payload: &ContinuityPayload) -> Result<Vec<u8>, ContinuityError> {
    serde_json::to_vec(payload).map_err(|err| ContinuityError::Serialization(err.to_string()))
}

impl ContinuityBundle {
    /// Seal a payload with both CRC-32 and SHA-256 integrity digests.
    pub fn seal(payload: ContinuityPayload) -> Result<Self, ContinuityError> {
        let bytes = canonical_payload_bytes(&payload)?;
        Ok(Self {
            format: RAMBLEPACK_FORMAT.to_string(),
            schema_version: RAMBLEPACK_SCHEMA_VERSION,
            payload_crc32: crc32_ieee(&bytes),
            payload_sha256: sha256_hex(&bytes),
            payload,
        })
    }

    /// Verify format, schema version, CRC-32, and SHA-256 integrity digests.
    pub fn verify(&self) -> Result<(), ContinuityError> {
        if self.format != RAMBLEPACK_FORMAT {
            return Err(ContinuityError::UnsupportedFormat(self.format.clone()));
        }
        if self.schema_version != RAMBLEPACK_SCHEMA_VERSION {
            return Err(ContinuityError::UnsupportedSchemaVersion(
                self.schema_version,
            ));
        }
        let bytes = canonical_payload_bytes(&self.payload)?;
        let actual_crc = crc32_ieee(&bytes);
        if actual_crc != self.payload_crc32 {
            return Err(ContinuityError::CrcMismatch {
                expected: self.payload_crc32,
                actual: actual_crc,
            });
        }
        let actual_sha = sha256_hex(&bytes);
        if !actual_sha.eq_ignore_ascii_case(&self.payload_sha256) {
            return Err(ContinuityError::Sha256Mismatch {
                expected: self.payload_sha256.clone(),
                actual: actual_sha,
            });
        }
        Ok(())
    }

    /// Serialize the sealed bundle to pretty JSON bytes after verifying integrity.
    pub fn to_bytes(&self) -> Result<Vec<u8>, ContinuityError> {
        self.verify()?;
        serde_json::to_vec_pretty(self)
            .map_err(|err| ContinuityError::Serialization(err.to_string()))
    }

    /// Parse and verify a `.ramblepack` bundle: JSON, or the binary form the
    /// Mac and iPhone write.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, ContinuityError> {
        #[cfg(feature = "orpk")]
        if bytes.starts_with(crate::orpk::MAGIC) {
            return crate::orpk::read(bytes);
        }
        let bundle: Self = serde_json::from_slice(bytes)
            .map_err(|err| ContinuityError::Serialization(err.to_string()))?;
        bundle.verify()?;
        Ok(bundle)
    }

    /// Write the verified bundle to a local file path.
    pub fn write_to_path(&self, path: &Path) -> Result<(), ContinuityError> {
        let bytes = self.to_bytes()?;
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|err| ContinuityError::Io(err.to_string()))?;
            }
        }
        std::fs::write(path, bytes).map_err(|err| ContinuityError::Io(err.to_string()))
    }

    /// Read and verify a bundle from a local file path.
    pub fn read_from_path(path: &Path) -> Result<Self, ContinuityError> {
        let bytes = std::fs::read(path).map_err(|err| ContinuityError::Io(err.to_string()))?;
        Self::from_bytes(&bytes)
    }

    /// Merge incoming takes and WordBook entries into existing collections without duplicating IDs.
    ///
    /// Returns `(added_takes, added_wordbook_entries)`.
    pub fn merge_into(
        &self,
        existing_takes: &mut Vec<HistoryEntry>,
        existing_wordbook: &mut Vec<WordBookItem>,
    ) -> (usize, usize) {
        let mut take_ids: HashSet<String> = existing_takes.iter().map(|t| t.id.clone()).collect();
        let mut added_takes = 0usize;
        for take in &self.payload.takes {
            if take_ids.insert(take.id.clone()) {
                existing_takes.push(take.clone());
                added_takes += 1;
            }
        }
        // Keep newest first, matching HistoryStore convention.
        existing_takes.sort_by(|a, b| b.date.0.total_cmp(&a.date.0));

        let mut wordbook_ids: HashSet<String> =
            existing_wordbook.iter().map(|w| w.id.clone()).collect();
        let mut added_words = 0usize;
        for item in &self.payload.wordbook {
            if wordbook_ids.insert(item.id.clone()) {
                existing_wordbook.push(item.clone());
                added_words += 1;
            }
        }
        (added_takes, added_words)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ramble_model::ReferenceDate;

    fn sample_payload() -> ContinuityPayload {
        ContinuityPayload {
            exported_at_unix_secs: 1_797_863_405,
            source_device_label: Some("MacBook".into()),
            takes: vec![HistoryEntry {
                id: "take-1".into(),
                date: ReferenceDate(800_000_000.0),
                text: "Offline continuity works over AirDrop.".into(),
                audio_file_name: Some("take-1.wav".into()),
                voice_lock_suppressed: false,
            }],
            moment_flags: vec![BundleTakeFlags {
                take_id: "take-1".into(),
                flags: vec![MomentFlag::new("f1", 4_200, Some("AirDrop".into()), 10)],
            }],
            wordbook: vec![WordBookItem {
                id: "wb-1".into(),
                spoken: "опенрамбл".into(),
                written: "OpenRamble".into(),
                inflects: true,
                no_acoustic_boost: false,
                allows_phonetic_matching: true,
            }],
            voice_lock: Some(VoiceLockBundleMetadata {
                profile_id: "vl-1".into(),
                enrolled_at_unix_secs: 1_797_800_000,
                embedding_dim: 192,
                embedding_sha256: "a".repeat(64),
                threshold: 0.20,
                enabled: true,
            }),
        }
    }

    #[test]
    fn crc32_matches_standard_ieee_vector() {
        assert_eq!(crc32_ieee(b"123456789"), 0xCBF4_3926);
    }

    #[test]
    fn seal_round_trip_file_and_tamper_detection() {
        let bundle = ContinuityBundle::seal(sample_payload()).unwrap();
        assert_eq!(bundle.format, RAMBLEPACK_FORMAT);
        assert_eq!(bundle.schema_version, RAMBLEPACK_SCHEMA_VERSION);
        bundle.verify().unwrap();

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(format!("transfer.{RAMBLEPACK_EXTENSION}"));
        bundle.write_to_path(&path).unwrap();

        let loaded = ContinuityBundle::read_from_path(&path).unwrap();
        assert_eq!(loaded, bundle);

        // Tamper with a single character in the payload; verification MUST reject it.
        let mut tampered = loaded;
        tampered.payload.takes[0].text.push('!');
        assert!(matches!(
            tampered.verify(),
            Err(ContinuityError::CrcMismatch { .. } | ContinuityError::Sha256Mismatch { .. })
        ));
    }

    #[test]
    fn merge_into_is_idempotent_and_deduplicates_by_id() {
        let bundle = ContinuityBundle::seal(sample_payload()).unwrap();
        let mut takes = Vec::new();
        let mut wordbook = Vec::new();

        assert_eq!(bundle.merge_into(&mut takes, &mut wordbook), (1, 1));
        assert_eq!(bundle.merge_into(&mut takes, &mut wordbook), (0, 0));
        assert_eq!(takes.len(), 1);
        assert_eq!(wordbook.len(), 1);
    }
}
