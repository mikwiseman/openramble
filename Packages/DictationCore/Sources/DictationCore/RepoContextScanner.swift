import Foundation

/// Ephemeral RAM-only project context snapshot extracted from a local repository.
///
/// Deliberately NOT `Codable` and never logged or persisted to disk — exists
/// strictly in memory to boost repository filenames, symbols, and glossary terms.
public struct RepoContextSnapshot: Sendable, Equatable {
    public let branchName: String?
    public let relativeFilePaths: [String]
    public let filenames: [String]
    public let symbols: [String]
    public let glossaryTerms: [String]
    public let allBoostTerms: [String]

    public init(
        branchName: String? = nil,
        relativeFilePaths: [String] = [],
        filenames: [String] = [],
        symbols: [String] = [],
        glossaryTerms: [String] = [],
        allBoostTerms: [String] = []
    ) {
        self.branchName = branchName
        self.relativeFilePaths = relativeFilePaths
        self.filenames = filenames
        self.symbols = symbols
        self.glossaryTerms = glossaryTerms
        self.allBoostTerms = allBoostTerms
    }
}

/// Zero-config ephemeral repository context scanner.
///
/// Pure parsing works on both macOS and iOS; local filesystem traversal is
/// `#if os(macOS)` bounded by file count and wall-clock timeout and reads local
/// docs strictly via `FileManager.default.contents(atPath:)`.
public enum RepoContextScanner {
    public static let defaultMaxFiles = 3_000
    public static let defaultMaxTerms = 80
    public static let defaultMaxDocumentBytes = 65_536
    public static let defaultScanTimeoutSeconds: TimeInterval = 1.5

    private static let ignoredDirectories: Set<String> = [
        ".git", ".build", ".swiftpm", "node_modules", "target",
        "DerivedData", "Pods", "dist", "build", ".next", ".nuxt",
        ".venv", "venv", "__pycache__", ".gradle", ".idea", ".cache",
    ]

    private static let genericFileStems: Set<String> = [
        "app", "changelog", "common", "config", "contributing", "dockerfile",
        "helper", "helpers", "index", "init", "lib", "license", "main",
        "makefile", "mod", "notice", "package", "readme", "security", "setup",
        "spec", "test", "tests", "types", "util", "utils",
    ]

    private static let genericBranchTokens: Set<String> = [
        "add", "and", "bug", "bugfix", "chore", "dev", "develop", "docs",
        "feat", "feature", "fix", "for", "hotfix", "main", "master", "patch",
        "refactor", "release", "test", "the", "track", "update", "wip", "with",
    ]

    /// Pure deterministic extractor over already-read repo metadata and docs.
    public static func extract(
        filePaths: [String],
        branchName: String? = nil,
        claudeMD: String? = nil,
        agentsMD: String? = nil,
        dictationGlossaryMD: String? = nil,
        maxTerms: Int = defaultMaxTerms
    ) -> RepoContextSnapshot {
        let normalizedPaths = filePaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // 1. Glossary terms from .github/dictation.md
        let glossaryTerms = deduplicateSafe(
            dictationGlossaryMD.map(parseGlossary) ?? []
        )

        // 2. Branch tokens
        let branchTerms = deduplicateSafe(
            branchName.map(extractBranchTokens) ?? []
        )

        // 3. Filenames and code-identifier stems from tracked/walked file paths
        var rawFilenames: [String] = []
        var rawSymbols: [String] = []
        for path in normalizedPaths {
            let basename = (path as NSString).lastPathComponent
            guard !basename.isEmpty, !basename.hasPrefix(".") else { continue }
            let stem = (basename as NSString).deletingPathExtension
            let lowerStem = stem.lowercased()
            if !genericFileStems.contains(lowerStem) {
                if basename.contains(".") {
                    rawFilenames.append(basename)
                }
                if stem.count >= 3, isCodeSymbol(stem) {
                    rawSymbols.append(stem)
                }
            }
        }

        // 4. Symbols & notable terms from CLAUDE.md and AGENTS.md
        var docExtractedTerms: [String] = []
        for doc in [claudeMD, agentsMD].compactMap({ $0 }) {
            let bounded = doc.count > 16_000 ? String(doc.prefix(16_000)) : doc
            let extracted = FieldContextTerms.extract(
                from: bounded,
                maxTerms: max(maxTerms, defaultMaxTerms),
                maxCharacters: 16_000
            )
            docExtractedTerms.append(contentsOf: extracted)
            for token in extractExplicitSymbols(from: bounded) {
                rawSymbols.append(token)
            }
        }

        let filenames = deduplicateSafe(rawFilenames)
        let symbols = deduplicateSafe(rawSymbols)

        // Priority order for ASR boosting:
        // glossary -> branch -> symbols -> filenames -> remaining doc terms
        let combined = deduplicateSafe(
            glossaryTerms + branchTerms + symbols + filenames + docExtractedTerms,
            limit: max(0, maxTerms)
        )

        return RepoContextSnapshot(
            branchName: branchName,
            relativeFilePaths: normalizedPaths,
            filenames: filenames,
            symbols: symbols,
            glossaryTerms: glossaryTerms,
            allBoostTerms: combined
        )
    }

