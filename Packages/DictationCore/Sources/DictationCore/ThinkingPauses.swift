import Foundation

/// Finds the full stops a thinking pause may have put into a Russian sentence,
/// and takes them back when a second listen does not write them.
///
/// Who thinks aloud stops for seconds in the middle of a sentence. The
/// recognizer takes the quiet for the end: "Мы хотели. Поехать туда летом". A
/// take of over fifteen seconds is also cut there and its halves are heard one
/// by one, so the first half ends with a stop and the second begins with a
/// capital. `FalseStops` sees only the stop before a small letter.
///
/// The cure is to hear the place again as one stretch, a few seconds on each
/// side, with the quiet shortened to half a second. Only the mark and the size
/// of the next letter are taken from that. The words stay as they were heard,
/// and where the second listen has other words there, nothing changes.
///
/// Measured on 314 public recordings of four people whose texts were written by
/// people, with every short pause made two seconds long: of 50 wrong stops at a
/// cut 36 went, of 95 inside a piece 39, and of 123 real ones 17 became a comma
/// and none was lost. In English the second listen takes real ends away and
/// repairs next to nothing, so only Russian words are looked at.
enum ThinkingPauses {
    static let sampleRate = 16_000
    /// The shortest quiet that is looked at.
    static let shortest = seconds(0.7)
    /// What is left of a longer quiet for the second listen.
    static let kept = seconds(0.5)
    /// How much is heard on each side.
    static let around = seconds(6)
    /// The longest stretch that is heard at once, without its long pauses.
    static let longest = seconds(30)
    /// The recognizer names a word up to this much before its sound.
    private static let early = 0.05
    private static let frame = sampleRate / 50

    /// A stop at a pause: the word after it, and where the quiet lies.
    struct Doubt: Equatable, Sendable {
        let word: Int
        let quiet: Range<Int>
    }

    /// One stretch to hear again, and where in it each pause has its middle.
    struct Listen: Equatable, Sendable {
        let samples: [Float]
        let middles: [Middle]
        /// Exact source sample ranges copied into `samples` (relative to the
        /// `samples` slice passed into `listens(...)`), for aligning 80 ms
        /// encoder hints across shortened silences.
        let segments: [Range<Int>]

        init(samples: [Float], middles: [Middle], segments: [Range<Int>] = []) {
            self.samples = samples
            self.middles = middles
            self.segments = segments
        }

        struct Middle: Equatable, Sendable {
            let doubt: Doubt
            let time: TimeInterval
        }
    }

    /// What a second listen wrote at a pause.
    struct Answer: Equatable, Sendable {
        /// "," or nothing.
        let mark: String
        /// Whether the next word begins small.
        let goesOn: Bool
    }

    // MARK: - Which stops

    /// The stops in `words` at a pause that a second listen may take back.
    static func doubts(
        in words: [ASRResult.Word],
        samples: [Float],
        peak: Float = SpeechSegmenter.Parameters.defaultSpeechPeak
    ) -> [Doubt] {
        words.indices.dropFirst().compactMap { index in
            guard mayBeFalse(words, before: index) else { return nil }
            // The quiet between the two words, looked for a little further.
            let from = clamp(seconds(words[index - 1].start - 0.5), in: samples)
            let to = clamp(seconds(words[index].start + 0.5), in: samples)
            let runs = quietRuns(in: samples, from..<to, atLeast: shortest, peak: peak).filter {
                let middle = time($0.lowerBound + $0.count / 2)
                return middle > words[index - 1].start + early && middle <= words[index].start + early
            }
            guard let first = runs.first, let last = runs.last else { return nil }
            return Doubt(word: index, quiet: first.lowerBound..<last.upperBound)
        }
    }

    /// Whether the words around `index` have a stop between them that could be
    /// wrong: a Russian word that is not shortened, and a Russian word with a
    /// capital that opens no command, correction or hesitation.
    private static func mayBeFalse(_ words: [ASRResult.Word], before index: Int) -> Bool {
        let before = words[index - 1].text
        guard let mark = before.last, ".?…".contains(mark) else { return false }
        let last = bare(before)
        let next = bare(words[index].text)
        return last.count >= 2 && isRussian(last) && isRussian(next)
            && next.first?.isUppercase == true
            && !FalseStops.shortened.contains(last.lowercased())
            && !FalseStops.endsWithACommand(words[..<index].suffix(3).map { Substring(bare($0.text)) })
            && !FalseStops.opensItsOwnSentence(words[index...].prefix(3).map { Substring($0.text) })
    }

