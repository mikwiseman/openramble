import Foundation

/// Somebody's wish for voice processing. Ends for good with `close`.
protocol VoiceProcessingRequest: AnyObject {
    func close()
}

/// Knows who of ours reads the MacBook's own microphone, and is the only one who asks macOS
/// for its three channels or gives them back.
///
/// The three are there only while somebody asks macOS for voice processing. Each time that
/// begins or ends, macOS switches the microphone off for everybody, for a third of a second
/// and more, and whoever listens gets silence. While it lasts every other program hears the
/// MacBook 28 dB quieter, too.
///
/// So there is one rule: the three are on only while a take aims with them, or while nobody
/// of ours listens. Asking takes macOS most of a second, so nobody asks at a press: the first
/// word would be lost. Ramble asks when a take of somebody who whispers, or who speaks beside
/// others, is over, while its words are written, and the next one within a minute finds them
/// at once. A take that finds none has the ordinary microphone and begins as fast as ever.
/// They stay not a moment longer than until somebody wants the ordinary one: a take, a
/// recording, a lesson, another program.
///
/// Whoever sits down waits for a change that is under way, but not for ever. macOS runs on
/// a lane of its own here, and where it holds something up the ordinary microphone goes on
/// without the three.
final class MicrophoneOwner: @unchecked Sendable {
    /// What it needs of the device, so that tests need none.
    struct Microphone: Sendable {
        /// Asked last of all: nobody else listens.
        var isFree: @Sendable () -> Bool
        /// `nil`: macOS refused.
        var ask: @Sendable () -> (any VoiceProcessingRequest)?
        var hasThree: @Sendable () -> Bool
        /// Whether anybody listens, in this app or another.
        var isInUse: @Sendable () -> Bool
        /// Calls back each time somebody begins or ends. Returns what ends the calls.
        var watch: @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void
    }

    /// One reader, from before it opens the microphone until it has closed it.
    final class Seat: @unchecked Sendable {
        /// The microphone is 28 dB quieter than an ordinary one, and stays so until the
        /// take that aims is over. Then its format changes.
        let isQuiet: Bool
        private let left = OnceFlag()
        private let whenLeft: @Sendable () -> Void

        fileprivate init(isQuiet: Bool, whenLeft: @escaping @Sendable () -> Void) {
            (self.isQuiet, self.whenLeft) = (isQuiet, whenLeft)
        }

        func leave() { if left.claim() { whenLeft() } }

        deinit { leave() }
    }

    static let shared = MicrophoneOwner(makeReady: { ThreeMicEngineHolder.spare.keep($0) })

    /// How long a take waits for the channels once macOS was asked, or for one channel
    /// once they are given back.
    static let patience: Duration = .milliseconds(300)
    /// How long the three stay after a take: the next whisper begins at once then.
    static let keep: Duration = .seconds(60)
    /// After a take that came out with a hole, or no three channels. The second time it
    /// is over until the app starts again: nobody may lose words to it.
    static let rest: Duration = .seconds(3_600)
    /// The longest a whisper waits for a change that is under way: what macOS brings after the
    /// take has begun to listen costs it more words than a late start.
    static let limit: Duration = .milliseconds(1_500)
    /// The longest anybody else waits, who never asked for the three: for macOS to finish
    /// giving them back.
    static let ordinaryLimit: Duration = .milliseconds(400)

    private let lane = DispatchQueue(label: "is.waiwai.dictation.microphone-owner", qos: .userInteractive)
    private let patience: Duration, keep: Duration, moment: Duration, limit: Duration, ordinaryLimit: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Making what asks is the slow part, and nobody hears it: so it is made before a press.
    private let makeReady: @Sendable (Bool) -> Void

    /// Since when macOS is busy with a change. Read without the lane, which waits for macOS.
    private let news = NSLock()
    private var changesSince: ContinuousClock.Instant?
    /// Readers who gave up waiting and listen, while the lane doesn't know of them yet.
    private var unseen = 0

    // On the lane only.
    private var request: (any VoiceProcessingRequest)?
    private var microphone: Microphone?
    /// The one that the last press found, for the next time somebody asks.
    private var known: Microphone?
    private var stopWatching: (@Sendable () -> Void)?
    /// Takes that aim, and all others of ours who read the same microphone.
    private var aiming = 0, ordinary = 0
    private var isWanted = false
    /// The screen is locked, or the Mac sleeps. Over with the next press.
    private var isAway = false
    /// When a dictation last listened. The three are for the one that follows it, so nothing else
    /// asks for them: no recording that ends, no lesson, no switch in Settings.
    private var lastTake: ContinuousClock.Instant?
    /// A take had a hole, or the Mac was locked: nobody goes on with these three.
    private var isOver = false
    private var turn = 0
    private var failures = 0
    private var restsUntil: ContinuousClock.Instant?

