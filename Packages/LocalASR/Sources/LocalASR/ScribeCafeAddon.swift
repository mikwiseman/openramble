import DictationCore
import Foundation

/// Optional English café `ORLORA01` sidecar (`second-ear-en-cafe.orlora`) beside
/// Cohere Scribe (`second-ear-en-Q3_K_S.gguf`).
public enum ScribeCafeAddon {
    public static let fileName = ScribeCafeAddonPolicy.fileName

    public static func sidecarURL(beside modelFile: URL) -> URL {
        modelFile.deletingLastPathComponent().appending(path: fileName, directoryHint: .notDirectory)
    }

    /// Sidecar paths probed beside `modelFile`: the dedicated café sidecar
    /// `second-ear-en-cafe.orlora` first, followed by `<file>.orlora` and
    /// `<stem>.orlora` (matching `ore_addon_probe_beside`).
    public static func candidateURLs(beside modelFile: URL) -> [URL] {
        var urls: [URL] = [
            sidecarURL(beside: modelFile),
            URL(fileURLWithPath: modelFile.path + ".orlora"),
        ]
        if modelFile.pathExtension.lowercased() == "gguf" {
            urls.append(modelFile.deletingPathExtension().appendingPathExtension("orlora"))
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// Whether `path` inside a `ModelStore` `engine/` folder is an optional
    /// English café `.orlora` sidecar beside a `second-ear-en*.gguf` base model.
    public static func isOptionalSidecar(path: String, expectedFiles: Set<String>) -> Bool {
        guard path == fileName, !expectedFiles.contains(path) else { return false }
        return expectedFiles.contains {
            $0.hasPrefix("second-ear-en") && $0.lowercased().hasSuffix(".gguf")
        }
    }

    /// Removes any existing café `.orlora` sidecar files beside `modelFile`.
    @discardableResult
    public static func removeSidecars(beside modelFile: URL, fileManager: FileManager = .default) throws -> Int {
        var removed = 0
        for url in candidateURLs(beside: modelFile) where fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
            removed += 1
        }
        return removed
    }
}