    #if os(macOS)
    /// Walks upward from `url` looking for a `.git` directory or worktree file.
    public static func findRepositoryRoot(startingAt url: URL, maxParentHops: Int = 12) -> URL? {
        guard url.isFileURL else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return nil
        }
        var current = isDir.boolValue ? url.standardizedFileURL : url.deletingLastPathComponent().standardizedFileURL
        for _ in 0...max(0, maxParentHops) {
            let dotGit = current.appending(path: ".git")
            if FileManager.default.fileExists(atPath: dotGit.path) {
                return current
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    /// Scans a local git repository root directly into RAM without persisting
    /// or logging paths or terms. Bounded by `maxFiles` and `timeoutSeconds`.
    public static func scan(
        repositoryRoot: URL,
        maxFiles: Int = defaultMaxFiles,
        maxTerms: Int = defaultMaxTerms,
        timeoutSeconds: TimeInterval = defaultScanTimeoutSeconds
    ) -> RepoContextSnapshot {
        guard repositoryRoot.isFileURL else { return RepoContextSnapshot() }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: repositoryRoot.path, isDirectory: &isDir),
              isDir.boolValue else {
            return RepoContextSnapshot()
        }

        let root = repositoryRoot.standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let branchName = readGitBranchName(in: root)
        let claudeMD = readBoundedLocalUTF8(at: root.appending(path: "CLAUDE.md"))
        let agentsMD = readBoundedLocalUTF8(at: root.appending(path: "AGENTS.md"))
        let dictationGlossaryMD = readBoundedLocalUTF8(at: root.appending(path: ".github/dictation.md"))

        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(max(0.05, timeoutSeconds) * 1_000)))
        var relativePaths: [String] = []
        let limit = max(0, maxFiles)
        relativePaths.reserveCapacity(min(limit, 512))

