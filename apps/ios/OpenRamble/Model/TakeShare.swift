import Foundation

/// Pure policy and local file staging for sharing takes on iPhone.
///
/// Messengers such as Telegram reject or silently drop inline text past 4,096
/// UTF-16 code units. Takes above `inlineTextLimit` default to a clean UTF-8
/// `.txt` file on disk so Telegram, WhatsApp, Files, AirDrop, Mail, and AI apps
/// receive the complete transcript reliably, while shorter takes default to
/// inline plain text ready to send.
enum TakeShare {
    /// Telegram's hard message cap is 4,096 UTF-16 code units; 3,800 leaves
    /// comfortable room across chat apps.
    static let inlineTextLimit = 3_800

    enum Format: String, CaseIterable, Identifiable, Equatable, Sendable {
        case text
        case textFile
        case audio
        case textFileAndAudio

        var id: Self { self }
    }

    static var defaultExportRoot: URL {
        FileManager.default.temporaryDirectory.appending(path: "OpenRambleShare", directoryHint: .isDirectory)
    }

    /// True when the take is too long to share reliably as an inline chat message.
    static func isLongText(_ text: String) -> Bool {
        text.utf16.count > inlineTextLimit
    }

    /// The safest default text format for this take's length.
    static func recommendedTextFormat(for text: String) -> Format {
        isLongText(text) ? .textFile : .text
    }

    /// Ordered formats to present in the share sheet, recommended first.
    static func availableFormats(hasText: Bool, hasAudio: Bool, text: String) -> [Format] {
        switch (hasText, hasAudio) {
        case (true, true):
            isLongText(text)
                ? [.textFile, .text, .audio, .textFileAndAudio]
                : [.text, .textFile, .audio, .textFileAndAudio]
        case (true, false):
            isLongText(text) ? [.textFile, .text] : [.text, .textFile]
        case (false, true):
            [.audio]
        case (false, false):
            []
        }
    }

