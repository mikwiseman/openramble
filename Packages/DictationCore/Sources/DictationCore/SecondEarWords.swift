import Foundation

extension SecondEar {
    /// Whether every word of `text` stands, letter for letter, in `first` or
    /// `second` — allowing sentence-start case on a word whose other letters
    /// are small, and a hyphen from `first` between words that `second` has
    /// side by side.
    public static func keepsOnlyKnownWords(_ text: String, from first: String, and second: String) -> Bool {
        let known = KnownWords(first: first, second: second)
        return wholeWords(in: text).allSatisfy(known.allows)
    }

    /// The places without those that would write a word or a number neither
    /// recognizer wrote.
    ///
    /// A place holds letters and digits only, and what joins them to the words
    /// beside it stays the first one's. "I'm" with "am" for "m" would become
    /// "I'am", "don't" with "do" for "don" would become "do't", and "двести
    /// двадцать пять" with "сто" for "двести" would become "сто двадцать пять"
    /// (125). There the first one's words stay — and for a broken number, the
    /// first one's whole number stays.
    static func withoutInventions(
        _ places: [Step],
        of second: Written,
        in first: Written,
        runs: [Range<String.Index>]
    ) -> [Step] {
        let kept = withoutWordInventions(places, of: second, in: first, runs: runs)
        return withoutInventedNumbers(kept, of: second, in: first, runs: runs)
    }

    /// Keeps only stretches whose rewritten words all come from `first` or
    /// `second` (or `first`'s hyphen between words `second` has side by side).
    private static func withoutWordInventions(
        _ places: [Step],
        of second: Written,
        in first: Written,
        runs: [Range<String.Index>]
    ) -> [Step] {
        guard !places.isEmpty else { return places }
        let known = KnownWords(first: first.text, second: second.text)
        var left: [Step] = []
        left.reserveCapacity(places.count)
        var next = 0, from = 0
        while next < places.count {
            let (count, stretch) = nextStretch(in: places, from: next, first: first, runs: runs, runFrom: from)
            let here = Array(places[next..<(next + count)])
            func isHeard(_ subset: [Step]) -> Bool {
                let text = rewritten(subset, of: second, in: first, stretch: stretch, runs: runs)
                return wholeWords(in: text).allSatisfy(known.allows)
            }
            if isHeard(here) {
                left.append(contentsOf: here)
            } else if count > 1 {
                let start = left.count
                for place in here {
                    left.append(place)
                    if !isHeard(Array(left[start...])) {
                        left.removeLast()
                    }
                }
            }
            next += count
            from = stretch.upperBound
        }
        return left
    }

    /// Keeps only places that never make a number neither text has; where one
    /// would, our whole number stays while places outside it still apply.
    private static func withoutInventedNumbers(
        _ places: [Step],
        of second: Written,
        in first: Written,
        runs: [Range<String.Index>]
    ) -> [Step] {
        guard !places.isEmpty else { return places }
        let hasNumber = first.words.contains { isCoreNumber(in: first, word: $0) }
            || places.contains { place in
                place.new.contains { isCoreNumber(in: second, word: second.words[$0]) }
            }
        guard hasNumber else { return places }

        let firstNum = writeNumbers(first.text)
        let secondNum = writeNumbers(second.text)
        let known = KnownWords(first: firstNum, second: secondNum)
        let knownSpoken = spokenNumberPhrases(first: firstNum, second: secondNum)

        func isValid(_ candidate: [Step]) -> Bool {
            guard !candidate.isEmpty else { return true }
            let text = rewrittenFull(candidate, of: second, in: first, runs: runs)
            let numbered = writeNumbers(text)
            return wholeWords(in: numbered).allSatisfy(known.allows)
                && keepsSpokenNumbers(in: numbered, known: knownSpoken)
        }
        if isValid(places) { return places }

        let groups = numberGroups(places, of: second, in: first)
        var kept: [Step] = []
        kept.reserveCapacity(places.count)
        for group in groups {
            if !group.isNumber || isValid(group.places) {
                kept.append(contentsOf: group.places)
            }
        }
        if isValid(kept) { return kept }

        // Rare fallback: a place outside a number changed context that decides
        // whether a number is written in digits. Keep every place that stays valid.
        var safe: [Step] = []
        safe.reserveCapacity(kept.count)
        for place in kept {
            safe.append(place)
            if !isValid(safe) {
                safe.removeLast()
            }
        }
        return safe
    }

