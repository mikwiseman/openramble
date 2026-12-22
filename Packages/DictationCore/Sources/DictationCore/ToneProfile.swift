import Foundation

/// Deterministic, zero-LLM formatting profile applied after text cleanup.
///
/// `nil` in `TextPipeline` preserves legacy `PromptMode`-only behavior so
/// existing conformance fixtures and callers remain untouched.
public enum ToneProfile: String, Sendable, Equatable, CaseIterable, Codable {
    /// The way people write in a chat: capitals as everywhere, and no full
    /// stop at the very end. Default for chat and social apps.
    case casual
    /// Standard capitalization, clean paragraphs and bullets.
    /// Default for Mail, Notes, Docs, Notion, Browsers, Design, and Office.
    case prose
    /// Single-line verbatim-friendly formatting without unwanted trailing
    /// punctuation or paragraph breaks.
    /// Default for Terminals and IDEs.
    case codeTerminal
    /// Zero cleanup or formatting changes — raw transcript as spoken.
    case literal

    /// The `PromptMode` paired with this profile.
    public var promptMode: PromptMode {
        switch self {
        case .casual, .prose:
            return .prose
        case .codeTerminal, .literal:
            return .verbatim
        }
    }

    /// Default tone profile for a known application category.
    /// Returns `nil` for `.unknown` so callers can apply the global fallback.
    public static func defaultProfile(for category: ApplicationCategory) -> ToneProfile? {
        switch category {
        case .messaging:
            return .casual
        case .notes, .mail, .browser, .design, .office:
            return .prose
        case .terminal, .codeEditor:
            return .codeTerminal
        case .unknown:
            return nil
        }
    }

    /// Maps a legacy binary `PromptMode` override to its closest `ToneProfile`.
    public static func fromLegacy(_ mode: PromptMode) -> ToneProfile {
        switch mode {
        case .verbatim: return .codeTerminal
        case .prose: return .prose
        }
    }
}

/// Pure policy resolving which `ToneProfile` applies to an active application.
///
/// Precedence: explicit per-app override → built-in app category default → global fallback.
public struct ToneProfilePolicy: Sendable, Equatable {
    public static let defaultFallback: ToneProfile = .codeTerminal

    /// Explicit per-app overrides keyed by lowercased bundle identifier.
    public var overrides: [String: ToneProfile]
    /// Fallback used for unrecognized apps (or when no target app is known).
    public var fallback: ToneProfile

    public init(
        overrides: [String: ToneProfile] = [:],
        fallback: ToneProfile = ToneProfilePolicy.defaultFallback
    ) {
        var normalized: [String: ToneProfile] = [:]
        for (key, value) in overrides {
            normalized[key.lowercased()] = value
        }
        self.overrides = normalized
        self.fallback = fallback
    }

    public func profile(for target: TargetApplication?) -> ToneProfile {
        guard let target else { return fallback }
        if let identifier = target.bundleIdentifier?.lowercased(),
           let override = overrides[identifier] {
            return override
        }
        let category = PromptModePolicy.category(for: target)
        return ToneProfile.defaultProfile(for: category) ?? fallback
    }
}

