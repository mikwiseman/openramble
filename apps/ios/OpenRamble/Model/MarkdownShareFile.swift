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

    static func write(_ markdown: String, named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "OpenRambleMarkdown", directoryHint: .isDirectory)
        // The file handed over last time holds words that may be deleted by now.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        try Data(markdown.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }
}

extension Take {
    var markdownEntry: MarkdownExport.Entry {
        MarkdownExport.Entry(date: recordedAt, text: text, shaped: shapedText, flags: momentFlags ?? [])
    }
}
