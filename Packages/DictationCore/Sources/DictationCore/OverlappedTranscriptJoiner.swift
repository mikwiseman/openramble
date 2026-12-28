import Foundation

/// Constants for streaming unbroken noisy speech in overlapped valley pieces
/// so Voice 5.1 (with Voice Lock) and leading helpers finish earlier pieces
/// while the person speaks and leave only a bounded tail after key-up.
public enum OverlappedStreamPolicy {
    public static let sampleRate = 16_000
    /// Left overlap prepended before an unbroken valley cut: 2.0 s
    /// (`25 × 1280` samples = exact multiple of the 80 ms FDDT / encoder step,
    /// matching `LeadingEarSource.overlap` so Voice 5.1 and the Russian helper
    /// read the exact same tail slice and share `TakeVoice`).
    public static let overlap = LeadingEarSource.overlap
    /// Maximum new audio accumulated without a silence pause before cutting at
    /// the quietest valley: 12 s (so the post-key-up tail is at most 12 s new +
    /// 2 s overlap = 14 s).
    public static let unbrokenLongest = 12 * sampleRate
    /// Window at the end of `unbrokenLongest` searched for the quietest valley: 4 s.
    public static let unbrokenReach = 4 * sampleRate
    /// The last piece is read with so much of the sound before it that it is this
    /// long. Nobody chose where a take ends: a few seconds alone are too little to
    /// follow a voice in a loud room, and whole sentences stayed out.
    public static let shortestLast = 10 * sampleRate
    /// Up to this much the second one reads behind its own last piece in one go,
    /// as it does where nothing is read in such pieces.
    public static let longestRest = 20 * sampleRate
    /// How much of the sound before it the last piece of `count` samples brings along.
    public static func before(last count: Int) -> Int { max(overlap, shortestLast - count) }
    /// Only a take of more than thirty seconds is read in such pieces, then from
    /// its beginning on. A shorter one is read whole at its end, as it always was:
    /// that is quick enough, and the second one reads its cleaned sound, which no
    /// longer take has.
    public static let begins = SecondEarSource.longestTake + 1
    /// A take expected in English only from 45 seconds on: a shorter one loses more
    /// at its seams than it gains.
    public static let beginsInEnglish = 45 * sampleRate
    /// Where such pieces end.
    public static var places: QuietestPlace { QuietestPlace(longest: unbrokenLongest, reach: unbrokenReach) }
    /// Shared post-key-up budget for recognition + helper tail + pause settling
    /// when overlapped streaming is active, leaving ~40 ms for pipeline & paste
    /// under the 400 ms total goal.
    public static let postKeyUpBudget: Duration = .milliseconds(360)
    /// Maximum timestamp separation for matching the same anchor word inside
    /// the 2.0 s overlap zone (0.3 s, matching `LeadingParts`).
    static let anchorToleranceSamples = 4_800
    /// Boundary deduplication window when falling back to midpoint timestamp
    /// splitting without an anchor match (0.6 s, matching `ore.c`).
    static let dedupWindowSamples = 9_600
    /// From this certainty on, a word that only the piece before a cut has heard is
    /// mostly right, and below it mostly wrong.
    static let surelyHeard = 0.85
    /// Where a cut could have torn a number (`WholeNumbers.couldBeTorn`), the pieces on both
    /// sides of it are read once more together, up to this long.
    static let longestAgain = 38 * sampleRate
    /// So much speech without a pause is kept to be read in one go where that is not enough.
    static let longestStretch = 300 * sampleRate

    /// One reading of speech that was cut where nobody paused.
    struct Reading {
        let words: [ASRResult.Word]
        /// What it has read, on the clock of the take, and how much of that belongs to the
        /// piece before it.
        let sound: Range<Int>
        let overlap: Int

        /// Whether the cut behind it could have torn a number.
        var tearsBehind: Bool {
            WholeNumbers.couldBeTorn(in: words, at: seconds(sound.count - OverlappedStreamPolicy.overlap)...(.infinity))
        }

