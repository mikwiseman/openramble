import Foundation

/// File organization strategy for local Markdown vault / Obsidian auto-drop.
public enum MarkdownVaultLayout: String, Codable, Sendable, Equatable, CaseIterable {
    /// Creates one Markdown file per take: `YYYY-MM-DD_HHMMSS_<slug>.md`.
    case oneFilePerTake
    /// Appends every take on the same calendar day into `YYYY-MM-DD.md`.
    case dailyVoiceLog
}

/// Speaker-attributed turn included inside a vault Markdown export.
public struct MarkdownVaultSpeakerTurn: Codable, Sendable, Equatable {
    public let speaker: String
    public let startSeconds: TimeInterval
    public let text: String

    public init(speaker: String, startSeconds: TimeInterval, text: String) {
        self.speaker = speaker
        self.startSeconds = max(0, startSeconds)
        self.text = text
    }
}

/// Input payload rendered to a local Markdown vault or Obsidian folder.
public struct MarkdownVaultEntry: Sendable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let title: String?
    public let text: String
    public let shapedText: String?
    public let shapeRecipeID: String?
    public let durationSeconds: TimeInterval
    public let language: String?
    public let mode: PromptMode
    public let speakerTurns: [MarkdownVaultSpeakerTurn]
    public let momentFlags: [MomentFlag]
    public let audioLink: String?
    public let tags: [String]

    public init(
        id: UUID = UUID(),
        createdAt: Date,
        title: String? = nil,
        text: String,
        shapedText: String? = nil,
        shapeRecipeID: String? = nil,
        durationSeconds: TimeInterval,
        language: String? = nil,
        mode: PromptMode = .prose,
        speakerTurns: [MarkdownVaultSpeakerTurn] = [],
        momentFlags: [MomentFlag] = [],
        audioLink: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.text = text
        self.shapedText = shapedText
        self.shapeRecipeID = shapeRecipeID
        self.durationSeconds = max(0, durationSeconds)
        self.language = language
        self.mode = mode
        self.speakerTurns = speakerTurns
        self.momentFlags = momentFlags
        self.audioLink = audioLink
        self.tags = tags
    }
}

/// Vault export configuration (layout, optional subfolder, frontmatter, Obsidian wikilinks).
public struct MarkdownVaultConfig: Codable, Sendable, Equatable {
    public var layout: MarkdownVaultLayout
    public var subfolder: String?
    public var includeFrontmatter: Bool
    public var useObsidianWikilinks: Bool

    public init(
        layout: MarkdownVaultLayout = .oneFilePerTake,
        subfolder: String? = nil,
        includeFrontmatter: Bool = true,
        useObsidianWikilinks: Bool = false
    ) {
        self.layout = layout
        self.subfolder = subfolder
        self.includeFrontmatter = includeFrontmatter
        self.useObsidianWikilinks = useObsidianWikilinks
    }
}

