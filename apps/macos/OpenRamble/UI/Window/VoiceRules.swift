import DictationCore
import Foundation

/// How far the teaching of a voice is. Only what the page shows: how loud it is
/// comes many times a second and goes to the field alone.
enum VoiceStage: Equatable {
    /// The small model that tells voices apart is not on this Mac yet.
    case needsModel
    case ready
    case listening(enrolled: Double, line: Int, advice: Advice?)
    /// The microphone is closed, and this is why.
    case stopped(Advice)
    case taught

    /// What the person can do so that it goes on.
    enum Advice: Equatable {
        case tooQuiet, tooNoisy, anotherVoice, silence
        case noMicrophone, notSaved, denied

        var text: String {
            switch self {
            case .tooQuiet: L10n.tr("A little louder, or closer to the microphone.")
            case .tooNoisy: L10n.tr("It is loud here. Try once more, or do this somewhere quieter.")
            case .anotherVoice: L10n.tr("Ramble heard someone else too. Read the line on your own.")
            case .silence: L10n.tr("Ramble cannot hear you. Check the microphone.")
            case .noMicrophone: L10n.tr("Ramble cannot find a microphone.")
            case .notSaved: L10n.tr("Your voice couldn't be saved on this Mac.")
            case .denied: L10n.tr("The microphone is off for Ramble.")
            }
        }

        /// The line was heard and did not count: it is read once more.
        var asksAgain: Bool { self == .tooQuiet || self == .tooNoisy || self == .anotherVoice }
    }

    /// `isKnown`: the voice was taught before, and only the model was missing.
    init(_ teaching: AppState.VoiceLockTeachingState, isModelReady: Bool, isKnown: Bool = false) {
        switch teaching {
        case .completed:
            self = .taught
        case .microphoneDenied:
            self = .stopped(.denied)
        case let .listening(enrolled, _, _, line, feedback):
            // These two come with the microphone already closed.
            switch feedback {
            case .microphoneMissing: self = .stopped(.noMicrophone)
            case .notSaved: self = .stopped(.notSaved)
            case .tooQuiet: self = .listening(enrolled: enrolled, line: line, advice: .tooQuiet)
            case .tooNoisy: self = .listening(enrolled: enrolled, line: line, advice: .tooNoisy)
            case .anotherVoice: self = .listening(enrolled: enrolled, line: line, advice: .anotherVoice)
            case .silence: self = .listening(enrolled: enrolled, line: line, advice: .silence)
            case nil: self = .listening(enrolled: enrolled, line: line, advice: nil)
            }
        case .idle:
            self = !isModelReady ? .needsModel : isKnown ? .taught : .ready
        }
    }

    /// The microphone is open. Red is shown only then.
    var isListening: Bool { if case .listening = self { true } else { false } }

    var line: Int { if case let .listening(_, line, _) = self { line } else { 0 } }

    var advice: Advice? {
        switch self {
        case let .listening(_, _, advice): advice
        case let .stopped(advice): advice
        case .needsModel, .ready, .taught: nil
        }
    }

    /// The line over the sentence: what to do, what went wrong, or that it is
    /// done.
    var lead: String {
        if let advice { return advice.text }
        return self == .taught
            ? L10n.mac("Ramble knows your voice. In a loud room it now hears only you.")
            : L10n.mac("Read this aloud, the way you usually talk. It takes about 15 seconds, once.")
    }

    /// Said by VoiceOver, and only with the microphone closed: anything that is
    /// spoken while it listens would be learned as the voice.
    var announcement: String? {
        switch self {
        case .taught, .stopped: lead
        case .needsModel, .ready, .listening: nil
        }
    }

    /// The loudness that moves the reeds. The level of the teaching is the
    /// average of the samples, made 5.2 times larger.
    static func loudness(of teaching: AppState.VoiceLockTeachingState) -> Double {
        guard case let .listening(_, _, level, _, _) = teaching, level > 0 else { return 0 }
        return ReedField.loudness(decibels: 20 * log10(Double(level) / 5.2))
    }
}

/// What Ramble writes of the lines that were just read, in a café with a
/// stranger beside the person.
struct CafeVisit: Equatable, Sendable {
    let withVoice: String
    let without: String
    /// 16 kHz mono, for whoever wants to hear it.
    let sound: [Float]

    static var lead: String {
        L10n.mac("Ramble knows your voice. In a café, with a stranger talking beside you, it writes this:")
    }

    /// The sentence under it and the text written without the voice. Nothing
    /// where that is word for word the same.
    var other: (title: String, text: String)? {
        let words = Self.words(without)
        if words.isEmpty { return (L10n.mac("Without your voice it would write nothing."), "") }
        return words == Self.words(withVoice) ? nil : (L10n.mac("Without your voice it would write this:"), without)
    }

    private static func words(_ text: String) -> [Substring] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }
    }
}

/// Which words of the line have been read. Ramble does not know the words here,
/// it only hears that somebody speaks, so they turn to ink at the pace of the
/// voice and wait when it waits.
struct ReadingPace: Equatable {
    /// So much speech is taken from the microphone at once and judged.
    static let secondsForLine = 3.5
    /// Under this it is the room and not a voice.
    static let voice: Float = 0.08

    private var line = 0
    private var spoken: TimeInterval = 0
    private var last: TimeInterval?
    private var advice: VoiceStage.Advice?

    mutating func hear(level: Float, line: Int, advice: VoiceStage.Advice?, at time: TimeInterval) {
        let isNew = advice != self.advice && advice?.asksAgain == true
        // Judged once more and still not right, as the advice stays.
        let isAgain = advice?.asksAgain == true && spoken > Self.secondsForLine + 0.5
        if line != self.line || isNew || isAgain { spoken = 0 }
        self.line = line
        self.advice = advice
        if level > Self.voice, let last { spoken += min(0.2, max(0, time - last)) }
        last = time
    }

    /// How many words of a line of `count` have been read.
    func words(of count: Int) -> Int {
        min(count, Int(Double(count) * spoken / Self.secondsForLine))
    }
}

/// A line to read, parted where the voice is.
struct ReadLine: Equatable {
    /// The first two are written in the café. The model knows all their words;
    /// it was never taught the name Ramble.
    static let readAloudLines: [String] = [
        "This is my voice on an ordinary day, at an ordinary pace.",
        "When someone else speaks, leave their words where they are.",
        "Coffee machines, open offices and trains are all fine by me.",
        "I talk, Ramble types, and the room stays out of it.",
    ]

    let read: String
    let rest: String

    static func count(_ line: String) -> Int { line.split(whereSeparator: \.isWhitespace).count }

    init(_ line: String, words: Int) {
        guard words > 0 else {
            read = ""
            rest = line
            return
        }
        var left = words
        var end = line.endIndex
        var isInWord = false
        for index in line.indices {
            if line[index].isWhitespace {
                if isInWord { left -= 1 }
                isInWord = false
                if left == 0 {
                    end = index
                    break
                }
            } else {
                isInWord = true
            }
        }
        read = String(line[..<end])
        rest = String(line[end...])
    }
}
