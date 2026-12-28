import Foundation

/// A stretch of speech whose start is known: a word, or a whole line of a
/// transcript when single words have no time of their own.
public struct SpokenSpan: Sendable, Equatable {
    public let text: String
    public let startSeconds: TimeInterval

    public init(text: String, startSeconds: TimeInterval) {
        self.text = text
        self.startSeconds = max(0, startSeconds)
    }
}

/// One dictation or recording, as search reads it.
public struct RecallDocument: Sendable, Equatable, Identifiable {
    public let id: UUID
    /// A name the person can see and search by. Dictations have none.
    public let title: String?
    public let createdAt: Date
    public let text: String
    /// When its parts were said, in order. Empty when nobody knows.
    public let spans: [SpokenSpan]

    public init(id: UUID, title: String? = nil, createdAt: Date, text: String, spans: [SpokenSpan] = []) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.text = text
        self.spans = spans
    }
}

/// The few lines a result shows: around the place that was found, on one line.
public struct RecallPassage: Sendable, Equatable {
    public let text: String
    /// Where the found words are in `text`, in order and never overlapping.
    public let matches: [Range<String.Index>]
    /// How many words of the whole text come before the first found one, to
    /// open it there. `nil` when only the title was found.
    public let wordsBefore: Int?
    /// When the first found word was said, or `nil` when that is not known.
    /// It is never estimated.
    public let startSeconds: TimeInterval?
}

public struct RecallMatch: Sendable, Equatable, Identifiable {
    /// The document's.
    public let id: UUID
    public let createdAt: Date
    public let passage: RecallPassage
}

/// What one search field finds.
public struct RecallResults: Sendable, Equatable {
    /// Everything that holds every word typed, newest first.
    public let exact: [RecallMatch]
    /// What says something close to it, the closest first. Nothing is in both.
    public let related: [RecallMatch]

    public static let none = RecallResults(exact: [], related: [])
    public var isEmpty: Bool { exact.isEmpty && related.isEmpty }
}

/// The search over everything said, on this device.
///
/// 1. The words typed are split on spaces. Words that carry no meaning of
///    their own ("what did we say about…") are ignored, unless nothing else
///    was typed.
/// 2. *Exact*: every word left is somewhere in the text or the title, in any
///    order, whatever its capitals and accents. Newest first.
/// 3. *Related*: some of the words are there, or words spelled close to them:
///    another ending, a slip of the finger. The rarer a found word is in this
///    library, the more it counts.
/// 4. *Misheard*: words that sound like the ones typed, in Latin or Cyrillic
///    letters, also over the seam of two or three words: "open bowel" for
///    OpenBao, "кубернетис" for Kubernetes. They stand among the related ones.
public struct LocalRambleRecallIndex: Sendable {
    /// Two words are close when they share this much of their three-letter
    /// pieces: "договора" and "договор", "Kuberntes" and "Kubernetes".
    static let closeness = 0.5
    /// A related text holds at least this share of what was asked and is said
    /// anywhere, counted by how rare the words are. One common word out of
    /// five is not an answer.
    static let coverage = 0.3
    private static let saturation = 1.5
    private static let lengthWeight = 0.75
    /// Spelled this much like the query comes before what only sounds like it.
    private static let spelledAlike = 0.85
    /// How many texts that only sound like the query are worth reading.
    private static let misheardLimit = 3
    /// Of two words that sound equally close the rarer one is more likely a
    /// name that was misheard: what being said in twice as many texts takes
    /// off.
    private static let common = 0.01

    private struct Entry: Sendable {
        let document: RecallDocument
        /// Title and text, folded, for the exact search.
        let folded: String
        let counts: [String: Int]
        let length: Int
    }

    private var entries: [UUID: Entry] = [:]
    /// Every word of the library, and which texts hold it how often.
    private var holders: [String: [UUID: Int]] = [:]
    /// The words that have a three-letter piece.
    private var wordsByPiece: [UInt64: Set<String>] = [:]
    private var totalLength = 0
    /// Every word once, so that a text can be kept as a row of numbers.
    private var known: [RecallHearing.Word] = []
    private var numbers: [String: Int32] = [:]
    /// The words of each text one after the other, by their numbers.
    private var said: [UUID: [Int32]] = [:]

    public init(documents: [RecallDocument] = []) {
        for document in documents { upsert(document) }
    }

    public var documentCount: Int { entries.count }

