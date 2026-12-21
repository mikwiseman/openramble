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

    /// Exports one take to the user's bookmarked vault folder (or falls back to
    /// a local Documents/Vault folder if none was bookmarked yet).
    @discardableResult
    static func exportToConfiguredFolder(
        take: Take,
        config: MarkdownVaultConfig,
        ghostMode: GhostModePolicy,
        defaults: UserDefaults = .standard
    ) throws -> URL? {
        guard ghostMode.allowsMarkdownVaultWrite else { return nil }
        if let bookmarked = resolveSavedFolder(defaults: defaults) {
            let scoped = bookmarked.startAccessingSecurityScopedResource()
            defer { if scoped { bookmarked.stopAccessingSecurityScopedResource() } }
            return try export(take: take, to: bookmarked, config: config, ghostMode: ghostMode)
        }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let fallback = docs.appending(path: "OpenRambleVault", directoryHint: .isDirectory)
        return try export(take: take, to: fallback, config: config, ghostMode: ghostMode)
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
