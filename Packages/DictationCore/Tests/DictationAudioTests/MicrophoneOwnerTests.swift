@testable import DictationAudio
import Foundation
import XCTest

final class MicrophoneOwnerTests: XCTestCase {
    /// macOS as it is: one microphone, and each change of its channels is a hole for whoever
    /// listens at that moment.
    private final class Mac: @unchecked Sendable {
        final class Request: VoiceProcessingRequest {
            let mac: Mac
            init(_ mac: Mac) { self.mac = mac }
            func close() { mac.change(asks: false) }
        }

        private let lock = NSLock()
        private var ours = 0, others = 0, hasThree = false, isFree = true
        private var tell: (@Sendable () -> Void)?
        private var _holes = 0, _asked = 0, _closed = 0
        private let refuses: Bool, brings: Bool, takesLong: @Sendable () -> Void
        init(refuses: Bool = false, brings: Bool = true, takesLong: @escaping @Sendable () -> Void = {}) {
            (self.refuses, self.brings, self.takesLong) = (refuses, brings, takesLong)
        }

        var holes: Int { lock.withLock { _holes } }
        var asked: Int { lock.withLock { _asked } }
        var closed: Int { lock.withLock { _closed } }
        var isOrdinary: Bool { lock.withLock { !hasThree } }

        func change(asks: Bool) {
            lock.withLock {
                if asks { _asked += 1 } else { _closed += 1 }
                if ours > 0 { _holes += 1 }
                hasThree = asks && brings
            }
        }

        func listen(_ begins: Bool) { change { ours += begins ? 1 : -1 } }

        /// A call, or any other program.
        func otherListens(_ begins: Bool) { change { others += begins ? 1 : -1 } }

        func pressIsOver() { lock.withLock { isFree = false } }

        /// macOS tells of the first one who listens and of the last one who stops, and of
        /// nobody between them.
        private func change(_ who: () -> Void) {
            lock.withLock { () -> (@Sendable () -> Void)? in
                let before = ours + others > 0
                who()
                return (ours + others > 0) == before ? nil : tell
            }?()
        }

        var microphone: MicrophoneOwner.Microphone {
            .init(
                isFree: { [self] in lock.withLock { isFree && others == 0 } },
                ask: { [self] in
                    if refuses {
                        lock.withLock { _asked += 1 }
                        return nil
                    }
                    takesLong()
                    change(asks: true)
                    return Request(self)
                },
                hasThree: { [self] in lock.withLock { hasThree } },
                isInUse: { [self] in lock.withLock { ours + others > 0 } },
                watch: { [self] tell in
                    lock.withLock { self.tell = tell }
                    return { self.lock.withLock { self.tell = nil } }
                }
            )
        }
    }

    /// Holds macOS up until it is let go.
    private final class Gate: @unchecked Sendable {
        private let isOpen = DispatchSemaphore(value: 0)
        func open() { isOpen.signal() }
        func pass() {
            isOpen.wait()
            isOpen.signal()
        }
    }

    private func wait(_ message: String, until isDone: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !isDone(), Date() < end { Thread.sleep(forTimeInterval: 0.002) }
        XCTAssertTrue(isDone(), message)
    }

    private func pause(_ seconds: TimeInterval = 0.05) { Thread.sleep(forTimeInterval: seconds) }

    private func owner(
        keep: Duration = .seconds(60), limit: Duration = .seconds(5), ordinaryLimit: Duration = .seconds(5)
    ) -> MicrophoneOwner {
        MicrophoneOwner(
            patience: .milliseconds(20), keep: keep, moment: .milliseconds(10), limit: limit, ordinaryLimit: ordinaryLimit
        )
    }

    // MARK: - A whisper

    func testAskedBeforeATakeListensAndGivenBackAfterIt() throws {
        let mac = Mac(), owner = owner(keep: .milliseconds(30))
        let seat = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        pause(0.1)
        XCTAssertEqual(mac.closed, 0, "never while the take listens, however long it is")
        mac.listen(false)
        seat.leave()
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertEqual([mac.asked, mac.holes], [1, 0])
    }

