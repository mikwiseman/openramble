import XCTest
@testable import DictationCore

/// A second recognizer that follows a long take while it is spoken.
final class EarlyReadingsTests: XCTestCase {
    /// Reads nothing until it is let through, and remembers what it was given.
    /// What it hears is how many samples there were.
    private final class Ear: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [Int] = []
        private var stops: [Int] = []
        let gate = Gate()

        var begun: [Int] { lock.withLock { counts } }
        var stopped: [Int] { lock.withLock { stops } }

        func read(_ samples: [Float]) async -> Int? {
            lock.withLock { counts.append(samples.count) }
            await withTaskCancellationHandler { await gate.pass() } onCancel: {
                lock.withLock { stops.append(samples.count) }
            }
            return Task.isCancelled ? nil : samples.count
        }
    }

    private let ear = Ear()

    private func makeReadings(beyond: Int = 0, wants: @escaping @Sendable (String) -> Bool = { _ in true })
        -> EarlyReadings<Int> {
        EarlyReadings(beyond: beyond, wants: wants) { [ear] samples, _ in await ear.read(samples) }
    }

    private func sound(_ count: Int) -> [Float] { [Float](repeating: 0.5, count: count) }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<30_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("it never came to that")
    }

    /// The first recognizer pauses at a stretch and writes it.
    private func pause(_ readings: EarlyReadings<Int>, _ stretch: Range<Int>, text: String = "слова") {
        readings.submit(.startSpeculative(samples: sound(stretch.count), baseOffset: stretch.lowerBound))
        readings.heard(text, in: sound(stretch.count), baseOffset: stretch.lowerBound)
    }

    private func piece(_ readings: EarlyReadings<Int>, _ stretch: Range<Int>, text: String = "слова") {
        readings.submit(.commit(sound(stretch.count)))
        readings.heard(text, in: sound(stretch.count), baseOffset: stretch.lowerBound)
    }

    func testAPieceIsReadBeforeAnybodyAsks() async {
        await ear.gate.open()
        let readings = makeReadings()
        piece(readings, 0..<10)
        await until { readings.progress(of: 0..<10).isDone }
        let heard = await readings.reading(of: 0..<10)
        XCTAssertEqual(heard, 10)
        XCTAssertEqual(ear.begun, [10])
    }

    /// The first recognizer comes first: nothing is read before it is done.
    func testAPieceTheFirstOneHasNotWrittenIsNotRead() async {
        await ear.gate.open()
        let readings = makeReadings()
        readings.submit(.commit(sound(10)))
        let heard = await readings.reading(of: 0..<10)
        XCTAssertNil(heard)
        XCTAssertEqual(ear.begun, [])
    }

    func testAShortTakeIsNotRead() async {
        await ear.gate.open()
        let readings = makeReadings(beyond: 30)
        piece(readings, 0..<16)
        pause(readings, 16..<30)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(readings.progress(of: 0..<16).isStarted)
        XCTAssertEqual(ear.begun, [])
    }

    /// What was cut before is caught up on, also when only a pause shows how
    /// long the take has become.
    func testATakeThatBecomesLongIsReadFromItsBeginning() async {
        await ear.gate.open()
        let readings = makeReadings(beyond: 30)
        piece(readings, 0..<16)
        pause(readings, 16..<31)
        await until { readings.progress(of: 0..<16).isDone }
        piece(readings, 16..<34)
        let heard = await readings.reading(of: 16..<34)
        XCTAssertEqual(heard, 18)
        XCTAssertEqual(ear.begun, [16, 18])
    }

    /// Pauses cost more than they give; only what is cut is read.
    func testAPauseIsNotRead() async {
        await ear.gate.open()
        let readings = makeReadings()
        pause(readings, 0..<10)
        readings.submit(.cancelSpeculative)
        pause(readings, 0..<14)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(ear.begun, [])
    }

    /// The recognizer of the take doesn't write a pause twice that becomes a
    /// piece just as it was read.
    func testAPauseThatBecomesAPieceIsRead() async {
        await ear.gate.open()
        let readings = makeReadings()
        pause(readings, 0..<10)
        readings.submit(.commit(sound(10)))
        let heard = await readings.reading(of: 0..<10)
        XCTAssertEqual(heard, 10)
    }

    /// The same, and it was still writing when the piece was cut.
    func testAPauseThatIsWrittenAfterItBecameAPieceIsRead() async {
        await ear.gate.open()
        let readings = makeReadings()
        readings.submit(.startSpeculative(samples: sound(10), baseOffset: 0))
        readings.submit(.commit(sound(10)))
        readings.heard("слова", in: sound(10), baseOffset: 0)
        let heard = await readings.reading(of: 0..<10)
        XCTAssertEqual(heard, 10)
    }

    func testItReadsOnePieceAtATimeAndInOrder() async {
        let readings = makeReadings()
        piece(readings, 0..<10)
        piece(readings, 10..<17)
        piece(readings, 17..<20)
        await until { ear.begun == [10] }
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(ear.begun, [10])
        await ear.gate.open()
        let last = await readings.reading(of: 17..<20)
        XCTAssertEqual(last, 3)
        XCTAssertEqual(ear.begun, [10, 7, 3])
    }

    func testAnotherLanguageIsNotRead() async {
        await ear.gate.open()
        let readings = makeReadings(wants: { $0 == "слова" })
        piece(readings, 0..<10, text: "words")
        piece(readings, 10..<17)
        let heard = await readings.reading(of: 10..<17)
        XCTAssertEqual(heard, 7)
        XCTAssertFalse(readings.progress(of: 0..<10).isStarted)
        XCTAssertEqual(ear.begun, [7])
    }

    // MARK: The end

    func testAtTheEndOnlyWhatTheTakeConsistsOfGoesOn() async {
        let readings = makeReadings()
        piece(readings, 0..<10)
        piece(readings, 10..<17)
        await until { ear.begun == [10] }
        readings.close(keeping: [10..<17])
        await ear.gate.open()
        let heard = await readings.reading(of: 10..<17)
        XCTAssertEqual(heard, 7)
        XCTAssertEqual(ear.stopped, [10])
        piece(readings, 17..<20)
        XCTAssertFalse(readings.progress(of: 17..<20).isStarted)
    }

    func testWhoStopsWaitingStopsTheReading() async {
        let readings = makeReadings()
        piece(readings, 0..<10)
        await until { ear.begun == [10] }
        let waiting = Task { await readings.reading(of: 0..<10) }
        waiting.cancel()
        await until { ear.stopped == [10] }
        await ear.gate.open()
        let heard = await waiting.value
        XCTAssertNil(heard)
        XCTAssertEqual(ear.stopped, [10])
    }

    func testACancelledTakeReadsNothingMore() async {
        let readings = makeReadings()
        piece(readings, 0..<10)
        piece(readings, 10..<17)
        await until { ear.begun == [10] }
        readings.cancel()
        await ear.gate.open()
        await until { ear.stopped == [10] }
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(ear.begun, [10])
    }

    func testCancellingTheFirstPieceCannotStartTheNext() async {
        // Either task can be cancelled first. Let the active one finish
        // while its cancellation handler is still running.
        for _ in 0..<8 {
            let ear = Ear()
            let next = DispatchSemaphore(value: 0)
            let readings = EarlyReadings<Int>(beyond: 0, wants: { _ in true }) { samples, _ in
                if samples.count == 7 {
                    defer { next.signal() }
                    return await ear.read(samples)
                }
                return await withTaskCancellationHandler {
                    await ear.read(samples)
                } onCancel: {
                    Task { await ear.gate.open() }
                    _ = next.wait(timeout: .now() + .milliseconds(20))
                }
            }
            piece(readings, 0..<10)
            piece(readings, 10..<17)
            await until { ear.begun == [10] }
            readings.cancel()
            XCTAssertEqual(ear.begun, [10])
        }
    }

    // MARK: Without a pause

    /// It is read at once, though the first recognizer has written nothing and
    /// the take is still short: the next event may be the key.
    func testAStretchWithoutAPauseIsReadAtOnce() async {
        await ear.gate.open()
        let readings = makeReadings(beyond: 30)
        readings.submit(.unbroken(samples: sound(20), baseOffset: 0))
        await until { readings.progress(of: 0..<20).isDone }
        readings.submit(.unbroken(samples: sound(19), baseOffset: 20))
        await until { readings.progress(of: 20..<39).isDone }
        XCTAssertEqual(ear.begun, [20, 19])
        XCTAssertEqual(readings.parts(of: 0..<50), [0..<20, 20..<39, 39..<50])
    }

    /// The pause comes at last. The piece is the first recognizer's as a whole;
    /// this one reads only what it hasn't yet.
    func testOnlyTheRestOfThePieceIsReadThen() async {
        await ear.gate.open()
        let readings = makeReadings(beyond: 30)
        readings.submit(.unbroken(samples: sound(20), baseOffset: 0))
        piece(readings, 0..<33)
        await until { readings.progress(of: 20..<33).isDone }
        piece(readings, 33..<50)
        await until { readings.progress(of: 33..<50).isDone }
        XCTAssertEqual(ear.begun, [20, 13, 17])
        XCTAssertEqual(readings.parts(of: 0..<33), [0..<20, 20..<33])
        XCTAssertEqual(readings.parts(of: 33..<50), [33..<50])
    }

    // MARK: The end of the take

    /// At the key nobody waits for the first one to write what is left.
    func testTheRestIsReadAtTheKey() async {
        await ear.gate.open()
        let readings = makeReadings()
        piece(readings, 0..<20)
        await until { readings.heard == [20] }
        readings.readRest(of: sound(50))
        await until { readings.heard.count == 2 }
        XCTAssertEqual(ear.begun, [20, 30])
        XCTAssertTrue(readings.hasBegunRest(20..<50, after: 0))
        XCTAssertFalse(readings.hasBegunRest(20..<49, after: 0), "the take ended somewhere else")
        XCTAssertEqual(readings.begun(in: 0..<50), [0..<20], "that one the first one has written")
        readings.close(keeping: [0..<20], andRest: true)
        let rest = await readings.reading(of: 20..<50)
        XCTAssertEqual(rest, 30)
        readings.cancel()
        let gone = await readings.reading(of: 20..<50)
        XCTAssertNil(gone)
    }

    /// Where nobody paused, the word at the cut is read once more.
    func testTheRestBehindAnUnbrokenStretchBeginsEarlier() async {
        await ear.gate.open()
        let readings = EarlyReadings<Int>(beyond: 0, overlap: 5, isFor: { _ in true }) { [ear] samples, _, _ in
            await ear.read(samples)
        }
        readings.submit(.unbroken(samples: sound(20), baseOffset: 0))
        readings.readRest(of: sound(50))
        await until { readings.heard.count == 2 }
        XCTAssertEqual(ear.begun, [20, 35])
        XCTAssertTrue(readings.hasBegunRest(20..<50, after: 5))
    }

    func testNothingIsLeftOfATakeThatEndsWithAPiece() async {
        await ear.gate.open()
        let readings = makeReadings()
        piece(readings, 0..<20)
        readings.readRest(of: sound(20))
        await until { readings.heard == [20] }
        XCTAssertFalse(readings.hasBegunRest(20..<20, after: 0))
        XCTAssertEqual(ear.begun, [20])
    }

    /// The quietest place lay in the pause that then cut the take, and behind
    /// its middle.
    func testAStretchMayEndBehindTheCut() async {
        await ear.gate.open()
        let readings = makeReadings()
        readings.submit(.unbroken(samples: sound(20), baseOffset: 0))
        piece(readings, 0..<18)
        piece(readings, 18..<40)
        await until { readings.progress(of: 20..<40).isDone }
        XCTAssertEqual(ear.begun, [20, 20])
        XCTAssertEqual(readings.parts(of: 0..<18), [0..<20])
        XCTAssertEqual(readings.parts(of: 18..<40), [20..<40])
    }
}