        /// Whether the cut before it could have. What both have heard is divided in the
        /// middle, so in a longer share only that place counts.
        var tearsBefore: Bool {
            let middle = overlap / 2, reach = OverlappedStreamPolicy.overlap / 2
            return overlap > 0 && WholeNumbers.couldBeTorn(in: words, at: seconds(middle - reach)...seconds(middle + reach))
        }

        private func seconds(_ samples: Int) -> Double { Double(samples) / Double(sampleRate) }
    }

    /// Whether what was heard in two pieces read in one go may stand for them: something,
    /// and no fewer digits than one of them alone has.
    static func mayStand(_ words: [ASRResult.Word], for pieces: [[ASRResult.Word]]) -> Bool {
        let count = WholeNumbers.count(in: words)
        return !words.isEmpty && pieces.allSatisfy { WholeNumbers.count(in: $0) <= count }
    }

    /// The readings that stand of pieces in their order: one that begins exactly where an
    /// earlier one did has read all that lies between, too.
    static func standing(_ readings: [Reading]) -> [Reading] {
        readings.reduce(into: []) { standing, reading in
            guard let same = standing.firstIndex(where: { $0.sound.lowerBound == reading.sound.lowerBound }) else {
                return standing.append(reading)
            }
            let overlap = standing[same].overlap
            standing.removeSubrange(same...)
            standing.append(.init(words: reading.words, sound: reading.sound, overlap: overlap))
        }
    }

    /// The readings that stand of the pieces from `first` on.
    static func standing(_ words: [[ASRResult.Word]], overlaps: [Int], counts: [Int], from first: Int) -> [Reading] {
        var base = counts.prefix(first).reduce(0, +)
        return standing((first..<min(words.count, overlaps.count, counts.count)).map { place in
            defer { base += counts[place] }
            return Reading(words: words[place], sound: base - overlaps[place]..<base + counts[place], overlap: overlaps[place])
        })
    }

    /// Whether a cut between two of `readings` could have torn a number.
    static func isTorn(_ readings: [Reading]) -> Bool {
        zip(readings, readings.dropFirst()).contains { $0.tearsBehind || $1.tearsBefore }
    }
}

/// Joins consecutive streamed pieces when some cuts landed in unbroken noisy
/// speech with left audio overlap (`OverlappedStreamPolicy.overlap`).
///
/// Pure, deterministic, and independent of audio hardware or ML runtimes.
/// Uses the same 2.0 s overlap + midpoint anchor matching proven zero-loss in
/// `LeadingParts.joined`:
/// - For a piece starting after a true silence cut (`overlap == 0`), words are
///   simply appended on the take's clock.
/// - For a piece starting after an unbroken valley cut (`overlap > 0`), the
///   splice point sits at `seam - overlap / 2` (1.0 s inside *both* pieces,
///   clear of both encoder edge effects and Voice Lock FDDT edge clamping).
///   An identical word within ±0.3 s closest to that midpoint anchors the join;
///   otherwise words split cleanly at the midpoint with boundary deduplication.
public enum OverlappedTranscriptJoiner {
    /// One decoded segment on the take's timeline.
    public struct Piece: Sendable, Equatable {
        /// Take-clock start of the new (core) audio owned by this piece.
        public let coreStart: Int
        /// Number of new (core) samples owned by this piece.
        public let coreCount: Int
        /// Number of left-overlap samples prepended before `coreStart` when decoded.
        public let overlap: Int
        /// Trimmed transcript returned for `[coreStart - overlap ..< coreStart + coreCount)`.
        public let text: String
        /// Word timings on the decoded slice's own clock (0 = `coreStart - overlap`).
        public let words: [ASRResult.Word]
        /// Whether the right edge of this piece was an unbroken valley cut (vs
        /// a true silence pause or the end of the take).
        public let endedUnbroken: Bool

        public init(
            coreStart: Int,
            coreCount: Int,
            overlap: Int,
            text: String,
            words: [ASRResult.Word],
            endedUnbroken: Bool
        ) {
            self.coreStart = coreStart
            self.coreCount = coreCount
            self.overlap = overlap
            self.text = text
            self.words = words
            self.endedUnbroken = endedUnbroken
        }

