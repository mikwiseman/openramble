import Foundation

/// Who writes an English take once the second recognizer has learned to hear the
/// person among others: his lesson lies beside its file, and it reads with what
/// Voice Lock found in the very sound it is given.
///
/// Then it leaves strangers out by itself. That costs a little where nobody else
/// speaks, so it listens for the person only where somebody else is the loudest
/// in the take, or where that may be, what it writes without is far from the first
/// one's words, and with it much nearer.
///
/// What it writes for the person stands as it is, and nobody takes words out of
/// it. Three things are asked first:
///
/// - Is it near enough to what the first one wrote, who has the Lock, too? If
///   not, `LeadingEnglish` judges it as it does without a lesson.
/// - It heard nobody. Is the voice in the sound the person's? Then the lesson
///   failed, and the take is written without the second one.
/// - It isn't? Then only others spoke, and nothing is written.
///
/// Where three microphones were aimed at the person (`LeadingEnglishSource.Door.aimed`), the
/// first question is an easier one. Beside louder people the first one misses the person's
/// words more often than this one, and what it missed was taken out of the text as a
/// stranger's. So there it is enough that the text isn't much shorter.
///
/// **The numbers were chosen on practice takes.** Another number is another rule.
enum TaughtEnglish {
    /// So near to the person's own is his voice where he speaks at all.
    static let owner = 0.3
    /// More than this share of the words to change, and the two heard different things.
    static let far = 0.6

    /// In steps of 80 ms: a second and a half. No practice take was shorter, and a
    /// short word says little about a voice.
    static let shortest = 19

    /// The loudest fifth of a take with a voice is somebody else's up to here.
    static let stranger: Float = 0.2
    /// And from here on nobody doubts that it is his: no practice take got better
    /// from a second reading.
    static let surelyHis: Float = 0.45
    /// So many of the words to change make another text, and a nearer one.
    static let another = 0.2

    /// Whether the loudest voice in a take, as it was recorded, isn't the person's.
    /// Of a very short one nobody can say that.
    static func isStrangers(_ voice: LeadingEarSource.Voice) -> Bool {
        loudest(in: voice).map { $0 <= stranger } ?? false
    }

    /// Whether the loudest voice may be somebody else's.
    static func isUnsure(_ voice: LeadingEarSource.Voice) -> Bool {
        loudest(in: voice).map { $0 <= surelyHis } ?? false
    }

    /// Whether there is enough of a take to say whose voice is the loudest in it.
    static func isLongEnough(_ voice: LeadingEarSource.Voice) -> Bool { loudest(in: voice) != nil }

    /// In the wide door a step is somebody else's below this, and so many of those
    /// with a voice, of a second at least, open it.
    private static let others = (likeness: Float(0.25), share: 0.2, shortest: 12)

    /// Whether anybody else is in a take, as it was recorded: the owner is hard to
    /// hear in it (`EyesDoor`), or a fifth of its voice isn't his.
    static func hearsOthers(_ voice: LeadingEarSource.Voice) -> Bool {
        if EyesDoor.isOpen(EyesDoor.score(rows: voice.lock)) { return true }
        let likeness = stride(from: 0, to: voice.lock.count - 3, by: 4)
            .filter { voice.lock[$0 + 3] > 0.5 }.map { voice.lock[$0] }
        let theirs = likeness.count { $0 < others.likeness }
        return likeness.count >= others.shortest && Double(theirs) / Double(likeness.count) >= others.share
    }

    /// How much the loudest fifth of a take is the person's; nothing where it is too short.
    static func loudest(in voice: LeadingEarSource.Voice) -> Float? {
        guard voice.lock.count >= 4 * shortest else { return nil }
        var steps: [(likeness: Double, loudness: Double)] = []
        for step in stride(from: 0, to: voice.lock.count - 3, by: 4) where voice.lock[step + 3] > 0.5 {
            steps.append((Double(voice.lock[step + 1]), Double(voice.lock[step + 2])))
        }
        guard let border = EyesDoor.quantile(0.8, of: steps.map(\.loudness)) else { return 0 }
        let loud = steps.filter { $0.loudness >= border }
        // Sum in Double, then compare once in the precision of the Lock's rows.
        return Float(loud.reduce(0) { $0 + $1.likeness } / Double(loud.count))
    }

