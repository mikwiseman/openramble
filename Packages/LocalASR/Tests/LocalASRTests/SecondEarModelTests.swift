import DictationCore
import XCTest
@testable import LocalASR

/// What there is for each language, and which Mac may have it.
final class SecondEarModelTests: XCTestCase {
    func testAMacNeedsRoomForIt() throws {
        XCTAssertFalse(SecondEarModel.isPossible(memory: 8 << 30))
        XCTAssertFalse(SecondEarModel.mayStayOpenTogether(memory: 16 << 30))
        XCTAssertTrue(SecondEarModel.mayStayOpenTogether(memory: 24 << 30))
        #if arch(arm64)
        XCTAssertTrue(SecondEarModel.isPossible(memory: 16 << 30))
        #else
        XCTAssertFalse(SecondEarModel.isPossible(memory: 64 << 30))
        #endif
    }
}
