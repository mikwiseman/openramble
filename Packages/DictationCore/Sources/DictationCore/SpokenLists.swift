import Foundation

/// Turns explicit spoken bullet cues in prose mode into clean Markdown bullets.
///
/// Only runs when `mode == .prose` (Mail, Notes, Slack, browsers, docs) and never
/// in terminals or code editors where an unexpected newline can run a command.
/// Conservative by design: only unambiguous bullet cues ("new bullet", "bullet point",
/// "новый пункт", "буллет") trigger formatting, and text inside protected spans
/// (backticks, paths, flags) is never modified. The recognizer writes "буллет" as
/// "булет" or "bullet" too. The English word is a cue only before a Russian one.
public enum SpokenLists {
    private static let bulletCues: [String] = [
        "bullet point",
        "new bullet",
        "новый пункт",
        "буллет",
        "булет",
    ]
    /// Loanwords the recognizer writes in English at the start of a Russian item.
    private static let loanwords = "meeting|email|deploy|review|call"
    /// "0,5", "5-6" or "15:30". Not "2.0", which is a version, and not "1:0" or
    /// "78:65", which are scores and chess clocks.
    private static let quantity = "[0-9]+[,–-][0-9]+|(?:[01]?[0-9]|2[0-3]):[0-5][0-9]"
    /// The words that make a sentence the heading of a list: "Вот задачи."
    private static let headings: Set<String> = ["список", "задачи", "план", "рецепт"]
    /// What a heading can be for: "План на день." "Рецепт на столе." is a sentence.
    private static let days: Set<String> = [
        "сегодня", "завтра", "день", "утро", "вечер", "неделю", "месяц", "год",
        "понедельник", "вторник", "среду", "четверг", "пятницу", "субботу", "воскресенье",
    ]

    /// "пункт первый", "пункт второй": cues only in a list.
    private static let ordinals = [
        "первый", "второй", "третий", "четвертый", "пятый", "шестой", "седьмой", "восьмой", "девятый", "десятый",
    ]
    /// Errands that nobody runs with the clause of a contract. "Пункт первый
    /// исключить, пункт второй изложить так" is no list.
    private static let errands: Set<String> = [
        "купить", "заказать", "приготовить", "позвонить", "встретиться", "заехать", "съездить", "сходить",
    ]

    /// "bullet" with Russian after it. `unclear` also takes what may as well
    /// follow a name, "Bullet 5-6 мм", "Bullet meeting у нас", and an errand in
    /// English, "bullet call Anna".
    private static func latinBullet(unclear: Bool) -> String {
        // A quantity or a product like GitHub can precede the Russian word.
        // Require a capital after the first letter so "Bullet Journal" stays prose.
        "bullet(?=[,:;.]?\\s+(?:" + (unclear ? "(?-i:(?:\(loanwords))\\s+[A-Z])|" : "")
            + "(?:(?:[0-9]+|(?-i:[A-Za-z]+[A-Z][A-Za-z]*)"
            + (unclear ? "|\(quantity)|\(loanwords)" : "") + ")\\s+)?[а-яё]))"
    }

    static func opensLatinBullet(_ text: String) -> Bool {
        text.range(
            of: latinBullet(unclear: false), options: [.regularExpression, .anchored, .caseInsensitive]) != nil
    }

    /// Where the cues start and the items after them. An unclear "Bullet" is
    /// somebody's name unless it stands in a run of two or more that is a list.
    static func cues(in text: String, protecting spans: [ProtectedSpan]) -> [NSRange] {
        let nsText = text as NSString
        let protected = utf16Ranges(for: spans, in: text)
        var cues = scan(text, protecting: protected, unclear: false)
        var runs: [[NSRange]] = []
        for cue in scan(text, protecting: protected, unclear: true) {
            if let last = runs.last?.last.map(NSMaxRange),
               isOneItem(nsText.substring(with: NSRange(location: last, length: cue.location - last))) {
                runs[runs.count - 1].append(cue)
            } else {
                runs.append([cue])
            }
        }
        for run in runs where run.count > 1 && isAList(run, in: nsText) {
            cues.removeAll { cue in run.contains { NSIntersectionRange($0, cue).length > 0 } }
            cues += run
        }
        return cues.sorted { $0.location < $1.location }
    }

