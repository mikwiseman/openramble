//! The CPU readers' local files, in Mac preference order. The English Q8
//! alternative requires the Mac's separate transcribe.cpp reader.

use ramble_model::store::digest_of;
use ramble_model::{Manifest, ModelState, ModelStore};
use ramble_text::second_ear::{desktop_language, Language};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct File {
    pub language: Language,
    pub name: &'static str,
    pub bytes: u64,
    pub sha256: &'static str,
}

const FILES: [File; 4] = [
    File {
        language: Language::Russian,
        name: "second-ear-Q8_0.gguf",
        bytes: 854_955_648,
        sha256: "50c27e144f7e4b5e8911da9f1a6f7c281ffab7be9f8a5969d5cef380a0853092",
    },
    File {
        language: Language::Russian,
        name: "second-ear-Q4_K.gguf",
        bytes: 471_307_904,
        sha256: "3b61bd280664e5bbb7f4e8cc14b042b89cf1c3b6cbaf6b487fac32fa404cdfd1",
    },
    File {
        language: Language::English,
        name: "second-ear-en-whisper-Q3_K_S.gguf",
        bytes: 971_461_408,
        sha256: "57e6be6c3e037439ce16f7c141b15e0a9033f03d23dd12dd6d4f56ba9fb073a1",
    },
    File {
        language: Language::English,
        name: "second-ear-en-Q3_K_S.gguf",
        bytes: 971_461_408,
        sha256: "9274849f28f7bd3bf2bdef9e1ff19f15118e5f428c128052cabe6071c383a4f6",
    },
];

#[derive(Clone, PartialEq, Eq)]
pub(in crate::dictation) struct Found {
    pub(super) file: File,
    pub path: PathBuf,
    modified: SystemTime,
    lesson: Option<(PathBuf, u64, SystemTime)>,
    #[cfg(unix)]
    identity: (u64, u64, i64, i64),
    #[cfg(windows)]
    created: SystemTime,
}

impl Found {
    fn at(file: File, path: PathBuf) -> Option<Self> {
        #[cfg(unix)]
        use std::os::unix::fs::MetadataExt;
        let info = path.symlink_metadata().ok()?;
        if !info.is_file() || info.len() != file.bytes {
            return None;
        }
        let mut appended = path.as_os_str().to_owned();
        appended.push(".orearlk");
        let lesson = [path.with_extension("orearlk"), PathBuf::from(appended)]
            .into_iter()
            .find_map(|p| {
                let info = p.symlink_metadata().ok()?;
                if !info.is_file() || info.len() == 0 {
                    return None;
                }
                Some((p, info.len(), info.modified().ok()?))
            });
        Some(Self {
            lesson,
            file,
            path,
            modified: info.modified().ok()?,
            #[cfg(unix)]
            identity: (info.dev(), info.ino(), info.ctime(), info.ctime_nsec()),
            #[cfg(windows)]
            created: info.created().ok()?,
        })
    }

    pub fn has_lesson(&self) -> bool {
        self.lesson.is_some()
    }

    pub fn current(&self) -> bool {
        Self::at(self.file, self.path.clone()).as_ref() == Some(self)
    }

    pub fn verified(&self) -> bool {
        self.current()
            && digest_of(&self.path).is_ok_and(|hash| hash == self.file.sha256)
            && self.current()
    }
}

pub(super) fn find(root: &Path, language: Language) -> Option<Found> {
    if let Some((file, store)) = download(root, language) {
        // A store check may hash a whole file. Only the worker should
        // do that on a key press, and it checks the pin before opening.
        if store.layout.ready_marker().is_file() {
            if let Some(found) = Found::at(file, store.engine_directory().join(file.name)) {
                return Some(found);
            }
        }
    }
    let folder = root.join("SecondEar");
    FILES
        .iter()
        .filter(|file| file.language == language)
        .find_map(|file| {
            Found::at(*file, folder.join(file.name))
                .or_else(|| Found::at(*file, root.join(file.name)))
        })
}

/// Search by pinned name and size. The worker verifies the full digest before
/// mapping a new file, including the legacy local alias for the Q3 model.
pub(in crate::dictation) fn find_english_scribe_beside(
    root: &Path,
    engine_dir: Option<&Path>,
) -> Option<Found> {
    if let Some(found) = find(root, Language::English) {
        return Some(found);
    }
    let mut dirs = vec![root.join("SecondEar"), root.to_path_buf()];
    if let Some(dir) = engine_dir {
        dirs.push(dir.to_path_buf());
        if let Some(parent) = dir.parent() {
            dirs.push(parent.to_path_buf());
        }
    }
    for dir in dirs {
        for file in FILES.iter().filter(|f| f.language == Language::English) {
            if let Some(found) = Found::at(*file, dir.join(file.name)) {
                return Some(found);
            }
            if file.name == "second-ear-en-Q3_K_S.gguf" {
                if let Some(found) = Found::at(*file, dir.join("cohere2-q3s.gguf")) {
                    return Some(found);
                }
            }
        }
    }
    None
}

