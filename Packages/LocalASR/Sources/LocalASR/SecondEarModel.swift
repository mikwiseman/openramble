import DictationCore
import Foundation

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

    /// Every one that Ramble can read. Giving one a public address takes no
    /// code: its manifest, `second-ear-russian-manifest.json` for one, is put
    /// beside the others.
    public static func all() -> [SecondEarModel] {
        var models = [
            SecondEarModel(language: .russian, files: OreSecondEar.published, manifest: manifest(for: .russian)),
        ]
        #if os(macOS)
        let english = CohereSecondEar.readable
        if !english.isEmpty {
            models.append(.init(language: .english, files: english, manifest: manifest(for: .english)))
        }
        #endif
        return models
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

    /// Whether this Mac can have one at all. The recognizer that writes, this
    /// one and the person's own apps have to fit side by side, and an Intel
    /// Mac would need longer than anybody waits.
    public static func isPossible(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        #if arch(arm64)
        memory >= 16 << 30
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