    init(
        patience: Duration = MicrophoneOwner.patience, keep: Duration = MicrophoneOwner.keep, moment: Duration = .seconds(1),
        limit: Duration = MicrophoneOwner.limit, ordinaryLimit: Duration = MicrophoneOwner.ordinaryLimit,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        makeReady: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        (self.patience, self.keep, self.moment, self.now) = (patience, keep, moment, now)
        (self.limit, self.ordinaryLimit, self.makeReady) = (limit, ordinaryLimit, makeReady)
    }

    // MARK: - Sitting down

    /// Before a take opens its microphone. A seat: it has the three until it leaves. Without
    /// one the take has the ordinary microphone, and sits down for that. Nobody asks macOS here.
    /// - Parameter isWhisper: the person whispers, so it is worth waiting for them where they
    ///   are on their way.
    func aim(_ microphone: Microphone, isWhisper: Bool) -> Seat? {
        let press = Press(), limit = isWhisper ? limit : ordinaryLimit
        guard !isStuck(for: limit) else { return nil }
        lane.async { [self] in
            guard !press.isGone else { return }
            (known, isAway, turn) = (microphone, false, turn + 1)
            // Under a take that still closes, giving them back would tear a hole into this one.
            let hasThree = request != nil && (!isOver || aiming > 0) && microphone.hasThree()
            if !hasThree, aiming == 0 { close() }
            if press.answer(hasThree) {
                aiming += hasThree ? 1 : 0
            } else if hasThree, aiming == 0 {
                close(after: isWanted ? keep : .zero)
            }
        }
        guard press.wait(limit) == true else { return nil }
        return Seat(isQuiet: true) { [self] in lane.async { [self] in stopAiming() } }
    }

    /// Before anything else of ours opens the MacBook's own microphone. Where nobody aims it
    /// is the ordinary one when this returns.
    /// - Parameter isRecording: nobody speaks into it already, so it can wait for the answer.
    func sit(isRecording: Bool = false) -> Seat {
        let press = Press(), limit = isRecording ? limit : ordinaryLimit
        lane.async { [self] in
            ordinary += 1
            turn += 1
            let hadThree = request != nil
            if aiming == 0 { close() }
            // It gave up waiting and listens already, so it has the hole of this change.
            if !press.answer(aiming > 0) {
                news.withLock { unseen -= 1 }
                if hadThree, request == nil { fail() }
            }
        }
        let isQuiet = press.wait(isStuck(for: limit) ? .zero : limit)
        if isQuiet == nil { news.withLock { unseen += 1 } }
        return Seat(isQuiet: isQuiet ?? false) { [self] in
            lane.async { [self] in
                ordinary -= 1
                if !isRecording { lastTake = now() }
                afterATake { [self] in getReady() }
            }
        }
    }

    /// Asks for the next whisper, while nobody of ours listens.
    private func getReady() {
        guard isWanted, !isAway, let lastTake, now() - lastTake < Self.keep, mayTry, request == nil, aiming + ordinary == 0,
              let known, known.isFree(), news.withLock({ unseen <= 0 }) else { return }
        turn += 1
        changing {
            guard let asked = known.ask() else { return fail() }
            (request, microphone) = (asked, known)
            guard isSettled(until: { known.hasThree() }) else {
                close()
                return fail()
            }
            stopWatching = known.watch { [weak self] in self?.somebodyCameOrWent() }
        }
        guard request != nil else { return }
        close(after: keep)
        // A call may have begun while macOS was being asked.
        makeWay()
    }

    /// Our own microphone needs a moment until it counts as stopped, on a busy Mac a longer
    /// one. Whoever sits down meanwhile ends it.
    private func afterATake(_ look: @escaping @Sendable () -> Void) {
        look()
        for wait in [moment / 4, moment] {
            lane.asyncAfter(deadline: .now() + wait / .seconds(1)) { [self, turn] in
                if turn == self.turn { look() }
            }
        }
    }