        public var decodeStart: Int { coreStart - overlap }
        public var coreEnd: Int { coreStart + coreCount }

        /// The same reading as one piece that begins where `earlier` does.
        func from(_ earlier: Piece) -> Piece {
            Piece(
                coreStart: earlier.coreStart, coreCount: coreEnd - earlier.coreStart, overlap: earlier.overlap,
                text: text, words: words, endedUnbroken: endedUnbroken
            )
        }
    }

    public struct Joined: Sendable, Equatable {
        public let text: String
        public let words: [ASRResult.Word]
        let stretches: [TakeStretch]
    }

    /// Joins `pieces` in order onto the take's clock (`0..<totalSamples`).
    /// Consecutive pieces separated by unbroken valley cuts are grouped into a
    /// single `TakeStretch` (while true silence cuts start a new `TakeStretch`),
    /// matching how `EarlyReadings` and `LeadingParts` align parts within a stretch.
    static func join(_ pieces: [Piece], totalSamples: Int) -> Joined {
        let allHaveTimings = pieces.allSatisfy { piece in
            piece.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !piece.words.isEmpty
        }

        if allHaveTimings {
            return joinTimed(pieces, totalSamples: totalSamples)
        }
        return joinUntimed(pieces, totalSamples: totalSamples)
    }

    /// A seam decides what to write, never whether a question should submit it.
    /// Keep only a veto. Do not restore words or change their times or spelling.
    static func ambiguousReturn(_ joined: Joined, across pieces: [Piece]) -> Bool {
        guard let i = pieces.lastIndex(where: { !$0.text.isEmpty }), i > 0,
              pieces[i].overlap > 0,
              TrailingCommandParser.parse(joined.text).command == .pressReturn else { return false }
        let earlier = pieces[i - 1], later = pieces[i]
        if let last = joined.words.last {
            // Either reading may miss a word both heard: "Draft. Don't send"
            // and "Draft. Send it.", or "Draft. Send" and "Don't send it." So each
            // has to end in the same command, wherever the two share their sound.
            if deniesReturn(from: later, to: joined.words) || pieces[..<i].contains(where: {
                $0.coreEnd > later.decodeStart && deniesReturn(until: $0, to: joined.words)
            }) { return true }
            let end = wordMiddleSamples(last)
            return [earlier, later].contains { piece in
                guard let word = piece.words.last, word.text.contains("?"),
                      LeadingEar.letters(of: word.text) == LeadingEar.letters(of: last.text) else { return false }
                return abs(piece.decodeStart + wordMiddleSamples(word) - end) < OverlappedStreamPolicy.dedupWindowSamples
            }
        }
        // Without a clock, only the exact suffix the join itself deduplicates.
        let left = earlier.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let right = later.text.split(whereSeparator: \.isWhitespace).map(String.init)
        return (left.last?.contains("?") == true || right.last?.contains("?") == true)
            && !right.isEmpty && joinTextTokens(left, right) == left
    }

    /// Whether the text ends in no command once `piece` has the word up to where
    /// it ends, and the joined words follow only from there on. Its last word takes
    /// the mark of the later reading, which alone has heard how it goes on.
    private static func deniesReturn(until piece: Piece, to joined: [ASRResult.Word]) -> Bool {
        let heard = shift(piece.words, by: piece.decodeStart)
        guard let last = heard.last else { return false }
        let same = joined.lastIndex { isSame($0, last) }
        let rest = same ?? joined.firstIndex { wordMiddleSamples($0) > wordMiddleSamples(last) } ?? joined.count
        return hasNoReturn(heard.dropLast(same == nil ? 0 : 1) + joined[rest...])
    }

    /// The same for the reading that has the end: the joined words only up to where
    /// it begins.
    private static func deniesReturn(from piece: Piece, to joined: [ASRResult.Word]) -> Bool {
        let heard = shift(piece.words, by: piece.decodeStart)
        guard let first = heard.first else { return false }
        let start = joined.firstIndex { isSame($0, first) || wordMiddleSamples($0) >= wordMiddleSamples(first) }
        return hasNoReturn(joined[..<(start ?? joined.count)] + heard)
    }

