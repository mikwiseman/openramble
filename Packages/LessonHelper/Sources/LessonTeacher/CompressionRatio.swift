/// How many times smaller zlib would make a text. Text that repeats itself packs well.
///
/// Counted, not packed: zlib has no Swift module that every machine here knows, and
/// the helper may not load libraries by name (scripts/check-network-surface.sh). The
/// steps are zlib's own at its usual level 6, so the size is right to the byte.
func compressionRatio(_ text: String) -> Double {
    let bytes = Array(text.utf8)
    return Double(bytes.count) / Double(PackedSize(of: bytes).bytes)
}

struct PackedSize {
    let bytes: Int

    init(of text: [UInt8]) {
        var words = Counts(count: 286), distances = Counts(count: 30)
        // How the text ends.
        words.add(256, extra: 0)
        for step in Self.steps(text) {
            switch step {
            case .letter(let byte): words.add(Int(byte), extra: 0)
            case .again(let length, let distance):
                let (code, extra) = length == 258 ? (28, 0) : Self.code(length - 3, small: 8)
                words.add(257 + code, extra: extra)
                let (far, more) = Self.code(distance - 1, small: 4)
                distances.add(far, extra: more)
            }
        }
        // Either with the code every zlib knows, or with one made for this text and written before it.
        let known = words.bits { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 } + distances.bits { _ in 5 }
        let own = words.codeLengths(longest: 15), ownFar = distances.codeLengths(longest: 15)
        var made = words.bits { own[$0] } + distances.bits { ownFar[$0] }
        var table = Counts(count: 19)
        for lengths in [own, ownFar] { Self.describe(lengths, in: &table) }
        let tableLengths = table.codeLengths(longest: 7)
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        let last = max(3, order.lastIndex { tableLengths.indices.contains($0) && tableLengths[$0] > 0 } ?? 3)
        made += table.bits { tableLengths[$0] } + 3 * (last + 1) + 14
        let best = (min(known, made) + 3 + 7) / 8
        // Text that does not pack goes in as it is. Two bytes before everything, four after it.
        bytes = 6 + (text.count + 4 <= best ? text.count + 5 : best)
    }

    // MARK: What was there before

    private enum Step {
        case letter(UInt8)
        case again(length: Int, distance: Int)
    }

    /// Letters, and stretches that were there before. A stretch waits for one letter, in
    /// case a longer one begins there.
    private static func steps(_ text: [UInt8]) -> [Step] {
        var steps: [Step] = [], places: [Int: [Int]] = [:]
        func key(_ at: Int) -> Int? {
            at + 3 <= text.count ? Int(text[at]) << 16 | Int(text[at + 1]) << 8 | Int(text[at + 2]) : nil
        }
        var at = 0, best = (length: 2, start: 0), waiting = false
        while at < text.count {
            let before = best
            best.length = 2
            if let key = key(at) {
                // zlib takes place 0 for "nowhere".
                let known = places[key, default: []].reversed().prefix { $0 > 0 }
                if before.length < 16, !known.isEmpty {
                    best = longest(text, at, among: known.prefix(before.length >= 8 ? 32 : 128), over: before)
                    if best.length == 3, at - best.start > 4096 { best.length = 2 }
                }
                places[key, default: []].append(at)
            }
            if before.length >= 3, best.length <= before.length {
                steps.append(.again(length: before.length, distance: at - 1 - before.start))
                let end = at - 1 + before.length
                for skipped in (at + 1)..<max(end, at + 1) {
                    if let key = key(skipped) { places[key, default: []].append(skipped) }
                }
                (at, best.length, waiting) = (end, 2, false)
            } else {
                if waiting { steps.append(.letter(text[at - 1])) }
                waiting = true
                at += 1
            }
        }
        if waiting { steps.append(.letter(text[at - 1])) }
        return steps
    }

    private static func longest(
        _ text: [UInt8], _ at: Int, among places: some Sequence<Int>, over before: (length: Int, start: Int)
    ) -> (length: Int, start: Int) {
        let left = min(258, text.count - at)
        var best = before
        for start in places {
            var length = 0
            while length < left, text[start + length] == text[at + length] { length += 1 }
            if length > best.length { best = (length, start) }
            if best.length >= min(128, left) { break }
        }
        return (min(best.length, left), best.start)
    }

