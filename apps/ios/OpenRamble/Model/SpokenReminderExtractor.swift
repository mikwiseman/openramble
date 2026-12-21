import Foundation

/// A spoken action reminder detected inside a take (e.g. "Remind me to…").
struct SpokenReminder: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    var title: String
    var timeHint: String?
    var sourceExcerpt: String
    var isPinned: Bool

    init(
        id: UUID = UUID(),
        title: String,
        timeHint: String? = nil,
        sourceExcerpt: String = "",
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.timeHint = timeHint
        self.sourceExcerpt = sourceExcerpt
        self.isPinned = isPinned
    }

    /// Plain-text share payload ready for Reminders, Notes, or Messages without cloud sync.
    var shareText: String {
        if let timeHint, !timeHint.isEmpty {
            return "Reminder: \(title) (\(timeHint))"
        }
        return "Reminder: \(title)"
    }
}

/// Lightweight strictly-offline detector for spoken reminders in English and Russian.
enum SpokenReminderExtractor {
    private static let englishTriggers = [
        "remind me to ",
        "remind me about ",
        "don't forget to ",
        "dont forget to ",
        "remember to ",
    ]

    private static let russianTriggers = [
        "напомни мне ",
        "напомни ",
        "не забыть ",
        "не забудь ",
    ]

    private static let timeHintPatterns = [
        #"(?i)\b(tomorrow(?:\s+(?:morning|afternoon|evening|night))?(?:\s+at\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)?)?)\b"#,
        #"(?i)\b(today(?:\s+at\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)?)?|tonight|this\s+(?:evening|afternoon|morning))\b"#,
        #"(?i)\b(next\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|week))\b"#,
        #"(?i)\b(on\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b"#,
        #"(?i)\b(in\s+\d+\s+(?:minutes?|hours?|days?))\b"#,
        #"(?i)\b(at\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)?)\b"#,
        #"(?i)(завтра(?:\s+(?:утром|днём|днем|вечером))?(?:\s+в\s+\d{1,2}(?::\d{2})?)?)"#,
        #"(?i)(сегодня(?:\s+(?:вечером|днём|днем))?(?:\s+в\s+\d{1,2}(?::\d{2})?)?)"#,
        #"(?i)(через\s+\d+\s+(?:минут[уы]?|час(?:а|ов)?|дн(?:я|ей))?)"#,
        #"(?i)(в\s+\d{1,2}:\d{2})"#,
    ]

    static func extract(from text: String) -> [SpokenReminder] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let sentences = splitSentences(trimmed)
        var results: [SpokenReminder] = []
        var seenTitles = Set<String>()

        for sentence in sentences {
            guard let reminder = matchReminder(in: sentence) else { continue }
            let key = reminder.title.lowercased()
            guard seenTitles.insert(key).inserted else { continue }
            results.append(reminder)
        }
        return results
    }

    private static func matchReminder(in sentence: String) -> SpokenReminder? {
        let triggers = englishTriggers + russianTriggers
        for trigger in triggers {
            guard let range = sentence.range(of: trigger, options: [.caseInsensitive, .diacriticInsensitive]) else {
                continue
            }
            if range.lowerBound > sentence.startIndex {
                let before = sentence[sentence.index(before: range.lowerBound)]
                guard before.isWhitespace || ",;:—-(".contains(before) else { continue }
            }
            let rawBody = String(sentence[range.upperBound...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " .!?,;:\n\t\"'"))
            guard rawBody.count >= 3 else { continue }

            let hint = extractTimeHint(from: rawBody)
            let cleanedTitle = capitalizeFirst(rawBody)
            return SpokenReminder(
                title: cleanedTitle,
                timeHint: hint,
                sourceExcerpt: sentence.trimmingCharacters(in: .whitespacesAndNewlines),
                isPinned: false
            )
        }
        return nil
    }

    private static func extractTimeHint(from text: String) -> String? {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        for pattern in timeHintPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: fullRange),
                  match.range.location != NSNotFound else {
                continue
            }
            let found = ns.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
            if !found.isEmpty { return found }
        }
        return nil
    }

    private static func splitSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var out: [String] = []
        var current = ""
        for idx in chars.indices {
            let ch = chars[idx]
            if ch == "\n" {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { out.append(piece) }
                current = ""
                continue
            }
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" {
                let isBoundary = (idx + 1 == chars.count) || chars[idx + 1].isWhitespace
                if isBoundary {
                    let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { out.append(piece) }
                    current = ""
                }
            }
        }
        let remainder = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty { out.append(remainder) }
        return out
    }

    private static func capitalizeFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
