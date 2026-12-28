import Foundation

/// The second recognizer's text leads, and the first one guards it.
///
/// For a second recognizer that was taught the person's voice as well
/// (Voice Lock). Then it no longer writes down everybody in the room, and in
/// noise, or with a stranger talking over the person, it hears more words right
/// than the first. What it does badly is leave out: a whole answer now and
/// then, or what comes after a pause. The first one rarely does, so it says
/// whether the person speaks at all and fills the holes.
///
/// `SecondEar` is the other way round, and stays the rule for a second
/// recognizer that was not taught the voice.
///
/// The rule, for a Russian take with Voice Lock on:
///
/// 1. The first one hears nothing: nothing is written.
/// 2. The second one hears nothing, or writes Latin letters where the first one
///    writes Russian ones: the first one's text, if the voice in its words is at
///    least a little the person's (`owner`).
/// 3. In a quiet place, where the two differ in at most half of the words, what
///    is written today stays (`today`): there the older rule is as good.
/// 4. Otherwise the second one's words stand. Words only the first one has go
///    into the hole where they were said, if the voice there is the person's
///    and the first one is sure of them.
///
/// The second one reads a take in pieces: a long pause of the person is not
/// given to it (`pieces`). In practice takes where somebody else talks in the
/// pause it left out 3.2 of 100 of the person's words read whole, and 2.4 read
/// in pieces. Each piece begins with a capital and ends with a full stop, so
/// somebody has to look at the marks where a sentence goes on (`ThinkingPauses`).
///
/// **The numbers were chosen together** on practice takes and counted once on 89
/// people nobody had used; `pieces` was chosen afterwards, on practice alone.
/// Another number is another rule and wants its own measurement.
public enum LeadingEar {
    /// How much the voice in the first one's words must be the person's, when
    /// nothing else was heard. A little is enough: it only keeps a room full of
    /// strangers out, one stranger alone can sound more like the person.
    private static let owner = 0.08
    /// How much what the sound cleaner has found in a take must be the person's
    /// voice, all of it taken together.
    private static let person: Float = 0.5
    /// Up to this likeness of the loudest voices somebody else is louder than the
    /// person for a good part of the take.
    private static let louder = 0.4
    /// Decibels between the loud and the soft moments of a take. In noise the
    /// soft ones are filled up, so a wide gap is a quiet place.
    private static let quiet = 28.0
    /// Up to this share of different words the two heard the same sentence.
    private static let half = 0.5
    /// How much of the likeness of the words both have a hole must reach.
    private static let sameVoice = 0.6
    /// How sure the first one must be of the words in a hole, on average.
    private static let sure = 0.8
    /// Words share a place when they overlap by more than this share of one.
    private static let touch = 0.3
    /// Seconds in one row of the Lock's numbers.
    private static let step = 0.08
    /// How far around a word its voice is looked for, in seconds.
    private static let edge = 0.16
    /// From this pause on, in seconds, the take is read in pieces.
    private static let pause = 1.5
    /// How much of a pause stays at each piece, in seconds.
    private static let kept = 0.4

    /// Which rule wrote the text.
    public enum Reason: String, Sendable, Codable, CaseIterable {
        /// There are no numbers of the Lock, so nobody can say whose voice it
        /// is: today's text. The rule was measured with the Lock only.
        case unlocked
        /// The first one heard nothing.
        case silence
        /// The first one heard nothing, the second one the person among others.
        case alone
        /// The second one heard nothing, the first one heard the person.
        case filled
        /// The second one heard nothing, the first one somebody else.
        case stranger
        /// A quiet place: today's text.
        case quiet
        /// The second one's words.
        case led
        /// The second one's words, and the first one's in its holes.
        case repaired
        /// The take is in two languages, and `MixedEar` has written it.
        case mixed
    }

    public struct Outcome: Sendable, Equatable {
        public let text: String
        public let words: [ASRResult.Word]
        public let reason: Reason
        /// How many long numbers the first one has heard from the person where nothing
        /// is written of them, because the second one has another word there.
        public let numbersLeftOut: Int

        public init(text: String, words: [ASRResult.Word], reason: Reason, numbersLeftOut: Int = 0) {
            self.text = text
            self.words = words
            self.reason = reason
            self.numbersLeftOut = numbersLeftOut
        }
    }