/// Zero-LLM deterministic tone and casing formatter (Stage 8.3).
///
/// Mirrors `core/ramble-text/src/tone.rs` character for character.
public enum ToneFormatter {
    private static let trailingAbbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "etc", "inc", "ltd", "vs", "e.g", "i.e",
    ]

    /// Shortened words whose dot does not end a sentence, besides any single
    /// letter ("и т. д.", "e. g.", an initial).
    private static let midSentenceAbbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "etc", "inc", "ltd", "vs", "approx", "min", "max", "fig",
        "ул", "стр", "рис", "руб", "коп", "тыс", "млн", "млрд", "им", "см", "др", "пр", "напр",
        "тел", "мин", "сек", "гг", "вв", "проф",
    ]

    public static func apply(
        _ text: String,
        profile: ToneProfile,
        protecting spans: [ProtectedSpan] = []
    ) -> String {
        guard !text.isEmpty else { return text }
        switch profile {
        case .literal:
            return text
        case .prose:
            return formatProse(text, protecting: spans)
        case .codeTerminal:
            return formatCodeTerminal(text, protecting: spans)
        case .casual:
            return formatCasual(text, protecting: spans)
        }
    }

    /// Whether the mark at `index` ends a sentence: it stands before a space or
    /// the end, and a dot does not merely close a shortened word.
    private static func endsSentence(_ chars: [Character], at index: Int) -> Bool {
        let mark = chars[index]
        guard mark == "." || mark == "!" || mark == "?" else { return false }
        if index + 1 < chars.count, !chars[index + 1].isWhitespace { return false }
        guard mark == "." else { return true }
        var start = index
        while start > 0, chars[start - 1].isLetter { start -= 1 }
        // A dot inside the word ("e.g.") makes its last letter a single one. The
        // two letters that are whole words do end sentences: "So do I.", "Это я."
        if index - start == 1 { return "IяЯ".contains(chars[start]) }
        return !midSentenceAbbreviations.contains(String(chars[start..<index]).lowercased())
    }

    /// Capitalizes sentence starts (after start, newline, or `.`/`!`/`?` + space)
    /// outside protected spans so prose always reads cleanly across paragraphs.
    private static func formatProse(_ text: String, protecting spans: [ProtectedSpan]) -> String {
        var chars = Array(text)
        var index = 0
        var atSentenceStart = true

        while index < chars.count {
            let ch = chars[index]
            if ch == "\n" || ch == "\r" {
                atSentenceStart = true
                index += 1
                continue
            }
            if ch.isWhitespace {
                index += 1
                continue
            }
            if !atSentenceStart {
                if endsSentence(chars, at: index) { atSentenceStart = true }
                index += 1
                continue
            }

            atSentenceStart = false
            if spans.contains(where: { $0.range.contains(index) }) {
                index += 1
                continue
            }
            if ch.isLowercase {
                let upper = Array(String(ch).uppercased())
                if upper.count == 1 {
                    chars[index] = upper[0]
                }
            }
            index += 1
        }
        return String(chars)
    }

    /// Single-line verbatim-friendly output without unwanted trailing punctuation.
    private static func formatCodeTerminal(_ text: String, protecting spans: [ProtectedSpan]) -> String {
        let singleLine = collapseToSingleLine(text, protecting: spans)
        guard !singleLine.isEmpty else { return "" }
        let updatedSpans = ProtectedSpanDetector.detect(in: singleLine)
        return dropTrailingPunctuation(
            singleLine,
            marks: [".", ",", ";"],
            protecting: updatedSpans
        )
    }

    /// Prose without a single full stop at the very end (`?`, `!` and `...` stay).
    private static func formatCasual(_ text: String, protecting spans: [ProtectedSpan]) -> String {
        let prose = formatProse(text, protecting: spans)
        return dropTrailingPunctuation(prose, marks: ["."], protecting: ProtectedSpanDetector.detect(in: prose))
    }

    private static func collapseToSingleLine(_ text: String, protecting spans: [ProtectedSpan]) -> String {
        let chars = Array(text)
        var result = ""
        result.reserveCapacity(chars.count)
        var spanIndex = 0
        var index = 0

        while index < chars.count {
            while spanIndex < spans.count, spans[spanIndex].range.upperBound <= index {
                spanIndex += 1
            }
            if spanIndex < spans.count, spans[spanIndex].range.contains(index) {
                let span = spans[spanIndex]
                result.append(contentsOf: chars[span.range])
                index = span.range.upperBound
                continue
            }
            let ch = chars[index]
            if ch == "\r" || ch == "\n" || ch == " " || ch == "\t" {
                if !result.isEmpty, result.last != " " {
                    result.append(" ")
                }
                index += 1
                continue
            }
            result.append(ch)
            index += 1
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func dropTrailingPunctuation(
        _ text: String,
        marks: Set<Character>,
        protecting spans: [ProtectedSpan]
    ) -> String {
        var chars = Array(text)
        guard let last = chars.last, marks.contains(last) else { return text }
        let lastIndex = chars.count - 1
        if spans.contains(where: { $0.range.contains(lastIndex) }) {
            return text
        }
        if last == "." {
            // Preserve ellipsis ("..", "...").
            if lastIndex > 0, chars[lastIndex - 1] == "." {
                return text
            }
            // Preserve common abbreviations ("etc.", "e.g.", "i.e.", "Dr.", "Mr.").
            var start = lastIndex
            while start > 0 {
                let prev = chars[start - 1]
                if prev.isLetter || prev == "." {
                    start -= 1
                } else {
                    break
                }
            }
            let token = String(chars[start..<lastIndex]).lowercased()
            if trailingAbbreviations.contains(token) {
                return text
            }
        }
        chars.removeLast()
        return String(chars)
    }
}
