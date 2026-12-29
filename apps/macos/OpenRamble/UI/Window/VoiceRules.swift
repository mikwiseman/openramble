import DictationCore
import Foundation

/// Which mark `VoicePage` is teaching right now: the main spoken anchor or one
/// of the optional marks (whispered or second language).
enum VoiceTeachingStep: Equatable {
    case spoken
    case extra(VoiceLockExtraMark)

    var requiredSeconds: Int {
        switch self {
        case .spoken, .extra(.whispered): 12
        case .extra(.otherLanguage): 10
        }
    }

    var voiceThreshold: Float {
        switch self {
        case .extra(.whispered): ReadingPace.whisper
        case .spoken, .extra(.otherLanguage): ReadingPace.voice
        }
    }

    /// Enrollment credits whole accepted samples. A retry doesn't move the
    /// percentage, and an almost complete whisper mustn't round up to 100%.
    func progress(for seconds: Double) -> String {
        if self == .extra(.whispered) {
            let fraction = min(1, max(0, seconds / Double(requiredSeconds)))
            let share = (fraction * 100).rounded(.down) / 100
            return share.formatted(.percent.precision(.fractionLength(0)).locale(L10n.shared.language.locale))
        }
        let clamped = String(min(requiredSeconds, Int(seconds)))
        return requiredSeconds == 12 ? L10n.tr("%@ of 12 s", clamped) : L10n.mac("%@ of 10 s", clamped)
    }

    var readyLead: String {
        switch self {
        case .spoken:
            L10n.mac("Read this aloud, the way you usually talk. It takes about 15 seconds, and only once.")
        case .extra(.whispered):
            // The shared keys retain their wording. Every Mac Glossary,
            // including English, gives the whisper lesson its own copy.
            L10n.mac("Now whisper it, closer and in a quiet place. It takes about 12 seconds.")
        case .extra(.otherLanguage):
            L10n.mac("Read in your other language, the way you usually talk. It takes about 10 seconds.")
        }
    }

    var taughtLead: String {
        switch self {
        case .spoken:
            L10n.mac("Ramble knows your voice now, and leaves out most of what others say.")
        case .extra(.whispered):
            L10n.mac("Ramble knows your whisper too.")
        case .extra(.otherLanguage):
            L10n.mac("Ramble knows your other language too.")
        }
    }

    /// A whisper is judged against the person's own speech. A voice learned
    /// before that was measured can be read once more, when a whisper is about
    /// to be taught and at no other time. Reading it again starts the voice
    /// anew, so it isn't offered where another mark would be lost with it, nor to
    /// whoever has read aloud a moment ago.
    func offersVoiceFirst(for profile: VoiceLockProfile?, isContinuation: Bool = false) -> Bool {
        guard self == .extra(.whispered), !isContinuation, let profile else { return false }
        return profile.spokenVoicingRatio == nil && !profile.hasWhisperedMark && !profile.hasOtherLanguageMark
    }

