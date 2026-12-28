import DictationCore
import Foundation

/// When to write down a take that is still being spoken.
///
/// Pure: the loudness of each stretch of audio goes in, and what to do with
/// the audio heard so far comes out. Nothing here reads a microphone, a clock
/// or the engine.
///
/// A running take is written in two ways, both only at a pause, because a cut
/// through speech loses words (see `SpeechSegmenter`, whose rule this builds on).
///
/// - **A look.** At a breath, and every few seconds of speech without one
///   (`LiveLooks`), the audio waiting to be written is recognized so the person
///   can read what they said. The same audio is recognized again, with whatever
///   follows it, at the next. But a person who stops the take has usually just
///   fallen silent, and then the look at that breath heard all of it: it is the
///   end of the take, and nobody waits for the same sound twice (`ending`).
/// - **A piece.** Once enough audio waits and the pause is long enough for the
///   Mac's own rule (`SpeechSegmenter`: 15 seconds and 0.7 of a second), the
///   audio up to the middle of the pause is finished. It is recognized once
///   more, for keeps, and leaves the buffer. This is what makes an hour of
///   speech cost a few seconds when it stops.
///
/// Speech that never pauses is never cut. After a minute without a pause the
/// take gives up on writing as it goes and is written whole when it ends,
/// exactly as a take was before this type existed.
struct LiveTake: Sendable, Equatable {
    struct Parameters: Sendable, Equatable {
        /// When to look: the shared rule.
        var looks = LiveLooks.Parameters()
        /// A take with this much audio waiting and no pause to cut at stops
        /// being written as it goes.
        var longestWait: Duration = .seconds(60)
        /// Where a piece may end: the Mac's measured rule, unchanged.
        var pieces = SpeechSegmenter.Parameters()
    }

    enum Step: Equatable, Sendable {
        /// Recognize the first `samples` of the waiting audio to show them.
        /// `ending` says whether the take may end with it.
        case look(samples: Int)
        /// The first `samples` of the waiting audio are a finished piece:
        /// recognize them for keeps and drop them from the buffer.
        case keep(samples: Int)
        /// Stop writing as the take goes; write it whole when it ends.
        case giveUp
    }

    let parameters: Parameters
    private let sampleRate: Int
    private var segmenter: SpeechSegmenter
    /// What counts as speech in this take: a whisper too, and a voice in the
    /// keyboard, which arrives about 25 dB quieter than in the app.
    private var voice: QuietVoice
    private var limit: Float
    /// The looks into speech. The breaths are read here.
    private var looking: LiveLooks
    /// The length of the quiet now running, in samples.
    private var quiet = 0
    /// The softest sound since the last loud one, which is the room, and the
    /// loudest one since the take might have ended.
    private var room = Float.infinity
    private var loudest: Float = 0
    /// Whether anything was said since the last breath that was looked at.
    private var said = false
    /// Whether what was heard last may have been a word too soft for speech.
    private var saidSoftly = false
    private var gaveUp = false

    /// How much of the waiting audio somebody has already listened to, when
    /// only quiet followed: up to the breath that was looked at, or nothing,
    /// when a finished piece holds everything said. `nil` as soon as the person
    /// goes on. This is the Mac's `SpeechSegmenter.speculativeEndOffset`, with
    /// the looks of the iPhone and the voice of this take.
    ///
    /// A last word can be softer than what counts as speech, and the engine's
    /// detector, which hears it beside the loud ones, misses many of those: 11
    /// of 44 that peak at 0.012, in a take that peaks at 0.25. But a word
    /// stands out of the quiet around it. So a sound twice as loud as the room
    /// is taken for one, and the next breath is looked at again.
    private(set) var ending: Int?

    init(parameters: Parameters = Parameters(), sampleRate: Int = 16_000) {
        self.parameters = parameters
        self.sampleRate = sampleRate
        segmenter = SpeechSegmenter(parameters: parameters.pieces, sampleRate: sampleRate)
        voice = QuietVoice(ordinary: parameters.pieces.speechPeak, faintest: parameters.pieces.speechPeak / 10)
        limit = parameters.pieces.speechPeak
        var steady = parameters.looks
        steady.breath = nil
        looking = LiveLooks(parameters: steady, sampleRate: sampleRate)
    }

    /// How much audio is waiting to be written.
    var waiting: Int { segmenter.pendingSampleCount }

    /// From here on it is speech, in this take.
    var speech: Float { limit }

    /// What is softer than this is no word, however softly it is said. What
    /// lies between it and speech may be one. The Mac's floor, lower for a
    /// quiet voice as the limit of speech is.
    var softest: Float {
        SpeechSegmenter.Parameters.defaultNeuralVADFloor * limit / parameters.pieces.speechPeak
    }

    /// Hears one stretch of audio: its loudest sample and its length.
    ///
    /// `looks` is false while a look would be wasted: a breath is already
    /// being looked at, or nobody can see the page. The breath is not used up,
    /// so the look happens as soon as it may, if the quiet still lasts.
    /// `steady` is false while a look into speech is still being recognized,
    /// so that another one waits. A breath does not wait for it.
    mutating func hear(peak: Float, count: Int, looks: Bool = true, steady: Bool = true) -> Step? {
        guard !gaveUp else { return nil }
        // Measured against the limit of this take, so that both rules below
        // keep the one they were found with.
        limit = voice.limit(hearing: peak, for: Double(count) / Double(sampleRate))
        let level = peak * parameters.pieces.speechPeak / limit
        let speaks = level >= parameters.pieces.speechPeak
        quiet += count
        // The last few samples of a buffer say nothing about the room.
        if count >= sampleRate / 20 { room = min(room, peak) }
        if ending != nil || saidSoftly { loudest = max(loudest, peak) }
        let standsOut = loudest > max(softest, room * 2)
        if speaks || standsOut {
            // After a piece a soft sound alone is no reason for a look.
            said = said || speaks || (ending ?? 0) > 0
            saidSoftly = !speaks
            ending = nil
            quiet = 0
            loudest = 0
        }
        if speaks { room = .infinity }
        if let cut = segmenter.observe(peak: level, count: count) {
            looking.spent()
            said = false
            // A soft word may have come after the cut.
            ending = saidSoftly ? nil : 0
            return .keep(samples: cut)
        }
        let waiting = segmenter.pendingSampleCount
        guard waiting <= samples(parameters.longestWait) else {
            gaveUp = true
            ending = nil
            return .giveUp
        }
        if looking.hear(speech: speaks, count: count, waiting: waiting, allowed: looks && steady && speaks) {
            return .look(samples: waiting)
        }
        guard looks, said, let breath = parameters.looks.breath, quiet >= samples(breath),
              waiting >= samples(parameters.looks.shortest), waiting <= samples(parameters.looks.longest)
        else { return nil }
        looking.spent()
        said = false
        ending = waiting
        return .look(samples: waiting)
    }

    /// Whether audio of this length can be recognized on its own. A shorter
    /// tail is recognized together with the piece before it.
    func standsAlone(_ count: Int) -> Bool {
        // A final 2.76 s of speech decoded blank in isolation and correctly
        // with the preceding phrase. Leave the preview cadence unchanged.
        count >= samples(max(.seconds(3), parameters.pieces.minimumSubmission))
    }

    private func samples(_ duration: Duration) -> Int {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return Int(seconds * Double(sampleRate))
    }
}