        if limit > 0,
           let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
           ) {
            var visited = 0
            while let nextURL = enumerator.nextObject() as? URL {
                visited += 1
                if visited % 64 == 0, ContinuousClock.now >= deadline {
                    break
                }
                let name = nextURL.lastPathComponent
                let values = try? nextURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if values?.isDirectory == true {
                    if ignoredDirectories.contains(name) || (name.hasPrefix(".") && name != ".github") {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                let fullPath = nextURL.standardizedFileURL.path
                guard fullPath.hasPrefix(rootPath) else { continue }
                let relative = String(fullPath.dropFirst(rootPath.count))
                guard !relative.isEmpty else { continue }
                relativePaths.append(relative)
                if relativePaths.count >= limit {
                    break
                }
            }
        }

        return extract(
            filePaths: relativePaths,
            branchName: branchName,
            claudeMD: claudeMD,
            agentsMD: agentsMD,
            dictationGlossaryMD: dictationGlossaryMD,
            maxTerms: maxTerms
        )
    }

    private static func readBoundedLocalUTF8(at url: URL) -> String? {
        guard url.isFileURL,
              let data = FileManager.default.contents(atPath: url.path),
              !data.isEmpty else {
            return nil
        }
        let slice = data.count > defaultMaxDocumentBytes ? data.prefix(defaultMaxDocumentBytes) : data[...]
        return String(decoding: slice, as: UTF8.self)
    }

    private static func readGitBranchName(in root: URL) -> String? {
        let dotGit = root.appending(path: ".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return nil
        }
        let gitDir: URL
        if isDir.boolValue {
            gitDir = dotGit
        } else if let pointer = readBoundedLocalUTF8(at: dotGit) {
            let trimmed = pointer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("gitdir:") else { return nil }
            let raw = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            gitDir = raw.hasPrefix("/")
                ? URL(fileURLWithPath: raw, isDirectory: true)
                : root.appending(path: raw, directoryHint: .isDirectory).standardizedFileURL
        } else {
            return nil
        }

        guard let head = readBoundedLocalUTF8(at: gitDir.appending(path: "HEAD")) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        guard line.hasPrefix(prefix) else { return nil }
        let branch = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return branch.isEmpty ? nil : branch
    }
    #endif

    // MARK: - Pure parsing helpers

    private static func parseGlossary(_ text: String) -> [String] {
        var results: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("<!--") else { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let range = line.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                line = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let sep = line.range(of: " — ") ?? line.range(of: " -- ") ?? line.range(of: ": ") {
                line = String(line[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for part in line.split(separator: ",") {
                let cleaned = part
                    .trimmingCharacters(in: CharacterSet(charactersIn: " `\"'*"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    results.append(cleaned)
                }
            }
        }
        return results
    }

    private static func extractBranchTokens(from branch: String) -> [String] {
        branch
            .split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "_" })
            .map(String.init)
            .filter { segment in
                segment.count >= 3
                    && segment.contains(where: \.isLetter)
                    && !genericBranchTokens.contains(segment.lowercased())
            }
    }

    private static func extractExplicitSymbols(from text: String) -> [String] {
        var found: [String] = []
        let trimChars = CharacterSet(charactersIn: ".,!?;:\"'()[]{}<>`~*/\\|")
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let token = String(raw).trimmingCharacters(in: trimChars)
            guard !token.isEmpty, !token.contains("://"), !token.contains("=") else { continue }
            if isCodeSymbol(token) {
                found.append(token)
            }
        }
        return found
    }

    private static func isCodeSymbol(_ token: String) -> Bool {
        guard token.count >= 3, token.count <= 48 else { return false }
        // snake_case
        if token.contains("_"), !token.hasPrefix("_"), !token.hasSuffix("_"),
           token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            return true
        }
        // camelCase or PascalCase
        var sawLower = false
        for ch in token {
            if ch.isLowercase {
                sawLower = true
            } else if ch.isUppercase && sawLower {
                return token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }
        }
        return false
    }

    private static func isSafeTerm(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 48 else { return false }
        guard trimmed.contains(where: \.isLetter) else { return false }
        guard !trimmed.contains("://"), !trimmed.contains("=") else { return false }
        if trimmed.count >= 12,
           trimmed.allSatisfy({ $0.isHexDigit }),
           trimmed.contains(where: \.isNumber) {
            return false
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("sk-") || lower.hasPrefix("ghp_") || lower.hasPrefix("gho_")
            || lower.hasPrefix("hf_") || lower.hasPrefix("xox") || lower.hasPrefix("akia") {
            return false
        }
        return true
    }

    private static func deduplicateSafe(_ items: [String], limit: Int? = nil) -> [String] {
        if let limit, limit <= 0 { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeTerm(trimmed) else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
                if let limit, result.count >= limit { break }
            }
        }
        return result
    }
}

/// Transforms unambiguous spoken or written filename references into `@relative/path`
/// mentions for coding agents and IDEs.
public enum RepoAtFileFormatter {
    public static func format(_ text: String, filePaths: [String]) -> String {
        CodingAgentPathResolver.resolve(in: text, filePaths: filePaths)
    }

    public static func format(_ text: String, snapshot: RepoContextSnapshot) -> String {
        format(text, filePaths: snapshot.relativeFilePaths)
    }
}

/// Deterministic spoken shell and CLI flag normalizer gated on Terminal/IDE contexts.
public enum SpokenShellIdioms {
    private static let phraseReplacements: [(spoken: String, written: String)] = [
        ("git push force with lease", "git push --force-with-lease"),
        ("git push dash f", "git push --force"),
        ("git push force", "git push --force"),
        ("git commit amend", "git commit --amend"),
        ("git pull rebase", "git pull --rebase"),
        ("git checkout dash b", "git checkout -b"),
        ("git switch dash c", "git switch -c"),
        ("git status short", "git status -s"),
        ("git diff staged", "git diff --staged"),
        ("git diff cached", "git diff --cached"),
        ("git log oneline", "git log --oneline"),
        ("rm dash rf", "rm -rf"),
        ("remove dash rf", "rm -rf"),
        ("ls dash la", "ls -la"),
        ("cargo test release", "cargo test --release"),
        ("swift test filter", "swift test --filter"),
    ]

