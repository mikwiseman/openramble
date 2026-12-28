import Foundation

/// The rule of `LeadingEar` for a take longer than half a minute, which the
/// second recognizer has read in parts while the person spoke.
///
/// The rule was measured on takes below that length, so it counts for each
/// stretch the first one has read on its own. Where nobody pauses, such a stretch
/// has several parts, and there it counts for all of them together. Such a part
/// may end in the middle of a word, so the next one begins two seconds earlier
/// and has heard the word whole. Where a part wasn't read, the first one's words
/// stand, and so they do in a part that is in two languages.
///
/// Pure: words and the Lock's numbers go in, words come out.
enum LeadingParts {
    /// A part of the take, in its samples, and what was heard there, if anything.
    struct Part {
        let range: Range<Int>
        let heard: LeadingEarSource.Part?
    }

    /// - Parameters:
    ///   - stretches: how the first one read the take, each with its parts.
    ///   - first: the first one's words, with the times of the take.
    ///   - keeping: those of them that must stand.
    ///   - spelled: how the person writes a word.
    /// - Returns: nothing where the first one's words stand everywhere.
    static func write(
        _ stretches: [[Part]], first: [ASRResult.Word], keeping: Set<Int>, spelled: (String) -> String = { $0 }
    ) -> LeadingEar.Outcome? {
        var words: [ASRResult.Word] = [], next = 0, reasons: [LeadingEar.Reason] = [], leftOut = 0
        var previousLed = false
        /// The first one has the word on both sides of the boundary, and the second
        /// one no more often on its own side: it was said that often.
        func isSaidTwice(_ part: ArraySlice<ASRResult.Word>, at boundary: Int, led: Bool) -> Bool {
            guard let key = part.first.map({ LeadingEar.letters(of: $0.text) }) else { return false }
            func count(_ words: some Sequence<ASRResult.Word>) -> Int {
                words.prefix { LeadingEar.letters(of: $0.text) == key }.count
            }
            let before = count(first[..<boundary].reversed()), after = count(first[boundary...])
            return before > 0 && after > 0 && (led ? count(part) <= after : count(words.reversed()) <= before)
        }
        func append(_ part: ArraySlice<ASRResult.Word>, at boundary: Int, led: Bool = false) {
            guard let head = part.first else { return }
            defer { previousLed = led }
            if previousLed != led, !isSaidTwice(part, at: boundary, led: led), let tail = words.last {
                // Keep the primary word where the helper stopped mid-word.
                if led, head.isEcho(of: tail, own: boundary < first.count ? first[boundary] : nil) {
                    words += part.dropFirst()
                    return
                }
                if !led, tail.isEcho(of: head, own: boundary > 0 ? first[boundary - 1] : nil) { words.removeLast() }
            }
            words += part
        }
        for run in stretches.flatMap(runs).flatMap({ single($0, first) }) {
            guard let begin = run.first?.range.lowerBound, let end = run.last?.range.upperBound else { continue }
            let from = first[next...].firstIndex { $0.middle >= begin } ?? first.count
            let to = first[from...].firstIndex { $0.middle >= end } ?? first.count
            append(first[next..<from], at: next)
            next = to
            let mine = Array(first[from..<to]).shifted(by: -begin)
            guard LeadingEar.isFor(mine), !MixedEar.isMixed(mine) else {
                append(first[from..<to], at: from)
                continue
            }
            let second = LeadingEar.prepared(
                pieces(of: run, from: begin, first: mine).map { piece in
                    piece.map {
                        .init(text: spelled($0.text), start: $0.start, end: $0.end, confidence: $0.confidence)
                    }
                },
                by: mine, keeping: Set(keeping.filter((from..<to).contains).map { $0 - from })
            )
            // No older rule has written anything here that could stay in a quiet
            // place, so the second one leads there, too.
            let outcome = LeadingEar.write(second: second, first: mine, lock: lock(of: run), today: "", todaysWords: [])
            reasons.append(outcome.reason)
            let led = [.led, .repaired, .stranger].contains(outcome.reason)
            leftOut += outcome.numbersLeftOut
            append(led ? outcome.words.shifted(by: begin)[...] : first[from..<to], at: from, led: led)
        }
        append(first[next...], at: next)
        guard let reason = [.led, .repaired, .stranger].first(where: reasons.contains) else { return nil }
        return .init(
            text: words.map(\.text).filter { !$0.isEmpty }.joined(separator: " "), words: words, reason: reason,
            numbersLeftOut: leftOut
        )
    }

    /// The parts that were read, as far as they follow one another.
    private static func runs(_ stretch: [Part]) -> [[Part]] {
        stretch.split { $0.heard == nil }.map(Array.init)
    }

    /// One by one where the first one has written two languages, so that a few
    /// foreign words don't keep a whole minute without pauses from being read.
    private static func single(_ run: [Part], _ first: [ASRResult.Word]) -> [[Part]] {
        guard run.count > 1, let begin = run.first?.range.lowerBound, let end = run.last?.range.upperBound,
              MixedEar.isMixed(first.within(begin..<end)) else { return [run] }
        return run.map { [$0] }
    }

    /// What was heard in all of them, in the times of the first one.
    private static func pieces(of run: [Part], from begin: Int, first: [ASRResult.Word]) -> [[ASRResult.Word]] {
        run.reduce(into: []) { pieces, part in
            var heard = (part.heard?.pieces ?? []).map { $0.shifted(by: part.range.lowerBound - begin) }
            guard !heard.isEmpty else { return }
            let seam = part.range.lowerBound - begin
            let before = pieces.popLast() ?? []
            heard[0] = joined(before, heard[0], at: seam, first: first)
            pieces += heard
        }
    }

