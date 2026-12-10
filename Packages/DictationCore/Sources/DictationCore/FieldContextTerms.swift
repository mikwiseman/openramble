import Foundation

/// Extracts high-signal uncommon spellings from the active text field so the
/// local decoder can complete names, code identifiers, filenames, and acronyms
/// without sending anything off the device or persisting field text.
///
/// Pure and bounded: inspects at most the tail `maxCharacters` closest to the
/// person's cursor, returns at most `maxTerms` deduplicated terms ordered by
/// recency, and skips long hex/secret-like tokens and common prose words.
public enum FieldContextTerms {
    public static let defaultMaxTerms = 40
    public static let defaultMaxCharacters = 4_000
    public static let defaultMaxMergedTerms = 80

    private static let maxTokenLength = 48

    private static let stopWords: Set<String> = [
        // Common English sentence starters / prose words that add noise if boosted
        "the", "this", "that", "these", "those", "there", "their", "they", "them",
        "with", "from", "into", "onto", "over", "under", "about", "after", "before",
        "when", "where", "what", "which", "while", "who", "whom", "whose", "why", "how",
        "have", "has", "had", "will", "would", "could", "should", "shall", "might", "must",
        "been", "being", "also", "just", "only", "very", "more", "most", "some", "such",
        "each", "every", "both", "either", "neither", "other", "another", "same", "next",
        "first", "second", "third", "last", "then", "than", "here", "now", "still",
        "please", "hello", "thanks", "thank", "sorry", "sure", "okay", "yes", "note",
        "notes", "todo", "fixme", "true", "false", "null", "none", "self", "return",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "june", "july", "august",
        "september", "october", "november", "december",
        // Common Russian sentence starters / prose words
        "это", "этот", "эта", "эти", "этого", "этой", "этих", "как", "что", "чтобы",
        "для", "при", "или", "если", "тогда", "когда", "где", "куда", "откуда", "почему",
        "зачем", "здесь", "там", "тут", "вот", "так", "также", "тоже", "очень", "просто",
        "только", "даже", "уже", "ещё", "еще", "надо", "нужно", "можно", "будет", "было",
        "были", "быть", "есть", "нет", "привет", "спасибо", "пожалуйста", "хорошо",
        "давай", "давайте", "потом", "сейчас", "сегодня", "завтра", "вчера",
    ]

    /// Extract candidate vocabulary terms from `text`, prioritizing recent
    /// backticked symbols, code/file identifiers, acronyms, and proper nouns.
    public static func extract(
        from text: String,
        maxTerms: Int = defaultMaxTerms,
        maxCharacters: Int = defaultMaxCharacters
    ) -> [String] {
        guard maxTerms > 0, maxCharacters > 0, !text.isEmpty else { return [] }
        let window: Substring = text.count > maxCharacters
            ? text.suffix(maxCharacters)
            : text[...]

        // Collect (term, priority, order) so higher-signal tokens and more recent
        // occurrences win when capped to `maxTerms`.
        // Priority: 0 = backticked, 1 = code/file/handle/hyphen-tech, 2 = acronym, 3 = proper noun.
        var candidates: [(term: String, priority: Int, position: Int)] = []
        var position = 0

        // 1. Backticked single tokens: `LocalTranscriber`, `asr-bench`, `kAXValueAttribute`
        var index = window.startIndex
        while let open = window[index...].firstIndex(of: "`") {
            let afterOpen = window.index(after: open)
            guard afterOpen < window.endIndex,
                  let close = window[afterOpen...].firstIndex(of: "`") else { break }
            let inside = window[afterOpen..<close].trimmingCharacters(in: .whitespacesAndNewlines)
            if isSafeToken(inside), !inside.contains(where: \.isWhitespace) {
                position += 1
                candidates.append((inside, 0, position))
            }
            index = window.index(after: close)
        }

        // 2. Line-by-line token walk preserving sentence-start context for proper-noun detection
        for line in window.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var atSentenceStart = true
            var previousProperNoun: (term: String, position: Int)? = nil

            for rawSlice in line.split(whereSeparator: { $0.isWhitespace }) {
                let raw = String(rawSlice)
                let endsSentence = raw.last.map { ".!?".contains($0) } ?? false
                let cleaned = trimSurroundingPunctuation(raw)

                defer { atSentenceStart = endsSentence }

                guard !cleaned.isEmpty else {
                    previousProperNoun = nil
                    continue
                }

                // Skip full URLs and key=value secret assignments
                if cleaned.contains("://") || cleaned.contains("=") {
                    previousProperNoun = nil
                    continue
                }

                if isCodeOrFileIdentifier(cleaned), isSafeToken(cleaned) {
                    position += 1
                    candidates.append((cleaned, 1, position))
                    previousProperNoun = nil
                    continue
                }

                if isAcronym(cleaned), isSafeToken(cleaned) {
                    position += 1
                    candidates.append((cleaned, 2, position))
                    previousProperNoun = nil
                    continue
                }

                if isCapitalizedWord(cleaned), isSafeToken(cleaned) {
                    let lower = cleaned.lowercased()
                    let isStop = stopWords.contains(lower)
                    if let prev = previousProperNoun, !isStop {
                        let phrase = "\(prev.term) \(cleaned)"
                        if phrase.count <= maxTokenLength {
                            position += 1
                            candidates.append((phrase, 2, position))
                        }
                    }
                    if !isStop && (!atSentenceStart || previousProperNoun != nil) {
                        position += 1
                        candidates.append((cleaned, 3, position))
                    }
                    previousProperNoun = isStop ? nil : (cleaned, position)
                } else {
                    previousProperNoun = nil
                }
            }
        }

