import Foundation

/// Writes an English number said in words the way it is written: in digits.
///
/// The recognizer writes some numbers in digits itself and leaves most of them
/// in words, so the same person gets "2026" in one sentence and "twenty twenty
/// six" in the next.
///
/// - Ten and above in digits: "twenty five chairs" is "25 chairs", "fifteen
///   thousand" is "15,000", "two point five million" is "2.5 million". Below
///   ten a number stays a word, unless it is money, a percent, a decimal, a
///   time with "a.m." or after a word like "version" or "page".
/// - "$25", "15%", "3:30" (only where a time can stand), "5 p.m.", "1999",
///   "the 1980s", "December 23", "the 21st of January", "the 23rd floor",
///   "10 to 15 minutes", "24/7", "50/50", "404", "555-0142".
///
/// **When in doubt, keep.** Two numbers side by side that are neither a year
/// nor a time stay words, and so do "a hundred", "one of them", "nine to
/// five", "ten to nine", "half past ten", "one two three", "the eleventh
/// hour", a name ("Ocean's Eleven") and anything in backticks or a path.
enum EnglishNumbers {
    /// Write every English number said in words in `text` in digits.
    static func write(_ text: String) -> String {
        guard triggers.isIn(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        let joined = joinDayHalves(&pieces.items)
        let tokens = tokens(of: pieces.items)
        guard tokens.contains(where: { !$0.locked && isNumberPart($0.word) }) else {
            return joined ? pieces.rendered : text
        }
        let isEnglish = tokens.contains { englishWords.contains($0.word) }
        let edits = Reader(tokens: tokens, isEnglish: isEnglish).edits()
        for edit in edits.sorted(by: { $0.start > $1.start }) {
            let first = tokens[edit.start], last = tokens[edit.end - 1]
            pieces.items[first.piece].text = first.prefix + edit.text + last.suffix + last.tail
            if last.piece > first.piece {
                pieces.items.removeSubrange((first.piece + 1)...last.piece)
            }
        }
        return joined || !edits.isEmpty ? pieces.rendered : text
    }

    /// "6:45 p. m." is "6:45 p.m.", also as "p. m", "p m" and after a comma:
    /// the recognizer hears two letters. "7.45 p.m." is "7:45 p.m.".
    private static func joinDayHalves(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 1
        while index < items.count {
            changed = joinTwoLetters(&items, at: index) || changed
            if !items[index - 1].locked, dayHalves.contains(items[index].word),
               let time = withColon(items[index - 1].text) {
                items[index - 1].text = time
                changed = true
            }
            index += 1
        }
        return changed
    }

    private static func joinTwoLetters(_ items: inout [WrittenForms.Piece], at index: Int) -> Bool {
        guard index + 1 < items.count, ["a.", "p.", "A.", "P.", "a", "p"].contains(items[index].text),
              !items[index].locked, !items[index + 1].locked, items[index + 1].word == "m",
              ["", ","].contains(items[index - 1].tail), endsInNumber(items[index - 1].word) else { return false }
        let marks = items[index + 1].tail.drop { $0 == "." }
        items[index].text = items[index].core + ".m." + marks
        items.remove(at: index + 1)
        items[index - 1].text = items[index - 1].core
        return true
    }

    /// "7:45" for "7.45".
    private static func withColon(_ text: String) -> String? {
        let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].utf8.count), parts[1].utf8.count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }) else { return nil }
        return parts.joined(separator: ":")
    }

    private static let dayHalves: Set<String> = ["a.m", "p.m", "am", "pm"]

    /// "6:45", "five", "three-thirty", "o'clock": what a time ends in.
    private static func endsInNumber(_ word: String) -> Bool {
        if let first = word.utf8.first, (0x30...0x39).contains(first) { return true }
        return word.split(separator: "-", omittingEmptySubsequences: false).allSatisfy { part in
            small(String(part)) != nil || part == "oh" || part == "o'clock"
        }
    }

    // MARK: Words

    /// One of these is in every text this changes; "m" is the end of "p.m.".
    private static let triggers = AsciiWords(
        Array(smalls.keys) + Array(ordinals.keys) + Array(scales.keys) + ["hundred", "m", "am", "pm"]
    )

    /// Whether a lowercased plain word is an English number word.
    static func isNumberWord(_ word: String) -> Bool {
        smalls[word] != nil || ordinals[word] != nil || decades[word] != nil || scales[word] != nil
            || word == "hundred" || word == "zero" || word == "oh"
    }

    /// One to nineteen and the tens. "Zero" and "oh" are only digits.
    static func small(_ word: String) -> Int? { smalls[word] }

    private static let smalls: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50, "sixty": 60,
        "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
        "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15,
        "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30,
        "fortieth": 40, "fiftieth": 50, "sixtieth": 60, "seventieth": 70, "eightieth": 80, "ninetieth": 90,
    ]

    /// "Eighties" in "the nineteen eighties".
    private static let decades: [String: Int] = [
        "twenties": 20, "thirties": 30, "forties": 40, "fifties": 50, "sixties": 60, "seventies": 70, "eighties": 80,
        "nineties": 90,
    ]

    private static let scales: [String: Int] = [
        "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000, "trillion": 1_000_000_000_000,
    ]

    private static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december",
    ]

    /// Words before a time of day.
    private static let timeBefore: Set<String> = [
        "at", "by", "until", "till", "til", "around", "about", "before", "after", "from", "to", "for", "is", "was",
        "it's", "between", "and", "or", "today", "tomorrow", "tonight", "monday", "tuesday", "wednesday", "thursday",
        "friday", "saturday", "sunday", "past", "since", "starts", "ends", "say", "maybe",
    ]

    /// Words after a time of day, and "" for none. Any other word may be what
    /// is counted: "at ten twenty people".
    private static let timeAfter: Set<String> = [
        "", "a", "am", "pm", "a.m", "p.m", "p", "today", "tomorrow", "tonight", "on", "in", "and", "or", "to", "but",
        "so", "for", "with", "when", "because", "sharp", "until", "till", "if", "then", "at", "every", "the", "we", "i",
        "i'll", "i'm", "he", "she", "they", "you", "it", "is", "was", "works", "instead", "please", "since", "after",
        "before", "this", "next", "my", "our", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
        "sunday", "from", "as", "just", "not", "would", "will", "should", "can", "could", "that", "though", "right",
        "it's", "that's", "we'll", "train", "flight", "meeting", "call", "slot", "appointment", "bus", "class",
        "session", "show", "standup",
    ]

    /// What has a time of its own: "the three thirty train".
    private static let timedThings: Set<String> = [
        "train", "flight", "meeting", "call", "slot", "appointment", "bus", "class", "session", "show", "standup", "one",
    ]

    /// Words whose number is written in digits even below ten, and without a
    /// comma: "version 5", "port 3000", "room 312".
    private static let labels: Set<String> = [
        "version", "page", "pages", "chapter", "figure", "slide", "episode", "port", "ios", "android", "iphone",
        "python", "node", "windows", "gpt", "macos",
    ]

    /// Words before a number read in pairs: "room twelve forty five".
    private static let codes: Set<String> = [
        "room", "flight", "route", "highway", "bus", "order", "number", "gate", "suite", "apartment", "building",
        "port", "error", "code", "status", "boeing", "ticket", "extension", "pin", "zip", "invoice", "case", "id",
    ]

    /// A number said digit by digit is near one of these, or is no countdown.
    private static let digitsNear: Set<String> = [
        "code", "pin", "number", "port", "extension", "call", "text", "dial", "id", "zip", "flight", "order", "ticket",
        "password", "error", "status", "phone", "room", "invoice", "is",
    ]

    private static let streets: Set<String> = ["street", "avenue", "road", "drive", "lane", "boulevard"]

    /// What lasts "thirty seconds", said as "a thirty second clip".
    private static let lasting: Set<String> = [
        "clip", "clips", "video", "videos", "timer", "delay", "timeout", "ad", "ads", "pause", "window", "break",
        "limit", "take", "recording", "sound", "spot", "countdown", "wait", "demo", "pitch", "commercial", "rest",
        "intro", "read", "response", "silence", "interval", "rule", "hold", "warning", "sprint", "plank", "loop", "gap",
        "cooldown",
    ]

    /// Words that end in "s" and are not what is counted.
    private static let notCounted: Set<String> = [
        "is", "was", "has", "its", "this", "us", "as", "does", "always", "works", "vs", "plus", "it's", "that's", "his",
        "he's", "she's", "perhaps", "starts", "ends", "looks", "seems", "gives", "makes", "needs", "less",
    ]

    private static let countedWithoutS: Set<String> = [
        "people", "men", "women", "children", "percent", "per", "more", "other",
    ]

    /// Words only English has among those that make its text, so "ten" and
    /// "six" in Polish or French stay what they are.
    private static let englishWords: Set<String> = [
        "the", "and", "my", "this", "that", "have", "are", "you", "it's", "for", "at", "from", "with", "i", "to",
        "about", "of", "people", "minutes", "it", "we", "our", "they", "there", "percent", "dollars", "than", "by", "or",
        "a",
    ]

    /// Number words that other languages have too.
    private static let sharedWords: Set<String> = ["ten", "six", "one", "million", "and", "point"]

    /// Words before a year: "in two thousand and four".
    private static let yearBefore: Set<String> = ["in", "since", "by", "until", "from", "of", "before", "after"]

    /// What follows the hour of "ten to nine", with "" for nothing.
    private static let clockEnds: Set<String> = [
        "", "o'clock", "in", "a.m", "p.m", "am", "pm", "now", "already", "and", "when", "so", "on",
    ]

    private static let ordinalBefore: Set<String> = [
        "the", "his", "her", "my", "our", "their", "your", "on", "monday", "tuesday", "wednesday", "thursday", "friday",
        "saturday", "sunday", "every",
    ]

    private static let ordinalAfter: Set<String> = [
        "of", "century", "floor", "place", "birthday", "street", "avenue", "anniversary", "amendment",
    ]

    /// Words before "may" and "march" that make them months, written small.
    private static let monthBefore: Set<String> = [
        "on", "by", "of", "until", "till", "since", "before", "after", "from", "to", "for", "is", "was", "and", "or",
        "through", "around", "due", "born",
    ]

    /// What can follow "december twenty" when it is a day, "" for nothing.
    private static let dayAfter: Set<String> = [
        "", "at", "and", "or", "to", "through", "until", "is", "was", "for", "in", "from",
    ]

    /// What stands before a time said with "oh": "at six oh five".
    private static let clockBefore: Set<String> = [
        "at", "by", "until", "till", "til", "around", "about", "before", "after", "from", "since",
    ]

    /// "The alarm is set for six oh five".
    private static let setFor: Set<String> = ["set", "scheduled", "booked", "planned", "alarm", "table", "reservation"]

    private static let zeros: Set<String> = ["oh", "o", "o'"]

    private static func isNumberPart(_ word: String) -> Bool {
        smalls[word] != nil || ordinals[word] != nil || scales[word] != nil || word == "hundred"
    }

    /// One word, or one part of a word with hyphens: "twenty-five" is two.
    struct Token {
        let piece: Int
        let word: String
        let prefix: String
        /// What follows the number in the same word: "-year-old".
        let suffix: String
        let tail: String
        let isCapital: Bool
        let opensWord: Bool
        let endsWord: Bool
        let locked: Bool
    }

    private static let openingMarks: Set<Unicode.Scalar> = ["(", "\"", "«", "“", "'"]
    /// A closing bracket or quote belongs to what follows the word.
    private static let closingMarks: Set<Unicode.Scalar> = [")", "\"", "»", "”", ".", ",", "?", "!"]

    private static func tokens(of items: [WrittenForms.Piece]) -> [Token] {
        var result: [Token] = []
        result.reserveCapacity(items.count)
        for (piece, item) in items.enumerated() {
            let core = item.core
            let scalars = core.unicodeScalars
            let start = scalars.firstIndex { !openingMarks.contains($0) } ?? scalars.endIndex
            var end = scalars.endIndex
            while end > start {
                let before = scalars.index(before: end)
                guard closingMarks.contains(scalars[before]) else { break }
                end = before
            }
            let word = String(core[start..<end])
            let prefix = String(core[..<start])
            let tail = String(core[end...]) + item.tail
            append(word, piece: piece, prefix: prefix, tail: tail, locked: item.locked, to: &result)
        }
        return result
    }

    /// The tokens of one word: every part that is a number, or the whole word.
    private static func append(
        _ word: String, piece: Int, prefix: String, tail: String, locked: Bool, to result: inout [Token]
    ) {
        var numbers: [Substring] = []
        var rest = ""
        if word.utf8.contains(UInt8(ascii: "-")) {
            let parts = word.split(separator: "-", omittingEmptySubsequences: false)
            numbers = Array(parts.enumerated().prefix { index, part in
                let part = part.lowercased()
                return isNumberPart(part) || (index > 0 && part == "oh")
            }.map(\.element))
            if !numbers.isEmpty, numbers.count < parts.count {
                rest = "-" + parts[numbers.count...].joined(separator: "-")
            }
        }
        if numbers.isEmpty { numbers = [word[...]] }
        for (index, part) in numbers.enumerated() {
            let isLast = index + 1 == numbers.count
            result.append(Token(
                piece: piece,
                word: part.lowercased(),
                prefix: index == 0 ? prefix : "",
                suffix: isLast ? rest : "",
                tail: isLast ? tail : "",
                isCapital: part.unicodeScalars.first?.properties.isUppercase == true,
                opensWord: index == 0,
                endsWord: isLast,
                locked: locked
            ))
        }
    }

    // MARK: Writing

    private static func withCommas(_ value: Int) -> String {
        let digits = String(value)
        guard digits.utf8.count > 3 else { return digits }
        var result = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.utf8.count - index).isMultiple(of: 3) { result.append(",") }
            result.append(digit)
        }
        return result
    }

    private static func withEnding(_ value: Int) -> String {
        let ending = switch (value % 100, value % 10) {
        case (11...13, _): "th"
        case (_, 1): "st"
        case (_, 2): "nd"
        case (_, 3): "rd"
        default: "th"
        }
        return withCommas(value) + ending
    }

    /// "05" in "3:05" and "$4.05".
    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : String(value)
    }

    private static func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst()
    }

    struct Edit {
        var start: Int
        var end: Int
        var text: String
    }

    /// What to write, and the word to go on from.
    private struct Reading {
        var edits: [Edit] = []
        var end: Int
    }

    /// A number as it was said: its value, where it ends, and how to write it.
    private struct Number {
        var end: Int
        var value: Int
        /// ".5" in "two point five", with every further part: ".12.3".
        var fraction = ""
        /// The word a round number ends in: "million" in "three million".
        var scale: Int?

        var isPlain: Bool { fraction.isEmpty }

        /// "25", "15,000", "2.5 million", "3 billion".
        func written(commas: Bool = true) -> String {
            if let scale, scale >= 1_000_000 {
                let name = switch scale {
                case 1_000_000: "million"
                case 1_000_000_000: "billion"
                default: "trillion"
                }
                return withCommas(value / scale) + fraction + " " + name
            }
            if scale == 1_000, !isPlain { return "\(value / 1_000)\(fraction) thousand" }
            return (commas && isPlain ? withCommas(value) : String(value)) + fraction
        }
    }

    // MARK: Reading

    private struct Reader {
        let tokens: [Token]
        let isEnglish: Bool

        func word(_ index: Int) -> String {
            tokens.indices.contains(index) && !tokens[index].locked ? tokens[index].word : ""
        }

        /// The word right before, with nothing between.
        func before(_ index: Int) -> String {
            joins(index) ? word(index - 1) : ""
        }

        /// The word right after `end`, with nothing between.
        func after(_ end: Int) -> String {
            joins(end) ? word(end) : ""
        }

        /// Whether the word at `index` follows the one before it with no mark.
        func joins(_ index: Int) -> Bool {
            follows(index, tail: "")
        }

        /// Whether only a comma stands between the word at `index` and the one
        /// before it.
        func partsWithComma(_ index: Int) -> Bool {
            follows(index, tail: ",")
        }

        private func follows(_ index: Int, tail: String) -> Bool {
            index > 0 && index < tokens.count && tokens[index - 1].tail == tail && tokens[index - 1].suffix.isEmpty
                && tokens[index].prefix.isEmpty && !tokens[index].locked
        }

        func opensSentence(_ index: Int) -> Bool {
            index == 0 || tokens[index - 1].tail.contains { WrittenForms.sentenceEnding.contains($0) || $0 == ":" }
        }

        /// "Ocean's Eleven": a capital in the middle of a sentence is a name.
        func isName(_ index: Int) -> Bool {
            tokens[index].isCapital && !opensSentence(index)
        }

        func edits() -> [Edit] {
            var edits: [Edit] = []
            var index = 0
            while index < tokens.count {
                guard !tokens[index].locked, tokens[index].opensWord else {
                    index += 1
                    continue
                }
                let found = read(index)
                // A number that ends inside a word ("thirty-somethings" is
                // whole, "two-three" is not) stays.
                edits += found.edits.filter { tokens[$0.start].opensWord && tokens[$0.end - 1].endsWord }
                index = max(found.end, index + 1)
            }
            return edits
        }

        /// What to write for the number or the date at `index`, and where to
        /// go on.
        func read(_ index: Int) -> Reading {
            if let found = date(index) ?? saidByDigits(index) ?? bareHundred(index) ?? ordinal(index) { return found }
            guard let first = number(index) ?? withArticle(index) else { return Reading(end: index + 1) }
            if isName(index) || (!isEnglish && !isSurelyEnglish(index..<first.end)) { return Reading(end: first.end) }
            if let found = partedBySlash(index, first) ?? range(index, first) ?? pair(index, first) { return found }
            guard let (end, text) = single(index, first) else { return Reading(end: first.end) }
            return one(index, end, text)
        }

        func one(_ start: Int, _ end: Int, _ text: String) -> Reading {
            Reading(edits: [Edit(start: start, end: end, text: text)], end: end)
        }

        /// "Twenty" is only English, "ten" and "six" are words elsewhere too.
        func isSurelyEnglish(_ range: Range<Int>) -> Bool {
            range.contains { !sharedWords.contains(word($0)) }
        }

        // MARK: Numbers

        func smallAt(_ index: Int) -> (value: Int, end: Int)? {
            guard let value = small(word(index)) else { return nil }
            if value >= 20, joins(index + 1), let unit = small(word(index + 1)), unit < 10 {
                return (value + unit, index + 2)
            }
            return (value, index + 1)
        }

        func belowThousand(_ index: Int) -> (value: Int, end: Int)? {
            guard let (value, multiplierEnd) = smallAt(index) else { return nil }
            let countsHundreds = value < 10 || (value > 10 && value % 10 != 0)
            guard countsHundreds, after(multiplierEnd) == "hundred" else { return (value, multiplierEnd) }
            let hundreds = value * 100
            let end = multiplierEnd + 1
            // "between one hundred and fifty" has two numbers, not 150.
            let saidAnd = after(end) == "and" && joins(end + 1) && before(index) != "between"
            let rest = saidAnd ? end + 1 : end
            if joins(rest), let (more, last) = smallAt(rest) {
                let next = after(last)
                if next != "hundred", !(saidAnd && more < 10 && scales[next] != nil) { return (hundreds + more, last) }
            }
            return (hundreds, end)
        }

        /// A whole number with its scales, a decimal, or "two and a half
        /// million".
        func number(_ index: Int) -> Number? {
            if word(index) == "zero" {
                guard let (fraction, end) = fraction(index + 1) else { return nil }
                return scaled(Number(end: end, value: 0, fraction: fraction))
            }
            guard var (value, end) = belowThousand(index) else { return nil }
            if let (fraction, last) = fraction(end) {
                // "At one point five people left."
                let number = scaled(Number(end: last, value: value, fraction: fraction))
                let isMoment = value == 1 && ["at", "that", "this"].contains(before(index))
                if !isMoment || number.scale != nil || percent(number.end) != nil { return number }
                return Number(end: end, value: value)
            }
            var lowest = Int.max
            var total = 0
            var lastSaid: Int?
            while let size = scales[after(end)], size < lowest {
                total += value * size
                value = 0
                lowest = size
                lastSaid = size
                end += 1
                if let (more, last) = afterComma(end, below: size) {
                    (value, end, lastSaid) = (more, last, nil)
                    continue
                }
                let saidAnd = after(end) == "and"
                let next = saidAnd ? end + 1 : end
                // "Two thousand and four", not "two thousand and three hundred".
                guard joins(next), !(saidAnd && before(index) == "between"), let (more, last) = belowThousand(next),
                      !(saidAnd && more >= 100) else { break }
                (value, end, lastSaid) = (more, last, nil)
            }
            let whole = total + value
            if let size = lastSaid, !whole.isMultiple(of: size) || whole / size >= 1_000 { lastSaid = nil }
            return withHalf(Number(end: end, value: whole, scale: lastSaid))
        }

        /// "Eight thousand, eight hundred and forty-eight": the hundreds of
        /// the same number after a comma. "One thousand, two hundred, three
        /// hundred" is a list.
        func afterComma(_ end: Int, below size: Int) -> (value: Int, end: Int)? {
            guard partsWithComma(end), let (more, last) = belowThousand(end), more >= 100 else { return nil }
            if let next = scales[after(last)] { return next < size ? (more, last) : nil }
            let isList = after(last) == "and" || (partsWithComma(last) && belowThousand(last) != nil)
            return isList ? nil : (more, last)
        }

        /// "A hundred and ten" is 110. "A hundred" alone stays.
        func withArticle(_ index: Int) -> Number? {
            guard word(index) == "a", after(index + 1) == "hundred" else { return nil }
            let start = after(index + 2) == "and" ? index + 3 : index + 2
            guard joins(start), let (more, end) = smallAt(start), after(end) != "hundred" else { return nil }
            return scaled(Number(end: end, value: 100 + more))
        }

        /// "Its hundred and fiftieth year", "about hundred and twenty people".
        func bareHundred(_ index: Int) -> Reading? {
            guard word(index) == "hundred", !isName(index) else { return nil }
            let rest = after(index + 1) == "and" ? index + 2 : index + 1
            guard joins(rest) else { return nil }
            let end: Int, text: String
            if let (value, last) = ordinalAt(rest), value < 100 {
                (end, text) = (last, withEnding(100 + value))
            } else {
                guard let (value, last) = smallAt(rest) else { return nil }
                (end, text) = (last, String(100 + value))
            }
            let isMore = ["several", "few", "couple", "many", "some", "per", "point", "of"].contains(before(index))
                || ["hundred", "point"].contains(after(end)) || scales[after(end)] != nil
            return isMore ? Reading(end: end) : one(index, end, text)
        }

        /// "Nine slash fifteen", "nine slash fifteen slash twenty six".
        func partedBySlash(_ index: Int, _ first: Number) -> Reading? {
            var text = ""
            var last = first
            while true {
                guard last.isPlain, last.scale == nil, last.value < 2_100 else { return nil }
                text += String(last.value)
                guard after(last.end) == "slash", joins(last.end + 1), let next = number(last.end + 1) else { break }
                text += "/"
                last = next
            }
            return last.end > first.end ? one(index, last.end, text) : nil
        }

        /// "Point five" after a number: ".5"; "point three point one": ".3.1".
        /// A version is said with "dot" as often: "two dot four dot one".
        func fraction(_ index: Int) -> (text: String, end: Int)? {
            var written = ""
            var end = index
            while ["point", "dot"].contains(after(end)), joins(end + 1) {
                var at = end + 1
                var digits = ""
                while at == end + 1 || joins(at), let digit = digit(at) {
                    digits += String(digit)
                    at += 1
                }
                if digits.isEmpty {
                    guard let (value, last) = smallAt(at) else { break }
                    (digits, at) = (String(value), last)
                }
                written += "." + digits
                end = at
            }
            return written.isEmpty ? nil : (written, end)
        }

        /// A number with the scale after it: "two point five million".
        func scaled(_ number: Number) -> Number {
            guard let size = scales[after(number.end)] else { return number }
            return Number(end: number.end + 1, value: number.value * size, fraction: number.fraction, scale: size)
        }

        /// "Two and a half million" is "2.5 million", "twelve and a half"
        /// "12.5", "two and a half hours" stays.
        func withHalf(_ number: Number) -> Number {
            let end = number.end
            // "Six and a quarter percent", "two and three quarters percent".
            let quarters = switch (after(end + 1), after(end + 2)) {
            case ("a", "quarter"): ".25"
            case ("three", "quarters"), ("three", "quarter"): ".75"
            default: ""
            }
            if !quarters.isEmpty, after(end) == "and", number.scale == nil, percent(end + 3) != nil {
                return Number(end: end + 3, value: number.value, fraction: quarters)
            }
            guard number.scale == nil, number.value < 1_000, after(end) == "and", after(end + 1) == "a",
                  after(end + 2) == "half" else { return number }
            let half = Number(end: end + 3, value: number.value, fraction: ".5")
            if let size = scales[after(end + 3)], size >= 1_000_000 { return scaled(half) }
            return number.value >= 10 || percent(end + 3) != nil || after(end + 3) == "dollars" ? half : number
        }

        func digit(_ index: Int) -> Int? {
            let word = word(index)
            if word == "zero" || zeros.contains(word) { return 0 }
            return small(word).flatMap { $0 < 10 ? $0 : nil }
        }

        // MARK: What follows a number

        /// Where a percent after `end` ends.
        func percent(_ end: Int) -> Int? {
            switch after(end) {
            case "percent": end + 1
            case "per" where after(end + 1) == "cent": end + 2
            default: nil
            }
        }

        /// "a.m." after `end`, as it is written, and where it ends. The last
        /// full stop of "p.m." is in the tail.
        func dayHalf(_ end: Int) -> (text: String, end: Int)? {
            let word = after(end)
            guard dayHalves.contains(word), after(end + 1) != "i" else { return nil }
            let isCapital = tokens[end].isCapital && !word.contains(".")
            return (isCapital ? word.uppercased() : word, end + 1)
        }

        /// Whether a word after `end` is what the number counts.
        func isCounted(_ end: Int) -> Bool {
            let next = after(end)
            return countedWithoutS.contains(next)
                || (next.utf8.count > 2 && next.utf8.last == UInt8(ascii: "s") && !notCounted.contains(next))
        }

        // MARK: One number

        func single(_ index: Int, _ number: Number) -> (end: Int, text: String)? {
            let end = number.end
            let before = before(index)
            if let last = percent(end) { return (last, number.written() + "%") }
            if let (sign, cents, last) = withCents(number) {
                return (last, sign + withCommas(number.value) + "." + twoDigits(cents))
            }
            if ["dollars", "dollar"].contains(after(end)), number.value != 1 || !number.isPlain {
                return (end + 1, "$" + number.written())
            }
            if number.isPlain, (1...12).contains(number.value), let (half, last) = dayHalf(end) {
                return (last, "\(number.value) \(half)")
            }
            if !number.isPlain { return (end, number.written()) }
            if labels.contains(before) { return (end, number.written(commas: false)) }
            // "Minus five degrees", "four minutes and thirty eight seconds".
            if number.value < 10,
               (["minus", "plus"].contains(before) && after(end) == "degrees") || isPartOfALength(end) {
                return (end, String(number.value))
            }
            if number.value < 10 || ["past", "half"].contains(before) || isClockPhrase(number) { return nil }
            // "Quarter to ten".
            if before == "to", ["quarter", "half"].contains(word(index - 2)) { return nil }
            let commas = !isYear(index, number) && !codes.contains(before) && before != "colon"
            return (end, number.written(commas: commas))
        }

        /// Whether "minutes and thirty eight seconds" or "hours and ten
        /// minutes" stands after a small number: both are written the same way.
        func isPartOfALength(_ end: Int) -> Bool {
            let smaller: String
            switch after(end) {
            case "hour", "hours": smaller = "minutes"
            case "minute", "minutes": smaller = "seconds"
            default: return false
            }
            guard after(end + 1) == "and", joins(end + 2), let (value, last) = smallAt(end + 2) else { return false }
            return value >= 10 && after(last) == smaller
        }

        /// "In two thousand and four", "the year is two thousand eleven".
        func isYear(_ index: Int, _ number: Number) -> Bool {
            guard (1_000..<2_100).contains(number.value), !isCounted(number.end) else { return false }
            let before = before(index)
            if before == "year" || months.contains(before) { return true }
            return number.value > 2_000 && (
                yearBefore.contains(before)
                    || (["is", "was"].contains(before) && word(index - 2) == "year")
                    || (opensSentence(index) && ["was", "is", "will"].contains(after(number.end)))
            )
        }

        /// "Four dollars and fifty cents", "four pounds fifty".
        func withCents(_ number: Number) -> (sign: String, cents: Int, end: Int)? {
            let sign: String
            switch after(number.end) {
            case "dollars", "dollar": sign = "$"
            case "pounds", "pound": sign = "£"
            case "euros", "euro": sign = "€"
            default: return nil
            }
            guard number.isPlain, number.scale == nil else { return nil }
            let saidAnd = after(number.end + 1) == "and"
            let start = number.end + (saidAnd ? 2 : 1)
            guard joins(start), let (cents, end) = smallAt(start) else { return nil }
            if ["cents", "cent", "pence"].contains(after(end)) { return (sign, cents, end + 1) }
            let isWhole = tokens[end - 1].suffix.isEmpty && !isCounted(end) && after(end) != "hundred"
                && scales[after(end)] == nil && !(joins(end) && self.number(end) != nil)
            return !saidAnd && cents >= 10 && isWhole ? (sign, cents, end) : nil
        }

        /// "Ten to nine", "twenty past eleven": a time in words.
        func isClockPhrase(_ number: Number) -> Bool {
            guard [5, 10, 20, 25].contains(number.value),
                  ["to", "past", "after", "till", "til", "before"].contains(after(number.end)),
                  joins(number.end + 1), let hour = self.number(number.end + 1) else { return false }
            return hour.value <= 12 && hour.isPlain && clockEnds.contains(after(hour.end))
        }

        // MARK: Two numbers side by side

        /// "Nineteen ninety nine", "three thirty", "twenty four seven". Any
        /// other two numbers side by side stay words.
        func pair(_ index: Int, _ first: Number) -> Reading? {
            let middle = first.end
            guard first.isPlain, first.scale == nil, joins(middle) else { return nil }
            if let tens = decades[word(middle)], (17...20).contains(first.value) {
                return one(index, middle + 1, "\(first.value)\(tens)s")
            }
            // "Nineteen oh five", "three oh five", "Ubuntu twenty four zero four".
            let isPadded = zeros.contains(word(middle)) || (word(middle) == "zero" && first.value >= 10)
            let value: Int, end: Int
            if isPadded {
                guard joins(middle + 1), let digit = digit(middle + 1) else { return nil }
                (value, end) = (digit, middle + 2)
            } else {
                guard let second = number(middle) else { return nil }
                // "Twenty five hundred thousand" and the like.
                guard second.isPlain, second.value < 100 else { return Reading(end: second.end) }
                (value, end) = (second.value, second.end)
            }
            if joins(end), let more = number(end) { return Reading(end: more.end) }
            if isPadded, before(index) == "ubuntu" { return one(index, end, "\(first.value).0\(value)") }
            if first.value == 24, value == 7, !isPadded { return one(index, end, "24/7") }
            if first.value + value == 100, first.value % 10 == 0, !isPadded {
                return one(index, end, "\(first.value)/\(value)")
            }
            guard isPadded ? value < 10 : value >= 10 else { return Reading(end: end) }
            let before = before(index), next = after(end)
            if value < 60, (1...12).contains(first.value), let (half, last) = dayHalf(end) {
                return one(index, last, "\(first.value):\(twoDigits(value)) \(half)")
            }
            if value < 60, isTime(first.value, before: before, next: next) {
                return one(index, end, "\(first.value):\(twoDigits(value))")
            }
            let isYear = (17...20).contains(first.value) && !isCounted(end)
            // "Twelve forty five Main Street".
            let isHouse = streets.contains(next) || (first.value >= 10 && streets.contains(after(end + 1)))
            if isYear || isHouse || codes.contains(before) {
                return one(index, end, "\(first.value)\(twoDigits(value))")
            }
            return Reading(end: end)
        }

        /// Whether an hour stands where a time can: "at three thirty", "the
        /// three thirty train".
        func isTime(_ hour: Int, before: String, next: String) -> Bool {
            switch hour {
            case 1...12:
                timeAfter.contains(next) && timeBefore.contains(before)
                    || ["the", "my", "our", "a"].contains(before) && timedThings.contains(next)
            case 13...23: timeAfter.contains(next) && before == "at"
            default: false
            }
        }

        // MARK: Two numbers with a word between

        /// "Ten to fifteen minutes", "between eight and twelve", "sixteen by
        /// nine". Both are written the same way, and up to ten both stay words.
        func range(_ index: Int, _ first: Number) -> Reading? {
            let link = after(first.end)
            guard ["to", "or", "by", "through"].contains(link) || (link == "and" && before(index) == "between")
            else { return nil }
            let start = first.end + 1
            guard joins(start), !isName(start), let second = number(start) ?? withArticle(start) else { return nil }
            let end = second.end
            // Three numbers in a row or a time: each is read on its own.
            if joins(end), number(end) != nil || ["oh", "o'"].contains(word(end)) { return nil }
            func both(_ last: Int, _ one: String, _ two: String) -> Reading {
                Reading(edits: [
                    Edit(start: index, end: first.end, text: one), Edit(start: start, end: last, text: two),
                ], end: last)
            }
            let nothing = Reading(end: end)
            if link == "to", isClockPhrase(first) { return nothing }
            let inDollars = ["dollars", "dollar"].contains(after(end))
            // "Two to three hundred", "ten to fifteen thousand": the scale is
            // of both.
            var low = first
            var saidOnce: Int?
            if first.isPlain, first.scale == nil, first.value < 1_000 {
                let hundreds = second.value / 100
                if second.value < 1_000, second.value % 100 == 0, first.value < 10 {
                    if first.value >= hundreds || (first.value == 1 && hundreds > 2) { return nothing }
                    low.value = first.value * 100
                } else if let size = second.scale {
                    let high = second.value / size
                    if first.value >= high || (first.value == 1 && high > 3) { return nothing }
                    if inDollars, size == 1_000 {
                        low.value = first.value * size
                    } else {
                        saidOnce = size
                    }
                }
            }
            if let last = percent(end) { return both(last, low.written(), second.written() + "%") }
            if inDollars { return both(end + 1, "$" + low.written(), "$" + second.written()) }
            if first.isPlain, first.value <= 12, second.isPlain, second.value <= 12, let (half, last) = dayHalf(end) {
                return both(last, String(first.value), "\(second.value) \(half)")
            }
            if let size = saidOnce {
                return both(
                    end, String(first.value), size == 1_000 ? "\(second.value / size) thousand" : second.written()
                )
            }
            if max(low.value, second.value) <= 10, low.isPlain, second.isPlain { return nothing }
            return both(end, low.written(), second.written())
        }

        // MARK: Digit by digit

        /// "Four one five, five five five, two six seven one" and "four oh
        /// four".
        func saidByDigits(_ index: Int) -> Reading? {
            guard digit(index) != nil else { return nil }
            var digits: [Int] = []
            var at = index
            var hasMarks = false
            while at == index || joins(at) || partsWithMark(at), let digit = digit(at) {
                hasMarks = hasMarks || (at > index && !joins(at))
                digits.append(digit)
                at += 1
                if !tokens[at - 1].suffix.isEmpty { break }
            }
            if let found = tollFree(index) { return found }
            // "Five five five one hundred" goes on as another number.
            guard digits.count >= 3, !["hundred", "thousand", "million", "point", "percent"].contains(after(at))
            else { return nil }
            // "Oh two oh, seven nine four six, oh nine five eight".
            let isCounting = zip(digits, digits.dropFirst()).allSatisfy { $1 == $0 + 1 }
            if digits[0] == 0, digits.count >= 10, !isCounting { return one(index, at, withAZero(index, digits)) }
            if zeros.contains(word(index)) { return nil }
            if digits.count == 3, !hasMarks, let time = timeWithOh(index, digits) { return time }
            // "Seven, eight, nine, ten": somebody counts.
            var counted = at
            while joins(counted), small(word(counted)) != nil { counted += 1 }
            if counted > at { return Reading(end: counted) }
            if digits.count >= 8, before(index) == "plus" { return international(index, at, digits) }
            let step = digits[1] - digits[0]
            let isCount = zip(digits, digits.dropFirst()).allSatisfy { $1 - $0 == step }
            let isCode = (max(0, index - 4)..<index).contains { digitsNear.contains(word($0)) }
                && !(word(index - 1) == "is" && isCount)
            if !isCode, isCount || isCounted(at) { return Reading(end: at) }
            if hasMarks, digits.count < 5 { return Reading(end: at) }
            return one(index, at, Self.grouped(digits))
        }

        /// "At six oh five in the morning", "nine oh five p.m.".
        private func timeWithOh(_ index: Int, _ digits: [Int]) -> Reading? {
            guard digits[0] > 0, zeros.contains(word(index + 1)) else { return nil }
            let time = "\(digits[0]):0\(digits[2])"
            let end = index + 3
            if let (half, last) = dayHalf(end) { return one(index, last, time + " " + half) }
            let isSet = before(index) == "for" && setFor.contains(word(index - 2))
            guard timeAfter.contains(after(end)), isSet || clockBefore.contains(before(index)) else { return nil }
            return one(index, end, time)
        }

        /// The digits from `index` on, with a space where a pause parted them.
        private func withPauses(_ index: Int, _ digits: [Int]) -> String {
            var text = ""
            for (offset, digit) in digits.enumerated() {
                if offset > 0, !joins(index + offset) { text += " " }
                text += String(digit)
            }
            return text
        }

        /// "020 7946 0958", "07911 123456": as a pause parted it, or as
        /// Britain writes it.
        private func withAZero(_ index: Int, _ digits: [Int]) -> String {
            let text = withPauses(index, digits)
            guard digits.count == 11, !text.contains(" ") else { return text }
            if text.hasPrefix("020") { return "020 \(text.dropFirst(3).prefix(4)) \(text.suffix(4))" }
            return text.hasPrefix("07") ? "\(text.prefix(5)) \(text.suffix(6))" : text
        }

        /// "Plus four four, two zero, seven nine four six": the pauses part
        /// the number, "+44 20 7946".
        private func international(_ index: Int, _ end: Int, _ digits: [Int]) -> Reading {
            if digits.count == 11, digits[0] == 1 {
                return one(index - 1, end, "+1 " + Self.grouped(Array(digits.dropFirst())))
            }
            return one(index - 1, end, "+" + withPauses(index, digits))
        }

        /// "One eight hundred, five five five, zero one nine nine".
        private func tollFree(_ index: Int) -> Reading? {
            func goesOn(_ at: Int) -> Bool { joins(at) || partsWithComma(at) }
            guard word(index) == "one", goesOn(index + 1), word(index + 1) == "eight",
                  after(index + 2) == "hundred" else { return nil }
            var digits: [Int] = []
            var end = index + 3
            while digits.count < 7, goesOn(end), let digit = digit(end) {
                digits.append(digit)
                end += 1
            }
            guard digits.count == 7, !(goesOn(end) && digit(end) != nil) else { return nil }
            return one(index, end, "1-800-" + Self.grouped(digits))
        }

        /// Whether a comma stands before the word at `index`, whatever the
        /// word before it ends in.
        private func partsWithMark(_ index: Int) -> Bool {
            index < tokens.count && tokens[index - 1].tail == "," && tokens[index].prefix.isEmpty
        }

        /// "555-0142", "415-555-2671", "1-415-555-2671", and any other length
        /// in one.
        private static func grouped(_ digits: [Int]) -> String {
            let text = digits.map(String.init).joined()
            func part(_ range: Range<Int>) -> String { digits[range].map(String.init).joined() }
            switch digits.count {
            case 7: return part(0..<3) + "-" + part(3..<7)
            case 10: return part(0..<3) + "-" + part(3..<6) + "-" + part(6..<10)
            case 11 where digits[0] == 1: return "1-" + part(1..<4) + "-" + part(4..<7) + "-" + part(7..<11)
            default: return text
            }
        }

        // MARK: Ordinals and dates

        /// The ordinal at `index`: its value and where it ends.
        func ordinalAt(_ index: Int) -> (value: Int, end: Int)? {
            let word = word(index)
            if let value = ordinals[word] { return (value, index + 1) }
            // "Twenty first", "one hundred and first".
            var (value, end) = (0, index)
            if let hundreds = small(word), hundreds < 10 {
                guard after(index + 1) == "hundred" else { return nil }
                value = hundreds * 100
                end = after(index + 2) == "and" ? index + 3 : index + 2
                guard joins(end) else { return nil }
                if let last = ordinals[self.word(end)] { return (value + last, end + 1) }
            }
            guard let tens = small(self.word(end)), tens >= 20, let unit = ordinals[after(end + 1)], unit < 10
            else { return nil }
            return (value + tens + unit, end + 2)
        }

        /// How the ordinal at `index` is written, or that it stays.
        func ordinal(_ index: Int) -> Reading? {
            guard let (value, end) = ordinalAt(index) else { return nil }
            let stays = Reading(end: end)
            let before = before(index), next = after(end)
            if value % 10 == 2, value > 10, word(end - 1) == "second" {
                if lasting.contains(next) { return one(index, end, "\(value - 2)-second") }
                guard ordinalBefore.contains(before) || ordinalAfter.contains(next) else { return stays }
            }
            if isName(index) || value < 10 { return stays }
            // "One tenth", "a twentieth of it", "the eleventh hour".
            let isFraction = ["a", "an", "one"].contains(before) && end == index + 1
            if isFraction || (value == 11 && next == "hour") { return stays }
            return one(index, end, withEnding(value))
        }

        /// "December twenty third", "the fifth of march", each with its year.
        func date(_ index: Int) -> Reading? {
            if months.contains(word(index)) { return monthAndDay(index) }
            // "From the second to the ninth of february".
            if let (value, end) = ordinalAt(index), (1...31).contains(value),
               ["to", "through", "until", "till", "and", "or"].contains(after(end)), after(end + 1) == "the",
               joins(end + 2), ordinalAt(end + 2) != nil, !isName(index) {
                guard var both = date(end + 2) else { return nil }
                both.edits.insert(Edit(start: index, end: end, text: withEnding(value)), at: 0)
                return both
            }
            guard let (value, end) = ordinalAt(index), (1...31).contains(value), after(end) == "of" else { return nil }
            let month = end + 1
            guard months.contains(after(month)), !isName(index) else { return nil }
            return withYear(
                [
                    Edit(start: index, end: end, text: withEnding(value)),
                    Edit(start: month, end: month + 1, text: capitalized(word(month))),
                ],
                joint: " "
            )
        }

        func monthAndDay(_ index: Int) -> Reading? {
            let word = word(index)
            let before = before(index)
            // "We march first", "you may second that".
            if word == "may" || word == "march", !isName(index), !opensSentence(index), !before.isEmpty,
               !monthBefore.contains(before) { return nil }
            // "January twenty twenty five".
            if joins(index + 1), ordinalAt(index + 1) == nil, let (year, end) = year(index + 1), !isCounted(end) {
                return one(index, end, "\(capitalized(word)) \(year)")
            }
            let saidThe = after(index + 1) == "the"
            let day = saidThe ? index + 2 : index + 1
            guard joins(day) else { return nil }
            let value: Int, end: Int
            if let found = ordinalAt(day) {
                (value, end) = found
            } else {
                // "In December twenty people came".
                guard !saidThe, let found = smallAt(day), dayAfter.contains(after(found.end)),
                      !(joins(found.end) && smallAt(found.end) != nil) else { return nil }
                (value, end) = found
            }
            guard (1...31).contains(value) else { return nil }
            let first = Edit(start: index, end: end, text: "\(capitalized(word)) \(value)")
            // "April fifth or sixth", "June first to twelfth".
            if ["or", "and", "to", "through"].contains(after(end)), joins(end + 1),
               let (next, last) = ordinalAt(end + 1), next <= 31 {
                return Reading(edits: [first, Edit(start: end + 1, end: last, text: String(next))], end: last)
            }
            return withYear([first], joint: ", ")
        }

        /// A year right after a date joins it, with a comma where English has
        /// one.
        func withYear(_ edits: [Edit], joint: String) -> Reading {
            guard var last = edits.last else { return Reading(end: 0) }
            let end = last.end
            let isJoined = joins(end)
            guard end < tokens.count, isJoined || tokens[end - 1].tail == ",", let (year, yearEnd) = year(end),
                  !isCounted(yearEnd) else { return Reading(edits: edits, end: end) }
            if isJoined {
                last.end = yearEnd
                last.text += joint + String(year)
                return Reading(edits: edits.dropLast() + [last], end: yearEnd)
            }
            return Reading(edits: edits + [Edit(start: end, end: yearEnd, text: String(year))], end: yearEnd)
        }

        func year(_ index: Int) -> (value: Int, end: Int)? {
            guard let first = number(index), first.isPlain else { return nil }
            if (1_700..<2_100).contains(first.value) { return (first.value, first.end) }
            guard (17...20).contains(first.value), joins(first.end) else { return nil }
            if word(first.end) == "oh" {
                return digit(first.end + 1).map { (first.value * 100 + $0, first.end + 2) }
            }
            guard let (rest, end) = smallAt(first.end), rest >= 10 else { return nil }
            return (first.value * 100 + rest, end)
        }
    }
}