    public mutating func upsert(_ document: RecallDocument) {
        remove(id: document.id)
        let whole = [document.title, document.text].compactMap { $0 }.joined(separator: "\n")
        let folded = Self.fold(whole)
        var counts: [String: Int] = [:]
        var words: [Int32] = []
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = String(word)
            counts[word, default: 0] += 1
            words.append(number(of: word))
        }
        for (word, count) in counts {
            known[Int(number(of: word))].texts += 1
            if holders[word] == nil {
                for piece in Self.pieces(of: word) { wordsByPiece[piece, default: []].insert(word) }
            }
            holders[word, default: [:]][document.id] = count
        }
        entries[document.id] = Entry(document: document, folded: folded, counts: counts, length: words.count)
        said[document.id] = words
        totalLength += words.count
    }

    private mutating func number(of word: String) -> Int32 {
        if let number = numbers[word] { return number }
        let number = Int32(known.count)
        known.append(.init(word, texts: 0))
        numbers[word] = number
        return number
    }

    public mutating func remove(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        totalLength -= entry.length
        said[id] = nil
        for word in entry.counts.keys {
            if let number = numbers[word] { known[Int(number)].texts -= 1 }
            holders[word]?[id] = nil
            guard holders[word]?.isEmpty == true else { continue }
            holders[word] = nil
            for piece in Self.pieces(of: word) {
                wordsByPiece[piece]?.remove(word)
                if wordsByPiece[piece]?.isEmpty == true { wordsByPiece[piece] = nil }
            }
        }
    }

    public func find(_ query: String, relatedLimit: Int = 6) -> RecallResults {
        let (terms, adjacent) = Self.searchTerms(query)
        guard !terms.isEmpty, !entries.isEmpty else { return .none }
        let folded = terms.map(Self.fold)

        let exact = entries.values
            .filter { entry in folded.allSatisfy { Self.holds(entry.folded, $0) } }
            .sorted { Self.isNewer($0.document, $1.document) }
        let exactIDs = Set(exact.map(\.document.id))
        return RecallResults(
            exact: exact.map {
                Self.match($0.document, Self.exactPassage(of: $0.document, terms: terms, adjacent: adjacent))
            },
            related: related(to: folded.map(Self.word), except: exactIDs, limit: relatedLimit)
        )
    }

    /// The words of a query that are looked for.
    public static func terms(_ query: String) -> [String] {
        searchTerms(query).terms
    }

    // Dropping "with" from "call with Anna" must not create the phrase "call Anna".
    private static func searchTerms(_ query: String) -> (terms: [String], adjacent: Bool) {
        let typed = query.split(whereSeparator: \.isWhitespace).map(bare)
        let ignored = RecallStopWords.ignored(in: typed.map(word))
        let left = typed.filter { !ignored.contains(word($0)) && !word($0).isEmpty }
        let terms = left.isEmpty ? typed : left
        let adjacent = terms.count == 2 && zip(typed, typed.dropFirst()).contains { $0 == terms[0] && $1 == terms[1] }
        return (terms, adjacent)
    }

    /// The place in one text that a search leads to, for opening it there.
    public static func passage(of document: RecallDocument, for query: String) -> RecallPassage? {
        let results = LocalRambleRecallIndex(documents: [document]).find(query)
        return (results.exact.first ?? results.related.first)?.passage
    }

    // MARK: - Related

    /// What is spelled like the query comes first, then what sounds like it,
    /// then what only shares some of its letters.
    private func related(to terms: [String], except exact: Set<UUID>, limit: Int) -> [RecallMatch] {
        guard limit > 0 else { return [] }
        let asked = terms.reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
        let spelled = spelled(like: asked, except: exact, limit: limit)
        let small = smallWords
        let names = names(terms, asked)
        let misheard = misheard(asked, as: names, small: small, spelled: spelled.closeness, except: exact)
        let clues = Clues(weights: spelled.weights, names: names, small: small)
        var all: [UUID] = []
        for id in spelled.found.filter({ $0.share >= Self.spelledAlike }).map(\.id) + misheard
            + spelled.found.filter({ $0.share < Self.spelledAlike }).map(\.id) where !all.contains(id) {
            all.append(id)
        }
        return all.prefix(limit).compactMap { entries[$0]?.document }.map {
            Self.match($0, Self.relatedPassage(of: $0, clues: clues))
        }
    }

    /// The texts that hold words spelled close to the query, the closest
    /// first, each with the share of the query it holds. `closeness`: for each
    /// word of the query, how close what each text holds is. `weights`: how
    /// much each word of the library says about the query.
    private func spelled(
        like asked: [String], except exact: Set<UUID>, limit: Int
    ) -> (found: [(id: UUID, share: Double)], closeness: [[UUID: Double]], weights: [String: Double]) {
        let count = Double(entries.count)
        let averageLength = max(1, Double(totalLength) / count)
        var weights: [String: Double] = [:]
        var scores: [UUID: Double] = [:]
        var covered: [UUID: Double] = [:]
        var closenesses: [[UUID: Double]] = []
        var whole = 0.0
        for term in asked {
            let close = closeWords(to: term)
            var best: [UUID: (closeness: Double, count: Int)] = [:]
            for (word, closeness) in close {
                for (id, times) in holders[word] ?? [:] {
                    if let known = best[id], (known.closeness, known.count) >= (closeness, times) { continue }
                    best[id] = (closeness, times)
                }
            }
            closenesses.append(best.mapValues(\.closeness))
            // A word that is nowhere in the library tells no text from another.
            guard !close.isEmpty else { continue }
            let rarity = log(1 + (count - Double(best.count) + 0.5) / (Double(best.count) + 0.5))
            whole += rarity
            for (word, closeness) in close { weights[word] = max(weights[word] ?? 0, rarity * closeness) }
            for (id, found) in best where !exact.contains(id) {
                let times = Double(found.count)
                let length = Double(entries[id]?.length ?? 0) / averageLength
                let slowing = Self.saturation * (1 - Self.lengthWeight + Self.lengthWeight * length)
                scores[id, default: 0] += rarity * found.closeness * times * (Self.saturation + 1) / (times + slowing)
                covered[id, default: 0] += rarity * found.closeness
            }
        }
        let found = closestFirst(scores.filter { (covered[$0.key] ?? 0) >= Self.coverage * whole })
        return (found.prefix(limit).map { ($0, (covered[$0] ?? 0) / whole) }, closenesses, weights)
    }

    private func closestFirst(_ scores: [UUID: Double]) -> [UUID] {
        scores
            .compactMap { id, score in entries[id].map { (document: $0.document, score: score) } }
            .sorted {
                abs($0.score - $1.score) > 1e-9 ? $0.score > $1.score : Self.isNewer($0.document, $1.document)
            }
            .map(\.document.id)
    }

    /// The library's words that are `term`, hold it, or are spelled close to
    /// it. Short words are only ever themselves: half of three letters says
    /// nothing.
    private func closeWords(to term: String) -> [String: Double] {
        var close: [String: Double] = holders[term] == nil ? [:] : [term: 1]
        let pieces = Self.pieces(of: term)
        guard term.count >= 4 else { return close }
        var shared: [String: Int] = [:]
        for piece in pieces { for word in wordsByPiece[piece] ?? [] { shared[word, default: 0] += 1 } }
        for (word, count) in shared where word != term && word.count >= 4 {
            let alike = 2 * Double(count) / Double(pieces.count + Self.pieces(of: word).count)
            if word.contains(term) {
                close[word] = max(alike, 0.9)
            } else if alike >= Self.closeness {
                close[word] = alike
            }
        }
        return close
    }

    // MARK: - Misheard

    /// What to listen for: every word of the query, and every two neighbours
    /// read as one, for a name that was typed or written as two words.
    private func names(_ terms: [String], _ asked: [String]) -> [RecallName] {
        let isThere = asked.allSatisfy(has)
        let alone = asked.indices.map { [$0] }
        let pairs = zip(terms, terms.dropFirst()).map { [$0, $1].compactMap(asked.firstIndex(of:)) }
        return Array((alone + pairs).lazy.compactMap { terms in
            RecallName(terms: terms, words: terms.map { asked[$0] }, isThere: isThere)
        }.prefix(64))
    }

    /// Whether this word is said here, if with another ending: most of the two
    /// words is the same beginning.
    private func has(_ term: String) -> Bool {
        let letters = Array(term.unicodeScalars)
        return known.contains { word in
            guard word.texts > 0, word.text.unicodeScalars.first == letters.first else { return false }
            let same = zip(letters, word.text.unicodeScalars).prefix { $0 == $1 }.count
            return same * 10 >= letters.count * 8 && same * 10 >= word.text.unicodeScalars.count * 8
        }
    }

    /// The words that sentences are built with, those of them that are said
    /// here again and again.
    private var smallWords: Set<String> {
        let often = 1 + entries.count / 200
        return RecallStopWords.all.filter { word in numbers[word].map { known[Int($0)].texts > often } ?? false }
    }

    /// The texts in which a part of the query sounds and the rest of it is
    /// said, the closest first.
    private func misheard(
        _ asked: [String], as names: [RecallName], small: Set<String>, spelled: [[UUID: Double]], except exact: Set<UUID>
    ) -> [UUID] {
        guard !names.isEmpty else { return [] }
        let hearing = RecallHearing(names: names, words: known, small: small.compactMap { numbers[$0].map(Int.init) })
        var scores: [UUID: Double] = [:]
        for (id, text) in said where !exact.contains(id) {
            var closest = [Double](repeating: 0, count: asked.count)
            hearing.heard(in: text) { name, closeness, place in
                let texts = text[place].map { known[Int($0)].texts }.min() ?? 1
                let doublings = Int.bitWidth - 1 - max(texts, 1).leadingZeroBitCount
                let closeness = closeness - Self.common * Double(doublings)
                for term in name.terms { closest[term] = max(closest[term], closeness) }
            }
            guard closest.contains(where: { $0 != 0 }) else { continue }
            for term in asked.indices { closest[term] = max(closest[term], spelled[term][id] ?? 0) }
            guard closest.allSatisfy({ $0 > 0 }) else { continue }
            scores[id] = closest.reduce(0, +) / Double(asked.count)
        }
        return Array(closestFirst(scores).prefix(Self.misheardLimit))
    }

    /// What in a text says something about the query.
    private struct Clues {
        /// How much each word of the library says, by its spelling.
        let weights: [String: Double]
        let names: [RecallName]
        let small: Set<String>

        /// How much each of these folded words says. A word that sounds like a
        /// name says more than any that shares its letters.
        func weigh(_ words: [String]) -> [Double] {
            var all = words.map { weights[$0] ?? 0 }
            guard !names.isEmpty else { return all }
            let hearing = RecallHearing(
                names: names, words: words.map { .init($0, texts: 1) }, small: words.indices.filter { small.contains(words[$0]) }
            )
            var heard: [(terms: [Int], closeness: Double, place: Range<Int>)] = []
            hearing.heard(in: words.indices.map(Int32.init)) { heard.append(($0.terms, $1, $2)) }
            for one in heard {
                // Beside "кубернетис" also "на кубернетис" sounds like the name.
                let hasCloser = heard.contains {
                    $0.terms == one.terms && $0.closeness > one.closeness && $0.place.overlaps(one.place)
                }
                if hasCloser { continue }
                for at in one.place { all[at] = max(all[at], 100 * one.closeness) }
            }
            return all
        }
    }

    // MARK: - Passages

    /// A passage begins at the start of the sentence holding the first found
    /// word, unless that sentence began more than `sentence` characters
    /// earlier; then it begins at a word about `lead` characters before it. A
    /// row shows two short lines, and the found word has to stand in them.
    private static let sentence = 36
    private static let lead = 24
    /// How much is shown after the first found word.
    private static let trail = 150

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    private static func exactPassage(of document: RecallDocument, terms: [String], adjacent: Bool) -> RecallPassage {
        let text = document.text
        var first: (range: Range<String.Index>, term: String)?
        for term in terms {
            guard let range = text.range(of: term, options: options) else { continue }
            if let known = first, known.range.lowerBound <= range.lowerBound { continue }
            first = (range, term)
        }
        if adjacent, let pair = uniquePair(in: document, terms: terms) {
            first = (pair, terms[0])
        }
        // Found by its title: the words themselves start at the beginning.
        guard let first else { return RecallPassage(text: opening(of: text), matches: [], wordsBefore: nil, startSeconds: nil) }
        let shown = snippet(of: text, around: first.range)
        return RecallPassage(
            text: shown,
            matches: merged(terms.flatMap { ranges(of: $0, in: shown) }),
            wordsBefore: wordsBefore(first.range.lowerBound, in: text),
            startSeconds: startSeconds(of: first.term, at: first.range.lowerBound, in: document)
        )
    }

    /// Prefer the first word of the only intact phrase in a timed transcript.
    /// A space or tab can join its words, but never a line break.
    private static func uniquePair(in document: RecallDocument, terms: [String]) -> Range<String.Index>? {
        guard !document.spans.isEmpty, terms.count == 2 else { return nil }
        let one = fold(terms[0]), two = fold(terms[1])
        guard one != two, terms.allSatisfy({ $0.allSatisfy { $0.isLetter || $0.isNumber } }) else { return nil }
        let text = document.text
        // A soft hyphen or an invisible joiner can sit inside a word.
        func inWord(_ c: Character) -> Bool {
            switch c {
            case "_", "\u{AD}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}": true
            default: c.isLetter || c.isNumber
            }
        }
        var found: Range<String.Index>?
        for first in ranges(of: terms[0], in: text) {
            if first.lowerBound > text.startIndex, inWord(text[text.index(before: first.lowerBound)]) { continue }
            let next = text[first.upperBound...].prefix { $0 == " " || $0 == "\t" }.endIndex
            guard next > first.upperBound,
                  let second = text.range(of: terms[1], options: options.union(.anchored), range: next..<text.endIndex),
                  second.upperBound == text.endIndex || !inWord(text[second.upperBound]) else { continue }
            guard found == nil else { return nil }
            found = first
        }
        guard let found else { return nil }
        // A variant can keep the earlier start, never supply a new one.
        let earlier = fold(String(text[..<found.lowerBound]))
        for line in earlier.split(whereSeparator: { $0.isNewline || ".!?…".contains($0) }) {
            let words = line.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }
            for (a, b) in zip(words, words.dropFirst()) where variant(a, of: one) && variant(b, of: two) {
                return nil
            }
        }
        let spoken = document.spans.lazy.map(\.text.utf8).joined(separator: "\n".utf8)
        return text.utf8.elementsEqual(spoken) ? found : nil
    }

    /// Allow attached Hebrew prefixes and changes to a Russian ending (й folds to и).
    private static func variant(_ word: Substring, of term: String) -> Bool {
        if word.hasPrefix(term) { return true }
        if word.hasSuffix(term) { return word.dropLast(term.count).allSatisfy { "משהוכלב".contains($0) } }
        let same = zip(word, term).prefix { $0 == $1 }.count
        return same >= 3 && term.count <= same + 2 && term.dropFirst(same).allSatisfy { "аеиоуыэюяь".contains($0) }
    }

    /// The sentence that says the most of what was asked.
    private static func relatedPassage(of document: RecallDocument, clues: Clues) -> RecallPassage {
        let text = document.text
        var best: (word: Range<String.Index>, score: Double)?
        var said = Set<String>()
        var first: Range<String.Index>?
        var score = 0.0
        func close() {
            if let first, score > (best?.score ?? 0) { best = (first, score) }
            said = []
            first = nil
            score = 0
        }
        let places = words(in: text)
        let folded = places.map { fold(String(text[$0])) }
        for ((range, word), weight) in zip(zip(places, folded), clues.weigh(folded)) {
            if let first, endsSentence(text[first.upperBound..<range.lowerBound]) { close() }
            guard weight > 0 else { continue }
            if first == nil { first = range }
            if said.insert(word).inserted { score += weight }
        }
        close()
        guard let place = best?.word else {
            return RecallPassage(text: opening(of: text), matches: [], wordsBefore: nil, startSeconds: nil)
        }
        let shown = snippet(of: text, around: place)
        let shownPlaces = words(in: shown)
        let shownWeights = clues.weigh(shownPlaces.map { fold(String(shown[$0])) })
        return RecallPassage(
            text: shown,
            matches: zip(shownPlaces, shownWeights).filter { $1 > 0 }.map(\.0),
            wordsBefore: wordsBefore(place.lowerBound, in: text),
            startSeconds: startSeconds(of: String(text[place]), at: place.lowerBound, in: document)
        )
    }

    /// The word holding `index`, counted from zero. A word is what stands
    /// between two spaces, the way the page counts them.
    private static func wordsBefore(_ index: String.Index, in text: String) -> Int {
        let words = text[..<index].split(whereSeparator: \.isWhitespace).count
        let isInsideAWord = index > text.startIndex && !text[text.index(before: index)].isWhitespace
        return isInsideAWord ? words - 1 : words
    }

    /// The time of the span holding the same occurrence of `term` as the text
    /// does at `place`. When the text was changed since it was spoken, the
    /// two no longer count alike and there is no time to give.
    private static func startSeconds(
        of term: String, at place: String.Index, in document: RecallDocument
    ) -> TimeInterval? {
        guard !document.spans.isEmpty else { return nil }
        let occurrences = ranges(of: term, in: document.text)
        guard let wanted = occurrences.firstIndex(where: { $0.lowerBound == place }) else { return nil }
        var seen = 0
        var start: TimeInterval?
        for span in document.spans {
            seen += ranges(of: term, in: span.text).count
            if start == nil, seen > wanted { start = span.startSeconds }
        }
        return seen == occurrences.count ? start : nil
    }

    private static func opening(of text: String) -> String {
        let end = text.index(text.startIndex, offsetBy: trail, limitedBy: text.endIndex) ?? text.endIndex
        return oneLine(text[..<end]) + (end < text.endIndex ? "…" : "")
    }

    private static func snippet(of text: String, around match: Range<String.Index>) -> String {
        var start = sentenceStart(in: text, before: match.lowerBound)
        if text.distance(from: start, to: match.lowerBound) > sentence {
            start = text.index(match.lowerBound, offsetBy: -lead, limitedBy: text.startIndex) ?? text.startIndex
            // Begin at a whole word, not in the middle of one.
            while start > text.startIndex, start < match.lowerBound, !text[text.index(before: start)].isWhitespace {
                start = text.index(after: start)
            }
        }
        let end = text.index(match.upperBound, offsetBy: trail, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = oneLine(text[start..<end])
        if start > text.startIndex, sentenceStart(in: text, before: text.index(after: start)) != start {
            snippet = "…" + snippet
        }
        if end < text.endIndex { snippet += "…" }
        return snippet
    }

    private static func oneLine(_ text: Substring) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Where the sentence holding `index` begins: after the last full stop,
    /// question or exclamation mark and the space after it, or after a line
    /// break.
    private static func sentenceStart(in text: String, before index: String.Index) -> String.Index {
        var cursor = index
        while cursor > text.startIndex {
            let previous = text.index(before: cursor)
            if text[previous].isNewline { return cursor }
            if text[previous].isWhitespace, previous > text.startIndex,
               ".!?…".contains(text[text.index(before: previous)]) {
                return cursor
            }
            cursor = previous
        }
        return text.startIndex
    }

    private static func endsSentence(_ between: Substring) -> Bool {
        guard !between.contains(where: \.isNewline) else { return true }
        guard let mark = between.lastIndex(where: { ".!?…".contains($0) }) else { return false }
        return between[mark...].contains(where: \.isWhitespace)
    }

    private static func ranges(of term: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var from = text.startIndex
        while from < text.endIndex, let range = text.range(of: term, options: options, range: from..<text.endIndex) {
            found.append(range)
            from = range.upperBound
        }
        return found
    }

    /// In reading order, and never overlapping: "to" inside "tomorrow" when
    /// both were typed.
    private static func merged(_ ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        var merged: [Range<String.Index>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    // MARK: - Words

    private static let posix = Locale(identifier: "en_US_POSIX")

    static func fold(_ text: String) -> String {
        var folded = text.folding(options: options, locale: posix)
        folded.makeContiguousUTF8()
        return folded
    }

    /// A typed word without the marks a sentence puts around it: "lease?" is
    /// a search for "lease", and "C++" is still "C++".
    private static func bare(_ typed: Substring) -> String {
        let bare = String(typed).trimmingCharacters(in: marks)
        return bare.isEmpty ? String(typed) : bare
    }

    private static let marks = CharacterSet(charactersIn: ".,;:!?…¿¡\"'«»“”„‘’()[]{}")

    /// A typed word as the library keeps it: folded, without punctuation.
    private static func word(_ typed: String) -> String {
        String(fold(typed).filter { $0.isLetter || $0.isNumber })
    }

    private static func words(in text: String) -> [Range<String.Index>] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.startIndex..<$0.endIndex }
    }

    private static func holds(_ text: String, _ term: String) -> Bool {
        text.withCString { text in term.withCString { strstr(text, $0) != nil } }
    }

    /// Every three neighbouring letters, each packed whole into one number.
    private static func pieces(of word: String) -> Set<UInt64> {
        let letters = word.unicodeScalars.map { UInt64($0.value) }
        guard letters.count >= 3 else { return [] }
        return Set((2..<letters.count).map { last -> UInt64 in
            let first = letters[last - 2] << 42
            return first | letters[last - 1] << 21 | letters[last]
        })
    }

    private static func isNewer(_ one: RecallDocument, _ other: RecallDocument) -> Bool {
        one.createdAt != other.createdAt ? one.createdAt > other.createdAt : one.id.uuidString < other.id.uuidString
    }

    private static func match(_ document: RecallDocument, _ passage: RecallPassage) -> RecallMatch {
        RecallMatch(id: document.id, createdAt: document.createdAt, passage: passage)
    }
}
