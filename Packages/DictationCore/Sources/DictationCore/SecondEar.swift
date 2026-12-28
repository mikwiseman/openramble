import Foundation

/// A second recognizer that may respell a word the first one was unsure of.
///
/// The first recognizer knows where the person speaks: it was taught their
/// voice and leaves other people out. A stronger one, asked about the same
/// sound, knows better which word it was, but it writes down everybody in the
/// room. So the second may only answer for places the first has already
/// written, and there only with a word that sounds alike: a mishearing sounds
/// like the right word, a stranger's word does not.
///
/// The rule, place by place, over the words in small letters without marks:
///
/// - Both texts are laid side by side. The second is heard only if it has at
///   least half of the first one's words, in the same order.
/// - Words both have, and words only the first has, stay the first one's.
///   Words only the second has are dropped. So no word is ever lost.
/// - Where the two differ, the second one's words are taken when the first was
///   unsure, the letters are at least half alike, and the place grows by two
///   words at most.
///
/// Each language has its own second recognizer, and the rule differs a little
/// (`Language`):
///
/// - Russian: what the first one wrote in Latin letters stays. The ear for
///   Russian knows no other language.
/// - English: where the two texts as a whole are nearly the same, both heard
///   the same person, and a word inside the take need not sound alike.
/// - A place with a number or a sign in either text stays: the texts are
///   compared without their marks, so "sixty-two percent" would become "62",
///   "NW-4-4729" one number, "AT&T" "ATT" and "15,50" "1550".
/// - A word that says no stays: without its "не" or its "not" a sentence says
///   the opposite, and so short a word is easily missed (`losesANo`).
/// - A word with an apostrophe or a hyphen is never torn into "do't",
///   "who'is", "selling-driving" or "uh-yes" (`tearsAWord`).
/// - Of a take it read in pieces, the first one's words also stay where the
///   second left some out (`withoutLosses`).
///
/// With a `Listener` the first recognizer decides by ear instead: where the two
/// differ, it scores both in the sound it has just read, and the second one's
/// words are taken when they are at most `reach` less likely than its own, in
/// both languages. Then it doesn't matter whether they sound alike or how much
/// the texts have in common, and the first one's words stay where the second
/// has fewer, as in pieces. This way is measured apart from the other.
///
/// **The numbers and the way the texts are laid side by side were measured
/// together**, on rooms with other people in them. Another way to compare, or
/// a rounder number, is another rule and wants its own measurement.
///
/// A word the person taught, and a word the dictionary would rewrite, is never
/// respelled (`keeping`). It runs before the pipeline, so a name the second
/// one writes still goes through the dictionary.
public enum SecondEar {
    /// From this certainty of its least certain piece on, a word stays.
    private static let certain = 0.98
    /// What means something by itself, unlike a comma or a hyphen.
    private static let signs = Set("%$€£₽¥°№#@&+=_/\\*~^<>|".unicodeScalars)
    /// How many words a place may grow by.
    private static let growth = 2
    /// From this share of the letters on, fewer words are the same words.
    private static let whole = 0.9
    /// Words that turn a sentence around. "Don't" ends in one as well: see
    /// `Written.saysNo`.
    private static let noes: Set<String> = [
        "не", "ни", "нет", "без", "not", "no", "never", "cannot", "without",
    ]
    /// What they are inside a Russian word: "неправ", "никто", "бесполезно".
    private static let beginningsOfNo = ["не", "ни", "без", "бес"].map { Array($0.unicodeScalars) }

    /// How much less likely than its own words the first recognizer may find
    /// those of the second, in the sound of the place: natural logarithm, over
    /// all frames. One limit for every language.
    private static let reach = 12.0
    /// Milliseconds in one frame of the first recognizer.
    private static let frame: Int64 = 80
    /// How long a place at the end of a take is listened to after the last word.
    private static let after: Int64 = 1_600
    /// How many frames the first recognizer makes of a take of so many
    /// milliseconds: one for every eight of its steps of 10 ms, and one for a
    /// rest.
    private static func frames(in milliseconds: Int64) -> Int64 { (milliseconds / 10 + 7) / 8 }

    /// A language that has a second recognizer.
    public enum Language: String, CaseIterable, Sendable, Codable {
        case russian, english
    }

    /// One token of the recognizer as it is in its vocabulary, "▁" where a word begins.
    public struct Piece: Sendable, Equatable {
        public let text: String
        /// 0 to 1.
        public let certainty: Double

        public init(text: String, certainty: Double) {
            self.text = text
            self.certainty = certainty
        }
    }

    /// The first recognizer as the judge: how well it finds a text in the take
    /// it has just read.
    ///
    /// It knows the person's voice, so a stranger's word scores far below what
    /// it wrote itself, and the right word for one it was unsure of doesn't.
    public struct Listener: Sendable {
        let score: AcousticSpanScorer
        /// How long the take is, in milliseconds.
        let length: Int64

        public init(length: Int64, score: @escaping AcousticSpanScorer) {
            self.score = score
            self.length = length
        }
    }

    /// One stretch of words that was written anew.
    public struct Change: Sendable, Equatable {
        /// Which of the words that came in.
        public let was: Range<Int>
        /// Which of the words that go out.
        public let now: Range<Int>

        public init(was: Range<Int>, now: Range<Int>) {
            self.was = was
            self.now = now
        }
    }

