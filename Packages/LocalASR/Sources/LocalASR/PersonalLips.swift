import DictationCore
import Foundation

/// What a lesson taught the lip reader about one person, if there is such a thing on this Mac.
///
/// `ramble-lessons --lips` writes it into `Models/PersonalLips`, beside the reader's own folder. `lips.json` there names the part in use, and
/// every part has a folder of its own, so a new one never changes a file under a running engine:
///
///     {"base": "<the reader it belongs to>", "sha256": "<of its own file>", "byteCount": 19074944}
///     Models/PersonalLips/<the first 12 characters of its sha256>/lips.gguf
///
/// Without it the reader reads as everybody has it. See docs/lip-lessons.md.
public struct PersonalLips: Sendable, Equatable {
    private struct Note: Decodable {
        let sha256: String
        let byteCount: Int64
    }

    /// A part that `lips.json` names. Whether its file is whole is not known yet.
    struct Part: Equatable, Sendable {
        let file: URL
        let sha256: String
        let byteCount: Int64

        /// Reads the whole file, some 19 MB.
        func isWhole() -> Bool {
            let expected = ModelManifest.File(path: "lips.gguf", byteCount: byteCount, sha256: sha256)
            return (try? ModelVerifier().verify(file: expected, at: file)) != nil
        }
    }

    public let root: URL

    /// - Parameter reader: `Models/LipReader/lips.gguf`, or `Models/<model>/<revision>/<repository>/lips.gguf` where Ramble downloaded it.
    public init(beside reader: LipReadingPolicy.LocalModelPath) {
        let folder = URL(filePath: reader.path, directoryHint: .notDirectory).deletingLastPathComponent()
        // A lesson must outlive the download, which goes with everything in its folder.
        let revision = folder.deletingLastPathComponent().lastPathComponent
        let isDownloaded = revision.count == 40 && revision.allSatisfy(\.isHexDigit)
        let own = isDownloaded ? folder.deletingLastPathComponent().deletingLastPathComponent() : folder
        root = own.deletingLastPathComponent().appending(path: "PersonalLips", directoryHint: .isDirectory)
    }

    /// The part in use. Cheap enough to be asked at every dictation.
    func part() -> Part? {
        guard let data = try? LocalFile.read(root.appending(path: "lips.json", directoryHint: .notDirectory)),
              let note = try? JSONDecoder().decode(Note.self, from: data),
              // The sum also names the folder, so it has to be a sum and not a path.
              note.sha256.count == 64, note.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let file = root.appending(path: String(note.sha256.prefix(12)), directoryHint: .isDirectory)
            .appending(path: "lips.gguf", directoryHint: .notDirectory)
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else { return nil }
        return Part(file: file, sha256: note.sha256, byteCount: note.byteCount)
    }
}