    /// Whether `text` says something else than the first one heard. Nothing known, nothing far.
    static func isFar(_ text: String, from first: String) -> Bool {
        let first = keys(of: first)
        return !first.isEmpty && share(first, keys(of: text)) > another
    }

    /// Whether `text` has words the first one, who listens for the person, didn't hear.
    /// Two at least: a word more or less is a word misheard. The same letters written
    /// apart, as in "blue prints", are no more words.
    static func saysMore(_ text: String, than first: String) -> Bool {
        let text = keys(of: text), first = keys(of: first)
        return text.count >= first.count + 2 && Array(text.joined()) != Array(first.joined())
    }

    /// Whether `one` is much nearer to what the first one heard than `other`.
    static func isNearer(_ one: String, than other: String, to first: String) -> Bool {
        let first = keys(of: first)
        return share(first, keys(of: other)) - share(first, keys(of: one)) > another
    }

    /// Seconds per Voice Lock row and the stranger likeness floor (matching `LeadingEar`).
    private static let lockStep = 0.08
    private static let strangerFloor = 0.08

    /// Counts voiced Lock steps below vs at/above `strangerFloor` inside `word`'s time span.
    private static func voicedCounts(for word: ASRResult.Word, lock: [Float]) -> (low: Int, high: Int) {
        let rows = lock.count / 4
        guard rows > 0, lock.count.isMultiple(of: 4), word.start >= 0, word.end > word.start,
              word.end <= Double(rows) * lockStep + 1e-9 else { return (0, 0) }
        let begin = max(0, Int(floor(word.start / lockStep + 1e-9)))
        let end = min(rows, max(begin + 1, Int(ceil(word.end / lockStep - 1e-9))))
        guard begin < end else { return (0, 0) }
        var low = 0, high = 0
        for row in begin..<end where lock[4 * row + 3] > 0 {
            let likeness = (Double(lock[4 * row]) + Double(lock[4 * row + 1])) / 2
            if likeness < strangerFloor { low += 1 } else { high += 1 }
        }
        return (low, high)
    }

    /// Words of `words` without those clearly marked as a stranger by the Lock:
    /// at least two voiced 80 ms steps below `strangerFloor` and zero voiced steps
    /// at or above it. Words in unvoiced silence or with unclear likeness stay.
    static func withoutClearStrangers(_ words: [ASRResult.Word], lock: [Float]) -> [ASRResult.Word] {
        guard lock.count >= 4 else { return words }
        return words.filter { word in
            let counts = voicedCounts(for: word, lock: lock)
            return !(counts.low >= 2 && counts.high == 0)
        }
    }

    /// Whether `word` overlaps voiced stranger speech at least as much as owner speech.
    /// Used only to break ties when the taught voice-conditioned pass already dropped it.
    static func hasLikelyStrangerVoice(_ word: ASRResult.Word, lock: [Float]) -> Bool {
        let counts = voicedCounts(for: word, lock: lock)
        return counts.low >= 1 && counts.low >= counts.high
    }

    /// Whether the Lock clearly marks voiced stranger speech in the take
    /// (at least two voiced 80 ms steps below `LeadingEar`'s owner floor, 0.08).
    static func hasClearStranger(_ voice: LeadingEarSource.Voice) -> Bool {
        var count = 0
        for step in stride(from: 0, to: voice.lock.count - 3, by: 4)
        where voice.lock[step + 3] > 0.5 && (Double(voice.lock[step]) + Double(voice.lock[step + 1])) / 2 < strangerFloor {
            count += 1
            if count >= 2 { return true }
        }
        return false
    }

    /// Word keys with contiguous spoken-digit runs ("seven eight nine one") collapsed
    /// into a single digit key ("7891") so digit formatting does not hide extra words.
    static func collapsedKeys(of text: String) -> [[Unicode.Scalar]] {
        let raw = keys(of: text)
        var out: [[Unicode.Scalar]] = []
        var index = 0
        while index < raw.count {
            if SpokenDigit.values[raw[index]] != nil {
                var end = index
                var digits: [Unicode.Scalar] = []
                while end < raw.count, let d = SpokenDigit.values[raw[end]] {
                    digits += d
                    end += 1
                }
                if end - index >= 2 {
                    out.append(digits)
                    index = end
                    continue
                }
            }
            out.append(raw[index])
            index += 1
        }
        return out
    }

