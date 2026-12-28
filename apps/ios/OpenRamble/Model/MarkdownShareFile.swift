import DictationCore
import Foundation

/// Dictations as a Markdown file for the share sheet. Where it goes from
/// there is the person's choice.
enum MarkdownShareFile {
    /// Where an earlier version put copies before a folder was chosen: inside
    /// the app, where nobody can open them. "Delete all" takes them too.
    static var oldVault: URL {
        URL.documentsDirectory.appending(path: "OpenRambleVault", directoryHint: .isDirectory)
    }

    static var defaultExportRoot: URL {
        FileManager.default.temporaryDirectory
            .appending(path: "OpenRambleMarkdown", directoryHint: .isDirectory)
    }

    static func write(_ markdown: String, named name: String, in folder: URL = defaultExportRoot) throws -> URL {
        // The file handed over last time holds words that may be deleted by now.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        try Data(markdown.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    /// True when a staged Markdown export sits here, or the folder cannot be read.
    static func hasExports(in folder: URL = defaultExportRoot) -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return false }
        guard let items = try? manager.contentsOfDirectory(atPath: folder.path) else { return true }
        return !items.isEmpty
    }

    /// Removes every staged Markdown export inside `folder`. Throws if `folder`
    /// cannot be read or any file stays.
    static func removeAllExports(in folder: URL = defaultExportRoot) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return }
        let names = try manager.contentsOfDirectory(atPath: folder.path)
        var failure: (any Error)?
        for name in names {
            do {
                try manager.removeItem(at: folder.appending(path: name))
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
        try manager.removeItem(at: folder)
    }
}

extension Take {
    var markdownEntry: MarkdownExport.Entry {
        MarkdownExport.Entry(date: recordedAt, text: text, shaped: shapedText, flags: momentFlags ?? [])
    }
}
