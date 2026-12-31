//! Which model is being served, and whether its bytes are the published ones.
//!
//! Apps use Voice v5.1. The CLI also verifies published 5.2 and older
//! weights by file name, size and SHA-256.

use std::path::Path;

use ramble_model::{Manifest, ManifestFile};

const MANIFESTS: [(&str, &str); 11] = [
    (
        "the Voice v5 Q8_0 manifest",
        include_str!("../../../Packages/LocalASR/Sources/LocalASR/Resources/model-manifest.json"),
    ),
    (
        "the Voice v5 Q4_careful manifest",
        include_str!(
            "../../../Packages/LocalASR/Sources/LocalASR/Resources/model-manifest-ios.json"
        ),
    ),
    (
        "the Voice v5 Q4_plus_heads manifest",
        include_str!("../../../web/ramble/model-manifest.json"),
    ),
    (
        "the Voice v5.2 Q8_0 manifest",
        include_str!("../../desktop/src-tauri/previous-model-manifest.json"),
    ),
    (
        "the Voice v5.2 Q4_plus_top8 manifest",
        r#"{"modelID":"openramble-voice-v5-2-gguf","repository":"mikwiseman/openramble-voice-v5-gguf","revision":"d3ba8890f6c36dd8a49a5481a740137e6cac33af","runtimeVersion":"ore 1.0","quantization":"Q4_plus_top8","license":"CC-BY-4.0","files":[{"path":"openramble-voice-v5.2-Q4_plus_top8.gguf","byteCount":735786948,"sha256":"f828f8ba2a4036ab4a9a8f9434fed1e58067e37605ac17df050fbc685ae81596"}],"mirror":{"repository":"mikwiseman/openramble","releaseTag":"models-36073af6"}}"#,
    ),
    (
        "the Voice v4 Q4_K_M manifest",
        r#"{"modelID":"openramble-voice-v4-gguf","repository":"mikwiseman/openramble-voice-v4-gguf","revision":"06d480a594c22ec6234c2b89b4ba62a7862016c7","runtimeVersion":"transcribe.cpp 0.4.1","quantization":"Q4_K_M","license":"CC-BY-4.0","files":[{"path":"openramble-voice-v4-Q4_K_M.gguf","byteCount":486280128,"sha256":"3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d"}],"mirror":{"repository":"mikwiseman/openramble","releaseTag":"models-3240900a"}}"#,
    ),
    (
        "the Voice v4 Q8_0 manifest",
        r#"{"modelID":"openramble-voice-v4-gguf","repository":"mikwiseman/openramble-voice-v4-gguf","revision":"06d480a594c22ec6234c2b89b4ba62a7862016c7","runtimeVersion":"transcribe.cpp 0.4.1","quantization":"Q8_0","license":"CC-BY-4.0","files":[{"path":"openramble-voice-v4-Q8_0.gguf","byteCount":740363200,"sha256":"171f2b0d783428e93e51ddd9e42a492d9988e72fa7ad77b59d091552675d4c54"}],"mirror":{"repository":"mikwiseman/openramble","releaseTag":"models-3240900a"}}"#,
    ),
    (
        "the Voice v3 Q4_K_M manifest",
        r#"{"modelID":"openramble-voice-v3-gguf","repository":"mikwiseman/openramble-voice-v3-gguf","revision":"9015ceba6c82d1963692cb0c86e3eed13a3c0592","runtimeVersion":"transcribe.cpp 0.4.1","quantization":"Q4_K_M","license":"CC-BY-4.0","files":[{"path":"openramble-voice-v3-Q4_K_M.gguf","byteCount":486280128,"sha256":"ef6e64d593d261ad2110925d0fe08c3b8cce0ea331852c886c4aa8baa2af83d2"}],"mirror":{"repository":"mikwiseman/openramble","releaseTag":"models-ef6e64d5"}}"#,
    ),
    (
        "the Voice v3 Q8_0 manifest",
        r#"{"modelID":"openramble-voice-v3-gguf","repository":"mikwiseman/openramble-voice-v3-gguf","revision":"9015ceba6c82d1963692cb0c86e3eed13a3c0592","runtimeVersion":"transcribe.cpp 0.4.1","quantization":"Q8_0","license":"CC-BY-4.0","files":[{"path":"openramble-voice-v3-Q8_0.gguf","byteCount":740363200,"sha256":"943aac994d64e06f0af6da8203ca14bd62889ace9f63a8239d769a194b451b2f"}],"mirror":{"repository":"mikwiseman/openramble","releaseTag":"models-ef6e64d5"}}"#,
    ),
    (
        "the earlier Mac Voice v3 packaging",
        r#"{"modelID":"openramble-voice-v3-gguf","repository":"mikwiseman/openramble-voice-v3-gguf","revision":"08b5323757a4626772606265d04564639a031084","runtimeVersion":"transcribe.cpp 0.4.1","quantization":"Q4_K_M","license":"CC-BY-4.0","files":[{"path":"parakeet-ultra-Q4_K_M.gguf","byteCount":486280032,"sha256":"08b5323757a4626772606265d04564639a031084501c64d6bc18ad06460eb555"}]}"#,
    ),
    (
        "the earlier desktop Voice v3 packaging",
        r#"{"modelID":"openramble-voice-v3-gguf","repository":"mikwiseman/openramble-voice-v3-gguf","revision":"08b5323757a4626772606265d04564639a031084","runtimeVersion":"transcribe.cpp 0.4.1","quantization":"Q8_0","license":"CC-BY-4.0","files":[{"path":"parakeet-ultra-Q8_0.gguf","byteCount":740363104,"sha256":"c03c207ba30135732e8803715f83fa72142a649637962b540981728ed6ab5bba"}]}"#,
    ),
];