    // MARK: - Known words and allowed hyphens

    private struct HyphenEdge: Hashable {
        let part: [Unicode.Scalar]
        let hyphen: Unicode.Scalar
    }

    private struct KnownWords {
        let words: Set<[Unicode.Scalar]>
        let firstLeft: Set<HyphenEdge>
        let firstRight: Set<HyphenEdge>
        let secondRuns: [[[Unicode.Scalar]]]

        init(first: String, second: String) {
            let firstWords = SecondEar.wholeWords(in: first)
            let secondSpans = SecondEar.wholeWordSpans(in: second)

            var words = Set<[Unicode.Scalar]>()
            words.reserveCapacity(firstWords.count + secondSpans.count)
            var firstLeft = Set<HyphenEdge>()
            var firstRight = Set<HyphenEdge>()
            for word in firstWords {
                words.insert(word)
                if let (parts, hyphens) = SecondEar.splitHyphens(word) {
                    for (index, hyphen) in hyphens.enumerated() {
                        firstLeft.insert(HyphenEdge(part: parts[index], hyphen: hyphen))
                        firstRight.insert(HyphenEdge(part: parts[index + 1], hyphen: hyphen))
                    }
                }
            }
            for span in secondSpans {
                words.insert(span.scalars)
            }

            var secondRuns: [[[Unicode.Scalar]]] = []
            var current: [[Unicode.Scalar]] = []
            let secondScalars = second.unicodeScalars
            for (index, span) in secondSpans.enumerated() {
                if index > 0 {
                    let gap = secondScalars[secondSpans[index - 1].range.upperBound..<span.range.lowerBound]
                    let sideBySide = !gap.isEmpty && gap.allSatisfy(\.properties.isWhitespace)
                    if !sideBySide {
                        if current.count >= 2 { secondRuns.append(current) }
                        current = []
                    }
                }
                current.append(span.scalars)
            }
            if current.count >= 2 { secondRuns.append(current) }

            self.words = words
            self.firstLeft = firstLeft
            self.firstRight = firstRight
            self.secondRuns = secondRuns
        }

        func allows(_ word: [Unicode.Scalar]) -> Bool {
            SecondEar.isKnownWord(word, in: words) || isOurHyphenSideBySide(word)
        }

        private func isOurHyphenSideBySide(_ word: [Unicode.Scalar]) -> Bool {
            guard let (parts, hyphens) = SecondEar.splitHyphens(word) else { return false }
            let hasOurHyphens = hyphens.enumerated().allSatisfy { index, hyphen in
                let left = parts[index], right = parts[index + 1]
                return hasFirstLeft(left, hyphen: hyphen, allowStartCase: index == 0)
                    || firstRight.contains(HyphenEdge(part: right, hyphen: hyphen))
            }
            guard hasOurHyphens else { return false }
            let count = parts.count
            return secondRuns.contains { run in
                guard run.count >= count else { return false }
                for start in 0...(run.count - count) {
                    if SecondEar.sameWithStartCase(parts[0], run[start]) {
                        var match = true
                        for offset in 1..<count where parts[offset] != run[start + offset] {
                            match = false
                            break
                        }
                        if match { return true }
                    }
                }
                return false
            }
        }

        private func hasFirstLeft(
            _ part: [Unicode.Scalar], hyphen: Unicode.Scalar, allowStartCase: Bool
        ) -> Bool {
            if firstLeft.contains(HyphenEdge(part: part, hyphen: hyphen)) { return true }
            guard allowStartCase, let twin = SecondEar.flippedFirstLetter(part) else { return false }
            return firstLeft.contains(HyphenEdge(part: twin, hyphen: hyphen))
        }
    }

