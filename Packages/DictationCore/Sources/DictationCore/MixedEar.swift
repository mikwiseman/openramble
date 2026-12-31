import Foundation

/// A take in English and Russian, cut where the language changes.
///
/// No recognizer hears such a take well as a whole. The first one drops words
/// behind a change, or writes them in the other alphabet. The Russian second
/// one often writes only one of the two languages, and the English one never
/// the other. Alone with a stretch in its own language each of them is good.
/// So the take is cut, and every stretch is read by the helper of its language.
///
/// Where the languages are, three things say together:
///
/// - the words of the first one,
/// - the words of the Russian one, which writes English in Latin letters. Where
///   both have a word the alphabet of the Russian one counts, since the first
///   one sometimes spells English in Russian letters,
/// - speech nobody has words for (`holes`): the Russian one reads it alone.
///   Seconds of it (`lost`) are the only sign where the first one has dropped a
///   whole stretch.
///
/// A few English words inside Russian are borrowed ones and stay there.
///
/// **The numbers were chosen on practice takes** of people who speak both, with
/// Voice Lock on. Another number is another rule and wants its own measurement.
public struct MixedEar: Sendable {
    public typealias Word = ASRResult.Word
    public typealias Language = SecondEar.Language

    /// Fewer English words than this beside Russian ones are borrowed.
    static let fewestEnglish = 3
    /// Fewer Russian words than this say nothing about the language.
    static let fewestRussian = 2
    /// So many words of the Russian helper in a row, in one alphabet, count.
    static let fewestHeard = 2
    /// Seconds with a voice and without words that are read once more.
    static let hole = 0.64
    /// So many of them in a take that looks like one language: more than a word
    /// was lost there. In 240 takes of one language 5 had that.
    static let lost = 3.0
    /// What is left out at each end of a hole, and what the reader is given more.
    private static let edge = 0.12, more = 0.1
    /// Seconds of the neighbour a stretch is read with, for the first sound.
    static let around = 0.15
    /// Seconds in one row of the Lock's numbers, and how far around two words
    /// their border is looked for.
    private static let step = 0.08, near = 0.08

    public struct Stretch: Sendable, Equatable {
        /// Nothing where too few words tell it: there the first one's stand.
        public let language: Language?
        /// From border to border.
        public let time: Range<TimeInterval>
        /// What a helper is given.
        public let read: Range<TimeInterval>
        /// The first one's words, and the Russian helper's.
        public let first: [Word], second: [Word]
        /// The Russian helper's words from the holes.
        let found: [Word]

        /// What is written where nobody reads the stretch again.
        public var known: [Word] { !first.isEmpty ? first : !second.isEmpty ? second : found }

        /// Whether the Russian helper has to read it. Where it has no fewer words
        /// than the first one in its first reading, that is good enough.
        public var needsReading: Bool {
            language == .english || language == .russian && (second.isEmpty || second.count < first.count)
        }
    }

    private struct Mark { var start, end: Double; var language: Language }

    private let first: [Word], second: [Word]
    private let length: TimeInterval
    private let rows: [(level: Float, isVoiced: Bool)]
    private var marks: [Mark]
    private var found: [Word] = []

    /// - Parameters:
    ///   - first: the first one's words, with times of the take.
    ///   - second: the Russian helper's words of the whole take.
    ///   - lock: the Lock's four numbers for every 80 ms, as in `LeadingEar.write`.
    ///   - length: how long the take is, in seconds.
    public init(first: [Word], second: [Word], lock: [Float], length: TimeInterval) {
        self.first = first
        self.second = second
        self.length = length.isFinite ? max(0, length) : 0
        rows = (0..<lock.count / 4).map { (lock[4 * $0 + 2], lock[4 * $0 + 3] > 0) }
        marks = Self.marks(first, second)
    }

    /// Whether these words alone stand in both languages: then a take is mixed,
    /// whoever else has heard it. Costs nothing.
    public static func isMixed(_ words: [Word]) -> Bool {
        guard words.contains(where: { language(of: $0.text) == .russian }),
              words.contains(where: { language(of: $0.text) == .english }) else { return false }
        return both(runs(marks(words, [])))
    }

