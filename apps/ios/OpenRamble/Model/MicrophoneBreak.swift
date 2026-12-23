import Foundation

/// Somebody else has the microphone in the middle of a take: a call, Siri, an
/// alarm. The take is paused and goes on by itself, or it is written when the
/// break lasts too long. MicrophoneBreak.kt has the same rule.
struct MicrophoneBreak: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case wait
        /// Try to have the microphone back.
        case goOn
        /// Write what was heard until then.
        case finish
    }

    /// A phone rings for 30 seconds at most before the mailbox answers
    /// (3GPP TS 22.082), and "I'll call you back" is over sooner than that.
    /// After a longer call nobody expects a microphone that opens by itself.
    static let limit: Duration = .seconds(45)
    /// Off the screen iOS lets an app without a microphone run for about half
    /// a minute. This much of it is kept to write the words in.
    static let timeToWrite: TimeInterval = 10

    /// The person had paused the take themselves, and so it stays.
    let wasPaused: Bool
    /// iOS said that the other one is done. It does not always say so.
    var isOver = false
    private let began: ContinuousClock.Instant
    private var tried: ContinuousClock.Instant?

    init(at now: ContinuousClock.Instant, wasPaused: Bool) {
        began = now
        self.wasPaused = wasPaused
    }

    /// `secondsLeft` is how long iOS lets the app run from now on.
    ///
    /// The limit comes first: an app that slept through a long call hears of
    /// its end when it wakes, and does not listen again.
    mutating func step(at now: ContinuousClock.Instant, secondsLeft: TimeInterval) -> Step {
        guard now - began < Self.limit, secondsLeft > Self.timeToWrite else { return .finish }
        // The other one can hold on to the microphone a moment longer.
        guard isOver, tried.map({ now - $0 >= .seconds(1) }) ?? true else { return .wait }
        tried = now
        return .goOn
    }
}
