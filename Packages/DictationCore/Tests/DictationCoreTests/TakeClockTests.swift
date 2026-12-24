import XCTest
@testable import DictationCore

final class TakeClockTests: XCTestCase {
    private let start = ContinuousClock.now

    /// Buffers of 0.1 s. Each arrives when it is full, or `late` after that.
    private func clock(_ buffers: Int, late: (Int) -> Duration = { _ in .zero }) -> TakeClock {
        var clock = TakeClock()
        for index in 0..<buffers {
            clock.heard(1_600, at: start + .milliseconds(100 * (index + 1)) + late(index))
        }
        return clock
    }

    private func assertBegan(_ clock: TakeClock, file: StaticString = #filePath, line: UInt = #line) throws {
        let began = try XCTUnwrap(clock.beganAt, file: file, line: line)
        let gap = start.duration(to: began)
        XCTAssertLessThan(abs(Double(gap.components.attoseconds) / 1e18), 0.001, file: file, line: line)
        XCTAssertEqual(gap.components.seconds, 0, file: file, line: line)
    }

    func testNothingHeardHasNoBeginning() {
        XCTAssertNil(TakeClock().beganAt)
        var clock = TakeClock()
        clock.heard(0, at: start)
        XCTAssertNil(clock.beganAt)
    }

    func testTheBeginningLiesBeforeTheFirstBufferByItsLength() throws {
        try assertBegan(clock(1))
        try assertBegan(clock(300))
    }

    func testALateFirstBufferDoesNotMoveTheBeginning() throws {
        try assertBegan(clock(20) { $0 == 0 ? .milliseconds(80) : .zero })
    }

    func testBuffersThatWaitNowAndThenDoNotMatter() throws {
        try assertBegan(clock(50) { $0 % 3 == 0 ? .zero : .milliseconds(30) })
        try assertBegan(clock(50) { $0 == 49 ? .milliseconds(400) : .zero })
    }

    func testAfterAPauseThereIsNoBeginning() {
        XCTAssertNil(clock(40) { $0 < 20 ? .zero : .seconds(3) }.beganAt)
    }

    func testAChangeOfMicrophoneNearTheEndIsNoticed() {
        XCTAssertNil(clock(40) { $0 < 31 ? .zero : .milliseconds(250) }.beganAt)
    }
}
