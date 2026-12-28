import DictationCore
import Foundation

/// A version of the current speech model that learned from one person's own
/// dictations, and lies on their Mac beside the standard one.
///
/// Ramble neither makes nor downloads it: `research/daily-teach` puts it here.
/// On a Mac without one nothing of this is shown.
///
/// `Models/Personal/voice.json` names the version in use, and every version
/// has a folder of its own, so a new one never changes a file under a running
/// engine:
///
///     {"base": "<SHA-256 of the standard model file it was made from>",
///      "sha256": "<of its own file>", "byteCount": 894238180}
///     Models/Personal/<the first 12 characters of its sha256>/voice.gguf
public enum PersonalModel: Sendable, Equatable {
    /// There is none on this Mac.
    case none
    case ready(directory: URL)
    /// It was made from another standard model than the one this app ships. Its
    /// words would come from an older Ramble, so it waits to be made again.
    case outdated
    /// Files are there and are not what `voice.json` says.
    case damaged

    /// The folder recognition loads, when there is something to load.
    public var directory: URL? {
        if case let .ready(directory) = self { return directory }
        return nil
    }
}

/// Finds the personal model on the disk and checks it. An actor, because a
/// first look reads the whole file.
public actor PersonalModelFolder {
    private struct Note: Decodable {
        let base: String
        let sha256: String
        let byteCount: Int64
    }

    private static let fileName = "voice.gguf"

    private let root: URL
    private let standard: ModelManifest
    private let verifier = ModelVerifier()
    /// The file whose sum was wrong. It is not read again until it changes.
    private var unlike: ModelReadyMarker.InstalledFile?

    /// - Parameters:
    ///   - models: the folder that holds every model.
    ///   - standard: the model this app ships.
    public init(models: URL, standard: ModelManifest) {
        root = models.appending(path: "Personal", directoryHint: .isDirectory)
        self.standard = standard
    }

    /// Whether this folder is one of the versions here.
    public nonisolated func holds(_ directory: URL) -> Bool {
        directory.standardizedFileURL.deletingLastPathComponent().path == root.standardizedFileURL.path
    }

    public func look() -> PersonalModel {
        // It can be made again from what the person has, like any model here.
        LocalFile.hardenPrivateTree(at: root)
        let noteFile = root.appending(path: "voice.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: noteFile.path) else {
            // A version can reach disk before its note. Keep it visible for deletion,
            // without selecting it or mistaking an unfinished lesson for a version.
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            let versions = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
            for version in versions ?? [] {
                let name = version.lastPathComponent
                guard name.count == 12, name.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                      let info = try? version.resourceValues(forKeys: keys),
                      info.isDirectory == true, info.isSymbolicLink == false else { continue }
                if FileManager.default.fileExists(atPath: version.appending(path: Self.fileName).path) { return .damaged }
            }
            return .none
        }
        // The sum also names the folder, so it has to be a sum and not a path.
        guard let note = try? JSONDecoder().decode(Note.self, from: LocalFile.read(noteFile)),
              note.sha256.count == 64, note.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return .damaged }
        guard standard.files.map({ $0.sha256.lowercased() }) == [note.base.lowercased()] else { return .outdated }
        let directory = root.appending(path: String(note.sha256.prefix(12)), directoryHint: .isDirectory)
        return isWhole(note, in: directory) ? .ready(directory: directory) : .damaged
    }

    /// Size and date tell whether the file is the one that was read in full
    /// before. A new or a changed one is read again, once.
    private func isWhole(_ note: Note, in directory: URL) -> Bool {
        let file = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
        guard let values = try? file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
        ]), values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, Int64(size) == note.byteCount
        else { return false }

        let seen = ModelReadyMarker.InstalledFile(
            path: note.sha256, byteCount: note.byteCount, modifiedAt: values.contentModificationDate
        )
        let marker = directory.appending(path: ".checked.json", directoryHint: .notDirectory)
        if let data = try? LocalFile.read(marker),
           let before = try? JSONDecoder().decode(ModelReadyMarker.InstalledFile.self, from: data), before == seen {
            return true
        }
        guard seen != unlike else { return false }
        let expected = ModelManifest.File(path: Self.fileName, byteCount: note.byteCount, sha256: note.sha256)
        guard (try? verifier.verify(file: expected, at: file)) != nil else {
            unlike = seen
            return false
        }
        // Without the marker the next look reads the file again. Nothing else is lost.
        if let encoded = try? JSONEncoder().encode(seen) {
            try? LocalFile.writeOutOfBackup(encoded, to: marker)
        }
        return true
    }
}