    private static func isSame(_ one: ASRResult.Word, _ other: ASRResult.Word) -> Bool {
        LeadingEar.letters(of: one.text) == LeadingEar.letters(of: other.text)
            && abs(wordMiddleSamples(one) - wordMiddleSamples(other)) < OverlappedStreamPolicy.dedupWindowSamples
    }

    private static func hasNoReturn(_ words: some Sequence<ASRResult.Word>) -> Bool {
        let text = words.map(\.text).joined(separator: " ")
        return TextPipeline(allowPressReturnCommand: true).process(text).command != .pressReturn
    }

    /// Extracts words belonging to the piece's own core region (`[overlap ..< overlap + coreCount)`)
    /// shifted onto `[0 ..< coreCount)` so live listeners (`EarlyEnglish`, `LiveWords`)
    /// receive monotonic non-overlapping pieces while the person speaks.
    public static func coreResult(
        _ result: ASRResult,
        overlap: Int,
        coreCount: Int
    ) -> ASRResult {
        guard overlap > 0 else { return result }
        let overlapSeconds = Double(overlap) / Double(OverlappedStreamPolicy.sampleRate)
        let coreDuration = Double(coreCount) / Double(OverlappedStreamPolicy.sampleRate)
        let coreWords: [ASRResult.Word] = result.words.compactMap { word in
            let midSamples = Int((word.start + word.end) * Double(OverlappedStreamPolicy.sampleRate) / 2.0)
            guard midSamples >= overlap else { return nil }
            let start = max(0, word.start - overlapSeconds)
            let end = max(start, min(coreDuration, word.end - overlapSeconds))
            return ASRResult.Word(text: word.text, start: start, end: end, confidence: word.confidence)
        }
        let coreText = coreWords.isEmpty && !result.words.isEmpty
            ? ""
            : (coreWords.isEmpty ? result.text : coreWords.map(\.text).joined(separator: " "))
        return ASRResult(
            text: coreText,
            words: coreWords,
            audioDuration: coreDuration,
            processingDuration: result.processingDuration,
            engineDispatchDuration: result.engineDispatchDuration,
            queueingDuration: result.queueingDuration,
            decodingDuration: result.decodingDuration,
            melDuration: result.melDuration,
            encodeDuration: result.encodeDuration,
            decodeDuration: result.decodeDuration,
            usedSpeakerConditioning: result.usedSpeakerConditioning,
            engineRun: result.engineRun
        )
    }

    /// Joins two take-clock word sequences across a seam at `seam` samples
    /// with `overlap` samples of shared audio `[seam - overlap, seam)`.
    public static func joinWords(
        _ one: [ASRResult.Word],
        _ other: [ASRResult.Word],
        seam: Int,
        overlap: Int
    ) -> [ASRResult.Word] {
        guard overlap > 0, seam > 0 else { return one + other }
        guard !other.isEmpty else { return one }
        return numbers(from: join(one.flatMap(digits), other.flatMap(digits), seam: seam, overlap: overlap))
    }

