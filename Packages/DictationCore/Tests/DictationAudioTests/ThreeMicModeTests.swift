@testable import DictationAudio
import Foundation
import XCTest

final class ThreeMicModeTests: XCTestCase {
    /// macOS as it is: one microphone, and each change of its channels is a hole for whoever
    /// listens at that moment.
    private final class Mac: @unchecked Sendable {
        final class Request: VoiceProcessingRequest {
            let mac: Mac
            init(_ mac: Mac) { self.mac = mac }
            func close() { mac.change(asks: false) }
        }

        private let lock = NSLock()
        private var listening = 0, others = 0, hasThree = false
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
                if listening > 0 { _holes += 1 }
                hasThree = asks && brings
            }
        }

        func listen(_ begins: Bool) {
            lock.withLock { () -> (@Sendable () -> Void)? in
                listening += begins ? 1 : -1
                return tell
            }?()
        }

        /// A call, or any other program.
        func otherListens(_ begins: Bool) {
            lock.withLock { () -> (@Sendable () -> Void)? in
                others += begins ? 1 : -1
                return tell
            }?()
        }

        var microphone: ThreeMicMode.Microphone {
            .init(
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
                isListening: { [self] in lock.withLock { listening > 0 } },
                isInUse: { [self] in lock.withLock { listening + others > 0 } },
                watch: { [self] tell in
                    lock.withLock { self.tell = tell }
                    return { self.lock.withLock { self.tell = nil } }
                }
            )
        }
    }

    private func wait(_ message: String, until isDone: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !isDone(), Date() < end { Thread.sleep(forTimeInterval: 0.002) }
        XCTAssertTrue(isDone(), message)
    }

    private func mode(keep: Duration = .milliseconds(30)) -> ThreeMicMode {
        ThreeMicMode(patience: .milliseconds(20), keep: keep, recheck: .milliseconds(10))
    }

    func testAskedBeforeATakeListensAndGivenBackAfterIt() {
        let mac = Mac(), mode = mode()
        XCTAssertFalse(mode.isOn)
        XCTAssertTrue(mode.begin(mac.microphone))
        mac.listen(true)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(mac.closed, 0, "never while the take listens, however long it is")
        XCTAssertTrue(mode.isOn)
        mac.listen(false)
        mode.end()
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
        XCTAssertEqual([mac.asked, mac.holes], [1, 0])
    }

    func testTheNextTakeFindsTheThreeStillThere() {
        let mac = Mac(), mode = mode(keep: .milliseconds(100))
        for _ in 0..<5 {
            XCTAssertTrue(mode.begin(mac.microphone))
            mac.listen(true)
            Thread.sleep(forTimeInterval: 0.03)
            mac.listen(false)
            mode.end()
        }
        XCTAssertEqual([mac.asked, mac.closed], [1, 0])
        wait("given back once") { mac.closed == 1 }
    }

    func testATakeThatGoesOnWithOneChannelGetsNoHole() {
        let mac = Mac(), mode = mode(keep: .zero)
        XCTAssertTrue(mode.begin(mac.microphone))
        mac.listen(true)
        // The three are gone for this take, an ordinary microphone reads on.
        mode.end()
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertEqual([mac.closed, mac.holes], [0, 0])
        mac.listen(false)
        wait("given back once nobody listens") { mac.closed == 1 }
        XCTAssertEqual(mac.holes, 0)
    }

    func testAMacThatDoesntBringThemIsAskedTwiceAtMost() {
        for mac in [Mac(refuses: true), Mac(brings: false)] {
            let clock = Clock(), mode = ThreeMicMode(patience: .milliseconds(5), keep: .zero, now: { clock.now })
            func press() -> Bool {
                clock.runs = true
                defer { clock.runs = false }
                return mode.begin(mac.microphone)
            }
            XCTAssertFalse(press())
            XCTAssertTrue(mac.isOrdinary)
            XCTAssertFalse(press())
            XCTAssertEqual(mac.asked, 1, "the next take isn't kept waiting for it")
            clock.add(ThreeMicMode.rest + .seconds(1))
            XCTAssertFalse(press())
            XCTAssertEqual(mac.asked, 2)
            clock.add(ThreeMicMode.rest + .seconds(1))
            XCTAssertFalse(press())
            XCTAssertEqual(mac.asked, 2, "and after the second time never again")
        }
    }

    func testAHoleStopsTheAimingForAWhile() {
        let mac = Mac(), clock = Clock(), mode = ThreeMicMode(keep: .zero, now: { clock.now })
        for (hour, isAimed) in [(0, true), (0, false), (1, true), (1, false), (30, false)] {
            clock.set(.seconds(hour * 3_700))
            XCTAssertEqual(mode.begin(mac.microphone), isAimed, "hour \(hour)")
            guard isAimed else { continue }
            mode.heardAHole()
            mode.end()
            wait("given back") { mac.isOrdinary }
        }
    }

    func testARecordingGetsTheOrdinaryMicrophoneAtOnce() {
        let mac = Mac(), mode = mode(keep: .seconds(60))
        XCTAssertTrue(mode.begin(mac.microphone))
        mode.giveBack()
        XCTAssertEqual(mac.closed, 0, "not under a take")
        mode.end()
        mode.giveBack()
        XCTAssertEqual(mac.closed, 1)
        XCTAssertFalse(mode.isOn)
    }

    func testACallGetsTheOrdinaryMicrophoneAtOnce() {
        let mac = Mac(), mode = mode(keep: .seconds(60))
        XCTAssertTrue(mode.begin(mac.microphone))
        mac.listen(true)
        mac.otherListens(true)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(mac.closed, 0, "not under a take: it would have the hole")
        mac.otherListens(false)
        mac.listen(false)
        mode.end()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(mac.closed, 0, "the next whisper finds them")
        mac.otherListens(true)
        wait("given back") { mac.closed == 1 && mac.isOrdinary }
    }

    func testWhoSpeaksAloudAgainGivesThemBackRightAfterTheTake() {
        let mac = Mac(), mode = mode(keep: .seconds(60))
        XCTAssertTrue(mode.begin(mac.microphone))
        mac.listen(true)
        mode.want(false)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(mac.closed, 0)
        mac.listen(false)
        mode.end()
        wait("given back") { mac.closed == 1 }
        // The same when Ramble finds out only after the take.
        mode.want(true)
        XCTAssertTrue(mode.begin(mac.microphone))
        mode.end()
        mode.want(false)
        wait("given back") { mac.closed == 2 }
        XCTAssertEqual(mac.holes, 0)
    }

    /// What asks is made beforehand for whoever whispers, and for nobody else.
    func testTheSlowPartIsDoneBeforeThePress() {
        let mac = Mac(), made = Made(), mode = ThreeMicMode(keep: .zero, makeReady: { made.add($0) })
        mode.want(false)
        XCTAssertFalse(mode.isOn)
        XCTAssertEqual(made.all, [false])
        mode.want(true)
        XCTAssertTrue(mode.begin(mac.microphone))
        mode.end()
        wait("another one for the next") { made.all == [false, true, true] }
        mode.heardAHole()
        mode.want(true)
        XCTAssertFalse(mode.isOn)
        XCTAssertEqual(made.all.count, 3, "nothing is made while it rests")
    }

    /// Asking can't be called off, so that take has the three, and the next ones don't ask.
    func testAMacTooBusyKeepsItsOrdinaryMicrophoneForAWhile() {
        let clock = Clock(), mac = Mac(takesLong: { clock.add(ThreeMicMode.slow + .milliseconds(1)) })
        let mode = ThreeMicMode(keep: .zero, now: { clock.now })
        XCTAssertTrue(mode.begin(mac.microphone))
        mode.end()
        wait("given back") { mac.closed == 1 }
        XCTAssertFalse(mode.begin(mac.microphone))
        clock.add(ThreeMicMode.restWhenSlow)
        XCTAssertTrue(mode.begin(mac.microphone), "however often that happens")
    }

    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [Bool] = []
        var all: [Bool] { lock.withLock { _all } }
        func add(_ one: Bool) { lock.withLock { _all.append(one) } }
    }

    /// Presses of any length after rests of any length: nothing changes while somebody listens.
    func testNoOrderOfTakesTearsAHole() {
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let mac = Mac(), mode = ThreeMicMode(patience: .milliseconds(20), keep: .milliseconds(3), recheck: .milliseconds(1))
            for _ in 0..<60 {
                let isAimed = mode.begin(mac.microphone)
                XCTAssertTrue(isAimed)
                mac.listen(true)
                Thread.sleep(forTimeInterval: Double.random(in: 0...0.006))
                mac.listen(false)
                mode.end()
                Thread.sleep(forTimeInterval: Double.random(in: 0...0.006))
            }
            XCTAssertEqual(mac.holes, 0)
            XCTAssertGreaterThan(mac.closed, 0)
        }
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
