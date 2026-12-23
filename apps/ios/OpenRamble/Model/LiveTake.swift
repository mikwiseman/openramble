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
/// - **A look** (`LiveLooks`). At a breath the audio waiting to be written is
///   recognized so the person can read what they said. A look decides nothing:
///   the same audio is recognized again, with whatever follows it, at the next.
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
    private var looking: LiveLooks
    private var gaveUp = false

    init(parameters: Parameters = Parameters(), sampleRate: Int = 16_000) {
        self.parameters = parameters
        self.sampleRate = sampleRate
        segmenter = SpeechSegmenter(parameters: parameters.pieces, sampleRate: sampleRate)
        voice = QuietVoice(ordinary: parameters.pieces.speechPeak, faintest: parameters.pieces.speechPeak / 10)
        looking = LiveLooks(parameters: parameters.looks, sampleRate: sampleRate)
    }

    /// How much audio is waiting to be written.
    var waiting: Int { segmenter.pendingSampleCount }

    /// Hears one stretch of audio: its loudest sample and its length.
    ///
    /// `looks` is false while a look would be wasted: one is already being
    /// recognized, or nobody can see the page. The breath is not used up, so
    /// the look happens as soon as it may, if the quiet still lasts.
    mutating func hear(peak: Float, count: Int, looks: Bool = true) -> Step? {
        guard !gaveUp else { return nil }
        // Measured against the limit of this take, so that both rules below
        // keep the one they were found with.
        let limit = voice.limit(hearing: peak, for: Double(count) / Double(sampleRate))
        let peak = peak * parameters.pieces.speechPeak / limit
        if let cut = segmenter.observe(peak: peak, count: count) {
            looking.spent()
            return .keep(samples: cut)
        }
        let waiting = segmenter.pendingSampleCount
        guard waiting <= samples(parameters.longestWait) else {
            gaveUp = true
            return .giveUp
        }
        guard looking.hear(
            speech: peak >= parameters.pieces.speechPeak, count: count, waiting: waiting, allowed: looks
        ) else { return nil }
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
