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

    // MARK: Without a pause

    // MARK: The end of the take

    func testNothingIsLeftOfATakeThatEndsWithAPiece() async {
        await ear.gate.open()
        let readings = makeReadings()
        piece(readings, 0..<20)
        readings.readRest(of: sound(20))
        await until { readings.heard == [20] }
        XCTAssertFalse(readings.hasBegunRest(20..<20, after: 0))
        XCTAssertEqual(ear.begun, [20])
    }
}