    /// Pair all shared words in order before picking a place to switch. A single
    /// close match can pair the second "да" with the first one, or vice versa.
    private static func joined(
        _ one: [ASRResult.Word], _ other: [ASRResult.Word], at seam: Int, first: [ASRResult.Word]
    ) -> [ASRResult.Word] {
        guard seam > 0 else { return other.filter { $0.middle >= seam } }
        let end = Double(seam) / 16_000
        guard let next = other.first, next.start < end else { return one + other }
        let start = seam - LeadingEarSource.overlap
        let middle = seam - LeadingEarSource.overlap / 2
        func original() -> [ASRResult.Word] {
            var before = one.filter { $0.middle < start }, after = other.filter { $0.middle >= seam }
            let between = first.filter { (start..<seam).contains($0.middle) }
            if let last = before.last, let next = between.first,
               last.isEcho(of: next, own: first.last { $0.middle < start }) { before.removeLast() }
            if let next = after.first, let last = between.last,
               next.isEcho(of: last, own: first.first { $0.middle >= seam }) { after.removeFirst() }
            return before.followed(by: between).followed(by: after)
        }

        let left = one.indices.filter { one[$0].middle >= start }.map {
            (index: $0, key: LeadingEar.letters(of: one[$0].text))
        }
        // The last part may have begun long before the seam.
        let right = other.indices.prefix { other[$0].start < end }.filter { other[$0].middle >= start - 4_800 }.map {
            (index: $0, key: LeadingEar.letters(of: other[$0].text))
        }
        let shared = Set(left.map(\.key)).intersection(right.map(\.key)).subtracting([[]])
        let outgoing = left.filter { shared.contains($0.key) }
        let incoming = right.filter { shared.contains($0.key) }
        guard outgoing.count == incoming.count else { return original() }
        var cut: (left: Int, right: Int)?
        for (a, b) in zip(outgoing, incoming) {
            guard a.key == b.key, abs(one[a.index].middle - other[b.index].middle) < 4_800 else { return original() }
            if let cut, abs(one[cut.left].middle - middle) <= abs(one[a.index].middle - middle) { continue }
            cut = (a.index, b.index)
        }
        let joined: [ASRResult.Word]
        if let cut {
            joined = Array(one[...cut.left] + other[(cut.right + 1)...])
        } else {
            guard next.middle < seam else { return one + other }
            joined = one.filter { $0.middle < middle }.followed(by: other.filter { $0.middle >= middle })
        }
        // LeadingEar orders words by start. Never let that reverse the seam.
        guard zip(joined, joined.dropFirst()).allSatisfy({ $0.start <= $1.start && $0.middle <= $1.middle })
        else { return original() }
        return joined
    }

    /// The Lock's numbers for all of them, one row for every 80 ms of the whole.
    private static func lock(of run: [Part]) -> [Float] {
        let step = LeadingEarSource.step
        guard run.count > 1, let begin = run.first?.range.lowerBound, let end = run.last?.range.upperBound else {
            return run.first?.heard?.lock ?? []
        }
        var part = 0
        return stride(from: begin, to: end, by: step).flatMap { row -> ArraySlice<Float> in
            let middle = min(row + step / 2, end - 1)
            while part < run.count - 1, middle >= run[part].range.upperBound { part += 1 }
            let numbers = run[part].heard?.lock ?? [], rows = numbers.count / 4
            guard rows > 0 else { return [0, 0, -5, 0] }
            let there = min(max(0, middle - run[part].range.lowerBound) / step, rows - 1)
            return numbers[4 * there..<4 * there + 4]
        }
    }
}

extension ASRResult.Word {
    /// Where the word is, in samples.
    fileprivate var middle: Int { Int((start + end) * 8_000) }
}

extension Array where Element == ASRResult.Word {
    /// The same words, so many samples later.
    func shifted(by samples: Int) -> Self {
        guard samples != 0 else { return self }
        let time = Double(samples) / 16_000
        return map { .init(text: $0.text, start: $0.start + time, end: $0.end + time, confidence: $0.confidence) }
    }

    /// Those in a part of the sound, with the times of that part.
    func within(_ part: Range<Int>) -> Self {
        filter { part.contains($0.middle) }.shifted(by: -part.lowerBound)
    }
}

extension [ASRResult.Word] {
    /// These words and then `next`, where both may have heard the word between
    /// them, each a little earlier or later. The same moment holds one word: of
    /// two that share more than half of the shorter one, or are alike and share
    /// anything, the second stands. It has heard what comes after.
    func followed(by next: [ASRResult.Word]) -> [ASRResult.Word] {
        var before = self
        while let one = before.last, let other = next.first {
            let shared = Swift.min(one.end, other.end) - Swift.max(one.start, other.start)
            let shorter = Swift.min(one.end - one.start, other.end - other.start)
            let isAlike = LeadingEar.letters(of: one.text) == LeadingEar.letters(of: other.text)
            guard shared > (isAlike ? 0.001 : Swift.max(shorter / 2, 0.02)) else { break }
            before.removeLast()
        }
        return before + next
    }
}

private extension ASRResult.Word {
    /// Whether this is the first one's word from beyond a cut, heard a little
    /// earlier or later: it is the same word and lies nearer to that one than to
    /// the first one's word on its `own` side.
    func isEcho(of other: Self, own: Self?) -> Bool {
        let away = abs(middle - other.middle), key = LeadingEar.letters(of: text)
        return !key.isEmpty && key == LeadingEar.letters(of: other.text)
            && away < 4_800 && away < own.map { abs(middle - $0.middle) } ?? .max
    }
}