        // Deduplicate case-insensitively keeping the highest priority, then most recent.
        var bestByKey: [String: (term: String, priority: Int, position: Int)] = [:]
        for item in candidates {
            let key = item.term.lowercased()
            if let existing = bestByKey[key] {
                if item.priority < existing.priority
                    || (item.priority == existing.priority && item.position > existing.position) {
                    bestByKey[key] = item
                }
            } else {
                bestByKey[key] = item
            }
        }

        return bestByKey.values
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                return lhs.position > rhs.position
            }
            .prefix(maxTerms)
            .map(\.term)
    }

    /// Merge explicit user dictionary terms (always first) with take-scoped
    /// field-context and project-context terms, deduplicated case-insensitively
    /// up to `maxTotal`.
    public static func merge(
        dictionary: [String],
        fieldContext: [String],
        projectContext: [String] = [],
        maxTotal: Int = defaultMaxMergedTerms
    ) -> [String] {
        guard maxTotal > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(maxTotal, dictionary.count + fieldContext.count + projectContext.count))

        for term in dictionary {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        for term in fieldContext where result.count < maxTotal {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        for term in projectContext where result.count < maxTotal {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    // MARK: - Classification helpers

    private static let trimSet = CharacterSet(charactersIn: ".,!?;:\"'()[]{}<>`~*/\\|")

    private static func trimSurroundingPunctuation(_ raw: String) -> String {
        raw.trimmingCharacters(in: trimSet)
    }

    fileprivate static func isSafeToken(_ token: String) -> Bool {
        guard token.count >= 2, token.count <= maxTokenLength else { return false }
        // Must contain at least one letter (no pure numbers/punctuation)
        guard token.contains(where: \.isLetter) else { return false }
        // Skip hex hashes / commit SHAs / API-key-like strings (>= 12 hex/alnum with digits & no separators)
        if token.count >= 12,
           token.allSatisfy({ $0.isHexDigit }),
           token.contains(where: \.isNumber) {
            return false
        }
        // Skip common secret prefixes
        let lower = token.lowercased()
        if lower.hasPrefix("sk-") || lower.hasPrefix("ghp_") || lower.hasPrefix("gho_")
            || lower.hasPrefix("hf_") || lower.hasPrefix("xox") {
            return false
        }
        return true
    }

    private static func isCodeOrFileIdentifier(_ token: String) -> Bool {
        // @handle
        if token.hasPrefix("@"), token.count >= 3, token.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
            return true
        }
        // snake_case
        if token.contains("_"),
           !token.hasPrefix("_"), !token.hasSuffix("_"),
           token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            return true
        }
        // dotted filename / domain / symbol (e.g. AppState.swift, ivrit.ai, score.py)
        if token.contains("."),
           !token.hasPrefix("."), !token.hasSuffix("."),
           !token.contains(".."),
           token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }) {
            let parts = token.split(separator: ".")
            if parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }),
               parts.last!.allSatisfy(\.isLetter), parts.last!.count >= 2 {
                return true
            }
        }
        // camelCase or PascalCase (contains a lowercase letter followed by an uppercase letter)
        var sawLower = false
        for ch in token {
            if ch.isLowercase {
                sawLower = true
            } else if ch.isUppercase && sawLower {
                return token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }
        }
        // Technical hyphenated token with uppercase or digit (e.g. GigaAM-v4, Q4-K, GPT-5, asr-bench)
        if token.contains("-"),
           !token.hasPrefix("-"), !token.hasSuffix("-"),
           token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
           (token.contains(where: \.isNumber) || token.contains(where: \.isUppercase)) {
            return true
        }
        return false
    }

    private static func isAcronym(_ token: String) -> Bool {
        guard token.count >= 2, token.count <= 8 else { return false }
        var upper = 0
        for ch in token {
            if ch.isUppercase { upper += 1 }
            else if !ch.isNumber { return false }
        }
        return upper >= 2
    }

    fileprivate static func isStopWord(_ word: String) -> Bool {
        stopWords.contains(word.lowercased())
    }

    private static func isCapitalizedWord(_ token: String) -> Bool {
        guard let first = token.first, first.isUppercase, token.count >= 2 else { return false }
        let rest = token.dropFirst()
        return rest.allSatisfy { $0.isLowercase || $0 == "'" || $0 == "’" || $0 == "-" }
            && rest.contains(where: \.isLowercase)
    }
}