    /// Whether `text` has at least one extra word beyond what the first one heard
    /// (after normalizing spoken-digit runs, and not just the same letters split apart).
    static func hasExtraWord(_ text: String, than first: String) -> Bool {
        let text = collapsedKeys(of: text), first = collapsedKeys(of: first)
        return !first.isEmpty && text.count > first.count && Array(text.joined()) != Array(first.joined())
    }

    /// Whether `one` drops extra words from `other` and is strictly nearer to `first`.
    static func dropsExtra(_ one: String, from other: String, of first: String) -> Bool {
        let first = collapsedKeys(of: first), one = collapsedKeys(of: one), other = collapsedKeys(of: other)
        return !one.isEmpty && one.count < other.count && share(first, one) < share(first, other)
    }

    /// A part of a take, read for everybody and for the person while the take goes
    /// on. It says how to read all of it once, after the key.
    struct Trial: Sendable, Equatable {
        /// In samples of the take.
        let end: Int
        let free: String
        /// Nothing where the other one says about what the first one heard.
        let forHim: String?

        /// Fewer words say nothing about a take.
        private static let fewest = 4

        /// Whether the take is to be read for the person: only where others' words came
        /// in, as after the key. Nothing is known where the first one has heard too little
        /// up to there.
        func prefersHim(_ words: [ASRResult.Word]) -> Bool? {
            let first = words.filter { $0.end * 16_000 <= Double(end) }.map(\.text).joined(separator: " ")
            guard keys(of: first).count >= Self.fewest else { return nil }
            guard let forHim else { return false }
            return isFar(free, from: first) && saysMore(free, than: first) && isNearer(forHim, than: free, to: first)
        }
    }

    /// The share of the words that differ.
    static func share(_ one: [[Unicode.Scalar]], _ other: [[Unicode.Scalar]]) -> Double {
        Double(distance(one, other)) / Double(max(one.count, other.count, 1))
    }

    /// Whether nobody but others spoke in a sound in which the second one, asked
    /// for the person, wrote `text`. Unsure, it is the person's.
    static func isSomebodyElses(_ text: String, _ voice: LeadingEarSource.Voice) -> Bool {
        guard !hasWords(text), voice.lock.count >= 4 * shortest,
              let likeness = likeness(of: voice) else { return false }
        return likeness < owner
    }

    /// Whether `text` says about what the first one heard there.
    static func isNear(_ text: String, to first: [String]) -> Bool {
        let first = first.map(key).filter { !$0.isEmpty }, second = keys(of: text)
        guard !second.isEmpty else { return false }
        return first.isEmpty
            || Double(distance(first, second)) <= far * Double(max(first.count, second.count))
    }

    /// Whether what was written for the person may stand where it was aimed at him, whatever
    /// the first one heard: much less than that is a reading that failed.
    static func saysEnough(_ text: String, beside first: [String]) -> Bool {
        let first = first.count { !key($0).isEmpty }, second = keys(of: text).count
        return second > 0 && 2 * second >= first
    }

    static func hasWords(_ text: String) -> Bool { !keys(of: text).isEmpty }

    /// Whether both say the same words, whatever their marks and capitals.
    static func isSame(_ one: String, _ other: String) -> Bool { keys(of: one) == keys(of: other) }

    /// How much the voice is the person's, in the middle over all steps with a
    /// voice; nothing where there is none.
    static func likeness(of voice: LeadingEarSource.Voice) -> Double? {
        var (sum, voiced) = (0.0, 0)
        for step in stride(from: 0, to: voice.lock.count - 3, by: 4) where voice.lock[step + 3] > 0 {
            sum += (Double(voice.lock[step]) + Double(voice.lock[step + 1])) / 2
            voiced += 1
        }
        return voiced == 0 ? nil : sum / Double(voiced)
    }

    static func keys(of text: String) -> [[Unicode.Scalar]] {
        text.split(whereSeparator: \.isWhitespace).map { key(String($0)) }.filter { !$0.isEmpty }
    }

    /// A word without its marks and capitals.
    private static func key(_ word: String) -> [Unicode.Scalar] {
        word.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: true
            default: false
            }
        }
    }

    /// How many words to change, leave out or put in.
    private static func distance(_ one: [[Unicode.Scalar]], _ other: [[Unicode.Scalar]]) -> Int {
        var row = Array(0...other.count)
        for (i, word) in one.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, candidate) in other.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (word == candidate ? 0 : 1))
                diagonal = above
            }
        }
        return row[other.count]
    }
}