/// The name the server reports for a model: its file name without `.gguf`.
pub fn stem(model_file: &Path) -> String {
    model_file
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_else(|| "unknown".into())
}

/// The published entry for a model file name, and which manifest has it.
pub fn expected(file_name: &str) -> Option<(ManifestFile, &'static str)> {
    MANIFESTS.iter().find_map(|(name, json)| {
        let manifest = Manifest::parse(json).ok()?;
        manifest
            .files
            .into_iter()
            .find(|file| file.path == file_name)
            .map(|file| (file, *name))
    })
}

/// Check a model file's size and SHA-256 against its published entry.
pub fn verify(model_file: &Path) -> Result<String, String> {
    let name = model_file
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    let (entry, manifest) = expected(&name).ok_or_else(|| {
        format!("{name} is not a model that OpenRamble has published, so it cannot be checked")
    })?;
    let size = std::fs::metadata(model_file)
        .map_err(|error| format!("{}: {error}", model_file.display()))?
        .len();
    if size != entry.byte_count as u64 {
        return Err(format!(
            "{name} is {size} bytes; {manifest} says {}",
            entry.byte_count
        ));
    }
    let digest = ramble_model::store::digest_of(model_file)
        .map_err(|error| format!("{}: {error}", model_file.display()))?;
    if digest != entry.sha256 {
        return Err(format!(
            "{name} has SHA-256 {digest}; {manifest} says {}",
            entry.sha256
        ));
    }
    Ok(format!("{size} bytes and SHA-256 match {manifest}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_published_quantizations_are_known() {
        let (v52_q8, source_v52_q8) = expected("openramble-voice-v5.2-Q8_0.gguf").unwrap();
        assert_eq!(v52_q8.byte_count, 1165703108);
        assert_eq!(
            v52_q8.sha256,
            "36073af6314986cbdf0e43a77e2978c8d4a4757d863c61ff67f262df362e7009"
        );
        assert_eq!(source_v52_q8, "the Voice v5.2 Q8_0 manifest");
        let (v52_q4t8, source_v52_q4t8) =
            expected("openramble-voice-v5.2-Q4_plus_top8.gguf").unwrap();
        assert_eq!(v52_q4t8.byte_count, 735786948);
        assert_eq!(
            v52_q4t8.sha256,
            "f828f8ba2a4036ab4a9a8f9434fed1e58067e37605ac17df050fbc685ae81596"
        );
        assert_eq!(source_v52_q4t8, "the Voice v5.2 Q4_plus_top8 manifest");
        let (v5_q8, source_v5_q8) = expected("openramble-voice-v5-Q8_0.gguf").unwrap();
        assert_eq!(v5_q8.byte_count, 894238180);
        assert_eq!(
            v5_q8.sha256,
            "2e016d73aa546beb3577ef8787ddc6978ded961026af7a9e913e9f6b705d05ac"
        );
        assert_eq!(source_v5_q8, "the Voice v5 Q8_0 manifest");
        let (v5_q4c, source_v5_q4c) = expected("openramble-voice-v5-Q4_careful.gguf").unwrap();
        assert_eq!(v5_q4c.byte_count, 489487844);
        assert_eq!(
            v5_q4c.sha256,
            "39a5c29e02fa8f1a49162e4a3d97485912e93b0aeaeeb7e7c5c1420069573fe2"
        );
        assert_eq!(source_v5_q4c, "the Voice v5 Q4_careful manifest");
        let (v5_q4h, source_v5_q4h) = expected("openramble-voice-v5-Q4_plus_heads.gguf").unwrap();
        assert_eq!(v5_q4h.byte_count, 489487844);
        assert_eq!(
            v5_q4h.sha256,
            "c1e8dc0924f70dc02f5415dea425768e016f6bb84c35df73585b6d7382cba0c4"
        );
        assert_eq!(source_v5_q4h, "the Voice v5 Q4_plus_heads manifest");
        let (v4_q4, source_v4_q4) = expected("openramble-voice-v4-Q4_K_M.gguf").unwrap();
        assert_eq!(v4_q4.byte_count, 486_280_128);
        assert_eq!(
            v4_q4.sha256,
            "3240900aabc788f2bce0fa789c3719141a5fc238bc999eb5b89c00d5528e728d"
        );
        assert_eq!(source_v4_q4, "the Voice v4 Q4_K_M manifest");
        let (v4_q8, source_v4_q8) = expected("openramble-voice-v4-Q8_0.gguf").unwrap();
        assert_eq!(v4_q8.byte_count, 740_363_200);
        assert_eq!(
            v4_q8.sha256,
            "171f2b0d783428e93e51ddd9e42a492d9988e72fa7ad77b59d091552675d4c54"
        );
        assert_eq!(source_v4_q8, "the Voice v4 Q8_0 manifest");
        let (v3_q4, source_v3_q4) = expected("openramble-voice-v3-Q4_K_M.gguf").unwrap();
        assert_eq!(v3_q4.byte_count, 486_280_128);
        // The two published files themselves, read back from Hugging Face.
        assert_eq!(
            v3_q4.sha256,
            "ef6e64d593d261ad2110925d0fe08c3b8cce0ea331852c886c4aa8baa2af83d2"
        );
        assert_eq!(source_v3_q4, "the Voice v3 Q4_K_M manifest");
        let (v3_q8, source_v3_q8) = expected("openramble-voice-v3-Q8_0.gguf").unwrap();
        assert_eq!(v3_q8.byte_count, 740_363_200);
        assert_eq!(
            v3_q8.sha256,
            "943aac994d64e06f0af6da8203ca14bd62889ace9f63a8239d769a194b451b2f"
        );
        assert_eq!(source_v3_q8, "the Voice v3 Q8_0 manifest");
        let (legacy_q4, _) = expected("parakeet-ultra-Q4_K_M.gguf").unwrap();
        assert_eq!(legacy_q4.byte_count, 486_280_032);
        let (legacy_q8, _) = expected("parakeet-ultra-Q8_0.gguf").unwrap();
        assert_eq!(legacy_q8.byte_count, 740_363_104);
        assert!(expected("something-else.gguf").is_none());
    }

    #[test]
    fn a_file_that_is_not_the_published_one_fails() {
        let directory = tempfile::tempdir().unwrap();
        let unknown = directory.path().join("mystery.gguf");
        std::fs::write(&unknown, b"x").unwrap();
        assert!(verify(&unknown).unwrap_err().contains("cannot be checked"));

        let short = directory.path().join("parakeet-ultra-Q4_K_M.gguf");
        std::fs::write(&short, b"not a model").unwrap();
        assert!(verify(&short).unwrap_err().contains("is 11 bytes"));
    }

    #[test]
    fn the_reported_name_is_the_file_stem() {
        assert_eq!(
            stem(Path::new("/opt/models/parakeet-ultra-Q8_0.gguf")),
            "parakeet-ultra-Q8_0"
        );
    }
}