    public struct Outcome: Sendable, Equatable {
        /// The first one's text, byte for byte outside the changes.
        public let text: String
        /// The same words, with their times. Empty when none came in.
        public let words: [ASRResult.Word]
        public let changes: [Change]
        /// Whether the two texts had enough in common to be compared.
        public let heardOther: Bool

        public init(text: String, words: [ASRResult.Word], changes: [Change], heardOther: Bool) {
            self.text = text
            self.words = words
            self.changes = changes
            self.heardOther = heardOther
        }
    }

    /// Whether the second recognizer has anything to say about `text`.
    ///
    /// The measured rule asks it as soon as a Russian letter is there
    /// (`hasRussianLetter`). It knows Russian only, and Bulgarian words that
    /// sound like Russian ones were respelled as those, so a text in another
    /// language with the same letters is left alone.
    public static func asks(_ text: String) -> Bool {
        hasRussianLetter(text) && !CyrillicLanguage.isNotRussian(text)
    }

    /// Whose second recognizer may be asked about `text`, if anybody's.
    ///
    /// English shares its letters with twenty other languages, and a second
    /// recognizer that expects English would write English into a German text.
    /// So a short text is left alone, and for a longer one `isEnglish` decides,
    /// which the system can tell better than a list of words.
    public static func language(of text: String, isEnglish: (String) -> Bool) -> Language? {
        if hasRussianLetter(text) { return CyrillicLanguage.isNotRussian(text) ? nil : .russian }
        guard plainWords(in: text).count >= fewestEnglishWords, isLatinText(text),
              isEnglish(text) else { return nil }
        return .english
    }

    /// Too short to say which language it is in, and without a letter that English doesn't have.
    static func mayBeShortEnglish(_ text: String) -> Bool {
        plainWords(in: text).count < fewestEnglishWords
            && text.unicodeScalars.allSatisfy { !$0.properties.isAlphabetic || $0.isASCII }
    }

