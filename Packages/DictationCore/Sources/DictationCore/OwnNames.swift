import Foundation

/// The names a person says, found in what Ramble already wrote for them.
///
/// In Russian speech the recognizer hears a name right and spells it two ways:
/// "iPhone" in one dictation, "айфон" in the next. Once a name has stood in
/// Latin letters in two dictations, that is how this person's Ramble writes it,
/// and `HeardNames` brings the other spelling to it. Nobody types a list and
/// nobody is asked anything.
///
/// The names are worked out from the texts in the history and are kept nowhere:
/// a deleted history is a forgotten name.
public enum OwnNames {
    /// A name heard once may be a slip of the recognizer; twice it is a name.
    static let minimumTakes = 2

    /// The names of now: the newest dictations say them.
    static let maximumTakes = 1000

    /// Nobody uses more names than this all the time.
    static let maximumNames = 100

    /// Below four letters too many words look like a name.
    private static let minimumLetters = 4

    /// How a Russian surname ends in Latin letters. In Russian text it stands
    /// in Russian ones: two slips of the recognizer must not turn every
    /// "Кузнецов" into "Kuznetsov", and once they did, nothing would ever count
    /// against them.
    private static let surnames = ["ov", "ova", "ev", "eva", "sky", "skiy", "skaya", "enko", "chuk"]

    /// The names in `takes`, the most used first. Newest take first: of two
    /// spellings used equally often the newer one is written.
    public static func found(in takes: [String]) -> [String] {
        var spellings: [(written: String, count: Count)] = []
        var places: [String: Int] = [:]
        var small: [String: Count] = [:]
        var hearing = HeardNames.Hearing()

        for (take, text) in takes.prefix(maximumTakes).enumerated() {
            guard text.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter),
                  !CyrillicLanguage.isNotRussian(text) else { continue }
            for sentence in sentences(in: text) {
                let words = words(in: sentence)
                let russian = words.filter(\.isRussian)
                let ordinary = words.filter { $0.isLatin && !sentence[$0.range].contains(where: isCapital) }
                for word in russian { hearing.note(String(sentence[word.range]), take: take) }
                // An English sentence spells people's names its own way.
                guard !russian.isEmpty, russian.count >= ordinary.count else { continue }
                for word in ordinary { small[String(sentence[word.range]), default: Count()].note(take) }
                for name in names(in: sentence, words) {
                    if let place = places[name] {
                        spellings[place].count.note(take)
                    } else {
                        places[name] = spellings.count
                        spellings.append((name, Count(take)))
                    }
                }
            }
        }

        // "Wi-Fi", "WiFi" and "Wifi" are one name in its most used spelling.
        var names: [(written: String, takes: Int)] = []
        var known: [String: Int] = [:]
        for spelling in mostUsedFirst(spellings, by: \.count.takes) {
            let bare = spelling.written.lowercased().filter { $0 != " " && $0 != "-" }
            if let place = known[bare] {
                names[place].takes += spelling.count.takes
            } else {
                known[bare] = names.count
                names.append((spelling.written, spelling.count.takes))
            }
        }
        names.removeAll { name in
            name.takes < minimumTakes || isRussianSurname(name.written)
                || (small[name.written.lowercased()]?.takes ?? 0) >= name.takes
        }
        // Mostly in Russian letters, it belongs there: "Рафаэль" for a person
        // whose recognizer slipped twice. A brand is Latin however it is heard.
        return mostUsedFirst(names, by: \.takes)
            .prefix(maximumNames)
            .filter { hearing.takes(with: $0.written) <= $0.takes }
            .map(\.written)
    }

    private static func isRussianSurname(_ name: String) -> Bool {
        let name = name.lowercased()
        return surnames.contains(where: name.hasSuffix)
    }

    /// In how many takes something stood. Takes come in order.
    struct Count {
        private(set) var takes = 0
        private var last: Int?

        init() {}
        init(_ take: Int) { note(take) }

        mutating func note(_ take: Int) {
            guard last != take else { return }
            last = take
            takes += 1
        }
    }

    private typealias Sentence = Substring.UnicodeScalarView

    private struct Word {
        let range: Range<String.Index>
        let isRussian: Bool
        let isLatin: Bool
    }

    /// A sentence ends at a mark with a space behind it, so "Node.js" is inside one.
    private static func sentences(in text: String) -> [Sentence] {
        let scalars = text[...].unicodeScalars
        var found: [Sentence] = []
        var start = scalars.startIndex
        var isAfterMark = false
        for index in scalars.indices {
            let scalar = scalars[index]
            if scalar == "\n" || scalar == "\u{2029}" || isAfterMark && scalar.properties.isWhitespace {
                found.append(scalars[start..<index])
                start = scalars.index(after: index)
            }
            isAfterMark = scalar == "." || scalar == "!" || scalar == "?" || scalar == "…"
        }
        found.append(scalars[start...])
        return found
    }

    /// Letters and digits with hyphens inside, as everywhere in the text steps.
    private static func words(in sentence: Sentence) -> [Word] {
        var found: [Word] = []
        var index = sentence.startIndex
        while index < sentence.endIndex {
            guard isWordScalar(sentence[index]) else {
                index = sentence.index(after: index)
                continue
            }
            let start = index
            while index < sentence.endIndex {
                let next = sentence.index(after: index)
                let isInside = isWordScalar(sentence[index])
                    || sentence[index] == "-" && next < sentence.endIndex && isWordScalar(sentence[next])
                guard isInside else { break }
                index = next
            }
            let word = sentence[start..<index]
            found.append(Word(
                range: start..<index,
                isRussian: word.allSatisfy { $0 == "-" || CyrillicLanguage.isRussianLetter($0) },
                isLatin: word.allSatisfy { $0 == "-" || isLatinLetter($0) }
            ))
        }
        return found
    }

    /// Latin words that stand together, each with a capital: "Maxi Market".
    private static func names(in sentence: Sentence, _ words: [Word]) -> [String] {
        var found: [String] = []
        var index = 0
        while index < words.count {
            let first = index
            index += 1
            guard words[first].isLatin, sentence[words[first].range].contains(where: isCapital) else { continue }
            var end = words[first].range.upperBound
            while index < words.count, words[index].isLatin, isCapital(sentence[words[index].range.lowerBound]),
                  sentence[end..<words[index].range.lowerBound].elementsEqual(" ".unicodeScalars) {
                end = words[index].range.upperBound
                index += 1
            }
            let name = sentence[words[first].range.lowerBound..<end]
            // Every sentence begins with a capital, so there one says nothing.
            guard first > 0 || name.dropFirst().contains(where: isCapital),
                  name.lazy.filter(isLatinLetter).count >= minimumLetters else { continue }
            found.append(String(name))
        }
        return found
    }

    /// `sorted` promises no order for equals, and here the earlier one is newer.
    private static func mostUsedFirst<Element>(_ list: [Element], by takes: (Element) -> Int) -> [Element] {
        list.enumerated()
            .sorted { (takes($0.element), $1.offset) > (takes($1.element), $0.offset) }
            .map(\.element)
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        isCapital(scalar) || ("a"..."z").contains(scalar)
    }

    private static func isCapital(_ scalar: Unicode.Scalar) -> Bool { ("A"..."Z").contains(scalar) }
}