    private static func join(
        _ one: [ASRResult.Word], _ other: [ASRResult.Word], seam: Int, overlap: Int
    ) -> [ASRResult.Word] {
        guard !one.isEmpty else {
            let middle = seam - overlap / 2
            return other.filter { wordMiddleSamples($0) >= middle }
        }

        let middle = seam - overlap / 2
        let shared = pairs(one, other, from: max(0, seam - overlap))

        // The later piece's words from `theirs` on, and what only the earlier one has
        // heard from `mine` on. A word both have was said once. Another one stays if
        // it was heard surely and lies free before a word that reaches over the cut:
        // where the later one has read a whole word more, it has listened there too.
        // The word both have right before it may reach into its first half, since the
        // two hear the same word at slightly different times.
        func words(from mine: Int, _ theirs: Int) -> [ASRResult.Word] {
            let end = Double(seam) / Double(OverlappedStreamPolicy.sampleRate)
            var words: [ASRResult.Word] = [], next = theirs
            for place in mine..<one.count {
                let word = one[place]
                if let pair = shared[place] {
                    // For the other piece it may lie before the middle.
                    words += pair < next ? [word] : Array(other[next...pair])
                    next = max(next, pair + 1)
                    continue
                }
                let isBehindShared = mine > 0 && shared[mine - 1] == next - 1
                if word.end < end, word.confidence ?? 1 >= OverlappedStreamPolicy.surelyHeard,
                   next == 0 || other[next - 1].end <= (isBehindShared ? (word.start + word.end) / 2 : word.start),
                   next == other.count || word.end <= other[next].start && other[next].end > end {
                    words.append(word)
                }
            }
            return words + other[next...]
        }

        // The word nearest to the middle that both have heard at the same time holds
        // the two together, first one after which the time doesn't run back.
        var best: (one: Int, other: Int, isInOrder: Bool, apart: Int)?
        for (place, pair) in shared.sorted(by: { $0.key < $1.key }) {
            let word = one[place], at = wordMiddleSamples(word), there = wordMiddleSamples(other[pair])
            guard abs(there - at) < OverlappedStreamPolicy.anchorToleranceSamples else { continue }
            let next = pair + 1 < other.count ? other[pair + 1] : nil
            let isInOrder = next.map { word.start <= $0.start && at <= wordMiddleSamples($0) } ?? true
            let apart = abs(at - middle)
            if let best, best.isInOrder == isInOrder ? apart >= best.apart : best.isInOrder { continue }
            best = (place, pair, isInOrder, apart)
        }
        if let best {
            // If the anchor was the final word of `one` and received a spurious
            // sentence-ending period while `other` continues the sentence, `other`'s
            // version of it stands, so punctuation stays intact, at `one`'s time.
            var anchor = one[best.one]
            if best.one == one.count - 1, LeadingEar.endsSentence(anchor.text),
               !LeadingEar.endsSentence(other[best.other].text) {
                anchor = .init(
                    text: other[best.other].text, start: anchor.start, end: anchor.end,
                    confidence: other[best.other].confidence
                )
            }
            return Array(one[..<best.one]) + [anchor] + words(from: best.one + 1, best.other + 1)
        }

        // Else the middle divides them, and a word both have heard, one before it and
        // the other behind it, is said before it.
        let mine = one.firstIndex { wordMiddleSamples($0) >= middle } ?? one.count
        var theirs = other.firstIndex { wordMiddleSamples($0) >= middle } ?? other.count
        if let said = shared.filter({ $0.key < mine }).values.max() { theirs = max(theirs, said + 1) }
        return Array(one[..<mine]).followed(by: words(from: mine, theirs))
    }

    // MARK: - Private

    /// The words both pieces have heard from this sample of the take on, by their
    /// places: the same letters at about the same time, in the order of both, as many
    /// as there are, and of several ways the one nearest in time.
    private static func pairs(
        _ one: [ASRResult.Word], _ other: [ASRResult.Word], from start: Int
    ) -> [Int: Int] {
        func keys(_ words: [ASRResult.Word]) -> [(place: Int, at: Int, start: Int, letters: [Unicode.Scalar])] {
            words.indices.compactMap { place in
                let at = wordMiddleSamples(words[place])
                guard at >= start else { return nil }
                let said = LeadingEar.letters(of: words[place].text), letters = SpokenDigit.values[said] ?? said
                guard !letters.isEmpty else { return nil }
                return (place, at, Int(words[place].start * Double(OverlappedStreamPolicy.sampleRate)), letters)
            }
        }
        let mine = keys(one), theirs = keys(other)
        var ways = [[(count: Int, apart: Int, pairs: [Int: Int])]](
            repeating: .init(repeating: (0, 0, [:]), count: theirs.count + 1), count: mine.count + 1
        )
        for (i, a) in mine.enumerated() {
            for (j, b) in theirs.enumerated() {
                var way = ways[i][j + 1]
                func take(_ other: (count: Int, apart: Int, pairs: [Int: Int])) {
                    if (-other.count, other.apart) < (-way.count, way.apart) { way = other }
                }
                take(ways[i + 1][j])
                // One of them may last into the pause behind the word.
                let apart = min(abs(a.at - b.at), abs(a.start - b.start))
                if apart < OverlappedStreamPolicy.dedupWindowSamples, a.letters == b.letters {
                    var longer = ways[i][j]
                    longer = (longer.count + 1, longer.apart + apart, longer.pairs)
                    longer.pairs[a.place] = b.place
                    take(longer)
                }
                ways[i + 1][j + 1] = way
            }
        }
        return ways[mine.count][theirs.count].pairs
    }