    /// A clean, human-readable filename stem derived from the take's opening
    /// words (preserving Unicode scripts), or a date stamp when there is no text.
    static func fileBaseName(
        text: String,
        recordedAt: Date,
        calendar: Calendar = .current
    ) -> String {
        if let fromWords = stem(from: text) {
            return fromWords
        }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: recordedAt)
        let y = parts.year ?? 2026
        let m = parts.month ?? 1
        let d = parts.day ?? 1
        let h = parts.hour ?? 0
        let min = parts.minute ?? 0
        return String(format: "OpenRamble %04d-%02d-%02d %02d-%02d", y, m, d, h, min)
    }

    /// A file's size in the system's own words: "840 bytes", "9 kB", "1.5 MB"
    /// in English, "1,5 МБ" in Russian.
    static func byteSizeText(_ bytes: Int64, locale: Locale = .autoupdatingCurrent) -> String {
        max(0, bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    static func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attrs[.size] as? NSNumber else {
            return nil
        }
        return number.int64Value
    }

    /// Writes a UTF-8 `.txt` file inside a fresh per-share folder so the
    /// visible filename stays clean and never collides with concurrent shares.
    static func stageTextFile(
        text: String,
        recordedAt: Date,
        in root: URL = defaultExportRoot
    ) throws -> URL {
        pruneExpiredExports(in: root)
        let folder = try makeExportSubfolder(in: root)
        let base = fileBaseName(text: text, recordedAt: recordedAt)
        let url = folder.appending(path: "\(base).txt")
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    /// Stages the take's recording under a clean human filename (hard-linked
    /// when on the same volume so large files take zero extra disk space).
    static func stageAudioFile(
        from sourceURL: URL,
        text: String,
        recordedAt: Date,
        in root: URL = defaultExportRoot
    ) throws -> URL {
        pruneExpiredExports(in: root)
        let folder = try makeExportSubfolder(in: root)
        let base = fileBaseName(text: text, recordedAt: recordedAt)
        let ext = sourceURL.pathExtension.isEmpty ? "wav" : sourceURL.pathExtension.lowercased()
        let url = folder.appending(path: "\(base).\(ext)")
        try linkOrCopy(from: sourceURL, to: url)
        return url
    }

    /// Stages both the `.txt` transcript and the cleanly named audio file
    /// inside the same export folder.
    static func stageTextAndAudioFiles(
        text: String,
        audioURL: URL,
        recordedAt: Date,
        in root: URL = defaultExportRoot
    ) throws -> [URL] {
        pruneExpiredExports(in: root)
        let folder = try makeExportSubfolder(in: root)
        let base = fileBaseName(text: text, recordedAt: recordedAt)
        let txtURL = folder.appending(path: "\(base).txt")
        try Data(text.utf8).write(to: txtURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let ext = audioURL.pathExtension.isEmpty ? "wav" : audioURL.pathExtension.lowercased()
        let stagedAudio = folder.appending(path: "\(base).\(ext)")
        try linkOrCopy(from: audioURL, to: stagedAudio)
        return [txtURL, stagedAudio]
    }

    /// Removes previous share folders older than `maxAge` so share extensions
    /// reading recent files asynchronously never hit a deleted-file race.
    static func pruneExpiredExports(
        in root: URL = defaultExportRoot,
        maxAge: TimeInterval = 3_600,
        now: Date = .now
    ) {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(modified) >= maxAge {
                try? manager.removeItem(at: item)
            }
        }
    }

    /// True when Ramble has staged share files here, or the folder cannot be read.
    static func hasExports(in root: URL = defaultExportRoot) -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return false }
        guard let items = try? manager.contentsOfDirectory(atPath: root.path) else { return true }
        return !items.isEmpty
    }

    /// Removes every share file Ramble staged inside `root`, including
    /// cancelled shares. Throws if `root` cannot be read or any item stays.
    static func removeAllExports(in root: URL = defaultExportRoot) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return }
        let names = try manager.contentsOfDirectory(atPath: root.path)
        var failure: (any Error)?
        for name in names {
            do {
                try manager.removeItem(at: root.appending(path: name))
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
        try manager.removeItem(at: root)
    }

    // MARK: - Helpers

    private static let forbiddenFileNameChars = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        .union(.controlCharacters)
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?-–—…'\"()[]")

    /// The first line's words, without what a file name cannot hold.
    private static func openingWords(of text: Substring) -> [String] {
        guard let firstLine = text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else {
            return []
        }

        let cleaned = String(firstLine.unicodeScalars.map { scalar in
            forbiddenFileNameChars.contains(scalar) ? Character(" ") : Character(scalar)
        })
        return cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func stem(from text: String) -> String? {
        // Seven words name the file. When an eighth has begun, they are whole,
        // and the rest of an hour's text need not be looked at.
        var words = openingWords(of: text.prefix(1_000))
        if words.count < 8 { words = openingWords(of: text[...]) }
        guard !words.isEmpty else { return nil }

        var chosen: [String] = []
        var length = 0
        for word in words.prefix(7) {
            let extra = chosen.isEmpty ? word.count : word.count + 1
            if !chosen.isEmpty && length + extra > 48 { break }
            chosen.append(word)
            length += extra
        }

        var stem = chosen.joined(separator: " ")
        if stem.count > 48 {
            stem = String(stem.prefix(48))
        }
        stem = stem
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: trailingPunctuation)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Never allow hidden dotfiles on POSIX filesystems.
        while stem.hasPrefix(".") {
            stem.removeFirst()
        }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)

        let letterOrDigitCount = stem.unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }.count
        return letterOrDigitCount >= 2 ? stem : nil
    }

    private static func makeExportSubfolder(in root: URL) throws -> URL {
        let manager = FileManager.default
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ])
        return folder
    }

    private static func linkOrCopy(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        do {
            try manager.linkItem(at: source, to: destination)
        } catch {
            try manager.copyItem(at: source, to: destination)
            try? manager.setAttributes([
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ], ofItemAtPath: destination.path)
        }
    }
}
