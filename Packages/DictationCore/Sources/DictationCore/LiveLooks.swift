import Foundation

/// When the words of a running take are recognized just to be read.
///
/// Pure, like `SpeechSegmenter`: whether a stretch of audio held speech goes
/// in, and whether this is a moment to look comes out. The iPhone and the Mac
/// share it, each with its own pace.
///
/// A look comes at a breath, a third of a second of quiet after speech.
/// Someone who talks on without a breath is looked at every few seconds
/// instead; such a look may end inside a word.
public struct LiveLooks: Sendable, Equatable {
    public struct Parameters: Sendable, Equatable {
        /// Quiet this long after speech is a breath: time for a look. Nil when
        /// somebody else reads the breaths: the Mac recognizes every pause for
        /// the take itself (`SpeechSegmenter.Event.startSpeculative`).
        public var breath: Duration?
        /// Speech this long without a breath is looked at anyway. Such a look
        /// may end inside a word, which the next look puts right.
        public var steady: Duration
        /// Less audio than this is not looked at. Below about two seconds the
        /// engine's answer is not to be trusted (`SpeechSegmenter.minimumSubmission`).
        public var shortest: Duration
        /// More waiting audio than this is not looked at; it waits for the
        /// pause that makes it a piece.
        public var longest: Duration

        public init(
            breath: Duration? = .milliseconds(300),
            steady: Duration = .seconds(4),
            shortest: Duration = .seconds(2),
            longest: Duration = .seconds(30)
        ) {
            self.breath = breath
            self.steady = steady
            self.shortest = shortest
            self.longest = longest
        }

        /// The Mac's pace. It recognizes every pause for the take itself, so
        /// only speech without a pause is looked at, however long it lasts:
        /// a look hears no more than its last seconds.
        ///
        /// Measured over 30 recordings: a word is shown a second after it was
        /// said, nine of ten within two, for about 4% of the engine's time.
        public static let betweenPauses = Parameters(
            breath: nil, steady: .milliseconds(1_500), shortest: .seconds(1), longest: .seconds(3_600)
        )
    }

    public let parameters: Parameters
    private let sampleRate: Int
    /// The length of the quiet now running, in samples.
    private var quiet = 0
    /// Whether anything was said since the last look, or the last piece.
    private var said = false
    /// Samples heard since speech resumed after the last look, or the last piece.
    private var since = 0

    public init(parameters: Parameters = Parameters(), sampleRate: Int = 16_000) {
        self.parameters = parameters
        self.sampleRate = sampleRate
    }

    /// Hears one stretch of audio: whether it held speech, its length, and how
    /// much audio waits with it.
    ///
    /// `allowed` is false while a look would be wasted: one is already being
    /// recognized, or nobody can see the words. The breath is not used up, so
    /// the look happens as soon as it may, if the quiet still lasts.
    public mutating func hear(speech: Bool, count: Int, waiting: Int, allowed: Bool = true) -> Bool {
        if speech {
            // The seconds count from the first word after a look, so a long
            // silence does not make that word a look of its own.
            if !said { since = 0 }
            said = true
            quiet = 0
        } else {
            quiet += count
        }
        since += count
        guard allowed, said,
              parameters.breath.map({ quiet >= samples($0) }) == true || since >= samples(parameters.steady),
              waiting >= samples(parameters.shortest),
              waiting <= samples(parameters.longest)
        else { return false }
        said = false
        return true
    }

    /// Everything said so far was read some other way: it is a finished piece,
    /// or somebody recognized it already.
    public mutating func spent() { said = false }

    /// Someone just asked to see the words now. Looks right away if there is
    /// enough unspent speech waiting, without waiting for the next steady
    /// interval or the next audio frame (for instance while paused).
    public mutating func lookNow(waiting: Int, allowed: Bool = true) -> Bool {
        guard allowed, said,
              waiting >= samples(parameters.shortest),
              waiting <= samples(parameters.longest)
        else { return false }
        said = false
        return true
    }

    /// The same speech history with updated look parameters.
    public func with(parameters: Parameters) -> LiveLooks {
        var next = LiveLooks(parameters: parameters, sampleRate: sampleRate)
        next.quiet = quiet
        next.said = said
        next.since = since
        return next
    }

    private func samples(_ duration: Duration) -> Int {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return Int(seconds * Double(sampleRate))
    }
}
