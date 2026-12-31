import Foundation

/// A dictation that nobody heard: what only the lips said.
///
/// Part of "Read my lips", in English only. The lips are asked wherever a take would end without a
/// word, whatever the reason: the whisper was softer than the room, a colleague was louder, or Voice
/// Lock refused the voice. What they read is written like every other dictation, without a question,
/// and one click takes it back. Nothing learns from such a sentence, and it never presses Return.
///
/// Whoever held the key and spoke wants their words, also where Ramble isn't sure of them. So the
/// question is whether somebody spoke (`talked`), not whether every word is right. Only a mouth that
/// didn't speak writes nothing. Where English is only a guess the reader has to be sure (`isSure`):
/// it reads English off every mouth, whatever language it speaks.
enum OnlyLips {
    /// The surer half of all sentences.
    static let leastSureness = -0.32
    /// One or two words are found in any mouth that moves.
    static let fewestWords = 3
    /// No ear fills a gap here, so the face has to be there nearly all the time from the camera's first picture on.
    static let mostlySeen = 0.8
    /// Nothing else is waited for. The next dictation ends it.
    static let patience: Duration = .seconds(6)

    static func isSure(_ said: LipReading) -> Bool {
        said.sureness >= leastSureness && isAGuess(said.sentence)
    }

    /// Whether the mouth spoke, however little is known of its words. One that listens, laughs or chews
    /// is read as "okay okay okay" or "thank you", and the reader hardly believes in it.
    static func talked(_ said: LipReading) -> Bool {
        said.sureness >= -0.65 && isAGuess(said.sentence)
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
        /// Somebody whispered in a room where nobody talks, so what an ear made of it is the person's, too.
        var heardOneWhisper = false
        /// The person's own soft voice, as far as anybody can tell (`BlankWhisper.mayBeASoftVoice`).
        var isTheirSoftVoice = false
        /// Voice Lock refused a voice in it, and it was no whisper: somebody else spoke aloud.
        var refusedAVoice = false
        /// Somebody spoke aloud in it, whoever whispered there. Without Voice Lock the louder of the two is heard.
        var isBesideAVoice = false

        /// Somebody whispered, and the words are certain. In an empty room they never are.
        var isCertain: Bool {
            guard signs?.soundsWhispered == true, isEnglish, words.count >= OnlyLips.fewestWords else { return false }
            guard !EnglishEyesRule.loops(english) else { return false }
            guard expectsEnglish || TwoReaders.isSureOfEnglish(words) else { return false }
            let certainties = words.map(\.certainty).sorted()
            return certainties[(certainties.count - 1) / 2] >= OnlyLips.leastCertainty
        }
        var english: String { words.map(\.text).joined(separator: " ") }
    }
    static let leastCertainty = 0.6

    /// What is written, or nil. An ear knows words better than lips do. So where the mouth in the picture
    /// said the same, nobody has to ask, and the ear's words are written. A whisper that is certain only
    /// needs a mouth that moved: then it was no colleague's. Then come lips that are sure. Where nobody is, the
    /// mouth has to have spoken, and a weak guess of an ear still beats the lips': where it is a little like
    /// theirs, or where nobody else was in the sound. What is left are the lips' own words.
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
        if ear.isCertain, moved(said, with: ear.english, besideAVoice: ear.isBesideAVoice) { return ear.english }
        if isSure(said) { return said.sentence }
        guard talked(said) else { return nil }
        // After another language the English model writes English for that one, too, and doubts it.
        let isDoubted = !ear.expectsEnglish && !TwoReaders.isSureOfEnglish(ear.words)
        let guesses = isDoubted ? [ear.text ?? ""] : heard
        if isComparable(said), let near = guesses.first(where: { LipTeam.agreement(said.sentence, $0) >= alike }) { return near }
        if ear.heardOneWhisper || ear.isTheirSoftVoice, let guess = guesses.first(where: isAGuess) { return guess }
        return ear.expectsEnglish ? said.sentence : nil
    }

    /// Hardly ever are so many letters the same in anybody else's words.
    static let alike = 0.35

    /// Words that may be a sentence. For a room without a voice ears write one word, or the same few over and over.
    static func isAGuess(_ sentence: String) -> Bool {
        let words = Self.words(sentence)
        return Set(words).count >= fewestWords && LipTeam.repetition(words) < 1.0 / 3
    }

    static func words(_ sentence: String) -> [String] {
        sentence.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
    }

    /// Whether the mouth may have said `words`: their letters are a little alike, which hardly happens with
    /// anybody else's words, or it spoke and the reader isn't sure of the words. Lips that are sure of something
    /// else said that, and beside a mouth that listens or laughs it was a colleague's whisper. Beside somebody who
    /// talks a mouth that spoke isn't enough: it whispered, and the words are the other's.
    static func moved(_ said: LipReading, with words: String, besideAVoice: Bool = false) -> Bool {
        isComparable(said) && LipTeam.agreement(said.sentence, words) >= alike || !besideAVoice && talked(said) && !isSure(said)
    }

    /// Two short words can be alike by chance.
    static func isComparable(_ said: LipReading) -> Bool { LipTeam.letters(said.sentence).count >= KnownMouth.fewestLetters }
}