const LANGUAGES: [(&str, Language, &str); 2] = [
    (
        "ru",
        Language::Russian,
        include_str!(concat!(
            env!("OUT_DIR"),
            "/second-ear-russian-manifest.json"
        )),
    ),
    (
        "en",
        Language::English,
        include_str!(concat!(
            env!("OUT_DIR"),
            "/second-ear-english-manifest.json"
        )),
    ),
];

pub(super) fn possible() -> bool {
    crate::adapters::memory::fits_second_reader()
        && std::thread::available_parallelism().is_ok_and(|n| n.get() >= super::THREADS)
}

fn published(language: Language, json: &str) -> Option<(File, Manifest)> {
    if json.is_empty() {
        return None;
    }
    let manifest = Manifest::parse(json).ok()?;
    let [one] = manifest.files.as_slice() else {
        return None;
    };
    let file = FILES.iter().find(|f| {
        f.language == language
            && f.name == one.path
            && f.bytes == one.byte_count as u64
            && f.sha256 == one.sha256
    })?;
    // Publishing an extra model must never promote over the ordinary
    // recognizer or the files that Voice Lock needs.
    use crate::dictation::{CPU_MANIFEST, PREVIOUS_CPU_MANIFEST, SPEAKER_MANIFEST};
    for primary in [CPU_MANIFEST, PREVIOUS_CPU_MANIFEST, SPEAKER_MANIFEST] {
        let primary = Manifest::parse(primary).ok()?;
        if manifest.model_id.eq_ignore_ascii_case(&primary.model_id) {
            return None;
        }
    }
    Some((*file, manifest))
}

fn download(root: &Path, language: Language) -> Option<(File, ModelStore)> {
    let (_, _, json) = LANGUAGES.iter().find(|(_, lang, _)| *lang == language)?;
    let (file, manifest) = published(language, json)?;
    Some((file, ModelStore::new(manifest, root)))
}

fn known(code: &str, languages: &[String]) -> bool {
    languages.iter().any(|tag| {
        tag.split(['-', '_'])
            .next()
            .is_some_and(|base| base.eq_ignore_ascii_case(code))
    })
}

fn spoken<'a>(language: Language, recent: impl Iterator<Item = &'a str>) -> bool {
    recent
        .take(50)
        .filter(|text| desktop_language(text) == Some(language))
        .take(5)
        .count()
        == 5
}

/// Only these flags and sizes cross into the page. No history or paths.
#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SecondEarModel {
    language: &'static str,
    ready: bool,
    damaged: bool,
    offered: bool,
    download_bytes: u64,
}

impl super::Dictation {
    pub fn second_models(&self) -> Vec<SecondEarModel> {
        if !possible() {
            return vec![];
        }
        let root = &self.store.layout.root;
        let mut history = None;
        let mut reports = Vec::new();
        for (code, language, _) in LANGUAGES {
            let found = find(root, language);
            let store = download(root, language);
            let damaged = self.second.slot.lock().ok().is_some_and(|slot| {
                slot.cached
                    .as_ref()
                    .is_some_and(|c| Some(&c.found) == found.as_ref() && !c.verified)
            }) || (found.is_none()
                && store
                    .as_ref()
                    .is_some_and(|(_, store)| matches!(store.state(), ModelState::NeedsRepair(_))));
            let ready = found.is_some() && !damaged;
            let mut offered = false;
            if !ready && !damaged {
                if store.is_none() {
                    continue;
                }
                // Only a public offer ever needs to look at past dictations.
                let recent = history.get_or_insert_with(|| self.rows());
                let used = spoken(
                    language,
                    recent
                        .iter()
                        .filter(|(_, held)| !held)
                        .map(|(row, _)| row.text.as_str()),
                );
                if !used && !known(code, &crate::l10n::system_languages()) {
                    continue;
                }
                offered = used && self.preferences.get().checks_words_twice;
            }
            reports.push(SecondEarModel {
                language: code,
                ready,
                damaged,
                offered,
                download_bytes: store.map_or(0, |(file, _)| file.bytes),
            });
        }
        reports
    }

