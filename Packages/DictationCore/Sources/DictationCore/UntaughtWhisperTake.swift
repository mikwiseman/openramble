import Foundation

/// Whether an empty take with Voice Lock on was a whisper that Ramble was never
/// taught, so that the whisper lesson is offered where it would say today that it
/// heard nothing. Asked of the quarter of the take most like the person
/// (`PersonsQuarter`), with the ordinary mark: a whisper is a little like them and
/// far softer than they were in their lesson.
///
/// Counted on 86 people whispering beside colleagues who talk, with only the voice
/// taught, 76 of their takes empty; half of the people chose, the others confirmed:
///
/// | of 100 | clear | clear or possible |
/// |---|---|---|
/// | empty whispers | 35 and 48 | 79 and 76 |
/// | empty takes in which only colleagues talk | 3 and 3 | 11 and 13 |
/// | 80 hard takes in an ordinary voice, most in a cafe | 1 | 1 |
///
/// The voiced share is not asked: it does not tell a whisper from speech. Without the
/// loudness, 26 of the 80 ordinary takes would pass for a whisper.
public enum UntaughtWhisperTake {
    /// Take must be strictly longer than this (seconds) so brief taps never trigger.
    public static let minimumDurationSeconds: Double = 1.5
    /// Standard dictation capture rate (Hz).
    public static let sampleRate: Int = 16_000
    /// Samples per 80 ms Voice Lock step (`ORE_SPEAKER_STEP_SAMPLES` at 16 kHz).
    public static let stepSamples: Int = 1_280
    /// Number of floats per FDDT row: `[sim_short, sim_long, rel_energy, voiced]`.
    public static let fddtStride: Int = 4
    /// Column index of the long-window likeness in FDDT.
    public static let longLikenessColumn: Int = 1

    /// So much like the person the quarter of a whisper is. Of colleagues alone 3 of
    /// 100 empty takes are, and a soft ordinary voice starts at 0.52.
    public static let clearLikeness = 0.25...0.45
    /// A whisper may lie here, too, and so may a colleague who sounds a little like
    /// the person: it counts once it happens again.
    public static let possibleLikeness = 0.20...0.50
    /// At least so many decibels softer than the lesson the quarter is.
    public static let leastSofterThanLessonDB: Double = 12
    /// Within so many seconds a second take that may be a whisper is one. A key
    /// pressed by mistake beside colleagues hardly ever comes twice.
    public static let againWithin: TimeInterval = 3_600

    static func isAgain(at now: Date, lastTime: Date?) -> Bool {
        lastTime.map { (0...againWithin).contains(now.timeIntervalSince($0)) } == true
    }

    /// What is known of how loud the person was in their lesson.
    public enum Lesson: Sendable, Equatable {
        /// In dBFS, on the same microphone with its input turned up as it is now.
        case sameInput(Double)
        /// On the same microphone, but turned up or down since, or nobody knows how far it
        /// was. An ordinary voice in a cafe is still told by it.
        case sameMicrophone(Double)
        /// On another one, or by a version that kept no loudness: nothing to compare.
        case unknown
    }

    /// Below this dBFS floor the quarter is silence, never a whisper.
    public static let silenceFloorDBFS: Double = -78.0

    public enum Reason: String, Sendable, Equatable {
        case clearWhisper
        case possibleWhisper
        case voiceLockOff
        case whisperAlreadyTaught
        case notEmpty
        case tooShort
        case missingLockMarks
        case silence
        case likenessOutOfRange
        case notSofterThanLesson
    }

    public struct Assessment: Sendable, Equatable {
        public let reason: Reason
        public let quarterLikeness: Double?
        public let quarterLoudnessDBFS: Double?
        public let lessonLoudnessDBFS: Double?
        public let softerByDB: Double?

        /// - Parameter lastTime: when a take was last one of the two, or nothing.
        public func offersLesson(at now: Date, lastTime: Date?) -> Bool {
            switch reason {
            case .clearWhisper: true
            case .possibleWhisper: isAgain(at: now, lastTime: lastTime)
            default: false
            }
        }

        /// Whether it speaks for a whisper at all.
        public var mayBeWhisper: Bool { reason == .clearWhisper || reason == .possibleWhisper }

        public init(
            reason: Reason,
            quarterLikeness: Double? = nil,
            quarterLoudnessDBFS: Double? = nil,
            lessonLoudnessDBFS: Double? = nil,
            softerByDB: Double? = nil
        ) {
            self.reason = reason
            self.quarterLikeness = quarterLikeness
            self.quarterLoudnessDBFS = quarterLoudnessDBFS
            self.lessonLoudnessDBFS = lessonLoudnessDBFS
            self.softerByDB = softerByDB
        }
    }

    /// True when `samples` is strictly longer than `minimumDurationSeconds`.
    public static func hasEnoughDuration(samples: [Float], sampleRate: Int = sampleRate) -> Bool {
        guard sampleRate > 0, !samples.isEmpty else { return false }
        return Double(samples.count) / Double(sampleRate) > minimumDurationSeconds
    }

    /// Returns the loudness (`rmsDBFS`) actually stored with the voice lesson's
    /// `.anchorClean` prototype, or `nil` for older lessons that kept none (never
    /// uses the synthesized `-24 dBFS` v1 fallback from `effectivePrototypes`).
    public static func keptLessonLoudnessDBFS(of profile: VoiceLockProfile?) -> Double? {
        guard let profile,
              let anchor = profile.prototypes.first(where: { $0.slot == .anchorClean && $0.isValid }),
              anchor.rmsDBFS.isFinite,
              anchor.rmsDBFS > silenceFloorDBFS else {
            return nil
        }
        return anchor.rmsDBFS
    }

