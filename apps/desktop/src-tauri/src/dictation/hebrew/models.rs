//! Optional files are installed by hand. Verify the very file opened, even
//! when the folder also holds the regular model. No installer or URL here.
use super::super::{Dictation, Engine};
use ramble_engine::LanguageDetector;
use ramble_model::{store::digest_of, Manifest, ModelStore};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

const MANIFEST: &str = include_str!(
    "../../../../../../Packages/LocalASR/Sources/LocalASR/Resources/hebrew-model-manifest.json"
);
const DETECTOR: &str = "lid-ecapa-voxlingua107.int8.onnx";

#[derive(Clone, PartialEq, Eq)]
struct File {
    path: PathBuf,
    bytes: u64,
    modified: SystemTime,
    #[cfg(unix)]
    identity: (u64, u64, i64, i64),
    #[cfg(windows)]
    created: SystemTime,
}

impl File {
    fn at(path: PathBuf, bytes: u64) -> Option<Self> {
        #[cfg(unix)]
        use std::os::unix::fs::MetadataExt;
        let info = path.symlink_metadata().ok()?;
        if !info.is_file() || info.len() != bytes {
            return None;
        }
        Some(Self {
            path,
            bytes,
            modified: info.modified().ok()?,
            #[cfg(unix)]
            identity: (info.dev(), info.ino(), info.ctime(), info.ctime_nsec()),
            #[cfg(windows)]
            created: info.created().ok()?,
        })
    }

    fn current(&self) -> bool {
        Self::at(self.path.clone(), self.bytes).as_ref() == Some(self)
    }
}

#[derive(Clone, PartialEq, Eq)]
pub(super) struct Files {
    model: File,
    digest: String,
    detector: Option<File>,
}

impl Files {
    pub fn find(root: &Path, automatic: bool) -> Option<Self> {
        let store = ModelStore::new(Manifest::parse(MANIFEST).ok()?, root);
        let [one] = store.manifest.files.as_slice() else {
            return None;
        };
        let bytes = u64::try_from(one.byte_count).ok()?;
        let model = File::at(root.join("hebrew-q8.gguf"), bytes)
            .or_else(|| File::at(root.join(&one.path), bytes))
            .or_else(|| File::at(store.engine_directory().join(&one.path), bytes))?;
        let detector = if automatic {
            Some(File::at(
                root.join(DETECTOR),
                LanguageDetector::BYTES as u64,
            )?)
        } else {
            None
        };
        Some(Self {
            model,
            digest: one.sha256.clone(),
            detector,
        })
    }

    pub fn current(&self) -> bool {
        self.model.current() && self.detector.as_ref().is_none_or(File::current)
    }

    // Only the capture worker ever waits for verification. A late Hebrew
    // recognition owns a separate session lock, never this cache.
    pub fn load(self, cache: &Mutex<Option<Ready>>) -> Option<Ready> {
        let mut held = cache.lock().ok()?;
        if let Some(ready) = held.as_ref().filter(|r| r.files == self && self.current()) {
            return Some(ready.clone());
        }
        *held = None;
        if !self.current() || digest_of(&self.model.path).ok()? != self.digest {
            return None;
        }
        let engine = Dictation::for_dictation(Engine::load_file(&self.model.path, 2).ok()?);
        let detector = if let Some(file) = &self.detector {
            let mut data = Vec::new();
            std::fs::File::open(&file.path)
                .ok()?
                .take(file.bytes + 1)
                .read_to_end(&mut data)
                .ok()?;
            Some(Arc::new(Mutex::new(LanguageDetector::open(&data)?)))
        } else {
            None
        };
        if !self.current() {
            return None;
        }
        let ready = Ready {
            files: self,
            engine: Arc::new(Mutex::new(engine)),
            detector,
        };
        *held = Some(ready.clone());
        Some(ready)
    }
}

#[derive(Clone)]
pub(super) struct Ready {
    pub files: Files,
    pub engine: Arc<Mutex<Engine>>,
    pub detector: Option<Arc<Mutex<LanguageDetector>>>,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn missing_incomplete_or_replaced_files_are_never_ready() {
        let root = std::env::temp_dir().join(format!("openramble-optional-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let model = root.join("hebrew-q8.gguf");
        std::fs::write(&model, [0; 8]).unwrap();
        for automatic in [false, true] {
            assert!(Files::find(&root, automatic).is_none());
        }
        let files = Files {
            model: File::at(model.clone(), 8).unwrap(),
            digest: String::new(),
            detector: None,
        };
        assert!(files.current());
        assert!(files.clone().load(&Mutex::default()).is_none());
        std::fs::write(&model, [0; 9]).unwrap();
        assert!(!files.current());
        std::fs::remove_file(&model).unwrap();
        assert!(!files.current());
        std::fs::remove_dir(&root).unwrap();
    }
}