    /// The word after a pause with its middle at `middle`, if the stop before
    /// it could be wrong.
    static func word(after middle: TimeInterval, in words: [ASRResult.Word]) -> Int? {
        guard let next = words.firstIndex(where: { $0.start + early >= middle }), next > 0,
              mayBeFalse(words, before: next)
        else { return nil }
        return next
    }

    // MARK: - What to hear again

    /// The stretches around `doubts`. Pauses near each other are heard at once.
    static func listens(
        for doubts: [Doubt],
        words: [ASRResult.Word],
        samples: [Float],
        peak: Float = SpeechSegmenter.Parameters.defaultSpeechPeak
    ) -> [Listen] {
        var groups: [(range: Range<Int>, doubts: [Doubt])] = []
        for doubt in doubts {
            let range = max(0, doubt.quiet.lowerBound - around)..<min(samples.count, doubt.quiet.upperBound + around)
            if let group = groups.last, range.lowerBound < group.range.upperBound {
                let quiet = group.doubts.reduce(doubt.quiet.count) { $0 + $1.quiet.count }
                if range.upperBound - group.range.lowerBound - quiet <= longest {
                    groups[groups.count - 1] = (group.range.lowerBound..<range.upperBound, group.doubts + [doubt])
                    continue
                }
            }
            groups.append((range, [doubt]))
        }
        return groups.map { group in
            listen(to: betweenWords(group.range, group.doubts, words, samples.count), group.doubts, samples, peak)
        }
    }

    /// Moves the ends of a stretch so that they cut no word in two.
    private static func betweenWords(
        _ range: Range<Int>, _ doubts: [Doubt], _ words: [ASRResult.Word], _ count: Int
    ) -> Range<Int> {
        guard let first = doubts.first, let last = doubts.last else { return range }
        var (from, to) = (range.lowerBound, range.upperBound)
        if from > 0, let word = words[..<first.word].first(where: {
            $0.start >= time(from) && $0.start < time(first.quiet.lowerBound) - 1
        }) {
            from = max(0, seconds(word.start - 0.08))
        }
        if to < count, let word = words[last.word...].last(where: {
            $0.start > time(last.quiet.upperBound) + 1 && $0.start <= time(to)
        }) {
            to = seconds(word.start - 0.02)
        }
        return from..<to
    }

    /// The sound of `range` with every quiet shortened.
    private static func listen(
        to range: Range<Int>, _ doubts: [Doubt], _ samples: [Float], _ peak: Float
    ) -> Listen {
        var sound: [Float] = []
        sound.reserveCapacity(range.count)
        var middles: [Listen.Middle] = []
        var segments: [Range<Int>] = []
        var copied = range.lowerBound
        for run in quietRuns(in: samples, range, atLeast: kept, peak: peak) {
            let cutEnd = run.lowerBound + kept / 2
            if cutEnd > copied {
                sound += samples[copied..<cutEnd]
                segments.append(copied..<cutEnd)
            }
            copied = run.upperBound - kept / 2
            if let doubt = doubts.first(where: { $0.quiet.overlaps(run) }),
               middles.last?.doubt != doubt {
                middles.append(Listen.Middle(doubt: doubt, time: time(sound.count)))
            }
        }
        if range.upperBound > copied {
            sound += samples[copied..<range.upperBound]
            segments.append(copied..<range.upperBound)
        }
        return Listen(samples: sound, middles: middles, segments: segments)
    }

    // MARK: - What the second listen says

    /// Use the pair straddling the shortened pause. If even the first word
    /// starts late, the first pair is the only one the old window could offer.
    static func around(_ middle: TimeInterval, in words: [ASRResult.Word]) -> [ASRResult.Word] {
        guard let next = words.firstIndex(where: { $0.start >= middle - early }) else { return [] }
        return Array(words[max(0, next - 1)...].prefix(2))
    }

    /// What `heard`, the words around the pause in the second listen, has
    /// between `before` and `after`. `nil` where the stop stays or the words
    /// are others.
    static func answer(_ heard: [ASRResult.Word], between before: String, and after: String) -> Answer? {
        guard let next = heard.indices.dropFirst().first(where: {
            isSameWord(heard[$0 - 1].text, before) && isSameWord(heard[$0].text, after)
        }) else { return nil }
        let last = heard[next - 1].text
        let goesOn = heard[next].text.first(where: \.isLetter)?.isLowercase == true
        guard let end = last.last(where: { !"»”\")".contains($0) }), !".?!…".contains(end) else { return nil }
        if end.isLetter || end.isNumber {
            // Where Russian always writes a comma it is written here too.
            let needsComma = goesOn && FalseStops.wantsAComma(between: bare(before), and: bare(after))
            return Answer(mark: needsComma ? "," : "", goesOn: goesOn)
        }
        return Answer(mark: ",", goesOn: goesOn)
    }