    /// Whether both languages are in it, by all that is known now.
    public var isMixed: Bool { Self.both(Self.runs(marks)) }

    /// Speech without words, in seconds, a little wider than it is.
    public var holes: [Range<TimeInterval>] { holes(of: Self.hole) }

    /// The ones so long that a stretch in another language may be in them.
    public var lost: [Range<TimeInterval>] { holes(of: Self.lost) }

    private func holes(of least: TimeInterval) -> [Range<TimeInterval>] {
        var holes: [Range<TimeInterval>] = []
        var from = 0.0
        for index in 0...marks.count {
            if index > 0, marks[index - 1].end.isFinite { from = max(from, min(length, marks[index - 1].end)) }
            let rawTo = index < marks.count ? marks[index].start : length
            let to = rawTo.isFinite ? max(0, min(length, rawTo)) : length
            let start = max(0, min(length, from > 0 ? from + Self.edge : 0))
            let end = max(start, min(length, to < length ? to - Self.edge : length))
            guard end - start >= least else { continue }
            let lo = Int(start / Self.step), hi = max(lo, Int(end / Self.step) + 1)
            let voiced = rows.indices.clamped(to: lo..<hi)
                .count { rows[$0].isVoiced }
            if Double(voiced) * Self.step >= least {
                let holeStart = max(0, min(length, start - Self.more))
                holes.append(holeStart..<max(holeStart, min(length, end + Self.more)))
            }
        }
        return holes
    }

    /// What the Russian helper hears in each of the `holes`. One word alone says
    /// nothing.
    public mutating func fill(_ heard: [[Word]]) {
        for words in heard {
            let new = Self.marks(words, [])
            if new.count >= Self.fewestHeard {
                marks += new
                found += words
            }
        }
        marks = Self.sorted(marks)
    }

    /// The take from its first border to its last.
    public var stretches: [Stretch] {
        let runs = Self.runs(marks)
        guard !runs.isEmpty else { return [] }
        let borders = [0] + zip(runs, runs.dropFirst()).map { one, next in
            border(from: marks[one.marks.upperBound - 1].end, to: marks[next.marks.lowerBound].start)
        } + [length]
        return runs.indices.map { index in
            // Borders are looked for one by one, and two can be the wrong way round.
            let time = borders[index]..<max(borders[index], borders[index + 1])
            let isIn = { (word: Word) in
                let middle = (word.start + word.end) / 2
                return middle >= time.lowerBound && (middle < time.upperBound || index == runs.count - 1)
            }
            let readStart = min(length, max(0, time.lowerBound - Self.around))
            let readEnd = max(readStart, min(length, time.upperBound + Self.around))
            return Stretch(
                language: runs[index].language, time: time,
                read: readStart..<readEnd,
                first: first.filter(isIn), second: second.filter(isIn), found: found.filter(isIn)
            )
        }
    }

    /// All that is known of the stretches in Latin letters. Those are English only
    /// if this is: German and Russian mix as well, and the English helper would
    /// translate the German.
    public static func english(of stretches: [Stretch]) -> String {
        stretches.filter { $0.language == .english }.flatMap { $0.known.isEmpty ? $0.found : $0.known }
            .map(\.text).joined(separator: " ")
    }

    // MARK: What is written