    /// Large numbers share a code, and extra bits tell them apart.
    private static func code(_ value: Int, small: Int) -> (code: Int, extra: Int) {
        guard value >= small else { return (value, 0) }
        let half = small / 2, extra = (Int.bitWidth - 1 - value.leadingZeroBitCount) - half.trailingZeroBitCount
        return (extra * half + value >> extra, extra)
    }

    /// The lengths of a code as zlib writes them down: runs of the same length are counted.
    private static func describe(_ lengths: [Int], in table: inout Counts) {
        var at = 0, last = -1
        while at < lengths.count {
            let length = lengths[at], most = length == 0 ? 138 : length == last ? 6 : 7
            var run = 1
            while run < most, at + run < lengths.count, lengths[at + run] == length { run += 1 }
            if run < (length == 0 || length == last ? 3 : 4) {
                for _ in 0..<run { table.add(length, extra: 0) }
            } else if length == 0 {
                table.add(run <= 10 ? 17 : 18, extra: run <= 10 ? 3 : 7)
            } else {
                if length != last { table.add(length, extra: 0) }
                table.add(16, extra: 2)
            }
            (at, last) = (at + run, length)
        }
    }
}

/// How often each symbol comes, and the code that makes the frequent ones short.
private struct Counts {
    private var counts: [Int]
    private var extra = 0

    init(count: Int) { counts = [Int](repeating: 0, count: count) }

    mutating func add(_ symbol: Int, extra bits: Int) {
        counts[symbol] += 1
        extra += bits
    }

    func bits(_ length: (Int) -> Int) -> Int {
        counts.indices.reduce(extra) { counts[$1] == 0 ? $0 : $0 + counts[$1] * length($1) }
    }

    /// Bits for each symbol up to the last one used (Huffman's code, with zlib's choice
    /// between equals, which changes how the lengths themselves are written down).
    func codeLengths(longest: Int) -> [Int] {
        var weights = counts, used = counts.indices.filter { counts[$0] > 0 }
        // There are always two symbols.
        while used.count < 2 {
            let spare = (used.last ?? -1) < 2 ? (used.last ?? -1) + 1 : 0
            weights[spare] = 1
            used.append(spare)
        }
        let size = used.max()! + 1
        var depths = [Int](repeating: 0, count: weights.count), parents: [Int: Int] = [:], heap = [0] + used
        func sink(_ from: Int) {
            func isLess(_ a: Int, _ b: Int) -> Bool { (weights[a], depths[a]) <= (weights[b], depths[b]) }
            var at = from
            let moving = heap[at]
            while at * 2 < heap.count {
                var child = at * 2
                if child + 1 < heap.count, isLess(heap[child + 1], heap[child]) { child += 1 }
                if isLess(moving, heap[child]) { break }
                heap[at] = heap[child]
                at = child
            }
            heap[at] = moving
        }
        for at in stride(from: used.count / 2, through: 1, by: -1) { sink(at) }
        var taken: [Int] = []
        while heap.count > 2 {
            let first = heap[1], rest = heap.removeLast()
            heap[1] = rest
            sink(1)
            let second = heap[1], node = weights.count
            taken += [first, second]
            weights.append(weights[first] + weights[second])
            depths.append(max(depths[first], depths[second]) + 1)
            (parents[first], parents[second]) = (node, node)
            heap[1] = node
            sink(1)
        }
        var lengths = [Int](repeating: 0, count: weights.count), perLength = [Int](repeating: 0, count: longest + 1)
        var tooLong = 0
        for node in taken.reversed() {
            lengths[node] = lengths[parents[node]!] + 1
            if lengths[node] > longest { (lengths[node], tooLong) = (longest, tooLong + 1) }
            if node < counts.count { perLength[lengths[node]] += 1 }
        }
        if tooLong > 0 {
            while tooLong > 0 {
                let shorter = perLength[..<longest].lastIndex { $0 > 0 }!
                perLength[shorter] -= 1
                perLength[shorter + 1] += 2
                perLength[longest] -= 1
                tooLong -= 2
            }
            var leaves = taken.filter { $0 < counts.count }[...]
            for length in stride(from: longest, to: 0, by: -1) {
                for _ in 0..<perLength[length] { lengths[leaves.removeFirst()] = length }
            }
        }
        return Array(lengths[..<size])
    }
}
