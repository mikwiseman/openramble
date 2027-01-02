import Foundation

/// One short reading after which Ramble knows a person: mostly three lines aloud, three whispered.
///
/// Each line is an ordinary dictation, so the microphone and the camera are on only while the key
/// is held, and whoever is through with it has learned the key, too. The lines aloud are the voice
/// lesson and the whispered ones the whisper lesson, both with the limits of `VoiceLockGate`.
///
/// Because Ramble knows which line stands on the screen, it can also tell what neither lesson
/// could: that it was this person who spoke and not a colleague, and whose mouth the camera saw.
public struct OneReading: Sendable {
    public enum Way: Sendable, Equatable { case aloud, whispered }

    /// Why a line didn't count, for the person to do better.
    public enum Trouble: Error, Sendable, Equatable {
        /// Nobody said anything.
        case nothing
        /// These aren't the words of the line.
        case otherWords
        case tooQuiet, tooNoisy, anotherVoice, notAWhisper, whisperTooFar
    }

    public enum Answer: Sendable, Equatable {
        case counts
        /// This line, or after two tries the next one.
        case again(Trouble)
    }

    /// What was said of a line, cut to its words.
    public struct Piece: Sendable, Equatable {
        public let samples: [Float]
        let stats: VoiceLockAudioStats
        let signs: VoiceLockWhisperSigns?
        let way: Way
    }

    /// Lips say it in English only, so the lines are English for everybody. Four of each, because
    /// whoever reads fast needs one more for the seconds of a lesson.
    static let aloud = [
        "This is my voice on an ordinary day, and only my computer is taking notes.",
        "When somebody else talks beside me, please leave their words where they are.",
        "Coffee machines, open offices and very long phone calls are all fine by me.",
        "I think out loud, the words appear, and the rest of the room stays out of it.",
    ]
    static let whispered = [
        "Now I whisper, and nobody at the next table knows what I am working on.",
        "My best ideas come quietly, so keep every word and leave the room out.",
        "Another line, soft and close, while the whole office goes on talking all around me.",
        "The others are two desks away, and this whole sentence stays between us.",
    ]

    /// How many letters of a line have to be heard. A line read aloud is heard nearly without a
    /// mistake, and with a colleague's words between it is a longer one.
    static let heardAloud = 0.6
    /// A whisper is heard worse, and its sound tells by itself that it is one.
    static let heardWhispered = 0.4
    static let tries = 2
    /// So many lines without a result, and it doesn't work here and now.
    static let mostMisses = 8
    /// The breath before the first word and after the last one.
    static let margin = 0.25
    /// For the number of reeds: what a line of the reading usually lasts.
    static let usualLine = 5.0

    private let localized: Bool
    private let spokenLines: [String]
    private let whisperedLines: [String]
    private let gate: VoiceLockGate
    /// The voice, once it is whole or was known before.
    public private(set) var voice: VoiceLockProfile?
    private var beginning: VoiceLockProfile?
    private var whisper: VoiceLockPendingMark?
    /// A whisper of this reading was refused. The limits of the second try hold from then on.
    private var wasRefused = false
    private var at = 0, tried = 0
    private(set) var misses = 0
    /// How many lines counted.
    public private(set) var done = 0
    public private(set) var last: Answer?

    /// What there is to read for somebody, or nil where Ramble knows their voice and their whisper.
    /// - Parameter known: the voice that was taught before.
    /// The camera exercise uses the English defaults. A voice-only lesson can
    /// use the same localized prompts as the spoken and whispered lessons.
    public init?(
        known: VoiceLockProfile?, gate: VoiceLockGate = VoiceLockGate(),
        spokenLines: [String] = [], whisperedLines: [String] = []
    ) {
        localized = !spokenLines.isEmpty || !whisperedLines.isEmpty
        self.spokenLines = spokenLines.isEmpty ? Self.aloud : spokenLines
        self.whisperedLines = whisperedLines.isEmpty ? Self.whispered : whisperedLines
        self.gate = gate
        if let known, known.isReady(requiredSeconds: gate.requiredEnrolledSeconds) { voice = known }
        guard voice?.hasWhisperedMark != true else { return nil }
    }

    /// How the next line is read, or nil where none is left.
    public var way: Way? {
        guard misses < Self.mostMisses, !isWhole else { return nil }
        return voice == nil ? .aloud : .whispered
    }

    public var line: String? {
        switch way {
        case .aloud: spokenLines[at % spokenLines.count]
        case .whispered: whisperedLines[at % whisperedLines.count]
        case nil: nil
        }
    }

    /// What was wrong with the line that stands there once more.
    public var trouble: Trouble? { if tried > 0, case let .again(why) = last { why } else { nil } }

    /// The line before it counted and was read in the same way.
    public var goesOn: Bool { at > 0 && last == .counts }

    /// Ramble knows the voice and the whisper.
    public var isWhole: Bool { voice?.hasWhisperedMark == true }

    /// How many lines there will be, as far as that can be told now.
    public var all: Int {
        func lines(_ needed: Double, _ have: Double) -> Int { max(1, Int(((needed - have) / Self.usualLine).rounded(.up))) }
        return switch way {
        case .aloud:
            done + lines(gate.requiredEnrolledSeconds, beginning?.enrolledSeconds ?? 0)
                + lines(VoiceLockExtraMark.whispered.requiredSeconds, 0)
        case .whispered: done + lines(VoiceLockExtraMark.whispered.requiredSeconds, whisper?.enrolledSeconds ?? 0)
        case nil: max(done, 1)
        }
    }