    /// The stretches of a take the second one reads, in seconds: all of it, or
    /// what is left without the pauses between the first one's words.
    public static func pieces(of first: [ASRResult.Word], length: TimeInterval) -> [Range<TimeInterval>] {
        let words = first.filter { !letters(of: $0.text).isEmpty }
        var pieces: [Range<TimeInterval>] = []
        var start = 0.0
        for (word, next) in zip(words, words.dropFirst()) where next.start - word.end > pause {
            pieces.append(start..<max(start, word.end + kept))
            start = next.start - kept
        }
        pieces.append(start..<max(start, length))
        return pieces
    }

    /// The same, and no stretch is longer than `longest`: a longer one is cut in
    /// the widest gap between two words of its second half, or without words at
    /// the limit. The rule was measured on takes below that length.
    public static func pieces(
        of first: [ASRResult.Word], length: TimeInterval, longest: TimeInterval
    ) -> [Range<TimeInterval>] {
        pieces(of: first, length: length).flatMap { piece in
            var cut: [Range<TimeInterval>] = []
            var rest = piece
            while rest.upperBound - rest.lowerBound > longest {
                let end = rest.lowerBound + longest
                let gaps = zip(first, first.dropFirst()).filter {
                    let middle = ($0.end + $1.start) / 2
                    return middle > rest.lowerBound + longest / 2 && middle <= end
                }
                let widest = gaps.max { $0.1.start - $0.0.end < $1.1.start - $1.0.end }
                let place = widest.map { ($0.0.end + $0.1.start) / 2 } ?? end
                cut.append(rest.lowerBound..<place)
                rest = place..<rest.upperBound
            }
            return cut + [rest]
        }
    }

    /// Whether the rule is for this take at all: in a take that is mostly
    /// Latin letters, two texts of the second recognizer would be compared in
    /// a language it was not chosen for.
    public static func isFor(_ first: [ASRResult.Word]) -> Bool {
        let words = first.map(Word.init).filter { !$0.letters.isEmpty }
        return !words.isEmpty && !isLatin(words)
    }

    /// Whether somebody else is heard over the person. Only there it pays to wait
    /// for a half cleaned take: on practice takes with others in them the second
    /// one then wrote 0.6 fewer wrong words of 100, and the whole gain of asking
    /// for it every time was 0.85.
    static func isDrownedOut(_ lock: [Float]) -> Bool { Voice(lock).loudest <= louder }

    /// Whether what the sound cleaner has found in a take is the person's voice.
    static func isPerson(_ likeness: Float) -> Bool { likeness >= person }

    /// Whether one of `stretches` without a word sounds like the person who said
    /// `words`, in the measure for a hole.
    static func isPerson(in stretches: [ClosedRange<Double>], beside words: [ASRResult.Word], _ lock: [Float]) -> Bool {
        let voice = Voice(lock), usual = voice.likeness(in: words.map(Word.init))
        return stretches.contains { stretch in
            // What is said right before and after it doesn't count.
            let inner = Word(.init(text: "", start: stretch.lowerBound + 0.2, end: stretch.upperBound - 0.2))
            return voice.likeness(in: [inner]) >= sameVoice * usual
        }
    }

    /// Whether the Lock's numbers say that the take was spoken in a quiet place,
    /// where the text of today is asked first.
    public static func isQuiet(_ lock: [Float]) -> Bool { Voice(lock).spread > quiet }

    /// A late helper gives no evidence about the words. Every timed word
    /// needs two voiced Lock steps of its own and no owner signal anywhere.
    static func onlyStrangers(in words: [ASRResult.Word], lock: [Float]) -> Bool {
        guard !words.isEmpty, !lock.isEmpty, lock.count.isMultiple(of: 4) else { return false }
        let rows = lock.count / 4
        guard (0..<rows).allSatisfy({ (Double(lock[4 * $0]) + Double(lock[4 * $0 + 1])) / 2 < owner })
        else { return false }
        return words.allSatisfy { word in
            guard word.start >= 0, word.end > word.start, word.end <= Double(rows) * step else { return false }
            let begin = Int(floor(word.start / step + 1e-9))
            let end = min(rows, Int(ceil(word.end / step - 1e-9)))
            return begin < end && (begin..<end).count(where: { lock[4 * $0 + 3] > 0 }) >= 2
        }
    }

