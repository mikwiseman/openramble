import Foundation

/// A whisper that is longer than the lip reader reads at once, cut where it is quietest.
///
/// The reader learned on films of a few seconds. On 20 films of 24 s, read alone, it had 39
/// wrong words of 100 in stretches of at most 11 s and 41 in those of 6 s, as in films of 3 s;
/// over the whole length its search never comes to an end.
public enum LipStretches {
    /// Seconds that are read at once. The cut lies in their later half.
    static let longest = 11.0
    /// How long the quiet lasts that is looked for, and how finely.
    private static let step = 0.04, window = 5

    /// One of them, in pictures of the film and in seconds of the sound.
    public struct Stretch: Sendable, Equatable {
        public let pictures: Range<Int>
        /// Where in the sound the next one begins.
        public let end: Double

        public init(pictures: Range<Int>, end: Double) {
            (self.pictures, self.end) = (pictures, end)
        }
    }

    /// A word that an ear heard, and the second in which its middle lies.
    struct Heard: Sendable, Equatable {
        let text: String
        let middle: Double
        /// Voice 5.1 heard it then. Every other time is a guess.
        var isSure = false
    }

    /// The seconds at which a take is cut. None for one that can be read at once.
    static func cuts(of samples: [Float], sampleRate: Int = 16_000) -> [Double] {
        let seconds = Double(samples.count) / Double(sampleRate), size = Int(step * Double(sampleRate))
        guard seconds > LipReadingPolicy.longestTakeSeconds else { return [] }
        let loud = stride(from: 0, to: samples.count, by: size).map { start in
            samples[start..<min(start + size, samples.count)].reduce(0) { $0 + Double($1) * Double($1) }
        }
        func loudness(around index: Int) -> Double {
            loud[max(0, index - window / 2)...min(loud.count - 1, index + window / 2)].reduce(0, +)
        }
        var cuts: [Double] = [], from = 0
        let most = Int(longest / step)
        while loud.count - from > most {
            // What is left behind the cut is long enough to be read.
            let last = min(from + most, loud.count - most / 4)
            let quietest = (from + most / 2..<last).min { loudness(around: $0) < loudness(around: $1) } ?? last
            cuts.append((Double(quietest) + 0.5) * step)
            from = quietest
        }
        return cuts
    }

    /// The film between these cuts. A stretch in which the mouth wasn't seen for half of the time
    /// has no pictures: the lips say nothing there.
    /// - Parameter start: where the sound starts, on the clock of the pictures.
    static func stretches(
        of crops: LipCropSequence, soundFrom start: Double, lasting seconds: Double, cutAt cuts: [Double]
    ) -> [Stretch] {
        var stretches: [Stretch] = [], from = 0, begin = 0.0
        for end in cuts + [seconds] {
            let picture = end == seconds ? crops.frameCount : min(
                crops.frameCount, max(from, Int(((start + end - crops.firstFrameTimestamp) * LipCropSequence.targetFPS).rounded()))
            )
            let seen = Double(crops.faceSeen[from..<picture].count { $0 })
            let isSeen = seen >= LipFilm.isEnough * (end - begin) * LipCropSequence.targetFPS
            stretches.append(Stretch(pictures: from..<(isSeen ? picture : from), end: end))
            (from, begin) = (picture, end)
        }
        return stretches
    }

