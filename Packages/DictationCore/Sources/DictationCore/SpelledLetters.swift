import Foundation

/// Joins an abbreviation the recognizer wrote letter by letter.
///
/// Letters said one after another often come out apart, small and with a full
/// stop each: "export it as a p. d. f.", "the c. e. o. spoke", "Update the
/// S. d.K". One word in capitals is meant: "PDF", "CEO", "SDK".
///
/// Three letters or more are joined when at least one has a full stop and one
/// is small. Initials ("J. R. R. Tolkien"), "e. g.", "a. m.", an article
/// before the letters and the letters of the alphabet in a row stay. An "s"
/// without a full stop at the end is a plural: "the SMBs". Two letters, and
/// letters without a full stop, are joined only when they make one of the
/// known abbreviations. English and Cyrillic texts only: "u. s. w." and
/// "s. r. o." are right as they are.
///
/// Mirrors `core/ramble-text/src/spelled.rs`.
enum SpelledLetters {
    /// Joined from any letters in a row, with full stops or without.
    static let known: Set<String> = [
        "API", "AWS", "CDN", "CEO", "CFO", "CLI", "COO", "CPU", "CRM", "CSS", "CSV", "CTO", "DNS", "FAQ", "GPU", "HTML",
        "HTTP", "IDE", "JWT", "KPI", "LLM", "MCP", "MVP", "NDA", "NPM", "PDF", "RAM", "RSS", "SDK", "SEO", "SMS", "SQL",
        "SSD", "SSH", "SSL", "TLS", "URL", "USB", "VPN", "XML",
    ]

    /// Two letters that are joined when both have a full stop.
    static let knownPairs: Set<String> = [
        "AI", "CI", "CV", "EU", "HR", "ID", "IP", "PC", "QA", "TV", "UI", "UK", "US", "UX", "VP",
    ]

    /// Written small.
    static let small: Set<String> = ["MPH", "KPH", "FPS", "SRC"]

    /// A name follows these, so the full stop of the last letter is not the
    /// end of a sentence.
    static let titles: Set<String> = ["CEO", "CFO", "COO", "CTO", "VP"]

    /// Words that only English has.
    static let english: Set<String> = [
        "the", "and", "this", "that", "with", "have", "are", "you", "our", "your", "what", "which", "from", "it's", "their",
        "was", "were", "they", "has",
    ]