    /// Whether a run is a list: numbers counting up from an errand, or bullets
    /// under a heading or with "call Anna" among them, which nobody says of a name.
    private static func isAList(_ run: [NSRange], in text: NSString) -> Bool {
        let numbers = run.map { cue in
            ordinals.firstIndex { text.substring(with: cue).lowercased().contains($0) }
        }
        if numbers.allSatisfy({ $0 == nil }) {
            return endsWithAHeading(text.substring(to: run[0].location))
                || run.contains { isACall(text.substring(from: NSMaxRange($0))) }
        }
        let errand = text.substring(from: NSMaxRange(run[0])).prefix { !$0.isWhitespace }.lowercased()
        return errands.contains(errand) && numbers == run.indices.map { $0 }
    }

    /// Whether an item is "call Anna" and no more.
    private static func isACall(_ item: String) -> Bool {
        let words = item.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        guard words.count > 1, words[0] == "call", let first = words[1].first, let last = words[1].last else { return false }
        return first.isASCII && first.isUppercase && (words.count == 2 || ",.!?".contains(last))
    }

    /// Whether nothing but an item stands between two cues: a sentence after
    /// it ends the list.
    private static func isOneItem(_ between: String) -> Bool {
        (between as NSString).range(of: "[.!?]\\s|\\n[\\s\\S]", options: .regularExpression).location == NSNotFound
    }

    /// Whether the last sentence is a heading and nothing else: "Вот задачи.",
    /// "План на день." In "План сорвался." something is said about the plan.
    private static func endsWithAHeading(_ text: String) -> Bool {
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        guard let mark = text.popLast(), mark == "." || mark == ":" else { return false }
        // A Windows line break is one character here.
        let last = text.split(omittingEmptySubsequences: false) { $0 == "\r\n" || ".!?:\n".contains($0) }.last ?? ""
        var words = last.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "вот" { words.removeFirst() }
        guard let heading = words.first, headings.contains(heading) else { return false }
        return words.count == 1 || words.count == 3 && words[1] == "на" && days.contains(words[2])
    }

    /// Every place that reads like a cue, `unclear` ones too. Those can also
    /// come after a comma, which goes with them.
    private static func scan(_ text: String, protecting spans: [NSRange], unclear: Bool) -> [NSRange] {
        let cuePattern = bulletCues
            .map { $0.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+") }
            .joined(separator: "|") + "|"
        let unclearCue = latinBullet(unclear: unclear) + (unclear ? "|пункт\\s+(?:" + ordinals.joined(separator: "|") + ")" : "")
        // Match cue at start of text, after sentence punctuation, or after newline/colon,
        // optionally followed by a comma/colon/period and whitespace before the item text.
        let pattern = "(?:(?:^|(?<=[.!?:\\n]))\\s*(?:" + cuePattern + unclearCue + ")"
            + (unclear ? "|,\\s*(?:\(unclearCue))" : "") + ")[,:;.]?\\s+(?=\\S)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map(\.range)
            .filter { cue in !spans.contains { NSIntersectionRange($0, cue).length > 0 } }
    }

    public static func format(
        _ text: String,
        mode: PromptMode,
        protecting spans: [ProtectedSpan] = []
    ) -> String {
        guard mode == .prose, !text.isEmpty else { return text }

        let protectedNSRanges = utf16Ranges(for: spans, in: text)
        let matches = cues(in: text, protecting: spans)

        var result = text
        for i in matches.indices.reversed() {
            let match = matches[i]
            guard let range = Range(match, in: result) else { continue }
            // Keep a line break already there, unless it belongs to the previous cue.
            let touchesCue = i > 0 && NSMaxRange(matches[i - 1]) == match.location
            let startsLine = !touchesCue && result.utf8[..<range.lowerBound].last == UInt8(ascii: "\n")
            let prefix = range.lowerBound == result.startIndex || startsLine ? "- " : "\n- "
            // Capitalize the first character of the bullet item if it is lowercase.
            let afterCue = range.upperBound
            var replacement = prefix
            if afterCue < result.endIndex,
               !protectedNSRanges.contains(where: { NSLocationInRange(NSMaxRange(match), $0) }) {
                let firstChar = result[afterCue]
                let upper = String(firstChar).uppercased()
                if upper != String(firstChar) {
                    replacement += upper
                    let extendedRange = range.lowerBound..<result.index(after: afterCue)
                    result.replaceSubrange(extendedRange, with: replacement)
                    continue
                }
            }
            result.replaceSubrange(range, with: replacement)
        }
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
}
