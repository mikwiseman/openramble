import Foundation

/// The second recognizer writes an English take, and the first one guards it.
///
/// It writes the way a person writes for a reader: with full stops and commas,
/// and without "um" and words said twice. On 102 spoken notes that is 15 marks
/// for 100 words, and 2 from the first recognizer. It knows no voices, though:
/// where a stranger speaks as well it writes him down too. The first one, heard
/// with Voice Lock, doesn't, so a run of words that only the second one has is a
/// stranger's and is cut out. Without the Lock nobody can say whose it is.
///
/// It gives a text and no times. The first one's words give those: the two are
/// laid beside each other word by word, and from the first one come
///
/// - the times of the words, for History and for paragraphs,
/// - the words that must stand (`keeping`): names the person taught,
/// - and a whole piece where the second one left out what was said, wrote what
///   nobody said, or nothing at all.
///
/// A long take is read in pieces of at most 30 seconds. A piece ends where the
/// second one ends a sentence, so that no sentence is cut in two: what it wrote
/// behind that place is thrown away and read again with the next piece.
///
/// **The numbers were chosen on practice takes.** Another number is another rule.
public struct LeadingEnglish: Sendable {
    /// The longest stretch the second one is given at once, in seconds.
    static let longest = 30.0
    /// A piece that ends with a sentence is at least this long.
    static let shortest = 4.0
    /// More silence than this before and behind the words of a piece it isn't given.
    static let kept = 5.0
    /// This many of the first one's words in a row without a match are a hole.
    /// Numbers count as one gap whatever they are written like.
    static let hole = 6
    /// And in a short piece more than this share of its words.
    static let missing = 1.0 / 3
    /// So many spoken words may stand in one of its own ("12,500").
    private static let spoken = 4
    /// This many words in a row that the first one didn't hear were not said, or
    /// not by the person: the piece is the first one's.
    static let invented = 6
    /// With Voice Lock fewer are enough, and only they go.
    static let foreign = 4
    /// Where more than this share of its words has no partner, the two heard
    /// different things.
    static let strange = 2.0 / 3
    /// From this likeness on two spellings are the same word.
    private static let alike = 0.6

    private let first: [ASRResult.Word]
    private let letters: [[Unicode.Scalar]]
    private let length: TimeInterval
    /// The first of the first one's words that nobody has written yet.
    private var next = 0
    /// Where the piece that is being read ends, in words of the first one.
    private var end: Int?
    private var written: [Token] = []
    /// How many pieces the second one has written, and how many the first one.
    private var pieces = (second: 0, first: 0)
    /// Where a piece ended and no sentence did: the first token behind it, and the
    /// first one's word there.
    private var cuts: [(token: Int, word: Int)] = []
    /// The first one's words before this one were spoken before the last cut, and
    /// the second one didn't write them.
    private var owed = 0
    /// Whether the piece that is being read begins behind the last cut, whatever
    /// is still owed.
    private var isRead = false

    /// - Parameters:
    ///   - first: the first one's words, in order, with times of the take.
    ///   - length: how long the take is, in seconds.
    public init(first: [ASRResult.Word], length: TimeInterval) {
        self.first = first
        self.length = length
        letters = first.map { LeadingEar.letters(of: $0.text) }
    }

    // MARK: Reading

    /// Where a text of the second one ends in the take.
    public enum Border: Sendable {
        /// Behind a sentence.
        case sentence
        /// Anywhere: only what was heard later goes on from there.
        case cut
        /// Anywhere, and what it has behind its last sentence is read again.
        case open
    }

    /// The words up to a moment of the take as the next piece, where the second one
    /// has read them already. Nothing where the first one has no words there.
    mutating func piece(until time: TimeInterval) -> Range<Int>? {
        let end = first[next...].firstIndex { ($0.start + $0.end) / 2 >= time } ?? first.count
        guard end > next else { return nil }
        // A cut can split the very last word. There will be no later
        // piece to pay it back. Leave this range for a complete reading.
        if end == first.count, first[end - 1].end > time { return nil }
        (self.end, isRead) = (end, true)
        return next..<end
    }

    /// Whether nothing of the take was given to it yet.
    var isUntouched: Bool { next == 0 && written.isEmpty }

    /// How much is left to read, in seconds.
    var rest: TimeInterval { next < first.count ? max(0, over - start) : 0 }

    /// What the second one has to read next, in seconds, or nothing when all of
    /// the take is written.
    public mutating func piece() -> (time: Range<TimeInterval>, words: Range<Int>)? {
        isRead = false
        guard next < first.count else { return nil }
        let start = start, over = over
        guard over - start > Self.longest else {
            end = first.count
            return (start..<max(start, over), next..<first.count)
        }
        // The widest gap of the second half, as in `LeadingEar.pieces`.
        let limit = start + Self.longest
        var place = (word: next, gap: -1.0)
        for index in next..<first.count - 1 {
            let middle = (first[index].end + first[index + 1].start) / 2
            guard middle <= limit else { break }
            let gap = first[index + 1].start - first[index].end
            if middle > start + Self.longest / 2, gap > place.gap { place = (index, gap) }
        }
        // Nobody pauses, or the rest is one long silence: at the limit.
        if place.gap < 0 {
            place.word = max(next, (first[next...].firstIndex { $0.end > limit } ?? first.count) - 1)
        }
        let last = place.word
        end = last + 1
        guard last + 1 < first.count else { return (start..<min(limit, over), next..<first.count) }
        let border = min(limit, first[last].end + Self.kept, max(start, (first[last].end + first[last + 1].start) / 2))
        return (start..<border, next..<last + 1)
    }

