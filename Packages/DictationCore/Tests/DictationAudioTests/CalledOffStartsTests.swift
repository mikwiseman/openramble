@testable import DictationAudio
import DictationCore
import XCTest

final class CalledOffStartsTests: XCTestCase {
    func testAMicrophoneNeverBeginsForAPressThatIsOver() {
        let starts = CalledOffStarts(), session = DictationSessionID()
        XCTAssertFalse(starts.isOver(session))
        XCTAssertTrue(starts.callOff(session))
        XCTAssertTrue(starts.isOver(session))
        XCTAssertFalse(starts.mayBegin(session))
        XCTAssertTrue(starts.callOff(session), "asked again it says the same")
        XCTAssertTrue(starts.mayBegin(DictationSessionID()), "and the next take has nothing to do with it")
    }

    func testAPressIsHeardOnceItsMicrophoneHasBegun() {
        let starts = CalledOffStarts(), session = DictationSessionID()
        XCTAssertTrue(starts.mayBegin(session))
        XCTAssertFalse(starts.callOff(session), "it listens: this take ends like every other one")
        XCTAssertFalse(starts.isOver(session))
    }

    func testOnlyOneOfTheTwoWins() {
        let starts = CalledOffStarts()
        let sessions = (0..<200).map { _ in DictationSessionID() }
        for session in sessions {
            let said = Said()
            DispatchQueue.concurrentPerform(iterations: 2) { who in
                said.add(who == 0 ? starts.mayBegin(session) : starts.callOff(session))
            }
            XCTAssertEqual(said.all.filter(\.self).count, 1)
        }
    }

    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [Bool] = []
        var all: [Bool] { lock.withLock { _all } }
        func add(_ one: Bool) { lock.withLock { _all.append(one) } }
    }
}