    private func stopAiming() {
        aiming -= 1
        lastTake = now()
        guard aiming == 0 else { return }
        // Whoever of ours came meanwhile hears a quiet microphone, and opens it again.
        if ordinary > 0 || isOver { return close() }
        close(after: isWanted ? keep : .zero)
        // macOS tells only of the first who listens and of the last who stops, so nobody told
        // of a call that came under the take, and it is quiet still.
        for wait in [moment / 4, moment] {
            lane.asyncAfter(deadline: .now() + wait / .seconds(1)) { [self, turn] in
                if turn == self.turn { makeWay() }
            }
        }
    }

    // MARK: - Giving back

    /// Whether the next take is expected to want the three.
    /// - Parameters:
    ///   - atOnce: macOS is asked now. Else once the next take is over: whoever presses in the
    ///     second that macOS needs begins late.
    ///   - next: Ramble has just asked for a whisper, so macOS is asked for this microphone now.
    func want(_ wanted: Bool, atOnce: Bool = true, next: Microphone? = nil) {
        lane.async { [self] in
            let isNew = wanted && !isWanted
            isWanted = wanted
            if wanted, !mayTry { return }
            makeReady(wanted)
            if !wanted, aiming == 0 { close() }
            if let next { (known, isAway, lastTake) = (next, false, now()) }
            // The take that showed how they speak is over already.
            if isNew && atOnce || next != nil { return getReady() }
            // The looks after it are still to come (`afterATake`), and would ask for them now.
            if isNew, request == nil { turn += 1 }
        }
    }

    /// The screen is locked, or the Mac goes to sleep.
    func letGo() {
        lane.async { [self] in
            (isOver, isAway) = (request != nil, true)
            if aiming == 0 { close() }
        }
    }

    /// A take of the three has a hole in its sound, or they didn't start.
    func heardAHole() {
        lane.async { [self] in
            isOver = request != nil
            fail()
            // Told only after the take has left: nobody else would end it for a minute.
            if aiming == 0 { close() }
        }
    }

    private func somebodyCameOrWent() {
        lane.async { [self] in makeWay() }
    }

    /// Whoever else listens gets the ordinary microphone back. Under a take of ours nothing
    /// changes, or the take has the hole.
    private func makeWay() {
        guard aiming + ordinary == 0, let microphone, microphone.isInUse() else { return }
        close()
    }

    private func close(after wait: Duration) {
        let mine = turn
        lane.asyncAfter(deadline: .now() + wait / .seconds(1)) { [self] in
            if mine == turn, aiming == 0 { close() }
        }
    }

    /// Returns when the microphone is an ordinary one again: what starts before that is cut.
    private func close() {
        guard let request else { return }
        changing {
            stopWatching?()
            request.close()
            _ = isSettled(until: { microphone?.hasThree() != true })
            (self.request, microphone, stopWatching, isOver) = (nil, nil, nil, false)
        }
        if isWanted, mayTry { makeReady(true) }
    }

    // MARK: - Trying and waiting

    private var mayTry: Bool { failures < 2 && restsUntil.map { now() >= $0 } ?? true }

    private func fail() {
        failures += 1
        restsUntil = now() + Self.rest
    }

    private func isSettled(until isDone: () -> Bool) -> Bool {
        let end = now() + patience
        while !isDone() {
            guard now() < end else { return false }
            Thread.sleep(forTimeInterval: 0.002)
        }
        return true
    }

    /// Around everything that macOS may hold up.
    private func changing<Result>(_ change: () -> Result) -> Result {
        let before = news.withLock { () -> ContinuousClock.Instant? in
            defer { changesSince = changesSince ?? .now }
            return changesSince
        }
        defer { news.withLock { changesSince = before } }
        return change()
    }

    /// macOS has held up a change for longer than anybody waits. The lane stands behind it.
    private func isStuck(for limit: Duration) -> Bool {
        news.withLock { changesSince.map { .now - $0 >= limit } ?? false }
    }

    /// Somebody who waits for the lane, but not for ever.
    private final class Press: @unchecked Sendable {
        private let news = NSCondition()
        private var said: Bool?
        private var hasGone = false

        var isGone: Bool { news.withLock { hasGone } }

        /// `false`: nobody waits for it any more.
        func answer(_ answer: Bool) -> Bool {
            news.withLock {
                guard !hasGone else { return false }
                said = answer
                news.broadcast()
                return true
            }
        }

        func wait(_ limit: Duration) -> Bool? {
            news.withLock {
                let end = Date(timeIntervalSinceNow: limit / .seconds(1))
                while said == nil, news.wait(until: end) {}
                hasGone = said == nil
                return said
            }
        }
    }
}
