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
/// - **A look.** At a breath, a third of a second of quiet after speech, the
///   audio waiting to be written is recognized so the person can read what
///   they said. Someone who talks on without a breath is looked at every four
///   seconds instead. A look decides nothing: the same audio is recognized
///   again, with whatever follows it, at the next look.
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
        /// Quiet this long after speech is a breath: time for a look.
        var breath: Duration = .milliseconds(300)
        /// Speech this long without a breath is looked at anyway. Such a look
        /// may end inside a word, which the next look puts right.
        var steady: Duration = .seconds(4)
        /// Less audio than this is not looked at. Below about two seconds the
        /// engine's answer is not to be trusted (`SpeechSegmenter.minimumSubmission`).
        var shortestLook: Duration = .seconds(2)
        /// More waiting audio than this is not looked at; it waits for the
        /// pause that makes it a piece.
        var longestLook: Duration = .seconds(30)
        /// A take with this much audio waiting and no pause to cut at stops
        /// being written as it goes.
        var longestWait: Duration = .seconds(60)
        /// Where a piece may end: the Mac's measured rule, unchanged.
        var pieces = SpeechSegmenter.Parameters()
        /// How many times louder each stretch is heard than it was recorded.
        /// The rule was measured on the app's microphone, which needs none.
        var lift: Float = 1

        /// The keyboard hears through a web page (`WebMicrophone`), whose
        /// sound comes without the system's voice processing, reported about
        /// 25 dB quieter than the app's. A voice the app hears near 0.2 then
        /// arrives near 0.01, under the 0.02 the rule calls speech: the rule
        /// found no breath to look at, and the words appeared only when the
        /// take ended. Raised twelve times, 22 dB, the voice is speech again
        /// and the room is still quiet. On a take lowered by 25 dB, anything
        /// from eight to twenty times found the same breaths the app finds in
        /// it. Only the rule hears the raised sound; the recording is kept as
        /// it was heard.
        static let keyboard = Parameters(lift: 12)

        /// True Whisper Mode: lowers the quiet-speech VAD floor so 1am pillow
        /// rambles trigger live previews and clean pause cuts without shouting.
        static let whisper: Parameters = {
            var pieces = SpeechSegmenter.Parameters()
            pieces.speechPeak = WhisperCalibration.linear(fromDB: -54) // ~0.002 vs 0.02 standard
            return Parameters(pieces: pieces, lift: 1)
        }()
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
    /// The length of the quiet now running, in samples.
    private var quiet = 0
    /// Whether anything was said since the last look, or the last piece.
    private var saidSinceLook = false
    /// Samples heard since speech resumed after the last look, or the last piece.
    private var sinceLook = 0
    private var gaveUp = false

    init(parameters: Parameters = Parameters(), sampleRate: Int = 16_000) {
        self.parameters = parameters
        self.sampleRate = sampleRate
        segmenter = SpeechSegmenter(parameters: parameters.pieces, sampleRate: sampleRate)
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
        let peak = peak * parameters.lift
        if let cut = segmenter.observe(peak: peak, count: count) {
            saidSinceLook = false
            return .keep(samples: cut)
        }
        let waiting = segmenter.pendingSampleCount
        guard waiting <= samples(parameters.longestWait) else {
            gaveUp = true
            return .giveUp
        }
        if peak >= parameters.pieces.speechPeak {
            // The four seconds count from the first word after a look, so a
            // long silence does not make that word a look of its own.
            if !saidSinceLook { sinceLook = 0 }
            saidSinceLook = true
            quiet = 0
        } else {
            quiet += count
        }
        sinceLook += count
        guard looks, saidSinceLook,
              quiet >= samples(parameters.breath) || sinceLook >= samples(parameters.steady),
              waiting >= samples(parameters.shortestLook),
              waiting <= samples(parameters.longestLook)
        else { return nil }
        saidSinceLook = false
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