// MARK: - Ephemeral local project context (never persisted, never logged)

/// Take-scoped vocabulary and tracked file paths extracted directly from a local
/// project folder on disk. Deliberately NOT `Codable` and never logged or written
/// to disk — exists only in memory for the single take.
public struct ProjectContext: Sendable, Equatable {
    public static let defaultMaxTerms = 60
    public static let defaultMaxFiles = 5_000
    public static let defaultMaxDocumentBytes = 65_536
    public static let defaultMaxDocumentCharacters = 12_000
    public static let documentRelativePaths = [
        "README.md",
        "CLAUDE.md",
        "AGENTS.md",
    ]
    public static let dictationGlossaryRelativePath = ".github/dictation.md"

    public let terms: [String]
    public let filePaths: [String]
    public let branchName: String?

    public init(terms: [String], filePaths: [String], branchName: String?) {
        self.terms = terms
        self.filePaths = filePaths
        self.branchName = branchName
    }

    private static let genericFileStems: Set<String> = [
        "app", "changelog", "common", "config", "contributing", "dockerfile",
        "helper", "helpers", "index", "init", "lib", "license", "main",
        "makefile", "mod", "notice", "package", "readme", "security", "setup",
        "spec", "test", "tests", "types", "util", "utils",
    ]

    private static let genericBranchTokens: Set<String> = [
        "add", "and", "bug", "bugfix", "chore", "dev", "develop", "docs",
        "feat", "feature", "fix", "for", "hotfix", "main", "master", "patch",
        "refactor", "release", "test", "the", "update", "wip", "with",
    ]

    /// Reads tracked files (`git ls-files`), current branch, `README.md`,
    /// `CLAUDE.md`, `AGENTS.md`, and `.github/dictation.md` from `projectDirectory`
    /// without persisting or logging anything.
    public static func extract(
        from projectDirectory: URL,
        maxTerms: Int = defaultMaxTerms,
        maxFiles: Int = defaultMaxFiles
    ) -> ProjectContext {
        guard projectDirectory.isFileURL else {
            return ProjectContext(terms: [], filePaths: [], branchName: nil)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: projectDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return ProjectContext(terms: [], filePaths: [], branchName: nil)
        }

        let filePaths = readGitTrackedFiles(in: projectDirectory, limit: maxFiles)
        let branchName = readGitBranchName(in: projectDirectory)
        var documents: [(name: String, content: String)] = []
        for relative in documentRelativePaths {
            let fileURL = projectDirectory.appending(path: relative, directoryHint: .notDirectory)
            if let text = readBoundedUTF8(at: fileURL, maxBytes: defaultMaxDocumentBytes) {
                documents.append((relative, text))
            }
        }
        let glossaryURL = projectDirectory.appending(
            path: dictationGlossaryRelativePath,
            directoryHint: .notDirectory
        )
        let dictationGlossary = readBoundedUTF8(at: glossaryURL, maxBytes: defaultMaxDocumentBytes)

        return extract(
            filePaths: filePaths,
            branchName: branchName,
            documents: documents,
            dictationGlossary: dictationGlossary,
            maxTerms: maxTerms
        )
    }