    /// The second one's words from all pieces, made ready for `write`.
    ///
    /// The rule was measured on people whose dictionary was empty. Two things
    /// that belong to the person are put right first, and where neither is in
    /// the take these are the words as they came:
    ///
    /// - A piece ends in a full stop, since the pause behind it is all the second
    ///   one knows. The first one has heard both sides: where it writes on, so
    ///   does this, with its mark and its small letter.
    /// - `keeping`: the first one's words that must stand, taught ones for the
    ///   most part. The second one doesn't know them and writes what it hears in
    ///   their place, so there the first one's stand. Where it has nothing at
    ///   all, the rule for holes decides.
    public static func prepared(
        _ pieces: [[ASRResult.Word]], by first: [ASRResult.Word], keeping: Set<Int>
    ) -> [ASRResult.Word] {
        var leading: [Word] = []
        var ends: [Int] = []
        for piece in pieces {
            let words = piece.map(Word.init).filter { !$0.letters.isEmpty }
            if !words.isEmpty, !leading.isEmpty { ends.append(leading.count - 1) }
            leading += words
        }
        guard !ends.isEmpty || !keeping.isEmpty else { return leading.map(\.written) }
        let kept = first.enumerated().filter { !letters(of: $1.text).isEmpty }
        let guarding = kept.map { Word($0.element) }
        let stands = kept.map { keeping.contains($0.offset) }
        let pairs = pairs(leading, guarding)
        let partner = Dictionary(uniqueKeysWithValues: pairs.map { ($0.leading, $0.guarding) })
        for end in ends {
            guard let before = partner[end], let after = partner[end + 1], after == before + 1,
                  leading[end + 1].letters == guarding[after].letters,
                  !endsSentence(guarding[before].written.text),
                  endsSentence(leading[end].written.text) else { continue }
            leading[end] = leading[end].with(text: withoutMarks(leading[end].written.text)
                + String(guarding[before].written.text.reversed().prefix { !isLetter($0) }.reversed()))
            if guarding[after].written.text.first(where: isLetter)?.isLowercase == true {
                leading[end + 1] = leading[end + 1].with(text: withSmallLetter(leading[end + 1].written.text))
            }
        }
        return keep(stands, of: guarding, in: leading, pairs).map(\.written)
    }

    /// `guarding` words that `stands` say must stay take the place of what the
    /// leading ones have there.
    private static func keep(
        _ stands: [Bool], of guarding: [Word], in leading: [Word], _ pairs: [(leading: Int, guarding: Int)]
    ) -> [Word] {
        var places: [(old: Range<Int>, new: Range<Int>)] = []
        var index = 0
        while index < guarding.count {
            guard stands[index] else { index += 1; continue }
            let begin = index
            while index < guarding.count, stands[index] { index += 1 }
            let from = pairs.last { $0.guarding < begin }.map { $0.leading + 1 } ?? 0
            let to = pairs.first { $0.guarding >= index }?.leading ?? leading.count
            let mine = Set(pairs.filter { (begin..<index).contains($0.guarding) }.map(\.leading))
            let there = (from..<max(from, to)).filter { place in
                mine.contains(place) || guarding[begin..<index].contains { sharesAPlace(leading[place], $0) }
            }
            guard let low = there.first, let high = there.last,
                  leading[low...high].map(\.letters) != guarding[begin..<index].map(\.letters) else { continue }
            places.append((low..<high + 1, begin..<index))
        }
        var words = leading
        for place in places.reversed() { words.replaceSubrange(place.old, with: guarding[place.new]) }
        return words
    }

    /// What is written.
    ///
    /// - Parameters:
    ///   - second: the words of the second recognizer, taught the voice.
    ///   - first: the words of the first one with Voice Lock, with certainties.
    ///   - lock: the Lock's four numbers for every 80 ms: likeness to the person
    ///     near and wide, loudness as a power of ten, voice or not.
    ///   - today: the text as it is written without this rule.
    ///   - todaysWords: its words.
    public static func write(
        second: [ASRResult.Word],
        first: [ASRResult.Word],
        lock: [Float],
        today: String,
        todaysWords: [ASRResult.Word]
    ) -> Outcome {
        guard lock.count >= 4 else { return .init(text: today, words: todaysWords, reason: .unlocked) }
        let guarding = first.map(Word.init).filter { !$0.letters.isEmpty }
        var leading = second.map(Word.init).filter { !$0.letters.isEmpty }
        guard !guarding.isEmpty else { return .init(text: "", words: [], reason: .silence) }
        if isLatin(leading), !isLatin(guarding) { leading = [] }
        let voice = Voice(lock)
        guard !leading.isEmpty else {
            return voice.likeness(in: guarding) >= owner
                ? outcome(guarding, .filled) : .init(text: "", words: [], reason: .stranger)
        }
        if voice.spread > quiet, !today.allSatisfy(\.isWhitespace), difference(leading, today) <= half {
            return .init(text: today, words: todaysWords, reason: .quiet)
        }
        return repaired(leading, by: guarding, voice)
    }

