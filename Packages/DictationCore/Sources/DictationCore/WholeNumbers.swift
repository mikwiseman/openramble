/// The first recognizer's long numbers stand in the second one's text.
///
/// The second one leaves digits out, and in a long row it guesses and writes some twice.
/// In codes said beside other people it had three digits in a hundred to fifteen more
/// wrong than the first one alone, in Russian and in English, and nobody notices a phone
/// number with a wrong digit. So a row of four digits and more is the first one's.
///
/// Digits are exchanged for digits and nothing else: no word goes, comes or moves. It
/// knows letters and places only, no language and no recognizer.
enum WholeNumbers {
    struct Word {
        /// Small letters and digits without marks (`LeadingEar.letters`).
        let letters: [Unicode.Scalar]
        /// In seconds.
        let time: Range<Double>
        /// Whether a point or a comma stands between its digits, as in "129,99".
        var isAmount = false
    }

    /// The digits of the leading recognizer, a row without a word in it or none, in
    /// whose place digits of the first one go, or none.
    struct Place: Equatable {
        let words: Range<Int>
        let number: [Int]
        /// Both have the same digits, perhaps one of them as words: nothing has to be
        /// exchanged.
        var isSame = false
    }

    /// Digits belong to one number up to this pause between them, in seconds.
    private static let nextDigit = 1.0
    /// Rows of one code are no further apart, and it is near a cut up to here. In seconds.
    private static let sameCode = 1.5, nearCut = 3.0
    /// So many digits in a row are a code, a phone number or a year.
    static let code = 4
    /// Words share a place when they overlap by more than this share of one.
    private static let touch = 0.3

