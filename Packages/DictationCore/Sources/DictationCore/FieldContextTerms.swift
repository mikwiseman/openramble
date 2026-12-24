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

    // MARK: - Classification helpers

    private static let trimSet = CharacterSet(charactersIn: ".,!?;:\"'()[]{}<>`~*/\\|")

    private static func trimSurroundingPunctuation(_ raw: String) -> String {
        raw.trimmingCharacters(in: trimSet)
    }

    private static func isSafeToken(_ token: String) -> Bool {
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

    private static func isCapitalizedWord(_ token: String) -> Bool {
        guard let first = token.first, first.isUppercase, token.count >= 2 else { return false }
        let rest = token.dropFirst()
        return rest.allSatisfy { $0.isLowercase || $0 == "'" || $0 == "’" || $0 == "-" }
            && rest.contains(where: \.isLowercase)
    }
}

// MARK: - Ephemeral local project context (never persisted, never logged)

// MARK: - Coding-agent @path resolver (Claude Code, Codex, Cursor)

/// Rewrites spoken or written project filenames into `@relative/path` mentions
/// when the spoken filename matches **exactly one** file of the repository.
public enum CodingAgentPathResolver {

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

        // Pass 2: a name of several words whose last one has the extension
        // (e.g. "field context terms.swift")
        let afterSplitNames = resolveSplitNameMentions(
            in: afterSpokenDot,
            byExtAndNormalizedStem: byExtAndNormalizedStem
        )

        // Pass 3: written filenames or unique path suffixes (e.g. "billing.ts", "billing/billing.ts")
        return resolveWrittenFilenameMentions(
            in: afterSplitNames,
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

    /// The recognizer and `SpokenMarks` write "app state dot swift" as "app
    /// state.swift". Up to four words are one name, the longest that is a file.
    private static func resolveSplitNameMentions(
        in text: String,
        byExtAndNormalizedStem: [String: [String]]
    ) -> String {
        var pieces = splitPreservingWhitespace(text)
        let words = pieces.indices.filter { !pieces[$0].allSatisfy(\.isWhitespace) }
        for last in words.indices.dropFirst() {
            let (lead, core, trailing) = peelPunctuation(pieces[words[last]])
            let parts = core.lowercased().split(separator: ".", omittingEmptySubsequences: false)
            guard lead.isEmpty, parts.count == 2, !core.contains("/"), !core.contains("@") else { continue }
            var stem = normalizeStem(String(parts[0]))
            var found: (start: Int, text: String)?
            for start in stride(from: last - 1, through: max(0, last - 3), by: -1) {
                let (opening, word, closing) = peelPunctuation(pieces[words[start]])
                guard closing.isEmpty, !word.isEmpty, !word.contains(where: { "@/.".contains($0) }) else { break }
                stem = normalizeStem(word) + stem
                if let matches = byExtAndNormalizedStem["\(parts[1])|\(stem)"], matches.count == 1 {
                    found = (start, "\(opening)@\(matches[0])\(trailing)")
                }
                if !opening.isEmpty { break }
            }
            guard let found else { continue }
            pieces[words[found.start]] = found.text
            for index in (words[found.start] + 1)...words[last] { pieces[index] = "" }
        }
        return pieces.joined()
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