    /// The words of the take, from what was read of each stretch.
    ///
    /// A stretch that was read alone begins with a capital and ends with a full
    /// stop. Where the first one writes on over the change, so does this, and
    /// `keeping` are its words that must stand; see `LeadingEar.prepared`.
    ///
    /// - Parameter read: for each stretch what its helper wrote, or nothing where
    ///   it wasn't asked or failed: then what is known stands.
    public static func write(
        _ stretches: [Stretch], read: [[Word]?], first: [Word], keeping: Set<Int>
    ) -> [Word] {
        var items: [(language: Language?, words: [Word])] = zip(stretches, read).compactMap { stretch, words in
            let chosen: [Word]
            if let words, !words.isEmpty {
                chosen = words
            } else {
                chosen = stretch.language == .russian && !stretch.needsReading ? stretch.second : stretch.known
            }
            return chosen.isEmpty ? nil : (stretch.language, chosen)
        }
        // A word near a language border can shift across it and appear in both
        // adjacent stretches (or be read inside `around` overlap): keep it once.
        func isRepeatedInFirst(_ letters: [Unicode.Scalar], near left: Word, _ right: Word) -> Bool {
            zip(first, first.dropFirst()).contains { one, two in
                LeadingEar.letters(of: one.text) == letters && LeadingEar.letters(of: two.text) == letters
                    && max(0, max(one.start, left.start) - min(one.end, left.end)) < 1.5
                    && max(0, max(two.start, right.start) - min(two.end, right.end)) < 1.5
            }
        }
        var pieceIndex = 1
        while pieceIndex < items.count {
            while let left = items[pieceIndex - 1].words.last, let right = items[pieceIndex].words.first {
                let letters = LeadingEar.letters(of: left.text)
                guard !letters.isEmpty, letters == LeadingEar.letters(of: right.text),
                      max(left.start, right.start) - min(left.end, right.end) < 1.5,
                      !isRepeatedInFirst(letters, near: left, right) else { break }
                let wordLang = language(of: left.text)
                if let wordLang, wordLang == items[pieceIndex].language, wordLang != items[pieceIndex - 1].language {
                    items[pieceIndex - 1].words.removeLast()
                } else {
                    items[pieceIndex].words.removeFirst()
                }
            }
            if items[pieceIndex].words.isEmpty {
                items.remove(at: pieceIndex)
            } else if items[pieceIndex - 1].words.isEmpty {
                items.remove(at: pieceIndex - 1)
                if pieceIndex > 1 { pieceIndex -= 1 }
            } else {
                pieceIndex += 1
            }
        }
        var pieces = items.map(\.words)
        // Two neighbours of which one was read alone and the other wasn't: the one
        // that has heard both sides says whether a sentence ends between them.
        for index in pieces.indices.dropFirst() {
            let last = pieces[index - 1].count - 1
            let left = pieces[index - 1][last], right = pieces[index][0]
            if left.text.hasSuffix("."), !left.text.hasSuffix(".."), isSmall(right) {
                pieces[index - 1][last] = renamed(left, String(left.text.dropLast()))
            } else if !LeadingEar.endsSentence(left.text), first.contains(where: {
                isSmall($0) && min($0.end, right.end) > max($0.start, right.start)
                    && LeadingEar.letters(of: $0.text) == LeadingEar.letters(of: right.text)
            }) {
                pieces[index][0] = renamed(right, LeadingEar.withSmallLetter(right.text))
            }
        }
        let written = LeadingEar.prepared(pieces, by: first, keeping: keeping)
        let second = stretches.flatMap { $0.second + $0.found }.sorted {
            ($0.start, $0.end) < ($1.start, $1.end)
        }
        return restoreAgreed(written, from: first, second: second)
    }