    /// Where digits of `first` must stand, the last place first, so that each can be put
    /// in without moving the others.
    ///
    /// - Parameters:
    ///   - partners: for each word of `leading` the one of `first` in the same place, in order.
    ///   - isPerson: whether these words of `first` are the person's, and not a stranger's.
    static func places(
        in leading: [Word], partners: [Int?], of first: [Word], isPerson: ([Int]) -> Bool = { _ in true }
    ) -> [Place] {
        let numbers = rows(in: first), his = rows(in: leading, asSaidIn: numbers.map { span(first[$0]) })
        var heard = [[Int]](repeating: [], count: his.count), fragments = heard
        var places: [Place] = [], same: Set<Int> = [], again: Set<Int> = []
        var tokens: [(token: Int, row: Range<Int>, inside: [Int], near: [Candidate])] = []
        for row in numbers {
            let gap = gap(at: row, in: leading, partners), time = span(first[row])
            let there = his.indices.filter { gap.contains(his[$0].lowerBound) }
            let near = there.filter { apart(span(leading[his[$0]]), time) < nextDigit }
            // The same number is left alone, wherever the two heard it.
            if near.isEmpty, there.contains(where: { digits(in: leading[his[$0]]) == digits(in: first[row]) }) { continue }
            if near.flatMap({ digits(in: leading[his[$0]]) }) == digits(in: first[row]) { same.formUnion(near) }
            // If one reader heard two codes but missed the word between
            // them, a matching code must not pull both across that word.
            // Split only at a real first-reader word boundary.
            let split: Int? = {
                guard near.count == 2, row.count > 1 else { return nil }
                let left = his[near[0]], right = his[near[1]]
                guard left.upperBound < right.lowerBound,
                      !first[row].contains(where: \.isAmount),
                      !leading[left].contains(where: \.isAmount), !leading[right].contains(where: \.isAmount) else { return nil }
                let a = digits(in: leading[left]), b = digits(in: leading[right]), said = digits(in: first[row])
                guard min(a.count, b.count) >= code, said.count == a.count + b.count,
                      LeadingEar.distance(a, Array(said.prefix(a.count))) <= 1,
                      LeadingEar.distance(b, Array(said.suffix(b.count))) <= 1 else { return nil }
                var count = 0
                for index in row {
                    count += digits(in: first[index]).count
                    if count == a.count { return index + 1 }
                }
                return nil
            }()
            for token in row where !near.isEmpty {
                let choices = split.map { [near[token < $0 ? 0 : 1]] } ?? near
                let own = digits(in: first[token])
                // Two long numbers aren't one.
                let inside = choices.filter { sharesAPlace(span(leading[his[$0]]), first[token].time) }
                guard inside.count(where: { digits(in: leading[his[$0]]).count >= code }) < 2 else { continue }
                // A word in the text divides what the first one has in one row.
                tokens.append((token, row, inside, choices.map { place in
                    let digits = digits(in: leading[his[place]])
                    // The same code, unless another one was said there.
                    let isSame = own.count >= code && digits == own && !row.contains { other in
                        let said = WholeNumbers.digits(in: first[other])
                        return said.count >= code && said != own && sharesAPlace(span(leading[his[place]]), first[other].time)
                    }
                    let apart = inside.contains(place) ? -100 - Double(digits.count) : apart(span(leading[his[place]]), first[token].time)
                    return Candidate(place: place, isSame: isSame, distance: apart)
                }))
            }
            guard near.isEmpty, digits(in: first[row]).count >= code else { continue }
            // Only where nothing else is written.
            let isFree = !row.contains { token in
                leading.contains { sharesAPlace(first[token].time, $0.time) || sharesAPlace($0.time, first[token].time) }
            } && !leading[gap].contains { isNumber($0) && apart($0.time, time) < nextDigit }
            guard isFree, isPerson(Array(row)) else { continue }
            let at = min(max(leading.count { $0.time.lowerBound < time.lowerBound }, gap.lowerBound), gap.upperBound)
            guard !his.contains(where: { $0.lowerBound < at && at < $0.upperBound }) else { continue }
            places.append(Place(words: at..<at, number: Array(row)))
        }
        for (one, place) in zip(tokens, nearestInOrder(tokens.map(\.near))) {
            guard let place else { continue }
            // Two short ones with a word between them are no code because a short one is written there.
            guard digits(in: first[one.row]).count >= code || digits(in: leading[his[place]]).count >= code - 1 else { continue }
            heard[place].append(one.token)
            let own = digits(in: first[one.token]), before = one.inside.filter { $0 < place }, after = one.inside.filter { $0 > place }
            func all(_ parts: [Int]) -> [Unicode.Scalar] { parts.flatMap { digits(in: leading[his[$0]]) } }
            if own.starts(with: all(before)) { fragments[place] += before }
            if own.reversed().starts(with: all(after).reversed()) { fragments[place] += after }
        }
        for (place, row) in his.enumerated() where !heard[place].isEmpty {
            let written = digits(in: leading[row])
            if digits(in: heard[place], of: first) == written {
                if written.count >= code { places.append(Place(words: row, number: heard[place], isSame: true)) }
                continue
            }
            guard !same.contains(place) else { continue }
            let number = known(heard[place], of: first, beside: leading[row], isPerson)
            let said = digits(in: number, of: first)
            guard said.count >= code, said != written,
                  isPart(said, of: written)
                    ? isRepeating(written, said) && !leading[row].contains(where: \.isAmount)
                    // With less than half of the digits it hasn't heard the number.
                    : isPart(written, of: said) || said.count * 2 >= written.count else { continue }
            places.append(Place(words: row, number: number))
            again.formUnion(fragments[place].filter { heard[$0].isEmpty })
        }
        // Parts of a number that the text has once more, beside a word misheard in between.
        places += again.map { Place(words: his[$0], number: []) }
        // From the last to the first, also two numbers that come to the same place.
        return places.sorted { one, other in
            (one.words.lowerBound, one.words.upperBound, one.number.first ?? 0)
                > (other.words.lowerBound, other.words.upperBound, other.number.first ?? 0)
        }
    }

    /// A place for one word of the first one: whether it has the same code, and else how far it is.
    private struct Candidate { let place: Int, isSame: Bool, distance: Double }

