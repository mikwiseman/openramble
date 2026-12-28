import XCTest
@testable import DictationAudio

final class QuitDuringCaptureRecoveryTests: XCTestCase {
    func testTheLastTechnicalRecoveryMustReleaseItsLeaseBeforeQuit() throws {
        let capacity = RecordingFreezeRecoveryContainment()
        let pending = DispatchGroup()
        func hasUnfinishedCaptures() -> Bool { pending.wait(timeout: .now()) == .timedOut }
        XCTAssertFalse(hasUnfinishedCaptures())
        let first = RecordingFreezeRecoveryLease(
            reservation: try XCTUnwrap(capacity.reserve()), containment: capacity, pending: pending
        )
        let second = RecordingFreezeRecoveryLease(
            reservation: try XCTUnwrap(capacity.reserve()), containment: capacity, pending: pending
        )
        first.release()
        XCTAssertTrue(hasUnfinishedCaptures())
        first.release()
        XCTAssertTrue(hasUnfinishedCaptures())
        second.release()
        XCTAssertFalse(hasUnfinishedCaptures())
    }
}