    /// What the second one heard there; nothing when it failed.
    ///
    /// - Parameters:
    ///   - isLocked: whether Voice Lock has kept other voices out of the first
    ///     one's words.
    ///   - isTaught: whether the second one listened for the person alone. Then
    ///     its text stands as it is where that is near enough (`TaughtEnglish`).
    ///   - isAimed: whether three microphones were aimed at the person. Then near enough
    ///     is any text that isn't much shorter.
    ///   - ending: where its text ends.
    public mutating func take(
        _ text: String?, isLocked: Bool = false, isTaught: Bool = false, isAimed: Bool = false,
        ending: Border = .open, lock: [Float] = []
    ) {
        guard let end, end > next else { return }
        defer { self.end = nil }
        var tokens = Self.tokens(of: text ?? "")
        let heard = first[next..<end].map(\.text)
        let stands = isTaught && (TaughtEnglish.isNear(text ?? "", to: heard)
            || isAimed && TaughtEnglish.saysEnough(text ?? "", beside: heard))
        pair(&tokens, with: next..<end)
        leaveNumbers(&tokens, with: next..<end)
        // Who said a word is asked of the text as it came: a number put in would make
        // a stranger's words beside it too few to be noticed.
        if isLocked, !stands { cut(&tokens, with: next..<end) }
        if !tokens.isEmpty { keepNumbers(&tokens, with: next..<end, lock: lock) }
        let isInOrder = Self.isInOrder(tokens)
        if !isInOrder { tokens = [] }
        if isRead { pay(&tokens) }
        let isLast = end == first.count
        var border = end
        let isSentence = !isLast && ending == .open ? sentence(in: tokens, before: end) : nil
        if let isSentence {
            tokens.removeSubrange(isSentence.token...)
            border = isSentence.word
        } else if !isLast, ending != .sentence, let last = tokens.lastIndex(where: { $0.partner != nil }),
                  let partner = tokens[last].partner {
            let lost = end - 1 - partner
            if lost == 0 ? tokens.count - last <= 3 : lost < Self.hole {
                // Half a word where the sound was cut, or the last words before it,
                // which it leaves out: the next piece has all of them.
                tokens.removeSubrange((last + 1)...)
                border = partner + 1
                owed = end
            }
        }
        if let echo = tokens.first, echo.partner == nil, let before = written.last, before.letters == echo.letters {
            tokens.removeFirst()
        }
        defer { if !isLast, isSentence == nil, ending != .sentence { cuts.append((token: written.count, word: border)) } }
        guard isInOrder, stands || agrees(tokens, with: next..<border) else {
            written += (next..<end).filter { !letters[$0].isEmpty }.map { Token(first[$0], at: $0) }
            pieces.first += 1
            next = end
            return
        }
        // The writer got the phone before the cut. The first reader located
        // it after the cut, so the repair inserted an extra copy. Preserve
        // the punctuation of the first and the timing of the second.
        if cuts.last?.token == written.count, let before = written.last, before.partner == nil,
           let echo = tokens.first, echo.isPutIn, let partner = echo.partner,
           before.text.hasPrefix("+"), echo.text.hasPrefix("+"), before.letters == echo.letters,
           Self.digits(before.letters).count >= WholeNumbers.code {
            written[written.count - 1].partner = partner
            tokens.removeFirst()
        }
        pieces.second += 1
        written += tokens
        next = border
    }

    /// Words before a cut that nobody will hear again stand as the first one wrote them.
    private func pay(_ tokens: inout [Token]) {
        let written = Set(tokens.compactMap(\.partner))
        for place in next..<max(next, owed) where !written.contains(place) && !letters[place].isEmpty {
            let before = tokens.lastIndex { $0.partner.map { $0 < place } ?? false }
            tokens.insert(Token(first[place], at: place), at: before.map { $0 + 1 } ?? 0)
        }
    }

    /// Where the next piece begins: between the last word written and the next one.
    private var start: TimeInterval {
        let before = next > 0 ? first[next - 1].end : 0
        guard next < first.count else { return before }
        return max(before, next > 0 ? (before + first[next].start) / 2 : 0, first[next].start - Self.kept)
    }

    /// Where the last one ends.
    private var over: TimeInterval { min(length, (first.last?.end ?? 0) + Self.kept) }

    /// The take as the second one wrote it, with a paragraph mark behind a
    /// sentence and a long pause. Nothing where the first one wrote all of it.
    ///
    /// - Parameter keeping: which of the first one's words must stand.
    public func outcome(keeping: Set<Int> = []) -> LeadingEar.Outcome? {
        guard next >= first.count, pieces.second > 0, !written.isEmpty, Self.isInOrder(written) else { return nil }
        var written = written
        for cut in cuts { join(cut, in: &written) }
        keep(keeping, in: &written)
        time(&written, with: first.indices)
        let breaks = Self.paragraphs(in: written, of: first)
        var text = ""
        var words: [ASRResult.Word] = []
        for (index, token) in written.enumerated() {
            if index > 0 { text.append(breaks.contains(index) ? ParagraphBreaks.marker : " ") }
            text += token.text
            // The text is cut at white space again when it is played back.
            for part in token.text.split(separator: " ") {
                words.append(.init(text: String(part), start: token.start, end: token.end, confidence: token.certainty))
            }
        }
        return .init(text: text, words: words, reason: pieces.first == 0 ? .led : .repaired)
    }

    // MARK: Words