    pub fn second_download(&self, code: &str) -> Option<ModelStore> {
        if !possible() {
            return None;
        }
        let (_, language, _) = LANGUAGES.iter().find(|(id, _, _)| *id == code)?;
        download(&self.store.layout.root, *language).map(|(_, store)| store)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_private_or_unpinned_download_even_on_an_eligible_computer() {
        for (_, language, _) in LANGUAGES {
            assert!(published(language, "").is_none());
            assert!(published(language, include_str!("../../../model-manifest.json")).is_none());
        }
        let mut manifest = Manifest::parse(include_str!("../../../model-manifest.json")).unwrap();
        let file = FILES[0];
        manifest.files[0] = ramble_model::ManifestFile {
            path: file.name.into(),
            sha256: file.sha256.into(),
            byte_count: file.bytes as i64,
        };
        let accepted = |m: &Manifest| {
            published(Language::Russian, &serde_json::to_string(m).unwrap()).is_some()
        };
        assert!(
            !accepted(&manifest),
            "the speech model's folder is reserved"
        );
        manifest.model_id = "test-ear".into();
        assert!(accepted(&manifest));
        manifest.files[0].byte_count -= 1;
        assert!(!accepted(&manifest));
        manifest.files[0].byte_count += 1;
        manifest.files[0].sha256 = "0".repeat(64);
        assert!(!accepted(&manifest));
    }

    #[test]
    fn placeholder_manifests_are_never_offered_or_requested() {
        for (_, language, bundled) in LANGUAGES {
            assert!(
                published(language, bundled).is_none(),
                "bundled placeholder manifest must not be treated as published"
            );
        }

        let mut manifest = Manifest::parse(include_str!("../../../model-manifest.json")).unwrap();
        let file = FILES[0];
        manifest.model_id = "second-ear-russian-gigaam-q8".into();
        manifest.files[0] = ramble_model::ManifestFile {
            path: file.name.into(),
            sha256: file.sha256.into(),
            byte_count: file.bytes as i64,
        };
        let accepted = |m: &Manifest| {
            published(Language::Russian, &serde_json::to_string(m).unwrap()).is_some()
        };
        assert!(accepted(&manifest));

        let mut flagged = manifest.clone();
        flagged.is_placeholder = true;
        assert!(!accepted(&flagged));

        let mut placeholder_repo = manifest.clone();
        placeholder_repo.repository = "PLACEHOLDER/openramble-second-ear-russian".into();
        assert!(!accepted(&placeholder_repo));

        let mut zero_revision = manifest;
        zero_revision.revision = Manifest::PLACEHOLDER_REVISION.into();
        assert!(!accepted(&zero_revision));
    }

    /// Nothing is offered for download yet, and what lies on the computer is
    /// used all the same.
    #[test]
    fn a_helper_that_is_already_there_is_found_without_a_download() {
        let root = std::env::temp_dir().join(format!("ramble-helpers-{}", std::process::id()));
        let folder = root.join("SecondEar");
        std::fs::create_dir_all(&folder).unwrap();
        for language in [Language::Russian, Language::English] {
            assert!(download(&root, language).is_none());
            assert!(find(&root, language).is_none());
            for file in FILES.iter().filter(|file| file.language == language) {
                for path in [folder.join(file.name), root.join(file.name)] {
                    // Only the length is looked at here, the digest before opening.
                    std::fs::File::create(&path)
                        .and_then(|made| made.set_len(file.bytes))
                        .unwrap();
                    let found = find(&root, language).map(|found| found.path);
                    std::fs::remove_file(&path).unwrap();
                    assert_eq!(found.as_deref(), Some(path.as_path()));
                }
            }
        }
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn at_least_five_of_the_last_fifty_or_a_matching_system_language() {
        assert!(known("ru", &["RU_ru".into()]));
        assert!(known("en", &["en-GB".into()]));
        assert!(!known("en", &["eng".into(), "fr".into()]));
        let recent =
            |other| std::iter::repeat_n("bonjour", other).chain(std::iter::repeat_n("сегодня", 5));
        assert!(spoken(Language::Russian, recent(45)));
        assert!(!spoken(Language::Russian, recent(46)));
        assert!(!spoken(Language::English, recent(0)));
        assert!(spoken(
            Language::English,
            std::iter::repeat_n("we met the doctor", 5)
        ));
    }

    #[test]
    fn file_pins_are_the_mac_cpu_readers_pins() {
        for file in FILES {
            let source = match file.language {
                Language::Russian => include_str!(
                    "../../../../../../Packages/LocalASR/Sources/LocalASR/OreSecondEar.swift"
                ),
                Language::English => include_str!(
                    "../../../../../../Packages/LocalASR/Sources/LocalASR/CohereSecondEar.swift"
                ),
            };
            let source = source.replace('_', "");
            let entry = source
                .split_once(&file.name.replace('_', ""))
                .unwrap()
                .1
                .split_once(')')
                .unwrap()
                .0;
            assert!(entry.contains(&file.bytes.to_string()) && entry.contains(file.sha256));
        }
    }

    #[test]
    fn no_reuse_after_the_same_size_file_is_replaced() {
        let path = std::env::temp_dir().join(format!("second-ear-{}-test", std::process::id()));
        std::fs::create_dir_all(&path).unwrap();
        let file = File {
            bytes: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            ..FILES[0]
        };
        let name = path.join(file.name);
        std::fs::write(&name, "abc").unwrap();
        let found = Found::at(file, name.clone()).unwrap();
        assert!(found.verified());
        std::fs::write(path.join("new"), "xyz").unwrap();
        std::fs::rename(path.join("new"), &name).unwrap();
        let other = Found::at(file, name.clone()).unwrap();
        assert!(!other.verified());
        #[cfg(unix)]
        {
            assert!(!found.current());
            std::os::unix::fs::symlink(&name, path.join("link")).unwrap();
            assert!(Found::at(file, path.join("link")).is_none());
        }
        std::fs::remove_dir_all(path).unwrap();
    }
}