    /// Two of three readers outvote a gap: a word that both the first recognizer
    /// and the Russian helper heard at the same time stays where a stretch reader
    /// left nothing in its place.
    private static func restoreAgreed(_ written: [Word], from first: [Word], second: [Word]) -> [Word] {
        guard !written.isEmpty, !first.isEmpty, !second.isEmpty else { return written }
        let firstLetters = first.map { LeadingEar.letters(of: $0.text) }
        let secondLetters = second.map { LeadingEar.letters(of: $0.text) }
        let agreed = Set(orderedPairs(first.count, second.count) { i, j in
            guard !firstLetters[i].isEmpty, firstLetters[i] == secondLetters[j] else { return 0 }
            let apart = max(0, max(first[i].start, second[j].start) - min(first[i].end, second[j].end))
            return apart < 1.2 ? 1.3 - 0.3 * apart : 0
        }.map(\.left))
        guard !agreed.isEmpty else { return written }

        let writtenLetters = written.map { LeadingEar.letters(of: $0.text) }
        func isNumberLike(_ letters: [Unicode.Scalar]) -> Bool {
            SpokenDigit.values[letters] != nil || letters.contains { ("0"..."9").contains($0) }
        }
        let matched = orderedPairs(written.count, first.count) { i, j in
            let one = writtenLetters[i], other = firstLetters[j]
            guard !one.isEmpty, !other.isEmpty else { return 0 }
            let apart = max(0, max(written[i].start, first[j].start) - min(written[i].end, first[j].end))
            if one == other { return 1 + 0.01 / (1 + apart) }
            guard apart < 1.2, min(one.count, other.count) >= 4,
                  !isNumberLike(one), !isNumberLike(other) else { return 0 }
            let longer = max(one.count, other.count)
            let alike = 1 - Double(LeadingEar.distance(one, other)) / Double(longer)
            return alike >= 0.5 ? alike / 2 : 0
        }
        let pairedWritten = Set(matched.map(\.left))
        let unpairedWrittenLetters = Set(written.indices.filter { !pairedWritten.contains($0) }.map { writtenLetters[$0] })

        // A helper may have written the year in words. Its neighbours
        // can still pair with the first reader, leaving a false gap.
        var inFigures: Set<[Unicode.Scalar]>?
        var result = written
        let anchors = [(-1, -1)] + matched.map { ($0.left, $0.right) } + [(written.count, first.count)]
        for pair in zip(anchors, anchors.dropFirst()).reversed() {
            let (prevW, prevF) = pair.0, (nextW, nextF) = pair.1
            // Only fill a pure gap: where the stretch reader wrote another word
            // (a spelling fix or number in words), its choice stands.
            guard prevW + 1 == nextW, prevF + 1 < nextF else { continue }
            let missing = ((prevF + 1)..<nextF).filter { index in
                guard agreed.contains(index), !CleanVerbatim.isOnlyHesitation(first[index].text) else { return false }
                let letters = firstLetters[index]
                guard !unpairedWrittenLetters.contains(letters) else { return false }
                if isNumberLike(letters) {
                    if inFigures == nil {
                        let text = EnglishNumbers.write(written.map(\.text).joined(separator: " "))
                        inFigures = Set(text.split(whereSeparator: \.isWhitespace).map { LeadingEar.letters(of: String($0)) })
                    }
                    if inFigures?.contains(letters) == true { return false }
                }
                let isStutterBefore = prevF == index - 1 && prevF >= 0 && firstLetters[prevF] == letters
                let isStutterAfter = nextF == index + 1 && nextF < first.count && firstLetters[nextF] == letters
                return !isStutterBefore && !isStutterAfter
            }
            guard !missing.isEmpty else { continue }

            var minStart = prevW >= 0 ? result[prevW].start : 0
            let maxStart = nextW < result.count ? result[nextW].start : nil
            let maxEnd = nextW < result.count ? result[nextW].end : nil
            var inserted: [Word] = missing.map { index in
                let word = first[index]
                let start = maxStart.map { min(max(word.start, minStart), $0) } ?? max(word.start, minStart)
                let end = maxEnd.map { max(start, min(word.end, max(start, $0))) } ?? max(start, word.end)
                minStart = start
                return Word(text: word.text, start: start, end: end, confidence: word.confidence)
            }
            // Keep sentence-ending punctuation and capitals coherent around the filled gap.
            if prevW >= 0, prevF >= 0, !LeadingEar.endsSentence(first[prevF].text),
               result[prevW].text.hasSuffix("."), !result[prevW].text.hasSuffix("..") {
                result[prevW] = renamed(result[prevW], String(result[prevW].text.dropLast()))
                if nextW == result.count, let last = inserted.last, !LeadingEar.endsSentence(last.text) {
                    inserted[inserted.count - 1] = renamed(last, last.text + ".")
                }
            }
            if nextW < result.count, nextF < first.count, isSmall(first[nextF]), !isSmall(result[nextW]),
               let last = inserted.last, !LeadingEar.endsSentence(last.text) {
                let wasCapital = !isSmall(result[nextW])
                result[nextW] = renamed(result[nextW], LeadingEar.withSmallLetter(result[nextW].text))
                if prevW < 0, wasCapital, let firstInserted = inserted.first,
                   let letter = firstInserted.text.firstIndex(where: \.isLetter) {
                    var text = firstInserted.text
                    text.replaceSubrange(letter...letter, with: text[letter].uppercased())
                    inserted[0] = renamed(firstInserted, text)
                }
            }
            result.insert(contentsOf: inserted, at: nextW)
        }
        return result
    }

