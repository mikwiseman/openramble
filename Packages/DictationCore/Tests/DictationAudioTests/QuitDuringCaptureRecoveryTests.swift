import XCTest
@testable import DictationAudio

final class QuitDuringCaptureRecoveryTests: XCTestCase {
    func testTheLastTechnicalRecoveryMustReleaseItsLeaseBeforeQuit() throws {
        let capacity = RecordingFreezeRecoveryContainment()
        XCTAssertFalse(capacity.hasUnfinishedCaptures)
        let first = RecordingFreezeRecoveryLease(
            reservation: try XCTUnwrap(capacity.reserve()), containment: capacity
        )
        let second = RecordingFreezeRecoveryLease(
            reservation: try XCTUnwrap(capacity.reserve()), containment: capacity
        )
        first.release()
        XCTAssertTrue(capacity.hasUnfinishedCaptures)
        first.release()
        XCTAssertTrue(capacity.hasUnfinishedCaptures)
        second.release()
        XCTAssertFalse(capacity.hasUnfinishedCaptures)
    }
}
