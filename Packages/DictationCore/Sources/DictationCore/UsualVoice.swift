import Foundation

/// How much like his sample a person sounds on one microphone, and how loud, take
/// after take.
///
/// Voice Lock can say that nobody but a stranger spoke, and then a take stays
/// empty. Of a person whom his sample doesn't fit it says so, too: that was seen
/// with one of 277 people, and no sign in the take itself tells the two apart.
/// The person's other takes do. So a second recognizer may leave words out for
/// Voice Lock only where the sample has proven itself.
///
/// Numbers alone, no sound and no words. **They were chosen on practice takes.**
public struct UsualVoice: Codable, Sendable, Equatable {
    /// The reference selected when this microphone opened. Only the whole
    /// primary reading can supply the voice, even if a later take or a pause
    /// is recognized before insertion finishes.
    public struct Reading: Sendable {
        @TaskLocal public static var current: Reading?
        public let microphone: String
        public let sample: Date
        /// How far the microphone's input is turned up, in dB, once the system has told.
        let inputLevel = MeasurementBox<Double>()
        /// Whether several microphones were joined into the take's sound. It is up to 6 dB
        /// softer than one of them, and one of them heard the lesson: how loud the person
        /// was in it is held against nothing and not learned.
        let isJoined = MeasurementBox<Bool>()
        /// Whether the small network that aimed the microphones heard a whisper. Known before
        /// Voice Lock listens, which then follows the taught whisper (`WhisperMode.marks`).
        let heardWhisper = MeasurementBox<Bool>()
        public var isWhispered: Bool { heardWhisper.get() == true }
        var level: Double? { isJoined.get() == true ? nil : inputLevel.get() }
        private let heard = MeasurementBox<(voice: LeadingEarSource.Voice, loudness: Double?)>()

        init(microphone: String, sample: Date) {
            self.microphone = microphone
            self.sample = sample
        }

        /// - Parameter samples: the sound as it was recorded, 16 kHz.
        public func record(_ voice: LeadingEarSource.Voice, of samples: [Float] = []) {
            // It says nothing of their usual voice, and may be held against the other mark.
            guard !isWhispered else { return }
            heard.set((voice, UsualVoice.ordinary(in: voice).flatMap { PersonsQuarter.loudness(of: samples, by: $0) }))
        }

        public func teach(_ usual: inout [String: UsualVoice], ifCurrent current: Date?) -> Bool {
            guard current == sample, let heard = heard.get() else { return false }
            usual[microphone, default: UsualVoice(of: sample)].hear(
                heard.voice, of: sample, loudness: heard.loudness, level: level
            )
            return true
        }

        /// Whether Voice Lock confirmed this take as solo speech of the owner
        /// (no other speaker detected and median likeness at or above
        /// `UsualVoice.fits`), safe to teach the built-in three-microphone
        /// direction prior.
        public var isVerifiedSoloOwner: Bool {
            guard let heard = heard.get() else { return false }
            return !VoiceCleaning.summarize(marks: heard.voice.lock).shouldClean
                && (UsualVoice.likeness(of: heard.voice) ?? 0) >= UsualVoice.fits
        }
    }

    /// From here on the sample fits. Two of 277 people were below, all others at
    /// 0.41 to 0.8.
    static let fits = 0.4
    /// So many takes say something about a person.
    static let enough = 3
    /// The latest ones count, should his voice or his microphone change.
    static let kept = 9
    /// From here on a take is ordinary speech of the person and nobody else's. Of 1,600
    /// whispers one came so far, of 386 takes with only colleagues none, of the person's
    /// own soft speech 80 of 100 in English.
    static let surely = 0.6
    /// 5 s of it.
    static let surelyLong = 63
    /// So many of them say how loud he is.
    static let enoughLoudness = 5

    /// When the sample was read: another one begins anew.
    private var sample: Date
    private var likenesses: [Double] = []
    /// How loud he was in the latest sure takes, at one level of the input: turned up or
    /// down, it begins anew.
    private struct Loudness: Codable, Sendable, Equatable {
        let level: Double
        var decibels: [Double] = []

        func counts(at level: Double) -> Bool { abs(level - self.level) <= VoiceLockProfile.sameInput }
    }
    private var loudness: Loudness?

    public init(of sample: Date) { self.sample = sample }

    /// A take is over in which something was written.
    /// - Parameters:
    ///   - sample: when the sample was read that it was compared with.
    ///   - loudness: of the person, in dBFS, where they surely spoke in an ordinary voice.
    ///   - level: how far the microphone's input is turned up, in dB.
    public mutating func hear(
        _ voice: LeadingEarSource.Voice, of sample: Date, loudness: Double? = nil, level: Double? = nil
    ) {
        if sample != self.sample { self = Self(of: sample) }
        // With somebody else in it, it says little about him.
        guard !VoiceCleaning.summarize(marks: voice.lock).shouldClean, let likeness = Self.likeness(of: voice) else { return }
        likenesses = likenesses.suffix(Self.kept - 1) + [likeness]
        guard let loudness, let level else { return }
        var known = self.loudness.flatMap { $0.counts(at: level) ? $0 : nil } ?? Loudness(level: level)
        known.decibels = known.decibels.suffix(Self.kept - 1) + [loudness]
        self.loudness = known
    }

    /// How loud the person speaks here in an ordinary voice, in dBFS: the middle of their
    /// latest sure takes. Nothing before there are enough, or with the input turned up or
    /// down since.
    public func loudness(for sample: Date, level: Double?) -> Double? {
        guard sample == self.sample, let level, let loudness, loudness.counts(at: level),
              loudness.decibels.count >= Self.enoughLoudness else { return nil }
        return loudness.decibels.sorted()[(loudness.decibels.count - 1) / 2]
    }

    /// Whether Voice Lock can be believed when it doesn't find the person.
    public func isProven(for sample: Date) -> Bool {
        sample == self.sample && likenesses.count >= Self.enough
            && likenesses.sorted()[likenesses.count / 2] >= Self.fits
    }

    /// How like their ordinary voice every step of a take is, where the person surely
    /// speaks in it, and doesn't whisper.
    private static func ordinary(in voice: LeadingEarSource.Voice) -> [Float]? {
        let rows = stride(from: 0, to: voice.lock.count - 3, by: 4), both = voice.whisperSteps
        let spoken = both.isEmpty ? rows.map { voice.lock[$0 + 1] } : both.map(\.spokenLong)
        guard rows.count(where: { voice.lock[$0 + 3] > 0.5 }) >= surelyLong, spoken.allSatisfy(\.isFinite),
              let person = PersonsQuarter.likeness(of: spoken), person >= surely else { return nil }
        let places = PersonsQuarter.places(in: spoken)
        guard both.isEmpty || places.reduce(0, { $0 + Double(both[$1].whisperedLong) }) < person * Double(places.count)
        else { return nil }
        return spoken
    }

    /// In the middle over all steps with a voice, heard over a second and more.
    /// Nothing for a short word.
    private static func likeness(of voice: LeadingEarSource.Voice) -> Double? {
        let steps = stride(from: 0, to: voice.lock.count - 3, by: 4).filter { voice.lock[$0 + 3] > 0.5 }
        guard steps.count >= TaughtEnglish.shortest else { return nil }
        return steps.reduce(0) { $0 + Double(voice.lock[$1 + 1]) } / Double(steps.count)
    }
}