    private static func orderedPairs(
        _ leftCount: Int, _ rightCount: Int, score: (Int, Int) -> Double
    ) -> [(left: Int, right: Int)] {
        guard leftCount > 0, rightCount > 0 else { return [] }
        let width = rightCount + 1
        var values = [Double](repeating: 0, count: leftCount * rightCount)
        for i in 0..<leftCount {
            for j in 0..<rightCount { values[i * rightCount + j] = score(i, j) }
        }
        var best = [Double](repeating: 0, count: (leftCount + 1) * width)
        for i in 0..<leftCount {
            for j in 0..<rightCount {
                best[(i + 1) * width + j + 1] = max(
                    best[i * width + j + 1], best[(i + 1) * width + j],
                    best[i * width + j] + values[i * rightCount + j]
                )
            }
        }
        var pairs: [(left: Int, right: Int)] = []
        var (i, j) = (leftCount, rightCount)
        while i > 0, j > 0 {
            let here = best[i * width + j], own = values[(i - 1) * rightCount + j - 1]
            if own > 0, here == best[(i - 1) * width + j - 1] + own {
                pairs.append((i - 1, j - 1))
                (i, j) = (i - 1, j - 1)
            } else if here == best[(i - 1) * width + j] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }

    private static func renamed(_ word: Word, _ text: String) -> Word {
        Word(text: text, start: word.start, end: word.end, confidence: word.confidence)
    }

    private static func isSmall(_ word: Word) -> Bool { word.text.first(where: \.isLetter)?.isLowercase == true }

    /// The first one's words that must stand: `taught` ones, and in Russian a
    /// word or two in Latin letters. More of them where Russian is spoken are the
    /// first one's mistake.
    public static func standing(_ taught: Set<Int>, in first: [Word], _ stretches: [Stretch]) -> Set<Int> {
        var standing = taught
        var run: [Int] = []
        func close() {
            if run.count < fewestEnglish { standing.formUnion(run) }
            run = []
        }
        for (index, word) in first.enumerated() {
            let middle = (word.start + word.end) / 2
            let isRussian = stretches.last { $0.time.lowerBound <= middle }?.language == .russian
            switch language(of: word.text) {
            case .english where isRussian: run.append(index)
            case nil: break
            default: close()
            }
        }
        close()
        return standing
    }

    /// A text without times, laid over the first one's words of the same stretch:
    /// a word both have gets its time, and the others share what is between.
    public static func timed(_ text: String, like first: [Word], in time: Range<TimeInterval>) -> [Word] {
        let text = LeadingEnglish.keepingDialledSigns(in: text, of: first, length: time.upperBound)
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var result: [Word] = []
        let steps = SecondEar.steps(
            from: first.map { LeadingEar.letters(of: $0.text) }, to: words.map(LeadingEar.letters)
        )
        for step in steps where !step.new.isEmpty {
            if step.same {
                result += zip(step.new, step.old).map {
                    Word(text: words[$0], start: first[$1].start, end: first[$1].end, confidence: first[$1].confidence)
                }
                continue
            }
            let start = max(time.lowerBound, step.old.lowerBound > 0 ? first[step.old.lowerBound - 1].end : 0)
            let end = max(start, step.old.upperBound < first.count ? first[step.old.upperBound].start : time.upperBound)
            let share = (end - start) / Double(step.new.count)
            result += step.new.enumerated().map { place, word in
                Word(text: words[word], start: start + share * Double(place), end: start + share * Double(place + 1))
            }
        }
        return result
    }

    // MARK: Languages

    static func language(of word: String) -> Language? {
        let isRussian = word.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter)
        let isEnglish = word.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
        return isRussian == isEnglish ? nil : isRussian ? .russian : .english
    }