    /// The words of `text`, each with its second.
    ///
    /// All ears are cut between the same two words, else one at a cut could be in two stretches,
    /// or in none. So a word that `heard` has too is said when it was heard there. The others lie
    /// between them, at their own seconds, or evenly where nobody knows those.
    static func timed(_ text: String, own: [Heard] = [], beside heard: [Heard], lasting seconds: Double) -> [Heard] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let middles = own.count == words.count ? own.map(\.middle) : nil
        let steps = SecondEar.steps(from: heard.map { LipTeam.letters($0.text) }, to: words.map { LipTeam.letters($0) })
        var timed: [Heard] = []
        for step in steps {
            let from = step.old.lowerBound == 0 ? 0 : heard[step.old.lowerBound - 1].middle
            let to = step.old.upperBound == heard.count ? seconds : heard[step.old.upperBound].middle
            for (offset, word) in step.new.enumerated() {
                let evenly = from + (to - from) * Double(offset + 1) / Double(step.new.count + 1)
                let middle = step.same ? heard[step.old.lowerBound + offset].middle : min(max(middles?[word] ?? evenly, from), to)
                let isSure = step.same && heard[step.old.lowerBound + offset].isSure
                timed.append(Heard(text: words[word], middle: middle, isSure: isSure))
            }
        }
        return zip(timed, rising(timed.map(\.middle))).map { Heard(text: $0.text, middle: $1, isSure: $0.isSure) }
    }

    /// The same seconds, none earlier than the one before it. The English model only guesses when it heard a
    /// word, now and then by seconds, and a word that jumps would be cut out of its sentence. So those that
    /// contradict each other all get the middle one of them.
    static func rising(_ seconds: [Double]) -> [Double] {
        var blocks: [(all: [Double], middle: Double)] = []
        for second in seconds {
            var block = [second]
            while let last = blocks.last, last.middle > block[(block.count - 1) / 2] {
                block = (blocks.removeLast().all + block).sorted()
            }
            blocks.append((block, block[(block.count - 1) / 2]))
        }
        return blocks.flatMap { Array(repeating: $0.middle, count: $0.all.count) }
    }

    /// What was said in each stretch.
    static func split(_ words: [Heard], at cuts: [Double]) -> [String] {
        zip([-Double.infinity] + cuts, cuts + [.infinity]).map { from, to in
            words.filter { from < $0.middle && $0.middle <= to }.map(\.text).joined(separator: " ")
        }
    }

    /// The same where nobody knows well when a word was said: the lips do, because what they said in a stretch
    /// was said in that stretch. So the sentence is cut where its parts resemble theirs most (`Price`).
    static func split(_ words: [Heard], at cuts: [Double], like lips: [String]) -> [String] {
        guard lips.count == cuts.count + 1, !words.isEmpty else { return split(words, at: cuts) }
        let letters = words.map { LipTeam.letters($0.text) }, all = letters.flatMap { $0 }
        // Before which letter each word begins. Behind the last one everything is over.
        let begins = letters.reduce(into: [0]) { $0.append($0.last! + $1.count) }
        /// What it costs to cut before the word at `index`.
        func price(_ index: Int, _ cut: Double) -> Double {
            let early = index > 0 ? words[index - 1].middle - cut : 0, late = index < words.count ? cut - words[index].middle : 0
            let isBetween = index > 0 && index < words.count && words[index - 1].text.last.map { !".,;:!?\u{2026}".contains($0) } == true
            func second(_ word: Int) -> Double { words[word].isSure ? Price.sureSecond : Price.second }
            return max(early > 0 ? early * second(index - 1) : 0, late > 0 ? late * second(index) : 0) + (isBetween ? Price.inTheMiddle : 0)
        }
        var row = [Double](repeating: .infinity, count: all.count + 1)
        row[0] = 0
        /// For each stretch, with which letter it begins if it ends before a given one, and the word there.
        var origins: [[Int]] = [], chosen: [[Int: Int]] = []
        for (number, said) in lips.enumerated() {
            let said = LipTeam.letters(said), more = said.isEmpty ? Price.unseenLetter : 1
            var from = Array(row.indices)
            for index in row.indices.dropFirst() where row[index - 1] + more < row[index] {
                (row[index], from[index]) = (row[index - 1] + more, from[index - 1])
            }
            for letter in said {
                var corner = (row[0], from[0])
                row[0] += 1
                for index in all.indices {
                    var best = (corner.0 + (all[index] == letter ? 0 : 1), corner.1)
                    corner = (row[index + 1], from[index + 1])
                    if corner.0 + 1 < best.0 { best = (corner.0 + 1, corner.1) }
                    if row[index] + 1 < best.0 { best = (row[index] + 1, from[index]) }
                    (row[index + 1], from[index + 1]) = best
                }
            }
            origins.append(from)
            guard number < cuts.count else { break }
            var next = [Double](repeating: .infinity, count: row.count), word: [Int: Int] = [:]
            for (index, begin) in begins.enumerated() {
                let cost = row[begin] + price(index, cuts[number])
                if cost < next[begin] { (next[begin], word[begin]) = (cost, index) }
            }
            row = next
            chosen.append(word)
        }
        var parts: [String] = [], letter = all.count, end = words.count
        for number in lips.indices.reversed() {
            letter = origins[number][letter]
            let start = number == 0 ? 0 : chosen[number - 1][letter] ?? 0
            parts.append(words[min(start, end)..<end].map(\.text).joined(separator: " "))
            end = min(start, end)
        }
        return parts.reversed()
    }

    /// What such a cut costs, in wrong letters.
    private enum Price {
        /// For each second that a word is away from its stretch, where its time was heard and where it is a guess.
        static let sureSecond = 10.0, second = 3.0
        /// Between two words without a mark: the film is cut in a pause.
        static let inTheMiddle = 2.0
        /// A letter in a stretch in which nobody saw the mouth.
        static let unseenLetter = 0.6
    }

    /// The chances of the words of a whole sentence and of its end, for each of its stretches. The end
    /// belongs to the last one. Nil where they are not the chances of these words.
    static func split(_ chances: [Double], as parts: [String]) -> [[Double]]? {
        let counts = parts.map { $0.split(whereSeparator: \.isWhitespace).count }, words = counts.reduce(0, +)
        guard !chances.isEmpty, let last = counts.lastIndex(where: { $0 > 0 }) else { return parts.map { _ in [] } }
        guard chances.count == words + 1 else { return nil }
        var from = 0
        return counts.indices.map { index in
            defer { from += counts[index] }
            return Array(chances[from..<(from + counts[index] + (index == last ? 1 : 0))])
        }
    }

    /// The same sentence as it is written, with its capitals and marks.
    static func split(_ written: String, as parts: [String]) -> [String]? {
        let words = written.split(whereSeparator: \.isWhitespace)
        let counts = parts.map { $0.split(whereSeparator: \.isWhitespace).count }
        guard words.count == counts.reduce(0, +) else { return nil }
        var from = 0
        return counts.map { count in
            defer { from += count }
            return words[from..<(from + count)].joined(separator: " ")
        }
    }
}