    func testTheNextTakeFindsTheThreeStillThere() throws {
        let mac = Mac(), owner = owner(keep: .milliseconds(200))
        // Also one spoken aloud: it has them because they are there, and never asks.
        for isWhispered in [true, true, false, true, false] {
            let seat = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: isWhispered))
            mac.listen(true)
            pause(0.02)
            mac.listen(false)
            seat.leave()
        }
        XCTAssertEqual([mac.asked, mac.closed], [1, 0])
        wait("given back once") { mac.closed == 1 }
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: false), "who speaks aloud never asks")
        XCTAssertEqual([mac.asked, mac.holes], [1, 0])
    }

    func testNobodyIsAskedForAPressThatIsOver() {
        let mac = Mac()
        mac.pressIsOver()
        XCTAssertNil(owner().aim(mac.microphone, mayAsk: true))
        XCTAssertEqual(mac.asked, 0)
    }

    func testASeatIsGivenUpOnce() throws {
        let mac = Mac(), owner = owner(keep: .zero)
        let first = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        let second = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        first.leave()
        first.leave()
        pause()
        XCTAssertEqual(mac.closed, 0, "the other one still aims")
        mac.listen(false)
        second.leave()
        wait("given back") { mac.closed == 1 }
    }

    // MARK: - Others who want the microphone

    func testACallInTheMinuteAfterAWhisperGetsTheOrdinaryMicrophoneAtOnce() throws {
        let mac = Mac(), owner = owner()
        try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true)).leave()
        pause()
        XCTAssertEqual(mac.closed, 0, "the next whisper finds them")
        mac.otherListens(true)
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: true), "and nobody asks under a call")
        XCTAssertEqual(mac.asked, 1)
    }

    /// macOS says nothing of a second program that begins to listen.
    func testACallThatBeganUnderAWhisperGetsItRightAfterTheWhisper() throws {
        let mac = Mac(), owner = owner()
        let seat = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        mac.otherListens(true)
        pause()
        XCTAssertEqual(mac.closed, 0, "not under the take: it would have the hole")
        mac.listen(false)
        seat.leave()
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertEqual(mac.holes, 0)
    }

    /// A recording, a lesson, a dictation with no use for the three.
    func testAnotherReaderOfOursHasTheOrdinaryMicrophoneBeforeItOpens() throws {
        let mac = Mac(), owner = owner()
        try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true)).leave()
        let recording = owner.sit(isRecording: true)
        XCTAssertFalse(recording.isQuiet)
        XCTAssertTrue(mac.isOrdinary)
        mac.listen(true)
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: true), "nothing changes while it listens")
        owner.want(false)
        owner.letGo()
        pause()
        XCTAssertEqual([mac.asked, mac.closed, mac.holes], [1, 1, 0])
        mac.listen(false)
        recording.leave()
        XCTAssertNotNil(owner.aim(mac.microphone, mayAsk: true))
    }

    func testARecordingUnderAWhisperIsQuietUntilTheWhisperIsOver() throws {
        let mac = Mac(), owner = owner()
        let whisper = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        let recording = owner.sit(isRecording: true)
        XCTAssertTrue(recording.isQuiet, "so it makes itself louder")
        XCTAssertEqual(mac.closed, 0)
        mac.listen(false)
        whisper.leave()
        wait("not a minute later") { mac.isOrdinary }
        recording.leave()
    }

    // MARK: - Letting go

    func testWhoSpeaksAloudAgainOrSwitchesItOffGivesThemBack() throws {
        let mac = Mac(), owner = owner()
        var seat = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        owner.want(false)
        pause()
        XCTAssertEqual(mac.closed, 0)
        mac.listen(false)
        seat.leave()
        wait("given back") { mac.closed == 1 }
        // The same when Ramble finds out only after the take.
        owner.want(true)
        seat = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        seat.leave()
        owner.want(false)
        wait("given back") { mac.closed == 2 }
        XCTAssertEqual(mac.holes, 0)
    }

    func testALockedScreenGivesThemBack() throws {
        let mac = Mac(), owner = owner()
        try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true)).leave()
        owner.letGo()
        wait("given back") { mac.closed == 1 }
        let seat = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        owner.letGo()
        pause()
        XCTAssertEqual(mac.closed, 1, "not under a take")
        mac.listen(false)
        seat.leave()
        wait("right after it") { mac.closed == 2 }
        XCTAssertEqual(mac.holes, 0)
    }

    func testAHoleStopsTheAimingForAWhile() throws {
        let mac = Mac(), clock = Clock(), owner = MicrophoneOwner(keep: .seconds(60), now: { clock.now })
        for (hour, isAimed) in [(0, true), (0, false), (1, true), (1, false), (30, false)] {
            clock.set(.seconds(hour * 3_700))
            let seat = owner.aim(mac.microphone, mayAsk: true)
            XCTAssertEqual(seat != nil, isAimed, "hour \(hour)")
            guard let seat else { continue }
            owner.heardAHole()
            seat.leave()
            wait("given back at once: they are of no use") { mac.isOrdinary }
        }
    }

    // MARK: - A Mac that doesn't bring them, or not in time

    func testAMacThatDoesntBringThemIsAskedTwiceAtMost() {
        for mac in [Mac(refuses: true), Mac(brings: false)] {
            let clock = Clock(), owner = MicrophoneOwner(patience: .milliseconds(5), keep: .zero, now: { clock.now })
            func press() -> Bool {
                clock.runs = true
                defer { clock.runs = false }
                return owner.aim(mac.microphone, mayAsk: true) != nil
            }
            XCTAssertFalse(press())
            XCTAssertTrue(mac.isOrdinary)
            XCTAssertFalse(press())
            XCTAssertEqual(mac.asked, 1, "the next take isn't kept waiting for it")
            clock.add(MicrophoneOwner.rest + .seconds(1))
            XCTAssertFalse(press())
            XCTAssertEqual(mac.asked, 2)
            clock.add(MicrophoneOwner.rest + .seconds(1))
            XCTAssertFalse(press())
            XCTAssertEqual(mac.asked, 2, "and after the second time never again")
        }
    }

    /// Asking can't be called off, so that take has the three, and the next ones don't ask.
    func testAMacTooBusyKeepsItsOrdinaryMicrophoneForAWhile() {
        let clock = Clock(), mac = Mac(takesLong: { clock.add(MicrophoneOwner.slow + .milliseconds(1)) })
        let owner = MicrophoneOwner(keep: .zero, now: { clock.now })
        owner.aim(mac.microphone, mayAsk: true)?.leave()
        wait("given back") { mac.closed == 1 }
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: true))
        clock.add(MicrophoneOwner.restWhenSlow)
        XCTAssertNotNil(owner.aim(mac.microphone, mayAsk: true), "however often that happens")
    }

    /// It can hold a request up for good. Then this whisper waits a moment, and every press
    /// after it none at all.
    func testNoPressWaitsForAMacThatNeverAnswers() {
        let gate = Gate(), mac = Mac(takesLong: { gate.pass() })
        let owner = owner(limit: .milliseconds(100), ordinaryLimit: .milliseconds(100))
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: true))
        let begins = ContinuousClock.now
        var seats: [MicrophoneOwner.Seat] = []
        for _ in 0..<20 {
            XCTAssertNil(owner.aim(mac.microphone, mayAsk: true))
            XCTAssertNil(owner.aim(mac.microphone, mayAsk: false))
            seats.append(owner.sit())
            owner.want(true)
        }
        XCTAssertLessThan(ContinuousClock.now - begins, .milliseconds(100), "a hundred each would be six seconds")
        // It answers after all, when everybody has gone on without it.
        seats.forEach { $0.leave() }
        gate.open()
        wait("given back at once") { mac.asked == 1 && mac.closed == 1 && mac.isOrdinary }
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: true), "and it rests")
        XCTAssertEqual(mac.asked, 1)
    }

    /// What asks is made beforehand for whoever whispers, and for nobody else.
    func testTheSlowPartIsDoneBeforeThePress() {
        let mac = Mac(), made = Made(), owner = MicrophoneOwner(keep: .zero, makeReady: { made.add($0) })
        owner.want(false)
        owner.want(true)
        owner.aim(mac.microphone, mayAsk: true)?.leave()
        wait("another one for the next") { made.all == [false, true, true] }
        owner.heardAHole()
        owner.want(true)
        XCTAssertNil(owner.aim(mac.microphone, mayAsk: true))
        XCTAssertEqual(made.all.count, 3, "nothing is made while it rests")
    }

    /// Whispers, takes spoken aloud and recordings after rests of any length: nothing
    /// changes while somebody listens.
    func testNoOrderOfTakesTearsAHole() {
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let mac = Mac(), owner = MicrophoneOwner(
                patience: .milliseconds(20), keep: .milliseconds(3), moment: .milliseconds(1),
                limit: .seconds(5), ordinaryLimit: .seconds(5)
            )
            for take in 0..<60 {
                let isWhispered = take == 0 || Bool.random()
                let aimed = Bool.random() || isWhispered ? owner.aim(mac.microphone, mayAsk: isWhispered) : nil
                let seat = aimed ?? owner.sit()
                XCTAssertEqual(seat.isQuiet, aimed != nil)
                XCTAssertEqual(mac.isOrdinary, aimed == nil)
                mac.listen(true)
                Thread.sleep(forTimeInterval: .random(in: 0...0.006))
                mac.listen(false)
                seat.leave()
                Thread.sleep(forTimeInterval: .random(in: 0...0.006))
            }
            XCTAssertEqual(mac.holes, 0)
            XCTAssertGreaterThan(mac.closed, 0)
        }
    }

    // MARK: - Orders that are rare

    func testAHoleThatIsToldAfterTheTakeHasLeftGivesThemBack() throws {
        let mac = Mac(), owner = owner()
        try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true)).leave()
        owner.heardAHole()
        wait("given back") { mac.isOrdinary }
    }

    func testAPressWhileATakeWithAHoleClosesHasNone() throws {
        let mac = Mac(), owner = owner()
        let first = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        owner.heardAHole()
        let second = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        mac.listen(false)
        first.leave()
        pause()
        XCTAssertEqual(mac.holes, 0)
        mac.listen(false)
        second.leave()
        wait("given back after it") { mac.isOrdinary }
    }

    func testNobodyIsAskedOnceTheTakeListensToTheOrdinaryOne() {
        let gate = Gate(), mac = Mac(), owner = owner(limit: .milliseconds(50), ordinaryLimit: .milliseconds(10))
        var slow = mac.microphone
        slow.isFree = { gate.pass(); return true }
        XCTAssertNil(owner.aim(slow, mayAsk: true))
        let seat = owner.sit()
        mac.listen(true)
        gate.open()
        pause()
        XCTAssertEqual([mac.asked, mac.holes], [0, 0])
        mac.listen(false)
        seat.leave()
    }

    func testAPressThatGaveUpDoesntKeepThem() throws {
        let gate = Gate(), mac = Mac(), owner = owner(keep: .milliseconds(30), ordinaryLimit: .milliseconds(10))
        try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true)).leave()
        var slow = mac.microphone
        slow.hasThree = { gate.pass(); return true }
        XCTAssertNil(owner.aim(slow, mayAsk: false))
        gate.open()
        wait("given back when their time is over") { mac.isOrdinary }
    }

    /// Our own input counts as listening for a moment longer than it does.
    func testTheLookAfterOneWhisperDoesntTakeTheNextOneForACall() throws {
        let mac = Mac(), owner = MicrophoneOwner(patience: .milliseconds(20), moment: .milliseconds(400))
        try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true)).leave()
        pause(0.15)
        let second = try XCTUnwrap(owner.aim(mac.microphone, mayAsk: true))
        mac.listen(true)
        pause(0.22)
        second.leave()
        pause(0.06)
        mac.listen(false)
        pause()
        XCTAssertEqual(mac.closed, 0)
    }

    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [Bool] = []
        var all: [Bool] { lock.withLock { _all } }
        func add(_ one: Bool) { lock.withLock { _all.append(one) } }
    }

    /// Stands still unless told, and runs while a take waits.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private let start = ContinuousClock.now
        private var ahead: Duration = .zero, _runs = false
        var runs: Bool {
            get { lock.withLock { _runs } }
            set { lock.withLock { _runs = newValue } }
        }
        var now: ContinuousClock.Instant {
            lock.withLock {
                if _runs { ahead += .milliseconds(1) }
                return start + ahead
            }
        }
        func add(_ more: Duration) { lock.withLock { ahead += more } }
        func set(_ time: Duration) { lock.withLock { ahead = time } }
    }
}