    /// A number is written as one word, and where a cut lies within a long one, the
    /// two pieces have different words: "58188944." and "889445". So it is joined
    /// digit by digit, each with its part of the time, and a code letter by letter.
    private static func digits(of word: ASRResult.Word) -> [ASRResult.Word] {
        let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let places = text.indices.filter { text[$0].isLetter || isDigit(text[$0]) }
        let count = places.count { isDigit(text[$0]) }
        guard places.count > 1, places[0] == text.startIndex, let last = places.last,
              count == places.count || count >= 3 && count * 2 > places.count,
              text[..<last].allSatisfy({ $0.isLetter || isDigit($0) || $0 == "-" }),
              text[last...].dropFirst().allSatisfy(\.isPunctuation)
        else { return [word] }
        let long = (word.end - word.start) / Double(places.count)
        return places.indices.map { place in
            let isLast = place == places.count - 1, end = isLast ? text.endIndex : places[place + 1]
            return .init(
                text: (isDigit(text[places[place]]) ? "" : goesOn) + text[places[place]..<end] + (isLast ? "" : goesOn),
                start: word.start + long * Double(place), end: isLast ? word.end : word.start + long * Double(place + 1),
                confidence: word.confidence
            )
        }
    }

    /// What was one word, or goes on in the later piece, is one again.
    private static func numbers(from digits: [ASRResult.Word]) -> [ASRResult.Word] {
        var words: [ASRResult.Word] = [], isOpen = false
        for digit in digits {
            let isLetter = digit.text.hasPrefix(goesOn), goes = digit.text.hasSuffix(goesOn)
            let text = isLetter || goes ? digit.text.replacing(goesOn, with: "") : digit.text
            defer { isOpen = goes }
            guard isOpen, let last = words.last, isLetter || text.first.map(isDigit) == true else {
                closeLast()
                words.append(isLetter || goes
                    ? .init(text: text, start: digit.start, end: digit.end, confidence: digit.confidence) : digit)
                continue
            }
            words[words.count - 1] = .init(
                text: last.text + text, start: last.start, end: digit.end,
                confidence: last.confidence.map { min($0, digit.confidence ?? $0) }
            )
        }
        closeLast()
        return words

        // Its next digit is in neither piece.
        func closeLast() {
            guard isOpen, let last = words.last else { return }
            words[words.count - 1] = .init(
                text: last.text.trimmingCharacters(in: ["-"]), start: last.start, end: last.end, confidence: last.confidence
            )
        }
    }