    private static let knownKebabFlagPhrases: [(words: [String], flag: String)] = [
        (["warnings", "as", "errors"], "--warnings-as-errors"),
        (["force", "with", "lease"], "--force-with-lease"),
        (["no", "edit"], "--no-edit"),
        (["no", "verify"], "--no-verify"),
        (["dry", "run"], "--dry-run"),
        (["build", "tests"], "--build-tests"),
        (["package", "path"], "--package-path"),
        (["all", "targets"], "--all-targets"),
        (["set", "upstream"], "--set-upstream"),
    ]

    /// Normalizes spoken shell idioms only when the target app is a terminal or code editor.
    public static func normalize(_ text: String, category: ApplicationCategory) -> String {
        switch category {
        case .terminal, .codeEditor:
            return normalize(text, enabled: true)
        case .notes, .messaging, .mail, .browser, .design, .office, .unknown:
            return text
        }
    }

    /// Normalizes spoken shell idioms and `"dash dash <flag>"` sequences when `enabled` is `true`.
    public static func normalize(_ text: String, enabled: Bool = true) -> String {
        guard enabled, !text.isEmpty else { return text }

        var working = text
        for entry in phraseReplacements {
            working = replaceWholePhrase(entry.spoken, with: entry.written, in: working)
        }
        working = normalizeDoubleDashFlags(in: working)
        return working
    }

    private static func replaceWholePhrase(_ phrase: String, with replacement: String, in text: String) -> String {
        let words = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return text }
        let body = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "\\s+")
        let pattern = "(?<![\\p{L}\\p{N}_-])" + body + "(?![\\p{L}\\p{N}_-])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
        )
    }

    private static func normalizeDoubleDashFlags(in text: String) -> String {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 3 else { return text }

        var output: [String] = []
        var i = 0
        while i < tokens.count {
            let lower0 = tokens[i].lowercased()
            let lower1 = i + 1 < tokens.count ? tokens[i + 1].lowercased() : ""
            let isDoubleDash = (lower0 == "dash" && lower1 == "dash")
                || (lower0 == "double" && lower1 == "dash")

            guard isDoubleDash, i + 2 < tokens.count else {
                output.append(tokens[i])
                i += 1
                continue
            }

            let restStart = i + 2
            // First check multi-word known kebab-case flags (longest match first).
            var matchedMulti = false
            for entry in knownKebabFlagPhrases {
                let count = entry.words.count
                guard restStart + count <= tokens.count else { continue }
                let slice = tokens[restStart..<(restStart + count)]
                let lastPiece = slice.last!
                let (coreLast, trailingPunct) = peelTrailingPunctuation(lastPiece)
                var candidateWords = slice.dropLast().map { $0.lowercased() }
                candidateWords.append(coreLast.lowercased())
                if candidateWords == entry.words {
                    output.append(entry.flag + trailingPunct)
                    i = restStart + count
                    matchedMulti = true
                    break
                }
            }
            if matchedMulti { continue }

            // Otherwise combine explicit `"<word> dash <word>"` chains or single flag word.
            var flagParts: [String] = []
            var cursor = restStart
            var trailingPunct = ""
            while cursor < tokens.count {
                let (core, punct) = peelTrailingPunctuation(tokens[cursor])
                guard !core.isEmpty, core.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
                    break
                }
                flagParts.append(core.lowercased())
                cursor += 1
                if !punct.isEmpty {
                    trailingPunct = punct
                    break
                }
                if cursor + 1 < tokens.count, tokens[cursor].lowercased() == "dash" {
                    // Continue only if it's a single `"dash"` joining flag words (not a new `"dash dash"`).
                    if tokens[cursor + 1].lowercased() == "dash" {
                        break
                    }
                    cursor += 1
                    continue
                }
                break
            }

            if !flagParts.isEmpty {
                output.append("--" + flagParts.joined(separator: "-") + trailingPunct)
                i = cursor
            } else {
                output.append(tokens[i])
                i += 1
            }
        }
        return output.joined(separator: " ")
    }

    private static func peelTrailingPunctuation(_ token: String) -> (core: String, trailing: String) {
        let punct = CharacterSet(charactersIn: ".,!?;:")
        var end = token.endIndex
        while end > token.startIndex {
            let prev = token.index(before: end)
            if token[prev].unicodeScalars.allSatisfy({ punct.contains($0) }) {
                end = prev
            } else {
                break
            }
        }
        return (String(token[..<end]), String(token[end...]))
    }
}