    /// `words` with `answers`, by the index of the word after the pause.
    static func applying(_ answers: [Int: Answer], to words: [ASRResult.Word]) -> [ASRResult.Word] {
        // "Не забудь это" is negated. "Удали последнее сообщение" has an
        // object. Keep the indices, including hesitations, for real commands.
        let kept = CleanVerbatim.correctionSummary(words.indices.lazy.map { i in
            if i > 0, words[i - 1].text.lowercased() == "не" { return "" }
            let word = bare(words[i].text).lowercased()
            if word == "последнее" || word == "это", words[i].text.last?.isLetter == true,
               i + 1 < words.count, isRussian(bare(words[i + 1].text)),
               !CleanVerbatim.isOnlyHesitation(words[i + 1].text),
               !FalseStops.opensItsOwnSentence(words[(i + 1)...].prefix(3).map { Substring($0.text) }) {
                return ""
            }
            return word
        }).end
        var words = words
        for (index, answer) in answers where words.indices.contains(index) && index > kept {
            var last = words[index - 1].text
            while let end = last.last, ".?!…".contains(end) { last.removeLast() }
            words[index - 1] = words[index - 1].written(last + answer.mark)
            guard answer.goesOn, let letter = words[index].text.firstIndex(where: \.isLetter) else { continue }
            var next = words[index].text
            guard !next[next.index(after: letter)...].contains(where: \.isUppercase) else { continue }
            next.replaceSubrange(letter...letter, with: next[letter].lowercased())
            words[index] = words[index].written(next)
        }
        return words
    }

    // MARK: - Small things

    /// Stretches of `range` in which no fiftieth of a second reaches `peak`,
    /// between two that do.
    static func quietRuns(
        in samples: [Float], _ range: Range<Int>, atLeast least: Int, peak: Float
    ) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var spokenUntil: Int?
        samples.withUnsafeBufferPointer { samples in
            var start = range.lowerBound
            while start + frame <= range.upperBound {
                let end = start + frame
                var isLoud = false
                for index in start..<end where abs(samples[index]) >= peak {
                    isLoud = true
                    break
                }
                if isLoud {
                    if let from = spokenUntil, start - from >= least { runs.append(from..<start) }
                    spokenUntil = end
                }
                start = end
            }
        }
        return runs
    }

    /// The same word, a letter or two apart, whatever its marks.
    static func isSameWord(_ one: String, _ other: String) -> Bool {
        let one = letters(one)
        let other = letters(other)
        let length = max(one.count, other.count)
        return length > 0 && distance(one, other) * 5 <= length * 2
    }

    private static func letters(_ word: String) -> [Character] {
        word.lowercased().compactMap { character in
            guard character.isLetter || character.isNumber else { return nil }
            return character == "ё" ? "е" : character
        }
    }

    private static func distance(_ one: [Character], _ other: [Character]) -> Int {
        var row = Array(0...other.count)
        for (i, left) in one.enumerated() {
            var next = [i + 1]
            for (j, right) in other.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (left == right ? 0 : 1)))
            }
            row = next
        }
        return row[other.count]
    }

    private static func bare(_ word: String) -> String {
        let isPart: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        guard let first = word.firstIndex(where: isPart), let last = word.lastIndex(where: isPart) else { return "" }
        return String(word[first...last])
    }

    private static func isRussian(_ word: String) -> Bool {
        !word.isEmpty && word.lowercased().allSatisfy { ("а"..."я").contains($0) || $0 == "ё" || $0 == "-" }
    }

    static func seconds(_ time: TimeInterval) -> Int { Int(time * Double(sampleRate)) }

    static func time(_ sample: Int) -> TimeInterval { Double(sample) / Double(sampleRate) }

    private static func clamp(_ sample: Int, in samples: [Float]) -> Int { min(max(0, sample), samples.count) }
}

private extension ASRResult.Word {
    func written(_ text: String) -> Self {
        Self(text: text, start: start, end: end, confidence: confidence)
    }
}