    private static func splitHyphens(_ word: [Unicode.Scalar]) -> (parts: [[Unicode.Scalar]], hyphens: [Unicode.Scalar])? {
        guard word.contains(where: { $0 == "-" || $0 == "\u{2011}" }) else { return nil }
        var parts: [[Unicode.Scalar]] = []
        var hyphens: [Unicode.Scalar] = []
        var start = 0
        for (index, scalar) in word.enumerated() where scalar == "-" || scalar == "\u{2011}" {
            if index == start { return nil }
            parts.append(Array(word[start..<index]))
            hyphens.append(scalar)
            start = index + 1
        }
        guard start < word.count, !hyphens.isEmpty else { return nil }
        parts.append(Array(word[start...]))
        return (parts, hyphens)
    }

    private static func isKnownWord(_ word: [Unicode.Scalar], in known: Set<[Unicode.Scalar]>) -> Bool {
        if known.contains(word) { return true }
        guard let other = flippedFirstLetter(word) else { return false }
        return known.contains(other)
    }

    private static func sameWithStartCase(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Bool {
        if a == b { return true }
        guard let twin = flippedFirstLetter(a) else { return false }
        return twin == b
    }

    private static func flippedFirstLetter(_ word: [Unicode.Scalar]) -> [Unicode.Scalar]? {
        guard let letter = word.first else { return nil }
        let rest = word.dropFirst()
        if rest.contains(where: \.properties.isUppercase) { return nil }
        if letter.properties.isUppercase {
            return Array(letter.properties.lowercaseMapping.unicodeScalars) + rest
        }
        if letter.properties.isLowercase {
            return Array(letter.properties.uppercaseMapping.unicodeScalars) + rest
        }
        return nil
    }

    private struct WordSpan {
        let scalars: [Unicode.Scalar]
        let range: Range<String.Index>
    }

    private static let trimMarks: Set<Unicode.Scalar> = ["'", "\u{2019}", "-", "\u{2011}", "*"]

    private static func isWordAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static func isWordNumeric(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.numericType != nil
    }

    private static func wholeWords(in text: String) -> [[Unicode.Scalar]] {
        wholeWordSpans(in: text).map(\.scalars)
    }

    private static func wholeWordSpans(in text: String) -> [WordSpan] {
        let scalars = text.unicodeScalars
        var raw: [Range<String.Index>] = []
        var start = scalars.startIndex
        var before: Unicode.Scalar?
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let nextIndex = scalars.index(after: index)
            let after = nextIndex < scalars.endIndex ? scalars[nextIndex] : nil
            let parts: Bool
            switch scalar {
            case ".":
                parts = !(before.map(isWordAlphanumeric) == true && after.map(isWordAlphanumeric) == true)
            case ",", ":":
                parts = !(before.map(isWordNumeric) == true && after.map(isWordNumeric) == true)
            case "!", "?", ";", "\u{2026}", "\u{2013}"..."\u{2015}",
                 "\"", "\u{00AB}", "\u{00BB}", "\u{2018}", "\u{201C}"..."\u{201E}",
                 "(", ")", "[", "]", "{", "}", "<", ">":
                parts = true
            default:
                parts = scalar.properties.isWhitespace
            }
            if parts {
                raw.append(start..<index)
                start = nextIndex
            }
            before = scalar
            index = nextIndex
        }
        raw.append(start..<scalars.endIndex)

        var out: [WordSpan] = []
        out.reserveCapacity(raw.count)
        for range in raw {
            var lo = range.lowerBound
            var hi = range.upperBound
            while lo < hi, trimMarks.contains(scalars[lo]) {
                lo = scalars.index(after: lo)
            }
            while hi > lo {
                let prev = scalars.index(before: hi)
                if trimMarks.contains(scalars[prev]) { hi = prev } else { break }
            }
            let slice = scalars[lo..<hi]
            guard slice.contains(where: isWordAlphanumeric) else { continue }
            out.append(WordSpan(scalars: Array(slice), range: lo..<hi))
        }
        return out
    }

    // MARK: - Rewriting stretches

    private static func nextStretch(
        in places: [Step],
        from index: Int,
        first: Written,
        runs: [Range<String.Index>],
        runFrom: Int
    ) -> (count: Int, stretch: Range<Int>) {
        let begin = first.run(of: places[index].old.lowerBound, in: runs, from: runFrom)
        var end = begin
        var count = 0
        while index + count < places.count,
              first.run(of: places[index + count].old.lowerBound, in: runs, from: end) == end {
            end = first.run(of: places[index + count].old.upperBound - 1, in: runs, from: end)
            count += 1
        }
        return (count, begin..<(end + 1))
    }

