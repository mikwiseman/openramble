import XCTest
@testable import DictationCore

final class TakeSaveNoticeTests: XCTestCase {
    func testLateSaveCannotWarnAboutAnotherTakeOrReplaceItsOwnWarning() {
        let a = DictationSessionID(), b = DictationSessionID()
        var notice = TakeSaveNotice(session: b)
        notice.record(.dictation, for: a)
        XCTAssertNil(notice.problem)
        notice.record(.audio, for: a)
        XCTAssertNil(notice.problem)
        notice.record(.audio, for: b)
        notice.record(.dictation, for: a)
        XCTAssertEqual(notice.problem, .audio)
        notice.record(.dictation, for: b)
        XCTAssertEqual(notice.problem, .dictation)
    }
}

extension TakeSaveNoticeTests {
    func testTheSavedRowSurvivesAnAudioWarningAndAnotherTakesLateWrite() {
        let a = DictationSessionID(), b = DictationSessionID()
        let continued = UUID()
        var notice = TakeSaveNotice(session: b)
        notice.filed(in: continued, for: b)
        notice.filed(in: UUID(), for: a)
        notice.record(.audio, for: b)
        XCTAssertEqual(notice.takeProblem(), .audio)
        XCTAssertNil(notice.takeProblem())
        XCTAssertEqual(notice.entryID, continued)
    }

    func testAnUnsavedTakeDoesNotBorrowAnEarlierRow() {
        let a = DictationSessionID(), b = DictationSessionID()
        var notice = TakeSaveNotice(session: b)
        notice.filed(in: UUID(), for: a)
        XCTAssertNil(notice.entryID)
    }
}

extension TakeSaveNoticeTests {
    func testRestoringAnEarlierCardDoesNotMakeItTheLastTake() {
        let a = DictationSessionID(), b = DictationSessionID()
        let parked = TakeSaveNotice(session: a)
        XCTAssertTrue(parked.wasFollowed(by: b))
        XCTAssertFalse(parked.wasFollowed(by: a))
        XCTAssertFalse(parked.wasFollowed(by: nil))
        XCTAssertFalse(TakeSaveNotice(session: b).wasFollowed(by: a))
    }
}