    private struct Token: Sendable {
        var text: String
        var letters: [Unicode.Scalar]
        /// The word of the first one that stands in the same place.
        var partner: Int?
        var start = 0.0
        var end = 0.0
        var certainty: Double?
        /// Whether it is a long number of the first one, put in where the second one had another.
        var isPutIn = false

        init(_ text: String) {
            self.text = text
            letters = LeadingEar.letters(of: text)
        }

        init(_ word: ASRResult.Word, at place: Int) {
            self.init(word.text)
            (partner, start, end, certainty) = (place, word.start, word.end, word.confidence)
        }

        var isNumber: Bool { letters.allSatisfy { ("0"..."9").contains($0) } }

        var endsSentence: Bool {
            text.reversed().prefix { !$0.isLetter && !$0.isNumber }.contains { CleanVerbatim.sentenceEnding.contains($0) }
        }
    }

    private static func tokens(of text: String) -> [Token] {
        // A dash or a lone mark belongs to the word before it.
        let tokens = text.split(whereSeparator: \.isWhitespace).map { Token(String($0)) }.reduce(into: [Token]()) { all, token in
            if token.letters.isEmpty, !all.isEmpty { all[all.count - 1].text += " " + token.text } else { all.append(token) }
        }
        return tokens.filter { !$0.letters.isEmpty }
    }

    /// Finds the first one's word for each token, in order and one to one. Of a
    /// word said twice the last one counts: the clean text keeps one of them.
    private func pair(_ tokens: inout [Token], with words: Range<Int>) {
        let columns = words.count
        var value = [Double](repeating: 0, count: tokens.count * columns)
        for (row, token) in tokens.enumerated() {
            for column in 0..<columns {
                value[row * columns + column] = Self.likeness(token.letters, letters[words.lowerBound + column])
            }
        }
        var best = [Double](repeating: 0, count: (tokens.count + 1) * (columns + 1))
        let width = columns + 1
        for row in 0..<tokens.count {
            for column in 0..<columns {
                best[(row + 1) * width + column + 1] = max(
                    best[row * width + column + 1], best[(row + 1) * width + column],
                    best[row * width + column] + value[row * columns + column]
                )
            }
        }
        var (row, column) = (tokens.count, columns)
        while row > 0, column > 0 {
            let here = best[row * width + column], own = value[(row - 1) * columns + column - 1]
            if own > 0, here == best[(row - 1) * width + column - 1] + own {
                tokens[row - 1].partner = words.lowerBound + column - 1
                (row, column) = (row - 1, column - 1)
            } else if here == best[(row - 1) * width + column] {
                row -= 1
            } else {
                column -= 1
            }
        }
    }

    /// A word that is only like one of the first one's doesn't go over a long number that
    /// both have: "3131 not 7891" beside "note 3131 7891". There it has no partner.
    private func leaveNumbers(_ tokens: inout [Token], with words: Range<Int>) {
        for word in words where letters[word].count >= WholeNumbers.code && Self.digits(letters[word]).count == letters[word].count {
            let number = letters[word]
            // Where the second one has written the same digits, in figures or one by one.
            let places = tokens.indices.compactMap { from -> (place: Range<Int>, over: [Int])? in
                guard from == 0 || tokens[from - 1].partner != nil || Self.digits(tokens[from - 1].letters).isEmpty else { return nil }
                var written: [Unicode.Scalar] = [], to = from
                while to < tokens.count, written.count < number.count, !Self.digits(tokens[to].letters).isEmpty {
                    written += Self.digits(tokens[to].letters)
                    to += 1
                }
                guard written == number, to == tokens.count || Self.digits(tokens[to].letters).isEmpty else { return nil }
                let over = tokens.indices.filter { place in
                    tokens[place].partner.map { place < from && $0 > word || place >= to && $0 < word } ?? false
                }
                return (from..<to, over)
            }
            guard let nearest = places.min(by: { $0.over.count < $1.over.count }),
                  nearest.over.allSatisfy({ tokens[$0].letters != letters[tokens[$0].partner!] }) else { continue }
            for place in nearest.over { tokens[place].partner = nil }
        }
    }

