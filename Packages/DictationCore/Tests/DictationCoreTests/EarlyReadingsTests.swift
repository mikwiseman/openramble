import XCTest
@testable import DictationCore

/// A second recognizer that follows a take while it is spoken.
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
            await gate.pass()
            guard !Task.isCancelled else {
                lock.withLock { stops.append(samples.count) }
                return nil
            }
            return samples.count
        }
    }

    private let ear = Ear()

    private func makeReadings(pieces: Bool = true, wants: @escaping @Sendable (String) -> Bool = { _ in true })
        -> EarlyReadings<Int> {
        EarlyReadings(readsPieces: pieces, wants: wants) { [ear] in await ear.read($0) }
    }

    private func sound(_ count: Int) -> [Float] { [Float](repeating: 0.5, count: count) }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<1000 {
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

    func testAPauseIsReadBeforeAnybodyAsks() async {
        await ear.gate.open()
        let readings = makeReadings()
        pause(readings, 0..<10)
        await until { readings.progress(of: 0..<10).isDone }
        let heard = await readings.reading(of: 0..<10)
        XCTAssertEqual(heard, 10)
        XCTAssertEqual(ear.begun, [10])
    }

    /// The first recognizer comes first: nothing is read before it is done.
    func testAPauseTheFirstOneHasNotReadYetIsNotRead() async {
        await ear.gate.open()
        let readings = makeReadings()
        readings.submit(.startSpeculative(samples: sound(10), baseOffset: 0))
        let heard = await readings.reading(of: 0..<10)
        XCTAssertNil(heard)
        XCTAssertEqual(ear.begun, [])
    }

    func testWhoSpeaksOnStopsTheReadingOfThePause() async {
        let readings = makeReadings()
        pause(readings, 0..<10)
        await until { ear.begun == [10] }
        readings.submit(.cancelSpeculative)
        await ear.gate.open()
        await until { ear.stopped == [10] }
        XCTAssertFalse(readings.progress(of: 0..<10).isStarted)
    }

    /// The first one was still writing when the person spoke on.
    func testAPauseThatIsOverIsNotReadAnyMore() async {
        await ear.gate.open()
        let readings = makeReadings()
        readings.submit(.startSpeculative(samples: sound(10), baseOffset: 0))
        readings.submit(.cancelSpeculative)
        readings.heard("слова", in: sound(10), baseOffset: 0)
        XCTAssertFalse(readings.progress(of: 0..<10).isStarted)
    }

    func testAPauseThatBecomesAPieceIsReadOnce() async {
        let readings = makeReadings()
        pause(readings, 0..<10)
        await until { ear.begun == [10] }
        piece(readings, 0..<10)
        readings.submit(.startSpeculative(samples: sound(5), baseOffset: 10))
        await ear.gate.open()
        let heard = await readings.reading(of: 0..<10)
        XCTAssertEqual(heard, 10)
        XCTAssertEqual(ear.begun, [10])
        XCTAssertEqual(ear.stopped, [])
    }

    /// The cut fell elsewhere than the pause was read to.
    func testAPieceCutElsewhereIsReadAnew() async {
        let readings = makeReadings()
        pause(readings, 0..<10)
        await until { ear.begun == [10] }
        piece(readings, 0..<12)
        await ear.gate.open()
        let heard = await readings.reading(of: 0..<12)
        XCTAssertEqual(heard, 12)
        XCTAssertEqual(ear.stopped, [10])
    }

    func testItReadsOneStretchAtATimeAndInOrder() async {
        let readings = makeReadings()
        piece(readings, 0..<10)
        piece(readings, 10..<17)
        pause(readings, 17..<20)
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

    func testWithoutPiecesOnlyTheBeginningIsRead() async {
        await ear.gate.open()
        let readings = makeReadings(pieces: false)
        piece(readings, 0..<10)
        piece(readings, 10..<17)
        pause(readings, 17..<20)
        await until { readings.progress(of: 0..<10).isDone }
        XCTAssertFalse(readings.progress(of: 10..<17).isStarted)
        XCTAssertFalse(readings.progress(of: 17..<20).isStarted)
    }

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
        pause(readings, 0..<10)
        await until { ear.begun == [10] }
        let waiting = Task { await readings.reading(of: 0..<10) }
        waiting.cancel()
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
}
