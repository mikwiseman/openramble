import Foundation

/// A spoken phrase that expands into exact text, such as a link, address, or template.
///
/// Snippets run at stage 6 of `TextPipeline` (after Clean Verbatim and WrittenForms,
/// before TypographyFold and TranscriptPolisher), so links, e-mail addresses, and code
/// inside an expanded snippet are picked up automatically by `ProtectedSpanDetector`.
public struct VoiceSnippet: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    /// Short spoken trigger phrase (matched case-insensitively on word boundaries).
    public var trigger: String
    /// Exact text inserted in place of the trigger.
    public var expansion: String

    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

/// Deterministic, zero-latency snippet expansion for both macOS and iOS.
public enum VoiceSnippets {
    /// Expands matching snippet triggers outside protected spans.
    ///
    /// Rules:
    /// - Longest triggers run first so "my calendar link" wins over "my calendar".
    /// - Triggers match whole words case-insensitively and skip backticks, paths,
    ///   flags, and identifiers already protected by `spans`.
    /// - When the entire utterance (aside from an ASR-added sentence period) is a
    ///   single trigger, drop the trailing period so expanding "My calendar." yields
    ///   "https://cal.com/mik" instead of breaking the URL with a trailing dot.
    /// - When a trigger is expanded inside a sentence and its expansion already ends
    ///   with terminal punctuation or a newline, avoid doubling a trailing period.
    public static func apply(
        _ snippets: [VoiceSnippet],
        to text: String,
        protecting spans: [ProtectedSpan] = []
    ) -> String {
        let active = snippets
            .map {
                VoiceSnippet(
                    id: $0.id,
                    trigger: $0.trigger.trimmingCharacters(in: .whitespacesAndNewlines),
                    expansion: $0.expansion
                )
            }
            .filter { !$0.trigger.isEmpty && !$0.expansion.isEmpty }
        guard !active.isEmpty, !text.isEmpty else { return text }

        let triggers = SnippetSpelling.includingAliases(active, in: text)
        let singleAliases = Set(triggers.dropFirst(active.count).map(\.trigger).filter { !$0.contains(" ") })
        // The ordinary matcher protects CamelCase. Only a whole Russian
        // shortcut with a known product name can mean the shortcut here.
        if SnippetSpelling.isProductName(spans) {
            let input = normalizedWords(stripTrailingSentenceDot(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            if input.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }),
               input.split(separator: " ").contains(Substring(spans[0].text.lowercased())),
               let match = triggers.first(where: { normalizedWords($0.trigger) == input }) {
                return match.expansion
            }
        }
        let ordered = triggers.sorted { lhs, rhs in
            if lhs.trigger.count != rhs.trigger.count {
                return lhs.trigger.count > rhs.trigger.count
            }
            return lhs.trigger.lowercased() < rhs.trigger.lowercased()
        }

        // Fast path for a standalone trigger utterance such as "My calendar."
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedStandalone = stripTrailingSentenceDot(trimmed)
        if spans.isEmpty {
            let input = normalizedWords(strippedStandalone)
            for snippet in ordered {
                if input == normalizedWords(snippet.trigger) {
                    return snippet.expansion
                }
            }
        }

        // All offsets refer to the original utterance. Saved text must never
        // supply even part of another trigger.
        var occupied = IndexSet()
        for span in utf16Ranges(for: spans, in: text) {
            occupied.insert(integersIn: span.location..<NSMaxRange(span))
        }
        // A standalone alias was handled above. In running text a single
        // borrowed word needs Russian in its own sentence.
        var russian = IndexSet()
        if !singleAliases.isEmpty {
            let sentences = text.split { $0.isNewline || ".!?…。！？".contains($0) }
            for sentence in sentences where sentence.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter) {
                let range = NSRange(sentence.startIndex..<sentence.endIndex, in: text)
                russian.insert(integersIn: range.location..<NSMaxRange(range))
            }
        }
        var edits: [(Range<String.Index>, String)] = []
        let whole = NSRange(text.startIndex..., in: text)
        for snippet in ordered {
            let words = snippet.trigger.split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty else { continue }
            let body = words.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
            // Look ahead so a blocked "go go" doesn't hide the second
            // candidate in "go go go".
            // A mark or joiner belongs to the letter before it: й as и and a
            // breve, é as e and an accent, the vowels of Hebrew. The marks of
            // signs (❤️, 1️⃣) end no word.
            let ofAWord = "[\\p{Alphabetic}\\p{N}\\p{M}\\u200C\\u200D]"
            let pattern = "(?<![\(ofAWord)--[\\uFE00-\\uFE0F\\u20D0-\\u20FF]])(?=(" + body + ")(?!\(ofAWord)))"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            let needsRussian = singleAliases.contains(snippet.trigger)
            let clean = expansionEndsCleanly(snippet.expansion)
            for match in regex.matches(in: text, range: whole) {
                let hit = match.range(at: 1)
                let end = NSMaxRange(hit)
                guard !occupied.intersects(integersIn: hit.location..<end),
                      var range = Range(hit, in: text) else { continue }
                if needsRussian, !russian.contains(hit.location) { continue }
                // Swallow a bare sentence dot only if it too is free.
                if clean, !occupied.contains(end), range.upperBound < text.endIndex, text[range.upperBound] == "." {
                    let afterDot = text.index(after: range.upperBound)
                    if afterDot == text.endIndex || text[afterDot].isWhitespace {
                        range = range.lowerBound..<afterDot
                    }
                }
                occupied.insert(integersIn: hit.location..<range.upperBound.utf16Offset(in: text))
                edits.append((range, snippet.expansion))
            }
        }

