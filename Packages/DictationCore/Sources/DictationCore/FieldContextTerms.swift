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
    /// field-context terms, deduplicated case-insensitively up to `maxTotal`.
    public static func merge(
        dictionary: [String],
        fieldContext: [String],
        maxTotal: Int = defaultMaxMergedTerms
    ) -> [String] {
        guard maxTotal > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(maxTotal, dictionary.count + fieldContext.count))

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
        return result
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
