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

    public init(documents: [RecallDocument] = []) {
        for document in documents { upsert(document) }
    }

    public var documentCount: Int { entries.count }

    public mutating func upsert(_ document: RecallDocument) {
        remove(id: document.id)
        let whole = [document.title, document.text].compactMap { $0 }.joined(separator: "\n")
        let folded = Self.fold(whole)
        var counts: [String: Int] = [:]
        var length = 0
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            counts[String(word), default: 0] += 1
            length += 1
        }
        for (word, count) in counts {
            if holders[word] == nil {
                for piece in Self.pieces(of: word) { wordsByPiece[piece, default: []].insert(word) }
            }
            holders[word, default: [:]][document.id] = count
        }
        entries[document.id] = Entry(document: document, folded: folded, counts: counts, length: length)
        totalLength += length
    }

    public mutating func remove(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        totalLength -= entry.length
        for word in entry.counts.keys {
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
        let terms = Self.terms(query)
        guard !terms.isEmpty, !entries.isEmpty else { return .none }
        let folded = terms.map(Self.fold)

        let exact = entries.values
            .filter { entry in folded.allSatisfy { Self.holds(entry.folded, $0) } }
            .sorted { Self.isNewer($0.document, $1.document) }
        let exactIDs = Set(exact.map(\.document.id))
        return RecallResults(
            exact: exact.map { Self.match($0.document, Self.exactPassage(of: $0.document, terms: terms)) },
            related: related(to: folded, except: exactIDs, limit: relatedLimit)
        )
    }

    /// The words of a query that are looked for.
    public static func terms(_ query: String) -> [String] {
        let typed = query.split(whereSeparator: \.isWhitespace).map(bare)
        let ignored = RecallStopWords.ignored(in: typed.map(word))
        let left = typed.filter { !ignored.contains(word($0)) && !word($0).isEmpty }
        return left.isEmpty ? typed : left
    }

    /// The place in one text that a search leads to, for opening it there.
    public static func passage(of document: RecallDocument, for query: String) -> RecallPassage? {
        let results = LocalRambleRecallIndex(documents: [document]).find(query)
        return (results.exact.first ?? results.related.first)?.passage
    }

    // MARK: - Related

    private func related(to terms: [String], except exact: Set<UUID>, limit: Int) -> [RecallMatch] {
        guard limit > 0 else { return [] }
        let count = Double(entries.count)
        let averageLength = max(1, Double(totalLength) / count)
        /// How much each word of the library says about the query.
        var weights: [String: Double] = [:]
        var scores: [UUID: Double] = [:]
        var covered: [UUID: Double] = [:]
        var asked = 0.0
        for term in Set(terms.map(Self.word)) where !term.isEmpty {
            let close = closeWords(to: term)
            // A word that is nowhere in the library tells no text from another.
            guard !close.isEmpty else { continue }
            var best: [UUID: (closeness: Double, count: Int)] = [:]
            for (word, closeness) in close {
                for (id, times) in holders[word] ?? [:] {
                    if let known = best[id], (known.closeness, known.count) >= (closeness, times) { continue }
                    best[id] = (closeness, times)
                }
            }
            let rarity = log(1 + (count - Double(best.count) + 0.5) / (Double(best.count) + 0.5))
            asked += rarity
            for (word, closeness) in close { weights[word] = max(weights[word] ?? 0, rarity * closeness) }
            for (id, found) in best where !exact.contains(id) {
                let times = Double(found.count)
                let length = Double(entries[id]?.length ?? 0) / averageLength
                let slowing = Self.saturation * (1 - Self.lengthWeight + Self.lengthWeight * length)
                scores[id, default: 0] += rarity * found.closeness * times * (Self.saturation + 1) / (times + slowing)
                covered[id, default: 0] += rarity * found.closeness
            }
        }
        return scores
            .filter { (covered[$0.key] ?? 0) >= Self.coverage * asked }
            .compactMap { id, score in entries[id].map { (document: $0.document, score: score) } }
            .sorted {
                abs($0.score - $1.score) > 1e-9 ? $0.score > $1.score : Self.isNewer($0.document, $1.document)
            }
            .prefix(limit)
            .map { Self.match($0.document, Self.relatedPassage(of: $0.document, weights: weights)) }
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

    private static func exactPassage(of document: RecallDocument, terms: [String]) -> RecallPassage {
        let text = document.text
        var first: (range: Range<String.Index>, term: String)?
        for term in terms {
            guard let range = text.range(of: term, options: options) else { continue }
            if let known = first, known.range.lowerBound <= range.lowerBound { continue }
            first = (range, term)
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

    /// The sentence that says the most of what was asked.
    private static func relatedPassage(of document: RecallDocument, weights: [String: Double]) -> RecallPassage {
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
        for range in words(in: text) {
            if let first, endsSentence(text[first.upperBound..<range.lowerBound]) { close() }
            let word = fold(String(text[range]))
            guard let weight = weights[word] else { continue }
            if first == nil { first = range }
            if said.insert(word).inserted { score += weight }
        }
        close()
        guard let place = best?.word else {
            return RecallPassage(text: opening(of: text), matches: [], wordsBefore: nil, startSeconds: nil)
        }
        let shown = snippet(of: text, around: place)
        return RecallPassage(
            text: shown,
            matches: words(in: shown).filter { weights[fold(String(shown[$0]))] != nil },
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
