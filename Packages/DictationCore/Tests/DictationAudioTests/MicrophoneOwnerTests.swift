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
        private var ours = 0, others = 0, hasThree = false
        private var tell: (@Sendable (MicrophoneOwner.Change) -> Void)?
        private var _holes = 0, _asked = 0, _closed = 0, _refuses: Bool
        private let brings: Bool, takesLong: @Sendable () -> Void
        init(refuses: Bool = false, brings: Bool = true, takesLong: @escaping @Sendable () -> Void = {}) {
            (_refuses, self.brings, self.takesLong) = (refuses, brings, takesLong)
        }

        var refuses: Bool {
            get { lock.withLock { _refuses } }
            set { lock.withLock { _refuses = newValue } }
        }
        var holes: Int { lock.withLock { _holes } }
        var asked: Int { lock.withLock { _asked } }
        var closed: Int { lock.withLock { _closed } }
        var isOrdinary: Bool { lock.withLock { !hasThree } }
        /// Somebody hears of what happens here. Before that a headset comes unnoticed.
        var isWatched: Bool { lock.withLock { tell != nil } }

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

        /// macOS tells of the first one who listens and of the last one who stops, and of
        /// nobody between them.
        private func change(_ who: () -> Void) {
            lock.withLock { () -> (@Sendable (MicrophoneOwner.Change) -> Void)? in
                let before = ours + others > 0
                who()
                return (ours + others > 0) == before ? nil : tell
            }?(.use)
        }

        /// The Mac's sound goes to a headset.
        func headsetComes() { lock.withLock { tell }?(.devices) }

        var microphone: MicrophoneOwner.Microphone {
            .init(
                isFree: { [self] in lock.withLock { ours + others == 0 } },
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
        let end = Date().addingTimeInterval(60)
        while !isDone(), Date() < end { Thread.sleep(forTimeInterval: 0.002) }
        XCTAssertTrue(isDone(), message)
    }

    private func pause(_ seconds: TimeInterval = 0.05) { Thread.sleep(forTimeInterval: seconds) }

    /// A busy Mac holds a test up for longer than the owner itself waits. Such a try says nothing
    /// about the owner, so it returns `false` and there is another one.
    private func untilInTime(_ oneTry: () throws -> Bool) rethrows {
        for _ in 1...50 where try oneTry() { return }
        XCTFail("this Mac held up every try")
    }

    private func owner(
        keep: Duration = .seconds(60), moment: Duration = .milliseconds(10), limit: Duration = .seconds(5),
        ordinaryLimit: Duration = .seconds(5), slip: Duration = .zero, settling: Duration = .milliseconds(40)
    ) -> MicrophoneOwner {
        MicrophoneOwner(
            patience: .milliseconds(20), keep: keep, moment: moment, limit: limit, ordinaryLimit: ordinaryLimit, slip: slip,
            settling: settling
        )
    }

    /// Ramble knows that somebody whispers, and nobody listens now.
    private func getReady(_ owner: MicrophoneOwner, _ mac: Mac) {
        owner.want(true, next: mac.microphone)
        wait("asked ahead") { !mac.isOrdinary && mac.isWatched }
    }

    // MARK: - Only after a dictation

    /// A lesson hears one microphone. Its last line is over, and right after it the lesson.
    func testTheLastLineOfALessonAsksForNothing() {
        let mac = Mac(), owner = MicrophoneOwner(moment: .milliseconds(60), slip: .zero)
        owner.want(false)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: false))
        let line = owner.sit()
        mac.listen(true)
        pause(0.05)
        mac.listen(false)
        line.leave()
        pause(0.02)
        owner.want(true)
        pause(0.4)
        XCTAssertTrue(mac.isOrdinary, "macOS is asked when the next dictation ends")
    }

    /// A recording that ends, the switch in Settings, a lesson that is over: nobody dictated.
    func testOnlyATakeThatEndsAsks() {
        let mac = Mac(), owner = owner(keep: .milliseconds(40))
        owner.want(true)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        owner.sit().leave()
        wait("asked after the take") { mac.asked == 1 }
        wait("their minute is over") { mac.isOrdinary }
        let meeting = owner.sit(isRecording: true)
        mac.listen(true)
        pause()
        mac.listen(false)
        meeting.leave()
        owner.want(false)
        owner.want(true)
        pause(0.2)
        XCTAssertEqual(mac.asked, 1)
        owner.sit().leave()
        wait("asked after the next one") { mac.asked == 2 }
    }

    /// However it was spoken: one microphone can't tell a whisper beside louder people.
    func testTheSecondDictationHasThemWhateverWasHeardInTheFirst() throws {
        let mac = Mac(), owner = owner()
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        owner.sit().leave()
        pause()
        XCTAssertEqual(mac.asked, 0, "aiming is off")
        owner.want(true)
        pause()
        XCTAssertEqual(mac.asked, 0, "only a take that ends asks")
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        owner.sit().leave()
        wait("asked") { mac.asked == 1 && !mac.isOrdinary }
        let second = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        mac.listen(true)
        mac.listen(false)
        second.leave()
        pause()
        XCTAssertEqual([mac.asked, mac.closed, mac.holes], [1, 0, 0])
    }

    /// The finger slips off the key, and the real press comes right behind it. Whoever waited for
    /// macOS then would lose the first word.
    func testThePressRightAfterASlipFindsTheOrdinaryMicrophoneAtOnce() {
        untilInTime {
            let mac = Mac(), owner = owner(moment: .milliseconds(200), slip: .milliseconds(200))
            owner.want(true)
            XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
            let slips = ContinuousClock.now
            owner.sit().leave()
            pause(0.08)
            let asked = mac.asked, seat = owner.aim(mac.microphone, wantsThree: true)
            guard ContinuousClock.now - slips < .milliseconds(200) else { return false }
            XCTAssertEqual(asked, 0, "not yet")
            XCTAssertNil(seat)
            let take = owner.sit()
            pause(0.25)
            XCTAssertEqual(mac.asked, 0, "never under a take")
            take.leave()
            wait("asked at once after a real one") { mac.asked == 1 }
            return true
        }
    }

    /// A short word was a dictation, too.
    func testAfterAShortOneTheyAreAskedForALittleLater() {
        let mac = Mac(), owner = owner(moment: .milliseconds(100), slip: .milliseconds(100))
        owner.want(true)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        owner.sit().leave()
        wait("asked") { mac.asked == 1 && !mac.isOrdinary }
        XCTAssertNotNil(owner.aim(mac.microphone, wantsThree: true))
    }

    // MARK: - A whisper

    /// It takes macOS most of a second, and the first word would be lost in it.
    func testNobodyAsksAtAPressButRightAfterTheTake() throws {
        let mac = Mac(), owner = owner()
        owner.want(true)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        let first = owner.sit()
        mac.listen(true)
        pause()
        XCTAssertEqual(mac.asked, 0)
        // Our own input counts as listening for a moment longer than the seat.
        first.leave()
        mac.listen(false)
        wait("there for the next one") { mac.asked == 1 && !mac.isOrdinary }
        XCTAssertNotNil(owner.aim(mac.microphone, wantsThree: true))
        XCTAssertEqual([mac.asked, mac.closed, mac.holes], [1, 0, 0])
    }

    func testAPressWhileTheyAreOnTheirWayWaitsForThem() {
        let gate = Gate(), mac = Mac(takesLong: { gate.pass() }), owner = owner()
        owner.want(true, next: mac.microphone)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { gate.open() }
        XCTAssertNotNil(owner.aim(mac.microphone, wantsThree: true))
        XCTAssertEqual([mac.asked, mac.holes], [1, 0])
    }

    func testATakeOfTheThreeKeepsThemUntilItsEnd() throws {
        let mac = Mac(), owner = owner(keep: .milliseconds(200))
        getReady(owner, mac)
        let seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        mac.listen(true)
        pause(0.3)
        XCTAssertEqual(mac.closed, 0, "never while the take listens, however long it is")
        mac.listen(false)
        seat.leave()
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertEqual([mac.asked, mac.holes], [1, 0])
    }

    func testTheNextTakeFindsTheThreeStillThere() throws {
        let mac = Mac(), owner = owner(keep: .milliseconds(200))
        getReady(owner, mac)
        // Also one that wouldn't have waited: it has them because they are there.
        for isWhispered in [true, true, false, true, false] {
            let seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: isWhispered))
            mac.listen(true)
            pause(0.02)
            mac.listen(false)
            seat.leave()
        }
        XCTAssertEqual([mac.asked, mac.closed], [1, 0])
        wait("given back once") { mac.closed == 1 }
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        XCTAssertEqual([mac.asked, mac.holes], [1, 0])
    }

    func testASeatIsGivenUpOnce() throws {
        let mac = Mac(), owner = owner(keep: .milliseconds(100))
        getReady(owner, mac)
        let first = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        let second = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        mac.listen(true)
        first.leave()
        first.leave()
        pause(0.2)
        XCTAssertEqual(mac.closed, 0, "the other one still aims")
        mac.listen(false)
        second.leave()
        wait("given back") { mac.closed == 1 }
    }

    // MARK: - Others who want the microphone

    func testACallInTheMinuteAfterAWhisperGetsTheOrdinaryMicrophoneAtOnce() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true)).leave()
        pause()
        XCTAssertEqual(mac.closed, 0, "the next whisper finds them")
        mac.otherListens(true)
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true), "and nobody asks under a call")
        XCTAssertEqual(mac.asked, 1)
    }

    /// macOS says nothing of a second program that begins to listen.
    func testACallThatBeganUnderAWhisperGetsItRightAfterTheWhisper() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        let seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        mac.listen(true)
        mac.otherListens(true)
        pause()
        XCTAssertEqual(mac.closed, 0, "not under the take: it would have the hole")
        mac.listen(false)
        seat.leave()
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertEqual(mac.holes, 0)
    }

    /// macOS moves what asks for the three to the headset by itself. Let go meanwhile, it
    /// ended the app once.
    func testAHeadsetEndsThemOnceTheSoundHasMoved() throws {
        try untilInTime {
            let mac = Mac(), owner = owner(settling: .milliseconds(200))
            getReady(owner, mac)
            let comes = ContinuousClock.now
            mac.headsetComes()
            mac.headsetComes()
            pause(0.01)
            let closed = mac.closed
            guard ContinuousClock.now - comes < .milliseconds(200) else { return false }
            XCTAssertEqual(closed, 0, "macOS is busy with it")
            wait("given back") { mac.closed == 1 && mac.isOrdinary }
            pause(0.1)
            XCTAssertEqual(mac.closed, 1)

            // Under a take they stay until it is over.
            getReady(owner, mac)
            let seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
            mac.listen(true)
            mac.headsetComes()
            pause(0.1)
            XCTAssertEqual(mac.closed, 1)
            mac.listen(false)
            seat.leave()
            wait("right after it") { mac.closed == 2 }
            XCTAssertEqual(mac.holes, 0)
            return true
        }
    }

    /// The headset comes while somebody speaks, and the key comes up right after it: macOS still moves what asks.
    func testAHeadsetRightBeforeTheEndOfATake() throws {
        try untilInTime {
            let mac = Mac(), owner = owner(settling: .milliseconds(200))
            getReady(owner, mac)
            let seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
            mac.listen(true)
            let comes = ContinuousClock.now
            mac.headsetComes()
            mac.listen(false)
            seat.leave()
            pause(0.015)
            let closed = mac.closed
            guard ContinuousClock.now - comes < .milliseconds(200) else { return false }
            XCTAssertEqual(closed, 0, "macOS is busy with it")
            wait("given back") { mac.closed == 1 && mac.isOrdinary }
            return true
        }
    }

    /// A recording, a lesson, a dictation with no use for the three.
    func testAnotherReaderOfOursHasTheOrdinaryMicrophoneBeforeItOpens() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true)).leave()
        let recording = owner.sit(isRecording: true)
        XCTAssertFalse(recording.isQuiet)
        XCTAssertTrue(mac.isOrdinary)
        mac.listen(true)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true), "nothing changes while it listens")
        owner.want(false)
        owner.letGo()
        pause()
        XCTAssertEqual([mac.asked, mac.closed, mac.holes], [1, 1, 0])
        mac.listen(false)
        recording.leave()
        getReady(owner, mac)
        XCTAssertNotNil(owner.aim(mac.microphone, wantsThree: true))
    }

    func testARecordingUnderAWhisperIsQuietUntilTheWhisperIsOver() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        let whisper = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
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

    func testWhoSwitchesItOffGivesThemBack() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        var seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        mac.listen(true)
        owner.want(false)
        pause()
        XCTAssertEqual(mac.closed, 0)
        mac.listen(false)
        seat.leave()
        wait("given back") { mac.closed == 1 }
        // The same after the take.
        getReady(owner, mac)
        XCTAssertEqual(mac.asked, 2)
        seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        seat.leave()
        owner.want(false)
        wait("given back") { mac.closed == 2 }
        XCTAssertEqual(mac.holes, 0)
    }

    func testALockedScreenGivesThemBack() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true)).leave()
        owner.letGo()
        wait("given back") { mac.closed == 1 }
        // The end of a take that the lock stopped.
        owner.sit().leave()
        pause()
        XCTAssertEqual(mac.asked, 1, "nobody whispers to a locked Mac")
        getReady(owner, mac)
        let seat = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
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
            owner.want(true, next: mac.microphone)
            let seat = owner.aim(mac.microphone, wantsThree: true)
            XCTAssertEqual(seat != nil, isAimed, "hour \(hour)")
            guard let seat else { continue }
            owner.heardAHole()
            seat.leave()
            wait("given back at once: they are of no use") { mac.isOrdinary }
        }
    }

    // MARK: - A Mac that doesn't bring them, or not in time

    /// Nobody listens when macOS is asked, so a refusal costs no word. An hour without the three
    /// costs the next whispers far more.
    func testAMacThatDoesntBringThemIsAskedAgainAFewMinutesLaterButNotForEver() {
        for mac in [Mac(refuses: true), Mac(brings: false)] {
            let clock = Clock(), owner = MicrophoneOwner(patience: .milliseconds(5), keep: .zero, now: { clock.now })
            func press() -> Bool {
                clock.runs = true
                defer { clock.runs = false }
                owner.want(true, next: mac.microphone)
                return owner.aim(mac.microphone, wantsThree: true) != nil
            }
            for time in 1...MicrophoneOwner.mostRefusals + 3 {
                XCTAssertFalse(press())
                XCTAssertTrue(mac.isOrdinary)
                XCTAssertFalse(press())
                XCTAssertEqual(mac.asked, min(time, MicrophoneOwner.mostRefusals), "the next take isn't kept waiting for it")
                clock.add(MicrophoneOwner.shortRest + .seconds(1))
            }
        }
        XCTAssertLessThanOrEqual(MicrophoneOwner.shortRest, .seconds(300))
    }

    /// Only refusals in a row count. A Mac that was busy now and then keeps its three.
    func testAMacThatBringsThemAfterAllStartsAnew() {
        let mac = Mac(refuses: true), clock = Clock(), owner = MicrophoneOwner(patience: .milliseconds(5), now: { clock.now })
        func press() -> Bool {
            clock.runs = true
            defer { clock.runs = false }
            owner.want(true, next: mac.microphone)
            guard let seat = owner.aim(mac.microphone, wantsThree: true) else { return false }
            seat.leave()
            owner.letGo()
            wait("given back") { mac.isOrdinary }
            return true
        }
        for _ in 0..<3 {
            for _ in 1..<MicrophoneOwner.mostRefusals {
                XCTAssertFalse(press())
                clock.add(MicrophoneOwner.shortRest + .seconds(1))
            }
            mac.refuses = false
            XCTAssertTrue(press())
            mac.refuses = true
        }
    }

    /// It can hold a request up for good. Then this whisper waits a moment, and every press
    /// after it none at all.
    func testNoPressWaitsForAMacThatNeverAnswers() {
        let gate = Gate(), mac = Mac(takesLong: { gate.pass() })
        let owner = owner(limit: .milliseconds(100), ordinaryLimit: .milliseconds(100))
        owner.want(true, next: mac.microphone)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        let begins = ContinuousClock.now
        var seats: [MicrophoneOwner.Seat] = []
        for _ in 0..<20 {
            XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
            XCTAssertNil(owner.aim(mac.microphone, wantsThree: false))
            seats.append(owner.sit())
            owner.want(true)
        }
        XCTAssertLessThan(ContinuousClock.now - begins, .milliseconds(300), "a hundred each would be six seconds")
        // It answers after all, when everybody has gone on without it.
        seats.forEach { $0.leave() }
        gate.open()
        wait("given back at once") { mac.asked == 1 && mac.closed == 1 && mac.isOrdinary }
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true), "and it rests")
        XCTAssertEqual(mac.asked, 1)
    }

    /// What asks is made beforehand for whoever whispers, and for nobody else.
    func testTheSlowPartIsDoneBeforeThePress() {
        let mac = Mac(), made = Made(), owner = MicrophoneOwner(keep: .zero, slip: .zero, makeReady: { made.add($0) })
        owner.want(false)
        owner.want(true)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        owner.sit().leave()
        wait("another one for the next") { made.all == [false, true, true] }
        owner.heardAHole()
        owner.want(true)
        XCTAssertNil(owner.aim(mac.microphone, wantsThree: true))
        XCTAssertEqual(made.all.count, 3, "nothing is made while it rests")
    }

    /// Whispers, takes spoken aloud and recordings after rests of any length: nothing
    /// changes while somebody listens.
    func testNoOrderOfTakesTearsAHole() {
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let mac = Mac(), owner = MicrophoneOwner(
                patience: .milliseconds(20), keep: .milliseconds(3), moment: .milliseconds(1),
                limit: .seconds(5), ordinaryLimit: .seconds(5), slip: .zero
            )
            owner.want(true, next: mac.microphone)
            for take in 0..<60 {
                let isWhispered = take == 0 || Bool.random()
                let aimed = Bool.random() || isWhispered ? owner.aim(mac.microphone, wantsThree: isWhispered) : nil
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
        getReady(owner, mac)
        try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true)).leave()
        owner.heardAHole()
        wait("given back") { mac.isOrdinary }
    }

    func testAPressWhileATakeWithAHoleClosesHasNone() throws {
        let mac = Mac(), owner = owner()
        getReady(owner, mac)
        let first = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
        mac.listen(true)
        owner.heardAHole()
        let second = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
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
        owner.want(true, next: slow)
        XCTAssertNil(owner.aim(slow, wantsThree: true))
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
        getReady(owner, mac)
        try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true)).leave()
        var slow = mac.microphone
        slow.hasThree = { gate.pass(); return true }
        XCTAssertNil(owner.aim(slow, wantsThree: false))
        gate.open()
        wait("given back when their time is over") { mac.isOrdinary }
    }

    /// Our own input counts as listening for a moment longer than it does.
    func testTheLookAfterOneWhisperDoesntTakeTheNextOneForACall() throws {
        try untilInTime {
            let mac = Mac(), owner = MicrophoneOwner(patience: .milliseconds(20), moment: .milliseconds(400))
            getReady(owner, mac)
            try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true)).leave()
            pause(0.15)
            let second = try XCTUnwrap(owner.aim(mac.microphone, wantsThree: true))
            mac.listen(true)
            pause(0.22)
            let ends = ContinuousClock.now
            second.leave()
            pause(0.06)
            mac.listen(false)
            // Its own look comes after a quarter of that moment.
            guard ContinuousClock.now - ends < .milliseconds(100) else { return false }
            pause()
            XCTAssertEqual(mac.closed, 0)
            return true
        }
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