    /// `words` with the long numbers of the guarding ones (`WholeNumbers`); nothing where
    /// nothing is exchanged. Only an added number is looked at for the voice, so `usual`
    /// has to come from the words as they were heard.
    private static func withWholeNumbers(_ words: [Word], of guarding: [Word], _ voice: Voice, usual: Double) -> [Word]? {
        var partners = [Int?](repeating: nil, count: words.count)
        for pair in pairs(words, guarding) { partners[pair.leading] = pair.guarding }
        let places = WholeNumbers.places(in: words.map(\.plain), partners: partners, of: guarding.map(\.plain)) { number in
            voice.likeness(in: number.map { guarding[$0] }) >= sameVoice * usual
        }.filter { !$0.isSame }
        guard !places.isEmpty else { return nil }
        var whole = words
        for place in places {
            let number = place.number.map { guarding[$0] }, old = Array(words[place.words])
            let (texts, isInPlace) = WholeNumbers.texts(of: number.map(\.written.text), inPlaceOf: old.map(\.written.text))
            var timed = isInPlace ? old : number
            // A code may replace its last fragment after an intervening
            // word. In that case the whole code started before its slot.
            let index = place.words.lowerBound
            if !isInPlace, timed.count == 1, old.count == 1, index > 0,
               timed[0].start < words[index - 1].start, old[0].start >= words[index - 1].start {
                timed[0] = timed[0].with(start: old[0].start, end: old[0].end)
            }
            whole.replaceSubrange(place.words, with: zip(timed, texts).map { $0.with(text: $1) })
        }
        return whole
    }

    /// How much like the person the words are that both have, or without one of them the
    /// reading that is more like them.
    private static func usual(
        _ leading: [Word], _ guarding: [Word], _ pairs: [(leading: Int, guarding: Int)], _ voice: Voice
    ) -> Double {
        pairs.isEmpty
            ? max(voice.likeness(in: leading), voice.likeness(in: guarding))
            : voice.likeness(in: pairs.map { leading[$0.leading] })
    }

    /// The leading words, with the guarding ones where they left a hole.
    private static func repaired(_ leading: [Word], by guarding: [Word], _ voice: Voice) -> Outcome {
        let pairs = pairs(leading, guarding)
        let partner = Dictionary(uniqueKeysWithValues: pairs.map { ($0.guarding, $0.leading) })
        let usual = usual(leading, guarding, pairs, voice)
        let long = WholeNumbers.long(in: guarding.map(\.plain), confirmedBy: leading.map(\.plain))
        // A filled word tied with its following neighbour goes just before it.
        var placed = leading.map { (time: $0.start, rank: 0, word: $0) }
        var isRepaired = false
        var index = 0
        while index < guarding.count {
            guard partner[index] == nil else { index += 1; continue }
            let begin = index
            while index < guarding.count, partner[index] == nil { index += 1 }
            let places = (begin..<index).filter { place in !leading.contains { sharesAPlace(guarding[place], $0) } }
            let missing = places.map { guarding[$0] }
            guard !missing.isEmpty, voice.likeness(in: missing) >= sameVoice * usual,
                  missing.reduce(0, { $0 + $1.certainty }) / Double(missing.count) >= sure else { continue }
            // It is looked at as it was heard. A long number in it has a rule of its own.
            let hole = places.filter { !long.contains($0) }.map { guarding[$0] }
            guard !hole.isEmpty else { continue }
            isRepaired = true
            // Between its neighbours that both have, whatever the times say.
            let after = pairs.filter { $0.guarding < begin }.map { leading[$0.leading].end }.max() ?? -1
            let before = pairs.filter { $0.guarding >= index }.map { leading[$0.leading].start }.min() ?? 1e9
            placed += hole.enumerated().map { offset, word in
                let time = min(max(word.start, after), before)
                let rank = time == before && after < before ? offset - hole.count : offset + 1
                return (time: time, rank: rank, word: word)
            }
        }
        let order = placed.enumerated().sorted {
            ($0.element.time, $0.element.rank, $0.offset) < ($1.element.time, $1.element.rank, $1.offset)
        }
        // Preserve real overlaps. Only move a filled word to its sort time
        // if publishing its original start would reverse the clock.
        var words = order.map(\.element.word)
        for index in words.indices where order[index].element.rank != 0 {
            let word = words[index]
            let earlier = index > 0 && words[index - 1].start > word.start
            let later = index + 1 < words.count && word.start > order[index + 1].element.time
            guard earlier || later else { continue }
            let start = order[index].element.time
            words[index] = word.with(start: start, end: start + max(0, word.end - word.start))
        }
        let whole = withWholeNumbers(words, of: guarding, voice, usual: usual)
        let written = whole ?? words
        let leftOut = WholeNumbers.leftOut(of: written.map(\.plain), from: guarding.map(\.plain)) { number in
            voice.likeness(in: number.map { guarding[$0] }) >= sameVoice * usual
        }
        return .init(
            text: written.map(\.written.text).joined(separator: " "), words: written.map(\.written),
            reason: isRepaired || whole != nil ? .repaired : .led, numbersLeftOut: leftOut
        )
    }