    /// Join every abbreviation in `text`.
    static func join(_ text: String) -> String {
        guard hasLettersInARow(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        guard pieces.items.contains(where: { piece in
            piece.text.unicodeScalars.contains { ("а"..."я").contains($0) } || english.contains(piece.word)
        }) else { return text }

        var changed = false
        var index = 0
        while index < pieces.items.count {
            if let found = abbreviation(pieces.items, at: index) {
                pieces.items[found.start].text = found.written
                pieces.items.removeSubrange((found.start + 1)..<found.end)
                changed = true
                index = found.start + 1
            } else {
                index += 1
            }
        }
        return changed ? pieces.rendered : text
    }

    /// Whether two single letters stand side by side anywhere.
    private static func hasLettersInARow(_ text: String) -> Bool {
        var before = false
        for word in text.split(whereSeparator: \.isWhitespace) {
            let count = word.utf8.count
            // Nearly every word is longer than its letters and full stops can be.
            let single = (count < 3 || word.contains(".")) && letters(word) != nil
            if single, before || count > 2 { return true }
            before = single
        }
        return false
    }

    /// One or more letters with a full stop between them: "p.", "d.K", "x",
    /// and the marks after the last: "f.,".
    private struct Letters {
        var text: String
        var stops: Int
        /// Whether the last letter has a full stop.
        var ends: Bool
        var marks: String
    }

    private static func letters(_ word: some StringProtocol) -> Letters? {
        let bytes = Array(word.utf8)
        var bodyEnd = bytes.count
        while bodyEnd > 0, ",?!;:".utf8.contains(bytes[bodyEnd - 1]) { bodyEnd -= 1 }
        guard bodyEnd > 0 else { return nil }
        var text = ""
        var stops = 0
        for (index, byte) in bytes[..<bodyEnd].enumerated() {
            let isLetter = (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20)
            if index % 2 == 0, isLetter {
                text.unicodeScalars.append(Unicode.Scalar(byte))
            } else if index % 2 == 1, byte == UInt8(ascii: ".") {
                stops += 1
            } else {
                return nil
            }
        }
        return Letters(
            text: text,
            stops: stops,
            ends: bytes[bodyEnd - 1] == UInt8(ascii: "."),
            marks: String(decoding: bytes[bodyEnd...], as: UTF8.self)
        )
    }

    /// The abbreviation that begins at `index`: its first piece, the one after
    /// its last, and how it is written.
    private static func abbreviation(
        _ items: [WrittenForms.Piece],
        at index: Int
    ) -> (start: Int, end: Int, written: String)? {
        // In the middle of a run nothing begins.
        if index > 0, !items[index - 1].locked, letters(items[index - 1].text)?.marks.isEmpty == true { return nil }
        var run: [Letters] = []
        for item in items[index...] {
            guard !item.locked, let found = letters(item.text) else { break }
            run.append(found)
            if !found.marks.isEmpty { break }
        }
        guard !run.isEmpty else { return nil }
        var start = 0
        var end = run.count
        // "based on a i. and": the first full stop is often missing, and no
        // word "i." can follow an article.
        let isAI = run.count == 2 && isBare(run[0]) && run[0].text == "a" && run[1].text == "i" && run[1].stops == 1
        if !isAI, !known.contains(spelled(run[...]).uppercased()) {
            if isBare(run[0]) { start = 1 }
            if end > start, isBare(run[end - 1]), run[end - 1].marks.isEmpty { end -= 1 }
            let opening = spelled(run[start..<end]).lowercased()
            let followsNumber = index + start > 0
                && items[index + start - 1].text.utf8.first.map { (48...57).contains($0) } == true
            if opening.hasPrefix("eg") || opening.hasPrefix("ie")
                || ((opening.hasPrefix("am") || opening.hasPrefix("pm")) && followsNumber) {
                return nil
            }
        }
        let letters = run[start..<end]
        let said = spelled(letters)
        var written = said.uppercased()
        let stops = letters.reduce(0) { $0 + $1.stops }
        let isSmall = said != written
        let next = index + end < items.count ? items[index + end].text : ""
        let beforeAName = next.first?.isUppercase == true
        let joins: Bool
        switch said.count {
        case 0, 1: joins = false
        case 2:
            joins = isAI || knownPairs.contains(written) && stops == 2
                && (isSmall || (letters.count == 2 && !beforeAName))
        default: joins = known.contains(written) || (stops > 0 && isSmall && !isAlphabet(written))
        }
        guard joins, let last = letters.last else { return nil }
        // "L. p. s": more than one LP.
        if last.stops == 0, last.text == "s", !known.contains(written) {
            written.removeLast()
            written.append("s")
        }
        if small.contains(written) { written = written.lowercased() }
        let ends = last.ends && last.marks.isEmpty
            && (next.isEmpty || (beforeAName && !titles.contains(written))
                || FalseStops.opensACommand(items[(index + end)...].prefix(4).map { $0.text[...] }))
        return (index + start, index + end, written + (ends ? "." : "") + last.marks)
    }

    private static func spelled(_ run: ArraySlice<Letters>) -> String {
        run.reduce(into: "") { $0 += $1.text }
    }

    private static func isBare(_ part: Letters) -> Bool {
        part.stops == 0 && ["a", "A", "i", "I"].contains(part.text)
    }

    /// "A. b. c.": the letters themselves are meant.
    private static func isAlphabet(_ letters: String) -> Bool {
        zip(letters.utf8, letters.utf8.dropFirst()).allSatisfy { $0 + 1 == $1 }
    }
}