    /// Behind a digit whose number goes on, and around a letter within a code: a mark
    /// no recognizer writes.
    private static let goesOn = "\u{2060}"
    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }

    private static func joinTimed(_ pieces: [Piece], totalSamples: Int) -> Joined {
        var allWords: [ASRResult.Word] = []
        var stretches: [TakeStretch] = []
        var groupStart = 0
        var groupWords: [ASRResult.Word] = []
        // Where each piece of the stretch begins, and the words before it.
        var begun: [(piece: Piece, all: [ASRResult.Word], group: [ASRResult.Word])] = []
        var before: [ASRResult.Word] = []

        for (index, piece) in pieces.enumerated() {
            let shifted = shift(piece.words, by: piece.decodeStart)
            var piece = piece
            if piece.overlap > 0, let same = begun.firstIndex(where: { $0.piece.decodeStart == piece.decodeStart }) {
                // It has read that one again, and all since.
                (allWords, groupWords) = (begun[same].all, begun[same].group)
                piece = piece.from(begun[same].piece)
                begun.removeSubrange(same...)
            }
            begun.append((piece, allWords, groupWords))
            if piece.overlap > 0, piece.decodeStart <= groupStart {
                // It was read from the beginning of the stretch on.
                allWords = before + shifted
                groupWords = shifted
            } else if piece.overlap > 0 {
                allWords = joinWords(allWords, shifted, seam: piece.coreStart, overlap: piece.overlap)
                groupWords = joinWords(groupWords, shifted, seam: piece.coreStart, overlap: piece.overlap)
            } else {
                allWords.append(contentsOf: shifted)
                groupWords.append(contentsOf: shifted)
            }

            let isLast = index == pieces.count - 1
            if !piece.endedUnbroken || isLast {
                let rangeEnd = isLast ? max(piece.coreEnd, min(totalSamples, piece.coreEnd)) : piece.coreEnd
                let groupText = groupWords
                    .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                stretches.append(TakeStretch(range: groupStart..<rangeEnd, text: groupText))
                groupStart = rangeEnd
                groupWords = []
                begun = []
                before = allWords
            }
        }

        let text = allWords
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return Joined(text: text, words: allWords, stretches: stretches)
    }

    private static func joinUntimed(_ pieces: [Piece], totalSamples: Int) -> Joined {
        var allTokens: [String] = []
        var stretches: [TakeStretch] = []
        var groupStart = 0
        var groupTokens: [String] = []
        var begun: [(piece: Piece, all: [String], group: [String])] = []
        var before: [String] = []

        for (index, piece) in pieces.enumerated() {
            let tokens = piece.text
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            var piece = piece
            if piece.overlap > 0, let same = begun.firstIndex(where: { $0.piece.decodeStart == piece.decodeStart }) {
                (allTokens, groupTokens) = (begun[same].all, begun[same].group)
                piece = piece.from(begun[same].piece)
                begun.removeSubrange(same...)
            }
            begun.append((piece, allTokens, groupTokens))
            if piece.overlap > 0, piece.decodeStart <= groupStart {
                allTokens = before + tokens
                groupTokens = tokens
            } else if piece.overlap > 0 {
                allTokens = joinTextTokens(allTokens, tokens)
                groupTokens = joinTextTokens(groupTokens, tokens)
            } else {
                allTokens.append(contentsOf: tokens)
                groupTokens.append(contentsOf: tokens)
            }

            let isLast = index == pieces.count - 1
            if !piece.endedUnbroken || isLast {
                let rangeEnd = isLast ? max(piece.coreEnd, min(totalSamples, piece.coreEnd)) : piece.coreEnd
                stretches.append(TakeStretch(range: groupStart..<rangeEnd, text: groupTokens.joined(separator: " ")))
                groupStart = rangeEnd
                groupTokens = []
                begun = []
                before = allTokens
            }
        }

        return Joined(text: allTokens.joined(separator: " "), words: [], stretches: stretches)
    }

    /// Fallback seam dedup for untimed recognizers (e.g. test doubles without
    /// word timestamps): trims up to 6 matching overlapping boundary tokens.
    private static func joinTextTokens(_ left: [String], _ right: [String]) -> [String] {
        guard !left.isEmpty, !right.isEmpty else { return left + right }
        let maxMatch = min(6, left.count, right.count)
        for length in stride(from: maxMatch, through: 1, by: -1) {
            let leftSuffix = left.suffix(length).map(LeadingEar.letters(of:))
            let rightPrefix = right.prefix(length).map(LeadingEar.letters(of:))
            if leftSuffix == rightPrefix, leftSuffix.allSatisfy({ !$0.isEmpty }) {
                return left + right.dropFirst(length)
            }
        }
        return left + right
    }

    private static func shift(_ words: [ASRResult.Word], by samples: Int) -> [ASRResult.Word] {
        guard samples != 0 else { return words }
        let seconds = Double(samples) / Double(OverlappedStreamPolicy.sampleRate)
        return words.map {
            ASRResult.Word(
                text: $0.text,
                start: $0.start + seconds,
                end: $0.end + seconds,
                confidence: $0.confidence
            )
        }
    }

    private static func wordMiddleSamples(_ word: ASRResult.Word) -> Int {
        Int((word.start + word.end) * Double(OverlappedStreamPolicy.sampleRate) / 2.0)
    }
}
