import DictationCore
import Foundation

/// The mouth reader that learned one person's mouth, on a Mac that has one.
///
/// Ramble neither makes it nor says a word about it. It lies among the lip sums,
/// so "Forget" and "Delete all" take it along, and its name says from which
/// `mouth.eyes` it was made:
///
///     LipSums/own-<the first 12 characters of that file's SHA-256>.eyes
///
/// It learned through the Mac's own camera. Through another camera, or beside
/// another reader, the shared one does the work.
public enum OwnEyes {
    public static func file(
        in folder: URL, madeFrom shared: LipReadingPolicy.LocalModelPath, isMacsOwnCamera: () -> Bool
    ) -> LipReadingPolicy.LocalModelPath? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard names.contains(where: { $0.hasPrefix("own-") && $0.hasSuffix(".eyes") }), isMacsOwnCamera(),
              let base = try? ModelVerifier().sha256(of: URL(filePath: shared.path), path: OreAdapter.eyesModelFilename)
        else { return nil }
        let name = "own-\(base.prefix(12)).eyes"
        guard names.contains(name) else { return nil }
        let url = folder.appending(path: name)
        LocalFile.hardenPrivateFile(at: url)
        LocalFile.hardenPrivateFile(at: URL(fileURLWithPath: url.path + ".e1"))
        return .init(url.path)
    }
}