    /// Whether more than a little of `word` was said while `other` was.
    private static func sharesAPlace(_ word: Word, _ other: Word) -> Bool {
        min(word.end, other.end) - max(word.start, other.start) > touch * (word.end - word.start)
    }

    private static func outcome(_ words: [Word], _ reason: Reason) -> Outcome {
        .init(text: words.map(\.written.text).joined(separator: " "), words: words.map(\.written), reason: reason)
    }

    // MARK: Words

    private struct Word {
        let written: ASRResult.Word
        let letters: [Unicode.Scalar]
        var start: Double { written.start }
        var end: Double { written.end }
        var certainty: Double { written.confidence ?? 1 }

        init(_ word: ASRResult.Word) {
            written = word
            letters = LeadingEar.letters(of: word.text)
        }

        var plain: WholeNumbers.Word {
            .init(letters: letters, time: start..<max(start, end), isAmount: WholeNumbers.isAmount(written.text))
        }

        func with(text: String) -> Word {
            Word(.init(text: text, start: written.start, end: written.end, confidence: written.confidence))
        }

        func with(start: Double, end: Double) -> Word {
            Word(.init(text: written.text, start: start, end: end, confidence: written.confidence))
        }
    }

    private static func isLetter(_ character: Character) -> Bool { character.unicodeScalars.contains(where: isLetter) }

    static func endsSentence(_ word: String) -> Bool {
        word.reversed().prefix { !isLetter($0) }.contains { CleanVerbatim.sentenceEnding.contains($0) }
    }

    /// The word without what stands behind its last letter.
    private static func withoutMarks(_ word: String) -> String {
        String(word.reversed().drop { !isLetter($0) }.reversed())
    }

    static func withSmallLetter(_ word: String) -> String {
        guard let place = word.firstIndex(where: isLetter) else { return word }
        return word[..<place] + word[place].lowercased() + word[word.index(after: place)...]
    }

