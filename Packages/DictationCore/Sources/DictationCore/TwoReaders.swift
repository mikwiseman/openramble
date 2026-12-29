import Foundation

/// What the small network said of a finished take when it aimed the three
/// microphones (`OreKeeper`): how sure it is of each kind of sound, together 1.
public struct AimSigns: Sendable, Equatable {
    public let whisperBeside: Double
    public let whisperAlone: Double
    public let voiceBeside: Double
    public let voiceAlone: Double
    public let nobody: Double
    /// How many decibels of the loud part belong to the person. 0 is all of it.
    public let kept: Double

    public init?(_ values: [Double]) {
        guard values.count == 6, values.allSatisfy(\.isFinite), values[..<5].allSatisfy((0...1.000_001).contains) else { return nil }
        (whisperBeside, whisperAlone, voiceBeside) = (values[0], values[1], values[2])
        (voiceAlone, nobody, kept) = (values[3], values[4], values[5])
    }

    var whisper: Double { whisperBeside + whisperAlone }
    /// Everything that is done for a whisper begins here: the second reading, the lips, the
    /// question whose whisper it is.
    var isWhisper: Bool { soundsWhispered && (!isOfOneMicrophone || nobody < 0.5) }
    /// Somebody whispered, also where it calls that too far away to be this person. Three microphones have to be
    /// surer than one: beside a colleague who talks they say a little of everything.
    var soundsWhispered: Bool { whisper >= (isOfOneMicrophone ? Self.whisperOfOneMicrophone : Self.whisperFrom) }
    /// Somebody spoke aloud, whoever it was, and the network is surer of that than of anything else.
    var soundsSpoken: Bool { voiceBeside + voiceAlone >= 0.5 }
    static let whisperFrom = 0.5
    /// The network was made for three microphones, but a whisper has no pitch in one either: it
    /// finds most of them, unless others are louder, and hardly ever takes a voice for one.
    static let whisperOfOneMicrophone = 0.1
    /// More than half of the loud part was somebody else's.
    var othersWereLouder: Bool { kept < -3 }
    /// Nobody else speaks in the room.
    var isAlone: Bool { max(whisperAlone, voiceAlone) >= 0.5 }

    /// The network got the sound of one microphone three times over (`ofOneMicrophone`).
    private(set) var isOfOneMicrophone = false
    /// The same for a take that only one microphone heard. How somebody spoke the network hears
    /// there, too. Where they are it can't, so that nobody spoke to this Mac it isn't believed.
    var ofOneMicrophone: AimSigns {
        var signs = self
        signs.isOfOneMicrophone = true
        return signs
    }

    /// So many decibels of the loud part are left at most where nobody spoke to this Mac.
    /// In a very quiet room the network says "nobody" about an ordinary voice, too, in 11 of
    /// 200 LibriSpeech sentences in computed rooms, and then it leaves the voice nearly whole.
    public static let mostKeptOfNobody: Double = -10
    /// So sure of "nobody" the network is only where the person really is silent, however much
    /// of a stranger it leaves: 0.9954 and more in every computed take that needs this line,
    /// and less wherever it was wrong about an ordinary voice whose words Voice Lock wrote.
    public static let surelyNobody: Double = 0.995
    /// Nobody spoke to this Mac. What was heard is somebody else's, or noise. Where Voice
    /// Lock heard none of the person's words either (`firstWords` is 0), the two agree.
    public func isNobody(firstWords: Int) -> Bool {
        isSurelyNobody || (!isOfOneMicrophone && nobody >= 0.5 && (firstWords == 0 || kept <= Self.mostKeptOfNobody))
    }

    /// The same for a person whose voice Ramble doesn't know. Nobody tells it then that the
    /// words are theirs, so only what is certain counts, however much of the sound is left.
    var isSurelyNobody: Bool { !isOfOneMicrophone && nobody >= Self.surelyNobody }

    /// The same of a take that was aimed piece by piece (`AimedPieces`). One piece in which
    /// the person spoke is enough against it, and so is a moment that no piece holds.
    public static func isNobody(_ pieces: [(range: Range<Int>, signs: AimSigns)], of count: Int, firstWords: Int) -> Bool {
        isEveryPiece(pieces, of: count) { $0.isNobody(firstWords: firstWords) }
    }

