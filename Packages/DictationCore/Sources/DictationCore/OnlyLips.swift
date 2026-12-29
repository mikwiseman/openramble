import Foundation

/// A dictation that nobody heard: what only the lips said.
///
/// Part of "Read my lips", in English only. The lips are asked wherever a take would end without a
/// word, whatever the reason: the whisper was softer than the room, a colleague was louder, or Voice
/// Lock refused the voice. What they are sure of is written like every other dictation, without a
/// question: a wrong word here and there is quickly corrected, and one click takes everything back. Below
/// the line too many would be wrong. Then nothing is written, and the person hears what helps.
/// Nothing learns from such a sentence, and it never presses Return.
///
/// `LipReading.sureness` tells whether anybody spoke at all. On films the reader was never
/// surer than -0.5 of a mouth that was closed or didn't move, and mostly over -0.35 of one
/// that talked. It says less about the words (`research/lip-team-2026-12`, "Without a sound").
enum OnlyLips {
    /// The surer half of all sentences.
    static let leastSureness = -0.32
    /// One or two words are found in any mouth that moves.
    static let fewestWords = 3
    /// No ear fills a gap here, so the face has to be there nearly all the time.
    static let mostlySeen = 0.8
    /// Nothing else is waited for. The next dictation ends it.
    static let patience: Duration = .seconds(6)

    static func isSure(_ said: LipReading) -> Bool {
        said.sureness >= leastSureness && said.sentence.split(whereSeparator: \.isWhitespace).count >= fewestWords
    }

    /// What an ear heard in a take that would end without a word: too softly, or nobody knew whose voice it was.
    struct Ear: Sendable, Equatable {
        /// What Ramble read there without Voice Lock.
        var text: String?
        /// The same from the English model, with how certain it is of each word. It writes something for every noise.
        var words: [TwoReaders.Word] = []
        var signs: AimSigns?
        /// Whether the last dictation was in English. For a whisper in another language the model writes English
        /// words, too, and doesn't believe in them (`TwoReaders.sureOfEnglish`).
        var expectsEnglish = true
        /// Told to write English it can come back in Italian.
        var isEnglish = true
        /// Voice Lock refused a voice in it, and it was no whisper: somebody else spoke aloud.
        var refusedAVoice = false

        /// Somebody whispered, and the words are certain. In an empty room they never are. For colleagues who
        /// talk they are, too, but then nobody whispers.
        var isCertain: Bool {
            guard let signs, isEnglish, words.count >= OnlyLips.fewestWords else { return false }
            guard expectsEnglish || TwoReaders.isSureOfEnglish(words) else { return false }
            let certainties = words.map(\.certainty).sorted()
            return signs.whisper >= AimSigns.whisperOfOneMicrophone && certainties[(certainties.count - 1) / 2] >= OnlyLips.leastCertainty
        }
        var english: String { words.map(\.text).joined(separator: " ") }
    }
    static let leastCertainty = 0.6

    /// What is written, or nil. An ear knows words better than lips do. So where the mouth in the picture
    /// said the same, nobody has to ask, and the ear's words are written. A whisper that is certain only
    /// needs a mouth that moved: then it was no colleague's.
    ///
    /// Where Voice Lock refused a voice and the mouth says what that voice said, somebody else sits at this Mac.
    /// "Only me" keeps their words out, so only another sentence is written: the person's, beside a colleague.
    static func sentence(_ said: LipReading, besides ear: Ear) -> String? {
        if ear.refusedAVoice {
            guard isSure(said), isComparable(said), !ear.words.isEmpty else { return nil }
            return LipTeam.agreement(said.sentence, ear.english) < KnownMouth.agrees ? said.sentence : nil
        }
        let heard = [ear.isEnglish ? ear.english : "", ear.text ?? ""].filter { !$0.isEmpty }
        if isComparable(said), let same = heard.first(where: { LipTeam.agreement(said.sentence, $0) >= KnownMouth.agrees }) { return same }
        if ear.isCertain, moved(said, with: ear.english) { return ear.english }
        return isSure(said) ? said.sentence : nil
    }

    /// Whether the mouth may have said `words`: their letters are a little alike, which hardly happens with
    /// anybody else's words, or the reader isn't sure, but of more than of a mouth that listens or laughs.
    /// Lips that are sure of something else said that.
    static func moved(_ said: LipReading, with words: String) -> Bool {
        isComparable(said) && LipTeam.agreement(said.sentence, words) >= 0.35 || said.sureness >= -0.7 && !isSure(said)
    }

    /// Two short words can be alike by chance.
    static func isComparable(_ said: LipReading) -> Bool { LipTeam.letters(said.sentence).count >= KnownMouth.fewestLetters }
}