    private static func rewritten(
        _ places: [Step],
        of second: Written,
        in first: Written,
        stretch: Range<Int>,
        runs: [Range<String.Index>]
    ) -> String {
        let scalars = first.text.unicodeScalars
        var text = String.UnicodeScalarView()
        var cursor = runs[stretch.lowerBound].lowerBound
        for place in places {
            text.append(contentsOf: scalars[cursor..<first.words[place.old.lowerBound].range.lowerBound])
            text.append(contentsOf: spelling(of: place, second: second, first: first).unicodeScalars)
            cursor = first.words[place.old.upperBound - 1].range.upperBound
        }
        text.append(contentsOf: scalars[cursor..<runs[stretch.upperBound - 1].upperBound])
        return String(text)
    }

    private static func rewrittenFull(
        _ places: [Step],
        of second: Written,
        in first: Written,
        runs: [Range<String.Index>]
    ) -> String {
        let scalars = first.text.unicodeScalars
        var text = String.UnicodeScalarView()
        var copied = scalars.startIndex
        var done = 0
        var next = 0
        while next < places.count {
            let (here, stretch) = nextStretch(in: places, from: next, first: first, runs: runs, runFrom: done)
            let fresh = rewritten(Array(places[next..<(next + here)]), of: second, in: first, stretch: stretch, runs: runs)
            next += here
            text.append(contentsOf: scalars[copied..<runs[stretch.lowerBound].lowerBound])
            text.append(contentsOf: fresh.unicodeScalars)
            copied = runs[stretch.upperBound - 1].upperBound
            done = stretch.upperBound
        }
        text.append(contentsOf: scalars[copied...])
        return String(text)
    }

    // MARK: - Number words

    private static func writeNumbers(_ text: String) -> String {
        EnglishNumbers.write(RussianNumbers.write(text))
    }

    private static func isCoreNumber(in written: Written, word: PlainWord) -> Bool {
        isCoreNumberStr(String(written.text.unicodeScalars[word.range]).lowercased())
    }

    private static func isCoreNumberStr(_ word: String) -> Bool {
        word.unicodeScalars.contains { ("0"..."9").contains($0) }
            || RussianNumbers.isNumberWord(word)
            || EnglishNumbers.isNumberWord(word)
    }

    private static let numberGlue: Set<String> = [
        "and", "point", "и", "с", "половиной", "четвертью", "целых", "целая",
        "десятых", "сотых", "тысячных", "точка", "запятая",
        "a", "an", "o", "to", "past", "half", "quarter",
    ]

    private static let numberPrefix: Set<String> = [
        "минус", "плюс", "minus", "plus", "в", "at", "от", "до", "по",
    ]

    private static let numberSuffix: Set<String> = [
        "percent", "процент", "процента", "процентов",
        "dollar", "dollars", "euro", "euros", "pound", "pounds", "cent", "cents",
        "рубль", "рубля", "рублей", "доллар", "доллара", "долларов", "евро",
        "am", "pm", "m", "p", "clock",
        "половиной", "четвертью", "десятых", "сотых", "тысячных", "целых",
    ]

    private static let numberGapBreaks: Set<Unicode.Scalar> = [",", ";", ":", "!", "?", ".", "\u{2026}", "\n"]

    private static func breaksNumberGap(_ gap: String) -> Bool {
        gap.unicodeScalars.contains(where: numberGapBreaks.contains)
    }

    private struct PlaceGroup {
        let isNumber: Bool
        var places: [Step]
    }

