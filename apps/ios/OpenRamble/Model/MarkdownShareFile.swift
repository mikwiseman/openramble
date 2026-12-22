import DictationCore
import Foundation

/// Strictly local Markdown vault / Files folder exporter backed by `MarkdownVaultWriter`.
/// Automatically bypassed whenever `GhostModePolicy` is active.
enum MarkdownVaultExporter {
    static let enabledKey = "markdownVaultAutoExportEnabled"
    static let layoutKey = "markdownVaultLayout"
    static let wikilinksKey = "markdownVaultObsidianWikilinks"
    static let bookmarkKey = "markdownVaultFolderBookmark"
    static let folderNameKey = "markdownVaultFolderName"

    /// Where copies went before a folder had to be chosen: inside the app,
    /// where nobody can open them.
    static var oldVault: URL {
        URL.documentsDirectory.appending(path: "OpenRambleVault", directoryHint: .isDirectory)
    }

    static func entry(for take: Take) -> MarkdownVaultEntry {
        let turns: [MarkdownVaultSpeakerTurn] = (take.speakerSegments ?? []).map { seg in
            MarkdownVaultSpeakerTurn(
                speaker: seg.speakerID,
                startSeconds: seg.start,
                text: ""
            )
        }.filter { !$0.text.isEmpty }

        return MarkdownVaultEntry(
            id: take.id,
            createdAt: take.recordedAt,
            title: nil,
            text: take.text,
            shapedText: take.shapedText,
            shapeRecipeID: take.shapeRecipeID,
            durationSeconds: take.duration,
            mode: .prose,
            speakerTurns: turns,
            momentFlags: take.momentFlags ?? [],
            audioLink: take.audioFileName
        )
    }

    @discardableResult
    static func export(
        take: Take,
        to directory: URL,
        config: MarkdownVaultConfig,
        ghostMode: GhostModePolicy
    ) throws -> URL? {
        guard ghostMode.allowsMarkdownVaultWrite else { return nil }
        guard take.hasWords, take.voiceLockSuppressed != true else { return nil }
        let writer = MarkdownVaultWriter(vaultDirectory: directory, config: config)
        return try writer.write(entry(for: take), ghostMode: ghostMode)
    }

    static func saveFolderBookmark(for url: URL, defaults: UserDefaults = .standard) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(bookmark, forKey: bookmarkKey)
        defaults.set(url.lastPathComponent, forKey: folderNameKey)
    }

    static func resolveSavedFolder(defaults: UserDefaults = .standard) -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        if isStale {
            try? saveFolderBookmark(for: url, defaults: defaults)
        }
        return url
    }

    /// Exports one take to the vault folder the person chose. Without one
    /// nothing is written: a copy of a take never goes where nobody put it.
    @discardableResult
    static func exportToConfiguredFolder(
        take: Take,
        config: MarkdownVaultConfig,
        ghostMode: GhostModePolicy,
        defaults: UserDefaults = .standard
    ) throws -> URL? {
        guard ghostMode.allowsMarkdownVaultWrite,
              let folder = resolveSavedFolder(defaults: defaults) else { return nil }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return try export(take: take, to: folder, config: config, ghostMode: ghostMode)
    }

    /// Moves the copies in the old vault to the folder the person chose. A note
    /// never replaces one that is there, it takes the next free name, and the
    /// old one goes only when the new one is the same byte for byte. False if
    /// some had to stay.
    static func moveOldVault(_ old: URL, to folder: URL) -> Bool {
        let manager = FileManager.default
        guard let paths = manager.enumerator(atPath: old.path)?.allObjects as? [String], !paths.isEmpty else { return true }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        // The same folder, reached through Files: everything is where it should be.
        guard old.resolvingSymlinksInPath().path != folder.resolvingSymlinksInPath().path else { return true }
        var movedAll = true
        for path in paths.sorted() {
            let note = old.appending(path: path, directoryHint: .notDirectory)
            var isFolder: ObjCBool = false
            guard manager.fileExists(atPath: note.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            do {
                let home = folder.appending(path: path).deletingLastPathComponent()
                try manager.createDirectory(at: home, withIntermediateDirectories: true)
                let copy = freeName(for: note, in: home)
                if !manager.fileExists(atPath: copy.path) {
                    try manager.copyItem(at: note, to: copy)
                    guard manager.contentsEqual(atPath: note.path, andPath: copy.path) else {
                        try? manager.removeItem(at: copy)
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                try manager.removeItem(at: note)
            } catch {
                movedAll = false
            }
        }
        if movedAll { deleteOldVault(old) }
        return movedAll
    }

    /// The note's own name, or with a number when another note has it. A file
    /// with the same contents is the note already: a move that was cut off
    /// between the copy and the removal.
    private static func freeName(for note: URL, in folder: URL) -> URL {
        let manager = FileManager.default
        let stem = note.deletingPathExtension().lastPathComponent
        let ending = note.pathExtension.isEmpty ? "" : ".\(note.pathExtension)"
        var number = 1
        while true {
            let name = number == 1 ? "\(stem)\(ending)" : "\(stem)-\(number)\(ending)"
            let candidate = folder.appending(path: name, directoryHint: .notDirectory)
            if !manager.fileExists(atPath: candidate.path)
                || manager.contentsEqual(atPath: note.path, andPath: candidate.path) { return candidate }
            number += 1
        }
    }

    static func deleteOldVault(_ old: URL) {
        try? FileManager.default.removeItem(at: old)
    }

    /// Stages a single rendered `.md` file in temporary storage for the Share Sheet.
    static func stageMarkdownShareFile(
        for take: Take,
        config: MarkdownVaultConfig = MarkdownVaultConfig()
    ) throws -> URL {
        let entry = entry(for: take)
        let name = MarkdownVaultRenderer.filename(for: entry, layout: .oneFilePerTake)
        let rendered = MarkdownVaultRenderer.renderSingleFile(entry, config: config)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "OpenRambleMarkdown", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(rendered.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }
}