    /// Pure deterministic extractor over already-read project metadata.
    public static func extract(
        filePaths: [String],
        branchName: String?,
        documents: [(name: String, content: String)],
        dictationGlossary: String? = nil,
        maxTerms: Int = defaultMaxTerms
    ) -> ProjectContext {
        guard maxTerms > 0 else {
            return ProjectContext(terms: [], filePaths: filePaths, branchName: branchName)
        }

        var prioritized: [(term: String, priority: Int, order: Int)] = []
        var order = 0
        func appendCandidate(_ raw: String, priority: Int) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard FieldContextTerms.isSafeToken(trimmed),
                  !FieldContextTerms.isStopWord(trimmed)
            else { return }
            order += 1
            prioritized.append((trimmed, priority, order))
        }

        // Priority 0: Explicit repo dictation glossary (`.github/dictation.md`).
        if let glossary = dictationGlossary {
            for term in parseDictationGlossary(glossary) {
                appendCandidate(term, priority: 0)
            }
        }

        // Priority 1: Current branch name segments.
        if let branchName {
            for token in extractBranchTerms(from: branchName) {
                appendCandidate(token, priority: 1)
            }
        }

        // Priority 2: Tracked file names and distinctive identifier stems.
        for path in filePaths {
            let basename = (path as NSString).lastPathComponent
            guard !basename.isEmpty, !basename.hasPrefix(".") else { continue }
            let stem = (basename as NSString).deletingPathExtension
            let lowerStem = stem.lowercased()
            if !genericFileStems.contains(lowerStem) {
                if basename.contains(".") {
                    appendCandidate(basename, priority: 2)
                }
                if stem != basename, stem.count >= 3, isDistinctiveIdentifier(stem) {
                    appendCandidate(stem, priority: 2)
                }
            }
        }

        // Priority 3: High-signal terms from project docs (head window captures
        // project title, product names, and architecture terms).
        for doc in documents {
            let head = doc.content.count > defaultMaxDocumentCharacters
                ? String(doc.content.prefix(defaultMaxDocumentCharacters))
                : doc.content
            for term in FieldContextTerms.extract(
                from: head,
                maxTerms: maxTerms,
                maxCharacters: defaultMaxDocumentCharacters
            ) {
                appendCandidate(term, priority: 3)
            }
        }

        var bestByKey: [String: (term: String, priority: Int, order: Int)] = [:]
        for item in prioritized {
            let key = item.term.lowercased()
            if let existing = bestByKey[key] {
                if item.priority < existing.priority {
                    bestByKey[key] = item
                }
            } else {
                bestByKey[key] = item
            }
        }