        guard !edits.isEmpty else { return text }
        var result = ""
        var start = text.startIndex
        for (range, expansion) in edits.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            result += text[start..<range.lowerBound]
            result += expansion
            start = range.upperBound
        }
        result += text[start...]
        return result
    }

    private static func utf16Ranges(for spans: [ProtectedSpan], in text: String) -> [NSRange] {
        guard !spans.isEmpty else { return [] }
        let count = text.count
        return spans.compactMap { span in
            let lower = max(0, min(span.range.lowerBound, count))
            let upper = max(lower, min(span.range.upperBound, count))
            guard lower < upper else { return nil }
            let start = text.index(text.startIndex, offsetBy: lower)
            let end = text.index(text.startIndex, offsetBy: upper)
            return NSRange(start..<end, in: text)
        }
    }

    private static func stripTrailingSentenceDot(_ text: String) -> String {
        guard text.hasSuffix(".") || text.hasSuffix("!") || text.hasSuffix("?") else { return text }
        return String(text.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedWords(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A literal shortcut the dictionary has just rewritten is still a shortcut.
    /// Only replay deterministic spelling steps for a name actually spoken. A
    /// Russian "пул реквест" must not register "pull request" in English prose.
    static func applyAfterSpelling(
        _ snippets: [VoiceSnippet], source: String, to text: String, replacements: [DictionaryReplacement]
    ) -> String {
        guard !snippets.isEmpty, !text.isEmpty else { return text }
        var spans = ProtectedSpanDetector.detect(in: text)
        let spoken = normalizedWords(source).replacing("’", with: "'").replacing("ё", with: "е")
        let written = normalizedWords(text)
        let names = Set(snippets.filter { !$0.expansion.isEmpty }.map { normalizedWords($0.trigger) })
        var rules = snippets
        for snippet in snippets {
            let name = normalizedWords(snippet.trigger)
            let key = name.replacing("’", with: "'").replacing("ё", with: "е")
            guard !key.isEmpty, !snippet.expansion.isEmpty, spoken.contains(key) else { continue }
            let places = wordPositions(of: key, in: spoken)
            guard !places.isEmpty else { continue }
            let exact = DictionaryReplacements.applyExact(replacements, to: name)
            let form = WrittenForms.write(exact)
            let folded = TypographyFold.fold(form, protecting: ProtectedSpanDetector.detect(in: form))
            let alias = normalizedWords(YoRestoration.restore(folded))
            guard !alias.isEmpty, !names.contains(alias), written.contains(alias) else { continue }
            // A take-back could remove the trigger and leave the same number
            // of English phrases elsewhere. Require the same whole-word positions.
            guard places.count == written.ranges(of: alias).count,
                  places == wordPositions(of: alias, in: written),
                  alias == key || !spoken.contains(alias) else { continue }
            // The dictionary can introduce a protected product name. Release
            // only that one occurrence, never a path, backticks or literal code.
            spans.removeAll { span in
                let product = span.text.lowercased()
                return SnippetSpelling.isProductName([span])
                    && exact.split(whereSeparator: \.isWhitespace).contains(Substring(span.text))
                    && !spoken.contains(product) && written.ranges(of: product).count == 1
            }
            rules.append(VoiceSnippet(id: snippet.id, trigger: alias, expansion: snippet.expansion))
        }
        return apply(rules, to: text, protecting: spans)
    }

    private static func wordPositions(of phrase: String, in text: String) -> [Int] {
        let edges = CharacterSet(charactersIn: ".,!?;:…()«»“”\"")
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: edges) }
        let name = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        return words.indices.filter { words[$0...].starts(with: name) }
    }

    private static func expansionEndsCleanly(_ expansion: String) -> Bool {
        // The last scalar: a Windows line break is one character here.
        guard let last = expansion.unicodeScalars.last else { return false }
        return last == "." || last == "!" || last == "?" || last == "\n"
            || expansion.contains("://")
            || expansion.contains("@")
    }
}