    // MARK: - A line

    /// The lip reader's tokenizer deliberately discards non-English letters.
    /// Compare the localized voice exercise in its own alphabet.
    private func letters(_ text: String) -> [Unicode.Scalar] {
        guard localized else { return LipTeam.letters(text) }
        return text.lowercased().unicodeScalars.filter { $0.properties.isAlphabetic }.map { $0 }
    }

    /// What of a take can teach, or what was wrong with it. Takes some time and changes nothing.
    public func piece(of samples: [Float], heard text: String, words: [WordTimestamp]) -> Result<Piece, Trouble> {
        guard let way, let line else { return .failure(.nothing) }
        let target = letters(line), heard = letters(text)
        let agreement = target.isEmpty || heard.isEmpty ? 0 : LipJoin.normalizedLevenshteinSimilarity(target, heard)
        let isLine = agreement >= (way == .aloud ? Self.heardAloud : Self.heardWhispered)
        let said = isLine ? Self.cut(samples, to: words) : samples
        let stats = VoiceLockGate.analyzeAudio(samples: said)
        // With the moments before and after it: a breath is told by how far it rises over the room.
        let signs = way == .whispered ? VoiceLockGate.lessonSigns(samples: samples) : nil
        let wrong = switch way {
        case .aloud: gate.diagnoseEnrollmentCandidate(stats: stats, samples: said)
        case .whispered:
            voice.flatMap {
                gate.diagnoseExtraMarkCandidate(
                    mode: .whispered, stats: stats, signs: signs, anchorProfile: $0, again: wasRefused
                )
            }
        }
        let hasWords = heard.count >= KnownMouth.fewestLetters
        if !isLine, hasWords, way == .aloud || !wasRefused { return .failure(.otherWords) }
        if let wrong { return .failure(Trouble(wrong, way)) }
        // Without a word nobody knows who that was. A whisper may well have none: Ramble
        // doesn't know this one yet.
        if way == .aloud, !isLine { return .failure(.otherWords) }
        return .success(Piece(samples: said, stats: stats.readAloud(seconds: Double(said.count) / 16_000), signs: signs, way: way))
    }

    private static func cut(_ samples: [Float], to words: [WordTimestamp]) -> [Float] {
        guard let first = words.map(\.start).min(), let last = words.map(\.end).max(), last > first else { return samples }
        let from = max(0, Int((first - margin) * 16_000)), to = min(samples.count, Int((last + margin) * 16_000))
        return from < to ? Array(samples[from..<to]) : samples
    }

    /// The line counts, or its voice isn't the one of the lines before.
    /// - Parameters:
    ///   - embedding: the numbers of its voice.
    ///   - microphone: which one heard it.
    public mutating func learn(_ piece: Piece, embedding: [Float], on microphone: String?, now: Date = Date()) -> Answer {
        guard piece.way == way else { return miss(.nothing) }
        switch piece.way {
        case .aloud:
            switch gate.enrollChecked(
                profile: beginning, embedding: embedding, stats: piece.stats, activeDeviceUID: microphone, now: now
            ) {
            case let .failure(why): return miss(Trouble(why, .aloud))
            case let .success(heard):
                beginning = heard
                if heard.isReady(requiredSeconds: gate.requiredEnrolledSeconds) { voice = heard }
            }
        case .whispered:
            guard let voice else { return miss(.nothing) }
            switch gate.enrollExtraMarkChecked(
                mode: .whispered, anchorProfile: voice, pending: whisper, embedding: embedding, stats: piece.stats,
                signs: piece.signs, again: wasRefused, now: now
            ) {
            case let .failure(why): return miss(Trouble(why, .whispered))
            case let .success(heard):
                whisper = heard.pending
                if let whole = heard.completedProfile { self.voice = whole }
            }
        }
        (at, tried, done, last) = (way == piece.way ? at + 1 : 0, 0, done + 1, .counts)
        return .counts
    }

    public mutating func miss(_ why: Trouble) -> Answer {
        (tried, misses) = (tried + 1, misses + 1)
        if way == .whispered { wasRefused = true }
        if tried >= Self.tries { (at, tried) = (at + 1, 0) }
        last = .again(why)
        return .again(why)
    }

    /// What was measured of the voice beside its numbers. The whisper stays as it is.
    public mutating func complete(_ whole: VoiceLockProfile) {
        guard whisper == nil, !isWhole, whole.isReady(requiredSeconds: gate.requiredEnrolledSeconds) else { return }
        voice = whole
    }

    /// Whether the lips said this line. In 8,722 pairs of a line with somebody else's lips, the
    /// nearest had 37 letters of 100 in common, and 74 of 100 whispered lines have half of them.
    public static func lipsSay(_ line: String, _ lips: String) -> Bool {
        LipTeam.letters(lips).count >= KnownMouth.fewestLetters && LipTeam.agreement(lips, line) >= KnownMouth.agrees
    }
}

extension OneReading.Trouble {
    init(_ why: VoiceLockEnrollmentRejection, _ way: OneReading.Way) {
        self = switch why {
        case .tooShort: .nothing
        case .tooQuiet: way == .whispered ? .whisperTooFar : .tooQuiet
        case .tooNoisy: .tooNoisy
        case .anotherVoice: .anotherVoice
        case .notAWhisper: .notAWhisper
        }
    }
}