    static func isLatinText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { !$0.properties.isAlphabetic || isLatin($0) }
    }

    /// A text of fewer words doesn't say which language it is in.
    private static let fewestEnglishWords = 4

    /// A letter of the Latin blocks, with or without a mark over it.
    private static func isLatin(_ letter: Unicode.Scalar) -> Bool {
        ("\u{0000}"..."\u{024F}").contains(letter) || ("\u{1E00}"..."\u{1EFF}").contains(letter)
            || ("\u{0300}"..."\u{036F}").contains(letter)
    }

    /// Who is asked in the rule as it was measured.
    static func hasRussianLetter(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter)
    }

    /// The words of `text` that must not change, counted among its plain words:
    /// every taught entry that stands there, spoken or written, and every word
    /// the dictionary steps rewrite.
    ///
    /// `afterDictionary` is what the pipeline made of the same text
    /// (`PipelineProvenance.afterDictionary`). A command at the end is cut
    /// there, so it is kept too.
    public static func keeping(
        in text: String,
        afterDictionary: String,
        taught: [DictionaryReplacement]
    ) -> Set<Int> {
        let words = plainWords(in: text).map(\.letters)
        var kept = Set<Int>()
        for step in steps(from: words, to: plainWords(in: afterDictionary).map(\.letters)) where !step.same {
            kept.formUnion(step.old)
        }
        // A person may teach thousands of words and a take holds a few of them.
        let openings = Set(words.map { Opening($0) })
        for entry in taught {
            for form in [entry.spoken, entry.written] where openings.contains(Opening(of: form)) {
                for place in places(of: form, inflects: entry.inflects, in: words) { kept.formUnion(place) }
            }
        }
        return kept
    }

    /// What the take says once the second recognizer has been asked.
    ///
    /// - Parameters:
    ///   - words: `text` cut at its white space, with times, or nothing. Words
    ///     that are not the text change nothing: their times would be wrong.
    ///   - pieces: every token of the first recognizer, in order.
    ///   - other: what the second one wrote.
    ///   - language: whose second recognizer that was.
    ///   - keeping: what `keeping(in:afterDictionary:taught:)` gave.
    ///   - inPieces: whether the second one read the take piece by piece.
    ///   - listener: the first one as the judge. Its own words stay where the
    ///     second one has fewer, as in pieces. It needs the times of the words:
    ///     without them the rule is the one without a listener.
    public static func respell(
        _ text: String,
        words: [ASRResult.Word],
        pieces: [Piece],
        other: String,
        language: Language = .russian,
        keeping: Set<Int>,
        inPieces: Bool = false,
        listener: Listener? = nil
    ) -> Outcome {
        let runs = runs(in: text)
        // The engine times a mark it doesn't write, a dash between two words:
        // that word is empty and stands nowhere in the text.
        let words = words.filter { !$0.text.unicodeScalars.allSatisfy(\.properties.isWhitespace) }
        let spelled = words.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard words.isEmpty || spelled == runs.map({ String(text.unicodeScalars[$0]) }) else {
            return Outcome(text: text, words: words, changes: [], heardOther: false)
        }

        let first = Written(text), second = Written(other)
        let steps = steps(from: first.words.map(\.letters), to: second.words.map(\.letters))
        let shared = steps.reduce(0) { $0 + ($1.same ? $1.old.count : 0) }
        let isNear = language == .english && areNear(first.words.map(\.letters), second.words.map(\.letters))
        let listener = words.isEmpty ? nil : listener
        guard listener != nil || isNear || shared * 2 >= max(first.words.count, 1) else {
            return Outcome(text: text, words: words, changes: [], heardOther: false)
        }

        let certainty = certainties(of: first.words, pieces: pieces)
        var places = steps.enumerated().filter { index, step in
            guard !step.same, !step.old.isEmpty, !step.new.isEmpty,
                  !step.old.contains(where: keeping.contains),
                  step.old.contains(where: { certainty[$0] < certain }) else { return false }
            let old = first.words[step.old].flatMap(\.letters)
            if language == .russian, old.contains(where: { ("a"..."z").contains($0) }) { return false }
            if first.hasNumberOrSign(step.old) || second.hasNumberOrSign(step.new) { return false }
            if let listener {
                return hears(step, by: listener, of: second, in: first, runs: runs, words: words)
            }
            guard isNear || step.new.count <= step.old.count + growth else { return false }
            // At either end of a take somebody else may have been heard.
            let isInside = index > 0 && index < steps.count - 1
            return isNear && isInside || soundsAlike(old, second.words[step.new].flatMap(\.letters))
        }.map(\.element)
        if inPieces || listener != nil {
            places = places.flatMap { withoutLosses($0, of: second.words, in: first.words) }
        }
        places.removeAll { losesANo($0, of: second, in: first) || tearsAWord($0, of: second, in: first) }
        guard !places.isEmpty else { return Outcome(text: text, words: words, changes: [], heardOther: true) }
        let repeats = repeatedPhrases(steps, in: first, and: second)
        if places.contains(where: { $0.old.count != $0.new.count && repeats.contains($0.old.lowerBound) }) {
            return Outcome(text: text, words: words, changes: [], heardOther: true)
        }
        let result = write(places, of: second, into: first, runs: runs, words: words)
        // Cleanup hears a command even with a hesitation between its words.
        guard first.keepsTakeBacks(in: Written(result.text)) else {
            return Outcome(text: text, words: words, changes: [], heardOther: true)
        }
        return result
    }

    /// If one side of a match grows and the other shrinks, the two readings
    /// may have matched different copies of a repeated phrase. Changing either
    /// side alone can add a third copy or remove one. Mark both starting words.
    /// If either replacement still changes the word count, keep the first reading.
    private static func repeatedPhrases(_ steps: [Step], in first: Written, and second: Written) -> Set<Int> {
        var keep = Set<Int>()
        for i in steps.indices where steps[i].same && i > 0 && i + 1 < steps.count {
            let left = steps[i - 1], right = steps[i + 1]
            let a = left.old.count - left.new.count, b = right.old.count - right.new.count
            guard (a > 0 && b < 0) || (a < 0 && b > 0) else { continue }
            let common = first.words[steps[i].old]
            let before = a > 0 ? first.words[left.old] : second.words[left.new]
            let after = b > 0 ? first.words[right.old] : second.words[right.new]
            let n = min(abs(a), common.count), m = min(abs(b), common.count)
            if n >= 2 && before.suffix(n).elementsEqual(common.prefix(n), by: { $0.letters == $1.letters })
                || m >= 2 && after.prefix(m).elementsEqual(common.suffix(m), by: { $0.letters == $1.letters }) {
                keep.insert(left.old.lowerBound)
                keep.insert(right.old.lowerBound)
            }
        }
        return keep
    }

    // MARK: - The rule by ear

    /// Whether the second one's words for `place` are in the sound too: at most
    /// `reach` less likely than the first one's, over the same frames and with
    /// one word on either side. A text that can't be scored is not heard.
    private static func hears(
        _ place: Step,
        by listener: Listener,
        of second: Written,
        in first: Written,
        runs: [Range<String.Index>],
        words: [ASRResult.Word]
    ) -> Bool {
        let begin = first.run(of: place.old.lowerBound, in: runs, from: 0)
        let end = first.run(of: place.old.upperBound - 1, in: runs, from: begin)
        func milliseconds(_ seconds: Double) -> Int64 { Int64((seconds * 1_000).rounded()) }
        let from = begin > 0 ? milliseconds(words[begin - 1].start) : 0
        let to = end + 2 < words.count
            ? milliseconds(words[end + 2].start)
            : milliseconds(words[words.count - 1].end) + after
        let start = from / frame
        let stop = max(min((to + frame - 1) / frame, frames(in: listener.length)), start + 1)

        func run(_ index: Int) -> String { String(first.text.unicodeScalars[runs[index]]) }
        let left = begin > 0 ? [run(begin - 1)] : []
        let right = end + 1 < runs.count ? [run(end + 1)] : []
        func score(_ middle: String) -> Double? {
            let text = asTheModelWrites((left + [middle] + right).joined(separator: " "))
            return listener.score(text, start * frame, stop * frame).map { Double($0) * Double(stop - start) }
        }
        let own = (begin...end).map(run).joined(separator: " ")
        guard let ours = score(own) else { return false }
        return waysToWrite(place, of: second, in: first, own: own, from: runs[begin], to: runs[end]).contains {
            guard let theirs = score($0) else { return false }
            return ours - theirs <= reach
        }
    }

    /// The second one's words for a place as the first one could have written
    /// them: with a small and with a large letter at the beginning and as the
    /// second one did, each with the mark of the first one behind it, that of
    /// the second, and none. What a run has around the place ("северо-" of
    /// "северо-запад") belongs to it.
    private static func waysToWrite(
        _ place: Step,
        of second: Written,
        in first: Written,
        own: String,
        from begin: Range<String.Index>,
        to end: Range<String.Index>
    ) -> [String] {
        func text(_ word: PlainWord) -> String {
            var letters = String.UnicodeScalarView()
            letters.append(contentsOf: word.letters)
            return String(letters)
        }
        let before = first.words[..<place.old.lowerBound].filter { begin.contains($0.range.lowerBound) }
        let after = first.words[place.old.upperBound...].filter { end.contains($0.range.lowerBound) }
        let new = second.words[place.new]
        let plain = (before + new + after).map(text).joined(separator: " ").unicodeScalars

        var heads = [String(plain)]
        if let letter = plain.first {
            heads.append(letter.properties.uppercaseMapping + String(plain.dropFirst()))
        }
        var marks = [markBehind(own)]
        if before.isEmpty, after.isEmpty, let opening = new.first, let closing = new.last {
            let scalars = second.text.unicodeScalars
            let spelled = scalars[opening.range.lowerBound..<closing.range.upperBound].split {
                !isOfAWord($0) && !["'", "\u{2019}", "-"].contains($0)
            }
            heads.append(spelled.map { String($0) }.joined(separator: " "))
            let next = scalars[closing.range.upperBound...].first
            marks.append(next.flatMap { speechMarks.contains($0) ? String($0) : nil } ?? "")
        }
        marks.append("")

        var ways: [String] = []
        for head in heads {
            for mark in marks where !ways.contains(head + mark) { ways.append(head + mark) }
        }
        return ways
    }

    private static let speechMarks: Set<Unicode.Scalar> = [".", ",", "?", "!", ":", ";"]

    /// The marks `text` ends with, when the first of them is one of speech.
    private static func markBehind(_ text: String) -> String {
        let scalars = text.unicodeScalars
        let start = scalars.lastIndex { isOfAWord($0) || $0.properties.isWhitespace }.map(scalars.index(after:))
        let marks = scalars[(start ?? scalars.startIndex)...]
        return marks.first.map(speechMarks.contains) == true ? String(marks) : ""
    }

    private static func isOfAWord(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    /// The letters the first one's vocabulary has: the engine puts ё, ς and ’
    /// in afterwards.
    private static func asTheModelWrites(_ text: String) -> String {
        var written = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\u{0451}": written.append("\u{0435}")
            case "\u{0401}": written.append("\u{0415}")
            case "\u{03C2}": written.append("\u{03C3}")
            case "\u{2019}": written.append("'")
            default: written.append(scalar)
            }
        }
        return String(written)
    }

    // MARK: - The rule

    /// Whether half of the letters of both are the same letters in the same order.
    private static func soundsAlike(_ old: [Unicode.Scalar], _ new: [Unicode.Scalar]) -> Bool {
        return shared(old, new) * 4 >= old.count + new.count
    }

    /// How many letters both have in the same order.
    private static func shared(_ old: [Unicode.Scalar], _ new: [Unicode.Scalar]) -> Int {
        var row = [Int](repeating: 0, count: new.count + 1)
        for letter in old {
            var diagonal = 0
            for (index, candidate) in new.enumerated() {
                let above = row[index + 1]
                row[index + 1] = letter == candidate ? diagonal + 1 : max(above, row[index])
                diagonal = above
            }
        }
        return row[new.count]
    }

    /// A place, or the parts of it that are left when no word may get lost.
    ///
    /// In pieces the second one leaves small words out. It has "магазин" for
    /// "и в магозин", and that is one place. Then each of its words, in order,
    /// stands for the one word it sounds most like, and the others stay. Where
    /// nearly all of the letters are there, no word is missing: the first had
    /// written one word in two parts.
    private static func withoutLosses(_ place: Step, of second: [PlainWord], in first: [PlainWord]) -> [Step] {
        let old = first[place.old].map(\.letters), new = second[place.new].map(\.letters)
        guard new.count < old.count,
              Double(new.reduce(0) { $0 + $1.count }) < whole * Double(old.reduce(0) { $0 + $1.count })
        else { return [place] }

        // best[i][j]: how well the first j new words stand for j of the first
        // i old ones. Below zero there is no way to do it.
        var best = [[Double]](repeating: [0] + [Double](repeating: -1, count: new.count), count: old.count + 1)
        for i in 1...old.count {
            for j in 1...new.count {
                best[i][j] = best[i - 1][j]
                guard best[i - 1][j - 1] >= 0 else { continue }
                let (word, candidate) = (old[i - 1], new[j - 1])
                let alike = Double(shared(word, candidate)) / Double(max(word.count, candidate.count))
                best[i][j] = max(best[i][j], best[i - 1][j - 1] + alike)
            }
        }
        var parts: [Step] = []
        var j = new.count
        for i in (1...old.count).reversed() where j > 0 && best[i][j] != best[i - 1][j] {
            let (word, candidate) = (place.old.lowerBound + i - 1, place.new.lowerBound + j - 1)
            // The other reader can miss a word and join two more. Writing
            // that join over just one half would give "во вовремя".
            let joinedLeft = i > 1 && old[i - 2] + old[i - 1] == new[j - 1]
            let joinedRight = i < old.count && old[i - 1] + old[i] == new[j - 1]
            if !joinedLeft && !joinedRight {
                parts.append(Step(same: false, old: word..<word + 1, new: candidate..<candidate + 1))
            }
            j -= 1
        }
        return parts.reversed()
    }

    /// Whether a word that says no would be gone from a place: the second one
    /// has fewer of them there than the first one.
    private static func losesANo(_ place: Step, of second: Written, in first: Written) -> Bool {
        let said = place.old.count(where: first.saysNo)
        return said > 0 && said > place.new.count { word in
            second.saysNo(word) || beginningsOfNo.contains { second.words[word].letters.starts(with: $0) }
        }
    }

    /// Whether a word with an apostrophe or a hyphen would be torn: "do't",
    /// "who'is", "uh'is", "selling-driving", "well-I know", "uh-yes".
    /// A single respelled half beside the same other half ("по-руски" /
    /// "по русски") keeps its hyphen.
    private static func tearsAWord(_ place: Step, of second: Written, in first: Written) -> Bool {
        let (old, new) = (place.old, place.new)
        if first.apostrophe(before: old.lowerBound) && !second.apostrophe(before: new.lowerBound)
            || first.apostrophe(before: old.upperBound) && !second.apostrophe(before: new.upperBound)
        {
            return true
        }
        if first.hyphen(before: old.lowerBound) && !second.hyphen(before: new.lowerBound) {
            let keptHalf = new.count == 1 && new.lowerBound > 0
                && second.words[new.lowerBound - 1].letters == first.words[old.lowerBound - 1].letters
                && second.space(before: new.lowerBound)
            if !keptHalf { return true }
        }
        if first.hyphen(before: old.upperBound) && !second.hyphen(before: new.upperBound) {
            let keptHalf = new.count == 1 && new.upperBound < second.words.count
                && second.words[new.upperBound].letters == first.words[old.upperBound].letters
                && second.space(before: new.upperBound)
            if !keptHalf { return true }
        }
        // With as many words the marks between them stay: see `spelling`.
        return old.count == new.count && (1..<old.count).contains { word in
            first.joined(before: old.lowerBound + word) && !isSpelling(second.gap(before: new.lowerBound + word))
        }
    }

    /// Whether two texts are nearly the same: at most three words in ten have
    /// to change, and the second is at most two words longer.
    private static func areNear(_ old: [[Unicode.Scalar]], _ new: [[Unicode.Scalar]]) -> Bool {
        !old.isEmpty && new.count <= old.count + growth && changes(from: old, to: new) * 10 <= old.count * 3
    }

    /// How many words have to change, go or come to make `new` of `old`.
    ///
    /// The table of all words against all words, 64 rows at a time (Myers 1999,
    /// Hyyrö 2003): from one row to the next the count goes one up, one down or
    /// stays, and a bit says which. Word by word a long take costs seconds.
    static func changes(from old: [[Unicode.Scalar]], to new: [[Unicode.Scalar]]) -> Int {
        var numbers: [[Unicode.Scalar]: Int] = [:]
        let numbered = new.map { word in
            if let known = numbers[word] { return known }
            numbers[word] = numbers.count
            return numbers.count - 1
        }
        // How the count goes on along the last row that is done.
        var along = [Int](repeating: 1, count: new.count)
        var places = [UInt64](repeating: 0, count: numbers.count)
        for start in stride(from: 0, to: old.count, by: 64) {
            let rows = old[start..<min(start + 64, old.count)]
            let known = rows.enumerated().compactMap { row, word in numbers[word].map { (row, $0) } }
            for (row, word) in known { places[word] |= 1 << UInt64(row) }
            let last = UInt64(rows.count - 1)
            var up = UInt64.max, down: UInt64 = 0
            for (index, word) in numbered.enumerated() {
                let step = along[index]
                let above: UInt64 = step > 0 ? 1 : 0, below: UInt64 = step < 0 ? 1 : 0
                let same = places[word] | below, kept = places[word] | down
                let level = (((same & up) &+ up) ^ up) | same
                let more = down | ~(level | up), less = up & level
                along[index] = Int((more >> last) & 1) - Int((less >> last) & 1)
                up = (less << 1 | below) | ~(kept | (more << 1 | above))
                down = (more << 1 | above) & kept
            }
            for (_, word) in known { places[word] = 0 }
        }
        return along.reduce(old.count, +)
    }

    /// How sure the first recognizer was of each word: its least certain piece.
    ///
    /// The engine writes some letters by itself (ё, ς, ’), and then the pieces
    /// do not spell the text. Those words are matched by their order, and a
    /// word no piece stands for counts as certain.
    private static func certainties(of words: [PlainWord], pieces: [Piece]) -> [Double] {
        var spelled: [(text: String, certainty: Double)] = []
        for piece in pieces {
            if spelled.isEmpty || piece.text.hasPrefix("\u{2581}") {
                spelled.append((String(piece.text.drop { $0 == "\u{2581}" }), piece.certainty))
            } else {
                spelled[spelled.count - 1].text += piece.text
                spelled[spelled.count - 1].certainty = min(spelled[spelled.count - 1].certainty, piece.certainty)
            }
        }
        let known = spelled.flatMap { word in plainWords(in: word.text).map { ($0.letters, word.certainty) } }

        var result = [Double](repeating: 1, count: words.count)
        for step in steps(from: known.map(\.0), to: words.map(\.letters)) where !step.old.isEmpty {
            let least = known[step.old].map(\.1).min() ?? 1
            for (offset, index) in step.new.enumerated() {
                result[index] = step.same ? known[step.old.lowerBound + offset].1 : least
            }
        }
        return result
    }

    // MARK: - Writing it down

    /// Puts the second one's words into the first one's text, and gives every
    /// new word its time.
    ///
    /// Marks around a place are the first one's. See `spelling` for the inside.
    private static func write(
        _ places: [Step],
        of second: Written,
        into first: Written,
        runs: [Range<String.Index>],
        words: [ASRResult.Word]
    ) -> Outcome {
        let places = withoutInventions(places, of: second, in: first, runs: runs)
        guard !places.isEmpty else {
            return Outcome(text: first.text, words: words, changes: [], heardOther: true)
        }
        let scalars = first.text.unicodeScalars
        var text = String.UnicodeScalarView()
        var written: [ASRResult.Word] = []
        var changes: [Change] = []
        var copied = scalars.startIndex
        /// Runs of the old text that are done, and of the new one.
        var done = 0, count = 0

        var next = 0
        while next < places.count {
            // The runs this place stands in, and every place after it that
            // stands in the last of them as well: "северо-и-западный".
            func run(of word: Int, from start: Int) -> Int { first.run(of: word, in: runs, from: start) }
            let begin = run(of: places[next].old.lowerBound, from: done)
            var end = begin
            var stretch = String.UnicodeScalarView()
            var cursor = runs[begin].lowerBound
            while next < places.count, run(of: places[next].old.lowerBound, from: end) == end {
                let old = places[next].old
                stretch.append(contentsOf: scalars[cursor..<first.words[old.lowerBound].range.lowerBound])
                stretch.append(contentsOf: spelling(of: places[next], second: second, first: first).unicodeScalars)
                cursor = first.words[old.upperBound - 1].range.upperBound
                end = run(of: old.upperBound - 1, from: end)
                next += 1
            }
            stretch.append(contentsOf: scalars[cursor..<runs[end].upperBound])

            text.append(contentsOf: scalars[copied..<runs[begin].lowerBound])
            text.append(contentsOf: stretch)
            copied = runs[end].upperBound

            let fresh = stretch.split(whereSeparator: \.properties.isWhitespace).map { String($0) }
            count += begin - done
            changes.append(Change(was: begin..<end + 1, now: count..<count + fresh.count))
            if !words.isEmpty {
                written += words[done..<begin]
                written += timed(fresh, over: words[begin...end])
            }
            count += fresh.count
            done = end + 1
        }
        text.append(contentsOf: scalars[copied...])
        if !words.isEmpty { written += words[done...] }
        return Outcome(text: String(text), words: written, changes: changes, heardOther: true)
    }

    /// As many words as before keep their times. Otherwise they share the time
    /// of the place in equal parts.
    private static func timed(_ fresh: [String], over old: ArraySlice<ASRResult.Word>) -> [ASRResult.Word] {
        if fresh.count == old.count {
            return zip(fresh, old).map { ASRResult.Word(text: $0, start: $1.start, end: $1.end) }
        }
        guard let start = old.first?.start, let end = old.last?.end else { return [] }
        let part = (end - start) / Double(fresh.count)
        return fresh.enumerated().map { index, text in
            ASRResult.Word(
                text: text,
                start: start + part * Double(index),
                end: index + 1 == fresh.count ? end : start + part * Double(index + 1)
            )
        }
    }

    /// The words of a place as they are written.
    ///
    /// The second one spells: letters, hyphens, apostrophes. With as many words
    /// as before, the marks between them stay the first one's. With another
    /// number there is no telling which mark belongs where, so the inside is
    /// the second one's as it stands.
    static func spelling(of place: Step, second: Written, first: Written) -> String {
        let new = place.new.lowerBound, old = place.old.lowerBound
        var result = capital(second, new, standingFor: first, old)
        guard place.new.count == place.old.count else {
            let rest = second.words[new].range.upperBound..<second.words[place.new.upperBound - 1].range.upperBound
            return result + String(second.text.unicodeScalars[rest])
        }
        for offset in 1..<place.new.count {
            let mark = first.gap(before: old + offset), spelled = second.gap(before: new + offset)
            result += isSpelling(mark) && isSpelling(spelled) ? spelled : mark
            result += capital(second, new + offset, standingFor: first, old + offset)
        }
        return result
    }

    /// White space, or a hyphen or an apostrophe that joins two words into one.
    private static func isSpelling(_ gap: String) -> Bool {
        gap.unicodeScalars.allSatisfy(\.properties.isWhitespace)
            || gap.unicodeScalars.allSatisfy { ["-", "\u{2011}", "'", "\u{2019}"].contains($0) }
    }

    /// A word of the second one with the right first letter.
    ///
    /// The capital that begins a sentence belongs to the place, any other to
    /// the word. So where either of the two begins a sentence, the first one's
    /// word decides, and elsewhere the second one's stays as it is. A word with
    /// more capitals ("МГУ", "iPhone") always does.
    private static func capital(_ second: Written, _ new: Int, standingFor first: Written, _ old: Int) -> String {
        let word = second.spelling(of: new)
        guard first.startsSentence(old) || second.startsSentence(new),
              let letter = word.unicodeScalars.first,
              let model = first.spelling(of: old).unicodeScalars.first else { return word }
        let rest = word.unicodeScalars.dropFirst()
        if rest.contains(where: \.properties.isUppercase) { return word }
        if model.properties.isUppercase {
            return letter.properties.uppercaseMapping + String(rest)
        }
        if model.properties.isLowercase {
            return letter.properties.lowercaseMapping + String(rest)
        }
        return word
    }

    // MARK: - Words

    /// A word as the two texts are compared: small letters and digits, е for ё.
    struct PlainWord {
        let letters: [Unicode.Scalar]
        /// Where it stands in its text, in Unicode scalars.
        let range: Range<String.Index>
    }

    /// A spoken take-back: its words, the same counted within its sentence, and
    /// which sentence that is.
    struct CorrectionPlace {
        let words: Range<Int>
        let within: Range<Int>
        let sentence: Int
    }

    /// A text and its plain words.
    struct Written {
        let text: String
        let words: [PlainWord]

        init(_ text: String) {
            self.text = text
            words = plainWords(in: text)
        }

        /// Two commands can trade places without changing the count. Anchor each
        /// to its sentence so a word split in an earlier sentence remains harmless.
        var correctionPlaces: [CorrectionPlace] {
            let commands = CleanVerbatim.correctionSummary(words.lazy.map {
                String(String.UnicodeScalarView($0.letters))
            }).commands
            var sentence = 0, start = 0, next = 0
            return commands.map { words in
                while next <= words.lowerBound {
                    if startsSentence(next) {
                        sentence += 1
                        start = next
                    }
                    next += 1
                }
                return CorrectionPlace(
                    words: words, within: (words.lowerBound - start)..<(words.upperBound - start), sentence: sentence
                )
            }
        }

        /// Whether every command stays: at the same place of the same sentence, or
        /// at the same words. "Во время" before it can become "вовремя", and then
        /// it is another word of its sentence.
        private func commandsStay(_ old: [CorrectionPlace], _ new: [CorrectionPlace], in revised: Written) -> Bool {
            guard old.count == new.count else { return false }
            let moved = zip(old, new).filter { $0.sentence != $1.sentence || $0.within != $1.within }
            guard !moved.isEmpty else { return true }
            // In the order of the commands, so one look through the steps is enough.
            var steps = SecondEar.steps(from: words.map(\.letters), to: revised.words.map(\.letters))[...]
            // It may cost no sentence: each keeps its beginning, and a changed
            // place lies within one.
            func starts(_ text: Written, _ words: Range<Int>) -> [Int] {
                words.filter(text.startsSentence).map { $0 - words.lowerBound }
            }
            guard steps.allSatisfy({ step in
                let found = starts(self, step.old)
                return found == starts(revised, step.new) && (step.same || found.allSatisfy { $0 == 0 })
            }) else { return false }
            return moved.allSatisfy { a, b in
                steps = steps.drop { $0.old.upperBound <= a.words.lowerBound }
                guard let step = steps.first, step.same, a.words.upperBound <= step.old.upperBound else { return false }
                return a.words.count == b.words.count
                    && a.words.lowerBound - step.old.lowerBound + step.new.lowerBound == b.words.lowerBound
            }
        }

        /// A stop can move while the command still opens the same numbered sentence.
        /// Line up the words cleanup saw. A split or join is safe only within one
        /// sentence, with every word taken back by the same command or kept.
        func keepsTakeBacks(in revised: Written) -> Bool {
            let places = correctionPlaces
            guard commandsStay(places, revised.correctionPlaces, in: revised) else { return false }
            guard !places.isEmpty else { return true }
            let old = CleanVerbatim.throughLastCorrection(text)
            let new = CleanVerbatim.throughLastCorrection(revised.text)
            let aligned = steps(
                from: old.map { Array($0.word.unicodeScalars) },
                to: new.map { Array($0.word.unicodeScalars) }
            )
            for step in aligned {
                let left = old[step.old], right = new[step.new]
                guard let first = left.first, !right.isEmpty else { return false }
                if left.count == right.count {
                    for (a, b) in zip(left, right) where a.place != b.place { return false }
                } else {
                    guard left.allSatisfy({ $0.place == first.place }),
                          right.allSatisfy({ $0.place == first.place }) else { return false }
                }
            }
            return true
        }

        func spelling(of word: Int) -> String { String(text.unicodeScalars[words[word].range]) }

        /// Which of `runs` a word begins in, looked for from `start` on.
        func run(of word: Int, in runs: [Range<String.Index>], from start: Int) -> Int {
            runs[start...].firstIndex { $0.contains(words[word].range.lowerBound) } ?? start
        }

        /// What stands between a word and the one before it.
        func gap(before word: Int) -> String {
            let start = word == 0 ? text.startIndex : words[word - 1].range.upperBound
            return String(text.unicodeScalars[start..<words[word].range.lowerBound])
        }

        /// Whether nothing but an apostrophe stands between a word and the one
        /// before it.
        func apostrophe(before word: Int) -> Bool {
            (1..<words.count).contains(word) && ["'", "\u{2019}"].contains(gap(before: word))
        }

        /// Whether nothing but a hyphen stands between a word and the one
        /// before it.
        func hyphen(before word: Int) -> Bool {
            (1..<words.count).contains(word) && ["-", "\u{2011}"].contains(gap(before: word))
        }

        /// Whether an apostrophe or a hyphen joins a word to the one before it.
        func joined(before word: Int) -> Bool {
            apostrophe(before: word) || hyphen(before: word)
        }

        /// Whether only white space stands between a word and the one before it.
        func space(before word: Int) -> Bool {
            guard (1..<words.count).contains(word) else { return false }
            let mark = gap(before: word)
            return !mark.isEmpty && mark.unicodeScalars.allSatisfy(\.properties.isWhitespace)
        }

        /// A digit in these words, or a sign in them or right beside them:
        /// "62%", "$5", "AT&T", "C++", "first_name".
        func hasNumberOrSign(_ place: Range<Int>) -> Bool {
            guard let begin = words[place].first?.range.lowerBound, let end = words[place].last?.range.upperBound else { return false }
            let scalars = text.unicodeScalars
            if scalars[begin..<end].contains(where: { ("0"..."9").contains($0) }) { return true }
            let before = scalars[..<begin].reversed().prefix { !$0.properties.isWhitespace }
            let behind = scalars[end...].prefix { !$0.properties.isWhitespace }
            return before.contains(where: signs.contains) || scalars[begin..<end].contains(where: signs.contains)
                || behind.contains(where: signs.contains)
        }

        /// "Don't" is two words here, and its "t" is the one that says no.
        func saysNo(_ word: Int) -> Bool {
            let letters = words[word].letters
            if letters == ["t"], word > 0, words[word - 1].letters.last == "n" {
                return apostrophe(before: word)
            }
            return noes.contains(String(String.UnicodeScalarView(letters)))
        }

        func startsSentence(_ word: Int) -> Bool {
            word == 0 || gap(before: word).unicodeScalars.contains { [".", "!", "?", "\u{2026}", "\n"].contains($0) }
        }
    }

    /// Letters and digits, whatever stands between them left out: "по-русски"
    /// is two words here.
    static func plainWords(in text: String) -> [PlainWord] {
        let scalars = text.unicodeScalars
        var words: [PlainWord] = []
        var letters: [Unicode.Scalar] = []
        var start = scalars.startIndex
        var index = scalars.startIndex
        while true {
            let scalar = index < scalars.endIndex ? scalars[index] : nil
            if let scalar, let small = small(scalar) {
                if letters.isEmpty { start = index }
                letters.append(contentsOf: small)
            } else if !letters.isEmpty {
                words.append(PlainWord(letters: letters, range: start..<index))
                letters = []
            }
            guard scalar != nil else { return words }
            index = scalars.index(after: index)
        }
    }

    /// A letter or a digit in small, е for ё, and nothing for any other sign.
    private static func small(_ scalar: Unicode.Scalar) -> String.UnicodeScalarView? {
        // Most of a Russian text, without a look into the tables of Unicode.
        if ("\u{0430}"..."\u{044F}").contains(scalar) { return String(scalar).unicodeScalars }
        if scalar == "\u{0451}" || scalar == "\u{0401}" { return "\u{0435}".unicodeScalars }
        guard scalar.properties.isAlphabetic || scalar.properties.numericType != nil else { return nil }
        return scalar.properties.lowercaseMapping.unicodeScalars
    }

    /// The first two letters of a word. Every place a dictionary form stands in
    /// begins with those of the form, with a case ending too.
    private struct Opening: Hashable {
        let first, second: Unicode.Scalar?

        init(_ letters: [Unicode.Scalar]) {
            first = letters.first
            second = letters.dropFirst().first
        }

        /// The first word of `form`. It builds no string on the way: this is
        /// what a long dictionary costs.
        init(of form: String) {
            var first, second: Unicode.Scalar?
            for scalar in form.unicodeScalars {
                guard let small = small(scalar) else {
                    if first == nil { continue }
                    break
                }
                for letter in small where second == nil {
                    if first == nil { first = letter } else { second = letter }
                }
                if second != nil { break }
            }
            self.first = first
            self.second = second
        }
    }

    /// What stands between white space.
    private static func runs(in text: String) -> [Range<String.Index>] {
        text.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map { $0.startIndex..<$0.endIndex }
    }

    /// Where a dictionary form stands among `words`, with the case endings the
    /// exact pass knows.
    private static func places(of form: String, inflects: Bool, in words: [[Unicode.Scalar]]) -> [Range<Int>] {
        let form = form.trimmingCharacters(in: .whitespaces)
        let wanted = plainWords(in: form).map(\.letters)
        guard let last = wanted.last, wanted.count <= words.count else { return [] }
        let declines = inflects && DictionaryReplacements.isInflectable(form)
        let stem = last.last == "\u{0439}" ? last.dropLast() : last[...]
        return (0...words.count - wanted.count).compactMap { start in
            let place = start..<start + wanted.count
            guard words[place].dropLast().elementsEqual(wanted.dropLast()) else { return nil }
            let word = words[place.upperBound - 1]
            guard word == last || declines && word.starts(with: stem)
                    && plainEndings.contains(Array(word.dropFirst(stem.count))) else { return nil }
            return place
        }
    }

    private static let plainEndings = Set(DictionaryReplacements.endings.map { Array($0.unicodeScalars) })

    // MARK: - Side by side

    /// A stretch of two word lists: the same words, or what each has instead.
    struct Step: Equatable {
        let same: Bool
        let old: Range<Int>
        let new: Range<Int>
    }

    /// Lays two word lists side by side: the longest run of words both have,
    /// the earliest of several, then the same again on either side of it.
    ///
    /// This is not the shortest list of edits, and it must not become one: the
    /// rule was measured with exactly these places.
    static func steps(from old: [[Unicode.Scalar]], to new: [[Unicode.Scalar]]) -> [Step] {
        let shared = SharedRuns.find(from: old, to: new).sorted { $0.old < $1.old }
        var steps: [Step] = []
        var i = 0, j = 0
        for run in shared + [.init(old: old.count, new: new.count, count: 0)] {
            if i < run.old || j < run.new { steps.append(Step(same: false, old: i..<run.old, new: j..<run.new)) }
            (i, j) = (run.old + run.count, run.new + run.count)
            guard run.count > 0 else { continue }
            if let last = steps.last, last.same {
                steps[steps.count - 1] = Step(same: true, old: last.old.lowerBound..<i, new: last.new.lowerBound..<j)
            } else {
                steps.append(Step(same: true, old: run.old..<i, new: run.new..<j))
            }
        }
        return steps
    }
}