        let terms = bestByKey.values
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                return lhs.order < rhs.order
            }
            .prefix(maxTerms)
            .map(\.term)

        return ProjectContext(terms: terms, filePaths: filePaths, branchName: branchName)
    }

    // MARK: - Local disk & git readers (strictly offline, bounded)

    private static func readBoundedUTF8(at url: URL, maxBytes: Int) -> String? {
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path),
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads the current git branch from `.git/HEAD` (supporting both standard
    /// repositories and linked git worktrees where `.git` is a `gitdir:` file).
    private static func readGitBranchName(in directory: URL) -> String? {
        let dotGit = directory.appending(path: ".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return nil
        }
        let gitDir: URL
        if isDir.boolValue {
            gitDir = dotGit
        } else if let pointer = readBoundedUTF8(at: dotGit, maxBytes: 4_096) {
            let trimmed = pointer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("gitdir:") else { return nil }
            let rawPath = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else { return nil }
            gitDir = rawPath.hasPrefix("/")
                ? URL(fileURLWithPath: rawPath, isDirectory: true)
                : directory.appending(path: rawPath, directoryHint: .isDirectory).standardizedFileURL
        } else {
            return nil
        }

        guard let head = readBoundedUTF8(at: gitDir.appending(path: "HEAD", directoryHint: .notDirectory), maxBytes: 1_024) else {
            return nil
        }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        guard line.hasPrefix(prefix) else { return nil }
        let branch = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return branch.isEmpty ? nil : branch
    }

    private static func readGitTrackedFiles(in directory: URL, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "ls-files", "-z"]
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            return []
        }

        // Bound output read to 2 MiB so an enormous repo never bloats memory.
        let maxBytes = 2 * 1024 * 1024
        var collected = Data()
        let readHandle = stdout.fileHandleForReading
        while collected.count < maxBytes {
            let chunk = (try? readHandle.read(upToCount: min(65_536, maxBytes - collected.count))) ?? Data()
            if chunk.isEmpty { break }
            collected.append(chunk)
        }
        if process.isRunning {
            if collected.count >= maxBytes {
                process.terminate()
            }
            process.waitUntilExit()
        }
        guard process.terminationStatus == 0 || collected.count >= maxBytes else { return [] }

        var paths: [String] = []
        paths.reserveCapacity(min(limit, 256))
        for rawSlice in collected.split(separator: 0) {
            if paths.count >= limit { break }
            let path = String(decoding: rawSlice, as: UTF8.self)
            if !path.isEmpty {
                paths.append(path)
            }
        }
        return paths
        #else
        return []
        #endif
    }

    private static func parseDictationGlossary(_ text: String) -> [String] {
        var results: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  !line.hasPrefix("#"),
                  !line.hasPrefix("<!--")
            else { continue }

            // Strip markdown list markers (`- `, `* `, `+ `, `1. `).
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let dotRange = line.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                line = String(line[dotRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            // Strip inline comments after ` — `, ` -- `, or `: ` explanations.
            if let sep = line.range(of: " — ") ?? line.range(of: " -- ") ?? line.range(of: ": ") {
                line = String(line[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            for part in line.split(separator: ",") {
                let candidate = part
                    .trimmingCharacters(in: CharacterSet(charactersIn: " `\"'*"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count >= 2, candidate.count <= 48,
                   !candidate.contains("://"), !candidate.contains("=") {
                    results.append(candidate)
                }
            }
        }
        return results
    }

    private static func extractBranchTerms(from branch: String) -> [String] {
        var terms: [String] = []
        let segments = branch.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "_" })
        for raw in segments {
            let segment = String(raw)
            let lowered = segment.lowercased()
            guard segment.count >= 3,
                  !genericBranchTokens.contains(lowered),
                  segment.contains(where: \.isLetter)
            else { continue }
            terms.append(segment)
        }
        return terms
    }

    private static func isDistinctiveIdentifier(_ stem: String) -> Bool {
        if stem.contains("_") || stem.contains("-") { return true }
        var sawLower = false
        for ch in stem {
            if ch.isLowercase { sawLower = true }
            else if ch.isUppercase && sawLower { return true }
        }
        return stem.first?.isUppercase == true && stem.count >= 4
    }
}

// MARK: - Coding-agent @path resolver (Claude Code, Codex, Cursor)

/// Rewrites spoken or written project filenames into `@relative/path` mentions
/// when the frontmost app is a coding agent (Claude Code, Codex, Cursor) and
/// the spoken filename matches **exactly one** tracked file in the repository.
public enum CodingAgentPathResolver {
    private static let agentBundleIdentifiers: Set<String> = [
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.openai.codex",              // Codex
        "com.anthropic.claudefordesktop", // Claude / Claude Code desktop
        "com.anthropic.claude-code",     // Claude Code
    ]

    /// Whether `@path` file tagging should run for `target` (Claude Code, Codex, Cursor).
    public static func supportsAtPathMentions(
        for target: TargetApplication?,
        windowTitle: String? = nil
    ) -> Bool {
        guard let target else { return false }
        if let bundle = target.bundleIdentifier?.lowercased(),
           agentBundleIdentifiers.contains(bundle) {
            return true
        }
        if let name = target.localizedName?.lowercased() {
            if name == "cursor" || name == "codex" || name.contains("claude code") || name == "claude" {
                return true
            }
        }
        if PromptModePolicy.category(for: target) == .terminal,
           let title = windowTitle?.lowercased() {
            if title.contains("claude") || title.contains("codex") || title.contains("cursor") {
                return true
            }
        }
        return false
    }

    /// Resolves unique file mentions into `@path` only when `target` is a coding agent.
    public static func resolve(
        in text: String,
        filePaths: [String],
        target: TargetApplication?,
        windowTitle: String? = nil
    ) -> String {
        guard supportsAtPathMentions(for: target, windowTitle: windowTitle) else {
            return text
        }
        return resolve(in: text, filePaths: filePaths)
    }

    /// Resolves spoken (`"billing dot ts"`) and written (`"billing.ts"`) filenames
    /// into `@relative/path` whenever they uniquely identify a single file in `filePaths`.
    public static func resolve(in text: String, filePaths: [String]) -> String {
        guard !text.isEmpty, !filePaths.isEmpty else { return text }

        var exactPathByLower: [String: String] = [:]
        var byBasename: [String: [String]] = [:]
        var byExtAndNormalizedStem: [String: [String]] = [:]
        var knownExtensions: Set<String> = []

        for rawPath in filePaths {
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            exactPathByLower[path.lowercased()] = path

            let basename = (path as NSString).lastPathComponent
            let lowerBasename = basename.lowercased()
            byBasename[lowerBasename, default: []].append(path)

            if let dotIndex = lowerBasename.lastIndex(of: "."),
               dotIndex > lowerBasename.startIndex {
                let stem = String(lowerBasename[..<dotIndex])
                let ext = String(lowerBasename[lowerBasename.index(after: dotIndex)...])
                if !ext.isEmpty, ext.count <= 8, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    knownExtensions.insert(ext)
                    let normStem = normalizeStem(stem)
                    if !normStem.isEmpty {
                        byExtAndNormalizedStem["\(ext)|\(normStem)", default: []].append(path)
                    }
                }
            }
        }

        // Pass 1: spoken "<stem words> dot <ext>" (e.g. "billing dot ts", "field context terms dot swift")
        let afterSpokenDot = resolveSpokenDotMentions(
            in: text,
            knownExtensions: knownExtensions,
            byExtAndNormalizedStem: byExtAndNormalizedStem
        )

        // Pass 2: written filenames or unique path suffixes (e.g. "billing.ts", "billing/billing.ts")
        return resolveWrittenFilenameMentions(
            in: afterSpokenDot,
            filePaths: filePaths,
            exactPathByLower: exactPathByLower,
            byBasename: byBasename
        )
    }

    private static func normalizeStem(_ raw: String) -> String {
        String(raw.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func resolveSpokenDotMentions(
        in text: String,
        knownExtensions: Set<String>,
        byExtAndNormalizedStem: [String: [String]]
    ) -> String {
        guard !knownExtensions.isEmpty else { return text }

        // Split into alternating whitespace and non-whitespace pieces so spacing
        // and newlines remain intact.
        let pieces = splitPreservingWhitespace(text)
        var wordIndices: [Int] = []
        for idx in pieces.indices where !pieces[idx].allSatisfy(\.isWhitespace) {
            wordIndices.append(idx)
        }
        guard wordIndices.count >= 3 else { return text }

        var output = pieces
        var cursor = 0
        while cursor < wordIndices.count {
            let dotPos = cursor
            let dotPiece = output[wordIndices[dotPos]]
            guard dotPiece.lowercased() == "dot",
                  dotPos >= 1,
                  dotPos + 1 < wordIndices.count
            else {
                cursor += 1
                continue
            }

            let extRaw = output[wordIndices[dotPos + 1]]
            let (extLeading, extCore, extTrailing) = peelPunctuation(extRaw)
            let lowerExt = extCore.lowercased()
            guard extLeading.isEmpty,
                  knownExtensions.contains(lowerExt)
            else {
                cursor += 1
                continue
            }

            // Try 4-word down to 1-word stem immediately preceding "dot".
            let maxSpan = min(4, dotPos)
            var matched = false
            for span in stride(from: maxSpan, through: 1, by: -1) {
                let startPos = dotPos - span
                let firstRaw = output[wordIndices[startPos]]
                let (stemLeading, _, _) = peelPunctuation(firstRaw)
                var stemTokens: [String] = []
                var validSpan = true
                for pos in startPos..<dotPos {
                    let raw = output[wordIndices[pos]]
                    let (lead, core, trail) = peelPunctuation(raw)
                    if pos > startPos && !lead.isEmpty { validSpan = false; break }
                    if !trail.isEmpty { validSpan = false; break }
                    if core.isEmpty || core.hasPrefix("@") || core.contains("/") || core.contains("://") {
                        validSpan = false
                        break
                    }
                    stemTokens.append(core)
                }
                guard validSpan else { continue }
                let normStem = normalizeStem(stemTokens.joined())
                guard !normStem.isEmpty,
                      let matches = byExtAndNormalizedStem["\(lowerExt)|\(normStem)"],
                      matches.count == 1
                else { continue }

                let replacement = "\(stemLeading)@\(matches[0])\(extTrailing)"
                let firstPieceIdx = wordIndices[startPos]
                let lastPieceIdx = wordIndices[dotPos + 1]
                output[firstPieceIdx] = replacement
                if firstPieceIdx + 1 <= lastPieceIdx {
                    for clearIdx in (firstPieceIdx + 1)...lastPieceIdx {
                        output[clearIdx] = ""
                    }
                }
                cursor = dotPos + 2
                matched = true
                break
            }
            if !matched {
                cursor += 1
            }
        }

        return output.joined()
    }

    private static func resolveWrittenFilenameMentions(
        in text: String,
        filePaths: [String],
        exactPathByLower: [String: String],
        byBasename: [String: [String]]
    ) -> String {
        var pieces = splitPreservingWhitespace(text)
        for idx in pieces.indices {
            let piece = pieces[idx]
            guard !piece.allSatisfy(\.isWhitespace) else { continue }
            let (leading, core, trailing) = peelPunctuation(piece)
            guard !core.isEmpty,
                  !core.hasPrefix("@"),
                  !core.contains("://"),
                  !core.contains("@"),
                  core.contains(".")
            else { continue }

            let lower = core.lowercased()
            let resolvedPath: String?
            if let exact = exactPathByLower[lower] {
                resolvedPath = exact
            } else if lower.contains("/") {
                let suffix = "/" + lower
                let matches = filePaths.filter { $0.lowercased().hasSuffix(suffix) }
                resolvedPath = matches.count == 1 ? matches[0] : nil
            } else if let matches = byBasename[lower], matches.count == 1 {
                resolvedPath = matches[0]
            } else {
                resolvedPath = nil
            }

            if let resolvedPath {
                pieces[idx] = "\(leading)@\(resolvedPath)\(trailing)"
            }
        }
        return pieces.joined()
    }

    private static func splitPreservingWhitespace(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var currentIsSpace: Bool?
        for ch in text {
            let isSpace = ch.isWhitespace
            if let active = currentIsSpace, active != isSpace {
                pieces.append(current)
                current = String(ch)
                currentIsSpace = isSpace
            } else {
                current.append(ch)
                currentIsSpace = isSpace
            }
        }
        if !current.isEmpty {
            pieces.append(current)
        }
        return pieces
    }

    private static let leadingPunctuation = CharacterSet(charactersIn: "([{\"'`")
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,!?;:)]}\"'`")

    private static func peelPunctuation(_ token: String) -> (leading: String, core: String, trailing: String) {
        var start = token.startIndex
        var end = token.endIndex
        while start < end,
              token[start].unicodeScalars.allSatisfy({ leadingPunctuation.contains($0) }) {
            start = token.index(after: start)
        }
        while end > start {
            let prev = token.index(before: end)
            if token[prev].unicodeScalars.allSatisfy({ trailingPunctuation.contains($0) }) {
                end = prev
            } else {
                break
            }
        }
        return (String(token[..<start]), String(token[start..<end]), String(token[end...]))
    }
}