    /// Every word that has a language, with the Russian helper's opinion, and that
    /// helper's words where the first one has none.
    private static func marks(_ first: [Word], _ second: [Word]) -> [Mark] {
        var heard = second.compactMap { word in
            language(of: word.text).map { Mark(start: word.start, end: word.end, language: $0) }
        }
        // A single word in the other alphabet may be a slip.
        var from = 0
        var sure: [Mark] = []
        while from < heard.count {
            let to = heard[from...].firstIndex { $0.language != heard[from].language } ?? heard.count
            if to - from >= fewestHeard { sure += heard[from..<to] }
            from = to
        }
        heard = sure
        var marks = first.compactMap { word -> Mark? in
            var shared: [Language: Double] = [:]
            for other in heard {
                let both = min(other.end, word.end) - max(other.start, word.start)
                if both > 0 { shared[other.language, default: 0] += both }
            }
            let english = shared[.english] ?? 0, russian = shared[.russian] ?? 0
            guard let language = english > russian ? .english : russian > 0 ? .russian : language(of: word.text)
            else { return nil }
            return Mark(start: word.start, end: word.end, language: language)
        }
        marks += heard.filter { other in
            !first.contains { min(other.end, $0.end) - max(other.start, $0.start) > 0.3 * (other.end - other.start) }
        }
        return sorted(marks)
    }

    private static func sorted(_ marks: [Mark]) -> [Mark] {
        marks.enumerated().sorted {
            ($0.element.start + $0.element.end, $0.offset) < ($1.element.start + $1.element.end, $1.offset)
        }.map(\.element)
    }

    private struct Run { var language: Language?; var marks: Range<Int> }

    /// Words of one language in a row. Borrowed ones go to the Russian beside
    /// them; too few to tell are nobody's.
    private static func runs(_ marks: [Mark]) -> [Run] {
        var plain: [Run] = []
        for (index, mark) in marks.enumerated() {
            if plain.last?.language == mark.language {
                plain[plain.count - 1].marks = plain[plain.count - 1].marks.lowerBound..<index + 1
            } else {
                plain.append(Run(language: mark.language, marks: index..<index + 1))
            }
        }
        var runs: [Run] = []
        for (index, run) in plain.enumerated() {
            var language = run.language
            if plain.count > 1, run.language == .english, run.marks.count < fewestEnglish {
                let beside = plain[max(0, index - 1)..<min(plain.count, index + 2)]
                let isBorrowed = beside.contains { $0.language == .russian && $0.marks.count >= fewestRussian }
                language = isBorrowed ? .russian : nil
            } else if plain.count > 1, run.language == .russian, run.marks.count < fewestRussian {
                language = nil
            }
            if let last = runs.last, last.language == language {
                runs[runs.count - 1].marks = last.marks.lowerBound..<run.marks.upperBound
            } else {
                runs.append(Run(language: language, marks: run.marks))
            }
        }
        return runs
    }

    private static func both(_ runs: [Run]) -> Bool {
        runs.contains { $0.language == .russian } && runs.contains { $0.language == .english }
    }

    /// Between two words: the middle of the longest quiet, else the softest
    /// moment, and without numbers the middle.
    private func border(from end: TimeInterval, to start: TimeInterval) -> TimeInterval {
        let clampedEnd = end.isFinite ? min(length, max(0, end)) : length
        let clampedStart = start.isFinite ? min(length, max(0, start)) : length
        let lo = Int(max(0, clampedEnd - Self.near) / Self.step)
        let hi = max(lo, Int(min(length + Self.near, clampedStart + Self.near) / Self.step) + 1)
        let range = lo..<hi
        let places = rows.indices.clamped(to: range)
        guard !places.isEmpty else { return min(length, max(0, (clampedEnd + clampedStart) / 2)) }
        var longest = 0..<0
        var from = places.lowerBound
        for place in places.lowerBound...places.upperBound where place == places.upperBound || rows[place].isVoiced {
            if place - from > longest.count { longest = from..<place }
            from = place + 1
        }
        if longest.count >= 2 { return min(length, Double(longest.lowerBound + longest.upperBound) / 2 * Self.step) }
        let softest = places.min { rows[$0].level < rows[$1].level } ?? places.lowerBound
        return min(length, (Double(softest) + 0.5) * Self.step)
    }
}