    static func isSurelyNobody(_ pieces: [(range: Range<Int>, signs: AimSigns)], of count: Int) -> Bool {
        isEveryPiece(pieces, of: count, \.isSurelyNobody)
    }

    private static func isEveryPiece(
        _ pieces: [(range: Range<Int>, signs: AimSigns)], of count: Int, _ holds: (AimSigns) -> Bool
    ) -> Bool {
        var end = 0
        for piece in pieces {
            guard piece.range.lowerBound == end, holds(piece.signs) else { return false }
            end = piece.range.upperBound
        }
        return end > 0 && end >= count
    }
}

/// One English whisper in the aimed sound, read twice: by the first recognizer with
/// Voice Lock, which knows whose words they are, and by the second one, which writes
/// better and knows no voices.
///
/// The network says whether the person speaks at all, Voice Lock whether it is them, and
/// the second one what they said. The rule was counted on practice takes and frozen on
/// 28 December 2026. It has no number to set. Only what "nobody" means was made narrower
/// after that (`AimSigns.isNobody`): it had kept ordinary sentences out.
public enum TwoReaders {
    public struct Word: Sendable, Equatable {
        public let text: String
        /// As sure as of the word's least certain piece that has a letter or a number.
        public let certainty: Double
        /// Seconds from the start of the take.
        public let start: Double
        public let end: Double

        public init(text: String, certainty: Double, start: Double, end: Double) {
            (self.text, self.certainty, self.start, self.end) = (text, certainty, start, end)
        }
    }

    /// The words of the first one, as the second one tells them.
    static func words(of first: ASRResult) -> [Word] {
        first.words.map { Word(text: $0.text, certainty: 1, start: $0.start, end: $0.end) }
    }

    /// What becomes of a take before the second one is asked.
    public enum Route: Sendable, Equatable {
        /// Nobody speaks to this Mac.
        case nobody
        /// Voice Lock heard none of the person's words, and somebody else is there whose
        /// words the second one would write.
        case blank
        /// Voice Lock heard none of the person's words in a quiet room. That is a whisper it
        /// missed, or somebody else's at this Mac: the ways back from silence, which ask
        /// the person's own whisper first, go on as without this rule.
        case today
        /// The second one reads it.
        case second
    }

    public static func route(_ signs: AimSigns, firstWords: Int) -> Route {
        if signs.isNobody(firstWords: firstWords) { return .nobody }
        if firstWords > 0 { return .second }
        return signs.isAlone ? .today : .blank
    }

    /// The first one's words don't say which language they are in: there are none, or three at
    /// most. Then the last dictation tells it, and where that was in another language, English
    /// is only a guess.
    static func isUnclear(_ first: String) -> Bool {
        wordCount(first) == 0 || SecondEar.mayBeShortEnglish(first)
    }

    static func isGuess(_ first: String, expectsEnglish: Bool) -> Bool { !expectsEnglish && isUnclear(first) }

    /// So sure the second one is of the middle word of an English whisper. Told to write
    /// English it writes some for a Russian one, too, but it doesn't believe in it: 3 of 155
    /// computed Russian whispers pass this line and 114 of 121 English ones, and of real
    /// English ones 97 of 100 alone in a room and 83 beside loud colleagues.
    static let sureOfEnglish = 0.8

    /// Whether the second one heard English, and not a language that it was asked to take for it.
    /// An Italian whisper comes back in Italian, so the caller looks at the language as well.
    static func isSureOfEnglish(_ second: [Word]) -> Bool {
        let sorted = second.map(\.certainty).sorted()
        return SecondEar.saysItsLanguage(second.map(\.text).joined(separator: " "))
            && sorted[sorted.count / 2] >= sureOfEnglish
    }

    /// Without marks that stand alone: three dots are no word.
    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count { EmptyTakeFallback.hasSpokenContent(String($0)) }
    }

    /// The second one's words, or nil where it lost more than half and the first one's stand.
    public static func text(firstWords: Int, second: [Word]) -> String? {
        let text = second.map(\.text).joined(separator: " ")
        return 2 * wordCount(text) >= firstWords ? text : nil
    }
}
