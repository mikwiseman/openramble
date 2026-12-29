import Foundation

/// Somebody's wish for voice processing. Ends for good with `close`.
protocol VoiceProcessingRequest: AnyObject {
    func close()
}

/// The MacBook's microphone gives its three channels only while somebody asks macOS for
/// voice processing. Each time that begins or ends, macOS switches the microphone off for
/// everybody, for a third of a second and more, and whoever listens gets silence. While it
/// lasts every other program hears the MacBook 28 dB quieter, too.
///
/// So it begins before a take listens, and ends only when nothing of ours does: a take
/// reads one microphone from its first sample to its last. Where the three don't come, the
/// ordinary microphone has the whole take. Between two whispers it stays on for a minute,
/// and not a moment longer than until another program wants the microphone. That program
/// gets the hole then, in its first second, instead of a quiet MacBook for good.
final class ThreeMicMode: @unchecked Sendable {
    /// What it needs of the device, so that tests need none.
    struct Microphone: Sendable {
        /// `nil`: macOS refused.
        var ask: @Sendable () -> (any VoiceProcessingRequest)?
        var hasThree: @Sendable () -> Bool
        /// Whether this app still listens somewhere.
        var isListening: @Sendable () -> Bool
        /// Whether anybody does.
        var isInUse: @Sendable () -> Bool
        /// Calls back each time somebody begins or ends. Returns what ends the calls.
        var watch: @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void
    }

    static let shared = ThreeMicMode(makeReady: { ThreeMicEngineHolder.spare.keep($0) })

    /// How long a take waits for the channels once macOS was asked.
    static let patience: Duration = .milliseconds(300)
    /// How long it stays on after a take: the next whisper begins at once then.
    static let keep: Duration = .seconds(60)
    /// After a take that came out with a hole, or no three channels. The second time it
    /// is over until the app starts again: nobody may lose words to it.
    static let rest: Duration = .seconds(3_600)
    /// Asking can't be called off. A Mac so busy that it takes longer than this has the
    /// ordinary microphone for a while.
    static let slow: Duration = .milliseconds(600)
    static let restWhenSlow: Duration = .seconds(600)

    private let lane = DispatchQueue(label: "is.waiwai.dictation.three-mic-mode", qos: .userInteractive)
    private let patience: Duration, keep: Duration, recheck: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Making what asks is the slow part, and nobody hears it: so it is made before a press.
    private let makeReady: @Sendable (Bool) -> Void

    // On the lane only.
    private var request: (any VoiceProcessingRequest)?
    private var microphone: Microphone?
    private var stopWatching: (@Sendable () -> Void)?
    private var isWanted = true
    /// A take had a hole: nobody goes on with these three.
    private var isSpoiled = false
    private var takes = 0
    private var turn = 0
    private var failures = 0
    private var restsUntil: ContinuousClock.Instant?

    init(
        patience: Duration = ThreeMicMode.patience, keep: Duration = ThreeMicMode.keep, recheck: Duration = .seconds(1),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        makeReady: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        (self.patience, self.keep, self.recheck, self.now) = (patience, keep, recheck, now)
        self.makeReady = makeReady
    }

    /// Whether the three are there because of us. Waits for a change that is under way, so
    /// that no microphone starts in the middle of it.
    var isOn: Bool { lane.sync { request != nil } }

    /// Before a take opens its microphone. `true`: the three are there, and stay until `end`.
    func begin(_ microphone: Microphone) -> Bool {
        lane.sync {
            turn += 1
            if request != nil, !isSpoiled, microphone.hasThree() {
                takes += 1
                return true
            }
            if takes == 0 { close() }
            guard mayTry, request == nil else { return false }
            let asks = now()
            guard let asked = microphone.ask() else {
                fail()
                return false
            }
            (request, self.microphone) = (asked, microphone)
            let end = now() + patience
            while !microphone.hasThree() {
                guard now() < end else {
                    close()
                    fail()
                    return false
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            // They are there now, so this take has them. The next ones don't wait so long.
            if now() - asks > Self.slow { restsUntil = now() + Self.restWhenSlow }
            stopWatching = microphone.watch { [weak self] in self?.somebodyCameOrWent() }
            takes += 1
            return true
        }
    }

    /// The microphone of a take that `begin` said yes to has stopped.
    func end() {
        lane.async { [self] in
            takes = max(0, takes - 1)
            if takes == 0 { close(after: isWanted ? keep : .zero) }
        }
    }

    /// Whether the next take is expected to want the three. If not, others get the ordinary
    /// microphone back as soon as nobody of ours listens.
    func want(_ wanted: Bool) {
        lane.async { [self] in
            isWanted = wanted
            if wanted, !mayTry { return }
            makeReady(wanted)
            if !wanted, takes == 0, request != nil {
                turn += 1
                close(after: .zero)
            }
        }
    }

    /// A recording of ours is about to need the ordinary microphone.
    func giveBack() {
        lane.sync { if takes == 0 { close() } }
    }

    /// A take of the three has a hole in its sound.
    func heardAHole() {
        lane.async { [self] in
            isSpoiled = request != nil
            fail()
        }
    }

    private var mayTry: Bool { failures < 2 && restsUntil.map { now() >= $0 } ?? true }

    private func fail() {
        failures += 1
        restsUntil = now() + Self.rest
    }

    /// Returns when the microphone is an ordinary one again: what starts before that is cut.
    private func close() {
        guard let request else { return }
        stopWatching?()
        request.close()
        let end = now() + patience
        while microphone?.hasThree() == true, now() < end { Thread.sleep(forTimeInterval: 0.002) }
        (self.request, microphone, stopWatching, isSpoiled) = (nil, nil, nil, false)
        if isWanted, mayTry { makeReady(true) }
    }

    private func somebodyCameOrWent() {
        lane.async { [self] in
            // Under a take of ours nothing changes, or the take has the hole.
            guard takes == 0, let microphone, microphone.isInUse(), !microphone.isListening() else { return }
            close()
        }
    }

    private func close(after wait: Duration) {
        let mine = turn
        lane.asyncAfter(deadline: .now() + wait / .seconds(1)) { [self] in
            guard mine == turn, takes == 0, request != nil else { return }
            // A take that lost the three may go on with the first of them. It would get the hole.
            if microphone?.isListening() == true { return close(after: recheck) }
            close()
        }
    }
}