    private static func numberGroups(_ places: [Step], of second: Written, in first: Written) -> [PlaceGroup] {
        let count = first.words.count
        let lower = first.words.map { String(first.text.unicodeScalars[$0.range]).lowercased() }
        var isNum = lower.map(isCoreNumberStr)
        for place in places {
            let touches = place.new.contains { isCoreNumber(in: second, word: second.words[$0]) }
            if touches {
                for word in place.old { isNum[word] = true }
            }
        }

        var inSpan = isNum
        for i in 0..<count where !inSpan[i] {
            let w = lower[i]
            if i + 1 < count, isNum[i + 1], !breaksNumberGap(first.gap(before: i + 1)), numberPrefix.contains(w) {
                inSpan[i] = true
                continue
            }
            if i > 0, isNum[i - 1], !breaksNumberGap(first.gap(before: i)), numberSuffix.contains(w) {
                inSpan[i] = true
                continue
            }
            if numberGlue.contains(w) {
                var left = i
                while left > 0, !breaksNumberGap(first.gap(before: left)), !isNum[left - 1],
                      numberGlue.contains(lower[left - 1]) {
                    left -= 1
                }
                let hasLeft = left > 0 && !breaksNumberGap(first.gap(before: left)) && isNum[left - 1]
                var right = i
                while right + 1 < count, !breaksNumberGap(first.gap(before: right + 1)), !isNum[right + 1],
                      numberGlue.contains(lower[right + 1]) {
                    right += 1
                }
                let hasRight = right + 1 < count && !breaksNumberGap(first.gap(before: right + 1)) && isNum[right + 1]
                if hasLeft && hasRight { inSpan[i] = true }
            }
        }

        var spanID = [Int?](repeating: nil, count: count)
        var nextID = 0
        for i in 0..<count where inSpan[i] {
            let continues = i > 0 && spanID[i - 1] != nil && !breaksNumberGap(first.gap(before: i))
            if continues {
                spanID[i] = spanID[i - 1]
            } else {
                spanID[i] = nextID
                nextID += 1
            }
        }

        var groups: [PlaceGroup] = []
        var groupBySpan = [Int?](repeating: nil, count: nextID)
        for place in places {
            let touched = place.old.compactMap { spanID[$0] }
            guard let firstSpan = touched.first else {
                groups.append(PlaceGroup(isNumber: false, places: [place]))
                continue
            }
            let target: Int
            if let existing = groupBySpan[firstSpan] {
                target = existing
            } else {
                target = groups.count
                groups.append(PlaceGroup(isNumber: true, places: []))
            }
            groups[target].places.append(place)
            for id in touched {
                if let other = groupBySpan[id], other != target {
                    let moved = groups[other].places
                    groups[other].places = []
                    groups[target].places.append(contentsOf: moved)
                    for idx in groupBySpan.indices where groupBySpan[idx] == other {
                        groupBySpan[idx] = target
                    }
                }
                groupBySpan[id] = target
            }
        }
        return groups.filter { !$0.places.isEmpty }
    }

    private static let spokenBridge: Set<String> = ["and", "point", "и", "с", "точка", "запятая"]

    private static func spokenNumberPhrases(first: String, second: String) -> Set<[String]> {
        var phrases = Set<[String]>()
        collectSpokenNumberPhrases(in: first, into: &phrases)
        collectSpokenNumberPhrases(in: second, into: &phrases)
        return phrases
    }

    private static func keepsSpokenNumbers(in numbered: String, known: Set<[String]>) -> Bool {
        var phrases = Set<[String]>()
        collectSpokenNumberPhrases(in: numbered, into: &phrases)
        return phrases.allSatisfy(known.contains)
    }

    private static func collectSpokenNumberPhrases(in text: String, into out: inout Set<[String]>) {
        let written = Written(text)
        let words = written.words.map { String(written.text.unicodeScalars[$0.range]).lowercased() }
        var current: [String] = []
        func flush() {
            if current.count >= 2 { out.insert(current) }
            current = []
        }
        for (i, word) in words.enumerated() {
            if i > 0, breaksNumberGap(written.gap(before: i)) { flush() }
            let isSpoken = !word.unicodeScalars.contains { ("0"..."9").contains($0) }
                && (RussianNumbers.isNumberWord(word) || EnglishNumbers.isNumberWord(word))
            if isSpoken {
                if let earlier = current.last, !canCompound(earlier, word) { flush() }
                current.append(word)
            } else if !spokenBridge.contains(word) {
                flush()
            }
        }
        flush()
    }

    private static func canCompound(_ earlier: String, _ later: String) -> Bool {
        if let a = EnglishNumbers.small(earlier), let b = EnglishNumbers.small(later) {
            return a >= 20 && b < 10
        }
        return true
    }
}