    /// The nearest place for each word of the first one, in the order they were said: what
    /// was said later never stands before what was said earlier, or "3131 not 7891" becomes
    /// "not 3131 7891". A code that stands there already takes the place for one word only,
    /// so of "4831 or 4831" each one has its own. Nothing where none is left for a word.
    private static func nearestInOrder(_ words: [[Candidate]]) -> [Int?] {
        // Up to a word: how many have a place, how many of these the same code, and how far
        // all of them are. More of the first two is better, then less of the third.
        struct Way { var placed = 0, same = 0, far = 0.0, last = -1, isTaken = false, place: Int?, before = 0 }
        func isBetter(_ one: Way, than other: Way) -> Bool {
            if (one.placed, one.same) != (other.placed, other.same) { return (one.placed, one.same) > (other.placed, other.same) }
            return (one.far, one.last) < (other.far, other.last)
        }
        var all = [[Way()]]
        for word in words {
            var ways: [Way] = []
            // The best one for each end.
            func add(_ way: Way) {
                guard let place = ways.firstIndex(where: { $0.last == way.last && $0.isTaken == way.isTaken }) else {
                    return ways.append(way)
                }
                if isBetter(way, than: ways[place]) { ways[place] = way }
            }
            for (index, before) in all[all.count - 1].enumerated() {
                var way = before
                (way.place, way.before) = (nil, index)
                add(way)
                for candidate in word where before.last <= candidate.place {
                    let isTaken = before.last == candidate.place && before.isTaken, isSame = candidate.isSame && !isTaken
                    add(Way(
                        placed: before.placed + 1, same: before.same + (isSame ? 1 : 0),
                        far: before.far + candidate.distance, last: candidate.place,
                        isTaken: isSame || isTaken, place: candidate.place, before: index
                    ))
                }
            }
            all.append(ways)
        }
        let last = all[all.count - 1]
        var way = last.indices.reduce(0) { isBetter(last[$1], than: last[$0]) ? $1 : $0 }
        return all.dropFirst().reversed().map { ways in
            defer { way = ways[way].before }
            return ways[way].place
        }.reversed()
    }

    static func isAmount(_ text: String) -> Bool {
        let characters = Array(text)
        return characters.indices.dropFirst().dropLast().contains { place in
            ".,".contains(characters[place]) && characters[place - 1].isNumber && characters[place + 1].isNumber
        }
    }

    /// Whether a piece of speech that was cut where nobody paused has a number that a cut
    /// could have torn: one that reaches into `cut`, a code also where it is only near.
    /// Two halves joined had digits twice or not at all, so both sides of the cut are then
    /// read in one go. A single one that is written as a word, as in "one word", is joined
    /// like every other word.
    /// - Parameters:
    ///   - words: what was heard in the piece, on its own clock.
    ///   - cut: the time in it that the piece on the other side has heard, too.
    static func couldBeTorn(in words: [ASRResult.Word], at cut: ClosedRange<Double>) -> Bool {
        let said = plain(words)
        // One code is often two rows with a misheard word between them.
        let rows = rows(in: said).map { row in
            (time: span(said[row]), count: digits(in: said[row]).count, isWritten: said[row].contains { SpokenDigit.values[$0.letters] == nil })
        }
            .reduce(into: [(time: Range<Double>, count: Int, isWritten: Bool)]()) { rows, row in
                if let last = rows.last, apart(last.time, row.time) < sameCode {
                    let end = max(last.time.upperBound, row.time.upperBound)
                    rows[rows.count - 1] = (last.time.lowerBound..<end, last.count + row.count, last.isWritten || row.isWritten)
                } else {
                    rows.append(row)
                }
            }
        return rows.contains { row in
            let near = row.count >= code ? nearCut : 0
            guard row.count > 1 || row.isWritten else { return false }
            return row.time.upperBound > cut.lowerBound - near && row.time.lowerBound < cut.upperBound + near
        }
    }

    /// How many digits were heard in long numbers and short ones.
    static func count(in words: [ASRResult.Word]) -> Int { digits(in: plain(words)).count }

    private static func plain(_ words: [ASRResult.Word]) -> [Word] {
        words.map { Word(letters: LeadingEar.letters(of: $0.text), time: $0.start..<max($0.start, $0.end)) }
    }