    /// 1 for the same letters, less for other spellings, nothing for another word.
    private static func likeness(_ one: [Unicode.Scalar], _ other: [Unicode.Scalar]) -> Double {
        if one == other { return one.isEmpty ? 0 : 1 }
        let longer = max(one.count, other.count)
        guard Double(min(one.count, other.count)) >= alike * Double(longer) else { return 0 }
        var row = Array(0...other.count)
        for (i, letter) in one.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, candidate) in other.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (letter == candidate ? 0 : 1))
                diagonal = above
            }
        }
        let likeness = 1 - Double(row[other.count]) / Double(longer)
        // Less than two exact halves, so that a word is never given for a like one.
        return likeness >= alike ? likeness / 2 : 0
    }

    /// The last place where the second one ends a sentence and both have the
    /// words around it: a piece ends there. Behind it lies what may be cut off.
    private func sentence(in tokens: [Token], before end: Int) -> (token: Int, word: Int)? {
        for index in tokens.indices.dropFirst().reversed() where tokens[index - 1].endsSentence {
            guard let after = tokens[index].partner, let before = tokens[index - 1].partner,
                  letters[after] == tokens[index].letters, letters[before] == tokens[index - 1].letters,
                  after < end, first[after].start - start > Self.shortest else { continue }
            // What the clean text left out behind the sentence ("um", a false start)
            // is read with the next piece.
            return (index, before + 1)
        }
        return nil
    }

    /// A text of the second one in two, behind its last sentence, with the moment
    /// between them. `first` are the first one's words of the same sound.
    static func parted(
        _ text: String, of first: [ASRResult.Word]
    ) -> (sentences: String, rest: String, at: TimeInterval)? {
        let take = LeadingEnglish(first: first, length: first.last?.end ?? 0)
        var tokens = tokens(of: text)
        take.pair(&tokens, with: first.indices)
        guard let border = take.sentence(in: tokens, before: first.count) else { return nil }
        func joined(_ tokens: ArraySlice<Token>) -> String { tokens.map(\.text).joined(separator: " ") }
        return (
            joined(tokens[..<border.token]), joined(tokens[border.token...]),
            (first[border.word - 1].end + first[border.word].start) / 2
        )
    }

    // MARK: Guards

    /// What stands between two pairs, before the first and behind the last.
    private func gaps(between tokens: [Token], and words: Range<Int>) -> [(tokens: Range<Int>, words: Range<Int>)] {
        var before = (token: -1, word: words.lowerBound - 1)
        let ends = tokens.indices.compactMap { index in tokens[index].partner.map { (token: index, word: $0) } }
        return (ends + [(token: tokens.count, word: words.upperBound)]).map { here in
            defer { before = here }
            return (before.token + 1..<here.token, before.word + 1..<max(before.word + 1, here.word))
        }
    }

    /// Takes out what a stranger said: a run of words for which the first one has
    /// none. A sentence that ends in it still ends.
    private func cut(_ tokens: inout [Token], with words: Range<Int>) {
        let ownNumbers = Self.ownNumbers(in: words, letters: letters)
        for run in gaps(between: tokens, and: words).reversed() {
            let count = spokenCount(of: tokens[run.tokens], ownNumbers: ownNumbers)
            guard count >= Self.foreign, count > 2 * run.words.count else { continue }
            // An early “use 294-0044” can straddle the cut. Only excuse a
            // short tail if its last word and whole code open the next piece.
            let next = words.upperBound
            if run.tokens.count < Self.foreign, run.tokens.count >= 2, run.tokens.upperBound == tokens.count,
               next + 1 < letters.count, tokens[tokens.count - 2].letters == letters[next],
               Self.digits(letters[next + 1]).count >= WholeNumbers.code,
               Self.digits(tokens[tokens.count - 1].letters) == Self.digits(letters[next + 1]) { continue }
            // His own number may stand there in words, one for each digit.
            let number = run.words.filter { letters[$0].contains { ("0"..."9").contains($0) } }
            if number.isEmpty {
                remove(run.tokens, from: &tokens)
            } else if let others = others(in: run, of: tokens, besides: number) {
                for place in others.reversed() { remove(place, from: &tokens) }
            } else {
                put(number.map { Token(first[$0], at: $0) }, in: run.tokens, of: &tokens)
            }
        }
    }

    /// Digit sequences (2+ digits) spoken by the owner anywhere in the piece,
    /// whether written in figures ("4831"), spoken digit by digit ("three one three one"),
    /// or written in English number words ("ninety nine").
    private static func ownNumbers(in words: Range<Int>, letters: [[Unicode.Scalar]]) -> [String] {
        var found: [String] = []
        var runDigits: [Unicode.Scalar] = []
        var runNumberWords: [String] = []
        func flushDigits() {
            if runDigits.count >= 2 { found.append(String(String.UnicodeScalarView(runDigits))) }
            runDigits.removeAll(keepingCapacity: true)
        }
        func flushNumberWords() {
            if !runNumberWords.isEmpty {
                let text = runNumberWords.joined(separator: " ")
                let written = EnglishNumbers.write("in " + text).dropFirst(3)
                let digits = written.unicodeScalars.filter { ("0"..."9").contains($0) }
                if digits.count >= 2 { found.append(String(String.UnicodeScalarView(digits))) }
                runNumberWords.removeAll(keepingCapacity: true)
            }
        }
        for index in words {
            let d = Self.digits(letters[index])
            if !d.isEmpty {
                // Never borrow the join of two codes (“8519 9274” is not “99”).
                if d.count >= WholeNumbers.code, index > words.lowerBound,
                   Self.digits(letters[index - 1]).count >= WholeNumbers.code { flushDigits() }
                if d.count >= 2 { found.append(String(String.UnicodeScalarView(d))) }
                runDigits += d
            } else {
                flushDigits()
            }
            let word = String(String.UnicodeScalarView(letters[index]))
            if !word.isEmpty, EnglishNumbers.isNumberWord(word) {
                runNumberWords.append(word)
            } else {
                flushNumberWords()
            }
        }
        flushDigits()
        flushNumberWords()
        return found
    }

    /// Spoken words in a gap: a foreign number of two or more digits ("99", "9999")
    /// beside other words counts as its spoken digits (up to `spoken`), not as a
    /// single token. Any number matching the owner's own digits counts as one.
    private func spokenCount(of slice: ArraySlice<Token>, ownNumbers: [String]) -> Int {
        guard slice.count >= 2 else { return slice.count }
        return slice.reduce(0) { total, token in
            let isDigitToken = !token.letters.isEmpty
                && token.letters.allSatisfy { ("0"..."9").contains($0) || $0 == "-" }
            guard isDigitToken else { return total + 1 }
            let digits = token.letters.filter { ("0"..."9").contains($0) }
            guard digits.count >= 2 else { return total + 1 }
            let text = String(String.UnicodeScalarView(digits))
            let matchesOwn = ownNumbers.contains { $0.contains(text) || text.contains($0) }
            return total + (matchesOwn ? 1 : min(digits.count, Self.spoken))
        }
    }

    private func remove(_ run: Range<Int>, from tokens: inout [Token]) {
        let last = tokens[run.upperBound - 1], before = run.lowerBound - 1
        if before >= 0, !tokens[before].endsSentence, last.endsSentence,
           let mark = last.text.last(where: CleanVerbatim.sentenceEnding.contains) {
            tokens[before].text = String(tokens[before].text.reversed().drop { ",;:-–—".contains($0) }.reversed()) + String(mark)
        }
        tokens.removeSubrange(run)
    }

    /// What a stranger said around his long numbers, which stand there in parts ("four
    /// eight three one", "+1 555 801 0134"). One or two words between two of them are his
    /// ("read back"), and beside one where he said a word there himself. Nil where the
    /// digits can't be his: too few or too many of them.
    private func others(
        in run: (tokens: Range<Int>, words: Range<Int>), of tokens: [Token], besides number: [Int]
    ) -> [Range<Int>]? {
        let his = String(String.UnicodeScalarView(number.flatMap { letters[$0].filter { ("0"..."9").contains($0) } }))
        func digits(_ place: Int) -> Int {
            let digits = Self.digits(tokens[place].letters)
            return digits.count < 2 || his.contains(String(String.UnicodeScalarView(digits))) ? digits.count : 0
        }
        var rows: [Range<Int>] = []
        for place in run.tokens where digits(place) > 0 {
            if let last = rows.last, last.upperBound == place {
                rows[rows.count - 1] = last.lowerBound..<place + 1
            } else {
                rows.append(place..<place + 1)
            }
        }
        rows.removeAll { $0.map(digits).reduce(0, +) < Self.foreign }
        let written = rows.joined().map(digits).reduce(0, +)
        guard let begin = rows.first, let end = rows.last, 2 * written >= his.count, written < his.count + Self.foreign else {
            return nil
        }
        let isHisBefore = run.words.lowerBound < number[0], isHisBehind = number[number.count - 1] + 1 < run.words.upperBound
        var around = [(place: run.tokens.lowerBound..<begin.lowerBound, isHis: isHisBefore)]
        around += zip(rows, rows.dropFirst()).map { ($0.upperBound..<$1.lowerBound, true) }
        around.append((end.upperBound..<run.tokens.upperBound, isHisBehind))
        return around.filter { !$0.place.isEmpty && (!$0.isHis || $0.place.count > 2) }.map(\.place)
    }

    /// Whether the two heard the same: no hole, nothing invented, one language.
    private func agrees(_ tokens: [Token], with words: Range<Int>) -> Bool {
        guard !tokens.isEmpty else { return !words.contains { isSaid($0) } }
        // Numbers are written in digits, so they have no partner.
        let spelled = tokens.filter { !$0.isNumber }
        guard Double(spelled.count { $0.partner == nil }) <= Self.strange * Double(spelled.count) else { return false }
        let said = said(in: words)
        func isLoss(_ count: Int) -> Bool { count >= 3 && Double(count) > Self.missing * Double(said.count) }
        // What is left of it is too short to be the same, however it pairs.
        let length = tokens.reduce(0) { $0 + ($1.isNumber ? Self.spoken : 1) }
        guard !isLoss(said.count - length) else { return false }
        var missing = 0
        for gap in gaps(between: tokens, and: words) {
            let extra = gap.tokens.count, gone = gap.words.count(where: said.contains)
            if extra >= Self.invented, extra > 2 * gap.words.count { return false }
            // Other words in the place of these are another spelling, as with numbers.
            let lost = extra > 0 ? max(0, gone - Self.spoken * extra) : gone
            if lost >= Self.hole { return false }
            missing += lost
        }
        return !isLoss(missing)
    }

    /// The words that count: not a hesitation, and not up to three words that were
    /// said again at once.
    private func said(in words: Range<Int>) -> Set<Int> {
        let all = words.filter(isSaid)
        var said = Set(all)
        for index in all.indices {
            for step in 1...3 where index + 2 * step <= all.count {
                if (0..<step).allSatisfy({ letters[all[index + $0]] == letters[all[index + step + $0]] }) {
                    said.subtract(all[index..<index + step])
                }
            }
        }
        return said
    }

    private func isSaid(_ index: Int) -> Bool {
        !letters[index].isEmpty && !CleanVerbatim.isOnlyHesitation(first[index].text)
    }

    // MARK: Where two pieces meet

    /// Each piece begins with a capital and ends with a full stop, since the cut
    /// is all the second one knows. Neither stands in the middle of a sentence:
    /// where the first one writes on, too, and nobody made a long pause.
    private func join(_ cut: (token: Int, word: Int), in tokens: inout [Token]) {
        guard cut.token > 0, cut.token < tokens.count, cut.word > 0, cut.word < first.count else { return }
        let before = first[cut.word - 1], after = first[cut.word]
        let hasStop = tokens[cut.token - 1].text.hasSuffix(".")
        if hasStop {
            guard after.start - before.end < ParagraphBreaks.minimumPause, !Token(before.text).endsSentence else { return }
            tokens[cut.token - 1].text.removeLast()
        } else if tokens[cut.token - 1].endsSentence {
            return
        }
        let next = tokens[cut.token].text
        guard let place = next.firstIndex(where: \.isLetter), next[place].isUppercase,
              !next[next.index(after: place)...].contains(where: \.isUppercase),
              next[place...].prefix(while: \.isLetter) != "I",
              after.text.first(where: \.isLetter)?.isUppercase != true else { return }
        tokens[cut.token].text.replaceSubrange(place...place, with: next[place].lowercased())
    }

    // MARK: Words that stand

    /// The whisper and mixed readers own their text. Restore only the sign
    /// of a number both heard in the same place, never a missing digit.
    static func keepingDialledSigns(
        in text: String, of words: [ASRResult.Word], length: TimeInterval, untimed: String? = nil
    ) -> String {
        var first = words
        if first.isEmpty, let untimed, untimed.contains("+") {
            // With no times, compare only the words in order. None of these
            // zero-length words becomes a timestamp in the resulting text.
            first = untimed.split(whereSeparator: \.isWhitespace).map { .init(text: String($0), start: 0, end: 0) }
        }
        guard first.contains(where: { $0.text.hasPrefix("+") }),
              first.allSatisfy({ $0.start.isFinite && $0.end.isFinite }) else { return text }
        let writer = LeadingEnglish(first: first, length: words.isEmpty ? 0 : length)
        let fields = text.split(whereSeparator: \.isWhitespace)
        var tokens = fields.map { Token(String($0)) }
        writer.pair(&tokens, with: first.indices)
        writer.leaveNumbers(&tokens, with: first.indices)
        // Price marks, decimal separators, identifiers and a minus before a
        // number make it unsafe to treat either reader's text as a phone.
        func isGroup(_ field: Substring, last: Bool) -> Bool {
            let marks = last ? field.reversed().prefix { ".,!?;:".contains($0) }.count : 0
            let body = field.dropLast(marks)
            if body.allSatisfy(\.isLetter) { return SpokenDigit.values[LeadingEar.letters(of: String(body))] != nil }
            return body.first?.isNumber == true && body.last?.isNumber == true
                && body.allSatisfy { $0.isNumber || $0 == "-" }
        }
        var result = "", next = text.startIndex
        for place in writer.numberPlaces(in: tokens, with: first.indices).reversed() where place.isSame {
            guard let start = place.number.first, first[start].text.hasPrefix("+"),
                  let from = place.words.first, let to = place.words.last,
                  from == 0 || !["+", "-", "−"].contains(String(fields[from - 1])),
                  place.words.allSatisfy({ isGroup(fields[$0], last: $0 == to) }),
                  place.number.allSatisfy({ i in
                      isGroup(first[i].text.dropFirst(i == start ? 1 : 0), last: i == place.number.last)
                  }) else { continue }
            let begin = from > 0 && fields[from - 1].lowercased() == "plus" ? from - 1 : from
            guard !text[fields[begin].startIndex..<fields[to].endIndex].contains(where: \.isNewline) else { continue }
            // Without times require an explicit "plus" from both readers.
            if words.isEmpty, begin == from { continue }
            // The spaces, paragraph breaks and punctuation outside the number stay.
            result += text[next..<fields[begin].startIndex]
            let said = place.number.map { first[$0].text }
            let written = tokens[place.words].map(\.text)
            result += WholeNumbers.texts(of: said, inPlaceOf: written).texts.joined(separator: " ")
            next = fields[to].endIndex
        }
        return result + text[next...]
    }

    private func numberPlaces(in tokens: [Token], with words: Range<Int>, lock: [Float] = []) -> [WholeNumbers.Place] {
        var timed = tokens
        time(&timed, with: words)
        return WholeNumbers.places(
            in: timed.map {
                .init(letters: $0.letters, time: $0.start..<max($0.start, $0.end), isAmount: WholeNumbers.isAmount($0.text))
            },
            partners: tokens.map { $0.partner.map { $0 - words.lowerBound } },
            of: words.map {
                .init(
                    letters: letters[$0], time: first[$0].start..<max(first[$0].start, first[$0].end),
                    isAmount: WholeNumbers.isAmount(first[$0].text)
                )
            },
            isPerson: { number in
                guard lock.count >= 4 else { return true }
                let subset = number.map { first[$0 + words.lowerBound] }
                return !TaughtEnglish.withoutClearStrangers(subset, lock: lock).isEmpty
            }
        )
    }

    /// The first one's long numbers instead of the second one's (`WholeNumbers`). It
    /// writes a code digit by digit and in words ("one one three three"): there the
    /// figures stand, whoever wrote them. A number it wrote as one ("555-0134") stays
    /// as it is.
    private func keepNumbers(_ tokens: inout [Token], with words: Range<Int>, lock: [Float] = []) {
        for place in numberPlaces(in: tokens, with: words, lock: lock) {
            let number = place.number.map { $0 + words.lowerBound }
            var row = place.words
            let own = tokens[row].map(\.letters), other = number.map { letters[$0] }
            // It writes the sign of a dialled number as a word or not at all.
            let isDialled = number.first.map { first[$0].text.contains("+") } ?? false && !tokens[row].contains { $0.text.contains("+") }
            let isSpelled = 2 * own.count { $0.count == 1 || SpokenDigit.values[$0] != nil } > own.count
            // At a cut, two groups for one complete number must share its
            // partner. Otherwise the unpaired tail is trimmed as a partial word.
            let groupedAtCut = place.isSame && row.count > 1 && row.upperBound == tokens.count
                && words.upperBound < first.count && number.count == 1 && number[0] == words.upperBound - 1
            if place.isSame, !isDialled, !groupedAtCut,
               !isSpelled || (own.joined().count, own.count) <= (other.joined().count, other.count) { continue }
            if isDialled, row.lowerBound > 0, tokens[row.lowerBound - 1].letters == Array("plus".unicodeScalars) {
                row = row.lowerBound - 1..<row.upperBound
            }
            let isFigure = tokens[row].contains { $0.text.contains { $0.isASCII && $0.isNumber } }
            guard isFigure, !number.isEmpty, !(place.isSame && isSpelled) else {
                put(number.map { exchanged($0) }, in: row, of: &tokens)
                continue
            }
            // Its letters and signs around the digits stay: "$12.98" is a price.
            let (groups, _) = WholeNumbers.texts(of: number.map { first[$0].text }, inPlaceOf: place.words.map { tokens[$0].text })
            let texts = groupedAtCut ? [groups.joined(separator: " ")] : groups
            tokens.replaceSubrange(row, with: texts.enumerated().map { index, text in
                guard texts.count == number.count else { return Token(text) }
                var token = exchanged(number[index])
                (token.text, token.letters) = (text, LeadingEar.letters(of: text))
                return token
            })
        }
        letGo(&tokens)
        keepYears(&tokens, with: words)
        forgetRepeats(&tokens, with: words)
    }

    private func exchanged(_ place: Int) -> Token {
        var token = Token(first[place], at: place)
        token.isPutIn = true
        return token
    }

    /// Whether the first one's words stand in the order he heard them, each once. All that
    /// lies between two of them is counted on it.
    private static func isInOrder(_ tokens: [Token]) -> Bool {
        let partners = tokens.compactMap(\.partner)
        return zip(partners, partners.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// A word that was laid beside one on the other side of a number, or beside a digit of
    /// it, has no partner any more.
    private func letGo(_ tokens: inout [Token]) {
        guard !Self.isInOrder(tokens) else { return }
        var least = -1
        for index in tokens.indices {
            guard let partner = tokens[index].partner else { continue }
            if tokens[index].isPutIn { least = max(least, partner) } else if partner <= least { tokens[index].partner = nil }
        }
        var most = first.count
        for index in tokens.indices.reversed() {
            guard let partner = tokens[index].partner else { continue }
            if tokens[index].isPutIn { most = min(most, partner) } else if partner >= most { tokens[index].partner = nil }
        }
    }

    /// The same for a number of four digits and more that it wrote in words, and as another
    /// one: "twenty twenty five" where the first one has 2024.
    private func keepYears(_ tokens: inout [Token], with words: Range<Int>) {
        for gap in gaps(between: tokens, and: words).reversed() where gap.words.count == 1 && gap.tokens.count > 1 {
            let number = letters[gap.words.lowerBound], said = tokens[gap.tokens]
            guard number.count > 3, number.allSatisfy({ ("0"..."9").contains($0) }),
                  said.allSatisfy({ EnglishNumbers.isNumberWord(String(String.UnicodeScalarView($0.letters))) }) else { continue }
            let text = said.map { String(String.UnicodeScalarView($0.letters)) }.joined(separator: " ")
            let value = Array(EnglishNumbers.write("in " + text).dropFirst(3).unicodeScalars).filter { $0 != "," }
            guard value.count == number.count, value != number, value.allSatisfy({ ("0"..."9").contains($0) }) else { continue }
            put([Token(first[gap.words.lowerBound], at: gap.words.lowerBound)], in: gap.tokens, of: &tokens)
        }
    }

    /// The digits a word is, "seven" and "294-0044", or none.
    private static func digits(_ word: [Unicode.Scalar]) -> [Unicode.Scalar] {
        if let digit = SpokenDigit.values[word] { return digit }
        let digits = word.filter { $0 != "-" }
        return digits.allSatisfy { ("0"..."9").contains($0) } ? digits : []
    }

    /// The sound was cut inside a number, and the next piece has the end of it once more,
    /// or this one the beginning of the next. Only the same digits go, and only where the
    /// first one has none on this side.
    private func forgetRepeats(_ tokens: inout [Token], with words: Range<Int>) {
        func digits(_ word: [Unicode.Scalar]) -> [Unicode.Scalar] { Self.digits(word) }
        func isRest(_ token: Token) -> Bool { token.partner == nil && !digits(token.letters).isEmpty }
        func isRepeat(_ rest: [Unicode.Scalar], of number: [Unicode.Scalar], _ part: ArraySlice<Unicode.Scalar>) -> Bool {
            // The 2 of a 12 may be the next amount.
            number.count > 2 && !rest.isEmpty && part.elementsEqual(rest) && (rest.count < number.count || rest.count > 3)
        }
        if words.lowerBound > 0, digits(letters[words.lowerBound]).isEmpty {
            let count = tokens.prefix(while: isRest).count, rest = tokens.prefix(count).flatMap { digits($0.letters) }
            let before = letters[..<words.lowerBound].reversed().prefix { !digits($0).isEmpty }.reversed().flatMap(digits)
            if isRepeat(rest, of: before, before.suffix(rest.count)) {
                let isCapital = tokens[0].text.first { $0.isLetter }?.isUppercase == true
                tokens.removeFirst(count)
                if isCapital, let next = tokens.first?.text, let place = next.firstIndex(where: \.isLetter) {
                    tokens[0].text.replaceSubrange(place...place, with: next[place].uppercased())
                }
            }
        }
        if words.upperBound < first.count, digits(letters[words.upperBound - 1]).isEmpty {
            let count = tokens.reversed().prefix(while: isRest).count, rest = tokens.suffix(count).flatMap { digits($0.letters) }
            let next = letters[words.upperBound...].prefix { !digits($0).isEmpty }.flatMap(digits)
            if isRepeat(rest, of: next, next.prefix(rest.count)) { tokens.removeLast(count) }
        }
    }

    /// The first one's word instead of what the second one has in its place, with
    /// the second one's marks: it knows sentences, and the first one the name.
    private func keep(_ keeping: Set<Int>, in tokens: inout [Token]) {
        var index = keeping.isEmpty ? 0 : first.count
        while index > 0 {
            guard keeping.contains(index - 1) else { index -= 1; continue }
            let last = index
            while index > 0, keeping.contains(index - 1) { index -= 1 }
            let kept = index..<last
            let from = (tokens.lastIndex { $0.partner.map { $0 < kept.lowerBound } ?? false } ?? -1) + 1
            let to = tokens.firstIndex { $0.partner.map { $0 >= kept.upperBound } ?? false } ?? tokens.count
            // The name alone where some of it was found, or all between its neighbours.
            let found = (from..<max(from, to)).filter { tokens[$0].partner != nil }
            let place = found.first.map { $0..<found[found.count - 1] + 1 } ?? from..<max(from, to)
            guard !place.isEmpty, place.count <= 3 * kept.count,
                  tokens[place].flatMap(\.letters) != kept.flatMap({ letters[$0] }) else { continue }
            put(kept.filter { !letters[$0].isEmpty }.map { Token(first[$0], at: $0) }, in: place, of: &tokens)
        }
    }

    /// Words of the first one in this place, with the marks that stood around it. Where
    /// nothing stood they come before the marks of the word before.
    private func put(_ words: [Token], in place: Range<Int>, of tokens: inout [Token]) {
        guard !place.isEmpty || place.lowerBound > 0 && !words.isEmpty else {
            return tokens.insert(contentsOf: words, at: place.lowerBound)
        }
        func isMark(_ character: Character) -> Bool { !character.isLetter && !character.isNumber }
        func bare(_ text: String) -> String { String(text.reversed().drop(while: isMark).reversed()) }
        guard !words.isEmpty else {
            if place.lowerBound > 0, tokens[place.upperBound - 1].endsSentence {
                let marks = tokens[place.upperBound - 1].text.reversed().prefix(while: isMark).reversed()
                tokens[place.lowerBound - 1].text = bare(tokens[place.lowerBound - 1].text) + String(marks)
            }
            return tokens.removeSubrange(place)
        }
        var words = words
        let end = place.isEmpty ? place.lowerBound - 1 : place.upperBound - 1
        let marks = String(tokens[end].text.reversed().prefix(while: isMark).reversed())
        words[words.count - 1].text = bare(words[words.count - 1].text) + marks
        if place.isEmpty {
            tokens[end].text = bare(tokens[end].text)
        } else {
            // A phone number keeps its plus, whoever wrote it.
            let head = String(tokens[place.lowerBound].text.prefix(while: isMark))
            words[0].text = head + words[0].text.drop { isMark($0) && ($0 != "+" || head.contains("+")) }
        }
        tokens.replaceSubrange(place, with: words)
    }

    // MARK: Times

    /// Gives each token the time of its word. Tokens without one share the time
    /// of the words that have no token there, by their letters.
    private func time(_ tokens: inout [Token], with words: Range<Int>) {
        var index = 0
        while index < tokens.count {
            if let partner = tokens[index].partner {
                tokens[index].start = first[partner].start
                tokens[index].end = first[partner].end
                tokens[index].certainty = first[partner].confidence
                index += 1
                continue
            }
            let begin = index
            while index < tokens.count, tokens[index].partner == nil { index += 1 }
            let before = begin == 0 ? words.lowerBound - 1 : tokens[begin - 1].partner!
            let after = index == tokens.count ? words.upperBound : tokens[index].partner!
            let free = before + 1..<max(before + 1, after)
            let left = before < 0 ? 0 : first[before].end
            let right = after < first.count ? first[after].start : length
            // Two decoder windows may overlap. An extra token then has
            // zero time between the words it belongs to.
            var time = free.isEmpty
                ? min(left, right)..<right
                : first[free.lowerBound].start..<max(first[free.lowerBound].start, first[free.upperBound - 1].end)
            // A word is not a long pause.
            let most = tokens[begin..<index].reduce(0) { $0 + ParagraphBreaks.spokenLength(of: $1.text) }
            if free.isEmpty, time.upperBound - time.lowerBound > most { time = time.lowerBound..<time.lowerBound + most }
            let all = Double(max(1, tokens[begin..<index].reduce(0) { $0 + $1.letters.count }))
            var share = 0.0
            for place in begin..<index {
                let long = time.upperBound - time.lowerBound
                tokens[place].start = time.lowerBound + long * share / all
                share += Double(tokens[place].letters.count)
                tokens[place].end = time.lowerBound + long * share / all
            }
        }
    }

    /// The tokens that begin a paragraph: the same pauses as in `ParagraphBreaks`,
    /// between the first one's words, where the second one ends a sentence. A
    /// hesitation it left out is no pause.
    private static func paragraphs(in written: [Token], of first: [ASRResult.Word]) -> Set<Int> {
        var breaks = Set<Int>()
        let paired = written.enumerated().compactMap { index, token in token.partner.map { (token: index, word: $0) } }
        for (one, two) in zip(paired, paired.dropFirst()) {
            let isLong = (one.word..<max(one.word, two.word)).contains { word in
                first[word + 1].start - first[word].start - ParagraphBreaks.spokenLength(of: first[word].text)
                    >= ParagraphBreaks.minimumPause
            }
            guard isLong, let end = (one.token..<two.token).first(where: { written[$0].endsSentence }) else { continue }
            breaks.insert(end + 1)
        }
        return breaks
    }
}
