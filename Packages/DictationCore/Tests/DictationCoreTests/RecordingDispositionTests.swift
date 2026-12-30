import Foundation
import XCTest
@testable import DictationCore

final class RecordingDispositionTests: XCTestCase {
    func testTechnicalKeepCanStillBecomeUserDeleteBeforePublication() {
        let disposition = RecordingDisposition()
        XCTAssertTrue(disposition.keepInBackground())
        XCTAssertTrue(disposition.requestDelete())
        XCTAssertEqual(disposition.state, .deleteRequested)
        XCTAssertFalse(disposition.markPublished())
    }

    func testPublishedRecoveryRequiresExplicitStoreDelete() {
        let disposition = RecordingDisposition()
        XCTAssertTrue(disposition.keepInBackground())
        XCTAssertTrue(disposition.markPublished())
        XCTAssertFalse(disposition.requestDelete())
        XCTAssertEqual(disposition.state, .published)
    }
}