    /// What is written for `number` in place of the words `place`: all that is no digit
    /// in them stays, "SU" and "+" before it and the mark behind it.
    ///
    /// With as many digits on both sides only these change in the words that are there,
    /// and `isInPlace` says so: "$12.98" stays a price.
    static func texts(of number: [String], inPlaceOf place: [String]) -> (texts: [String], isInPlace: Bool) {
        guard let last = number.last, let old = place.last else { return (number, false) }
        func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
        let said = number.flatMap { digits(in: .init(letters: LeadingEar.letters(of: $0), time: 0..<0)) }
        if place.joined().count(where: isDigit) == said.count {
            var left = said[...]
            var texts = place.map { String($0.map { isDigit($0) ? Character(left.removeFirst()) : $0 }) }
            if number[0].hasPrefix("+"), !texts[0].hasPrefix("+") { texts[0] = "+" + texts[0] }
            return (texts, true)
        }
        func end(_ text: String, _ isEnd: (Character) -> Bool) -> String { String(text.reversed().prefix(while: isEnd).reversed()) }
        func isMark(_ character: Character) -> Bool { !character.isLetter && !character.isNumber }
        var texts = Array(number.dropLast())
        let bare = String(last.dropLast(end(last, isMark).count))
        let isFigure = old.contains(where: isDigit) && bare.last.map(isDigit) == true
        texts.append(bare + end(old, isFigure ? { !isDigit($0) } : isMark))
        if place[0].contains(where: isDigit), texts[0].first.map(isDigit) == true {
            texts[0] = place[0].prefix { !isDigit($0) } + texts[0]
        }
        return (texts, false)
    }

    /// Without the digits that somebody else said right before or behind the person's:
    /// those that are written already are found once, and what is left on either side is
    /// looked at by itself, wherever its time lies.
    private static func known(
        _ tokens: [Int], of first: [Word], beside written: ArraySlice<Word>, _ isPerson: ([Int]) -> Bool
    ) -> [Int] {
        let old = digits(in: written), time = span(written)
        let found = tokens.indices.flatMap { low in (low..<tokens.count).map { low..<$0 + 1 } }.min { one, other in
            func rank(_ part: Range<Int>) -> (Int, Int, Double) {
                (LeadingEar.distance(digits(in: Array(tokens[part]), of: first), old), part.count,
                 apart(span([first[tokens[part.lowerBound]], first[tokens[part.upperBound - 1]]]), time))
            }
            return rank(one) < rank(other)
        } ?? 0..<0
        let before = Array(tokens[..<found.lowerBound]), after = Array(tokens[found.upperBound...])
        return (!before.isEmpty && isPerson(before) ? before : []) + tokens[found] + (!after.isEmpty && isPerson(after) ? after : [])
    }

    /// The leading words between the nearest ones before and behind `row` that both have.
    /// Digits don't count: the same one is said again and again.
    private static func gap(at row: Range<Int>, in leading: [Word], _ partners: [Int?]) -> Range<Int> {
        func both(_ place: Int, _ isThere: (Int) -> Bool) -> Bool {
            partners[place].map(isThere) ?? false && digits(in: leading[place]).isEmpty
        }
        let from = leading.indices.last { both($0) { $0 < row.lowerBound } }.map { $0 + 1 } ?? 0
        return from..<max(from, leading.indices.first { both($0) { $0 >= row.upperBound } } ?? leading.count)
    }

