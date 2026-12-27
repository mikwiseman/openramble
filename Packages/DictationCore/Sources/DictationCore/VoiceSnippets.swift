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
        expanding(snippets, to: text, protecting: spans) { _ in }
    }

    private static func expanding(
        _ snippets: [VoiceSnippet],
        to text: String,
        protecting spans: [ProtectedSpan],
        changed: (String) -> Void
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

        let ordered = active.sorted { lhs, rhs in
            if lhs.trigger.count != rhs.trigger.count {
                return lhs.trigger.count > rhs.trigger.count
            }
            return lhs.trigger.lowercased() < rhs.trigger.lowercased()
        }

        // Fast path for a standalone trigger utterance such as "My calendar."
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedStandalone = stripTrailingSentenceDot(trimmed)
        if spans.isEmpty {
            for snippet in ordered {
                if normalizedWords(strippedStandalone) == normalizedWords(snippet.trigger) {
                    changed(snippet.expansion)
                    return snippet.expansion
                }
            }
        }

        var result = text
        var currentSpans = spans
        for snippet in ordered {
            let replaced = replaceOutsideSpans(
                trigger: snippet.trigger,
                expansion: snippet.expansion,
                in: result,
                spans: currentSpans
            )
            if replaced != result {
                changed(replaced)
                result = replaced
                currentSpans = ProtectedSpanDetector.detect(in: result)
            }
        }
        return result
    }

    private static func replaceOutsideSpans(
        trigger: String,
        expansion: String,
        in text: String,
        spans: [ProtectedSpan]
    ) -> String {
        let words = trigger.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return text }
        let body = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "\\s+")
        let pattern = "(?<![\\p{L}\\p{N}])" + body + "(?![\\p{L}\\p{N}])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        // Convert protected character-offset ranges to UTF-16 NSRanges for overlap checks.
        let protectedNSRanges = utf16Ranges(for: spans, in: text)

        var output = text
        for match in matches.reversed() {
            if protectedNSRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            guard let swiftRange = Range(match.range, in: output) else { continue }
            var replaceRange = swiftRange
            // If expansion ends with terminal punctuation or newline and the next char is a bare period, swallow it.
            if expansionEndsCleanly(expansion),
               replaceRange.upperBound < output.endIndex,
               output[replaceRange.upperBound] == "." {
                let afterDot = output.index(after: replaceRange.upperBound)
                if afterDot == output.endIndex || output[afterDot].isWhitespace {
                    replaceRange = replaceRange.lowerBound..<afterDot
                }
            }
            output.replaceSubrange(replaceRange, with: expansion)
        }
        return output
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
        _ snippets: [VoiceSnippet], source: String, to text: String, replacements: [DictionaryReplacement],
        changed: (String) -> Void = { _ in }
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
                return span.kind == .identifier
                    && ["LinkedIn", "GitHub", "GitLab", "WhatsApp", "YouTube"].contains(span.text)
                    && exact.split(whereSeparator: \.isWhitespace).contains(Substring(span.text))
                    && !spoken.contains(product) && written.ranges(of: product).count == 1
            }
            rules.append(VoiceSnippet(id: snippet.id, trigger: alias, expansion: snippet.expansion))
        }
        return expanding(rules, to: text, protecting: spans, changed: changed)
    }

    private static func wordPositions(of phrase: String, in text: String) -> [Int] {
        let edges = CharacterSet(charactersIn: ".,!?;:…()«»“”\"")
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: edges) }
        let name = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        return words.indices.filter { words[$0...].starts(with: name) }
    }

    private static func expansionEndsCleanly(_ expansion: String) -> Bool {
        guard let last = expansion.last else { return false }
        return last == "." || last == "!" || last == "?" || last == "\n"
            || expansion.contains("://")
            || expansion.contains("@")
    }
}