    /// Extracts the Lock's long-window likeness column (`col 1`) from an FDDT buffer.
    public static func longLikenessColumn(from fddt: [Float]) -> [Float]? {
        guard !fddt.isEmpty,
              fddt.count.isMultiple(of: fddtStride),
              fddt.allSatisfy(\.isFinite) else {
            return nil
        }
        let count = fddt.count / fddtStride
        var column = [Float]()
        column.reserveCapacity(count)
        for step in 0..<count {
            column.append(fddt[step * fddtStride + longLikenessColumn])
        }
        return column
    }

    /// Computes RMS loudness (dBFS) over the given 80 ms step indices in `samples`,
    /// matching the energy-RMS definition of `VoiceLockGate.analyzeAudio` (`rmsDBFS`).
    public static func loudnessDBFS(
        of places: [Int],
        in samples: [Float],
        sampleRate: Int = sampleRate
    ) -> Double? {
        guard !places.isEmpty, !samples.isEmpty, sampleRate > 0 else { return nil }
        let perStep = sampleRate == Self.sampleRate
            ? stepSamples
            : max(1, Int((0.08 * Double(sampleRate)).rounded()))
        var sumSq = 0.0
        var count = 0
        for step in places where step >= 0 {
            let start = step * perStep
            guard start < samples.count else { continue }
            let end = min(start + perStep, samples.count)
            for idx in start..<end {
                let s = samples[idx]
                guard s.isFinite else { return nil }
                let clamped = Double(min(1.0, max(-1.0, s)))
                sumSq += clamped * clamped
            }
            count += end - start
        }
        guard count > 0 else { return nil }
        let rms = sqrt(sumSq / Double(count))
        return 20.0 * log10(max(rms, 1e-6))
    }

    /// What an empty take was.
    /// - Parameters:
    ///   - samples: its sound as it was recorded.
    ///   - fddt: what Voice Lock found in it, by the ordinary mark.
    public static func evaluate(
        isVoiceLockOn: Bool,
        hasWhisperedMark: Bool,
        wordCount: Int = 0,
        samples: [Float],
        sampleRate: Int = sampleRate,
        fddt: [Float],
        lesson: Lesson
    ) -> Assessment {
        guard isVoiceLockOn else { return Assessment(reason: .voiceLockOff) }
        guard !hasWhisperedMark else { return Assessment(reason: .whisperAlreadyTaught) }
        guard wordCount == 0 else { return Assessment(reason: .notEmpty) }
        guard hasEnoughDuration(samples: samples, sampleRate: sampleRate) else { return Assessment(reason: .tooShort) }
        guard let column = longLikenessColumn(from: fddt),
              let likeness = PersonsQuarter.likeness(of: column), likeness.isFinite else {
            return Assessment(reason: .missingLockMarks)
        }
        guard let loudness = loudnessDBFS(of: PersonsQuarter.places(in: column), in: samples, sampleRate: sampleRate),
              loudness.isFinite, loudness > silenceFloorDBFS else {
            return Assessment(reason: .silence, quarterLikeness: likeness)
        }
        let taught: Double? = switch lesson {
        case let .sameInput(decibels), let .sameMicrophone(decibels): decibels
        case .unknown: nil
        }
        func answer(_ reason: Reason) -> Assessment {
            Assessment(
                reason: reason, quarterLikeness: likeness, quarterLoudnessDBFS: loudness,
                lessonLoudnessDBFS: taught, softerByDB: taught.map { $0 - loudness }
            )
        }
        guard possibleLikeness.contains(likeness) else { return answer(.likenessOutOfRange) }
        if let taught, taught - loudness < leastSofterThanLessonDB { return answer(.notSofterThanLesson) }
        let isClear = clearLikeness.contains(likeness)
        return switch lesson {
        case .sameInput: answer(isClear ? .clearWhisper : .possibleWhisper)
        case .sameMicrophone: answer(isClear ? .clearWhisper : .likenessOutOfRange)
        case .unknown: answer(isClear ? .possibleWhisper : .likenessOutOfRange)
        }
    }

    /// The same for a take on `microphone`, as `VoiceLockProfileStore.deviceKey` names it.
    /// - Parameter sameInput: `VoiceLockProfile.lessonLoudness`, which is nothing where the
    ///   input isn't turned up as it was in the lesson, or where nobody knows.
    /// - Parameter level: how far the input is turned up now, in dB. The lesson would have been
    ///   so much louder or softer. Good enough for an offer, not for taking words away.
    public static func lesson(
        of profile: VoiceLockProfile, on microphone: String?, sameInput: Double?, level: Double? = nil
    ) -> Lesson {
        if let sameInput { return .sameInput(sameInput) }
        guard let microphone, !microphone.isEmpty, profile.enrolledDeviceUID == microphone,
              let kept = keptLessonLoudnessDBFS(of: profile) else { return .unknown }
        guard let level, level.isFinite,
              let then = profile.prototypes.first(where: { $0.slot == .anchorClean })?.inputDecibels
        else { return .sameMicrophone(kept) }
        return .sameMicrophone(kept + level - then)
    }
}