    /// Where digits stand one after the other, and no word between them. "Two thousand
    /// and ten" has none: what is next to such a word is a part of it, and a single one
    /// also with a word between.
    private static func rows(in words: [Word], confirmedBy other: [Word] = []) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        for (index, word) in words.enumerated() where !digits(in: word).isEmpty {
            if let last = rows.last, last.upperBound == index,
               word.time.lowerBound - words[index - 1].time.upperBound < nextDigit {
                rows[rows.count - 1] = last.lowerBound..<index + 1
            } else {
                rows.append(index..<index + 1)
            }
        }
        return rows.filter { row in
            // An ordinal beside a code can look like part of a larger number.
            // If the other reader wrote the whole code nearby, do not fill
            // a gap with an individual digit from the same code.
            if !other.isEmpty, row.count >= code, words[row].allSatisfy({ SpokenDigit.values[$0.letters] != nil }) {
                let said = digits(in: words[row]), time = span(words[row])
                if other.contains(where: { !$0.isAmount && apart($0.time, time) < nextDigit && digits(in: $0) == said }) {
                    return true
                }
            }
            func isPart(_ place: Int, beside other: Int) -> Bool {
                words.indices.contains(other) && digits(in: words[place]).count < code
                    && digits(in: words[other]).isEmpty && isNumber(words[other])
            }
            let (low, high) = (row.lowerBound, row.upperBound - 1)
            return !isPart(low, beside: low - 1) && !isPart(high, beside: high + 1)
                && (row.count > 1 || !isPart(low, beside: low - 2) && !isPart(high, beside: high + 2))
        }
    }

    /// The same, and where the other one has heard one number a pause in it is none.
    private static func rows(in words: [Word], asSaidIn numbers: [Range<Double>]) -> [Range<Int>] {
        rows(in: words).reduce(into: []) { rows, row in
            if let last = rows.last, last.upperBound == row.lowerBound, numbers.contains(where: {
                apart($0, span(words[last])) < 0 && apart($0, span(words[row])) < 0
            }) {
                rows[rows.count - 1] = last.lowerBound..<row.upperBound
            } else {
                rows.append(row)
            }
        }
    }

    private static func span(_ words: ArraySlice<Word>) -> Range<Double> {
        let start = words.first?.time.lowerBound ?? 0
        return start..<max(start, words.last?.time.upperBound ?? 0)
    }

    /// How much time is between the two, less than nothing where they overlap.
    private static func apart(_ one: Range<Double>, _ other: Range<Double>) -> Double {
        max(one.lowerBound, other.lowerBound) - min(one.upperBound, other.upperBound)
    }

    private static func sharesAPlace(_ one: Range<Double>, _ other: Range<Double>) -> Bool {
        -apart(one, other) > touch * (one.upperBound - one.lowerBound)
    }

    private static func isPart(_ part: [Unicode.Scalar], of all: [Unicode.Scalar]) -> Bool {
        part.count <= all.count && (0...(all.count - part.count)).contains { all[$0...].starts(with: part) }
    }

    /// The words of `first` that belong to a long number: they are written as one, or not at all.
    static func long(in first: [Word], confirmedBy other: [Word]) -> Set<Int> {
        Set(rows(in: first, confirmedBy: other).filter { digits(in: first[$0]).count >= code }.joined())
    }

    /// How many long numbers of `first` have come to nothing: no number is written where
    /// they were said, and nowhere the same one.
    static func leftOut(of text: [Word], from first: [Word], isPerson: ([Int]) -> Bool) -> Int {
        let written = rows(in: text)
        return rows(in: first).count { row in
            let time = span(first[row]), number = digits(in: first[row])
            return number.count >= code
                && !written.contains { apart(span(text[$0]), time) < nextDigit || digits(in: text[$0]) == number }
                && !text.contains { isNumber($0) && apart($0.time, time) < nextDigit } && isPerson(Array(row))
        }
    }

    /// Whether it is a number as a word: "thousand", "двадцать".
    private static func isNumber(_ word: Word) -> Bool {
        let text = String(String.UnicodeScalarView(word.letters))
        return RussianNumbers.isNumberWord(text) || EnglishNumbers.isNumberWord(text)
    }

    /// Whether all that `long` has more than its part `short` is the digits beside it once
    /// more: "313131313" and "3131". The second one often writes the last ones again, or
    /// goes round: "567856785". Exactly twice, "56785678", it may have been said.
    private static func isRepeating(_ long: [Unicode.Scalar], _ short: [Unicode.Scalar]) -> Bool {
        func steps(_ more: Int) -> ClosedRange<Int> { 1...max(1, more > short.count && more % short.count != 0 ? short.count : short.count - 1) }
        return (0...max(0, long.count - short.count)).contains { start in
            let end = start + short.count
            guard end <= long.count, Array(long[start..<end]) == short else { return false }
            return (start == 0 || steps(start).contains { step in step <= start && (0..<start).allSatisfy { long[$0] == long[$0 + step] } })
                && (end == long.count || steps(long.count - end).contains { step in
                    step <= long.count - end && (end..<long.count).allSatisfy { long[$0] == long[$0 - step] }
                })
        }
    }

    private static func digits(in words: some Sequence<Word>) -> [Unicode.Scalar] { words.flatMap(digits) }
    private static func digits(in places: [Int], of words: [Word]) -> [Unicode.Scalar] { places.flatMap { digits(in: words[$0]) } }

    /// The digits a word is: "seven" 7, "8A" 8, "0099" all four, "covid19" none.
    private static func digits(in word: Word) -> [Unicode.Scalar] {
        if let digit = SpokenDigit.values[word.letters] { return digit }
        let digits = word.letters.filter { ("0"..."9").contains($0) }
        return word.letters.count { !("0"..."9").contains($0) && $0 != "-" } <= 2 ? digits : []
    }
}
