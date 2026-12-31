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

    /// Mobile (`Q4_careful`) manifest bundled for iOS: Voice 5.1 in the format and
    /// size of `Q4_plus_heads`, each rounding error carried into the weights beside it.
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

    /// Honor an existing `Q4_plus_heads` file, a 5.2 preview or an older 4 or 3 installation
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

    /// The optional teacher of "Learn from my dictations". It writes nothing the person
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

    /// The optional 31 MB voice cleaner (`wesep-cleaner-8bit.bin`).
    public static func bundledVoiceCleaner() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "voice-cleaner-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The optional 12 MB camera lip-reading bundle (`mouth.eyes`,
    /// `mouth-i8.orhint`, `mouth.ormine`, `ore_sync.bin`).
    public static func bundledLips() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "lips-model-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The optional 430 MB lip reader, FLARE by Jing-Xuan Zhang and others.
    public static func bundledLipReader() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "lip-reader-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The optional 12 MB that let the English model see the lips (`sees.ormouth`).
    public static func bundledSeeingLayers() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "seeing-layers-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }

    /// The optional second recognizer manifest for `language`.
    public static func bundledSecondEar(for language: SecondEar.Language) throws -> ModelManifest {
        guard let url = Bundle.module.url(
            forResource: "second-ear-\(language.rawValue)-manifest",
            withExtension: "json"
        ) else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }
}

extension ModelManifest {
    /// Another second recognizer for Russian (`TheWhisperEar`).
    public static func bundledTheWhisper() throws -> ModelManifest {
        guard let url = Bundle.module.url(forResource: "second-ear-russian-thewhisper-manifest", withExtension: "json") else {
            throw ModelManifestError.resourceMissing
        }
        return try decode(from: LocalFile.read(url))
    }
}

/// Bundled manifests and release validation for the downloadable voice-pack items.
public enum VoicePackManifests {
    public enum ReleaseValidationError: Error, Sendable, Equatable {
        case missingItems([VoiceBundleItem])
        case placeholderManifests([VoiceBundleItem])
        case unreachableFile(item: VoiceBundleItem, path: String)
        /// It has an address, but no version was meant to offer it yet.
        case offeredTooEarly([VoiceBundleItem])
    }

    /// What people can download in this version. Every other item keeps its
    /// placeholder, and the app names it nowhere.
    public static let published: Set<VoiceBundleItem> = [.englishHelper, .russianHelper, .otherRussianHelper, .lipReader, .seeingLayers]

    public static func bundled(for item: VoiceBundleItem) throws -> ModelManifest {
        switch item {
        case .cleaner: try ModelManifest.bundledVoiceCleaner()
        case .englishHelper: try ModelManifest.bundledSecondEar(for: .english)
        case .russianHelper: try ModelManifest.bundledSecondEar(for: .russian)
        case .otherRussianHelper: try ModelManifest.bundledTheWhisper()
        case .lips: try ModelManifest.bundledLips()
        case .lipReader: try ModelManifest.bundledLipReader()
        case .seeingLayers: try ModelManifest.bundledSeeingLayers()
        }
    }

    public static func allBundled() throws -> [VoiceBundleItem: ModelManifest] {
        var result: [VoiceBundleItem: ModelManifest] = [:]
        for item in VoiceBundleItem.allCases {
            result[item] = try bundled(for: item)
        }
        return result
    }

    /// Returns every voice-pack item whose bundled manifest still holds
    /// placeholder addresses or checksums.
    public static func placeholderItems(
        in manifests: [VoiceBundleItem: ModelManifest]
    ) -> [VoiceBundleItem] {
        VoiceBundleItem.allCases.filter { manifests[$0]?.hasPlaceholderAddress == true }
    }

    /// Validates that every published item carries a real address and SHA-256
    /// checksums approved by `ModelDownloadPolicy`, and that nothing else does.
    public static func validateForRelease(
        _ manifests: [VoiceBundleItem: ModelManifest],
        published: Set<VoiceBundleItem> = VoicePackManifests.published,
        policy: ModelDownloadPolicy = ModelDownloadPolicy()
    ) throws {
        let missing = VoiceBundleItem.allCases.filter { manifests[$0] == nil }
        if !missing.isEmpty {
            throw ReleaseValidationError.missingItems(missing)
        }
        let placeholders = placeholderItems(in: manifests)
        let lacking = placeholders.filter(published.contains)
        if !lacking.isEmpty {
            throw ReleaseValidationError.placeholderManifests(lacking)
        }
        let early = VoiceBundleItem.allCases.filter { !published.contains($0) && !placeholders.contains($0) }
        if !early.isEmpty {
            throw ReleaseValidationError.offeredTooEarly(early)
        }
        for item in VoiceBundleItem.allCases where published.contains(item) {
            guard let manifest = manifests[item] else { continue }
            for file in manifest.files {
                let urls = manifest.downloadURLs(for: file)
                guard !urls.isEmpty, urls.allSatisfy({ policy.allows($0) }) else {
                    throw ReleaseValidationError.unreachableFile(item: item, path: file.path)
                }
            }
        }
    }

    public static func requireReleaseAddresses() throws {
        try validateForRelease(try allBundled())
    }
}