    /// Small letters and digits without marks, "ё" as "е"; a hyphen stays
    /// between two of them.
    static func letters(of word: String) -> [Unicode.Scalar] {
        let all = Array(word.precomposedStringWithCanonicalMapping.lowercased()
            .replacing("\u{0451}", with: "\u{0435}").unicodeScalars)
        return all.indices.filter { place in
            isLetter(all[place]) || all[place] == "-"
                && place > 0 && isLetter(all[place - 1]) && place + 1 < all.count && isLetter(all[place + 1])
        }.map { all[$0] }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    /// More than half of the words have a letter from a to z.
    private static func isLatin(_ words: [Word]) -> Bool {
        words.count(where: { $0.letters.contains(where: { ("a"..."z").contains($0) }) }) * 2 > words.count
    }

    /// The share of words in which a text differs from the leading ones.
    private static func difference(_ words: [Word], _ text: String) -> Double {
        let other = text.split(whereSeparator: \.isWhitespace).map { letters(of: String($0)) }.filter { !$0.isEmpty }
        return Double(distance(words.map(\.letters), other)) / Double(max(words.count, other.count, 1))
    }

    /// The fewest replacements, insertions and deletions between the two.
    static func distance<Element: Equatable>(_ one: [Element], _ other: [Element]) -> Int {
        var row = Array(0...other.count)
        for (i, element) in one.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, candidate) in other.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (element == candidate ? 0 : 1))
                diagonal = above
            }
        }
        return row[other.count]
    }

    /// Which words of the two stand for the same place, in order and one to one.
    /// The letters count; the time breaks ties.
    private static func pairs(_ leading: [Word], _ guarding: [Word]) -> [(leading: Int, guarding: Int)] {
        let values = leading.map { word in guarding.map { value(word, $0) } }
        var best = Array(repeating: Array(repeating: 0.0, count: guarding.count + 1), count: leading.count + 1)
        for i in leading.indices {
            for j in guarding.indices {
                best[i + 1][j + 1] = max(best[i][j + 1], best[i + 1][j], best[i][j] + values[i][j])
            }
        }
        var pairs: [(leading: Int, guarding: Int)] = []
        var (i, j) = (leading.count, guarding.count)
        while i > 0, j > 0 {
            let value = values[i - 1][j - 1]
            if value > 0, best[i][j] == best[i - 1][j - 1] + value {
                pairs.append((i - 1, j - 1))
                (i, j) = (i - 1, j - 1)
            } else if best[i][j] == best[i - 1][j] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }

    /// What it is worth to take two words for the same; below nothing: never.
    private static func value(_ one: Word, _ other: Word) -> Double {
        let apart = max(0, max(one.start, other.start) - min(one.end, other.end))
        // Before the letters are compared: a take of a minute has fifty thousand pairs.
        guard apart < 1.2 else { return -1 }
        let alike = one.letters == other.letters
            ? 1 : 1 - Double(distance(one.letters, other.letters)) / Double(max(one.letters.count, other.letters.count))
        guard alike >= 0.5 || apart < 0.12 else { return -1 }
        return alike + 0.3 - 0.3 * apart
    }

    // MARK: The voice

    /// The Lock's numbers, one row for every 80 ms.
    private struct Voice {
        private let near, wide, level: [Double]
        private let isVoiced: [Bool]

        init(_ lock: [Float]) {
            let rows = lock.count / 4
            func column(_ number: Int) -> [Double] { (0..<rows).map { Double(lock[4 * $0 + number]) } }
            (near, wide, level) = (column(0), column(1), column(2))
            isVoiced = column(3).map { $0 > 0 }
        }

        /// How much the voice in these words is the person's: the middle of the
        /// near and the wide likeness over their voiced moments.
        func likeness(in words: [Word]) -> Double {
            var moments = Set<Int>()
            for word in words {
                let begin = max(0, Int((word.start - edge) / step))
                let end = min(near.count, Int((word.end + edge) / step) + 1)
                if begin < end { moments.formUnion(begin..<end) }
            }
            let all = moments.sorted()
            let voiced = all.filter { isVoiced[$0] }
            let heard = voiced.isEmpty ? all : voiced
            guard !heard.isEmpty else { return 0 }
            func average(_ numbers: [Double]) -> Double { heard.reduce(0) { $0 + numbers[$1] } / Double(heard.count) }
            return (average(near) + average(wide)) / 2
        }

        /// Decibels between the loud moments (95 of 100) and the soft ones (10).
        var spread: Double {
            let sorted = level.sorted()
            return 20 * (Self.percentile(0.95, of: sorted) - Self.percentile(0.10, of: sorted))
        }

        /// How much the loudest fifth of the voiced moments is the person's voice.
        var loudest: Double {
            let voiced = level.indices.filter { isVoiced[$0] }
            guard !voiced.isEmpty else { return 1 }
            let loud = Self.percentile(0.8, of: voiced.map { level[$0] }.sorted())
            let heard = voiced.filter { level[$0] >= loud }
            return heard.reduce(0) { $0 + wide[$1] } / Double(heard.count)
        }

        private static func percentile(_ share: Double, of sorted: [Double]) -> Double {
            guard let last = sorted.indices.last else { return 0 }
            let place = Double(last) * share
            let below = Int(place)
            return sorted[below] + (sorted[min(below + 1, last)] - sorted[below]) * (place - Double(below))
        }
    }
}
