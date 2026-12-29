import Foundation

/// A lesson of the lips at one sitting: lines stand on the screen one after another, and the person
/// holds the dictation key and reads each of them aloud.
///
/// Aloud, because only then Ramble can hear that these words were said and nobody else said them.
/// It helps whispers and lips without a sound, too. The camera is on while the key is held, as in
/// every dictation.
public struct LipSitting: Equatable, Sendable {
    /// So many lines make a lesson, its exam among them: a minute and a half of reading.
    public static let enough = 16
    /// Every fourth line that was heard teaches nothing and shows whether the others did.
    static let oneTests = 4
    /// Then the next line comes, and this one doesn't count.
    static let tries = 2

    /// What becomes of a line that was read.
    public enum Answer: Equatable, Sendable {
        /// It counts. `onlyTests` for the exam.
        case counts(onlyTests: Bool)
        /// The same line once more, please.
        case again
        case passedOver
    }

    let script: [String]
    private(set) var at = 0
    private var tried = 0
    /// How many lines count so far.
    public private(set) var done = 0

    /// - Parameter turn: how many sittings came before. The next one has other lines: a part
    ///   that already learned the lines of an exam would win it.
    public init(turn: Int) { script = Self.scripts[abs(turn % Self.scripts.count)] }

    /// The line to read now, or nil once it is enough or none is left.
    public var line: String? { done < Self.enough && at < script.count ? script[at] : nil }
    public var isEnough: Bool { done >= Self.enough }

    /// - Parameters:
    ///   - heard: what Ramble wrote.
    ///   - isSeen: whether the camera had this one face in the picture all along.
    public mutating func read(_ heard: String, isSeen: Bool) -> Answer {
        guard let line else { return .passedOver }
        guard isSeen, Self.isSaid(line, heard: heard) else {
            tried += 1
            guard tried >= Self.tries else { return .again }
            goOn()
            return .passedOver
        }
        done += 1
        goOn()
        return .counts(onlyTests: done.isMultiple(of: Self.oneTests))
    }

    private mutating func goOn() { (at, tried) = (at + 1, 0) }

    /// Whether these are the words of the line. One in eight may be heard wrong: wrong words
    /// beside right lips spoil a lesson, and nobody is heard without a mistake.
    static func isSaid(_ line: String, heard: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace).map { LipLessonChooser.written($0) ?? "?" }.filter { !$0.isEmpty }
        }
        let shown = words(line), heard = words(heard)
        guard !shown.isEmpty else { return false }
        var row = Array(0...heard.count)
        for (above, word) in shown.enumerated() {
            var corner = row[0]
            row[0] = above + 1
            for (left, other) in heard.enumerated() {
                let same = corner + (word == other ? 0 : 1)
                corner = row[left + 1]
                row[left + 1] = min(same, corner + 1, row[left] + 1)
            }
        }
        return row[heard.count] <= shown.count / 8
    }
}

extension EyeNumbers {
    /// The numbers of a line that was shown. Of its words only the first and the last have a time
    /// that is sure, because the others may have been heard wrong. They share the time evenly and
    /// leave no gap, which would be taken for a pause: a lesson of whole lines doesn't ask when.
    /// - Parameter pictures: those in which the line was said.
    public init(reader: UInt64, width: Int, shown text: String, said pictures: Range<Int>, numbers: [Float]) throws {
        let count = text.split(whereSeparator: \.isWhitespace).count
        func edge(_ index: Int) -> Int { pictures.lowerBound + pictures.count * index / max(count, 1) }
        try self.init(reader: reader, width: width, words: (0..<count).map { edge($0)..<edge($0 + 1) }, numbers: numbers)
    }
}

extension LipSitting {
    /// Everyday lines in letters that the reader can write, without a number: each long enough to
    /// teach and short enough for one piece. Four more than a lesson needs.
    static let scripts: [[String]] = [
        [
            "Could you send me the notes from this morning when you have a minute for it?",
            "I think we should move the meeting to Thursday because the room is taken on Monday.",
            "My brother found a small apartment with a big kitchen and a view of the river.",
            "Please check the last page once more before you give the whole thing to anybody.",
            "We were about to leave the house when the phone in the kitchen began to ring.",
            "The soup needs more pepper, a little fresh lemon and maybe a spoon of cream.",
            "Whoever finishes first can choose the film and make popcorn for all of us tonight.",
            "It was much warmer yesterday, so I left my jacket and my gloves at home.",
            "Let me know which version of the picture you like best and what we should change.",
            "There is a bakery on the corner that opens early and smells wonderful from far away.",
            "I would rather walk home through the park than wait so long for the next bus.",
            "Remind me to call the doctor before lunch and to pick up the package after work.",
            "The beginning works very well, but the part in the middle is much too long for me.",
            "She forgot her umbrella on the train and came back from the office completely wet.",
            "Put both boxes behind the door, please, and leave the key with the woman downstairs.",
            "Everybody at the table laughed when he told us how he fell into the fountain.",
            "If the weather stays like this, we can take the bikes and go to the beach.",
            "Give me a moment to think about what you just said before I give you an answer.",
            "The battery is almost empty, so I will write to you when I am back home.",
            "Thank you for helping me with those heavy bags, my back is much better already.",
        ],
        [
            "Would you mind opening the window for a few minutes while I make some coffee?",
            "The train leaves at noon, so we have plenty of time for a slow breakfast.",
            "I wrote a short answer to the bank and will show it to you before I send it.",
            "People often forget how quiet and beautiful this place is in the middle of winter.",
            "Please buy some bread, a bottle of milk and the cheese that your mother likes.",
            "The new keyboard feels better than the old one, but it makes a lot more noise.",
            "Before you save the file, look at the name again and move it to the right folder.",
            "Our neighbors are painting their fence bright blue and playing loud music in the garden.",
            "What if we begin with the part that matters most and leave the rest for later?",
            "I missed the beginning of the film, but my sister explained the whole story to me.",
            "Write down the address for me, because I will never remember the name of that street.",
            "They promised to bring everything back by Friday, and I really hope that they do.",
            "A friend of mine moved to the mountains last summer and never wants to come back.",
            "Turn left after the bridge and follow the narrow road until you see a white church.",
            "Nobody told me that the shop would be closed, so we went to the market instead.",
            "We could meet for coffee near the station and talk about your problem in peace.",
            "Her voice sounded happy when she picked up the phone and heard who was calling.",
            "This room is perfect for a party with a few friends, good food and old records.",
            "Wash your hands first, then help me with the vegetables and put the plates on the table.",
            "The boat was moving slowly between the big stones while the sun went down behind us.",
        ],
    ]
}