/// Pure Markdown formatter for one-file-per-take notes and daily voice logs.
public enum MarkdownVaultRenderer {
    public static func slug(from title: String?, fallbackText: String) -> String {
        let seed: String
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            seed = title
        } else {
            seed = fallbackText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isWhitespace)
                .prefix(6)
                .joined(separator: " ")
        }

        var parts: [String] = []
        var current = ""
        for ch in seed.lowercased() {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                parts.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }

        let joined = parts.joined(separator: "-")
        guard !joined.isEmpty else { return "ramble" }
        if joined.count <= 48 { return joined }
        return String(joined.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    public static func filename(
        for entry: MarkdownVaultEntry,
        layout: MarkdownVaultLayout,
        timeZone: TimeZone = .current
    ) -> String {
        let day = formatDate(entry.createdAt, format: "yyyy-MM-dd", timeZone: timeZone)
        switch layout {
        case .dailyVoiceLog:
            return "\(day).md"
        case .oneFilePerTake:
            let time = formatDate(entry.createdAt, format: "HHmmss", timeZone: timeZone)
            let safeSlug = slug(from: entry.title, fallbackText: entry.text)
            return "\(day)_\(time)_\(safeSlug).md"
        }
    }

    public static func renderSingleFile(
        _ entry: MarkdownVaultEntry,
        config: MarkdownVaultConfig = MarkdownVaultConfig(),
        timeZone: TimeZone = .current
    ) -> String {
        var lines: [String] = []
        let isoDate = iso8601String(for: entry.createdAt, timeZone: timeZone)
        let formattedDuration = MomentFlag.formatTimestamp(entry.durationSeconds)

        if config.includeFrontmatter {
            lines.append("---")
            lines.append("id: \(entry.id.uuidString)")
            lines.append("date: \(isoDate)")
            lines.append("duration: \(formattedDuration)")
            if let language = entry.language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
                lines.append("language: \(language)")
            }
            lines.append("mode: \(entry.mode.rawValue)")
            if let recipeID = entry.shapeRecipeID?.trimmingCharacters(in: .whitespacesAndNewlines), !recipeID.isEmpty {
                lines.append("recipe: \(recipeID)")
            }
            if let audioLink = entry.audioLink?.trimmingCharacters(in: .whitespacesAndNewlines), !audioLink.isEmpty {
                lines.append("audio: \"\(escapeYAML(audioLink))\"")
            }
            if !entry.tags.isEmpty {
                let cleanTags = entry.tags
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !cleanTags.isEmpty {
                    lines.append("tags: [\(cleanTags.joined(separator: ", "))]")
                }
            }
            lines.append("---")
            lines.append("")
        }

        let heading = (entry.title?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 } ?? "Ramble \(formatDate(entry.createdAt, format: "yyyy-MM-dd HH:mm", timeZone: timeZone))"
        lines.append("# \(heading)")

        if let audioLink = entry.audioLink?.trimmingCharacters(in: .whitespacesAndNewlines), !audioLink.isEmpty {
            lines.append("")
            lines.append(formatAudioLink(audioLink, obsidianWikilinks: config.useObsidianWikilinks))
        }

        if let shaped = entry.shapedText?.trimmingCharacters(in: .whitespacesAndNewlines), !shaped.isEmpty {
            lines.append("")
            lines.append("## Shaped")
            lines.append("")
            lines.append(shaped)
        }

        if !entry.momentFlags.isEmpty {
            lines.append("")
            lines.append("## Moment Flags")
            lines.append("")
            for flag in entry.momentFlags.sorted(by: { $0.offsetSeconds < $1.offsetSeconds }) {
                let label = flag.label ?? "Flagged moment"
                lines.append("- `[\(flag.formattedTimestamp)]` \(label)")
            }
        }

        if !entry.speakerTurns.isEmpty {
            lines.append("")
            lines.append("## Transcript")
            lines.append("")
            for turn in entry.speakerTurns.sorted(by: { $0.startSeconds < $1.startSeconds }) {
                lines.append("**\(turn.speaker)** · `[\(MomentFlag.formatTimestamp(turn.startSeconds))]`")
                lines.append(turn.text)
                lines.append("")
            }
        } else {
            let trimmedBody = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedBody.isEmpty {
                lines.append("")
                if entry.shapedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                    lines.append("## Clean Verbatim")
                    lines.append("")
                }
                lines.append(trimmedBody)
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    public static func renderDailyLogHeader(
        for date: Date,
        includeFrontmatter: Bool = true,
        timeZone: TimeZone = .current
    ) -> String {
        let day = formatDate(date, format: "yyyy-MM-dd", timeZone: timeZone)
        var lines: [String] = []
        if includeFrontmatter {
            lines += [
                "---",
                "date: \(day)",
                "type: daily-voice-log",
                "---",
                "",
            ]
        }
        lines.append("# Voice Log — \(day)")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func renderDailyLogSection(
        _ entry: MarkdownVaultEntry,
        config: MarkdownVaultConfig = MarkdownVaultConfig(),
        timeZone: TimeZone = .current
    ) -> String {
        let clock = formatDate(entry.createdAt, format: "HH:mm:ss", timeZone: timeZone)
        let titleSuffix = (entry.title?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : " — \($0)" } ?? ""
        var metaParts = [
            "Duration: \(MomentFlag.formatTimestamp(entry.durationSeconds))",
            "Mode: \(entry.mode.rawValue)",
        ]
        if let language = entry.language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            metaParts.append("Language: \(language)")
        }

        var lines: [String] = [
            "## \(clock)\(titleSuffix)",
            "",
            "_\(metaParts.joined(separator: " · "))_",
        ]

        if let audioLink = entry.audioLink?.trimmingCharacters(in: .whitespacesAndNewlines), !audioLink.isEmpty {
            lines.append("")
            lines.append(formatAudioLink(audioLink, obsidianWikilinks: config.useObsidianWikilinks))
        }

        if let shaped = entry.shapedText?.trimmingCharacters(in: .whitespacesAndNewlines), !shaped.isEmpty {
            lines.append("")
            lines.append(shaped)
        } else {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append("")
                lines.append(trimmed)
            }
        }

        if !entry.momentFlags.isEmpty {
            lines.append("")
            for flag in entry.momentFlags.sorted(by: { $0.offsetSeconds < $1.offsetSeconds }) {
                let label = flag.label ?? "Flagged moment"
                lines.append("- Flag `[\(flag.formattedTimestamp)]`: \(label)")
            }
        }

        if !entry.speakerTurns.isEmpty {
            lines.append("")
            for turn in entry.speakerTurns.sorted(by: { $0.startSeconds < $1.startSeconds }) {
                lines.append("- **\(turn.speaker)** `[\(MomentFlag.formatTimestamp(turn.startSeconds))]`: \(turn.text)")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatAudioLink(_ link: String, obsidianWikilinks: Bool) -> String {
        obsidianWikilinks ? "![[\(link)]]" : "[Audio](\(link))"
    }

    private static func escapeYAML(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func formatDate(_ date: Date, format: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func iso8601String(for date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// Local folder writer for Markdown vaults and Obsidian auto-drop.
///
/// Strictly local filesystem only (never `Data(contentsOf:)` or `String(contentsOf:)`),
/// atomic writes, and completely bypassed when `GhostModePolicy` is active.
public struct MarkdownVaultWriter: Sendable {
    public let vaultDirectory: URL
    public let config: MarkdownVaultConfig
    public let timeZone: TimeZone

    public init(
        vaultDirectory: URL,
        config: MarkdownVaultConfig = MarkdownVaultConfig(),
        timeZone: TimeZone = .current
    ) {
        self.vaultDirectory = vaultDirectory
        self.config = config
        self.timeZone = timeZone
    }

    @discardableResult
    public func write(
        _ entry: MarkdownVaultEntry,
        ghostMode: GhostModePolicy = .inactive
    ) throws -> URL? {
        guard ghostMode.allowsMarkdownVaultWrite else { return nil }
        guard vaultDirectory.isFileURL else {
            throw LocalFile.Failure.notAFileURL(vaultDirectory.scheme ?? "no scheme")
        }

        let targetFolder = resolvedTargetFolder()
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)

        switch config.layout {
        case .oneFilePerTake:
            let baseName = MarkdownVaultRenderer.filename(for: entry, layout: .oneFilePerTake, timeZone: timeZone)
            let destination = uniqueFileURL(in: targetFolder, proposedFilename: baseName)
            let rendered = MarkdownVaultRenderer.renderSingleFile(entry, config: config, timeZone: timeZone)
            try Data(rendered.utf8).write(to: destination, options: .atomic)
            return destination

        case .dailyVoiceLog:
            let fileName = MarkdownVaultRenderer.filename(for: entry, layout: .dailyVoiceLog, timeZone: timeZone)
            let destination = targetFolder.appending(path: fileName, directoryHint: .notDirectory)
            let section = MarkdownVaultRenderer.renderDailyLogSection(entry, config: config, timeZone: timeZone)

            let combined: String
            if let existingData = FileManager.default.contents(atPath: destination.path),
               !existingData.isEmpty {
                let existing = String(decoding: existingData, as: UTF8.self)
                    .trimmingCharacters(in: .newlines)
                combined = existing + "\n\n---\n\n" + section
            } else {
                let header = MarkdownVaultRenderer.renderDailyLogHeader(
                    for: entry.createdAt,
                    includeFrontmatter: config.includeFrontmatter,
                    timeZone: timeZone
                )
                combined = header + "\n" + section
            }
            try Data(combined.utf8).write(to: destination, options: .atomic)
            return destination
        }
    }

    private func resolvedTargetFolder() -> URL {
        guard let sub = config.subfolder?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sub.isEmpty else {
            return vaultDirectory
        }
        let safeComponents = sub
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return safeComponents.reduce(vaultDirectory) { acc, comp in
            acc.appending(path: comp, directoryHint: .isDirectory)
        }
    }

    private func uniqueFileURL(in folder: URL, proposedFilename: String) -> URL {
        let initial = folder.appending(path: proposedFilename, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: initial.path) else {
            return initial
        }
        let stem = (proposedFilename as NSString).deletingPathExtension
        let ext = (proposedFilename as NSString).pathExtension
        var counter = 2
        while counter < 10_000 {
            let candidateName = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
            let candidate = folder.appending(path: candidateName, directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
        return folder.appending(path: "\(stem)-\(UUID().uuidString).\(ext)", directoryHint: .notDirectory)
    }
}
