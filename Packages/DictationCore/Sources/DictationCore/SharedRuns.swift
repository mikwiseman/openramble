/// The runs of words two texts share: the longest one, then the same again on
/// either side of it.
///
/// A take can say the same words thousands of times. Laying every copy beside
/// every other one costs the square of its length, and that for each run that
/// is found. Here the length of the longest run is searched by halves, and one
/// walk takes all runs of that length: what is left between them has only
/// shorter ones.
struct SharedRuns {
    /// A run: where it starts in the old list, where in the new one, how many words.
    struct Run: Equatable {
        let old: Int
        let new: Int
        let count: Int
    }

    /// Of several runs of one length the earliest in the old list comes first,
    /// and for that one the earliest place in the new list. In no order.
    static func find<Word: Hashable>(from old: [Word], to new: [Word]) -> [Run] {
        var numbers: [Word: UInt64] = [:]
        func numbered(_ words: [Word]) -> Words {
            Words(words.map { word in
                if let known = numbers[word] { return known }
                let next = UInt64(numbers.count + 1)
                numbers[word] = next
                return next
            })
        }
        var search = SharedRuns(old: numbered(old), new: numbered(new))
        return search.runs()
    }

    private let old, new: Words
    private var places = Places()

    private init(old: Words, new: Words) { (self.old, self.new) = (old, new) }

    private mutating func runs() -> [Run] {
        var runs: [Run] = []
        var open = [(left: old.numbers.indices, right: new.numbers.indices, limit: Int.max)]
        while let (left, right, limit) = open.popLast() {
            let count = longest(in: left, right, atMost: limit)
            guard count > 0 else { continue }
            places.fill(new, right, count: count)
            var oldStart = left.lowerBound, newStart = right.lowerBound, at = left.lowerBound
            while at + count <= left.upperBound {
                guard let found = places.first(of: old, at: at, in: new, from: newStart) else {
                    at += 1
                    continue
                }
                runs.append(Run(old: at, new: found, count: count))
                open.append((oldStart..<at, newStart..<found, count - 1))
                at += count
                (oldStart, newStart) = (at, found + count)
            }
            open.append((oldStart..<left.upperBound, newStart..<right.upperBound, count - 1))
        }
        return runs
    }

    /// How many words the longest run has, at most `limit`.
    private mutating func longest(in left: Range<Int>, _ right: Range<Int>, atMost limit: Int) -> Int {
        var least = 0, most = min(limit, left.count, right.count)
        while least < most {
            let count = least + (most - least + 1) / 2
            places.fill(new, right, count: count)
            var end: (old: Int, new: Int)?
            for at in left.lowerBound...(left.upperBound - count) {
                if let start = places.first(of: old, at: at, in: new, from: right.lowerBound) {
                    end = (at + count, start + count)
                    break
                }
            }
            guard var end else {
                most = count - 1
                continue
            }
            // It may go on.
            least = count
            while end.old < left.upperBound, end.new < right.upperBound, old.numbers[end.old] == new.numbers[end.new] {
                end = (end.old + 1, end.new + 1)
                least += 1
            }
        }
        return least
    }

    /// A text as numbers, one for each different word, and their sums, from
    /// which the sum of any stretch follows at once.
    private struct Words {
        static let base: UInt64 = 0x9E37_79B9_7F4A_7C15
        let numbers: [UInt64]
        let sums: [UInt64]

        init(_ numbers: [UInt64]) {
            self.numbers = numbers
            var sums: [UInt64] = [0]
            sums.reserveCapacity(numbers.count + 1)
            var sum: UInt64 = 0
            for number in numbers {
                let mixed = (number ^ (number << 29)) &* 0xBF58_476D_1CE4_E5B9
                sum = sum &* Self.base &+ (mixed ^ (mixed >> 32))
                sums.append(sum)
            }
            self.sums = sums
        }
    }

    /// Where each stretch of `count` words of the new list begins. Two stretches
    /// with one sum are nearly always the same words, and every find is compared.
    private struct Places {
        private static let empty = Int32.max, noMore = Int32.max - 1
        private var count = 0
        private var power: UInt64 = 1
        private var start = 0
        /// The sum, and its first place: open addressing, at most half full.
        private var slots: [(sum: UInt64, place: Int32)] = []
        /// The next place with the same sum.
        private var next: [Int32] = []

        mutating func fill(_ new: Words, _ right: Range<Int>, count: Int) {
            let places = right.count + 1 - count
            self.count = count
            power = (0..<count).reduce(1) { power, _ in power &* Words.base }
            start = right.lowerBound
            var size = 2
            while size < places * 2 { size *= 2 }
            slots.removeAll(keepingCapacity: true)
            slots.append(contentsOf: repeatElement((sum: UInt64(0), place: Self.empty), count: size))
            next.removeAll(keepingCapacity: true)
            next.append(contentsOf: repeatElement(Self.noMore, count: places))
            for place in (0..<places).reversed() {
                let sum = sum(of: new, at: right.lowerBound + place)
                let slot = slot(of: sum)
                if slots[slot].place != Self.empty { next[place] = slots[slot].place }
                slots[slot] = (sum, Int32(place))
            }
        }

        /// The first place from `from` on that has the words of `old` at `at`.
        /// `from` never goes back between two fills.
        mutating func first(of old: Words, at: Int, in new: Words, from: Int) -> Int? {
            let slot = slot(of: sum(of: old, at: at))
            var place = slots[slot].place
            guard place != Self.empty else { return nil }
            while place != Self.noMore, start + Int(place) < from { place = next[Int(place)] }
            slots[slot].place = place
            while place != Self.noMore {
                let found = start + Int(place)
                if (0..<count).allSatisfy({ old.numbers[at + $0] == new.numbers[found + $0] }) { return found }
                place = next[Int(place)]
            }
            return nil
        }

        private func sum(of words: Words, at: Int) -> UInt64 {
            words.sums[at + count] &- words.sums[at] &* power
        }

        private func slot(of sum: UInt64) -> Int {
            let mask = slots.count - 1
            var slot = Int((sum &* Words.base) >> 32) & mask
            while slots[slot].place != Self.empty, slots[slot].sum != sum { slot = (slot + 1) & mask }
            return slot
        }
    }
}
