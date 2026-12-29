import Foundation

/// Which sentences teach the lip reader, and which only test it.
public enum LipLessonChooser {
    /// One sentence in this many is kept for the exam.
    public static let oneIn: UInt64 = 5
    /// Pictures a second.
    public static let rate = 25.0
    /// Minutes that a lesson takes, the exam among them. 1 minute helped 8 of 10
    /// people, but its exam kept only 4 of the lessons; 5 minutes brought twice
    /// as much, 15 half as much again. More was not tried.
    public static let least = 2.0, most = 15.0
    /// Enough where every line was shown (`LipSitting`), for who reads fast: the lines are counted there.
    /// One film with a minute and a half of reading aloud taught as well as twice as much.
    public static let leastShown = 0.75
    /// The exam has to hold so many sentences.
    public static let leastTests = 4
    /// A piece is 2 to 12 seconds long, as in the lessons that were measured.
    static let shortest = 50, longest = 300
    /// So many pictures without a word are a pause.
    static let pause = 8
    /// How far a piece reaches into the pauses beside it: the lips move before the voice does.
    static let margin = 6

    /// A stretch of a dictation from pause to pause.
    public struct Piece: Equatable, Sendable {
        public let take: Int
        public let pictures: Range<Int>
        /// The words as the reader writes them: small letters, without marks.
        public let words: [String]

        public var seconds: Double { Double(pictures.count) / LipLessonChooser.rate }

        public init(take: Int, pictures: Range<Int>, words: [String]) {
            (self.take, self.pictures, self.words) = (take, pictures, words)
        }
    }

    /// A word as the reader writes it, or nil if it can't write it as it was said: a number, a sign, a letter that isn't English.
    static func written(_ word: some StringProtocol) -> String? {
        var out = ""
        for letter in word.lowercased().unicodeScalars {
            switch letter {
            case "a"..."z": out.unicodeScalars.append(letter)
            case "'", "\u{2018}", "\u{2019}": out += "'"
            case ".", ",", "!", "?", ":", ";", "\"", "\u{201C}", "\u{201D}", "\u{2026}", "(", ")": continue
            default: return nil
            }
        }
        return out.trimmingCharacters(in: ["'"])
    }

    /// Cuts a dictation at its pauses and leaves out what can't teach.
    /// - Parameter times: the pictures in which each word of `said` was said.
    public static func pieces(take: Int, said: String, times: [Range<Int>], pictures: Int) -> [Piece] {
        let words = said.split(whereSeparator: \.isWhitespace)
        // A text that was changed since then has other words than the times.
        guard words.count == times.count, let last = times.indices.last else { return [] }
        var out: [Piece] = [], from = 0
        // Two sentences share the pause between them, but not one picture of it: one may teach and the other test.
        func close(_ to: Int) {
            let start = max(from == 0 ? 0 : (times[from - 1].upperBound + times[from].lowerBound) / 2, times[from].lowerBound - margin)
            let end = min(to == last ? pictures : (times[to].upperBound + times[to + 1].lowerBound) / 2, times[to].upperBound + margin)
            if start < end, let words = teaching(words[from...to], pictures: end - start) {
                out.append(Piece(take: take, pictures: start..<end, words: words))
            }
            from = to + 1
        }
        for index in times.indices where index >= from {
            if index == last { close(index); break }
            let gap = times[index + 1].lowerBound - times[index].upperBound, long = times[index].upperBound - times[from].lowerBound
            if gap >= pause, long >= shortest {
                close(index)
            } else if times[index + 1].upperBound - times[from].lowerBound > longest {
                // No pause in 12 seconds: at the widest gap of the later half.
                let later = (from...index).filter { times[$0].upperBound - times[from].lowerBound >= longest / 2 }
                close(later.max { times[$0 + 1].lowerBound - times[$0].upperBound < times[$1 + 1].lowerBound - times[$1].upperBound } ?? index)
            }
        }
        // What was opened by a cut in the middle and not yet closed.
        while from <= last { close(last) }
        return out
    }

    /// Words a second that somebody can say. More: a part of the sentence isn't in the film.
    public static let speeds = 1...5.5

    /// 3 words or more in letters that the reader knows, at a speed that somebody can say.
    private static func teaching(_ words: ArraySlice<Substring>, pictures: Int) -> [String]? {
        guard pictures >= shortest else { return nil }
        var out: [String] = []
        for word in words {
            guard let word = written(word) else { return nil }
            if !word.isEmpty { out.append(word) }
        }
        let speed = Double(out.count) * rate / Double(pictures)
        return out.count >= 3 && speeds.contains(speed) ? out : nil
    }

    /// Whether a piece only tests. It follows from the dictation's name and the piece's place alone, so a
    /// piece never moves from one side to the other and no part is ever tested on what taught it.
    static func onlyTests(id: String, from picture: Int) -> Bool {
        var mark: UInt64 = 14_695_981_039_346_656_037
        for byte in id.utf8 { mark = (mark ^ UInt64(byte)) &* 1_099_511_628_211 }
        var mix = SplitMix(seed: mark &+ UInt64(picture))
        return mix.next() % oneIn == 0
    }

    /// How many minutes it takes, when so many weren't enough. Mostly `least`; if only the exam was too small, a little more.
    public static func needed(_ found: Double) -> Double { max(least, found + 0.5) }

    /// The newest dictations first, until `most` minutes are full.
    /// - Returns: nil for `lessons` and `tests` if it isn't enough; `minutes` were found then.
    public static func choose(
        _ takes: [LipLessonTake], pieces: (Int) -> [Piece]
    ) -> (minutes: Double, chosen: (lessons: [Piece], tests: [Piece])?) {
        var lessons: [Piece] = [], tests: [Piece] = [], seconds = 0.0
        for index in takes.indices.sorted(by: { (takes[$0].date, takes[$0].id) > (takes[$1].date, takes[$1].id) }) {
            guard seconds < most * 60 else { break }
            for piece in pieces(index) where seconds < most * 60 {
                seconds += piece.seconds
                if takes[index].onlyTests ?? onlyTests(id: takes[index].id, from: piece.pictures.lowerBound) { tests.append(piece) } else { lessons.append(piece) }
            }
        }
        let enough = takes.allSatisfy { $0.onlyTests != nil } ? leastShown : least
        guard seconds >= enough * 60, tests.count >= leastTests, !lessons.isEmpty else { return (seconds / 60, nil) }
        return (seconds / 60, (lessons, tests))
    }
}
