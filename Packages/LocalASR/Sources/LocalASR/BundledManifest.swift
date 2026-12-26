import DictationCore
import Foundation

extension ModelManifest {
    /// Manifest compiled into the application.
    ///
    /// This is the root of trust for the entire installation: file names, their sizes and control
    /// the amounts come from here, and the application signature excludes substitution.
    public static func bundled() throws -> ModelManifest {
        #if os(iOS)
        return try bundledIOS()
        #else
        guard let url = Bundle.module.url(forResource: "model-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
        #endif
    }

    /// Mobile (`Q4_plus_heads`) manifest bundled for iOS.
    public static func bundledIOS() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "model-manifest-ios", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The model the current one replaced, kept in use on devices that still
    /// hold it until the current model verifies. `nil` when a release has no
    /// predecessor to honor.
    public static func bundledPrevious() throws -> ModelManifest? {
        #if os(iOS)
        return try bundledPreviousIOS().first
        #else
        guard let url = Bundle.module.url(forResource: "previous-model-manifest", withExtension: "json") else {
            return nil
        }
        return try decode(from: LocalFile.read(url))
        #endif
    }

    /// Honor an existing 5.2 preview or an older 4 or 3 installation
    /// offline until the current mobile model opens successfully.
    public static func bundledPreviousIOS() throws -> [ModelManifest] {
        guard let url = Bundle.module.url(forResource: "previous-model-manifest-ios", withExtension: "json") else {
            return []
        }
        return try decodeList(from: LocalFile.read(url))
    }

    /// All predecessor manifests for the current platform, ordered newest-first.
    public static func bundledPreviousList() throws -> [ModelManifest] {
        #if os(iOS)
        return try bundledPreviousIOS()
        #else
        return try bundledPrevious().map { [$0] } ?? []
        #endif
    }

    /// Earlier packaging of OpenRamble Voice v3 (bit-for-bit identical tensor
    /// weights, shipped in 0.52.0–0.53.2 before Hugging Face publication
    /// renamed the GGUF header metadata). Macs that already hold this verified
    /// copy stay ready without re-downloading 486 MB.
    public static func bundledEquivalentCurrent() throws -> ModelManifest? {
        let current = try bundled()
        let legacyRevision = "08b5323757a4626772606265d04564639a031084"
        guard current.modelID == "openramble-voice-v3-gguf", current.revision != legacyRevision else {
            return nil
        }
        return ModelManifest(
            modelID: "openramble-voice-v3-gguf",
            repository: "mikwiseman/openramble-voice-v3-gguf",
            revision: legacyRevision,
            runtimeVersion: "transcribe.cpp 0.4.1",
            quantization: "Q4_K_M",
            license: "CC-BY-4.0",
            files: [
                .init(
                    path: "parakeet-ultra-Q4_K_M.gguf",
                    byteCount: 486_280_032,
                    sha256: "08b5323757a4626772606265d04564639a031084501c64d6bc18ad06460eb555"
                ),
            ],
            mirror: .init(repository: "mikwiseman/openramble", releaseTag: "models-08b53237")
        )
    }

    /// The optional Hebrew model; see `HebrewModelRule` for who is offered it.
    public static func bundledHebrew() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "hebrew-model-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The optional teacher of "Learn my voice". It writes nothing the person
    /// reads: it only says what was said in the dictations a lesson uses.
    public static func bundledLessonTeacher() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "lesson-teacher-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// Public clips of other people, which keep a lesson from spoiling every
    /// other voice. `nil` as long as a release has no such pack.
    public static func bundledLessonCompany() throws -> ModelManifest? {
        guard let url = Bundle.module.url(forResource: "lesson-company-manifest", withExtension: "json") else {
            return nil
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The optional 14 MB on-device speaker diarization CoreML bundle
    /// (`pyannote_segmentation` + `wespeaker_v2`).
    public static func bundledDiarization() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "diarization-model-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }
}