    func line(at index: Int) -> String {
        switch self {
        case .spoken:
            let lines = ReadLine.readAloudLines
            let named = lines[index % lines.count]
            return L10n.tr(named)
        case .extra(.whispered):
            switch index % 4 {
            case 0: return L10n.mac("This is my quiet voice, late at night or close to the screen.")
            case 1: return L10n.mac("When I whisper to myself, keep my words and leave the room out.")
            case 2: return L10n.mac("Soft and steady, just a few more words until it knows me.")
            default: return L10n.mac("Close to the microphone in a quiet room, one last line.")
            }
        case .extra(.otherLanguage):
            switch index % 3 {
            case 0: return L10n.mac("Speak in your other language — read anything nearby, or say what you did today.")
            case 1: return L10n.mac("Keep talking in that language at your normal pace.")
            default: return L10n.mac("A few more seconds in your other language.")
            }
        }
    }
}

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

    /// How high the reeds stand under the line. A microphone that is turned down has two
    /// rows of its own between the buttons and the small print, and the reeds give them up.
    static func field(in sheet: CGFloat, showsLowMicrophone: Bool, showsLevel: Bool) -> CGFloat {
        let rows: CGFloat = (showsLowMicrophone ? 56 : 0) + (showsLevel ? 28 : 0)
        return min(380, max(rows > 0 ? 100 : 140, sheet - 364 - rows))
    }

    /// What the person can do so that it goes on.
    enum Advice: Equatable {
        case tooQuiet, tooNoisy, anotherVoice, notAWhisper, whisperTooFar, silence
        case noMicrophone, notSaved, denied

        var text: String {
            switch self {
            case .tooQuiet: L10n.tr("A little louder, or closer to the microphone.")
            case .tooNoisy: L10n.tr("Read in your normal voice. If it’s noisy, try a quieter spot.")
            case .anotherVoice: L10n.tr("Ramble heard someone else too. Read the line on your own.")
            case .notAWhisper: L10n.mac("Ramble still heard your voice. Whisper with breath only.")
            case .whisperTooFar: L10n.mac("Whisper a little closer to the microphone.")
            case .silence: L10n.tr("Ramble cannot hear you. Check the microphone.")
            case .noMicrophone: L10n.tr("Ramble cannot find a microphone.")
            case .notSaved: L10n.tr("Your voice couldn't be saved on this Mac.")
            case .denied: L10n.tr("The microphone is off for Ramble.")
            }
        }

        /// The line was heard and did not count: it is read once more.
        var asksAgain: Bool {
            self == .tooQuiet || self == .tooNoisy || self == .anotherVoice
                || self == .notAWhisper || self == .whisperTooFar
        }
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
            case .notAWhisper: self = .listening(enrolled: enrolled, line: line, advice: .notAWhisper)
            case .whisperTooFar: self = .listening(enrolled: enrolled, line: line, advice: .whisperTooFar)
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
    var lead: String { lead(for: .spoken) }

    func lead(for step: VoiceTeachingStep, isContinuation: Bool = false) -> String {
        if let advice {
            if advice == .anotherVoice, step == .extra(.whispered) {
                return L10n.mac("Whisper once more, closer to the microphone and in a quiet place.")
            }
            return advice.text
        }
        if self == .taught {
            return step.taughtLead
        }
        if isContinuation, step == .extra(.whispered) {
            return Self.whisperContinuationLead
        }
        return step.readyLead
    }

    private static var whisperContinuationLead: String {
        L10n.mac("Now the same, whispered. It takes about 12 seconds.")
    }

    /// Spoken once by VoiceOver (with the microphone closed) when the voice
    /// lesson goes on by itself to the whisper step.
    static var whisperContinuationAnnouncement: String {
        "\(L10n.tr("Your voice is saved. You can add your whisper later in Settings, too.")) \(whisperContinuationLead)"
    }

    /// Said by VoiceOver, and only with the microphone closed: anything that is
    /// spoken while it listens would be learned as the voice.
    var announcement: String? { announcement(for: .spoken) }

    func announcement(for step: VoiceTeachingStep) -> String? {
        switch self {
        case .taught, .stopped: lead(for: step)
        case .needsModel, .ready, .listening: nil
        }
    }

    /// The loudness that moves the reeds. The level of the teaching is the
    /// average of the samples, made 5.2 times larger.
    /// A whisper is as far under a voice as `whisperIsUnder`, and bends them as well.
    static func loudness(of teaching: AppState.VoiceLockTeachingState, isWhisper: Bool = false) -> Double {
        guard case let .listening(_, _, level, _, _) = teaching, level > 0 else { return 0 }
        return ReedField.loudness(decibels: 20 * log10(Double(level) / 5.2) + (isWhisper ? whisperIsUnder : 0))
    }

    private static let whisperIsUnder = 16.0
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
        if words.isEmpty { return (L10n.mac("If Ramble didn’t know your voice, it would write nothing."), "") }
        return words == Self.words(withVoice) ? nil : (L10n.mac("If Ramble didn’t know your voice, it would write this:"), without)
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
    /// Quieter threshold for whispered speech (~-54 dBFS) so whispering counts
    /// as live voice activity rather than silence.
    static let whisper: Float = 0.01

    let voiceThreshold: Float
    private var line = 0
    private var spoken: TimeInterval = 0
    private var last: TimeInterval?
    private var advice: VoiceStage.Advice?

    init(voiceThreshold: Float = Self.voice) {
        self.voiceThreshold = voiceThreshold
    }

    mutating func hear(level: Float, line: Int, advice: VoiceStage.Advice?, at time: TimeInterval) {
        let isNew = advice != self.advice && advice?.asksAgain == true
        // Judged once more and still not right, as the advice stays.
        let isAgain = advice?.asksAgain == true && spoken > Self.secondsForLine + 0.5
        if line != self.line || isNew || isAgain { spoken = 0 }
        self.line = line
        self.advice = advice
        if level > voiceThreshold, let last { spoken += min(0.2, max(0, time - last)) }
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
