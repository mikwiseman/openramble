import Darwin
import DictationCore
import Foundation

/// A replacement can keep the size and modification date of its predecessor.
/// The file number catches a swap, the change time an edit in place. Not the
/// volume's number: that one can differ after every start of the Mac.
public struct SecondEarFileStamp: Codable, Equatable, Sendable {
    let byteCount: Int64
    private let number: ino_t
    private let changed: Int
    private let nanoseconds: Int

    /// File number for legacy 0.70.3 `.ready.json` markers that stored no full stamp.
    var fileNumber: UInt64 { UInt64(number) }

    public init?(of url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        byteCount = info.st_size
        number = info.st_ino
        changed = info.st_ctimespec.tv_sec
        nanoseconds = info.st_ctimespec.tv_nsec
    }
}

/// A second recognizer that Ramble can have for one language, beside the one
/// that writes: its files, where they come from and which Mac has room for it.
///
/// It is an addition. Without it a dictation is what it always was.
public struct SecondEarModel: Sendable, Equatable {
    public let language: SecondEar.Language
    /// The files it was measured with, the best first. One of them is enough.
    public let files: [ModelManifest.File]
    /// What Ramble downloads, or nothing as long as the model has no public
    /// address. Until then only a Mac on which somebody has put one of `files`
    /// into `Models/SecondEar` has it, and nobody is offered it.
    public let manifest: ModelManifest?

    public init(language: SecondEar.Language, files: [ModelManifest.File], manifest: ModelManifest?) {
        self.language = language
        self.files = files
        self.manifest = manifest
    }

    /// Whether the bundled or supplied manifest has real published addresses
    /// ready to download (not a placeholder).
    public var canDownload: Bool {
        manifest.map { !$0.hasPlaceholderAddress } ?? false
    }

    /// Every one that Ramble can read. Giving one a public address takes no
    /// code: its manifest, `second-ear-russian-manifest.json` for one, is put
    /// beside the others.
    ///
    /// - Parameter russian: which of the two for Russian. There is only one at a time.
    public static func all(russian: VoiceBundleItem = .russianHelper) -> [SecondEarModel] {
        var models = [
            SecondEarModel(language: .russian, files: OreSecondEar.published, manifest: manifest(for: .russian)),
        ]
        #if os(macOS)
        if russian == .otherRussianHelper {
            models = [.init(language: .russian, files: TheWhisperEar.published, manifest: try? .bundledTheWhisper())]
        }
        let english = CohereSecondEar.readable
        if !english.isEmpty {
            models.append(.init(language: .english, files: english, manifest: manifest(for: .english)))
        }
        #endif
        return models
    }

    /// Whether this app can read `TheWhisperEar`'s file: on Apple silicon, built with
    /// transcribe.cpp.
    public static var readsTheWhisper: Bool {
        #if os(macOS)
        !TheWhisperEar.published.isEmpty
        #else
        false
        #endif
    }

    /// The primary GGUF file in `manifest`, ignoring companion sidecars such as
    /// `<stem>.orearlk` that the engine loads beside it automatically.
    public static func primaryModelFile(in manifest: ModelManifest) -> ModelManifest.File? {
        manifest.files.first { $0.path.lowercased().hasSuffix(".gguf") } ?? manifest.files.first
    }

    private static func manifest(for language: SecondEar.Language) -> ModelManifest? {
        Bundle.module.url(forResource: "second-ear-\(language.rawValue)-manifest", withExtension: "json")
            .flatMap { try? LocalFile.read($0) }
            .flatMap { try? ModelManifest.decode(from: $0) }
    }

    /// The file that somebody has put on this Mac by hand.
    public func placedFile(inModels models: URL) -> URL? {
        OreSecondEar.file(inModels: models, published: files)
    }

    /// 16 GB.
    static let leastMemory: UInt64 = 16 << 30

    /// Whether this Mac can have one at all. The recognizer that writes, this
    /// one and the person's own apps have to fit side by side, and an Intel
    /// Mac would need longer than anybody waits.
    public static func isPossible(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        #if arch(arm64)
        memory >= leastMemory
        #else
        false
        #endif
    }

    /// Whether two of them may stay open. With less memory the one that is
    /// asked sends the other to rest.
    public static func mayStayOpenTogether(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        memory >= 24 << 30
    }
}
